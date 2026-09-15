# Circuit v1 — PRD 4a: Context Reviewer

#### tl;dr

The context reviewer is the first reviewer the dispatcher invokes (PRD 4, Phase 1) after structural input validation passes (PRD 2). It serves three purposes: (1) gating — decides whether the submission is an analysis suitable for critique; (2) one-time extraction — parses attachments and pulls structured context **once**, held in memory and passed to the 7 critique reviewers so they don't each redo the work and never receive the raw attachments; (3) dual-purpose output — produces structured context that is the *sole* submission context for the Phase 3 chat agent and the structured fields (`analysis_domain`, `analysis_type`, `extracted_context`) the dispatcher passes to each critique reviewer (not the raw attachments, not the `reasoning_summary`; the Data Visualization reviewer also gets the figure image bytes).

------
#### Goals

##### Business Goals

* Reject out-of-scope submissions before critique fan-out, saving ~7x reviewer cost per rejected submission.
* Eliminate duplicated extraction work — any PDF parsing, attachment ingestion, or content normalization happens once.
* Produce structured metadata (domain, analysis type) that enables per-domain evaluation via SQL queries against `context_log`.
* Establish a clean architectural boundary: a single point of responsibility for "is this reviewable?" and "what is this about?"

##### User Goals

* Submissions that aren't analyses (raw data, conversational prompts, off-topic text) get a plain-English rejection within seconds — before any long review starts. ==We will need examples on either side of the borderline in our ground truth set
* Valid analyses get richer follow-up conversation because the chat agent has structured context.
* Context review is invisible on the happy path — the user just sees their submission enter the pipeline. The only user-visible context-reviewer outputs are a rejection message when the submission isn't reviewable and, when the reviewer accepted a mixed-language submission on the strength of its English portion, a non-blocking notice on the report saying so (`review_notices`, below).

##### Non-Goals

* No critique findings — the context reviewer never flags errors in the analysis (that's PRDs 5/6).
* No quality, correctness, or severity assessment — "is this an analysis?" is the only question it answers.
* No structural input validation (size, format, file type) — that's Gate 1 (PRD 2).
* Does not write to `reviewer_log` — the context reviewer has its own table (`context_log`, PRD 9) because its schema and role differ materially.

-----
#### User Stories

* As a user, I want my submission checked for suitability quickly, so I don't wait 60+ seconds only to learn it wasn't reviewable.
* As a user who pastes raw data by mistake, I want a clear explanation of why it was rejected and what to submit instead.
* As a user, I want the review process to understand the domain and methodology of my analysis without me specifying it — I just want to paste and go.
* As a developer, I want structured metadata (domain, type) I can query in SQL, so I can analyze performance across analysis domains.
* As a user, I want to distinguish "context reviewer rejected the submission" from "context reviewer failed to execute" in the logs, so I can measure rejection accuracy separately from system errors.
* As a developer, I want the context reviewer to conform to the same interface and structured-output contract as critique reviewers, so the dispatcher needs no special-case logic.

-----
#### Functional Requirements

* **Acceptance Criteria** (Priority: P0)
  * Submission contains interpretive or inferential content — conclusions, claims, or interpretations drawn from data, not just raw data or numbers.
  * A request embedded in the submission (e.g., a completed analysis ending "can you also check for outliers?") is not itself grounds for rejection — Circuit will not act on the request, but the reviewer sets it aside and evaluates what remains under the mixed-inputs rule. Only a pure request with no analysis attached is rejected (`conversational_prompt`).
  * Submission is substantively analytical (a single trivial sentence does not qualify, even if it clears Gate 1's minimum length).
  * A figure-only submission (chart, graph, or plotted relationship presenting a visual claim or trend) is accepted even with no accompanying text, so the Data Visualization reviewer can evaluate it. Lean overly permissive on attachment-only submissions — prefer a false acceptance to a false rejection (consistent with the borderline policy).
* **Rejection Criteria** (Priority: P0)
  * **Gating rule for mixed inputs** — a submission may meet the acceptance criteria in part and the rejection criteria in part. The context reviewer ignores the parts that meet the rejection criteria and evaluates what remains. The operative question: *after setting aside content that meets the rejection criteria, is there still a data-grounded claim, conclusion, or interpretation left to critique?* If yes, accept; if no, reject. (Framed as a property of the submission on purpose: the gate prompt cannot reference the critique-reviewer roster — see Technical Considerations — so the test cannot depend on knowing what the downstream reviewers are.)
  * Raw data without interpretation (e.g., CSV dump, spreadsheet screenshot, or a bare table of numbers with no narrative). Tables get contextual review: a statistical-test-output or summary/results table is analysis-related and accepted — only a clear raw-data dump is rejected.
  * Strictly conversational prompt or question (e.g., "Can you analyze my sales data?").
  * Content that isn't analytical in nature (meeting agenda, marketing email without analysis, fiction, code).
  * Incoherent or garbled text that can't be meaningfully evaluated.
  * Non-English content (`not_english`) — rejected only when there is essentially nothing in English to critique. Under the mixed-inputs rule, content in another language is set aside like any other rejection-criteria content: if a usable English analysis remains, the reviewer accepts it, reviews the English portion, and emits the `english_portion_only` review notice (see Structured Output Schema) so the partial review is transparent rather than silent.
  * **Does not reject based on:** analysis quality, unfamiliar domain, attachment presence/absence, or character count.
  * **Borderline policy:** err toward acceptance. A false rejection is worse than a false acceptance — downstream reviewers can handle weak analyses, but a rejected user may not return.
* **Structured Output Schema** (Priority: P0) — the reviewer returns the following (fields nulled per path, as noted):
  * `decision` (enum: accept | reject)
  * `analysis_domain` (text, free-form, e.g., marketing attribution, clinical efficacy, financial forecasting). Prompt normalizes the value to a short lowercase noun phrase to curb drift; enum deferred to v2 pending real-run domain distribution. Null on reject.
  * `analysis_type` (text, e.g., experimental, observational, descriptive, predictive, causal inference). Single primary type for v1; when several methods co-occur the prompt resolves them by a deterministic first-match precedence rather than a judgment call: (1) the study design that produced the data, when the conclusion rests on it (randomized experiment / A/B test, quasi-experiment, observational study) — a design outranks the statistical test used to evaluate it; (2) causal-inference methods on non-experimental data (RDD, difference-in-differences, IV, matching); (3) prediction/forecast methods (fitted predictive model, time-series forecast); (4) otherwise descriptive summary. Multi-type array deferred to v2. Free text, same normalization as `analysis_domain`. Null on reject.
  * `extracted_context` — structured extraction with five defined fields: `research_question` (the question(s) or motivation behind the analysis), `data_sources` (where, when, and what data — including the time period covered and any stated limitations), `hypotheses` (if applicable), `analytic_methods`, and `key_findings`. Fields are null/empty when the analysis doesn't state them. Emitted by the reviewer as a JSON string (the structured-output escape hatch — see Structured Output Contract), parsed and stored as JSONB, so field-level content can be refined after initial reviewer runs without a schema migration. Null on reject.
  * `extracted_text` (text) — the one-time transcription of attachment content (PDF/text/figure), emitted by the reviewer in the same call that gates and extracts. This is the "attachments parsed once" artifact (PRD 4): held in the dispatcher's in-memory copy and passed to the 7 critique reviewers *combined with* the pasted text (not replacing it), so no reviewer ever re-reads a raw attachment. Empty when there are no attachments or nothing transcribable. Not persisted to `context_log` in v1 — it lives only in the in-memory session state. Formats extracted server-side before the reviewer call (.docx via text extraction, .rtf via decoding — PRD 2) can fail on corrupt or unreadable bytes even though Gate 1 accepted the file: in that case the reviewer is **not** invoked — the dispatcher records `context_log.status = extraction_error` and ends the submission with the honest review-failed error, so unreadable content is never gated as "not an analysis" (PRD 2 honest gating). This is user-supplied bad input, not a system failure, and never alerts the operator (PRD 11).
  * `review_notices` (array of enum) — the reviewer's non-blocking accept-path output: transparency signals about *how* an accepted submission was reviewed, which never affect the gate decision. v1 defines one value, `english_portion_only`, emitted when the reviewer accepted a mixed-language submission by setting aside its non-English content and reviewing the English portion. Empty array on a clean accept (the common case); null on reject. The reviewer emits only the enum values — never user-facing copy — and PRD 10 renders each value from the canonical Step 2a copy, mirroring the `rejection_type` pattern. Persisted to `context_log.review_notices` (PRD 9) and carried to the frontend on the terminal `report` SSE event (Technical Architecture Spec). Not passed to the critique reviewers or the chat agent as a separate field — it is a user-facing transparency signal, not reviewer context. New values are added by amending this enum and the Step 2a copy table together, so a notice never ships without its rendering.
  * `rejection_type` (enum, per PRD 9) — the reviewer's reject-path output; it selects which canonical Step 2b message the frontend renders. Null on accept. The reviewer emits no user-facing rejection text: the `rejection_message` field is retained in the schema and `context_log` but is always null, and the reject-path `reasoning_summary` (a concise 1–2 sentence statement of why the submission was gated out) is the audit record for the decision.
  * The reviewer emits a `reasoning_summary` field as part of its structured output — internal narrative reasoning, never user-visible — stored to `context_log.reasoning_summary`. This is a required, non-empty schema field, not the model's native thinking block (Opus 4.7/4.8 does not expose a verbatim chain of thought, so v1 does not depend on capturing the raw block from the API response). The reviewer still runs with **adaptive thinking** at the configurable `context_reviewer_effort` (v1 default `medium`; per PRD 3) as a reasoning aid, and requests **summarized thinking** (`thinking: {display: "summarized"}`); the returned **thinking summary** is captured alongside `reasoning_summary` and stored to `context_log.thinking_summary` — a model-generated *summary* of the reasoning process, **not** a verbatim chain of thought (Opus 4.7/4.8 expose none). Always captured. On accept, read by the chat agent in Phase 3; on reject, still recorded to capture why the submission was gated out, for evaluation and monitoring — no chat agent runs on the reject path.
* **Structured Output Contract** (Priority: P0)
  * Single JSON schema via native structured outputs, with a `decision` enum (accept | reject) as the discriminator. Accept-only fields (`analysis_domain`, `analysis_type`, `extracted_context`, `review_notices`) are null on reject; `rejection_type` is null on accept, and the reviewer never emits `rejection_message` (user-facing copy is rendered UI-side from `rejection_type`, per Step 2b). The reviewer's reasoning is captured as a required, non-empty `reasoning_summary` field in the structured output (per PRD 3) — populated on both accept and reject. The dispatcher branches on `decision` — no separate accept/reject tools. Anthropic structured outputs requires `additionalProperties: false` on every object (open objects are unsupported), so `extracted_context` is declared as a **JSON-string field** holding JSON the reviewer writes — the outer schema is guaranteed, and the inner field set (the five fields above) is enforced by prompt + Pydantic rather than by the LLM output mechanism. The dispatcher parses it and stores it as JSONB; Pydantic does a loose check (valid JSON, the five known keys optional/nullable).
* **Reviewer Interface Conformance** (Priority: P0)
  * Same async signature as all other reviewers: `async def review(input: ValidatedInput) -> ReviewerResult`. The dispatcher contains a small amount of context-reviewer-specific logic (invoking first, reading the decision to gate Phase 2, holding output in memory, writing to `context_log` instead of `reviewer_log`) but treats the reviewer itself as opaque.
* **Rejection Path** (Priority: P0)
  * Dispatcher writes `context_log` row (`context_approved = False`, `rejection_type`, reasoning, execution metadata; `rejection_message` stays null). No `critique_log` row is created. No critique reviewers are invoked.
  * Frontend renders the canonical rejection copy inline, keyed by `rejection_type` (Step 2b is the source of truth; PRD 10 renders, does not reword).
  * User's original input is retained in the editable submission text area so they can edit and resubmit, paired with a visible clear/reset control (owned by PRD 10). Chat-log recovery is not used — the rejection path produces no chat session to recover from.

-----
#### User Experience

**Entry Point & First-Time Experience**

Context review is invisible on the happy path — no "context review" step appears in the UI. The user submits, and either the review begins (accept) or they see an inline error (reject). Rejection rendering reuses the Gate 1 inline error pattern from PRD 2.

**Core Experience**

* **Step 1: Submission passes Gate 1.** Dispatcher invokes the context reviewer (single LLM call, target median <5s).
* **Step 2a: Acceptance.** UI transitions to the loading/streaming state. Reviewer categories appear as pending. The context reviewer's acceptance is not surfaced, with one exception: each value in `review_notices` is rendered by PRD 10 as a single non-blocking notice at the top of the report when it arrives — informational, never an error, never a barrier to the report or the chat. Canonical copy per value (source of truth — PRD 10 renders, does not reword):
  * `english_portion_only` — "Only the English portion of this submission was reviewed. Circuit reviews analyses in English only, so content in other languages was set aside and isn't reflected in these findings."
* **Step 2b: Rejection.** UI renders the rejection message inline. Canonical copy per `rejection_type` (source of truth — PRD 10 renders, does not reword):
  * `raw_data` — "This looks like raw data rather than an analysis. Paste the AI's written interpretation or conclusions — not the underlying numbers — and we'll review it."
  * `conversational_prompt` — "This looks like a question or request, not a finished analysis. Run it in your AI tool first, then paste the results here and we'll review them."
  * `non_analytical` — "This doesn't appear to contain an analytical interpretation. Circuit reviews conclusions drawn from data — paste your analysis results and we'll take a look."
  * `incoherent` — "We couldn't quite make sense of this submission. Double-check that your full analysis pasted correctly, then resubmit."
  * `not_english` — "Circuit currently reviews analyses in English only. Paste an English-language version and we'll review it."
  * `other` — "This doesn't look like an analysis Circuit can review yet. Paste the AI's written conclusions or interpretation of your data and we'll take a look."
* **Step 3 (rejection path):** User edits and resubmits; the process restarts from Gate 1.

**Edge Cases**

* **Borderline submissions** — accept. A weak analysis is still an analysis; critique reviewers assess quality.
* **Mixed content (analysis + embedded raw data)** — accept. Critique reviewers instructed to ignore raw data.
* **Mixed-language submission (a usable English analysis alongside content in another language)** — accept and review the English portion, emitting the `english_portion_only` review notice. Reject as `not_english` only when essentially nothing in English remains after the non-English content is set aside. A purely English submission carries no notice.
* **Very short analyses (clears Gate 1, minimal substance)** — accept if there's a discernible claim or conclusion.
* **Multiple distinct analyses in one submission** — accept; extract context for all unless the prompt specifies otherwise. Flag as a test case.
* **Multi-format submissions (text + attachments)** — evaluate holistically.
* **Attachment-only submission (no text)** — allowed (PRD 2 / PRD 10). The gate evaluates the extracted attachment content: accept charts/graphs (visual claims) and analysis-related tables (statistical-test output, summary/results tables); reject only clear raw-data images. Err toward acceptance.
* **Approaching timeout** — overall progress indicator continues to communicate work-in-progress.

-----
#### Technical Considerations

* Implemented as a single Anthropic API call on **Opus** at the configurable `context_reviewer_effort` (v1 default `medium`; same model as the 7 critique reviewers in v1, per XC-4) with a system prompt, a structured-output schema (single `decision`-discriminated object), and the validated input. The gate classifies and extracts rather than deliberates, and Phase 1 is serial — its latency is all user wall-clock — so it does not need a higher effort than the critique reviewers.
* The context reviewer is the primary latency contributor to time-to-first-finding, since critique reviewers can't start until it returns. Target median <5s, p95 <15s.
* Behavior is entirely prompt-determined — small prompt changes can have unpredictable effects on gate accuracy and extraction quality. Validate prompt changes against the PRD 7 ground truth corpus before deployment.
* The prompt is **source-agnostic** — it does not branch on which AI tool produced the analysis (ChatGPT, Claude, analytics platform). Circuit never collects the source tool (zero-config), so format variance (markdown, prose, tables, code blocks) is handled by robust prompting, and tool-output robustness is a corpus-coverage concern (PRD 7), not a code path.
* The system prompt must (a) gate accurately, (b) extract structured context on accept, (c) emit a substantive `reasoning_summary` field (per PRD 3) for chat agent use, and (d) emit `review_notices` only when the defined condition actually holds — a spurious `english_portion_only` on an all-English submission is a prompt defect to catch in the PRD 7 corpus (which should carry mixed-language cases on both sides of the `not_english` line). It must not reference critique categories or pre-judge findings.
* Extraction quality directly affects downstream reviewer performance and chat agent quality — should be evaluated as part of PRD 7.
* No additional PII is created beyond what PRD 9 specifies. Because `extracted_context` can quote user-submitted content (claims, data sources, named entities), it is treated as user content and nulled when PRD 9's 90-day deletion scrub runs — unlike the reviewer-generated metadata fields, which are preserved.

-----
#### Integration Points

* **PRD 2 (Input Handling)** — receives the validated input object; performs semantic validation as the second gate after Gate 1's structural validation.
* **PRD 4 (Async Dispatch)** — dispatcher invokes Phase 1, enforces the structured-output schema, applies retry logic, holds output in memory for Phase 2 handoff, writes to `context_log`, and carries `review_notices` through to the terminal `report` event and the pre-rendered report page.
* **PRDs 5 & 6 (Critique Reviewers)** — receive the context reviewer's one-time extraction (held in memory) plus its structured fields (`analysis_domain`, `analysis_type`, `extracted_context`) as user-prompt context — not the raw attachments, not the `reasoning_summary`. The Data Visualization reviewer additionally receives the figure image bytes.
* **PRD 4b (Chat Agent)** — sole submission context source for Phase 3; reads `analysis_domain`, `analysis_type`, `extracted_context`, `reasoning_summary` from the dispatcher's in-memory copy (in-memory only in v1 — there is no `context_log` fallback read path; `context_log` is a write-only record).
* **PRD 9 (Data Logging & Privacy)** — defines `context_log` schema, write timing, retention, and the `rejection_type` and `review_notices` enums.
* **PRD 10 (Web Application UI)** — renders the Step 2b rejection copy inline on reject, and the Step 2a review-notice copy at the top of the report when an accept carried one or more `review_notices`.
* **Anthropic API** — direct call (no Agent SDK) with native structured outputs (`output_config.format`) for schema enforcement.

---
#### Outstanding Questions

* **Domain-expert framing payoff** — telling critique reviewers to act as experts in the extracted `analysis_domain` will probably improve performance, but that may be an outdated prompting trick given current model capabilities. Test empirically via PRD 7.
