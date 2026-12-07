// The paste that keeps the formatting.
//
// The web client pastes the text copied from a web page as Markdown
// (web/src/lib/paste.ts). This is the port of that file: the reader of the
// HTML (HTMLTree) and the rules that turn it into Markdown (Paste).
//
// The vectors in PasteVectors.json are the web's own answers: the file
// macos/scripts/paste-parity/main.swift runs the web's paste.ts inside a
// WebKit (with the browser's own DOMParser) and compares it with this port,
// case by case. The JSON is what that comparison froze, so a rule that
// drifts here fails the test instead of quietly changing what a pasted page
// looks like in the message.
//
// The cases are the HTML that pages and offices put on the clipboard:
// Google Docs' <b style="font-weight:normal">, Word's <span>, the lists,
// the tables, the code blocks, the entities, the broken markup.

import XCTest
@testable import Cha7Core

final class PasteTests: XCTestCase {
    /// One case: the HTML and the Markdown the web gives for it.
    private struct Vector: Decodable {
        let name: String
        let html: String
        let md: String?
    }

    /// The frozen vectors, next to this file.
    private static let vectors: [Vector] = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("PasteVectors.json")
        guard let data = try? Data(contentsOf: url) else { return [] }
        // The JSON is written by the script; a broken one must not pass
        // silently with no cases at all.
        guard let out = try? JSONDecoder().decode([Vector].self, from: data) else {
            fatalError("PasteVectors.json can not be read")
        }
        return out
    }()

    /// Every vector gives the same Markdown the web gives.
    func testTheVectorsAreTheWebsOwn() {
        XCTAssertFalse(Self.vectors.isEmpty, "the vectors were not read")
        for v in Self.vectors {
            XCTAssertEqual(Paste.htmlToMarkdown(v.html), v.md, v.name)
        }
    }

    // MARK: - The rules, one by one

    /// Bold and italic become the marks of Markdown.
    func testBoldAndItalic() {
        XCTAssertEqual(Paste.htmlToMarkdown("<p>a <strong>b</strong> <em>c</em></p>"), "a **b** *c*")
    }

    /// A paragraph without formatting is not pasted as Markdown: the plain
    /// text is pasted instead.
    func testPlainTextIsNotMarkdown() {
        XCTAssertNil(Paste.htmlToMarkdown("<p>plain text</p>"))
    }

    /// An empty HTML, or one with nothing, gives nothing.
    func testNothingToPaste() {
        XCTAssertNil(Paste.htmlToMarkdown(""))
        XCTAssertNil(Paste.htmlToMarkdown("<div><span>text</span></div>"))
    }

    /// HTML too big is not read (the plain text is pasted).
    func testTooBigHtmlIsNotRead() {
        let big = "<p><strong>" + String(repeating: "a", count: Paste.maxHTML) + "</strong></p>"
        XCTAssertNil(Paste.htmlToMarkdown(big))
    }

    /// A style is not a tag: Google Docs wraps everything in
    /// <b style="font-weight:normal">, and that is not bold.
    func testAStyleIsNotBold() {
        XCTAssertNil(Paste.htmlToMarkdown("<b style=\"font-weight:normal\">nothing</b>"))
        XCTAssertNil(Paste.htmlToMarkdown("<b style=\"font-weight:400\">nothing</b>"))
        // A strong with the same style is not bold either: the web looks at
        // the style of both tags the same way.
        XCTAssertEqual(Paste.htmlToMarkdown("<p><strong style=\"font-weight:normal\">si</strong></p>"), "si")
    }

    /// A list is a list of lines with their mark.
    func testLists() {
        XCTAssertEqual(Paste.htmlToMarkdown("<ul><li>one</li><li>two</li></ul>"), "- one\n- two")
        XCTAssertEqual(Paste.htmlToMarkdown("<ol><li>one</li><li>two</li></ol>"), "1. one\n2. two")
        // A numbered list can start at another number.
        XCTAssertEqual(Paste.htmlToMarkdown("<ol start=\"3\"><li>three</li></ol>"), "3. three")
        // A list inside a list is indented.
        XCTAssertEqual(Paste.htmlToMarkdown("<ul><li>one<ul><li>inside</li></ul></li></ul>"),
                       "- one\n  - inside")
    }

    /// A table is its rows with a line of dashes under the first one.
    func testTables() {
        let html = "<table><tr><th>a</th><th>b</th></tr><tr><td>1</td><td>2</td></tr></table>"
        XCTAssertEqual(Paste.htmlToMarkdown(html), "| a | b |\n| --- | --- |\n| 1 | 2 |")
    }

    /// A code block is fenced, with its language when it says it.
    func testCodeBlocks() {
        XCTAssertEqual(Paste.htmlToMarkdown("<pre><code class=\"language-swift\">let x = 1</code></pre>"),
                       "```swift\nlet x = 1\n```")
        // A backtick inside the code: the fence is never shorter than three,
        // and it grows with the longest run of backticks of the code.
        XCTAssertEqual(Paste.htmlToMarkdown("<pre><code>a ` b</code></pre>"), "```\na ` b\n```")
        XCTAssertEqual(Paste.htmlToMarkdown("<pre><code>```\nno</code></pre>"), "````\n```\nno\n````")
    }

    /// Code in a line is between backticks.
    func testInlineCode() {
        XCTAssertEqual(Paste.htmlToMarkdown("<p>use <code>npm i</code></p>"), "use `npm i`")
    }

    /// A link is the address in brackets, unless the text is the address.
    func testLinks() {
        XCTAssertEqual(Paste.htmlToMarkdown("<a href=\"https://x.example/p\">text</a>"), "[text](https://x.example/p)")
        XCTAssertEqual(Paste.htmlToMarkdown("<a href=\"https://x.example/\">https://x.example/</a>"),
                       "https://x.example/")
        // An address that is not http(s) stays text.
        XCTAssertEqual(Paste.htmlToMarkdown("<p><a href=\"/relative\">text</a> <strong>s</strong></p>"),
                       "text **s**")
    }

    /// A heading is its number of signs and its text.
    func testHeadings() {
        XCTAssertEqual(Paste.htmlToMarkdown("<h1>One</h1><h2>Two</h2>"), "# One\n\n## Two")
    }

    /// A quote is its text with a sign on every line.
    func testQuotes() {
        XCTAssertEqual(Paste.htmlToMarkdown("<blockquote><p>quoted</p></blockquote>"), "> quoted")
    }

    /// A checkbox of a task list is the mark of the list.
    func testCheckboxes() {
        XCTAssertEqual(Paste.htmlToMarkdown("<ul><li><input type=\"checkbox\" checked>done</li></ul>"),
                       "- [x] done")
    }

    /// The script and the style of a page are not part of the message.
    func testScriptAndStyleAreSkipped() {
        XCTAssertEqual(Paste.htmlToMarkdown("<style>.a{}</style><script>var x = 1 < 2;</script><p><strong>yes</strong></p>"),
                       "**yes**")
    }

    /// The entities are the characters they stand for.
    func testEntities() {
        XCTAssertEqual(Paste.htmlToMarkdown("<p>Tom &amp; Ana &lt;3 &#65; <strong>s</strong></p>"),
                       "Tom & Ana <3 A **s**")
    }

    /// The white space of HTML is not the white space of a message: the
    /// runs of spaces are one, and the ends of the lines are trimmed.
    func testWhiteSpace() {
        XCTAssertEqual(Paste.htmlToMarkdown("<p>  one   two  </p><p><strong>s</strong></p>"), "one two\n\n**s**")
    }

    /// Two paragraphs are an empty line apart.
    ///
    /// An HTML with no tag of formatting at all is not pasted as Markdown
    /// (the plain text is pasted), so the paragraphs here carry a mark: that
    /// is the web's rule, not a detail of this port.
    func testParagraphs() {
        XCTAssertEqual(Paste.htmlToMarkdown("<p>one</p><p>two</p><p><strong>x</strong></p>"),
                       "one\n\ntwo\n\n**x**")
    }

    /// A line break is a line break.
    func testLineBreaks() {
        XCTAssertEqual(Paste.htmlToMarkdown("<p>one<br>two</p><p><strong>s</strong></p>"), "one\ntwo\n\n**s**")
    }

    // MARK: - The paste of the box (the web's `pasteClean`)

    /// Plain words with no formatting: the paste is the one the system does.
    func testPlainPasteIsLeftAlone() {
        XCTAssertNil(Paste.pasteText(raw: "just words", html: "", multiline: true))
    }

    /// The HTML wins: the bold of the page survives the copy.
    func testFormattedTextBecomesMarkdown() {
        XCTAssertEqual(Paste.pasteText(raw: "a b", html: "<p>a <strong>b</strong></p>", multiline: true),
                       "a **b**")
    }

    /// A link pasted with its trackers loses them, even with no HTML at all.
    func testLinksLoseTheirTrackers() {
        XCTAssertEqual(
            Paste.pasteText(raw: "see https://example.com/page?fbclid=abc now", html: "", multiline: true),
            "see https://example.com/page now")
    }

    /// The caption is one line: a Markdown with a line in it does not fit,
    /// so the plain text is pasted instead (the web's rule for an `input`).
    func testCaptionKeepsOneLine() {
        XCTAssertNil(Paste.pasteText(raw: "one\ntwo", html: "<p>one</p><p><strong>two</strong></p>", multiline: false))
        XCTAssertEqual(Paste.pasteText(raw: "one two", html: "<p>one <strong>two</strong></p>", multiline: false),
                       "one **two**")
    }

    /// Nothing changes: the paste is the one the system does.
    func testNothingToChangeIsLeftAlone() {
        XCTAssertNil(Paste.pasteText(raw: "plain words", html: "<p>plain words</p>", multiline: true))
        XCTAssertNil(Paste.pasteText(raw: "", html: "", multiline: true))
    }
}
