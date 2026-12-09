// Checklists: the todo lists of the notes chat.
//
// This is the checklist part of the web client's `web/src/lib/markdown.ts`:
// `todoText`, `toggleTask`, `taskSummary` and `boxesOf`, ported line by line.
// The rules of the web are the authority:
//   - a task line is `- [ ] milk`, `1. [x] milk` or `[ ] milk` (a quote mark
//     before it is allowed);
//   - `todoText` turns the lines typed into a todo list (the composer sends
//     them as one message);
//   - `toggleTask` switches the n-th box of a message between `[ ]` and
//     `[x]`, and only when the boxes drawn and the lines that hold one can be
//     matched one to one;
//   - `taskSummary` says how far a checklist is, and what it is.

import Foundation

/// A line with a task box: `- [ ] milk`, `1. [x] milk`, `[ ] milk` (quote
/// marks before it allowed). The web's `TASK_LINE_RE`.
private let TASK_LINE_RE = try! NSRegularExpression(pattern: "^([ \\t]*(?:>[ \\t]*)*(?:(?:[-*+]|\\d{1,9}[.)])[ \\t]+)?\\[)([ xX])(\\][ \\t]+\\S)")
/// The text holds a task box at all: the web's `HAS_BOX_RE`.
private let HAS_BOX_RE = try! NSRegularExpression(pattern: "\\[[ xX]\\][ \\t]+\\S")
/// A line that starts with the box alone (`[ ] milk`): the web's
/// `/^[ \\t]*\\[/`.
private let BARE_BOX_RE = try! NSRegularExpression(pattern: "^([ \\t]*)(\\[)")
/// A numbered line (`1. milk`): the web's `/^([ \\t]*\\d{1,9}[.)][ \\t]+)(\\S.*)$/`.
private let NUMBER_RE = try! NSRegularExpression(pattern: "^([ \\t]*\\d{1,9}[.)][ \\t]+)(\\S.*)$")
/// Any other line: the web's `/^([ \\t]*)(?:[-*+\\u{2022}][ \\t]+)?(.*)$/`.
private let BULLET_RE = try! NSRegularExpression(pattern: "^([ \t]*)(?:[-*+•][ \t]+)?(.*)$")

/// How far a checklist is, and what it is: the web's `taskSummary` answer.
public struct TaskSummary: Equatable, Sendable {
    /// How many of the boxes are done.
    public var done: Int
    /// How many boxes there are.
    public var total: Int
    /// The first line of the list (the title, when there is one).
    public var first: String

    public init(done: Int, total: Int, first: String) {
        self.done = done
        self.total = total
        self.first = first
    }
}

/// A line with nothing but white space: the web's `isBlank`.
private func isBlankTaskLine(_ line: String) -> Bool {
    for u in line.unicodeScalars {
        if !CharacterSet.whitespacesAndNewlines.contains(u) { return false }
    }
    return true
}

/// The task boxes these blocks draw, in reading order: true = done.
/// The web's `boxesOf`.
public func boxesOf(_ blocks: [Block]) -> [Bool] {
    var out: [Bool] = []
    func walk(_ list: [Block]) {
        for b in list {
            switch b {
            case .quote(let blocks):
                walk(blocks)
            case .list(_, let items):
                for it in items {
                    if let box = it.box { out.append(box == .done) }
                    walk(it.blocks)
                }
            default:
                break
            }
        }
    }
    walk(blocks)
    return out
}

/// The text with its n-th task box (from 0, in reading order) switched between
/// `[ ]` and `[x]`; everything else stays as typed. Nil when the boxes drawn
/// and the lines that hold one don't match one to one (a box typed inside a
/// code block, say): then nothing is switched.
/// The web's `toggleTask`.
public func toggleTask(_ raw: String, _ n: Int) -> String? {
    let full = NSRange(location: 0, length: raw.utf16.count)
    guard HAS_BOX_RE.firstMatch(in: raw, range: full) != nil else { return nil }
    var lines = raw.components(separatedBy: "\n")
    var at: [Int] = []
    for (i, line) in lines.enumerated() {
        let r = NSRange(location: 0, length: line.utf16.count)
        if TASK_LINE_RE.firstMatch(in: line, range: r) != nil { at.append(i) }
    }
    if n < 0 || n >= at.count || at.count != boxesOf(formatText(raw)).count { return nil }
    let i = at[n]
    let line = lines[i]
    let ns = line as NSString
    guard let m = TASK_LINE_RE.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
    let a = ns.substring(with: m.range(at: 1))
    let x = ns.substring(with: m.range(at: 2))
    let b = ns.substring(with: m.range(at: 3))
    // The match only covers the start of the line: the rest stays as typed.
    let head = ns.substring(to: m.range.location)
    let tail = ns.substring(from: m.range.location + m.range.length)
    lines[i] = head + a + (x == " " ? "x" : " ") + b + tail
    return lines.joined(separator: "\n")
}

/// How far a checklist is, and what it is. Nil when the text is not a
/// checklist (or is too long to format). The web's `taskSummary`.
public func taskSummary(_ raw: String) -> TaskSummary? {
    let full = NSRange(location: 0, length: raw.utf16.count)
    guard HAS_BOX_RE.firstMatch(in: raw, range: full) != nil else { return nil }
    if raw.utf16.count > MAX_FORMAT_TEXT { return nil }
    let blocks = formatText(raw)
    // The list has to be the first block, or the second one (a title before
    // it), and every one of its items has to be a task.
    var i = -1
    for (n, b) in blocks.enumerated() {
        if case .list = b { i = n; break }
    }
    guard i >= 0, i <= 1 else { return nil }
    guard case .list(_, let items) = blocks[i] else { return nil }
    if !items.allSatisfy({ $0.box != nil }) { return nil }
    var title: Block? = nil
    if i == 1 {
        title = blocks[0]
        if case .p = title {} else if case .h = title {} else { return nil }
    }
    let boxes = boxesOf(blocks)
    var lines: [String] = []
    if let title {
        plainBlocks([title], &lines)
    } else if let first = items.first {
        plainBlocks(first.blocks, &lines)
    }
    return TaskSummary(done: boxes.filter { $0 }.count, total: boxes.count,
                       first: (lines.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
}

/// The text with every line turned into a task: `- [ ] milk`. The web's
/// `todoText`.
public func todoText(_ raw: String) -> String {
    return raw.components(separatedBy: "\n").map { line -> String in
        if isBlankTaskLine(line) { return line }
        let r = NSRange(location: 0, length: line.utf16.count)
        // A box already: only a bare one (`[ ] milk`) gets its bullet.
        if TASK_LINE_RE.firstMatch(in: line, range: r) != nil {
            if let m = BARE_BOX_RE.firstMatch(in: line, range: r) {
                // The indent stays, the bullet goes in front of the box.
                let ns = line as NSString
                let at = m.range(at: 2).location
                return ns.substring(to: at) + "- " + ns.substring(from: at)
            }
            return line
        }
        // A numbered line: the number stays, the box goes after it.
        if let m = NUMBER_RE.firstMatch(in: line, range: r) {
            let ns = line as NSString
            return ns.substring(with: m.range(at: 1)) + "[ ] " + ns.substring(with: m.range(at: 2))
        }
        let m = BULLET_RE.firstMatch(in: line, range: r)!
        let ns = line as NSString
        return ns.substring(with: m.range(at: 1)) + "- [ ] " + ns.substring(with: m.range(at: 2))
    }.joined(separator: "\n")
}