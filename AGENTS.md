# AGENTS.md — Rufwerk (Rails + Postgres)

## Goal
Build Rufwerk: voice agent system with Vapi webhooks. Demo uses Vapi webCall mostly but code should work for real phone calls later.

## Current implementation status
- WebhookReceipt model exists:
  - provider (string, required)
  - event_type (string, required)
  - external_id (string, nullable)
  - idempotency_key (string, required, unique)
  - payload (jsonb, required, default {})
  - processed_at (datetime, nullable)
- Jobs:
  - ProcessVapiWebhookJob routes on event_type
  - Need HandleEndOfCallJob to persist Interaction artifacts

## Architecture principles
- Keep jobs thin and focused.
- HandleEndOfCallJob: persistence only. No state machine transitions. No user/task mapping yet.
- Task orchestration/state machine will be added later (AdvanceTaskFromInteractionJob).
- Extraction is optional; may add ExtractionJob later.

## Vapi payload notes
We receive end-of-call-report-like payload with:
- message.call.id (Vapi call id)
- message.artifact.messagesOpenAIFormatted (array of {role, content, ...})
- message.endedReason, message.status, message.timestamp (ms epoch)
- message.call.createdAt/updatedAt (ISO8601)

## Coding conventions
- Prefer passing IDs into jobs (not AR objects).
- Idempotency: WebhookReceipt.processed_at and unique indexes; upsert Interaction by (channel, external_id).
- Be defensive with payload parsing (nil checks).