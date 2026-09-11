# Circuit v1 — PRD 2: Input Handling & Validation

#### tl;dr

Circuit v1 accepts three input types — analysis text (pasted into a text box), analysis reports (PDF/Word/Markdown uploads), and figures (image uploads). Inputs reach Circuit through two capture surfaces that share one validated input contract: the **destination web app** (client #1) and a **Chrome browser extension** (client #2) that lets a user capture analysis without leaving the AI tool they're working in. All inputs — pasted, uploaded, or captured — pass through the same server-side validation before being routed to downstream reviewers; raw data, conversational prompts, and code execution are explicitly out of scope. This layer is foundational because every analysis Circuit critiques must conform to this contract.

------
#### Goals

##### Business Goals

* Establish a typed input contract that downstream orchestration (PRD 4) and reviewers (PRDs 4a, 5, 6) can rely on without re-validating.
* Keep the input contract surface-agnostic: the validated input object is consumed by multiple clients — the web form (client #1) and the Chrome extension (client #2) — and no client re-implements validation. Asserting this now prevents a re-architecture as more capture surfaces are added.
* Reject malformed, oversized, or off-topic submissions before they consume reviewer tokens, protecting against API cost spikes.
* Future-proof the input model so v2 dataset upload can be added without re-architecting the submission UI or backend contract.

##### User Goals

* Submit AI-generated analysis with zero reformatting — paste-in, drag-upload, or capture in place.
* Submit analysis without leaving the tool where it was produced — highlight the text or screenshot the chart in ChatGPT/Claude/etc. and send it to Circuit, instead of switching tabs to copy-paste.
* Receive plain-English, actionable feedback when an input is rejected.
* Understand what Circuit does and doesn't review *before* submitting, so expectations are calibrated up front.

##### Non-Goals

* No raw dataset uploads (CSV, Excel, JSON) — dataset review is a v2 feature.
* No conversational prompts or free-form questions — Circuit reviews analyses, not chat queries.
* No preprocessing, transformation, or cleaning of submissions — inputs are reviewed exactly as submitted.
* No automatic page-scraping or background reading by the extension — capture is always user-initiated (the user highlights text or selects a screenshot region, then clicks to send). Highlighted text is captured as real characters, not OCR'd.
* No new input type for captured content — a highlighted-text capture is "analysis text" and a screenshot capture is a "figure," validated identically to pasted/uploaded content.

-----
#### User Stories

**User**

* As a user, I want to paste my AI-generated analysis into a single input box, so I can submit without reformatting.
* As a user, I want to attach a report or figure alongside my pasted text, so I can include the underlying artifacts the AI produced.
* As a user working in ChatGPT/Claude/Julius, I want to highlight the analysis (or screenshot the chart) and send it to Circuit without switching tabs or copy-pasting, so checking my analysis doesn't break my workflow.
* As a user, I want to see the input limits (character count, file size, accepted formats) before I submit, so I'm not surprised by a rejection.
* As a user, I want a plain-English explanation when my submission is rejected, with the original content preserved so I can edit and resubmit.

-----
#### Functional Requirements

* **Input Types** (Priority: P0)
  * **Analysis text** — narrative explanation of results, pasted into a text entry box. Canonical use case: pasting the output of an LLM web chat query. Primary input; supported by all prose reviewers.
  * **Analysis report** — same content as analysis text, but delivered as a document. May include embedded figures and tables. Accepted formats are exactly those the pipeline can process end-to-end: PDF (.pdf, sent to the reviewer API natively), Word .docx (text extracted server-side), rich text (.rtf, decoded server-side), plain text (.txt, .text), and markdown/lightweight markup that arrives as plain text (.md, .mdx, .markdown, .rst, .adoc, .asciidoc, .textile, .wiki). Legacy binary Word .doc is **not** accepted — it has no lightweight extraction path — and is rejected at Gate 1 with "Save as .docx or PDF and re-upload." All other document formats (.odt, .pages, .wpd, .xps, .djvu, .tex, and the long tail) are rejected at Gate 1 with an honest "convert to PDF or .docx" message rather than being accepted and failing downstream; .odt is first in line for a post-beta ingestion increment.
  * **Figure** — data visualization uploaded as an image. Accepted extensions are exactly the reviewer API's native vision formats: .png, .jpg/.jpeg, .gif, .webp. All other image formats (.heic/.heif, .svg, .tiff/.tif, .bmp, .avif, .ico, .cur, .dib) are rejected at Gate 1 with a "convert to PNG or JPEG" message. Server-side transcoding of non-native formats is deliberately out: a transcoded image's byte size bears no relation to the uploaded file's size (a small SVG can rasterize far larger; HEIC decodes larger than its compressed form), so Gate 1 could not guarantee at upload time that the accepted file would fit the reviewer API's image limit — and Gate 1 only accepts formats whose API-bound size is knowable at upload.
  * **Honest gating** — the accepted lists above are a contract: a file Gate 1 accepts must never later fail (or silently vanish) because of its format. Any format outside the lists is rejected at Gate 1 with a plain-English conversion suggestion, never passed through to die downstream as a spurious content rejection.
  * **Capture parity** — content captured via the Chrome extension maps onto these same types: highlighted text → *analysis text* (real characters, no OCR); a region screenshot → *figure*. No new input type is introduced; captured payloads are validated identically to pasted/uploaded ones.
* **Capture Surfaces** (Priority: P0)
  * Inputs reach the validated input contract through two clients; neither re-implements validation.
  * **Web app (client #1)** — the destination submission interface (owned by PRD 10): paste text, drag/drop or upload report and figure files.
  * **Chrome extension (client #2)** — **Chrome only for v1.** Lets the user capture analysis in place, in the tab where the AI produced it (first supported: ChatGPT, Claude, Gemini, Perplexity), avoiding the switch-tab / copy / switch-back loop. Two user-initiated capture modes:
    * **Highlight text** → submitted as *analysis text* (captured as real characters; no OCR).
    * **Screenshot a region** → submitted as a *figure*.
  * **Handoff to the app** — after capture, the extension pre-fills the Circuit web app's editable submission form so the user lands in the application and can fix formatting before submitting (not a click-through handoff link). An in-tab side-panel render (critique without leaving the page) is the v2/v3 aspiration, not a v1 requirement; for v1 the goal is removing the copy-paste / tab-switch loop, and ending up in the web app is acceptable.
  * **Auth** — the extension rides the user's existing Supabase Auth session (PRD 1); it is a second client of the same auth, not a separate login. A captured submission is attributable to the same `user_id` and counts against the same per-user rate limits.
  * **Validation parity** — captured payloads pass the same Gate 1 (structural) and Gate 2 (context reviewer) checks as pasted/uploaded content. The capture path introduces no new or relaxed validation.
  * **Scope** — the Chrome extension is in v1 scope (built in v1, not deferred to v2). It is pivotal to Circuit's in-flow thesis (and to the acquisition-exit story: an engine that already behaves as an overlay rather than a destination is more legible to an acquirer). The friction it removes is the *submission* round-trip: remediation prompts are pulled on demand from the chat agent (PRD 4b), not auto-appended to every finding, so the case for the extension rests on avoiding the tab-switch to submit, not a per-finding prompt loop. The surface-agnostic contract keeps the extension a client of the same validated input object, not a separate validation path.
* **Input Constraints** (Priority: P0)
  * Minimum: 1 character in the text entry box or an attachment.
  * Maximum: analysis text limited to 50,000 characters; a per-file size cap of 10 MB; and a count cap of 5 attachments per submission. These apply to both reports and figures. Figures carry an additional 4 MB raw-byte ceiling so the base64-encoded payload (~5.34 MB after the 4/3 encoding overhead) stays comfortably within the direct Anthropic API's 10 MB per-image limit — an accepted figure must never deterministically fail the multimodal call downstream. (The 10 MB limit applies to the base64-encoded size on the direct API; the ~5 MB figure sometimes cited is the Amazon Bedrock / Google Vertex limit, which Circuit does not use.)
  * Hard reject: raw data files (CSV, Excel, JSON), unsupported file extensions, blank submissions.
* **Validation Feedback** (Priority: P0)
  * All errors are plain English — no HTTP codes, no jargon.
  * Errors are specific and actionable (e.g., "Your input does not contain results of an analysis. Please paste or upload the full analysis output for evaluation.").
  * Errors render inline; submission content remains available to edit and resubmit.
* **Two-Stage Gatekeeping** (Priority: P0)
  * Stage 1 (this PRD): server-side validation of size, type, and structure. Pass → forward to context reviewer.
  * Stage 2 (PRD 4a): context reviewer confirms the submission is an analysis Circuit can critique. Pass → reviewers; fail → inline rejection. Submissions with essentially no English content are rejected here via the context reviewer's `not_english` path; a mixed-language submission that still contains a usable English analysis passes, with only the English portion reviewed and a non-blocking notice on the report saying so (PRD 4a `review_notices`). This ordering prevents wasted reviewer tokens on out-of-scope content.

-----
#### User Experience

**Entry Point & First-Time Experience**

After authentication, users land on the submission interface. A succinct on-screen description explains what to paste/upload, what Circuit produces, and which input types are supported — no separate help doc required. First-time users also see an interactive demo (owned by PRD 10) walking through a sample critique.

**Core Experience**

* **Step 1: Submission screen.** Large, clearly labeled text entry area ("Paste your AI-generated analysis here"). Attachment button adjacent for figure/report upload. "Review this analysis" button is inactive until input is present.
* **Step 2: Input.** User pastes text and/or attaches files. An unobtrusive character counter updates live.
* **Step 3: Submit.** Server-side validation runs (length, file size, extension). On pass, submission is forwarded to the context reviewer. On fail, an inline plain-English error explains the issue with original content preserved.
* **Step 4: Context reviewer check.** If the submission is in-scope, user enters the loading/streaming state for the reviewer pipeline. If out-of-scope, inline rejection with explanation and edit-and-resubmit affordance.

**Edge Cases**

* **Duplicate submissions** are allowed; each is unique and counts toward the rate limit.
* **Oversize or invalid attachments** are flagged before submission where possible (client-side hint), and authoritatively rejected server-side.
* **Mixed pass/fail attachments** (e.g., valid text + oversized figure) — entire submission is rejected with per-attachment feedback.
* **Iterative review** — v1 supports a post-review chat for clarification of results only. Follow-up questions that would require a fresh critique are redirected via the chat agent (PRD 4b) with a suggested resubmission prompt rather than answered directly.
* **Extension capture** — when a submission originates from the Chrome extension, the captured text/screenshot pre-fills the same editable submission form, so the user can fix formatting before submitting. From the validation step onward the experience is identical to a web-app submission.

-----
#### Technical Considerations

* Server-side validation on the Fly.io backend is authoritative. Client-side checks (length, empty fields, extension preview) provide fast feedback but never substitute for the server check.
* Size enforcement is by character count (50,000-char text limit) and file bytes — no on-receipt tokenization step. It runs before any reviewer is dispatched.
* The validated input object is the contract every downstream consumer relies on — schema changes here ripple through PRDs 4, 4a, 4b, 5, 6. It is also the contract across capture surfaces: the web form and the Chrome extension are clients, not separate validation paths, so adding a future surface is a new client, not a contract change.
* The Chrome extension is a living client with ongoing maintenance (Chrome Web Store review cycles; per-site capture rules that can break as target sites change) — budget for it as an ongoing surface, not a one-time build. The extension first supports ChatGPT, Claude, Gemini, and Perplexity.
* Before committing extension UI work, spike the riskiest assumption: confirm both capture modes — highlight (text) and screenshot (figure) — work consistently across ChatGPT, Claude, Gemini, and Perplexity.
* Per-site capture rules are validated by a scheduled (e.g., weekly cron) Playwright/Puppeteer canary that logs into each real site with a test account, runs the capture rule, asserts a sane extraction, and alerts on empty/garbage output. The canary is decoupled from PRs: a failure signals a rule update is needed, not a release block.
* Submission logging schema is owned by PRD 9; this PRD writes inputs through that schema regardless of pass/fail outcome.

-----
#### Integration Points

* **PRD 4 (Async Agent Dispatch)** — consumes the validated input object; depends on a stable contract from this PRD.
* **PRD 4a (Context Reviewer)** — second-stage gatekeeper invoked after Stage 1 validation passes.
* **PRD 9 (Data Logging & Privacy)** — defines the submission log schema; every submission (accepted or rejected) is logged through it. A `capture_source` field (`web_form | extension`) distinguishes the entry path.
* **PRD 10 (Web Application UI)** — owns the submission UI components, first-time user demo, and inline error rendering, including the extension→app handoff (which pre-fills the editable submission form). This PRD defines the contract those components must enforce.
* **PRD 1 (Authentication & Access Control)** — the Chrome extension rides the same Supabase Auth session; captured submissions carry the user's `user_id`. The token-handoff mechanism is resolved (PRD 1, Q1-1): a one-time **token grant** — after the user authenticates in the web app, the web app hands the Supabase session to the extension, which stores it in `chrome.storage.local` and owns its own token refresh (works identically for email+password and Google OAuth; deactivation is still enforced server-side on every request).
* **Supabase Postgres** — stores submission records.
* **Supabase Storage** — stores uploaded figures and reports for the lifetime defined in PRD 9.

---
#### Outstanding Questions

* The chat agent's rule for rejecting "out-of-scope follow-ups" and redirecting to a suggested resubmission is rule-based on substantive content — how do we keep this implementable without runaway edge cases? (Owned by PRD 4b but affects this PRD's UX promise.)
* **In-tab side-panel render** — confirmed v2/v3 aspiration (critique without leaving the page); out of scope for v1.
* **Extension maintenance budget** — Chrome Web Store review cycles plus per-site rule upkeep as an ongoing cost, not a one-time build.