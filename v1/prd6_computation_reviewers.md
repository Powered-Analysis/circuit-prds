# Circuit v1 — PRD 6: Computation-Native Reviewer Specifications, v1 Treatment (Categories 4–7)

#### tl;dr

PRD 6 specifies the four *computation-native* critique reviewers shipping in Circuit v1: **Size and Variance**, **Missing Data**, **Outliers**, and **Data Visualization**. In their ideal form these reviewers need dataset access to fully verify findings; v1 has only analysis text, uploaded report documents, and uploaded figure images. They detect from prose and image alone and are prompted to be **limitation-aware** — each finding states what the reviewer could not verify without the raw data and what the user should check on their own. A single flat report-level disclaimer (owned by PRD 3 / PRD 10) covers the v1 constraint once; individual findings are not separately badged. Each conforms to the same interface, structured output contract, and per-finding schema as PRD 5's reviewers. The Data Visualization reviewer additionally consumes uploaded images via multimodal API calls. v2 (R sandbox) and v3 (MCP / external data access) will swap implementations behind the same interface.

------
#### Goals

##### Business Goals

* Ship a complete v1 critique covering all 7 inferential error categories — even findings limited to what the text and figures reveal beat silently omitting categories.
* Establish the architectural pattern that lets v2 swap individual reviewer implementations (e.g., add an R sandbox to Size and Variance) without touching the dispatcher, other reviewers, or the report contract.
* Generate honest signal on the value of text-only detection per category via the PRD 7 evaluation framework. Directly informs v2 prioritization.
* Maintain user trust through limitation-aware reviewer prompts and a flat report-level disclaimer — calibrated confidence rather than overstated certainty.

##### User Goals

* When an analysis contains a text-evident sample size issue, missing-data caveat, outlier handling concern, or chart problem, get a finding with a next step — including a plain note on what the reviewer could not verify without the raw data.
* See the full 7-category report, not a 3-category report with four obvious gaps.
* Users who upload figures get visual-direct findings from the Data Visualization reviewer.

##### Non-Goals

* No code execution, database queries, or numerical computation in v1. v2/v3 add these behind the same interface.
* No cross-category flagging — overlap with PRD 5 is acceptable and resolved at the report level.
* No input validation or gating — Gate 1 (PRD 2) and Gate 2 (PRD 4a) have already passed.
* No domain/methodology extraction — done once by the context reviewer.
* No report-level fields (verdict, counts, highest_severity) — dispatcher aggregator.
* Data Visualization does NOT attempt to OCR raw data tables in figures and re-analyze them. It evaluates the figure *as* a visualization.

-----
#### User Stories

**User**

* As a user, when my analysis says "we A/B tested with 25 users" and definitively concludes the new variant is better with no quantified uncertainty, I want the Size and Variance reviewer to flag the undisclosed sampling uncertainty and explain why the conclusion overreaches what 25 users can support.
* As a user, when my analysis excludes incomplete records or stays silent on data completeness, I want the Missing Data reviewer to flag the missingness concern with a verification prompt.
* As a user, when my analysis says "we removed three outliers to clarify the trend," I want the Outliers reviewer to flag that the removal needs justification and offer defense/disclosure language.
* As a user, when I upload a bar chart whose y-axis is truncated, I want the Data Visualization reviewer to flag the axis manipulation directly from the image.
* As a user, I want each finding to tell me what the reviewer could not verify from text alone and what I should check against my raw data, so I know how far to trust it.

**Circuit developer / evaluator**

* As a developer, I want each reviewer behind the same async interface so the dispatcher needs no per-reviewer logic.
* As an evaluator, I want exact PRD 3 schema conformance so the PRD 7 harness can score via SQL.
* As a developer, I want a clean v2 upgrade path: replacing a v1 prose-only implementation with an R sandbox or data-access version should change only the reviewer file.

-----
#### Functional Requirements

* **Size and Variance Scope** (Priority: P0) — checks whether the analysis explicitly discloses, quantifies, and accurately interprets sampling uncertainty and sample size. Sample size and variance are treated as immutable properties of an existing dataset: the reviewer judges whether uncertainty is honestly disclosed and reasoned about, not whether the sample was "adequate" (no power/MDE assessment). Failure modes:
  * **Point estimate without quantified uncertainty** — any estimate in prose, tables, or figures not bound to a CI, credible interval, margin of error, or standard error. One finding per analysis for this mode, which may cite multiple instances.
  * **Unstated or grain-mismatched sample size** — overall N not reported, or the reported N is at the wrong unit of analysis for the estimand (e.g., pageviews counted where the claim operates at the unique-visitor level).
  * **Sub-segment claims without subgroup disclosure** — data sliced into subsets, cohorts, or interaction terms without the subgroup's own N and uncertainty bounds; definitive conclusions from small slices without acknowledging precision degradation.
  * **"Evidence of absence" fallacy** — treating a non-significant result or a CI spanning the null as proof of no effect or of group equivalence, rather than failure to detect a difference.
  * **Graded significance language** — treating statistical significance as a spectrum ("marginally significant", "trending toward significance", "highly significant") rather than a binary threshold condition.
  * **Confidence-interval-overlap fallacy** — concluding two estimates do or don't differ from CI overlap alone without a formal test (overlapping CIs are inconclusive; non-overlapping CIs do establish a difference).
  * **Cannot verify from text alone:** can't recompute standard errors or intervals without the data — state this limitation and point the user to check it against the data.
* **Missing Data Scope** (Priority: P0) — checks whether missing data is mishandled or unacknowledged. Failure modes:
  * **Listwise deletion without justification** of MCAR/MAR/MNAR.
  * **Imputation without method or impact disclosure.**
  * **Missing-data silence on data-quality-prone questions** (surveys, self-report, partial customer data).
  * **Survivorship-like missingness** (overlaps the DGP reviewer; may co-fire).
  * **Coverage-period gaps** in time-bounded analyses.
  * **Denominator drift** between sections without explanation.
  * **Cannot verify from text alone:** can't quantify bias without dataset access — state this limitation and point the user to check it against the data.
* **Outliers Scope** (Priority: P0) — audits how the analyst identifies, justifies, and handles outliers, treating outliers as legitimate data points: real, valid observations at extreme distances from the distribution's central tendency, distinct from measurement errors (impossible values, instrument failure, typos — the Measurement reviewer's territory). The baseline is silence: retaining all collected data is the expected status quo, so an analysis that never mentions outliers — or states it checked and found none — draws no finding. The reviewer fires only when the analyst explicitly identifies an outlier, excludes observations on grounds of extremity, or deploys modeling choices specifically intended to blunt extreme-value influence. Failure modes:
  * **Post hoc exclusion without substantive justification** ("excluded three anomalous customers") — outliers dropped with neither a domain-knowledge rationale placing the case outside the target population nor a with-and-without sensitivity analysis; either one is an acceptable defense.
  * **Mechanical pruning on statistical cutoffs** — observations deleted solely for breaching a diagnostic threshold (Cook's distance, DFBETAs, studentized residuals, arbitrary SD bounds) with no substantive defense or sensitivity reporting; the cutoff describes influence, it does not demonstrate invalidity.
  * **Opaque outlier-suppressing adjustments** — capping/winsorizing, binning, transformations, or robust/non-parametric estimators deployed to blunt extremes without stating the motivation. Not flagged when transparent and motivated: ex ante caps reflecting operational limits or domain convention, deliberate extreme-case sampling designs, and explicitly-motivated robust estimators or transformations are all valid methodology.
  * **Cannot verify from text alone:** no row-level access — the reviewer can't independently detect outliers, compute leverage, or recompute with/without exclusions; findings state this limitation and point the user to check it against the data.
* **Data Visualization Scope** (Priority: P0) — checks whether uploaded figures communicate the underlying quantitative evidence with integrity: whether the immediate, preattentive impression a viewer forms in two seconds matches the statistical reality of the data. **This reviewer has direct visual access via multimodal API calls.** Its jurisdiction is strictly the presentation layer — it takes the dataset, transformations, and modeling choices as given, and it does not review charting code or subjective styling (palettes, typography, branding) that causes no cognitive confusion. The prompt frames the review around five core principles:
  * **Scale integrity** — axis limits, origins, and aspect ratios represent the true magnitude of differences; continuous scales neither inflate trivial variation into dramatic shifts nor compress meaningful differences into flat lines.
  * **Distributional honesty** — where spread, skewness, or extremes affect the analytical story, the visualization presents distributions rather than collapsing them into single summary statistics.
  * **Preattentive focus** — visual weight, contrast, and color direct attention to the central finding rather than competing for it; the most important takeaway is the most visually distinct element.
  * **Deliberate narrative structure** — categorical marks are ordered by magnitude or natural ordinal logic rather than accidental defaults, and related series sit together to aid comparison.
  * **Perceptual efficiency** — encodings rely on perceptual strengths (length, position along a common scale) rather than weaknesses (angles, areas, volumes), and time series surface the signal rather than jagged noise.
  * The reviewer applies these via a six-step audit procedure: test the two-second impression against the quantitative truth; audit axis scales and baselines; check for distributional masking; evaluate visual contrast and cognitive ergonomics; inspect categorical ordering and geometry selection; and cross-reference the figure against the narrative claims around it.
  * **No figure uploaded:** the reviewer returns `could_not_assess = true` and raises no findings — it never guesses or invents findings without visual evidence, even when figures are described in the analysis text.
  * **Cannot verify from the image alone:** even with the image, the reviewer can't verify the underlying data — it states this limitation to the user.
* **Limitation Framing** (Priority: P0)
  * Reviewer prompts must make each finding limitation-aware: (a) state what the reviewer **could not verify** without the dataset, and (b) tell the user **what to check** with their AI tool or raw data to close the gap. There is no per-finding badge; the one flat report-level disclaimer (PRD 3 / PRD 10) carries the v1 constraint at the report level, and the per-finding limitation note carries the category-specific detail. Findings from these reviewers count toward verdict logic exactly like prose-native findings — a Critical finding is Critical regardless of what the reviewer could verify from text.
* **Structured Output Contract** (Priority: P0)
  * Same as PRD 5: returns via Anthropic's native structured outputs (`output_config.format` + per-reviewer JSON schema) with a `findings` array, and runs with adaptive thinking at the configurable reviewer effort (v1 default `medium`, per PRD 3) as a reasoning aid; the schema includes a required, non-empty `reasoning_summary` field persisted to `reviewer_log.reasoning_summary`. Reviewers also request **summarized thinking** (`thinking: {display: "summarized"}`) and emit a **thinking summary** — a model-generated *summary* of the reasoning process, not a verbatim chain of thought (Opus 4.7/4.8 expose none) — persisted to `reviewer_log.thinking_summary` alongside `reasoning_summary`. An empty `findings` array is the explicit no-findings signal. Single retry on API error (5xx/timeout), refusal, or Pydantic validation failure (including an empty `reasoning_summary`); on second failure, `api_error` and unavailable.
* **Per-Finding Output Conformance** (Priority: P0) — same PRD 3 per-finding schema as PRD 5, with these category-specific notes:
  * `error_category` — `size_and_variance` | `missing_data` | `outliers` | `data_visualization`.
  * `title` — reviewer-generated short label per PRD 3 (plain-language noun phrase, ≤ ~8 words, the finding's unique handle). Name the analytical problem itself, not Circuit's verification limits — "what could not be verified" framing belongs in `explanation` and `next_step`, never the title.
  * `remediation_outlook` — same free-form remediation read as PRD 5 (replaces Friction). For these text-limited categories it should reflect what *the user* would need to do to fix the underlying issue (collect more data, re-run with the full dataset), not Circuit's own verification limits.
  * `not_fixable` (boolean) — same meaning as PRD 5: `true` only when the finding is fundamentally unresolvable through ordinary revision. **Do not conflate "cannot verify from text alone" with `not_fixable`.** Circuit's v1 inability to see the raw data is a *confidence* limitation (carried by the limitation framing), never grounds for `not_fixable`; the flag is about whether the user's analysis can be salvaged, not about what Circuit could check. Defaults `false`. The Outliers reviewer never sets it: outlier handling is procedural, and restoring exclusions, adding sensitivity tables, or supplying the substantive defense is always available in revision. A `critical` + `not_fixable` finding drives a Walk Away verdict (PRD 3). For Data Visualization the flag is never set: there is no such thing as an unfixable visualization error — every flaw at the presentation layer is addressable at analysis time (re-scale an axis, choose an honest geometry, expose the distribution, re-order categories) — so the reviewer never marks an analysis `not_fixable` on visualization grounds alone.
  * `evidence` — direct quote preferred. Data Visualization findings name figures by their figure number when the analysis numbers them (e.g., "Figure 1"), else by their title or a shortened title, else by a plain description of what the figure shows — never by `submission_attachments.position`, which is invisible to the user.
  * `explanation` — 2–3 sentences (≤ ~50 words, per PRD 3's card budget) for non-technical leaders; should briefly note what the reviewer could not verify without the raw data.
  * `next_step` — one concrete sentence (≤ ~20 words) per PRD 3; common pattern: pointing the user to a verification question for their AI tool with data access (e.g., "Ask your AI tool how many records had missing values and how it decided to handle them"). Detailed remediation prompts are generated on demand via the chat agent (PRD 4b).
  * `reasoning_summary` (reviewer-level, not per-finding) — a required, non-empty emitted field (per PRD 3); explicit about the v1 confidence ceiling (what could be verified with data vs. what was flagged from text). Read by the chat agent in Phase 3.
* **Severity Calibration** (Priority: P0) — severity is graded by the consequence for the conclusion under the shared **Finding Severity** framework in the common prompt preamble (interpretive error, decision reversal, epistemic vacuum, no evaluable counterfactual — see PRD 5 §Severity Calibration for the criteria); the domain anchors below name each reviewer's domain-specific Critical/Standard cases and are read together with that shared list.
  * **Critical** — would invalidate the core conclusion if confirmed.
    * *Size and Variance:* high-confidence quantitative claim driving a strategic decision with no quantified uncertainty from a very small sample or subgroup (e.g., n = 10), or a decision-driving conclusion resting on the evidence-of-absence or CI-overlap fallacy.
    * *Missing Data:* large share of records acknowledged missing/excluded and conclusion is sensitive to that exclusion.
    * *Outliers:* effectively none in v1 — Critical is reserved for demonstrated inferential collapse, and without row-level access the reviewer cannot substantiate from procedural reporting alone that an outlier decision actually overturns the conclusion; outlier findings report as Standard.
    * *Data Visualization:* an inherently deceptive chart — the two-second visual takeaway is treated as an empirical claim in its own right, so an axis distortion, baseline truncation, inverted scale, or misleading geometry whose immediate impression reverses an estimate's direction, manufactures an effect from null data, or contradicts the accompanying text is Critical even when the body text, footnotes, or axis labels technically disclose the correct numbers. An accurate caption does not sanitize a deceptive chart.
  * **Standard** — meaningful uncertainty or methodological/best-practice weakness.
    * *Size and Variance:* subgroup estimate missing its own N or bounds; missing uncertainty disclosure on a low-stakes claim; graded significance language.
    * *Missing Data:* listwise deletion mentioned without quantification; data type that typically has missingness but it's unflagged.
    * *Outliers:* all outlier findings — unjustified post hoc exclusion, mechanical pruning on statistical cutoffs, unmotivated outlier-suppressing adjustments — critiqued on transparency, generalizability, and sensitivity-reporting grounds.
    * *Data Visualization:* perceptual-friction issues — structural barriers to comprehension such as unsorted categorical bars, pie charts with three or more slices, or palettes that create sensory competition. These don't alter the underlying estimates, but they force the viewer to study rather than scan.
* **Reviewer Interface Conformance** (Priority: P0)
  * Standard async signature. Input = the context reviewer's one-time extraction (attachments parsed once and held in memory, plus the pasted text) and its structured fields only (`analysis_domain`, `analysis_type`, `extracted_context`) — not raw attachments re-read per reviewer, and not the context reviewer's `reasoning_summary` — handed in-memory.
  * **Data Visualization is multimodal** — the dispatcher additionally passes the uploaded figure image bytes as image content blocks. Other three are text-only.
  * **v2 upgrade path** is intentional: replace any reviewer's internals (add an R sandbox, add chart recomputation) without touching the dispatcher, report contract, or chat agent.
* **Thinking Block Quality** (Priority: P0)
  * Same requirements as PRD 5, plus: the thinking should explicitly address the v1 confidence ceiling so the chat agent can honestly answer "how confident is Circuit in this finding?"

-----
#### User Experience

Reviewers are invisible as discrete components. Findings render with `error_category` badges per PRD 10's report UI, alongside PRD 5 findings — with no separate per-finding badge distinguishing them. The single report-level disclaimer (PRD 3 / PRD 10) and each finding's own limitation note carry the v1 constraint.

**Happy path** — findings render normally; each surfaces what the reviewer could not verify without the data. Data Visualization findings reference specific uploaded figures, rendered alongside thumbnails. Chat agent can answer "why is this limited without the data?" from the reasoning summaries.

**Unhappy path** — reviewer fails or times out, category marked unavailable. Surfaced explicitly as a labeled placeholder — the technical-failure outcome state per PRD 3's per-category outcome states — never silently omitted, same as PRD 5.

-----
#### Technical Considerations

* Each reviewer is a direct Anthropic API call. Three are text-only; Data Visualization is multimodal (text + image content blocks).
* Reuse PRD 5's shared prompt header with additions for limitation-aware framing and honest-confidence framing.
* Each system prompt must accomplish: scope definition with cross-reviewer references, failure-mode enumeration with examples, evidence requirement, structured output schema enforcement, severity anchors, plain-English style, context-reviewer-output usage, plus **limitation-aware framing** on every finding — acknowledge what could be verified with data vs. what was flagged from text, and tell the user what to check against the raw data.
* For Data Visualization specifically: instruct the reviewer to evaluate uploaded figures *as visualizations*, not to OCR data tables. Multimodal reasoning quality varies across model versions — pin the model.
* Per-reviewer latency target: median <30s, p95 <60s. Data Visualization may push p95.
* Cost-wise, Data Visualization is the largest line item (image tokens). PRD 2's per-figure and total-size limits should bound runaway costs but worth monitoring.
* No additional PII created. Multimodal calls transmit figures to Anthropic (covered by PRD 9 disclosure; worth noting given figures may contain real revenue/customer data).

-----
#### Integration Points

* **PRD 2 (Input Handling)** — accepts figures; Data Visualization is the v1 consumer. If figure-upload scope changes, this reviewer adapts.
* **PRD 3 (Report Output)** — defines per-finding schema and severity taxonomy. These reviewers share the identical schema with PRD 5; the only difference is that their prompts add per-finding limitation framing.
* **PRD 4 (Async Dispatch)** — same dispatch model as PRD 5; dispatcher doesn't differentiate between PRD 5 and PRD 6 reviewers.
* **PRD 4a (Context Reviewer)** — output passed in-memory. Data Visualization may particularly benefit from `analysis_domain` (clinical vs. sales chart conventions).
* **PRD 4b (Chat Agent)** — reads reasoning summaries. Each reviewer's `reasoning_summary` should explicitly address what could not be verified without the data.
* **PRD 5 (Prose-Native Reviewers)** — sister PRD. Shared interface, contract, schema, taxonomy. Only difference is the limitation-aware prompt framing on these four reviewers.
* **PRD 7 (Evaluation Framework)** — the minimal-edit corpus covers each category's failure modes, drawn from these reviewer prompts. Data Visualization edits operate on figures: an original's chart is regenerated with a single injected defect (e.g., truncated axis) and paired with the unedited figure.
* **PRD 9 (Data Logging & Privacy)** — defines `reviewer_log` storage; figures referenced via `submission_attachments`.
* **PRD 10 (Web UI)** — renders the flat report-level disclaimer; per-finding limitation notes render as part of the standard finding card.
* **Anthropic API** — direct call per reviewer. Multimodal for Data Visualization.
* **Supabase Storage** — Data Visualization's images. Recommendation: dispatcher fetches from Storage and passes raw bytes to the reviewer (keeps reviewer stateless and avoids tying it to Supabase auth).

---
#### Outstanding Questions

* **Per-reviewer recall target** — calibrate against PRD 7 corpus rather than picking up front. Likely lower than PRD 5 due to the text-only constraint.
* **Per-finding confidence score (cross-PRD with PRD 3 and PRD 5)** — whether to add a continuous per-finding confidence signal alongside the limitation note.
* **v2 migration ordering** — first candidates for R sandbox (Size and Variance? Outliers?) and for MCP/data access (Missing Data?). Not a v1 decision but worth flagging.
* **Failure-mode prioritization per category** — Nicky's SME review needed.
* **Per-reviewer token-cost budget** — Data Viz will be largest; pin after first drafts.
