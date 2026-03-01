# Rufwerk Spec (Hackathon Build)

Last updated: 2026-03-01

## 1) Summary

Rufwerk is a phone-based agent system that:
1) Takes a user request via voice call (demo uses Vapi webCall; later PSTN).
2) Collects the minimum info needed to act.
3) Calls an external institution/provider (car wash, landlord, Arztpraxis, etc.) to complete the request.
4) Reports results back to the user and/or asks for confirmation when needed.
5) Handles retries and “awaiting user” pauses.

Key agents:
- **Triager/Specialist**: talks to the user, collects info, confirms plan.
- **Negotiator**: calls the institution (German), executes the task.
- **Callback (optional)**: calls user for missing info or decisions (may reuse Triager).

The backend is a Rails app (latest) using Postgres. Background jobs via Solid Queue. No Redis.

---

## 2) Design principles

- **Five task states** replace a larger naive state machine.
- If the only difference between two states is *why* we’re there, store it as `reason` (not a new state).
- Webhook ingestion and artifact persistence must be **idempotent**.
- Keep responsibilities separated:
  - **Ingestion/persistence** jobs should not perform orchestration/state transitions.
  - **State machine/orchestration** runs after artifacts are stored.
- “Extraction” of structured info is optional:
  - Prefer Vapi structured outputs if available.
  - Optionally add server-side extraction later (LLM/heuristics) if time.

---

## 3) Task State Machine

### States

#### 1) INTAKE
Task initiated; Rufwerk is collecting required information.

- Entered from: task creation (user calls/messages)
- Exited to: NEGOTIATING (sufficient context), AWAITING_USER (info missing), FAILED (task impossible)

Required fields vary by task type:

| Task type | Required fields |
|---|---|
| Appointment booking | Institution name/number, preferred dates/times (min 2 options), name to book under |
| Repair / complaint | Institution name/number, issue description, desired resolution |
| Cancellation | Institution name/number, contract/booking reference if known |
| Information request | Institution name/number, specific question |
| Negotiation (dispute) | Institution name/number, situation summary, desired outcome, relevant reference numbers |

#### 2) AWAITING_USER
Rufwerk cannot proceed without user input (paused).

- Entered from: INTAKE or NEGOTIATING
- Exited to: NEGOTIATING (user responds / callback time reached), INTAKE (user resumes with new info), DONE, FAILED

**Reason field** (not separate states):

| Reason | When it fires | Example |
|---|---|---|
| `missing_intake_info` | Required field missing | No contact number for Arztpraxis |
| `decision_required` | Outcome needs user sign-off | Only Thu 14:00 available |
| `institution_needs_info` | Institution asks for unknown info | Patient number, Kunden-Nr |
| `callback_scheduled` | Institution asks to call back at time | “Call after 9am tomorrow” |
| `consent_check` | Institution refuses AI caller | “We don’t deal with AI callers” |

#### 3) NEGOTIATING
Outbound call(s) to institution are happening or being retried.

- Entered from: INTAKE (task ready), AWAITING_USER (user responded / callback time reached)
- Exited to: DONE, FAILED, AWAITING_USER (decision/info needed)

Retry policy (within NEGOTIATING):

| Situation | Action |
|---|---|
| Voicemail | Retry 3×, 15-min intervals → then AWAITING_USER(decision_required) |
| Busy signal | Retry 5×, 5-min intervals → then AWAITING_USER(decision_required) |
| No answer (rings out) | Retry 3×, 30-min intervals → then AWAITING_USER(decision_required) |
| Dropped mid-conversation | Retry immediately once → if drops again AWAITING_USER |

#### 4) DONE (terminal)
Task resolved and user is aware.

Subtypes (metadata, not states):
- `success`
- `partial`
- `cancelled_by_user`
- `no_action_needed`

#### 5) FAILED (terminal)
No viable path forward exists.

Subtypes:
- `consent_refused`
- `institution_unreachable`
- `institution_closed`
- `task_impossible`
- `insufficient_user_info`
- `user_abandoned`

---

## 4) Transition Map

INTAKE
- all required fields collected → NEGOTIATING
- required field missing → AWAITING_USER(missing_intake_info)
- task impossible → FAILED(task_impossible)

AWAITING_USER
- user provides missing info / decision / requested details → NEGOTIATING
- callback time reached → NEGOTIATING
- user cancels and accepts current outcome → DONE(cancelled_by_user/partial)
- user stops responding >48h → FAILED(user_abandoned)

NEGOTIATING
- outcome achieved → DONE(success)
- partial outcome needs sign-off → AWAITING_USER(decision_required)
- institution asks for info → AWAITING_USER(institution_needs_info)
- institution asks to be called back → AWAITING_USER(callback_scheduled) (or schedule while staying NEGOTIATING)
- consent refused → AWAITING_USER(consent_check)
- retries exhausted → AWAITING_USER(decision_required)
- institution closed/disconnected → FAILED(institution_closed)
- task impossible over phone → FAILED(task_impossible)

---

## 5) Main flows (high-level)

### Flow 1: Happy path
User intake call → Task created/updated → NEGOTIATING outbound call → DONE(success)

### Flow 2: Multi-call intake
INTAKE ends missing info → AWAITING_USER(missing_intake_info) → user returns → NEGOTIATING → DONE

### Flow 3: Constraint mismatch
NEGOTIATING returns alternatives → AWAITING_USER(decision_required) → user picks → NEGOTIATING → DONE(partial/success)

### Flow 4: Institution needs info
NEGOTIATING asks for missing ref → AWAITING_USER(institution_needs_info) → user supplies → NEGOTIATING → DONE

### Flow 5: Retry loop
NEGOTIATING attempt ends voicemail/busy/no-answer → schedule retry while staying in NEGOTIATING (or use callback_scheduled reason) → eventually DONE or AWAITING_USER(decision_required)

### Flow 6: Consent refused
NEGOTIATING ends with refusal → AWAITING_USER(consent_check) → retry or end with DONE/FAILED

---

## 6) Correlation & identity (demo vs real calls)

### Primary correlation mechanism: call metadata
All server-initiated calls must include:
- `task_id`
- `mode` (`negotiator` or `callback`)
- `direction` (`outbound`)

This ensures end-of-call webhooks map deterministically back to the Task.

### WebCall-heavy demo
WebCalls may not have stable caller phone numbers.
Therefore:
- The first intake call creates a Task.
- Subsequent server-initiated calls must carry `task_id` metadata.
- If user needs to resume later, the ideal pattern is a task-scoped resume link that creates a call with metadata `{task_id, mode:"intake"}`.

### PSTN later
Caller number (E.164) can be used to map a user to their “latest active task” as a fallback heuristic, but metadata is preferred.

---

## 7) Backend architecture (Rails)

### Webhook ingestion & idempotency
- A `WebhookReceipt` row is created per webhook event with:
  - `provider`, `event_type`, `external_id` (optional), `idempotency_key`, `payload`, `processed_at`
- Unique index on `idempotency_key` prevents duplicates.
- Jobs must check `processed_at` before processing.

### Artifact persistence vs orchestration
- **HandleEndOfCallJob** (persistence):
  - input: `WebhookReceipt`
  - parses Vapi end-of-call-report-like payload
  - upserts an `Interaction` by `(channel, external_id)`
  - stores `openai_messages` (artifact.messagesOpenAIFormatted), `transcript_text`, minimal `raw`
  - marks `WebhookReceipt.processed_at`
  - does NOT apply task transitions

- **AdvanceTaskFromInteractionJob** (orchestration; later):
  - input: `interaction_id`
  - links interaction to task via metadata or creation on first intake
  - runs the 5-state machine and schedules next actions

### Extraction (optional)
- If Vapi provides structured outputs, store into `interaction.structured` or equivalent.
- If not, optionally add server-side extraction later.
- Completeness checks should be based on “required fields present” rather than “structured exists”.

---

## 8) Current implementation status (as of this spec)
- WebhookReceipt exists with unique idempotency_key.
- ProcessVapiWebhookJob routes end-of-call-report to a handler.
- Next steps:
  1) Add Interaction model (Postgres jsonb defaults).
  2) Implement HandleEndOfCallJob to persist Interaction artifacts idempotently.
  3) Add Task model + AdvanceTaskFromInteractionJob later.