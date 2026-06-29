# circuit-prds
Storage of PRDs and related documentation for the Circuit app.

## Why Circuit Exists

> **Powered Analysis rewires the self-concept of every leader who ever said, *"I'm not a data person."*** Circuit is the tool that makes the new self-concept hold up in daily work. Every time the user uses Circuit to review an AI-generated analysis, they are doing data work — the kind of judgment-led interrogation that *"real data people"* do. That repetition is how the identity rewire calcifies.

## What Circuit Does (One-Line)

A skeptical reviewer for AI-generated analysis. Circuit doesn't do the analysis — it critiques analysis someone else (usually an AI) did. Findings are mapped to error categories with severity, plain-English evidence, and a copy-paste prompt the user can take back to their analytics tool. The audience is the non-technical leader whose company has gone AI-first and who has started producing analysis that used to be someone else's job.

## Core Design Principles

1. **Critic, not analyst.** Circuit reviews AI output; it does not produce analysis.
2. **Poses questions, doesn't answer them.** Each finding surfaces potential errors or pitfalls so the user can go back to their analytics tool and resolve them. "Walk away" is a legitimate verdict.
3. **Users never write code.** The audience is non-technical leaders. GUI only — no CLI, no R/Python package.
4. **The output *is* the product.** A structured critique report with severity and evidence. Same artifact across all versions; only the depth of evidence changes.