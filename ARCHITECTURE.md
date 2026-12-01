# SlateMail Architecture

Status: Milestones 1–2 are implemented. Sections marked *(planned, Mn)* describe the design that later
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
| UI | SwiftUI, AppKit only where needed | Native look and behaviour; no WebView UI. Email HTML bodies will need a sandboxed `WKWebView` *for message rendering only* (M3). It will block remote content by default. |
| Modules | Local Swift package `SlateMailKit` | The compiler enforces layer boundaries; modules are reusable by a future iOS target; logic is testable with `swift test`. |
| Persistence | GRDB 7.12.1 + SQLCipher 4.20 (community) | Whole-database encryption, including the FTS5 search index, summaries and tasks. GRDB provides migrations, WAL and concurrency. GRDB has no SwiftPM option for SQLCipher, so it is **vendored** in `Packages/GRDB` with only its Package.swift rewritten (`Scripts/vendor-grdb.sh`, see `Packages/GRDB/VENDORED.md`). SQLCipher.swift is a binary xcframework from Zetetic. These are the only third-party dependencies. |
| Secrets | Keychain Services | API keys, OAuth refresh tokens and the database key. |
| Gmail transport | Gmail REST API *(M3)* | `history.list` gives reliable incremental sync. Labels map directly. OAuth with PKCE via `ASWebAuthenticationSession`. |
| Distribution | Personal use for now, App Sandbox **on** | Keeps Developer ID or Mac App Store open with no rework. Entitlement: outgoing network client. |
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
│   — planned —                                                │
│   SlateMailEmail         MailProvider protocol, sync engine  │
│   SlateMailGmail         Gmail implementation           (M3) │
│   SlateMailAI            AIProvider protocol, context        │
│                          retrieval, prompt contracts         │
│   SlateMailAIProviders   OpenAI-compatible HTTP (Jan,        │
│                          Ollama, LM Studio, OpenRouter),     │
│                          Foundation Models              (M4) │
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
- `sync_state` (account_id, folder_id, history_id/cursor, last_full_sync_at)

Every AI-derived row records the provider, model and locality that produced it. Users can delete all
AI-derived data in one action without touching mail.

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
  Tampering is detected. Path traversal in identifiers is rejected. Decrypted temp files for opening attachments come with M3.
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

## 8. Email sync *(planned, M3)*

`MailProvider` protocol: authenticate, list folders, fetch changes since cursor, fetch message
(metadata or full), fetch attachment, and perform approved mutations. The Gmail implementation:

1. Initial sync: the last N days (default 30) of messages as metadata plus full bodies for recent mail.
2. Incremental sync with `history.list` from the stored `historyId`. If the server returns 404 (history
   expired), run a bounded full resync.
3. Older mail is fetched on demand when the user scrolls or searches.
4. Dedupe is enforced by the unique `(account_id, provider_message_id)` constraint. Deletions and label
   changes are applied from history records.
5. Rate limits: exponential backoff with jitter on 429/5xx. Token refresh happens on 401, once, then the user is asked to re-authenticate.

Background sync runs while the app or its menu bar companion is running. It uses `NSBackgroundActivityScheduler`,
which respects power state. Nothing assumes macOS will wake a terminated app at an exact time.

## 9. AI *(planned, M4–M5)*

- `AIProvider` protocol: `availability()`, `listModels()`, `complete(request) -> structured response`.
- Jan, Ollama and LM Studio all expose OpenAI-compatible `/v1/chat/completions`, so they share one
  HTTP client with per-provider defaults (base URL, model listing quirks). OpenRouter uses the same
  client plus an API key and cloud consent. Foundation Models uses `LanguageModelSession` behind `#available`.
- `AIRouter` uses only the provider the user selected. A local failure produces an error that *offers*
  cloud. Cloud is never used automatically.
- Context retrieval: FTS plus recency and thread selection pick a bounded set of messages. Bodies are
  trimmed to a token budget and the context is assembled with message IDs, so answers can cite sources.
  Responses are requested as JSON matching a schema and validated. Claims that reference unknown message IDs are rejected.

## 10. Briefing *(planned, M6)*

The briefing is generated on schedule while the app is running, or on the next launch or wake if the scheduled time
was missed (and the UI says so). It is delivered via `UserNotifications` and the Briefing dashboard,
and stored in `briefing` for offline history.
