# SlateMail

**Your inbox. Your AI. Your data. Your control.**

SlateMail is a native macOS email companion. It connects directly to your email account and adds an AI layer for understanding your mail: summaries, a morning briefing, tasks and follow-ups, and an assistant you can question. AI runs locally by default. SlateMail does not replace your email provider, and there is no SlateMail server or account.

> Status: early development. Milestones 1–2 (app shell, design system, encrypted local storage) are implemented. Email sync and AI are not connected yet. See [ROADMAP.md](ROADMAP.md).

## Requirements

- macOS 15 or later (Apple Foundation Models support requires macOS 26).
- Xcode 26 or later.

## Build and run

```bash
open SlateMail.xcodeproj        # then run the "SlateMail" scheme
```

or from the command line:

```bash
xcodebuild -project SlateMail.xcodeproj -scheme SlateMail -destination 'platform=macOS' build
```

### Reviewing layouts with preview data

Debug builds accept a launch argument that fills the UI with clearly labelled fixture data, so layouts can be reviewed before real sync exists:

```bash
open path/to/SlateMail.app --args -SlateMailPreviewFixtures YES
```

In Xcode: *Product → Scheme → Edit Scheme → Run → Arguments* → add `-SlateMailPreviewFixtures YES`. A yellow "Design preview data" banner is always shown in this mode. Release builds ignore the argument.

## Tests

```bash
swift test --package-path Packages/SlateMailKit --disable-keychain
```

`--disable-keychain` only stops SwiftPM from looking up GitHub credentials when it downloads the SQLCipher binary. The Keychain tests still use the real Keychain.

## Project layout

```
SlateMail/                  App target: App/ (composition, scenes, menus) and Features/
Packages/SlateMailKit/      Domain, DesignSystem, Settings, Security, Persistence modules plus tests
Packages/GRDB/              Vendored GRDB.swift configured for SQLCipher (see VENDORED.md)
AGENTS.md                   Rules for contributors and coding agents
ARCHITECTURE.md             Layers, decisions, data model, sync, AI and security design
DESIGN.md                   Visual and interaction specification
ROADMAP.md                  Milestones and status
```

## Setting up Gmail (needed from Milestone 3)

SlateMail signs in to Gmail with your own Google Cloud OAuth client. Nothing goes through a SlateMail server.

1. Go to <https://console.cloud.google.com/> and create a project (for example "SlateMail Personal").
2. **APIs & Services → Library**: enable the **Gmail API**.
3. **APIs & Services → OAuth consent screen**: choose **External**, fill in the app name and your email, and leave the publishing status as **Testing**. Add your own Google address under **Test users**. In Testing mode Google allows up to 100 test users without verifying restricted scopes, which suits personal use. Note that Google expires refresh tokens for apps in Testing mode after 7 days, so you will need to sign in again weekly until the app is verified.
4. **Scopes**: add `https://www.googleapis.com/auth/gmail.modify` (read, plus label changes and archiving that you approve) and `openid email`.
5. **Credentials → Create credentials → OAuth client ID**: application type **iOS**, which native macOS apps commonly use with PKCE and a custom-scheme redirect. Enter the bundle ID `xyz.elipseday.slatemail-desktop`. (Milestone 3 will confirm the exact client type and redirect against Google's current documentation before you create it. Hold off on this step if you'd rather wait.)
6. Copy the client ID and create `Config/Secrets.xcconfig` (gitignored):
   ```
   GOOGLE_OAUTH_CLIENT_ID = 1234567890-abc.apps.googleusercontent.com
   ```
   Milestone 3 will wire this file into the build.

## Privacy

- No SlateMail servers, accounts, analytics or telemetry.
- AI is local by default (Jan, Ollama, LM Studio, Apple Foundation Models). Cloud AI (OpenRouter) is used only if you enable it and consent to a disclosure of what leaves your Mac.
- Your email provider still handles sign-in and sync, as with any mail app.
- Local data is stored in a SQLCipher-encrypted database whose key lives in your Keychain. It's excluded from Time Machine, and you can delete AI data or erase everything from Settings → Privacy.
