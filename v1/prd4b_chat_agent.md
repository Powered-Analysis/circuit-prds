# Circuit v1 — PRD 4b: Chat Agent

#### tl;dr

The chat agent is the Phase 3 follow-up handler in Circuit's three-phase interaction model. After the critique report is delivered, the chat agent answers user questions about the findings using retained session context: the context reviewer's full output from the dispatcher's in-memory copy (its *sole* source of submission context — it never sees the raw input; `context_log` is write-only in v1, with no fallback read path), the 7 critique reviewer reasoning summaries from `reviewer_log`, and the assembled report — the report-level fields from `critique_log` plus the per-reviewer findings from `reviewer_log`. It does not produce new analysis, re-invoke reviewers, or accept new submissions — it is a conversational explainer scoped to the critique just delivered. The chat agent runs on **Claude Sonnet 4.6** (lighter and cheaper than the critique reviewers' model — an explainer over precomputed reasoning summaries doesn't need a top-tier reasoning model) with **1-hour prompt-cache TTL** on its session-context prefix. **There is no idle timeout**: a session lasts as long as the user keeps the app open and the Machine is running. Server-side, a session ends exactly when its SSE channel closes — because the user leaves/closes the app, because the client closes the prior session's stream when starting a new submission (a PRD 10 responsibility), or because the Machine restarts (deploy/crash/maintenance). v1 does not rehydrate from Postgres after a restart; v2 may.

------
#### Goals

##### Business Goals

* Provide meaningful post-report interaction that increases the perceived value of each Circuit submission without additional reviewer API costs.
* Guide the user to generate useful and informative follow-up through pre-populated prompt starters (see **Chat Starters** in Functional Requirements)
* Keep follow-up token spend bounded and predictable — chat uses cached context, not fresh reviewer calls.
* Generate `chat_log` data that reveals common follow-up patterns and points to where the report itself could be improved.
* Establish a clean architectural boundary: a single component owns all post-report user interaction.

##### User Goals

* Ask clarifying questions about any finding and get answers grounded in the user's specific submission.
* Get a plain-English elaboration on a severity rating, explanation, or next-step prompt without leaving Circuit.
* Receive a clear, helpful redirect on out-of-scope questions instead of a hallucinated or misleading answer.
* The follow-up experience feels conversational and low-friction — no special syntax, no category selection, just a text input.

##### Non-Goals

* No new primary analysis or fresh conclusions about the user's data.
* No reviewer re-invocation — for a revised critique the user must submit a new analysis.
* No new submissions, file uploads, or modified analysis text during follow-up.
* No web access or arbitrary tool calls. The chat agent gets **exactly one** read-only retrieval tool — `get_reviewer_thinking(category)` — scoped to the current session's `request_id` and the seven reviewer categories; it reads only `reviewer_log.thinking_summary`. No arbitrary SQL, no other tables, no cross-session access, no writes. Beyond this one tool and the Postgres reads for session context, all tool use remains out of scope.
* No access to the raw user submission — the context reviewer's structured output is the chat agent's only window into what was submitted.
* No cross-session memory or persisted state beyond `chat_log` rows.

-----
#### User Stories

**User**

* As a user, I want to ask "Why was this flagged as standard instead of critical?" and get an explanation specific to my analysis, so I can calibrate my response.
* As a user, I want to ask "Can you explain the DGP finding in simpler terms?" and get a plain-English answer with no statistical training required.
* As a user, I want to ask "What should I tell my VP about this analysis?" and get a suggested framing for stakeholder communication — including when the verdict is Walk Away and I have to explain why we're abandoning the analysis (the "How do I communicate about this result?" starter covers this directly).
* As a user, I want to ask about a category with no findings and get the reviewer's reasoning, not just "nothing was found."
* As a user who asks an out-of-scope question (e.g., "Re-run with different assumptions"), I want a clear redirect that tells me what to do instead.

**Circuit developer / evaluator**

* As a developer, I want `chat_log` entries to surface common follow-up patterns so I can improve report explanations.
* As a developer, I want per-session token usage tracked so I can monitor cost.
* As an evaluator, I want to assess response relevance against reviewer reasoning summaries to validate the agent is grounding its answers.

-----
#### Functional Requirements

* **Session Context Loading** (Priority: P0)
  * Submission context: read the context reviewer's full output (analysis_domain, analysis_type, extracted_context, reasoning_summary) from the dispatcher's in-memory copy. This is the chat agent's *only* window into the submission. There is no `context_log` fallback read path in v1 — session context is in-memory only, an accepted v1 trade: when the session is gone (restart), the UI shows the session-expired state (PRD 10) rather than reconstructing from the DB. `context_log` is a write-only analytics/audit record in v1; v2 rehydration may add a read path.
  * Critique reviewer reasoning summaries: read `reviewer_log.reasoning_summary` for all rows matching the current `request_id`. For `no_findings` reviewers, the reasoning summary explains why nothing was flagged. For failed/timed-out reviewers, the reasoning summary is null — chat agent acknowledges the category was unavailable if asked. Reasoning summaries are loaded eagerly at session start and stay in the cached session-context prefix (see **Thinking-Summary Retrieval** — it is *thinking* summaries that load on demand).
  * Assembled report: there is no `final_report` blob (dropped per XC-1). The chat agent reads the report-level fields from `critique_log` (verdict, status, finding counts by severity, highest severity, timing/metadata) plus the per-reviewer findings from `reviewer_log` — the same assembly the user sees, including any categories dropped for schema errors or timeouts. Reading the assembled report (not raw reviewer returns in isolation) is what guarantees the agent and the user are looking at the same artifact.
* **Thinking-Summary Retrieval** (Priority: P1)
  * Reasoning summaries stay in the cached session-context prefix (loaded per **Session Context Loading**). **Thinking summaries load on demand**: the agent calls the scoped `get_reviewer_thinking(category)` tool only when a user asks *how* a conclusion was reached, keeping the large thinking-summary text out of the cached prefix. The tool reads only `reviewer_log.thinking_summary`, only for the current session's `request_id`, only for one of the seven reviewer categories (see Non-Goals for the scope contract).
  * When invoked, a user turn becomes a short tool loop (call → `tool_result` → final answer) — still **one conversational turn** to the user.
  * **Terminology.** A *reasoning summary* is the reviewer's **conclusion** — what it checked and why it decided as it did — and is what the agent uses by default. A *thinking summary* is a **summarized** account of the model's **reasoning process** (Opus exposes no verbatim chain of thought in v1); the agent pulls one only when a user asks how a conclusion was reached.
* **Chat Starters** (Priority: P0)
  * After delivering the critique report, display two static starter prompts as clickable chips above the chat input:
    1. "Where should I focus first?"
    2. "How do I communicate about this result?"
  * Both starters are result-level on purpose, and neither requires a "which finding?" clarifying turn. Starter 1 asks the agent to prioritize across the report's findings — which to address first and why — the judgment the agent adds over the deterministic severity sort. Starter 2 covers communicating the overall outcome to stakeholders — most importantly a **Walk Away** verdict, which does not ship with a pre-generated stakeholder statement (PRD 3). It is always available, not a Walk-Away-only affordance; the agent may ask whether the user means the whole result or a specific finding.
  * **Per-finding entry point** — the "Chat about this finding" button on each finding card (PRD 10 owns the control) auto-submits a templated prompt of the form: *"Explain this finding — [category] ([severity]): [title]. Include concrete remediation steps in your response."* The injected prompt carries the finding's category, severity, and reviewer-generated title (PRD 3) — the title is the finding's unique handle when a category + severity pair repeats, and is enough for the agent, which already grounds on the full report, to anchor the exact finding — rather than pasting the card's full evidence/explanation/next-step content.
  * There is no verdict-explanation starter: the verdict is deterministic (PRD 3) and the report summary explains it with templated subtext (PRD 10) — a chat round-trip to restate a fixed rule adds latency and undermines trust in its determinism. If a user asks anyway, the agent answers from the report context like any other question.
  * Clicking a starter populates and auto-submits the prompt.
  * Starters collapse after the first user message.
  * Logged to `chat_log` with `role = starter` for analytics — starter chips and "Chat about this finding" submissions alike (both are canned user turns).
* **Response Generation** (Priority: P0)
  * Each user turn triggers a Claude Sonnet 4.6 API call — occasionally a short tool loop when a thinking summary is fetched (see **Thinking-Summary Retrieval**). The request is ordered as a **stable cacheable prefix** — system prompt, then the session context block (context reviewer output + the 7 critique reviewer reasoning summaries + the assembled report: `critique_log` report-level fields + `reviewer_log` findings) — followed by the **volatile suffix**: prior `chat_log` turns for multi-turn coherence, then the new user message. The `cache_control` breakpoint sits at the end of the session context block; nothing volatile (timestamps, IDs, per-turn content) may appear before it, or the cache is invalidated. See **Prompt Caching**.
  * Answers must be grounded in the session context. Never fabricate findings, severity ratings, or issues reviewers didn't identify.
  * Plain English appropriate for VP/Director-level users — no jargon, no statistical notation, no code.
  * When referencing a finding, identify it by category and severity so the user can locate it.
  * For categories with no findings: explain the reviewer's reasoning rather than saying "nothing was found."
  * For inconclusive categories (`reviewer_log.status = inconclusive`, PRD 9): say plainly that the category could not be assessed for lack of information, and point the user to what the raw data would settle (ties to PRD 6's limitation framing). Do not suggest resubmitting the same input — it won't change the outcome.
  * For failed/timed-out categories: acknowledge unavailability; suggest resubmission if the user wants that category reviewed.
  * When a user asks for help resolving findings, the agent may connect related findings across reviewers into a single coherent recommendation rather than addressing each in isolation — reviewers can surface the same underlying issue, and joining the dots is more useful than a siloed per-finding fix.
  * Concise (2–5 sentences) for straightforward clarifications; longer only when explicitly asked.
  * Responses stream token-by-token via SSE, consistent with report delivery (technical requirement; rendering owned by PRD 10). Chat uses **Stream B** of the SSE Event Contract (Technical Architecture Spec, the authoritative source — XC-6): a persistent `GET /api/sessions/{session_id}/stream` channel carries `delta` token chunks and a terminal `message_complete` event per turn (the latter identifies the completed turn's `chat_log` row); user turns are sent via `POST /api/sessions/{session_id}/messages`. The persistent channel's close is the session-eviction trigger (see Session Lifecycle).
* **Scope Boundaries and Redirects** (Priority: P0)
  * Out-of-scope categories: new analysis requests, re-run requests, new submission requests, unrelated questions, requests to generate analysis or write reports.
  * Redirect with a brief one-sentence reason. v1 may stop there — extended "constructive next step" wording is optional (NB indicated comfort with just stating it's out of scope).
  * No excessive apology. Brief and direct.
* **Turn-Level Logging** (Priority: P0)
  * Every turn writes to `chat_log` synchronously with delivery. User rows: role=user — or `starter` when the turn came from a starter chip (see Chat Starters) — content, created_at. Assistant rows: role=assistant, content, cache_read_tokens, cache_write_tokens, created_at. `turn_index` is sequential and zero-indexed.
* **Start a New Chat** (Priority: P1)
  * The user can start a new chat at any point in a live session (PRD 10 owns the control): the conversation history is discarded and the next turn begins a fresh conversation grounded in the same report context; the starter chips reappear.
  * Prior chats are not preserved for the user — earlier turns are no longer accessible in the UI once a new chat starts. Turn rows already written to `chat_log` remain logged (PRD 9).
  * **No per-message response feedback** — voting is for findings only (PRD 3, Q3-2); assistant messages carry no thumbs control (decided on PR circuit#116, superseding the earlier Q4b-5 direction).
* **Session Lifecycle** (Priority: P0)
  * **No idle timeout.** A session stays alive as long as the user keeps the app open and the Machine is running. There is no inactivity timer disabling follow-up.
  * **Session ends on** one of: the user closing or navigating away from the app (its SSE connection closes), the user starting a new submission (the client closes the prior session's SSE channel before opening the new one — PRD 10 owns this), or a Machine restart (deploy/crash/maintenance). Eviction is implemented once, server-side, keyed to SSE channel close on every close path; all three end states funnel through it (a restart trivially so). On any of these, in-memory context is evicted.
  * Connection liveness is tracked over a **persistent SSE channel** (the v1 decision), with a transport-level heartbeat that detects dead connections (e.g., a sleeping laptop or dropped network) and evicts their session state — connection hygiene to prevent memory leaks, not a user-facing timeout.
  * **Attachments are not subject to any per-submission cleanup.** The chat agent never reads attachments, but v1 has no per-attachment opt-out or background deletion sweep — uploaded files persist under the standard 90-day retention policy (PRD 9). A user who does not want their attachments stored requests full data deletion (PRD 9, Q9-1/Q9-2); there is no granular attachment-only deletion path.
  * Report stays visible (recoverable as the pre-rendered HTML page in Supabase Storage keyed by `request_id`, XC-10) and copyable/exportable (PRD 3) regardless of session state. After a Machine restart, the UI shows a session-expired message on the user's next interaction (PRD 10); no advance warning is needed since there is no scheduled expiry.
* **Prompt Caching** (Priority: P1)
  * System prompt + session context block form the stable cacheable prefix; the `cache_control` breakpoint is placed on the last block of that prefix (the session context block). The prefix is byte-stable for the whole session, so any change before the breakpoint must be avoided (no interpolated timestamps, request IDs, or per-turn content in the system prompt or context block).
  * **1-hour cache TTL** (not the 5-minute default). Rationale: with no idle timeout, a user can read a finding and return with a follow-up many minutes later. A 1-hour TTL keeps the prefix warm across those gaps, so the returning turn is a **cache read** (~0.1× input cost) rather than a fresh **cache write**. The 1-hour TTL costs 2× base input on the write (vs 1.25× for 5-minute) but pays for itself within a few turns and eliminates repeated re-writes across idle gaps — the right trade for a conversational explainer. This is the idle-cost mitigation in place of a session timeout.
  * Cache write on the first turn; cache reads on subsequent turns reduce input token cost. Track via `chat_log.cache_read_tokens` and `cache_write_tokens`.

-----
#### User Experience

**Entry Point & First-Time Experience**

The follow-up input appears alongside the critique report after delivery — in the sticky chat column on desktop, below the report on narrow screens (PRD 10 owns the layout) — labeled "Ask about this review" (not "Ask anything"). All users see starter prompts. No separate onboarding — labeling makes the purpose self-evident.

**Core Experience**

* **Step 1: Read report, form a question.** Follow-up input is visible, active, free-form text. No category selector or special syntax.
* **Step 2: Submit and respond.** Target median <3s to first streamed token (SSE streaming is a P0 requirement — see Response Generation). Response renders inline below the question in a conversational thread. References findings by category and severity when relevant.
* **Step 3: Multi-turn.** Chat agent remembers prior turns. Thread grows downward; the report stays visible above.
* **Step 4: End.** No explicit end action and no idle timeout — the user navigates away or starts a new submission. If the Machine restarts while the user is away, the user sees the session-expired message on return.

**Edge Cases**

* **Machine restart while composing** — if the Machine restarts (deploy/crash) mid-compose, a session-expired status message appears on the next send attempt so the user is never left with a silent failure. Typed text not preserved in v1.
* **Very long conversations** — no hard turn limit and no idle timeout; length is bounded only by context-window pressure (handled below) and the user staying in the session.
* **Rapid successive questions** — PRD 10 should disable the input while a response is streaming.
* **Empty/trivial messages** — respond by asking for clarification, not erroring.
* **Non-English follow-up** — respond in English, note Circuit operates in English only.
* **All reviewers failed** — if not a single critique reviewer finishes, no report is returned and the chat agent is **not activated**. The user gets a deterministic "review failed" message, set up as part of the report build (not handled by the chat agent).
* **Context window pressure on very long conversations** — acknowledge the limit, don't silently truncate.
* **Machine restart** — in-memory context is lost; v1 shows session-expired rather than reconstructing from the DB. This is the only routine session-loss event now that there is no idle timeout, and it is rare.

-----
#### Technical Considerations

* Implemented as a stateful conversational handler in the Fly.io backend process. NOT a reviewer — does not conform to the reviewer interface and is not dispatched by reviewer dispatch logic. The backend routes follow-up messages to it based on the active session's `request_id`.
* Responses stream via SSE, consistent with report delivery.
* The system prompt must (a) define the role as explainer-only, (b) draw a hard line on scope, (c) specify plain-English style for VP/Director users, (d) instruct grounding — "I don't have information about that" beats speculation.
* Hallucination is the primary risk; the system prompt must aggressively ground the model in the provided context.
* **Model choice — Sonnet 4.6, not the reviewers' model.** The chat agent is an explainer grounded in already-computed reasoning summaries; it does not need a top-tier reasoning model. Running it on Sonnet 4.6 cuts per-turn cost substantially versus an Opus-tier model while keeping plain-English quality more than adequate for VP/Director users. The critique reviewers' model is a separate decision (PRD 4 Outstanding Questions).
* **Prompt caching is the primary cost lever** (expected prefix size 8–15K tokens). With the 1-hour TTL, virtually all real return gaps land inside the window, so idle resumptions are cache reads (~0.1× input), not re-writes. A timeout was considered and rejected for this: the cache TTL is fixed regardless of session policy, so a timeout would not preserve the cache — it would only deny the user the (cheap, cached) follow-up. The only residual idle cost is a single cache re-write if a user returns after more than an hour, which is minor and bounded.
* No additional PII created beyond `chat_log` rows. Users may share sensitive context in questions — this is one reason `chat_log.content` is permanently nulled (not anonymized) at the 90-day scrub per PRD 9; only non-identifying per-turn metadata (turn/role/cache-token counts) survives.
* Container restart loses in-memory context. v2 may reconstruct from DB; v1 accepts session loss.

-----
#### Integration Points

* **PRD 4 (Async Dispatch)** — defines the three-phase model and the session lifecycle (no idle timeout; server-side eviction keyed to SSE connection close — covering the user leaving, the client-side close on a new submission, and Machine restart). Chat agent is Phase 3; backend routes follow-up directly to it based on `request_id`.
* **PRD 4a (Context Reviewer)** — produces the sole submission context the chat agent reads.
* **PRD 3 (Report Output)** — defines the per-finding schema the chat agent must understand to reference findings accurately.
* **PRD 9 (Data Logging & Privacy)** — defines `chat_log` schema, write timing, 90-day retention. Defines the storage tables read at session start: `reviewer_log` and `critique_log` (`context_log` is written by PRD 4a but, in v1, read only from the dispatcher's in-memory copy — it is a write-only record here, with no fallback read path). Chat agent never reads the raw submission text (`submission_text.input_text`).
* **PRD 10 (Web UI)** — owns the follow-up input, conversation thread, session-expired state, streaming display, and closing the prior session's SSE channel when the user starts a new submission.
* **PRD 1 (Auth & Access Control)** — chat session tied to the authenticated session.
* **Anthropic API** — single Claude Sonnet 4.6 call per turn, with prompt caching (1-hour TTL) enabled on the static system-prompt + session-context prefix.

---
#### Outstanding Questions

* **System prompt design** — needs drafting and testing across in-scope clarifications, out-of-scope redirects, no-findings explanations, and failed-reviewer acknowledgments. Fine-tuning will likely come from in-prompt examples (NB raised).
* **Thinking-summary gating spike** — confirm Opus `thinking: {display: "summarized"}` returns substantive summaries (a real account of the reasoning process, not a thin restatement of the conclusion) before the `get_reviewer_thinking` tool ships; if the summaries are not substantive, defer the feature.
* **Grounding validation** — zero fabricated findings in test sessions before launch.
* **Multi-turn coherence** — test 5–10 turn conversations for consistency.
* **Response length guidelines** — when is 2–3 sentences right vs. a longer explanation?
