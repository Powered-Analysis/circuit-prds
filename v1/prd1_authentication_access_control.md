# Circuit v1 — PRD 1: Authentication & Access Control

#### tl;dr

Circuit v1 uses account-based authentication via Supabase Auth — **email + password and Google OAuth** — with **open, self-service signup**. Anyone can create an account or sign in with Google and land in the app; the act of authenticating creates their row in the `authorized_users` table on first sign-in — no operator pre-provisioning, no roster. Every submission carries a stable `user_id` for per-user rate limiting and logging. Access is open by default; the operator can soft-deactivate any account to revoke it. Total API cost is governed by per-user rate limits (PRD 8), not by restricting who can sign up. A generous free tier is open to all; the secured-account model supports paid usage now that Circuit is a standalone product (not just course users).

**Sequencing:** Auth is not on the critical path. Per the 2026-06-11 decision, the engine (Tiers 2–3) is built locally first; authentication is integrated before production launch.

------
#### Goals

##### Business Goals

* Anyone can self-serve access — create an account or sign in with Google — with no operator provisioning, no roster maintenance, no engineering involvement to onboard a user.
* Secured accounts (email+password or OAuth) protect a user's access and history and support paid usage as Circuit goes to market as a standalone product.
* Every request is tied to a `user_id` so per-user rate limiting and logging work from day one.
* API cost is bounded by per-user rate limits (PRD 8) rather than by gating who can sign up; the operator can soft-deactivate an abusive account immediately.
* Auth stack is fully managed services — no DevOps burden on a solo operator.

##### User Goals

* Sign up and sign in quickly with email + password or Google — familiar, secure credentials, with no waiting to be added to a list.
* Choose the sign-in method they prefer (email+password or Google OAuth); works across any email domain (Google Workspace, Microsoft 365, custom domains).
* Sessions persist long enough that users rarely re-authenticate during normal use.
* Clear, non-technical messaging when sign-in fails or access has been revoked.

##### Non-Goals

* No allowlist, roster import, or operator pre-approval — signup is open and self-service for v1.
* No CAPTCHA, email-domain restriction, or system-wide spend ceiling in v1 — multi-account abuse is an accepted, rate-limit-bounded risk; per-user rate limits (PRD 8) are the only cost guardrail, and there is no defined trigger to revisit this in v1.
* No social logins beyond Google OAuth (e.g., LinkedIn, Microsoft) in v1 — email+password and Google cover the v1 audience.
* No admin dashboard for user management — operator edits the Supabase table directly (e.g., to deactivate an account).

-----
#### User Stories

**User**

* As a user, I want to sign up with email+password or Google, so I get a secure account without waiting to be added to a list.
* As a user, I want to sign in quickly with my preferred method (password or Google), so I can start using the app with no friction.
* As a user, I want my session to last for at least a working week, so I don't have to re-authenticate constantly.
* As a user, I want a clear, actionable message when sign-in fails or my access has been revoked, so I know exactly what to do.

**Operator (e.g., Emily, Nicky)**

* As the operator, I want to deactivate an abusive or unwanted account immediately, so I can revoke access without deleting historical records.
* As the operator, I want a record of who signed up and accessed Circuit and when, so I can monitor usage and spot anomalies.

-----
#### Functional Requirements

* **Auth Flow** (Priority: P0)
  * Sign-up / sign-in screen offers two methods: **email + password** and **Google OAuth** ("Continue with Google").
  * Open signup: anyone can create an account (email+password) or authenticate with Google. On first successful authentication, an `authorized_users` row is created for that account (self-registration). There is no pre-approval step; the only block is an explicit deactivation (see below). v1 includes a User Settings dashboard covering standard account management (e.g., change password) plus self-service "delete my data" (forget everything except the user's email); the dashboard UI is owned by PRD 10.
  * Email verification: email+password signups confirm their email via Supabase Auth before first use (configurable). Google OAuth accounts are pre-verified by Google.
  * Password management: Supabase Auth handles password hashing and password reset/recovery via email — no custom credential handling.
  * Session establishment: a successful sign-in (password or Google) creates an authenticated session that persists for 7 days (configurable); re-authentication required after expiry.
* **Authorized Users Table** (Priority: P0)
  * `authorized_users` stored in a Supabase Postgres table keyed by email, with an `is_active` flag (default `true`) and audit fields (`created_at`, and `deactivated_at` / `deactivated_by` when applicable). The row is created automatically on first successful sign-in.
  * Deactivation is the only access control: setting `is_active = false` blocks that account on the next request, since auth status is checked on every API call — so deactivation takes effect immediately, not only at the next sign-in. Deactivation is soft (toggle the flag), never delete — preserves audit history. (Distinct from a user-initiated *data deletion*, which removes everything except the user's email — the email is retained as a deleted-user audit record; see PRD 9, Q9-1/Q9-2.)
  * Operator deactivates (or reactivates) emails individually via SQL in Supabase. No bulk import or roster sync is needed, since access is open by default.
* **Access Denial Handling** (Priority: P0)
  * Deactivated account: sign-in blocked, inline message, clear next step. Canonical copy: "Your access has been revoked. Please contact support@getcircuit.app."
  * Invalid credentials (email+password): plain-English error with a path to password reset.
  * Failed or cancelled Google OAuth: clear message with a path back to the sign-in screen.
  * Unverified email (email+password): prompt to check the inbox for the verification link, with a resend option.
* **Rate Limiting Hook** (Priority: P0)
  * Auth layer exposes `user_id` to the request lifecycle so downstream rate limiting (PRD 8) can key on it. With open signup, per-user rate limiting is the primary cost guardrail, not a secondary one.
* **Session Persistence** (Priority: P1)
  * Authenticated sessions persist across browser refresh and routine use. On expiry, the user is redirected to login with a clear explanation.
  * Users can log out manually at any time (a visible sign-out control in the app UI, owned by PRD 10); logging out ends the session and returns to the sign-in screen.

-----
#### User Experience

**Entry Point & First-Time Experience**

Users arrive via a direct URL (e.g., `https://beta.getcircuit.app/`); the apex `getcircuit.app` is the separate marketing landing page, outside this PRD. The sign-in screen shows product name/logo, a one-sentence description, an email + password form, and a "Continue with Google" button. The same screen serves both first-time and returning users, with a toggle between "Sign in" and "Create account." First-time email+password users complete email verification before first use; Google users land in the app immediately. No onboarding steps beyond authenticating.

**Core Experience**

* **Step 1: Sign-in screen.** User chooses email+password or "Continue with Google." Inline validation catches empty/malformed input.
* **Step 2a: Email+password.** New users create an account and receive a verification email; returning users sign in. A deactivated account sees an inline message explaining access has been revoked, pointing to the support channel.
* **Step 2b: Google OAuth.** User completes Google's consent flow and is redirected back, authenticated. A deactivated account is blocked with the same revoked-access message.
* **Step 3: Account created / signed in.** On a first successful sign-in (either method), the `authorized_users` row is created. The browser holds an authenticated session and lands on the main Circuit interface.
* **Step 4: Authenticated use.** Session persists for 7 days across refreshes and routine use.
* **Step 5: Session expiry.** User is redirected to sign-in with an explanation and prompted to re-authenticate.

**Edge Cases**

* Sign-in on a different device/browser: succeeds with valid credentials or Google (Supabase default).
* Repeated failed sign-in attempts: handled by Supabase Auth's built-in throttling.
* Forgotten password: password reset via email (Supabase Auth).
* Email delivery delays or spam filtering (verification / reset emails): screen advises checking spam.
* Operator deactivates a user mid-session: auth status is checked on every API call, so deactivation takes effect immediately mid-session — the next request is blocked, not just the next sign-in.
* A single actor registering many accounts: not prevented in v1; bounded only by the per-user daily rate limit (PRD 8). Accepted risk — no system-wide spend ceiling in v1.

-----
#### Technical Considerations

* Supabase Auth handles email+password credentials, Google OAuth, password hashing and reset, and session token management — no custom auth code.
* The `authorized_users` table operates as a denylist, not an allowlist: the backend checks it for an explicit deactivation on every request (not only at sign-in), so a deactivated account is blocked immediately mid-session. Absence of a row is not a block — the row is created on first sign-in. This inverts the original v1 allowlist gate into an open-signup model.
* Fly.io backend validates the Supabase session token on every request and resolves it to a `user_id` for downstream consumers (rate limiter, logging, reviewers). The token normally arrives as an `Authorization: Bearer` header. For the chat SSE stream (Stream B) the browser's native `EventSource` cannot set request headers, so the backend also accepts the session token as an `access_token` query parameter on those routes — same token, same validation; the header takes precedence when both are present. Because a query-string credential would otherwise be echoed into server access logs, this grant is paired with PRD 9's logging-hygiene rule: the `access_token` value is redacted from access-log lines.
* Ownership checks hide existence: a request for a resource the caller doesn't own (e.g. another user's chat session) returns **404, not 403**, so the API never confirms to a non-owner that a given `request_id` or session exists.
* Cross-origin access fails closed. The backend serves a non-wildcard CORS allowlist defaulting to the production app origin (`https://beta.getcircuit.app`; the `getcircuit.app` / `www.getcircuit.app` landing page never calls the API and is not allowlisted); an empty allowlist blocks all cross-origin callers rather than reopening to `*`. The concrete origin list and its configuration (env var, local-dev entries) are owned by the technical architecture spec (A-5); the fail-closed posture is part of this PRD's access-control contract.
* `user_profiles` table is created by this PRD but includes two fields owned by PRD 9 (`consent_granted`, `consent_timestamp`); PRD 1 must not modify those fields outside the contracts defined in PRD 9. (The former `retain_attachments` field was removed when the per-attachment opt-out was retired — see PRD 9 / Q9-9.)
* With open signup, request volume is less predictable than under a fixed roster. Cost exposure is bounded by PRD 8's per-user rate limits rather than by signup gating; Supabase free tier is still expected to suffice for v1 volume but should be monitored.

-----
#### Integration Points

* **Supabase Auth** — email+password and Google OAuth provider. Used for credential management, OAuth flows, and session token issuance. Configure session duration (7 days).
* **Supabase Postgres** — stores `authorized_users` and `user_profiles`. Accessed from the Fly.io backend via `SUPABASE_SECRET_KEY` (`sb_secret_…`, Supabase's current server-side key type, replacing the legacy `service_role` key).
* **Fly.io backend** — validates session tokens on every request; exposes `user_id` to downstream services.
* **PRD 8 (Rate Limiting)** — primary cost guardrail under open signup; keys on the `user_id` this PRD supplies.
* **Chrome extension (capture surface — see PRD 2)** — the extension is a second client of this auth, not a separate login: it rides the same Supabase Auth session as the web app. The user authenticates once; the extension carries a session token so a captured-payload submission is attributable to the same `user_id` and counts against the same per-user rate limits. **Token handoff (resolved, Q1-1): token grant.** After the user authenticates in the web app, the web app hands the Supabase session to the extension (via `chrome.runtime.sendMessage` or a one-time deep link); the extension stores it in `chrome.storage.local` and instantiates its own Supabase client with `setSession()`, which then owns token refresh — so the extension keeps working after the web-app tab is closed. This works identically for email+password and Google OAuth sessions (the extension never runs the OAuth flow itself, only receives the resulting session). A one-time "connect extension" handshake establishes the grant. Deactivation is unaffected: it is enforced server-side on every request, so a deactivated account is blocked on its next extension submission regardless of the token path. (Rejected alternatives: reading the web app's session from the shared browser context — fragile refresh, only works once the web app has been opened; a full sign-in inside the extension popup — a second login that contradicts the "not a separate login" intent and makes Google OAuth painful.)
* **Transactional email** — Supabase's built-in email sender (verification and password-reset emails) is the v1 default. May need to swap in a dedicated provider (Postmark, Resend) if deliverability or rate limits prove insufficient.

---
#### Outstanding Questions

*None — all v1 auth questions have been resolved (see git history / `open_questions_resolution_table.md`).*
