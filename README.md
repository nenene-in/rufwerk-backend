# Rufwerk Web

Rufwerk is a Rails backend for a voice-agent workflow built on Vapi webhooks.

At a high level, it:
1. receives Vapi webhook events,
2. persists call artifacts as interactions,
3. advances a task state machine,
4. starts outbound negotiation calls,
5. calls the user back when updates or decisions are needed.

## About the Project

Rufwerk is designed to act as a reliable orchestration layer between conversational AI calls and business workflows.
The project focuses on making voice interactions operationally usable, not just conversationally correct.

In practice, that means:
- every webhook event is made idempotent and traceable,
- call artifacts are normalized into durable records,
- task progress is explicit through a state machine,
- fallback paths exist when providers return partial or delayed data,
- user communication is closed-loop (we call back when action or status is needed).

### What Problem It Solves

Most voice-agent demos stop at transcript quality. Real operations need more:
- deterministic progression from call outcomes to workflow states,
- resilience to duplicated webhooks and changing payload shapes,
- the ability to continue the loop after outbound negotiation (informing or asking the user).

Rufwerk addresses this by combining Vapi call handling with task orchestration primitives that are testable and provider-aware.

### Design Principles

- Thin jobs with clear responsibilities.
- Defensive payload parsing with explicit fallback order.
- ID-based job boundaries and idempotent persistence.
- Config-driven provider integration (`Vapi::Settings` + `config/vapi.yml`).
- Explicitly documented hackathon tradeoffs via TODO comments.

## Submission Video (Placeholder)

- Recorded presentation + demo (placeholder link): `TBD`

## Quick Start (Hackathon)

1. Install deps and prepare DB:
```bash
bundle install
bin/rails db:prepare
```

2. Set required env vars:
- `VAPI_API_KEY`
- `VAPI_NEGOTIATOR_ASSISTANT_ID`
- `VAPI_CALLBACK_ASSISTANT_ID`

3. Run app:
```bash
bin/rails server
```

4. Run tests:
```bash
bundle exec rails test
```

## Demo Walkthrough

1. Trigger an intake call that ends with `end-of-call-report` + structured output.
2. Verify `WebhookReceipt` and `Interaction` are created.
3. Verify task transitions from `INTAKE` to `NEGOTIATING` when required fields are present.
4. Submit a negotiation end-of-call payload with an outcome:
- `success` -> task transitions to `DONE` and callback job is enqueued.
- `consent_refused` / `partial` -> task transitions to `AWAITING_USER` and callback job is enqueued.
5. Verify callback routing:
- if user number exists in task context and `VAPI_PHONE_NUMBER_ID` is set, callback goes PSTN,
- otherwise callback falls back to `webCall`.

## Core Concepts

- `WebhookReceipt`: immutable inbound event receipt with idempotency key.
- `Interaction`: normalized call artifact (transcript, status, structured output, raw snapshot).
- `Task`: long-lived workflow state (`INTAKE`, `NEGOTIATING`, `AWAITING_USER`, `DONE`, `FAILED`).

## High-Level Flow

### 1) Inbound intake call
- Vapi sends `end-of-call-report` to `POST /webhooks/vapi`.
- `Webhooks::VapiController` stores a `WebhookReceipt` and enqueues processing.
- `ProcessVapiWebhookJob` routes to `HandleEndOfCallJob`.
- `HandleEndOfCallJob` upserts an `Interaction` from webhook payload.
- If structured output is present, enqueue `AdvanceTaskFromInteractionJob`.
- If not present yet, enqueue `FetchStructuredOutputJob` (async fetch fallback).

### 2) Task advancement
`AdvanceTaskFromInteractionJob`:
- hydrates task context from intake structured output,
- checks required fields with `TaskPolicies::Completeness`,
- transitions:
  - `INTAKE -> NEGOTIATING` when complete,
  - `INTAKE/AWAITING_USER -> AWAITING_USER` when info is missing,
  - `NEGOTIATING -> DONE/FAILED/AWAITING_USER` based on negotiation outcome.

### 3) Negotiation outbound call
`StartNegotiationCallJob` starts a Vapi call to institution:
- `webCall` fallback,
- PSTN if both `VAPI_PHONE_NUMBER_ID` and `institution_contact` exist.

### 4) User callback loop
`StartUserCallbackJob` is triggered when:
- task needs user input,
- task reaches final success/failure.

It calls back user via:
- PSTN if `VAPI_PHONE_NUMBER_ID` and a user number in task context exist,
- otherwise `webCall` fallback.

Caller number capture:
- inbound `customer.number` from webhook is stored in interaction raw snapshot,
- then hydrated into `task.context["caller_number"]` for callback routing.

## Vapi Configuration

Vapi settings are centralized in `config/vapi.yml` via `Vapi::Settings`.

Expected env vars:
- `VAPI_API_KEY`
- `VAPI_BASE_URL` (optional, defaults to `https://api.vapi.ai`)
- `VAPI_WEBHOOK_SECRET` (optional)
- `VAPI_ASSISTANT_ID` (fallback assistant)
- `VAPI_NEGOTIATOR_ASSISTANT_ID`
- `VAPI_CALLBACK_ASSISTANT_ID`
- `VAPI_PHONE_NUMBER_ID` (for PSTN)

Config sync paths intentionally remain env-driven:
- `VAPI_SYNC_ASSISTANTS_PATH`
- `VAPI_SYNC_SQUADS_PATH`
- `VAPI_SYNC_STRUCTURED_OUTPUTS_PATH`

## Local Setup

Prerequisites:
- Ruby (see `.ruby-version`)
- Bundler
- PostgreSQL

Setup:
```bash
bundle install
bin/rails db:prepare
```

Run app:
```bash
bin/rails server
```

Run tests:
```bash
bundle exec rails test
```

Optional: run only flow-related tests
```bash
bundle exec rails test test/integration/happy_flow_test.rb
bundle exec rails test test/jobs/handle_end_of_call_job_test.rb
bundle exec rails test test/jobs/advance_task_from_interaction_job_test.rb
```

## Useful Rake Tasks

- Pull/push Vapi config artifacts:
```bash
bin/rails vapi:pull
bin/rails vapi:push
```

- Generate Vapi webhook fixtures from local type declarations:
```bash
bin/rails vapi:fixtures:generate
```

## Current Scope and Known Gaps

This is a hackathon-oriented iteration. Some areas are intentionally scoped:
- webhook controller currently persists only `end-of-call-report` for low-noise debugging,
- recommendation flow (`institution_selection_method = recommendation_needed`) is not fully implemented yet,
- recommendation-related context is partially captured but not yet used to auto-select institutions,
- callback/negotiation classification is currently metadata-driven and can be tightened further.
- phone/webhook payload variants still require defensive parsing and ongoing fixture coverage.

These are documented with TODO comments in code.

## Suggested Next Steps

1. Implement institution recommendation pipeline.
- consume `institution_search_criteria`, resolve institution, hydrate contact details, continue negotiation.

2. Tighten interaction mode routing.
- separate negotiator vs callback handling using explicit metadata contract.

3. Expand webhook ingestion.
- optionally persist selected non-terminal events for richer observability.

4. Improve reliability controls.
- add dead-letter/retry policy instrumentation and alerting.

5. Harden integration tests.
- add more end-to-end state transition cases and payload variants.

## Project Structure (Relevant Files)

- Webhook entry:
  - `app/controllers/webhooks/vapi_controller.rb`
- Processing jobs:
  - `app/jobs/process_vapi_webhook_job.rb`
  - `app/jobs/handle_end_of_call_job.rb`
  - `app/jobs/fetch_structured_output_job.rb`
  - `app/jobs/advance_task_from_interaction_job.rb`
  - `app/jobs/start_negotiation_call_job.rb`
  - `app/jobs/start_user_callback_job.rb`
- Policies/services:
  - `app/services/task_policies/completeness.rb`
  - `app/services/vapi/client.rb`
  - `app/services/vapi/settings.rb`
  - `app/services/vapi/config_sync.rb`
- Vapi config:
  - `config/vapi.yml`
  - `config/vapi/`
