// The paste that keeps the formatting.
//
// The web client pastes the text copied from a web page as Markdown, so its
// bold and its lists stay in the message (web/src/lib/paste.ts). A page puts
// two things on the clipboard: the plain text (the bold is gone) and the
// HTML. The HTML is read as a tree, never shown and never attached, and
// written out as Markdown.
//
// This is that file, rule for rule: the same tags, the same skips, the same
// wrapping of the marks, the same tables, the same code fences. The tree
// comes from HTMLTree (the reader) and the plain text from the portapapeles.
//
// Only tags count (strong, em, code, h1...): a style="font-weight" does not,
// or the code copied from an editor would come out full of stars.
//
// The words are in English because the port follows the web's file, whose
// comments are in English: the two are read side by side.

import Foundation

/// The paste of formatted text, as the web client does it.
public enum Paste {
    /// Larger HTML is not read (the plain text is pasted).
    public static let maxHTML = 2_000_000

    /// The Markdown of the HTML of the portapapeles, or nil when there is no
    /// formatting in it (the plain text is pasted then).
    public static func htmlToMarkdown(_ html: String) -> String? {
        guard !html.isEmpty, html.count <= maxHTML else { return nil }
        let body = HTMLTree.parse(html)
        return markdown(from: body)
    }
    /// What a paste puts into the box, as the web client does it
    /// (`ChatView.svelte`'s `pasteClean`): the plain text of the
    /// portapapeles, and the HTML that comes with it.
    ///
    /// The HTML is read as Markdown when it holds any formatting, so the
    /// bold and the lists of a page survive the copy, and the links lose
    /// their trackers. When nothing changes, nil says so: the paste is then
    /// the one the system does (the web's `if (clean === raw) return`).
    ///
    /// `multiline` is the box that is pasting: the message field is a
    /// textarea and takes the Markdown as it is; the caption is an input of
    /// one line, and there the Markdown is only used when it fits in that
    /// line (the web's `el instanceof HTMLTextAreaElement`).
    public static func pasteText(raw: String, html: String, multiline: Bool) -> String? {
        let md = html.isEmpty ? nil : htmlToMarkdown(html)
        let text: String
        if let md, !md.isEmpty, multiline || !md.contains("\n") {
            text = md
        } else {
            text = raw
        }
        let clean = text.isEmpty ? text : LinkClean.cleanLinks(text)
        return clean == raw ? nil : clean
    }

    // MARK: - The rules of the web client

    /// Tags whose content is not part of the message.
    private static let skip: Set<String> = [
        "SCRIPT", "STYLE", "HEAD", "TITLE", "META", "LINK", "BUTTON", "SVG",
        "TEMPLATE", "NOSCRIPT", "SELECT", "TEXTAREA", "IFRAME", "OBJECT",
        "VIDEO", "AUDIO", "CANVAS",
    ]

    /// Tags that are formatting: with none of them in the HTML, the plain text
    /// is pasted as always.
    private static let format: Set<String> = [
        "STRONG", "B", "EM", "I", "DEL", "S", "STRIKE", "CODE", "PRE", "H1",
        "H2", "H3", "H4", "H5", "H6", "UL", "OL", "BLOCKQUOTE", "TABLE", "HR",
    ]

    /// Containers that only start a new line.
    private static let line: Set<String> = [
        "DIV", "SECTION", "ARTICLE", "HEADER", "FOOTER", "MAIN", "ASIDE", "NAV",
        "FIGURE", "FIGCAPTION", "DETAILS", "SUMMARY", "LI", "DL", "DT", "DD",
        "FORM", "ADDRESS", "BODY", "HTML", "TBODY", "THEAD", "TFOOT", "TR",
        "TD", "TH", "CENTER",
    ]

    /// Blocks that are a paragraph of their own (an empty line around them).
    private static let blocks: Set<String> = [
        "P", "DIV", "UL", "OL", "LI", "PRE", "BLOCKQUOTE", "TABLE", "HR",
        "H1", "H2", "H3", "H4", "H5", "H6",
    ]

    /// What is already switched on around a node (bold inside bold adds
    /// nothing).
    private struct Cx {
        var b = false
        var i = false
        var s = false
    }

    /// The Markdown of a parsed fragment, or nil when it has no formatting
    /// (the plain text is pasted then).
    public static func markdown(from root: PasteNode) -> String? {
        guard hasFormat(root) else { return nil }
        let md = jsTrim(blockMd(root, Cx())
            .replacingOccurrences(of: "\u{00A0}", with: " "))
        return md.isEmpty ? nil : md
    }

    /// The tag of a node, in upper case.
    private static func tag(_ n: PasteNode) -> String {
        n.kind == .element ? n.name.uppercased() : ""
    }

    /// The children of a node.
    private static func kids(_ n: PasteNode) -> [PasteNode] { n.children }

    /// The value of an attribute.
    private static func attr(_ n: PasteNode, _ name: String) -> String? {
        n.attribute(name)
    }

    /// Google Docs wraps everything it copies in <b style="font-weight:normal">.
    private static func notBold(_ n: PasteNode) -> Bool {
        guard let style = attr(n, "style") else { return false }
        return fontWeight.firstMatch(in: style, range: NSRange(style.startIndex..., in: style)) != nil
    }

    /// A checkbox of a task list.
    private static func isCheckbox(_ n: PasteNode) -> Bool {
        tag(n) == "INPUT" && (attr(n, "type") ?? "").lowercased() == "checkbox"
    }

    /// Does the tree hold any formatting at all?
    private static func hasFormat(_ n: PasteNode) -> Bool {
        for c in kids(n) {
            let t = tag(c)
            if t.isEmpty || skip.contains(t) { continue }
            if format.contains(t) && !(t == "B" && notBold(c)) { return true }
            if t == "A", isLink(attr(c, "href") ?? "") { return true }
            if isCheckbox(c) { return true }
            if hasFormat(c) { return true }
        }
        return false
    }

    /// Text as HTML shows it: runs of white space are one space.
    private static func squash(_ s: String) -> String {
        squashRe.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s),
                                          withTemplate: " ")
    }

    /// Lines without spaces at their ends, and no double spaces.
    private static func tidy(_ s: String) -> String {
        let lines = s.components(separatedBy: "\n").map { line -> String in
            let one = doubleSpaceRe.stringByReplacingMatches(in: line,
                range: NSRange(line.startIndex..., in: line), withTemplate: " ")
            return jsTrim(one)
        }
        return jsTrim(lines.joined(separator: "\n"))
    }

    /// The text in one line.
    private static func oneLine(_ s: String) -> String {
        tidy(s).replacingOccurrences(of: "\n+", with: " ", options: .regularExpression)
    }

    /// "**x**", with the white space around x left outside the marks (they
    /// must touch the word), line by line.
    private static func wrap(_ mark: String, _ inner: String) -> String {
        let ns = inner as NSString
        var lo = 0
        var hi = ns.length
        while lo < hi && jsIsSpace(ns.character(at: lo)) { lo += 1 }
        while hi > lo && jsIsSpace(ns.character(at: hi - 1)) { hi -= 1 }
        let core = ns.substring(with: NSRange(location: lo, length: hi - lo))
        if core.isEmpty { return inner }
        if inner.contains("\n") {
            return inner.components(separatedBy: "\n")
                .map { wrap(mark, $0) }
                .joined(separator: "\n")
        }
        let lead = ns.substring(with: NSRange(location: 0, length: lo))
        let trail = ns.substring(with: NSRange(location: hi, length: ns.length - hi))
        return lead + mark + core + mark + trail
    }

    /// The longest run of a character in the text.
    private static func longestRun(_ s: String, _ ch: Character) -> Int {
        var best = 0
        var run = 0
        for c in s {
            run = c == ch ? run + 1 : 0
            if run > best { best = run }
        }
        return best
    }

    /// A piece of code, between the backticks that fit it.
    private static func codeSpan(_ raw: String) -> String {
        let t = aroundNewlineRe.stringByReplacingMatches(in: raw,
            range: NSRange(raw.startIndex..., in: raw), withTemplate: " ")
        if jsTrim(t).isEmpty { return t }
        let ticks = String(repeating: "\u{0060}", count: longestRun(t, "\u{0060}") + 1)
        let pad = (t.hasPrefix("\u{0060}") || t.hasSuffix("\u{0060}")) ? " " : ""
        return ticks + pad + t + pad + ticks
    }

    /// A link: the address in brackets, unless it is the label itself.
    private static func link(_ n: PasteNode, _ cx: Cx) -> String {
        let href = jsTrim(attr(n, "href") ?? "")
        let label = oneLine(inlineMd(n, cx))
        guard isLink(href), !label.isEmpty else { return label }
        func same(_ x: String) -> String {
            var out = x
            let lower = out.lowercased()
            if lower.hasPrefix("https://") { out = String(out.dropFirst(8)) }
            else if lower.hasPrefix("http://") { out = String(out.dropFirst(7)) }
            if out.hasSuffix("/") { out = String(out.dropLast()) }
            return out
        }
        if same(label) == same(href) { return href }
        let dest = href.map { c -> String in
            switch c {
            case " ": return "%20"
            case "(": return "%28"
            case ")": return "%29"
            case "<": return "%3C"
            case ">": return "%3E"
            default: return String(c)
            }
        }.joined()
        let escaped = label.replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        return "[" + escaped + "](" + dest + ")"
    }

    /// The children of a node as one run of text with its marks.
    private static func inlineMd(_ n: PasteNode, _ cx: Cx) -> String {
        var out = ""
        for c in kids(n) {
            if c.kind == .text {
                out += squash(c.text)
                continue
            }
            let t = tag(c)
            if t.isEmpty || skip.contains(t) { continue }
            if t == "BR" {
                out += "\n"
            } else if t == "STRONG" || t == "B" {
                out += cx.b || notBold(c) ? inlineMd(c, cx)
                    : wrap("**", inlineMd(c, Cx(b: true, i: cx.i, s: cx.s)))
            } else if t == "EM" || t == "I" {
                out += cx.i ? inlineMd(c, cx)
                    : wrap("*", inlineMd(c, Cx(b: cx.b, i: true, s: cx.s)))
            } else if t == "DEL" || t == "S" || t == "STRIKE" {
                out += cx.s ? inlineMd(c, cx)
                    : wrap("~~", inlineMd(c, Cx(b: cx.b, i: cx.i, s: true)))
            } else if t == "CODE" || t == "KBD" || t == "SAMP" || t == "TT" || t == "PRE" {
                out += codeSpan(c.textContent)
            } else if t == "A" {
                out += link(c, cx)
            } else if t == "IMG" {
                out += squash(attr(c, "alt") ?? "")
            } else if t == "INPUT" {
                out += isCheckbox(c) ? (attr(c, "checked") != nil ? "[x] " : "[ ] ") : ""
            } else {
                out += inlineMd(c, cx)
            }
        }
        return out
    }

    /// A code block: the text of its <code> (a page may put a title bar and a
    /// Copy button around it), fenced.
    private static func fence(_ pre: PasteNode) -> String {
        func find(_ n: PasteNode) -> PasteNode? {
            for c in kids(n) {
                if tag(c) == "CODE" { return c }
                if let deep = find(c) { return deep }
            }
            return nil
        }
        let code = find(pre)
        let text = ((code ?? pre).textContent)
            .replacingOccurrences(of: "\r\n?", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "\n$", with: "", options: .regularExpression)
        if jsTrim(text).isEmpty { return "" }
        let classes = (attr(code ?? pre, "class") ?? "") + " " + (attr(pre, "class") ?? "")
        var lang = ""
        if let m = langRe.firstMatch(in: classes, range: NSRange(classes.startIndex..., in: classes)),
           let range = Range(m.range(at: 1), in: classes) {
            lang = String(classes[range])
        }
        let ticks = String(repeating: "\u{0060}", count: max(3, longestRun(text, "\u{0060}") + 1))
        return ticks + lang + "\n" + text + "\n" + ticks
    }

    /// The first line of a block and the rest of it, marked differently.
    private static func prefix(_ md: String, _ first: String, _ rest: String) -> String {
        md.components(separatedBy: "\n").enumerated().map { index, line -> String in
            index == 0 ? first + line : (line.isEmpty ? line : rest + line)
        }.joined(separator: "\n")
    }

    // MARK: - The blocks

    /// A list: its items, each one a block of its own.
    private static func list(_ n: PasteNode, _ cx: Cx) -> String {
        let ordered = tag(n) == "OL"
        var num = jsParseInt(attr(n, "start") ?? "") ?? 1
        var out: [String] = []
        for li in kids(n) {
            if tag(li) != "LI" { continue }
            let body = blockMd(li, cx, true)
            if body.isEmpty { continue }
            let mark = ordered ? "\(num). " : "- "
            if ordered { num += 1 }
            out.append(prefix(body, mark, String(repeating: " ", count: mark.count)))
        }
        return out.joined(separator: "\n")
    }

    /// A table: its rows, with a line of dashes under the first one.
    private static func table(_ n: PasteNode, _ cx: Cx) -> String {
        var rows: [[String]] = []
        var aligns: [String] = []
        func walk(_ p: PasteNode) {
            for c in kids(p) {
                let t = tag(c)
                if t == "TR" {
                    let cells = kids(c).filter { tag($0) == "TD" || tag($0) == "TH" }
                    if rows.isEmpty {
                        for x in cells {
                            var a = (attr(x, "align") ?? "") + " "
                            if let style = attr(x, "style"),
                               let m = textAlignRe.firstMatch(in: style, range: NSRange(style.startIndex..., in: style)),
                               let range = Range(m.range(at: 1), in: style) {
                                a += String(style[range])
                            }
                            a = a.lowercased()
                            aligns.append(a.contains("center") ? ":-:" : (a.contains("right") ? "--:" : "---"))
                        }
                    }
                    rows.append(cells.map { x in
                        oneLine(inlineMd(x, cx)).replacingOccurrences(of: "|", with: "\\|")
                    })
                } else if t == "THEAD" || t == "TBODY" || t == "TFOOT" {
                    walk(c)
                }
            }
        }
        walk(n)
        guard !rows.isEmpty, !aligns.isEmpty else { return "" }
        func row(_ cells: [String]) -> String {
            let shown = aligns.indices.map { k in k < cells.count ? cells[k] : "" }
            return "| " + shown.joined(separator: " | ") + " |"
        }
        var out = [row(rows[0]), "| " + aligns.joined(separator: " | ") + " |"]
        out += rows.dropFirst().map { row($0) }
        return out.joined(separator: "\n")
    }

    /// Does a node hold a block somewhere inside? (A <span> or Google Docs'
    /// <b> around paragraphs is a container, not text.)
    private static func hasBlock(_ n: PasteNode) -> Bool {
        for c in kids(n) {
            let t = tag(c)
            if !t.isEmpty && !skip.contains(t) && (blocks.contains(t) || hasBlock(c)) { return true }
        }
        return false
    }

    /// The children of a node as blocks: paragraphs an empty line apart, plain
    /// containers a line apart. tight: inside a list item, where a nested list
    /// follows its item's text on the next line.
    private static func blockMd(_ n: PasteNode, _ cx: Cx, _ tight: Bool = false) -> String {
        var out = ""
        /// Line breaks owed after the last piece.
        var gap = 0
        var cur = ""
        func emit(_ text: String, _ g: Int) {
            if text.isEmpty { return }
            if !out.isEmpty { out += String(repeating: "\n", count: max(gap, g)) }
            out += text
            gap = g
        }
        func flush() {
            emit(tidy(cur), 1)
            cur = ""
        }
        for c in kids(n) {
            if c.kind == .text {
                cur += squash(c.text)
                continue
            }
            let t = tag(c)
            if t.isEmpty || skip.contains(t) { continue }
            var block: String?
            var g = 2
            if t.hasPrefix("H"), t.count == 2, let level = t.dropFirst().first, ("1"..."6").contains(level) {
                // A heading is bold already.
                let title = oneLine(inlineMd(c, Cx(b: true, i: cx.i, s: cx.s)))
                block = title.isEmpty ? "" : String(repeating: "#", count: Int(String(level))!) + " " + title
            } else if t == "P" {
                block = blockMd(c, cx)
            } else if t == "HR" {
                block = "---"
            } else if t == "PRE" {
                block = fence(c)
            } else if t == "BLOCKQUOTE" {
                let inner = blockMd(c, cx)
                block = inner.isEmpty ? "" : prefix(inner, "> ", "> ")
                    .replacingOccurrences(of: "^$", with: ">", options: .regularExpression)
            } else if t == "UL" || t == "OL" {
                block = list(c, cx)
                if tight { g = 1 }
            } else if t == "TABLE" {
                block = table(c, cx)
            } else if line.contains(t) || (t != "A" && t != "CODE" && hasBlock(c)) {
                block = blockMd(c, cx)
                g = 1
            }
            guard let piece = block else {
                // Inline: part of the line being written.
                if t == "BR" {
                    cur += "\n"
                } else {
                    let span = PasteNode(kind: .element, name: "SPAN", children: [c])
                    cur += inlineMd(span, cx)
                }
                continue
            }
            flush()
            emit(piece, g)
        }
        flush()
        return out
    }
}

// MARK: - The JavaScript rules this file follows

/// Is this character white space in JavaScript?
private func jsIsSpace(_ c: UInt16) -> Bool {
    switch c {
    case 0x0020, 0x0009, 0x000A, 0x000B, 0x000C, 0x000D: return true
    case 0x00A0, 0x1680: return true
    case 0x2000...0x200A: return true
    case 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
    default: return false
    }
}

/// "String.prototype.trim()" of JavaScript.
private func jsTrim(_ s: String) -> String {
    let ns = s as NSString
    var lo = 0
    var hi = ns.length
    while lo < hi && jsIsSpace(ns.character(at: lo)) { lo += 1 }
    while hi > lo && jsIsSpace(ns.character(at: hi - 1)) { hi -= 1 }
    return ns.substring(with: NSRange(location: lo, length: hi - lo))
}

/// "parseInt(text, 10)" of JavaScript: the number at the front, or nothing.
private func jsParseInt(_ text: String) -> Int? {
    var digits = ""
    for c in text {
        if c.isNumber {
            digits.append(c)
        } else if c == "-" || c == "+" {
            if digits.isEmpty { digits.append(c) }
        } else {
            break
        }
    }
    return Int(digits)
}

/// Is this an address the paste may write as a link?
private func isLink(_ href: String) -> Bool {
    let lower = href.lowercased()
    return lower.hasPrefix("http://") || lower.hasPrefix("https://")
        || lower.hasPrefix("mailto:")
}

/// Runs of white space are one space.
private let squashRe = try! NSRegularExpression(pattern: "[ \t\r\n\u{0C}]+", options: [])

/// Two spaces are one.
private let doubleSpaceRe = try! NSRegularExpression(pattern: " {2,}", options: [])

/// The white space around a line break is one space.
private let aroundNewlineRe = try! NSRegularExpression(pattern: "[\t\n\u{0B}\u{0C}\r \u{00A0}\u{1680}\u{2000}-\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}]*\n[\t\n\u{0B}\u{0C}\r \u{00A0}\u{1680}\u{2000}-\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}]*", options: [])

/// A font-weight that is not bold.
private let fontWeight = try! NSRegularExpression(pattern: "font-weight:\\s*(?:normal|400)", options: [.caseInsensitive])

/// The language of a code block, in its classes.
private let langRe = try! NSRegularExpression(pattern: "(?:^|\\s)lang(?:uage)?-([\\w+#.-]+)", options: [])

/// The alignment of a table cell, in its style.
private let textAlignRe = try! NSRegularExpression(pattern: "text-align:\\s*(\\w+)", options: [.caseInsensitive])
