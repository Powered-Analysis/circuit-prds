# Circuit v1 — Database Architecture (ER Diagram)

> Visual companion to `technical_architecture_spec.md`. The schema is **authoritatively owned by PRD 9** (logging tables) and **PRD 1** (`authorized_users`, `user_profiles`), with `rate_limits` owned by **PRD 8**. In any conflict, those PRDs supersede this diagram.

The single database in v1 is **Supabase Postgres**. The design principle is to separate *things given to us* (submission metadata on `submissions`, with the raw pasted text on `submission_text` and uploaded files on `submission_attachments`) from *things we create* (critiques, context output, reviewer runs — the child tables). `submissions` is the parent; every logging child references it via the `request_id` foreign key. The assembled report is **not** stored as a `final_report` blob (XC-1) — it is reconstructed from the seven `reviewer_log` rows plus `critique_log`'s report-level fields, and a pre-rendered HTML copy lives in Supabase Storage (XC-10).

## Entity-Relationship Diagram

```mermaid
erDiagram
    auth_users ||--o| user_profiles : "has profile (1:1)"
    auth_users ||--o| rate_limits : "has daily counter (1:1)"
    auth_users ||--o{ submissions : "submits (1:many)"
    authorized_users }o..o| auth_users : "matched by email (denylist)"

    submissions ||--o| submission_text : "pasted text (1:0..1)"
    submissions ||--o| context_log : "context review (1:0..1)"
    submissions ||--o| critique_log : "report-level data (1:0..1)"
    submissions ||--o{ reviewer_log : "7 critique reviewers (1:0..7)"
    submissions ||--o{ submission_attachments : "uploaded files (1:many)"
    submissions ||--o{ chat_log : "follow-up turns (1:many)"
    submissions ||--o{ user_feedback : "finding votes (1:many)"
    reviewer_log }o..o| prompts : "prompt provenance (soft, by prompt_hash)"
    context_log }o..o| prompts : "prompt provenance (soft, by prompt_hash)"

    auth_users {
        uuid id PK "Supabase Auth-managed"
        text email
    }

    authorized_users {
        text email PK "row created on first sign-in"
        boolean is_active "default true; denylist toggle"
        timestamp created_at
        timestamp deactivated_at "null unless revoked"
        text deactivated_by "operator id; null unless revoked"
    }

    user_profiles {
        uuid user_id PK,FK "FK to auth.users"
        boolean consent_granted "PRD9; default true"
        timestamp consent_timestamp "PRD9"
    }

    rate_limits {
        uuid user_id PK,FK "FK to auth.users"
        int daily_limit "default 10"
        int daily_used "default 0; atomic check-and-increment"
        date last_reset "lazy per-user reset on first request past UTC midnight"
    }

    submissions {
        uuid request_id PK "hashed UUID; FK in every child"
        uuid user_id FK "FK to auth.users"
        timestamp submitted_at
        boolean submission_validated "Gate 1 result"
        text rejection_type "Gate 1 reason; null if valid"
        text rejection_message "null if valid"
        text model_version "default reviewer model (v1 Opus); per-reviewer on reviewer_backend"
        enum capture_source "web_form | extension"
        text harness_run_id "optional; eval-harness tag (PRD 7); null in prod"
        text share_slug "public share link slug; null until owner opts in; unique when present"
    }

    submission_text {
        uuid request_id PK,FK "1:1 with submission; absent if attachment-only"
        text input_text "raw pasted text; nulled at scrub/deletion"
    }

    context_log {
        uuid request_id PK,FK "1:1 with submission"
        boolean context_approved "Gate 2 result"
        enum rejection_type "raw_data|conversational_prompt|non_analytical|incoherent|not_english|other"
        text rejection_message "retained; always null — copy rendered UI-side from rejection_type (PRD 4a Step 2b)"
        text[] review_notices "accept-path notices; v1: english_portion_only; empty on clean accept, null on reject (PRD 4a)"
        text analysis_domain
        text analysis_type
        jsonb extracted_context "5 fields per PRD 4a"
        text reasoning_summary "emitted output field; chat agent's sole submission context"
        text thinking_summary "summarized reasoning process; internal (PRD9)"
        enum status "success|timeout|schema_error|api_error|extraction_error"
        text error_detail
        timestamp started_at
        timestamp completed_at
        int latency_ms
        text reviewer_backend
        int tokens_in
        int tokens_out
        text prompt_hash "soft ref to prompts; content-addressed"
        text user_template_hash "soft ref to prompts"
    }

    critique_log {
        uuid request_id PK,FK "1:1; only after fan-out; report-level data only (no final_report blob)"
        enum status "in_progress|complete|partial_failure|failed|rate_limited"
        enum verdict "good_to_go|needs_revision|walk_away; walk_away = any critical + not_fixable finding"
        int finding_count
        enum highest_severity "critical|standard"
        timestamp report_return_time
        int latency_ms_token "to first streamed token"
        int latency_ms_total "to full report"
    }

    reviewer_log {
        uuid request_id PK,FK "composite PK with category"
        enum category PK "measurement|dgp|causality|size_and_variance|missing_data|outliers|data_visualization"
        enum status "success|timeout|schema_error|api_error|no_findings|inconclusive"
        jsonb findings "empty array on no_findings; null on fail/inconclusive"
        text reasoning_summary "emitted output field; read by chat agent"
        text thinking_summary "summarized reasoning process; read on demand by chat agent (PRD9)"
        text error_detail
        timestamp started_at
        timestamp completed_at
        int latency_ms
        text reviewer_backend "v1 Claude model; v2+ sandbox+claude etc."
        int tokens_in
        int tokens_out
        text prompt_hash "soft ref to prompts; content-addressed"
        text user_template_hash "soft ref to prompts"
    }

    submission_attachments {
        uuid id PK
        uuid request_id FK "FK to submissions"
        enum attachment_type "report | figure"
        text storage_url "Supabase Storage path; nullable post-scrub"
        text original_filename
        text mime_type
        int size_bytes
        int position "0-indexed upload order"
        enum validation_status "accepted|rejected_size|rejected_type|rejected_count"
        timestamp uploaded_at
    }

    chat_log {
        uuid id PK
        uuid request_id FK "FK to submissions"
        int turn_index "0-indexed"
        enum role "user | assistant | starter"
        text content "nulled at scrub/deletion"
        int cache_read_tokens "assistant turns only"
        int cache_write_tokens "assistant turns only"
        text prompt_hash "chat system-prompt hash; assistant turns only"
        timestamp created_at
    }

    user_feedback {
        uuid id PK
        uuid request_id FK "FK to submissions"
        enum target_type "always finding (chat_message value retired, unused)"
        enum reviewer_category "locates finding"
        int finding_index "0-indexed in reviewer_log.findings"
        uuid chat_log_id FK "retired chat-vote column; unused, always null"
        enum vote "up | down; changeable (upsert)"
        timestamp created_at
        timestamp updated_at
    }

    prompts {
        text prompt_hash PK "sha256 of assembled system prompt; content-addressed, per-reviewer"
        enum reviewer_category "7 categories or context"
        text system_prompt_text "exact system prompt; recoverable"
        text user_template_hash "sha256 of deterministic user-message template"
        text user_template_text "exact user-message template; recoverable"
        text model "raw"
        text effort "raw (e.g. high)"
        text thinking_display "raw (omitted | summarized)"
        int max_tokens "raw"
        jsonb output_schema "raw structured-output schema"
        timestamp first_seen_at
    }
```

## Reading the relationships

| Relationship | Cardinality | Notes |
| --- | --- | --- |
| `auth.users` → `user_profiles` | 1 : 0..1 | One profile per user; created at signup. Auth columns owned by PRD 1, privacy columns by PRD 9. |
| `auth.users` → `rate_limits` | 1 : 0..1 | One daily counter row per user, keyed by `user_id`. |
| `auth.users` → `submissions` | 1 : many | `submissions.user_id` FK. Every submission (including Gate-1 rejects) is logged. |
| `authorized_users` ↔ `auth.users` | matched by email | Not a hard FK — `authorized_users` is keyed by email and acts as a **denylist** (absence ≠ block; only an explicit `is_active = false` blocks sign-in). |
| `submissions` → `submission_text` | 1 : 0..1 | Raw pasted text split off for symmetry with attachments (Q9-8); absent when attachment-only. |
| `submissions` → `context_log` | 1 : 0..1 | Row exists only if the submission reaches the context reviewer (Gate 2). |
| `submissions` → `critique_log` | 1 : 0..1 | Row created only after the context reviewer **accepts** and the dispatcher fans out. Report-level data only — no `final_report` blob (XC-1). |
| `submissions` → `reviewer_log` | 1 : 0..7 | Long, not wide: one row per critique reviewer per submission. Composite PK = (`request_id`, `category`). |
| `submissions` → `submission_attachments` | 1 : many | PRD 2 allows multiple figures/reports per submission; written at upload time regardless of validation outcome. |
| `submissions` → `chat_log` | 1 : many | One row per Phase-3 follow-up chat turn. |
| `submissions` → `user_feedback` | 1 : many | One row per thumbs up/down on a finding (Q3-2; voting is for findings only — no chat-message votes); votes are changeable (upsert). |
| `reviewer_log` / `context_log` → `prompts` | many : 0..1 | **Soft** reference by `prompt_hash` (no hard FK, mirroring the denylist note) — a content-addressed link to the exact assembled prompt. `prompts` is a standalone registry, not a child of `submissions`. |

## Key structural decisions

- **`submissions` is the parent of everything.** Its logging children (`submission_text`, `context_log`, `critique_log`, `reviewer_log`, `submission_attachments`, `chat_log`, `user_feedback`) hang off `request_id`.
- **Context reviewer gets its own table** (`context_log`), *separate from* `reviewer_log`, because its role and schema differ materially — it is the gate + extraction step, not one of the seven critique reviewers.
- **`reviewer_log` is shared and "long, not wide"** — a single schema across all 7 critique reviewers (one row each) prevents schema drift and reduces joins; the composite PK enforces one row per category per submission.
- **Separation of input vs. output** — raw text lives on `submission_text` and files on `submission_attachments`; `submissions` holds only metadata. Critiques, context, and reviewer runs are derived artifacts on their own tables. The assembled report is reconstructed from `reviewer_log` + `critique_log` report-level fields (no `final_report` blob, XC-1), with a pre-rendered HTML copy in Supabase Storage keyed by `request_id` (XC-10).
- **`reviewer_backend` is free text** — lets v2 hybrid (LLM + R sandbox) and v3 external-API reviewers be logged without a schema migration; it is also the authoritative per-reviewer model record (Q4-4), with `submissions.model_version` the submission-level default (v1: Opus, XC-4).
- **`user_feedback` holds finding votes only** (voting is for findings only — the chat-vote path was retired; its `target_type='chat_message'` enum value and `chat_log_id` FK column remain in the deployed schema, unused, because migrations are additive). Findings have no unique id (they live in the `reviewer_log.findings` array), so votes are keyed by (`request_id`, `reviewer_category`, `finding_index`). Votes are changeable, so each target is a single upserted row (Q3-2).
- **`prompts` is a content-addressed registry, not a child of `submissions`.** Keyed by the per-reviewer `prompt_hash` (the address *and* identity of one assembled system prompt), it dereferences to stored prompt/template text so any logged result is recoverable; decoding config is stored raw (not hashed). `reviewer_log`/`context_log` link to it via a soft `prompt_hash` reference (no hard FK, to avoid write-ordering coupling), and it is exempt from the 90-day scrub (Circuit's own prompts, not user data).
- **Forward-compat** — JSONB on `extracted_context` and `findings` accommodates field-level refinement without migrations; the chat agent runs a fixed model (Sonnet 4.6) so no per-row model column on `chat_log` in v1.

## Mermaid syntax notes

Obsidian renders the diagram above natively. A few accommodations were made for Mermaid's `erDiagram` grammar, which does **not** map cleanly onto Postgres:

- `auth.users` is written `auth_users` (Mermaid entity names can't contain a dot).
- Composite and dual-role keys are tagged `PK,FK` (Mermaid supports only `PK` / `FK` / `UK` natively); `reviewer_log` shows `request_id PK` + `category PK` to denote its composite primary key.
- The `authorized_users ↔ auth.users` link uses a dotted relationship (`}o..o|`) to signal it is an email match / denylist, **not** an enforced foreign key.
