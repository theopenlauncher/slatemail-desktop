# SlateMail

**Your inbox. Your AI. Your data. Your control.**

SlateMail is a native macOS email companion. It connects directly to your email account and adds an AI layer for understanding your mail: summaries, a morning briefing, tasks and follow-ups, and an assistant you can question. AI runs locally by default. SlateMail does not replace your email provider, and there is no SlateMail server or account.

> Status: early development. Milestones 1–3 are implemented: app shell, design system, encrypted local storage, and read-only Gmail sync. AI is not connected yet. See [ROADMAP.md](ROADMAP.md).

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
Packages/SlateMailKit/      Domain, DesignSystem, Settings, Security, Persistence, Email, Gmail modules plus tests
Config/                     Build settings (SlateMail.xcconfig, Info.plist additions); your Secrets.xcconfig goes here
Packages/GRDB/              Vendored GRDB.swift configured for SQLCipher (see VENDORED.md)
AGENTS.md                   Rules for contributors and coding agents
ARCHITECTURE.md             Layers, decisions, data model, sync, AI and security design
DESIGN.md                   Visual and interaction specification
ROADMAP.md                  Milestones and status
```

## Setting up Gmail

SlateMail signs in to Gmail with **your own** Google Cloud OAuth client. Nothing goes through a SlateMail server. These steps take about ten minutes and are needed once.

1. Go to <https://console.cloud.google.com/> and create a project (for example "SlateMail Personal").
2. **APIs & Services → Library**: search for **Gmail API** and click **Enable**.
3. **Google Auth Platform → Branding** (older consoles: *APIs & Services → OAuth consent screen*): enter an app name (e.g. "SlateMail") and your email as the support and developer contact.
4. **Audience**: choose **External** and leave the publishing status as **Testing**. Under **Test users**, add the Google address you'll connect.
   *Testing mode limits:* up to 100 test users and no Google verification needed, which suits personal use. But Google expires refresh tokens for Testing-mode apps after **7 days**, so SlateMail will ask you to reconnect about once a week. It tells you when this happens.
5. **Data Access → Add or remove scopes**: add `https://www.googleapis.com/auth/gmail.readonly` ("View your email messages and settings"). In this version SlateMail only reads mail. Later milestones that change mail (always with your approval) will need `gmail.modify` and a fresh sign-in.
6. **Clients → Create client** (older consoles: *Credentials → Create credentials → OAuth client ID*):
   - **Application type: iOS.** Google's guidance for native apps says: "For iOS and macOS apps the OAuth client ID application type must be configured as iOS." This type has no client secret. Its redirect is the reversed client ID (`com.googleusercontent.apps.<id>:/oauth2redirect`), which macOS's sign-in sheet (`ASWebAuthenticationSession`) captures directly. SlateMail protects the exchange with PKCE (S256).
   - **Bundle ID:** `xyz.elipseday.slatemail-desktop`. Leave App Store ID and Team ID empty.
   - Don't use the "Desktop app" type. It redirects to a local web server, which the App Sandbox would only allow with an extra incoming-network permission.
7. Copy the **Client ID** (it ends in `.apps.googleusercontent.com`) and create `Config/Secrets.xcconfig` in the repository (it is gitignored):
   ```
   GOOGLE_OAUTH_CLIENT_ID = 1234567890-abc.apps.googleusercontent.com
   ```
   `Config/SlateMail.xcconfig` includes this file and writes the value into the app's Info.plist (`GoogleOAuthClientID`) at build time. Rebuild after creating or changing it.
8. Run SlateMail, open **Settings → Accounts** (⌘,) and click **Connect…** next to Gmail. Sign in and allow access in the Google window. SlateMail then downloads the last 30 days of mail: recent messages in full, older ones as headers, with bodies loaded when you open them.

Your refresh token is stored only in your Keychain. **Disconnect…** revokes SlateMail's access at Google and deletes the mail, attachments and AI data cached for the account. You can also remove access at <https://myaccount.google.com/permissions>.

> If macOS asks for Keychain access after a rebuild, choose **Always Allow**. Ad-hoc ("Sign to Run Locally") builds change their code signature on each build. Setting a development team in Xcode stops the prompts. See ARCHITECTURE.md §7.

## Privacy

- No SlateMail servers, accounts, analytics or telemetry.
- AI is local by default (Jan, Ollama, LM Studio, Apple Foundation Models). Cloud AI (OpenRouter) is used only if you enable it and consent to a disclosure of what leaves your Mac.
- Your email provider still handles sign-in and sync, as with any mail app.
- Local data is stored in a SQLCipher-encrypted database whose key lives in your Keychain. It's excluded from Time Machine, and you can delete AI data or erase everything from Settings → Privacy.
