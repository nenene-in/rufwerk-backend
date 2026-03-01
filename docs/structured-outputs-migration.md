# Rufwerk Backend: Structured Outputs Migration — Change Request

**Date**: 2026-03-01
**Scope**: Replace regex-based `OutcomeClassifier` with VAPI structured outputs for both intake and negotiation interactions

---

## Overview

VAPI structured outputs replace two things that are currently fragile or missing:

1. The `OutcomeClassifier` regex heuristics used to interpret negotiation call outcomes
2. The absent mechanism for populating `task.context` with structured intake data from the Triager/Specialist squad call

The structured output payloads arrive in `call.analysis.structuredData` (single assistant) or `call.analysis.structuredDataMulti` (squad) in the end-of-call webhook. There is a 2-5 second async delay between the webhook firing and the structured output being available — this is the central challenge and shapes several decisions below.

---

## 1. What Needs to Change

### a) `HandleEndOfCallJob` — Handle Async Structured Output Delay

**Current behaviour**: Persists transcript, raw snapshot, and `openai_messages` into `Interaction`, then immediately enqueues `AdvanceTaskFromInteractionJob`.

**Problem**: Structured output arrives 2-5 seconds after the webhook. If `AdvanceTaskFromInteractionJob` runs immediately, it advances on empty data.

**Solution**: Separate persistence from structured output fetch. Persist everything now, then schedule `FetchStructuredOutputJob` to run in 10 seconds — which fetches from VAPI's API and then enqueues `AdvanceTaskFromInteractionJob`.

**Changes to `upsert_interaction`** — add one field:

```ruby
structured_output: extract_structured_output(message, call)
```

**Change the job tail** — replace the direct `AdvanceTaskFromInteractionJob.perform_later` with:

```ruby
if interaction.structured_output.present?
  AdvanceTaskFromInteractionJob.perform_later(interaction.id)
else
  FetchStructuredOutputJob.set(wait: 10.seconds).perform_later(interaction.id)
end
```

**Add helper on `HandleEndOfCallJob`**:

```ruby
def extract_structured_output(message, call)
  structured = message.dig("call", "analysis", "structuredData") ||
               message.dig("call", "analysis", "structuredDataMulti") ||
               call.dig("analysis", "structuredData") ||
               call.dig("analysis", "structuredDataMulti")
  structured.is_a?(Hash) ? structured : nil
end
```

**New job: `FetchStructuredOutputJob`**

```ruby
class FetchStructuredOutputJob < ApplicationJob
  queue_as :default

  MAX_POLL_ATTEMPTS = 3
  RETRY_DELAY = 8.seconds

  def perform(interaction_id, attempt: 1)
    interaction = Interaction.find(interaction_id)

    if interaction.structured_output.present?
      AdvanceTaskFromInteractionJob.perform_later(interaction.id)
      return
    end

    response = Vapi::Client.new.get_call(interaction.external_id)
    structured = response.dig("analysis", "structuredData") ||
                 response.dig("analysis", "structuredDataMulti")

    if structured.present?
      interaction.update!(structured_output: structured)
      AdvanceTaskFromInteractionJob.perform_later(interaction.id)
    elsif attempt < MAX_POLL_ATTEMPTS
      FetchStructuredOutputJob.set(wait: RETRY_DELAY).perform_later(interaction_id, attempt: attempt + 1)
    else
      # Give up and advance anyway so the task is not permanently stuck
      Rails.logger.warn("[fetch_structured_output] no structured output after #{attempt} attempts for interaction=#{interaction_id}")
      AdvanceTaskFromInteractionJob.perform_later(interaction.id)
    end
  end
end
```

**Add to `Vapi::Client`**:

```ruby
def get_call(call_id)
  get_json("/call/#{call_id}")
end
```

Add a `get_json` private method following the same pattern as `post_json` but using `Net::HTTP::Get`.

---

### b) `OutcomeClassifier` — Delete It

Both of its responsibilities are now covered by structured outputs:

- `detect_task_type` → replaced by `task_type` from the intake structured output
- `detect_kind` → replaced by `outcome` from the negotiation structured output

No other file references this class except `AdvanceTaskFromInteractionJob`. Delete `app/services/task_policies/outcome_classifier.rb`.

If you want a temporary safety net, keep it behind `ENV["VAPI_STRUCTURED_OUTPUTS_ENABLED"]` and fall back to regex when structured output is absent. Remove after one sprint of confidence.

---

### c) `Completeness` — Align Field Names with New Schema

**New task type taxonomy**: `task_type` is now `"booking"` or `"contract"` only. The old types (`repair`, `cancel`, `info`, `dispute`) are gone.

**Updated `REQUIRED_FIELDS`**:

```ruby
REQUIRED_FIELDS = {
  "booking" => %w[
    first_name last_name institution_name task_summary desired_outcome
    booking_service_type booking_item preferred_slots
  ],
  "contract" => %w[
    first_name last_name institution_name task_summary desired_outcome
    property_address issue_description
  ]
}.freeze

DEFAULT_REQUIRED_FIELDS = %w[
  first_name last_name institution_name task_summary desired_outcome
].freeze
```

Note: `institution_contact` is intentionally excluded from required fields. The intake schema marks it optional; the task can advance to NEGOTIATING and use a web call fallback if absent.

**Updated `alias_pairs`**:

```ruby
def alias_pairs
  {
    "first_name"           => %w[firstName customer_first_name],
    "last_name"            => %w[lastName customer_last_name],
    "institution_name"     => %w[institutionName provider_name],
    "institution_contact"  => %w[institutionContact provider_contact],
    "task_summary"         => %w[taskSummary summary],
    "desired_outcome"      => %w[desiredOutcome target_outcome],
    "booking_service_type" => %w[bookingServiceType service_type],
    "booking_item"         => %w[bookingItem item],
    "preferred_slots"      => %w[preferredSlots preferred_dates desired_time_options],
    "property_address"     => %w[propertyAddress address],
    "issue_description"    => %w[issueDescription issue],
    "issue_duration"       => %w[issueDuration duration]
  }
end
```

Remove old aliases for: `customer_name`, `desired_time_options`, `reference_number`, `specific_question`, `situation_summary`, `key_details`.

---

### d) `AdvanceTaskFromInteractionJob` — Read Structured Output, Populate Context

**Four specific changes:**

**1. Replace `OutcomeClassifier` call at the top of `perform`**:

```ruby
def perform(interaction_id)
  interaction = Interaction.find(interaction_id)
  task = resolve_task(interaction)
  structured = interaction.structured_output.is_a?(Hash) ? interaction.structured_output : {}
  previous_last_activity_at = task.last_activity_at

  task.with_lock do
    hydrate_task_metadata(task, interaction, structured)

    case task.state
    when "INTAKE"
      advance_from_intake(task, structured)
    when "NEGOTIATING"
      advance_from_negotiating(task, interaction, structured)
    when "AWAITING_USER"
      advance_from_awaiting_user(task, interaction, previous_last_activity_at)
    else
      task.update!(last_activity_at: interaction.ended_at || Time.current)
    end
  end
end
```

**2. Update `hydrate_task_metadata` to populate `task.context` from intake structured output**:

```ruby
INTAKE_FIELDS = %w[
  first_name last_name city institution_selection_method
  institution_name institution_contact institution_search_criteria
  task_summary desired_outcome booking_service_type booking_item
  preferred_slots is_existing_customer property_address issue_description
  issue_duration prior_contact_attempts desired_resolution additional_context
].freeze

def hydrate_task_metadata(task, interaction, structured)
  context = task.context.is_a?(Hash) ? task.context.deep_dup : {}
  context["last_interaction_external_id"] = interaction.external_id
  context["last_interaction_at"] = (interaction.ended_at || Time.current).utc.iso8601
  context["last_transcript_excerpt"] = interaction.transcript_text.to_s.truncate(500)

  if intake_interaction?(interaction)
    INTAKE_FIELDS.each do |field|
      value = structured[field]
      context[field] = value if value.present?
    end
  end

  if negotiation_interaction?(interaction) && structured["outcome"].present?
    context["last_negotiation_outcome"] = structured.slice(
      "outcome", "outcome_summary", "agreed_details", "consent_to_ai_given",
      "institution_sentiment", "escalation_required", "escalation_level",
      "institution_asked_for_missing_info", "missing_info_description",
      "next_steps_for_customer", "callback_scheduled_at"
    )
  end

  task.task_type ||= structured["task_type"]
  task.context = context
  task.last_activity_at = interaction.ended_at || Time.current
end

def intake_interaction?(interaction)
  interaction.direction.to_s == "inbound"
end

def negotiation_interaction?(interaction)
  interaction.mode.to_s == "negotiator" || interaction.direction.to_s == "outbound"
end
```

**3. Update `advance_from_intake` to handle `recommendation_needed`**:

```ruby
def advance_from_intake(task, structured)
  context = task.context.is_a?(Hash) ? task.context : {}

  if context["institution_selection_method"] == "recommendation_needed"
    transition_awaiting_user(
      task,
      reason: "missing_intake_info",
      pending_fields: ["institution_name", "institution_contact"],
      question: "Institution search is not yet available. Please provide the institution name and contact number."
    )
    return
  end

  missing_fields = TaskPolicies::Completeness.missing_fields(task)
  if missing_fields.empty?
    transition_negotiating(task)
  else
    transition_awaiting_user(
      task,
      reason: "missing_intake_info",
      pending_fields: missing_fields,
      question: "I still need: #{missing_fields.join(', ')}."
    )
  end
end
```

**4. Add `negotiation_kind` mapping and update `advance_from_negotiating`**:

Replace the `outcome[:kind]` references with a mapping from the structured output `outcome` string:

```ruby
def negotiation_kind(structured)
  case structured["outcome"]
  when "success"            then :success
  when "partial"            then :decision_required
  when "voicemail"          then :voicemail
  when "busy"               then :busy
  when "no_answer"          then :no_answer
  when "callback_scheduled" then :callback_scheduled
  when "consent_refused"    then :consent_refused
  when "institution_closed" then :institution_closed
  when "failed"             then :task_impossible
  else                           :uncertain
  end
end
```

Update `advance_from_negotiating` signature to `(task, interaction, structured)` and replace `outcome[:kind]` with `negotiation_kind(structured)`.

Remove the `else` branch that checks `interaction.direction == "inbound"` — this was an `OutcomeClassifier` fallback, no longer needed. Treat `:uncertain` as `:decision_required`.

---

### e) `StartNegotiationCallJob` — Assemble `assistantOverrides.variableValues`

Currently the job sends almost nothing to VAPI. The Negotiator agent has empty `{{customerName}}`, `{{taskSummary}}`, etc.

Add `build_variable_values` and inject into the VAPI payload:

```ruby
def perform(task_id)
  task = Task.find(task_id)
  return unless task.negotiating?

  assistant_id = ENV["VAPI_NEGOTIATOR_ASSISTANT_ID"].presence || ENV["VAPI_ASSISTANT_ID"].presence
  raise ArgumentError, "missing VAPI_NEGOTIATOR_ASSISTANT_ID" if assistant_id.blank?

  payload = {
    "assistantId" => assistant_id,
    "assistantOverrides" => { "variableValues" => build_variable_values(task) },
    "type" => "webCall",
    "metadata" => {
      "task_id" => task.id,
      "mode" => "negotiator",
      "direction" => "outbound"
    }
  }
  add_pstn_fields_if_available(payload, task)

  response = Vapi::Client.new.create_call(payload)
  update_task_with_call_response(task, response)
end

private

def build_variable_values(task)
  ctx = task.context.is_a?(Hash) ? task.context : {}
  customer_name = [ctx["first_name"], ctx["last_name"]].compact.join(" ").presence || "the customer"

  key_details = case task.task_type
  when "booking"
    parts = []
    parts << "Service: #{ctx['booking_service_type']}" if ctx["booking_service_type"].present?
    parts << "Item: #{ctx['booking_item']}" if ctx["booking_item"].present?
    slots = Array(ctx["preferred_slots"]).select(&:present?)
    parts << "Preferred times: #{slots.join(', ')}" if slots.any?
    parts << "Existing customer." if ctx["is_existing_customer"] == true
    parts.join(". ")
  when "contract"
    parts = []
    parts << "Property: #{ctx['property_address']}" if ctx["property_address"].present?
    parts << "Issue: #{ctx['issue_description']}" if ctx["issue_description"].present?
    parts << "Duration: #{ctx['issue_duration']}" if ctx["issue_duration"].present?
    parts << "Prior contact attempts: yes." if ctx["prior_contact_attempts"] == true
    parts << "Desired resolution: #{ctx['desired_resolution']}" if ctx["desired_resolution"].present?
    parts.join(". ")
  else
    ctx["task_summary"].to_s
  end

  relevant_law = task.task_type == "contract" ?
    "§535 BGB (Instandhaltungspflicht), §536 BGB (Mietminderung)" : ""

  {
    "customerName"     => customer_name,
    "taskType"         => task.task_type.to_s,
    "taskSummary"      => ctx["task_summary"].to_s,
    "keyDetails"       => key_details,
    "desiredOutcome"   => ctx["desired_outcome"].to_s,
    "additionalContext" => ctx["additional_context"].to_s,
    "relevantLaw"      => relevant_law
  }
end
```

`add_pstn_fields_if_available` already reads `institution_contact` correctly — no change needed there.

---

### f) `Interaction` Schema — Add `structured_output` Column

Add a dedicated `structured_output` jsonb column rather than overloading `raw`. The `raw` column has an explicit, minimal scope (envelope metadata for debugging). Structured output data will be queried directly by `AdvanceTaskFromInteractionJob` and should be first-class.

**Migration**:

```ruby
add_column :interactions, :structured_output, :jsonb, null: false, default: {}
```

The GIN index is optional for now — add it if you need to query inside the jsonb later.

---

### g) `Task` Schema — No Changes Needed

All new intake fields (`first_name`, `last_name`, `booking_service_type`, `preferred_slots`, `property_address`, etc.) live in `task.context` jsonb. `task_type` is already a proper column. No migrations needed on `tasks`.

---

## 2. What Can Be Simplified or Deleted

- **Delete `TaskPolicies::OutcomeClassifier`** — both methods replaced. No callers remain after the job update.
- **`AdvanceTaskFromInteractionJob`** loses the `OutcomeClassifier.classify` call, the `outcome` variable, and the inbound-direction fallback branch in `advance_from_negotiating`. Net reduction in complexity.
- **`Completeness`** removes entries for `repair`, `cancel`, `info`, `dispute` and their associated aliases. Cleaner constant.

---

## 3. What Stays the Same

Do not change these:

- **`ProcessVapiWebhookJob`** — routing logic is correct.
- **`ScheduleNegotiationAttemptJob`** — correct as-is.
- **Task state machine transitions** in `AdvanceTaskFromInteractionJob` — `transition_negotiating`, `transition_awaiting_user`, `transition_done`, `transition_failed`, `schedule_retry_or_pause`, `advance_from_awaiting_user` — all correct. Only the input source changes.
- **`RETRY_RULES`** — voicemail/busy/no_answer counts and intervals are correct.
- **`Task` model validations** — state/reason/subtype validations are correct. `AWAITING_REASONS` already includes `missing_intake_info` and `consent_check`.
- **`Vapi::Client#create_call`** — correct, just needs a companion `get_call` added.
- **Webhook ingestion idempotency** — `WebhookReceipt` with `processed_at` guard is correct.
- **`Interaction` model validations** — `channel` + `external_id` presence and the unique index are correct.

---

## 4. Suggested Implementation Order

**Step 1 — Schema migration** (5 min)
Add `structured_output jsonb` to `interactions`. Additive, nothing breaks.

**Step 2 — `HandleEndOfCallJob`: extract structured output if present in webhook** (30 min)
Add `extract_structured_output` helper and write to `interaction.structured_output`. Keep `AdvanceTaskFromInteractionJob.perform_later` as the immediate path for now. Safe incremental step.

**Step 3 — `Completeness`: update field names and task types** (30 min)
Update `REQUIRED_FIELDS` and `alias_pairs`. Pure data change. Write unit tests against new field set before touching anything else.

**Step 4 — `AdvanceTaskFromInteractionJob`: read from `structured_output`** (1-2h)
Remove `OutcomeClassifier` call. Add `INTAKE_FIELDS` merge in `hydrate_task_metadata`. Add `negotiation_kind`. Update `advance_from_intake` for `recommendation_needed`. Update `advance_from_negotiating`. This is the most impactful step — test with a fixture interaction that has `structured_output` populated.

**Step 5 — `StartNegotiationCallJob`: build `variableValues`** (45 min)
Add `build_variable_values` and inject into VAPI payload. Verify with a manual test call that the Negotiator receives the right variables.

**Step 6 — `FetchStructuredOutputJob` + `Vapi::Client#get_call`** (45 min)
Add the polling fallback. Update `HandleEndOfCallJob` to enqueue this instead of `AdvanceTaskFromInteractionJob` when `structured_output` is blank. This is last because Steps 2-5 work even without it if VAPI includes structured output synchronously in the webhook (it sometimes does for simpler calls).

**Step 7 — Delete `OutcomeClassifier`** (5 min)
Remove the file. Confirm no other references remain.

---

## Appendix: Field Mapping Reference

Intake structured output fields map verbatim to `task.context` keys (all snake_case strings):

| Structured output field | Written to | Used by |
|---|---|---|
| `first_name` | `task.context["first_name"]` | `Completeness`, `StartNegotiationCallJob` |
| `last_name` | `task.context["last_name"]` | `Completeness`, `StartNegotiationCallJob` |
| `task_type` | `task.task_type` (column) | `Completeness`, `StartNegotiationCallJob` |
| `institution_name` | `task.context["institution_name"]` | `Completeness` |
| `institution_contact` | `task.context["institution_contact"]` | `StartNegotiationCallJob` (PSTN) |
| `institution_selection_method` | `task.context["institution_selection_method"]` | `advance_from_intake` guard |
| `task_summary` | `task.context["task_summary"]` | `StartNegotiationCallJob` |
| `desired_outcome` | `task.context["desired_outcome"]` | `Completeness`, `StartNegotiationCallJob` |
| `booking_service_type` | `task.context["booking_service_type"]` | `Completeness`, `StartNegotiationCallJob` |
| `booking_item` | `task.context["booking_item"]` | `Completeness`, `StartNegotiationCallJob` |
| `preferred_slots` | `task.context["preferred_slots"]` | `Completeness`, `StartNegotiationCallJob` |
| `property_address` | `task.context["property_address"]` | `Completeness`, `StartNegotiationCallJob` |
| `issue_description` | `task.context["issue_description"]` | `Completeness`, `StartNegotiationCallJob` |
| `issue_duration` | `task.context["issue_duration"]` | `StartNegotiationCallJob` |
| `prior_contact_attempts` | `task.context["prior_contact_attempts"]` | `StartNegotiationCallJob` |
| `desired_resolution` | `task.context["desired_resolution"]` | `StartNegotiationCallJob` |
| `additional_context` | `task.context["additional_context"]` | `StartNegotiationCallJob` |

Negotiation structured output fields map to `task.context["last_negotiation_outcome"]` (hash), except `outcome` which drives state transitions via `negotiation_kind`.
