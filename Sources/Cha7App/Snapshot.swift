// The app's own picture of its real windows.
//
// `ImageRenderer` cannot draw a view that AppKit backs (a `List`, a
// `TextField`): it draws the 🚫 placeholder. The window itself is AppKit, so
// the window's own bitmap is the honest picture — what a user would see.
//
// Run: swift run Cha7App --snapshot=/tmp/cha7-shot --origin=…
//
// The app starts, waits for the window to settle, writes the PNG and exits. A
// sheet is its own window hanging on the one that presents it, so the settings
// screen needs its own call (`sheet(to:)`) — a picture of the main window is a
// picture of the chat with the sheet in front of it.

import AppKit
import SwiftUI

@MainActor
enum Snapshot {
    /// The app's own window: the key one, or the first that is on screen.
    @discardableResult
    static func window(to path: String, except skip: NSWindow? = nil) -> Bool {
        let window = [NSApp.keyWindow, NSApp.mainWindow]
            .compactMap { $0 }.first { $0 !== skip }
            ?? NSApp.windows.first { $0 !== skip && $0.isVisible && $0.contentView != nil }
        guard let window else { return false }
        return capture(window, to: path)
    }

    /// The sheet that is open, if there is one: the settings screen, which lives
    /// in a window of its own (`sheetParent` says whose).
    @discardableResult
    static func sheet(to path: String) -> Bool {
        guard let sheet = NSApp.windows.first(where: { $0.sheetParent != nil }) else {
            print("snapshot: no sheet is open")
            return false
        }
        return capture(sheet, to: path)
    }

    private static func capture(_ window: NSWindow, to path: String) -> Bool {
        guard let view = window.contentView else { return false }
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
