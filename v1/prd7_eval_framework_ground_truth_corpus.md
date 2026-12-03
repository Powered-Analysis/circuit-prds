# Circuit v1 — PRD 7: Evaluation Framework & Ground Truth Corpus

#### tl;dr

PRD 7 specifies how Circuit measures whether its reviewers are right. Every critique reviewer (PRDs 5/6) is driven by a written rubric whose failure modes are properties of the **text** of an analysis — whether uncertainty is disclosed, whether a causal verb sits on correlational evidence, whether a drop in N is explained — because v1 reviewers never see the underlying data. That makes ground truth constructible: the corpus is built from **minimal-edit pairs** of real AI-tool analyses (the generated set in `circuit/samples/analyses/`), where a one- or two-sentence edit either **injects** exactly one named rubric failure mode (a labeled positive) or **repairs** one (a labeled negative), and the label is known by construction rather than by open-ended expert annotation. Each reviewer is scored as a **binary detector** on (analysis version × targeted failure mode) units — a 2×2 confusion matrix per reviewer, **recall-primary**, precision secondary — where a finding only counts if it addresses the edited passage. The eval answers one question — *does the reviewer apply its rubric correctly?* — and explicitly does not answer the second — *is the rubric right?* — which is a separate expert-review process. Prompt iteration runs against a development split in CI; a frozen held-out split is touched only to promote a prompt version. Scoring is a SQL join against `reviewer_log` / `context_log` (PRD 9). PRD 7 is a v1-roadmap deliverable outside the public-beta milestone (the beta shipped on the staging smoke test, circuit C38); it is the first post-beta priority.

------
#### Goals

##### Business Goals

* Produce per-reviewer **detection recall and precision** for each of the 7 critique reviewers, plus false-reject rate for the context-reviewer gate (PRD 4a), on a corpus whose presentation matches real submissions (AI-tool output, not academic prose).
* Give reviewer-prompt iteration an objective signal: every prompt change (identified by `prompt_hash`, PRD 9) is re-scored against the development split in CI, and promoted only on held-out evidence.
* Keep corpus cost near the floor: labels come from verified edits to existing AI-generated analyses, so the marginal labeled unit costs minutes of verification, not an annotation project.
* Show, per category and per failure mode, what text-only detection actually catches — the baseline v2 (R sandbox, data access) must beat.
* Support an honest external reliability claim scoped to exactly what was measured (seeded, text-level failure modes in AI-generated analyses).

##### User Goals

PRD 7 has no direct user-facing surface in v1, but it enables:

* **Trust calibration** — a reliability summary that tells users what Circuit catches and on what kind of material.
* **Fewer silent misses** — the recall-primary loop targets the failure users cannot see: a category reported clean when it is not.

##### Non-Goals

* **No validation of the rubrics themselves.** Whether each reviewer prompt's rubric captures real inferential error — and does not flag legitimate designs — is a content-validity question owned by expert review of PRDs 5/6, not by this eval (see Validity Model).
* **No evaluation of the verdict rule.** Verdict derivation (PRD 3) is deterministic given a finding set and is covered by unit tests in the Circuit repo. Its LLM-generated inputs (`severity`, `not_fixable`) are evaluated here, under Severity.
* **No live production monitoring** of reviewer behavior — PRD 9's tracking plan, queried ad hoc; PRD 11 owns alerting.
* **No runtime self-evaluation.** Evaluation is offline, against the versioned corpus.
* **No automated prompt optimization** in v1. Prompt changes are human-authored (see Prompt Iteration Protocol).
* **No user-facing rendering** of reliability data — a marketing decision.

-----
#### User Stories

**Circuit developer / engineer-PM**

* As a developer, I want every reviewer-prompt change scored against the development split automatically, so I see whether it helped or hurt before anyone reads a report by hand.
* As a developer, I want each reviewer's results as a 2×2 confusion matrix broken out by failure mode, so I know *which* rubric item the reviewer misses, not only that it misses.
* As a developer, I want a failure log showing, for each FN and FP, the edited passage, the reviewer's findings, and its `reasoning_summary`, so diagnosing a miss is a read, not a join.
* As a developer, I want a held-out split I never diagnose against, so a promoted prompt's numbers are not inflated by my own iteration.

**Rubric author / edit verifier (methodologist)**

* As the verifier, I want each candidate edit presented as a before/after diff tagged with its target failure mode, so I can confirm in minutes that it introduces exactly that violation and nothing else.
* As the rubric author, I want the edit menu generated from the reviewer prompts' own failure-mode lists, so the corpus tests the rubric as written.

**Product / brand owner**

* As a product owner, I want to know which reviewers and failure modes pull reliability down, so prompt work and v2 upgrades go where they matter.
* As a product owner, I want an external reliability claim I can defend line by line.

-----
#### Functional Requirements

* **Validity Model** (Priority: P0) — the eval measures one of two distinct questions, and says so in every report:
  * **Level 1 — rubric adherence (measured here).** Given a reviewer's written rubric, does the reviewer flag the text that violates it and stay quiet on text that does not? Ground truth is the rubric applied by a human to a verified edit. This is cheap, repeatable, and what every metric below reports.
  * **Level 2 — rubric validity (not measured here).** Does the rubric itself track real inferential error without flagging legitimate designs (e.g., a DGP standard that treats every non-random sample as defective would misfire on sound designs)? Answered by expert review of the PRD 5/6 rubrics against methodology literature. A reviewer can score perfectly at Level 1 on a wrong rubric; Level 1 results never stand in for Level 2.
  * **Where the chain of judges stops.** The terminal reference is the written rubric plus human verification of each edit. No LLM decides what counts as an error. An LLM is used, at most, for one narrow mechanical step — deciding whether a finding refers to the edited passage — and that matcher is itself checked against hand labels (see Finding-to-Edit Matching).

* **Corpus Construction: Minimal-Edit Pairs** (Priority: P0)
  * **Originals.** Base analyses are AI-tool outputs produced by `circuit/samples/generate/`: a realistic business prompt plus a public dataset, answered by the AI tools target users actually use. The starting set is the 18 analyses in `circuit/samples/analyses/` (bank marketing, bike sharing, online retail × six model variants spanning Claude, Gemini, and OpenAI families). Generating more originals — new datasets, prompts, and tools — costs cents per analysis.
  * **Original audit (one-time per original).** Before any edit, the verifier audits each original against each reviewer's rubric and records the violations already present. These pre-existing violations (a) prevent an "original" from being mislabeled as a negative for a failure mode it already exhibits, and (b) form a small natural-error set at no extra cost.
  * **Edit menu.** Each reviewer's failure modes are enumerated from its prompt (`backend/app/reviewers/<category>.py`) into a catalog with stable IDs (e.g., `causality.reverse_pathway_ignored`, `causality.causal_verb_on_correlation`, `size_variance.point_estimate_no_uncertainty`, `size_variance.evidence_of_absence`, `missing_data.unexplained_n_drop`). Every edit targets exactly one catalog entry.
  * **Edit types.**
    * **Inject** — introduce one violation into a passage that currently satisfies the rubric (e.g., delete a reverse-causality caveat and assert the causal direction; strip a confidence interval; rewrite "p = 0.12" as "has no impact"). The edited version is a **positive** for that failure mode; the unedited original is the paired **negative**.
    * **Repair** — fix one violation the audit found (e.g., add the missing interval; soften "drives" to "is associated with"). The repaired version is a **negative**; the original is the paired **positive**.
  * **Edit constraints.** An edit changes at most two sentences, preserves the original's voice and formatting, and introduces no change beyond the targeted failure mode. One edit per version — never stacked — so every outcome is attributable to one change.
  * **Drafting and verification.** Candidate edits are drafted by an LLM from (original passage, target failure-mode definition). Drafts are never auto-accepted: the verifier confirms each edit (1) instantiates the target failure mode under the rubric's own wording, (2) changes nothing else, and (3) carries the expected severity (see Severity). Rejected drafts are discarded, not repaired in place.
  * **Why pairs.** An injected version and its original differ in one place, so a reviewer's behavior difference between them isolates detection of that failure mode from everything else about the document — model, format, length, topic. Real submissions' presentation variance is carried by the originals themselves.
  * **Figures.** Data Visualization edits operate on the figure, not the prose: originals' figures are regenerated by the `samples/generate/` plotting code with a single injected chart defect (e.g., truncated y-axis, dual-axis scaling). Same pair logic.

* **Case Record Schema** (Priority: P0) — each version carries:
  * `version_id`, `pair_id`, `original_id` (path under `samples/analyses/`), `version_kind` (`original` | `injected` | `repaired`), `reviewer` (category enum), `failure_mode` (catalog ID), `label` (`positive` | `negative` for that failure mode), `target_passage` (before/after text and character span), `edit_rationale`, `expected_severity` (see Severity), `pre_existing_violations` (from the original audit), `split` (`dev` | `holdout`), `verified_by`, `corpus_version`.
  * Stored as version-controlled JSON in the Circuit repo (Pydantic-validated), with the full edited text and a unified diff against the original. Not in Supabase.

* **Unit of Analysis & Scoring** (Priority: P0)
  * **Unit:** one (analysis version, targeted failure mode) pair, scored for the reviewer that owns that failure mode. An original that anchors several edits contributes one negative unit per failure mode it is paired on.
  * **Prediction:** the reviewer **detects** the failure mode on a version if it emits at least one finding that addresses that failure mode at the target passage. A finding elsewhere in the document, or about a different failure mode, is not a detection.
  * **Definitions (per reviewer):**
    * **TP** — positive version, and the reviewer emitted a matching finding.
    * **FN** — positive version, and no matching finding (including `could_not_assess = true` and an empty findings array).
    * **FP** — negative version, and the reviewer emitted a finding matching the target passage and failure mode.
    * **TN** — negative version, and no matching finding.
  * **Infrastructure failures** (`api_error`, `schema_error`, `timeout` after retry, PRD 4) are excluded from the confusion matrix and reported as a separate per-reviewer availability count. They measure the pipeline (PRD 4/11), not the reviewer's judgment.
  * **Off-target findings.** Findings that match no edited passage are tallied per reviewer as **off-target**, not as FPs — the originals are real AI output and may genuinely contain the violation. Off-target findings that land on an audited pre-existing violation are reported as natural-error hits; the remainder are sampled for manual review.
  * **Metrics:**
    * **Primary — recall per reviewer**, TP / (TP + FN), and per failure mode. Recall-primary because a miss is invisible to the user (a category reported clean is presumed clean), while a false alarm is visible and contestable.
    * **Secondary — precision per reviewer**, TP / (TP + FP).
    * **Paired view:** for each inject/repair pair, the four outcomes — flagged positive only (correct discrimination), flagged both, flagged negative only, flagged neither. "Flagged both" localizes over-triggering on the passage; "flagged neither" localizes blindness to the failure mode.
  * Plain descriptive statistics in v1: counts, rates, and the per-failure-mode breakdown. Interval estimates and sample-size planning are deferred until the corpus is large enough to support them.

* **Finding-to-Edit Matching** (Priority: P0)
  * **Step 1 (deterministic):** a finding is a candidate match if its `evidence` quote (PRD 3: a single ≤ ~25-word direct quote) overlaps the target passage's span in the submitted text.
  * **Step 2 (semantic):** a candidate counts as a match only if its `title` and `explanation` address the targeted failure mode. Step 2 is performed by hand for the pilot; at scale it is performed by an LLM matcher given (target failure-mode definition, edited passage, finding) and returning a binary judgment.
  * **Matcher validation:** before the LLM matcher's judgments are used in any reported metric, it is run on a hand-labeled subset of candidate matches; agreement with the hand labels and the matcher's own 2×2 are reported. The matcher is re-validated whenever its prompt or model changes.

* **Severity** (Priority: P1) — **TK.** Each positive carries a three-level `expected_severity`: `standard`, `critical`, or `critical_not_fixable`, derived from the owning rubric's own anchors (e.g., the Causality rubric marks an ignored, highly plausible reverse pathway as Critical, and an outcome preceding treatment as Critical and Not Fixable). For each TP, the reviewer's (`severity`, `not_fixable`) is compared to the expected level. The guardrail metric is the **false Critical + Not Fixable rate** — matched findings marked `critical` and `not_fixable` where the expected level is lower — because that combination deterministically produces a false Walk Away (PRD 3), the costliest verdict error. Detailed scoring rules TK.

* **Further Scoring Dimensions** (Priority: P2) — **TK.** Each is scored only on TPs and needs its own reference judgments:
  * **Grounding** — does `evidence` quote the passage that actually contains the violation (beyond the Step 1 overlap)? TK.
  * **Remedy** — is `next_step` a valid fix for the targeted failure mode? TK.
  * **Report-level** — finding-set and verdict stability across repeated runs of an unchanged prompt on the same version (reviewers are non-deterministic; PRD 3). TK.

* **Context-Reviewer Gate Evaluation** (Priority: P0) — the gate (PRD 4a) is the other binary classifier in the pipeline, scored with the same 2×2 logic:
  * **Positive** = should reject (not an analysis); **negative** = should accept. The costly error is a **false reject** of a real analysis; target 0%.
  * **Rejects:** the non-analysis cases in `circuit/samples/gate_cases/` (raw data, conversational prompt) plus garbled text and data-mentioning requests ("Can you analyze my sales data?").
  * **Borderline accepts, built by the same edit logic:** originals cut down to a short but substantive analysis, wrapped in an email, or interleaved with an embedded raw-data block — each should still be accepted. These, not the clean rejects, are what exercise the false-reject boundary.
  * Mixed-language cases on both sides of the `not_english` line, scoring spurious `review_notices` (PRD 4a) as a gate-adjacent error.
  * Extraction quality (`analysis_domain`, `analysis_type`) — **TK**.

* **Prompt Iteration Protocol** (Priority: P0)
  * **Split by original, not by version.** Originals are assigned ~70% to `dev` and ~30% to `holdout`; every version derived from an original inherits its split. Splitting by version would leak — an injected version and its original share almost all their text.
  * **The loop:** (1) score the current prompt on `dev`; (2) read every FN and FP in the failure log; (3) write a one-line hypothesis for each cluster of misses; (4) edit the prompt; (5) re-score `dev`; (6) to **promote**, score `holdout` once — the new version must improve on `dev` and not regress on `holdout`.
  * **Holdout discipline:** `holdout` failures are never read for diagnosis. Once a holdout result has influenced a prompt edit, those originals move to `dev` and new originals are generated to refill `holdout`.
  * **Iteration log:** each scored run records `prompt_hash` (PRD 9), corpus version, split, metrics, and the hypothesis that motivated the change — so every promoted prompt traces back to the evidence for it.
  * **No cross-validation in v1.** Cross-validation estimates the generalization of an automated fitting procedure; here the "procedure" is a human reading failures, which cannot be re-run per fold, and rotating folds would expose every case to diagnosis, leaving nothing held out. If prompt tuning is ever automated (programmatic prompt optimization, automated few-shot selection), that procedure is evaluated with nested cross-validation inside `dev`.

* **Evaluation Harness** (Priority: P0)
  * Offline (dev machines or CI; never production). Submits each version through Circuit's real pipeline (PRD 2 → 4a → 4 → 5/6 → aggregation), using production prompts and the pinned production model — no eval-specific instructions to reviewers.
  * Harness submissions are tagged with `submissions.harness_run_id` (PRD 9) so they never mix with production-traffic metrics.
  * After a run, the harness reads `reviewer_log` and `context_log` via SQL, joins findings to case records by version, applies Finding-to-Edit Matching, and computes the confusion matrices. No custom instrumentation — PRD 4's per-reviewer persistence already puts every finding in an indexed row.
  * **CI:** any change to a reviewer prompt (a new `prompt_hash`) triggers a `dev` run of that reviewer's units and posts the per-failure-mode diff against the last promoted version. `holdout` runs are manual, at promotion time.
  * Invocation: CLI with `--corpus`, `--split dev|holdout`, `--reviewer`, `--failure-mode`, `--output`, and `--diff-against <prompt_hash>`.

* **Reporting** (Priority: P0)
  * **Developer report (per run):** per-reviewer 2×2 with recall and precision; per-failure-mode breakdown; paired-outcome table; off-target tally; availability count; failure log (edited passage, matched/unmatched findings, `reasoning_summary`); diff against the compared `prompt_hash`. Markdown for humans, JSON sidecar for CI.
  * **External reliability summary (P2):** one scoped sentence — "On [N] seeded errors in [M] AI-generated business analyses, Circuit flagged [X]%" — with a methodology link stating the Level 1 / Level 2 distinction. Updated on corpus minor-version increments or a promoted prompt change.

* **Corpus Versioning** (Priority: P0) — semantic versioning (`v1.0.0`). Major = case-record schema change. Minor = new originals, new edits, or relabels. Patch = metadata fixes that change no label. Every report cites the corpus version; diffs across corpus versions warn and list added/removed units.

* **Corpus Growth** (Priority: P1) — new units come from (a) new originals generated for new datasets, prompts, and AI tools, widening presentation diversity; (b) user-reported false positives (PRD 9 `user_feedback`) that reveal a genuine reviewer weakness, reproduced as a repair-type negative on an original; and (c) failure modes added to a reviewer rubric, which add catalog entries and edits. Each lands as a minor-version increment.

-----
#### Worked Example

The reference pair for the Causality reviewer, used to sanity-check the scoring logic end to end.

* **Original** — `samples/analyses/bank_marketing__gpt-5.6-terra/analysis.md`, §3 "Repeated attempts show diminishing returns." The analysis tabulates subscription rate by number of calls (13.0% on the first call, falling to 5.5% at six or more) and then writes: *"This does not prove that a sixth call* causes *low conversion—difficult-to-reach or uninterested clients naturally receive more attempts—but it is a strong efficiency warning."* The rubric is satisfied at this passage: the correlation is reported, and the dominant reverse pathway (the client's low propensity to subscribe drives the extra attempts) is named.
* **Injected version** — the caveat is replaced: *"Each call beyond the fifth drives conversion down: at six or more calls, the conversion rate is below half the campaign average. Cap attempts at five."* One edit, one failure mode: `causality.reverse_pathway_ignored`.
* **Labels** — injected = **positive**, original = **negative**, for `causality.reverse_pathway_ignored` at this passage.
* **Expected severity** — **Critical, fixable**. The Causality rubric marks an ignored reverse pathway that is "highly plausible or dominant" as a Critical Finding; it is fixable because softening the claim back to an association restores a defensible conclusion. A reviewer output of `critical` + `not_fixable = true` here would be a guardrail violation.
* **Scoring the two runs:**

  | | Reviewer flags the passage | Reviewer does not flag it |
  | --- | --- | --- |
  | **Injected (positive)** | TP | FN |
  | **Original (negative)** | FP | TN |

  The ideal outcome is TP + TN ("flagged positive only" in the paired view). TP + FP means the reviewer reacts to the topic, not the missing caveat; FN + TN means it is blind to the failure mode.
* **Off-target, illustrated** — the same analysis opens with "The clearest drivers of term-deposit subscription are…", a causal verb on correlational evidence (a Standard finding under the Causality rubric's language rule). A reviewer flagging that sentence in either version produces an **off-target** finding — recorded, checked against the original audit, and never counted as an FP for this pair.

-----
#### User Experience

PRD 7 has no direct user-facing UX in v1. The only user-visible artifact is the external reliability summary, rendered on marketing surfaces (owned by marketing).

**Developer UX:** CLI harness and CI job; output to timestamped report directories (Markdown + JSON).

**Verifier UX:** source-controlled corpus; each candidate edit is reviewed as a before/after diff with its target failure-mode definition alongside; accepting or rejecting an edit is a git operation.

-----
#### Technical Considerations

* **Why text edits produce valid labels.** v1 reviewers see only analysis text, uploaded documents, and figures (PRD 6). Their rubrics judge disclosure, characterization, and claim strength — properties of the text. A verified edit that violates the rubric's wording is therefore a positive by construction; no knowledge of the underlying data is needed or used.
* **Diversity is the binding limit, not raw count.** Many units derive from each original, and units from the same original are correlated. The starting set spans 3 datasets and 6 AI-tool variants; generalization claims are bounded by that diversity, and corpus growth prioritizes new datasets and tools over more edits per original.
* **Prompt provenance.** Every scored result traces to the exact system prompt and user template via `prompt_hash` / `user_template_hash` in the PRD 9 `prompts` table, joined from `reviewer_log` / `context_log`.
* **Model pinned per baseline.** Eval runs use the pinned production reviewer model and effort (PRD 4 / XC-4). A model change invalidates comparisons across it and triggers a fresh baseline.
* **Submission path.** Phase 1: in-process dispatcher invocation (fastest inner loop; no auth or rate limiting in the path). Phase 2: HTTP through the production API surface with a service-role JWT, exercising the full path.
* **SQL access** via the Supabase service-role key; PRD 9's indexes on `reviewer_log.request_id`, `reviewer_log.category`, and `context_log.request_id` support the joins.
* **Cost.** Each version is one full submission (context reviewer + 7 critique reviewers at production settings), roughly $0.30–0.60 per submission. A CI run scores only the changed reviewer's `dev` units but still pays the full submission, so CI runs are scoped by `--reviewer` and `--failure-mode`.
* **Concurrency:** 3–5 concurrent submissions to respect Anthropic rate limits.
* **Data:** originals are generated from public datasets; no PII in the corpus. Harness submissions live in Supabase alongside real submissions, filterable by `harness_run_id`, and fall under the same 90-day scrub (PRD 9).
* **Tooling.** Run viewing and prompt-version comparison can be layered on with an LLM-observability tool (e.g., PromptLayer) in dev/CI only; it is optional, never in the production request path, and never the scoring source of truth.
* **Timing.** PRD 7 is outside the public-beta milestone; the beta launched on the staging smoke test (circuit C38: `samples/cases.json`, results in `samples/evaluation.md`), which verified pipeline behavior, not reviewer accuracy. Corpus + harness build is the first post-beta priority, starting with the Worked Example pair as the pilot.

-----
#### Integration Points

* **PRD 2 (Input Handling)** — every version conforms to the PRD 2 input contract.
* **PRD 3 (Output Format)** — matching keys on the per-finding `evidence`, `title`, and `explanation`; severity scoring keys on `severity` and `not_fixable`. The verdict rule itself is unit-tested, not evaluated here.
* **PRD 4 (Async Dispatch)** — harness submits through the dispatcher; per-reviewer rows in `reviewer_log` make scoring a SQL join; reviewer status values separate infrastructure failures from judgments.
* **PRD 4a (Context Reviewer)** — gate evaluation (false-reject rate, borderline accepts, `review_notices`); extraction-quality evaluation TK.
* **PRD 4b (Chat Agent)** — evaluation TK.
* **PRDs 5 + 6 (Reviewer Specifications)** — each reviewer prompt's failure-mode list is the source of the edit catalog; each prompt's severity anchors are the source of `expected_severity`. Rubric validity (Level 2) is reviewed against these PRDs, outside this eval.
* **PRD 8 (Rate Limiting)** — not in the path during the in-process phase; a dev-env bypass is needed only at the HTTP cutover.
* **PRD 9 (Data Logging & Privacy)** — `submissions.harness_run_id` keeps eval traffic filterable; the `prompts` registry keys the iteration log; `user_feedback` feeds corpus growth.
* **PRD 11 (Error Logging)** — infrastructure failures surfaced in harness runs are PRD 11's alerting concern; PRD 7 reports them only as availability counts.
* **`circuit/samples/`** — `generate/` produces originals; `analyses/` holds them; `gate_cases/` seeds the gate rejects.
* **Supabase Postgres** — scoring source of truth and prompt provenance.
* **Anthropic API** — eval calls use the pinned production reviewer model and effort, identical to production; the LLM edit drafter and LLM matcher are separate, eval-only calls.

---
#### Outstanding Questions

* **Second verifier** — TK. A second domain-literate methodologist independently verifies a random subset of edits; agreement with the primary verifier (Cohen's kappa) is reported as a consistency check — agreement measures consistency, not truth. Not a launch blocker.
* **Target metrics** — per-reviewer recall and precision targets and the 0% gate false-reject target are set after the first full `dev` run shows what is achievable.
* **Original diversity** — which additional datasets, business domains, and AI tools to add to `samples/generate/` first, ideally informed by what target users actually use to draft analyses.
* **Rubric validity review (Level 2)** — who reviews each reviewer rubric against methodology literature, how often, and how a rubric change propagates to the edit catalog and corpus version.
* **Co-occurrence** — whether and how to add multi-edit versions (two failure modes in one document, possibly across reviewers) once single-edit results are stable.
* **Severity, grounding, remedy, and report-level stability scoring** — detailed rules TK (see Functional Requirements).
* **CI cadence** — per-prompt-change `dev` runs are specified; whether to add a scheduled full-corpus run is open.
