# macos/ — the native client

`Cha7Core`: the crypto, the wire protocol, the socket, the driver and the
database of cha7 in Swift — no UI, and no third-party dependency. What it talks
to is what an app talks to: URLSession for the HTTP and the WebSocket, and the
`libsqlite3` Apple ships with the system for everything it keeps. It exists
before any interface code for one reason: a native client that disagrees with
the web client by one byte does not fail, it silently fails to decrypt. So the
bytes are proven first, against vectors the web client itself writes.

Two contracts, and they are not the same one:

- **What leaves the device is 1:1.** Payloads, envelope bytes, key derivation,
  the frames and the timing of the socket: byte-exact with the web client,
  because the server and the other side's client are that code.
- **What stays on the device is native.** The web client's storage is
  IndexedDB-shaped, not app-shaped: no composite key, no query, no partial
  update, so `db.ts` loads every contact and every message of a chat into a Map
  and sorts them in JavaScript, and every edit rewrites the whole object
  (thumbnail included). A Mac app does not have to do that, so it does not: the
  rows are columns, the chat list is one `SELECT … ORDER BY pinned DESC,
  last_ts DESC LIMIT n`, an edit is one `UPDATE`, and a page of a chat reads its
  page. The shapes and the rules come from the web client — three clocks, the
  `seen` memory, `min(the server's stamp, my clock)` — the browser's
  limitations do not.

## Layout

| Path | What |
|---|---|
| `Package.swift` | Swift 6.2 tools, macOS 26 (CryptoKit's ML-KEM-768 is what protocol v5 seals with, and there is no fallback to an older system for it), one library target, one test target, zero dependencies. |
| `Sources/Cha7Core/Bytes.swift` | `Data` hex, base64url (canonical: refuses non-shortest encodings) and `Canonical.bytes(context:fields:)`, the encoding every signature in cha7 is over. |
| `Sources/Cha7Core/AEAD.swift` | XChaCha20-Poly1305 (CryptoKit only has the 12-byte-nonce ChaChaPoly, so HChaCha20 is here), plus `Kdf`: SHA-256/512, HMAC, HKDF-SHA256. |
| `Sources/Cha7Core/Ed25519.swift` | Deterministic Ed25519 signing: scalars mod the group order, Edwards extended coordinates, RFC 8032 §5.1.5. |
| `Sources/Cha7Core/Field25519.swift` | 255-bit field in four 64-bit limbs, for the Edwards→Montgomery conversion CryptoKit does not do; `Montgomery` for X25519 publics, shared secrets and the seed conversion. |
| `Sources/Cha7Core/Keys.swift` | `Identity` (one 32-byte seed: signs with Ed25519, encrypts with the converted X25519 key), `Chain` and `RotatingKeys` (the daily chain, its records, and whether an epoch may still be sealed to). |
| `Sources/Cha7Core/Envelope.swift` | One message: signing bytes, associated data, the two DHs and the HKDF that make its key, `open`, and `seal`. |
| `Sources/Cha7Core/Padding.swift` | The size padding of protocol v5: the payload is framed to one of six fixed sizes before it is sealed, so the server cannot tell a receipt from a short text (`padPlain`/`unpadPlain`). |
| `Sources/Cha7Core/Wait.swift` | The waits the server asks for: `Retry-After` on an answer and the close 1013 "wait N". `Holds` remembers until when each inbox (or registry action) must be left alone. |
| `Sources/Cha7Core/Devices.swift` | The devices of the account and the rule that asks about the ones that have been away for days: which one is asked about (`idleDevice`), and the "not now" that hides it for a while (`idleSnoozed`). |
| `Sources/Cha7Core/DeviceNames.swift` | The names of the devices of the account: the one each device gave itself and the ones the user typed, the newest wins, and the label the list shows ("Device ab12" when there is no name). |
| `Sources/Cha7Core/Blob.swift` | Media: blob key, nonce prefix, the per-chunk nonce and the get/put/share signing bytes. |
| `Sources/Cha7Core/Signing.swift` | The rest of the signed things: auth, rkey get, group state, membership join/admin, link. |
| `Sources/Cha7Core/Names.swift` | `cleanName` and `cleanFileName`, and the link code. |
| `Sources/Cha7Core/JSONValue.swift` | A JSON tree, parser and stringify written for byte-exactness: key order kept (the wire prints it), `Number.isSafeInteger` semantics, JS's escape table. No `JSONEncoder`: it sorts keys. |
| `Sources/Cha7Core/Protocol.swift` | The limits and patterns of `shared/src/protocol.ts` (`Cha7Protocol`: caps, regexes as byte classes, `epochOf`, `envKeyOk`), and `FieldPattern` for the field shapes. |
| `Sources/Cha7Core/Payload.swift` | The thirteen payload kinds and their encoders: `json()`, `jsonString()`, `encoded()` (`encodePayload`). |
| `Sources/Cha7Core/MLKEM.swift` | ML-KEM-768 (CryptoKit's, since macOS 26): the key pair of the epoch's post-quantum half, the encapsulation and the decapsulation. `
| `Sources/Cha7Core/Avatar.swift` | The check on a profile photo: a small still WebP or JPEG, no larger than 10 KB and 512 px a side (shared/src/avatar.ts). `
| `Sources/Cha7Core/Markdown.swift` | The text of a message that is not 1:1 text: the blocks (code, quotes, lists), the plain text a bubble is drawn with. `
| `Sources/Cha7Core/Budget.swift` | The budget of an account: how much a sender may write before the server refuses it. `
| `Sources/Cha7Core/Stored.swift` | What the server keeps for a device that has not come back: the bounds of the retention window. `
| `Sources/Cha7Core/Lock.swift` | The app lock: the signed lock request, the unlock token, the panic PIN. `
| `Sources/Cha7Core/Unlink.swift` | Forgetting a device: the signed statement that says this device of the account is gone. `
| `Sources/Cha7Core/Forward.swift` | Forwarding a file to several chats: the plan that puts them into as few uploads as possible (`ForwardPlanner`, the port of the web's `lib/forward.ts`), the two rules a forward needs (who reads a file in a chat, and where an upload goes: `ForwardRules`), and the words the web says after a forward (`ForwardWords`). |
| `Sources/Cha7Core/LinkClean.swift` | The links of a message as they are shown: without https://, http://, www. and a lone end slash. `
| `Sources/Cha7Core/Paste.swift` | The paste that keeps the formatting: the HTML of the clipboard read as Markdown, the rules of the web's `lib/paste.ts` (the marks, the lists, the tables, the code fences) and the rule of the box (`pasteText`: the Markdown when there is any formatting, the links without their trackers, the plain words otherwise). |
| `Sources/Cha7Core/AutoBackup.swift` | The automatic backup: when one is due, the name of the file (the local date), which files go (only the four newest of this feature), and the words of the status line. The port of the web's `lib/autobackup.ts`. |
| `Sources/Cha7Core/Swipe.swift` | The swipe of a bubble: the slop, the two distances and the decision table (to the right mine is edited and theirs is answered, to the left mine is deleted). The port of the web's `lib/swipe.ts`. |
| `Sources/Cha7Core/HTMLTree.swift` | The reader of the HTML of the clipboard, with no dependencies: the tags, the attributes, the void and the raw tags, the closing that is left out, and the entities (the ones with a semicolon and the ones without). |
| `Sources/Cha7Core/Usage.swift` | "Usage today" for the admin: the GraphQL queries, reading the answers, the thresholds, TURN, the Pages projects and what the inboxes hold (shared/src/usage.ts). `
| `Sources/Cha7Core/Checklist.swift` | The todo lists of the notes: every line of the draft becomes a task (`todoText`), a box that is tapped ticks its line (`toggleTask`) and the summary of a list ("3/5", and the name of the first task). The port of the web's `markdown.ts`. |
| `Sources/Cha7Core/Notes.swift` | The rules of the chat of Notes: its name, the old name it had, and the order of the list (it is the first among the pinned ones). |
| `Sources/Cha7Core/TextLinks.swift` | How a link is drawn: the short address, the long one cut in the middle, and the label of a well-known site. The port of the shown half of the web's `text.ts`. |
| `Sources/Cha7Core/Clock.swift` | The device clock and the correction that makes it agree with the server's: the estimate (how far off, learned from the answers the app gets anyway), the refusal counter, the pace, and `DeviceClock` — the clock everything is signed with. The port of `shared/src/clock.ts` and of the app's half of `web/src/lib/clock.ts`. |
| `Sources/Cha7Core/Safety.swift` | The safety number: the sixty digits that two people compare out loud (SHA-512 over the two account keys, twelve groups of five), the text the QR code carries (`cha7-safety-v1:` plus the sixty digits) and what a scanned code says about my own number (the web's `safety.ts` and `safetyqr.ts`). The two keys are ordered by their base64url TEXT, the way the browser sorts, not by their bytes. |
| `Sources/Cha7Core/Account.swift` | The account and where its seed lives: `SeedKeeping` (the seed's home), `SeedGate` and `SeedGrant` (what has to say yes before the seed is read, and what the answer is), `KeychainSeeds` (the system's item: unlocked with the login keychain, never on another Mac), `MemorySeeds` (the tests', and the picture's), `SeedLost` (this device had an account and its key can no longer be read) and `Account` (load, adopt, and the row that keeps only what is not secret). |
| `Sources/Cha7Core/PayloadDecode.swift` | `Payload.decode` — `decodePayload` and its validators, three-way like the TypeScript: clean copy, refusal, or "a type from a newer cha7". |
| `Sources/Cha7Core/EnvelopeJSON.swift` | `Envelope.parse`, the strict eleven-field envelope parser (`parseEnvelope`), and the wire JSON of an envelope. |
| `Sources/Cha7Core/Config.swift` | `ServerConfig` and `parse`: unknown keys dropped, missing ones defaulted, every number clamped to its range (`shared/src/config.ts`). |
| `Sources/Cha7Core/Rkey.swift` | The published rotating-key record — `Rkey`, `RkeyState`, `parseRkey`, `currentRkey`, `oldestNeeded` (`shared/src/rkey.ts`). |
| `Sources/Cha7Core/Frames.swift` | The WebSocket frames: the six the inbox writes and the twelve the app writes, parsed and printed key-order-exact, both directions strict (`ServerFrame`, `ClientFrame`). |
| `Sources/Cha7Core/Transport.swift` | The transport contract: the header names, `SendError` (what each status means and whether the outbox retries), the JSON answers of the inbox and the registry as strict parsers, and `ApiRequest` — every HTTP call and the socket URL, built and signed apart from the network. |
| `Sources/Cha7Core/Net.swift` | The one `URLSession` and the typed calls over `ApiRequest`: upload/download/POST/GET, `batched()` (the `MAX_BATCH` chunking of `api()`), and the errors that carry a status. |
| `Sources/Cha7Core/Socket.swift` | The socket's brain, with the clock as an argument: `Backoff` (the reconnect ladder), `Liveness` (the ping/pong watchdog), `Unconfirmed` (the sent-frame ledger), `NoKeyWait`, `SocketFate` (what each close code means), and `InkClock` with `SystemClock`/`FakeClock`. |
| `Sources/Cha7Core/InboxSocket.swift` | One connection's reader over `URLSessionWebSocketTask`: the read loop, the frame stream, the close-code mapping, the probe, and the send that ledger what must survive. No timers here — the driver owns them. `makeSession()` creates the session WITH the delegate that reports the open (the browser's `onopen`): `URLSession.delegate` is read-only once the session exists. |
| `Sources/Cha7Core/IncomingStore.swift` | Where received messages go: the `Incoming` / `Taken` / `onBatch` of the web client, with the store itself left open (the app's SQLite one plugs in here; the tests use the in-memory one). |
| `Sources/Cha7Core/KeyRing.swift` | This device's rotating keys: the chain all my devices share, what the server holds of it, and the rotating keys of the people I write to. `web/src/lib/keys.ts`. An actor (the store is async); the clock is an argument everywhere. |
| `Sources/Cha7Core/InboxDriver.swift` | `inbox.ts`'s shell as an actor: connect, the connect timeout, the 50 s ping and its watchdog, the backoff ladder between deaths, the two final fates, onopen's opening move (contacts, then the deferred frames), the `self`-frame ledger (a `self` frame waits for the server's `sent` status, and falls back to HTTP with a 0 when there is no answer), the hello that brings the keys in line, and the decrypt/store/ack pipeline. Every timer is a Task that checks a generation counter the way the TypeScript's `setTimeout` bodies check `this.ws === ws`, and a cancelled timer says nothing (the TS's `clearTimeout`). |
| `Sources/Cha7App/` | The app: SwiftUI, macOS 26, nothing else. `Cha7App.swift` (the scenes), `AppModel.swift` (what the window shows: the chat list, the open chat, the badge, the status line), `ChatListView.swift`, `ChatView.swift`, `MessageBubble.swift`, `Composer.swift`, `SettingsView.swift`, the screens of the web client one for one (the album, the media, the once-viewer, the blocks, the lock, the welcome, the storage, the backup, the usage) and one extension of the model per screen (`AppModel+*.swift`), plus `Theme.swift` (the web's own values), `Snapshot.swift` (the app drawing its own window — see "The app's own pictures") and `WEB-UI-SPEC.md` (the binding spec of the look). |
| `Sources/CSQLite/` | A systemLibrary module map for the system's SQLite (`libsqlite3`, which Apple ships with macOS and iOS). The storage layer's only dependency, and it costs nothing to install. SwiftPM wants the `module.modulemap` at the target's root, not under `include/`. |
| `Sources/Cha7Core/SQLite.swift` | The binding, with no GRDB and no Codable: `Db` (one open file: WAL, a lock instead of an actor, migrations by `user_version`), `Runner` (what a transaction's body writes with, so nothing interleaves), `Row` (read the column you want; a 4 MB BLOB stays where it is until the screen asks), `SQLValue`, and the prepared-statement cache that makes "one statement per kind of write" true. |
| `Sources/Cha7Core/Rows.swift` | The web client's row types as Swift types: `Message`, `Contact`, `MediaMeta`, `OnceInfo`, the statuses — field for field, with the unit each carries (`dur` is seconds, every other time is ms). This is the file that makes the fields into columns, and it is where the three clocks are spelled out: `ts` (where the message sits in the chat), `sts` (the sender's claim), `rcv` (this device's clock). |
| `Sources/Cha7Core/Text.swift` | The text of a message: links, `code`, `*bold*` / `_italic_` / ~strike~ — the port of `web/src/lib/text.ts`. The UI needs it to draw a message, and the DATABASE needs it, because a chat's one-line preview is the plain text of its newest message and that is a stored field. Every length is in UTF-16 code units, because that is what JavaScript counts, and the anchors are `\A`/`\z` because ICU's `^`/`$` follow the search region and JavaScript's do not. |
| `Sources/Cha7Core/Batch.swift` | The batch planner: what a frame of received messages does, in order — the port of `web/src/lib/batch.ts` and of the transaction around it. The decisions are the web's (the rows, the previews, the unread counts, the receipts, the windows, the dedupe, the `wait` rule); the storage is ours: the rules read and write through the transaction's own connection, so a rule sees what the rules before it wrote, and a change is one statement instead of a rewritten Map. |
| `Sources/Cha7Core/Store.swift` | The app's database. The web client's object stores (`web/src/lib/db.ts`) as tables: `kv` (where the keyring lives), `seen` (every message id ever received, so a replay never doubles a message), `messages` keyed `(peer, id)` with the `byPeerTs` index, and `contacts` — the chat list. Reads are the web client's (`listMessages`, `listMessagesBefore` with a `{ts, id}` cursor), and the chat list is a query: `chatList`, `requestList`, `unreadTotal`. It is both the `KeyStore` the keyring reads and the `IncomingStore` the driver writes to — one file, two uses. Media is NOT here: photos and audio are files on disk, and `have` is the column that says whether one is. |
| `Tests/Cha7CoreTests/Stage2DbTests.swift` | The binding: every kind of column in and out, NULL vs empty, a 100 KB blob byte for byte, a batch that fails halfway leaving nothing behind, a statement run 500 times keeping its own bindings, migrations that only run when the file is behind, and 10 000 messages landing in one transaction (measured: 36 ms). |
| `Tests/Cha7CoreTests/Stage2StoreTests.swift` | The store's rules: a batch answered item by item, a replayed id acked and written once, a chat's messages newest-first, an unreadable payload keeping its row without a body, a refused batch answering `failed` for all of it (so it comes again), the keys' JSON coming back key-for-key, and a chain written by one keyring read by another over the same file. |
| `Sources/Cha7Core/Scrypt.swift` | The password-based key derivation (RFC 7914): PBKDF2-HMAC-SHA256 around a ROMix over Salsa20/8. The device link's bundle key is scrypt of the link's secret and the code the other device shows, so a leaked link opens nothing on its own. |
| `Sources/Cha7Core/Gzip.swift` | The bundle travels gzipped (the browser's CompressionStream); the system's zlib is the unzipper, and the limit is what the web client's is. |
| `Sources/Cha7Core/LinkBundle.swift` | The device link: the bundle's key, the XChaCha20-Poly1305 that opens it, and the account that is inside (the seed, the name, the chain of rotating keys). |
| `Sources/Cha7Core/Groups.swift` | Group chats, the pure part: who is in a group (the signed list, the ones who left, the ones who have not said yes), what a message of mine did with each member (the status, the tally, who was not reached), the members' names and their colours, and the lines the chat shows about the group itself. The port of the web client's `groups.ts`. |
| `Sources/Cha7Core/Once.swift` | View once, the pure part: what a closed bubble says (`Photo · view once`, `Opened`, `Expired`, `Photo · view once · not on this device`), when a message may be opened, and the row without its content (the web's `once.ts`). |
| `Sources/Cha7Core/BlobUpload.swift` | The upload of a file, chunk by chunk: the hash the server checks a chunk against, and the loop that puts every chunk and stops at the first refusal (the web's `uploadChunks`, without the network). |
| `Sources/Cha7Core/MediaStore.swift` | The files on disk: one file per blob, named by the blob's id, in the app's own folder (`~/Library/Application Support/cha7/media`). The bytes are the file the user sees — the web client keeps them in an IndexedDB store; here they are a file, and the row's `have` column says whether it is here. `MediaFile` seals and opens the chunks, with the file's id, the chunk's index and the file's count as associated data, so a chunk cannot be moved to another file or another position. |
| `Sources/Cha7Core/ContactLink.swift` | The link that carries a contact: `#c=<pub>.<b64url(name)>`, the fragment of a URL that two people paste to each other (`shared/src/membership.ts`). It also carries an invitation, a device link and a bootstrap secret. The key is canonicalised: base64url has more than one spelling for the same bytes and only one of them names an inbox. |
| `Sources/Cha7App/AddContactView.swift` | Adding a contact from a pasted link: the same field and the same words as the web client's `AddContact.svelte`. |
| `Sources/Cha7App/AppModel+AutoBackup.swift` | The automatic backup of the app: the settings, the key in the system's Keychain, and the run that writes the file into the folder and prunes the old ones. |
| `Sources/Cha7App/AutoBackupView.swift` | Its rows in the settings: the folder, how often, when the last one ran, "Back up now" and "Stop". |
| `Sources/Cha7Core/VideoPlan.swift` | How a video is re-encoded so that it fits the size limit: the tiers of the picture, the bitrate, the frames a second and the words of the "too long" line. The port of the web's `lib/videoplan.ts`. |
| `Sources/Cha7Core/Id3.swift` | The tags of an mp3 (the artist, the album, the cover art, the comments): the ID3v2 block at the start and the ID3v1 block at the end go. The port of the web's `stripId3`. |
| `Sources/Cha7App/MediaConvert.swift` | The re-encoding of the files that go out, with AVFoundation: the reader reads the file and the writer writes a new one with only the picture and the sound, so the metadata of the original does not travel. |
| `Sources/Cha7App/PhotoViewer.swift` | The photo on the screen, big: the time of its message and, for mine, its ticks under its bottom right corner (the web's `ImageViewer.svelte`). |
| `Sources/Cha7App/CallVideoViews.swift` | The video of the call: their camera big and mine small in the corner, drawn by the framework's own renderer (the web's `CallScreen.svelte`). |
| `Sources/Cha7App/ScreenShare.swift` | The screen of this Mac shared with the other side of a call: ScreenCaptureKit gives the frames and they go into the track of the video, in the place of the camera. |
| `Sources/Cha7App/NearFiles.swift` | The files over the channel of Nearby: the file is prepared, cut into 16 KB pieces and sent, and the other side puts it back together. |
| `Sources/Cha7App/P2PChat.swift` | The P2P chat that goes through the server: the offer and the answer travel as sealed envelopes (the server only tells the two devices that the other one is there), the channel of the data opens straight between them, and the messages, the reactions, the quotes and the files go by it. Nothing is stored. The port of the web's `lib/p2p.svelte.ts`. |
| `Sources/Cha7App/P2PChatView.swift` | The screen of a P2P chat: the page of the contact (start, join, decline, the privacy of the relay and the way to Nearby) and the chat itself, with the bubbles, the quotes, the reactions and the files (the web's `P2PInfo.svelte` and `P2PChat.svelte`). |
| `Sources/Cha7App/AppModel+Share.swift` | What another app shared into cha7: it is taken out of the folder it waited in, and it goes to the chat that is picked (the text is the message, the files are the ones waiting to be sent). |
| `Sources/Cha7App/ShareInView.swift` | "Send to…": what another app shared waits here for a chat to be picked (the web's `ShareTo.svelte`). |
| `Sources/Cha7Share/ShareViewController.swift` | The share extension: it receives what another app shares (the files, the text, the link), leaves it where the app will find it and opens the app. |
| `Sources/Cha7App/Solo.swift` | One sound at a time: the list of the players that are on screen, and the one that starts stops the others (the web's `lib/solo.ts`). |
| `Sources/Cha7App/SVGPath.swift` | The reader of the language of the paths of SVG: the whole grammar (moveto, lineto, horizontal and vertical, curveto, the smooth ones, the quadratic ones, the arcs and closepath), the arcs turned into cubics the way the browser turns them, and the box the path draws in. Foundation only. |
| `Sources/Cha7App/FA.swift` | The 86 icons of the web: the box of each one and its path, written by `scripts/fa-gen/gen.mjs` from the web's own `fa.ts` (Font Awesome Free — icons: CC BY 4.0, Fonticons, Inc., https://fontawesome.com/license/free). |
| `Sources/Cha7App/FAIcon.swift` | Drawing them: the height is the size of the text (and it grows with the app's text size), the width is what the box of the icon asks for, and the color is the one of the line (the `currentColor` of the web). The radio and the checkbox are drawn the way the web draws them, because they are native controls there. |
| `Sources/Cha7App/Pasteboard.swift` | The paste of the composer: it listens to the one method where every paste of the system ends (`NSTextView.paste:`), and only while the composer has the focus. The words of the web's `onPaste`: a file or a picture on the clipboard goes out as an attachment, and the text copied from a page goes in as Markdown. |
| `Sources/Cha7App/AppModel+Forward.swift` | Forwarding: one message or several, to one chat or several (`forwardMany`, the port of the web's `chats.svelte.ts`). What can not be forwarded is left out, an album keeps being an album (with an id of its own in each chat), and a file that goes to several chats is uploaded once, for the people of all of them. |
| `Sources/Cha7App/ForwardPickerSheet.swift` | The forward picker: the chats a copy could go to, with a tick each (at most three), the "this chat" mark, and the button that says how many are ticked — the web's forward panel, as a sheet. |
| `Sources/Cha7App/AppModel+Media.swift` | The files, both ways: the download (the chunks come down, are opened and written) and the upload (the file is read, its facts are taken, it is sealed and put to the recipient's inbox, and the message that announces it goes out AFTER). The preparation of a file — what it is, its size, its preview — is off the main thread, because a forty-megapixel picture is a second of work. |
| `Sources/Cha7App/AppModel+Clock.swift` | The app's half of the clock: the correction remembered from last time (the kv row "clockOffset"), the row saved again when it changes, and the notice that tells the person that their clock is off (the web's own words). |
| `Sources/Cha7App/AppModel+DeviceNames.swift` | The app's half of the names of the devices: this device's own name ("cha7 for Mac"), the names that arrive from the other devices of the account, and the one sync item that tells the other devices this one's name. |
| `Sources/Cha7App/AppModel+safety.swift` | The safety number's half of the model: the sixty digits of a chat (my key and theirs), and the mark that says I compared them — the contact's row plus the sync frame to my other devices, and to nobody else. |
| `Sources/Cha7App/SafetyNumberView.swift` | The safety number's screen: the digits in four columns, the QR code (the system's own CoreImage generator, the web's `qrcode-generator` without a dependency), the two buttons (scan their code, mark as verified) and the web's own words. |
| `Sources/Cha7App/SafetyScannerView.swift` | "Scan their code": the camera looking for the QR code on the other person's screen (AVFoundation, the system's own), and the web's four answers — the same number, another number, not a safety code, or no camera. |
| `Sources/Cha7App/AppModel+Link.swift` | The device link: the parts come down, the bundle opens, the account it carries becomes this device's, and the app starts again with it (the socket, the keyring and the driver are all made of the seed). |
| `Sources/Cha7App/WelcomeView.swift` | The first screen: this device has no account of its own yet, so it asks for one — the link of another device (with its code), an invitation, or the bootstrap secret of a new server. |
| `Sources/Cha7App/AppModel+Once.swift` | View once, the app's half: the toggle arms the next message, the message that left takes this device's copy of the content with it, the other side's tap takes the content into memory and scrubs the row before it is shown, and a message nobody opened in fourteen days expires. |
| `Sources/Cha7App/Sample.swift` | The data the picture modes draw with: two chats, a request, and a chat with messages. The only fake data in the app, and it never touches the real database. |
| `Tests/Cha7CoreTests/MediaStoreTests.swift` | The files on disk: a file comes back byte for byte, the chunks are the file, a chunk moved to another position does not open, a chunk of another file does not open, and "which files are missing" is a query over the `have` column (the web client walks every message it has in memory to answer it). |
| `Tests/Cha7CoreTests/ContactLinkTests.swift` | The contact link, against the web client's own vectors: what it writes, what it reads, and what it refuses (a name is cleaned, not refused; a hand-edited key still names a real inbox). |
| `Tests/Cha7CoreTests/AvatarTests.swift` | The profile photo: the bytes (a still WebP, a JPEG, what is refused) and the payload that carries them. `
| `Tests/Cha7CoreTests/AutoBackupTests.swift` | The automatic backup: the 91 vectors that are the web's own answers (frozen in `AutoBackupVectors.json`) and the rules. |
| `Tests/Cha7AppTests/BackupFileTests.swift` | The backup file itself: sealed with a key made earlier (the automatic backup's way) and opened again with the passphrase. |
| `Tests/Cha7CoreTests/ForwardTests.swift` | The plan of the uploads: the vectors of the web's own `scripts/forward-test.ts` — who shares one upload, who never gets the same file twice, and how few uploads it takes. |
| `Tests/Cha7CoreTests/ForwardRulesTests.swift` | The two rules of a forward: who reads a file in a chat (my notes, a contact, a group, a group I am out of), where an upload goes and who may read it there, and the fact that the readers stay on this device and never travel in the blob. |
| `Tests/Cha7CoreTests/SwipeTests.swift` | The swipe: the 849 vectors that are the web's own answers (frozen in `SwipeVectors.json`) and the rules of the gesture. |
| `Tests/Cha7CoreTests/PasteTests.swift` | The paste: the 105 vectors that are the web's own answers (frozen in `PasteVectors.json`) and the rule of the box (`pasteText`). |
| `Tests/Cha7CoreTests/ClockTests.swift` | The clock: the server's time is read from the headers, a right clock is not corrected, one odd answer changes nothing, a new value needs two that agree, a refusal with the time counts at once, the counter gives up after five and waits a quarter of an hour, and the pace lets a forced reconnect through at most once every thirty seconds. The port of the web's own `scripts/clock-test.ts`, case for case. |
| `Tests/Cha7CoreTests/SafetyTests.swift` | The safety number: the digits are the browser's (the `safety` section of the vectors file), the same from both sides, the code carries them, a scanned code says the same thing the browser says, and the mark lives on the contact's row and travels from my other devices. |
| `Tests/Cha7CoreTests/AccountTests.swift` | The account: a new one leaves no seed in the database, the seed of an old install moves out of its row, a lost key throws instead of making another account, and a seed found in either place is the account. |
| `Sources/Cha7Core/CallRules.swift` | The rules of the calls, the pure part: the SDP that leaves when only a relay is allowed, who can call a group, which of two offers stands when both sides offer at once, who is speaking, and the line the chat shows afterwards. The port of the web's `lib/rtc.ts` and `lib/groupcall.ts`, checked against the web's own tests. |
| `Sources/Cha7Core/CallVideo.swift` | The video of a call: the frames on the call's data channel (end, camera, mute, and the SDP that changes the running connection), how much video may be sent on each path, and how the path is read from the statistics. The port of the web's `lib/callvideo.ts`. |
| `Sources/Cha7App/RTC.swift` | The connection itself: the peer connection, the data channel, the microphone and the camera, and the answer of the system when it asks for them. macOS has no WebRTC of its own, so the browser's is used (Google's, for macOS: `stasel/WebRTC`), the same STUN server and the same six seconds of waiting for the candidates that the web client uses. |
| `Sources/Cha7App/Calls.swift` | The state machine of a call of two people: calling, ringing, connecting, connected and reconnecting; the offer and the answer that go out as sealed envelopes; the mute, the camera that can be turned on in the middle of the call, and the line the chat shows afterwards. The port of the web's `lib/call.svelte.ts`. |
| `Sources/Cha7App/CallView.swift` | The screen of the call: who is calling, Accept and Decline, then the name, the state or the timer, Mute, Camera and End. It folds to a bar above the app, and the bar goes on when the call does. |
| `Sources/Cha7App/CallRing.swift` | The ring of a call: two notes every three seconds for the call that comes in, one quiet tone every four for the caller. Made with the system's own audio, with no sound files (the web's `lib/ring.ts`). |
| `Sources/Cha7App/AppModel+Calls.swift` | The calls' half of the model: the signalling that goes out (one sealed envelope, now, and a push for the call), and the relays (TURN) asked of the server with a signed request and kept while their credentials last. |
| `Tests/Cha7CoreTests/CallRulesTests.swift` | The rules of the calls, against the web client's own tests (`scripts/groupcall-test.ts` and the test of `rtc.ts`): the same inputs, the same answers. |
| `Tests/Cha7CoreTests/CallVideoTests.swift` | The video of a call: the frames go and come back, what is not a frame is nothing, the SDP of a change carries no address, and the caps follow the path. |
| `Tests/Cha7AppTests/RTCTests.swift` | The connection, with two connections of this Mac: the channel opens on both sides, a frame arrives whole, the offer of a voice call opens the audio line, and the statistics count the bytes of the audio that arrived. |
| `Sources/Cha7Core/Nearwire.swift` | The codes of Nearby, the pure part: the compact description of a session, the bytes it travels in, the tag that says who made it for whom, and the alphabet it is written in (base45). The port of the web's `lib/nearwire.ts`, byte for byte: a code made in the app opens in the browser. |
| `Sources/Cha7Core/P2PWire.swift` | The frames on the data channel of a P2P chat: a message, the arrival of one, a reaction and the end. The port of the web's `lib/p2pwire.ts`. |
| `Sources/Cha7Core/P2PChat.swift` | The P2P chat, the pure part: where the chat stands, why the last one ended and the words of that line, and the quote of a message (the web's `lib/p2p.svelte.ts`). |
| `Sources/Cha7Core/Share.swift` | What another app shares into cha7: the folder where it waits, the text of the message it makes and the note that says what came in (the web's `lib/sharein.ts`). |
| `Sources/Cha7App/Nearwire.swift` | The app's half of Nearby: the codes as they are made and taken, and the chat over the channel. No server is asked for, not even a STUN one. |
| `Sources/Cha7App/NearbyView.swift` | The screen of Nearby: the code on the screen, the camera that reads the other one's, and the chat that opens when the two find each other. |
| `Sources/Cha7App/AppModel+Nearby.swift` | The key a nearby chat with a contact uses: the key the two accounts share. |
| `Tests/Cha7CoreTests/NearwireTests.swift` | The codes of Nearby, against the vectors of the web's own format: the same description makes the same code and the same SDP there and here, and a code is read only by the contact it was made for. |
| `Tests/Cha7AppTests/NearwireTests.swift` | Nearby, with two chats of this Mac: the codes go back and forth, the two find each other over the local network with no server at all, and a message arrives on the other side. |
| `Tests/Cha7CoreTests/P2PChatTests.swift` | The P2P chat, the pure part: the quote of a message, the line that says how the last chat ended and the id of a message. |
| `Tests/Cha7CoreTests/ShareTests.swift` | What another app shares: the text of the message it makes and the note that says what came in, with the rules of both. |
| `Tests/Cha7AppTests/P2PChatFlowTests.swift` | The P2P chat that goes through the server, with two chats of this Mac: the offer goes, the other side joins, the two find each other, a message arrives, the tick comes back and the reaction travels. |
| `Sources/Cha7Core/AdminConfig.swift` | The server settings the admin can change: the six groups, the label, the unit, the hint and the allowed range of each one (the web's `shared/src/config.ts` and the `cfgGroups` of its admin panel). |
| `Sources/Cha7App/AdminView.swift` | The admin's screen: the usage of the plan, the settings of the server, the members of the account and the invites nobody has used (the web's "Me > Admin" tab). |
| `Sources/Cha7App/AppModel+Admin.swift` | The admin panel's half of the model: the calls to the registry (the members, the invites, the settings), the removal of a member, the deletion of an invite and the names the admin gives the members (this device only). |
| `Sources/Cha7App/AppModel+Invite.swift` | The invite link: the token is made here and never leaves (the registry only gets its hash), the proof that recognises the new member's hello is kept on this device, and the fragment carries the token and my contact (the web's `createInvite`). |
| `Sources/Cha7App/AppModel+DbKey.swift` | The database key and its wrapping: the key is made, wrapped for the PIN (with the inbox's half) and opened again, the rows and the media files are sealed with it and opened, and an interrupted change of the lock is finished (`mig`, the web's `finishMigration`). |
| `Sources/Cha7App/AppModel+LockBiometrics.swift` | The finger that opens the lock: the unlock secret in the system's Keychain, behind the biometry of this Mac, with the database key inside it. |
| `Sources/Cha7App/Connectivity.swift` | Whether this Mac has a way to the network, watched with the system's own path monitor: the lock screen has to say whether the PIN can be checked at all, and the socket is stopped while the app is locked. |
| `Sources/Cha7App/AppModel+ChatStates.swift` | The states the web draws in a chat: out of a group (the composer is replaced by the notice), the subtitle of a group with its number of members, an account that the server removed, and the empty list of each tab. |
| `Sources/Cha7App/AppModel+GroupPanel.swift` | The group panel's rules: the web's own words, the two-step confirmation of every destructive action, and the member that becomes a contact. |
| `Sources/Cha7App/AppModel+MessageActions.swift` | The actions of the message menu: `Reply privately` (the quote waits for the chat it belongs in), `Copy coordinates` and what the shared contact card offers. |
| `Tests/Cha7CoreTests/DbCryptoTests.swift` | The lock's crypto against the RFC's own vectors: the PIN's slow hash, the HKDF labels, the wrapping of the database key and the sealing of a row. |
| `Tests/Cha7CoreTests/MediaStoreTests.swift` | The files on disk: a file comes back byte for byte, and with the lock on it is sealed (with the mark that says so) and opened again. |
| `Tests/Cha7AppTests/LockSealingTests.swift` | The wrapped key: it opens with the PIN, it is wrapped again when the PIN changes, and the record says what it has to say. |
| `Tests/Cha7AppTests/ChatStatesTests.swift` | The states of the chat: the subtitle of a group, the notice of a group that was left, the account that is gone and the empty list of each tab. |
| `Tests/Cha7AppTests/GroupPanelTests.swift` | The group panel: the web's words, and the destructive action that waits for its second answer. |
| `Tests/Cha7AppTests/MessageActionsTests.swift` | The message menu: when `Reply privately` is offered, what the contact card does and the format of the copied coordinates. |
| `Tests/Cha7CoreTests/AdminConfigTests.swift` | The catalogue of the settings: every setting the panel shows is a setting the config has, and the range it shows is the range the clamp gives. |
| `Tests/Cha7CoreTests/AdminTransportTests.swift` | The admin's calls to the registry: the paths, the fields of the body and the signature over them (the settings, the removal of a member and the deletion of an invite). |
| `Tests/Cha7CoreTests/InviteTests.swift` | The three values of an invite (the hash the registry stores, the redeem and the proof) are three different things, and none of them is the token. |
| `Tests/Cha7CoreTests/GroupCallTests.swift` | The signalling of a group call: the payload, its rules and what the planner does with it (it is not a message). `
| `Tests/Cha7CoreTests/ModelGapsTests.swift` | The model: the drafts, the selection, the pinned message, the deleted-for-you bar, the panic PIN and the rest of the gaps the web client closes. `
| `Tests/Cha7CoreTests/Stage2BatchTests.swift` | The planner's rules, read back from the database: the dedupe (one message, one receipt), the preview and the unread count, the chat on screen (read) against the app in the background (unread, and a pop-up), a stranger (a request, no receipt, nothing said), a blocked contact (nothing at all), a receipt that only moves forward, an edit and a delete inside and outside their windows, a reaction stored and taken back, a message of a newer app (waiting only for someone trusted, for a few days, twenty per sender), a replay older than the retention, a hello with one of my own invites, and what another device of mine did (a read, a message, a sync). |
| `Tests/Cha7CoreTests/Stage2TextTests.swift` | The text of a message, against the web client's own vectors: the plain text of a chat-list line and the runs a bubble is drawn with. |
| `Tests/Cha7CoreTests/Stage2SocketTests.swift` | The ladder, the watchdog, the ledger and the no-key wait, against a clock the test moves by hand. |
| `Tests/Cha7CoreTests/Stage2DriverTests.swift` | The same socket on a live wire: a one-client WebSocket server on loopback (`NWListener`, a minimal RFC 6455), a real URLSession task, and every death a connection dies — every join proven by a frame the server counted, never by a nap. |
| `Tests/Cha7CoreTests/Stage2IntakeTests.swift` | The decrypt/store/ack pipeline against the live wire: a message this app sealed to itself arrives, is opened, stored and acked (with the server's seq); one for somebody else is acked but not stored; one the store could not keep is NOT acked, so it comes again. The keys over the wire: the hello makes a device with no chain publish one, and the server's answer confirms it. And the send out: a message to myself goes over the socket as a `self` frame and the server's `sent` status is the send's answer; an empty message never leaves the device. |
| `Tests/Cha7CoreTests/Stage2KeyRingTests.swift` | The keyring against a fixed clock: the chain a fresh device makes and publishes, the server's copy confirming it, the top-up, another chain on the server (the device asks its other devices), the handoff (`give`/`install`), the secrets of the epochs the chain still holds, the prune, and the peers' keys. |
| `Tests/Cha7CoreTests/IdleDeviceTests.swift` | The rule that asks about a device away for days: the three days, this device, the one connected now, the "not now", the admin's `forgetDays`, and the one away longest. |
| `Tests/Cha7CoreTests/DeviceNameTests.swift` | The names of the devices: the cleaning of a name, the newest change winning, the typed name beating the automatic one, and when this device has to tell its own name. |
| `Tests/Cha7CoreTests/Stage2DriverLoopTests.swift` | The driver (the owner of the REAL timers) against that server: the connect timeout, the ladder's floors as the driver actually sleeps them, a 4001 that ends `run`, stop as our own hang-up, onopen's frame order on the wire, and a poke cutting a wait short. |
| `Tests/Cha7CoreTests/Vectors.swift` | The reader for `Vectors/vectors.json` (`$CHA7_VECTORS` overrides the path). |
| `Tests/Cha7CoreTests/VectorsTests.swift` | The byte-exactness of the crypto against the web client. |
| `Tests/Cha7CoreTests/ProtocolVectorsTests.swift` | The byte-exactness of the strings and field lists. |
| `Tests/Cha7CoreTests/Stage1VectorsTests.swift` | The payload codec, the envelope parser, the config, a fresh chain — driven by `payloads`, `payload_rejects`, `unknown_payload`, `envelope_rejects`, `config`, `chain_fresh`. |
| `Vectors/vectors.json` | The golden vectors, generated. Regenerate, never hand-edit. |

## Running the checks

```bash
npm run vectors        # in the repository root: writes macos/Vectors/vectors.json
cd macos && swift test # 337 tests, every byte-exactness one driven by that file
```

The paste has two checks of its own:

```bash
# the parity of the rules: the web's own paste.ts, in a WebKit, against this port
cd macos && swiftc -o .build-c/paste-parity Sources/Cha7Core/Paste.swift \
  Sources/Cha7Core/HTMLTree.swift scripts/paste-parity/main.swift && .build-c/paste-parity

# the parity of the automatic backup: the web's own autobackup.ts, in node
cd macos && swiftc -o .build-c/autobackup-parity Sources/Cha7Core/AutoBackup.swift \
  scripts/autobackup-parity/main.swift && .build-c/autobackup-parity

# the parity of the swipe: the web's own swipe.ts, in node, against this port
cd macos && swiftc -o .build-c/swipe-parity Sources/Cha7Core/Swipe.swift \
  scripts/swipe-parity/main.swift && .build-c/swipe-parity

# the parity of the plan of a video: the web's own videoplan.ts, in node
cd macos && swiftc -o .build-c/videoplan-parity Sources/Cha7Core/VideoPlan.swift \
  scripts/videoplan-parity/main.swift && .build-c/videoplan-parity

# the parity of the tags of an mp3: the web's own stripId3, in node
cd macos && swiftc -o .build-c/id3-parity Sources/Cha7Core/Id3.swift \
  scripts/id3-parity/main.swift && .build-c/id3-parity

# the paste of the app, with the app's own code, over real text views
cd macos && swiftc -swift-version 6 -o .build-c/paste-field \
  -I .build-c/out/Products/Debug -L .build-c/out/Products/Debug -lCha7Core -lsqlite3 \
  -Xcc -fmodule-map-file=Sources/CSQLite/module.modulemap -I Sources/CSQLite \
  Sources/Cha7App/Pasteboard.swift scripts/paste-field/main.swift && .build-c/paste-field

# the icons: the web's own paths, drawn by the browser and by the app, and
# compared pixel by pixel (needs Chrome and node)
cd macos && swiftc -swift-version 6 -o .build-c/fa-parity Sources/Cha7App/FA.swift \
  Sources/Cha7App/SVGPath.swift Sources/Cha7App/FAIcon.swift \
  scripts/fa-parity/main.swift && .build-c/fa-parity

# the table of the icons, written again from the web's own fa.ts
cd macos && node scripts/fa-gen/gen.mjs
```

The transport suites open real loopback listeners and drive URLSession, and
XCTest's async bridge has been measured to wedge a whole run (the main thread
idle in the run loop, no output at all). When that happens, run the suites one
class at a time — `swift test --filter Stage2DriverTests`,
`swift test --filter Stage2DriverLoopTests` — or one test at a time with
`--filter Stage2DriverLoopTests/testPokeCutsTheWaitShort`. The tests are
independent by construction (each one owns its server, its session and its
port), so a wedged run is a harness problem, never a test that needs the
others.

`npm run vectors` is part of the contract on the TypeScript side: it runs 93
self-checks (the web client against itself) before it writes the file — 863 rows
in 52 sections — and a stale `vectors.json` is visible in `swift test` output
rather than being silently wrong, because the file carries the commit and the
protocol version it came from. (On the commit that regenerates it, the recorded
commit is the one before: the file is written before the commit exists.) Run
both after touching anything in `shared/src/` or `web/src/lib/` that touches
bytes.

## Stages

| Stage | What | Status |
|---|---|---|
| 0 | `Cha7Core`: crypto + protocol primitives, golden vectors, `swift test` | done |
| 1 | payload codec (the 19 payload types), envelope JSON, `config`, `Chain.fresh` | done |
| 2 | transport and storage: the 15 HTTP endpoints and 11 WebSocket frames, the socket's timing rules, SQLite (the system's) storage, media as files on disk | done — frames, rkey record, the transport contract, the socket (timing + execution), the timer-owning driver, the keyring, the decrypt/store/ack pipeline, the send, the database (binding + kv/seen/messages/contacts), the app's rows with the chat list, the message text (the preview's plain text), the batch planner, and the media files on disk. The codec follows the upstream's new payloads (the disappearing messages, the albums, the shared contacts and places, the pinned message) and the vectors prove them byte for byte. Out: the screens that draw them |
| 3 | UI: `NavigationSplitView`, `LazyVStack`, the web's own look (dark only, like the web) | done for the 1:1 text chat: the window, the chat list (search, requests, pin, mute, unread, the row's menu), the open chat (day and unread separators, bubbles with quotes, forwards, reactions, media, links, view once), the composer (quotes, edits, the retry ladder, the attach button and the pending panel, the view-once toggle, the drafts), the settings (with the panic PIN, the storage, the backup and the usage card), the first screen (the device link and the invitation), and the app's own lifecycle. The safety number is in too: the sixty digits, the QR code, the camera that reads the other person's code and the mark with its tick next to the name. And the clock: a device whose clock is off signs with the server's time instead of its own. The group chats are in too (creating a group, its members, the invitation, the per-member ticks), and so are the calls, the calls of a group and Nearby. Out: the starred screen |
| 4 | notifications and badge (no push: App Nap off), Keychain, backup file (that is where `scrypt` is used) | done: the notifications, the badge and the backup file (with its scrypt) are in, and the seed of the account lives in the Keychain (the system's login keychain, unlocked with it, never on another Mac) instead of in a line of the app's own folder. The seed is behind the fingerprint: the system asks for the finger and the answer opens the item, so the password of the Mac is never typed for cha7 |
| 5 | P2P chat and voice calls, WebRTC through SPM | the calls are in: the voice call of two people (the offer and the answer go as sealed envelopes, the audio is direct or through the relay), the calls of a group (the mesh of connections), the screen of the call, the ring, the camera that can be turned on in the middle of it, and the setting that hides the IP address. WebRTC comes through SPM (`stasel/WebRTC`): the one dependency of the package, and it travels inside the `.app` |

### Who consumes which vector section

`Stage 0` (tested today): `b64url`, `b64url_canonical`, `canonical`, `sha256`,
`sha512`, `hmac_sha256`, `hkdf_sha256`, `ed25519`, `ed25519_verify`,
`x25519_pub`, `ed_to_montgomery`, `to_montgomery_secret`, `x25519_shared`,
`xchacha20poly1305`, `xchacha20poly1305_reject`, `aead_reference`, `constants`,
`epochs`, `chain`, `rkey_record`, `rkey_record_rejects`, `rkey_get_bytes`,
`envelope`, `sealed`, `env_key_ok`, `blob`, `groups`, `names`, `file_names`,
`membership`, `auth_bytes`, `link`.

`Stage 1` (tested today): `payloads`, `payload_rejects`, `unknown_payload`,
`envelope_rejects`, `config`, `chain_fresh`.

`Stage 2` so far: the rkey record's parsed shape (the `parsed` column of
`rkey_record_rejects`); the frames have no vector section — their tests are
round-trips through both parsers plus the worker's own refusals. The socket's
timing (the ladder, the watchdog, the ledger) has no vector section either:
it is pinned against `inbox.ts` by running the TypeScript in node (the exact
arrays and waits are in "Sharp edges"), the loopback socket tests pin the
close-code mapping against URLSession's real behavior, and the driver loop
tests pin what the real Task.sleep'd schedule looks like on a live wire.
And the store has no section of its own: the web client's IndexedDB is not a
byte format, so what is pinned there is the rules on top of it — the `seen`
dedupe, one batch one answer, and the keys' JSON coming back key-for-key
through the port's own serializer. The text of a message does have one
(`text`): the plain text of a chat-list line and the runs a bubble is drawn
with, because the preview is a stored field and two clients that disagree on a
marker write two different previews for the same chat.

`Stage 4`: `scrypt` (three rows; the backup file is the only thing that wants
it, and a Swift scrypt is a day of work, not an hour).

Nothing consumes `constants` twice: it is the same `shared/src/protocol.ts`
limits, checked once so a limit that drifts fails something.

## Sharp edges found while building this

- **The database is a class with a lock, not an actor.** A prepared `SELECT`
  takes microseconds and an actor hop costs about the same, so `Db` serialises
  its callers with an `NSRecursiveLock` and every call is synchronous. What that
  buys is the rule a batch needs: a `transaction`'s body holds the lock from
  BEGIN to COMMIT, so nothing can write into the middle of it. The cost is that
  a long call blocks whoever else is writing, so the app keeps the big ones (an
  import, a 200-message batch) off the main thread.
- **An empty BLOB is not a NULL, unless you hand SQLite a nil pointer.**
  SQLite's bind returns NULL when the bytes argument is nil, and an empty
  Swift `Data` has no address of its own — so a zero-length blob is bound
  against a real one-byte buffer (`SQLite.swift`'s `emptyByte`), or a media row
  with no bytes comes back as "no media".
- **A prepared statement outlives a schema change.** `sqlite3_prepare_v2`
  re-prepares by itself, so the cache can keep the pointer across an
  `ALTER TABLE`; what it cannot survive is the table being gone, which answers
  `no such table` (the store's tests use exactly that to make a batch fail).
  `Row` columns, on the other hand, are only valid until the statement steps
  again: take what you need out of the row inside the closure.
- **XCTest's assertions on this SDK take non-async autoclosures**, so
  `XCTAssertEqual(await store.get(k), v)` does not compile: `await` on the line
  above and assert the local. (Worth knowing before a transport suite, where
  every check is one hop away.)
- **CryptoKit's Ed25519 sign is randomized on this OS.** Three calls with one
  key and one message give three signatures, all valid. The web client
  (@noble/curves) is deterministic per RFC 8032, and cha7 puts the signature on
  the wire, so signing is ours (`Ed25519.swift`) and only verification uses
  CryptoKit. Cost, release build on an Apple silicon laptop: **1.9 ms to sign**,
  **0.05 ms to verify** (CryptoKit's). Outgoing messages are the expensive
  direction: an afternoon of typing is nothing, a 10 000-message backup import
  is 19 seconds of signing and belongs off the main thread, while checking those
  same 10 000 signatures is half a second.
- **Two digits that were wrong and one property that caught them.** `p` is
  2^255 − 19, so limb 0 of `Field25519.p` ends in `ffed`, and the group order's
  limb 3 is `1 << 60`. A mistyped digit there leaves `3 * 3 = 9` perfect and
  every inverse wrong, so both have a test on the property (an element times its
  inverse is 1; the base point times the order is the identity) rather than on
  the digits.
- **`Field25519` is not constant-time and does not try to be.** It only ever
  sees public keys; the secret goes straight into CryptoKit's X25519 ladder.
- **Foundation does not deliver a 1013 close.** A close frame with the code
  1013 (the server's "wait N") arrives at the app as a 1006 with no reason:
  the code and the reason both go missing (measured with the harness: 1011
  arrives whole, 1013 does not). So the wait that comes with a *socket* close
  is not seen by the native app: it backs off with the ladder instead. The
  HTTP half of the wait does work, because the server sends `Retry-After`
  with the 429 and the 503 answers, and those are the same conditions (the
  daily limit and the rate limits).
- **The server can say "wait until 14:32".** The answer's `Retry-After` and
  the close 1013 "wait N" both start a wait, and a request to an inbox that is
  held is not sent at all. The waits are kept in the kv row `holds`, so a
  restart is not a new try. The web's own test of this is
  `scripts/wait-test.ts`; the Swift ones are `WaitTests.swift` (the pure
  half) and `WaitWiringTests.swift` (the wiring).
- **The payload is padded before it is sealed (protocol v5).** The frame is
  `[ length, 4 bytes ][ payload ][ zeros ]`, up to the smallest of six fixed sizes
  (512, 1024, 2048, 4096, 8192, 14340). The length and the zeros go inside the
  cipher, so nobody can change or probe them, and `open` checks the frame only
  after the cipher accepted all of it. One payload has exactly one frame: a
  frame that is off by a byte is not an envelope. The web's own test of this is
  `scripts/padding-test.ts`; the Swift one is `PaddingTests.swift`.
- **The server says which devices are connected now.** The `hello` frame carries
  `on` for each device (connected right now) and `forgetDays` (the admin's
  "forget a device not seen for"), and a `devseen` frame arrives when another
  device of the account connects: its "last seen" was rewritten, so the list
  this device holds calls it away while it is here. Both are read tolerantly —
  a server that does not send `on` means "not connected", and a `forgetDays`
  this app cannot use leaves the rule out instead of costing the whole hello.
  The `devseen` id is a device id (22 base64url characters), not a message id.
  The rule that asks about a device away for three days is the web's
  `idleDevice` (`Cha7Core/Devices.swift`).
- **A device's name never reaches the server.** It travels as a `sync` item of
  op `devname` to my own inbox, encrypted like everything else, and is kept on
  each device (the kv row `deviceNames`). The web reads the name out of the
  browser ("Chrome on Windows"); this one knows what it is ("cha7 for Mac").
  The rules are the TypeScript's, character for character: the newest `at`
  wins, a typed name beats the automatic one, and a name is one line of at
  most 40 characters without control or format characters. An item this app
  cannot read is left on the server for a newer app — a `devname` item that
  was not understood would have stayed there, one row per announcement — so
  the native decodes it and confirms it like any other message.
- **A message is confirmed with one frame, right after it is stored.** The
  server waits 1.5 s for the confirmation of a message it delivered live (0.5 s
  while the app is away) and writes a row when it does not come. The batch is
  stored in one transaction and confirmed with a single `ack` frame, and a
  message that could not be stored is not confirmed at all, so it comes again.
  The app says when it goes to the background (`away`), so the server waits
  the half second: the frame was in the socket and in the client's own list,
  but nobody sent it.
- **The chain is published with `first` once per account.** The first connect
  of a device without a chain makes one and publishes it with `first` (the
  server takes it only while it holds none); every connect after that tops
  the server up with `add`, or publishes nothing at all. The chain is on disk
  with `ok: true` once the server has taken it, so a restart is not a new
  `first`.
- **The signature covers the ciphertext.** `Envelope.seal` sets `ct` before it
  signs. The vector generator once signed a header whose `ct` was still
  `undefined`, and the TypeScript `canonical()` happily hashed the string
  "undefined": the signature verified for nobody. `sealed.sig_check` and the
  Swift `testSealingIsByteForByte` are what keeps that from coming back.
- **noble is stricter than CryptoKit in both directions.** Some non-canonical
  public keys noble accepts and CryptoKit refuses, and some that both refuse are
  a `null` in the vectors rather than an error, so rejections are recorded
  (`x25519_shared`, `ed25519_verify`) instead of being skipped.
- **Signing costs 256 doublings.** `EdwardsPoint.multiplied(byScalar:)` is the
  plain double-and-add: no window, no precomputed table, because a table is
  another thing to get wrong and 1.8 ms is not a problem worth a bug.
- **A JSON number is a double, not an integer.** The payload codec's first pass
  modelled integers as `Int` and printed them back as integers, and the vectors
  caught it on `dur: 12.5` — a half-second of audio that came back a half-second
  short. `JSONValue.number` is always a `Double`, and the structs that hold wire
  numbers (`dur`, `w`, `h`) hold `Double`. The one place an integer is required
  (`Number.isSafeInteger`) is `JSONValue.intValue`, which refuses fractions and
  anything past ±2^53.
- **Two length units.** The TypeScript caps are a mix of `s.length` (UTF-16
  units: names, snippets, SDP, thumbs) and `utf8(s).length` (text, captions,
  the payload itself). `utf16Len` and `utf8Len` in `PayloadDecode.swift` are
  those two measures; a scalar count matches neither.
- **`cleanFileName` and empty segments.** JS `"a\\".split(/[\\/]/).pop()` is the
  empty string, and a `split` chain that drops empty segments changes what the
  file name cleans to. The vectors' `file_names` rows are what pinned the fix.
- **A `msgs` frame is not atomic.** The strict reader refuses a frame with one
  unreadable envelope; `inbox.ts` does not — `onFrame` acks the junk (`junkKey`)
  and delivers the rest of the batch, because an envelope from before an app
  update waits on the server until a client that can read it connects.
  `ServerFrame.parse(_:droppingJunk:)` is the lenient read the app actually
  uses; the strict one is kept as the test oracle. Same reason the seq list is
  read as plain numbers, not safe integers: the client pairs them with the
  envelopes by position and never inspects them beyond "is it a number".
- **A 43-character key has four spellings.** The regex `/^[A-Za-z0-9_-]{43}$/`
  passes 64 of every 64 last characters, but 32 bytes need 256 bits and 43
  characters carry 258: only the 16 characters whose low 4 bits are clear name
  real bytes, and the worker's `isCanonicalPub` (and the web client's
  `canonB64url`) refuse the rest. A test fixture of `"a" × 42 + "b"` looks
  perfect and is refused by every parser that shares the rule — the transport's
  answer parsers all check canonicality, not just the shape.
- **URLSession's WebSocket code is `0` on a dropped line, not 1005.** A browser
  hands `onclose` a 1006 when the TCP dies with no close frame; URLSession
  throws (POSIX 57, "Socket is not connected") and leaves `closeCode` at 0.
  `InboxSocket.run` maps "no code on a dead line" (0 or 1005) to 1006 so the
  fate table sees the same number the web client's ladder sees — and a code
  the server CHOSE (1000, 4001) survives the mapping verbatim, which the
  loopback tests pin from both sides.
- **`NWConnection.receive` before `.ready` answers empty and stops.** It is not
  left outstanding: the handler fires with zero bytes, no error, not complete.
  A loopback server that reads once at accept never sees the handshake — the
  bytes only arrive once someone asks again from the ready state. (Measured
  against `URLSessionWebSocketTask` and written into the test server's read
  loop.)
- **An unmasked frame has no mask key to wait for.** A client frame is always
  masked, but URLSession answers a server ping with an UNMASKED pong, and a
  decoder that waits for the 4 key bytes regardless stalls forever on a
  complete 2-byte frame — every later frame piles up behind it. The test
  server's decoder returns "advanced" separately from "here is a text frame"
  for exactly this reason.
- **A send fired before the WebSocket task is open is dropped**, not queued:
  URLSession throws and the frame never reaches the wire. `InboxSocket`
  publishes `opened` (a one-shot gate) so a test's join frame goes out AFTER
  the upgrade — causal, never a nap.
- **The reconnect ladder and the watchdog constants are pinned by running the
  TypeScript.** `node` executed `inbox.ts`'s backoff array and no-key wait:
  floors `[500, 1000, 2000, 4000, 8000, 15000, 15000, 15000, 128000, 256000,
  300000, 300000]`, first no-key wait 300 s. If the TS ladder is retuned, the
  vectors/`Socket.swift` tests fail — rerun the node snippet, don't guess.
- **`poke` in the TypeScript does NOT shorten the running wait, it CUTS it.**
  `poke()` resets `attempt = 0`; with a socket it probes (short wait), and
  with NO socket it clears the reconnect timer (`clearTimeout(this.timer)`)
  and connects at once. What it never does is wait a *shorter* time: the
  wait is either left alone or cancelled outright, and no ladder number is
  drawn for it. A native "improvement" that kept waiting (or waited a
  fraction) would reconnect sooner than the web client does, and the ladder's
  floors would drift by a jitter band. The Swift driver's `nap` is a Task the
  poke CAN cut (`napTask?.cancel()`), and the ladder's own log proves the
  cut: no second number is ever drawn.
- **The driver's watchdog sleeps TO a deadline, not FOR a duration.** The
  TypeScript's `armProbe` re-arms with its own `waitMs` argument, and a
  resume shortens the armed deadline (`now + waitMs < probeUntil`). Sleeping
  `waitMs` from whenever a Task wakes re-inflates a resume's 4 s probe to 10
  s whenever the wake-up is late. `InboxDriver` reads `socket.probeDueMs` and
  sleeps exactly `due - now`.
- **A bounded event stream would stall the read loop.** The driver's one
  consumer hops onto the actor per event; while it does, the reader must keep
  draining URLSession. `InboxSocket.events` is `.unbounded` — the backlog a
  slow consumer can build is bounded in practice by the server's own batch
  caps, not by a buffer that drops frames nobody asked for yet.
- **The driver is an actor, and its timers hop.** Each public method runs to
  completion without interleaving (the web client's message loop, exactly),
  so `generation` and the ladder are plain `var`s. Every Task a timer arms
  calls back through an actor method before it acts — that hop IS the
  TypeScript's `if (this.ws === ws)` check, and a timer that wakes after its
  generation died finds the counter moved and says nothing.
- **`Task.cancel()` is not `clearTimeout`, and the difference is a hang-up
  that should not exist.** A cancelled `Task.sleep` RETURNS (it throws
  `CancellationError`, and `try?` swallows it) — the body after it keeps
  running. The TypeScript's `clearTimeout` means the callback NEVER RUNS.
  The driver had both: the connect timeout was cancelled as soon as the
  socket opened, and then it fired anyway and hung up on the connection it
  had just opened (the task's receive threw `NSURLErrorCancelled` right
  after the open, and the connect never reached the wire). Every timer in
  `InboxDriver` now propagates the cancellation (`sleepMs` throws) and each
  timer body treats the cancellation as the TS's `clearTimeout`: it says
  nothing.
- **The open is the delegate's word, not an optimistic guess.** The browser's
  `ws.onopen` fires when the HTTP upgrade COMPLETES, and that moment is
  what cancels the connect timeout (10 s) and starts the watchdog's clock.
  URLSession has no "ready state" for a WebSocket task, and `receive()` only
  speaks when a frame arrives — which never happens on a connection that
  hangs in the upgrade, exactly the case the timeout exists for. The only
  honest answer is
  `URLSessionWebSocketDelegate.urlSession(_:webSocketTask:didOpenWithProtocol:)`,
  so `InboxSocket.makeSession()` creates the session WITH that delegate:
  `URLSession.delegate` is read-only once the session exists. The reader
  does NOT wait for the open (the browser delivers `onmessage`/`onclose`
  from the first moment the socket exists, and the reader is what notices a
  death); only the driver waits for it.
- **`replace` is not the end of the loop.** The TypeScript's
  `replace(ws, now)` drops the current socket and reconnects: `now: false`
  (the connect timeout) with the usual backoff, `now: true` (a poke, a probe
  that died) at once, with the attempt reset. Only `stop()` (the TS's
  `closed`) and a final fate (4001/4003, the TS's `ended`) end the loop.
  A driver that treated every replacement as "stopped" would reconnect
  exactly once and then go quiet — the ladder's second floor would never be
  drawn.
- **The socket's event stream ends with the SOCKET, not with a
  connection.** The driver's life is longer than one connection's (it
  reconnects), so a dying connection must NOT finish the stream — the app's
  consumer would see the end and stop listening. But a socket nobody drives
  (a test, or an app that only wants one connection) has to be ended by
  hand, and a final fate ends it for good.
- **A `self` frame has three ways to not be answered, and they are the same
  answer.** The TypeScript's `sendSelf` resolves with the status the server's
  `sent` frame carries — and with 0 when there is no socket, when the
  connection dies, and when the 5 s `SELF_WAIT_MS` runs out. The caller falls
  back to HTTP on all three, so they are one answer, and the Swift driver
  resolves them the same way: the `sent` frame, the connection's death and
  the timer all go through ONE `resolveSelfWait`, and whichever arrives first
  wins (the second finds nothing to resume).
- **A `msgs` frame keeps its envelopes RAW.** The TypeScript's `onFrame`
  works on `f.envs` as it arrived and parses each envelope itself, because
  an envelope this app cannot read is still ACKED (by the `from`/`id` it
  carried — the `junkKey`) so the server stops offering it. A decoder that
  dropped the unreadable ones would leave them on the server for good, and
  a decoder that refused the whole frame would lose the good ones with
  them. `ServerFrame.messages` therefore carries `[JSONValue]`, and the app
  decides per envelope.
- **What became of each message decides the ack, and only that.** The
  TypeScript's three answers: `done` (stored, or dropped for good) is
  acked, `wait` (left on the server for a newer app) is not, and `failed`
  (could not be stored) is not — it comes again on the next connection
  instead of being lost.
- **The hello is where the keys come in line.** The TypeScript's `keysHello`:
  the inbox's clock is right (it just accepted a connect signed with it),
  so the chain is pruned there and nowhere else — a clock far in the future
  would delete keys that are still needed. The device then publishes its
  chain (`first` when it has none), asks its other devices for one when the
  server holds a different chain, and the app hears the state: `ready`,
  `waiting` or `starting`.
- **`kill()` cancels; it does not write a close frame.** URLSession's
  `.cancel` and `close(with: .goingAway)` both kill the read loop, but
  `goingAway` stamps 1001 on the task, and the fate table would read the
  driver's OWN hang-up as a server verdict. `kill()` cancels and `run()`
  reports 1000 for a generation that ended while its reader was between
  receives (the web client's `stop()` close).
- **A row read by position and a column list written by hand are two
  documents.** `Store.row` reads `r.text(11)`, and the SELECT says
  `peer, id, out, …`. Insert a column in the middle and the compiler says
  nothing while the media record starts reading the `have` integer as JSON
  (which it did: `MediaMeta?` came back nil, and the row looked like a text
  message). `Store.Column` names the indices and one test asserts the list
  itself, so the two cannot drift in silence.
- **The dedupe is a statement, not a lookup.** `INSERT OR IGNORE INTO seen`
  answers "was this (sender, id) already here?" by the rows it changed: 0
  means it was, and the frame is acked without writing a second row or a
  second receipt. The web client needs a `get` and a `Set` of its own for the
  same rule, because IndexedDB has neither IGNORE nor `changes()`.
- **A whole-row write must not erase a body it never read.** The web client's
  `put` rewrites the entire object for every change, and it can afford to
  because the object is what it loaded. Here a screen that stars a message
  hands over a `Message` with no payload in it, so `putMessage` ends with
  `body = COALESCE(excluded.body, messages.body)`: nil means "keep what is
  there", and an edit brings its own body. `have` is written in two places on
  purpose (its column, and inside the media record, where the web client keeps
  it); the column is what the download queue queries and what the reader
  believes.
- **A migration that deletes rows to look tidy has a bug in it.** Step 1
  wrote a message row for every delivery it saw, receipts and all. Step 2
  keeps all of them and gives them no `kind` — "not a bubble" is a fact about
  the row, not a row to throw away — and reads `kind`, `text` and the media
  record out of `body` with SQLite's own `json_extract`, so a photo stored by
  the previous build is still a photo. The old `at` (the server's stamp)
  becomes both `rcv` and the chat's `ts`, and the old `ts` (the sender's
  claim) becomes `sts`; that is what those two columns always meant, so the
  chat keeps its order across the upgrade.
- **`ALTER TABLE … RENAME` renames the table and leaves the index named.**
  The old `messages_by_peer_ts` stayed behind pointing at `messages_v1`, and
  the new table could not take the name. Drop the index by hand first. (A
  cached prepared statement survives the `ALTER` and answers `no such table`
  after the `DROP` — which is why migrations run before the app's own
  statements get made.)
- **ICU's anchors follow the search region; JavaScript's do not.** `^` (and
  `\A`) match at the beginning of the REGION in ICU, and JavaScript's `^`
  matches at the beginning of the STRING whatever `lastIndex` says. The web
  client matches its marker pattern against the remainder of the text after
  every pair it finds, so `^` means "the start of that remainder". Search a
  region that starts at `from` and "**a*" becomes a bold pair where the web
  client leaves it plain. The port searches the whole string and skips the
  matches before `from` — measured, not guessed (`\A` in a region at 1 matched
  at 1).
- **JavaScript's `\s` and `\b` are not ICU's.** JavaScript's `\s` includes
  U+00A0 and U+FEFF; ICU's does not, so a non-breaking space before a marker
  would bold a message here and not there. And JavaScript's `\b` counts only
  ASCII letters as word characters, so "éhttps://x.com" is a link in the web
  client and ICU's `\b` says it is not. The whitespace class is written out
  in full, and the URL's `\b` is a lookbehind over the ASCII set.
- **A preview is cut at 120 UTF-16 units, not 120 characters.** JavaScript's
  `slice` counts code units, so an emoji is two of them; Swift's `count`
  counts grapheme clusters and would be one. `NSString` counts the same
  units JavaScript does, which is why the text port is written in `NSString`
  and `NSRange` and not in `String` indices.
- **A fixture with a clock of its own.** The planner drops a message older
  than the retention (the web's rule), and the driver reads its clock from the
  socket. A fixture whose envelope is stamped in 2023 and a device whose clock
  says 2026 is a message the server would never send again — so the test that
  wants it stored has to give the driver that clock (`FakeClock`), the way the
  store's tests give the batch theirs.
- **Reading a chat is one transaction, and it happens BEFORE the lists are
  read.** The web client needs two writes for it — `markAllSeen` over the rows
  (`db.ts:722`) and a saved contact with `unread: 0` (`chats.svelte.ts:933`) —
  and a chat that got only the first keeps a badge over messages that are all
  read. `Store.markRead` does both in one transaction and answers with the ids
  that flipped, which is the body of the `read` receipt. And in `reload` it runs
  *first*: the chat list and the Dock badge are read out of the same rows
  marking seen rewrites, so reading them first paints a list one reload behind
  — a chat that stays at "2" on screen while its messages are already read.
- **The unread line belongs to the opening, not to the read.** The web client
  picks `unreadFrom` out of the rows it has just loaded and `readAll` clears
  them afterwards (`chats.svelte.ts:1500`), so the line survives the marking.
  Here one opening is one pass — the rows are marked in the same breath they are
  listed — so a line captured "after the read" is always captured from an
  already-read chat, which is to say: never. `AppModel.unreadPeer` remembers
  whose chat the current line is, so the marking does not erase it and the next
  message of the same chat does not move it.
- **An `environmentObject` only flows inward.** A modifier wrapped *around* the
  injection cannot see what it injects, so `RootView().cha7Lifecycle()
  .environmentObject(model)` dies at launch with "No ObservableObject of type
  AppModel found" — where `cha7Lifecycle` is itself a `ViewModifier` holding an
  `@EnvironmentObject`. Inject first, then wrap.
- **`scenePhase` is not "is the app in front".** A window of this same app that
  is not key (the settings window, a palette) reports `.inactive` while the
  person is still in cha7, and a background tab is a different thing from a
  window that is merely not key. `hidden` — the input the planner needs to
  decide unread-vs-read, and whether to pop a notification — is `scenePhase
  == .background || !NSApp.isActive`, from both sources, and the one asked last
  is the one believed (`NSApp.didResignActiveNotification` plus the phase). Get
  this wrong and the app marks everything read while the person is in Mail, or
  never marks anything read at all.
- **A photo is a file, and `have` is the column that says it is here.** The web
  client keeps the bytes in an IndexedDB object store; a Mac has a file system,
  and the user may want the file. `MediaStore` writes one file per blob, named
  by the blob's id, atomically (write, then move), in
  `~/Library/Application Support/cha7/media`, and seals the chunks with the id,
  the index and the count as associated data, so a chunk cannot move between
  files or positions. "Which files are missing" is then a query over `have`,
  where the web client walks every message it holds in memory.
- **An unpainted region of a snapshot is white, not a bug in the view.** The
  window's own bitmap captures what is drawn, and a SwiftUI region with no
  background of its own is left unpainted — it images as white in the PNG and
  as the window's material on screen. The log needed an explicit
  `Color(nsColor: .textBackgroundColor)` before its bubbles were visible at
  all; the composer band and the title bar still read white in the picture.
- **A bubble's colours are a pair, not two opacities of one.** An incoming
  bubble at 10 % of the label colour is invisible in dark mode: it is
  `Color(nsColor: .controlBackgroundColor)` (darker than the window there,
  lighter in the light theme) with `labelColor` text, and mine is
  `controlAccentColor` with white. The whole contrast story is
  appearance-dependent, which is why the snapshot is the check.
- **`NSEvent.keyCode` is `UInt16`.** A bare integer literal in a `case` is an
  `Int`, and "expression pattern of type 'Int' cannot match values of type
  'UInt16'" is what a key-code constant written as `static let returnKey = 36`
  answers. Write `static let returnKey: UInt16 = 36`.
- **The file goes up BEFORE the message that announces it.** The web client
  uploads the chunks in `payloadFor` (chats.svelte.ts:2292) and sends the
  message afterwards; a message that arrives first is a message with a photo
  that never loads. The upload is idempotent — the server keeps the chunk it
  has — so a retry after a crash is free, and a retry after a half-finished
  upload continues from the chunk that was refused.
- **A file's type is what the decoder says, not what its name claims.** The
  web reads the type off the browser's `File`; here it is the type ImageIO
  says the bytes are, and a picture whose type the protocol does not carry is
  re-encoded rather than sent. A picture with transparency stays a PNG: JPEG
  would flatten the alpha onto black, and a sticker with a black box around it
  is worse than a big file.
- **Reading a 40-megapixel picture is a second of work, and it is not the
  main thread's.** The preparation of a file runs in a detached task, which
  makes its closure `@Sendable`: what the test's closure writes into has to be
  safe to write from anywhere, so it writes into a locked recorder and not
  into a local `var`.
- **View once is a promise, and the order of it is the promise.** The content
  goes into MEMORY, the row is scrubbed and the file is deleted, and only then
  is anything shown: a crash between the scrub and the showing loses the
  content, which is exactly what "once" means. The sender's copy goes when
  the message leaves (not while it is still `sending` — that content is what
  would be sent), and the row keeps saying what it was, so the bubble can say
  `Photo · view once` and then `Opened`.
- **The device's id is TWENTY-TWO characters of base64url, not a UUID.** The
  server's rule is `/^[A-Za-z0-9_-]{22}$/` (`DEVICE_RE`), and a UUID is
  thirty-six characters with dashes in it — so the inbox answered the upgrade
  with a 400, the socket never opened, and the only sign of it was a connect
  that timed out with nothing in the log. The web client makes it with
  `toB64url(randomBytes(16))`; now so does this one.
- **The WebSocket upgrade carries the page's origin, and the signature is
  OVER it.** The browser sends `Origin` with the upgrade and the server checks
  it against `ALLOWED_ORIGINS` — but URLSession sends no `Origin` header of
  its own, so the request has to carry it. Without it the server answers 403
  and the handshake never completes. (The HTTP calls do NOT need it: only the
  upgrade checks it.)
- **A connect that times out says nothing about why.** The 10-second connect
  timeout is the browser's, and it is the same timeout whether the server
  refused the upgrade with a 401 or the line never opened. The reason is in
  the URLSession task's error — `didCompleteWithError` — and Foundation
  reports it there and nowhere else: the reader's `receive()` only throws
  later, when the connection is already gone.
- **BlockMix's output goes to its own buffer.** The mixed blocks are written
  back as the even blocks first, so writing them in place overwrites a block
  that has not been read yet. With r = 1 it happens to be safe, and the RFC's
  first vector has r = 1 — which is exactly how the mistake hid until the
  web client's own vectors (r = 8) said no.
- **A response with no body is a response.** `POST /inbox/<to>/send` answers
  **202 with nothing in it** — the status IS the answer, and the web client
  reads it that way. Reading "no data" as "no connection" made every send
  fail with `No connection.`, and the outbox retried it forever: the message
  stayed `sending` and the reason was nowhere on the screen.
- **The driver had no network.** The driver asks its `Net` for the send, the
  key lookup and the file upload; the app built a `Net` for itself and never
  gave it to the driver, so every one of those calls answered "No
  connection." — a failure that looks exactly like a dead line and is not one.
  The same was true of the membership certificate: without it the server
  answers **403**, and with the wrong shape of request the answer is **400**.
- **A message that can go alone stays in the queue.** The two answers are the
  web's: a failure that can go away (no network, a 5xx, a full inbox, a key
  that is too old) leaves the row `sending` and the ladder tries it again,
  and one that cannot (over 10 KB, not a contact key) leaves it `failed`,
  with the reason on the screen, waiting for a tap.
- **A fixture the wire's validators reject is not a test.** A blob id of 24
  characters instead of 22 makes the payload `.invalid`: the store wrote the
  row (it is handed the object, and it does not revalidate), and
  `payload(peer:id:)` answered nil forever after. The columns said "photo";
  the body could not be read back. Same trap as `b64("")` producing `""`.

## The app's own pictures

The app can draw itself, which is how the UI is checked without a person in
front of the screen:

```bash
cd macos
swift run Cha7App --selftest                          # the app layer, from a terminal
swift run Cha7App --snapshot=/tmp/cha7                 # the REAL window, as a PNG
swift run Cha7App --snapshot=/tmp/cha7 --appearance=light   # ...and the light one
./make-app.sh && open build/cha7.app                   # the app itself, as a .app
```

The snapshot writes one picture of each screen of the app: `window.png` (the
chat), `settings.png` (the account's own screen, which is a sheet — a sheet is a
window of its own, so it needs its own capture), `call-ringing.png` and
`call.png` (the call of two people: first the one that comes in, then the one
that is running), `call-light.png` (the same call with the light on:
the frame of colour around the screen), `group-call.png` (the call of a
group) and `nearby.png` (the nearby chat). The admin's panel is two of them
(`admin.png` and `admin-members.png`: it is a sheet of the settings sheet,
which is a sheet of the app), the invite card is another
(`settings-invite.png`) and the devices of the account are a third
(`devices.png`: the list with the name of each one, the one that is connected
right now, the question about a device that has been away for days, and the
rename of one of them open).
`--appearance=light|dark` picks the one to look at, because every
colour in the app is a named one that changes with it.

`ImageRenderer` cannot draw a view that AppKit backs (a `List`, a
`TextField`): it draws the 🚫 placeholder, so an offscreen render of the two
windows is a picture of nothing. The window itself is AppKit, so the honest
picture is the window's own bitmap (`Snapshot.swift`), and that is the one to
look at.


## Where the 1:1 stands

The chat 1:1 is nearly there. This is what is left, in the order that gives
the most for the least, with the web's own file to read for each one. Every
row says what the native already has and what it does not.

The full list, item by item, with the size of each one, is
**[TODO.md](TODO.md)** — the working checklist, ordered from small to large.
And the module-by-module matrix — every file of the web against its counterpart
here, with the state of each one — is **[PARITY.md](PARITY.md)**.

| What | In the web | In the native |
|---|---|---|
| Profile photo | `components/Avatar.svelte`, `shared/src/avatar.ts` | done: the encoder, the sending to every accepted contact, the photo in Settings (`AvatarEncoder.swift`, `AppModel+Avatar.swift`) |
| Voice notes | `lib/recorder.ts`, `lib/voicerec.svelte.ts` | done: the recorder, the wave of 48 bars (`Cha7Wave.swift`), the player and the draft (`VoiceRecorder.swift`, `VoicePlayerView.swift`) |
| One sound at a time | `lib/solo.ts` | done: a voice note, an audio file, a video or the media of a view-once that starts playing stops every other one that is playing (`Solo.swift`) |
| The tags of the attached files | `lib/transcode.ts`, `lib/transcode-video.ts` | done: a video goes as a video (H.264 + AAC in an MP4, at most 720p and 30 frames a second) and an audio as an audio (AAC in an m4a), both re-encoded, so the tags and the metadata of the original stay here (`VideoPlan.swift`, `MediaConvert.swift`, `Id3.swift`) |
| Disappearing messages | `lib/expire.ts` | done: the four choices per chat, the default for new chats, the sweep (`Expire.swift`, `AppModel+Timer.swift`) |
| Export a chat | `lib/export.ts` | done: `.txt` and `.json` (`ChatExport.swift`, `AppModel+Export.swift`) |
| The account’s devices | `components/Devices.svelte` | done: the list, the “forget”, the link with its code and QR, and the name each device is given (`AppModel+Devices.swift`, `AppModel+DeviceNames.swift`, `DevicesView.swift`) |
| Text size | `lib/textsize.ts` | done (`TextSize.swift`) |
| The QR of my contact link | `components/LinkCard.svelte` | done (`Cha7QR` in `SettingsView.swift`) |
| Delete my account | the home page | done (`AppModel+DeleteAccount.swift`) |
| Edit a photo before sending | `lib/photoedit.ts`, `components/PhotoEditor.svelte` | done (`PhotoEdit.swift`, `Pixelate.swift`, `PhotoDraw.swift`, `PhotoEditorView.swift`) |
| Auto-download of files | the setting in the home page | done (`cha7AutoDownload` and the three choices) |
| Send a location | the `loc` payload | done (`AppModel+Place.swift`) |
| Share a contact card | the `loc` payload | done (`ShareContactSheet.swift`) |
| Archive a chat | `lib/chatfilter.ts` | done (the `archived` column, the menu item, the “Archived” entry) |
| A date picker in the chat | the “Calendar” tool | done (`AppModel+DateJump.swift`) |
| The connection log | `lib/diag.ts` | done (`AppModel+Diag.swift`) |
| Hide cha7 in the app switcher | `lib/cover.ts` | done (`AppModel+Switcher.swift`) |
| A gallery of one chat | `components/MediaGallery.svelte` | done (`AppModel+Gallery.swift`, `ChatGalleryView.swift`) |
| Import WhatsApp / Telegram | `lib/importer.ts` | done (`Importer.swift`, `ImportView.swift`) |
| Automatic backup to a folder | `lib/autobackup.ts`, `components/AutoBackup.svelte` | done: the copy of the account written into a folder of one's own, every day or every week, the last four files kept, the key in the system's Keychain and the passphrase asked once, the first copy written at once (`AutoBackup.swift`, `AppModel+AutoBackup.swift`, `AutoBackupView.swift`) |
| The swipe on a bubble | `lib/swipe.ts` | done: a horizontal drag moves the bubble, the hint says what the drag would do, and letting go answers, edits or deletes (`Swipe.swift`, `MessageBubble.swift`). The web only swipes with a finger; here the drag is the trackpad's, and what the drag used to do (select the text) is the double click, which also moved to the row, as in the web |
| The paste that keeps the formatting | `lib/paste.ts`, `ChatView.svelte`'s `onPaste` | done: the HTML of the clipboard read as Markdown, the links without their trackers, the files and the pictures on their way as attachments, and the plain words when there is no formatting to keep (`Paste.swift`, `HTMLTree.swift`, `Pasteboard.swift`) |
| Forwarding | `lib/forward.ts`, `chats.svelte.ts` (`forwardMany`) | done: up to 30 messages to up to 3 chats, ticked in a panel of its own, and a file that goes to several chats uploaded once, for the people of all of them (`Cha7Core/Forward.swift`, `AppModel+Forward.swift`, `ForwardPickerSheet.swift`) |
| The icons | `lib/fa.ts`, `components/Icon.svelte` | done: the icons of the interface are the system's now (SF Symbols, `SFSymbols.swift`), and the marks of the brand (the logo, Nearby, P2P) keep the paths of the web's Font Awesome, read by the app's own reader of the SVG paths, at the size of the text and in the color of the line (`SVGPath.swift`, `FA.swift`, `FAIcon.swift`). The radio and the checkbox are drawn the way the web draws them (they are native controls there); the wave of a voice note, the thumbs up of the reaction and the list of the connection log keep the system's drawing, because the web has no page for them |
| The text of the chat | `lib/text.ts`, `lib/markdown.ts` | done: a link to a known site is drawn as its label (`YouTube · video`), a long link is cut in the middle, a message of one emoji is drawn large and without a bubble, and the white space nobody meant is left out (`TextLinks.swift`, `TextEmoji.swift`, `Markdown.swift`) |
| Push notifications | `lib/push.ts` (the service worker) | NOT DONE, ON PURPOSE: the user decided against it. The app shows local notifications only |
| Groups | `lib/groups.ts`, `components/NewGroup.svelte` | done: the signed state, the planner (the state, the messages, the reactions, the receipts per member), the screens (creating a group, the panel of its members, the invitation with Join / Ignore) and the per-member ticks. The group calls (`gcall`) are in too: the mesh of WebRTC connections between the members of the call |
| Calls | `lib/call.svelte.ts`, `lib/rtc.ts` | done: the rules are in the core (`CallRules.swift`, `CallVideo.swift`, checked against the web's own tests), the connection and the media are in `RTC.swift`, the state machine is in `Calls.swift` and the screen in `CallView.swift`. The `p2p` payload is answered, the relays are asked of the server with a signed request, and the camera can be turned on in the middle of the call |
| The admin's panel | `components/Home.svelte` ("Me > Admin"), `shared/src/config.ts` | done: the usage of the plan, the 16 settings of the server (by groups, with their range and their default), the members (with the name the admin gives them, kept on this device) and the invites nobody has used (`AdminConfig.swift`, `AdminView.swift`, `AppModel+Admin.swift`) |
| The invite link | `components/Home.svelte` ("Me > Invite"), `lib/api.ts` | done: the token stays on this device (the registry only gets its hash), the proof that recognises the new member's hello is kept here, and the link carries my contact (`AppModel+Invite.swift`, `Membership`) |
| Nearby (P2P without a server) | `lib/near.ts`, `components/P2PNear.svelte` | done: the codes are the web's own (the same bytes, the same tag and the same base45, so a code made here opens in the browser), the connection asks no server at all (not even a STUN one), the chat goes over the data channel in the web's own frames, and the screen opens from the header of the chat. Left: the files over that channel |

**The twelve gaps of the parity matrix are closed.** The GIF goes animated
when it fits, the avatar in the chat list is the photo, the row carries the
timer and the `@` badge, the mentions are highlighted, the photo viewer zooms
and drags and walks the album, the gallery has its five tabs and cleans up per
chat, the file says "Removed from this device" and "Asked your other
devices…" (and can ask the other devices), the group says who opened the
view-once, the queue keeps the controls, the notice opens the chat, the app
unlocks with the finger, and the local database is encrypted at rest.

**The one deliberate difference: the emoji are old school.** A reaction is
drawn as its text emoticon (`:)` `<3` `:D` `:P` `o_O` `:'(`), and that is all
six of them, so a reaction is never left as a colour picture. The conversion
happens only where the user picks one: the pill under a message and the menu
that opens when a message is selected. The text of a message is drawn as it
was typed, emoji included, exactly as the web draws it (a message of one emoji
is drawn large and without a bubble, as a picture, because that is the web's
`bigEmoji`). On the wire nothing changes: the reactions and the messages still
carry the emoji the web uses, so the other app sees exactly what it would see
from the web. The table is in `Cha7Core/TextEmoji.swift` (`emoticons`) and it
is one line per reaction.

The two debts are settled:

- The settings screen used to promise that the message text, the photos, the names
  and the account key are encrypted at rest; the local SQLite is plain text. The
  text now says what is true: the window is covered while the lock is on. And
  the local database is encrypted like the web’s: `Cha7Core/DbCrypto.swift` and
  `Store.setDbKey`/`recryptAll` seal the rows with XChaCha20-Poly1305 while the
  lock is on, and open them again when it is taken off. The media files go with
  them: `MediaStore.setDbKey`/`recryptAll` seal the photos and the videos on
  disk with the same key (a sealed file carries the `cha7m1` mark and does not
  open without the key), exactly as the web does with `sealMedia`.
- The refusal counter of the clock is wired into the app (`Cha7Core/Refusals.swift`):
  after five 401s in a row the requests the app makes by itself (the key lookups)
  wait a quarter of an hour, and a person coming back to the app makes it try at
  once.

The handover note for the next team is **[HANDOVER.md](HANDOVER.md)**.

## Not here yet

Three things, and only three.

**The push notifications.** On purpose: the user decided against them. The app
shows local notifications only; the web's service worker, the thing that takes
a push while the tab is closed, has no counterpart on a Mac.

**The passkey of the browser.** The item in the Keychain is the macOS
stand-in for the browser's passkey, and the one-tap restore comes back with
it. But the item needs the provisioning profile with the iCloud Keychain
entitlement, which is the developer's own and lives outside this repository,
so a Mac without it cannot write one.

**The pieces that are the browser's.** The install prompt, the reload when
the web client is updated and the cover of a phone's app switcher are the
web's own and have no counterpart here. (The cover of the Mac's app switcher
is here: `AppModel+Switcher.swift`.)

Everything else of the web client is in: the chat list, the open chat, the
bubbles (quotes, forwards, reactions, media, links, view-once), the composer
(with its queue and retry ladder), the settings, the calls, the calls of a
group, Nearby, the P2P chat that goes through the server (with its files over
the channel), the screen of a call shared, the video of the calls drawn, the
files over a nearby chat, the attachments of an import, the share target, the
admin's panel and the invite link. The full list, item by item, is in
**[TODO.md](TODO.md)**, and the only line still open there is the push
notifications.

The planner is in (`Batch.swift`): the contact's preview and unread count, the
receipts, the edits and deletes with their windows, the dedupe, and the `wait`
rule that leaves a message from a trusted contact on the server for a newer app
(`web/src/lib/batch.ts`). The store is in: the driver's `IncomingStore` and the
keyring's `KeyStore` are one SQLite file, and the payload codec has been in
since Stage 1, so `Envelope.open`'s bytes go straight into `Payload.decode` and
into the `body` column. The media files are in (`MediaStore.swift`): a
received blob is decrypted chunk by chunk into
`~/Library/Application Support/cha7/media/<blob id>`, and the row's `have`
column is what says it is there. The other way round is in too: the file that
is going out is read, its facts are taken (the size of a photo, the length of
an audio, a 40 px preview), the chunks are sealed and put to the recipient's
inbox, and only then does the message that announces it go out.

The groups are in too: the state is signed and judged (`GroupFlow.swift`),
kept in the chat's own row, and the planner takes it, with the messages of the
members, their reactions, their receipts and their lines. A message of mine in
a group goes out once per member, and the row keeps what happened with each
copy (`mem`), which is what the ticks say. The screens are there as well:
creating a group, the panel of its members, the @mentions in the composer, and
the invitation that asks before I am in a group that already existed.

The wrong clock is fixed: the app asks the server what time it is (the
cheapest file there is) before it signs anything, learns the difference from
the answers it gets anyway (the `Cha7-Now` header, the `Date` one), and
signs everything — the timestamp in a signature, the epoch of the rotating
keys, a message's time, the edit and delete windows — with the corrected
clock. The correction is remembered, so a device whose clock was wrong starts
right, and Ajustes says how far off it is ("This device's clock is 1 hour
fast. cha7 corrects for it; setting the time automatically is better."). The
refusal counter is wired too (`Cha7Core/Refusals.swift`): after five 401s in
a row the requests the app makes by itself wait a quarter of an hour, and a
person coming back to the app makes it try at once.

The safety number is in: the sixty digits (SHA-512 over the two account keys,
twelve groups of five, the same on both sides), the QR code that carries them
(the system's own generator, the web's without a dependency), the camera that
reads the other person's code (the web's SafetyScan, with its four answers) and
the mark — the contact's row, the tick next to the name in the list and in the
chat's header, and the sync frame that carries it to my other devices. The
scanner needs the packaged app: a program run from a terminal has no bundle,
and the system's camera question is asked to a bundle.

The Keychain is in: the seed of the account is the system's own item
(`app.cha7.mac`), and the row in the database keeps only what is not secret
(the name, the certificate, the admin flag, when the account was made). An
install from before the Keychain has its seed moved out of the row the first
time it opens; a row that says there was an account but no seed anywhere says
the key is gone, and the app then asks to link this device again instead of
making a different account (whose messages would stay unreadable for ever).

And the finger is in front of it: the system asks for the fingerprint (or
the face, or the password of the Mac) and the answer is what the Keychain
gets, so the person never types the password of the Mac for cha7
(`Biometrics.swift`, `SeedGate`, `SeedGrant`). A finger that is not put
on is not a lost account: the app shows the screen that asks again
(`FingerprintView.swift`). The item belongs to the certificate the app is
signed with, and that certificate does not change from build to build, so
the Mac is not asked for its password after every change of the code
(`make-app.sh` signs with a real identity when this Mac has one).

And what the web has that this app still does not have, measured against the
upstream commit `ba6e956` (the list is in **[TODO.md](TODO.md)**, with the
web file each gap points at):

- **The screen of the starred messages.** The column and the payload are
  here; the list that shows them is not. The web has no such screen either
  (`starred(peer)` is not called by any of its own components), so there is
  nothing to copy: a list of starred messages would be a feature of more.
- **The admin panel of the web.** The app has the usage card (read only)
  and nothing else of the admin: the screen that changes the server's
  settings, and the one that shows who is a member of it, are not here.

`Package.swift` has no dependencies on purpose
— XChaCha20-Poly1305, the Edwards→Montgomery conversion and (later) scrypt are
the only three things CryptoKit does not give us, and two of the three are in
here.
