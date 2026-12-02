# SlateMail

**Your inbox. Your AI. Your data. Your control.**

SlateMail is a native macOS email companion. It connects directly to your email account and adds an AI layer for understanding your mail: summaries, a morning briefing, tasks and follow-ups, and an assistant you can question. AI runs locally by default. SlateMail does not replace your email provider, and there is no SlateMail server or account.

> Status: early development. Milestones 1–4 are implemented: app shell, design system, encrypted local storage, read-only Gmail sync, and AI provider setup (Jan, Ollama, LM Studio, Apple Foundation Models, OpenRouter). AI features that use your email arrive in Milestone 5. See [ROADMAP.md](ROADMAP.md).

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

A live test against a running Jan server is skipped unless you ask for it (start Jan's Local API Server first):

```bash
SLATEMAIL_LIVE_JAN=1 swift test --package-path Packages/SlateMailKit --disable-keychain --filter LiveJan
```

Optional: `SLATEMAIL_LIVE_JAN_MODEL` (defaults to the first model Jan lists), `SLATEMAIL_LIVE_JAN_URL`, `SLATEMAIL_LIVE_JAN_KEY`.

`--disable-keychain` only stops SwiftPM from looking up GitHub credentials when it downloads the SQLCipher binary. The Keychain tests still use the real Keychain.

## Project layout

```
SlateMail/                  App target: App/ (composition, scenes, menus) and Features/
Packages/SlateMailKit/      Domain, DesignSystem, Settings, Security, Persistence, Email, Gmail, AI modules plus tests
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
   - **Application type: iOS.** Google's guidance for native apps says: "For iOS and macOS apps the OAuth client ID application type must be configured as iOS." This type has no client secret. Its redirect is the reversed client ID (`com.googleusercontent.apps.<id>:/oauth2redirect`), which SlateMail registers as its URL scheme so your browser can hand the sign-in back to it. SlateMail protects the exchange with PKCE (S256).
   - **Bundle ID:** `xyz.elipseday.slatemail-desktop`. Leave App Store ID and Team ID empty.
   - Don't use the "Web application" type: Google rejects SlateMail's redirect with *"Custom scheme URIs are not allowed for 'WEB' client type"* (Error 400: invalid_request). If you see that, create an iOS client as described here and replace the ID in `Config/Secrets.xcconfig`.
   - Don't use the "Desktop app" type. It redirects to a local web server, which the App Sandbox would only allow with an extra incoming-network permission.
7. Copy the **Client ID** (it ends in `.apps.googleusercontent.com`) and create `Config/Secrets.xcconfig` in the repository (it is gitignored) with two lines: the client ID, and the same ID reversed (the part before `.apps.googleusercontent.com`, prefixed with `com.googleusercontent.apps.`):
   ```
   GOOGLE_OAUTH_CLIENT_ID = 1234567890-abc.apps.googleusercontent.com
   GOOGLE_OAUTH_REVERSED_CLIENT_ID = com.googleusercontent.apps.1234567890-abc
   ```
   `Config/SlateMail.xcconfig` includes this file. At build time it writes the client ID into the app's Info.plist (`GoogleOAuthClientID`) and registers the reversed ID as SlateMail's URL scheme. Rebuild after creating or changing it.
8. Run SlateMail, open **Settings → Accounts** (⌘,) and click **Connect…** next to Gmail. Google's sign-in opens as a tab in your default browser, so saved sign-ins and passkeys work. Sign in, allow access, and when the browser asks whether to open SlateMail, allow it. **Cancel** in Settings stops waiting if you close the tab instead.
   *Run SlateMail from Xcode or a normal folder, not a temporary directory: macOS won't route the browser's redirect to apps in temp folders.* After that, SlateMail downloads the last 30 days of mail: recent messages in full, older ones as headers, with bodies loaded when you open them.

Your refresh token is stored only in your Keychain. **Disconnect…** revokes SlateMail's access at Google and deletes the mail, attachments and AI data cached for the account. You can also remove access at <https://myaccount.google.com/permissions>.

> If macOS asks for Keychain access after a rebuild, choose **Always Allow**. Ad-hoc ("Sign to Run Locally") builds change their code signature on each build. Setting a development team in Xcode stops the prompts. See ARCHITECTURE.md §7.

## Setting up AI

Open **Settings → AI** (⌘,). Click a provider to expand it, choose a model, click **Test Connection**, then **Use …**. SlateMail only uses the provider and model you pick, and never switches on its own.

- **Jan** (default `http://127.0.0.1:1337/v1`): download a model in Jan's Hub, then in Jan open **Settings → Local API Server** and click **Start Server**. Loading a model in Jan doesn't start this server. If you set an API key there, enter the same key in SlateMail.
- **Ollama** (`http://127.0.0.1:11434/v1`): start Ollama and pull a model (`ollama pull llama3.2`).
- **LM Studio** (`http://127.0.0.1:1234/v1`): load a model and start the server in the Developer tab.
- **Apple Foundation Models**: macOS 26 with Apple Intelligence turned on.
- **OpenRouter** (cloud): paste an API key from <https://openrouter.ai/keys> (stored only in your Keychain), choose a model, review who can run it, and accept the disclosure. SlateMail asks OpenRouter to avoid providers that collect data, and optionally to use only zero-data-retention endpoints.

On-device providers must use an address on this Mac (127.0.0.1, localhost or ::1).

## Privacy

- No SlateMail servers, accounts, analytics or telemetry.
- AI is local by default (Jan, Ollama, LM Studio, Apple Foundation Models). Cloud AI (OpenRouter) is used only if you enable it and consent to a disclosure of what leaves your Mac.
- Your email provider still handles sign-in and sync, as with any mail app.
- Local data is stored in a SQLCipher-encrypted database whose key lives in your Keychain. It's excluded from Time Machine, and you can delete AI data or erase everything from Settings → Privacy.
