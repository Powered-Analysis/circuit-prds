# Circuit v1 — PRD 9: Data Logging & Privacy

#### tl;dr

PRD 9 defines the authoritative logging schema, retention policy, and disclosure requirements for Circuit v1. It owns the canonical table definitions (`submissions`, `submission_text`, `critique_log`, `context_log`, `reviewer_log`, `chat_log`, `submission_attachments`, `user_feedback`, `prompts`) plus the privacy-relevant fields on `user_profiles` (created by PRD 1). The schema separates *things given to us* from *things we create*: `submissions` is the parent (submission metadata), with the raw pasted text on `submission_text` and uploaded files on `submission_attachments`; the rest are children that reference it via foreign key. `critique_log` holds report-level data only (verdict, counts, metadata) — the user-facing report is assembled from the seven `reviewer_log` rows and persisted as a pre-rendered HTML page in Supabase Storage (XC-1 / XC-10), not stored as a `final_report` blob. `context_log` is dedicated to the context reviewer (different schema from reviewer_log). `reviewer_log` is shared across the 7 critique reviewers in long (not wide) form — composite key of submission UUID + reviewer category. v1 uses mandatory text logging with in-product disclosure; there is no per-attachment opt-out — attachments are stored under the standard 90-day retention policy, and a user who does not want their data stored requests full account/data deletion (Q9-1/Q9-2). The architecture anticipates a shift to opt-in consent for v2 as Circuit's user base grows.

------
#### Goals

##### Business Goals

* Establish a single authoritative logging schema all v1 PRDs conform to — eliminating ambiguity about what is stored, where, and when.
* Enable per-reviewer cost monitoring, per-submission quality evaluation, and per-user usage analytics directly from SQL — no custom tooling or data pipelines.
* Stay forward-compatible with v2 hybrid reviewers (mixed LLM + sandbox) and v3 MCP integration without table migration.
* Define a defensible privacy posture that satisfies disclosure requirements and anticipates the v2 consent-model shift.

##### User Goals

* Understand exactly what Circuit stores before submitting — disclosure is brief, plain-language, and visible (not buried in a TOS).
* Trust that submissions are used only for review delivery, quality improvement, and evaluation — never used to train models, and never shared externally except a report the user deliberately publishes via an opt-in public share link.
* Understand retention windows and what happens to data afterward.
* Be able to delete all submitted data at any time from account settings, ahead of the standard retention window.

##### Non-Goals

* No UI/UX for disclosure rendering — owned by PRD 10. This PRD specifies content; PRD 10 specifies placement and form.
* No analytics dashboards or reporting views — raw schema only.
* No Supabase project setup, table creation commands, or migration tooling — those live in the Technical Architecture Spec.
* No rate-limit counters or enforcement logic — that's PRD 8.

-----
#### User Stories

**User**

* As a user, I want a clear statement about what Circuit logs before I submit, so I can make an informed decision about what I paste or upload.
* As a user, I want confidence that proprietary business data in my submission isn't shared with other users, used for AI training, or accessible outside the Circuit team — unless I deliberately generate a public share link for one of my reports.
* As a user, I want to know how long my data is retained and what happens at that point.
* As a user, I want to delete all of my data at any time from account settings, so I can submit sensitive documents knowing removal is always in my control.

**Circuit developer / evaluator**

* As a developer, I want to query per-reviewer latency, token usage, and failure rates from a single table — no custom instrumentation.
* As a developer, I want every submission (including rejected ones) logged with enough context to diagnose validation issues.
* As an evaluator, I want to run the PRD 7 harness entirely as SQL queries against `reviewer_log` joined to `context_log`.

-----
#### Functional Requirements

**submissions** (Priority: P0) — parent table, written on receipt. One row per submission attempt, validated or not. Rejected submissions get a row with `submission_validated = False` and no child rows — except `submission_attachments`, which records a metadata row for every uploaded file regardless of outcome (with no Storage upload for a rejected submission; see that table).

| Column                 | Type             | Description                                                                                                      |
| ---------------------- | ---------------- | ---------------------------------------------------------------------------------------------------------------- |
| `request_id`           | UUID, PK         | Hashed unique submission identifier. Foreign key in every child table.                                           |
| `user_id`              | FK to auth.users | User who submitted the analysis.                                                                                 |
| `submitted_at`         | timestamp        | Submission receipt time.                                                                                         |
| `submission_validated` | boolean          | True if Gate 1 passed; False if rejected.                                                                        |
| `rejection_type`       | text             | Gate 1 rejection reason (e.g., `exceed_size_limit`, `blank_submission`, `invalid_file_type`). Null if validated. |
| `rejection_message`    | text             | Plain-English error returned to user on Gate 1 rejection. Null if validated.                                     |
| `model_version`        | text             | Default Claude model used for the **reviewers** on this submission — sourced from the runtime reviewer-model setting (v1: Opus at the configurable reviewer effort, default `medium` — PRD 4). The authoritative per-reviewer model is recorded on `reviewer_log.reviewer_backend` / `context_log.reviewer_backend` (Q4-4); this column is the submission-level default. The chat agent's model is separate and fixed (Sonnet 4.6, PRD 4b) — see the `chat_log` note. |
| `capture_source`       | enum             | Entry path the submission arrived through: `web_form` \| `extension` (PRD 2). |
| `harness_run_id`       | text             | Optional eval-harness run identifier (PRD 7, Q7-8). Null for production traffic; set when a submission is generated by the evaluation harness so eval rows stay filterable from real-user traffic. |
| `share_slug`           | text             | Unguessable slug minted when the owner generates a public share link for this report (`POST /api/reports/{request_id}/share`, idempotent). Null until the owner opts in — reports are private by default. Unique when present (partial unique index). The public route `GET /s/{share_slug}` serves the stored report HTML unauthenticated; deleting the row (full data deletion) kills the link. |

The raw pasted/typed text is **not** stored on `submissions` — it lives on its own 1:1 child table `submission_text` (Q9-8), mirroring `submission_attachments`. The `input_token_count` column was removed along with the on-receipt tokenizer step (Q4-3); Gate-1 size enforcement uses character count and file bytes (PRD 2), not tokenization.

**submission_text** (Priority: P0) — child, 1:1 with `submissions`, holds the raw pasted/typed analysis text split off from `submissions` for symmetry with `submission_attachments` (Q9-8). Absent when a submission is attachment-only.

| Column | Type | Description |
| --- | --- | --- |
| `request_id` | FK to submissions, PK | Foreign key + primary key (1:1 with parent submission). |
| `input_text` | text | Raw pasted/typed text. Nulled at the 90-day retention scrub or on full data deletion. |

**critique_log** (Priority: P0) — child, 1:1 with submissions that produce a report. Created at fan-out with `status = in_progress`; populated by aggregator on completion. If every critique reviewer fails, the dispatcher writes the terminal `status = failed` at the point it emits the review-failed event, so a dead review is never left indistinguishable from a live one. Not created if Gate 1 fails or the context reviewer rejects. Holds **report-level data only** — there is no `final_report` JSONB blob (XC-1): the user-facing report is assembled from the seven `reviewer_log` rows plus these report-level fields, and the durable, recoverable copy is a pre-rendered HTML page in Supabase Storage addressable via the hashed `request_id` (XC-10).

| Column | Type | Description |
| --- | --- | --- |
| `request_id` | FK to submissions, PK | Foreign key + primary key (1:1 with parent submission). |
| `status` | enum | `in_progress` \| `complete` \| `partial_failure` \| `failed` \| `rate_limited`. `failed` is the terminal status the dispatcher writes when **all** critique reviewers fail on a submission (PRD 11's submission-fatal case) — distinct from `partial_failure`, where a report still ships with ≥1 category unavailable. |
| `verdict` | enum | `good_to_go` \| `needs_revision` \| `walk_away`. Derived deterministically from the aggregated findings (no separate verdict agent); `walk_away` is set when any finding is both `critical` severity and `not_fixable = true` (PRD 3 / PRD 4). Null until aggregator finishes. |
| `finding_count` | int | Total findings in the report. Null until aggregator finishes. |
| `highest_severity` | enum | `critical` \| `standard`. Null until aggregator finishes. |
| `report_return_time` | timestamp | When the completed report was delivered. Null until aggregator finishes. |
| `latency_ms_token` | int | Wall time from submission to first streamed token. Null until first reviewer returns. |
| `latency_ms_total` | int | Wall time from submission to full report delivery. Null until aggregator finishes. |

**submission_attachments** (Priority: P0) — child, one row per uploaded file, written at upload time regardless of overall submission outcome. Every file in Supabase Storage must have a row here. Enables Gate 1's total-size cap by summing `size_bytes` per `request_id`.

| Column | Type | Description |
| --- | --- | --- |
| `id` | UUID, PK | Unique row identifier. |
| `request_id` | FK to submissions | Parent submission. |
| `attachment_type` | enum | `report` \| `figure`. |
| `storage_url` | text | Supabase Storage path. Nullable post-scrub (90-day retention scrub or full data deletion). |
| `original_filename` | text | User-facing filename as uploaded. |
| `mime_type` | text | File MIME type (e.g., `image/png`, `application/pdf`). |
| `size_bytes` | int | File size in bytes. |
| `position` | int | Upload order, 0-indexed. |
| `validation_status` | enum | `accepted` \| `rejected_size` \| `rejected_type` \| `rejected_count`. Set at upload time. |
| `uploaded_at` | timestamp | When the file was uploaded to Storage. |

Indexes: `(request_id, position)`, `(attachment_type)`, `(uploaded_at)`, and a partial index on `storage_url WHERE storage_url IS NOT NULL` for retention cleanup queries.

**context_log** (Priority: P0) — child, 1:1, dedicated to the context reviewer. Separate from `reviewer_log` because schema and role differ materially; shared execution-metadata column names where they overlap for cross-table queries. A context-reviewer rejection is `status = success, context_approved = False` — NOT a failure. `timeout`/`schema_error`/`api_error` indicate the reviewer itself failed to run. The context reviewer has **no `inconclusive` state**: it is a binary gate, so an "insufficient information to even assess" outcome surfaces as a rejection (`context_approved = False` with the appropriate `rejection_type`), not as an inconclusive run. The `inconclusive` status (PRD 3 / D8) is a per-critique-category outcome and lives only on `reviewer_log`.

| Column | Type | Description |
| --- | --- | --- |
| `request_id` | FK to submissions, PK | Foreign key + primary key (1:1 with parent submission). |
| `context_approved` | boolean | True if the context reviewer accepted the submission; False if rejected. |
| `rejection_type` | enum | Context-rejection reason: `raw_data`, `conversational_prompt`, `non_analytical`, `incoherent`, `not_english`, `other`. Null on acceptance. |
| `rejection_message` | text | Retained but always null — the context reviewer emits only `rejection_type`, and user-facing rejection copy is rendered UI-side from it (PRD 4a Step 2b). |
| `review_notices` | text[] (enum values) | Non-blocking accept-path notices the context reviewer emitted (PRD 4a). v1 enum: `english_portion_only` — a mixed-language submission was accepted and only its English portion reviewed. Empty array on a clean accept; null on rejection. User-facing copy is rendered UI-side from the value (PRD 4a Step 2a). Coarse categorical metadata (class 3), so it is preserved at the 90-day scrub and is queryable for gate evaluation (PRD 7). |
| `analysis_domain` | text | Subject-matter domain (e.g., marketing attribution, clinical efficacy). Null on rejection. |
| `analysis_type` | text | Methodology category (e.g., experimental, observational, descriptive). Null on rejection. |
| `extracted_context` | JSONB | Structured context for downstream consumers. Five fields per PRD 4a: `research_question`, `data_sources` (incl. time period and stated limitations), `hypotheses`, `analytic_methods`, `key_findings` — fields null/empty when unstated; JSONB allows field-level refinement without migration. Null on rejection. |
| `reasoning_summary` | text | Context-reviewer reasoning, emitted as a required, non-empty field in the structured output (per PRD 3) — not the model's native thinking block (Opus 4.7/4.8 exposes no verbatim chain of thought). Internal only. Always populated: on accept, its content is the chat agent's Phase 3 session context (delivered from the dispatcher's in-memory copy — in v1 `context_log` is a write-only record, not read back by the chat agent); on reject, retained for evaluation/monitoring (no chat agent runs). |
| `thinking_summary` | text | Summarized model reasoning for the context reviewer; internal — a model-generated *summary* of the reasoning process (Opus exposes no verbatim chain of thought), distinct from the conclusion-level `reasoning_summary`. Null on failure. |
| `status` | enum | `success` \| `timeout` \| `schema_error` \| `api_error`. |
| `error_detail` | text | Diagnostic info when status is not `success`. Null on success. |
| `started_at` | timestamp | Reviewer invocation time. |
| `completed_at` | timestamp | Reviewer return (or timeout) time. |
| `latency_ms` | int | Wall time for the context reviewer. |
| `reviewer_backend` | text | Backend identifier. v1: a Claude model string. |
| `tokens_in` | int | Input tokens consumed. |
| `tokens_out` | int | Output tokens consumed. |
| `prompt_hash` | text | sha256 of the context reviewer's fully-assembled **system** prompt (body + footers). Content-addressed **soft reference** to `prompts.prompt_hash` (no hard FK, to avoid write-ordering coupling). |
| `user_template_hash` | text | sha256 of the deterministic user-message **template** (the scaffolding around the submission, not the submission itself). Pairs with `prompt_hash` to identify the full deterministic input; soft reference to `prompts`. |

**reviewer_log** (Priority: P0) — child, one row per critique reviewer per submission, written the moment each reviewer returns (before aggregation, so partial results survive aggregator failure). Long, not wide — composite PK of `(request_id, category)` prevents schema drift across reviewers and reduces joins.

| Column | Type | Description |
| --- | --- | --- |
| `request_id` | FK to submissions | Parent submission. Composite PK with `category`. |
| `category` | enum | `measurement` \| `dgp` \| `causality` \| `size_and_variance` \| `missing_data` \| `outliers` \| `data_visualization`. Composite PK with `request_id`. |
| `status` | enum | `success` \| `timeout` \| `schema_error` \| `api_error` \| `no_findings` \| `inconclusive`. `inconclusive` is the **insufficient-information** outcome (PRD 3): the reviewer ran cleanly but could not assess the category for lack of data/context — a healthy, non-error state distinct from a technical failure (`timeout`/`schema_error`/`api_error`) and from a clean pass (`no_findings`). |
| `findings` | JSONB | Structured findings array (PRD 3 schema). Empty array for `no_findings`. Null on failure and on `inconclusive` (the reviewer produced no assessable findings). |
| `reasoning_summary` | text | Reviewer reasoning, emitted as a required, non-empty field in the structured output (per PRD 3) — not the model's native thinking block. Populated for `success`, `no_findings`, AND `inconclusive` (for `inconclusive` it carries the reviewer's reasoning for why it could not assess — read by the chat agent in Phase 3). Null on failure. Internal only. An empty value is a Pydantic validation failure handled by the standard single retry (PRD 3 / Q4-1), not a silent drop. |
| `thinking_summary` | text | Summarized model reasoning for this reviewer; internal, read on demand by the chat agent (PRD 4b) via `get_reviewer_thinking`. A model-generated *summary* of the reasoning process (Opus exposes no verbatim chain of thought), distinct from the conclusion-level `reasoning_summary`. Null on failure. |
| `error_detail` | text | Diagnostic info when status is not `success`. Null on success. |
| `started_at` | timestamp | Reviewer invocation time. |
| `completed_at` | timestamp | Reviewer return (or timeout) time. |
| `latency_ms` | int | Wall time for this reviewer. |
| `reviewer_backend` | text | Backend identifier. v1: always a Claude model string. v2+: `sandbox+claude`, `rules`, `external_api`, etc. Free text for forward-compat. |
| `tokens_in` | int | Input tokens consumed. Null for non-LLM backends. |
| `tokens_out` | int | Output tokens consumed. Null for non-LLM backends. |
| `prompt_hash` | text | sha256 of this reviewer's fully-assembled **system** prompt (body + footers). Content-addressed **soft reference** to `prompts.prompt_hash` (no hard FK, to avoid write-ordering coupling); per-reviewer, so one reviewer's hash moves independently of the others. |
| `user_template_hash` | text | sha256 of the deterministic user-message **template** (the scaffolding around the submission, not the submission itself). Pairs with `prompt_hash` to identify the full deterministic input; soft reference to `prompts`. |

**prompts** (Priority: P0) — a deduplicated registry of every distinct reviewer prompt Circuit has run. **Content-addressed:** the `prompt_hash` is both the address and the identity of one specific fully-assembled prompt; it dereferences to stored text, so the exact prompt behind any logged result is recoverable. Because a content-address is inherently *per-prompt*, `measurement`'s hash moves iff `measurement`'s assembled prompt changes — independent of the other six (a repo commit SHA can't do that; the content hash does it for free). Not a child of `submissions` (it holds Circuit's own prompts, not user data); `reviewer_log`/`context_log` reference it via a **soft** `prompt_hash` link (no hard FK).

| Column | Type | Description |
| --- | --- | --- |
| `prompt_hash` | text (PK) | sha256 of the reviewer's fully-assembled **system** prompt (body + footers). Per-reviewer, so one reviewer's hash moves independently of the others. |
| `reviewer_category` | enum | Which reviewer (same enum as `reviewer_log.category`), or `context` for the context reviewer. |
| `system_prompt_text` | text | The exact system prompt — makes the hash recoverable. |
| `user_template_hash` | text | sha256 of the deterministic user-message **template** (the scaffolding around the submission, not the submission itself). |
| `user_template_text` | text | The exact user-message template — recoverable. |
| `model` | text | Reviewer model (raw). |
| `effort` | text | Decoding effort (raw, e.g. `high`). |
| `thinking_display` | text | Thinking display setting (raw, e.g. `omitted` / `summarized`). |
| `max_tokens` | int | Output cap (raw). |
| `output_schema` | jsonb | The structured-output JSON schema (raw). |
| `first_seen_at` | timestamp | When this prompt was first recorded. |

Decoding config (`model`, `effort`, `thinking_display`, `max_tokens`, `output_schema`) is recorded as **raw values, deliberately not hashed**, so a human can read what settings produced a result. **v1 assumption (state explicitly):** decoding config is global/uniform per prompt, so a stable `prompt_hash` maps to a stable config — with one sanctioned exception: the single post-timeout retry runs at the reduced fallback effort (PRD 4), same prompt. That variance is recorded on the result row itself (`reviewer_log.reviewer_backend` = `<model>-fallback-<effort>`), not in this registry; if config ever varies more broadly without a prompt change, revisit whether config belongs in the row identity.

**chat_log** (Priority: P0) — one row per follow-up conversation turn. Written synchronously with response delivery. The chat agent runs on a fixed model — **Claude Sonnet 4.6** with 1-hour prompt-cache TTL (PRD 4b) — which is generally *not* the same as `submissions.model_version` (the reviewer model). In v1 the chat-agent model is a documented constant, not a per-row column; a `model_version` column is a v2 addition if the chat model becomes configurable.

| Column | Type | Description |
| --- | --- | --- |
| `id` | UUID, PK | Unique row identifier. |
| `request_id` | FK to submissions | Parent submission the conversation is about. |
| `turn_index` | int | Sequential turn number within the conversation. |
| `role` | enum | `user` \| `assistant` \| `starter`. `starter` marks a user turn submitted via a starter chip (PRD 4b) rather than typed — captured for analytics on starter usage; the assistant's reply is still `assistant`. |
| `content` | text | Message content for this turn. |
| `cache_read_tokens` | int | Anthropic prompt-cache read tokens (assistant turns only). Null for user turns. With the chat agent's 1-hour cache TTL (PRD 4b), reads should dominate after the first turn. |
| `cache_write_tokens` | int | Anthropic prompt-cache write tokens (assistant turns only). Null for user turns. Expected to be nonzero on the first turn (prefix write) and on a rare post-1-hour-idle re-write. |
| `prompt_hash` | text | `sha256(system_prompt)[:12]` of the chat agent's system prompt for this turn (assistant turns only; null for user/starter turns). Same self-versioning convention as `reviewer_log.prompt_hash`. |
| `created_at` | timestamp | Turn timestamp. |

**user_feedback** (Priority: P1) — child, one row per thumbs up/down a user leaves on an individual finding (Q3-2). Voting is for findings only — chat messages carry no voting control (decided on PR circuit#116, superseding the earlier Q4b-5 direction). Findings have no unique identifier (they live as a variable-length array in `reviewer_log.findings`), so finding feedback is keyed by `(request_id, reviewer_category, finding_index)`. A user may change a vote, so each target has at most one row (upsert) and `updated_at` tracks the last change.

| Column | Type | Description |
| --- | --- | --- |
| `id` | UUID, PK | Unique row identifier. |
| `request_id` | FK to submissions | Parent submission the feedback is about. |
| `target_type` | enum | Always `finding`. (The deployed enum also carries a `chat_message` value and the table a `chat_log_id` FK column from the retired chat-vote path — both unused and never written, retained because schema migrations are additive.) |
| `reviewer_category` | enum | Reviewer category locating the finding (same enum as `reviewer_log.category`). |
| `finding_index` | int | 0-indexed position within that reviewer's `reviewer_log.findings` array. |
| `vote` | enum | `up` \| `down`. Changeable — a re-vote updates this row. |
| `created_at` | timestamp | When the feedback was first left. |
| `updated_at` | timestamp | When the vote was last changed. |

Uniqueness: `(request_id, target_type, reviewer_category, finding_index)`, so a re-vote is an upsert rather than a new row. A user can also **clear** a vote (untoggle an accidental thumb): clearing deletes the row — an un-voted target is the absence of a row, so no "none" value is ever stored and the `vote` enum stays `up | down`.

**user_profiles — privacy fields** (Priority: P0) — PRD 9 owns these columns; PRD 1 creates the table. Both are written via `SUPABASE_SECRET_KEY`. v2 upgrade (mandatory ack → genuine opt-in) requires no schema migration — only application logic changes. (There is no `retain_attachments` column in v1: the per-attachment opt-out and its background-deletion sweep were retired — see Q9-9. Attachments follow the standard retention policy; full data deletion is the only user-facing removal path.)

| Column | Type | Description |
| --- | --- | --- |
| `consent_granted` | boolean, default True | v1: set True when the user acknowledges the disclosure. v2: represents active opt-in/out consent. |
| `consent_timestamp` | timestamp | When `consent_granted` was last set or changed. |
* **Write Timing — Progressive, Not Batch** (Priority: P0)
  * `submissions` on receipt → `submission_text` on receipt (if pasted text present) → `submission_attachments` at upload → Gate 1 validation → context reviewer → `context_log` on completion → if approved, `critique_log` created at fan-out → `reviewer_log` rows as each reviewer returns → `critique_log` report-level fields updated + report HTML written to Storage by aggregator → `chat_log` per turn → `user_feedback` on a thumbs up/down (upsert). The `prompts` registry is upserted whenever a reviewer runs a not-yet-seen `prompt_hash` (keyed on the content hash; a repeat prompt is a no-op).
  * **Audit writes are best-effort with respect to report delivery.** A failed `context_log` / `reviewer_log` write during dispatch is logged as a warning and never aborts a review that would otherwise succeed — the report is the product; a lost audit row is not review-fatal. (Report-level `critique_log` terminal statuses are still written by the dispatcher/aggregator as PRD 4/PRD 11 require.)
* **Consent & Disclosure Model** (Priority: P0)
  * **Mandatory text logging in v1.** All submission content, reviewer output, and chat turns are logged. Users cannot opt out of text-based logging.
  * **No per-attachment opt-out (Q9-9).** Attachments upload and process normally and are stored under the standard 90-day retention policy. v1 offers no granular attachment-only deletion and runs no background deletion sweep. A user who does not want their data stored requests full account/data deletion (Q9-1/Q9-2), which removes `submissions` + all linked child rows + Storage files.
  * **Canonical disclosure copy (ratified by Nicky, 2026-09-07).** The copy below is the canonical statement of Circuit's data policies — where any other statement in this PRD or another document conflicts with it, this copy wins. Two renderings (PRD 10 owns placement and form): a **first-time modal** carrying the full copy, and a **compact subsequent notice**.

    **First-time modal (full copy):**

    > Read this carefully before submitting private and/or sensitive data.
    >
    > **How Circuit Uses Your Data**
    >
    > When you submit a data analysis, both Circuit and a third-party AI provider (Anthropic) process your data. Circuit and Anthropic have independent policies for data retention and data use. By submitting your data to Circuit, you are agreeing to both parties' data retention and use policies. Avoid submitting information you are not permitted to share with third-party service providers.
    >
    > **Circuit Policies — Data Retention**
    >
    > Circuit stores your data, the written feedback Circuit generates about it (including any passages of your analysis that the feedback quotes), and any follow-up chat messages for up to 90 days, after which this data is permanently deleted.
    >
    > Your completed Circuit evaluation report is kept for as long as you keep your account, so you can return to it later using its saved link. If you choose to generate a public link for a report, anyone who has that link can view that report — including any passages of your analysis it quotes. Reports are private unless you do this. Your reports, and any public links to them, are deleted when you delete your data or your account.
    >
    > Circuit also retains, indefinitely, a limited set of non-identifying summary information about each review, such as the overall verdict, the number and severity of findings, and technical usage metrics (timing, volume). This information cannot be traced back to you or to the content of your analysis, and we use it to improve the quality of Circuit's reviews over time.
    >
    > You can delete all of your data at any time from your account settings, and deleting your account deletes your data as well. Either action permanently removes your submissions, the feedback generated about them, your reports, and your chat history, ahead of the retention periods above. We keep only a minimal record of your email address to note that the account was closed.
    >
    > **Circuit Policies — Data Storage and Security**
    >
    > Circuit stores your data using Supabase, a managed cloud database and storage provider, and runs its application on Fly.io, a cloud hosting provider. Both process your data on Circuit's behalf and under the retention and deletion terms described above, and both maintain SOC 2 Type 2 certification. Data is encrypted in transit and at rest. You can review each provider's security practices at https://supabase.com/docs/guides/security and https://fly.io/docs/security/security-at-fly-io/.
    >
    > **Circuit Policies — Data Use**
    >
    > Circuit uses your data only to produce your review, to improve the quality of Circuit's reviews, and to evaluate how well our system performs. Only the Circuit team can access it, with one exception you control: if you generate a public link for a report, anyone who has that link can view that report. Apart from a report you choose to share this way, your data is never shared with other users or any outside party, and it is never used to train AI models.
    >
    > **Anthropic Policies (as of 6 September 2026) — Data Retention**
    >
    > Submitted data and Claude's responses are retained by Anthropic for up to 30 days, then deleted. When your analysis triggers Claude to run code in a sandboxed container, the container's data, including any files or intermediate outputs generated during execution, is retained for up to 30 days. (If a submission is flagged by Anthropic's automated safety systems, Anthropic may retain the associated inputs and outputs for up to 2 years, regardless of the retention periods above.)
    >
    > **Anthropic Policies — Data Use**
    >
    > Your data is not used to train Anthropic's AI models. Circuit has not opted into Anthropic's Development Partner Program or any other data-sharing arrangement for model improvement.
    >
    > For more information on Anthropic's Data Retention and Data Use policies, please see https://platform.claude.com/docs/en/manage-claude/api-and-data-retention.

    **Compact subsequent notice:**

    > Circuit stores your analysis, the feedback it generates, and your chat for 90 days, then deletes them; your report stays until you delete it or your account. Circuit also sends your submission to Anthropic, which retains it for up to 30 days. Avoid submitting information you're not permitted to share with third-party service providers. [Full data policy →]

    The Anthropic-policy statements are dated ("as of 6 September 2026"); re-verify them against Anthropic's current documentation before launch and at any Anthropic policy change.
  * Disclosure must be visible at or before first submission — not behind a link or TOS. Repeat submissions don't require re-ack. One disclosure per user.
  * v1 rationale: Circuit is an early-stage standalone tool with open self-service signup (PRD 1), reached by users the operator points to the URL, not a mature commercial SaaS. Signup is open self-service rather than a gated roster, so clear up-front disclosure — not a known-audience assumption — is what carries the privacy posture in v1. v2 shifts to opt-in consent as the user base grows.
* **Data Retention** (Priority: P1) — the canonical disclosure copy above is the governing statement; this section maps it onto the schema. The window is **90 days from submission date**, and the terminal action for user content is **permanent deletion** (not anonymization). Three retention classes:
  1. **Deleted at 90 days** — the submitted data, the written feedback Circuit generates about it (including any quoted passages), and chat.
  2. **Kept until the user deletes their data or account** — the pre-rendered report HTML in Supabase Storage (XC-10), addressable via its private permalink and, when the owner has generated one, via a public share link (`share_slug`). It is the one artifact that retains generated-feedback content past 90 days, deliberately, under the user's own control; it is removed by `delete_user_data` (Q9-1/Q9-2), never by the scrub. Deletion also kills any public share link, since the link resolves through the deleted row.
  3. **Retained indefinitely** — non-identifying summary information per review (verdict, finding counts and severities, timing/volume/usage metrics) used to improve and evaluate Circuit. Nothing in this class can reproduce user content or generated feedback.

  Per-table action at the 90-day scrub:
  * **submissions** — preserve the row (class 3 metadata: timestamps, validation outcome, model/version, capture source); null `rejection_message` (user-facing copy that can echo submitted filenames/content). `user_id` is retained while the account exists — it is what keeps the report permalink and history reachable (class 2); it is removed with everything else at full data deletion.
  * **submission_text** — null `input_text` (class 1: the submitted analysis).
  * **submission_attachments** — delete the Storage files, null `storage_url` and `original_filename` (a user-chosen filename can itself be identifying). Preserve the non-identifying metadata (`attachment_type`, `mime_type`, `size_bytes`, `position`, `validation_status`, timestamps).
  * **context_log** — null `extracted_context`, `reasoning_summary`, and `thinking_summary` (all class 1: generated content that quotes or paraphrases the submission — deletion is unconditional; the earlier Q9-11 "sample and maybe preserve" rule is retired). Preserve `analysis_domain` / `analysis_type` / `review_notices` (coarse categorical labels, class 3) and all execution metadata.
  * **reviewer_log** — null `findings`, `reasoning_summary`, and `thinking_summary` (class 1: the written feedback, including evidence quotes; unconditional, Q9-11 retired). Preserve `status`, latency, token counts, `prompt_hash`, `user_template_hash`, and `error_detail` (technical diagnostics, class 3). Severity-level aggregates survive on `critique_log`.
  * **critique_log** — preserve in full: this table *is* the indefinitely-retained summary record (verdict, `finding_count`, `highest_severity`, timing).
  * **chat_log** — null `content` (class 1: the conversation text; users may share sensitive context in conversation). Preserve `turn_index`, `role`, `cache_read_tokens`, `cache_write_tokens`, `prompt_hash`, and `created_at` (per-turn cost and conversation-shape metadata, class 3) — the same null-and-preserve pattern as `reviewer_log`/`context_log`.
  * **user_feedback** — preserve in full (votes and indices only; non-identifying, class 3).
  * **prompts** — exempt; **preserved as-is, never scrubbed** (Circuit's own prompts, not user data).
  * **Report HTML (Supabase Storage)** — untouched by the scrub (class 2; removed only by full data/account deletion).
  * Calendar-based, rolling daily purge (not per-group).

-----
#### User Experience

PRD 9 doesn't own user-facing UX. Content requirements PRD 10 must implement:

* **First submission** — disclosure visible before submit. PRD 10 picks the form (persistent banner, one-time modal, inline notice).
* **Ongoing** — no further consent interaction. Logging is silent. There is no per-attachment preference to manage (the `retain_attachments` opt-out was retired — Q9-9).
* **Data access** — the only user-facing data control is a "delete my data" action in user settings (Q9-2), which triggers full account/data deletion (Q9-1). No self-service export in v1.
* **Report recovery** — a completed report is retrievable later via a stable permalink that reuses the hashed `request_id` and serves the pre-rendered HTML page from Supabase Storage (XC-10). A light in-account submission-history view (the list of a user's prior reports) is in v1 scope; the fuller history experience is V2/V3.
* **Public sharing (opt-in)** — from the history view the owner can generate an on-demand public share link for a report (`/s/{share_slug}`, an unguessable capability URL, served unauthenticated with `X-Robots-Tag: noindex`). The control carries an explicit point-of-share disclosure — "anyone with this link can view this report" — and reports stay private unless the owner does this. PRD 10 owns the surface.

-----
#### Technical Considerations

* **Auditing scope (Q4-2):** there is no special compliance carve-out on persisting in-progress reviewer/context outputs in v1 — `reviewer_log` and `context_log` persist in full by default, with no redaction layer and no per-user persistence opt-out (either would break the PRD 7 evaluation, which depends on faithful per-reviewer outputs). The privacy posture rests on the controls defined in this PRD (disclosure; access limited to the Circuit team plus any report the owner deliberately publishes via an opt-in share link; no model training; the 90-day deletion scrub; and the full data-deletion path), not on restricting what is logged. The residual risk of `reasoning_summary` echoing user phrasing is closed by the scrub deleting it unconditionally at 90 days. Revisit at the v2 opt-in-consent shift.
* All writes use `SUPABASE_SECRET_KEY` (never the publishable key).
* **Logging hygiene — credentials never reach the server logs.** The chat SSE stream carries the session token as an `access_token` query parameter (PRD 1's header-less `EventSource` grant), so uvicorn access-log lines are filtered before serving: the `access_token` value is replaced with `[REDACTED]`. No other logged surface carries a credential.
* JSONB for `findings` and `extracted_context` accommodates iteration without migration. (There is no `final_report` JSONB — the report is assembled from `reviewer_log` rows + `critique_log` report-level fields and stored as HTML in Storage, XC-1.)
* Schema treated as append-only: new columns OK, removals/renames require a versioned migration plan.
* `reviewer_backend` is free text (not enum) to accommodate v2 backends (sandbox+claude, rules, external_api) without migration.
* If v2 adds more gate-style reviewers, decide between extending `context_log` into a generic `gate_log` with a discriminator vs. dedicated tables per gate-reviewer type.
* Indexes: `submissions.user_id`, `submissions.submitted_at`, `submission_attachments.(request_id, position)`, `submission_attachments.attachment_type`, `submission_attachments.uploaded_at`, partial on `submission_attachments.storage_url`, `reviewer_log.request_id`, `reviewer_log.category`, `context_log.request_id`, `context_log.analysis_domain`, `critique_log.request_id`, `chat_log.request_id`, `user_feedback.request_id`, and a partial on `submissions.harness_run_id WHERE harness_run_id IS NOT NULL`.
* Soft size warning if `submission_text.input_text > 100KB` or `findings` JSONB exceeds a threshold — catches anomalies early.
* Volume estimate at v1 scale (50–200 users, ~10–50 submissions each): ~1k–10k `submissions` rows, ~7k–70k `reviewer_log` rows. Well within Supabase free tier (500MB).
* There is no per-attachment opt-out or background deletion sweep in v1 (Q9-9). Attachments persist under the standard 90-day retention and are removed either at that scrub or when a user requests full data deletion (Q9-1). This removed the earlier open question about a post-completion deletion delay.
* **Data deletion (Q9-1 / Q9-2).** Deletion scope is "everything except my email": `submissions` + all linked child rows (`submission_text`, `submission_attachments`, `context_log`, `critique_log`, `reviewer_log`, `chat_log`, `user_feedback`) + Storage files (uploaded attachments and the pre-rendered report HTML). Any public share links die with the `submissions` rows — a shared `/s/{share_slug}` URL stops resolving once the data is deleted. The user's email is retained as a deleted-user audit record; all other data is removed. The mechanism is a server-side `delete_user_data(user_id)` function, exposed to the user as a **fully self-service flow in v1**: the "delete my data" action (PRD 10 settings, Q9-2) calls an authenticated `DELETE /api/account/data` endpoint that runs `delete_user_data` for the calling user immediately — no operator involvement and no alert-and-wait step. (Decision on circuit#118: self-deletion must be available to the user in v1.) The same `delete_user_data(user_id)` function is additionally exposed as an operator-run CLI (`backend/scripts/delete_user_data.py`) for support-driven deletions — e.g. a user emails support instead of using the settings control. It is the identical deletion, invoked by the operator, not a separate code path.

-----
#### Integration Points

* **PRD 1 (Auth & Access Control)** — creates `user_profiles`; PRD 9 owns the consent/preference columns on it.
* **PRD 2 (Input Handling)** — validated submission metadata populates `submissions`; pasted text populates `submission_text`; uploads populate `submission_attachments`. Total-size cap can be enforced by summing `submission_attachments.size_bytes` per `request_id`.
* **PRD 3 (Report Output)** — defines the per-finding schema for `reviewer_log.findings` and the report-level fields on `critique_log` (there is no `final_report` blob, XC-1). The `user_feedback` finding-vote contract is PRD 3 (finding flag, Q3-2); PRD 10 owns the UI.
* **PRD 4 (Async Dispatch)** — defines when rows are written; PRD 9 defines what.
* **PRD 4a (Context Reviewer)** — writes to `context_log` (its own table, not `reviewer_log`).
* **PRD 4b (Chat Agent)** — writes to `chat_log` per turn; reads `reviewer_log` and `critique_log` as session context (the context reviewer's output comes from the dispatcher's in-memory copy — in v1 `context_log` is write-only, not read back by the chat agent); may fetch `reviewer_log.thinking_summary` on demand via the scoped `get_reviewer_thinking` retrieval tool.
* **PRD 7 (Evaluation Framework)** — runs SQL queries against `reviewer_log` and `context_log`. Schema design directly enables this. The optional `submissions.harness_run_id` column (Q7-8) keeps eval-harness submissions filterable from production traffic.
* **PRD 8 (Rate Limiting)** — may query `submissions.submitted_at` for daily counts but maintains its own counters separately.
* **PRD 10 (Web UI)** — owns disclosure rendering (first-login + settings page), the "delete my data" control in user settings (Q9-2), and the per-finding thumbs up/down controls that write to `user_feedback` (Q3-2; findings only — no chat-message voting). No `retain_attachments` opt-out UI in v1.
* **Supabase Postgres & Storage** — table storage + uploaded files.
* **Anthropic API** — submission content is transmitted on every reviewer/chat call; disclosure must reflect this.

---
#### Outstanding Questions

* **Supabase free-tier backup policy** — sufficient, or manual backup strategy needed?
