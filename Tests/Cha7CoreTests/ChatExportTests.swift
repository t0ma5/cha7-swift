// The chat export: what a row says in a text file, and what it says in a
// JSON one. The port of the web client`s `lib/export.ts`, for the rows this
// port keeps.

import XCTest
@testable import Cha7Core

final class ChatExportTests: XCTestCase {
    /// A moment the export stamps with: 2026-11-17 14:08 local.
    private let when: Double = 1_763_374_080_000

    private func row(_ id: String, _ text: String, out: Bool, ts: Double? = nil,
                     kind: MessageKind? = .text, deleted: Bool = false,
                     once: OnceInfo? = nil, edited: Double? = nil,
                     reply: Quote? = nil, reactMe: String? = nil, reactThem: String? = nil,
                     media: MediaMeta? = nil) -> Message {
        Message(peer: "ann", id: id, out: out, ts: ts ?? when, status: .sent,
                kind: kind, text: text, media: media, reply: reply, once: once,
                edited: edited, deleted: deleted, reactMe: reactMe, reactThem: reactThem)
    }

    /// The text export says what the web says: the header, one line per row,
    /// and the name of who wrote it.
    func testTheTextExportHasTheWebShape() {
        let text = ChatExport.text([row("1", "hola", out: true), row("2", "hi", out: false)],
                                   peerName: "Ann", myName: "Me", exportedAt: when)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(lines[0], "cha7 chat with Ann")
        XCTAssertTrue(lines[1].hasPrefix("Exported "))
        XCTAssertTrue(lines[3].hasSuffix("Me: hola"), "mine, under my name: \(lines[3])")
        XCTAssertTrue(lines[4].hasSuffix("Ann: hi"), "theirs, under theirs: \(lines[4])")
    }

    /// A photo says what it is and its caption; a file says its name.
    func testAMediaRowSaysWhatItIs() {
        let photo = row("1", "a caption", out: false, kind: .image)
        XCTAssertEqual(ChatExport.body(photo), "[photo] a caption")
        let bare = row("2", "", out: false, kind: .image)
        XCTAssertEqual(ChatExport.body(bare), "[photo]")
        let file = Message(peer: "ann", id: "3", out: false, ts: when, status: .sent, kind: .file,
                           media: MediaMeta(id: "b", key: "k", nb: "n", n: 1, size: 10,
                                           kind: .file, mime: "application/octet-stream", fname: "notes.txt"))
        XCTAssertEqual(ChatExport.body(file), "[file: notes.txt]")
    }

    /// A deleted row and a view-once one never say what they said.
    func testWhatIsNotSaidIsNotSaid() {
        XCTAssertEqual(ChatExport.body(row("1", "secret", out: false, deleted: true)), "[deleted]")
        let once = row("2", "secret", out: false, once: OnceInfo(st: .closed, k: .image))
        XCTAssertEqual(ChatExport.body(once), "[view once]")
    }

    /// A reply says what the quoted row said, and a view-once quote says
    /// nothing of it.
    func testAQuoteSaysWhatItMay() {
        let reply = Quote(id: "1", author: "ann", kind: .text, snippet: "hola")
        XCTAssertEqual(ChatExport.quoteText(reply), "hola")
        let onceQuote = Quote(id: "2", author: "ann", kind: .image, snippet: "", once: true)
        XCTAssertEqual(ChatExport.quoteText(onceQuote), "View once message")
    }

    /// The reactions of a row: theirs first, mine last.
    func testTheReactionsAreInOrder() {
        let text = ChatExport.text([row("1", "hola", out: true, reactMe: "👍", reactThem: "❤️")],
                                   peerName: "Ann", myName: "Me", exportedAt: when)
        XCTAssertTrue(text.contains("(reactions: Ann ❤️, Me 👍)"), text)
    }

    /// The JSON export says the same facts, and they can be read back.
    func testTheJSONExportIsReadable() {
        let raw = ChatExport.json([row("1", "hola", out: true), row("2", "hi", out: false)],
                                  peerName: "Ann", myName: "Me", exportedAt: when)
        let parsed = JSONValue.tryParse(raw)
        XCTAssertEqual(parsed?["app"]?.stringValue, "cha7")
        XCTAssertEqual(parsed?["chat"]?["peer"]?.stringValue, "Ann")
        XCTAssertEqual(parsed?["chat"]?["me"]?.stringValue, "Me")
        XCTAssertEqual(parsed?["messages"]?.arrayValue?.count, 2)
        let first = parsed?["messages"]?.arrayValue?.first
        XCTAssertEqual(first?["from"]?.stringValue, "me")
        XCTAssertEqual(first?["text"]?.stringValue, "hola")
        XCTAssertEqual(parsed?["messages"]?.arrayValue?.last?["from"]?.stringValue, "them")
    }

    /// A view-once row says that it was one, and nothing of what it said.
    func testTheJSONExportHidesWhatItMust() {
        let once = row("1", "secret", out: false, once: OnceInfo(st: .closed, k: .image))
        let parsed = JSONValue.tryParse(ChatExport.json([once], peerName: "Ann", myName: "Me", exportedAt: when))
        XCTAssertEqual(parsed?["messages"]?.arrayValue?.first?["text"]?.stringValue, "")
        XCTAssertEqual(parsed?["messages"]?.arrayValue?.first?["viewOnce"]?.boolValue, true)
    }

    /// A reply that quotes a view-once message this device knows says so
    /// even when the quote itself did not say it (the web's `knownOnce`).
    func testAQuoteOfAKnownViewOnceSaysNothingOfIt() {
        let once = row("1", "secret", out: false, once: OnceInfo(st: .closed, k: .text))
        let reply = row("2", "", out: true, reply: Quote(id: "1", author: "ann", kind: .text, snippet: ""))
        let text = ChatExport.text([once, reply], peerName: "Ann", myName: "Me", exportedAt: when)
        XCTAssertTrue(text.contains("↳ View once message"), text)
    }

    /// The JSON is printed the way the web prints it: indented, one key per
    /// line, and a final newline.
    func testTheJSONIsIndentedLikeTheWebs() {
        let raw = ChatExport.json([row("1", "hola", out: true)], peerName: "Ann", myName: "Me", exportedAt: when)
        XCTAssertTrue(raw.hasSuffix("\n"), "a final newline")
        XCTAssertTrue(raw.contains("\n  \"app\": \"cha7\""), raw)
        XCTAssertTrue(raw.contains("\n  \"messages\": ["), raw)
    }

    /// The name of the file: a safe name and the day.
    func testTheFileNameIsSafe() {
        let name = ChatExport.fileName("Ana / Bob", ext: "txt", at: Date(timeIntervalSince1970: 1_763_374_080))
        XCTAssertTrue(name.hasPrefix("cha7-Ana-Bob-"), name)
        XCTAssertTrue(name.hasSuffix(".txt"), name)
        XCTAssertFalse(name.contains("/"), name)
    }
}
