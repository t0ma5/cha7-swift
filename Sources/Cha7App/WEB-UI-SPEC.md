# cha7 web UI — content spec for the native macOS app

What the **web client shows**, screen by screen: content, order, exact strings and the
rule that picks them. The native app must show the *same content* with native SwiftUI
widgets — copy, ordering and rules are binding; pixels, fonts and colours are not.

Sources: `web/src/App.svelte`, `web/src/components/{ChatList,ChatView,Home,MediaView,
MediaGallery,OnceView}.svelte`, `web/src/lib/{chats.svelte.ts,batch.ts,groups.ts,once.ts,
db.ts,text.ts,notify.ts}`, `web/src/app.css`, `shared/src/payload.ts`.

## 0. Shared conventions (used by every screen)

**`displayName(contact)`** — the only name rule, used everywhere:
`alias || name || pub.slice(0,6) + "…" + pub.slice(-4)`. So an unnamed contact shows
`6 chars…4 chars` of its public key with a real horizontal ellipsis (`…`), no spaces.

**Chat-list timestamp `when(ts)`** — `HH:mm` (24 h, `hourCycle: 'h23'`) for a message from
the same calendar day, otherwise `d MMM` (`toLocaleDateString({day:'numeric', month:'short'})`,
e.g. `5 Nov`). `0`/missing → empty string.

**In-chat timestamp `time(ts)`** — always `HH:mm`, 24-hour, no AM/PM. Same formatter is
used for the `edited` marker and for per-member receipt times (`clock(ts)`).

**Day separator `day(ts)`** — `Today`, `Yesterday`, otherwise
`toLocaleDateString({weekday:'short', day:'numeric', month:'short'})` plus the year only
when it is not the current year (e.g. `Fri, 21 Nov`, `Fri, 21 Nov 2025`).

**Text formatting** (`formatText`, message bodies and captions): the message text is
Markdown (CommonMark with the usual GitHub extras), drawn as a tree of **blocks** — a
paragraph, a heading (`#`), a list (ordered or not, with `- [ ]` / `- [x]` task boxes), a
quote (`>`), a code block (fenced, with its language), a table (`| a | b |`), a horizontal
rule — each holding **spans** (the runs of text, with `*bold*`, `_italic_`, `~strike~`,
`` `code` `` and the links). The chat's own rules, on purpose: every line break is a line
break, four spaces do not make a code block, a marker never spans a line break, `2*3*4` is
text, `>` needs a space after it, and a list item shows the number it was typed with.
`||spoilers||` are cha7's own. Bare URLs become links that open in a new window; a link
whose text is the address itself is shown as the address, and one whose text names
another site is shown as the address too, with the real host after it. **Images are never
loaded**: `![alt](address)` is drawn as a link. Copy/export uses the text **without**
markers (`plainText`). Mention spans in a group are highlighted, and "my" mentions get a
distinct style.

**App-wide strings** (`App.svelte`): `Loading…` while the identity loads; a storage failure
and a crash show `Something broke`. A pending group invite the user ignored shows a notice.

**Root chrome** (`Home.svelte`): brand line `cha7` with a `beta` tag; a status dot whose
label is the raw connection status (`connecting`, `online`, …); three icon buttons —
`Add contact`, `New group`, `Settings`. Document/tab title is `(N) cha7` when N unread, else
`cha7`.

---

## 1. CHAT LIST

Layout: a sticky search box, then the **Requests** section (if any), then the **Chats**
section. Both are the same row design.

**Search box** — placeholder and accessible name `Search chats`, with a search icon at its
left; while it is non-empty a clear button appears (accessible name `Clear search`) that
empties the field. Matching is case-insensitive over `displayName` **or** the row's last
message text; a group that is waiting for my answer is matched by its group name only (its
hidden last line does not match).

**A normal chat row, left to right:**

1. **Avatar** — for a group chat, the group icon. For a contact, the **first character of
   `displayName`, upper-cased**, else `?` when the name is empty. A blocked contact keeps
   the letter but gets the "blocked" styling (the panel's colour, the danger ink).
   Avatar colour is one of **eight** fixed tints (the logo's four — blue, red, green,
   yellow — then orange, purple, lime and teal), and it is by the **order the chats were
   added** (oldest first), so no two chats share a colour until there are more than
   eight. The order is stable while the list does not change; a removed chat shifts the
   ones added after it.
2. **Name** — `displayName(c)`.
3. **Preview line** — the first matching rule wins:
   - `c.status === 'blocked'` → literal `Blocked`
   - a call is live with this peer → `Is calling` (ringing) else `Call`
   - the last call ended missed → `Missed call`
   - an incoming P2P-chat request is open → `Wants a P2P chat`
   - a P2P chat with them is open → `P2P chat open`
   - there is a last message → `You: ` prefix (own last message) + the preview text
   - otherwise → `No messages yet`

   Preview text is `chatLine`: in a **group**, someone else's message is prefixed
   `Name: `; then `preview()`: `Message deleted` · `View once message` · `Photo` /
   `Photo: <caption>` · `Voice message` / `Audio: <fname>` · `File` / `File: <fname>` ·
   else the plain text with formatting markers stripped. The whole line is truncated to
   **120 characters**. A group system line shows `Group created`, `Member added`,
   `Member invited`, `Member joined`, `Member removed`, `Member left`, `Group renamed`,
   `New owner`.
4. **Meta (right side), top line** — optional `pin` icon (label `Pinned`), optional muted
   icon (label `Muted`), then `when(lastTs)`.
5. **Meta, bottom line** — a `@` badge with title/label `You were mentioned` when a muted
   group mentioned me; then the **unread count badge** (`c.unread`), hidden entirely when
   the chat is blocked, and drawn in the quieter "quiet" style when the chat is muted.

**Order** — `sorted`: exclude requests, exclude chats with a pending `group.invite`, sort
`pinned` first, then `lastTs` newest first.

**Empty states**
- Filter matches nothing: `No chats match “{filter}”.` (curly quotes, the trimmed filter;
  shown only when there are no chats to show at all).
- Nothing at all (and no requests): `No chats yet. Tap **Add** and paste a friend's contact
  link, or share yours from **Settings**.` — `Add` and `Settings` are emphasised, and they
  are the real names of the header buttons.

---

## 2. REQUEST LIST

A request is **a chat row in a section above the chats**, not a different widget.

**Which chats appear there** — `status === 'request'` (a stranger messaged me) **or** the
chat carries a pending `group.invite`. Order: newest first by `group.invite.at ?? lastTs`.
The `Requests` heading only appears when there is at least one; the `Chats` heading only
appears above the second section (it is skipped when there are no requests).

**A 1:1 request row differs from a chat row:**
- Avatar is the literal character `?` with the "request" styling — never a letter, and no
  tint.
- Name: `displayName(c)` (usually the key fragment, since they are not in contacts yet).
- Preview: the raw `c.lastText`, with **no** `You:` prefix and no call/P2P substitution.
- Timestamp: `when(c.lastTs)`.
- Badge: plain unread count. No pin/mute/mention icons are drawn in this section.
- **There are no Accept/Block buttons in the list** — the row just opens the chat. The
  accept/block controls live in the chat header area, as a note over the message list:
  `Not in your contacts.` with buttons **`Accept`** and **`Block`** (`Block` is the
  destructive-styled one). Once blocked the note becomes `Blocked. Their messages are
  dropped.` with **`Unblock`**.

**A group-invite row differs again:**
- Avatar: the group icon, request styling.
- Name: the **invited group's name** from the signed invite (`group.invite.state.name`),
  not a contact name.
- Preview line, entirely in the "You:" muted style: `<Who> added you`, plus ` back` when
  `group.out !== 'invited'` (I was a member before and was added again).
- Timestamp: `when(group.invite.at)`.
- Badge is the **hard-coded literal `1`**, not a count.
- Nothing of the group's messages or member list is shown until I answer. Answering happens
  in the chat, on a banner over the log: `{Who} added you{ back} to {Group}` with **`Join`**
  and **`Ignore`**.

---

## 3. MESSAGE BUBBLE

Everything a row shows, top to bottom. A row is `out` (mine, right-aligned) or theirs (left).

**Group system lines** are not bubbles: a centred line of text from `sysText` —
`You created the group` / `Ann created the group`, `Ann added you` / `Ann added Bob`,
`Ann invited you` / `Ann invited Bob`, `You joined` / `Bob joined`, `You were removed` /
`Ann removed Bob`, `You left` / `Bob left`, `Ann named the group “Name”`,
`You are now the owner` / `Bob is now the owner`.

**1. Group sender name** — in a group chat, on the **first** bubble of a run from someone
else, above the bubble, in that member's own colour: `memberName(pub, groupId)`. Never for
my own messages, never in a 1:1 chat.

**2. Bubble body** (in this order inside the bubble):

- **Deleted** replaces everything: `ban` icon + `You deleted this message` (mine) or
  `This message was deleted` (theirs). No media, no time-related marks except `time`.
- **Reply quote** (when `m.reply`): the author's name (`You` for mine, the member name in a
  group, else `displayName`), a media icon for the quoted kind (`image` / `music` / `file`),
  and the snippet — `quoteText()`, which is the literal `View once message` when the quoted
  message is view-once, otherwise the first characters of the text/caption or the file name.
  Tapping it scrolls to and flashes the quoted message.
- **`Forwarded`** tag with a forward icon, when the message was forwarded.
- **View once**: a closed bubble, never the content. An icon plus `onceLabel`:
  - icon: the kind's icon (`image` / `music` / `mic` / `file` / `eye`) for mine or for
    `st === 'none'`; `eye-slash` for theirs.
  - text: mine 1:1 → `Photo · view once`, then just `Opened` after they opened it; mine in a
    group → `Photo · view once · Opened 2/4`; theirs → `Photo · view once` while closed,
    `Opened` after I open it, `Expired` if 14 days passed unopened, and
    `Photo · view once · not on this device` when the content never reached this device.
  - a received closed one is a **button** (one tap opens it; while loading it reads
    `Opening…`); everything else is static text.
- **Media** (not view-once):
  - `image` — the photo itself, at most ~260 px wide. When Settings › Privacy › Blur photos
    is on, it stays blurred with `Tap to view` until opened. While the file is not on this
    device it shows the stored small preview, with the size as its accessible name
    (`Load photo (1.2 MB)`). Loading state, `No longer on the server`, and an error line are
    shown under it; `Get it from my other devices` and `Try again` / `Load photo (size)` are
    offered as small links. Tapping a loaded photo opens the full-screen viewer.
  - `audio` — a play/pause button, a scrub bar, the position/duration (`m:ss`,
    `fmtDur`), and a speed toggle (`Playback speed 1.5×. Change speed`). Under it:
    `Voice message · 12 KB` or `Audio · 12 KB` while loading, `Asked your other devices…`,
    `No longer on the server`, or the error. A recorded voice note has **no** file name; an
    audio file does — that is the only difference between the two.
  - `file` — never shown or played, whatever it really is: `file` icon, the file name, a
    size/status line (`1.2 MB`, `Loading… · 1.2 MB`, `Asked your other devices…`,
    `No longer on the server`, or the error) and, once loaded, a **`Save`** download link.
- **Text** (when there is any): formatted as in §0, with mentions highlighted. A **caption
  on my own media** is not repeated under the media — it is shown as part of the media block.

**3. Options button** — a `⋯` button just outside the bubble on the inner side (left of
mine, right of theirs), accessible name `Message options`. Hidden while selecting, and
**invisible until the pointer is on the row** (the web's `.more` is `opacity: 0`).
Long-press and right-click open the same menu; on desktop, double-clicking a bubble's
background starts a reply (mine or theirs).

**The native's deviation:** the double click answers on the *words* too, and not only on the
background (the web keeps the word selected instead). The user asked for it, and on a Mac
the words are what a person aims at.


**4. Reactions row** — below the bubble, only when there is at least one reaction and the
message is not deleted: each distinct emoji **once**, followed by a count only when more than
one person chose it. Order is theirs first, mine last. Tapping it removes **my** reaction
(the row is inert when I have none, or when the chat is frozen: blocked or I am out of the
group). Its accessible name reads `Reactions: 👍 2 ❤️. Tap to remove yours` when mine is
present. The reaction set is fixed and ordered: `👍 ❤️ 😅 🙏 👀 🥲`.

**5. Time line** — shown on the **last** bubble of a run from one sender (or when a status
needs to be visible at all times: mine still `sending`/`failed`, or a group message with
members unreached/still waiting). Contents, in order:
- `time(m.ts)` — `HH:mm`.
- `edited {HH:mm}` when edited (and not deleted); for imported messages the marker is just
  `edited` with no time, followed by `· WhatsApp` or `· Telegram` instead.
- Then, **only for mine**, and not in Saved Messages and not imported:
  - Group message that reached some members but not all: `Not delivered to {names} · retry`
    (names comma-joined) — a tappable retry.
  - It is out but some members' copies still wait: `waiting for {names}`.
  - **Ticks**, one of:
    - `failed` → **no glyph**; a `Not sent · retry` link with a `warn` icon instead.
    - `sending` → single `clock` glyph.
    - `sent` → single `check`.
    - `delivered` / `read` → `check-double`; `read` additionally gets the accent colour.
    - **Read is downgraded to delivered whenever my own read receipts are off** — the tick
      must not show `read` in that case.
    - The glyph's title/label is the word `Sending`, `Sent`, `Delivered` or `Read`; while
      offline `sending` reads **`Waiting for connection`** instead of `Sending`.
- Below the log, when offline with messages queued: `Offline · {n} waiting to send`.

**6. Empty and window states in the log**
- No messages: `No messages yet.` (group) or `Say hi to {Name}.` (contact).
- Paging: `Earlier messages` at the top, `Later messages` at the bottom, both showing
  `Loading…` while working.
- Day separators are buttons (`title="Jump to date"`) using `day(ts)`; a floating day label
  mirrors the separator currently at the top.
- An `Unread messages` divider sits above the first message I had not seen.
- New messages while scrolled up: a floating button `{n} new`, or `Latest` when there are
  none counted.
- After deleting for me: a bar reading `Deleted for you` (one) or `{n} messages deleted`,
  with `Undo` and a dismiss button.
- Dragging a file over the chat: `Drop a file to send`.

**7. Selection mode** replaces the header: `{n} selected` + sub-line
`tap messages to pick more`, and forward / copy / delete icon buttons.

---

## 4. COMPOSER

Three states; the ordinary one, left to right:

1. **Attach** icon button, accessible name `Attach photo, audio or file` (a `…` while the
   picked file is being prepared; disabled when the chat is blocked).
2. **View-once toggle** (only when allowed: not Saved Messages, chat not frozen, my account
   not removed): `eye` icon; pressed state shows a small `1`. Title: `View once is on for the
   next message` / `View once: the next message is shown one time, then deleted`. It applies
   to the **next** message only, then switches itself off. The first time it is turned on,
   show the hint `View once: cha7 deletes it after one view. It can't stop a screenshot or
   another camera.`
3. **The text field** — a single-line-growing `textarea`, accessible name `Message`.
   Placeholder is one of, in this priority: `Unblock to send messages` (blocked) →
   `Edit message` (editing) → `View once message` (view-once armed) → **`Message`**.
   The field is **disabled** when the chat is blocked.
4. **Send / mic** — while the draft is empty and not editing, a **`Record voice message`**
   mic button; otherwise the send button, `send` icon, accessible name `Send` (`Save edit`
   and a `check` icon while editing). Disabled when blocked or the draft is blank. Pressing
   it must **not** steal focus from the field.

**Keyboard rules**
- **Enter sends** (and Shift+Enter inserts a newline). Enter must be ignored while an IME
  composition is active (`isComposing`). On touch keyboards Enter does **not** send — there
  the button is the only send path.
- **Arrow Up in an empty box** starts editing my last non-deleted message, if it can still be
  edited (≤ 1 hour, mine, not deleted/imported/view-once) and the chat is not frozen; the
  cursor lands at the end.
- Typing `@` in a group opens the member picker above the field (listbox, accessible name
  `Mention a member`): **↑/↓** move, **Enter** or **Tab** pick, **Esc** closes it without
  sending.
- **Ctrl/Cmd+F** opens the in-chat search.
- **Esc** unwinds exactly one layer, in this order: view-once view → P2P panel → photo viewer
  → date picker → gallery → P2P info page → chat-info page → search → forward panel →
  selection → media preview → edit → reply → back to the chat list.

**Reply / edit banners above the field**
- Replying: `Replying to {Author}` plus the quoted kind icon and `quoteText`, with a cancel
  button (`Cancel reply`).
- Editing: the label `Editing`, the message's `preview()`, and a cancel button
  (`Cancel edit`). Editing replaces the attach and view-once buttons — only the field and the
  `check` button remain.

**Recording**: a bar with a red dot, `Recording {m:ss}` (plus ` · view once` when armed), a
`trash` cancel button (`Cancel recording`) and a `send` button (`Send voice message`).
While an audio file is being compressed: `Compressing audio… {n}%`.

**Pending attachment preview** (photo / audio / file picked, not yet sent) replaces the
composer field: a preview (`Photo to send` / `Audio to send` / `File to send`), an `<audio>`
player for audio, a facts line — `Photo · 1024 × 768 · 1.2 MB` (dimensions only when known),
`Audio · 0:12 · 12 KB`, `File · 1.2 MB` — and a caption field, placeholder **`Add a caption`**
(maxlength 1000), plus the view-once toggle, **Cancel** and **Send**. Here **Enter sends** and
**Esc cancels**.

**Not sendable states** replace the composer entirely:
`Account removed, sorry.` (my account is gone) or, when I am out of the group, the
out-of-group line (the chat stays readable).

**Header tools** (wide screens: side by side; phones: one `More` button with a list), in this
order: `Search`, `Media`, then `P2P Chat` and `P2P Call` (1:1 contacts only, never groups or
Saved Messages, and the call only when callable), then `Calendar`. `Media` opens
**Shared in this chat** — tabs `Photos`, `Audio`, `Files`, `Links`, each with a count, grouped
by month, each item having a `Show in chat` button; empty tabs read
`No photos in this chat yet.` / `No audio in this chat yet.` / `No files in this chat yet.` /
`No links in this chat yet.`

**In-chat search**: placeholder and label `Search this chat`; a counter that reads
`{n} / {total}` for the current hit, `…` while a device-wide scan is running, `None` when the
term found nothing, and nothing at all while the box is empty; buttons `Previous match`,
`Next match`, `Close search`.

---

## 5. ACTIONS

### Per-message menu (`⋯`), in this exact order

The order is by use: **Reply, Copy text, Forward, Edit, Select, Pin**, and Delete last,
apart.

1. **Reaction row** — the six emoji `👍 ❤️ 😅 🙏 👀 🥲`, each a checkbox whose label is
   `React {e}` or `Remove {e}` when it's mine. Hidden when the message is deleted or
   imported, or the chat is frozen.
2. **`Reply`** — always for a non-deleted message when the chat is not frozen.
3. **`Copy text`** — not deleted, has text, and not view-once.
4. **`Forward`** — not deleted, not view-once, and has text or media.
5. **`Edit`** (with an edit icon) — mine, not deleted, not imported, not view-once, within
   **1 hour**, and the chat not frozen. A media message says `Edit caption`.
6. **`Select`** — always present.
7. **`Pin`** / **`Unpin`** — one pinned message per chat.
8. **Delivery stamps** (a read-only hint line, theirs only, not imported, once received):
   `Sent {HH:mm} · here {HH:mm}`, or, when the server held it ≥ 2 s,
   `Sent {HH:mm} · waited on the server from {HH:mm} · here {HH:mm}`.
9. **Group tally** (mine in a group, per-member state known): a line
   `Delivered 2/4 · Read 1/4`, or just `Delivered 2/4` when my read receipts are off —
   the denominator counts members who are still in the group and not blocked by me. Then one line
   per member: `{Name}: not delivered` / `waiting to send` / `sent` / `delivered {HH:mm}` /
   `read {HH:mm}` / `opened {HH:mm}`, with ` · blocked, not counted` or
   ` · no longer in the group` appended when they are not counted.
10. **`Delete for me`** — always present, destructive colour.
11. **`Delete for everyone`** — mine, not deleted, not imported, within **2 days**. On the
    first tap it turns into **`Yes, delete for everyone`** plus the note
    `Their app hides it. If they already saw it or saved a copy, that can't be undone.`

**Not in the menu:** no star/unstar action, no "starred list" view. `starred` exists in
the local database and in the store API but **no web screen sets or shows it** — a native
app that adds a star UI is going beyond the web, not matching it.

### Per-chat actions (tap the header title → the `Chat info` page)

Header: a back/close button and the chat's `displayName`. Body, in order, for a **contact**
(including Saved Messages):

1. `Rename “{name}” on this device` — a text field (maxlength 64) and **`Save`**. (The label
   uses `displayName`, or the Saved Messages name for the notes chat.)
2. **`Mute`** / **`Unmute`** (toggle, pressed when muted) and **`Pin to top`** / **`Unpin`**,
   with the note: `Muted chats send no pop-ups or badge count. If cha7 is closed, a general
   "New message" alert can still arrive: for privacy, it doesn't say which chat it's from.
   Mute and pin apply to this device only.`
3. **`Import WhatsApp`** / **`Import Telegram`**, with `Import your history from WhatsApp &
   Telegram chats. Saved on this device only.` The import picker then shows
   `{n} messages from WhatsApp|Telegram, {day} – {day}.`, `Which one is you?`, a sender
   dropdown, `Import` / `Cancel` and `Importing… {done}/{total}`.
4. **`Export .txt`** / **`Export .json`**, with `Export your chat history as text or JSON.
   Photos, audio and files not included.`
5. **`Clear history`** → **`Yes, clear history`** + `Keep`; **`Block`** (a request/accepted
   chat) / **`Unblock`**; **`Delete chat`** → **`Yes, leave and delete`** + `Keep` for a
   group I am still in, **`Yes, delete chat`** + `Keep` once I am out.
6. `Safety number` for a 1:1 contact.

For a **group** the page is different: `Group name` (owner only; maxlength 32 + `Save`, else
the name is read-only), `Members · {n} of {max}` with `owner` and `invited` tags, and per
member `Message`, `Add contact`, `Make owner` / `Remove` (confirmations `Yes, make owner`,
`Yes, remove`, `Keep`), `Add members` / `Add {n}`, then `Clear history`, `Leave group`
(→ `Yes, leave group` + `Stay`), `Delete chat`, and the owner warning
`You own this group: make another member the owner before you leave.`

Header sub-line under the title (always with a lock icon): `only on your devices` (Saved
Messages) / `you left` / `you were removed` / `invited` (I am out) / `{n} members · encrypted`
(group) / `encrypted` (1:1).

P2P banners (1:1): `{Name} wants a P2P chat` with **`Join`** / **`Decline`**, and
`P2P chat is open` with **`Open`** / **`End`**.

**Errors and notices** appear both on this page and over the log: `error` in an alert role,
`notice` in a status role. Send failures that need the user (not network trouble) are scoped
to their chat.

---

## 6. NOTIFICATIONS

**When shown**: only when notifications are enabled **and** the app/tab is hidden
(minimised or in a background tab). A muted chat makes no pop-up, except in a group when the
message mentions me. Unread count goes to the title/tab as `(N) cha7` and to the app badge.

**Title** — the contact's `displayName`, with one exception: a message from someone not yet
in the contacts (a request) uses the literal `cha7`.

**Body** — exactly one of:
- `New message request` — when the event carries no body (i.e. an unaccepted request).
- The preview, **truncated to 140 characters**, when the "show a message preview" setting is
  on: for a 1:1 chat the message's `preview()`; for a group `{Name}: {preview}`; for a group
  invite `{Who} added you{ back}. Join?`; on being added to a group, `You were added to a
  group`; when someone joins with my invite, `Joined with your invite`.
- `New message` — when previews are off. This is the privacy fallback: the title still names
  the chat.

**Calls**: title is the caller's name, body is the literal `Incoming call`.

**Clicking** a notification opens that chat.

**Defaults**: `{ enabled: false, preview: false }` — both off until the user turns them on.
If the browser refuses the permission, enabling is reverted with
`The browser blocked notifications. Allow them in the site settings, then try again.`

---

## The three things the native UI must not get wrong

1. **The tick/status mapping, including its two downgrades.** `sending` → clock glyph,
   `sent` → one check, `delivered` and `read` → the double check (read only coloured
   differently), `failed` → **no glyph at all**, only the `Not sent · retry` link. A
   `read` must be drawn as `delivered` whenever my own read receipts are off, and a group
   message's tick comes from the **per-member** state (`statusOf`), not from the row's
   `status`; while offline, `sending` is labelled `Waiting for connection`.
2. **Names, previews and timestamps are computed, never stored verbatim.** `displayName` is
   `alias || name || 6…4 key fragment`; the preview must use the media/deleted/view-once
   wording (`View once message` never leaks content), add `You: ` for my last message and
   `Name: ` for someone else's in a group, cap at 120 characters; the list timestamp is
   `HH:mm` only for the same calendar day, `d MMM` otherwise. Requests must show the avatar
   `?` and no `You:` prefix, and a pending group invite must show the invited group's name,
   `{Who} added you{ back}` and the literal badge `1`.
3. **Gating and destructive confirmations.** View-once never renders its content in the list
   or a bubble, and blocks Copy/Forward/Edit; Edit is 1 hour and Delete-for-everyone is
   2 days, mine-only, never on imported or deleted rows; blocked chats keep the log readable
   but disable the composer (`Unblock to send messages`) and hide the unread badge; and every
   destructive action shows its inline two-step confirmation
   (`Yes, delete for everyone`, `Yes, clear history`, `Yes, leave and delete`,
   `Yes, delete chat`, `Yes, leave group`) — the web never uses an OS alert sheet for these.
