# PRD Propagation Task

You are running inside a GitHub Actions workflow triggered because changes were made to files in `v1/` and those changes have been quiet for at least one hour.

The run metadata and diff are appended below.

Your job is to perform three tasks across the entire `v1/` directory, then open **exactly one pull request** containing all edits. If no edits are needed for any task, do **not** open a PR (the run is complete; note this in your final message).

---

## What is Circuit?

Circuit is an AI-powered critique tool that reviews AI-generated data analysis for inferential errors across seven categories. Circuit v1 ships as a single Fly.io-hosted web application: an async Python backend (FastAPI + uvicorn) that calls the Anthropic API directly, fronted by a React single-page app using TypeUI as the recommended component library, with React + Tailwind + headless components as the fallback. Work is concentrated in three areas: **engine** (dispatcher + 8 reviewers + chat agent), **infrastructure** (auth, logging, rate limiting), and **frontend** (submission interface + report rendering + follow-up chat UI).

## How this PRD set works

`v1/` contains product requirement documents (PRDs), architecture specs, and additional context files. The PRDs share a strict template and are heavily cross-referenced.

**PRD file structure:**
- `# Circuit v1 — PRD N: <Title>`
- `#### tl;dr`
- `#### Goals` → `##### Business Goals`, `##### User Goals`, `##### Non-Goals`
- `#### User Stories`
- `#### Functional Requirements`
- `#### User Experience`
- `#### Technical Considerations`
- `#### Integration Points` ← lists other PRDs this one depends on
- `#### Outstanding Questions` ← **always the last section; a live bulleted list**

**Non-PRD files in scope:**
- `technical_architecture_spec.md` — the foundational contract every PRD assumes; treat like a PRD for propagation purposes
- `database_er_diagram.md` — the visual companion to the architecture spec: the v1 Supabase Postgres schema rendered as a Mermaid ER diagram. Treat like a PRD for propagation purposes. Note the schema is authoritatively **owned by PRD 9** (logging tables), **PRD 1** (`authorized_users`, `user_profiles`), and **PRD 8** (`rate_limits`); in any conflict those PRDs supersede the diagram, so it is primarily a **downstream target** kept in sync with schema decisions rather than a source of them.
- `prd_breakdown.md` — living master index organizing all PRDs by tier and dependency
- `open_questions_resolution_table.md` — the authoritative working table of every outstanding question across the v1 PRDs and the architecture spec, each with an **Answer / Decision** column filled in. This is NOT a PRD. A **filled-in** Answer / Decision cell is an authoritative decision (it wins over any conflicting restatement elsewhere); an **empty** cell is a still-open question. Resolved rows are **removed** (not archived); git history is the log. This file replaces the former `open_questions_outstanding_topics.md` cross-cutting tracker.

**Outstanding Questions conventions:**
- Markdown `*` bullets, often with a `**Bold label:**` lead-in
- Inline answers use Obsidian highlight syntax: `==`
- A question that already has an inline `==answer` is a candidate for removal **if and only if** the solution can be propagated through all applicable PRDs
- This is a **live list, not a log** — remove resolved items rather than striking through or annotating

---

## Task 1 — Propagate changes to all PRDs

**Source of truth:** the changed files listed in the run metadata below. Where a decision was made in those files, that decision wins over any conflicting restatement elsewhere.

**Special case — `open_questions_resolution_table.md`:** when this is a changed file, each **newly filled-in Answer / Decision cell** is the decision to propagate. Apply that decision to every PRD body, the architecture spec, and the ER diagram that the question's *Context & Implications* column says it affects (the per-row "Affects …" notes and the per-PRD "Also applies" lines map the dependents). An empty Answer / Decision cell is a still-open question — do not propagate or invent an answer for it.

**How to proceed:**
1. Read the diff appended below to understand what changed.
2. Identify the shared facts that were updated (e.g., a table column was renamed, a status enum value was changed, the thinking-block mechanism was revised, or an Answer / Decision cell in the resolution table was filled in).
3. For each changed shared fact:
   a. Locate every other file in `v1/` — including `technical_architecture_spec.md` and `database_er_diagram.md` — that restates that fact. Use each PRD's `#### Integration Points` section as a map of dependents. For schema changes, the ER diagram is a propagation target, but if a diagram edit ever conflicts with a schema fact owned by PRD 9, PRD 1, or PRD 8, the owning PRD wins.
   b. Update those files to match the changed file. Conflicts resolve in favor of the most recent change (the changed files win).
4. Do not change anything unrelated to the diff. Do not "clean up" unrelated inconsistencies; scope this strictly to what changed.

**PR body section header:** `## Task 1 — Propagation`
List each file you edited and a one-line rationale (e.g., "prd5_prose_reviewers.md — updated `reasoning_summary` → `thinking_block` per PRD 4 canonical decision"). If no propagation was needed, write "No cross-PRD propagation required."

---

## Task 2 — Resolve Outstanding Questions

**How to proceed:**
1. Scan the `#### Outstanding Questions` section of **every PRD** (and the `## Open Questions and TODOs` sections of `technical_architecture_spec.md`).
2. A question is resolved if 
   - It already has an inline answer (indicated by the Obsidian highlighting syntax `==`) **AND** the solution is propagated through all applicable PRDs (either manually by the developers or as part of Task 1), OR
   - The diff in this run directly answers it (a decision was made that settles the question), OR
   - The `open_questions_resolution_table.md` row covering that question now carries a filled-in **Answer / Decision** and that decision has been propagated as part of Task 1.
3. Remove resolved bullets. Do not remove questions that are genuinely still open.
4. Do not invent answers, add commentary, or rewrite open questions. Only remove.
5. The `open_questions_resolution_table.md` tracker is handled in Task 3 — skip it here.

**PR body section header:** `## Task 2 — Resolved Outstanding Questions`
List each question removed, with the PRD it came from and a one-line rationale. If no questions were resolved, write "No outstanding questions resolved."

---

## Task 3 — Update trackers

**`open_questions_resolution_table.md`:**
- This file is a live list, not a log. Remove any row whose **Answer / Decision** cell is now filled in **and** whose decision has been fully propagated (Task 1) **and** whose matching PRD Outstanding Question has been removed (Task 2). Git history preserves the decision.
- Leave rows with an **empty** Answer / Decision cell untouched — those are still open. Never fill in an answer yourself or invent one.
- If the diff surfaces a genuinely new open question that isn't already a row, add it as a new row with an **empty** Answer / Decision cell — to the *Cross-Cutting Questions* section if it spans multiple PRDs, otherwise to the relevant per-PRD section. Match the existing column format and ID scheme.
- Do not restructure the table or rewrite existing question text.

**`prd_breakdown.md`:**
- Update any tier/dependency summaries that reference facts the diff changed (e.g., if a table name changed, update the bullet that mentions it).
- Do not restructure the document; only edit affected bullet text.

**PR body section header:** `## Task 3 — Tracker Updates`
Describe what was added/removed/edited in each tracker. If neither file needed changes, write "No tracker updates required."

---

## CI environment conventions

You are running headlessly inside a GitHub Actions runner. Follow these conventions to avoid permission errors:

- **Never use `cd`** — Claude Code blocks `cd` combined with git or write operations. Always use `git -C /home/runner/work/powered-analysis-vault/powered-analysis-vault <subcommand>` instead.
- **Never write to `/tmp`** — writes outside the working directory are blocked. Write any temp files (e.g. PR body, commit message) directly into the working directory.
- **Never use `rm`** — file deletion requires a permission not granted in this session. To clean up an untracked file, use `git -C /home/runner/work/powered-analysis-vault/powered-analysis-vault clean -f <filename>` instead.
- **Avoid compound commands that mix `cd` with writes** — if you need multiple operations, run each as a separate `Bash` call.
- **Commit messages with multiple paragraphs** — pass them via `-m` flags (one per paragraph) rather than writing to a temp file.

---

## Output contract

Open **one pull request** with:
- **Branch name:** `prd-propagation/<first-8-chars-of-analyzed-sha>`
- **Title:** `PRD propagation: <brief description of the main change, ≤ 60 chars>`
- **Body:** The three sections above (`## Task 1`, `## Task 2`, `## Task 3`), followed by:
  ```
  ---
  analyzed-sha: <FULL analyzed-sha from run metadata>
  ```
  (This line is machine-read by the workflow to track which commit was processed — do not omit it.)
- **Label:** `prd-propagation` (create the label if it doesn't exist: `gh label create prd-propagation --color 5319E7 --description "Automated PRD consistency pass"`)
- **Base branch:** `main`

If all three tasks produced no changes, **do not open a PR**. Instead, output a brief message explaining that the PRD set is already consistent with the diff and no edits were needed.