// The paste that keeps the formatting, and the one that takes the files.
//
// The web client's composer listens to the `paste` event (`ChatView.svelte`'s
// `onPaste`): a file on the clipboard goes out as an attachment, and the text
// copied from a page is pasted as Markdown, with the trackers out of the
// links (`pasteClean`).
//
// On a Mac every paste ends in the same place: `NSTextView.paste(_:)`, the
// method that the Edit menu and ⌘V both call. That method is what this file
// listens to, and only while the composer has the focus: the fields
// elsewhere in the app (the search of the chat, the settings) keep pasting
// the way they always did.
//
// The rule of the text is in the core (`Paste.pasteText`): the HTML of the
// clipboard is read as Markdown when it holds any formatting, the links lose
// their trackers, and when nothing changes the paste is the system's own.

import AppKit
import ObjectiveC
import Cha7Core

/// The paste of the composer, as the web client does it.
enum Pasteboard {
    /// Which box is pasting.
    enum Target {
        /// The message field: a textarea of the web, as many lines as it takes.
        case message
        /// The caption: an input of the web, one line only.
        case caption
    }

    /// The box that has the focus, if any. Nil: nobody wants a special paste.
    @MainActor static var target: Target?
    /// The composer that owns that box: a composer that goes away does not
    /// take the paste of the one that came in its place.
    @MainActor static var owner: UUID?
    /// Who takes the files of a paste.
    @MainActor static var onFiles: (([URL]) -> Void)?
    /// Who takes the picture of a paste.
    @MainActor static var onImage: ((Data, String) -> Void)?

    /// The composer says which of its boxes is pasting.
    @MainActor static func take(_ target: Target, owner: UUID,
                                files: @escaping ([URL]) -> Void,
                                image: @escaping (Data, String) -> Void) {
        self.target = target
        self.owner = owner
        onFiles = files
        onImage = image
    }

    /// The composer goes away, and the paste is the system's own again.
    @MainActor static func release(_ owner: UUID) {
        guard self.owner == owner else { return }
        target = nil
        self.owner = nil
        onFiles = nil
        onImage = nil
    }

    /// The paste itself: the web's `onPaste` and `pasteClean` in one.
    ///
    /// True: the paste was taken, and nothing else is to be pasted. False:
    /// the system's own paste goes on.
    @MainActor static func paste(into editor: NSTextView) -> Bool {
        guard let target else { return false }
        // Only the box that has the cursor: a paste that goes to any other
        // field (the search of the chat, the settings) is the system's own.
        guard editor === editor.window?.firstResponder else { return false }
        let board = NSPasteboard.general

        // The words: the plain ones, and the HTML that comes with them.
        let raw = board.string(forType: .string) ?? ""
        let html = board.string(forType: .html) ?? ""

        // The files come first, as in the web: a picture copied from a page
        // goes out as a picture, not as the words of the page.
        let files = board.fileURLs()
        if target == .message {
            if !files.isEmpty {
                onFiles?(files)
                return true
            }
            // A picture with no words of its own: a screenshot, or an image
            // copied from a page (whose only text is its address). A picture
            // that comes with words (an office app that draws a preview of
            // what it copies) does not steal them.
            if html.isEmpty, raw.isEmpty || raw.isJustAnAddress {
                if let picture = board.picture() {
                    onImage?(picture.data, picture.ext)
                    return true
                }
            }
        } else if !files.isEmpty {
            // The caption is an input of the web: it takes no files at all.
            return true
        }
        // The box of the web is a textarea: what it receives is always plain
        // text, never the rich text of the clipboard. Here the text view
        // would paste the rich one, so the words are put in by hand.
        let text = Paste.pasteText(raw: raw, html: html, multiline: target == .message) ?? raw
        guard !text.isEmpty else { return true }
        // Typed in, as far as the text view goes: ⌘Z takes it back.
        editor.insertText(text, replacementRange: editor.selectedRange())
        return true
    }

    /// Installs the listener. Once, when the app starts.
    @MainActor static func install() {
        // The class in a variable: written directly, the compiler does not
        // find it (Swift 6.2 and the actors).
        let cls: AnyClass = NSTextView.self
        let original = NSSelectorFromString("paste:")
        let replacement = #selector(NSTextView.cha7_paste(_:))
        guard let a = class_getInstanceMethod(cls, original),
              let b = class_getInstanceMethod(cls, replacement) else { return }
        method_exchangeImplementations(a, b)
    }
}

// MARK: - The one place where every paste ends

extension NSTextView {
    /// The paste of the web client.
    ///
    /// The implementations are exchanged (`install`): calling `cha7_paste`
    /// here is the system's own paste, and this is where the paste of the
    /// composer is taken first.
    @MainActor @objc func cha7_paste(_ sender: Any?) {
        if Pasteboard.paste(into: self) { return }
        cha7_paste(sender)
    }
}

// MARK: - What is on the clipboard

extension String {
    /// Whether the text is only an address: the address of the picture that
    /// was copied from a page, and nothing else.
    var isJustAnAddress: Bool {
        !contains(where: { $0.isWhitespace }) && lowercased().hasPrefix("http")
    }
}

extension NSPasteboard {
    /// The files of the clipboard: what was copied in the Finder.
    func fileURLs() -> [URL] {
        let objects = readObjects(forClasses: [NSURL.self], options: nil) as? [NSURL] ?? []
        return objects.map { $0 as URL }
    }

    /// The picture of the clipboard, as it is: the PNG of a screenshot or of
    /// a picture copied from a page, or the TIFF of the older apps.
    func picture() -> (data: Data, ext: String)? {
        if let data = data(forType: .png) { return (data, "png") }
        if let data = data(forType: .tiff) { return (data, "tiff") }
        return nil
    }
}
