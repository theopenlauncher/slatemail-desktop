# SlateMail Roadmap

A milestone is complete only when its functionality is implemented, built and tested.

| # | Milestone | Status |
|---|---|---|
| 1 | Foundation and design | Implemented (visual polish ongoing) |
| 2 | Local storage and security | **Implemented, awaiting review** |
| 3 | Gmail integration | Not started |
| 4 | AI infrastructure | Not started |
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

## Milestone 3 — Gmail
Needs a Google Cloud OAuth client from the user (see README). OAuth with PKCE, Gmail REST sync (initial and `history.list` incremental), on-demand older mail, offline cache, attachment download on open, error handling (rate limits, token refresh, expired history).

## Milestone 4 — AI infrastructure
Provider abstraction, an OpenAI-compatible client for Jan, Ollama, LM Studio and OpenRouter, and Foundation Models (macOS 26+). Manual model selection, connection testing, availability indicators, cloud consent flow.
**Testing note:** only Jan is installed locally. At the start of M4 the agent will pause and ask the user to start Jan with a model loaded.

## Milestones 5–9
See the brief. Each will get a section here when started.
