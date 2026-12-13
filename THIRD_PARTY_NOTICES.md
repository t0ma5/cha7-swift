# Third-party notices

cha7 for Mac is licensed under the GNU Affero General Public License
v3.0 only (see [LICENSE](LICENSE)). It carries the following third-party
works, each under its own license.

| Component | Version | License | Used for |
|---|---|---|---|
| [WebRTC](https://github.com/stasel/WebRTC) (Google's framework, built for macOS) | pinned in `Package.resolved` | BSD-3-Clause | The peer connections of the calls: the camera, the microphone and the media |
| [Inter](https://github.com/rsms/inter) | 5.3.0 | SIL Open Font License 1.1 | The interface's font (`Resources/InterVariable.ttf`) |
| [Font Awesome Free](https://fontawesome.com) icons | 7.3.1 | CC BY 4.0 | The icons of the interface (`Sources/Cha7App/FA.swift`, generated from the web client's own paths) |

Notes:

- **WebRTC (BSD-3-Clause):** the framework is fetched by SwiftPM from
  Google's own repository of the browser's framework and travels inside
  the app bundle (`make-app.sh` copies it into `Contents/Frameworks`).
  Its licence text ships in the checkout of the package
  (`.build/checkouts/WebRTC/LICENSE`). BSD-3-Clause is compatible with
  the AGPL-3.0 (one-way: the combined work is under the AGPL, WebRTC's
  own files keep their licence and notices).
- **Inter (OFL-1.1):** © The Inter Project Authors. The font files are
  used unmodified, and the licence travels with them
  (`Sources/Cha7App/Resources/Inter-OFL.txt`).
- **Font Awesome Free icons (CC BY 4.0):** "Font Awesome Free" icons by
  Fonticons, Inc., https://fontawesome.com/license/free. Only SVG path
  data is used; the generated file keeps this attribution in its header.

The system frameworks the app uses (CryptoKit, SwiftUI, AppKit,
WebKit, AVFoundation, UserNotifications) are Apple's, and are part of
the operating system. The system's SQLite is public domain
(https://sqlite.org/copyright.html).
