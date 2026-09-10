# Circuit v1 — PRD 7: Evaluation Framework & Ground Truth Corpus

#### tl;dr

PRD 7 specifies how Circuit v1's reviewer quality is measured: a **ground-truth corpus** of 35–45 annotated cases sourced from Data Colada, PubPeer, Andrew Gelman's blog, and methodology textbooks (plus adversarial and clean cases); an **evaluation harness** that submits cases through the real Circuit pipeline and computes metrics via SQL queries against `reviewer_log` and `context_log` (PRD 9); and two **report formats** — a developer-facing per-reviewer breakdown and a user-facing aggregate reliability summary. The protocol is **recall-primary** because missed errors are the higher-stakes failure mode. PRD 7 is a **v1-roadmap deliverable outside the public-beta milestone**: the beta ships with a manual smoke-test pass over a small example-case set in its place (circuit C38), and corpus + harness build is the first post-beta priority. The corpus build methodology is owned by `circuit/ground_truth_development.md`; this PRD formalizes the harness, scoring, and integration contract. **PromptLayer** is the evaluation tooling layer around the harness — it versions each reviewer prompt, hosts the ground-truth corpus as a versioned dataset, traces every reviewer LLM call in an eval run, and renders the scored batch-run and cross-run-diff dashboards. It sits in the offline eval loop only (dev machines / CI), never in the production request path; the recall/precision/F1 scoring itself remains the authoritative SQL join against `reviewer_log`/`context_log` (PRD 9).

------
#### Goals

##### Business Goals

* Produce measurable per-reviewer reliability data (recall / precision / F1 for each of the 7 critique reviewers plus the context reviewer) usable by both developers and the brand.
* Enable rapid prompt iteration — a prompt change can be re-evaluated against the locked corpus via SQL in minutes, not days.
* Establish a v1 baseline that makes v2's value proposition (R sandbox, expanded data access) legible against measurable improvement.
* Validate or invalidate Circuit's premise per category — what share of the error space prose-only detection can catch, per reviewer. Categories that score poorly become explicit v2 upgrade candidates.
* Generate honest, defensible marketing claims (the user-facing reliability summary) that can be cited externally without overstatement.

##### User Goals

PRD 7 has no direct user-facing surface in v1, but it enables:

* **Trust calibration** via a public reliability summary (landing page or onboarding copy) that gives accurate expectations.
* **Text-limited-reviewer context** — aggregate data shows users what PRD 6's computation-native reviewers actually catch from text and figures alone in practice.

##### Non-Goals

* No live production monitoring of reviewer behavior — that's part of PRD 9's tracking plan, queried ad-hoc.
* No runtime self-evaluation — Circuit does not assess its own findings live. Evaluation is offline, against a curated corpus.
* No corpus construction *labor* — owned by annotators (per `ground_truth_development.md`). PRD 7 specifies what the corpus must contain and how it's consumed.
* No user-facing rendering of reliability data on marketing surfaces — that's a marketing decision.
* No per-submission live feedback loops (thumbs up/down on findings) — v2.

-----
#### User Stories

**Circuit developer / engineer-PM**

* As a developer, I want to iterate on a reviewer's system prompt and immediately re-run the harness against the locked corpus, so I can see whether the change helped or hurt without constructing a new test set each time.
* As a developer, I want per-reviewer recall, precision, and F1 broken out by case type (single-error, co-occurrence, clean negative, near-miss adversarial), so I can diagnose where weakness lives.
* As a developer, I want a failure log listing each FN and FP with case ID and short description, so I can read individual reviewer outputs without joining tables by hand.
* As a developer, I want diff-able results between runs so I can quickly see whether a prompt change is a net win.

**Methodologist annotator**

* As an annotator, I want a clear annotation schema so my work is directly usable by the harness without transformation.
* As an annotator, I want a calibration session before independent work so we converge on interpretation of category boundaries.

**Product / brand owner**

* As a product owner, I want an aggregate reliability summary I can cite externally that's defensible and updates automatically as the harness re-runs.
* As a product owner, I want to know which reviewers are pulling Circuit's overall reliability down, so I can prioritize prompt iteration or v2 upgrades where it matters most.

-----
#### Functional Requirements

* **Ground-Truth Corpus Composition** (Priority: P0)
  * Target 35–45 cases distributed across case types: 7–14 single-error isolation (at least one per category), 10–15 co-occurrence, 5–7 clean / no-error negatives, 5–7 near-miss adversarial (look flawed but valid).
  * Sourcing tiers: Tier 1 (lowest cost — Data Colada, PubPeer, Andrew Gelman's blog, For Better Science), Tier 2 (low cost — methodology textbooks: Gelman & Hill, Hernán & Robins, Pearl & Mackenzie, Harrell, Van Buuren, Healy, Cairo), Tier 3 (moderate cost — field-specific methodology review papers, used to fill category gaps).
  * **Format coverage:** Tier 1/2 sources supply the *error content* as polished academic prose, but real submissions are AI-tool outputs (ChatGPT, Claude, analytics platforms) — chattier, markdown-heavy, "here's what I found" framing. A subset of cases should be presented in AI-tool output formats so the source-agnostic context-reviewer prompt (PRD 4a) and downstream reviewers are tested against the presentation variance they'll actually see, not just academic prose.
  * Full construction methodology is in `circuit/ground_truth_development.md`. PRD 7 owns the consumption contract.
* **Annotation Schema** (Priority: P0) — each case carries:
  * `case_id`, `source`, `domain`, `analysis_input` (PRD 2-shape), `present_categories` (array of 7 category enums; empty for clean negatives), `present_categories_detail` (per-category: description, acceptable_corrections, difficulty: obvious/moderate/subtle), `case_type` (enum), `visibility` (which input types — text/report/figure — would expose each error), `adversarial_rationale` (near-miss cases only), `annotator_notes`, `reviewed_by`, `corpus_version`.
  * **Critical-severity and `not_fixable` flags:** annotations flag critical-severity issues and flag the `not_fixable` cases that are most important to test, so verdict derivation (Walk Away = Critical + `not_fixable`, per PRDs 3/5/6) and `not_fixable` precision can be scored. A false `not_fixable` on a Critical finding produces a false Walk Away — the costliest verdict error — so these are the highest-value cases to test against.
  * Cases stored as version-controlled artifacts in the Circuit repo, NOT in Supabase Postgres.
* **Evaluation Harness** (Priority: P0)
  * Offline pipeline (dev machines or scheduled CI; not production). Submits each case through Circuit's real pipeline (PRD 2 → 4a → 4 → 5/6 → aggregation) so the harness measures production behavior, not a mock.
  * Harness submissions tagged with `harness_run_id` so they don't pollute production-traffic metrics.
  * After cases run, harness queries `reviewer_log` and `context_log` via SQL and joins to ground-truth by `case_id` to compute TP/FP/TN/FN per reviewer per case.
  * SQL-based because PRD 4's per-reviewer in-progress persistence puts everything the harness needs in indexed tables. No custom instrumentation.
  * Invocation: CLI script with `--corpus`, `--output`, `--filter category=X`, `--filter case_type=X`, and `--diff against=prior_run` flags.
  * **PromptLayer instrumentation:** each reviewer/context LLM call in an eval run is traced to PromptLayer (tagged with `harness_run_id`, `case_id`, reviewer category, and the PromptLayer prompt version), giving a per-call inspection surface (inputs, raw outputs, latency, token cost) without hand-joining tables. Tracing is a wrapper around the existing Anthropic calls; it does not change the request path or the SQL scoring. Corpus cases are registered as a **PromptLayer dataset** (version-pinned to the corpus `corpus_version`) so batch eval runs can be launched and re-run against the locked set from the PromptLayer UI as well as the CLI.
* **Scoring Methodology** (Priority: P0)
  * **Primary metric: Recall per reviewer.** TP / (TP + FN) — of ground-truth-labeled errors, what share did the reviewer flag?
  * **Secondary: Precision and F1 per reviewer.**
  * **Definitions:** TP = ground-truth has category AND reviewer emitted finding (regardless of severity match). FN = ground-truth has category AND reviewer emitted no finding (or failed). FP = ground-truth lacks category AND reviewer emitted finding. TN = neither.
  * **Why recall-primary:** FNs are higher-stakes — a user who sees no flag presumes the category is clean and has no surface to disagree. FPs are visible and contestable.
  * **Co-occurrence recall (secondary):** for multi-error cases, share of cases where *all* present categories were flagged.
  * **Correction quality (tertiary, manual):** per TP, expert-rate the `next_step` field on a 3-point scale (Adequate / Partial / Inadequate) against acceptable corrections from ground truth.
  * **Context reviewer evaluation (separate):** gate accuracy (false-reject rate on real analyses, target 0%); extraction quality (manual match of `analysis_domain` and `analysis_type` to ground truth). Corpus must include two kinds of gate cases: (a) 3–5 clean-reject non-analysis cases (raw data, conversational prompt, garbled text) for rejection-path behavior; and (b) a small set of **borderline gate cases** that test the false-reject boundary — accepts that look rejectable (marketing email that contains an analysis, very short but substantive analysis, mixed analysis + embedded raw data, a short secondary analysis such as a meta-analysis or benchmark-report synthesis — which doubles as the labeled case for PRD 5/6's unit-level reading of an aggregated evidence basis) and rejects that look acceptable (a data-mentioning prompt such as "Can you analyze my sales data?"). The borderline-accept cases are what protect the 0% false-reject target; clean-reject cases alone never exercise that boundary.
* **Severity Calibration Sub-Evaluation** (Priority: P1)
  * Compare reviewer-assigned severity to ground-truth difficulty/expected severity per TP finding. Mismatches tracked separately from recall as a calibration signal.
* **Reporting** (Priority: P0)
  * **Developer report (per run, timestamped):** per-reviewer table (TP/FP/TN/FN, recall/precision/F1, severity match, latency, cost), per-case breakdown with reviewer-firing matrix, failure log of FNs and FPs, diff section, aggregate summary. The canonical report is still generated from the SQL scoring (Markdown + JSON sidecar); **PromptLayer dashboards** provide the interactive companion view — per-call drill-down, prompt-version comparison, and run-over-run diffs keyed on PromptLayer prompt version.
  * **End-user / brand report (periodic):** single aggregate metric — "Circuit correctly identified X% of inferential errors in our test set of [N] analyses sourced from [sources]." No jargon, no per-reviewer breakdown, footnoted methodology link. Updated on corpus version increment or meaningful engine change.
* **Corpus Versioning** (Priority: P0)
  * Semantic versioning (`v1.0.0`). Major = breaking schema change. Minor = new cases or significant revisions. Patch = metadata fixes that don't change labels. Evaluation reports cite the corpus version. Cross-run diffs require the same corpus version; otherwise harness produces a warning and per-case added/removed diff.
* **Live Corpus (Adversarial Additions)** (Priority: P1)
  * v1 process: false positives from user feedback are manually reviewed; if they reveal a genuine reviewer weakness, the case is added as a near-miss adversarial. FNs are harder to surface in v1 and primarily come from new Tier 1/2 source material. Corpus updates ship as minor-version increments.

-----
#### User Experience

PRD 7 has no direct user-facing UX in v1. The only user-visible artifact is the brand reliability summary, rendered on marketing surfaces (owned by marketing, not this PRD).

Developer UX: CLI harness, output to timestamped report directories (HTML/Markdown + raw JSON).

Annotator UX: source-controlled corpus repo; editing a case is a git operation.

-----
#### Technical Considerations

* Corpus storage: version-controlled in the Circuit repo, structured (JSON recommended) with a per-case schema enforceable by JSON Schema or Pydantic. Thin Markdown summary alongside each case for annotator review.
* Harness: Python script. Submission path is phased. **Phase 1 (initial inner-loop development):** in-process dispatcher invocation, used while iterating on reviewer prompts — fastest feedback, no auth or rate-limit machinery in the path. **Phase 2 (next dev phase):** move to HTTP through the production API surface to exercise the full code path including auth. When the HTTP cutover happens, auth is handled via service-role JWT.
* SQL access via Supabase service-role key. PRD 9's indexes on `reviewer_log.request_id`, `reviewer_log.category`, `context_log.request_id` support efficient harness queries.
* **Evaluation runs use the same system prompts as production.** No special instructions to reviewers — that would invalidate evaluation.
* **Model version pinned in evaluation runs**, separate from engineering model choice. Model upgrades trigger a fresh baseline.
* **Prompt provenance & reproducibility (PRD 9 `prompts`).** Per-reviewer eval reproducibility keys on the tuple `(prompt_hash, user_template_hash)` plus the raw decoding config recorded in `prompts`; the exact prompt text behind any logged result is recoverable by joining `reviewer_log`/`context_log` to `prompts`. This is the identical-input substrate for "same deterministic input → nearly identical output" comparisons — the identical-input half; output-similarity scoring remains harness logic.
* **PromptLayer prompt registry (eval-time).** Reviewer prompts under active iteration are versioned in PromptLayer, giving a named, diffable version history and a UI to compare eval runs across prompt revisions. This is complementary to — not a replacement for — the content-addressed `prompts` table (PRD 9), which remains the authoritative in-database provenance record written on every production and harness call. The bridge is the `prompt_hash`: the PromptLayer version and the `prompts.prompt_hash` both dereference to the same assembled prompt text, so a PromptLayer run links back to the SQL-scored result. PromptLayer is a **dev/CI-only dependency** — the production runtime keeps its provenance in Supabase and never depends on PromptLayer being reachable.
* **API key:** `PROMPTLAYER_API_KEY` is required only in the eval/dev/CI environment (not the production serving environment). See the technical architecture spec's environment configuration.
* Reports: Markdown for humans, JSON sidecar for machines / CI dashboards.
* CI integration (optional v1, recommended v1.1+): weekly scheduled run posting results to a fixed location.
* Cost: corpus of 35–45 cases ≈ 30–90 min wall-clock and $10–25 per full run. Plan ~10 full runs per month during active iteration ($100–250/month).
* Concurrency: 3–5 concurrent submissions during eval runs to respect Anthropic rate limits.
* Corpus is public-source — no PII concerns in the corpus itself. Harness submissions live in Supabase alongside real submissions, tagged with `harness_run_id`, filterable from analytics.
* **Timing:** PRD 7 sits on the v1 roadmap outside the public-beta milestone. The beta launches on a manual smoke-test pass (circuit C38) plus human review of reviewer output; corpus + harness build is the first post-beta priority, since until it exists reviewer prompts have no objective signal to iterate against.
* **Overfitting risk:** heavy iteration against the same 35–45 cases can over-fit prompts. Mitigation: hold out a small validation set (3–5 cases) not used during iteration; rotate periodically; track production FP reports as out-of-corpus signal.

-----
#### Integration Points

* **PRD 2 (Input Handling)** — corpus cases conform to the PRD 2 input contract.
* **PRD 4 (Async Dispatch)** — harness submits through the dispatcher and reads `reviewer_log`. Per-reviewer persistence is what makes SQL-based scoring possible.
* **PRD 4a (Context Reviewer)** — sub-evaluation for gate accuracy and extraction quality. Corpus should include 3–5 clean-reject non-analysis cases plus a small set of borderline gate cases (false-reject-risk accepts and tricky rejects) to test the gate boundary.
* **PRD 4b (Chat Agent)** — evaluated in v1 with at least a few pre-written follow-up questions, scored qualitatively. As the chat-agent prompt iterates, maintain a running list of questions and edge cases to test against.
* **PRDs 5 + 6 (Reviewer Specifications)** — reviewer prompts iterate against this corpus. PRD 7 is the source of truth for reviewer quality measurement.
* **PRD 8 (Rate Limiting)** — not in the path during the in-process harness phase, so rate limiting is skipped. A dev-env bypass only becomes relevant at the HTTP cutover (Phase 2).
* **PRD 9 (Data Logging & Privacy)** — harness submissions tagged with the optional `harness_run_id` column on `submissions`, keeping eval submissions filterable from production traffic. The 90-day retention scrub applies to harness submissions identically. The content-addressed `prompts` registry makes each result's exact system prompt + user-message template recoverable via `prompt_hash`/`user_template_hash`.
* **`circuit/ground_truth_development.md`** — source of truth for corpus construction methodology.
* **PromptLayer** — evaluation tooling for the offline harness: reviewer-prompt versioning, ground-truth corpus hosted as a version-pinned dataset, per-call tracing of eval runs (tagged with `harness_run_id`/`case_id`), and interactive scored batch-run and diff dashboards. Bridged to PRD 9's `prompts` registry via `prompt_hash`. Dev/CI-only — not in the production request path.
* **Supabase Postgres** — SQL data source for the harness; authoritative scoring and prompt provenance.
* **Anthropic API** — evaluation calls use the pinned production reviewer model (Opus, `effort: high`, per XC-4), identical to production.

---
#### Outstanding Questions

* **Second annotator** — Nicky is one of two required domain-literate methodologists; the second is TBD and must be confirmed before Phase 0 can complete. Since PRD 7 is deferred past the public beta, this is the first post-beta staffing question, not a launch blocker.
* **Per-reviewer target metrics** — proposed >75% recall prose-native, >60% recall computation-native (text-limited), 0% context-reviewer false reject, >70% aggregate recall. These are first cuts; set final targets after a pilot run reveals what's achievable.
* **AI tool selection for corpus seeding** — which AI tools' outputs (ChatGPT, Claude, AI-native analytics tools) should be used when constructing corpus `analysis_input` fields? Should be informed by a user survey or LinkedIn outreach before Phase 2 case construction.
* **CI integration cadence** — weekly post-launch is the proposal.
* **PromptLayer scope boundary** — v1 uses PromptLayer for prompt versioning, corpus-as-dataset, run tracing, and dashboards, keeping recall/precision/F1 scoring as the authoritative SQL join. Open: whether to migrate any scoring into PromptLayer's native eval pipelines, or keep the SQL/PromptLayer split as-is.
