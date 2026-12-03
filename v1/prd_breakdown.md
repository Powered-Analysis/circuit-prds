
# Circuit v1 PRD Breakdown

### TL;DR

This document is a living, detailed reference for the v1 development of Circuit, an AI-powered analysis critique tool. It organizes all v1 Product Requirements Documents (PRDs) by tier and dependency, ensuring each piece is scoped so product, design, and engineering can execute quickly and in the correct sequence. The breakdown is designed to evolve as PRDs are drafted, decisions are made, and open questions are resolved.

---

## Overview

The purpose of this document is to maintain a single, authoritative breakdown of all individual PRDs required for Circuit v1. It organizes these PRDs by dependency and logical tier, capturing the current best thinking on scope and sequencing. Each PRD is a standalone requirement set for a discrete subsystem or contract of the Circuit product — separating concerns for clarity, parallelism, and iteration speed. This document will be updated in real-time as requirements change, technical decisions land, and as open considerations get resolved or converted into their own PRDs.

---

## Technical Architecture Spec (Not a PRD)

All decisions relating to system architecture and infrastructure — including Fly.io single-container deployment, Supabase project setup, service topology, and environment configuration — are captured in a separate Technical Architecture Spec, not in a PRD. This is because a PRD specifies what to build and why from a user/product perspective, whereas the Architecture Spec specifies how to implement and operationalize the system. No other PRD can begin until this foundational spec is in place, as it sets the ground rules for build, integration, and deployment across all tiers.

Key architectural note: The v1 backend is an async Python service that calls the Anthropic API directly. Review dispatch is implemented as a code module within the same process as the request handlers. The Claude Agent SDK is not used. (The Technical Architecture Spec reflects this.)

---

## Tier 1 — Infrastructure & Access

PRD 1: Authentication & Access Control

* Authentication uses Supabase Auth — email+password and Google OAuth (per PRD 1).
* Signup is open and self-service: anyone who provides an email gets a link and is added to the `authorized_users` table on first sign-in. No roster or allowlist gating; the operator can soft-deactivate an email to revoke access.
* Sessions are managed to allow secure, stateful product access.
* Deactivated-email access attempts are gracefully handled and logged. Total API cost is bounded by per-user rate limits (PRD 8), not by gating signup.
* Dependency Note: This step must come before Tier 4 Operational Plumbing and is essential to going to production. Tiers 2 and 3 can begin in advance using local development (no API endpoint to agent calls; run them via Python interpreter), and we'll move to this infrastructure later.

---

## Tier 2 — Core Product Contract

PRD 2: Input Handling & Validation

* Defines the three accepted input types: analysis text (paste), analysis report (.pdf, .docx, .rtf, .txt, and plain-text markup like .md), and figures (PNG/JPEG/GIF/WebP only — the reviewer API's native vision formats; no server-side conversion). Formats outside these lists are rejected at Gate 1 with an honest "convert to …" message.
* Explicit exclusions: raw data files, arbitrary unstructured prompts, code execution.
* Specifies input size limits (by type/character count/file size) — lower priority.
* Describes all error and validation feedback for users, and UX for rejected inputs.
* Implements a two-gate validation model: Gate 1 is client-side and server-side structural validation (size, format, minimum length). Gate 2 is the context reviewer (PRD 4a), which determines whether the submission is actually an analysis suitable for critique before the 7 critique reviewers are invoked.

PRD 3: Report Output Format & Severity Taxonomy

* Defines the structured output schema for reviews, including:
  * Per-finding: error category, severity rating, a reviewer-generated short title (the finding's unique plain-language handle), plain-English explanation, supporting evidence, and next-step guidance (detailed remediation prompts on demand via the chat agent, PRD 4b). Each reviewer return also carries an emitted `reasoning_summary` field (internal only) — see PRD 3.
* Report-level output: total finding count, highest severity present, overall verdict (displayed "Good to Go" / "Needs Revision" / "Walk Away"; stored enum `good_to_go` / `needs_revision` / `walk_away`), verdict derivation logic (settled: Walk Away iff any Critical + Not Fixable finding; otherwise Needs Revision iff any Critical finding; otherwise Good to Go — Standard findings never move the verdict), and a single severity-sorted finding list spanning all categories (severity is the report's organizing principle; category is a per-finding badge — see PRD 3).
* Articulates definitions for each severity level for user understanding. Some severity categorizations will be technical, while others are more substantive. Nicky will provide SME for these categorizations.
* Severity taxonomy is resolved to two levels — **Critical / Standard** (defined in PRD 3).
* Dependency Note: These contracts are the basis for Reviewer and Engine PRDs.

---

## Tier 3 — The Engine

Prioritization Note: Iterating on this tier is going to be our top priority and the starting point for actual product development.

PRD 4: Async Agent Dispatch Layer

* Specifies the async Python dispatcher module that coordinates all review activity.
* The dispatcher receives validated input from PRD 2, invokes the context reviewer (PRD 4a) first, then fans out to 7 critique reviewers in parallel.
* Each reviewer is an opaque async function behind a stable interface. In v1, all are Anthropic API calls. The dispatcher does not know or care about reviewer internals — adding rules-based, sandbox-based, or external-API reviewers in future versions is a per-reviewer change, not a re-architecture.
* Each critique reviewer's result is persisted to a `reviewer_log` row in Supabase Postgres the moment it lands — before aggregation. The context reviewer's result is persisted to its own dedicated `context_log` row (separate schema from `reviewer_log`). Submission metadata lives on a parent `submissions` row (hashed UUID PK), with the pasted text on `submission_text` and uploaded files on `submission_attachments`. After the aggregator finishes, the report-level fields (verdict, counts, timing) are written to `critique_log` and the assembled report is rendered to an HTML page stored in Supabase Storage. `critique_log` holds **report-level data only** — there is no `final_report` blob (XC-1); the report is reconstructed from the seven `reviewer_log` rows plus those fields.
* Describes streaming UX: reviewer status updates stream as reviewers complete; full report is delivered after aggregation. Latency target of approximately 60 seconds is lower priority for v1.
* Outlines precise technical and performance targets.
* Implements a three-phase interaction model:
  * Phase 1 (context review): Input is sent to the context reviewer for validation, one-time extraction (e.g., PDF parsing — done once, not 7 times), and context extraction. If rejected, user sees an error. If accepted, the context reviewer's full output is returned in-memory to the dispatcher (and written to `context_log` as a write-only audit record — in v1 there is no fallback read path back from it).
  * Phase 2 (parallel critique): Input fans out to all 7 critique reviewers simultaneously (one-shot). Each receives the context reviewer's one-time extraction plus its structured fields (`analysis_domain`, `analysis_type`, `extracted_context`) as user-prompt context — not the raw attachments re-read per reviewer and not the context reviewer's `reasoning_summary` (XC-2 / XC-3); the Data Visualization reviewer additionally gets the figure image bytes (Q6-4). Passed from the dispatcher's in-memory copy rather than re-read from the database. Each runs on Opus at the configurable reviewer effort (v1 default `medium`; XC-4) and returns a structured critique and an emitted `reasoning_summary` field (per PRD 3).
  * Phase 3 (interactive follow-up): After the report is delivered, the chat agent retains the context reviewer's full output (from the dispatcher's in-memory copy — its sole source of submission context, since it never sees raw input; `context_log` is write-only in v1, with no fallback read path) plus the 7 critique reviewer reasoning summaries (from reviewer_log) as session context, and handles user follow-up questions directly. No reviewer is re-invoked. Per-reviewer iterative interaction is explicitly out of scope for v1.

PRD 4a: Context Reviewer

* Specifies the context reviewer — the first reviewer invoked by the dispatcher, before critique reviewers fan out.
* Serves as the second validation gate (after PRD 2's structural validation): determines whether the submission is an analysis suitable for critique, or should be rejected.
* Performs any one-time extraction (e.g., PDF parsing) so the 7 critique reviewers do not duplicate the work.
* On acceptance: produces a dual-purpose structured output that is (a) passed as user-prompt context to each of the 7 critique reviewers and (b) the *sole* source of submission context for the Phase 3 chat agent (which never sees raw input). Domain, analysis type, and a structured context summary (research question, data sources, hypotheses, analytic methods, key findings) are all extracted (per PRD 4a / PRD 9). The accept path may also carry non-blocking `review_notices` (v1: `english_portion_only`, when a mixed-language submission was accepted on the strength of its English portion and only that portion reviewed), which PRD 10 renders at the top of the report from canonical copy.
* On rejection: returns a structured rejection with a plain-English explanation to the user, preventing wasted tokens on critique reviewer calls.
* Includes prompt design, acceptance/rejection criteria, output schema, and edge case handling.
* Dependency Note: PRD 4a is a prerequisite for the critique fan-out. The context reviewer must be specified and functional before PRDs 5 and 6 can be integration-tested, since it gates whether reviewers are invoked at all.

PRD 4b: Chat Agent

* Specifies the dedicated Phase 3 follow-up handler. After the critique report is delivered, the chat agent answers user questions about the findings using retained session context.
* Session context consists of the context reviewer's full output read from the dispatcher's in-memory copy (analysis_domain, analysis_type, extracted_context, reasoning_summary — the chat agent's sole source of submission context; raw input is never loaded; `context_log` is write-only in v1, with no fallback read path), the 7 critique reviewer reasoning summaries read from reviewer_log, and the assembled report (critique_log report-level fields + reviewer_log findings — there is no final_report blob, XC-1).
* The chat agent does not produce new analysis, re-invoke reviewers, or accept new submissions. It is a conversational explainer scoped to the critique just delivered.
* Defines scope boundaries and redirect behavior for out-of-scope questions (new analysis requests, re-running reviews, unrelated questions). Out-of-scope responses include constructive next-step guidance.
* All follow-up turns are logged to chat_log (PRD 9), one row per turn.
* There is no idle timeout (per PRD 4/4b): a session lasts as long as the user keeps the app open and the Machine runs, ending when its SSE connection closes (the user leaving, or the client closing the prior stream on a new submission — PRD 10 owns that close) or the Machine restarts. In-memory context is evicted at session end; session context is in-memory only in v1, with the UI showing a session-expired state (report still saved) after a restart. There is no per-attachment opt-out or background deletion sweep in v1 — attachments follow the standard 90-day retention, and full data deletion (Q9-1/Q9-2) is the only user-facing removal path (PRD 9, Q9-9).
* Includes system prompt design requirements, Anthropic API caching strategy, and grounding rules that prevent fabrication of findings not present in reviewer output.
* Dependency Note: PRD 4b can be developed in parallel with PRDs 5 and 6 (reviewer prompts), since the chat agent operates on reviewer output, not reviewer internals. However, integration testing requires at least one functioning reviewer to produce realistic session context.

PRD 5: Prose-Native Reviewer Specifications (Categories 1–3)

* Delivers reviewer implementation for Measurement, DGP (Data Generating Process), and Causality.
* Includes reviewer prompt designs, expected reasoning approach, schema conformance rules, and confidence calibration mechanisms.
* Each reviewer is an opaque async function conforming to the stable reviewer interface defined in PRD 4.

PRD 6: Computation-Native Reviewer Specifications, v1 Treatment (Categories 4–7)

* Covers reviewer implementation for Sample Size/Variance, Missing Data, Outliers, and Data Visualization in the absence of real computation (v1 = no data access).
* Resolved: these four reviewers are **not** labeled "preliminary" in v1 — instead a single flat report-level disclaimer plus limitation-aware reviewer prompts carry the v1 constraint (PRD 3 / PRD 6). Figure/image upload and the multimodal Data Visualization reviewer **ship in v1** (XC-7); the dispatcher fetches the figure bytes from Storage and passes them to the reviewer (Q6-4).
* All reviewer findings must strictly conform to the output contract defined in PRD 3.
* Each reviewer is an opaque async function conforming to the stable reviewer interface defined in PRD 4.

PRD 7: Evaluation Framework & Ground Truth Corpus

* Builds the corpus from **minimal-edit pairs** of real AI-tool analyses (`circuit/samples/analyses/`): a verified one- or two-sentence edit injects or repairs exactly one rubric failure mode, so labels are known by construction — valid because v1 reviewers' rubrics judge the text, not the data.
* Scores each reviewer as a binary detector on (analysis version × failure mode) units — a 2×2 per reviewer, recall-primary, precision secondary — counting a finding only if it addresses the edited passage.
* Measures rubric adherence (Level 1) and explicitly not rubric validity (Level 2, a separate expert review).
* Prompt iteration runs on a dev split in CI; a frozen held-out split, split by original analysis, is used only to promote a prompt version.
* Evaluation harness runs as SQL queries against `reviewer_log`, enabled by PRD 4's per-reviewer persistence model.
* Severity, grounding, remedy, report-level stability, and chat-agent evaluation are TK.
* Dependency Note: PRD 7 is a v1-roadmap deliverable outside the public-beta milestone. The beta ships with a manual smoke-test pass over a small example-case set in its place; corpus development is the first post-beta priority, since reviewer prompts have no objective quality signal until it exists.

---

## Tier 4 — Operational Plumbing

PRD 8: Rate Limiting & Request Lifecycle

* Defines the atomic "request."
* Implements per-user daily limits.
* Rate limit counters persist in Supabase Postgres.
* Documents the UI/UX for informing users they have exceeded limits.

PRD 9: Data Logging & Privacy

* Owns the authoritative logging schema for all Circuit tables: `submissions` (parent, one row per submission) plus the children `submission_text` (raw pasted text), `critique_log` (report-level data only — no `final_report` blob, XC-1), `context_log` (context reviewer output), `reviewer_log` (one row per critique reviewer per submission), `submission_attachments` (one row per uploaded file), `chat_log` (one row per follow-up turn), and `user_feedback` (thumbs up/down on findings — voting is for findings only), plus the standalone content-addressed `prompts` registry (one row per distinct reviewer prompt, keyed by `prompt_hash` — not a child of `submissions`, and exempt from the retention scrub).
* Logging is mandatory with disclosure for v1. May shift to opt-in for v2.
* Details data retention practices and privacy policy requirements.
* Specifies all in-product disclosure requirements for users at the point of submission.

PRD 11: Error Logging & Dev Notification

* Adds a near-real-time alerting layer on top of the PRD 9 logging schema: when a reviewer exhausts its retry budget and the dispatcher (PRD 4) writes a terminal failure `status`, an in-process notifier pushes an alert to the developer instead of letting the failure sit in a log row.
* Owns failure classification (single-reviewer vs. submission-fatal vs. systemic), the alert payload, throttling/deduplication, and channel delivery. Explicitly excludes the "not an error" states — `reviewer_log.no_findings` and a correct context-reviewer rejection (`context_approved = False`) never alert.
* Does **not** redefine any schema (PRD 9), retry/timeout logic (PRD 4), or user-facing error UX (PRD 10). PRD 4 emits the signal; PRD 11 notifies.
* Notification is best-effort and strictly off the review critical path — a down channel never affects a user's report. Throttle state is in-memory for v1, matching the single always-on Machine's disposable in-memory state (a restart resets it).
* Dependency Note: PRD 11 depends on PRD 4's terminal `status` emission and PRD 9's `status` enum semantics. Low build cost; can land any time after the dispatcher's failure-isolation path exists. Operationally valuable before the first live users.

---

## Tier 5 — User-Facing Experience

PRD 10: Web Application & User Experience

* Merges submission interface and report display into one continuous product flow.
* Submission: input interface, submit action, and loading/streaming state.
* Error handling: input validation errors (Gate 1), context reviewer rejections (Gate 2), server errors, rate-limit state.
* Findings/Report UI: per-finding rendering, group and sort by severity, clear explanation plus next-step guidance, results summary (verdict, count, highest severity), distinct "walk away" outcome framing, and the non-blocking review notice shown when the context reviewer reviewed only the English portion of a mixed-language submission (PRD 4a `review_notices`).
* Note on consolidation: This unified PRD ensures no coordination overhead between the two most coupled user-facing surfaces.
* Follow-up conversation interface: after the initial report is displayed, the user can submit follow-up questions to the chat agent. The UX must make clear that follow-up responses draw on the original review context, not a new analysis.
* Web interface stack: Vite + React + TypeScript + Tailwind (see PRD 10, Technical Considerations)

---

## Notes on Ordering & Dependencies

1. Foundational: The Technical Architecture Spec must precede any PRD implementation. It reflects the async Python dispatcher architecture (the Claude Agent SDK is not used).
2. Inputs and Outputs First: PRDs 2 and 3 (Input Handling & Severity Taxonomy) must be drafted and settled prior to any engine/reviewer work — reviewer logic and dispatch cannot be scoped absent these contracts.
3. Context Reviewer Before Critique Reviewers: PRD 4a (Context Reviewer) must be specified before PRDs 5 and 6 can be integration-tested, since it gates whether critique reviewers are invoked at all. However, PRD 5/6 prompt engineering can begin in parallel with PRD 4a.
4. Chat Agent Parallel Development: PRD 4b (Chat Agent) can be developed in parallel with PRDs 5 and 6, since it consumes reviewer output, not reviewer internals. Integration testing requires realistic reviewer_log and critique_log data from at least one functioning reviewer.
5. Taxonomy as Blocker: PRD 3 is a hard prerequisite for PRDs 5 and 6; reviewer outputs are not designable until severity taxonomy is final.
6. Evaluation Timing: PRD 7 (Evaluation Framework) is deferred past the public beta; the beta relies on a manual smoke-test pass over a small example-case set, and PRD 7 is the first post-beta priority.
7. User Experience: PRD 10 (Web App & UX) proceeds independently of PRD 7's timing; the two operate on separate deliverable axes.

---

This document reflects the current best understanding of how to break v1 of Circuit into actionable, logically sequenced PRDs. It will be updated live as requirements, design decisions, and open questions are resolved.