// The Markdown renderer: what a message looks like as blocks and spans.
//
// The vectors pin what the web client draws: plainText (the one-line preview)
// and formatText (the block tree). This file covers the rest of the public
// API: spansOf (every span of the message), linksOf (the links the chat
// draws) and the constants the tests measure against — they are the same
// constants the web client holds, and they are the same values it enforces.

import XCTest
@testable import Cha7Core

final class MarkdownTests: XCTestCase {
    // ---------- constants ----------

    func testConstants() {
        XCTAssertEqual(SPOILER_MASK, "▒▒▒")
        XCTAssertEqual(BOX_OPEN, "☐")
        XCTAssertEqual(BOX_DONE, "✓")
        XCTAssertEqual(MAX_FORMAT_LINE, 2048)
        XCTAssertEqual(MAX_FORMAT_TEXT, 32768)
    }

    // ---------- spansOf: what a message looks like as spans ----------

    func testSpansOfLineBreakKeepsStyle() {
        let blocks = formatText("*bold* and **more**")
        let spans = spansOf(blocks)
        XCTAssertTrue(spans.contains { $0.i && $0.text == "bold" })
        XCTAssertTrue(spans.contains { $0.b && $0.text == "more" })
        XCTAssertFalse(spans.contains { $0.b && $0.text == "bold" })
    }

    func testSpansOfExtrasSkipHeadingsAndRules() {
        let blocks = formatText("# Title\n\nbody\n\n---\n\nmore")
        let spans = spansOf(blocks)
        let texts = spans.map { $0.text }.joined(separator: " ")
        XCTAssertTrue(texts.contains("Title"), "headings are in the message's spans")
        XCTAssertTrue(texts.contains("body"))
        XCTAssertTrue(texts.contains("more"))
        XCTAssertFalse(texts.contains("---"), "rules are not a span")
    }

    func testSpansOfLinkLineMarksHostAndHref() {
        let blocks = formatText("[Mail me](https://x.com/a)")
        let spans = spansOf(blocks)
        XCTAssertEqual(spans.map { $0.href }, ["https://x.com/a"])
        XCTAssertEqual(spans[0].host, "x.com")
    }

    func testSpansOfMarkedTextKeepsSpoilerNumber() throws {
        let blocks = formatText("plain ||one|| and ||two||")
        let spans = spansOf(blocks)
        let spoiler = spans.filter { $0.sp != nil }
        XCTAssertEqual(Set(spoiler.map { $0.sp! }), [0, 1], "no two spoilers share a number")
        XCTAssertFalse(spoiler.contains { $0.sp == nil })
    }

    // ---------- linksOf: the links the chat draws ----------

    func testLinksOfTrimsTrailingPunctuation() {
        XCTAssertEqual(linksOf("see https://x.com/a, ok"), ["https://x.com/a"])
        XCTAssertEqual(linksOf("see https://x.com/a."), ["https://x.com/a"])
    }

    func testLinksOfOneLinkOnceCoversBoldWrapper() {
        XCTAssertEqual(linksOf("**https://a.example/x**"), ["https://a.example/x"])
    }

    func testLinksOfCollapsesRepeatedLink() {
        // A single link with markup inside renders as several spans: one link.
        XCTAssertEqual(linksOf("[a *b* and *c*](https://x.com/a)"), ["https://x.com/a"])
        // …but two identical links separated by plain text each draw.
        XCTAssertEqual(linksOf("https://a.com https://a.com"), ["https://a.com", "https://a.com"])
        XCTAssertEqual(linksOf("https://a.com https://b.com"), ["https://a.com", "https://b.com"])
    }

    func testLinksOfSkipsMailAndCodeAndSpoilers() {
        XCTAssertEqual(linksOf("mailto:ana@example.com"), [])
        XCTAssertEqual(linksOf("`https://x.com/a`"), [])
        XCTAssertEqual(linksOf("||https://x.com/a||"), [])
        XCTAssertEqual(linksOf("[mail](mailto:ana@example.com)"), [])
    }

    func testLinksOfAngleLinks() {
        XCTAssertEqual(linksOf("<https://a.com>"), ["https://a.com"])
    }

    // ---------- the line length limits ----------

    /// A single line that never gets a delimiter pairing: text is raw, mark stays.
    func testMaxFormatLineAllowsPlain() {
        let text = String(repeating: "x", count: MAX_FORMAT_LINE) + " *long*"
        XCTAssertEqual(plainText(text), text)
    }

    /// A line past MAX_FORMAT_LINE: text is raw, mark stays.
    func testOverFormatLineSuppressesFormatting() {
        let text = String(repeating: "x", count: MAX_FORMAT_LINE + 10) + " *long*"
        XCTAssertEqual(plainText(text), text)
    }

    /// A paragraph with an overflow line: the overflow line's mark is not paired,
    /// but a link on it is still drawn.
    func testOverFormatLineStillLinks() {
        let text = "a line of\n" + String(repeating: "y", count: MAX_FORMAT_LINE + 10) + "\n*after*"
        XCTAssertEqual(plainText(text), "a line of\n" + String(repeating: "y", count: MAX_FORMAT_LINE + 10) + "\nafter")
        let linked = "a line of\n" + String(repeating: "y", count: MAX_FORMAT_LINE + 10) + "\nhttps://x.com/a"
        XCTAssertEqual(linksOf(linked), ["https://x.com/a"], "a link on an overflow line is still drawn")
    }

    /// Text past MAX_FORMAT_TEXT: drawn as one paragraph, links made, no blocks.
    func testMaxFormatTextCapsParagraph() {
        let text = "# head\n\n" + String(repeating: "abcdefghij", count: MAX_FORMAT_TEXT / 10 + 40)
        let blocks = formatText(text)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks[0].json()["kind"] as? String, "p")
    }

    // ---------- plainText and the blocks it renders ----------

    func testPlainDropsMarkdownAndSpoilers() {
        XCTAssertEqual(plainText("*bold*"), "bold")
        XCTAssertEqual(plainText("||x||"), SPOILER_MASK)
        XCTAssertEqual(plainText("||one|| and ||two||"), SPOILER_MASK + " and " + SPOILER_MASK)
        XCTAssertEqual(plainText("- item"), "item")
        XCTAssertEqual(plainText("# Title"), "Title")
    }
}
