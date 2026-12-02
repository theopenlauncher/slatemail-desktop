# SlateMail Architecture

Status: Milestones 1–4 are implemented. Sections marked *(planned, Mn)* describe the design that later
milestones will implement. They are commitments of direction, not descriptions of existing code.

## 1. Goals that shape the architecture

- **Local-first.** Mail, summaries, tasks and briefings live on the Mac in an encrypted database.
  AI runs locally by default.
- **No SlateMail backend.** The app talks only to the user's mail provider and to the AI runtime
  the user configured.
- **Provider-agnostic.** Email providers and AI providers sit behind protocols, so Gmail is the first
  implementation, not a special case.
- **Portable core.** Domain types and business logic must not depend on AppKit. An iOS app could
  later reuse `SlateMailKit` modules. Android would reuse the *specifications*: schema, prompt
  contracts and the sync algorithm documented here.

## 2. Decisions taken

| Decision | Choice | Why / trade-off |
|---|---|---|
| Minimum OS | macOS 15.0 | Wider reach. Foundation Models (macOS 26) is gated at runtime. Some macOS 26-only SwiftUI APIs are unavailable. |
| Language | Swift 6, strict concurrency | Data-race safety for sync and AI pipelines. |
| UI | SwiftUI, AppKit only where needed | Native look and behaviour; no WebView UI. Email HTML bodies render in a locked-down `WKWebView` *for message rendering only* (M3): JavaScript off, CSP plus a content rule list blocking remote loads by default, non-persistent data store, in-view navigation refused. |
| Modules | Local Swift package `SlateMailKit` | The compiler enforces layer boundaries; modules are reusable by a future iOS target; logic is testable with `swift test`. |
| Persistence | GRDB 7.12.1 + SQLCipher 4.20 (community) | Whole-database encryption, including the FTS5 search index, summaries and tasks. GRDB provides migrations, WAL and concurrency. GRDB has no SwiftPM option for SQLCipher, so it is **vendored** in `Packages/GRDB` with only its Package.swift rewritten (`Scripts/vendor-grdb.sh`, see `Packages/GRDB/VENDORED.md`). SQLCipher.swift is a binary xcframework from Zetetic. These are the only third-party dependencies. |
| Secrets | Keychain Services | API keys, OAuth refresh tokens and the database key. |
| Gmail transport | Gmail REST API (M3) | `history.list` gives reliable incremental sync. Labels map directly. |
| Google OAuth client | **iOS** client type, PKCE (S256), reversed-client-ID redirect, sign-in in the **default browser** (M3, changed at the user's request) | Google's Sign-In guide: "For iOS and macOS apps the OAuth client ID application type must be configured as iOS." No client secret. Sign-in opens in the user's default browser with `NSWorkspace`, so saved sign-ins and passkeys work. The reversed client ID is registered as a URL scheme (`CFBundleURLTypes` in `Config/SlateMail-Info.plist`), and `AppDelegate` receives it as a `kAEGetURL` Apple Event, routed to the waiting sign-in by `OAuthRedirectRouter`. The `state` check and PKCE verifier make a redirect from any other source useless. Settings has a Cancel button, because a browser tab has no close event. The alternative, a Desktop client with a loopback redirect, would need a local HTTP listener and the sandbox's incoming-network entitlement. |
| Gmail scope | `gmail.readonly` (M3) | M3 only reads. Mutations (M5+) will request `gmail.modify` through a new sign-in, behind explicit approval. |
| OAuth client ID | `Config/Secrets.xcconfig` (gitignored) → `GOOGLE_OAUTH_CLIENT_ID` → Info.plist `GoogleOAuthClientID`; `GOOGLE_OAUTH_REVERSED_CLIENT_ID` → URL scheme | `Config/SlateMail.xcconfig` is the target's base configuration and `#include?`s the secrets file. `Config/SlateMail-Info.plist` merges with the generated Info.plist. |
| Distribution | Personal use for now, App Sandbox **on** | Keeps Developer ID or Mac App Store open with no rework. Entitlement: outgoing network client. |
| AI module | One `SlateMailAI` module (M4) instead of the two planned (`SlateMailAI` + `SlateMailAIProviders`) | The providers are thin wrappers over one shared HTTP client; a second module added a boundary with nothing behind it. It depends on Domain, Security and Persistence. |
| Local AI endpoints | Loopback only (`127.0.0.1`, `localhost`, `::1`) for Jan, Ollama and LM Studio (M4) | Keeps "On this Mac" true: a base-URL override pointing at another machine is rejected, not silently treated as local. A LAN server would need its own "on your network" locality first. |
| Sandbox and loopback | `com.apple.security.network.client` only (M4) | Outgoing connections to `127.0.0.1` need no extra entitlement and no ATS exception (ATS exempts IP literals and `localhost`). Verified against Jan with the sandboxed app; see ROADMAP M4. |
| Cloud AI consent | Stored per OpenRouter model and per disclosure version (M4, migration `v3-ai-provider-config`) | Different models are run by different companies with different policies, so consent to one doesn't carry to another. Bumping `CloudDisclosure.currentVersion` asks everyone again. |
| Preferences | `UserDefaults` for non-sensitive UI preferences | Standard on macOS. It never holds secrets or email-derived data. Provider configs and everything email-related go in the encrypted DB (M2). |

## 3. Layers

```
┌──────────────────────────────────────────────────────────────┐
│ App target (SlateMail/)                                      │
│   App/       composition root, scenes, menus, AppEnvironment │
│   Features/  Briefing, Inbox(+Important, Newsletters), Tasks,│
│              FollowUps, Assistant, Settings                  │
│              views + @Observable view models                 │
├──────────────────────────────────────────────────────────────┤
│ SlateMailKit (local package)                                 │
│   SlateMailDesignSystem  tokens + components (SwiftUI)       │
│   SlateMailSettings      PreferencesStore, LaunchAtLogin     │
│   SlateMailDomain        value types + protocols (no I/O)    │
│   SlateMailSecurity      Keychain, DB key, encrypted files   │
│   SlateMailPersistence   GRDB/SQLCipher, migrations, stores  │
│   SlateMailEmail         MailProvider protocol, MIME, sync   │
│                          engine, attachments, safe HTML (M3) │
│   SlateMailGmail         Gmail REST + Google OAuth      (M3) │
│   SlateMailAI            AIProvider protocol, router,        │
│                          consent, OpenAI-compatible HTTP     │
│                          (Jan, Ollama, LM Studio,            │
│                          OpenRouter), Foundation Models,     │
│                          context builder, structured    (M4) │
│                          output                              │
└──────────────────────────────────────────────────────────────┘
```

Dependency rules:
- `SlateMailDomain` depends on nothing but Foundation.
- Infrastructure modules depend on Domain. They never depend on DesignSystem or features.
- Features depend on Domain, DesignSystem and the *protocols* of infrastructure. Concrete implementations
  are injected by `AppEnvironment`.
- Features never import other features.

## 4. Composition and dependency injection

`AppEnvironment` (app target) is the composition root. It is created once in `SlateMailApp` and
owns the long-lived services (preferences store, launch-at-login service, and later the database,
sync engine and AI router). Views receive what they need via SwiftUI `environment` or initialisers.
Tests and previews build their own environments with fakes.

## 5. Settings architecture (M1)

- `AppPreferences` (Domain) is a `Codable`, `Sendable` value type holding every non-sensitive
  preference: appearance, launch-at-login intent, briefing schedule, newsletter handling and so on.
  New fields need default values so that older stored payloads still decode.
- `PreferencesStore` (Settings module) is `@MainActor @Observable`. It loads `AppPreferences` from a
  `UserDefaults` suite as one versioned JSON blob, exposes it for binding, and persists on change.
  Decoding failures are reported (logged and exposed as `loadError`) and fall back to defaults.
  They are never silent.
- `LaunchAtLoginService` wraps `SMAppService.mainApp`. The UI reflects the *system* status
  (enabled / requires approval / not registered), not just the stored intent. Errors are shown in Settings.
- The Settings scene has panes: General, Accounts, AI, Briefing, Privacy. A pane whose functionality
  belongs to a later milestone shows what it will contain and when. It has no inert controls.
- **Privacy pane** is computed from the real state of the app through a `PrivacyReport`
  (Domain). It always reflects what is actually configured. Today that means no account connected,
  no AI provider configured, and no email content stored or sent anywhere.

## 6. Data model (M2)

SQLite (SQLCipher) schema, created by numbered GRDB migrations (`Schema.swift`, migration `v1-initial`). Column names are camelCase in the actual schema. IDs are deterministic (`StableID`: percent-encoded account + provider ID), so re-syncing updates rows instead of duplicating them, and unique constraints back this up.

- `account` (id, provider, email, display_name, created_at, sync_state_json)
- `folder` (id, account_id, provider_id, name, kind[inbox/sent/…/label], unread_count)
- `thread` (id, account_id, provider_thread_id, subject, last_message_at, snippet)
- `message` (id, account_id, thread_id, provider_message_id UNIQUE per account, rfc822_message_id,
  from, to, cc, date, subject, snippet, body_text, body_html, is_read, is_flagged,
  has_attachments, body_state[metadata_only/full], provider_history_id)
- `message_folder` (message_id, folder_id)
- `attachment` (id, message_id, provider_attachment_id, filename, mime, size, local_path NULL until downloaded)
- `message_fts` (FTS5 over subject, from, body_text, kept in sync by triggers; encrypted with the DB)
- `ai_summary` (id, target_kind[message/thread/digest], target_id, model_id, provider_kind, locality, created_at, content)
- `task`, `deadline`, `event_mention`, `follow_up` (each with source message_id(s), status, user_reviewed)
- `briefing` (id, generated_at, schedule_slot, model_id, content_json) and `briefing_item`
- `ai_provider_config` (id, kind, base_url, model_id, is_selected, consent_json). API keys go in Keychain, keyed by id.
- `sync_state` (account_id, scope, cursor, last_full_sync_at, last_incremental_sync_at, last_error_description). Gmail uses one scope, `mailbox`, whose cursor is the `historyId`.

Migration `v2-mail-sync` (M3) adds `message.parseIssues` (why part of a message couldn't be decoded; shown in the reading
pane) plus indexes on `messageFolder(folderId)` and `message(accountId, date)`. Gmail's UNREAD and STARRED labels are stored
as `isRead` / `isFlagged`. Every other label, including the system ones and categories, is a `folder` row of kind
inbox/sent/drafts/trash/spam/label.

Every AI-derived row records the provider, model and locality that produced it. Users can delete all
AI-derived data in one action without touching mail.

Migration `v3-ai-provider-config` (M4) adds `aiProviderConfig.cloudConsentModelID`, `cloudConsentVersion` and
`requiresZeroDataRetention`, plus a unique index on `kind` (one configuration per provider). Provider configuration is
settings, not AI-generated content, so it is not in `Schema.aiDerivedTables`. "Erase All Local Data" removes it with the
database and also deletes AI API keys from the Keychain.

## 7. Security (M2)

- **Database key:** 256-bit random key (`SecRandomCopyBytes`), stored in the Keychain as a generic password
  (service `xyz.elipseday.slatemail`, account `database-key.v1`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`,
  never synchronised). It is passed to SQLCipher as a raw key (`x'…'`), so there is no PBKDF2 passphrase derivation.
- **Database:** `~/Library/Containers/xyz.elipseday.slatemail-desktop/Data/Library/Application Support/SlateMail/slatemail.sqlite`.
  WAL and SHM files are encrypted by SQLCipher as well. `PRAGMA secure_delete = ON` zeroes deleted content.
  The folder is excluded from Time Machine.
- **Failure modes:** a missing key for an existing database (`keyMissingForExistingDatabase`) or a key that doesn't decrypt
  (`cannotDecrypt`) are unrecoverable by design. The app shows an alert at launch, and Settings → Privacy offers
  "Erase All Local Data". Mail can be re-synced from the provider. AI-derived data is lost.
- **Attachments:** `EncryptedFileStore` seals files with AES-GCM under an HKDF-SHA256 subkey of the database key.
  Tampering is detected. Path traversal in identifiers is rejected. Store identifiers are SHA-256 hashes of attachment IDs.
  An attachment is downloaded only when the user opens it, then sealed into the store. Opening decrypts a copy into a
  random folder under the sandbox temp directory (`SlateMail-OpenedAttachments`, mode 0600) for Quick Look. The copy is
  deleted when the preview closes or the message view goes away, and the whole folder is purged at every launch.
- **Google sign-in (M3):** the refresh token, granted scopes, account address and issue date are stored as one Keychain
  item (`google-oauth.v1.<accountID>`). Access tokens live only in memory. Disconnecting revokes the token at Google,
  deletes the Keychain item, and deletes the account's mail, attachments and AI data.
- **Logs:** `os.Logger` only, with no email content. GRDB `publicStatementArguments` stays `false`.
- **Data controls (Settings → Privacy):** "Delete AI-Generated Data" clears every AI-derived table and keeps mail.
  "Erase All Local Data" closes the database, deletes the folder (database and attachments), then destroys the key.
  Both are tested.
- **Preferences:** remain in `UserDefaults` (non-sensitive UI settings only; see §5).
- **Known limitation:** the Keychain item uses the legacy file-based keychain, because the data-protection keychain needs a
  signing team and access-group entitlement. With ad-hoc "Sign to Run Locally" builds, macOS may ask for Keychain access
  after a rebuild changes the code signature. Setting a development team removes this. Revisit when distribution is chosen.
- **Not encrypted in memory:** SQLCipher `cipher_memory_security` is off (the default) for performance, so decrypted pages
  live in process memory while the app runs.

## 8. Email sync (M3)

`MailProvider` (SlateMailEmail) is read-only: `profile` (address and change cursor), `listFolders`, `listMessageIDs(query)`,
`fetchMessage(id, metadata|full)`, `changes(since: cursor)` and `fetchAttachment`. Approved mutations will be added with
the milestone that needs them. Errors are a typed `MailProviderError` (offline, network, reauthenticationRequired,
unavailable, cursorExpired, notFound, forbidden, server, invalidResponse, cancelled).

`MailSyncEngine` (an actor; one pass at a time, and concurrent callers share it):

1. **Initial sync:** read the profile's `historyId` *first*, sync labels, list the last 30 days (`after:<epoch>`, at most
   2,000 messages), fetch the newest 150 with `format=full` and the rest with `format=metadata`. Fetches run with
   4-way bounded concurrency and are stored in batches of 50. The cursor is saved only when the pass completes, so an
   interrupted pass simply repeats. Upserts make repeats harmless.
2. **Incremental sync:** `history.list` (types messageAdded, messageDeleted, labelAdded, labelRemoved; paginated) from the
   stored `historyId`. `ChangePlan` reduces the records so that later events win (added then deleted → only deleted).
   Deletions are applied, and label/read/star deltas are applied locally without refetching. A delta for a message that
   isn't stored triggers a fetch. New messages are fetched in full.
3. **Expired history (404):** a bounded resync of the same 30-day window. Local messages in the window that the server no
   longer lists are deleted (only when the listing was complete). Older local mail is left alone.
4. **Older mail on demand:** "Load Older Messages" lists one page (50) before the oldest stored date in that mailbox and
   fetches metadata. Bodies of metadata-only messages are fetched when opened.
5. **Dedupe:** deterministic `StableID`s plus unique constraints. `MailStore.upsertSynced` never lets a metadata fetch erase
   a stored body, attachments or parse notes. It keeps attachment download markers and only moves a thread's date forward.
6. **Resilience:** `GmailAPIClient` retries 429, 500/502/503/504 and 403 rate-limit reasons, plus transient network
   errors (timeouts, dropped connections). It uses exponential backoff with equal jitter (1 s base, 32 s cap, 5 attempts)
   and honours `Retry-After` up to 120 s. "Not connected" fails fast as `.offline`. A 404 for a message deleted
   mid-sync removes it locally. A 401 triggers one forced token refresh. A second 401, or `invalid_grant` on refresh,
   becomes `reauthenticationRequired`. If the refresh token is about 7 days old, the message explains Testing-mode expiry.
7. **MIME:** Gmail returns each part transfer-decoded and base64url-encoded in its declared charset. The parser walks the
   tree (depth limit 32) and decodes charsets through CoreFoundation (falling back to UTF-8, then Windows-1252, with a
   recorded issue). It also decodes RFC 2047 headers and RFC 2231 parameters and parses RFC 5322 address lists. It takes
   the first non-attachment `text/plain` and `text/html`, derives text from HTML when needed (for search and later AI),
   and exposes other parts (calendar, images, PDFs) as attachments. Small inline parts get IDs of the form `part:<id>`.
   Problems are recorded on the message (`parseIssues`), never fatal and never silently dropped.

Mailboxes until M5: Inbox = `INBOX`; Important = Gmail's `IMPORTANT` label; Newsletters = `CATEGORY_PROMOTIONS` ∪
`CATEGORY_UPDATES`. Unread badges count unread mail *stored on this Mac* in those labels. Search (⌘F) uses the local FTS
index across all stored mail.

`MailAccountController` (app target) composes it all. It syncs on launch, on Get Mail (⇧⌘N), when the network returns
(`NWPathMonitor`), and every 5 minutes via `NSBackgroundActivityScheduler`, which respects power state. Background sync
runs only while the app is running. Nothing assumes macOS will wake a terminated app.

## 9. AI (M4; features in M5)

**Provider protocol.** `AIProvider` (SlateMailAI): `availability()`, `listModels()` and `complete(request, modelID:)`, with
typed `AIProviderError`s that name what the user can do (server not running, wrong endpoint, model not found / not loaded,
timeout, auth failure, missing key, rate limit with `Retry-After`, out of credit, no endpoint matches the data policy,
context too long, refused, offline, endpoint not local, unsupported on this Mac). Messages never include prompt or email
content; server messages are kept for a "Details" disclosure in the UI and never logged.

**Providers.**
- `OpenAICompatibleClient`: one HTTP client for `/models` and non-streaming `/chat/completions`. No automatic retries: a
  local server that's down says so at once, and cloud rate limits are reported for the user to decide. Logs carry only
  provider, path, status and duration.
- `LocalHTTPProvider` (Jan, Ollama, LM Studio). Base URLs must be loopback (`LocalEndpoint`). Quirks: Ollama lists models
  through `/api/tags` and marks loaded ones from `/api/ps`; LM Studio uses `/api/v0/models` for type, load state and
  context length (falling back to `/v1/models`); Jan uses `/v1/models`. Embedding-only models are left out. Jan reports an
  unknown model as `400 unknown engine route`. An optional API key is supported (Jan's server can require one).
- `OpenRouterProvider`: same client plus a Keychain API key (`ai-provider-api-key.v1.openRouter`). Every completion sends
  `provider: {data_collection: "deny"}` and, when the user turns it on, `zdr: true`; never a list of fallback models.
  Availability checks the key with `GET /key`. Privacy information for a model comes from OpenRouter's public
  `/models/{id}/endpoints`, `/endpoints/zdr` and `/providers`: who can serve it, which endpoints are zero data retention,
  headquarters, data centres and policy links. SlateMail adds no claims of its own.
- `AppleFoundationModelsProvider`: `SystemLanguageModel` behind `#if canImport(FoundationModels)` and
  `#available(macOS 26, *)`. Availability maps the framework's reasons (device not eligible, Apple Intelligence off,
  model not ready); on macOS 15 it reports that macOS 26 is needed. Runtime schemas go in the instructions (guided
  generation needs compile-time types) and answers are validated locally.
- JSON output: providers receive `response_format: json_schema` (strict). If a server rejects `response_format`, the same
  model is asked once more with the schema in the instructions only. `<think>` blocks from reasoning models are removed.

**Router and consent.** `AIRouter` reads the single selected configuration and runs exactly its provider and model.
It never switches provider or model. A cloud provider needs stored consent for its current model and
`CloudDisclosure.currentVersion`. When an on-device provider fails with a runtime failure, the error carries a
`CloudOffer` only if the user's `CloudFallbackPolicy` is `.askEachTime` and OpenRouter has a key, a model and consent.
The offer's disclosure lists what the request contains (`AIContentManifest`). Running it needs a `CloudConsentGrant`
created from that offer after the user approves; the grant is bound to the request ID and model, rechecked against current
settings, and never stored. The default policy is `.never`.

**Context retrieval.** `ContextBuilder` reads only `MailStore` (email stored on this Mac). Selections: explicit IDs, a
thread (newest first), FTS search (best match first) or recent mail. Headers are included in priority order while they
fit; a message whose header doesn't fit is omitted and reported. The remaining budget is shared across bodies (short ones
take what they need, long ones split the rest), with a per-message cap. Bodies drop quoted replies and fall back to the
provider snippet when only metadata is stored. Each message gets a ref (`M1`, `M2`…) mapped to its message ID, and email
text can't open or close the `<message>` delimiters. Token counts are an over-estimate (3.5 characters per token), as no
tokenizer ships with the app.

**Structured output.** `JSONSchema` renders closed JSON Schemas and validates answers locally (types, required and unknown
properties, enums, lengths, item counts, nullability). `.messageReference` values must be refs from the request's context,
so an answer citing an unknown email is rejected. Truncated answers (`finish_reason: length`) are rejected too.

**Settings → AI** (app target, `AIController` + `AISettingsPane`): providers grouped On this Mac / Cloud, base URL
editing (loopback only), optional API keys (Keychain), model picker from the provider with load state and context length,
Test Connection (availability, model list and, on this Mac, one fixed prompt with no email content), "Use …" to select,
"Turn Off AI", the cloud-fallback preference, and for OpenRouter the key, model filter, zero-data-retention toggle,
provider privacy information and a consent sheet. The Privacy pane shows the selected provider, model, endpoint, locality,
consent and fallback policy.

## 10. Briefing *(planned, M6)*

The briefing is generated on schedule while the app is running, or on the next launch or wake if the scheduled time
was missed (and the UI says so). It is delivered via `UserNotifications` and the Briefing dashboard,
and stored in `briefing` for offline history.
