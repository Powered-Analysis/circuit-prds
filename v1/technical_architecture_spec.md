
# Circuit v1 — Technical Architecture Spec

### TL;DR

This document captures the technical architecture and infrastructure design for Circuit v1. It details how the system is constructed and why each platform and integration decision was made. All v1 product requirement documents (PRDs) assume this architecture is in place. Forward-compatibility notes for v2 (R sandbox, code execution) and v3 (MCP server exposure) are referenced but not implemented in this spec.

Key architectural decision: the backend is an async Python service that calls the Anthropic API directly. Review dispatch is implemented as a code module within the same process as the web request handlers — not as a Claude Agent SDK orchestrator tree. Reviewers are opaque async functions behind a stable interface, enabling per-reviewer implementation changes in future versions without re-architecture. A dedicated chat agent handles interactive follow-up after report delivery.

---

## Purpose and Scope

This spec documents the architectural blueprint for Circuit v1 — the infrastructure, service topology, and key technology choices. It exists to answer how the system will be built and why these particular technical choices have been made, not to describe functional product requirements. All v1 PRDs reference this spec as their infrastructure contract. While future versions (v2: adding R sandbox computational review, v3: MCP server exposure for in-flow integration) are noted where relevant for compatibility, only v1 is within actual implementation scope here.

---

## System Overview

Circuit v1 is a single-container web application deployed on Fly.io, hosting both the user-facing frontend and an async Python backend that calls the Anthropic API directly.

### User Flow

1. Users access a browser-based UI.
2. Input (pasted analysis text, uploaded report, or uploaded figure) is submitted.
3. The web app performs client-side validation (Gate 1: structural checks per PRD 2), then relays the submission to the backend dispatcher.
4. The submission is recorded in the `submissions` table (parent — hashed UUID PK, holds submission metadata; the pasted text is recorded on the `submission_text` child and uploaded files on `submission_attachments`). The dispatcher invokes the context reviewer first (Gate 2) — a single LLM call that validates the submission is a reviewable analysis, performs any one-time extraction (e.g., PDF parsing — done here once, not 7 times downstream), and produces a structured contextual summary for downstream use. The context reviewer's output is returned in-memory to the dispatcher and also written to a `context_log` row (its own dedicated table, separate from reviewer_log). If the context reviewer rejects the submission, the user receives an inline error and no critique reviewers are invoked.
5. If the context reviewer approves, the dispatcher fans out in parallel to 7 critique reviewer functions (one per error category). Each critique reviewer is an independent async function calling the Anthropic API, and each receives the context reviewer's **one-time extraction** plus its **structured fields** (`analysis_domain`, `analysis_type`, `extracted_context`) as user-prompt context — not the raw attachments re-read per reviewer, and not the context reviewer's `reasoning_summary` (XC-2 / XC-3); the Data Visualization reviewer additionally receives the figure image bytes (Q6-4). All of this is handed off in-memory by the dispatcher — no database read per reviewer.
6. As each critique reviewer completes, its result is persisted to a `reviewer_log` row in Supabase Postgres (shared schema across all 7 reviewers, long not wide, composite key = submission UUID + category) and a status update is streamed to the frontend via SSE.
7. When all critique reviewers complete or time out, the dispatcher computes the report-level fields (verdict, finding_count, highest_severity, timing) and writes them to the `critique_log` row, persists the assembled user-facing report as a pre-rendered HTML page to Supabase Storage (keyed by the hashed `request_id`, XC-1 / XC-10), and delivers the report to the frontend. There is no `final_report` blob — the report is assembled from the seven `reviewer_log` rows plus the `critique_log` report-level fields. (If not a single critique reviewer finishes successfully, no report is returned and the chat agent is not activated; the user gets a deterministic "review failed" message — Q4b-4.)
8. A follow-up chat agent is activated, retaining the context reviewer's full output from `context_log` (its sole source of submission context — the chat agent never sees the raw input) plus the 7 critique reviewer reasoning summaries from `reviewer_log` as session context to handle user questions about the report. Per-reviewer *thinking* summaries are not carried in context — the chat agent fetches them on demand via a scoped retrieval tool (`get_reviewer_thinking`). Chat turns are persisted to a chat_log table.

### External Dependencies

* Supabase: Manages authentication (email+password and Google OAuth via Supabase Auth, per PRD 1; session management), user data, file storage, and activity logging in Postgres.
* Anthropic API: Powers all LLM calls (context reviewer, 7 critique reviewers, chat agent). Called directly by the Python backend — no SDK orchestrator layer.
* PromptLayer (eval/dev/CI only): Evaluation tooling for the PRD 7 offline harness — reviewer-prompt versioning, ground-truth corpus hosted as a version-pinned dataset, per-call eval-run tracing, and scoring/diff dashboards. Never in the production request path, so A-4's production-runtime guarantee (Anthropic + Supabase only) is preserved.

### Component Diagram (described)

```
Browser (User)
  → Fly.io Container:
      Frontend (UI web app)
      Backend (async Python dispatcher + reviewer functions + chat agent)
        → External APIs:
            Anthropic API (direct LLM calls for all reviewers + chat)
            PromptLayer (eval/dev/CI only — reviewer-prompt versioning, ground-truth corpus dataset, eval-run tracing + scoring dashboards; not in the production request path — PRD 7)
            Supabase Auth (email+password + Google OAuth / session)
            Supabase Postgres (submissions, submission_text, critique_log, context_log, submission_attachments, reviewer_log, chat_log, user_feedback, prompts, user_profiles, rate limits)
            Supabase Storage (figure and report file uploads)

```

---

## Hosting and Deployment

Fly.io is the hosting platform for Circuit v1.

* Primary deployment: Single Fly.io Machine, hosting both the frontend and the async Python backend.

* Rationale for Fly.io:
  1. No request timeout — Review dispatches can run 30-120 seconds; serverless options (e.g., Vercel) time out far earlier.
  2. First-class streaming — Reviewer status updates must stream progressively to the UI; Fly supports long-running, streaming HTTP (SSE) natively.
  3. Simple architecture — One deploy, no microservices, no cross-origin headaches or ops overhead for small v1 scale.
  4. Low cost — see the Machine spec below; the always-on Machine runs for ~$3.32/month.

* Acceptable alternatives: Render or Railway may be considered if the Fly.io CLI or platform proves operationally onerous. Fly remains the default.

### v1 Machine Specification

The v1 deployment is **one `shared-cpu-1x` Machine, 512 MB RAM, no attached Volume, single region (`iad`), Small bandwidth tier, running perpetually**. Approximate cost: **$3.32/month** (compute only; no volume). The relevant `fly.toml`:

```toml
[[vm]]
  cpu_kind = "shared"
  cpus     = 1
  memory   = "512mb"

[http_service]
  internal_port       = 8080
  auto_stop_machines  = "off"    # never suspend/stop on idle — run perpetually
  auto_start_machines = false
  min_machines_running = 1
  # No [[mounts]] block → no persistent Volume. The Machine runs on its
  # included ephemeral rootfs; all durable state lives in Supabase.
```

Justification for each choice:

* **512 MB RAM (not 256 MB) — sized for concurrency, not computation.** The backend is an async Python process (asyncio event loop). A Python web runtime sits at ~100–150 MB resident before serving anyone; on top of that it holds per-session in-memory context (~8–15K tokens each) and buffers for many concurrent in-flight Anthropic calls (up to 8 per active submission) across the 50–200-user target. 256 MB risks an **OOM kill**, which restarts the Machine and drops every in-memory session at once. The cost delta to 512 MB is ~$1.30/month — cheap insurance against the worst failure mode.

* **1 shared core is sufficient — the workload is I/O-bound.** Each request spends almost all of its wall-clock time *waiting* on network I/O (the 8 Anthropic API calls, Supabase queries), not computing. The asyncio event loop multiplexes hundreds of waiting requests onto a single core by interleaving them while they await — concurrency without parallelism. The heavy lifting (LLM inference) runs on Anthropic's servers, not the Machine; local work (JSON assembly, Pydantic validation, SSE framing) is trivial. The real ceilings at v1 scale are **RAM** and **Anthropic account rate limits** (a large simultaneous burst can exceed Anthropic RPM/TPM long before CPU saturates), never the core itself. *Caveat:* a future in-process CPU-heavy reviewer (e.g., a v2 local sandbox) would block the event loop and invalidate this — revisit CPU sizing if that ships.

* **No persistent Volume — all durable state is external, all on-Machine state is ephemeral.** Every Fly Machine includes an ephemeral root filesystem for running the app and writing scratch/temp/logs; a Fly Volume is a *separate* add-on whose only purpose is to survive Machine destruction. Circuit keeps all durable state in **Supabase** (Postgres tables + Storage for attachments); the Machine holds only disposable in-memory session state. A Volume would be persistent disk with nothing to put on it, and it would pin the Machine to one host and complicate deploys. (Fly's Volume minimum is 1 GB regardless, so "a small volume" isn't a meaningful middle option.) Set Volume size to **none**.

* **Perpetual (`auto_stop_machines = "off"`) — always-on is effectively free and avoids self-inflicted failure modes.** At ~$3.32/month, keeping the Machine running 24/7 costs the same as a couple of coffees. Auto-stop would save pennies while introducing cold-start latency and idle-suspend session loss. Idle cost is near-zero anyway: an idle Machine does no CPU work, and open-but-idle SSE connections cost only tiny fixed RAM + negligible heartbeat bandwidth. (See "No Session Timeout" below.)

* **Single region (`iad`) — US-based audience, minimal complexity.** Circuit's v1 users (the course cohort) are US-based; a single East-US region minimizes latency variance without the complexity of multi-region replication. Multi-region is deferred.

Deployment notes:

* Fly.io org: **Circuit**. Two apps exist: **`circuit-staging`** (staging — the app `fly.toml` and `deploy.yml` in the `circuit` repo target; provisioning steps live in `docs/engineering/deploy-runbook.md` there) and **`circuit-app`** (production — serves the app at **`beta.getcircuit.app`**; pre-provisioned with a shared IPv4 and a dedicated IPv6, with registrar DNS (`A`/`AAAA` for `beta`) and the Fly TLS cert for that hostname added per `docs/engineering/deploy-runbook-prod.md` § 0 in the `circuit` repo; it serves no traffic until a Machine is deployed to it, which is C15's scope). The apex `getcircuit.app` and `www.getcircuit.app` are the separate Framer marketing landing page — not Fly, not this app — so the landing page and the app are deployed and DNS-managed independently; no Fly cert is kept for the apex or `www`.
* No high availability in v1: a single Machine has no redundancy, so any deploy, crash, or host-maintenance event restarts it and drops all in-memory sessions (see "No Session Timeout" and "Container restart" handling in PRD 4b). This is an accepted v1 tradeoff; v2 may add rehydrate-from-Postgres and/or a second Machine.

---

## Backend: Async Python Dispatcher

Circuit's backend is an async Python service running within the same Fly.io container process as the web request handlers. It calls the Anthropic API directly for all LLM operations. There is no Claude Agent SDK orchestrator tree — the dispatcher is application code with full programmatic control over fan-out, timeout handling, result lifecycle, error isolation, and streaming.

**Web framework: FastAPI + uvicorn.** The HTTP layer is FastAPI (an asyncio-native Python web framework) served by uvicorn (the ASGI server that runs on the Fly Machine and exposes port 8080, per `fly.toml`). The dispatcher and chat agent are sibling FastAPI route handlers — ordinary `async def` functions registered with `@app.post(...)` decorators, not nested functions and not separate services. FastAPI's asyncio-native design means each incoming HTTP request is handled as a suspended coroutine, which integrates naturally with the dispatcher's fan-out pattern: while one user's Anthropic API calls are in flight, the event loop serves other users' requests on the same single core.

### Three-Phase Review Architecture

Phase 1 — Context Review and Validation: The dispatcher sends the validated input to a single context reviewer function (PRD 4a). This reviewer (a) determines whether the submission is a reviewable analysis (Gate 2, after PRD 2's structural validation), (b) performs any one-time extraction (e.g., parsing PDF attachments) so the 7 critique reviewers do not duplicate the work, and (c) extracts structured contextual information for downstream use. If the context reviewer rejects, the submission is stopped and the user receives an error. If it approves, the dispatcher proceeds to Phase 2. The context reviewer's output is returned in-memory to the dispatcher (held for the duration of the submission) *and* written to a `context_log` row — context_log is the context reviewer's own dedicated table, separate from reviewer_log because the schema and role differ materially. In v1 the DB write is a **write-only** analytics/audit record: Phase 3 reads the context reviewer's output from the in-memory copy only — there is no `context_log` fallback read path (a v2 rehydration read path may add one).

Phase 2 — Parallel Critique (one-shot): The dispatcher fans out to all 7 critique reviewer functions simultaneously. Each reviewer is an opaque async function satisfying a stable interface:

```
async def review(input: ValidatedInput) -> ReviewerResult

```

Each critique reviewer receives the context reviewer's **one-time extraction** (attachments parsed once and held in memory, plus the pasted text) and its **structured fields** (`analysis_domain`, `analysis_type`, `extracted_context`) as user-prompt context — passed from the dispatcher's in-memory copy, no per-reviewer database read of context_log (XC-2 / XC-3). Reviewers do **not** re-read the raw attachments (8 independent extractions would not be deterministic) and do **not** receive the context reviewer's `reasoning_summary`; the Data Visualization reviewer additionally receives the figure image bytes the dispatcher fetches from Storage (Q6-4). Each reviewer runs on **Opus** at the configurable reviewer effort (v1 default `medium`; XC-4) and adaptive thinking (per PRD 3) as a reasoning aid and returns: (a) a structured critique (findings conforming to the PRD 3 schema) and (b) a required, non-empty `reasoning_summary` field — emitted as part of the structured output, not captured from the API response — that records how it reasoned to its conclusions. (Opus 4.7/4.8 exposes no verbatim thinking block, so reasoning is carried by this emitted field.) Each result is persisted to a `reviewer_log` row the moment it lands — before aggregation. `reviewer_log` is shared across all 7 critique reviewers (single schema, long not wide; composite key = submission UUID + category) to prevent schema drift and reduce joins. Reviewers are stateless after this phase and are not re-invoked within the same session.

Phase 3 — Interactive Follow-Up (chat agent): After the full report is assembled and delivered, a dedicated chat agent is activated (PRD 4b). The chat agent receives the context reviewer's full output (analysis_domain, analysis_type, extracted_context, reasoning_summary — its *sole* source of submission context, since the chat agent never sees raw input) plus the 7 critique reviewer reasoning summaries from `reviewer_log`, plus the assembled report (the `critique_log` report-level fields + the `reviewer_log` findings — there is no `final_report` blob, XC-1). Users may ask follow-up questions; the chat agent answers using the retained reasoning summaries without re-invoking any reviewer. It may issue a **bounded, single-tool Postgres retrieval** (`get_reviewer_thinking(category)`, scoped to the session's `request_id` and the seven categories) to load a reviewer's `thinking_summary` on demand (PRD 4b) — kept out of the cached chat prefix — still producing no new analysis and accepting no new submissions. Chat turns are persisted to the `chat_log` table. For out-of-scope follow-ups (new analysis, revised input, re-running checks), the chat agent returns a plain-English redirect with guidance for submitting a new critique. **There is no user idle timeout** — a session persists as long as the user keeps the app open and the Machine is running. In-memory session context is evicted when the session's SSE connection closes — whether the user closes/leaves the app or the client closes the prior session's stream on a new submission (PRD 10 owns that close) — and, trivially, when the Machine restarts (deploy/crash/maintenance), after which the user sees a session-expired message and resubmits (v1 does not rehydrate from Postgres). There is no separate server-side new-submission eviction path; eviction is keyed once to SSE close. A transport-level SSE heartbeat detects and reaps dead connections (e.g., a sleeping laptop) so abandoned sessions don't leak memory — this is connection hygiene, not a product timeout.

### Reviewer Interface

Each reviewer (context and critique) is an opaque async function satisfying a stable interface. In v1, every reviewer implementation is a direct Anthropic API call. The dispatcher treats reviewers as black boxes. This means:

* Adding a rules-based reviewer is a per-reviewer change, not a re-architecture.
* Adding an R sandbox reviewer (v2, categories 4-7) is a per-reviewer change.
* Adding an external-API reviewer (v3) is a per-reviewer change.
* The dispatcher, streaming logic, aggregation, and logging are unaffected by reviewer implementation changes.

### Why Not Claude Agent SDK?

The original architecture used the Claude Agent SDK's orchestrator-subagent paradigm. This was replaced with a direct async Python dispatcher for the following reasons:

* Full programmatic control over fan-out, timeout handling, error isolation, and streaming — none of which depend on SDK-level agent coordination.
* The SDK's orchestrator routing adds a layer of indirection that is unnecessary when all reviewers are always invoked deterministically.
* Direct API calls simplify debugging, cost attribution, and per-reviewer logging.
* The opaque reviewer interface achieves the same extensibility (rules, sandbox, external API) without SDK coupling.

### Why Not Claude Skills?

* Requires every user to have their own model subscription.
* User experience becomes inconsistent due to model/account/environmental variance.
* No global logging or QA capability.

TODOs:

* The **chat agent** model is pinned: **Claude Sonnet 4.6** (`claude-sonnet-4-6`) with 1-hour prompt-cache TTL (PRD 4b). The **context and 7 critique reviewers** are pinned to **Opus** for all reviewers in v1 (XC-4), running at a configurable adaptive-thinking effort (v1 default `medium` for both the critique reviewers and the context reviewer, with a `low`-effort fallback on the single post-timeout retry) — adaptive thinking induces the reasoning the reviewers depend on. Reviewers request summarized thinking (`thinking: {display: "summarized"}`) so a thinking summary is captured per reviewer (PRD 4b / PRD 9).
* Record the model per-reviewer in the evaluation logging schema (PRD 9): `reviewer_log.reviewer_backend` / `context_log.reviewer_backend` are authoritative per-reviewer, with `submissions.model_version` as the submission-level default (Q4-4). The chat agent runs on a different (fixed) model than the reviewers — see the `chat_log` note below.

---

## Auth and Access: Supabase

Authentication:

* Use Supabase Auth with **email+password and Google OAuth**, open self-service signup. Anyone can create an account or sign in with Google; an `authorized_users` row is created on first sign-in. No roster or allowlist — the table acts as a denylist (operator can soft-deactivate an account). See PRD 1.

Rationale:

* Email+password works across any email domain (Google Workspace, Microsoft 365, custom domains); Google OAuth adds a one-click option for the common case.
* Open self-service signup means no operator provisioning or roster maintenance — users self-register (email+password or Google) with no step to onboard them. Secured accounts also support paid usage as Circuit goes to market as a standalone product.
* Total API cost is bounded by per-user rate limits (PRD 8), not by restricting who can sign up.
* Supabase bundles Auth + Postgres with an integrated dashboard and a generous free tier for v1 scale.

Implementation:

* The Fly container connects via HTTPS to Supabase's API for auth and access control.
* Auth is not on the critical path — the engine (Tiers 2–3) is built locally first; authentication is integrated before production launch (PRD 1).

TODOs:

* Confirm expected v1 volume to ensure free tier sufficiency. Note: with open signup, volume is less predictable than under a fixed roster — monitor and rely on PRD 8 rate limits as the cost guardrail.
* Operator deactivation workflow: a SQL toggle on `authorized_users.is_active`, enforced on **every API call** (deactivation takes effect immediately mid-session, not only at next sign-in — Q1-3). No global spend ceiling, CAPTCHA, or email-domain restriction in v1 (XC-5); per-user rate limits (PRD 8) are the cost guardrail.

---

## Database: Supabase Postgres

Supabase Postgres is the only database in v1. It provides:

1. User Records and Session State: Linked via Supabase Auth. The user_profiles table stores authentication-related fields (PRD 1) and privacy/consent fields (PRD 9).
2. Rate-limit Counters: Simple per-user daily request tracking.
3. Evaluation Logging: Full detail of every critique submission, per-reviewer result, uploaded attachment metadata, and follow-up conversation for measurement and QA.

The backend's asyncpg pool runs with `statement_cache_size=0` and anchors date logic SQL-side to the UTC calendar (`(now() at time zone 'utc')::date`), so it is safe under Supabase's transaction pooler as well as the recommended session pooler.

### Logging Schema (v1)

PRD 9 is the authoritative owner of the logging schema. The tables below are summarized here for architectural context. In case of conflict, PRD 9 supersedes.

**Design principle:** Separate *things given to us* (input + submission metadata) from *things we create* (critiques, context output, reviewer runs). The `submissions` table is the parent; critique_log, context_log, reviewer_log, submission_attachments, and chat_log are children referencing it via `request_id` foreign key. `prompts` is a standalone **content-addressed** registry of reviewer prompts (keyed by `prompt_hash`, not `request_id`); reviewer_log/context_log reference it via a soft `prompt_hash` link (no hard FK). The reviewer log is long (not wide): one row per critique reviewer per submission, with composite key submission UUID + category. The context reviewer has its own dedicated table (different schema from reviewer_log) because its role differs materially.

submissions (parent — one row per submission, written on receipt):

| Column | Type | Description |
| --- | --- | --- |
| request_id | UUID, PK | Hashed unique submission ID. Foreign key in every child table below. |
| user_id | FK to auth.users | User submitting request |
| submitted_at | timestamp | Submission time |
| submission_validated | boolean | True if input passed Gate 1 structural validation; False if rejected |
| rejection_type | text | Reason for Gate 1 rejection. Context-reviewer rejections live on context_log. |
| rejection_message | text | Plain-English error message returned to user for Gate 1 rejection. Null if validated. |
| model_version | text | Submission-level default reviewer model — v1: Opus at the configurable reviewer effort, default `medium` (XC-4). Authoritative per-reviewer model is on reviewer_log/context_log.reviewer_backend (Q4-4). |
| capture_source | enum | Entry path the submission arrived through: web_form, extension (PRD 2). |
| harness_run_id | text | Optional eval-harness run id (PRD 7, Q7-8). Null for production traffic. |

The raw pasted text lives on its own 1:1 child table `submission_text` (Q9-8), not on `submissions`. The former `input_token_count` column and its on-receipt tokenizer step were removed (Q4-3) — Gate-1 size enforcement is by character count + file bytes.

All submissions are logged, including rejected ones. Rejected submissions get a submissions row with submission_validated = False but no child rows.

submission_text (child — 1:1 with submissions; raw pasted text split off for symmetry with submission_attachments, Q9-8):

| Column | Type | Description |
| --- | --- | --- |
| request_id | FK to submissions, PK | Parent submission (1:1 relationship) |
| input_text | text | Raw pasted/typed text entry. Absent when submission is attachment-only. Nulled at the 90-day scrub or on full data deletion. |

critique_log (child — one row per submission that produces a report; holds **report-level data only** — no `final_report` blob, XC-1):

| Column | Type | Description |
| --- | --- | --- |
| request_id | FK to submissions, PK | Parent submission (1:1 relationship) |
| status | enum | in_progress, complete, partial_failure, failed, rate_limited. failed = all critique reviewers failed (PRD 9 / PRD 11 submission-fatal) |
| verdict | enum | good_to_go, needs_revision, walk_away. Derived deterministically from aggregated findings (no separate verdict agent); walk_away when any finding is both critical severity and not_fixable = true (PRD 3). Null until aggregator finishes. |
| finding_count | int | Null until aggregator finishes |
| highest_severity | enum | critical, standard. Null until aggregator finishes, and stays null on a zero-finding report. |
| report_return_time | timestamp | Null until aggregator finishes |
| latency_ms_token | int | Wall time from submission to first streamed token (ms). Null until first reviewer returns. |
| latency_ms_total | int | Wall time from submission to full report delivery (ms). Null until aggregator finishes. |

A critique_log row is only created after the context reviewer accepts and the dispatcher fans out. Gate-1- or context-rejected submissions do not produce a critique_log row. The user-facing report is assembled from the seven `reviewer_log` rows plus these report-level fields; the durable, recoverable copy is a pre-rendered HTML page in Supabase Storage.

Report retrieval (v1 report recovery, XC-10): a completed report is addressable later via a stable permalink that reuses the hashed `request_id` as the slug and serves the pre-rendered HTML page stored in Supabase Storage. A **light in-account submission-history view** (the user's list of prior reports) is in v1 scope; the fuller account-level history experience is V2/V3 (PRD 9 / PRD 10). Additionally, the owner can mint an **opt-in public share link** for a report (`POST /api/reports/{request_id}/share`, idempotent): `submissions.share_slug` stores an unguessable slug, and the public unauthenticated route `GET /s/{share_slug}` serves the same stored HTML with `X-Robots-Tag: noindex`. Reports are private by default; the slug (and the link) dies with the row at full data deletion (PRD 9).

context_log (child — one row per submission that reaches the context reviewer; dedicated table, separate from reviewer_log):

| Column | Type | Description |
| --- | --- | --- |
| request_id | FK to submissions, PK | Parent submission (1:1 relationship) |
| context_approved | boolean | True if accepted; False if rejected. |
| rejection_type | enum | Context-reviewer rejection reason: raw_data, conversational_prompt, non_analytical, incoherent, not_english, other (per PRD 9). Null on acceptance. |
| rejection_message | text | Retained but always null — user-facing rejection copy is rendered UI-side keyed by rejection_type (PRD 4a Step 2b). |
| review_notices | text[] (enum values) | Non-blocking accept-path notices (PRD 4a); v1: english_portion_only. Empty array on a clean accept; null on rejection. Rendered UI-side from canonical copy (PRD 4a Step 2a); carried to the client on the `report` event. |
| analysis_domain | text | Domain inferred by context reviewer (e.g., marketing attribution). Null on rejection. |
| analysis_type | text | Methodology category (e.g., observational). Null on rejection. |
| extracted_context | JSONB | Structured context for downstream consumers. Five fields per PRD 4a: research_question, data_sources (incl. time period and stated limitations), hypotheses, analytic_methods, key_findings — fields null/empty when unstated. JSONB accommodates field-level refinement without migration; the signal for refinement is whether reviewers fail because of missing context, which appears in evaluation. Null on rejection. |
| reasoning_summary | text | Context-reviewer reasoning, emitted as a required, non-empty field in the structured output (per PRD 3) — not the model's native thinking block (Opus 4.7/4.8 exposes no verbatim chain of thought). Internal only. Read by the chat agent in Phase 3 (along with the structured context fields — this is the chat agent's *sole* source of submission context since it never sees raw input). |
| thinking_summary | text | Summarized model reasoning for the context reviewer (Opus `thinking: {display: summarized}`); internal, distinct from the conclusion-level reasoning_summary. Null on failure. |
| prompt_hash | text | sha256 of the context reviewer's fully-assembled system prompt; content-addressed soft reference to prompts.prompt_hash (no hard FK). |
| user_template_hash | text | sha256 of the deterministic user-message template; pairs with prompt_hash; soft reference to prompts. |
| status | enum | success, timeout, schema_error, api_error, extraction_error. A context-reviewer *rejection* is status = success, context_approved = False — not a failure. extraction_error = a Gate-1-accepted attachment's bytes could not be parsed server-side (corrupt/unreadable .docx or .rtf); the reviewer is not invoked, the submission ends with the honest review-failed error rather than a spurious content rejection (PRD 2 honest gating), and it never pages the operator (PRD 11). |
| error_detail | text | Diagnostic info on reviewer failure. Null on success. |
| started_at | timestamp | Reviewer invocation time |
| completed_at | timestamp | Reviewer completion time |
| latency_ms | int | Wall time |
| reviewer_backend | text | e.g., claude-sonnet-4-20250514 |
| tokens_in | int | |
| tokens_out | int | |

Dispatcher-vs-DB usage: The context reviewer's output is returned in-memory from the context reviewer directly to the dispatcher, which passes it to the 7 critique reviewers as user-prompt context and (in Phase 3) to the chat agent. The context_log write is a write-only analytics/audit record in v1 — the chat agent reads submission context from the in-memory copy only; there is no `context_log` fallback read path (a v2 rehydration read path may add one).

submission_attachments (child — one row per uploaded file, written at upload time):

| Column | Type | Description |
| --- | --- | --- |
| id | UUID, PK | Unique row identifier |
| request_id | FK to submissions | Links to parent submission |
| attachment_type | enum | report, figure |
| storage_url | text | Supabase Storage path. Nullable after the 90-day retention scrub or a full data deletion (Q9-1). |
| original_filename | text | User-facing filename as uploaded |
| mime_type | text | MIME type (e.g., image/png, application/pdf) |
| size_bytes | int | File size in bytes |
| position | int | Upload order, 0-indexed |
| validation_status | enum | accepted, rejected_size, rejected_type, rejected_count |
| uploaded_at | timestamp | Upload time |

Rationale for a separate table: PRD 2 allows multiple figures and reports per submission. A child table handles the many-to-one relationship cleanly. Rows are written at upload time regardless of submission validation outcome, ensuring every Storage file has a DB record.

reviewer_log (child — one row per *critique* reviewer per submission, written as it lands; shared schema, long not wide):

| Column | Type | Description |
| --- | --- | --- |
| request_id | FK to submissions | Parent submission. Composite primary key with `category`. |
| category | enum | measurement, dgp, causality, size_and_variance, missing_data, outliers, data_visualization. Composite primary key with `request_id`. |
| status | enum | success, timeout, schema_error, api_error, no_findings, inconclusive |
| findings | JSONB | Structured findings per PRD 3. Null on failure. Empty array when status = no_findings. Null when status = inconclusive. |
| reasoning_summary | text | Reviewer reasoning, emitted as a required, non-empty field in the structured output (per PRD 3; never surfaced to users) — not the model's native thinking block. Null on failure. Populated for no_findings rows with the reasoning for why no issues were found. Read by the chat agent as Phase 3 context. |
| thinking_summary | text | Summarized model reasoning (Opus `thinking: {display: summarized}`); internal. A summary of the reasoning process, distinct from the conclusion-level reasoning_summary. Read on demand by the chat agent via a scoped retrieval tool (PRD 4b), not carried in the cached chat prefix. Null on failure. |
| prompt_hash | text | sha256 of this reviewer's fully-assembled system prompt; content-addressed soft reference to prompts.prompt_hash (no hard FK). |
| user_template_hash | text | sha256 of the deterministic user-message template; pairs with prompt_hash; soft reference to prompts. |
| error_detail | text | Accumulated diagnostic info, never erased once written: null only if no attempt for this (request_id, category) ever failed. A retry-success or later clean re-run preserves the prior failure detail; successive failures append (separated by `---`) rather than overwrite. Diagnostic history is analytics data we keep. |
| started_at | timestamp | Reviewer invocation time |
| completed_at | timestamp | Reviewer completion time |
| latency_ms | int | Wall time for this reviewer |
| reviewer_backend | text | e.g., claude-sonnet-4-20250514. Free text to accommodate future backends. |
| tokens_in | int | Null for non-LLM backends in future versions |
| tokens_out | int | Null for non-LLM backends in future versions |

Note on the status enum: `inconclusive` is the insufficient-information outcome (PRD 3 / PRD 9) — the reviewer ran cleanly but could not assess the category for lack of data/context; it is a healthy non-error, distinct from `no_findings` (a clean pass) and from the technical-failure statuses. There is no dedicated no_tool_use status. Reviewers return via native structured outputs (PRD 4), so schema-conforming JSON is guaranteed at the API layer — there is no tool call that could be omitted. The residual failure modes are an API error/timeout, a `stop_reason: refusal`, or a Pydantic semantic-validation failure; each triggers a single immediate retry, and on a second failure the result is logged with status = api_error (or schema_error for a validation failure) and error_detail describing the condition. See PRD 4 for the retry contract.

Note: The context reviewer is *not* logged here — it lives in `context_log` (above). reviewer_log is exclusively for the 7 critique reviewers, sharing one schema to prevent drift.

prompts (standalone content-addressed registry — one row per distinct reviewer prompt; keyed by prompt_hash, not request_id; exempt from the retention scrub):

| Column | Type | Description |
| --- | --- | --- |
| prompt_hash | text (PK) | sha256 of the reviewer's fully-assembled system prompt (body + footers). Per-reviewer; the address and identity of one assembled prompt. Dereferences to stored text. |
| reviewer_category | enum | Which reviewer (reviewer_log.category enum), or context for the context reviewer. |
| system_prompt_text | text | Exact system prompt — makes the hash recoverable. |
| user_template_hash | text | sha256 of the deterministic user-message template (scaffolding around the submission, not the submission). |
| user_template_text | text | Exact user-message template — recoverable. |
| model / effort / thinking_display / max_tokens | text / int | Decoding config, raw (deliberately not hashed). |
| output_schema | jsonb | Structured-output JSON schema (raw). |
| first_seen_at | timestamp | First time this prompt was recorded. |

prompt_hash is content-addressed: it is now the address and identity of one specific assembled prompt and dereferences to stored text, not a bare one-way fingerprint. reviewer_log and context_log carry prompt_hash + user_template_hash as soft references (no hard FK). v1 assumes decoding config is global/uniform, so a stable prompt_hash maps to a stable config; revisit if config varies per reviewer.

chat_log (one row per chat turn):

| Column | Type | Description |
| --- | --- | --- |
| id | UUID, PK | Row identifier |
| request_id | FK to submissions | Parent submission |
| turn_index | int | Conversation turn number (0-indexed) |
| role | enum | user, assistant, starter (starter = a user turn from a starter chip; PRD 4b) |
| content | text | Message content |
| cache_read_tokens | int | Tokens read from Anthropic cache (assistant turns only). Null for user turns. With the chat agent's 1-hour cache TTL (PRD 4b), reads should dominate after the first turn. |
| cache_write_tokens | int | Tokens written to Anthropic cache (assistant turns only). Null for user turns. Nonzero on the first turn (prefix write) and on a rare post-1-hour-idle re-write. |
| created_at | timestamp | Message timestamp |

Note: the chat agent runs on a fixed model — **Claude Sonnet 4.6** (PRD 4b) — which is *not* the same as `submissions.model_version` (the reviewer model, Opus in v1). The chat-agent model is therefore a documented constant in v1, not a per-row `chat_log` column. If reviewer and chat models diverge further or the chat model becomes configurable, add a `model_version` column to `chat_log` in v2. The unlikely edge case of a model upgrade mid-session is accepted.

user_feedback (child — one row per thumbs up/down on a finding; Q3-2. Voting is for findings only — chat messages carry no voting control):

| Column | Type | Description |
| --- | --- | --- |
| id | UUID, PK | Row identifier |
| request_id | FK to submissions | Parent submission |
| target_type | enum | Always finding. (The deployed enum also carries a chat_message value and the table a chat_log_id FK column from the retired chat-vote path — unused, retained because migrations are additive.) |
| reviewer_category | enum | Reviewer category locating the finding (same enum as reviewer_log.category). |
| finding_index | int | 0-indexed position in that reviewer's reviewer_log.findings array. |
| vote | enum | up, down. Changeable — a re-vote upserts this row. |
| created_at | timestamp | First left |
| updated_at | timestamp | Last changed |

Findings have no unique id (they live as a variable-length array in reviewer_log.findings), so finding feedback is keyed by (request_id, reviewer_category, finding_index). Unique on (request_id, target_type, reviewer_category, finding_index), so a re-vote is an upsert.

user_profiles (privacy and consent fields — owned by PRD 9):

PRD 1 creates the user_profiles table and owns authentication-related columns. PRD 9 owns the following fields on it:

| Column | Type | Description |
| --- | --- | --- |
| consent_granted | boolean, default True | v1: set to True on disclosure acknowledgment. v2: represents active opt-in/opt-out. |
| consent_timestamp | timestamp | When consent_granted was last set or changed. |

There is no `retain_attachments` column in v1: the per-attachment opt-out and its background-deletion sweep were retired (Q9-9). Attachments persist under the standard 90-day retention; the only user-facing removal path is full data deletion (Q9-1/Q9-2).

### Data Retention

Retention period: 90 days from submission date, with **permanent deletion** (not anonymization) of user content and generated feedback — governed by the canonical disclosure copy in PRD 9. The pre-rendered report HTML in Supabase Storage is exempt from the scrub (kept until the user deletes their data or account); `prompts` is exempt entirely (Circuit's own prompts, not user data).

Retention actions by table at the 90-day scrub:

* submissions — Row preserved as non-identifying summary metadata (submitted_at, submission_validated, rejection_type, model_version, capture_source); rejection_message set to NULL (user-facing copy can echo submitted filenames/content). user_id is retained while the account exists — it keeps the report permalink and history reachable — and is removed at full data deletion.
* submission_text — input_text set to NULL (the submitted analysis).
* critique_log — Preserved as-is: this table is the indefinitely-retained summary record (verdict, finding_count, highest_severity, timing).
* context_log — extracted_context, reasoning_summary, and thinking_summary set to NULL (generated content that quotes or paraphrases the submission; unconditional — the earlier Q9-11 sample-and-maybe-preserve rule is retired). analysis_domain / analysis_type / review_notices preserved (coarse categorical labels), user_template_hash preserved (non-identifying), execution metadata preserved (context_approved, rejection_type, latency, tokens, status, timestamps).
* submission_attachments — Storage files deleted from Supabase Storage; storage_url and original_filename set to NULL (a user-chosen filename can itself be identifying). Non-identifying metadata preserved (size_bytes, mime_type, attachment_type, position, validation_status, timestamps). All attachments reach this scrub at the 90-day mark; v1 has no earlier opt-out cleanup (Q9-9).
* reviewer_log — findings, reasoning_summary, and thinking_summary set to NULL (the written feedback, including evidence quotes; unconditional, Q9-11 retired). status, latency, token counts, prompt_hash, user_template_hash, and error_detail preserved (technical diagnostics). Severity-level aggregates survive on critique_log.
* user_feedback — Preserved as-is. Votes and indices only; non-identifying.
* chat_log — content set to NULL (the conversation text; users may share sensitive context in conversation). turn_index, role, cache_read_tokens, cache_write_tokens, prompt_hash, and created_at preserved (per-turn cost and conversation-shape metadata) — the same null-and-preserve pattern as reviewer_log/context_log.
* prompts — Preserved as-is; never scrubbed. Holds Circuit's own prompts, not user data.
* Report HTML (Supabase Storage) — untouched by the scrub; removed only by full data/account deletion (Q9-1/Q9-2).

Retention schedule is calendar-based (rolling 90-day window), not per-group.

See PRD 9 for the complete retention policy, consent model, disclosure requirements, and data-deletion behavioral contract.

---

## Storage: Supabase Storage

Supabase Storage is used for figure uploads (images) and report uploads (documents) in v1.

* Each uploaded file is tracked in the submission_attachments table (see Database section). The storage_url column links the DB row to the Storage file. This ensures every Storage file has a corresponding DB record, preventing orphaned files.
* Accepted figure formats (per PRD 2): exactly the reviewer API's native vision formats — .png, .jpg/.jpeg, .gif, .webp. All other image formats (.heic/.heif, .svg, .tiff/.tif, .bmp, .avif, .ico, .cur, .dib) are rejected at Gate 1; there is no server-side transcoding, since a transcoded image's API-bound size is unknowable at upload time.
* Accepted report formats (per PRD 2): .pdf (sent natively), .docx (text extracted server-side), .rtf (decoded server-side), .txt/.text, and markdown/lightweight markup that arrives as plain text (.md, .mdx, .markdown, .rst, .adoc, .asciidoc, .textile, .wiki). Legacy binary .doc and all other document formats (.odt, .pages, .wpd, .xps, .djvu, .tex, and the long tail) are rejected at Gate 1 with an honest "convert to PDF or .docx" message.
* File size limits per PRD 2: max 5 attachments per submission, 10 MB per file (Q2-1 / Q2-2); analysis-text limit 50,000 characters.

Attachment retention behavior: v1 has no per-attachment opt-out (Q9-9). Uploaded files are stored in Supabase Storage, processed during context review and critique, and retained under the standard 90-day policy, then deleted from Storage at that scrub. A user who does not want their files stored requests full data deletion (Q9-1/Q9-2), which removes the Storage files (and all linked DB rows) ahead of the retention window. There is no background per-submission deletion sweep.

Tier: Free tier assumed sufficient for initial launch (500MB DB size, 50MB file storage). Report and figure uploads may push against the 50MB storage limit depending on usage patterns.

TODOs:

* Monitor storage usage during pilot; upgrade to Pro tier if needed (Q9-4: defer; free tier assumed for v1).

---

## Streaming Architecture

Requirement: Users must see incremental progress as reviewers work, not a static spinner for 30-120 seconds.

Mechanism: Server-Sent Events (SSE), unidirectional from backend to browser.

* As each reviewer completes, the dispatcher emits an SSE event with the reviewer's status (complete, timed out, failed).
* v1 streams status updates only — the full report is delivered as a single payload after aggregation. Per-reviewer finding streaming is deferred.
* The frontend uses SSE events to update a progress indicator. The live progress bar stays category-agnostic (it advances one segment per reviewer and does not name reviewers, per PRD 4 / PRD 10); the per-event `category`/`status` fields are carried for diagnostics and to drive the final report's per-category outcome states, not the loading bar.

Rationale:

* SSE is simpler than WebSockets and sufficient for v1's unidirectional streaming needs.
* Fly.io VMs support persistent streaming connections natively.
* Status-only streaming avoids the complexity of partial data rendering while still eliminating dead air.

### SSE Event Contract (XC-6 — authoritative; PRD 4 / PRD 4b / PRD 10 reference this section)

There are **two logically distinct SSE streams with two transports**, because they have different lifetimes. All payloads are JSON in the `data:` field; framing is `event: <name>\ndata: <json>\n\n`. Clients **MUST ignore unknown event names** so v2 can add event types (e.g., deferred per-reviewer finding streaming) without breaking v1 frontends.

**Stream A — Submission processing.** The SSE response body of `POST /api/submissions` (the submission carries a multipart body of text + attachments, so it is consumed via `fetch()` + `ReadableStream`, **not** native `EventSource`, which is GET-only and cannot carry a request body). One-shot; the connection closes on the first terminal event.

| Event | Terminal? | Payload | Notes |
| --- | --- | --- | --- |
| `progress` | no | `{step:int (1–8), total:8, phase:"context"\|"critique", category:enum\|null, status:string}` | Step 1 = context reviewer (`category:null`, `status:"complete"\|"failed"`); steps 2–8 = the 7 critique reviewers, whose `status` carries the **raw reviewer status** (`success\|no_findings\|inconclusive\|timeout\|schema_error\|api_error`) rather than a collapsed complete/failed value. UI advances the bar by 1/8 per event and stays category-agnostic; the raw statuses exist for diagnostics and the report's per-category outcome states. |
| `context_rejected` | yes | `{rejection_type:enum, message:string}` | Phase-1 reject (PRD 4a). UI transitions straight to the error state; the bar does **not** animate to 100%. No chat channel opens. |
| `report` | yes | `{session_id, request_id, verdict:"good_to_go"\|"needs_revision"\|"walk_away", finding_count:int, highest_severity:"critical"\|"standard"\|null, unavailable_categories:[{category:enum, reason:"timeout"\|"api_error"\|"schema_error"}], inconclusive_categories:[enum], review_notices:[enum], report:{assembled per PRD 3 schema}, permalink:"/r/<request_id>", disclaimer:string}` | Terminal success — `highest_severity` is `null` on a zero-finding report; `unavailable_categories` entries carry the failed category **and** its failure reason; `disclaimer` is the flat report-level raw-data disclaimer (PRD 3) — `review_notices` is the context reviewer's accept-path notice array (PRD 4a; empty in the common case), rendered by PRD 10 at the top of the report — **this event IS the streaming→report transition**: the client tears down the loading view, renders the report from this payload, **then** opens the chat session channel (Stream B). |
| `review_failed` | yes | `{message:string}` | Zero critique reviewers finished (Q4b-4). Deterministic message; no chat channel opens. |
| `error` | yes | `{code:string, message:string}` | Server/stream failure. |

**Stream B — Chat session.** A **persistent** `GET /api/sessions/{session_id}/stream`, opened with native `EventSource` once the report has rendered. User turns are sent separately via `POST /api/sessions/{session_id}/messages` (returns `202`), and the reply streams back over this channel. This channel's **close is the liveness/eviction trigger** for in-memory session state (PRD 4b § Session Lifecycle).

| Event | Terminal (per turn)? | Payload | Notes |
| --- | --- | --- | --- |
| `delta` | no | `{text:string}` | One token/text chunk; high frequency. |
| `message_complete` | yes | `{chat_log_id:uuid, turn_index:int, finish_reason:"stop"\|"length", cache_read_tokens:int, cache_write_tokens:int}` | `chat_log_id` identifies the completed turn's `chat_log` row (PRD 4b). No frontend voting control binds to it — voting is for findings only. |
| `error` | yes | `{code:string, message:string}` | Per-turn failure. |

**Conventions (both streams).** An SSE comment heartbeat (`: keepalive`) is emitted ~every 15s; a missed heartbeat is how the server reaps a dead client and evicts its session state. `session_id` is assigned at submission time and returned to the client on the `report` event; it keys the dispatcher's in-memory session dictionary (distinct from `request_id`, the DB/Storage PK, though they may carry the same value).

---

## Environment Configuration

### Required Secrets and Environment Variables

* DATABASE_URL: The Supabase Postgres connection string. The backend talks to Postgres directly over asyncpg (a connection pool created at startup) — every table write (submissions, critique_log, context_log, submission_attachments, reviewer_log, chat_log) rides this connection, and the app will not boot without it.
* Anthropic credentials — two auth modes, resolved automatically at startup (`app/llm_client.py`); every LLM call (context reviewer, critique reviewers, chat agent) rides whichever mode is active:
  * **Static key** — `ANTHROPIC_API_KEY`. Local dev, and any deploy that sets it. A set `ANTHROPIC_API_KEY` — even an empty string — outranks federation in the SDK's credential precedence, so it must be left unset in WIF mode.
  * **Workload Identity Federation (recommended in production)** — no long-lived secret. The app mints short-lived Fly OIDC JWTs at runtime (in-app refresher, `app/fly_oidc.py`, over the Machine's `/.fly/api` socket) and the Anthropic SDK exchanges them for minutes-long API tokens. Configured via the four federation env vars the SDK auto-detects — `ANTHROPIC_FEDERATION_RULE_ID`, `ANTHROPIC_ORGANIZATION_ID`, `ANTHROPIC_SERVICE_ACCOUNT_ID`, `ANTHROPIC_IDENTITY_TOKEN_FILE` — plus `FLY_OIDC_AUDIENCE` (non-secret, in `fly.toml`). Console-side setup and the full operational procedure live in `docs/engineering/deploy-runbook.md` § 2a.
* SUPABASE_URL: Supabase API base URL.
* SUPABASE_PUBLISHABLE_KEY: Used by frontend for public (client-side) Supabase calls (`sb_publishable_…` — Supabase's current key type, replacing the legacy `anon` key).
* SUPABASE_SECRET_KEY: Used by backend for privileged Supabase API operations (auth administration per PRD 1, and server-side Supabase Storage uploads per PRD 9a — the backend uploads attachment bytes and report HTML directly from the Fly container to Storage; no browser-facing signed upload URL is issued, matching the component diagram) — not for ordinary Postgres reads/writes, which go direct over DATABASE_URL (`sb_secret_…`, replacing the legacy `service_role` key; it also rejects browser `User-Agent`s).
* CORS_ALLOWED_ORIGINS (non-secret): comma-separated CORS origin allowlist. Defaults fail-closed to the production app origin (`https://beta.getcircuit.app`); an empty value blocks all cross-origin callers rather than reopening to `*`. The `getcircuit.app` / `www.getcircuit.app` landing page never calls the API and is not in the allowlist. Only needs setting for cross-origin local dev (Vite dev server, `file://` test harness — see `backend/.env.example`); the prod SPA is served same-origin and needs no entry.
* PROMPTLAYER_API_KEY: Eval/dev/CI only — used by the PRD 7 evaluation harness for reviewer-prompt versioning, corpus dataset access, and eval-run tracing. Not set in (and not required by) the production serving environment.
* Any frontend variables needed for connecting UI to backend.

Secret management: Fly.io secrets vault (fly secrets set) is the default. No secrets in version control. Rotation policy to be documented.

TODOs:

* Production runtime requires only Anthropic credentials (static key or WIF federation identifiers) + Supabase keys (A-4). The **offline evaluation loop (PRD 7)** additionally uses **PromptLayer** (`PROMPTLAYER_API_KEY`), scoped to the dev/CI environment — it is never in the production serving path, so A-4's production-runtime guarantee is preserved.
* Environment strategy: one production environment plus dev/staging branches (A-3).

---

## Version Upgrade Path

Circuit v1 is architected for clean forward-compatibility. The opaque reviewer interface is the key enabler — future versions change individual reviewer implementations, not the dispatch or aggregation layer.

v1 to v2:

* Add code execution to computation-native reviewers (error categories 4-7) using an R sandbox. This is a per-reviewer implementation swap behind the same async function interface. No changes to dispatcher, frontend, aggregation, or logging required.
* The reviewer_backend field in reviewer_log distinguishes LLM-only reviewers from hybrid (LLM + sandbox) reviewers without schema migration.

v1 to v3:

* Expose the dispatch layer as an MCP server endpoint, enabling integration with external tools (nao, Claude Desktop, etc.). This is an interface layer atop the existing dispatcher/reviewers, requiring no breaking change to the underlying engine.

Output format contract: The critique report schema (see PRD 3) must remain version-stable across major versions to serve as the lasting typed contract.

All architecture choices in v1 should explicitly avoid blocking these upgrade paths.

---

## Open Questions and TODOs

None currently open for the architecture itself (Supabase backup posture is tracked as Q9-4 under PRD 9).

Resolved (no longer open): Fly.io org and app names recorded under Hosting and Deployment above (A-1); custom domain = **`beta.getcircuit.app`** (A-5) — the app lives on the `beta` subdomain; the apex `getcircuit.app` and `www.getcircuit.app` serve the separate Framer marketing landing page and are DNS-managed independently of Fly. Registrar DNS and the Fly TLS cert for `beta` are provisioned on the production app `circuit-app` (prod deploy runbook § 0), which begins serving once C15 deploys a Machine there; SSE event structure and payload format (XC-6) — see the **SSE Event Contract** under Streaming Architecture above, including the streaming→report transition; reviewers' model = Opus for all reviewers at the configurable reviewer effort (v1 default `medium`, with a low-effort fallback on the single post-timeout retry) (XC-4); no system-wide spend ceiling / CAPTCHA / domain restriction in v1 (XC-5); environment strategy = one production + dev/staging branches (A-3); no additional third-party keys in the production runtime beyond Anthropic + Supabase (A-4) — the offline eval harness (PRD 7) adds PromptLayer, dev/CI-only; frontend framework = Vite + React + TypeScript + Tailwind (A-6 / Q10-1); v1 free tier assumed sufficient for ~50 concurrent users (A-2).

---