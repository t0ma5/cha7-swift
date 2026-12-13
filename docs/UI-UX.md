# UI/UX — the native app review and the "glass" proposal

This document is a review of the interface of the native macOS app: where
it stands today, what it shares with what the web draws and what it does
not, and what can be done so that the app feels like a Mac app and not a
page wrapped in a window.

The native app and the web client have the **same features** (part 1 makes
that clear). What it does not have yet is the **shape**: the skeleton is
Mac, but every panel, every border, every button and every paragraph are
the web's CSS ported by hand.

The deliberate difference with the web (the old school emoji, no images)
stays: this document is only about how it is drawn.

## 1. The 1:1 of the features: where it stands

The work list of this repository is [`docs/ROADMAP.md`](ROADMAP.md).
That list goes through, one by one, everything the web has, with the web
file where each thing lives. With the admin panel and the invitation card
closed, **the list is left with a single open line**:

    - [ ] Push notifications. — NOT DONE, ON PURPOSE.

In other words: no web feature is missing from the native app. The ones
that are absent, and why, are the ones in part 6 of this document (the
push notifications, which are the user's decision; the browser passkey,
which needs a provisioning profile of the user's own; and the pieces that
belong to the browser and not to the app).

The "Where the 1:1 stands" table in [`README.md`](../README.md) is the
summary of that list, with the app file in every row.

## 2. What you see today: the diagnosis

### 2.1 The shape of the window is already Mac

The app uses what a Mac app uses: `NavigationSplitView` with the chat list
on the left and the open chat on the right (`Cha7App.swift:160`), a real
toolbar (the group, contact and settings buttons live in the toolbar, not
in a drawn header), `⌘,` for settings, `⌘N` and `⌘⇧G`, sheets for modal
tasks and a `WindowGroup` for a normal window.

That is half the job done. The problem is that everything **inside** that
shape comes from the web.

### 2.2 The content is the web's CSS, ported by hand

- The card is the web's `.panel`: opaque fill, 1 px border and a radius
  of 8 (`Theme.swift:328`, `Cha7Card`).
- The field is the web's `input`: a flat rectangle with its own border
  (`Theme.swift:455`, `Cha7Field`), drawn by hand because "macOS draws
  its own rounded border" (and the web does not).
- The button is the web's `button`: brand green, radius of 8, 40 px tall
  (`Theme.swift:406`).
- The note is the web's `.note`: a paragraph with its own box and its own
  tint (`Theme.swift:342`).
- The switch is drawn by hand (`Theme.swift:522`, `Cha7Switch`).

Each of those five blocks is a rule of the web reimplemented in SwiftUI.
They work, but the result looks like the web: borders everywhere, flat
surfaces, no depth.

### 2.3 There is not a single material in the whole app

`NSVisualEffectView`, `.material`, `visualEffect`: **0 occurrences** in
`Sources/`. The window has no transparent background and does not let the
desktop show through. On macOS that is what you notice most: a Mac app
"vibrates" with the desktop underneath (Finder, Mail, Notes, Xcode), and
cha7 does not vibrate with anything.

### 2.4 Color: one palette, always dark

The app forces the dark appearance in two places (`Cha7App.swift:24` and
`Cha7App.swift:75`), because the web only has a dark mode. The palette
has both variants (`Cha7Palette.dynamic`) and the snapshots can be
requested in light (`--appearance=light`), but the app is never seen in
light.

Glass without a background (vibrancy) is half of its charm in light mode,
and in dark mode the material gets dirty easily. Forcing dark is exactly
the opposite of what a "glass" look asks for.

### 2.5 Typography: the web's, not the system's

The app registers **Inter Variable** at startup (`Theme.swift:29`) and
every font goes through `Cha7Type`, which scales by the text size
setting. Inter is the web's font; on a Mac, the system font (SF) is the
one that gives the right metrics, weights and rendering, and there is
nothing to register.

### 2.6 The icons: the web's

The 86 icons are the Font Awesome ones, read from `web/src/lib/fa.ts`
and generated in `FA.swift`. The decision is made and documented (the
app draws what the web draws), and for the brand identity it is the right
one. But a gear, a `+`, a trash can, an arrow and a recording dot all
have an SF Symbols equivalent, and the system draws them with the shadow
and the weight that match each size and each appearance (light and dark).

### 2.7 The text: about 16,000 characters of prose

347 literal strings in the views, about 16,000 characters. And 20
explanatory paragraphs in the Settings window alone
(`SettingsView.swift`), each one under its own row.

The repo rule is "the web's words, verbatim", and that is why they are
all there. But that rule is meant for what the other side **sees** (the
messages, the safety numbers, the system lines), and it has been extended
to what the user **reads on their own screen**. In a browser, an
explanatory paragraph under a toggle is acceptable (the page is long and
the text is there to be read). In a Mac app, that same paragraph is
noise: the system already has a place for the "why": the tooltip
(`.help()`) and the help.

### 2.8 The chat list and the composer

The chat list is a `ScrollView` with a `LazyVStack` inside
(`ChatListView.swift:355`), not a `List`. On macOS, a `List` gives you
selection, keyboard focus, row reordering, section separation and the
"inset" look when the mouse passes over, for free. The composer is a
field drawn by hand on an opaque background, with the send button next to
it: on macOS the composer is usually a translucent capsule stuck to the
bottom, with the field on top.

### 2.9 The settings are a sheet

On macOS, the settings are a **window of their own** (`⌘,` and the app
menu), with a grouped-list style on the left. Here the settings are a
sheet (`SettingsView.swift:1275`) with a column of cards you have to
scroll through by dragging. And the admin panel, which is also a sheet,
is a sheet **of** the sheet.

## 3. The proposal: macOS "glass"

### 3.1 What "glass" is and what it is not

On macOS, "glass" (vibrancy) is one single thing: **a semi-transparent
material that lets you see what is behind it**, and that the system adapts
to the screen light, the appearance and the background content. It is not
"making everything transparent": it is letting the light and the shapes
of what is underneath come through, with the text on top always legible.

The rules of good glass:

1. **The background vibrates, the content does not.** The window
   background and the list background vibrate; the text, the fields and
   the bubbles do not.
2. **The border is a shadow, not a line.** A translucent surface
   separates from the background with a soft shadow and a 0.5 px
   hairline, not with an opaque 1 px border.
3. **The radius is the system's** (10-14 on the large surfaces, 6-8 on the
   small ones), and the large surfaces have larger corners.
4. **Contrast is always respected.** The material must never leave the
   text unreadable: that is why macOS uses a "vibrancy blending" with a
   subtle veil on top.

### 3.2 The materials (the window background)

The background change, with the window background material:

    struct GlassBackground: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .underWindowBackground
            view.blendingMode = .behindWindow
            view.state = .active
            return view
        }
        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }

And the chat list with the sidebar material, the classic Finder look:

    ChatListView()
        .background(.ultraThinMaterial)   // or NSVisualEffectView with .sidebar

The open chat, on the other hand, does **not** vibrate: the bubbles have
to contrast against whatever goes by underneath, and the log background
stays opaque (or nearly so). It is the same rule as Mail and Notes: the
list vibrates, the document does not.

### 3.3 Depth and borders

- `Cha7Card` stops filling with opaque `Cha7Palette.panel` and moves to
  a translucent material (`ThinMaterial` or an `NSVisualEffectView`
  with `.hudWindow`), with a soft shadow (`.shadow(color: .black.opacity(0.18),
  radius: 12, y: 4)`) and no 1 px border.
- The settings cards become system "group boxes": a `GroupBox` with the
  title in capitals and the row inside.
- The separators between rows become `Divider()`, with the color the
  system gives them (not a 1 px rectangle).

### 3.4 The system controls

This is where it jumps from "it looks like a page" to "it is an app":

| Today (drawn by hand) | Proposal (the system) |
|---|---|
| `Cha7ButtonLabel` (flat green) | `.buttonStyle(.borderedProminent)` / `.bordered` |
| `Cha7Field` (rectangle with a border) | `.textFieldStyle(.roundedBorder)` |
| `Cha7Switch` (drawn) | `Toggle(...).toggleStyle(.switch)` (the admin one already is) |
| Three buttons in a row (auto-download, size, timer) | `Picker(...).pickerStyle(.segmented)` |
| `row(titulo) { valor }` by hand | `LabeledContent("Titulo") { valor }` |
| Number rows in the admin panel | `TextField` with `.number` and a `Stepper` next to it |

### 3.5 Typography and color

- Stop registering Inter and use the system font: `Font.system` with the
  same weights, and keep the `Cha7Type` scale (the user's text size
  still applies the same way).
- Stop forcing the dark appearance: remove `NSAppearance(named:
  .darkAqua)` and `.preferredColorScheme(.dark)`, and let the system
  decide. The two-variant palette is already there (`Cha7Palette`).
- Use the system semantic colors (`Color.primary`, `.secondary`,
  `Color(nsColor: .controlBackgroundColor)`) for what is structure, and
  keep the brand green for what is identity and accent.

### 3.6 The icons

- SF Symbols for what is interface: gear, plus, trash, share, camera,
  chevron, clock, lock, arrow.
- The brand icons (the logo, the Nearby one, the P2P one) stay with Font
  Awesome, which is where the identity lives.
- The current `FaIcon` draws a path with its own size; with SF Symbols
  the system handles the scaling, the weight and the light/dark mode.

### 3.7 The windows, where it makes sense

- **Settings**: a window of its own (`Settings` scene), with the macOS
  grouped list on the left and the panel on the right. It is the biggest
  change on the list and the one that makes the app most "Mac".
- **Admin**: a window of its own, not a sheet of a sheet (today there are
  two levels of sheets: the settings one and, inside it, the panel one).
- **Devices**: same, a window of its own.
- **What stays a sheet**: what really is modal (add contact, the photo
  editor, the safety code, the Nearby one).

## 4. Less text: the rule

### 4.1 The pattern

Three levels, and each thing in its own:

1. **What you see**: the name of the thing and its value. "Notifications",
   "On". Nothing more.
2. **The tooltip** (`.help()`): the why, in one line. The system draws it
   when the mouse stops over the control, or with the keyboard.
3. **The footer of the window**: the two or three rules you have to read
   at some point (that the PIN is not stored, that the local database is
   not encrypted, that an invitation token does not leave this app). In
   the web they sit next to every row; on macOS, at the end of the
   window, they are read once and stay out of the way.

What is **never** hidden: the security notices (the PIN is not stored, the
local database is not encrypted), the errors of an action (what the server
just said) and the state of something happening right now (uploading,
failing).

### 4.2 The twenty settings paragraphs, one by one

| The text today | What you see | Where the why goes |
|---|---|---|
| "Every device of this account holds every message, sealed to its own key. A device can be forgotten here, and a new one can be brought in with a link and its code." | "Devices" + "Manage…" | button tooltip |
| "The settings of the server, the members of this account and the invites nobody has used yet. Only the admin's account has this." | "Admin" + "Manage…" | button tooltip |
| "Shared only with your contacts, end-to-end encrypted, like a message; the server never sees it." | (nothing) | photo button tooltip |
| "The name is what other people see, on their screen. It is kept to 32 characters with no line breaks and it travels inside every message, so a name the protocol cannot say is refused here rather than in someone's chat." | "Name" + field | field tooltip; the error, on save |
| "Works while cha7 is open (also minimized). When the app is fully closed, nothing arrives until you open it. Text preview is off by default." | "Notifications" + switch | tooltip |
| "On: photos in chats stay blurred until you tap one, so nobody sees them over your shoulder. Kept on this device." | "Blur photos" + switch | tooltip |
| "Off: contacts see your messages as delivered, never as read, and you don't see when they read yours either. Kept on this device." | "Read receipts" + switch | tooltip |
| "Off: group members see your messages as delivered, not as read, and you don't see when they read yours. Saves requests on the server. Kept on this device." | "Read receipts (groups)" + switch | tooltip |
| "On: every call goes through a relay (TURN), so contacts never see your IP address. A direct call is quicker and the relay is metered by the gigabyte. Kept on this device." | "Relay only" + switch | tooltip |
| "On: while cha7 is in the background, the system keeps no picture of its chats. Kept on this device." | "Hide in the app switcher" + switch | tooltip |
| "On: the chat list shows names, 'New message' and unread counts only: no text, no 'Photo', no file names. Kept on this device." | "Hide previews" + switch | tooltip |
| "The size of text in the whole app. Kept on this device." | "Text size" | (already visible: three buttons) |
| "Files that wait show their size; tap to load them. Useful on a metered connection: a Mac should not be made to pull a 20 MB video without being asked. A waiting file stays on the server as long as the server keeps it, and then it is gone." | "Auto-download" | tooltip |
| "New chats start with this timer. The messages of a chat with a timer are deleted by every device that holds them, one hour, one day or one week after they were sent. Chats that already exist keep the timer they have. Kept on this device." | "Default timer" | tooltip |
| "The web client never asks for this: a page is served from the server it talks to. cha7 starts again before a new address is used — the connection signs its proof over the address, so a new one is another server and not a redirect." | "Server" + field | field tooltip |
| "The chats go with the keys: every message on disk was sealed to this device, so without its key the chat can never be opened again. The server is told too (the 'unlink' frame), and from then on it stops keeping messages for a forgotten device." | "Forget this device" | tooltip + footer (it is an action that cannot be undone) |
| "With the lock on, cha7 asks for a PIN when it is opened — and when it is in the background for as long as you choose. The PIN is not stored: only its proof, derived the same way the web client derives it." | "App lock" + switch | tooltip + footer (the PIN is not stored) |
| "Your account exists only on this device. If cha7 data is cleared or the Mac is lost, a backup is the only way back. Save one, ideally both: a passkey in your Keychain, and a file. Nobody can recover it." | "Backup" | window footer (this has to be read) |

### 4.3 The other places with too much text

- The chat header says the same thing twice: the name and the line below
  it ("encrypted", "3 members · encrypted"). With glass, the subline can
  drop to a lighter 11 px line, and in a one-to-one chat it can go away
  (the lock is already in place).
- The chat status lines (P2P, calls, sync) repeat the long sentence from
  the web. In the chat, those lines are a brief "toast" or a small line
  with the icon next to it.
- The "no chats" and "no messages" can be just the icon and one word
  ("No chats", "Say hi").

## 5. The plan, step by step

Each step is a commit, and each one can be seen in the snapshots
(`swift run Cha7App --snapshot=...`). None of them touches the protocol,
the wire format, or a single word of what the other side sees.

| # | Step | What it touches | Effort | Risk |
|---|---|---|---|---|
| 1 | The background vibrates | `Theme.swift`, `Cha7App.swift` | low | low: painting only |
| 2 | Typography and color | `Theme.swift`, remove the forced appearance | medium | medium: changes the look of everything |
| 3 | The system controls | `Theme.swift`, `Cha7Field`, `Cha7Switch`, `Cha7ButtonLabel` | medium | medium: the text tests |
| 4 | Less text | `SettingsView.swift` and the other 19 paragraphs | low | low |
| 5 | The list and the composer | `ChatListView.swift`, `Composer.swift` | medium | medium: focus and the keyboard |
| 6 | The settings as a window | `Cha7App.swift`, `SettingsView.swift` | high | high: the `⌘,` and the lifecycle |
| 7 | SF Symbols | `FAIcon.swift` and its uses | medium | low |
| 8 | Admin and devices as windows | `AdminView.swift`, `DevicesView.swift` | medium | low |

The order matters: steps 1, 3 and 4 are the ones you see the most and
touch the least. Step 6 is the one that takes the most work and changes
the usage the most; it is worth doing when the rest already looks like a
Mac app.

**Status.** The user decided to do the refactor. Done: 1 (the background
vibrates), 2 (the system typography and the semantic color), 3 (the system
controls), 4 (less text), 5 (the list as a `List` and the composer as a
capsule) and 7 (the interface icons are the system's, SF Symbols; the
brand ones stay with Font Awesome). Missing: 6 (the settings as a window
of their own) and 8 (admin and devices as windows), the two that touch
the app's lifecycle the most.

### How it is checked

- The snapshots: `swift run Cha7App --snapshot=/tmp/cha7` (and with
  `--appearance=light`), which are 35 now and are drawn by the real
  window.
- `swift test`: 1001 cases, and the ones that look at the interface
  texts are in `Tests/Cha7AppTests` (`FAIconTests`, `SoloTests`).
- The signed app: `./make-app.sh` and open `build/cha7.app`.

## 6. What is left alone

1. **The old school emoji**: it is still the only difference with the
   web, and it is deliberate.
2. **What the other side sees**: the messages, the system lines, the
   safety numbers and the names that travel on the wire. The app texts
   shown inside a conversation (the "X joined", "has been added to a
   group" lines) are part of the presentation protocol: they can be
   shortened, but not change their meaning.
3. **The protocol and the storage**: none of this touches `Cha7Core`.
4. **Push notifications**: they are still not there, by the user's
   decision.

## 7. What remains of the decision

This was a proposal; the user accepted it and it is being carried out
through the steps above. Changing the look of the app is a deliberate
departure from the web (the emoji already is one), so the deviation is
written down and documented in **[docs/PARITY.md](PARITY.md)**: the
interface icons are the system's, and the rest of what the other side
sees (the messages, the safety numbers, the names) does not change.

Related documents: [README.md](../README.md), [docs/PARITY.md](PARITY.md),
[docs/ROADMAP.md](ROADMAP.md), [LICENSE](../LICENSE) and
[CONTRIBUTING.md](../CONTRIBUTING.md).
