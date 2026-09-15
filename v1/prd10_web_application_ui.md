# Circuit v1 — PRD 10: Web Application & User Experience

#### tl;dr

PRD 10 owns Circuit v1's full user-facing surface — the single web app handling submission, loading/streaming feedback, error states, the critique report, and the Phase 3 follow-up chat. Submission and report were merged into one PRD because they're the two most coupled surfaces in the product — the user's mental model is one continuous flow from paste to verdict to follow-up. The frontend is a single-page app deployed in the same Fly.io container as the backend (per the Technical Architecture Spec). PRD 10 renders schemas owned upstream (PRDs 2, 3, 4, 4a, 4b, 9) — it does not invent them.

------
#### Goals

##### Business Goals

* Ship a single coherent product surface that doesn't feel stitched together. Paste → verdict → follow-up should feel like one continuous flow.
* Make the product self-evident — no tutorial, no help docs. A new user should be productive after a one-minute orientation.
* Honor the Powered Analysis brand voice (see CLAUDE.md and `marketing/web_build/`) — refined, restrained, no decorative noise.
* Minimize cross-PRD coordination overhead by owning both submission and report in one place.

##### User Goals

* Submit an analysis in under 30 seconds without consulting documentation.
* See clear progress during reviewer fan-out — never wonder if Circuit has stalled.
* Read the report top-down in priority order: verdict, findings, follow-up.
* For each finding: see evidence, explanation, next-step guidance, and severity at a glance (detailed remediation prompts come from the chat agent, PRD 4b).
* Ask follow-up questions in the same view as the report, with clear scoping cues that the chat is about *this* critique only.
* Receive plain-English error messages — never raw codes, never blank screens.
* See the privacy disclosure (PRD 9) at the point of submission, not hidden.

##### Non-Goals

* No data schemas, validation logic, dispatcher behavior, reviewer prompts, or chat grounding rules — those are upstream.
* No authentication flows (PRD 1).
* No marketing landing page or external entry points (`marketing/web_build/`). PRD 10 starts at "user is authenticated and on the submission interface."
* No live moderation or in-product reporting workflows in v1. (Lightweight per-finding thumbs up/down feedback *is* in v1 — see Functional Requirements. Voting is for findings only — chat messages carry no voting control.)
* No analytics dashboards or admin views — user-facing surface only.

-----
#### User Stories

**User**

* As a user, I want to land on Circuit and immediately see where to paste my analysis — no preamble.
* As a user, I want to drag-and-drop a figure or PDF into the input area, not hunt for an upload button.
* As a user, when my paste exceeds the size limit, I want an inline message before I waste time submitting.
* As a user, while reviewers run, I want movement on the screen so I know Circuit isn't broken.
* As a user, when the report appears, I want the verdict in large type at the top, then findings sorted by severity.
* As a user, for each finding I want evidence, plain-English explanation, and clear next-step guidance — all in one card (with detailed remediation prompts available from the chat agent, PRD 4b).
* As a user, I want to return to a report I ran earlier via a saved link, even after I've closed the app.
* As a user, I want to ask follow-up questions without losing my place in the report.
* As a user, if my chat session ends (e.g., the server restarted), I want a clear message — not a silent failure when I try to type.
* As a user submitting sensitive customer data, I want to see the privacy disclosure before I paste.

**Circuit developer / designer**

* As a developer, I want PRD 10 to consume well-defined data contracts so I'm rendering data, not inventing it.
* As a designer, I want shared typography, spacing, and component patterns across submission, report, and follow-up.

-----
#### Functional Requirements

* **Submission Interface** (Priority: P0)
  * Single primary text-entry area, auto-focused on load, placeholder makes clear what to paste.
  * Drag-and-drop into the text area + clickable upload button for attachments (PRD 2 file types).
  * Live character counter with the Gate 1 character limit.
  * Live attachment list as chips (filename, type icon, size, remove ✕). Total submission size shown if the total-size cap is in play.
  * Submit button — visually primary, disabled while empty or while client-side validation is failing.
  * Privacy disclosure visible above or adjacent to submit (not behind a link). First-time users see a modal; thereafter a compact persistent notice.
  * Rate-limit indicator (PRD 8) near submit, showing the live number of submissions remaining before the daily reset (a remaining-count, not a percent); the badge appears at ≤5 remaining. Inline error on attempt when over.
* **Client-Side Validation (Gate 1 client half)** (Priority: P0)
  * Character-count warning above the limit.
  * Inline file-extension rejection — rejected file does not appear in the list.
  * Inline per-file and total-submission size rejection.
  * Submit disabled with explanation when any client-side validation is failing.
  * Server-side Gate 1 (PRD 2) is authoritative and may catch cases the client missed.
* **Loading / Streaming State** (Priority: P0)
  * Submission interface is replaced (or de-emphasized) by a progress indicator.
  * Overall progress bar — Phase 1 context reviewer = first segment; then ~12.5% per critique reviewer.
  * The loading bar stays generic and does NOT surface individual reviewer names (per PRD 4). Outcome and failure messaging *in the report* does name the affected category (e.g., "Sample Size review could not be completed"), per the per-category outcome-states decision (PRD 3) — that naming is intentional and accepted; only the live progress bar stays category-agnostic.
  * Estimated time shown if derivable from baselines; otherwise indeterminate-but-moving.
  * Context-reviewer rejection (Phase 1 reject per PRD 4a) → transition directly to error state. Progress bar does not animate to completion.
* **Error Handling** (Priority: P0) — plain English, actionable, never lose the submitted text.
  * **Gate 1 client rejection** — inline error adjacent to input/attachment; input editable.
  * **Gate 1 server rejection** — inline error in submission interface with the backend's `submissions.rejection_message`.
  * **Gate 2 context-reviewer rejection** — return to submission view with the canonical rejection copy for the returned `rejection_type` rendered inline (PRD 4a Step 2b is the source of truth; the frontend renders, does not reword). User's text retained in the editable textarea for edit-and-resubmit, paired with a visible clear/reset control.
  * **Category did not produce findings** — always a labeled placeholder in the report, never a silent omission, and the copy distinguishes the reason (per PRD 3 outcome states): "could not be evaluated — not enough information" (`inconclusive`, no resubmit prompt) vs. "could not be completed — a technical error occurred" (`timeout`/`schema_error`/`api_error`, with a resubmit affordance). Visually de-emphasized.
  * **Server errors (5xx)** — toast/modal acknowledges, preserves submission, offers retry. No error codes shown to the user.
  * **Rate-limit hit** — submit disabled with inline explanation and reset time.
  * **Session expired (Phase 3, PRD 4b)** — chat input disabled with an inline message that says both things the user needs: the chat session has expired, and the report itself is still saved and reachable (it renders above / via its permalink). Never a spinner, a raw error, or a silent failure.
  * **Auth failure** — out of scope; PRD 1 handles.
* **Report UI** (Priority: P0)
  * **Report-level summary at top** — overall verdict in dominant typography with per-verdict copy, each followed by a one-line **"why this verdict" subtext**. The subtext is templated and deterministic — assembled from the finding counts by the same branch logic as verdict derivation (PRD 3), never LLM-generated — so the same findings always produce the same explanation. Explaining the verdict happens here, not in chat (there is no verdict-explanation starter; see Follow-Up Conversation Interface):
    * Good to Go: "Proceed — review findings below." Subtext: "No Critical findings — the [N] finding(s) below are worth reviewing but don't block use." (The zero-finding report uses PRD 3's canonical zero-finding copy instead.)
    * Needs Revision: "[N] findings require attention before use." Subtext: "The reviewers identified [N] Critical finding(s), all fixable — revise your analysis before acting on it."
    * Walk Away: "Structural flaw — do not act on this analysis." Subtext: "At least one Critical finding cannot be fixed by revising the analysis."
  * Finding count by severity (e.g., "1 Critical, 2 Standard"). Highest severity visible in the verdict treatment. Submission timestamp + optional `analysis_domain`/`analysis_type` tags from `context_log`.
  * **Review notice (non-blocking)** — when the `report` payload carries one or more `review_notices` (PRD 4a; v1: `english_portion_only`, meaning the context reviewer accepted a mixed-language submission and reviewed only its English portion), render each as a single informational notice at the top of the report, above the report-level summary, using the canonical copy keyed by value (PRD 4a Step 2a is the source of truth; the frontend renders, does not reword). Styled as information, visually distinct from both the Gate 2 rejection error and the report-level disclaimer below; it never blocks the report or the chat. Absent entirely when the array is empty — the common case. Included in the pre-rendered HTML report page and in the copy/export, since it qualifies every finding beneath it.
  * **Flat report-level disclaimer** — a single notice rendered once near the top summary (content owned by PRD 3): *"Circuit does not yet analyze raw datasets. These results are limited to what can be read from your analysis text and figures — treat them as a starting point, not a full data audit."* No per-finding preliminary badge; the per-finding limitation note (PRD 6) lives inside the relevant finding cards.
  * **Finding list** — one flat list across all categories, grouped under severity-tier headers (Critical findings, then Standard findings), not-fixable findings first within each tier, canonical category order breaking ties (sort contract owned by PRD 3). The report is never grouped by reviewer category: the category appears as a badge on each card, and per-category accountability lives in the "What did Circuit check?" and outcome-state sections below.
  * **Each finding is a card** containing: error category badge, the reviewer-generated finding title as the card's heading (the finding's short plain-language handle, PRD 3), severity label (color + icon + text for accessibility), a short remediation-outlook note (plain-language read on how hard the fix is — replaces the old Friction label, PRD 3), evidence quote (block-quoted or monospace), plain-English explanation, next-step guidance (detailed remediation prompts are generated via the chat agent, PRD 4b), a **"Chat about this finding" button** (the per-finding entry point into chat — see Follow-Up Conversation Interface), and a thumbs up/down control (Q3-2) for the user to signal whether the finding is helpful/correct. Votes are logged to the `user_feedback` table and are changeable. Because findings have no stable unique ID (they live in the variable-length `reviewer_log.findings` array), finding feedback references the `request_id`, the reviewer `category`, and the `finding_index`.
  * **Walk Away treatment** — Walk Away is a report-level verdict, not a finding card. The summary gets distinct visual treatment conveying gravity without alarmism. There is no pre-generated stakeholder statement and no special Walk-Away affordance — communicating the result is handled by the always-available chat starter "How do I communicate about this result?" (PRD 4b).
  * **"What did Circuit check?"** — an expandable section present on every report that has at least one passing category, listing each category that passed by name (PRD 3's no-finding outcome state). No per-category explanation is rendered — reviewer reasoning summaries stay internal, as chat-agent context (PRD 4b).
  * **Zero-finding report** — verdict = Good to Go; body reads "We didn't find any major problems in this analysis. That's not a guarantee it's perfect, but nothing we check for stood out." (canonical copy per PRD 3), with the "What did Circuit check?" section listing all seven categories.
  * **Per-category outcome states (PRD 3)** — categories that did not produce findings are surfaced explicitly, never silently omitted, at the bottom of the report and visually de-emphasized. The copy distinguishes the three states by name and by what the user should do:
    * **Insufficient information** (`reviewer_log.status = inconclusive`) — "[Category] could not be evaluated — not enough information." Headline only, no subtext. No resubmit prompt — the absent resubmit affordance signals that resubmitting the same input won't change it.
    * **Technical failure** (`timeout` / `schema_error` / `api_error`) — "[Category] review could not be completed — a technical error occurred," with a resubmit affordance.
    * (A clean pass is shown in the "What did Circuit check?" section below, not here.)
* **Report Recovery** (Priority: P0)
  * A completed report is reachable later via a stable permalink that reuses the hashed `request_id` as the slug (XC-10) and serves a **pre-rendered HTML page** stored in Supabase Storage, keyed by `request_id` (XC-10) — this stored HTML page is the durable report artifact (there is no `critique_log.final_report` blob; XC-1). The page is assembled from the seven `reviewer_log` rows plus the report-level `critique_log` fields. This is v1's report-persistence mechanism.
  * **In-account submission history** — a light in-account view of the user's prior submissions/reports is in v1 scope (XC-10), each linking to its stored report page. (The fuller "previous reports" experience remains V2/V3.)
  * **Public sharing (opt-in)** — each history row offers a "Get public link" control that mints a public share link on demand (`POST /api/reports/{request_id}/share`, authenticated, owner-gated, idempotent): an unguessable capability URL `/s/{share_slug}` that serves the stored report HTML unauthenticated, with `X-Robots-Tag: noindex` so it is not crawled. Reports are private by default; sharing is strictly per-report opt-in, and the control carries an explicit disclosure — "anyone with this link can view this report." The private recovery permalink above is unchanged by sharing. An unknown or deleted slug renders a friendly not-found message, never a raw error.
  * A recovered report renders **read-only**: the report is fully visible, but if the live session has ended the chat is in the session-expired state (PRD 4b) — input disabled with an inline message.
* **Follow-Up Conversation Interface** (Priority: P0)
  * Input labeled "Ask about this review" (not "Ask Circuit anything"). Placeholder hints at appropriate question types.
  * **Chat starters:** Display two static starter prompts as clickable chips above the chat input:
    1. "Where should I focus first?"
    2. "How do I communicate about this result?"
  * Both starters are result-level on purpose (PRD 4b) and neither requires a "which finding?" clarifying turn: prioritization across findings and communicating the overall outcome are the judgments the agent adds over the report itself. Per-finding questions enter chat through the per-card "Chat about this finding" button (below), and the verdict is explained by the deterministic summary subtext, not by chat.
  * Clicking a starter populates and auto-submits the prompt. Starters collapse after the first user message.
  * **"Chat about this finding"** — each finding card carries a button (accessible label: "Chat about this [category] finding") that focuses the chat panel and auto-submits a templated prompt carrying that finding's content, phrased so the response includes remediation steps (canonical prompt template owned by PRD 4b). This is the per-finding entry point into chat — it replaces any starter-then-"which finding?" round-trip — and it pairs with the sticky chat column: the answer streams in without the user losing their place in the report.
  * Thread renders user and assistant turns visually distinct. Assistant messages stream token-by-token via SSE.
  * Input disabled while a response is streaming.
  * One-click copy on assistant responses.
  * **No voting on chat messages** — thumbs up/down feedback exists on finding cards only (Q3-2); assistant chat messages carry no rating control (decided on PR circuit#116, superseding the earlier Q4b-5 direction).
  * **"Start a new chat" control** — clears the current conversation and begins a fresh chat grounded in the same report; the starter chips reappear in the refreshed chat. Prior chats are not preserved for the user — once a new chat starts, earlier turns are no longer accessible in the UI (rows already written to `chat_log` remain logged per PRD 9).
  * **No idle timeout** (PRD 4/4b): the chat stays active as long as the app is open. The session-expired state appears only after a Machine restart (deploy/crash) — shown on the user's next interaction attempt, input disabled with an inline message (session expired; the report is still saved) and resubmission guidance. No advance "about to expire" warning is needed since nothing expires on a timer. A send into a dead session (the message `POST` returns 404 after a restart or dropped stream) must switch the thread to the session-expired state — never a spinner, retry loop, or raw error.
  * **New submission ends the prior chat session client-side** (PRD 4b): before starting a new submission, the frontend closes the prior session's `EventSource` — that close is the server's eviction trigger; there is no separate server-side new-submission eviction path in v1.
  * One-click copy/export of the full report so users can carry it into another tool after the session ends (PRD 3). The export **excludes the context reviewer's extracted summary** (XC-9) — that content stays internal.
  * **Two-column report/chat layout on desktop** — report and chat side by side at roughly 70/30, report on the left. The chat column stays in frame (sticky) as the user scrolls the report, because questions occur to users as they read — chat must be reachable throughout, not only at the end. On narrow screens the columns stack into a single column, report first then chat, with no horizontal scroll. (Decided on PR circuit#116, superseding the earlier chat-below-the-report framing.) Within the report column, finding cards render in a **two-abreast grid** at desktop widths, collapsing to a single column on narrow screens — the cards are notification-sized per PRD 3's per-field length budget (~80 words per card), which is what makes the two-abreast layout readable.
  * Prior turns of the **current** chat persist across page refresh while the session is alive (load `chat_log` by `request_id`); turns from before a "Start a new chat" reset are not re-shown.
* **User Settings dashboard** (Priority: P1) — accessible from a small header affordance. A fuller account-management surface in v1 (Q1-2), not a minimal panel.
  * Standard account management — e.g., change password (PRD 1).
  * "Delete my data" control (PRD 9, Q9-2) with confirmation — triggers full account/data deletion (Q9-1). This is the only data-removal option in v1; there is no per-attachment opt-out toggle (Q9-9).
  * Privacy-disclosure link to revisit the disclosure (PRD 9).
  * Sign out (PRD 1).
* **Privacy Disclosure Rendering** (Priority: P0) — content owned by PRD 9.
  * **First-session modal** — user must acknowledge to proceed. Writes `consent_granted = True` + `consent_timestamp`.
  * **Persistent compact notice** above submit thereafter. Links to fuller version on demand.
  * Disclosure mentions the full data-deletion option (Q9-1/Q9-2) and points to settings.
* **Onboarding** (Priority: P1)
  * First-session modal: disclosure + one-sentence orientation. (No `retain_attachments` toggle — the per-attachment opt-out was retired, Q9-9.)
  * No tutorial, no guided tour, no sample analysis.

-----
#### User Experience

**Entry Point & First-Time Experience**

User completes authentication (PRD 1), lands on the submission interface. First-time: disclosure modal appears with a one-sentence orientation. After ack, submission interface: text area focused, attachment affordance visible, submit disabled, compact privacy notice above submit.

**Core Experience**

* **Step 1:** Paste/type analysis. Optionally drag-drop figures or reports. Submit enables on min-length + no validation errors.
* **Step 2:** Click submit. Loading state begins. Progress bar fills.
* **Step 3:** Context reviewer rejects → return to submission with inline message; user edits and resubmits.
* **Step 4:** Context reviewer accepts → progress bar continues filling as the 7 critique reviewers complete. ~60 seconds total (PRD 4 target).
* **Step 5:** Report renders. User reads verdict, scans findings by severity, follows next-step guidance (asking the chat agent for detailed remediation prompts as needed).
* **Step 6:** User asks follow-ups in chat. ~3s response (PRD 4b target).
* **Step 7:** User leaves. No idle timeout — the session stays alive while the app is open, and the report remains visible and copyable/exportable whenever the user returns. Only a Machine restart ends the session; on return after one, chat is disabled with an explanation while the report stays.

**Edge Cases**

* **Walk Away verdict** — distinct visual treatment conveying gravity without alarmism.
* **Attachment-only submission** — allowed per the resolved PRD 4a/2 discussion; submit enables when text is empty as long as attachments are valid.
* **Category did not produce findings** — labeled placeholder at the bottom of the report; copy names the category and distinguishes insufficient-information from technical-failure (PRD 3).
* **Recovered report after session end** — opening a report via its recovery link after the live session has ended renders the report read-only with the chat in the session-expired state (PRD 4b).
* **Network error mid-streaming** — toast acknowledges, server-side submission preserved, retry without re-paste.
* **Long evidence quotes on mobile** — careful FindingCard reflow.

-----
#### Technical Considerations

* SPA served from the same Fly.io container as the backend. Stack: **Vite + React + TypeScript + Tailwind**, with headless component primitives where needed (A-6 / Q10-1). Chosen for maximum LLM familiarity — the agent team builds and maintains the frontend, and this stack has the deepest model exposure.
* Composite components to own in one place: `SubmissionInterface`, `LoadingState`, `ReviewNotice`, `ReportSummary`, `FindingCard`, `WalkAwayCard`, `UnavailableCategoryNotice`, `ChatThread`, `ChatInput`. These wrap underlying primitives.
* SSE consumer for both reviewer-completion events (PRD 4) and chat agent streaming (PRD 4b), per the **SSE Event Contract** in the Technical Architecture Spec (XC-6): Stream A (the `POST /api/submissions` response, read via `fetch()` + `ReadableStream`) drives the progress bar via `progress` events and renders the report on the terminal `report` event; Stream B (a persistent `EventSource` on `GET /api/sessions/{session_id}/stream`) drives chat via `delta` / `message_complete`. The frontend ignores unknown event names (forward-compat).
* State management: lightweight. Most state is server-side. Frontend manages draft, loading-state progress, current report (loaded via backend from `critique_log`/`reviewer_log`/`context_log`), and chat session.
* File upload: the browser sends file bytes to the backend, which uploads them server-side to Supabase Storage from the Fly container (no browser-facing signed upload URL is issued). Backend writes `submission_attachments` on upload completion per PRD 9.
* Auth: consume Supabase Auth session (PRD 1). All backend API calls carry the auth token.
* No PRD 10 persistence beyond what other PRDs own. Typed-but-not-submitted draft state lives only in the browser; refresh loses it. v1 accepts this.
* Mobile-responsive across all surfaces. WCAG 2.1 AA: color contrast, keyboard nav, screen-reader labels. Browser support: last 2 versions of Chrome/Safari/Firefox/Edge, Mobile Safari, Chrome Android.
* Page weight: modest — no large client-side libraries beyond framework + component library.
* SSE connections during loading and chat handled by single Fly.io container at v1 scale.
* **Risk areas:** disclaimer tone (the single report-level notice must calibrate without undermining credibility — needs user-test iteration); Walk Away verdict tone; chat agent expectation-setting (input labeling + placeholder); session-expired UX done poorly feels like a bug.

-----
#### Integration Points

* **PRD 1 (Auth)** — consumes the authenticated session and `user_id`.
* **PRD 2 (Input Handling)** — implements the client half of Gate 1; renders Gate 1 server rejections.
* **PRD 3 (Report Output)** — renders findings against the per-finding schema; verdict, severity, the flat report-level disclaimer, and the per-category outcome states all derive from PRD 3.
* **PRD 4 (Async Dispatch)** — consumes the SSE event stream during loading (progress) and follow-up (streaming).
* **PRD 4a (Context Reviewer)** — renders rejection messages inline in the submission interface on Gate 2 reject, and the non-blocking review notice at the top of the report when an accept carried `review_notices`.
* **PRD 4b (Chat Agent)** — implements the follow-up chat per PRD 4b's behavioral contract.
* **PRDs 5 & 6 (Reviewers)** — findings render via `FindingCard`. PRD 6 findings carry an in-card limitation note rather than a separate badge.
* **PRD 7 (Evaluation Framework)** — no direct v1 surface; the brand reliability summary may be referenced from the submission interface as a small link (cross-PRD with marketing).
* **PRD 8 (Rate Limiting)** — renders rate-limit indicator and the over-limit inline error.
* **PRD 9 (Data Logging & Privacy)** — renders the disclosure (first-session modal + compact persistent notice) and the "delete my data" settings control (Q9-2). No `retain_attachments` toggle in v1 (Q9-9). Disclosure content owned by PRD 9.
* **Supabase Storage** — the backend uploads attachment bytes server-side from the Fly container (no browser-facing signed upload URLs).
* **Supabase Auth** — session source.
* **Anthropic API** — indirect; PRD 10 doesn't call it directly, only renders streamed responses.

---
#### Outstanding Questions

* **Copy for verdict and all error states** — needs drafting per the Powered Analysis voice.
