//
//  FAIconTests.swift
//  cha7
//
//  The icons of the web: the reader of the paths and the table that carries
//  them.
//
//  The drawing itself is checked against the browser by scripts/fa-parity
//  (the same picture, pixel by pixel). Here it is checked that the reader
//  understands the language of the paths and that every icon of the web
//  comes with a drawing.
//

import XCTest
@testable import Cha7App

final class FAIconTests: XCTestCase {
    /// Every icon of the web is read without trouble and draws something.
    func testEveryIconIsRead() {
        XCTAssertGreaterThan(FA.raw.count, 80, "the web's set of icons")
        for (name, raw) in FA.raw {
            let path = SVGPath(raw.d)
            XCTAssertFalse(path.elements.isEmpty, "the icon (name) has no path")
            let icon = FAIcon(viewBox: raw.viewBox, d: raw.d)
            XCTAssertGreaterThan(icon.width(for: 16), 0, "the icon (name) has no width")
        }
    }

    /// The names the app asks for are the names the web has.
    func testTheNamesOfTheAppAreTheNamesOfTheWeb() {
        let used = ["back", "info", "fingerprint", "attach", "mic", "send", "check",
                    "check-double", "close", "more", "lock", "clock", "warn", "image",
                    "music", "trash", "reply", "edit", "copy", "ban", "bell", "device",
                    "qr", "link", "stop", "add-user", "gear", "sliders", "forward",
                    "user", "chats", "retry", "shield", "key", "plus", "down", "up",
                    "search", "download", "zoom-in", "zoom-out", "pin", "mute", "star",
                    "calendar", "photos", "github", "code", "eye-slash", "incognito",
                    "play", "pause", "p2p", "phone", "phone-off", "mic-off", "speaker",
                    "file", "group", "at", "crown", "leave", "eye", "user-xmark",
                    "verified", "timer", "box-open", "terminal", "box-done", "archive",
                    "broom", "text-size", "storage", "unread", "location", "contact",
                    "left", "right", "folder", "crop", "undo", "hide-box", "pixelate",
                    "video", "light", "screen"]
        for name in used {
            XCTAssertNotNil(FAStore.icon(name), "the icon (name) is missing")
        }
    }

    /// The width follows the box of the icon: the height is the size of the
    /// text and the width is what that box asks for.
    func testTheWidthFollowsTheBox() {
        let icon = FAStore.icon("back")
        XCTAssertNotNil(icon)
        let box = FA.raw["back"]!.viewBox
        XCTAssertEqual(icon!.width(for: 20), 20 * box.width / box.height, accuracy: 0.001)
    }

    /// The reader: the movements of the pen, in the order they are written.
    func testTheReaderUnderstandsTheLanguage() {
        let path = SVGPath("M10 20 l5 5 L30 40 h10 v5 z")
        XCTAssertEqual(path.elements.count, 6)
        guard case .move(let first) = path.elements[0] else { return XCTFail("the first is a move") }
        XCTAssertEqual(first.x, 10)
        XCTAssertEqual(first.y, 20)
        guard case .line(let second) = path.elements[1] else { return XCTFail("the second is a line") }
        XCTAssertEqual(second.x, 15)
        XCTAssertEqual(second.y, 25)
        guard case .line(let third) = path.elements[2] else { return XCTFail("the third is a line") }
        XCTAssertEqual(third.x, 30)
        XCTAssertEqual(third.y, 40)
        guard case .line(let fourth) = path.elements[3] else { return XCTFail("the fourth is a line") }
        XCTAssertEqual(fourth.x, 40)
        XCTAssertEqual(fourth.y, 40)
        guard case .line(let fifth) = path.elements[4] else { return XCTFail("the fifth is a line") }
        XCTAssertEqual(fifth.x, 40)
        XCTAssertEqual(fifth.y, 45)
        if case .close = path.elements[5] {} else { XCTFail("the last is a close") }
    }

    /// The numbers can be written without a space between them.
    func testTheNumbersWithoutSpaces() {
        let path = SVGPath("M1.5.5L2.52.5")
        XCTAssertEqual(path.elements.count, 2)
        guard case .move(let first) = path.elements[0] else { return XCTFail("the first is a move") }
        XCTAssertEqual(first.x, 1.5)
        XCTAssertEqual(first.y, 0.5)
        guard case .line(let second) = path.elements[1] else { return XCTFail("the second is a line") }
        XCTAssertEqual(second.x, 2.52)
        XCTAssertEqual(second.y, 0.5)
    }

    /// The arc is the half circle of the browser: the same chord, the same
    /// arc, whichever way the flags say (this is what the browser's
    /// getBBox says for these two paths).
    func testTheArcIsTheCircleOfTheBrowser() {
        for d in ["M0 0 a50 50 0 1 1 100 0", "M0 0 a50 50 0 0 1 100 0"] {
            let path = SVGPath(d)
            guard let box = path.bounds else { return XCTFail("the arc draws nothing") }
            XCTAssertEqual(box.minX, 0, accuracy: 0.5)
            XCTAssertEqual(box.maxX, 100, accuracy: 0.5)
            XCTAssertEqual(box.minY, -50, accuracy: 0.5)
            XCTAssertEqual(box.maxY, 0, accuracy: 0.5)
        }
    }

    /// The quadratic curve is the cubic that draws the same thing.
    func testTheQuadraticIsACubic() {
        let path = SVGPath("M0 0 Q50 50 100 0")
        guard case .cubic(let c1, let c2, let end) = path.elements[1] else {
            return XCTFail("a quadratic is a cubic")
        }
        XCTAssertEqual(end.x, 100, accuracy: 0.001)
        XCTAssertEqual(end.y, 0, accuracy: 0.001)
        XCTAssertEqual(c1.x, 100.0 / 3.0, accuracy: 0.001)
        XCTAssertEqual(c1.y, 100.0 / 3.0, accuracy: 0.001)
        XCTAssertEqual(c2.x, 100.0 - 100.0 / 3.0, accuracy: 0.001)
        XCTAssertEqual(c2.y, 100.0 / 3.0, accuracy: 0.001)
    }

    /// The smooth curve takes the mirror of the last control.
    func testTheSmoothCurve() {
        let path = SVGPath("M0 0 C10 10 20 10 30 0 S50 -10 60 0")
        guard case .cubic(let c1, _, _) = path.elements[2] else {
            return XCTFail("the third is a curve")
        }
        XCTAssertEqual(c1.x, 40, accuracy: 0.001)
        XCTAssertEqual(c1.y, -10, accuracy: 0.001)
    }

    /// The path of the icons of the web uses the whole grammar.
    func testTheGrammarOfTheWebIsTheWholeGrammar() {
        var commands = Set<String>()
        for (_, raw) in FA.raw {
            var index = raw.d.startIndex
            while index < raw.d.endIndex {
                let c = raw.d[index]
                if c.isLetter {
                    commands.insert(String(c))
                }
                index = raw.d.index(after: index)
            }
        }
        // What the web's own icons use.
        for command in ["M", "m", "L", "l", "C", "c", "S", "s", "a", "z"] {
            XCTAssertTrue(commands.contains(command), "the command \(command)")
        }
    }
}
