# SlateMail Design Specification

SlateMail should feel like an app Apple shipped alongside Mail: quiet, precise, fast. It is not an "AI dashboard".
If a screen would look at home in a SaaS marketing site, it is wrong.

## 1. Principles

1. **Native before novel.** Use system controls, materials, sidebar, toolbar, Settings window,
   menus, context menus and keyboard shortcuts. Customise only where it improves clarity.
2. **Content is the interface.** Email and the user's work come first. Chrome stays quiet.
3. **AI is labelled, never disguised.** Anything a model wrote carries attribution (model and
   local or cloud) and a distinct but subtle treatment. Original email content never gets that treatment.
4. **Honest states.** Every view has designed loading, empty, error and offline states. An empty
   state says why it is empty and offers the one real next step.
5. **Restraint.** No gradients, glows, sparkles or decorative AI art. One accent colour, used sparingly.

## 2. Appearance

- Dark-first: the default preference is **Dark**. Users can choose System, Light or Dark (Settings → General).
  The choice is applied app-wide through `NSApp.appearance`, so menus, sheets and Settings follow it.
- Both appearances are first-class. Every token has a light and a dark value.

### Colour tokens (`SlateColor`)

| Token | Dark | Light | Use |
|---|---|---|---|
| `canvas` | #1B1B1D | #FFFFFF | Reading pane, dashboards |
| `surface` | #212124 | #F7F7F8 | Message list background |
| `surfaceRaised` | #2A2A2E | #FFFFFF | Grouped rows, popovers built in SwiftUI |
| `separator` | white 8% | black 9% | Hairlines |
| `textPrimary` / `textSecondary` / `textTertiary` | system label colours | system label colours | Text |
| `accent` | #7C9BFF | #3D63DD | Selection tint, primary actions, unread dot |
| `aiTint` | #A59BFF @ 10% fill, #B7AEFF text | #5B4BD6 @ 7% fill, #4B3CC4 text | AI-generated content only |
| `success` / `warning` / `danger` | system green / orange / red | same | Status only |
| `local` | system green | system green | "On this Mac" indicators |
| `cloud` | system orange | system orange | "Sent to cloud" indicators |

The sidebar uses the system sidebar material and is never tinted. The accent colour lives in the
asset catalog (`AccentColor`) so system controls pick it up.

### Typography (`SlateFont`)

System font (SF Pro) via text styles so Dynamic Type and accessibility sizes work.

| Token | Style | Use |
|---|---|---|
| `largeTitle` | `.largeTitle` semibold | Briefing date header |
| `title` | `.title2` semibold | Screen titles inside content |
| `headline` | `.headline` | Sender in list rows, section headers |
| `body` | `.body` | Message body, assistant text |
| `subheadline` | `.subheadline` | Subject in rows |
| `caption` | `.caption` | Dates, metadata, attribution |
| `sectionLabel` | `.caption` semibold, uppercase-free, secondary | Group labels (Mail style, not shouty) |

### Spacing (`SlateSpacing`) — 4-pt grid

`xxs 2 · xs 4 · s 8 · m 12 · l 16 · xl 24 · xxl 32 · xxxl 48`

Reading-pane content has a maximum line length of about 72 characters (`SlateLayout.readableWidth` = 680 pt).

### Radius (`SlateRadius`)

`small 4` (badges) · `medium 8` (AI blocks, inline panels) · `large 12` (rare: sheets built in SwiftUI).
Do not round every list or wrap content in cards. Lists are plain, edge-to-edge, with hairline separators like Mail.

### Motion

System defaults. Use the `.snappy` spring for selection and expansion, and opacity crossfades for
content swaps. Honour *Reduce Motion*: no movement-based transitions when it is on.

## 3. Window and navigation

```
┌────────────┬────────────────────┬──────────────────────────────┬───────────┐
│ Sidebar    │ Message list       │ Reading pane                 │ Assistant │
│ (material) │ (surface)          │ (canvas)                     │ inspector │
│            │                    │                              │ (toggle)  │
│ Briefing   │ Sender     10:42   │ Subject                      │           │
│ ─ Mail ─   │ Subject            │ From · To · Date             │           │
│ Inbox      │ Snippet…           │ ┌ AI summary (aiTint) ─────┐ │           │
│ Important  │────────────────────│ └──────────────────────────┘ │           │
│ Newsletters│                    │ Original message body…       │           │
│ ─ Work ─   │                    │                              │           │
│ Tasks      │                    │                              │           │
│ Follow-ups │                    │                              │           │
│ Assistant  │                    │                              │           │
│ ─────────  │                    │                              │           │
│ ● Not conn.│                    │                              │           │
└────────────┴────────────────────┴──────────────────────────────┴───────────┘
```

- `NavigationSplitView`. Mail destinations (Inbox, Important, Newsletters) use three columns.
  Briefing, Tasks, Follow-ups and Assistant use two columns (sidebar + detail).
- Sidebar groups: *(top)* Briefing · **Mail**: Inbox, Important, Newsletters · **Organise**: Tasks,
  Follow-ups · **Assistant**. The footer shows the account and sync status, as Mail's activity area does.
- **Settings** is not a sidebar item. It is the standard macOS Settings window (⌘,), which matches
  platform convention. *Deviation from the brief, deliberately.*
- The **Assistant quick panel** is a trailing `inspector` available on every screen (⌥⌘A / toolbar
  button). The full **Assistant** destination is a dedicated conversation view.
- Minimum window 900×560. Below about 1100 pt wide, the list column narrows to its minimum before the sidebar
  collapses. The sidebar can always be toggled (⌃⌘S).

## 4. Keyboard

| Shortcut | Action |
|---|---|
| ⌘1 … ⌘7 | Briefing, Inbox, Important, Newsletters, Tasks, Follow-ups, Assistant |
| ⌥⌘A | Toggle Assistant panel |
| ⌃⌘S | Toggle sidebar (system) |
| ⌘, | Settings |
| ↑/↓ | Move selection in lists (native) |
| ⇧⌘N | Get new mail (Mailbox menu, and the toolbar button in mailboxes) |
| ⌘F | Search mail stored on this Mac (Edit → Find in Mail…) |

Every action reachable by mouse is reachable by keyboard. Shortcuts are listed in the menu bar menus.

## 5. Components (`SlateMailDesignSystem`)

| Component | Purpose |
|---|---|
| `SlateEmptyState` | Wraps `ContentUnavailableView`: symbol, title, explanation, optional single action. |
| `SlateErrorState` | Like the empty state, with a retry action and error detail disclosure. |
| `MessageRow` | Mail-style list row: unread dot, sender, date, subject, two-line snippet, attachment and flag glyphs. |
| `AIContentBlock` | Container for AI output: `aiTint` fill, `sparkles`-free header "Summary", attribution footer (model · On this Mac / Cloud). |
| `AIAttribution` | "Generated by {model} · On this Mac" caption with the locality glyph. |
| `LocalityBadge` | Small capsule: "On this Mac" (green lock) or "Cloud" (orange cloud). |
| `SectionHeader` | Briefing and dashboard section label with optional count and trailing accessory. |
| `MilestoneNotice` | In-context explanation that a capability arrives in a later milestone. Used instead of disabled controls. |
| `KeyValueRow` | Settings and Privacy rows: label, value, optional status glyph. |
| `PreviewDataBanner` | DEBUG-only strip shown when fixture data is loaded. |

## 6. Screens

### Briefing
A reading-first dashboard on `canvas`, not a card grid. It has a large date header, then a one-paragraph
overview (`AIContentBlock`), then sections as plain lists: *Needs your reply*, *Important*, *Deadlines*,
*Meetings & events*, *Updates & newsletters*. Each item is a row that opens the source email.
Header accessories: last generated time, model, locality badge, *Regenerate*.
Empty state (no account): "Connect an account to get your first briefing" plus an *Open Account Settings* button.

### Inbox / Important / Newsletters
Message list plus reading pane. The reading pane shows the header block, an optional AI summary block (collapsed
to two lines and expandable), then the original body. With nothing selected it shows "No Message Selected".
Important and Newsletters are filtered lists with the same layout. Newsletters adds a digest block at the top of the list
(from M5). Until AI classification lands, Important is Gmail's IMPORTANT label and Newsletters is Gmail's Promotions and
Updates categories.

Mailbox states: *no account* (empty state linking to Settings → Accounts), *first download* (spinner with "Downloading
your recent mail…"), *empty* (says what range is synced, offers "Load Older Mail"), *search results* (labelled as all mail
on this Mac), *load error* (`SlateErrorState` with retry). A slim status strip above the list appears only when something
needs attention: offline, sync failed, or sign-in expired (with *Reconnect…*). A "Load Older Messages" row ends the list.

Reading pane (M3): header (subject, sender, To/Cc, date), then notices (parse problems, collapsible details;
"Remote images are blocked" with *Load Remote Images*), attachment chips (open in Quick Look; downloaded on first open),
a divider, then the body. HTML bodies render in a locked-down web view on a white page, because email HTML assumes a
light background. Plain-text bodies use `SlateFont.body` at the readable width. Messages stored as headers only show
"Downloading message…" and fetch their body when opened.

### Tasks / Follow-ups
Plain grouped lists (Today, This week, Later, No date). Each row has a checkbox, title, due date and source
email link. Extracted items show an "Extracted" tag until the user reviews them. Follow-ups show
the contact, days waiting and a suggested nudge (AI-labelled).

### Assistant
A conversation transcript on `canvas`, with the composer pinned at the bottom. Assistant answers are AI-labelled, and
each cited email appears as a compact source chip that opens the message. The header shows the active
provider, model and locality. With no provider configured, the empty state links to Settings → AI.

### Settings (window, tabs)
General · Accounts · AI · Briefing · Privacy, using `Form` with `.grouped` style, which is native.
The Privacy tab states what is enforced, in plain sentences, derived from real state.

## 7. Accessibility

- All icon-only buttons have labels. Rows combine their children into one VoiceOver element with a
  meaningful label ("Unread. From Alex. Subject …").
- Colour is never the only signal (unread = dot + bold sender, locality = glyph + text).
- Text uses Dynamic Type styles. Layouts tolerate larger sizes without truncating critical info.
- Contrast: text tokens meet WCAG AA against their surfaces in both appearances.
