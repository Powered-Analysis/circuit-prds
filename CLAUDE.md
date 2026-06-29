# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

Documentation-only repository: PRDs and related specs for **Circuit**, an AI-powered analysis critique tool. There is no application code, build, test, or lint tooling here. The actual Circuit app build lives in the separate `Powered-Analysis/circuit` repository — this repo holds its documentation and specs.

## Structure

- `v1/` — the Circuit v1 PRDs and specs. `prd_breakdown.md` is the authoritative index (PRDs organized by tier and dependency); `open_questions_resolution_table.md` tracks outstanding decisions; `technical_architecture_spec.md` and `database_er_diagram.md` are non-PRD reference specs.
- `template_library/` — reusable templates: `circuit_prd_template.md`, `technical_design_document.md`, `user_testing_plan.md`.

## Conventions

- Start any new PRD or doc from the matching template in `template_library/`.
- When PRDs change, keep `prd_breakdown.md` (the authoritative index) in sync, and remove resolved rows from `open_questions_resolution_table.md` — it's a live list, not a log (git history preserves removed rows).
- Preserve the PRD cross-reference style (e.g., "PRD 4a", "PRD 8") and the tier/dependency ordering when editing.
