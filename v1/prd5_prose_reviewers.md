# Circuit v1 — PRD 5: Prose-Native Reviewer Specifications (Categories 1–3)

#### tl;dr

PRD 5 specifies the three prose-native critique reviewers shipping in v1: **Measurement**, **DGP (Data Generating Process)**, and **Causality**. These reviewers can do their job from the text of an analysis alone — no dataset access, no computation — so they ship as full-confidence findings, without the limitation framing PRD 6's computation-native reviewers carry. Each conforms to the same opaque async function interface as all other reviewers (PRD 4), is invoked in Phase 2 parallel fan-out, and returns structured output via Anthropic's native structured outputs (`output_config.format`) — a `findings` array (empty for a clean review, which serves as the explicit no-findings signal). Reviewers run with adaptive thinking + `effort: high` (per PRD 3) as a reasoning aid, and emit a `reasoning_summary` field in their structured output for the Phase 3 chat agent.

------
#### Goals

##### Business Goals

* Deliver three high-confidence reviewers in v1 that ship at *full confidence* — the Measurement, DGP, and Causality categories are detectable from text alone.
* Establish the canonical reviewer-prompt pattern (system prompt + structured output schema including an emitted `reasoning_summary` field) that PRD 6 and any future reviewers follow.
* Pass the PRD 7 evaluation harness against the ground-truth corpus at recall targets sufficient to validate prose-only detection of these categories.
* Produce per-reviewer cost and latency baselines (`reviewer_log.tokens_in/out/latency_ms`) to inform model selection across the engine.

##### User Goals

* When an analysis contains a measurement issue, a data-generating-process (sampling) problem, or a causal claim its evidence cannot support, get a clear plain-English finding that names the issue, quotes the offending passage, and gives a clear next step (detailed remediation prompts are generated on demand via the chat agent, PRD 4b).
* When an analysis is clean in a category, see a meaningful no-findings outcome (not a silent gap) that the chat agent can elaborate on.
* Findings are usable as-is for stakeholder communication — non-technical, non-jargon, direct.

##### Non-Goals

* No code execution, dataset access, or statistical computation — those belong to PRD 6 (text-limited in v1).
* No input validation or gating — Gate 1 (PRD 2) and Gate 2 (PRD 4a) have already passed by the time these run.
* No domain/methodology extraction — done once by the context reviewer; reviewers consume what's handed to them.
* No user interaction — chat agent (PRD 4b) handles all post-report dialogue.
* No report-level fields (verdict, finding_count, highest_severity) — those are computed by the dispatcher aggregator.
* No cross-category flagging — overlap is acceptable and resolved at the report level, not by inter-reviewer coordination.

-----
#### User Stories

**User**

* As a user, when my analysis defines a metric in a way that doesn't actually measure what it claims (e.g., "engagement" = raw login count), I want the Measurement reviewer to flag the mismatch with a quote and a fix-it prompt.
* As a user, when my analysis draws conclusions from a non-representative sample (e.g., "we surveyed our power users to learn what all users want"), I want the DGP reviewer to flag the sampling problem and tell me what would make it defensible.
* As a user, when my analysis says one thing *caused* another based only on correlation (e.g., "the campaign drove the lift"), I want the Causality reviewer to flag the causal claim and give me softened language for stakeholders.
* As a user whose analysis is clean in a category, I want the no-findings outcome to be meaningful and explainable when I ask the chat agent.

**Circuit developer / evaluator**

* As a developer, I want all three reviewers behind the same async interface so the dispatcher needs no per-reviewer logic.
* As an evaluator, I want exact PRD 3 per-finding schema conformance so the PRD 7 harness can compare reviewer output to ground-truth labels via SQL.
* As an evaluator, I want substantive (non-boilerplate) reasoning summaries so I can audit false positives and false negatives.

-----
#### Functional Requirements

* **Measurement Reviewer Scope** (Priority: P0) — audits the analysis's measurement *design*: operationalization (the definitional rulebook mapping a construct to quantifiable properties) and instrumentation (the specification or protocol that captures those properties as data). The design is evaluated on the four qualities of a good measure, each primarily through its plausible failure states (the canonical wording is the system prompt in `backend/app/reviewers/measurement.py`):
  * **Specific** — inclusion/exclusion criteria and parameters leave no room for two independent analysts to pull materially different data from the stated specification; disparate, incomparable sources are not combined under one label (including outcomes pooled across source studies or reports when the evidence basis is secondary, per PRD 4a).
  * **Accurate** — the instrument is free of systematic (non-ignorable) bias that tilts the data above or below the true construct. Random mean-zero noise is expressly not flagged.
  * **Reliable** — the instrument yields consistent readings when the construct hasn't changed, across time (test-retest) and across observers (inter-rater); discretion-heavy rubrics and ambiguous scoring rules are flagged.
  * **Feasible (realized)** — no silent gap between the stated design and what was executed: an unacknowledged proxy substitution or a mismatched grain (e.g., product-level design reported at category level) is flagged.
  * A transparently acknowledged and justified compromise is not re-flagged; a review with no findings is acceptable for a rigorous, self-aware measurement strategy.
  * Out of scope: DGP/sampling concerns — who enters the data (the DGP reviewer's domain). Measurement governs what the numbers mean once recorded, independent of how the sample was drawn.
* **DGP (Data Generating Process) Reviewer Scope** (Priority: P0) — checks whether the sample supports the population conclusion. Failure modes:
  * **Non-representative sample**, **survivorship bias**, **self-selection**, **channel/source bias**, **cohort-cutoff bias**, **exclusion criteria that bias the conclusion**.
  * **Source selection in secondary analyses** — when the evidence basis (PRD 4a `data_sources`) is the results of other analyses, the "sample" is the set of studies, reports, or published figures that were pooled; which were included and which left out (publication bias, cherry-picked benchmarks, a single dominant source) is the DGP question for that analysis.
  * Selection bias is multi-source by nature — a single analysis can contain multiple distinct selection issues. The reviewer must surface all distinct issues as separate findings (not a consolidated catch-all).
  * Out of scope: metric definition (Measurement) and causal claims (Causality).
* **Causality Reviewer Scope** (Priority: P0) — checks whether causal claims are supported by appropriate evidence. Failure modes:
  * **Causal language on correlational evidence**, **missing confounders**, **reverse causality**, **selection-on-outcome dressed as causation**, **post-hoc inference from a single event**, **spurious time-series correlation**.
  * **Common remediation framing** — offer language that softens the claim into a defensible correlational one (e.g., "We see a strong association between X and Y, but a controlled test would be needed to confirm causation").
  * Out of scope: metric definition (Measurement) and sampling (the DGP reviewer).
* **Structured Output Contract** (Priority: P0)
  * Returns via Anthropic's native structured outputs (`output_config.format` + per-reviewer JSON schema); `findings` is an array that may be empty. Reviewers run with **adaptive thinking + `effort: high`** (per PRD 3) as a reasoning aid, and the schema includes a required, non-empty `reasoning_summary` field the reviewer writes to record how it reasoned. Reviewers also request **summarized thinking** (`thinking: {display: "summarized"}`) and emit a **thinking summary** — a model-generated *summary* of the reasoning process, not a verbatim chain of thought (Opus 4.7/4.8 expose none) — persisted to `reviewer_log.thinking_summary` alongside the required `reasoning_summary`; a gating spike must confirm the summaries are substantive before this ships. An empty `findings` array paired with a substantive `reasoning_summary` is the explicit no-findings signal — essential because the chat agent reads all 7 reasoning summaries as Phase 3 context and must be able to explain a clean category. The `reasoning_summary` is persisted to `reviewer_log.reasoning_summary`; an empty value is a Pydantic validation failure handled by the standard single-retry path (PRD 4). `additionalProperties: false` is required on all schema objects.
  * On API error (5xx/timeout), `stop_reason: refusal`, or Pydantic validation failure (enum membership, severity range), the dispatcher performs a single immediate retry (PRD 4). On second failure, log as `api_error` and mark unavailable.
  * Schema structure is guaranteed by native structured outputs; the dispatcher's Pydantic validation is a semantic safety net (not a schema enforcer).
* **Per-Finding Output Conformance** (Priority: P0) — every finding must match the PRD 3 per-finding schema:
  * `error_category` — `measurement` | `dgp` | `causality`. Reviewer must populate its own category.
  * `severity` — `critical` | `standard` per PRD 3 taxonomy (see Severity Calibration below).
  * `remediation_outlook` — a short, free-form, plain-language read on how hard the finding is to fix, from trivial to "cannot be remedied through ordinary revision." Replaces the former Friction enum; user-facing.
  * `not_fixable` (boolean) — `true` only when the finding is fundamentally unresolvable through ordinary revision (see Unfixability Calibration below). Defaults `false`. A finding that is both `critical` and `not_fixable` is what drives a report-level Walk Away verdict (PRD 3), so set it precisely and sparingly.
  * `evidence` — direct quote preferred over paraphrase.
  * `explanation` — 2–5 sentences, no jargon, written for non-technical BizOps/RevOps/CoS leaders. Explains *why this matters in business terms*.
  * `next_step` — brief guidance (1–2 sentences) on how to address the finding, per PRD 3. Detailed remediation prompts are generated on demand via the chat agent (PRD 4b), not embedded in the finding. No stakeholder-communication statement is generated here — that path lives in the chat agent (PRD 4b).
  * `reasoning_summary` (reviewer-level, not per-finding) — a required, non-empty emitted field (per PRD 3) recording how the reviewer reasoned, internal-only, read by the chat agent in Phase 3.
* **Severity Calibration** (Priority: P0) — severity is graded by the consequence for the conclusion, not by how serious the underlying mistake sounds, under the shared **Finding Severity** framework in the common prompt preamble (`_critique_base.py`, applies to all seven reviewers). Its Critical criteria: **interpretive error** (the claim is wrong in *kind* — asserts something the evidence cannot speak to; wrong in *degree* is Standard), **decision reversal** (correction more likely than not flips direction, nulls the effect, or crosses a threshold the analysis itself states), **epistemic vacuum** (a foundation — measurement strategy, DGP, sample size, or uncertainty — is entirely absent or unevaluable, raised only within the reviewer's own domain), and **no evaluable counterfactual** (the claim requires a comparison the data cannot contain). Standard findings are the near-miss counterparts and every other inferential error threatening accuracy or precision. Domain-specific Critical anchors below are read together with that shared list:
  * *Measurement:* no additional domain anchors — severity is governed entirely by the shared framework.
  * *DGP:* Critical — sample structurally cannot support the conclusion. Standard — imperfect representativeness with identifiable bias direction; mentioned-but-unjustified exclusion unlikely to shift the conclusion.
  * *Causality:* Critical — a causal recommendation rests on purely correlational evidence with an identified plausible confounder. Standard — causal language used in passing without the conclusion hinging on it.
* **Unfixability Calibration** (Priority: P0) — the `not_fixable` flag is reserved for findings the analysis cannot recover from through ordinary revision, no matter how it is reworked. It is *not* "hard to fix" and *not* "can't be verified from text" — those are captured by `remediation_outlook` and by severity. Set `not_fixable = true` only when the conclusion is structurally unsupportable, e.g.:
  * *Measurement:* the latent construct is fundamentally unmeasurable — no valid proxy, operationalization, or instrument could rescue it within realistic ethical, legal, or physical constraints (epistemic dead ends, unlawful data capture, instrumentation that cannot exist within the problem's scope) — so the analytical objective must be abandoned or radically redefined.
  * *DGP:* the sample cannot in principle represent the population the conclusion is about, and no available reweighting fixes it.
  * *Causality:* the causal claim is unfalsifiable from the data collected and no observational adjustment recovers it.
  * When in doubt, leave `not_fixable = false`: most findings — even Critical ones — are remediable by collecting better data, re-running, or softening the claim, and should route to Needs Revision rather than Walk Away.
* **Confidence Calibration** (Priority: P1) — err toward **higher recall over higher precision** when deciding *whether* to raise a finding, and toward **precision** in how hard the finding hits (severity, `not_fixable`). It is better to raise a well-evidenced question the user can examine and dismiss than to stay silent on a real error: a user who sees no flag presumes the category is clean and has no surface to disagree — the same rationale that makes PRD 7's evaluation protocol recall-primary.
  * System prompt instructs reviewers to flag only when evidence is directly present in the submission. Evidence grounding is not relaxed by the recall bias: a finding that misreads the submission (e.g., claiming a measurement strategy is undescribed when it is described) is a comprehension failure, not an acceptable false positive, and is the false-positive class that most damages user trust.
  * When the evidence supports a genuine judgment call — the issue may or may not matter — raise the finding framed as a question for the user to resolve, rather than returning an empty `findings` array.
  * Prefer lower severity with caveats over higher severity with weaker evidence. The recall bias governs raising findings, not escalating them: severity anchors and the Unfixability Calibration above stay conservative, since a false Walk Away remains the costliest verdict error.
* **Reviewer Interface Conformance** (Priority: P0)
  * Standard async signature: `async def review(input: ValidatedInput) -> ReviewerResult`. Input is the context reviewer's one-time extraction (attachments parsed once and held in memory, plus the pasted text) and its structured fields only (`analysis_domain`, `analysis_type`, `extracted_context`) — not raw attachments re-read per reviewer, and not the context reviewer's `reasoning_summary` — handed off in-memory by the dispatcher.
* **Reasoning Summary Quality** (Priority: P0) — instruct the reviewer (via the system prompt) to write the emitted `reasoning_summary` field so it is usable by the chat agent:
  * Substantive — describe what was checked, what evidence was considered, why the conclusion was reached.
  * Plain-language — the chat agent uses the reasoning summary to answer in plain English; jargon leaks.
  * Specific to the submission — reference specific phrases or values, not abstract descriptions.
  * For empty-findings returns — describe what the reviewer checked and ruled out.

-----
#### User Experience

The three reviewers are invisible to users as discrete components. The user sees findings tagged with `error_category` values, rendered per PRD 10's report UI alongside PRD 6 findings.

**Happy path** — progress indicator while reviewers run; findings appear in the report sorted per PRD 3; these three categories carry no per-finding limitation note (unlike PRD 6's reviewers).

**Unhappy path** — if a reviewer fails or times out, the category is marked unavailable in the report. If the user asks the chat agent about the unavailable category, it acknowledges the failure and may suggest resubmission. A failed or timed-out category is surfaced explicitly as a labeled placeholder — the technical-failure outcome state per PRD 3's per-category outcome states — never silently omitted.

-----
#### Technical Considerations

* Each reviewer is a direct Anthropic API call with a category-specific system prompt, a per-reviewer JSON schema via native structured outputs, and the context reviewer's one-time extraction (parsed once, held in memory) plus its structured fields (`analysis_domain`, `analysis_type`, `extracted_context`) — not raw attachments re-read per reviewer, not the context reviewer's `reasoning_summary` — as user-prompt content.
* Each system prompt must accomplish: scope definition (with explicit cross-references to the other reviewers), failure-mode enumeration with concrete examples, evidence requirement, structured output schema enforcement, severity calibration anchors, plain-English style for non-technical leaders, and guidance on using context reviewer output without inventing findings from it.
* Each reviewer should produce consistent output across runs of the same input — deterministic structured output where possible. (Sampling parameters like `temperature` are removed on Opus 4.7+ and return a 400 if sent; consistency comes from the structured-output schema and effort setting, not sampling knobs.)
* The three reviewers should share a common prompt header (style guidelines, structured output schema, schema reminder, and the shared Finding Severity framework — see Severity Calibration) and differ only in the category-specific portion. Reduces drift, single place to iterate style, schema, or severity changes — note an edit to the shared header re-versions the `prompt_hash` of all seven reviewers at once.
* Schema structure is guaranteed by native structured outputs; the dispatcher's Pydantic validation is a semantic safety net, not a schema enforcer. Semantic validation error rate >1% per reviewer (wrong enum value, out-of-range severity) signals a prompt quality issue.
* Per-reviewer latency target: median <30s, p95 <60s (per PRD 4). Reviewers run in parallel; these three shouldn't be the bottleneck.
* No additional PII created. `findings` and `reasoning_summary` may quote user content; covered by PRD 9's 90-day retention scrub, which nulls both fields (execution metadata on `reviewer_log` is preserved).

-----
#### Integration Points

* **PRD 2 (Input Handling)** — reviewers receive the validated input object via the dispatcher; trust that structural validation passed.
* **PRD 3 (Report Output & Severity Taxonomy)** — defines the per-finding schema and severity taxonomy these reviewers populate.
* **PRD 4 (Async Dispatch)** — invokes reviewers in Phase 2 fan-out, enforces schema conformance via Pydantic, writes to `reviewer_log`, aggregates findings.
* **PRD 4a (Context Reviewer)** — output handed to each reviewer as user-prompt context (in-memory from the dispatcher).
* **PRD 4b (Chat Agent)** — reads each reviewer's `reasoning_summary` as Phase 3 session context.
* **PRD 6 (Computation-Native Reviewers)** — shares the same interface, structured output contract, schema, and `reviewer_log` write path; differs only in that PRD 6 reviewers add per-finding limitation framing. Whatever prompt patterns converge here should be reused.
* **PRD 7 (Evaluation Framework)** — runs SQL queries against `reviewer_log` to compute per-reviewer recall, precision, F1 against the ground-truth corpus. Corpus must include single-error, co-occurrence, and adversarial cases per category.
* **PRD 9 (Data Logging & Privacy)** — defines `reviewer_log` schema, write timing, and retention.
* **Anthropic API** — direct call per reviewer; native structured outputs (`output_config.format`) enforce schema structure; Pydantic enforces semantic conformance.

---
#### Outstanding Questions

* **Failure-mode prioritization per category** — Nicky's SME review needed to confirm which failure modes are realistic to detect from text alone with v1 reliability. The lists above are first cuts.
* **`not_fixable` precision** — a false `not_fixable` on a Critical finding produces a false Walk Away (the costliest possible verdict error). The unfixability anchors above are a first cut; calibrate precision against the PRD 7 corpus and tighten the prompt before relying on the flag.
* **Per-reviewer recall target** — proposed >70% recall on labeled positives per category; needs SME confirmation against the PRD 7 corpus.
* **Per-reviewer token-cost budget** — unknown until first prompt drafts are sized.
* **Reverse causality / selection-on-outcome detection reliability** — may need to defer specific failure modes to v2 if text-only precision is poor against the corpus.
* **Domain-specific edge cases** — e.g., legitimate exclusion criteria in clinical analysis that look like a DGP finding. Likely v2 calibration.
* **`reasoning_summary` quality metric** — the technical metric is "100% of success/no_findings rows have a non-empty `reasoning_summary`." Non-emptiness is enforced at the schema/validation layer; whether to add a stronger substantive-quality check (beyond non-empty) is deferred to the PRD 7 eval.
