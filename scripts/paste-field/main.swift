// The paste of the composer, with the app's own code.
//
// This harness runs the real code of the app (Sources/Cha7App/Pasteboard.swift)
// against the real core, and pastes into the text views the composer is made
// of: the text view of the message box, and the editor of a single-line field
// (a caption), which is what a one-line SwiftUI field is on a Mac.
//
// It checks the web's rules: the Markdown of a copied page, the links
// without their trackers, the files and the pictures of the clipboard, and
// the plain words when there is no formatting to keep.
//
//   swiftc -swift-version 6 -o .build-c/paste-field \
//     -I .build-c/out/Products/Debug -L .build-c/out/Products/Debug -lCha7Core \
//     -lsqlite3 -Xcc -fmodule-map-file=Sources/CSQLite/module.modulemap \
//     -I Sources/CSQLite Sources/Cha7App/Pasteboard.swift scripts/paste-field/main.swift
//   .build-c/paste-field

import AppKit

var failures = 0

@MainActor
func check(_ name: String, _ got: String?, _ want: String?) {
    if got == want {
        print("ok    \(name)")
    } else {
        failures += 1
        print("FAIL  \(name)")
        print("        got:  \(got ?? "nil")")
        print("        want: \(want ?? "nil")")
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Pasteboard.install()

/// The clipboard, as the person copied it.
@MainActor
func put(_ plain: String?, _ html: String?) {
    let board = NSPasteboard.general
    board.clearContents()
    if let plain { board.setString(plain, forType: .string) }
    if let html { board.setString(html, forType: .html) }
}

/// The paste, done the way the system does it: the method that the Edit menu
/// and ⌘V both call.
@MainActor
func paste(_ view: NSTextView) {
    view.perform(NSSelectorFromString("paste:"), with: nil)
}

/// The composer says which of its boxes is pasting.
@MainActor
func composer(_ target: Pasteboard.Target, files: @escaping ([URL]) -> Void = { _ in },
              image: @escaping (Data, String) -> Void = { _, _ in }) {
    Pasteboard.take(target, owner: UUID(), files: files, image: image)
}

/// A box with nothing in it.
@MainActor
func freshBox(_ width: CGFloat = 320) -> NSTextView {
    NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 90))
}

// ---------- the message box ----------

put("a b", "<p>a <strong>b</strong></p>")
composer(.message)
let box = freshBox()
paste(box)
check("the message box takes the Markdown", box.string, "a **b**")

put("one\ntwo", "<ul><li>one</li><li>two</li></ul>")
composer(.message)
let list = freshBox()
paste(list)
check("the Markdown of a list", list.string, "- one\n- two")

// The links lose their trackers, even with no HTML at all.
put("see https://example.com/page?fbclid=abc now", nil)
composer(.message)
let links = freshBox()
paste(links)
check("the links lose their trackers", links.string, "see https://example.com/page now")

// Nothing changes: the words go in as they are.
put("plain words", nil)
composer(.message)
let plain = freshBox()
paste(plain)
check("a plain paste is left alone", plain.string, "plain words")

// The box of the web is a textarea: it takes the plain words, never the
// rich text of the clipboard.
put("one\n\ntwo", "<p>one</p><p>two</p>")
composer(.message)
let rich = freshBox()
paste(rich)
check("the box takes the plain words", rich.string, "one\n\ntwo")

// ---------- the caption (one line) ----------

put("one two", "<p>one</p><p><strong>two</strong></p>")
composer(.caption)
let caption = freshBox(200)
paste(caption)
check("the caption keeps one line", caption.string, "one two")

put("one two", "<p>one <strong>two</strong></p>")
composer(.caption)
let caption2 = freshBox(200)
paste(caption2)
check("the caption takes a one-line Markdown", caption2.string, "one **two**")

// ---------- the field editor (the one-line field of SwiftUI) ----------

let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 140),
                   styleMask: [.titled], backing: .buffered, defer: false)
let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 320, height: 24))
win.contentView?.addSubview(field)
win.makeKeyAndOrderFront(nil)
RunLoop.current.run(until: Date().addingTimeInterval(0.4))
win.makeFirstResponder(field)
RunLoop.current.run(until: Date().addingTimeInterval(0.4))
if let editor = field.currentEditor() as? NSTextView {
    put("a b", "<p>a <strong>b</strong></p>")
    composer(.message)
    paste(editor)
    check("the field editor takes the Markdown", editor.string, "a **b**")
} else {
    failures += 1
    print("FAIL  the field editor exists")
}

// ---------- the files and the pictures ----------

let fileURL = URL(fileURLWithPath: NSTemporaryDirectory() + "cha7-paste-test.txt")
try? "hola".write(to: fileURL, atomically: true, encoding: .utf8)
var taken: [URL] = []
let board = NSPasteboard.general
board.clearContents()
board.writeObjects([fileURL as NSURL])
composer(.message, files: { taken = $0 })
let filesBox = freshBox()
paste(filesBox)
check("the files of the clipboard are taken", taken.first?.lastPathComponent, "cha7-paste-test.txt")

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                           isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
let png = rep.representation(using: .png, properties: [:])!
var picture: String? = nil
board.clearContents()
board.setData(png, forType: .png)
composer(.message, image: { _, ext in picture = ext })
let pictureBox = freshBox()
paste(pictureBox)
check("the picture of the clipboard is taken", picture, "png")

print(failures == 0 ? "Todo igual." : "\(failures) fallo(s)")
exit(failures == 0 ? 0 : 1)