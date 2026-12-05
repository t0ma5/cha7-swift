// The text of a message: links, `code`, *bold* / _italic_ / ~strike~, spoilers.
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

    /// The constants the port is measured against.
    func testConstants() {
        let t = v.dict("text")
        XCTAssertEqual(MAX_FORMAT_LINE, (t["max_format_line"] as? NSNumber)?.intValue)
        XCTAssertEqual(MAX_FORMAT_TEXT, (t["max_format_text"] as? NSNumber)?.intValue)
    }

    /// `plainText`: the text with the markers that really paired taken out.
    func testPlain() {
        let rows = v.dict("text")["plain"] as? [[String: Any]] ?? []
        XCTAssertGreaterThan(rows.count, 20, "the text vectors have to cover the markers and the links")
        for row in rows {
            let raw = v.string(row, "text")
            XCTAssertEqual(plainText(raw), v.string(row, "plain"), raw.debugDescription)
        }
    }

    /// `formatText`: the tree of blocks, checked exactly.
    func testBlocks() {
        let rows = v.dict("text")["blocks"] as? [[String: Any]] ?? []
        XCTAssertGreaterThan(rows.count, 20, "the text vectors pin the block tree")
        for row in rows {
            let raw = v.string(row, "text")
            let expected = (row["blocks"] as? [[String: Any]]) ?? []
            let got = formatText(raw).map { $0.json() }
            if !JSONEqual(got, expected) {
                let gotStr = describe(got)
                let wantStr = describe(expected)
                XCTFail("\(raw.debugDescription)\n  got:  \(gotStr)\n  want: \(wantStr)")
            }
        }
    }

    /// The one-line preview (`batch.ts`'s `preview`) is the Markdown engine's
    /// plain text, not the old flat one: `last_text` is a stored field, so both
    /// clients have to write the same line for the same message.
    func testThePreviewIsTheMarkdownPlainText() {
        let text = Message(peer: "ann", id: "m1", out: false, ts: 1, status: .received,
                           type: "text", kind: .text, text: "a **big** deal")
        XCTAssertEqual(messagePreview(text), "a big deal")
        let photo = Message(peer: "ann", id: "m2", out: false, ts: 2, status: .received,
                            type: "media", kind: .image, text: "# atardecer")
        XCTAssertEqual(messagePreview(photo), "Photo: atardecer")
        // And the search reads the text the same way (db.ts's `searchHit`).
        XCTAssertTrue(Store.isSearchHit(text, "big deal"))
    }
}

/// Dump the value as a readable string.
func describe(_ any: Any) -> String {
    func render(_ v: Any) -> String {
        switch v {
        case let s as String: return s.debugDescription
        case let n as NSNumber: return n.stringValue
        case let b as Bool: return b ? "true" : "false"
        case let arr as [Any]: return "[" + arr.map { render($0) }.joined(separator: ", ") + "]"
        case let dict as [String: Any]: return "{" + dict.keys.sorted().map { k in "\(k): " + render(dict[k]!) }.joined(separator: ", ") + "}"
        case let arr as [String: Any]: return "[" + arr.map { render($0) }.joined(separator: ", ") + "]"
        default: return String(describing: v)
        }
    }
    return render(any)
}

/// Ordered-insensitive JSON equality.
func JSONEqual(_ a: Any, _ b: Any) -> Bool {
    switch (a, b) {
    case let (x as [String: Any], y as [String: Any]):
        if x.count != y.count { return false }
        for (k, v) in x {
            guard let w = y[k], JSONEqual(v, w) else { return false }
        }
        return true
    case let (x as [Any], y as [Any]):
        if x.count != y.count { return false }
        for i in 0..<x.count where !JSONEqual(x[i], y[i]) { return false }
        return true
    case let (x as NSNumber, y as NSNumber):
        return x == y
    case let (x as String, y as String):
        return x == y
    case let (x as Bool, y as Bool):
        return x == y
    case (is NSNull, is NSNull):
        return true
    case (is NSNull, _), (_, is NSNull):
        return false
    default:
        return false
    }
}
