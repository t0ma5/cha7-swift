// What another app shares into cha7: the text of the message it makes, and
// the note that says what came in.

import XCTest
@testable import Cha7Core

final class ShareTests: XCTestCase {

    /// The message text of a share: title, text and link, each once, one per
    /// line (the web's `shareText`).
    func testTheTextOfAShare() {
        XCTAssertEqual(shareText(title: "A page", text: "Some words", url: "https://example.org"),
                       "A page\nSome words\nhttps://example.org")
        // The title is already inside the text: it is left out.
        XCTAssertEqual(shareText(title: "Some words", text: "Some words and more", url: ""),
                       "Some words and more")
        // The link is already inside the text: it is left out.
        XCTAssertEqual(shareText(title: "", text: "Look at https://example.org",
                                 url: "https://example.org"),
                       "Look at https://example.org")
        // Nothing at all: nothing to say.
        XCTAssertEqual(shareText(title: " ", text: "", url: ""), "")
    }

    /// The note of a share, checked: it is not one, or it is too old, and
    /// then it is nothing (the web's `parseShareMeta`).
    func testTheNoteOfAShare() {
        let now = 1_700_000_000_000.0
        let good = "{\"at\":\(now - 1000),\"title\":\"T\",\"text\":\"X\",\"url\":\"\",\"more\":0,\"files\":[]}"
        let meta = parseShareMeta(good, now: now)
        XCTAssertNotNil(meta, "the note is read")
        XCTAssertEqual(meta?.title, "T")
        XCTAssertEqual(meta?.text, "X")
        XCTAssertEqual(meta?.files.count, 0)

        // Too old: it waited and nobody took it.
        let old = "{\"at\":\(now - shareKeepMs - 1000),\"title\":\"\",\"text\":\"\",\"url\":\"\",\"more\":0,\"files\":[]}"
        XCTAssertNil(parseShareMeta(old, now: now), "it is gone")
        // Not a note at all.
        XCTAssertNil(parseShareMeta("{}", now: now))
        XCTAssertNil(parseShareMeta("not json", now: now))
    }
}
