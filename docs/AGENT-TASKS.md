# Tasks for an AI agent: polish cha7 for Mac

This file is a work order for a coding agent running on a Mac with macOS 26
and Swift 6.2 (Xcode 26). Each task names the problem, where it is, what to
do, and how to know it is done. They came out of a review of `main` at
`133a2eb` (14 December 2026); line numbers may have moved a little since.

## Read first

- **The reference is the web client.** The cha7 repository
  (github.com/t0ma5/cha7) is the source of truth for the protocol:
  - `shared/src/*.ts`, especially `protocol.ts`;
  - `web/src/lib/e2e.ts`, `backup.ts` and `keys.ts`;
  - `DOCS.md`.

  Anything that crosses the wire, a backup or a device link must stay
  byte-exact with it. When in doubt, read the TypeScript, not this file.
- **Ground rules:**
  - **Only `main`.** Never push another branch. Commit on `main`, push
    when `swift build` and `swift test` pass locally.
  - **Small commits:** one task per commit, the message saying what changed
    and why.
  - **No AI attribution** in commits (no `Co-Authored-By` or similar
    trailers).
  - **No backwards compatibility** with old protocol versions or formats:
    all clients update together.
  - **CI must stay green.** If a push turns it red, fix that before the
    next task.
- **Checking:**
  - `swift build`, then `swift test` (about 13 minutes, most of it the
    scrypt vectors).
  - For anything visible, also `swift run Cha7App --snapshot=/tmp/cha7`
    and `--appearance=light`. Compare the pictures before and after, and
    update `docs/screenshots/` when a screen changes for good.
- **Docs:** update `README.md`, `docs/PARITY.md` or `docs/ROADMAP.md` in
  the same commit when a task changes what they say.

## Order

1. A1, A2, A3 (security and the default server)
2. B1 (warnings)
3. C1 to C6 (the screens you see most)
4. A4, A5, A6
5. C7 (windows)
6. D1 (live round trip, which can start any time the owner's test server
   is up)

---

## A. Correctness and security

### A1. Sign with CryptoKit, delete the hand-written signing

- **Problem:** `Sources/Cha7Core/Ed25519.swift`. The scalar
  multiplication (around lines 182-191, double-and-add that branches on
  the scalar bits) and `ScalarModL` (`reduce`, `multiplied`, `add`) branch
  on secret data. Every signature runs the account's secret scalar and the
  secret nonce through them, so signing time leaks key bits to another
  process on the same Mac.
- **Do:**
  - Make `Ed25519Signer.signature(for:)` (around line 236) use
    `Curve25519.Signing.PrivateKey(rawRepresentation: seed)`. CryptoKit's
    raw private key is the same 32-byte RFC 8032 seed the web uses.
  - Remove the hand-written signing path. Keep whatever is still needed
    for the Edwards-to-Montgomery conversion.
- **Note:** CryptoKit's Ed25519 signatures are randomised (hedged), so they
  differ from the web's for the same message. That is fine: verification
  is what must agree, not the signature bytes. Check that no test or vector
  compares signature bytes, and change any that do to verify instead.
- **Done when:**
  - every signing test passes;
  - a signature made here verifies with the web's `ed25519.verify`
    (`zip215: false`): add a vector or a test that checks this;
  - no code path signs with the old field arithmetic.

### A2. No hard-coded server

- **Problem:** `Sources/Cha7App/AppModel.swift:22` has
  `defaultOrigin = "https://cha7.pages.dev"`, used at lines 90, 605, 740
  and 1600. Anyone building the app would talk to the owner's instance by
  default.
- **Do:**
  - The origin comes only from what the person gives: the invite link,
    the device link, the contact link, or the backup file (which records
    it).
  - No default at all: before an account exists, the first screen asks
    for an invite or device link, and takes the origin from its host.
  - Keep the origin in the store as now.
  - Any place that needs an origin before one is known shows the "paste
    your invite" screen instead of falling back.
- **Done when:**
  - `grep -rn "pages.dev" Sources` finds nothing outside sample data and
    placeholders;
  - a fresh run with no store asks for a link;
  - joining with an invite from instance X talks only to X.

### A3. App lock on: no plain text reaches the disk

- **Problem:** `Sources/Cha7Core/Store.swift` (the triggers around lines
  470-495, `kvSealInsert` and `kvSealUpdate`, and the matching ones for
  messages and contacts). Rows are INSERTed or UPDATEd in the clear, then
  a trigger rewrites them sealed. With `journal_mode = WAL`
  (`SQLite.swift:499`), the plain value sits in WAL frames and freed pages.
  There is no `PRAGMA secure_delete`.
- **Do:**
  - While the lock is on, seal in Swift before the statement runs, so the
    plain value is never part of any INSERT or UPDATE. The triggers become
    a safety net that raises an error if a plain value arrives while
    locked.
  - Turn on `PRAGMA secure_delete = ON`.
  - When the lock is turned on, after re-sealing existing rows, run
    `PRAGMA wal_checkpoint(TRUNCATE)` and `VACUUM`, so old plain pages are
    gone from the file.
- **Done when:** a test sets a lock, writes a message, a contact and a kv
  value with a marker string, closes the database, and finds the marker
  nowhere in the `.sqlite`, `-wal` or `-shm` files (raw bytes search).

### A4. Strictness like the web

- **Unknown payload type:** `Sources/Cha7Core/PayloadDecode.swift`
  (around line 49) treats any present `t` as "from a newer cha7". The web
  (`readPlain` in `web/src/lib/e2e.ts`) treats it as unknown only if `t` is
  a string of 1 to 32 characters. Otherwise it is junk, and junk is acked
  and dropped. Match that.
- **Edwards-to-Montgomery:** `Sources/Cha7Core/Field25519.swift`
  (`Montgomery.uCoordinate`, around line 199) converts any 32 bytes. The
  web's noble `toMontgomery` first decodes the point and throws if it is
  not on the curve or y >= p. Decode first, return nil otherwise.
- **Signature verification:** check that `Identity.verify` (or whatever
  verifies Ed25519) refuses non-canonical public keys and signatures the
  same way noble does with `zip215: false`. Add vectors for:
  - s >= L;
  - a non-canonical R;
  - a non-canonical public key;
  - a small-order public key.
- **Done when:** the new cases have tests, and each refusal matches the
  web's answer.

### A5. Test vectors from a script anyone can run

- **Problem:** `Tests/Cha7CoreTests/vectors.json` says it was made by
  `scripts/vectors.ts` (`npm run vectors`) at cha7 commit `51ccadc`. That
  commit and that script are not in the cha7 repository, so nobody else
  can regenerate or extend the vectors. They also cover only the smallest
  padding size.
- **Do:**
  - Give the owner the generator script, to commit to cha7 as
    `scripts/vectors.ts` with an `npm run vectors` entry. The owner commits
    it; this repo only receives the output.
  - Extend it with:
    - one envelope per padding size (512, 1024, 2048, 4096, 8192, 14340);
    - refusals for `v: 4`, a `ct` of an unpadded length, a frame with
      non-zero padding, and a length prefix that names another size.
  - Regenerate `vectors.json` and make `PaddingTests` read its cases from
    the vectors instead of hand-written ones.
- **Done when:**
  - the script is in cha7;
  - the header of `vectors.json` names a commit that exists;
  - every padding size and refusal is tested from the vectors.

### A6. Wipe secrets and test the passphrase

- **Wipe secrets where Swift allows:**
  - the one-time X25519 secret;
  - the ML-KEM shared secret;
  - the HKDF input;
  - decrypted backup keys.

  The web does `fill(0)` after use. Use mutable buffers, zero them in
  `defer`, and avoid copies into `Data` where it can be helped.
- **The scrypt `blockMix`** passes array base addresses out of their
  `withUnsafe…` closures, which is undefined behaviour. Restructure it so
  every pointer is used inside its closure.
- **Passphrase test:**
  - Move the backup key derivation (`AppModel+Backup.swift` lines 102 and
    194, `AppModel+AutoBackup.swift` line 85) into one function in
    `Cha7Core`.
  - Add a test that a full-width passphrase (`ｐａｓｓｗｏｒｄ１２３４`)
    derives the same key as `password1234`. This is the NFKC rule the web
    uses.
- **Done when:** these tests pass, and the address sanitiser
  (`swift test -Xswiftc -sanitize=address`) runs the scrypt tests clean.

---

## B. Code health

### B1. Warnings to zero, then fail on warnings

- **Problem:** CI prints about 112 distinct warnings (82 in `Sources`).
  Most are:
  - unused results and unused values;
  - unnecessary type annotations on constants;
  - Sendable captures in concurrent closures;
  - deprecated calls:
    - `AVAsset` `naturalSize`, `nominalFrameRate` and `preferredTransform`
      (use `load(...)`);
    - `kSecUseAuthenticationUIFail` (use an `LAContext` with
      `interactionNotAllowed = true`).
- **Where most are:**
  - `Cha7Core/Importer.swift`;
  - `Cha7App/MediaConvert.swift`;
  - `Cha7App/AppModel+Groups.swift`;
  - `Cha7App/RTC.swift`;
  - `Cha7Core/Account.swift:131`.
- **Do:**
  - Fix them for real. Don't silence them with `_ =` unless the result
    truly doesn't matter, and then say why in a comment.
  - Then add `-warnings-as-errors` to the CI build (`swift build
    --build-tests -Xswiftc -warnings-as-errors`), so new ones can't come
    back.
- **Done when:** CI builds with no warnings and fails on a new one.

### B2. Large files

`AppModel.swift` (2,194 lines), `MessageBubble.swift` (1,943),
`SettingsView.swift` (1,400) and `Composer.swift` (1,247) are large. Don't
split them as a task of their own. When a task below touches one, move the
part it touches into its own file if that makes the change clearer.

---

## C. Screens

Check each one on the snapshots, dark and light. The web client is the
visual reference: open it next to the app (the owner's instance, or the
demo at `/demo.html` of any cha7 instance).

### C1. The open chat has no header

- **Problem:** in `docs/screenshots/chat.png` and `chat-list.png` the
  chat pane starts with an empty band: no contact name, photo,
  disappearing timer, call buttons or menu.
- **Do:** a header like the web's:
  - the photo (or initial) and the name;
  - the timer under the name when disappearing messages are on, and
    "N members" for a group;
  - on the right: search, media, the calendar, P2P chat and call where
    they apply. On a narrow window these collapse into a "…" menu sized
    to its content.
  - A click on the name or photo opens the chat info, and clicking the
    name again closes it.
- **Done when:** every chat snapshot shows the header, and the chat info
  opens and closes from it.

### C2. Settings: the explanation text covers the form

- **Problem:** in `docs/screenshots/settings.png` a block of explanation
  text is pinned at the bottom of the window, over the File backup form
  (the passphrase fields are cut off).
- **Do:** text belongs to its section, in the scrolling content, not in an
  overlay. Also cut it down. The web says each thing in one or two short
  sentences; see the web's Backup tab texts:
  - "Your account exists only on this device…";
  - "Choose a passphrase to encrypt the file. Forgetting it makes the file
    useless."
- **Done when:** nothing overlaps at any window height, and the text
  matches the web's.

### C3. The empty band at the top of the sidebar

- **Problem:** there are about 80 points of empty space above "cha7".
- **Do:** use the unified, transparent title bar, so the sidebar's title
  row sits level with the traffic-light buttons.

### C4. The chat list

- **Selected chat:** today it is black. Make it the web's lighter row
  with a 3-point green bar on its left edge.
- **Search field:** it has a green border all the time. Show the green
  border only while it has focus.
- **Filter pills:** All, Unread and Groups are centred, as in the web.

### C5. The bubbles

- **Reactions:** they show as text (":) 2"). Show the emoji and its count,
  as in the web.
- **Emoji-only message:** its time and ticks float far away. Keep them
  next to the emoji.
- **Albums:** a photo album leaves a large empty area to its right, and
  the "…" button floats far away. Size the bubble to the grid.
- **Jumping to a quoted message:**
  - the green ring around the original must not be cut off at the list's
    edge;
  - the jump must land even when older messages load meanwhile;
  - the ring starts when the message is on screen and lasts 2 seconds.

  Same as the web's fix of 14 December 2026: `landOn` in
  `web/src/components/ChatView.svelte`.

### C6. Devices

Every device has the monitor icon, the iPhone too. Pick the icon from the
device's name: "iPhone" or "Android" gets a phone, "iPad" a tablet,
anything else a computer.

### C7. Settings, Admin and Devices as windows

Steps 6 and 8 of `docs/UI-UX.md`:
- Settings as the app's `Settings` scene (Cmd+,);
- Admin and Devices as windows of their own, not sheets of a sheet.

Keep every setting where the web has it, and keep the snapshots working.

---

## D. Live round trip

### D1. A full session against a real server

The owner will set up a separate test instance of cha7 and send its
address and an invite. Never test against the members' instance. Against
the test instance, with the web client on another device:

1. Join with the invite.
2. Messages both ways: text, a reply, an edit, a delete, a reaction, a
   receipt.
3. A photo, an album, a voice message and a file, both ways.
4. A group of three, with one member on the web.
5. A voice call and a video call.
6. Disappearing messages, and view once.
7. A file backup made here, restored on the web, and the other way round.
8. Linking a device, from the web to here and from here to the web.
9. The app lock on, then a restart.

For each step, write what happened in `docs/ROADMAP.md`, fix what breaks,
and take "alpha" out of the README only when every step passes.
