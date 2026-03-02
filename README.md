# Rufwerk

> **Call in English. Germany picks up.**

Rufwerk is an AI phone agent that handles German phone calls end-to-end on your behalf. You brief it in English. It calls the institution in German. You get the result in English — without the stress of navigating a high-stakes phone call in a language you're still learning.

Built at the **Mistral AI Worldwide Hackathon 2026** — February 28 – March 1.

---

## The Problem

Germany runs on phone calls.

Doctor's appointments. Housing inquiries. Insurance disputes. Immigration paperwork. Tax queries. Utility contracts. Virtually every interaction that actually matters in this country defaults to a phone call. Online booking is the exception, not the rule.

For the approximately 13 million residents with a migration background, this is not a minor inconvenience. It is a structural barrier to participating in everyday life. And the problem is emotional as much as it is functional:

> *"My brain felt like it had unplugged. My soul seemed to leave my body. I understood maybe 10% of what he said."*
> — r/German, on attempting a phone call

> *"No visuals, poor audio, and high stakes make it feel like a nightmare mode of the language game."*
> — r/German

> *"I'd rather write an entire novel explaining my issues rather than answer the call."*
> — r/germany

> *"Anyone else have a list of calls they keep avoiding?"*
> — r/germany

The workarounds are undignified. You ask a German-speaking colleague — the one whose favour you've already used twice this month. You write a script in German and read it out, hoping the receptionist doesn't go off-script. You lie and say you don't have a phone. Or you delay the task until it becomes a crisis.

The professional alternative — human interpreters — costs €30–80 per hour. To book a car wash.

**This problem doesn't only affect non-native speakers.** Approximately 36% of native Germans report delaying necessary calls due to phone anxiety (Telefonangst). The language barrier is the sharpest version of a broader problem: phones are a hostile interface for a large proportion of people, and Germany has not moved away from them.

We know this problem personally. We live in Germany. We've experienced it. So have dozens of people in our immediate networks. The VoC research across Reddit and expat forums — 27+ sourced threads with real quotes — confirmed that this is not anecdotal. It is a documented, recurring, high-emotion pain point with real willingness to pay.

---

## The Design Decision

Every AI company is building a new front door, a new interface to an existing way of working.

This is the adoption tax. And it is not getting smaller. The rate of change in AI products is so high that even digitally fluent people can barely keep up. Every new interface reaches fewer people than the last.

We went the other direction.

The interface already exists - a phone call. It has been in your pocket for more than two decades. The institutions you need to reach are already answering it.

No download. No account. No onboarding. No fluent German needed to get things done.

We didn't build a new interface. We made the existing one work for everyone.

---

## How It Works

### The Three-Call Architecture

**Call 1 — Intake (User → Rufwerk)**

The user calls the Rufwerk number and speaks to the agent in their language. The agent collects what it needs to act — not just what the user wants, but what the institution will ask, what the user's preferences and constraints are, and what to do if the first option doesn't work. When the agent has everything it needs, the call ends. The user is off the phone in minutes.

**Call 2 — Negotiation (Rufwerk → Institution)**

Rufwerk calls the institution in fluent German. Every call opens with mandatory AI disclosure and active consent (see Legal section). The agent handles the conversation end-to-end: asks the right questions, navigates the standard responses, handles being put on hold, and applies the fallback rules the user specified.

**Call 3 — Callback (Rufwerk → User)**

Rufwerk calls the user back with the outcome. If the task resolved cleanly: "Done — CleanCar, Tuesday 10am, €89." If a decision remains: the agent asks it and closes the loop.

### The Briefing Layer

A naive agent takes a request and calls. A good agent anticipates what the institution will ask and collects it upfront, so the call resolves in one attempt.

The briefing collects three types of information:

1. **Data the institution will need** — make and model for a garage, insurance number for a doctor, file number for the Ausländerbehörde. Rufwerk builds knowledge of what each type of institution typically requires.
2. **Preferences and constraints** — not just "when?" but "mornings, not Mondays, within 3 weeks." Decision rules the agent can act on autonomously.
3. **Fallback rules** — what to do if the first option doesn't work. Try another provider? Take the earliest available? Come back and ask? How far out is too far?

### Learning Over Time

Rufwerk accumulates context across interactions. After a few calls, the briefing gets shorter because Rufwerk already knows the answers: preferred times, car details, insurance numbers, threshold for acceptable wait times. By the third or fourth call, "book a clean, same as usual" is enough.

The phone is also the signup form. New callers get their first task handled without registration. After the callback, the agent offers to remember them. If they agree, a one-time code links their phone number to a profile. No app, no web form, no email required.

---

## The State Machine

The backend models every task as a five-state machine. This is not premature abstraction — it reflects the actual complexity of phone-based interactions with real institutions.

```
INTAKE → NEGOTIATING → DONE
       ↘           ↗
      AWAITING_USER
              ↓
           FAILED
```

**INTAKE**: Collecting required information. Exits to NEGOTIATING when ready, or AWAITING_USER when something is missing.

**AWAITING_USER**: Rufwerk cannot proceed without input. Named reasons (not new states):
- `missing_intake_info` — required field not collected yet
- `decision_required` — institution offered an alternative, user needs to choose
- `institution_needs_info` — receptionist asked for something not briefed
- `callback_scheduled` — institution asked to be called back at a specific time
- `consent_check` — institution refused the AI caller; escalate to user

**NEGOTIATING**: Active call(s) to the institution. Includes a retry policy:
- Voicemail: retry 3× at 15-minute intervals, then surface to user
- Busy signal: retry 5× at 5-minute intervals
- No answer: retry 3× at 30-minute intervals
- Dropped mid-conversation: retry immediately once

**DONE**: Task resolved. Subtypes: `success`, `partial`, `cancelled_by_user`, `no_action_needed`.

**FAILED**: No viable path forward. Subtypes: `consent_refused`, `institution_closed`, `task_impossible`, `user_abandoned`.

This architecture anticipates the real-world messiness of German institutions. A naively built system would succeed on the happy path and break silently on everything else.

---

## Technical Architecture

```
User (English)
     │
     ▼
[Vapi — Intake Agent]
     │  webCall / PSTN
     ▼
[Rails Backend]
  WebhookReceipt (idempotent ingestion)
  ProcessVapiWebhookJob
  HandleEndOfCallJob → Interaction (transcript, structured output)
  Task (5-state machine, Postgres)
     │
     ▼
[Vapi — Negotiator Agent]
  ElevenLabs Flash v2.5 (TTS, <300ms, native German)
  Deepgram Nova-3 (STT)
  Mistral (LLM, bilingual — both sides of the conversation)
     │
     ▼
Institution (German)
     │
     ▼
[Rufwerk callback → User (English)]
```

### Stack

| Component | Purpose |
|-----------|---------|
| **Vapi** | Voice agent orchestration, call handling (webCall for demo, PSTN for production) |
| **Mistral** | LLM for both the intake conversation (English) and the negotiation call (German) |
| **Deepgram Nova-3** | Speech-to-text |
| **ElevenLabs Flash v2.5** | Text-to-speech — sub-300ms latency, native German accent |
| **Rails 8** | Backend API, webhook ingestion, state machine, background jobs |
| **PostgreSQL** | Task state, interaction transcripts, user context (jsonb) |
| **Solid Queue** | Background job processing (no Redis dependency) |

### Why Mistral

Mistral is not cosmetic in this stack. It drives both sides of the conversation.

Most approaches to multilingual AI phone interactions use separate models (one for the user's language, one for the target language) or insert a translation layer between them. Rufwerk uses one Mistral model to understand the English briefing, hold the task context, and conduct the German negotiation — with no handoff and no translation step.

This matters because:

- **Context is preserved**: The agent carries what the user said into the German call without lossy translation. If the user said "mornings, not Mondays, within 3 weeks," that constraint lives in the model's context through the negotiation.
- **Code-switching is handled natively**: German phone conversations involve domain-specific terminology (Kassenärztliche Vereinigung, Hausverwaltung, Anmeldebestätigung) that benefits from a model with strong German training.
- **Structured outputs** from Mistral classify the negotiation outcome (appointment confirmed, alternative offered, consent refused, etc.) without a separate extraction pass.
- **Regulatory alignment**: Mistral is a European AI company. For a product that processes personal calls on behalf of EU residents under GDPR and the EU AI Act, that is an architectural decision, not a footnote.

---

## The Demo

### What We Built

A complete intake-to-negotiation loop for a car wash booking.

**Scenario**: User needs to book an interior and exterior clean for a black VW Golf at AutoWäsche Berlin. Fallback to CleanCar on Kantstrasse if AutoWäsche is booked beyond 3 weeks. Mornings only, no Mondays. Ask about specials.

**What happens**:

1. User calls the Rufwerk Vapi webCall link and briefs the intake agent in English.
2. The agent collects all booking parameters, confirms the brief, and ends the call.
3. The Rails backend receives the Vapi end-of-call webhook, ingests the transcript idempotently, and creates a Task in `NEGOTIATING` state.
4. The negotiator agent is triggered — a German native played the car wash representative.
5. The negotiator opens in German with mandatory AI disclosure, handles the conversation, applies fallback rules, and ends the call with a structured outcome.
6. The backend receives the negotiation webhook and persists the interaction.
7. Result reported back to the user in English.

The negotiator agent speaks fluent German, applies the user's constraints autonomously (fallback provider, timing preferences), and discloses its AI nature at the start of every call. The German speaker — playing the car wash rep — confirmed the conversation felt natural and the agent handled standard receptionist responses correctly.

### The Limitation (and Why It Doesn't Matter)

Getting a German phone number through Vapi, Twilio, or any major voice API provider requires business verification under German telecom law (TKG). Verification takes approximately 5 business days and requires a registered business entity. As a project built in 48 hours, this was not possible.

The demo therefore used Vapi's webCall interface (browser-based) and the negotiator call was triggered manually via Vapi's web interface rather than programmatically from the backend. A German native played the institution to demonstrate the full German conversation layer.

The fix in production is a single configuration change: register the business, provision a German number through a licensed carrier (sipgate, Telnyx, or Twilio after verification), and the outbound call triggers automatically from the backend. The backend is already written to handle this — the Vapi call initiation is the only missing step.

---

## Legal Compliance (by Design)

German law and EU regulation create real constraints for any AI phone agent. We designed around them from day one — not as a legal exercise, but because the product cannot work if institutions refuse the call or if the legal framework invalidates the interaction.

### Section 201 StGB — All-Party Consent

Germany is an all-party consent jurisdiction. Real-time AI processing of a phone call is legally equivalent to recording under German law. The person being called must actively consent before the conversation continues.

Every Rufwerk outbound call opens with:

> *"Hallo! Ich rufe im Auftrag von [Name] an — Telefonate auf Deutsch sind für sie noch eine Herausforderung, deshalb bin ich als ihr digitaler Assistent von Rufwerk für sie da. Darf ich kurz erklären, worum es geht?"*

"I'm calling on behalf of [Name] — phone calls in German are still a challenge for her, which is why I'm here as her digital assistant from Rufwerk. May I briefly explain what it's about?"

If consent is refused, the call ends. The task transitions to `AWAITING_USER(consent_check)`. The user is informed and can decide how to proceed.

### EU AI Act Article 50 — AI Disclosure

Mandatory from August 2026. Every AI system interacting with humans must disclose its AI nature clearly at the first interaction. The opening script satisfies this requirement. The phrase "digitaler Assistent" is legally equivalent to "KI" while being warmer and less clinical.

Synthetic audio must also be marked in machine-readable format (Article 50(2)). ElevenLabs provides watermarking compatible with this requirement.

### Why This Is a Moat

Competitors building in this space in 2026 will retrofit compliance. We designed around it. The EU AI Act comes into full enforcement in August 2026. The consent-rate data — which disclosure script gets accepted, by which type of institution, in which context — accumulates with every call. That data is not available to a new entrant.

---

## The Data Flywheel

Every call produces a full transcript. Every transcript is a signal.

What phrasing gets consent from Arztpraxen? What do Hausverwaltungen respond to? What institutions reliably pick up on the first call? What do receptionists say when they're stalling? What is the actual vocabulary used when a landlord says no?

This knowledge accumulates in the backend with every interaction. It feeds better briefing templates, better negotiation scripts, better fallback rules. The agent that handles the hundredth car wash booking is meaningfully better than the one that handled the first — not because the underlying model changed, but because the system knows more about how those calls actually go.

Combined with per-user context (preferences, constraints, frequently used institutions, file numbers), the product compounds in value in a way that a generic AI assistant cannot.

---

## Vision

Germany is the entry point because the problem is most acute here. The system is phone-dependent, German-only, and assumes fluency. The population affected is large and highly motivated to pay. The regulatory environment is the most demanding in Europe — which means a product that works here works anywhere.

But the underlying problem is not German. It is the gap between how institutions are built (for a default citizen who speaks the language, knows the process, and can navigate the system) and the reality of who actually needs to reach them.

Voice is where the gap is sharpest. Phone calls have no visual cues, no time to look things up, no option to use a dictionary or translator mid-sentence. That's why we started here.

The middle layer grows from there. Email, portals, booking systems, written correspondence — any channel through which business gets done across a language barrier. Any language, not just German. Any country with a similar gap between institutions and residents.

Rufwerk is the interface layer between people and institutions. Phone calls in Germany are where we prove the model.

---

## Team

**Harsh** and **Kedar** — colleagues and friends for sixteen years, both living and navigating German bureaucracy in Germany.

Built at the Mistral AI Worldwide Hackathon 2026, February 28 – March 1.

---

## What's Next

The #1 unknown is consent acceptance rate. Will German businesses consent to an AI caller at scale? We believe the answer is yes — the opening script is designed to normalize rather than alarm, and German receptionists respond well to directness and efficiency. But we don't have data.

The validation sprint:

1. Call 20 German businesses across three verticals (Arztpraxen, Hausverwaltungen, Versicherungen) with the current disclosure script.
2. Measure acceptance rate. Target: >60%.
3. If <60%: identify the failure pattern and test alternative scripts before building further.
4. If >60%: proceed to limited beta with a real German phone number.

This is not post-hackathon ideation. This is the specific test that tells us whether the product has a structural problem or a path to launch. We are buying data, not building features.

---

## Repository Structure

```
rufwerk-web/
├── app/
│   ├── controllers/webhooks/vapi_controller.rb
│   ├── models/
│   │   ├── task.rb
│   │   ├── interaction.rb
│   │   └── webhook_receipt.rb
│   ├── jobs/
│   │   ├── process_vapi_webhook_job.rb
│   │   ├── handle_end_of_call_job.rb
│   │   ├── fetch_structured_output_job.rb
│   │   ├── advance_task_from_interaction_job.rb
│   │   ├── start_negotiation_call_job.rb
│   │   └── start_user_callback_job.rb
│   └── services/
│       ├── vapi/client.rb
│       ├── vapi/settings.rb
│       └── task_policies/completeness.rb
├── docs/
│   ├── rufwerk_spec.md
│   └── structured-outputs-migration.md
├── config/
│   ├── routes.rb
│   └── vapi.yml
└── db/
    └── schema.rb
```

---

## Running Locally

```bash
# Dependencies
bundle install

# Database
bin/rails db:prepare

# Environment (minimum)
export VAPI_API_KEY=...
export VAPI_NEGOTIATOR_ASSISTANT_ID=...
export VAPI_CALLBACK_ASSISTANT_ID=...
# Optional: VAPI_WEBHOOK_SECRET, VAPI_PHONE_NUMBER_ID

# Server
bin/rails server

# Webhook endpoint
POST /webhooks/vapi
```

Required environment variables: `VAPI_WEBHOOK_SECRET`, `DATABASE_URL`.
Required for Vapi call creation: `VAPI_API_KEY`, `VAPI_NEGOTIATOR_ASSISTANT_ID`, `VAPI_CALLBACK_ASSISTANT_ID`.
Optional: `VAPI_WEBHOOK_SECRET`, `VAPI_PHONE_NUMBER_ID`.
