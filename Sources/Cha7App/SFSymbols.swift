// The icons of the system, for the icons of the interface.
//
// The web draws its icons with the paths of Font Awesome (web/src/lib/fa.ts,
// carried in FA.swift) and the app drew the same ones, exactly, so the two
// looked the same. On a Mac the system has its own icons for the very same
// jobs, and they are the ones a person expects: the gear of the settings, the
// paperclip of the attachment, the trash of the delete, the arrow of the
// send.
//
// The rule of the glass refactor (macos/UI-UX.md, step 7):
//
//   - The icons of the INTERFACE are the system's: they are drawn by the
//     system, with its weight, its shadow and its light and dark mode.
//   - The icons of the BRAND stay the web's: the logo, Nearby and P2P are
//     cha7's own marks, and they are drawn with Font Awesome.
//
// So the name of the web's icon is looked up here: when there is a system
// icon for that job, the system draws it; when there is not (or when it is a
// mark of the brand), the web's path is drawn, as it always was.
//
// The mapping is deliberately small: only the jobs a Mac has an icon for.

import SwiftUI

/// The web's icon names and the system icon that does the same job.
enum SFSymbols {
    /// The system icon for that name of the web, if there is one.
    ///
    /// nil when the icon is a mark of the brand (p2p, nearby, the logo), or
    /// when the system has nothing for that job (broom, the device, the box
    /// with the check): those keep the drawing of the web.
    static func symbol(for name: String) -> String? {
        map[name]
    }

    /// The names of the web that the system draws.
    static var names: [String] { Array(map.keys).sorted() }

    private static let map: [String: String] = [
        // The settings and the account.
        "gear": "gearshape",
        "sliders": "slider.horizontal.3",
        "user": "person",
        "group": "person.3",
        "chats": "bubble.left.and.bubble.right",
        "add-user": "person.badge.plus",
        "key": "key",
        "verified": "checkmark.seal.fill",
        "shield": "lock.shield",
        "device": "desktopcomputer",
        // The window's own buttons.
        "close": "xmark",
        "more": "ellipsis",
        "search": "magnifyingglass",
        "check": "checkmark",
        "back": "chevron.left",
        "left": "chevron.left",
        "right": "chevron.right",
        "up": "chevron.up",
        "down": "chevron.down",
        "undo": "arrow.uturn.backward",
        "archive": "archivebox",
        "ban": "nosign",
        // The messages.
        "send": "paperplane.fill",
        "forward": "arrowshape.turn.up.right",
        "reply": "arrowshape.turn.up.left",
        "attach": "paperclip",
        "edit": "pencil",
        "trash": "trash",
        "copy": "doc.on.doc",
        "file": "doc",
        "crop": "crop",
        // The media.
        "image": "photo",
        "photos": "photo.on.rectangle",
        "play": "play.fill",
        "stop": "stop.fill",
        "music": "music.note",
        "waveform": "waveform",
        "qr": "qrcode",
        "eye": "eye",
        "download": "arrow.down.to.line",
        // The calls.
        "phone": "phone",
        "phone-off": "phone.down",
        "mic": "mic",
        "mic-off": "mic.slash",
        "speaker": "speaker.wave.2",
        "screen": "display",
        // The clock and the places.
        "timer": "timer",
        "clock": "clock",
        "calendar": "calendar",
        "location": "location",
        "light": "lightbulb",
        // The alerts.
        "warn": "exclamationmark.triangle",
        "pin": "pin",
        "mute": "bell.slash",
    ]
}

/// The system icon, at the size of the text around it.
///
/// The size of the web's icon is the size of the text next to it (the web
/// draws them at 1em), and that rule is kept: the system scales the symbol
/// the same way, and the app's own text size still moves it.
struct SfIcon: View {
    /// The name of the symbol, as the system names it.
    let name: String
    /// The height of the icon, in points: the size of the text.
    let height: CGFloat
    /// The weight of the drawing: the system's own, at the weight of the text.
    var weight: Font.Weight = .regular

    init(_ name: String, height: CGFloat, weight: Font.Weight = .regular) {
        self.name = name
        self.height = height
        self.weight = weight
    }

    var body: some View {
        // A symbol is a template: the system draws it in the color of the
        // environment, which is the same rule the web's "currentColor" has.
        Image(systemName: name)
            .font(.system(size: height, weight: weight))
            .frame(width: height, height: height)
    }
}
