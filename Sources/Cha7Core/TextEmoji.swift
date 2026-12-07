// Big emoji: a message that is nothing but one emoji, and the old school
// emoticons the reactions are drawn with.
//
// The port of `web/src/lib/text.ts`'s "Big emoji: a message that is only one
// emoji" (`bigEmoji`). The web draws such a message with a big emoji; the
// native client draws it the same way.
//
// Two things are NOT the same as the web's, and have to be:
//
//   * The web counts the graphemes with `Intl.Segmenter`; here a `Character`
//     is the same thing: a ZWJ family, a flag and a keycap are one
//     `Character`, as they are one grapheme there.
//   * The web measures the text in UTF-16 code units (JavaScript's
//     `.length`), so the "too long to look at" cut lands on the same text on
//     both clients; `String.count` counts graphemes and would not.
//
// The emoticons at the end are an INTENTIONAL difference, and the web has
// none of them: the user wants the emojis drawn old school, as text and not as
// colour glyphs. Only the DRAWING changes; the wire still carries the same
// emoji (`Payload.swift`'s `reactions`).

import Foundation

/// The emoji of a message: how big it is drawn, and how it is spelled when it
/// is drawn old school.
public enum TextEmoji {
    // MARK: - Big emoji

    /// A longer text is never "only one emoji" (the web's `EMOJI_MAX_TEXT`):
    /// the longest one, a family of seven, is far shorter.
    private static let maxText = 120

    /// 1 when the text is nothing but one emoji (spaces and line breaks around
    /// it allowed), else 0. Such a message is drawn large; two emoji are
    /// ordinary text (large, they read as shouting and fill the screen).
    ///
    /// One emoji is: a flag (two regional letters), a keycap (1️⃣ #️⃣), or a
    /// picture with its skin tone, its tag letters (the flag of Scotland) and
    /// the pictures joined to it (a family, a profession). A digit or `#`
    /// alone is text.
    ///
    /// Only what is drawn as a picture is drawn big: © ™ ↔ and a bare ☺ or ❤
    /// stay small (the web's `EMOJI.shown`).
    public static func bigEmoji(_ raw: String) -> Int {
        guard !raw.isEmpty, raw.utf16.count <= maxText else { return 0 }
        let s = stripped(raw)
        guard !s.isEmpty else { return 0 }
        // Any letter: text (the common case, answered at once).
        guard !EmojiRE.letter.matches(s) else { return 0 }
        // One grapheme: a ZWJ family, a flag and a keycap are one `Character`,
        // as they are one grapheme in the browser.
        guard s.count == 1 else { return 0 }
        // And it has to be drawn as a picture, not as a text sign.
        return EmojiRE.one.matches(s) && EmojiRE.shown.matches(s) ? 1 : 0
    }

    /// The text with the invisible characters that change the direction it is
    /// drawn in taken out (the web's `stripBidi`) and the white space gone:
    /// only what is left is drawn, so only what is left can be an emoji.
    ///
    /// The invisible characters are the web's own set: the web takes out
    /// U+2066–U+2069, and not the deprecated U+206A–U+206F.
    private static func stripped(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars where !isBidi(scalar) && !isSpace(scalar) {
            out.append(scalar)
        }
        return String(out)
    }

    /// The characters that change the direction text is drawn in (the web's
    /// `BIDI_RE`).
    private static func isBidi(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x061C, 0x200E, 0x200F: return true
        case 0x202A...0x202E: return true
        case 0x2066...0x2069: return true
        default: return false
        }
    }

    /// JavaScript's `\s`, written out: ICU's is a different set (no U+00A0,
    /// no U+FEFF), the same difference `Text.swift` keeps in mind for its own
    /// patterns.
    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0x00A0, 0x1680: return true
        case 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F: return true
        case 0x3000, 0xFEFF: return true
        default: return false
        }
    }

    // MARK: - Old school emoticons

    /// One reaction and the emoticon it is drawn with.
    public struct Emoticon: Sendable, Equatable {
        /// The emoji of the protocol: what travels on the wire.
        public let emoji: String
        /// The text it is drawn with, old school.
        public let emoticon: String

        public init(emoji: String, emoticon: String) {
            self.emoji = emoji; self.emoticon = emoticon
        }
    }

    /// The six reactions of the protocol (`Payload.swift`'s `reactions`) and
    /// the emoticon each one is drawn with.
    ///
    /// This is only for DRAWING: the wire still carries the emoji.
    public static let emoticons: [Emoticon] = [
        Emoticon(emoji: "\u{1F44D}", emoticon: ":)"),         // 👍 like
        Emoticon(emoji: "\u{2764}\u{FE0F}", emoticon: "<3"), // ❤️ love
        Emoticon(emoji: "\u{1F605}", emoticon: ":D"),         // 😅 joy
        Emoticon(emoji: "\u{1F64F}", emoticon: ":P"),         // 🙏 grateful
        Emoticon(emoji: "\u{1F440}", emoticon: "(T)"),        // 👀 cool
        Emoticon(emoji: "\u{1F972}", emoticon: ":'("),        // 🥲 touched
    ]

    /// The emoticon an emoji is drawn with, or nil when there is none (then
    /// the app draws the emoji as it is).
    public static func emoticon(forEmoji emoji: String) -> String? {
        emoticonTable[emoji]
    }

    /// A text as it is drawn: a text that is only one emoji is drawn as the
    /// old-school emoticon that stands for it. Any other text is as it is.
    ///
    /// This is the only difference with the web: it draws the colour emoji,
    /// this app draws the text.
    public static func drawn(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard bigEmoji(trimmed) > 0 else { return text }
        return emoticon(forEmoji: trimmed) ?? text
    }

    private static let emoticonTable: [String: String] =
        Dictionary(uniqueKeysWithValues: emoticons.map { ($0.emoji, $0.emoticon) })
}

// MARK: - The patterns

/// The patterns of the web client's `EMOJI`. It builds them at run time (a
/// browser that does not know these Unicode classes gets no big emoji instead
/// of an error); ICU knows them, so they are written out here.
private enum EmojiRE {
    /// A picture with its variation selector or its skin tone.
    private static let pic =
        "\\p{Extended_Pictographic}(?:\\x{FE0F}|[\\x{1F3FB}-\\x{1F3FF}])?"

    /// The web's `EMOJI.one`: a flag (two regional letters), a keycap, or a
    /// picture with its tag letters (the flag of Scotland) and the pictures
    /// joined to it (a family, a profession).
    static let one = Pattern(
        "\\A(?:[\\x{1F1E6}-\\x{1F1FF}]{2}|[0-9#*]\\x{FE0F}?\\x{20E3}|"
        + pic + "(?:[\\x{E0020}-\\x{E007E}]+\\x{E007F})?(?:\\x{200D}" + pic + "){0,7})\\z")

    /// The web's `EMOJI.shown`: drawn as a picture, not as a text sign, so a
    /// bare © ™ ↔ ☺ or ❤ stays small.
    static let shown = Pattern("\\p{Emoji_Presentation}|\\x{FE0F}|\\x{20E3}")

    /// Any letter: the text is not an emoji.
    static let letter = Pattern("\\p{L}")
}

/// One of the web client's regular expressions, matched against a whole text.
private struct Pattern {
    private let re: NSRegularExpression

    init(_ pattern: String) {
        re = try! NSRegularExpression(pattern: pattern)
    }

    /// Does the pattern match anywhere in the text?
    func matches(_ text: String) -> Bool {
        re.firstMatch(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
}
