// The HTML of the clipboard, read as a tree.
//
// The web client parses the clipboard's HTML with the browser's own parser
// (a DOMParser) and then walks that tree to write Markdown
// (web/src/lib/paste.ts). There is no DOM here, so this file is the reader
// that stands in for it: a small HTML parser that builds the same shape of
// tree - PasteNode, an element with its attributes and children, or a run of
// text.
//
// It is not a whole HTML5 parser. It knows the tags that carry meaning for
// the paste (the block ones, the inline ones, the table ones), the void ones
// (they never have children), the raw-text ones (script, style: their
// content is not markup), the implied end tags (a <p> before a block, a <li>
// before another <li>, a cell before a cell) and the entities of the Latin-1
// set. A tag it has never heard of is kept, not dropped: its words stay,
// which is what a browser does with it too.
//
// The tree is checked against the browser's own, with the web client's own
// paste.ts as the second opinion (scripts/paste-parity/main.swift).

import Foundation

/// One node of the HTML of the clipboard.
public final class PasteNode {
    public enum Kind { case element, text }

    public let kind: Kind
    /// The tag of an element, in upper case (STRONG).
    public let name: String
    /// The attributes of an element, with their names as they came.
    public var attributes: [String: String]
    /// The children of an element.
    public var children: [PasteNode]
    /// The words of a text node.
    public var text: String

    init(kind: Kind, name: String = "", attributes: [String: String] = [:],
         children: [PasteNode] = [], text: String = "") {
        self.kind = kind
        self.name = name
        self.attributes = attributes
        self.children = children
        self.text = text
    }

    /// The words of this node and of everything under it.
    public var textContent: String {
        kind == .text ? text : children.map(\.textContent).joined()
    }

    /// The value of an attribute, or nil when it is not there.
    public func attribute(_ name: String) -> String? { attributes[name] }
}

/// Reads HTML into the tree the paste rules walk.
public enum HTMLTree {
    /// The tree of an HTML fragment: the body, with its children.
    public static func parse(_ html: String) -> PasteNode {
        var reader = Reader(Array(html))
        return reader.run()
    }

    /// The parts of a table: outside a table the browser ignores them.
    private static let tableParts: Set<String> = [
        "TD", "TH", "TR", "THEAD", "TBODY", "TFOOT", "CAPTION", "COL", "COLGROUP",
    ]

    /// Tags that never have children.
    private static let voidTags: Set<String> = [
        "AREA", "BASE", "BR", "COL", "EMBED", "HR", "IMG", "INPUT", "LINK",
        "META", "PARAM", "SOURCE", "TRACK", "WBR",
    ]

    /// Tags whose content is text, not markup.
    private static let rawTags: Set<String> = ["SCRIPT", "STYLE", "TEXTAREA", "TITLE"]

    /// Tags that close an open <p> when they start.
    private static let blockStarts: Set<String> = [
        "ADDRESS", "ARTICLE", "ASIDE", "BLOCKQUOTE", "DETAILS", "DIV", "DL",
        "FIELDSET", "FIGCAPTION", "FIGURE", "FOOTER", "FORM", "H1", "H2", "H3",
        "H4", "H5", "H6", "HEADER", "HGROUP", "HR", "MAIN", "MENU", "NAV", "OL",
        "P", "PRE", "SECTION", "TABLE", "UL",
    ]

    /// The parser itself.
    private struct Reader {
        let chars: [Character]
        var at = 0
        /// The body being built.
        let root = PasteNode(kind: .element, name: "BODY")
        /// The elements that are open, the last one being the current.
        var open: [PasteNode] = []

        init(_ chars: [Character]) { self.chars = chars }

        mutating func run() -> PasteNode {
            var text = ""
            while at < chars.count {
                if chars[at] == "<" {
                    // A "<" that starts nothing is just a character.
                    if !text.isEmpty { flush(&text) }
                    if !readTag() { text.append("<") }
                    continue
                }
                text.append(chars[at])
                at += 1
            }
            if !text.isEmpty { flush(&text) }
            return root
        }

        /// The text read so far becomes a node of the current element.
        mutating func flush(_ text: inout String) {
            let words = Entities.decode(text)
            text = ""
            guard !words.isEmpty else { return }
            append(PasteNode(kind: .text, text: words))
        }

        /// The element the new nodes go into.
        mutating func append(_ node: PasteNode) {
            if open.isEmpty {
                root.children.append(node)
            } else {
                open[open.count - 1].children.append(node)
            }
        }

        /// Reads one tag. false when what is there is not a tag after all.
        mutating func readTag() -> Bool {
            let rest = Array(chars[at...])
            if matches(rest, "<!--") {
                at += 4
                while at < chars.count {
                    if matches(Array(chars[at...]), "-->") { at += 3; break }
                    at += 1
                }
                return true
            }
            if matches(rest, "<!") || matches(rest, "<?") {
                while at < chars.count && chars[at] != ">" { at += 1 }
                if at < chars.count { at += 1 }
                return true
            }
            if matches(rest, "</") {
                at += 2
                let name = readName()
                while at < chars.count && chars[at] != ">" { at += 1 }
                if at < chars.count { at += 1 }
                close(name)
                return true
            }
            guard at + 1 < chars.count, chars[at + 1].isLetter else { return false }
            at += 1
            let name = readName().uppercased()
            let attributes = readAttributes()
            start(name, attributes)
            return true
        }

        /// The name of a tag, up to the first space or ">".
        mutating func readName() -> String {
            var name = ""
            while at < chars.count {
                let c = chars[at]
                if c.isWhitespace || c == ">" || c == "/" { break }
                name.append(c)
                at += 1
            }
            return name
        }

        /// The attributes of a tag, up to its ">".
        mutating func readAttributes() -> [String: String] {
            var out: [String: String] = [:]
            var closing = false
            while at < chars.count {
                let c = chars[at]
                if c.isWhitespace { at += 1; continue }
                if c == ">" { at += 1; break }
                if c == "/" {
                    at += 1
                    if at < chars.count && chars[at] == ">" { at += 1; closing = true; break }
                    continue
                }
                var name = ""
                while at < chars.count {
                    let d = chars[at]
                    if d.isWhitespace || d == "=" || d == ">" || d == "/" { break }
                    name.append(d)
                    at += 1
                }
                var value = ""
                var look = at
                while look < chars.count && chars[look].isWhitespace { look += 1 }
                if look < chars.count && chars[look] == "=" {
                    look += 1
                    while look < chars.count && chars[look].isWhitespace { look += 1 }
                    if look < chars.count && (chars[look] == "\"" || chars[look] == "'") {
                        let quote = chars[look]
                        look += 1
                        while look < chars.count && chars[look] != quote {
                            value.append(chars[look])
                            look += 1
                        }
                        if look < chars.count { look += 1 }
                    } else {
                        while look < chars.count {
                            let d = chars[look]
                            if d.isWhitespace || d == ">" { break }
                            value.append(d)
                            look += 1
                        }
                    }
                    at = look
                }
                if !name.isEmpty { out[name.lowercased()] = Entities.decode(value, inAttribute: true) }
            }
            _ = closing
            return out
        }

        /// A tag that opens.
        mutating func start(_ name: String, _ attributes: [String: String]) {
            // The head of a document is not part of the body.
            if name == "HEAD" {
                skipRaw("HEAD")
                return
            }
            // The body and the html of a document are the body itself.
            if name == "HTML" || name == "BODY" {
                return
            }
            impliedEnd(for: name)
            // A cell of a table that is not there: the browser ignores the
            // tag and keeps the words.
            if HTMLTree.tableParts.contains(name),
               !open.contains(where: { $0.name == "TABLE" }) {
                return
            }
            let node = PasteNode(kind: .element, name: name, attributes: attributes)
            append(node)
            if HTMLTree.voidTags.contains(name) { return }
            if HTMLTree.rawTags.contains(name) {
                let words = readRaw(name)
                if !words.isEmpty { node.children.append(PasteNode(kind: .text, text: words)) }
                return
            }
            open.append(node)
        }

        /// A tag that closes.
        mutating func close(_ name: String) {
            let name = name.uppercased()
            if name == "HTML" || name == "BODY" { return }
            guard let index = open.lastIndex(where: { $0.name == name }) else { return }
            open.removeSubrange(index...)
        }

        /// The end tags the HTML says without writing them.
        ///
        /// A browser closes the element that is open AND what was inside it:
        /// a <p> that starts while another <p> is open closes that one, and
        /// the marks inside it (a <strong>, say) close with it. The lists are
        /// the exception: a <li> only closes another <li> of the same list,
        /// so a list inside an item keeps the item open.
        mutating func impliedEnd(for name: String) {
            if HTMLTree.blockStarts.contains(name) { closeTo(["P"]) }
            switch name {
            case "LI": closeTo(["LI"], barrier: ["UL", "OL"])
            case "DT", "DD": closeTo(["DT", "DD"], barrier: ["DL"])
            case "TD", "TH": closeTo(["TD", "TH"], barrier: ["TABLE", "TR"])
            case "TR": closeTo(["TR"], barrier: ["TABLE"])
            case "OPTION": closeTo(["OPTION"])
            case "THEAD", "TBODY", "TFOOT": closeTo(["THEAD", "TBODY", "TFOOT"], barrier: ["TABLE"])
            default: break
            }
        }

        /// Closes the first of these tags that is open, and what is inside it.
        ///
        /// barrier: the tags that stop the search, as in the browser: an
        /// element of another list is not closed by a tag of this one.
        mutating func closeTo(_ names: Set<String>, barrier: Set<String> = []) {
            var index = open.count - 1
            while index >= 0 {
                let name = open[index].name
                if names.contains(name) {
                    open.removeSubrange(index...)
                    return
                }
                if barrier.contains(name) { return }
                index -= 1
            }
        }

        /// The text of a raw-text tag, up to its end tag.
        mutating func readRaw(_ name: String) -> String {
            var text = ""
            let end = "</" + name.lowercased()
            while at < chars.count {
                if matches(Array(chars[at...]), end) {
                    while at < chars.count && chars[at] != ">" { at += 1 }
                    if at < chars.count { at += 1 }
                    break
                }
                text.append(chars[at])
                at += 1
            }
            return text
        }

        /// Skips a tag and everything up to its end tag.
        mutating func skipRaw(_ name: String) {
            let end = "</" + name.lowercased()
            while at < chars.count {
                if matches(Array(chars[at...]), end) {
                    while at < chars.count && chars[at] != ">" { at += 1 }
                    if at < chars.count { at += 1 }
                    break
                }
                at += 1
            }
        }

        /// Is what is there this text?
        func matches(_ rest: [Character], _ text: String) -> Bool {
            let want = Array(text)
            guard rest.count >= want.count else { return false }
            for (i, c) in want.enumerated() {
                if rest[i].lowercased() != c.lowercased() { return false }
            }
            return true
        }
    }
}

// The entities of HTML: what a browser shows for "&amp;" is "&".
//
// The web client reads the clipboard's HTML with the browser's parser, which
// has already turned the entities into characters. This reader has to do it
// itself, or "&lt;b&gt;" would come out as the words "<b>" in the message.
//
// The set is the Latin-1 one of HTML 4 plus the few that pages really use:
// the quotes, the dashes, the ellipsis, the arrows, the maths. What is not
// here is left as it was written, which is what a browser does with an
// entity it does not know.

import Foundation

enum Entities {
    /// The named entities, by name (without the "&" and the ";").
    static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": "\u{00A0}", "iexcl": "\u{00A1}", "cent": "\u{00A2}",
        "pound": "\u{00A3}", "curren": "\u{00A4}", "yen": "\u{00A5}",
        "brvbar": "\u{00A6}", "sect": "\u{00A7}", "uml": "\u{00A8}",
        "copy": "\u{00A9}", "ordf": "\u{00AA}", "laquo": "\u{00AB}",
        "not": "\u{00AC}", "shy": "\u{00AD}", "reg": "\u{00AE}",
        "macr": "\u{00AF}", "deg": "\u{00B0}", "plusmn": "\u{00B1}",
        "sup2": "\u{00B2}", "sup3": "\u{00B3}", "acute": "\u{00B4}",
        "micro": "\u{00B5}", "para": "\u{00B6}", "middot": "\u{00B7}",
        "cedil": "\u{00B8}", "sup1": "\u{00B9}", "ordm": "\u{00BA}",
        "raquo": "\u{00BB}", "frac14": "\u{00BC}", "frac12": "\u{00BD}",
        "frac34": "\u{00BE}", "iquest": "\u{00BF}", "Agrave": "\u{00C0}",
        "Aacute": "\u{00C1}", "Acirc": "\u{00C2}", "Atilde": "\u{00C3}",
        "Auml": "\u{00C4}", "Aring": "\u{00C5}", "AElig": "\u{00C6}",
        "Ccedil": "\u{00C7}", "Egrave": "\u{00C8}", "Eacute": "\u{00C9}",
        "Ecirc": "\u{00CA}", "Euml": "\u{00CB}", "Igrave": "\u{00CC}",
        "Iacute": "\u{00CD}", "Icirc": "\u{00CE}", "Iuml": "\u{00CF}",
        "ETH": "\u{00D0}", "Ntilde": "\u{00D1}", "Ograve": "\u{00D2}",
        "Oacute": "\u{00D3}", "Ocirc": "\u{00D4}", "Otilde": "\u{00D5}",
        "Ouml": "\u{00D6}", "times": "\u{00D7}", "Oslash": "\u{00D8}",
        "Ugrave": "\u{00D9}", "Uacute": "\u{00DA}", "Ucirc": "\u{00DB}",
        "Uuml": "\u{00DC}", "Yacute": "\u{00DD}", "THORN": "\u{00DE}",
        "szlig": "\u{00DF}", "agrave": "\u{00E0}", "aacute": "\u{00E1}",
        "acirc": "\u{00E2}", "atilde": "\u{00E3}", "auml": "\u{00E4}",
        "aring": "\u{00E5}", "aelig": "\u{00E6}", "ccedil": "\u{00E7}",
        "egrave": "\u{00E8}", "eacute": "\u{00E9}", "ecirc": "\u{00EA}",
        "euml": "\u{00EB}", "igrave": "\u{00EC}", "iacute": "\u{00ED}",
        "icirc": "\u{00EE}", "iuml": "\u{00EF}", "eth": "\u{00F0}",
        "ntilde": "\u{00F1}", "ograve": "\u{00F2}", "oacute": "\u{00F3}",
        "ocirc": "\u{00F4}", "otilde": "\u{00F5}", "ouml": "\u{00F6}",
        "divide": "\u{00F7}", "oslash": "\u{00F8}", "ugrave": "\u{00F9}",
        "uacute": "\u{00FA}", "ucirc": "\u{00FB}", "uuml": "\u{00FC}",
        "yacute": "\u{00FD}", "thorn": "\u{00FE}", "yuml": "\u{00FF}",
        "OElig": "\u{0152}", "oelig": "\u{0153}", "Scaron": "\u{0160}",
        "scaron": "\u{0161}", "Yuml": "\u{0178}", "fnof": "\u{0192}",
        "circ": "\u{02C6}", "tilde": "\u{02DC}", "Alpha": "\u{0391}",
        "Beta": "\u{0392}", "Gamma": "\u{0393}", "Delta": "\u{0394}",
        "Epsilon": "\u{0395}", "Zeta": "\u{0396}", "Eta": "\u{0397}",
        "Theta": "\u{0398}", "Iota": "\u{0399}", "Kappa": "\u{039A}",
        "Lambda": "\u{039B}", "Mu": "\u{039C}", "Nu": "\u{039D}",
        "Xi": "\u{039E}", "Omicron": "\u{039F}", "Pi": "\u{03A0}",
        "Rho": "\u{03A1}", "Sigma": "\u{03A3}", "Tau": "\u{03A4}",
        "Upsilon": "\u{03A5}", "Phi": "\u{03A6}", "Chi": "\u{03A7}",
        "Psi": "\u{03A8}", "Omega": "\u{03A9}", "alpha": "\u{03B1}",
        "beta": "\u{03B2}", "gamma": "\u{03B3}", "delta": "\u{03B4}",
        "epsilon": "\u{03B5}", "zeta": "\u{03B6}", "eta": "\u{03B7}",
        "theta": "\u{03B8}", "iota": "\u{03B9}", "kappa": "\u{03BA}",
        "lambda": "\u{03BB}", "mu": "\u{03BC}", "nu": "\u{03BD}",
        "xi": "\u{03BE}", "omicron": "\u{03BF}", "pi": "\u{03C0}",
        "rho": "\u{03C1}", "sigmaf": "\u{03C2}", "sigma": "\u{03C3}",
        "tau": "\u{03C4}", "upsilon": "\u{03C5}", "phi": "\u{03C6}",
        "chi": "\u{03C7}", "psi": "\u{03C8}", "omega": "\u{03C9}",
        "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}",
        "zwnj": "\u{200C}", "zwj": "\u{200D}", "lrm": "\u{200E}",
        "rlm": "\u{200F}", "ndash": "\u{2013}", "mdash": "\u{2014}",
        "lsquo": "\u{2018}", "rsquo": "\u{2019}", "sbquo": "\u{201A}",
        "ldquo": "\u{201C}", "rdquo": "\u{201D}", "bdquo": "\u{201E}",
        "dagger": "\u{2020}", "Dagger": "\u{2021}", "bull": "\u{2022}",
        "hellip": "\u{2026}", "permil": "\u{2030}", "prime": "\u{2032}",
        "Prime": "\u{2033}", "lsaquo": "\u{2039}", "rsaquo": "\u{203A}",
        "oline": "\u{203E}", "frasl": "\u{2044}", "euro": "\u{20AC}",
        "image": "\u{2111}", "weierp": "\u{2118}", "real": "\u{211C}",
        "trade": "\u{2122}", "alefsym": "\u{2135}", "larr": "\u{2190}",
        "uarr": "\u{2191}", "rarr": "\u{2192}", "darr": "\u{2193}",
        "harr": "\u{2194}", "crarr": "\u{21B5}", "lArr": "\u{21D0}",
        "uArr": "\u{21D1}", "rArr": "\u{21D2}", "dArr": "\u{21D3}",
        "hArr": "\u{21D4}", "forall": "\u{2200}", "part": "\u{2202}",
        "exist": "\u{2203}", "empty": "\u{2205}", "nabla": "\u{2207}",
        "isin": "\u{2208}", "notin": "\u{2209}", "ni": "\u{220B}",
        "prod": "\u{220F}", "sum": "\u{2211}", "minus": "\u{2212}",
        "lowast": "\u{2217}", "radic": "\u{221A}", "prop": "\u{221D}",
        "infin": "\u{221E}", "ang": "\u{2220}", "and": "\u{2227}",
        "or": "\u{2228}", "cap": "\u{2229}", "cup": "\u{222A}",
        "int": "\u{222B}", "there4": "\u{2234}", "sim": "\u{223C}",
        "cong": "\u{2245}", "asymp": "\u{2248}", "ne": "\u{2260}",
        "equiv": "\u{2261}", "le": "\u{2264}", "ge": "\u{2265}",
        "sub": "\u{2282}", "sup": "\u{2283}", "nsub": "\u{2284}",
        "sube": "\u{2286}", "supe": "\u{2287}", "oplus": "\u{2295}",
        "otimes": "\u{2297}", "perp": "\u{22A5}", "sdot": "\u{22C5}",
        "lceil": "\u{2308}", "rceil": "\u{2309}", "lfloor": "\u{230A}",
        "rfloor": "\u{230B}", "lang": "\u{2329}", "rang": "\u{232A}",
        "loz": "\u{25CA}", "spades": "\u{2660}", "clubs": "\u{2663}",
        "hearts": "\u{2665}", "diams": "\u{2666}",
    ]

    /// The entities a browser reads even without the ";": the ones of
    /// Latin-1 and a few more ("&amp" is "&").
    static let legacy: Set<String> = [
        "amp", "lt", "gt", "quot", "nbsp", "iexcl", "cent", "pound", "curren",
        "yen", "brvbar", "sect", "uml", "copy", "ordf", "laquo", "not", "shy",
        "reg", "macr", "deg", "plusmn", "sup2", "sup3", "acute", "micro",
        "para", "middot", "cedil", "sup1", "ordm", "raquo", "frac14", "frac12",
        "frac34", "iquest", "Agrave", "Aacute", "Acirc", "Atilde", "Auml",
        "Aring", "AElig", "Ccedil", "Egrave", "Eacute", "Ecirc", "Euml",
        "Igrave", "Iacute", "Icirc", "Iuml", "ETH", "Ntilde", "Ograve",
        "Oacute", "Ocirc", "Otilde", "Ouml", "times", "Oslash", "Ugrave",
        "Uacute", "Ucirc", "Uuml", "Yacute", "THORN", "szlig", "agrave",
        "aacute", "acirc", "atilde", "auml", "aring", "aelig", "ccedil",
        "egrave", "eacute", "ecirc", "euml", "igrave", "iacute", "icirc",
        "iuml", "eth", "ntilde", "ograve", "oacute", "ocirc", "otilde", "ouml",
        "divide", "oslash", "ugrave", "uacute", "ucirc", "uuml", "yacute",
        "thorn", "yuml",
    ]

    /// The characters of an entity: "&amp;", "&#38;" and "&#x26;".
    /// The characters of an entity, with the ones that are read without the
    /// ";" and the rule of an attribute.
    ///
    /// inAttribute: in an attribute a letter or a digit after the entity
    /// stops it ("&ampx" is the text "&ampx"), because the name of an
    /// attribute could go on. In a text there is no such doubt, and the
    /// entity is read ("&amp " is "&").
    static func decode(_ text: String, inAttribute: Bool = false) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[rest.startIndex..<amp]
            rest = rest[rest.index(after: amp)...]
            // The longest name a browser reads: up to 32 characters.
            let tail = rest.prefix(34)
            if let semi = tail.firstIndex(of: ";") {
                let name = rest[rest.startIndex..<semi]
                if let found = withSemicolon(name) {
                    out += found.value
                    rest = rest[rest.index(after: semi)...]
                    continue
                }
                out += "&"
                continue
            }
            // Without the ";" a browser still reads the entities it knows
            // ("&amp" is "&"), and the numbers too ("&#65" is "A").
            guard let found = withoutSemicolon(tail) else {
                out += "&"
                continue
            }
            if inAttribute {
                let next = tail.dropFirst(found.consumed).first
                if let next, next == "=" || next.isLetter || next.isNumber {
                    out += "&"
                    continue
                }
            }
            out += found.value
            rest = rest.dropFirst(found.consumed)
        }
        out += rest
        return out
    }

    /// The entity whose name is known, with its ";".
    static func withSemicolon(_ name: Substring) -> (value: String, consumed: Int)? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let hex = digits.hasPrefix("x") || digits.hasPrefix("X")
            let body = hex ? digits.dropFirst() : digits
            let text = hex ? String(body.prefix { $0.isHexDigit }) : String(body.prefix { $0.isNumber })
            guard !text.isEmpty else { return nil }
            let value: UInt32? = hex ? UInt32(text, radix: 16) : UInt32(text, radix: 10)
            guard let value, let scalar = Unicode.Scalar(value) else { return nil }
            return (String(Character(scalar)), name.count)
        }
        guard let value = named[String(name)] else { return nil }
        return (value, name.count)
    }

    /// The entity of the text that has no ";": the longest one that is a
    /// prefix of it, and the characters it took.
    static func withoutSemicolon(_ tail: Substring) -> (value: String, consumed: Int)? {
        if tail.hasPrefix("#") {
            let digits = tail.dropFirst()
            let hex = digits.hasPrefix("x") || digits.hasPrefix("X")
            let body = hex ? digits.dropFirst() : digits
            let text = hex ? String(body.prefix { $0.isHexDigit }) : String(body.prefix { $0.isNumber })
            guard !text.isEmpty else { return nil }
            let value: UInt32? = hex ? UInt32(text, radix: 16) : UInt32(text, radix: 10)
            guard let value, let scalar = Unicode.Scalar(value) else { return nil }
            let consumed = hex ? 2 + text.count : 1 + text.count
            return (String(Character(scalar)), consumed)
        }
        // The longest name that is a prefix of the text.
        var best: (value: String, consumed: Int)?
        for name in legacy {
            guard tail.hasPrefix(name) else { continue }
            guard let value = named[name] else { continue }
            if best == nil || name.count > best!.consumed {
                best = (value, name.count)
            }
        }
        return best
    }
}
