// The text of a message: links, `code`, *bold* / _italic_ / ~strike~.
//
// The vectors come from the web client (`npm run vectors` writes them into
// `macos/Vectors/vectors.json`), because the text of a message is not only
// what the UI draws: a chat's one-line preview is the PLAIN text of its
// newest message, and that is a stored field. Two clients that disagree on a
// marker write two different previews for the same chat.

import XCTest
@testable import Cha7Core

final class Stage2TextTests: XCTestCase {
    let v = Vectors.shared

    /// `plainText`: the text with the markers that really paired taken out.
    func testPlain() {
        let rows = (v.dict("text")["plain"] as? [[String: Any]]) ?? []
        XCTAssertGreaterThan(rows.count, 20, "the text vectors have to cover the markers and the links")
        for row in rows {
            let raw = v.string(row, "text")
            XCTAssertEqual(MessageText.plain(raw), v.string(row, "plain"), raw.debugDescription)
        }
    }

    /// `formatText`: the runs as they are drawn — a link, a code span, or a
    /// styled run.
    func testSpans() {
        let rows = (v.dict("text")["spans"] as? [[String: Any]]) ?? []
        XCTAssertGreaterThan(rows.count, 20)
        for row in rows {
            let raw = v.string(row, "text")
            let expected = (row["spans"] as? [[String: Any]]) ?? []
            let got = MessageText.format(raw)
            XCTAssertEqual(got.count, expected.count, raw.debugDescription)
            for (n, e) in expected.enumerated() where n < got.count {
                let g = got[n]
                XCTAssertEqual(g.text, e["text"] as? String ?? "", "\(raw.debugDescription) span \(n)")
                XCTAssertEqual(g.href, e["href"] as? String, "\(raw.debugDescription) span \(n)")
                XCTAssertEqual(g.bold, (e["b"] as? Bool) ?? false, "\(raw.debugDescription) span \(n)")
                XCTAssertEqual(g.italic, (e["i"] as? Bool) ?? false, "\(raw.debugDescription) span \(n)")
                XCTAssertEqual(g.struck, (e["s"] as? Bool) ?? false, "\(raw.debugDescription) span \(n)")
                XCTAssertEqual(g.code, (e["code"] as? Bool) ?? false, "\(raw.debugDescription) span \(n)")
            }
        }
    }

    /// The line after which the text is shown as typed.
    func testMaxFormatLine() {
        XCTAssertEqual(MessageText.maxFormatLine, (v.dict("text")["max_format_line"] as? NSNumber)?.intValue)
    }

    /// `trimUrl`: the punctuation of the sentence stays out of the link, and
    /// the parenthesis the link opened stays in it.
    func testTrimUrl() {
        XCTAssertEqual(MessageText.trimUrl("https://x.com/a,"), "https://x.com/a")
        XCTAssertEqual(MessageText.trimUrl("https://x.com/a."), "https://x.com/a")
        XCTAssertEqual(MessageText.trimUrl("https://x.com/a_(b))"), "https://x.com/a_(b)")
        XCTAssertEqual(MessageText.trimUrl("https://x.com/a(b)"), "https://x.com/a(b)")
        XCTAssertEqual(MessageText.trimUrl("x.com"), "x.com")
    }
}
