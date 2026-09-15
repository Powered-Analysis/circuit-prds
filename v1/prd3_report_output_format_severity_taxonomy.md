# Circuit v1 — PRD 3: Report Output Format & Severity Taxonomy

#### tl;dr

This PRD defines the data contract for Circuit's critique report — the per-finding schema, the report-level schema, and the severity taxonomy that every reviewer and the dispatcher must conform to. The schema is designed to be durable from v1 through v3 (only evidence depth changes by version), so it functions as the single source of truth that synchronizes reviewer engineering, dispatcher aggregation, evaluation logs, and the UI renderer.

------
#### Goals

##### Business Goals

* Define a version-stable output schema that holds from v1 through v3 without breaking changes or migration debt.
* Establish a severity taxonomy that maps to real business decisions (act / act-with-caveats / don't act), not internal engineering classes.
* Lay the foundation for consistent evaluation logs and stakeholder reporting across submissions over time.

##### User Goals

* See an overall verdict (Good to Go / Needs Revision / Walk Away) prominently at the top of every report.
* For each finding, see what was flagged, how serious it is, where in the analysis it occurs, and a clear next step (detailed remediation prompts are generated on demand via the chat agent, PRD 4b).
* Trust that a zero-finding report is meaningful — not just a silent pass.

##### Non-Goals

* No reviewer prompt logic or detection methodology — owned by PRDs 4–7.
* No visual/UX rendering decisions — owned by PRD 10.
* No dispute, feedback, or correction workflows — this PRD defines a read-only output schema. (Users do, however, get a lightweight way to flag a finding they believe is wrong: a per-finding thumbs up/down logged to the `user_feedback` table — finding referenced by `request_id` + reviewer category + `finding_index`; the table is owned by PRD 9 and the UI control by PRD 10.)
* No per-reviewer iterative interaction in v1 — follow-up is handled by the chat agent (PRD 4b) reading stored reviewer reasoning summaries, not by re-invoking reviewers.

-----
#### User Stories

* As a user, I want to see an overall verdict at the top of my report, so I immediately know whether to act, revise, or walk away.
* As a user, I want each finding to identify its error category and severity, so I can prioritize my response.
* As a user, I want each finding to quote the exact part of my analysis it's flagging, so I can locate the issue without re-reading the whole document.
* As a user, I want a clear next step on each finding — with a detailed remediation prompt available from the chat agent when I need one — so I always know what to do.
* As a user, I want to be told plainly when an analysis is unsalvageable, so I don't waste time on ineffective revisions.
* As a user, I want to know when the reviewer does not have enough information to effectively evaluate the analysis, so I know how confidently to adopt the reviewers' suggestions.

-----
#### Functional Requirements

* **Per-Finding Schema** (Priority: P0)
  * A finding card is notification-sized — the user-facing fields below (Remediation Outlook, Evidence, Explanation, Next Step) target ~80 words combined, with a hard ceiling around 120, so the report can lay cards out two abreast (layout owned by PRD 10). One finding per problem: a card never folds two issues together or pads itself with a second example of the same issue; detail beyond the card belongs in the chat agent (PRD 4b).
  * **Error Category** — one of 7 inferential error classes: Measurement, DGP (Data Generating Process), Causality, Size and Variance, Missing Data, Outliers, Data Visualization. (Stored/wire enum values: `measurement`, `dgp`, `causality`, `size_and_variance`, `missing_data`, `outliers`, `data_visualization`.)
  * **Severity** — Critical or Standard (see taxonomy below).
  * **Title** — a reviewer-generated short label (aim for ≤ ~8 words): a plain-language noun phrase naming the specific problem — no jargon, not a full sentence. It is the finding's unique handle: category + severity alone cannot tell two findings in the same category apart, so the title must be specific enough to distinguish them and easy to skim. User-facing — rendered as the finding card's heading (PRD 10) and carried in the per-finding "Chat about this finding" prompt (PRD 4b).
  * **Remediation Outlook** — one short sentence (≤ ~12 words), a free-form reviewer assessment of how hard the finding is to fix, on a continuum from trivial to "cannot be remedied through ordinary revision." Replaces v1's rigid Low / Medium / High Friction tier: a directional read expressed in plain language rather than a fixed bucket. User-facing.
  * **Not Fixable** (boolean) — set `true` only when the reviewer judges the finding fundamentally unresolvable through ordinary revision (the analysis cannot support its conclusion no matter how it is reworked — e.g., the data never measured the thing the question asks about). Defaults `false`. Primarily a machine-readable signal: a finding that is both **Critical** and **Not Fixable** is what deterministically drives a **Walk Away** verdict (see Report-Level Schema). The reviewer sets the flag; no separate agent adjudicates it.
  * **Evidence** — a single direct quote (≤ ~25 words) of the one passage from the user's analysis that best grounds the finding — a quote, not a paraphrase, and never a chain of quotes or an exhaustive list of instances (the chat agent can supply the rest).
  * **Explanation** — 2–3 sentences (≤ ~50 words), no jargon: what is wrong and what it does to the conclusion, without restating the evidence.
  * **Next Step** — one concrete sentence (≤ ~20 words) the user can take back to their analytics tool. Detailed remediation prompts are generated on-demand via the chat agent (PRD 4b) through the per-finding "Chat about this finding" button (PRD 10). This keeps the report cleaner while still providing actionable next steps. (There is no pre-generated stakeholder-communication statement, at the finding or the verdict level — a user who needs help communicating a result asks the chat agent; see PRD 4b.)
  * **Reasoning Summary** (internal, required — one per reviewer return, not per individual finding) — a `reasoning_summary` field the reviewer emits as part of its structured output, recording how it reasoned to its findings, stored to `reviewer_log.reasoning_summary`. This is a required, non-empty schema field — not the model's native thinking block. (Opus 4.7/4.8 does not expose a verbatim chain of thought, so v1 does not depend on capturing the raw thinking block from the API response; the reviewer instead writes its own summary into the structured output.) Reviewers still run with `thinking: {type: "adaptive"}` and `output_config.effort` at the configurable reviewer effort (v1 default `medium`) as a reasoning aid that improves finding quality, and additionally request summarized thinking (`thinking: {display: "summarized"}`); the returned **thinking summary** is captured to `reviewer_log.thinking_summary` — a model-generated *summary* of the reasoning process, internal and distinct from this conclusion-level `reasoning_summary` (read on demand by the chat agent, PRD 4b / PRD 9). Never surfaced to users in v1. Used as Phase 3 chat agent session context.
* **Report-Level Schema** (Priority: P0)
  * **Overall Verdict** — Good to Go (no Critical findings — proceed, review findings) / Needs Revision (one or more Critical findings, all of them fixable — attention required before use) / Walk Away (a structural flaw that cannot be remedied through ordinary revision — do not act). Walk Away is a **report-level verdict only**; it is never a per-finding label. These are display labels; the stored/wire enum values are `good_to_go` / `needs_revision` / `walk_away` (PRD 9, technical architecture spec) — "Good to Go" is the presentation of the `good_to_go` value.
  * **Total Finding Count** by severity.
  * **Finding List** — a single report-level array spanning all categories, sorted by Severity (descending), then by Not Fixable (unfixable findings first) within a severity tier, then by canonical category order (the Error Category list above) as a deterministic tie-break — the most important and most consequential problems first, regardless of which reviewer raised them. Severity is the report's organizing principle; category is per-finding metadata (each finding carries its Error Category, rendered as a badge — PRD 10), never a grouping level that outranks severity. Reporting and ordering are orthogonal: the guarantee that no reviewer silently passes is carried by the Per-Category Outcome States below, not by organizing the findings list category-first. (Remediation Outlook is free-form and so is not a sort key.)
  * **Verdict Derivation Logic** — deterministic rules mapping a given finding set to a verdict (same findings → same verdict; see Technical Considerations for what "deterministic" does and doesn't cover). The full rule is settled, keyed entirely to Critical findings and their Not-Fixable flags: **Walk Away** iff at least one finding is both Critical and Not Fixable — a fatal error the analysis cannot recover from; otherwise **Needs Revision** iff at least one Critical finding is present (all of them necessarily fixable at this point); otherwise **Good to Go**. These three branches are exhaustive and mutually exclusive. Standard findings never move the verdict: any number of them — including Standard findings marked Not Fixable, which do not destroy the analysis — leaves a report Good to Go, and a Critical finding that *is* fixable routes to Needs Revision, not Walk Away. The verdict is computed deterministically from the reviewer-emitted severities and Not-Fixable flags — by the dispatcher once all reviewers finish or time out, written to `critique_log` as a report-level field — with no separate verdict agent.
* **Severity Taxonomy** (Priority: P0)
  * **Critical** — the error invalidates the core conclusion or would lead to materially wrong business decisions if acted upon. Demands early attention.
  * **Standard** — the error introduces meaningful uncertainty or plausible alternative explanations (still potentially actionable with caveats), OR is a methodological/best-practice gap that doesn't change the primary conclusion but should be noted.
* **Session Model** (Priority: P0)
  * **Phase 1 — context review.** Dispatcher sends validated input to the context reviewer (PRD 4a). On accept, extracted context is held in memory and persisted to `context_log` (PRD 9). On reject, the user sees a plain-English error and no critique reviewers are invoked.
  * **Phase 2 — concurrent critiques.** Input fans out to all 7 critique reviewers simultaneously (using `asyncio`), each receiving raw input plus the context reviewer's output. Each returns structured findings plus its `reasoning_summary` field; the dispatcher persists both to `reviewer_log` immediately on completion.
  * **Phase 3 — interactive follow-up.** A chat agent answers user questions using only the stored reviewer reasoning summaries and context (never re-invoking reviewers, never seeing raw input). There is no idle timeout; the session lasts as long as the user keeps the app open and the Fly.io Machine is running, ending only on connection close, a new submission, or a Machine restart (PRD 4/4b). The report remains visible and copyable/exportable so the user can carry it into another tool even after the session ends (the export excludes the context reviewer's extracted summary, which stays internal-only); after a Machine restart the UI shows a session-expired notice (PRD 10). A completed report is also addressable via a stable permalink for later recovery in v1 (mechanism owned by PRD 9 / PRD 10); the "previous reports in your account" history view is V2/V3.
* **Schema Conformance** (Priority: P0)
  * Reviewers must return JSON conforming to the per-finding schema. Non-conforming output triggers a `schema_error` status on the `reviewer_log` row and the category is skipped in the final report.
* **Per-Category Outcome States** (Priority: P0)
  * Every category resolves to exactly one of three outcomes, and each is surfaced to the user explicitly — never silently omitted. Telling the user *which* state a category landed in is what lets them decide whether to act, to dig into the raw data, or to resubmit.
    * **No finding** — the reviewer ran and found nothing of concern (`reviewer_log.status = no_findings`, an empty findings array). The report lists the passing category by name in the "What did Circuit check?" section (PRD 10); there is no user-facing per-category explanation of why it passed — the reviewer's `reasoning_summary` stays internal, as chat-agent context (PRD 4b).
    * **Insufficient information** — the reviewer ran cleanly but could not assess the category for lack of data or context (`reviewer_log.status = inconclusive`, PRD 9). Surfaced as "could not be evaluated — not enough information" — headline only, no subtext. Because nothing errored, resubmitting the same input will not change the outcome; the absence of a resubmit affordance carries that signal.
    * **Technical failure** — the reviewer errored or timed out (`reviewer_log.status` ∈ `timeout` | `schema_error` | `api_error`). Surfaced as "could not be completed — a technical error occurred," with resubmission guidance.
  * The failure-vs-insufficient-information distinction is the one that drives the user's resubmit decision: a technical failure is worth retrying; an insufficient-information outcome is not.

-----
#### User Experience

**Entry Point & First-Time Experience**

After submission and processing, the user is automatically shown the critique report — no extra clicks. The format is consistent and self-explanatory; a brief legend may appear on first view (owned by PRD 10).

**Core Experience**

* **Step 1: Report summary at the top.** Overall verdict in dominant typography, with a one-line "why this verdict" subtext templated deterministically from the finding counts by the same branch logic as verdict derivation — never LLM-generated, so the same findings always produce the same explanation (canonical copy in PRD 10). Finding counts by severity.
* **Step 2: Findings list.** One list across all categories, grouped under severity tiers (Critical findings, then Standard findings), not-fixable findings first within each tier — findings are never grouped by reviewer category. Each finding shows error category badge, severity label, a short plain-language remediation-outlook note (how hard it is to fix), evidence quote, plain-English explanation, and next-step guidance. A single flat disclaimer appears once on every report (placement owned by PRD 10): *"Circuit does not yet analyze raw datasets. These results are limited to what can be read from your analysis text and figures — treat them as a starting point, not a full data audit."* Reviewers that would normally need dataset access are additionally prompted to state, finding by finding, what they could not verify and what the user should check against the raw data (PRD 6).
* **Step 3: Action.** User follows the next-step guidance — asking the chat agent for a detailed remediation prompt when needed via the finding card's "Chat about this finding" button (PRD 10). On a Walk Away verdict there is no pre-generated stakeholder statement; a user who needs to explain the outcome to stakeholders asks the chat agent ("How do I communicate about this result?", a starter prompt — see PRD 4b).

**Edge Cases**

* **Zero-finding report** — explicit statement: "We didn't find any major problems in this analysis. That's not a guarantee it's perfect, but nothing we check for stood out." Passing categories are listed by name in the "What did Circuit check?" section (all seven, on a clean report) — there is no per-category explanation of why each passed; reviewer reasoning summaries stay internal, feeding the chat agent (PRD 4b).
* **Walk Away verdict** — a report-level verdict, surfaced in the summary treatment (PRD 10), with framing that is confident and actionable, never alarmist. It carries no pre-generated stakeholder-communication statement; communicating the outcome is handled in the chat agent, where "How do I communicate about this result?" is one of the always-available starter prompts (PRD 4b) — no special Walk-Away affordance is added. Walk Away is reached deterministically when at least one finding is both Critical and Not Fixable.

-----
#### Technical Considerations

* The schema defined here is the single source of truth for reviewers, the dispatcher, the chat agent, and the UI. Changes ripple across PRDs 4, 4a, 4b, 5, 6, 9, 10.
* There is no separate `final_report` blob. Per-reviewer findings persist to `reviewer_log` the moment each reviewer returns; `critique_log` holds report-level data only (verdict, finding counts by severity, highest severity, timing, and submission metadata), written once all reviewers complete or time out. The user-facing report is assembled at render time from the seven `reviewer_log` rows plus the `critique_log` report-level fields — assembly flattens the rows' findings into the single severity-sorted Finding List (see Report-Level Schema); the merged list exists only in the assembled report and the pre-rendered page, never as a persisted aggregation artifact, so the design stays DRY. The durable, recoverable artifact is a pre-rendered HTML page stored in Supabase Storage and addressable via the hashed `request_id` (XC-10), so report recovery does not depend on re-assembling from rows on each load.
* The reviewer `reasoning_summary` is a required, non-empty field on every return (including zero-finding returns), since it's the only context the Phase 3 chat agent has to answer questions about "clean" categories. Because it is an emitted structured-output field (not the native thinking block), the API guarantees the field is present; validation only needs to confirm it is non-empty. An empty `reasoning_summary` is a Pydantic semantic-validation failure and is handled by the standard single-retry path (PRD 4, Q4-1) — one retry, then the category is marked unavailable. This replaces the earlier rule that treated a missing/empty *thinking block* as a `schema_error`.
* Verdict derivation is deterministic *given a finding set* — the same findings always map to the same verdict. End-to-end determinism is not a goal: the reviewers themselves are non-deterministic, so identical submissions can yield different finding sets (and, on the margins, different verdicts). That marginal variation is acceptable; PRD 7 evals monitor verdict stability to catch serious drift.

-----
#### Integration Points

* **PRD 2 (Input Handling)** — the `evidence` field quotes from the validated input object PRD 2 produces.
* **PRD 4 (Async Dispatch)** — dispatcher persists per-reviewer findings to `reviewer_log`, computes the report-level fields to `critique_log`, and enforces schema conformance on returns.
* **PRD 4a (Context Reviewer)** — does NOT produce findings against this schema; its output contract is separate (see PRD 4a). Its `reviewer_log.findings` field is always null.
* **PRD 4b (Chat Agent)** — reads the report-level `critique_log` fields plus the `reviewer_log` rows (reviewer reasoning summaries and findings) and context reviewer output as Phase 3 session state.
* **PRD 9 (Data Logging & Privacy)** — owns the storage contract: `critique_log.verdict`, `critique_log.finding_count`, `critique_log.highest_severity`, `reviewer_log.findings` (JSONB), `reviewer_log.reasoning_summary` (TEXT), `context_log.reasoning_summary` (TEXT), and the `user_feedback` table (finding feedback — voting is for findings only). This PRD owns the schema structure; PRD 9 owns write timing and retention.
* **PRD 10 (Web Application UI)** — renders the report using this schema. All layout, typography, color, and copy-UX decisions live in PRD 10.

---
#### Outstanding Questions

* None — the verdict derivation rule (formerly Q3-1) is fully settled; see Report-Level Schema.
