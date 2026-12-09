// The @mentions of a message: the text split at the "@Name" tokens of the
// members, for the highlight.
//
// The port of the web client's `mentionParts` (web/src/lib/groups.ts:383),
// which is what the web's `FormattedText.svelte` draws the highlight with:
// the longest name first, an "@" that opens a mention and not one that does
// not, and a token that does not run on into a longer word.

import XCTest
@testable import Cha7Core

final class MentionPartsTests: XCTestCase {
    /// The pieces of a text, in order.
    private func parts(_ text: String, _ names: [String]) -> [String] {
        GroupFlow.mentionParts(text, names: names).map(\.text)
    }

    /// The mentions of a text, in order.
    private func mentions(_ text: String, _ names: [String]) -> [String] {
        GroupFlow.mentionParts(text, names: names).filter(\.isMention).map(\.text)
    }

    /// A text with no mention in it is one piece, and it is not a mention.
    func testAPlainTextIsOnePiece() {
        let out = GroupFlow.mentionParts("hola mundo", names: ["Ann"])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].text, "hola mundo")
        XCTAssertFalse(out[0].isMention)
    }

    /// The mention is a piece of its own, with the "@" in it.
    func testTheMentionIsAPieceOfItsOwn() {
        let out = GroupFlow.mentionParts("hola @Ann", names: ["Ann"])
        XCTAssertEqual(out.map(\.text), ["hola ", "@Ann"])
        XCTAssertEqual(out.map(\.isMention), [false, true])
    }

    /// The longest name first: "@Ann Lee" is Ann Lee, not Ann.
    func testTheLongestNameWins() {
        XCTAssertEqual(mentions("hola @Ann Lee", ["Ann", "Ann Lee"]), ["@Ann Lee"])
        XCTAssertEqual(parts("hola @Ann Lee", ["Ann", "Ann Lee"]), ["hola ", "@Ann Lee"])
    }

    /// A mention at the very start of the text is one.
    func testAMentionAtTheStart() {
        XCTAssertEqual(mentions("@Ann hola", ["Ann"]), ["@Ann"])
    }

    /// Two mentions, and the words between them.
    func testTwoMentions() {
        let out = GroupFlow.mentionParts("@Ann y @Beto", names: ["Ann", "Beto"])
        XCTAssertEqual(out.map(\.text), ["@Ann", " y ", "@Beto"])
        XCTAssertEqual(out.map(\.isMention), [true, false, true])
    }

    /// The "@" of an e-mail address is not a mention.
    func testTheAtOfAnEMailIsNotAMention() {
        XCTAssertTrue(mentions("escribe a ann@beto.com", ["Beto"]).isEmpty)
    }

    /// A token that runs on into a longer word is not a mention: "@Bobby" is
    /// not Bo.
    func testATokenThatRunsOnIsNotAMention() {
        XCTAssertTrue(mentions("hola @Bobby", ["Bo"]).isEmpty)
        XCTAssertTrue(mentions("hola @Bob", ["Bo"]).isEmpty)
        XCTAssertEqual(mentions("hola @Bo", ["Bo"]), ["@Bo"])
    }

    /// A name that is not in the text is no mention.
    func testANameThatIsNotThere() {
        XCTAssertTrue(mentions("hola @Zoe", ["Ann"]).isEmpty)
        XCTAssertEqual(parts("hola @Zoe", ["Ann"]), ["hola @Zoe"])
    }
}
