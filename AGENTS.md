# AGENTS.md — Working on SlateMail

Permanent instructions for anyone (human or AI agent) changing this repository.
Read this file, then `ARCHITECTURE.md`, `DESIGN.md` and `ROADMAP.md`, before you change code.

## What SlateMail is

A native macOS, local-first, AI-assisted email companion. It connects directly to the user's
email provider and adds an understanding layer (summaries, briefings, tasks, assistant).
It is **not** a web app in a WebView, and it has **no SlateMail backend**.

Guiding principle: *SlateMail must be genuinely useful without sending email content to a cloud AI provider.*

## Non-negotiable rules

1. **No fake functionality.** No placeholder buttons that do nothing, no simulated AI output,
   no hardcoded email content outside tests and previews. If a feature belongs to a later
   milestone, its control is disabled or absent and the UI says when it arrives.
2. **No silent failures.** Errors are typed, surfaced to the user where relevant, and never swallowed
   (`try?` is only allowed where failure is genuinely irrelevant, with a comment saying why).
3. **No state-changing action without approval.** Sending, archiving, deleting, moving mail and creating
   external events always need an explicit user confirmation. AI may only analyse and suggest.
4. **No silent cloud.** Email content never leaves the device for AI inference unless the user
   configured a cloud provider *and* consented to the disclosure shown. Never fall back to cloud automatically.
5. **No sensitive data in logs.** Use `os.Logger` with `privacy: .private` (the default) for anything
   derived from email, addresses, tokens or prompts. Never `print` email content.
6. **Secrets live in Keychain.** API keys, OAuth tokens and the database key never go into
   `UserDefaults`, files, or the repository. `Config/Secrets.xcconfig` is gitignored.
7. **No telemetry, analytics or tracking** of any kind.
8. **No unverified privacy claims.** UI copy may only state guarantees the code enforces.
9. **No custom cryptography.** Use SQLCipher, CryptoKit and Keychain Services.

## Project layout

```
SlateMail.xcodeproj        App target (folder-synchronised group: SlateMail/)
SlateMail/                 App target sources: App/ (composition, scenes, commands) and Features/
Packages/SlateMailKit/     Local Swift package: every platform-independent and reusable module
  Sources/SlateMailDomain        Pure value types and protocols. No UI, no I/O.
  Sources/SlateMailDesignSystem  Design tokens and reusable SwiftUI components.
  Sources/SlateMailSettings      Preference storage and system integration services.
  Sources/SlateMailSecurity      Keychain, database key, encrypted file storage.
  Sources/SlateMailPersistence   Encrypted GRDB/SQLCipher database, migrations, stores.
  Sources/SlateMailEmail         MailProvider protocol, MIME helpers, sync engine, attachments, safe HTML.
  Sources/SlateMailGmail         Gmail REST provider and Google OAuth (PKCE).
  Sources/SlateMailAI            AI providers, router and cloud consent, context builder, structured output.
  Tests/                         Unit tests (swift-testing)
Config/                    SlateMail.xcconfig + Info.plist additions; gitignored Secrets.xcconfig holds the OAuth client ID
Packages/GRDB/             Vendored GRDB configured for SQLCipher. Never edit by hand; regenerate with Scripts/vendor-grdb.sh
Scripts/                   Maintenance scripts
```

Database rules: never edit a shipped migration; add a new numbered one. Every AI-derived table records provider, model
and (where relevant) locality, and must be added to `Schema.aiDerivedTables` so "Delete AI-Generated Data" covers it.

New modules (Persistence, Security, Email, AI, provider integrations) are added to `SlateMailKit`
in the milestone that needs them, never before. Do not create empty folders or speculative abstractions.

## Conventions

- Swift 6 language mode, strict concurrency. The app target defaults to `MainActor` isolation.
  Package modules annotate UI and observable types with `@MainActor` explicitly.
- Minimum deployment: **macOS 15.0**. APIs that need macOS 26 (e.g. Foundation Models) must be
  wrapped in `if #available(macOS 26, *)` and degrade gracefully.
- SwiftUI first. Drop to AppKit only for things SwiftUI cannot do (e.g. `NSApp.appearance`).
- Observation (`@Observable`) for view models. Dependencies are injected through initialisers
  and the `AppEnvironment` container, never reached through singletons in feature code.
- Feature folders own their views and view models. Features never import each other; shared
  UI goes in `SlateMailDesignSystem`, shared types in `SlateMailDomain`.
- All colours, spacing, radii and typography come from design tokens (`SlateMailDesignSystem`).
  No literal colours or magic numbers in feature views.
- Every new view needs: loading, empty and error states where applicable, accessibility labels
  for icon-only controls, and keyboard access.
- AI-generated content is always rendered through `AIContentBlock` (or another component that
  carries AI attribution) so it is never confused with original email content.
- Tests use `swift-testing` (`import Testing`). Fixtures live in tests or behind `#if DEBUG` preview helpers.
- Previews and the DEBUG-only `-SlateMailPreviewFixtures YES` launch argument are the only places
  fixture data may appear in the running app, and it must be visibly labelled as preview data.

## Building and testing

```bash
xcodebuild -project SlateMail.xcodeproj -scheme SlateMail -destination 'platform=macOS' build
swift test --package-path Packages/SlateMailKit --disable-keychain   # --disable-keychain: SwiftPM credential lookup only
```

## Working method

Work milestone by milestone (see `ROADMAP.md`). For each milestone: state the objective, inspect
existing code, identify risks, implement, build, test, update the docs, and report what is done and
what is not. Never mark a milestone complete until its functionality is implemented and tested.
Explain trade-offs before making decisions with significant consequences.
