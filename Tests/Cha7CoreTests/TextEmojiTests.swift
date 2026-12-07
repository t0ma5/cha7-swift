// The big emoji of a message (the web's `bigEmoji`) and the old school
// emoticons the reactions are drawn with.
//
// The cases come from the web client (`scripts/text-test.ts`, the "Big emoji"
// block): the web is the authority on what is drawn big, and a native client
// that disagrees draws the same message two ways.
//
// The emoticons are the user's decision and the web has no such table: the
// emojis are drawn old school, as text and not as colour glyphs. The wire
// still carries the same emoji (`Payload.swift`'s `reactions`).

import XCTest
@testable import Cha7Core

final class TextEmojiTests: XCTestCase {
    /// The emoji the web's cases are built with.
    private let smile = "\u{1F600}"
    private let thumbTone = "\u{1F44D}\u{1F3FD}"                 // thumbs up, medium skin tone
    private let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"  // man, woman, girl, boy joined
    private let flagES = "\u{1F1EA}\u{1F1F8}"
    private let scotland = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}"
    private let rainbow = "\u{1F3F3}\u{FE0F}\u{200D}\u{1F308}"
    private let heart = "\u{2764}\u{FE0F}"
    private let keycap = "1\u{FE0F}\u{20E3}"
    private let hashcap = "#\u{FE0F}\u{20E3}"

    /// `bigEmoji`: the web's cases, one by one.
    func testBigEmoji() {
        let big: [(String, String, Int)] = [
            ("one", smile, 1),
            ("one, with spaces and a line break around it", " \n\(smile) ", 1),
            ("two are text", smile + smile, 0),
            ("three are text", " \(smile) \(heart)\n\(smile) ", 0),
            ("four are text", String(repeating: smile, count: 4), 0),
            ("a skin tone is one", thumbTone, 1),
            ("a joined family is one", family, 1),
            ("a family, a flag and a keycap are three: text", family + flagES + keycap, 0),
            ("a flag is one", flagES, 1),
            ("two flags are text", flagES + flagES, 0),
            ("a flag made of tags is one", scotland, 1),
            ("a joined flag is one", rainbow, 1),
            ("half a flag is text", "\u{1F1EA}", 0),
            ("a heart drawn as an emoji", heart, 1),
            ("a keycap", keycap, 1),
            ("a # keycap", hashcap, 1),
            ("a digit is text", "1", 0),
            ("# is text", "#", 0),
            ("digits and signs are text", "12 # *", 0),
            ("\"ok :)\" is text", "ok :)", 0),
            ("a smiley of signs is text", ":)", 0),
            ("an emoji with a word is text", "\(smile) ok", 0),
            ("an emoji with a digit is text", "\(smile)1", 0),
            ("text signs stay small", "\u{00A9}", 0),
            ("a text heart (no emoji form asked) stays small", "\u{2764}", 0),
            ("a mark stacked on an emoji is text", "\(smile)\u{0301}", 0),
            ("empty and blank", "", 0),
            ("only spaces", "  \n ", 0),
            ("a long text is not looked at", smile + String(repeating: " ", count: 200), 0),
        ]
        for (name, text, want) in big {
            XCTAssertEqual(TextEmoji.bigEmoji(text), want, name)
        }
    }

    /// The edge cases the web's list does not spell out.
    func testBigEmojiEdges() {
        // A flag of one letter is not a flag.
        XCTAssertEqual(TextEmoji.bigEmoji("\u{1F1EA}"), 0)
        // A keycap of every kind is one emoji.
        XCTAssertEqual(TextEmoji.bigEmoji("1\u{FE0F}\u{20E3}"), 1)
        XCTAssertEqual(TextEmoji.bigEmoji("#\u{FE0F}\u{20E3}"), 1)
        XCTAssertEqual(TextEmoji.bigEmoji("*\u{FE0F}\u{20E3}"), 1)
        // A profession joined to a person is one emoji.
        XCTAssertEqual(TextEmoji.bigEmoji("\u{1F468}\u{200D}\u{1F4BB}"), 1)
        // A skin tone of its own is not an emoji.
        XCTAssertEqual(TextEmoji.bigEmoji("\u{1F3FD}"), 0)
        // The white space around an emoji does not stop it being one.
        XCTAssertEqual(TextEmoji.bigEmoji("  \n\(smile)\t "), 1)
        // Two emoji are text, even with a line break between them.
        XCTAssertEqual(TextEmoji.bigEmoji(smile + "\n" + smile), 0)
        // A letter anywhere is text.
        XCTAssertEqual(TextEmoji.bigEmoji("\(smile)a"), 0)
        XCTAssertEqual(TextEmoji.bigEmoji("a\(smile)"), 0)
        // The text signs the web names stay small.
        XCTAssertEqual(TextEmoji.bigEmoji("\u{2122}"), 0)   // ™
        XCTAssertEqual(TextEmoji.bigEmoji("\u{2194}"), 0)   // ↔
        XCTAssertEqual(TextEmoji.bigEmoji("\u{263A}"), 0)   // ☺
        // The invisible characters that change the direction are taken out
        // first, so an emoji wrapped in them is still one emoji.
        XCTAssertEqual(TextEmoji.bigEmoji("\u{200E}\(smile)\u{200F}"), 1)
    }

    /// The length is measured in UTF-16 code units, as JavaScript's
    /// `.length` measures it: an emoji is two units, and the cut lands on the
    /// same text on both clients.
    func testBigEmojiLength() {
        // 120 units is still looked at, 121 is not.
        XCTAssertEqual(TextEmoji.bigEmoji(smile + String(repeating: " ", count: 118)), 1)
        XCTAssertEqual(TextEmoji.bigEmoji(smile + String(repeating: " ", count: 119)), 0)
    }

    /// The old school emoticons: each reaction and the text it is drawn with.
    func testEmoticons() {
        let want: [(String, String)] = [
            ("\u{1F44D}", ":)"),         // 👍 like
            ("\u{2764}\u{FE0F}", "<3"), // ❤️ love
            ("\u{1F605}", ":D"),         // 😅 joy
            ("\u{1F64F}", ":P"),         // 🙏 grateful
            ("\u{1F440}", "(T)"),        // 👀 cool
            ("\u{1F972}", ":'("),        // 🥲 touched
        ]
        for (emoji, text) in want {
            XCTAssertEqual(TextEmoji.emoticon(forEmoji: emoji), text, emoji.debugDescription)
        }
    }

    /// An emoji that is not in the table has no emoticon: it is drawn as it is.
    func testUnknownEmojiHasNoEmoticon() {
        XCTAssertNil(TextEmoji.emoticon(forEmoji: "\u{1F600}"))
        XCTAssertNil(TextEmoji.emoticon(forEmoji: ""))
        XCTAssertNil(TextEmoji.emoticon(forEmoji: ":)"))
    }

    /// The table has the six reactions of the protocol, and nothing else: the
    /// app draws the pill and the menu with them.
    func testTheTableIsTheReactions() {
        XCTAssertEqual(TextEmoji.emoticons.count, 6)
        XCTAssertEqual(TextEmoji.emoticons.map(\.emoji), reactions)
        for e in TextEmoji.emoticons {
            XCTAssertEqual(TextEmoji.emoticon(forEmoji: e.emoji), e.emoticon)
        }
    }

    /// A text as it is drawn: a text that is only one emoji is drawn as its
    /// emoticon; any other text is as it is.
    func testDrawn() {
        XCTAssertEqual(TextEmoji.drawn("\u{1F605}"), ":D")
        XCTAssertEqual(TextEmoji.drawn("  \u{1F605}  "), ":D", "the spaces around are as typed")
        XCTAssertEqual(TextEmoji.drawn("\u{1F44D}"), ":)")
        XCTAssertEqual(TextEmoji.drawn("hola \u{1F605}"), "hola \u{1F605}", "a text with more is as typed")
        XCTAssertEqual(TextEmoji.drawn("\u{1F605}\u{1F605}"), "\u{1F605}\u{1F605}", "two emoji are not one")
        XCTAssertEqual(TextEmoji.drawn(""), "")
    }
}
