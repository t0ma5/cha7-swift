// Message text: links, `code`, *bold* / _italic_ / ~strike~.
//
// The port of `web/src/lib/text.ts`, and it matters for two different reasons.
// The UI needs it to draw a message; the DATABASE needs it, because a chat's
// one-line preview is `plainText` of its newest message (`batch.ts`'s
// `preview`) and `last_text` is a stored field — a native client that leaves
// the markers in writes a chat list that disagrees with the web client's.
//
// The fussiness is the spec:
//
//   * A marker opens after a start, a space or punctuation, and closes before
//     an end, a space or punctuation — never around spaces. `*a*` is bold,
//     `2*3*4` is not.
//   * A marker touching its own kind neither opens nor closes: `__init__`,
//     `**kwargs`, `~~x~~` stay as typed, which is what makes code identifiers
//     survivable in a chat about code.
//   * A line longer than `maxFormatLine` is shown as typed, and marks never
//     cross a line: the search for pairs is not linear.
//   * Nothing inside `code` is formatted, and a URL is not formatted either —
//     the only way those two rules meet is a `*` inside a link, which is a
//     character of the address and not a marker.
//
// Two things about the regexes are NOT the same as the web's, and have to be:
//
//   * JavaScript's `\s` is a fixed set (it includes U+00A0 and U+FEFF); ICU's
//     is not. So the whitespace class is written out, in full, here.
//   * JavaScript's `\b` counts only ASCII letters as word characters, and ICU
//     counts every Unicode letter. So the URL's `\b` is a lookbehind over the
//     ASCII set: "éhttps://x.com" is a link in the web client, and it has to
//     be a link here too.
//
// Every length and offset is in UTF-16 code units, because that is what
// JavaScript's `.length` and `.slice()` count: `NSString`/`NSRange` and ICU
// count the same thing, so the patterns and the 120-character cut of a preview
// land on the same character on both clients. Swift's `count` counts grapheme
// clusters and would not: an emoji is one `Character`, one grapheme, and two
// units in this comparison.
//
// The anchors are `\A` and `\z` (absolute start and end) and not `^`/`$`,
// because ICU's `^`/`$` follow the SEARCH REGION while JavaScript's follow
// the string: the web client matches against the remainder of the text after
// every pair it finds, and `^` means "the start of that remainder".

import Foundation

/// One run of a message's text, as it is drawn: plain, a link, code, or with a
/// style. Styles nest (`*bold _and italic_*`), so the runs come out flat and
/// each carries the style it is shown with.
public struct TextSpan: Sendable, Equatable {
    public var text: String
    /// Set on a link: what it opens. A bare address gets `https://` here, and
    /// stays as typed in `text`.
    public var href: String?
    public var bold = false
    public var italic = false
    public var struck = false
    public var code = false

    public init(text: String, href: String? = nil, bold: Bool = false, italic: Bool = false,
                struck: Bool = false, code: Bool = false) {
        self.text = text; self.href = href; self.bold = bold; self.italic = italic
        self.struck = struck; self.code = code
    }
}

/// The message text of both clients.
public enum MessageText {
    /// A longer line is shown as typed: the search for marker pairs is not
    /// linear (the web client's `MAX_FORMAT_LINE`).
    public static let maxFormatLine = 2048

    /// `plainText`: what a chat-list line and a notification show. The text
    /// with only the markers that really paired taken out.
    public static func plain(_ text: String) -> String {
        guard text.contains(where: { "*_~`".contains($0) }) else { return text }
        return format(text).map(\.text).joined()
    }

    /// `formatText`: code spans first, then links, then the markers.
    public static func format(_ text: String) -> [TextSpan] {
        var out: [TextSpan] = []
        var rest = text as NSString
        while true {
            // The first code span of what is left. The web's CODE_RE has no
            // `g`, so it is always the first one.
            let m = TextRE.code.first(in: rest, from: 0)
            let before: String = m.map { rest.substring(with: NSRange(location: 0, length: $0.range.location)) } ?? rest as String
            for part in linkify(before) {
                if let href = part.href { out.append(TextSpan(text: part.text, href: href)) }
                else { emphasis(part.text, Style(), into: &out) }
            }
            guard let m else { break }
            out.append(TextSpan(text: rest.substring(with: m.groups[1]), code: true))
            // The rest is what comes after the code span, backticks included.
            rest = rest.substring(from: NSMaxRange(m.range)) as NSString
        }
        return out
    }

    /// The invisible characters that change the direction text is drawn in
    /// (embeddings, overrides, isolates, the direction marks): U+061C,
    /// U+200E, U+200F, U+202A–U+202E and U+2066–U+2069.
    ///
    /// In a message they could show a link's letters in another order than its
    /// address really has, so the text is drawn, linked and summed up without
    /// them. Letters of right-to-left scripts are not touched: they still read
    /// right to left by themselves.
    public static func stripBidi(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { isBidi($0) }) else { return text }
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !isBidi(scalar) { out.append(scalar) }
        return String(out)
    }

    private static func isBidi(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x061C, 0x200E, 0x200F: return true
        case 0x202A...0x202E: return true
        case 0x2066...0x2069: return true
        default: return false
        }
    }

    /// `linkify`: plain runs and http(s) links, everything else preserved.
    static func linkify(_ text: String) -> [Part] {
        // The invisible characters that change the direction text is drawn in
        // are taken out first: they could show a link's letters in another
        // order than its address really has.
        let stripped = stripBidi(text)
        let ns = stripped as NSString
        var parts: [Part] = []
        var at = 0
        var from = 0
        while from < ns.length, let m = TextRE.url.first(in: ns, from: from) {
            let shown = trimUrl(ns.substring(with: m.range))
            let start = m.range.location
            // `bare`: an address without a scheme, opened as https://.
            let bare = !shown.lowercased().hasPrefix("http://") && !shown.lowercased().hasPrefix("https://")
            var keep = true
            if bare {
                // Part of an email, a path or a longer word: only a word that
                // starts clean is an address. ("file.js" in the middle of a
                // sentence has a letter before it; "ok." is not an address.)
                let before = start > 0 ? ns.character(at: start - 1) : 0
                if TextRE.beforeForbidden(before) { keep = false }
                else if !TextRE.address.matches(shown) { keep = false }
            } else if (shown as NSString).length <= ("https://" as NSString).length {
                keep = false
            }
            if keep {
                if start > at {
                    parts.append(Part(text: ns.substring(with: NSRange(location: at, length: start - at))))
                }
                parts.append(Part(text: shown, href: bare ? "https://" + shown : shown))
                // From where the link ENDS as shown: what `trimUrl` took off is
                // not gone, it is the text that follows the link.
                at = start + (shown as NSString).length
            }
            // The search continues after the match, kept or not.
            from = NSMaxRange(m.range)
        }
        if at < ns.length { parts.append(Part(text: ns.substring(from: at))) }
        return parts
    }

    /// `trimUrl`: the punctuation that belongs to the sentence, not the address.
    public static func trimUrl(_ raw: String) -> String {
        var url = raw
        if let cut = TextRE.trailing.trim(of: url) {
            let ns = url as NSString
            url = ns.substring(to: ns.length - cut)
        }
        while url.hasSuffix(")") {
            let ns = url as NSString
            var open = 0, close = 0
            for i in 0..<ns.length {
                let c = ns.character(at: i)
                if c == 0x28 { open += 1 } else if c == 0x29 { close += 1 }
            }
            if open >= close { break }   // the parenthesis belongs to the URL
            url = ns.substring(to: ns.length - 1)
        }
        return url
    }

    /// `*bold*`, `_italic_`, `~strike~`, nested, one line at a time.
    static func emphasis(_ text: String, _ style: Style, into out: inout [TextSpan]) {
        let ns = text as NSString
        if ns.length <= maxFormatLine {
            emphasisLine(ns, style: style, into: &out)
            return
        }
        // Marks never span lines: go line by line, and leave a very long one alone.
        var at = 0
        while at < ns.length {
            let nl = ns.range(of: "\n", options: [], range: NSRange(location: at, length: ns.length - at))
            let end = nl.location == NSNotFound ? ns.length : nl.location + 1
            let line = NSRange(location: at, length: end - at)
            if line.length > maxFormatLine { out.append(span(ns, line, style)) }
            else { emphasisLine(ns.substring(with: line) as NSString, style: style, into: &out) }
            at = end
        }
    }

    private static func emphasisLine(_ ns: NSString, style: Style, into out: inout [TextSpan]) {
        var rest = ns
        var from = 0
        while let m = TextRE.emphasis.first(in: rest, from: from) {
            let lead = rest.substring(with: m.groups[1])
            let mark = rest.substring(with: m.groups[2])
            if lead == mark {
                // "**a*": the marker touches its twin, so look one unit further
                // on in the SAME text — which is what the web client's
                // `lastIndex = m.index + 1` does without reslicing.
                from = m.range.location + 1
                continue
            }
            // What comes before, up to and INCLUDING the lead: the lead is a
            // space or a punctuation mark, and it is shown.
            let start = m.range.location + lead.utf16.count
            if start > 0 { out.append(span(rest, NSRange(location: 0, length: start), style)) }
            emphasis(rest.substring(with: m.groups[3]), style.adding(mark: mark), into: &out)
            // The pair of markers around the inner run goes: the rest of the
            // line is what comes after the closing marker.
            rest = rest.substring(from: start + m.groups[3].length + 2) as NSString
            from = 0
        }
        if rest.length > 0 { out.append(span(rest, NSRange(location: 0, length: rest.length), style)) }
    }

    /// The two styles a marker sets (the web client's `Style`).
    public struct Style: Equatable {
        public var bold = false
        public var italic = false
        public var struck = false

        func adding(mark: String) -> Style {
            var next = self
            switch mark {
            case "*": next.bold = true
            case "_": next.italic = true
            case "~": next.struck = true
            default: break
            }
            return next
        }
    }

    /// One run of the text: a link, or plain text.
    public struct Part: Sendable, Equatable {
        public var text: String
        public var href: String?
        public init(text: String, href: String? = nil) {
            self.text = text; self.href = href
        }
    }

    /// The text split into its plain runs and its links (the web client's
    /// `linkify`): each part says what it is and, for a link, what it opens.
    public static func parts(of text: String) -> [Part] { linkify(text) }

    private static func span(_ ns: NSString, _ range: NSRange, _ style: Style) -> TextSpan {
        TextSpan(text: ns.substring(with: range), bold: style.bold, italic: style.italic, struck: style.struck)
    }
}

// MARK: - The patterns the web client compiles

private enum TextRE {
    /// JavaScript's `\s`, written out: ICU's is a different set (no U+00A0,
    /// no U+FEFF), and the difference shows in a chat.
    static let space = "[\\t\\n\\v\\f\\r \u{00a0}\u{1680}\u{2000}-\u{200a}\u{2028}\u{2029}\u{202f}\u{205f}\u{3000}\u{feff}]"
    /// The characters a URL may be made of: no space, no angle bracket, no
    /// quote — and no backtick, which is what ends a `code` run written right
    /// next to an address.
    static let urlChar = "[^" + space + "<>\"'`]"

    /// The web's `CODE_RE`: one line, at least one character between the
    /// backticks.
    static let code = Regex("`([^`\\n]+)`")

    /// The web's `EMPH_RE` (`gu`): a marker opens after a start, a space or
    /// punctuation, never touches its own kind, and closes before an end, a
    /// space or punctuation. `\A` and `\z` are JavaScript's `^` and `$`.
    static let emphasis = Regex("(\\A|" + space + "|[\\p{P}\\p{S}])([*_~])(?!\\2)(?=[^" + space + "])"
        + "([^\\n]*?(?!\\2)[^" + space + "])\\2(?!\\2)(?=\\z|" + space + "|[\\p{P}\\p{S}])")

    /// The web's `URL_RE` (`gi`), with JavaScript's `\b` written as a
    /// lookbehind over ASCII word characters.
    static let url = Regex("(?<![A-Za-z0-9_])https?://" + urlChar + "+"
        + "|(?<![A-Za-z0-9_])(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+(?:"
        + URL.tlds + ")(?![a-z0-9-])(?:[/?#]" + urlChar + "*)?", [.caseInsensitive])

    /// The web's `/\.[a-z]{2,}(?:[/?#]|$)/i`: still an address after the
    /// punctuation was trimmed ("ok." is not one).
    static let address = Regex("\\.[a-z]{2,}(?:[/?#]|\\z)", [.caseInsensitive])

    /// The web's `TRAILING`: punctuation that ends a sentence far more often
    /// than it ends a URL. `*` and `~` too: after a link they close Markdown
    /// (`**https://a.example**`).
    /// The `*` is escaped on purpose: in ICU the run `}]*` inside a character
    /// class is not read as "a literal `}` and a literal `*`" — the pattern
    /// then never matches and NO trailing punctuation is ever trimmed (the
    /// web's JavaScript engine reads it as intended).
    static let trailing = Regex("[.,;:!?'\"\u{00BB}\u{201D}\u{2019}\\]}\\*~]+\\z")

    /// Top-level domains a bare address may end in — a short list on purpose,
    /// so `file.js`, `e.g.` and `v1.2` stay text.
    enum URL {
        static let tlds = """
            com|net|org|dev|app|io|ai|co|me|fi|es|de|uk|eu|us|ca|fr|it|nl|se|no|dk|ch|at|be|pl|pt|ie|ee|\
            lv|lt|cz|gr|ru|ua|tr|jp|cn|kr|in|br|mx|ar|cl|au|nz|za|info|biz|edu|gov|tv|xyz|page|site|online|\
            store|shop|tech|blog|news|cloud|link|ly|gg|to|so|sh|is|im|fm|work|art|design|studio|wiki
            """
    }

    /// The web's `/[@./\\\w-]/`: the character before a bare address that says
    /// "this is not an address" (JavaScript's `\w` is ASCII only).
    static func beforeForbidden(_ c: unichar) -> Bool {
        if c == 0x40 || c == 0x2E || c == 0x2F || c == 0x5C || c == 0x2D { return true }   // @ . / \ -
        return isWord(c)
    }

    /// JavaScript's `\w`: digits, ASCII letters, underscore.
    static func isWord(_ c: unichar) -> Bool {
        (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
    }
}

/// One of the web client's regular expressions, and the way its `lastIndex`
/// works: a search that starts where the last one stopped.
private struct Regex {
    let re: NSRegularExpression

    init(_ pattern: String, _ flags: NSRegularExpression.Options = []) {
        re = try! NSRegularExpression(pattern: pattern, options: flags)
    }

    struct Match {
        /// Where the whole match is.
        var range: NSRange
        /// The groups, indexed by group number (0 is the whole match), so a
        /// group is a range and not an Optional.
        var groups: [NSRange]
    }

    /// The first match at or after `from`.
    ///
    /// The search covers the WHOLE string and the matches before `from` are
    /// skipped, instead of searching a region that starts at `from`. The
    /// reason is the anchors: ICU's `^` and `\A` match at the beginning of
    /// the SEARCH REGION (measured, not guessed), and JavaScript's `^` is
    /// absolute — it is the beginning of the string, whatever `lastIndex`
    /// says. So the region would move the anchor to `from` and the web
    /// client's "**a*" would become a bold pair.
    func first(in ns: NSString, from: Int) -> Match? {
        var found: Match?
        re.enumerateMatches(in: ns as String, options: [], range: NSRange(location: 0, length: ns.length)) { m, _, stop in
            guard let m else { return }
            guard m.range.location >= from else { return }
            var groups = [NSRange](repeating: NSRange(location: NSNotFound, length: 0), count: m.numberOfRanges)
            for n in 0..<m.numberOfRanges { groups[n] = m.range(at: n) }
            found = Match(range: m.range, groups: groups)
            stop.pointee = true
        }
        return found
    }

    func matches(_ s: String) -> Bool {
        re.firstMatch(in: s, options: [], range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    /// How many characters a trailing run of this pattern is (nil: none).
    func trim(of s: String) -> Int? {
        let ns = s as NSString
        guard let found = re.firstMatch(in: s, options: [], range: NSRange(location: 0, length: ns.length)),
              found.range.location + found.range.length == ns.length, found.range.length > 0
        else { return nil }
        return found.range.length
    }
}
