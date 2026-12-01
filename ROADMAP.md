# SlateMail Roadmap

A milestone is complete only when its functionality is implemented, built and tested.

| # | Milestone | Status |
|---|---|---|
| 1 | Foundation and design | **Implemented, awaiting review** |
| 2 | Local storage and security | Not started |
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
- No visual check by the agent yet: screenshotting the running app was blocked by missing macOS permissions. Layouts need a human visual review.
- No app-level UI tests yet. These come in M9.
- The app icon is still the template's empty icon.
- Settings is a window, not a sidebar item. This is a deliberate deviation from the brief, explained in DESIGN.md §3.

## Milestone 2 — Local storage and security (next)
GRDB + SQLCipher integration (verify the SPM packaging route first), key generation and Keychain storage, initial schema and migrations (ARCHITECTURE.md §6), repositories, encrypted attachment store, "delete AI data" and "erase all local data", log-privacy audit.

## Milestone 3 — Gmail
Needs a Google Cloud OAuth client from the user (see README). OAuth with PKCE, Gmail REST sync (initial and `history.list` incremental), on-demand older mail, offline cache, attachment download on open, error handling (rate limits, token refresh, expired history).

## Milestone 4 — AI infrastructure
Provider abstraction, an OpenAI-compatible client for Jan, Ollama, LM Studio and OpenRouter, and Foundation Models (macOS 26+). Manual model selection, connection testing, availability indicators, cloud consent flow.
**Testing note:** only Jan is installed locally. At the start of M4 the agent will pause and ask the user to start Jan with a model loaded.

## Milestones 5–9
See the brief. Each will get a section here when started.
