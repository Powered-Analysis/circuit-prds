# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

Documentation-only repository: PRDs and related specs for **Circuit**, an AI-powered analysis critique tool. There is no application code, build, test, or lint tooling here. The actual Circuit app build lives in the separate `Powered-Analysis/circuit` repository, which consumes this repo as a git submodule — this repo holds its documentation and specs.

## What Circuit is (product framing that governs the PRDs)

Circuit is a skeptical reviewer for AI-generated analysis, aimed at non-technical leaders. Four design principles constrain every PRD — preserve them when editing:

1. **Critic, not analyst.** Circuit reviews AI output; it never produces analysis itself.
2. **Poses questions, doesn't answer them.** Findings surface potential errors for the user to resolve in their own analytics tool. "Walk away" is a legitimate verdict.
3. **Users never write code.** GUI only — no CLI, no R/Python package.
4. **The output *is* the product** — a structured critique report with error category, severity, evidence, and a copy-paste remediation prompt.

Architectural given: the v1 backend is an async Python service calling the Anthropic API directly; review dispatch is an in-process code module. The Claude Agent SDK is **not** used. See `v1/technical_architecture_spec.md`.

## Structure

- `v1/` — the Circuit v1 PRDs and specs. `prd_breakdown.md` is the authoritative index (PRDs organized by tier and dependency); `open_questions_resolution_table.md` tracks outstanding decisions; `technical_architecture_spec.md` and `database_er_diagram.md` are non-PRD reference specs.
- `template_library/` — reusable templates: `circuit_prd_template.md`, `technical_design_document.md`, `user_testing_plan.md`.

## Conventions

- Start any new PRD or doc from the matching template in `template_library/`.
- When PRDs change, keep `prd_breakdown.md` (the authoritative index) in sync, and remove resolved rows from `open_questions_resolution_table.md` — it's a live list, not a log (git history preserves removed rows).
- Preserve the PRD cross-reference style (e.g., "PRD 4a", "PRD 8") and the tier/dependency ordering when editing.
- PRD files in `v1/` are named `prd<N>_<slug>.md` (e.g. `prd4a_context_reviewer.md`, `prd1_authentication_access_control.md`) — no spaces.

## CI behavior

`.github/workflows/notify-circuit.yml` fires on every push to `main`: it sends a `repository_dispatch` (`event_type=prds-updated`) to `Powered-Analysis/circuit` to sync the submodule pointer there. Merging PRD changes to `main` therefore propagates them downstream automatically — no manual step in the circuit repo needed.
