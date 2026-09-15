# Circuit v1 — PRD 8: Rate Limiting & Request Lifecycle

#### tl;dr

This PRD defines Circuit's rate limiting system and request lifecycle for critique submissions. Because access is open self-service signup (PRD 1), per-user rate limiting is the **primary** guardrail on Anthropic API cost in v1, not a secondary one. The backend enforces a daily cap (default 10 submissions/user, reset at 00:00 UTC) via a dedicated `rate_limits` table keyed by `user_id`, logs every attempt's rate-check outcome (accepted or rate-limited) to `critique_log`, and supports per-user operator overrides applied immediately via SQL. No group-level limits, rolling windows, or operator alerting in v1.

------
#### Goals

##### Business Goals

* Control Anthropic API cost by constraining daily usage per user — the primary cost guardrail now that signup is open (PRD 1).
* Prevent a single user (or automation) from over-consuming the critique service. Note: per-user caps do not bound a single actor who registers many emails; that multi-account vector is an accepted v1 risk (see PRD 1). Per-user caps are the sole cost guardrail in v1 — no system-wide spend ceiling, CAPTCHA, or email-domain restriction (XC-5).
* Provide auditable stats on rejected requests and usage patterns via `critique_log`.
* Leave room for v2 to add rolling windows, per-feature limits, and operator UI without rework.

##### User Goals

* Know the daily cap up front (10 critiques/user, resets midnight UTC).
* See a clear inline error when the cap is hit, with exact reset time in UTC and a countdown. The error does not direct the user anywhere — the operator-override path exists (see Operator Controls) but is deliberately not advertised in-product (no in-app request button, no "contact the operator" copy; §Core Experience is authoritative on the at-limit message).

##### Non-Goals

* No progressive warnings or soft caps in v1 (no usage-based nudge UX beyond the live remaining-count display).
* No rolling 24-hour windows — v1 is fixed UTC.
* No per-feature or group cap logic — every user gets the same personal cap unless explicitly overridden.
* No in-app operator UI for managing limits in v1 — SQL only.
* No operator alerting system in v1.

-----
#### User Stories

**User**

* As a user, I want to see a clear inline error when I try to submit after hitting the daily cap, with the reset time in UTC and a countdown.
* As a user, I want to see the live number of submissions I have remaining before reset ("X of 10 left; resets at midnight UTC in 4h 12m") so I can plan my remaining submissions.

**Operator**

* As an operator, I want to manually increase a user's cap for a day via SQL, so I can handle support tickets without code changes.
* As an operator, I want overrides to take effect immediately (not on next UTC reset).
* As an operator, I want to query rate-limited users (via `critique_log` status = rate_limited) so I can intervene.

-----
#### Functional Requirements

* **rate_limits Table** (Priority: P0)
  * Dedicated table in Supabase Postgres keyed by `user_id` (PK, FK). Columns: `daily_limit` (int, default 10), `daily_used` (int, default 0), `last_reset` (date, UTC midnight).
  * Backend increments `daily_used` when a submission passes the rate check. The increment is a **reservation**, not a final charge — see Submission Handling for when it is refunded.
  * Operators can update `daily_limit` for any user via SQL; new value applies immediately (UI reflects on reload/submit).
* **Submission Handling** (Priority: P0)
  * On each critique attempt the backend queries `rate_limits`. If `daily_used >= daily_limit`: reject, write a `critique_log` row with `status = rate_limited`, return the inline rate-limit error (reset time + countdown; no operator/support directions — §Core Experience owns the copy). Otherwise reserve a slot (increment) and proceed.
  * The reserved slot is **refunded when the submission fails server-side before a report is delivered** — a context-reviewer execution failure (timeout, API error, schema error), an attachment `extraction_error`, all seven critique reviewers failing, or an unexpected server error. A failure window on Circuit's side must not consume the user's daily critiques. The refund is an atomic release matched to the reservation's captured UTC day-epoch (the `last_reset` value at reservation time), so a late-arriving refund never crosses a midnight boundary and decrements a newer day's live counter — if the row has moved past the reserved day, the refund no-ops.
  * The reservation is **not** refunded for content rejections — a Gate 1 rejection happens before the rate check (no slot is ever reserved), and a context-reviewer rejection keeps the charge because the review ran and delivered its answer — nor for client disconnects.
  * Every attempt's rate-check outcome is logged to `critique_log`: `rate_limited` on a block, `in_progress` at critique fan-out (later `complete | partial_failure | failed`) on an accept. Attempts rejected before fan-out record their outcome on their own tables instead — Gate 1 rejections on `submissions` (`rejection_type`/`rejection_message`), context-reviewer rejections on `context_log` — matching the tech spec's request lifecycle and PRD 9's write-path ordering.
  * Concurrent submissions (browser race, multiple tabs): only the first is accepted. Backend enforces the cap atomically across tabs/processes; each losing attempt is captured as a `rate_limited` row in `critique_log`.
  * Submission rate limits apply per user per critique request. No separate limits for attachment uploads or chat agent turns.
* **Request Lifecycle** (Priority: P0)
  * Each critique attempt is an atomic transaction: check → reserve or block → write to `critique_log`. Transaction failure midway must leave counter and log row consistent. The refund of a reserved slot is likewise a single atomic statement, race-safe against concurrent increments and releases on the same row.
* **Reset Logic** (Priority: P0)
  * The daily reset is **lazy and per-user**, folded into the same atomic check-and-increment statement: when a user's `last_reset` predates the current UTC date, their effective `daily_used` is treated as 0 and the row is reset atomically with that request's own increment (or with a read-only status check). No scheduled job is required for correctness — no user is ever over-blocked past midnight UTC, and the remaining-count display reflects the reset immediately.
  * Stale `daily_used` values sitting in rows for users who haven't returned since a UTC boundary are a tidiness artifact, not an error. The operator runbook documents a manual bulk-reset SQL statement for clearing them; a scheduled tidiness job may be added later but is not v1 scope.
* **Operator Controls** (Priority: P0 backend)
  * SQL update is the only mechanism for changing `daily_limit` in v1 — no bulk-override UI. Future UI may provide bulk cap adjustments.
* **Documentation** (Priority: P1)
  * Operator runbook on monitoring, editing, and resetting `rate_limits` (usage queries, cap overrides, mid-day resets, and the manual bulk tidiness reset for stale counters).

-----
#### User Experience

**Entry Point & First-Time Experience**

First-time copy in the onboarding or submission interface (PRD 10) mentions the 10/day cap and UTC reset.

**Core Experience**

* **Submission under limit** — submission proceeds normally; the live remaining-count is always visible: "X of 10 left; resets at midnight UTC (in 4h 12m)." This is a number of submissions remaining, not a percent.
* **At limit** — inline error on submit: "You've reached your daily limit of 10 critiques. Your limit resets at midnight UTC (in X hours Y minutes)." The copy does not direct users to contact the operator; the operator-override path exists (see Operator Controls) but is not advertised in the error message.

**Edge Cases**

* **Submission at the boundary of UTC midnight** — clock skew between request arrival and reset job firing must not produce off-by-one errors. Atomic check-and-increment guards against this.
* **Operator override mid-day** — new `daily_limit` applies immediately; user reload or next submit reflects the new cap.
* **Multi-tab concurrent submit at the limit** — only the first transaction wins; subsequent tabs see the rate-limit error.
* **Stale counters** — a user who hasn't submitted since a UTC boundary keeps a stale `daily_used` value until their next request lazily resets it; the runbook's manual bulk-reset SQL clears these for tidiness. Never a correctness issue.

-----
#### Technical Considerations

* `rate_limits` is a small table — single write per critique attempt. Well within Supabase free tier even at hundreds of users.
* Atomic check-and-increment is essential — implement via a single transactional SQL statement (e.g., `UPDATE ... WHERE daily_used < daily_limit RETURNING ...`) so concurrent submissions can't both pass the check. The lazy per-user reset lives inside this same statement, so the midnight-boundary race is resolved by the same atomicity.
* Clock skew at UTC midnight is the main correctness risk; rely on transaction atomicity rather than wall-clock checks. Date anchoring is done in SQL, in the rate-limit statements themselves, via `(now() at time zone 'utc')::date` — the check, the lazy reset, and the refund all resolve on the UTC calendar regardless of session timezone or pooler mode. The session-level UTC pin on database connections is retained only as defense-in-depth, because session GUCs are not guaranteed under Supabase's transaction pooler; it is never the mechanism the statements depend on.
* No historical rate-limit-event table needed in v1 — `critique_log` with `status = rate_limited` is sufficient for auditing.

-----
#### Integration Points

* **Supabase Postgres** — `rate_limits` table and `critique_log` writes.
* **Backend dispatcher (PRD 4)** — runs the check/increment logic as part of submission handling, before the validated input is dispatched to Phase 1.
* **PRD 1 (Auth & Access Control)** — supplies `user_id` for the rate check and operator identity for override actions. Under open signup, this PRD is the primary mechanism bounding total API spend.
* **PRD 7 (Evaluation Framework)** — rate limiting is skipped during the in-process eval-harness phase, so harness runs aren't blocked; no dev-env bypass is needed until the HTTP cutover.
* **PRD 9 (Data Logging & Privacy)** — owns the `critique_log` schema (including `status = rate_limited`) and retention policy.
* **PRD 10 (Web UI)** — renders the live remaining-count display, the rate-limit inline error, and the reset countdown.

-----
#### Outstanding Questions

*None — all v1 rate-limiting questions have been resolved (see git history / `open_questions_resolution_table.md`).*
