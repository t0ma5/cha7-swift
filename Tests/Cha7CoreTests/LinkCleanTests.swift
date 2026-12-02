// The link cleaning: the trackers and the AMP wrappers that come off a link
// before it is sent.
//
// The vectors come from the web client (`npm run vectors` writes them into
// `macos/Vectors/vectors.json`), because the cleaning is part of what leaves
// the device: the web client cleans the text of a message BEFORE it seals it,
// so a native client that sends the text as typed sends a different link.

import XCTest
@testable import Cha7Core

final class LinkCleanTests: XCTestCase {
    let v = Vectors.shared

    /// `cleanUrl`: one link without trackers and AMP, or null when nothing
    /// changes (the link is then left exactly as typed).
    func testCleanUrl() {
        let rows = (v.dict("clean_links")["urls"] as? [[String: Any]]) ?? []
        XCTAssertGreaterThan(rows.count, 15, "the cleaning vectors have to cover the sites")
        for row in rows {
            let href = v.string(row, "href")
            let expected = v.optionalString(row, "clean")
            XCTAssertEqual(LinkClean.cleanUrl(href), expected, href)
        }
    }

    /// `cleanLinks`: the text with every link cleaned, and the text around the
    /// links untouched.
    func testCleanLinks() {
        let rows = (v.dict("clean_links")["texts"] as? [[String: Any]]) ?? []
        XCTAssertGreaterThan(rows.count, 3)
        for row in rows {
            let text = v.string(row, "text")
            XCTAssertEqual(LinkClean.cleanLinks(text), v.string(row, "out"), text.debugDescription)
        }
    }

    /// A link typed without https:// stays without it.
    func testBareLinkStaysBare() {
        XCTAssertEqual(LinkClean.cleanLinks("example.com/page?fbclid=IwAR0"), "example.com/page")
        XCTAssertEqual(LinkClean.cleanLinks("see example.com/page?fbclid=x now"), "see example.com/page now")
    }

    /// The text with no links at all is returned as it is.
    func testTextWithoutLinks() {
        XCTAssertEqual(LinkClean.cleanLinks("no links here, ok."), "no links here, ok.")
        XCTAssertEqual(LinkClean.cleanLinks(""), "")
    }

    /// A clean link is left exactly as typed.
    func testCleanLinkUntouched() {
        XCTAssertNil(LinkClean.cleanUrl("https://example.com/"))
        XCTAssertNil(LinkClean.cleanUrl("https://github.com/a/b/tree/main?ref=main"))
        XCTAssertNil(LinkClean.cleanUrl("not a url"))
        XCTAssertNil(LinkClean.cleanUrl("javascript:alert(1)"))
    }
}
