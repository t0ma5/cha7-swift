# HANDOVER — the native macOS client of cha7

**State: 2026-12-07.** This is what another team needs to pick the work up.
It says what is done, what is left, how to build and test it, and which
decisions were taken and why (so they are not taken again by accident).

## What this is

`macos/` is the native macOS client of cha7: the same protocol, the same
crypto and the same rules as the web client in `web/`, in Swift, with **no
third-party dependency** (only CryptoKit, URLSession, the system's SQLite,
and the system frameworks: AVFoundation, CoreLocation, CoreImage, Vision,
Contacts, UserNotifications).

The two contracts:

- **What leaves the device is 1:1.** The payloads, the envelope bytes, the
  key derivation, the frames and the timing of the socket are byte-exact with
  the web client, because the server and the other side's client are that
  code. It is checked against `vectors.json`, which the web client itself
  writes (`npm run vectors`).
- **What stays on the device is native.** The web's storage is
  IndexedDB-shaped; here the rows are columns, the chat list is one
  `SELECT`, and an edit is one `UPDATE`.

## How to build and test

```bash
cd macos
swift build --scratch-path .build-c        # build (own scratch path per agent)
swift test  --scratch-path .build-c        # 593 tests, all green
./make-app.sh                             # the .app bundle (a real Info.plist)
```

- **macOS 26** is the minimum (`Package.swift`): CryptoKit's ML-KEM-768 is what
  protocol v5 seals with.
- The scratch path is per worker (`.build-c`, `.build-w1`…): two agents
  building in the same one fight over the same files.
- The tests take about two minutes (the scrypt vectors are the slow ones).
- `swift run Cha7App --scratch-path .build-c --snapshot=<dir>` writes pictures
  of the windows; that is how the look and feel is checked.

## What is done

Everything in `TODO.md`'s sections 1 and 2, plus the two debts. In short:

| Area | Where |
|---|---|
| Text size, QR del link, auto-descarga, timer de mensajes desaparecientes, selector de fecha, log de conexión, ocultar en el switcher | `SettingsView.swift`, `ChatView.swift`, `AppModel+Timer.swift`, `AppModel+Diag.swift`, `AppModel+Switcher.swift` |
| Exportar un chat (`.txt` y `.json`) | `Cha7Core/ChatExport.swift`, `AppModel+Export.swift` |
| Archivar un chat (+ entrada "Archived") | `AppModel+ChatList.swift`, `ChatListView.swift`, `Cha7Core/Store.swift` |
| Enviar ubicación y tarjeta de contacto | `AppModel+Place.swift`, `ShareContactSheet.swift`, `SharedCards.swift` |
| Galería del chat | `AppModel+Gallery.swift`, `ChatGalleryView.swift` |
| Dispositivos, link para otro dispositivo, log | `AppModel+Devices.swift`, `DevicesView.swift`, `AppModel+Diag.swift` |
| El protocolo v5: el relleno de los seis tamanos antes de sellar | `Cha7Core/Padding.swift`, `Cha7Core/Protocol.swift`, `Cha7Core/Envelope.swift` |
| La espera que dice el servidor: el `Retry-After` y el cierre 1013 "wait N" | `Cha7Core/Wait.swift`, `AppModel+Wait.swift` |
| Los dispositivos conectados en el `hello` y el frame `devseen`; la pregunta por el dispositivo que lleva dias fuera | `Cha7Core/Frames.swift`, `Cha7Core/Devices.swift`, `AppModel+Devices.swift`, `DevicesView.swift` |
| El nombre de cada dispositivo (el sync `devname`), que nunca llega al servidor, y el lapiz que lo cambia | `Cha7Core/DeviceNames.swift`, `AppModel+DeviceNames.swift`, `DevicesView.swift` |
| El texto del chat: etiqueta del sitio, enlace cortado, emoji grande, espacios | `Cha7Core/TextLinks.swift`, `Cha7Core/TextEmoji.swift`, `Cha7Core/Markdown.swift`, `BlocksView.swift`, `MessageBubble.swift` |
| Foto de perfil y editor de fotos | `AvatarEncoder.swift`, `AppModel+Avatar.swift`, `PhotoDraw.swift`, `PhotoEditorView.swift` |
| Importar WhatsApp / Telegram | `Cha7Core/Importer.swift`, `AppModel+Import.swift`, `ImportView.swift` |
| Notas de voz (48 barras, reproductor, borrador) | `Cha7Core/Cha7Wave.swift`, `VoiceRecorder.swift`, `VoicePlayerView.swift`, `AppModel+Voice.swift` |
| Borrar la cuenta | `AppModel+DeleteAccount.swift`, `SettingsView.swift` |
| El contador de rechazos del reloj, cableado | `Cha7Core/Refusals.swift`, `Cha7Core/Net.swift`, `AppModel+Clock.swift` |
| La espera de los recibos: la cola, el viaje en el mismo envio y el recibo de un grupo a su autor | `Cha7Core/PendingReceipts.swift`, `AppModel+Receipts.swift` |
| Las pestanas de la lista de chats (All / Unread / Groups) | `Cha7Core/ChatFilter.swift`, `ChatListView.swift` |

## What is left

Three features, each a stage of its own, and they are the only ones left:

1. **Group chats.** Almost all of it is in: the rules (`Cha7Core/Groups.swift`:
   the members, the tallies, the lines about the group itself, the @mentions),
   the state (`Cha7Core/GroupFlow.swift`: the signature, the judgement of a new
   state, the lines it writes, the mentions, the invitation), the **model** in
   the database (schema step 7: `grp`, `mem`, `sys`, `reacts`, `mentions`, and
   step 8: `rc`, the hours of the receipts), the **planner** (a group's state,
   its messages, its reactions, its receipts per member, the invitation and the
   "yes"), the **fan-out** (`Cha7Core/GroupBatch.swift` and the app's send
   path: a message of mine goes out once per member, and the row keeps what
   happened with each copy) and the **screens** (creating a group, the panel of
   the members, the invitation with Join / Ignore, the @mentions in the
   composer, the lines of the group in the chat, the per-member ticks). What is
   left is the calls of a group, which need WebRTC.
2. **Calls.** The `p2p` and `gcall` payloads are understood and dropped; the
   signalling is in. The media needs **WebRTC, which is a dependency through
   SPM** — and this app has no dependencies on purpose. Deciding that is the
   first thing to do: either the app takes the dependency, or the calls stay
   for the web only.
3. **Nearby (P2P without a server).** Nothing yet. The QR decoder is the
   easy part (Vision does it, like the safety number's); the compact SDP and
   the sealing with the two account keys are the rest.

**Push notifications are deliberately NOT done**: the user decided against
them. The app shows local notifications only.

## Decisions that were taken (and why)

- **No third-party dependency.** That is why WebRTC is not there and why the
  gzip of a device-link bundle is written by hand (the system's zlib). It is
  also why the tests are the proof: a native client that disagrees with the
  web client by one byte does not fail, it silently fails to decrypt.
- **The exports and the text size live in `UserDefaults`, not in the
  database.** The web keeps them in `localStorage`, outside the database, so
  they can be read before the app and with the lock on. Same reason here.
- **The `wave` field of the media payload is new in the core.** It is the
  web's 48 bars, one character each (`shared/src/payload.ts`). It was added
  to `Payload.MediaPayload`, `SyncMedia` and `MediaMeta`, and the parser
  refuses it on a view-once message (the web's rule).
- **A contact card is one of MY contacts, not a contact of the address book.**
  The web's `shareContact` only offers the contacts of the account (a card is
  a key and a name); a stranger of the address book has no cha7 inbox.
- **The archive and the pin travel to my other devices** (the web's
  `saveFlags` sends both in one sync frame), and archiving unpins.
- **The profile photo lives on the chat's row, not on the contact's.** The
  port has no chat with itself, so the photo another of my own devices
  changed is dropped. It is a deliberate difference, not an oversight.
- **The `archived` column is schema step 6** of the local database. The
  migration is one `ALTER TABLE`, and the tests that pin the column list were
  updated with it.
- **The lock's text was corrected, not the database encrypted.** Ajustes used
  to promise that everything on the Mac is encrypted; it now says the window
  is covered while the lock is on and that the messages are not encrypted
  yet. Encrypting the SQLite like the web's is a job of its own.
- **The emoji are drawn old school, and only that.** The user asked for it:
  the app never draws a colour emoji. The conversion happens **only in the
  reactions** (the pill under a message and the menu that opens when a message
  is selected), and all six have a face (`:)`, `<3`, `:D`, `:P`, `o_O`, `:'(`).
  The text of a message is drawn as it was typed, emoji included, exactly as
  the web draws it (a message of one emoji is drawn large and without a
  bubble). **On the wire nothing changes**: the emoji the web uses are the
  ones that travel, so the other app sees the same thing it would see from
  the web. The table is `Cha7Core/TextEmoji.swift` (`emoticons`), one line per
  reaction.
- **The calls and Nearby need WebRTC, and the app has no dependencies.** The
  decision taken for now is to keep it that way: the groups, the rest of the
  text and everything else are done, and the calls stay for the web. Nearby
  is a WebRTC data channel too (its QR carries the two session descriptions),
  so it goes with them. Taking the dependency is the first thing to decide if
  a next team wants them.
- **The device link's scrypt is N = 2^17**, the same as the web since its
  commit `a56a896`. The core was still at `N = 2^15`: a link made in the web
  did not open in this app, and one made here did not open there. It is
  fixed in `Cha7Core/LinkBundle.swift` (`DeviceLink.key`). The fixture of
  `LinkBundleTests` was regenerated with `macos/scripts/regen-link-fixture.py`,
  which uses `hashlib`'s scrypt and `pycryptodome`'s cipher — not the app's
  own code — so the fixture is a second opinion and not an echo. A link made
  before that change of the web does not open any more, neither here nor in
  the web of today: that is the same rule on both sides.

## The traps of this codebase

- **Swift 6 is strict.** A `static var` in an enum without `@MainActor` is
  "not concurrency-safe": use `nonisolated(unsafe) static var`. An
  extension cannot add a stored property to a class: the shared state goes
  in a box with a lock (there are several: `cha7AutoDownload`,
  `cha7Location`, `RefusalCounter`, `DeviceClock`).
- **The payload's initializers have a fixed argument order.** `ttl` comes
  before `al`, and `wave` is last. Swift says so with "argument 'x' must
  precede argument 'y'".
- **`Timer` has no `cancel()`**: it is `invalidate()`.
- **`Path.addRects` does not exist**: it is `addRect`.
- **A `CNContactPickerViewController` is the iPhone's.** On a Mac the picker
  is `CNContactPicker` (a popover). It is not used here anyway (see the
  decisions).
- **The `wave` of a recording must be read BEFORE the file is deleted.** A
  note whose waveform is read after its own file is gone is a note without a
  waveform, always.
- **The link's scrypt is slow on purpose.** `N = 2^17` is about 128 MiB of
  memory and a second of work: once per link on each of the two devices. Do
  not lower it without changing the web too.
- **The payload's field order is the wire.** `JSONValue` keeps the key order
  (`JSONEncoder` sorts it), and the signatures are over that order.

## The web is the reference

Every rule here comes from a file of the web client, and the comments of the
code say which one. When in doubt, read the web's file: the port's job is to
say the same thing, not to invent a better one.

- `web/src/lib/` — the rules (the chat list, the batch planner, the clock, the
  importer, the recorder, the photo editor, the expiring messages).
- `web/src/components/` — the look and feel (the chat, the bubbles, the
  devices screen, the gallery, the photo editor).
- `shared/src/` — the protocol itself (the payloads, the canonical bytes, the
  avatar's rules, the clock's rules).
- `shared/src/protocol.ts` and `shared/src/payload.ts` are the contract with
  the other side's app: a change there is a change in both clients.

## The git state

- Branch `main`, on the fork `josedaoua/cha7`.
- **Nothing is pushed**: the work is in local commits only. Pushing is the
  user's call, and a `git bundle` (`git bundle create cha7-nativo.bundle
  main`) is the way to hand the code to another machine without pushing.
- The bundle is made: **`cha7-nativo.bundle`**, at the root of the repo, with the
  whole history up to the commit that closed this phase. To take it:
  `git clone cha7-nativo.bundle cha7`.
- The commit messages are in Spanish, without accents, a title in one line and
  the body in paragraphs with `-` lists.
