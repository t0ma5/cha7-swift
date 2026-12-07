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

    // ---------- tidy white space: only what is drawn ----------

    /// The blocks of a text as the web client draws them, written as text: the
    /// same helpers the web's `text-test.ts` uses (`show` and `showB`).
    private func showB(_ blocks: [Block]) -> String {
        blocks.map { b -> String in
            switch b {
            case .p(let spans):
                return show(spans)
            case .h(let level, let spans):
                return "<h\(level) \(show(spans))>"
            case .pre(let text, let lang):
                let tag = lang.isEmpty ? "" : ":" + lang
                return "<pre\(tag):\(text)>"
            case .hr:
                return "<hr>"
            case .quote(let blocks):
                return "<q \(showB(blocks))>"
            case .list(let ordered, let items):
                let body = items.map { it -> String in
                    let num = it.num.map { n in String(n) } ?? ""
                    let box = it.box.map { $0 == .done ? "[x]" : "[ ]" } ?? ""
                    return num + box + "(" + showB(it.blocks) + ")"
                }.joined(separator: " ")
                return "<" + (ordered ? "ol" : "ul") + " " + body + ">"
            case .table(let align, let head, let rows):
                let columns = align.map { $0.rawValue }.joined(separator: ",")
                let cells = ([head] + rows)
                    .map { row in row.map { show($0) }.joined(separator: "¦") }
                    .joined(separator: " / ")
                return "<t" + columns + " " + cells + ">"
            }
        }.joined(separator: " ⏎ ")
    }

    /// The spans of a block as text: `B:bold`, `{code}`, `[link]` (with
    /// `(host)` when one is shown), a spoiler's number in front (0~…).
    private func show(_ spans: [Span]) -> String {
        spans.map { p -> String in
            let sp = p.sp.map { n in String(n) + "~" } ?? ""
            let st = (p.b ? "B" : "") + (p.i ? "I" : "") + (p.s ? "S" : "")
            if let href = p.href {
                let host = p.host.map { h in "(" + h + ")" } ?? ""
                return sp + st + "[" + p.text + host + "]"
            }
            if p.code { return sp + st + "{" + p.text + "}" }
            return sp + st + ":" + p.text
        }.joined(separator: "|")
    }

    /// The blocks of a text, as the web's `kinds` helper: what is drawn, to
    /// check that tidying did not change what the text is parsed as.
    private func kinds(_ blocks: [Block]) -> String {
        blocks.map { b -> String in
            switch b {
            case .quote(let blocks):
                return "q(" + kinds(blocks) + ")"
            case .list(_, let items):
                let inner = items.map { kinds($0.blocks) }.joined(separator: ";")
                return "l(" + inner + ")"
            case .p:
                return "p"
            case .h:
                return "h"
            case .pre:
                return "pre"
            case .hr:
                return "hr"
            case .table:
                return "table"
            }
        }.joined(separator: ",")
    }

    /// The blocks of a text as they are drawn, written as text.
    private func assertShown(_ text: String, _ want: String, _ name: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(showB(shownBlocks(text)), want, name, file: file, line: line)
    }

    func testTidySpacesAndTabsAtEndOfLinesGo() {
        assertShown("a  \nb\t\nc \t ", ":a\nb\nc", "spaces and tabs at the end of lines go")
    }

    func testTidyKeepsOneEmptyLine() {
        assertShown("a\n\nb", ":a\n\nb", "one empty line stays")
    }

    func testTidyTwoEmptyLinesAreOne() {
        assertShown("a\n\n\nb", ":a\n\nb", "two empty lines are one")
    }

    func testTidyManyEmptyLinesAreOne() {
        assertShown("a\n\n\n\n\n\nb", ":a\n\nb", "many empty lines are one")
    }

    func testTidyLinesOfOnlySpacesAreEmptyLines() {
        assertShown("a\n  \n\t\n   \nb", ":a\n\nb", "lines of only spaces are empty lines")
    }

    func testTidyEmptyLinesBeforeAndAfterTheMessageGo() {
        assertShown("\n\n  \na\n\n\n", ":a", "empty lines before and after the message go")
    }

    func testTidyKeepsTheIndentOfTheFirstLine() {
        assertShown("\n   a\n  b", ":   a\n  b", "the indent of the first line stays")
    }

    func testTidyKeepsSpacesInsideALine() {
        assertShown("a   b    c", ":a   b    c", "spaces inside a line stay")
    }

    func testTidyPlainTextIsTheSameText() {
        assertShown("hola mundo", ":hola mundo", "plain text is the same text")
    }

    func testTidyInlineCodeIsAsTyped() {
        assertShown("run `a  ` \nnow `  b  `", ":run |{a  }|:\nnow |{ b }", "inline code is as typed")
    }

    func testTidyCodeAtTheEndOfALineKeepsItsSpaces() {
        assertShown("x `  y  `", ":x |{ y }", "code at the end of a line keeps its spaces")
    }

    func testTidyACodeBlockIsAsTyped() {
        assertShown("```\na  \n\n\n\nb\t\n```", "<pre:a  \n\n\n\nb\t>", "a code block is as typed")
    }

    func testTidyACodeBlockBetweenText() {
        assertShown("a  \n\n\n\n```\nx  \n\n\n\ny\n```\n\n\n\nb  ", ":a ⏎ <pre:x  \n\n\n\ny> ⏎ :b",
                    "a code block between text")
    }

    func testTidyAnUnclosedCodeBlockIsAsTyped() {
        assertShown("a\n```py\nx  \n\n\n\ny  ", ":a ⏎ <pre:py:x  \n\n\n\ny  >",
                    "an unclosed code block is as typed")
    }

    func testTidyATildeFenceToo() {
        assertShown("~~~\na  \n\n\n\nb\n~~~", "<pre:a  \n\n\n\nb>", "a tilde fence too")
    }

    func testTidyACodeBlockInAQuoteAndInAList() {
        assertShown("> ```\n> a  \n>\n>\n>\n> b\n> ```\n\n- x\n  ```\n  c  \n\n\n\n  d\n  ```",
                    "<q <pre:a  \n\n\n\nb>> ⏎ <ul (:x ⏎ <pre:c  \n\n\n\nd>)>",
                    "a code block in a quote and in a list")
    }

    func testTidyWithBoldLinksAndASpoiler() {
        assertShown("**a**  \n\n\n\nhttps://a.example/x  \n||s||  ",
                    "B:a|:\n\n|[https://a.example/x]|:\n|0~:s",
                    "with bold, links and a spoiler")
    }

    func testTidyParagraphsBetweenBlocks() {
        assertShown("# T  \n\n\n\na  \n\n\n\nb  \n\n\n- c  \n\n\n\nend  ",
                    "<h1 :T> ⏎ :a\n\nb ⏎ <ul (:c)> ⏎ :end",
                    "paragraphs between blocks")
    }

    func testTidyInsideAListItemAndAQuote() {
        assertShown("- a  \n  b\n\n\n\n  c  \n> q  \n> r   ",
                    "<ul (:a\nb\n\nc)> ⏎ <q :q\nr>",
                    "inside a list item and a quote")
    }

    func testTidyAListKeepsItsItems() {
        assertShown("- a  \n- b\n\n- c  ", "<ul (:a) (:b) (:c)>",
                    "a list keeps its items and loses only the spaces")
    }

    func testTidyATableAndARuleAreLeftAlone() {
        assertShown("| a | b |\n|---|---|\n| 1 | 2 |\n\n\n\n---\n\n\n\nx  ",
                    "<t, :a¦:b / :1¦:2> ⏎ <hr> ⏎ :x",
                    "a table and a rule are left alone")
    }

    /// Tidying is done after parsing, so it can't change what the text is
    /// parsed as: the blocks are the same ones.
    func testTidyShowsTheSameBlocksAsTheTextIsParsedAs() {
        let texts = [
            "# T  \n- a  \n\n\n\n- b\n\n\n> q  \n\n1. x  \n   y  ",
            "a | b  \n---|---  \n1 | 2  ",
            "- [ ] a  \n- [x] b  ",
            "```js  \nx\n```  ",
            "  \n\n# T\n\n\n"
        ]
        for text in texts {
            XCTAssertEqual(kinds(shownBlocks(text)), kinds(formatText(text)),
                           "the same blocks as typed: \(text)")
        }
    }

    func testTidyDoesNotChangeFormatText() {
        XCTAssertEqual(showB(formatText("a  \n\n\n\nb  ")), ":a  \n\n\n\nb  ",
                       "formatText itself is not tidied")
    }

    func testTidyDoesNotChangeTheBlocksItIsGiven() {
        let blocks = formatText("a  \n\n\n\nb  ")
        let before = showB(blocks)
        _ = tidyBlocks(blocks)
        XCTAssertEqual(showB(blocks), before, "tidyBlocks does not change the blocks it is given")
    }

    /// A text too long to format is shown as typed, so it is not tidied either.
    func testTidyATextTooLongToFormatIsAsTyped() {
        let long = String(repeating: "a  \n\n\n\n", count: 6000)
        XCTAssertEqual(showB(shownBlocks(long)), ":" + long, "a text too long to format is as typed")
    }

    func testTidyManySpacesAreTidiedQuickly() {
        let text = String(repeating: " ", count: 15_000) + "x\n" + String(repeating: " \n", count: 5_000) + "y"
        let t0 = Date()
        _ = shownBlocks(text)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 1.0, "many spaces are tidied quickly")
    }

    /// The text is never changed: one-line summaries, links and copies come
    /// from the text as typed.
    func testTidyNeverChangesTheText() {
        let texts = [
            "a  \n\n\n\nb  ",
            "  hola  ",
            "a \n b",
            "see https://www.example.com/news/2026/12/06/world/europe/some-article-name  \n\n\n\nok",
            "\u{1F600} \u{1F600}"
        ]
        for text in texts {
            XCTAssertEqual(plainText(text), text, "plainText returns the text as typed: \(text)")
            // Only white space is ever removed: the words are the same ones.
            let shown = spansOf(shownBlocks(text)).map { $0.text }.joined()
            XCTAssertEqual(squash(shown), squash(text), "only white space changes: \(text)")
        }
    }

    func testTidyPlainTextOfFormattedTextKeepsItsLines() {
        XCTAssertEqual(plainText("**a**  \n\n\n\nb"), "a  \n\n\n\nb",
                       "plainText of formatted text keeps its lines")
    }

    /// The text without its white space: what is drawn is the text that was
    /// typed, once the white space nobody meant is gone.
    private func squash(_ s: String) -> String {
        s.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).joined()
    }
}
