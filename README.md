# cha7 for Mac

The native macOS client of [cha7](https://github.com/t0ma5/cha7), an
invite-only messenger that is end-to-end encrypted and that you host
yourself. The web client, the server and the shared protocol live in
their own repository; this one is the Mac app, written in Swift and
SwiftUI.

The two clients speak the same protocol, byte for byte: the same keys,
the same envelopes, the same padding, the same names, the same rules.
The core here is checked against the web client's own test vectors, and
the harnesses in [`scripts/`](#keeping-the-parity-with-the-web-client)
run the web's own TypeScript against this port and compare the answers.

> **Status: alpha.** The protocol is proven against the web client, but
> this app has not yet been verified end to end against a live server.
> See [Status](#status) for what that means and what is missing.

## Screenshots

| | |
|---|---|
| ![The chat list](docs/screenshots/chat-list.png) | ![A chat](docs/screenshots/chat.png) |
| The chat list, with the unread counts and the filters. | A chat, with the bubbles and the composer. |
| ![Settings](docs/screenshots/settings.png) | ![Devices](docs/screenshots/devices.png) |
| The settings. | The devices of the account, with their names. |

The pictures are taken by the app itself: `swift run Cha7App
--snapshot=<dir>` writes one per screen.

## Requirements

- **macOS 26** (the SDK that carries CryptoKit's ML-KEM-768, which every
  envelope of protocol v5 is sealed with).
- **Swift 6.2** (Xcode 26).
- Nothing else: the core has no dependencies at all, and the app has
  one (the WebRTC framework the browser's is built from, fetched by
  SwiftPM and pinned in `Package.resolved`).

## Build and run

```bash
git clone https://github.com/t0ma5/cha7-swift.git
cd cha7-swift

swift build                # builds everything
swift run Cha7App          # runs the app (a plain window, no Dock icon)
./make-app.sh              # builds build/cha7.app: the real app bundle
open build/cha7.app
```

The app bundle is the one to ship: it has its own Info.plist, its icon,
the share extension and a signature, so macOS treats it as an app (Dock
icon, menu bar, window that comes forward). `make-app.sh` signs it with
a Developer ID identity if this Mac has one and falls back to an ad-hoc
signature if it has none; set `CHA7_SIGN_IDENTITY` to choose one.

The share extension (`Cha7Share`) hands a shared photo, a file or a
text to the app. It works out of the box: with a shared app group (which
needs a provisioning profile of your own) the two write in the group's
folder, and without one the extension writes in the app's own folder,
which it can reach as the same person.

## Tests

```bash
swift test                 # 1073 tests
```

No server, no network, no account: the tests are the protocol's own
vectors, the storage, the rules of the names, the planner of the
messages, the waiting, and the screens' own pieces. They run in about
four minutes, most of it the scrypt vectors.

## How this is laid out

| Target | What it is |
|---|---|
| `Cha7Core` | The protocol and the crypto, with no user interface at all: the payload codec, the envelope (X25519 + ML-KEM-768, XChaCha20-Poly1305), the signatures, the padding of protocol v5, the storage, the names of the devices, the planner of the messages and the wait the server asks for. It links CryptoKit, URLSession and the system's SQLite. Nothing else. |
| `Cha7App` | The app itself: SwiftUI, and nothing else. The window is the only part of the port that is not a library. It carries the WebRTC framework for the calls. |
| `Cha7Share` | The share extension: another app shares a photo, a file or a text into cha7. |
| `Cha7CoreTests` | The protocol's tests, against the vectors. |
| `Cha7AppTests` | The parts of the app that can be checked without a window. |

The rule the port follows: whatever has to be byte-exact with the web
client lives in `Cha7Core`, and `Cha7Core` knows nothing about
SwiftUI. The screens read the core and draw what it says.

## Keeping the parity with the web client

Two things keep this client and the web one in step.

**The vectors.** `Vectors/vectors.json` is the web client's own output
(`npm run vectors` in the web repository): the payloads, the envelopes
and the answers of the rules, as bytes. The core's tests check itself
against them, so a mistake shows up as a failing test and not as a
message that silently fails to decrypt.

**The harnesses.** `scripts/` runs the web's own TypeScript and
compares its answers with this port's, rule by rule: the paste, the
automatic backup, the swipe, the plan of a video, the tags of an mp3,
the icons (the browser's picture against the app's, pixel by pixel).
The web decides: if the two disagree, the port is the one that is
wrong.

They need a checkout of the web client (`CHA7_WEB_REPO`), and the
commands are at the top of each script:

```bash
CHA7_WEB_REPO=../cha7 swiftc -o .build-c/id3-parity \
  Sources/Cha7Core/Id3.swift Sources/Cha7Core/Protocol.swift \
  scripts/id3-parity/main.swift
.build-c/id3-parity             # compares
.build-c/id3-parity --write     # writes the web's answers as vectors
```

The map of the whole thing, module by module, is in
[`docs/PARITY.md`](docs/PARITY.md).

## The protocol, in a few lines

Every message is sealed with X25519 and ML-KEM-768 together, and then
with XChaCha20-Poly1305 under a key that only the two devices know. The
server never sees a key: it stores sealed envelopes, passes them along
and deletes them once they are delivered.

Protocol v5 pads every payload to one of six sizes before it is sealed
(`512`, `1 KB`, `2 KB`, `4 KB`, `8 KB`, `14 KB`), so the server
cannot tell a receipt from a short message, or a photo from a text. The
server can also say how long to wait, and the app waits that long
(`Cha7Core/Wait.swift`).

The rest of the protocol is the web client's, unchanged: the rotating
keys, the safety numbers, the invites, the groups, the passkey backup,
the names of the devices, the sync between the devices of an account.

## Status

**What is in.** The chat list, the open chat and its bubbles (quotes,
forwards, reactions, media, links, view-once), the composer with its
queue and its retries, the settings, the calls (voice and video), the
calls of a group, Nearby, the P2P chat through the server, a screen
shared in a call, the gallery of a chat, the photo editor, the import
from WhatsApp and Telegram, the export of a chat, the app lock, the
backups, the admin's panel, the devices of the account (with their
names, the one that is connected right now, and the one that is away for
days), the link for another device, and the share target.

**What is not, and why.**

- **Push notifications.** On purpose: the app shows local notifications
  only. The web's service worker, the thing that takes a push while the
  tab is closed, has no counterpart on a Mac.
- **The browser's passkey.** The item in the Keychain is the macOS
  stand-in for the browser's passkey, and the one-tap restore comes
  back with it. Writing one needs a provisioning profile with the
  iCloud Keychain entitlement, which belongs to the developer and is
  not in this repository, so a Mac without that profile cannot write
  one.
- **The pieces that are the browser's.** The install prompt, the reload
  when the web client is updated, and the cover of a phone's app
  switcher have no counterpart here. (The cover of the Mac's app
  switcher is here.)

**Not verified yet.** The app has never completed a full session against
a live server: the protocol is proven against the web client's own
vectors and harnesses, but the round trip against a real instance is
still to be done. The roadmap is in [`docs/ROADMAP.md`](docs/ROADMAP.md).

## Resources

```
Resources/Info.plist            the app's Info.plist
Resources/Share-Info.plist      the share extension's
Resources/cha7.entitlements     the keychain access group (needs a profile)
Resources/cha7.icns             the icon (make-icon.sh makes it again)
```

The app's icon and the icons of the interface are the web client's own
(the Font Awesome paths, generated into `Sources/Cha7App/FA.swift`), so
the two clients look the same. The font is the web client's too
(Inter, SIL OFL 1.1, with its licence in the resources).

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md): how to build, how to test, the
rules of the code, and how a change reaches the web client (the
protocol is shared, so a change that touches it touches both).

## Security

This app holds keys and messages. Report a problem privately, not in an
issue: [SECURITY.md](SECURITY.md).

## Licence

GNU Affero General Public License v3.0 only. See [LICENSE](LICENSE). The
third-party works it carries are listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

The web client and the server are in
[t0ma5/cha7](https://github.com/t0ma5/cha7), under the same licence.
