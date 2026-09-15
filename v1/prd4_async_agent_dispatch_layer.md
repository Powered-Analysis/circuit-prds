# Circuit v1 — PRD 4: Async Agent Dispatch Layer

#### tl;dr

PRD 4 defines Circuit v1's async dispatch engine: a Python-native dispatcher that runs in the Fly.io request handler process, fans validated input out to a context reviewer and then to seven critique reviewer functions in parallel, persists per-reviewer results immediately, and assembles a final aggregated report. The architecture treats each reviewer as an opaque async function behind a stable interface, so v2/v3 can swap in sandbox-based, rules-based, or external-API reviewers without re-architecting the dispatcher.

------
#### Goals

##### Business Goals

* Implement a cost-efficient dispatch engine with concurrent reviewer evaluation and ≥95% reviewer return rate.
* Enable v2/v3 reviewer additions (code execution, rules engines, external APIs) without architectural overhaul — reviewers are opaque async functions behind a stable interface.
* Deliver 100% schema compliance in aggregated findings for downstream consumption, evaluation, and analytics.
* Persist per-reviewer results individually to support SQL-based evaluation (PRD 7), per-reviewer cost monitoring, and v2 hybrid reviewer schemas without migration.

##### User Goals

* See reviewer progress as a live progress bar that increments as each reviewer completes, so the user never wonders if the system has stalled.
* Get clear, session-aware answers to follow-up questions, grounded in the critique just received.
* Experience zero configuration — no reviewer selection, tuning, or routing decisions.
* When a follow-up is out of scope, get an actionable redirect rather than a generic refusal.

##### Non-Goals

* No per-reviewer interactive follow-up or iterative re-evaluation of revised analyses in v1 — chat agent only.
* No user-injected code execution. (A reviewer may run code internally — e.g., sanity-checking a reported CI against SD and sample size — but Circuit does not accept code blocks from users.)

-----
#### User Stories

* As a user, I want to see a progress bar as Circuit processes my submission, so I'm not staring at a blank loading screen.
* As a user, I want my report even if one of the checks fails or times out, so a single hiccup doesn't cost me the entire review.
* As a user, I want the system to give up on a stuck check rather than hang forever, so a hung reviewer never leaves me on an endless loading screen.
- As a developer, I want each reviewer's result persisted as its own row, so I can run per-reviewer SQL evaluations (PRD 7) and cost monitoring without unpacking a wide aggregate row.
- As a developer, I want to swap a reviewer's implementation (LLM → sandbox → rules engine → external API) without touching the dispatcher, streaming, aggregation, or logging, so v2/v3 reviewers drop in behind the stable interface.

-----
#### Functional Requirements

* **Dispatcher Core** (Priority: P0)
  * On receipt of a validated input (PRD 2), write a `submissions` row capturing user_id, submitted_at, and the other metadata fields per PRD 9's `submissions` schema, and write the pasted text to a `submission_text` row (Q9-8). There is no `input_token_count` column or on-receipt tokenizer step (Q4-3) — Gate-1 size enforcement is by character count + file bytes (PRD 2). The authoritative per-reviewer model is recorded on `reviewer_log.reviewer_backend` / `context_log.reviewer_backend` (XC-4 / Q4-4), since model identity belongs at the reviewer level even though all reviewers share one model in v1; `submissions.model_version` holds the submission-level default. Also capture a `capture_source` field (`web_form` | `extension`) per PRD 2 so submissions are attributable to their entry path (schema in PRD 9).
  * Reviewers are opaque async functions satisfying `async def review(input: ValidatedInput) -> ReviewerResult`. In v1 every implementation is a direct Anthropic API call on **Opus** at a configurable effort — the 7 critique reviewers run at `reviewer_effort` and the context reviewer at `context_reviewer_effort`, both v1 default `medium` — all reviewers run on the same model, recorded per-reviewer via `reviewer_backend` (XC-4 / Q4-4), and the dispatcher does not care about reviewer internals.
* **Phase 1 — Context Reviewer** (Priority: P0)
  * Send validated input to the context reviewer (PRD 4a) to confirm reviewability and perform one-time extraction (e.g., PDF parsing).
  * On accept, the context reviewer returns extracted context (domain, analysis type, structured context) directly to the dispatcher. The dispatcher holds it in memory for the submission's lifetime and writes a write-only audit copy to `context_log` (no fallback read path in v1).
  * On reject, return a structured rejection with plain-English explanation; no critique reviewers are invoked.
* **Phase 2 — Critique Reviewer Fan-Out** (Priority: P0)
  * Fan out concurrently to all 7 critique reviewers (one per error category: Measurement, DGP (Data Generating Process), Causality, Size and Variance, Missing Data, Outliers, Data Visualization).
  * Each reviewer receives the context reviewer's **one-time extraction** (the attachment content parsed once and the pasted text, held in the dispatcher's in-memory copy — not raw attachments re-read per reviewer) plus the context reviewer's **structured fields only** (`analysis_domain`, `analysis_type`, `extracted_context`) as user-prompt context, handed off from the dispatcher's in-memory copy (not re-read from the database) and **not** the context reviewer's `reasoning_summary`. Holding a single extraction in memory rather than re-handing each reviewer the raw attachment keeps inputs deterministic and uniform across reviewers — eight independent extractions of the same file would not be. The **Data Visualization reviewer additionally** receives the figure image bytes (the dispatcher fetches them from Storage and passes raw bytes, per PRD 6).
  * Persist each result to `reviewer_log` the moment it lands — before aggregation. Per-reviewer latency target: <1 second from reviewer completion to row write.
  * Create the `critique_log` row at fan-out time with `status = in_progress`; update it when aggregation completes. (The UI progress bar is driven by per-reviewer SSE events as each reviewer completes — see Streaming below — not by this `status` field, which only tracks the submission's lifecycle state.)
* **Phase 3 — Aggregation and Chat Handoff** (Priority: P0)
  * After all critique reviewers complete or time out, aggregate results: write the report-level fields (verdict, finding_count, highest_severity, timing) to `critique_log`, and persist the assembled user-facing report as a pre-rendered HTML page to Supabase Storage keyed by the hashed `request_id` (the durable, recoverable artifact — see PRD 9 / report recovery). There is no `final_report` JSONB blob; the report is assembled from the seven `reviewer_log` rows plus `critique_log`'s report-level fields. (Division of labor: `reviewer_log` holds one row *per reviewer* per submission — raw per-reviewer findings and reasoning, written the moment each reviewer returns; `critique_log` holds one row *per submission* — lifecycle status plus report-level data only, no final-report blob.)
  * If **not a single critique reviewer finishes successfully**, the dispatcher does **not** return an empty report and does **not** activate the chat agent. It deterministically builds a "review failed" message instead (no chat session, no empty findings set).
  * Derive the report-level verdict deterministically from the aggregated findings — there is no separate verdict agent. **Walk Away** is set when any finding is both `severity = critical` and `not_fixable = true`; otherwise the verdict is **Needs Revision** when at least one Critical finding is present (necessarily fixable at that point) and **Good to Go** (stored enum `good_to_go`) otherwise — Standard findings never move the verdict (the full rule is settled in PRD 3). The reviewer-emitted `not_fixable` flag is the only input that distinguishes a fatal analysis from a merely serious one, so the dispatcher does not attempt its own unfixability judgment. (This derivation may instead run at render time; the inputs and rule are identical either way.)
  * Hand off to the chat agent (PRD 4b). The chat agent's *sole* sources of context are the stored context reviewer output and the 7 critique reviewer reasoning summaries. It never sees raw input and never re-invokes a reviewer. The dispatcher and chat agent are sibling `asyncio` route handlers in the same application — not nested functions, not separate services. "Handoff" means the dispatcher writes the context and reviewer reasoning summaries into a shared in-memory dictionary keyed by session ID (assigned at submission time and held in the user's browser). The chat handler reads from that dictionary entry when follow-up messages arrive. No database read, no copying — just a dictionary lookup. The chat agent may additionally issue a **bounded, single-tool Postgres retrieval loop** to fetch a reviewer's `thinking_summary` on demand (`get_reviewer_thinking(category)`, scoped to the session's `request_id` and the seven categories; PRD 4b). It still never re-invokes a reviewer, produces no new analysis, and accepts no new submissions.
* **Structured Output Contract** (Priority: P0)
  * Every reviewer returns its result via the Anthropic API's native **structured outputs** (`output_config.format` + a per-reviewer JSON schema), which guarantees schema-conforming JSON — no tool call required. The schema includes a required, non-empty `reasoning_summary` field the reviewer writes to record how it reasoned to its findings; the dispatcher persists it to `reviewer_log.reasoning_summary`. (Opus 4.7/4.8 does not expose a verbatim thinking block, so v1 captures reasoning via this emitted field rather than from the API response.) Reviewers also request **summarized thinking** (`thinking: {display: "summarized"}`); the dispatcher persists the returned **thinking summary** to `reviewer_log.thinking_summary` — a summarized reasoning process, distinct from the conclusion-level `reasoning_summary`. Reviewers still run with **adaptive thinking** at the configurable reviewer effort (v1 default `medium`, per PRD 3) purely as a reasoning aid. An empty `reasoning_summary` is a Pydantic validation failure handled by the standard single-retry path below.
  * The dispatcher validates every result against a Pydantic model (`ReviewerResult`) as a semantic layer: structured outputs guarantees *structure*, Pydantic enforces *values* (e.g., enum membership, severity within the PRD 3 taxonomy). The uniform reviewer interface is enforced here, at the Python boundary — not by the LLM output mechanism — so v2/v3 sandbox/rules reviewers conform without using an LLM at all.
  * On API error (5xx/timeout), `stop_reason: refusal`, or Pydantic validation failure, the dispatcher performs a single immediate retry. An `api_error`/`schema_error` retry repeats the call at the normal effort; the retry after a **timeout** runs at the reduced `reviewer_fallback_effort` (v1 default `low`) — repeating the identical call that just timed out almost always times out again, and a cheaper pass returns a thinner lane instead of an unavailable one. A success on that reduced-effort path stamps `reviewer_backend` as `<model>-fallback-<effort>` and notes the degradation in `error_detail`, so the log row shows the lane ran degraded. The **initial failure reason** (the failure state that triggered the retry) is recorded in the database (`reviewer_log.error_detail`) with the retry. On second failure the row is logged with the status of the **final attempt's failure type** — `timeout`, `schema_error` (malformed output, empty `reasoning_summary`, Pydantic validation failure), or `api_error` (API error, refusal, connection failure) — and the category is marked unavailable in the report. Collapsing every double failure into `api_error` is specifically wrong: it would blur PRD 11's all-`api_error` credential/model-version failure signature and defeat PRD 7's `schema_error` analytics.
* **Failure Isolation** (Priority: P0)
  * Reviewer timeout: 120 seconds per reviewer attempt (tunable via `reviewer_timeout_seconds`) — enough headroom for an adaptive-thinking pass at the default `medium` effort; the p95 <60s figure in PRDs 5/6 is a latency *target*, not this cutoff. If reviewers routinely approach the limit, the remedy is to bound the reasoning (cap the adaptive-thinking budget — reviewers are single-turn structured-output calls, so there is no turn count to limit), not to raise the timeout. A first-attempt timeout gets its single retry at `reviewer_fallback_effort` (v1 default `low`); categories that time out on both attempts are marked unavailable; aggregation continues with remaining results.
  * Malformed output: logged as `schema_error` on `reviewer_log`; category skipped in final report; other reviewers unaffected.
  * Single-reviewer failures must never block report delivery.
* **Streaming** (Priority: P1)
  * As each reviewer completes, an SSE event increments a frontend progress bar (one bar of eight: context reviewer + 7 critique reviewers, each ~12.5%). The dispatcher emits this as the `progress` event on Stream A (the `POST /api/submissions` SSE response); aggregation ends with the terminal `report` event (or `context_rejected` / `review_failed` / `error`).
  * Findings themselves are delivered as a single payload at the end of aggregation, not streamed per-reviewer — carried on the terminal `report` event. The full SSE event/payload contract (event names, payloads, terminal events, and the streaming→report transition) is the **SSE Event Contract** in the Technical Architecture Spec (Streaming Architecture), the authoritative source (XC-6).

-----
#### User Experience

**Entry Point & First-Time Experience**

The user submits an analysis; the dispatcher takes over with no additional configuration. First-time users see an onboarding explanation of the streaming/report experience (owned by PRD 10).

**Core Experience**

* **Step 1: Submission.** UI transitions to a loading state with a streaming progress indicator.
* **Step 2: Streaming progress.** Progress bar advances by ~12.5 percentage points as the context reviewer and then each critique reviewer completes. The UI does not name the running agents — just that the process is underway. Context output is internal; only the accept/reject decision surfaces if Phase 1 rejects.
* **Step 3: Report delivery.** When all reviewers complete or time out, the full report renders.
* **Step 4: Follow-up.** The chat agent answers follow-up questions using stored summaries and context, or surfaces a plain-English redirect with a suggested resubmission prompt when out of scope.

**Edge Cases**

* **Reviewer timeout** — retried once like any other reviewer failure, with the retry running at the reduced `reviewer_fallback_effort`; a category that times out on both attempts is marked unavailable and the report continues with remaining findings.
* **Malformed reviewer output** — logged as schema violation; category skipped; UI not blocked.
* **Malformed/refused return** — native structured outputs makes structural failure rare; the residual modes are API refusal or semantic validation failure. One immediate retry; on second failure, marked unavailable. Validation-failure rates above ~5% per reviewer signal a prompt or schema problem (PRDs 5/6).
* **Session end** — there is **no idle timeout**. A session persists as long as the user keeps the app open and the Machine is running. The dispatcher evicts in-memory session state when the session's SSE connection closes (`FastAPI`/`Starlette` handle the connection lifecycle natively) — whether because the user closes/leaves the app or because the client closes the prior session's stream on a new submission (PRD 10 owns that close) — and, trivially, when the Machine restarts (deploy/crash/maintenance). The report remains visible (persisted in `critique_log`) and copyable/exportable regardless. On a Machine restart the user sees a session-expired message and resubmits — v1 does not rehydrate from Postgres (deferred to v2). Because v1 runs a single always-on Machine (`auto_stop_machines = "off"`, per the Technical Architecture Spec), Fly never suspends it on idle; the only session-loss event is a Machine restart, which is rare.

-----
#### Technical Considerations

* The dispatcher is an async Python module inside the Fly.io request handler process — NOT a Claude Agent SDK orchestrator. This gives full programmatic control over fan-out, timeout, error isolation, and streaming.
* **Concurrency model:** Unlike a REPL or Jupyter notebook — where you call a function, wait for it to return, and only then call the next one — the dispatcher uses Python's `asyncio` event loop, which interleaves many in-flight submissions on a single CPU core. While one user's API call to Anthropic is in flight, the dispatcher works on another user's submission. Each submission's local state (input, context object, accumulating reviewer results, session dictionary entry) lives independently in memory for its entire lifetime. Fifty concurrent users means fifty sets of in-flight state sitting in memory simultaneously, keyed by session ID, none blocking the others. This works because the bottleneck is waiting on network responses (Anthropic API calls), not CPU — a single core handles it comfortably.
* Deployment topology: single always-on Fly.io Machine (`shared-cpu-1x`, 512 MB RAM, no Volume, `auto_stop_machines = "off"`) hosting frontend and backend, per the Technical Architecture Spec. One shared core suffices because the workload is I/O-bound (the event loop multiplexes many concurrent reviewers awaiting Anthropic); 512 MB is sized for concurrent in-memory state and call buffers, not computation.
* The reviewer interface is version-stable. Swapping a reviewer implementation (LLM → R sandbox → rules engine → external API) is a per-reviewer change that does not touch the dispatcher, streaming, aggregation, or logging.
* Per-reviewer persistence to `reviewer_log` (not a wide table) makes PRD 7 evaluation a SQL query, makes per-reviewer cost monitoring trivial, and accommodates v2 hybrid reviewers without migration.
* **Auditing scope (resolved).** There is no special compliance carve-out on persisting in-progress reviewer/context outputs in v1: everything persists by default to `reviewer_log` / `context_log`. No redaction layer and no per-user persistence opt-out — either would break the PRD 7 evaluation, which depends on faithful per-reviewer outputs. The privacy posture is carried entirely by the existing PRD 9 controls (up-front disclosure, Circuit-team-only access, no external sharing or model training, the 90-day deletion scrub, and the full data-deletion path). The residual — reviewer/context `reasoning_summary` echoing user phrasing — is closed by PRD 9's scrub deleting those fields unconditionally at 90 days. Revisit at the v2 opt-in-consent shift.
* Reviewer reasoning summaries live in `reviewer_log.reasoning_summary` and are loaded as chat-agent session context. Never surfaced to users in v1. Thinking summaries live in `reviewer_log.thinking_summary` and are **not** loaded into the cached chat prefix — the chat agent fetches them on demand via the scoped `get_reviewer_thinking` tool (PRD 4b).
* The dispatcher must not retain unbounded session state. With no idle timeout, eviction is keyed to SSE connection close (the user leaving/closing the app, or the client-side close when a new submission starts) plus Machine restart; a transport-level SSE heartbeat reaps dead connections (e.g., a sleeping laptop) so abandoned sessions don't leak memory. At v1 scale, per-session state (~8–15K tokens) is small enough that holding live sessions until one of these events is well within the 512 MB budget.
* Single always-on Fly.io Machine is expected to serve the entire v1 user base (50–200 concurrent users).

-----
#### Integration Points

* **PRD 2 (Input Handling)** — provides the validated input contract that triggers Phase 1.
* **PRD 3 (Report Output Format)** — defines the per-finding and report-level schema that reviewer returns must conform to; the dispatcher enforces it.
* **PRD 4a (Context Reviewer)** — Phase 1 reviewer; output is the sole context source for the chat agent.
* **PRD 4b (Chat Agent)** — Phase 3 handler; receives stored context and reviewer summaries from the dispatcher; may issue a bounded single-tool retrieval of `reviewer_log.thinking_summary` on demand.
* **PRDs 5 & 6 (Prose & Computation Reviewers)** — the 7 critique reviewers invoked in Phase 2.
* **PRD 7 (Eval Framework)** — runs SQL queries against `reviewer_log` and `context_log` to evaluate per-reviewer performance.
* **PRD 9 (Data Logging & Privacy)** — defines storage schemas (`submissions`, `context_log`, `reviewer_log`, `critique_log`), write timing, and retention policy.
* **PRD 10 (Web UI)** — consumes SSE progress events and renders the final report and chat interface.
* **Anthropic API** — direct calls (no Agent SDK) for every reviewer invocation. Native structured outputs (`output_config.format`) in each request enforce schema-conforming JSON per reviewer.
* **Supabase Postgres** — persistence for all four log tables.

---
#### Outstanding Questions

* **Out-of-scope follow-up UX** — this failure mode may be frequent; needs more thought on how the chat agent's redirect copy and UX should feel (NB raised).
* **Reviewer retry policy** — Should error rates page the dev (NB asked)?
