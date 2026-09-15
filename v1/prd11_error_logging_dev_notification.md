# Circuit v1 — PRD 11: Error Logging & Dev Notification

#### tl;dr

PRD 11 defines how Circuit surfaces system-level failures to a developer in near-real-time during v1 operation. The dispatcher (PRD 4) already *emits* failure signals — it writes a terminal `status` (`timeout`, `schema_error`, `api_error`, `partial_failure`, or the all-reviewers-failed `failed`) to `context_log` / `reviewer_log` / `critique_log` after a reviewer exhausts its retry budget. Today those rows just sit in Postgres until someone runs a query. At v1 scale (one operator, 50–200 users), that is too quiet: a misconfigured prompt, an expired API key, or a model-version regression could degrade every review for hours before anyone notices. PRD 11 adds a thin notification layer on top of the existing logging schema — an in-process notifier the dispatcher calls at the moment it logs a terminal failure — that pushes an alert to the developer with enough context to triage, while throttling to avoid alert fatigue. This is an *operational observability* PRD, not a schema or product-UX PRD.

------
#### Goals

##### Business Goals

* Reduce mean-time-to-detect for systemic reviewer failures from "next time someone queries the logs" to **under a few minutes** during live operation.
* Protect the user experience: catch a broken reviewer, bad deploy, or API-credential failure before it silently degrades many users' reviews.
* Keep operator burden low — a single developer should get *actionable* alerts, not a firehose. Throttling and a clear "not an error" exclusion list are first-class requirements.
* Add zero new dependencies on the critical review path — notification is best-effort and must never block, slow, or fail a user's review.

##### User Goals

* *(Developer/operator persona — the only "user" of this PRD.)* Get notified promptly when reviewers start failing, so I can fix the cause before it ruins users' experience.
* Receive enough context in the alert (which reviewer, which submission, why, how many attempts) to start triaging without first opening the database.
* Not get paged for normal, healthy outcomes — a reviewer finding nothing, or the context reviewer correctly rejecting a non-analysis, is success, not failure.
* Be able to silence or tune alert volume during known-noisy periods (e.g., a load test) without code changes.

##### Non-Goals

* **No new logging schema.** PRD 9 owns the tables and `status` enums. PRD 11 reads the failure signal PRD 4 emits; it does not define columns. (One small optional `alert_log` table is deferred past v1, not a v1 requirement.)
* **No retry, timeout, or failure-isolation logic.** That is PRD 4's Retry & Timeout Policy. PRD 11 fires *after* the dispatcher has already decided a category is unavailable.
* **No user-facing error UX.** The end-user "category unavailable" rendering is PRD 10. PRD 11 alerts the developer, never the user.
* **No analytics dashboards or long-term trend reporting.** Near-real-time alerting only; historical error analysis stays a PRD 7 / SQL concern.

-----
#### User Stories

**Circuit developer / operator**

* As the operator, I want an alert the moment a reviewer fails after its retries, so I can investigate before more submissions hit the same failure.
* As the operator, I want a louder, distinct alert when failures are *systemic* (e.g., every reviewer on a submission failed, or one reviewer is failing repeatedly across submissions), so I can tell a one-off API blip from a real outage.
* As the operator, I want repeated identical failures coalesced into a single throttled alert, so a sustained outage doesn't bury my phone in hundreds of messages.
* As the operator, I want the alert to tell me *which* reviewer, *which* submission, the failure `status`, the error detail, and how many attempts were made — so I can triage from the alert alone.
* As the operator, I want healthy outcomes (`no_findings`, context-reviewer rejection) to never alert me, so I trust that an alert always means something is actually wrong.

-----
#### Functional Requirements

* **Failure Detection & Classification** (Priority: P0)
  * PRD 11 acts on the terminal failure statuses the dispatcher writes after retries are exhausted (PRD 4 Retry & Timeout Policy):
    * `reviewer_log.status` ∈ { `timeout`, `schema_error`, `api_error` } — a critique reviewer failed to produce a valid result.
    * `context_log.status` ∈ { `timeout`, `schema_error`, `api_error` } — the context reviewer itself failed to *run* (distinct from a successful rejection).
    * `critique_log.status` = `partial_failure` — the assembled report shipped with ≥1 category unavailable.
    * `critique_log.status` = `failed` — every critique reviewer failed on one submission; no report was delivered. This is the durable marker of the submission-fatal all-reviewers-failed case (the dispatcher writes it at the moment it emits the review-failed event).
  * **Explicit non-errors (never alert):**
    * `reviewer_log.status = no_findings` — a healthy result; the reviewer ran and found nothing.
    * `reviewer_log.status = inconclusive` — a healthy non-error (PRD 3 / PRD 9): the reviewer ran but could not assess the category for lack of information. Like `no_findings`, it is a normal outcome and must never page the operator.
    * `context_log.context_approved = False` with `status = success` — a *correct gate rejection*, not a failure (PRD 9 calls this out explicitly).
    * `context_log.status = extraction_error` — a Gate-1-accepted attachment's bytes could not be parsed server-side (corrupt/unreadable .docx or .rtf). User-supplied bad input, not a system failure: the user receives the honest review-failed error and can resubmit, and the operator is never paged.
    * Gate 1 structural rejections (PRD 2) and per-user rate-limit responses (PRD 8) — expected, user-driven outcomes.
* **Severity Tiers** (Priority: P0)
  * **Single-reviewer failure** — one critique category failed on one submission (report still delivered, `partial_failure`). Normal-priority alert, subject to throttling.
  * **Submission-fatal failure** — the context reviewer failed to run (no review possible), or *all* critique reviewers failed on one submission (`critique_log.status = failed`). High-priority alert, exempt from throttling (always delivered).
  * **Systemic failure** — the same reviewer category fails across multiple submissions within a short window, or the cross-reviewer error rate crosses a threshold (PRD 4 notes ~5% per-reviewer validation-failure as the "something is wrong" line). v1 starts with these recommended thresholds and calibrates them against real failure rates once live. High-priority alert; indicates a prompt, schema, key, or model-version problem rather than a transient blip. The classifier additionally treats `api_error` firing across all reviewers simultaneously as a distinct systemic signature — the Anthropic credential / model-version failure case (an expired key or a bad model version takes down every reviewer at once), which is the highest-value alert.
* **Notification Emission** (Priority: P0)
  * The dispatcher invokes an in-process notifier hook at the point it writes a terminal failure `status`. This is a direct function call within the Fly.io backend process — not a separate poller or queue — so there is no added infrastructure and no detection lag.
  * Emission is **best-effort and non-blocking**: the notifier runs out of the request's critical path (fire-and-forget task). A notifier failure (e.g., the Slack webhook is down) is itself logged but must never propagate into the review flow or affect the user's report.
* **Alert Payload** (Priority: P0)
  * Each alert includes, at minimum: `request_id`, the failing surface (`category` for critique reviewers, or "context reviewer"), `status`, `error_detail` (from the log row), attempt count, `model_version` / `reviewer_backend`, and a timestamp. Severity tier is stated in the alert.
  * Payload is plain-text/Markdown suitable for the chosen channel, and concise enough to triage from a phone.
* **Throttling & Deduplication** (Priority: P0)
  * Normal-priority alerts are deduplicated by `(surface, status)` within a rolling window (default 5 min, tunable): the first failure alerts immediately; subsequent identical failures in the window are coalesced into a running count delivered as a single follow-up, not N separate messages.
  * High-priority alerts (submission-fatal, systemic) bypass dedup and are always delivered.
  * Throttle state is held **in-memory** for v1, consistent with the single always-on Machine's disposable in-memory state (no HA; the Machine runs perpetually but a deploy/crash/maintenance restart wipes memory — PRD 4). Tradeoff accepted: a Machine restart resets the window and may re-alert an ongoing failure once — acceptable at v1 scale, and arguably desirable (a restart is itself signal).
* **Mute / Tuning Control** (Priority: P1)
  * An environment variable to globally mute alerts or raise the throttle window during known-noisy periods (load tests, intentional fault injection). v1 uses an env var (a change applies on redeploy); a no-redeploy runtime toggle is a later revisit if alerts are being muted/unmuted frequently.
* **Self-Failure Logging** (Priority: P1)
  * When the notifier itself fails to deliver (channel down, webhook 4xx/5xx), it logs the delivery failure locally so a missed-alert window is at least reconstructable after the fact. It does not retry aggressively — best-effort, one retry at most.

-----
#### User Experience

PRD 11 has no end-user UI. Its "UX" is the developer's alerting experience.

**Entry Point & First-Time Experience**

The operator configures the notification channel at setup — a Slack incoming webhook for v1 — by providing the webhook URL via environment configuration. No per-deployment setup; once configured, alerting is on by default.

**Core Experience**

* **Step 1: Failure occurs.** A reviewer exhausts its retry budget; the dispatcher writes the terminal `status` to the log table (PRD 4 / PRD 9).
* **Step 2: Emission.** At that write, the dispatcher calls the notifier hook with the failure context. The user's review continues unaffected (report ships with the category marked unavailable).
* **Step 3: Classification & throttle.** The notifier classifies severity, checks the in-memory throttle window, and either sends, coalesces, or (for a muted/duplicate normal-priority event) suppresses with a counter.
* **Step 4: Delivery.** The operator receives a concise, triage-ready alert on the configured channel.

**Edge Cases**

* **Notification channel down** — alert delivery fails; logged locally (Self-Failure Logging); review flow unaffected.
* **Alert storm (sustained outage)** — dedup coalesces normal-priority alerts; systemic-tier alert fires once to flag the pattern; operator is informed without being buried.
* **Container restart mid-outage** — in-memory throttle state is lost; at most one re-alert of an ongoing failure. Accepted.
* **False "error" risk** — `no_findings` and correct context rejections must be filtered *before* classification; a regression that alerts on these would erode trust in every alert and is a release blocker.
* **High-volume load test** — operator mutes or widens the throttle via the tuning control beforehand.

-----
#### Technical Considerations

* **App-log level at startup:** the backend raises the `app.*` logger tree to INFO during startup while the root logger stays at WARNING — so Circuit's own operational status lines (WIF/OIDC auth mode, retention-scrub runs, reviewer-failure warnings) reach the log stream without turning on process-wide INFO noise from third-party libraries (httpx, asyncpg) or double-logging uvicorn's own loggers.
* The notifier is a small async module inside the same Fly.io backend process as the dispatcher (PRD 4) — no new service, no queue, no cron in v1. This keeps it dependency-light and lag-free, at the cost of sharing the dispatcher's lifecycle (a hard crash that kills the process also kills any un-sent in-memory alerts; high-priority alerts emit synchronously-ish to narrow that window).
* Emission must be strictly off the critical path: implemented as a fire-and-forget task so a slow or failing channel never adds latency to a user's review.
* The distinction between *failure* and *correct-but-negative outcome* lives in the status semantics PRD 9 already defines (`no_findings` and `context_approved = False` are successes). PRD 11 depends on those semantics being honored; if PRD 9's enums change, PRD 11's filter list must change with them.
* v1 holds throttle state in memory to match the disposable-in-memory-state reality (single Machine, no HA; restart wipes memory). If durable alert history or cross-restart dedup is later needed, introduce an `alert_log` table — but that is a PRD 9-owned schema addition, deferred past v1.
* v1 uses a Slack incoming webhook — the lowest-friction option for a solo operator (no inbox latency, mobile push). The mechanism is abstracted behind the notifier so the channel can change without touching the dispatcher.
* No new PII is created. Alert payloads may include `error_detail`, which can echo fragments of submission content; alerts therefore go only to the operator's private channel and are not retained beyond the channel's own history. (Flagged for the disclosure copy in PRD 9 if `error_detail` is found to carry user content.)

-----
#### Integration Points

* **PRD 4 (Async Agent Dispatch Layer)** — the source of the failure signal. The dispatcher calls the PRD 11 notifier hook at the moment it writes a terminal failure `status` after exhausting retries. PRD 4 emits; PRD 11 notifies.
* **PRD 9 (Data Logging & Privacy)** — owns the `status` enums and log tables PRD 11 keys off (`reviewer_log`, `context_log`, `critique_log`). PRD 11 adds no columns in v1; any future `alert_log` table would be registered here.
* **PRD 7 (Evaluation Framework)** — complementary, not overlapping: PRD 7 does offline SQL-based error-rate analysis on the same log rows; PRD 11 does online alerting. Shared source, different latency.
* **PRD 4b (Chat Agent)** — chat-agent API failures are in v1 scope for PRD 11: the notifier covers them alongside the reviewer-level (context + 7 critique) and dispatcher/aggregator failures.
* **Notification channel (Slack incoming webhook)** — the external delivery target for v1. Configured via environment; abstracted behind the notifier so the channel is swappable.

-----
#### Outstanding Questions

*None — all v1 error-logging / notification questions have been resolved (see git history / `open_questions_resolution_table.md`).*
