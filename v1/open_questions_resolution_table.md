# Circuit v1 — Open Questions for Resolution (Nicky & Emily)

This is a working table of every **outstanding question** across the Circuit v1 PRDs and the Technical Architecture Spec — both the formal *Outstanding Questions* sections and the unresolved inline margin comments. Inline notes already decided (e.g., support email = `support@getcircuit.app`) are **excluded**; only items still needing a decision are here.

**How to use this:** Fill in the **Answer / Decision** column for each row. Each row is written to be self-contained — you should not need to open the source PRD to understand the question or what it affects. Once filled, hand this back and the decisions will be propagated into the PRD bodies. This is a **live list, not a log** — once a decision is filled in and propagated, the row is removed (git history preserves it).

**Cross-cutting questions** (those that touch several PRDs) are collected once at the top. Per-PRD sections that follow note which cross-cutting items also apply to them, rather than repeating the row.

---

## Cross-Cutting Questions

These span multiple PRDs. Resolving each updates several documents at once.

| ID    | Question                                                                                                        | Context & Implications                                                                                                                                                                                                                                                                                                                                                                                                                                   | Answer / Decision                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| ----- | --------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| XC-11 | Which **AI tools' outputs** should seed the ground-truth corpus's `analysis_input` fields?                      | Real submissions are AI-tool outputs (chattier, markdown-heavy, "here's what I found"), not academic prose — the corpus must include that presentation variance. Open: which tools target users actually use to draft analyses (ChatGPT, Claude, AI-native analytics platforms, others) — ideally informed by a user survey or LinkedIn outreach before Phase 2 case construction. Cross-cutting with marketing/brand reliability claims. Affects PRD 7. | We are choosing to defer this open question for now.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| XC-12 | **Thinking-summary gating spike** — does Opus `thinking: {display: "summarized"}` return *substantive* thinking summaries (a real account of the reasoning process, not a thin restatement of the conclusion) before the `get_reviewer_thinking` retrieval feature ships? | The v1 design captures a per-reviewer `thinking_summary` (to `context_log` / `reviewer_log`, anonymized at the 12-month scrub) and lets the chat agent fetch it on demand via the scoped `get_reviewer_thinking` retrieval tool, kept out of the cached chat prefix. A pre-launch spike must confirm the summaries are substantive; if they are not, the feature is deferred. Affects PRD 4a, PRD 4b, PRD 5, PRD 6, PRD 9. |  |

---

## PRD 4a — Context Reviewer

Also applies: **XC-12** (thinking-summary gating spike).

| ID | Question | Context & Implications | Answer / Decision |
| --- | --- | --- | --- |
| Q4a-1 | Does telling critique reviewers to **act as experts in the extracted `analysis_domain`** actually improve performance? | A classic prompting trick that may be outdated given current model capability. Test empirically via the PRD 7 corpus before baking it into reviewer prompts. (Corpus note: PRD 4a also wants borderline accept/reject examples in the ground-truth set — already covered by PRD 7's gate-case requirements.) | This is an empirical question that we will evaluate later. |

---

## PRD 4b — Chat Agent

Also applies: **XC-12** (thinking-summary gating spike).

| ID | Question | Context & Implications | Answer / Decision |
| --- | --- | --- | --- |
| Q4b-7 | Chat-agent **prompt + pre-launch validation work** (open build items, not pure decisions). | Collectively still open before launch: drafting/testing the system prompt across in-scope clarifications, no-findings explanations, and failed-reviewer acknowledgments (Nicky may supply example Q&A pairs); response-length guidelines (when 2–3 sentences vs. longer); grounding validation (zero fabricated findings in test sessions); multi-turn coherence (5–10 turn tests); and verifying the in-memory-first / `context_log`-fallback read path (Nicky flagged it as easy to get wrong). | This relies on a tuning/validation corpus. Defer for later. |

---

## PRD 5 — Prose-Native Reviewers (Measurement, Selection Bias, Correlation vs. Causation)

Also applies: the recall-target question lives in **Q7-2**; **XC-12** (thinking-summary gating spike) also applies.

| ID | Question | Context & Implications | Answer / Decision |
| --- | --- | --- | --- |
| Q5-1 | **Failure-mode prioritization per category** — which listed failure modes are realistically detectable from text alone at v1 reliability? | Needs Nicky's SME review; the failure-mode lists in PRD 5 are first cuts. Include domain-specific edge cases (e.g., legitimate clinical exclusion criteria that look like selection bias) — likely v2 calibration. | This relies on a tuning/validation corpus. Defer for later. |
| Q5-5 | **Per-reviewer token-cost budget.** | Unknown until first prompt drafts are sized (Data Visualization in PRD 6 will be the largest line item due to image tokens). Establish budgets after initial drafts. | We are choosing to defer this open question for now. |
| Q5-7 | **Reverse-causality / selection-on-outcome detection reliability** — keep in v1 or defer specific failure modes to v2? | These modes may have poor text-only precision against the corpus; may need to defer if eval shows weakness. | This relies on a tuning/validation corpus. Defer for later. |

---

## PRD 6 — Computation-Native Reviewers (Small Sample, Missing Data, Outliers, Data Visualization)

Also applies: **Q5-5** (token cost incl. Data Viz), **Q7-2** (recall targets), **XC-12** (thinking-summary gating spike).

| ID | Question | Context & Implications | Answer / Decision |
| --- | --- | --- | --- |
| Q6-2 | **Outliers fire policy** — flag *absent* outlier discussion as a finding in its own right, or only flag *mentioned* outlier handling? | Flagging absence increases recall but also noise. Affects false-positive rate. | We are choosing to defer this open question for now. |
| Q6-6 | **v2 migration ordering** (not a v1 decision, flagged for planning). | First candidates for an R sandbox (Small Sample? Outliers?) and for MCP/data access (Missing Data?). Worth recording the intended order now even though it's out of v1 scope. | We are choosing to defer this open question for now. |
| Q6-7 | **Failure-mode prioritization** for the four computation categories. | Needs Nicky's SME review, same as Q5-1 but for the text-limited categories (where recall will likely be lower). | See Q5-1 |

---

## PRD 7 — Evaluation Framework & Ground-Truth Corpus

Also applies: **XC-11** (which AI tools' outputs seed the corpus).

| ID | Question | Context & Implications | Answer / Decision |
| --- | --- | --- | --- |
| Q7-1 | **Second annotator** — who is the second domain-literate methodologist? **(v1-blocking)** | Two annotators are required; Nicky is one, the second is TBD and must be confirmed before Phase 0 (corpus calibration) can complete. This is on the critical path. | Defer to later. |
| Q7-2 | **Target metrics** — per-reviewer and aggregate recall/precision targets. | Proposed first cuts: >75% recall prose-native, >60% recall computation-native (text-limited), 0% context-reviewer false-reject, >70% aggregate recall. Set final targets after a pilot run reveals what's achievable; needs SME sign-off (resolves the recall-target questions in PRD 5 and PRD 6). | Defer to later. Low priority. |
| Q7-12 | **CI integration cadence** — weekly scheduled run post-launch? | Optional for v1, recommended v1.1+. Confirm the cadence and target location for posted results. | Defer for now |
| Q7-13 | **PromptLayer scope boundary** — how much of evaluation lives in PromptLayer vs. the SQL harness? | v1 decision: PromptLayer handles reviewer-prompt versioning, the ground-truth corpus as a version-pinned dataset, per-call eval-run tracing, and interactive scoring/diff dashboards; recall/precision/F1 scoring stays the authoritative SQL join against `reviewer_log`/`context_log`, bridged via `prompt_hash`. PromptLayer is dev/CI-only, never in the production request path (preserves A-4). Open: whether to migrate any scoring into PromptLayer's native eval pipelines later. | Adopt PromptLayer for eval tooling as above; keep SQL scoring authoritative for v1. Revisit the scoring-migration question after the pilot run. |

---

## PRD 9 — Data Logging & Privacy

Also applies: **XC-12** (thinking-summary gating spike).

| ID | Question | Context & Implications | Answer / Decision |
| --- | --- | --- | --- |
| Q9-3 | **Anthropic API retention** — does Anthropic retain API inputs/outputs, and for how long? | The privacy disclosure must reflect the full data lifecycle, including third-party processing. (This can be researched against current Anthropic documentation; confirm before finalizing disclosure copy.) | Defer until closer to launch so we can make sure the privacy disclosure is up-to-date |
| Q9-4 | **Supabase free-tier backup policy** — sufficient, or is a manual backup strategy needed? | Determines whether durable-state backup needs its own process. | Defer for now and can upgrade to Pro later |
| Q9-5 | **Disclosure copy** — draft (<100 words). | Must cover what's logged, why, who has access (Circuit team only), what's NOT done (no external sharing, no AI training), that content is sent to Anthropic's API, retention period, the data-deletion option, and the risk of submitting proprietary/sensitive content. May want legal review. | Defer for now, same as Q9-3 |

---

## PRD 10 — Web Application & User Experience

| ID | Question | Context & Implications | Answer / Decision |
| --- | --- | --- | --- |
| Q10-12 | **Copy for the verdict and all error states** — needs drafting in the Powered Analysis voice. | Verdict subheads, Walk Away framing, rate-limit/session-expired/server-error messages. Nicky/brand to draft. | Defer to later, can use placeholders for now |

---

## Technical Architecture Spec

Also applies: **Q9-4** (Supabase backup).

| ID | Question | Context & Implications | Answer / Decision |
| --- | --- | --- | --- |
| A-1 | **Fly.io account/org** — has it been created? Record the org/app name. | Operational prerequisite to deployment; capture the names in the spec once created. | Defer |

---

*Compiled from PRDs 1–11 and the Technical Architecture Spec (Circuit v1). This is a live list — resolved rows are removed once their decision is propagated into the PRD bodies (git history preserves them); only items still needing a decision remain.*
