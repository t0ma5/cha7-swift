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

    /// The whole window, with its title bar: the picture that shows the
    /// header — the chat's name and the tick next to it.
    @discardableResult
    static func wholeWindow(to path: String) -> Bool {
        // The main window, not a sheet: the sheet is a window of its own and
        // has no title bar.
        let window = NSApp.windows.first { $0.contentView != nil && $0.isVisible && $0.sheetParent == nil }
        guard let window, let frame = window.contentView?.superview else { return false }
        return capture(frame, to: path)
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

    /// The sheet scrolled down, as a person would scroll it: the settings
    /// screen is taller than any window, so the picture of its lower half is
    /// the sheet after a scroll.
    @discardableResult
    static func sheetScrolled(by points: CGFloat, to path: String) -> Bool {
        guard let sheet = NSApp.windows.first(where: { $0.sheetParent != nil }) else {
            print("snapshot: no sheet is open")
            return false
        }
        return scroll(sheet, by: points, to: path)
    }

    /// The sheet of a sheet: the admin's panel hangs on the settings window,
    /// so it is a window of its own on top of it.
    @discardableResult
    static func nestedSheet(to path: String) -> Bool {
        guard let sheet = nestedSheetWindow() else {
            print("snapshot: no sheet of a sheet is open")
            return false
        }
        return capture(sheet, to: path)
    }

    /// The sheet of a sheet, scrolled down.
    @discardableResult
    static func nestedSheetScrolled(by points: CGFloat, to path: String) -> Bool {
        guard let sheet = nestedSheetWindow() else {
            print("snapshot: no sheet of a sheet is open")
            return false
        }
        return scroll(sheet, by: points, to: path)
    }

    /// The window of the sheet that hangs on another sheet.
    private static func nestedSheetWindow() -> NSWindow? {
        NSApp.windows.first { $0.sheetParent?.sheetParent != nil }
    }

    /// The scroll of a sheet, and its picture.
    private static func scroll(_ sheet: NSWindow, by points: CGFloat, to path: String) -> Bool {
        guard let scroll = firstScrollView(in: sheet.contentView) else {
            print("snapshot: the sheet has nothing to scroll")
            return false
        }
        let doc = scroll.documentView
        let maxY = max(0, (doc?.frame.height ?? 0) - scroll.contentView.bounds.height)
        let target = min(max(0, scroll.contentView.bounds.origin.y + points), maxY)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: target))
        scroll.reflectScrolledClipView(scroll.contentView)
        // Let the scrolled content be drawn.
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        return capture(sheet, to: path)
    }

    /// The first scroll view inside a view, however deep.
    private static func firstScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView { return scroll }
        for sub in view.subviews {
            if let found = firstScrollView(in: sub) { return found }
        }
        return nil
    }

    private static func capture(_ window: NSWindow, to path: String) -> Bool {
        guard let view = window.contentView else { return false }
        return capture(view, to: path)
    }

    /// The picture of any view: the window's own content, or the frame around
    /// it (which is what carries the title bar).
    private static func capture(_ view: NSView, to path: String) -> Bool {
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

    /// The popover that is open, if it is one: the menu of a message is a
    /// panel of its own, and its picture is the proof that its lines draw.
    @discardableResult
    static func popover(to path: String) -> Bool {
        let main = NSApp.mainWindow
        let panels = NSApp.windows.filter { $0 !== main && $0.isVisible && $0.contentView != nil }
        guard let panel = panels.last else {
            print("snapshot: no popover is open")
            return false
        }
        return capture(panel, to: path)
    }
}
