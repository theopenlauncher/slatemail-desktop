# SlateMail Roadmap

A milestone is complete only when its functionality is implemented, built and tested.

| # | Milestone | Status |
|---|---|---|
| 1 | Foundation and design | Implemented (visual polish ongoing) |
| 2 | Local storage and security | Implemented |
| 3 | Gmail integration | **Implemented and unit-tested; end-to-end sign-in awaits your OAuth client ID** |
| 4 | AI infrastructure | **Implemented and tested; live-tested with Jan** |
| 5 | AI features | Not started |
| 6 | Morning briefing | Not started |
| 7 | Native macOS experience | Partly started (launch at login, keyboard shortcuts) |
| 8 | Additional email providers | Not started |
| 9 | Testing and release preparation | Not started |

## Milestone 1 — Foundation and design

Done:
- Repository inspected. It was a bare Xcode template, so nothing was discarded.
- Project renamed to SlateMail. Deployment target set to macOS 15, Swift 6 language mode, App Sandbox kept on, outgoing-network entitlement added.
- Docs written: `AGENTS.md`, `ARCHITECTURE.md`, `DESIGN.md`, `README.md`, `ROADMAP.md`.
- `SlateMailKit` local package with three modules:
  - `SlateMailDomain`: preferences, provider kinds, mail summary types, `PrivacyReport`.
  - `SlateMailDesignSystem`: colour, spacing, radius, type and layout tokens (light and dark); `SlateEmptyState`, `SlateErrorState`, `MilestoneNotice`, `MessageRow`, `AIContentBlock`, `AIAttribution`, `LocalityBadge`, `SectionHeader`, `KeyValueRow`, `PreviewDataBanner`.
  - `SlateMailSettings`: `PreferencesStore` (versioned JSON in `UserDefaults`, with surfaced decode errors) and `LaunchAtLoginModel` over `SMAppService`.
- App shell: a single main window with a `NavigationSplitView` sidebar (Briefing · Mail · Organise · Assistant), an account status footer, and an Assistant inspector panel (⌥⌘A).
- Screen layouts: Briefing, Inbox, Important, Newsletters (list plus reading pane), Tasks, Follow-ups and Assistant. Each has a real empty state with a working route to Settings.
- Settings window with General, Accounts, AI, Briefing and Privacy tabs:
  - Working: appearance (dark default, applied app-wide), launch at login, briefing schedule (stored), reset preferences, and a Privacy report derived from real state.
  - Later milestones: Accounts, AI and data controls show `MilestoneNotice`s instead of inert controls.
- View menu: ⌘1–⌘7 switch destinations, ⌥⌘A toggles the Assistant panel.
- DEBUG-only `-SlateMailPreviewFixtures YES` launch argument loads labelled fixture data for layout review.
- Tests: 19 unit tests (`swift test --package-path Packages/SlateMailKit`), all passing.

Known gaps and follow-ups:
- The user reviewed a screenshot: the preview banner bled into the title bar. Fixed in M2 by moving it into the detail column.
- The agent can't screenshot the app (macOS permissions not granted), so further visual polish needs human review.
- No app-level UI tests yet. These come in M9.
- The app icon is still the template's empty icon.
- Settings is a window, not a sidebar item. This is a deliberate deviation from the brief, explained in DESIGN.md §3.

## Milestone 2 — Local storage and security

Done:
- GRDB 7.12.1 vendored in `Packages/GRDB` and linked against SQLCipher 4.20.0 (`Scripts/vendor-grdb.sh`). FTS5 confirmed present in the SQLCipher build.
- `SlateMailSecurity`: `KeychainSecretStore` (plus an in-memory store for tests), `DatabaseKey` / `DatabaseKeyProvider`, and `EncryptedFileStore` (AES-GCM, HKDF subkey).
- `SlateMailPersistence`: `AppDatabase` (encrypted pool, secure_delete, backup exclusion, typed open errors) and migration `v1-initial` covering every table in ARCHITECTURE.md §6, including FTS5 and the single-selected-provider index. GRDB records for account, folder, thread, message, message-folder, attachment and AI summary. `MailStore` (deduplicating upserts, folder listing, FTS search, server deletions), `AIDataStore`, `LocalDataManager` (statistics, erase).
- App: opens the database at launch, shows an alert if storage is unavailable, and Settings → Privacy shows real storage statistics plus working "Delete AI-Generated Data" and "Erase All Local Data" with confirmations.
- Tests: 43 passing (24 new). They cover ciphertext on disk, reopen, wrong key, missing key, erase, backup exclusion, migrations, dedupe, folder filter, FTS (prefix, body, update and delete sync), cascades, AI-data deletion, the provider-selection constraint, real Keychain round trip, and file sealing, tampering, wrong-key and traversal cases.
- Verified in the sandboxed app: the database is created in the container, the header is ciphertext, the folder is backup-excluded, and it reopens on relaunch with no errors logged.

Deferred, by design, to the milestones that use them:
- Records and stores for tasks, deadlines, events, follow-ups, briefings, provider configs and sync state. Tables exist; Swift types arrive with M3–M6.
- Decrypted temporary files for opening attachments (M3).

Known issues:
- With ad-hoc signing, macOS may show a Keychain access prompt after rebuilding (see ARCHITECTURE.md §7).

## Milestone 3 — Gmail integration

Done:
- **OAuth client decision.** Google's current guidance for macOS is an **iOS**-type OAuth client: no secret, a
  reversed-client-ID redirect, and PKCE. Sign-in originally used `ASWebAuthenticationSession`. At the user's request it now opens in the default browser and returns through the registered URL scheme. The earlier "unconfirmed" README
  step was right, and the README now explains why and gives the full console walkthrough. Scope: `gmail.readonly` only.
- **Build wiring:** `Config/SlateMail.xcconfig` (base configuration) `#include?`s the gitignored `Config/Secrets.xcconfig`.
  `GOOGLE_OAUTH_CLIENT_ID` flows into Info.plist through `Config/SlateMail-Info.plist`. Verified by building with a test ID
  and reading the built Info.plist. Without the file, Settings explains how to set it up.
- **`SlateMailEmail`:** the `MailProvider` protocol and neutral types, `MailProviderError`, `RetryPolicy` (exponential backoff
  with equal jitter, `Retry-After`), MIME helpers (base64url, charsets, quoted-printable, RFC 2047/2231, address lists,
  HTML→text), the `MailSyncEngine` actor (initial / incremental / bounded resync, on-demand older mail and bodies,
  bounded-concurrency fetches, error recorded in `syncState`), `AttachmentService` and `SafeHTMLDocument`.
- **`SlateMailGmail`:** `GoogleOAuthConfiguration` (client ID validation, reversed scheme), `PKCE`, `GoogleOAuthClient`
  (authorize URL with state, code exchange, refresh, revoke), `GoogleCredentialStore` (Keychain via `SecretStore`),
  `GoogleTokenProvider` (in-memory access token, coalesced refresh, Testing-mode expiry message, rotated-token
  persistence), `GmailAPIClient` (401 → refresh once → re-auth, retries, offline), the `GmailMessageParser` MIME walker,
  `GmailProvider` and `GmailAccountConnector` (sign-in → scope check → profile → Keychain).
- **Persistence:** migration `v2-mail-sync` (`message.parseIssues`, two indexes), `SyncStateRecord` / `SyncStateStore`,
  and sync-aware `MailStore` methods: merge-preserving upserts, label/flag deltas, folder replacement, unread counts,
  multi-folder lists, attachment download markers, account deletion.
- **App:** `MailAccountController` handles connect, reconnect, disconnect (with confirmation, revocation and local data
  deletion), sync on launch / ⇧⌘N / network return / every 5 min via `NSBackgroundActivityScheduler`, and `NWPathMonitor`.
  Settings → Accounts has a real Connect / Disconnect / Reconnect flow and shows sync status. Inbox, Important and
  Newsletters show real mail, with loading, first-download, empty, search, error and offline/sign-in states, plus "Load
  Older Messages". The reading pane shows the header, parse-issue notice, remote-image notice, attachment chips (Quick
  Look, downloaded on open, temp copy deleted on close) and the HTML body in a locked-down `WKWebView`. Sidebar unread
  badges and the account footer show real status. ⌘F searches the local FTS index. The Privacy report reflects the
  connected account. "Erase All Local Data" disconnects first.
- **Tests:** 115 passing (72 new). They cover MIME helpers, the Gmail payload parser with realistic fixtures (multipart,
  ISO-8859-1, RFC 2047 headers, HTML-only, malformed base64, unknown charset, missing payload, pathological nesting,
  inline parts), history translation, PKCE, OAuth URL/callback/exchange/errors/revoke, token caching and coalesced
  refresh, Testing-mode expiry messaging, rotated tokens, the connector (success, insufficient scope with revocation,
  cancel), and the Gmail client through a stubbed `URLProtocol` (bearer token, 401 refresh once, re-auth after a second
  401, 429 with `Retry-After`, 403 rate limits, 5xx exhaustion, permission errors, offline fail-fast, retried dropped
  connections, history 404 → cursor expired, query construction, attachments). Sync engine tests cover initial window,
  bodies for newest, dedupe and body preservation, history apply, deletions, label and flag changes, add-then-delete,
  unknown-message deltas, expired history resync, older mail kept, 404 mid-sync, failure keeping the cursor, on-demand
  older mail and bodies, parse issues, placeholder labels, unread counts and concurrent callers. Also tested: the
  attachment flow (download once, sealed on disk, temp cleanup, traversal) and the v1→v2 migration.

Not verified end to end (needs your OAuth client ID and a manual run):
- Real Google sign-in, a real Gmail sync and the UI with real data. The agent can't take screenshots, so the
  mailbox, reader and Settings layouts need your visual review.
- The app build is clean. A launch attempt hit the known Keychain access prompt (see Known issues). The prompt was
  cancelled, and the app showed its designed "storage unavailable" error.

Deferred:
- Sending, archiving, deleting, moving and marking read on Gmail. M3 is read-only by design, so opening a message doesn't
  mark it read on Gmail. These come with explicit approval in a later milestone.
- Server-side search of older mail. ⌘F searches what's stored locally; "Load Older Messages" pages older mail in.
- Inline (`cid:`) images in HTML bodies. They are listed as attachments; the body shows them as missing.
- Saving attachments to disk (needs the user-selected read-write entitlement). Quick Look preview only for now.
- Gmail batch requests (fewer HTTP round trips for the initial sync).
- Threaded conversation view. Messages are listed individually; threads are stored.

Known issues:
- Ad-hoc signed builds trigger a Keychain prompt after each rebuild. Choose *Always Allow*, or set a development team.
  This now affects the Google refresh token as well as the database key.
- Unread badges count mail stored locally (the last 30 days plus anything loaded on demand), not Gmail's server-wide totals.
- Gmail history expires after about a week. A Mac that stays off longer gets a bounded 30-day resync, which can take a
  minute or two for a busy mailbox.
- In Testing mode, Google ends the sign-in after 7 days. SlateMail explains this and offers Reconnect, which keeps local data.

## Milestone 4 — AI infrastructure

Done:
- **`SlateMailAI` module** (see ARCHITECTURE.md §9): `AIProvider` protocol and typed `AIProviderError`; one
  `OpenAICompatibleClient` shared by `LocalHTTPProvider` (Jan, Ollama, LM Studio, with each runtime's model-listing quirks)
  and `OpenRouterProvider`; `AppleFoundationModelsProvider` behind `#available(macOS 26, *)` with a runtime eligibility check;
  `AIRouter` (selected provider and model only, consent-gated cloud, opt-in one-off cloud offers bound to a single request);
  `CloudDisclosure` (versioned); `ConnectionTest`; `ContextBuilder` (token-budgeted, citable context from local mail);
  `JSONSchema` + `StructuredOutput` (validation, unknown-reference rejection).
- **Persistence:** migration `v3-ai-provider-config` (consent per model and disclosure version, zero-data-retention flag,
  one config per kind), `AIProviderConfigRecord` / `AIProviderConfigStore`, and `MailStore` reads for context
  (`messages(ids:)`, `messages(threadID:)`, `searchMessageIDs`).
- **Domain:** `CloudFallbackPolicy` preference (default `.never`); `SelectedAIProvider` carries the endpoint and the
  zero-data-retention flag; `PrivacyReport` states the provider, model, endpoint, locality and fallback policy.
- **App:** `AIController`; Settings → AI replaces its milestone notice with the real UI (provider groups, loopback-only
  base URL editing, Keychain API keys, model picker with load state, Test Connection, Use / Turn Off AI, OpenRouter key,
  model filter, zero-data-retention toggle, per-model provider privacy information, consent sheet, withdraw consent,
  fallback preference). The Privacy pane shows endpoint and consent. "Erase All Local Data" also deletes AI API keys.
- **Network entitlement:** the sandboxed app has only `com.apple.security.network.client` (plus the existing user-selected
  read-only files). Loopback needs nothing more: no `network.server`, no ATS exception (ATS exempts IP literals and `localhost`).
  Verified: in the sandboxed Debug build, Settings → AI → Test Connection for Jan logged `jan GET /v1/models → 200` and
  "Connection test for jan: available". (That run didn't include the one-word completion; the completion path was
  verified by the live package test below and uses the same outgoing connection.)
- **Tests:** 192 passing (76 new): HTTP client, model listing (Jan, Ollama, LM Studio, OpenRouter), error mapping
  (connection refused, timeout, 401, unknown or unloaded model, 429 with `Retry-After`, context overflow, 5xx, wrong
  endpoint, unreadable and empty responses, errors inside a 200, credits, data policy, offline), the `response_format`
  retry, loopback validation, OpenRouter data-policy parameters and privacy information, the router (no silent fallback,
  consent per model and version, offer gating, grant binding), the config store, the context builder (budgets,
  truncation, omission, quote stripping, delimiter forgery, FTS/thread/recent selection) and structured-output validation.
- **Live test with Jan** (Jan-v3.5-4B-Q4_K_XL, Local API Server at `127.0.0.1:1337`, no API key):
  `SLATEMAIL_LIVE_JAN=1 swift test --package-path Packages/SlateMailKit --disable-keychain --filter LiveJan` passed:
  the connection test listed the model and got an answer in under a second, and a JSON-schema request over two sample
  emails returned valid JSON whose refs resolved to the context. The run surfaced two Jan quirks, now handled and tested:
  Jan lists its embedding model (`sentence-transformer-mini`) as a model, and reports an unknown model as
  `400 unknown engine route`.

Deferred:
- User-facing AI features (summaries, tasks, assistant, briefing generation): Milestone 5 and 6. No feature sends email
  content to any provider yet; only Test Connection's fixed prompt reaches a model.
- Streaming responses and cancellation UI.
- OpenRouter live testing (needs your API key, only if you want it tested). Ollama, LM Studio and Apple Foundation Models
  are unit-tested only: Ollama and LM Studio aren't installed here.
- Non-loopback ("on your network") AI servers.

Known issues:
- Token counts are estimates (no tokenizer ships with the app); budgets leave headroom.
- Model quality: in the live test the 4B model also flagged a newsletter as needing action. Prompting and evaluation are
  Milestone 5 work; the pipeline itself validated the answer correctly.
- The Settings → AI layout needs your visual review (the agent can't take screenshots).

## Milestones 5–9
See the brief. Each will get a section here when started.
