// Message formatting: Markdown (CommonMark with the usual GitHub extras), plus
// cha7's ||spoilers||. This is the port of `web/src/lib/markdown.ts`, block for
// block. The web client is the source of truth: only the app draws any of this,
// and the text sent is exactly what was typed. The result is a tree of blocks
// holding plain strings with flags; the views draw them as text nodes (never as
// HTML), so markup typed in a message stays text.
//
// A chat is not a document, so a few rules differ from CommonMark on purpose:
//   - every line break is a line break (lines are not merged into paragraphs);
//   - four spaces do not make a code block (only fences do);
//   - bold / italic / strike and inline code never span a line break;
//   - a single `*` between two letters or digits is text (2*3*4);
//   - `>` needs a space after it to quote (">:(" stays text);
//   - a list item shows the number it was typed with.

import Foundation

// ---------- types ----------

/// One run of a block's text, as drawn. Styles nest (`*bold _and italic_*`),
/// so the runs come out flat and each carries the style it is shown with.
public struct Span: Sendable, Equatable {
    public var text: String
    /// Bare address / http(s) link: what it opens.
    public var href: String?
    /// Host of a `[text](address)` link (or the mail address), drawn small
    /// after the text, so a link can't pose as another site.
    public var host: String?
    public var b = false
    public var i = false
    public var s = false
    /// Inline code: monospace, as typed.
    public var code = false
    /// Part of a `||spoiler||`: hidden until tapped. The number is which
    /// spoiler of the message it is (0, 1, …).
    public var sp: Int?

    public init(text: String, href: String? = nil, host: String? = nil,
                b: Bool = false, i: Bool = false, s: Bool = false,
                code: Bool = false, sp: Int? = nil) {
        self.text = text; self.href = href; self.host = host
        self.b = b; self.i = i; self.s = s; self.code = code; self.sp = sp
    }

    /// The span as the web client's JSON: only the keys that are set.
    public func json() -> [String: Any] {
        var out: [String: Any] = ["text": text]
        if let href { out["href"] = href }
        if let host { out["host"] = host }
        if b { out["b"] = true }
        if i { out["i"] = true }
        if s { out["s"] = true }
        if code { out["code"] = true }
        if let sp { out["sp"] = sp }
        return out
    }
}

/// How a table column is aligned: left, centre, right, or not said.
public enum Align: String, Sendable, Equatable {
    case none = ""
    case left = "l"
    case center = "c"
    case right = "r"
}

/// A task box: `- [ ] milk` (open) or `- [x] milk` (done); also a line that
/// starts with the box alone. JSON: "open" / "done", like the web's.
public enum ItemBox: String, Sendable, Equatable {
    case open = "open"
    case done = "done"
}

public struct Item: Sendable, Equatable {
    /// An ordered item: the number it was typed with.
    public var num: Int?
    /// A task box (see ItemBox).
    public var box: ItemBox?
    public var blocks: [Block]

    public init(num: Int? = nil, box: ItemBox? = nil, blocks: [Block]) {
        self.num = num; self.box = box; self.blocks = blocks
    }

    public func json() -> [String: Any] {
        var out: [String: Any] = ["blocks": blocks.map { $0.json() }]
        if let num { out["num"] = num }
        if let box { out["box"] = box.rawValue }
        return out
    }
}

public enum Block: Sendable, Equatable {
    /// Lines of text. Line breaks (and empty lines) are inside the spans.
    case p(spans: [Span])
    case h(level: Int, spans: [Span])
    /// A code block: monospace, whitespace kept, scrolls sideways.
    case pre(text: String, lang: String)
    case hr
    case quote(blocks: [Block])
    case list(ordered: Bool, items: [Item])
    case table(align: [Align], head: [[Span]], rows: [[[Span]]])

    public func json() -> [String: Any] {
        switch self {
        case .p(let spans):
            return ["kind": "p", "spans": spans.map { $0.json() }]
        case .h(let level, let spans):
            return ["kind": "h", "level": level, "spans": spans.map { $0.json() }]
        case .pre(let text, let lang):
            return ["kind": "pre", "text": text, "lang": lang]
        case .hr:
            return ["kind": "hr"]
        case .quote(let blocks):
            return ["kind": "quote", "blocks": blocks.map { $0.json() }]
        case .list(let ordered, let items):
            return ["kind": "list", "ordered": ordered, "items": items.map { $0.json() }]
        case .table(let align, let head, let rows):
            return ["kind": "table",
                    "align": align.map { $0.rawValue },
                    "head": head.map { cells in cells.map { s in s.json() } },
                    "rows": rows.map { row in row.map { cells in cells.map { s in s.json() } } }]
        }
    }
}

// ---------- constants ----------

/// What one plain line (chat list, quote, notification) shows instead of a spoiler.
public let SPOILER_MASK = "▒▒▒"
public let BOX_OPEN = "☐"
/// ✓, not ☑: the app's font (Inter) draws ☑ as a speaker-like shape.
public let BOX_DONE = "✓"

/// A longer line keeps its `*` `_` `~` as typed: pairing them is not linear.
public let MAX_FORMAT_LINE = 2048
/// A longer text is shown as typed (links only). Messages are far shorter.
public let MAX_FORMAT_TEXT = 32_768
/// Quotes and lists nested deeper than this are shown as typed.
private let MAX_DEPTH = 6
/// A table with more columns is shown as typed.
private let MAX_COLS = 16
private let MAX_LABEL = 500
private let MAX_DEST = 2048

// ---------- JS-compatibility helpers ----------

/// JavaScript's `\s`, written out (the same set Text.swift writes).
private let WS = "[\\t\\n\\v\\f\\r \\u00a0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000\\ufeff]"
private let WS_RE = try! NSRegularExpression(pattern: WS, options: [])

private func isWsCode(_ c: UInt16) -> Bool {
    switch c {
    case 0x0020, 0x0009, 0x000A, 0x000B, 0x000C, 0x000D: return true
    case 0x00A0, 0x1680: return true
    case 0x2000...0x200A: return true
    case 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
    default: return false
    }
}

/// `\s` in the web client: true when the character is one of JS whitespace chars.
private func isSpace(_ c: UInt16) -> Bool { c == 0 ? true : isWsCode(c) }

/// The JS `.trim()`/`.trimStart()` rules: JS whitespace on each edge.
private func trimJS(_ s: String) -> String {
    let ns = s as NSString
    var lo = 0, hi = ns.length
    while lo < hi && isWsCode(ns.character(at: lo)) { lo += 1 }
    while hi > lo && isWsCode(ns.character(at: hi - 1)) { hi -= 1 }
    return ns.substring(with: NSRange(location: lo, length: hi - lo))
}
private func trimLeftJS(_ s: String) -> String {
    let ns = s as NSString
    var lo = 0
    while lo < ns.length && isWsCode(ns.character(at: lo)) { lo += 1 }
    return ns.substring(with: NSRange(location: lo, length: ns.length - lo))
}

private func isBlankLine(_ line: String) -> Bool {
    let ns = line as NSString
    for i in 0..<ns.length where !isWsCode(ns.character(at: i)) { return false }
    return true
}

private func indentOf(_ line: String) -> Int {
    let ns = line as NSString
    var lo = 0
    while lo < ns.length {
        let c = ns.character(at: lo)
        if c == 0x0020 || c == 0x0009 { lo += 1 } else { break }
    }
    return lo
}

/// Tabs at the start of a line count as four spaces.
private func untab(_ line: String) -> String {
    let ns = line as NSString
    var lo = 0
    while lo < ns.length {
        let c = ns.character(at: lo)
        if c == 0x0020 { lo += 1 } else if c == 0x0009 { lo += 1 } else { break }
    }
    guard lo > 0 else { return line }
    var head = ns.substring(with: NSRange(location: 0, length: lo))
    head = head.replacingOccurrences(of: "\t", with: "    ")
    return head + ns.substring(with: NSRange(location: lo, length: ns.length - lo))
}

/// Take text[from, to) of the given full NSString, as `String`.
private func substr(_ ns: NSString, _ from: Int, _ to: Int) -> String {
    ns.substring(with: NSRange(location: from, length: max(0, to - from)))
}

/// The stretches [start, end) of lines longer than MAX_FORMAT_LINE.
private func longLines(_ text: String) -> [(Int, Int)] {
    let ns = text as NSString
    var out: [(Int, Int)] = []
    if ns.length <= MAX_FORMAT_LINE { return out }
    var at = 0
    while at <= ns.length {
        let nl = ns.range(of: "\n", options: [], range: NSRange(location: at, length: ns.length - at))
        let end = nl.location == NSNotFound ? ns.length : nl.location
        if end - at > MAX_FORMAT_LINE { out.append((at, end)) }
        at = end + 1
    }
    return out
}

// ---------- inline: code, spoilers, links, bold / italic / strike ----------

typealias StyleKey = String // "b" | "i" | "s"

private struct Delim {
    let ch: String          // single char
    var n: Int              // length of the run as typed
    var left: Int           // how much of it is still unused
    var open: Bool
    var close: Bool
    var opens: [StyleKey]
    var closes: [StyleKey]
}

private enum Tok {
    case text(String)
    case span(Span)
    case delim(Delim)
}

private let PUNCT_RE = try! NSRegularExpression(pattern: "[\\p{P}\\p{S}]", options: [])
private let ALNUM_RE = try! NSRegularExpression(pattern: "[A-Za-z0-9]", options: [])
private let INLINE_RE = try! NSRegularExpression(pattern: #"[\\`|\[<*_~]"#, options: [])
private let SPECIAL_RE = try! NSRegularExpression(pattern: #"[\\`|\[<]"#, options: [])
private let DELIM_RE = try! NSRegularExpression(pattern: #"\n|\*+|_+|~+"#, options: [])
private let ANGLE_RE = try! NSRegularExpression(pattern: #"^<(https?:\/\/[^\s<>]+)>"#, options: [.caseInsensitive])

/// A stretch without code, spoilers or `[text](address)` links: bare links
/// first (never formatted inside), then the delimiters.
private func plain(_ text: String, _ from: Int, _ to: Int, _ links: Bool, _ long: [(Int, Int)], _ toks: inout [Tok]) {
    guard to > from else { return }
    if !links { return delims(text, from, to, long, &toks) }
    let ns = text as NSString
    var at = from
    let parts = MessageText.linkify(substr(ns, from, to))
    for (idx, part) in parts.enumerated() {
        if let href = part.href {
            // The web's `plain`: a link is a link (never formatted inside), and
            // its shown text is the address without the sentence's punctuation.
            let shown = part.text
            toks.append(.span(Span(text: shown, href: href)))
            at += shown.utf16.count
        } else {
            let end = at + part.text.utf16.count
            delims(text, at, end, long, &toks)
            at = end
        }
    }
    if at < to { delims(text, at, to, long, &toks) }
}

/// The web's `delims`: cut text[from, to) at line breaks and runs of `*`, `_`, `~`.
private func delims(_ text: String, _ from: Int, _ to: Int, _ long: [(Int, Int)], _ toks: inout [Tok]) {
    let ns = text as NSString
    let s = substr(ns, from, to)
    let sLen = s.utf16.count
    var at = 0
    DELIM_RE.enumerateMatches(in: s, range: NSRange(location: 0, length: sLen)) { m, _, _ in
        guard let m, m.range.length > 0 else { return }
        let i = m.range.location
        if i > at { toks.append(.text(substr(s as NSString, at, i))) }
        at = i + m.range.length
        let run = substr(s as NSString, i, i + m.range.length)
        let ch = run.prefix(1).description
        let abs = from + i
        var open = false
        var close = false
        if ch != "\n" && (ch != "~" || run.count == 2) && !long.contains(where: { abs >= $0.0 && abs < $0.1 }) {
            // Before/after chars: out of range means '' in the web, so blank('')=true.
            let before = abs - 1 >= 0 ? ns.substring(with: NSRange(location: abs - 1, length: 1)) : ""
            let after = (abs + run.count) < ns.length ? ns.substring(with: NSRange(location: abs + run.count, length: 1)) : ""
            // 2*3*4, a*b: maths, not italics.
            let mathsOff = !(ch == "*" && run.count == 1 && alnumTest(before) && alnumTest(after))
            if mathsOff {
                let pb = punctTest(before)
                let pa = punctTest(after)
                let lf = !blank(after) && (!pa || blank(before) || pb)
                let rf = !blank(before) && (!pb || blank(after) || pa)
                open = ch == "_" ? lf && (!rf || pb) : lf
                close = ch == "_" ? rf && (!lf || pa) : rf
            }
        }
        if open || close {
            toks.append(.delim(Delim(ch: ch, n: run.count, left: run.count, open: open, close: close, opens: [], closes: [])))
        } else {
            toks.append(.text(run))
        }
    }
    if at < sLen { toks.append(.text(substr(s as NSString, at, sLen))) }
}

private func blank(_ c: String) -> Bool {
    c.isEmpty || WS_RE.firstMatch(in: c, range: NSRange(location: 0, length: c.utf16.count)) != nil
}
private func punctTest(_ c: String) -> Bool {
    guard !c.isEmpty else { return false }
    return PUNCT_RE.firstMatch(in: c, range: NSRange(location: 0, length: c.utf16.count)) != nil
}
private func alnumTest(_ c: String) -> Bool {
    guard !c.isEmpty else { return false }
    return ALNUM_RE.firstMatch(in: c, range: NSRange(location: 0, length: c.utf16.count)) != nil
}


// ---------- links ----------

struct MdLink {
    /// Just after the closing parenthesis.
    let end: Int
    let label: String
    let href: String
    let host: String
}

/// A `[text](address)` link whose `[` is at `i`, or null. The address may be
/// in <angle brackets>, and a "title" may follow it (not shown). Only http(s)
/// and mailto addresses make a link: with anything else (javascript:, a
/// relative path) the whole thing stays as typed.
private func mdLink(_ text: String, _ i: Int) -> MdLink? {
    var p = i + 1
    var depth = 1
    let ns = text as NSString
    let stop = min(ns.length, i + 1 + MAX_LABEL)
    var closed = false
    while p < stop {
        let c = ns.character(at: p)
        if c == 0x000A { return nil } // "\n"
        if c == 0x005C { p += 1 } // backslash escapes next
        else if c == 0x005B { depth += 1 } // '['
        else if c == 0x005D { // ']'
            depth -= 1
            if depth == 0 { closed = true; break }
        }
        p += 1
    }
    guard closed, p + 1 < ns.length, ns.character(at: p + 1) == 0x0028 else { return nil } // '(' 
    let label = substr(ns, i + 1, p)
    var q = p + 2
    while q < stop && ns.character(at: q) == 0x0020 { q += 1 }
    var dest: String
    if q < ns.length && ns.character(at: q) == 0x003C { // '<'
        let e = ns.range(of: ">", options: [], range: NSRange(location: q + 1, length: ns.length - q - 1))
        guard e.location != NSNotFound, e.location - q <= MAX_DEST else { return nil }
        dest = substr(ns, q + 1, e.location)
        if dest.contains("\n") || dest.contains("<") { return nil }
        q = e.location + 1
    } else {
        let start = q
        let lim = min(ns.length, q + MAX_DEST)
        var par = 0
        while q < lim {
            let c = ns.character(at: q)
            if c == 0x005C { q += 1; continue }
            if c == 0x0020 || c == 0x000A || c == 0x0009 { break } // ' ' \n \t
            if c == 0x0028 { par += 1 }       // '('
            else if c == 0x0029 {             // ')'
                if par == 0 { break }
                par -= 1
            }
            q += 1
        }
        if q >= lim { return nil } // no end in sight
        dest = substr(ns, start, q).replacingOccurrences(of: "\\(", with: "(").replacingOccurrences(of: "\\)", with: ")")
    }
    var r = q
    while r < ns.length && (ns.character(at: r) == 0x0020 || ns.character(at: r) == 0x0009) { r += 1 }
    if r > q && r < ns.length && (ns.character(at: r) == 0x22 || ns.character(at: r) == 0x27 || ns.character(at: r) == 0x28) {
        let quote = ns.character(at: r)
        let closeChar: Character = quote == 0x28 ? ")" : (quote == 0x22 ? "\"" : "'")
        let e = ns.range(of: String(closeChar), options: [], range: NSRange(location: r + 1, length: ns.length - r - 1))
        if e.location == NSNotFound || e.location - r > 1000 || substr(ns, r, e.location).contains("\n") { return nil }
        r = e.location + 1
        while r < ns.length && ns.character(at: r) == 0x0020 { r += 1 }
    }
    if r >= ns.length || ns.character(at: r) != 0x29 { return nil } // ')'
    guard dest.range(of: "^(?:https?:\\/\\/|mailto:)", options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
    guard let u = URL(string: dest) else { return nil }
    let mail = u.scheme?.lowercased() == "mailto"
    if mail {
        if !u.path.contains("@") { return nil }
    } else if u.host == nil { return nil }
    let host: String
    if mail { host = u.path } else { host = u.host!.lowercased() }
    return MdLink(end: r + 1, label: label, href: dest, host: host)
}

/// Does the text of a link name a site (or address) other than the one it opens?
/// The scheme, `www.`, a last `/` and upper case are ignored.
private func bare(_ x: String) -> String {
    let re = try! NSRegularExpression(pattern: "^(?:https?:\\/\\/|mailto:)", options: [.caseInsensitive])
    var y = re.stringByReplacingMatches(in: x, range: NSRange(location: 0, length: x.utf16.count), withTemplate: "")
    let www = try! NSRegularExpression(pattern: "^www\\.", options: [.caseInsensitive])
    y = www.stringByReplacingMatches(in: y, range: NSRange(location: 0, length: y.utf16.count), withTemplate: "")
    if y.hasSuffix("/") { y = String(y.dropLast()) }
    return y.lowercased()
}

private func poses(_ shown: String, _ host: String) -> Bool {
    for p in MessageText.linkify(shown) {
        if let href = p.href, let u = URL(string: href) {
            let shownHost = (u.scheme == "mailto") ? u.path : u.host!.lowercased()
            if bare(shownHost) != bare(host) { return true }
        }
    }
    return false
}

/// The spans of one `[text](address)` link (or `![alt](address)` image).
///   - text that is the address itself: the plain link;
///   - text that looks like the address of another site: the real address
///     instead of the text;
///   - otherwise the text (bold, italic, code work in it), and the real host
///     after it.
private func linkSpans(_ l: MdLink, _ img: Bool, _ ctx: inout MdCtx) -> [Span] {
    let href = l.href
    var innerToks = tokens(l.label, &ctx, false, false)
    let inner = flatten(&innerToks)
    let shown = trimJS(inner.map { $0.text }.joined())
    if shown.isEmpty {
        return img ? [Span(text: "image", href: href, host: l.host)] : [Span(text: href, href: href)]
    }
    if bare(shown) == bare(href) { return [Span(text: shown, href: href)] }
    if poses(shown, l.host) { return [Span(text: href, href: href)] }
    var out = inner.map { s in
        var copy = s
        copy.href = href
        return copy
    }
    out[out.count - 1].host = l.host
    return out
}

// ---------- tokens and resolution ----------

/// Spoilers are numbered through the whole message.
private struct MdCtx {
    var sp: Int
}

private func charAt(_ ns: NSString, _ i: Int) -> UInt16 {
    guard i >= 0, i < ns.length else { return 0 }
    return ns.character(at: i)
}

/// What a backslash may escape. Not `\` itself and not `.`: Windows paths
/// (C:\Users\.config) keep theirs.
private let ESCAPABLE = "*_~`[]|#><!()+-"

/// May this opener and this closer make a pair? (CommonMark's "rule of three"; `~~` pairs with `~~` only.)
private func pairs(_ o: Delim, _ c: Delim) -> Bool {
    if o.ch == "~" { return o.left == 2 && c.left == 2 }
    return !((o.close || c.open) && (o.n + c.n) % 3 == 0 && (o.n % 3 != 0 || c.n % 3 != 0))
}

/// Pairs the delimiters of each line, mutating `toks`. A closer takes the nearest opener of its kind before it.
private func resolve(_ toks: inout [Tok]) {
    var stack: [Int] = []
    for i in 0..<toks.count {
        switch toks[i] {
        case .text(let text):
            if text.contains("\n") { stack.removeAll() }
        case .span(let span):
            if span.text.contains("\n") { stack.removeAll() }
        case .delim(var d):
            if d.close {
                while d.left > 0 {
                    var j = stack.count - 1
                    while j >= 0 {
                        guard case .delim(let o) = toks[stack[j]] else { j -= 1; continue }
                        if o.ch == d.ch && pairs(o, d) { break }
                        j -= 1
                    }
                    if j < 0 { break }
                    let oj = stack[j]
                    guard case .delim(var o) = toks[oj] else { break }
                    let use = d.ch == "~" || (o.left >= 2 && d.left >= 2) ? 2 : 1
                    let style: StyleKey = d.ch == "~" ? "s" : (use == 2 ? "b" : "i")
                    o.left -= use
                    d.left -= use
                    o.opens.append(style)
                    d.closes.append(style)
                    toks[oj] = .delim(o)
                    toks[i] = .delim(d)
                    let keep = o.left > 0 ? j + 1 : j
                    stack.removeLast(stack.count - keep)
                }
            }
            if case .delim(let d2) = toks[i], d2.open && d2.left > 0 {
                stack.append(i)
            }
        }
    }
}

/// Tokens to spans: styles switched on and off at the paired delimiters, neighbours of one style joined.
private func flatten(_ toks: inout [Tok]) -> [Span] {
    resolve(&toks)
    var out: [Span] = []
    var on = ["b": 0, "i": 0, "s": 0]
    func style() -> (b: Bool, i: Bool, s: Bool) {
        (on["b"]! > 0, on["i"]! > 0, on["s"]! > 0)
    }
    func add(_ text: String) {
        if text.isEmpty { return }
        let st = style()
        let last = out.last
        let joins = last != nil && last!.href == nil && !last!.code && last!.sp == nil
            && last!.b == st.b && last!.i == st.i && last!.s == st.s
        if joins {
            out[out.count - 1].text += text
        } else {
            out.append(Span(text: text, b: st.b, i: st.i, s: st.s))
        }
    }
    for k in toks {
        switch k {
        case .text(let t):
            add(t)
        case .span(let s):
            let st = style()
            var copy = s
            copy.b = copy.b || st.b
            copy.i = copy.i || st.i
            copy.s = copy.s || st.s
            out.append(copy)
        case .delim(let d):
            for s in d.closes { on[s] = on[s]! - 1 }
            add(String(repeating: d.ch, count: d.left))
            for s in d.opens { on[s] = on[s]! + 1 }
        }
    }
    return out
}

/// The spans of one block's text.
private func inline(_ text: String, _ ctx: inout MdCtx) -> [Span] {
    if text.isEmpty { return [] }
    if INLINE_RE.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) == nil {
        return linksOnly(text)
    }
    var toks = tokens(text, &ctx, true, true)
    let r = flatten(&toks)
    return r
}

private func linksOnly(_ text: String) -> [Span] {
    let ns = text as NSString
    var toks: [Tok] = []
    plain(text, 0, ns.length, true, [], &toks)
    return flatten(&toks)
}

/// Cuts the text into tokens, left to right. Whichever starts first wins, so a
/// `||` inside code is code and a backtick inside a spoiler belongs to the spoiler.
/// A marker without its closing twin is plain text.
/// WHAT IS LEFT GOES THROUGH `plain`.
private func tokens(_ text: String, _ ctx: inout MdCtx, _ links: Bool, _ spoilers: Bool) -> [Tok] {
    var toks: [Tok] = []
    let ns = text as NSString
    let long = longLines(text)
    var from = 0
    var at = 0
    var bars = spoilers
    var noTick = [Int: Int]()
    func flush(_ to: Int) {
        if to > from { plain(text, from, to, links, long, &toks) }
    }
    while true {
        guard let m = SPECIAL_RE.firstMatch(in: text, range: NSRange(location: at, length: ns.length - at)) else { break }
        let i = m.range.location
        let c = ns.substring(with: NSRange(location: i, length: 1))
        if c == "\\" {
            let next = i + 1 < ns.length ? ns.substring(with: NSRange(location: i + 1, length: 1)) : ""
            if !next.isEmpty && ESCAPABLE.contains(next.first!) {
                flush(i)
                toks.append(.text(next))
                from = i + 2
                at = from
            } else { at = i + 1 }
        } else if c == "`" {
            var n = 1
            while i + n < ns.length && charAt(ns, i + n) == 0x60 { n += 1 }
            let nlRange = ns.range(of: "\n", options: [], range: NSRange(location: i, length: ns.length - i))
            let lineEnd = nlRange.location == NSNotFound ? ns.length : nlRange.location
            var end = -1
            if noTick[n] != lineEnd {
                var p = i + n
                while p < lineEnd {
                    let q = ns.range(of: "`", options: [], range: NSRange(location: p, length: lineEnd - p))
                    if q.location == NSNotFound { break }
                    var len = 1
                    while q.location + len < lineEnd && charAt(ns, q.location + len) == 0x60 { len += 1 }
                    if len == n { end = q.location; break }
                    p = q.location + len
                }
                if end < 0 { noTick[n] = lineEnd }
            }
            if end < 0 { at = i + n; continue }
            var code = substr(ns, i + n, end)
            if code.count > 2 && code.hasPrefix(" ") && code.hasSuffix(" ") && code.contains(where: { !$0.isWhitespace }) {
                code = String(code.dropFirst().dropLast())
            }
            flush(i)
            toks.append(.span(Span(text: code, code: true)))
            from = end + n
            at = from
        } else if c == "|" {
            if !bars || charAt(ns, i + 1) != 0x7C { at = i + 1; continue }
            let end = ns.range(of: "||", options: [], range: NSRange(location: i + 2, length: max(0, ns.length - i - 2)))
            let eLoc = end.location
            if eLoc == NSNotFound {
                bars = false
                at = i + 2
            } else if eLoc > i + 2 && !isSpace(charAt(ns, i + 2)) && !isSpace(charAt(ns, eLoc - 1)) {
                flush(i)
                let number = ctx.sp
                ctx.sp += 1
                var inner = tokens(substr(ns, i + 2, eLoc), &ctx, links, false)
                for var s in flatten(&inner) {
                    s.sp = number
                    toks.append(.span(s))
                }
                from = eLoc + 2
                at = from
            } else { at = i + 2 }
        } else if c == "[" {
            if let l = links ? mdLink(text, i) : nil {
                let img = i > from && charAt(ns, i - 1) == 0x21
                flush(img ? i - 1 : i)
                for s in linkSpans(l, img, &ctx) { toks.append(.span(s)) }
                from = l.end
                at = from
            } else { at = i + 1 }
        } else {
            let sliceEnd = min(ns.length, i + MAX_DEST)
            let slice = substr(ns, i, sliceEnd)
            if let a = links ? ANGLE_RE.firstMatch(in: slice, range: NSRange(location: 0, length: slice.utf16.count)) : nil {
                flush(i)
                let inside = (slice as NSString).substring(with: a.range(at: 1))
                toks.append(.span(Span(text: inside, href: inside)))
                from = i + a.range.length
                at = from
            } else { at = i + 1 }
        }
    }
    flush(ns.length)
    return toks
}

// ---------- Blocks: headings, lists, quotes, code blocks, tables ----------

private let FENCE_RE = try! NSRegularExpression(pattern: "^( {0,3})(`{3,}|~{3,})[ \\t]*(.*)$", options: [])
private let FENCE_END_RE = try! NSRegularExpression(pattern: "^ {0,3}(`{3,}|~{3,})[ \\t]*$", options: [])
/// `# Title` … `###### Title`. The space is needed (#hashtag stays text), and so is a title.
private let HEAD_RE = try! NSRegularExpression(pattern: "^ {0,3}(#{1,6})[ \\t]+(.*\\S)[ \\t]*$", options: [])
/// `> quote`. The space (or nothing, or another `>`) is needed: ">:(" stays text.
private let QUOTE_RE = try! NSRegularExpression(pattern: "^ {0,3}>(?:[ \\t]|$|(?=>))", options: [])
private let BULLET_RE = try! NSRegularExpression(pattern: "^( *)[-*+]( +)\\S", options: [])
private let ORDERED_RE = try! NSRegularExpression(pattern: "^( *)([0-9]{1,9})[.)]( +)\\S", options: [])
/// A checklist line without a bullet: `[ ] milk`, `[x] bread`.
private let BOXLINE_RE = try! NSRegularExpression(pattern: "^( *)\\[[ xX]\\][ \\t]+\\S", options: [])
private let BOX_RE = try! NSRegularExpression(pattern: "^\\[([ xX])\\][ \\t]+(?=\\S)", options: [])
private let DELIM_ROW_RE = try! NSRegularExpression(pattern: "^ {0,3}\\|?[ \\t]*:?-+:?[ \\t]*(?:\\|[ \\t]*:?-+:?[ \\t]*)*\\|?[ \\t]*$", options: [])
private let NL = "\n"

/// `---`, `***`, `___` (three or more, spaces between allowed): a line across.
private func isRule(_ line: String) -> Bool {
    if indentOf(line) > 3 { return false }
    let t = line.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\t", with: "")
    guard t.count >= 3 else { return false }
    let first = t.first!
    if first != "-" && first != "*" && first != "_" { return false }
    return t == String(repeating: first, count: t.count)
}

private struct Mark {
    /// Spaces before the marker.
    let ind: Int
    /// Column where the item's text starts: deeper lines lose up to this much indent.
    let cc: Int
    let ordered: Bool
    let num: Int
    let rest: String
}

/// The list marker a line starts with (`- `, `* `, `+ `, `1. `, `1) `, or a checklist box), or null.
private func markOf(_ line: String) -> Mark? {
    let ns = line as NSString
    if let m = BULLET_RE.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
        let ind = m.range(at: 1).length
        let gap = m.range(at: 2).length
        let cc = ind + 1 + (gap > 4 ? 1 : gap)
        return Mark(ind: ind, cc: cc, ordered: false, num: 0, rest: substr(ns, cc, ns.length))
    }
    if let m = ORDERED_RE.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
        let ind = m.range(at: 1).length
        let num = Int(ns.substring(with: m.range(at: 2))) ?? 0
        let gap = m.range(at: 3).length
        let cc = ind + ns.substring(with: m.range(at: 2)).utf16.count + 1 + (gap > 4 ? 1 : gap)
        return Mark(ind: ind, cc: cc, ordered: true, num: num, rest: substr(ns, cc, ns.length))
    }
    if let m = BOXLINE_RE.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
        let ind = m.range(at: 1).length
        let cc = ind + 2
        return Mark(ind: ind, cc: cc, ordered: false, num: 0, rest: substr(ns, ind, ns.length))
    }
    return nil
}

/// The cells of one table row. A `|` splits, except escaped (`\|`), inside
/// inline code and as the bars of a ||spoiler||. The row's own first and last `|` are not cells.
private func cellsOf(_ line: String) -> [String] {
    let ns = line as NSString
    let row = trimJS(line)
    let rs = row as NSString
    var cells: [String] = []
    var cur = ""
    var i = 0
    var dead = Set<Int>()
    while i < rs.length {
        let c = rs.character(at: i)
        if c == 0x5C && charAt(rs, i + 1) == 0x7C { // backslash-pipe
            cur += "\\|"
            i += 2
        } else if c == 0x60 { // backtick
            var n = 1
            while charAt(rs, i + n) == 0x60 { n += 1 }
            let run = String(repeating: "`", count: n)
            var end = dead.contains(n) ? -1 : rs.range(of: run, options: [], range: NSRange(location: i + n, length: max(0, rs.length - i - n))).location
            while end >= 0 && (charAt(rs, end + n) == 0x60 || charAt(rs, end - 1) == 0x60) {
                end = rs.range(of: run, options: [], range: NSRange(location: end + n + 1, length: max(0, rs.length - end - n - 1))).location
            }
            if end < 0 { dead.insert(n) }
            if end < 0 { cur += run }
            else { cur += run + substr(rs, i + n, end).replacingOccurrences(of: "\\|", with: "|") + run }
            i = end < 0 ? i + n : end + n
        } else if c == 0x7C && charAt(rs, i + 1) == 0x7C { // double pipe: spoiler-ish bars
            let after: UInt16 = i + 2 < rs.length ? rs.character(at: i + 2) : 0
            if !isSpace(after) && after != 0x7C {
                let end = rs.range(of: "||", options: [], range: NSRange(location: i + 3, length: max(0, rs.length - i - 3))).location
                if end > 0 && !isSpace(charAt(rs, end - 1)) {
                    cur += substr(rs, i, end + 2)
                    i = end + 2
                } else {
                    cells.append(cur); cur = ""; i += 1
                }
            } else {
                cells.append(cur); cur = ""; i += 1
            }
        } else if c == 0x7C { // single pipe
            cells.append(cur); cur = ""; i += 1
        } else {
            cur += String(utf16CodeUnits: [c], count: 1)
            i += 1
        }
    }
    cells.append(cur)
    if cells.count > 1 && isBlankLine(cells[0]) { cells.removeFirst() }
    if cells.count > 1 && isBlankLine(cells[cells.count - 1]) { cells.removeLast() }
    return cells.map { trimJS($0) }
}

/// Lines shown as typed: one paragraph.
private func para(_ lines: [String], _ ctx: inout MdCtx) -> Block {
    .p(spans: inline(lines.joined(separator: "\n"), &ctx))
}

/// The blocks of some lines: of the message, of a quote, of a list item.
private func blocksOf(_ lines: [String], _ depth: Int, _ ctx: inout MdCtx) -> [Block] {
    var out: [Block] = []
    var text: [String] = []

    func flush() {
        while let last = text.last, isBlankLine(last) { text.removeLast() }
        if !text.isEmpty { out.append(para(text, &ctx)) }
        text = []
    }
    func inner(_ body: [String]) -> [Block] {
        depth + 1 < MAX_DEPTH ? blocksOf(body, depth + 1, &ctx) : [para(body, &ctx)]
    }

    let n = lines.count
    var i = 0
    while i < n {
        let raw = lines[i]
        if isBlankLine(raw) {
            if !text.isEmpty { text.append("") }
            i += 1
            continue
        }
        let line = untab(raw)

        // ``` or ~~~: a code block, to the closing fence (or to the end).
            if let f = FENCE_RE.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) {
            let indent = f.range(at: 1).length
            let fence = substr(line as NSString, f.range(at: 2).location, f.range(at: 2).location + f.range(at: 2).length)
            let tail = substr(line as NSString, f.range(at: 3).location, f.range(at: 3).location + f.range(at: 3).length)
            let isBacktick = fence.hasPrefix("`")
            if !(isBacktick && tail.contains("`")) {
                var body: [String] = []
                var j = i + 1
                var closed = false
                while j < n {
                    let lines_j = lines[j]
                    if let e = FENCE_END_RE.firstMatch(in: lines_j, range: NSRange(location: 0, length: lines_j.utf16.count)) {
                        let fenceGroup = substr(lines_j as NSString, e.range(at: 1).location, e.range(at: 1).location + e.range(at: 1).length)
                        if (fenceGroup.first.map { $0 == fence.first! } ?? false) && fenceGroup.utf16.count >= fence.utf16.count {
                            closed = true
                            break
                        }
                    }
                    if indent > 0 {
                        let indentRE = try! NSRegularExpression(pattern: "^ {0,\(indent)}")
                        if let iMatch = indentRE.firstMatch(in: lines_j, range: NSRange(location: 0, length: lines_j.utf16.count)) {
                            body.append(substr(lines_j as NSString, iMatch.range.length, lines_j.utf16.count))
                        }
                    } else {
                        body.append(lines_j)
                    }
                    j += 1
                }
                if closed || body.contains(where: { !isBlankLine($0) }) {
                    flush()
                    var lang = ""
                    let langMatch = try! NSRegularExpression(pattern: "^[A-Za-z0-9_+#.\\-]{1,24}", options: []).firstMatch(in: tail, range: NSRange(location: 0, length: tail.utf16.count))
                    if let langMatch { lang = substr(tail as NSString, langMatch.range.location, langMatch.range.location + langMatch.range.length) }
                    out.append(.pre(text: body.joined(separator: "\n"), lang: lang))
                    i = closed ? j + 1 : j
                    continue
                }
            }
        }

        let h = HEAD_RE.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count))
        if let h {
            let level = substr(line as NSString, h.range(at: 1).location, h.range(at: 1).location + h.range(at: 1).length).count
            let titleRaw = substr(line as NSString, h.range(at: 2).location, h.range(at: 2).location + h.range(at: 2).length)
            let title = titleRaw.replacingOccurrences(of: "[ \\t]+#+$", with: "", options: .regularExpression)
            if title.range(of: "^#+$", options: .regularExpression) == nil {
                flush()
                out.append(.h(level: level, spans: inline(title, &ctx)))
                i += 1
                continue
            }
        }

        if isRule(line) {
            flush()
            out.append(.hr)
            i += 1
            continue
        }

        if QUOTE_RE.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) != nil {
            var body: [String] = []
            while i < n && QUOTE_RE.firstMatch(in: untab(lines[i]), range: NSRange(location: 0, length: untab(lines[i]).utf16.count)) != nil {
                let t = untab(lines[i])
                body.append(t.replacingOccurrences(of: "^ {0,3}>[ \\t]?", with: "", options: .regularExpression))
                i += 1
            }
            flush()
            out.append(.quote(blocks: inner(body)))
            continue
        }

        if line.contains("|") && i + 1 < n && lines[i + 1].contains("-") {
            if let dFirst = DELIM_ROW_RE.firstMatch(in: lines[i + 1], range: NSRange(location: 0, length: lines[i + 1].utf16.count)) {
                let head = cellsOf(line)
                let marks = cellsOf(lines[i + 1])
                let hasInlineBar = lines[i + 1].contains("|")
                if head.count == marks.count && head.count <= MAX_COLS && (head.count > 1 || hasInlineBar) {
                    let align = marks.map { c -> Align in
                        if c.hasPrefix(":") && c.hasSuffix(":") && c.count > 1 { return .center }
                        if c.hasSuffix(":") { return .right }
                        if c.hasPrefix(":") { return .left }
                        return .none
                    }
                    var rows: [[[Span]]] = []
                    var j = i + 2
                    while j < n && !isBlankLine(lines[j]) && lines[j].contains("|") {
                        var cells = cellsOf(lines[j])
                        cells = Array(cells.prefix(head.count))
                        while cells.count < head.count { cells.append("") }
                        rows.append(cells.map { inline($0, &ctx) })
                        j += 1
                    }
                    flush()
                    out.append(.table(align: align, head: head.map { inline($0, &ctx) }, rows: rows))
                    i = j
                    continue
                }
            }
        }

        var mk = markOf(line)
        if let m0 = mk {
            flush()
            var items: [Item] = []
            let ordered = m0.ordered
            while true {
                guard let cur = mk else { break }
                var body = [cur.rest]
                var j = i + 1
                while j < n {
                    let l = untab(lines[j])
                    if isBlankLine(l) {
                        var k = j + 1
                        while k < n && isBlankLine(lines[k]) { k += 1 }
                        if k >= n || indentOf(untab(lines[k])) <= cur.ind { break }
                        while j < k { body.append(""); j += 1 }
                        continue
                    }
                    let ind = indentOf(l)
                    if ind <= cur.ind { break }
                    let rest = Array(l.utf16.dropFirst(min(ind, cur.cc)))
                    body.append(String(utf16CodeUnits: rest, count: rest.count))
                    j += 1
                }
                var item = Item(num: ordered ? cur.num : nil, blocks: [])
                let boxMatch = BOX_RE.firstMatch(in: body[0], range: NSRange(location: 0, length: body[0].utf16.count))
                if let boxMatch {
                    let boxChar = substr(body[0] as NSString, boxMatch.range(at: 1).location, boxMatch.range(at: 1).location + 1).lowercased()
                    item.box = boxChar == " " ? .open : .done
                    let fullLen = boxMatch.range.length
                    let allUnit = body[0] as NSString
                    body[0] = allUnit.substring(with: NSRange(location: fullLen, length: max(0, allUnit.length - fullLen)))
                }
                item.blocks = inner(body)
                items.append(item)
                var k = j
                while k < n && isBlankLine(lines[k]) { k += 1 }
                let next = k < n && !isRule(untab(lines[k])) ? markOf(untab(lines[k])) : nil
                if next == nil || next!.ordered != ordered {
                    i = j
                    break
                }
                i = k
                mk = next
            }
            out.append(.list(ordered: ordered, items: items))
            continue
        }

        text.append(raw)
        i += 1
    }
    flush()
    return out
}


// ---------- entry points ----------

/// Could a line of the text start a block (or be a table row)? If not, the text is one paragraph.
private let BLOCK_RE = try! NSRegularExpression(pattern: "^[ \\t]*(?:#|>|[-*+][ \\t]|[-*_][ \\t]*[-*_]|[0-9]{1,9}[.)][ \\t]|\\[[ xX]\\]|```|~~~)|\\|", options: [.anchorsMatchLines])
/// Could the text hold any formatting at all?
private let MARKED_RE = try! NSRegularExpression(pattern: "[\\\\`|\\[<*_~]|^[ \\t]*(?:#|>|[-+][ \\t]|-[ \\t]*-|[0-9]{1,9}[.)][ \\t])", options: [.anchorsMatchLines])

/// Message text as blocks: paragraphs, headings, lists, quotes, code blocks,
/// rules and tables, each holding spans (links, bold / italic / strike, inline
/// code, spoilers). Text-direction controls are taken out first (stripBidi).
public func formatText(_ raw: String) -> [Block] {
    var text = MessageText.stripBidi(raw)
    if text.isEmpty { return [] }
    if text.contains("\r") { text = text.replacingOccurrences(of: "\r\n?", with: "\n", options: .regularExpression) }
    if text.utf16.count > MAX_FORMAT_TEXT { return [.p(spans: linksOnly(text))] }
    var ctx = MdCtx(sp: 0)
    if BLOCK_RE.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) == nil {
        return [.p(spans: inline(text, &ctx))]
    }
    return blocksOf(text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init), 0, &ctx)
}

// ---------- tidy white space: only what is drawn ----------

/// The spaces and tabs at the end of a text (and, with `lines`, the line
/// breaks too). The web's `rtrim`: only these characters, never the text.
private func rtrim(_ s: String, _ lines: Bool) -> String {
    let ns = s as NSString
    var e = ns.length
    while e > 0 {
        let c = ns.character(at: e - 1)
        if c == 0x20 || c == 0x09 || (lines && c == 0x0A) { e -= 1 } else { break }
    }
    return e == ns.length ? s : ns.substring(with: NSRange(location: 0, length: e))
}

/// Runs of three or more line breaks are one empty line: the web's
/// `replace(/\n{3,}/g, '\n\n')`.
private func collapseBlankLines(_ s: String) -> String {
    let ns = s as NSString
    var out = ""
    out.reserveCapacity(ns.length)
    var last = 0
    var i = 0
    while i < ns.length {
        guard ns.character(at: i) == 0x0A else { i += 1; continue }
        var j = i
        while j < ns.length && ns.character(at: j) == 0x0A { j += 1 }
        out += ns.substring(with: NSRange(location: last, length: i - last))
        out += j - i >= 3 ? "\n\n" : ns.substring(with: NSRange(location: i, length: j - i))
        last = j
        i = j
    }
    out += ns.substring(with: NSRange(location: last, length: ns.length - last))
    return out
}

/// One span's text: no spaces or tabs before a line break, and never more
/// than one empty line in a row. The web's `tidyLines`.
private func tidyLines(_ text: String) -> String {
    guard text.contains("\n") else { return text }
    var lines = text.components(separatedBy: "\n")
    // The last piece is not a whole line: the next span may go on in it.
    for k in 0..<(lines.count - 1) { lines[k] = rtrim(lines[k], false) }
    return collapseBlankLines(lines.joined(separator: "\n"))
}

/// The spans of a block, tidied. The web's `tidySpans`.
private func tidySpans(_ spans: [Span], _ lead: Bool) -> [Span] {
    var out: [Span] = []
    for p in spans {
        // Inline code is shown as typed.
        if p.code { out.append(p); continue }
        var text = tidyLines(p.text)
        // Empty lines before the first line of the message (its own indent stays).
        if lead && out.isEmpty {
            let ns = text as NSString
            var start = 0
            while start < ns.length && ns.character(at: start) == 0x0A { start += 1 }
            if start > 0 { text = ns.substring(from: start) }
        }
        if !text.isEmpty {
            if text == p.text { out.append(p) }
            else { var q = p; q.text = text; out.append(q) }
        }
    }
    // The end of the block is the end of a line.
    while let last = out.last, !last.code {
        let text = rtrim(last.text, true)
        if text == last.text { break }
        if !text.isEmpty {
            out[out.count - 1].text = text
            break
        }
        out.removeLast()
    }
    return out
}

/// Blocks without the white space nobody meant: spaces and tabs at the end of
/// a line, more than one empty line in a row, and empty lines before and
/// after the message. Code (blocks and inline) is never touched. Done on the
/// parsed blocks, so it can't change what the text is parsed as, and only for
/// drawing: the message, copies, quotes and search keep the text as typed.
///
/// The web's `tidyBlocks`. `top` is true for the blocks of the message itself:
/// only there are the empty lines before the first line dropped.
public func tidyBlocks(_ blocks: [Block], _ top: Bool = true) -> [Block] {
    var out: [Block] = []
    for b in blocks {
        switch b {
        case .p(let spans):
            let tidied = tidySpans(spans, top && out.isEmpty)
            if !tidied.isEmpty { out.append(.p(spans: tidied)) }
        case .quote(let blocks):
            out.append(.quote(blocks: tidyBlocks(blocks, false)))
        case .list(let ordered, let items):
            out.append(.list(ordered: ordered, items: items.map {
                Item(num: $0.num, box: $0.box, blocks: tidyBlocks($0.blocks, false))
            }))
        case .h, .pre, .hr, .table:
            out.append(b)
        }
    }
    return out
}

/// Message text as it is drawn: formatText, tidied (tidyBlocks). A text too
/// long to format is shown as typed, so it is not tidied either (a code block
/// in it is not known as one).
///
/// The web's `shownBlocks`.
public func shownBlocks(_ raw: String) -> [Block] {
    let blocks = formatText(raw)
    return raw.utf16.count > MAX_FORMAT_TEXT ? blocks : tidyBlocks(blocks)
}

/// Every span of some blocks, in reading order.
public func spansOf(_ blocks: [Block]) -> [Span] {
    var out: [Span] = []
    func walk(_ list: [Block]) {
        for b in list {
            switch b {
            case .p(let spans), .h(_, let spans):
                out.append(contentsOf: spans)
            case .quote(let blocks):
                walk(blocks)
            case .list(let ordered, let items):
                _ = ordered
                for it in items { walk(it.blocks) }
            case .table(let align, let head, let rows):
                _ = align
                for row in [head] + rows {
                    for cell in row { out.append(contentsOf: cell) }
                }
            case .pre, .hr:
                break
            }
        }
    }
    walk(blocks)
    return out
}

/// The web links of a message as a list (the chat's "Links"): what the chat
/// itself draws as a link, so nothing inside code, and nothing inside a
/// spoiler. No mail addresses.
public func linksOf(_ text: String) -> [String] {
    var out: [String] = []
    var last: Span?
    for p in spansOf(formatText(text)) {
        // A link with bold text inside is several spans: one link.
        let again = last?.href == p.href && (last?.host?.isEmpty ?? true) && p.href != nil
        if let href = p.href, p.sp == nil, href.lowercased().hasPrefix("http://") || href.lowercased().hasPrefix("https://"), !again {
            out.append(href)
        }
        last = p.href != nil ? p : nil
    }
    return out
}

private func plainSpans(_ spans: [Span]) -> String {
    var out = ""
    var last = -1
    for p in spans {
        if p.sp == nil { out += p.text }
        else if p.sp != last { out += SPOILER_MASK }
        last = p.sp ?? -1
    }
    return out
}

/// The blocks as plain lines (the same text plainText gives, for a tree that
/// is already parsed). Public so the checklist rules of the notes chat can
/// use it, like the web's plainBlocks does.
public func plainBlocks(_ blocks: [Block], _ out: inout [String]) {
    for b in blocks {
        switch b {
        case .p(let spans), .h(_, let spans):
            out.append(plainSpans(spans))
        case .pre(let text, _):
            out.append(text)
        case .quote(let blocks):
            plainBlocks(blocks, &out)
        case .table(_, let head, let rows):
            for row in [head] + rows { out.append(row.map { plainSpans($0) }.joined(separator: " | ")) }
        case .list(_, let items):
            for it in items {
                var lines: [String] = []
                plainBlocks(it.blocks, &lines)
                if let box = it.box {
                    let prefix = box == .done ? BOX_DONE : BOX_OPEN
                    if lines.isEmpty { lines = ["\(prefix) "] }
                    else { lines[0] = "\(prefix) \(lines[0])" }
                }
                out.append(contentsOf: lines)
            }
        case .hr:
            break
        }
    }
}

/// The text without its formatting (`**bold**` -> `bold`, `# Title` -> `Title`,
/// `- item` -> `item`, `[text](address)` -> `text`, a table's cells joined), for
/// places that show one plain line: the chat list, reply quotes, notifications.
/// Same parser as `formatText`, so what is plain there keeps its characters.
/// A spoiler is not shown there: each one becomes SPOILER_MASK.
public func plainText(_ raw: String) -> String {
    let text = MessageText.stripBidi(raw)
    if MARKED_RE.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) == nil {
        return text
    }
    var out: [String] = []
    plainBlocks(formatText(text), &out)
    return out.joined(separator: "\n")
}
