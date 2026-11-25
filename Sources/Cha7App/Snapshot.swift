// The app's own picture of its real window.
//
// `ImageRenderer` cannot draw a view that AppKit backs (a `List`, a
// `TextField`): it draws the 🚫 placeholder. The window itself is AppKit, so
// the window's own bitmap is the honest picture — what a user would see.
//
// Run: swift run Cha7App --snapshot=/tmp/cha7-shot --origin=…
//
// The app starts, waits for the window to settle, writes the PNG and exits.

import AppKit
import SwiftUI

@MainActor
enum Snapshot {
    /// The window as it is, to a PNG.
    static func window(to path: String) -> Bool {
        // The window with the app's content: the key one, or the first that
        // has a size (a window that is not on screen yet has none).
        let window = NSApp.keyWindow ?? NSApp.windows.first { $0.contentView != nil }
        guard let window, let view = window.contentView else { return false }
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        guard let rep else { return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try png.write(to: URL(fileURLWithPath: path))
            return true
        } catch {
            print("snapshot: \(error)")
            return false
        }
    }
}
