// The app switcher: what the system keeps of cha7 while it is not in front.
//
// The port of the web client's `lib/cover.ts` ("Hide cha7 in the app
// switcher") and of the switch in the home page that turns it on.
//
// A Mac has no app switcher over the windows (Cmd+Tab is over the apps),
// but it has the same problem: the system keeps a picture of the windows
// (the screen saver, the Mission Control thumbnails, the screenshot of the
// last screen). So the rule is the web's: while cha7 is in the background, a
// plain cover (the logo on the background colour) lies over everything, and
// it goes when the app is back in front.

import Foundation
import SwiftUI
import Cha7Core

/// The cover of the app, and the switch that says whether it is wanted.
///
/// One shared object: the setting is the app's, and the cover is on every
/// window of it.
@MainActor
final class SwitcherState: ObservableObject {
    /// Whether the cover goes up when the app is in the background.
    @Published var hideInSwitcher: Bool = false
    /// Whether the cover is on screen right now.
    @Published var covered: Bool = false

    /// The one the app has.
    static let shared = SwitcherState()

    /// The key it is kept under (the web's `HIDE_SWITCHER_KEY`).
    static let key = "cha7-hide-switcher"

    /// Reads the switch at startup.
    func load() {
        hideInSwitcher = UserDefaults.standard.bool(forKey: Self.key)
    }

    /// Turns it on or off, and remembers it.
    func set(_ on: Bool) {
        hideInSwitcher = on
        UserDefaults.standard.set(on, forKey: Self.key)
        if !on { covered = false }
    }

    /// The app went to the background: the cover goes up, if it is wanted.
    func backgrounded() {
        guard hideInSwitcher else { return }
        covered = true
    }

    /// The app came back: the cover goes away.
    func foregrounded() {
        covered = false
    }
}

/// The cover itself: the logo on the background colour, over everything.
///
/// It is drawn by the window's root view, so it is on every window of the
/// app and it is the last thing anybody sees before the app goes.
struct AppCover: View {
    var body: some View {
        ZStack {
            Cha7Palette.bg
            Cha7Logo(size: 72)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
