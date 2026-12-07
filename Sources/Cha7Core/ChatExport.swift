// A chat exported to a file: plain text for reading, JSON for tooling.
//
// Both are built from the rows already on this device; nothing is fetched and
// no media blobs are included (only captions, file names and sizes). The port
// of the web client`s `lib/export.ts`, with the parts the web has and this
// port does not (a group, a shared contact, a shared place) left out.

import Foundation

/// The names a group's export needs: who each member is, and what a line
/// about the group says (the web's `GroupNames` in `lib/export.ts`).
///
/// Without it (a 1:1 chat) every received message is the peer's.
public struct ChatExportNames {
    /// The name of a member, by their key.
    public let member: (String) -> String
    /// What a line about the chat itself says (nobody wrote it).
    public let sys: (Groups.SysLine) -> String
    /// A 1:1 chat after all: only `sys` is used (its two kinds of line: the
    /// disappearing-messages timer was changed, a message was pinned).
    public let solo: Bool

    public init(member: @escaping (String) -> String,
                sys: @escaping (Groups.SysLine) -> String,
                solo: Bool = false) {
        self.member = member; self.sys = sys; self.solo = solo
    }
}

/// What an exported chat says about itself and its rows.
public enum ChatExport {
    /// `2026-11-17 14:08` in local time (the web`s `stamp`).
    public static func stamp(_ ts: Double) -> String {
        let d = Date(timeIntervalSince1970: ts / 1000)
        return "\(d.getFullYear())-\(two(d.getMonth() + 1))-\(two(d.getDate())) \(two(d.getHours())):\(two(d.getMinutes()))"
    }

    /// What a row says, as text.
    ///
    /// The web`s `body`: a deleted row says so, a view-once one says so and
    /// never its content, and a file says its name.
    public static func body(_ m: Message) -> String {
        if m.deleted { return "[deleted]" }
        // A view-once message is never exported: not its text, caption or
        // file name.
        if m.once != nil { return "[view once]" }
        switch m.kind {
        case .image: return m.text.isEmpty ? "[photo]" : "[photo] \(m.text)"
        case .audio: return m.text.isEmpty ? "[audio]" : "[audio] \(m.text)"
        case .video: return m.text.isEmpty ? "[video]" : "[video] \(m.text)"
        case .file:
            let tag = "[file: \(m.media?.fname ?? "file")]"
            return m.text.isEmpty ? tag : "\(tag) \(m.text)"
        case .text: return m.text
        case nil: return m.text
        }
    }

    /// The chat as plain text (the web`s `chatToText`).
    ///
    /// `peerName` is who the other side is called, `myName` what I am
    /// called. The rows are the ones of this chat, oldest first.
    public static func text(_ messages: [Message], peerName: String, myName: String,
                            exportedAt: Double = Date().millisSinceEpoch,
                            names: ChatExportNames? = nil) -> String {
        // A group chat says so in its first line; a 1:1 chat with lines of its
        // own (`solo`) is a 1:1 chat.
        let group = (names?.solo == true) ? nil : names
        var lines = [group == nil ? "cha7 chat with \(peerName)" : "cha7 group chat \(peerName)",
                     "Exported \(stamp(exportedAt))", ""]
        // The view-once messages among the rows: a reply that quotes one never
        // shows a snippet of it, even when the quote itself did not say so
        // (the web's `onceIdsOf`).
        let onceIds = Set(messages.filter { $0.once != nil }.map(\.id))
        for m in messages {
            // A line about the chat itself (the timer was changed, a message
            // was pinned, the group changed): nobody wrote it.
            if let line = m.sys {
                lines.append("[\(stamp(m.ts))] * \(names?.sys(line) ?? "Chat updated")")
                continue
            }
            // In a group, every message says who wrote it.
            let who = m.out ? myName : (group != nil && m.sender != nil ? group!.member(m.sender!) : peerName)
            let edited = (m.edited != nil && !m.deleted) ? " (edited)" : ""
            lines.append("[\(stamp(m.ts))] \(who)\(edited): \(body(m))")
            if let reply = m.reply {
                lines.append("  ↳ \(quoteText(reply, knownOnce: onceIds.contains(reply.id)))")
            }
            let reactions = reactionLine(m, peerName: peerName, myName: myName, group: group)
            if !m.deleted, !reactions.isEmpty {
                lines.append("  (reactions: \(reactions))")
            }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// The reactions of a row, in the web`s order: theirs first, mine last.
    private static func reactionLine(_ m: Message, peerName: String, myName: String,
                                      group: ChatExportNames?) -> String {
        var parts: [String] = []
        if let them = m.reactThem { parts.append("\(peerName) \(them)") }
        // A group's other members, each one with its own name. Sorted by key,
        // so two exports of the same chat say the same thing.
        for (pub, emoji) in (m.reacts ?? [:]).sorted(by: { $0.key < $1.key }) {
            parts.append("\(group?.member(pub) ?? peerName) \(emoji)")
        }
        if let mine = m.reactMe { parts.append("\(myName) \(mine)") }
        return parts.joined(separator: ", ")
    }

    /// What a reply quote shows (the web`s `quoteText`): a view-once one
    /// shows that it was one and nothing of what it said.
    public static func quoteText(_ q: Quote, knownOnce: Bool = false) -> String {
        if q.once == true || knownOnce { return "View once message" }
        if q.exp == true { return "Disappearing message" }
        return q.snippet
    }

    /// The chat as JSON (the web`s `chatToJson`).
    ///
    /// The same facts as the text export, in a shape a program can read:
    /// the app, the moment of the export, the chat and the rows.
    public static func json(_ messages: [Message], peerName: String, myName: String,
                            exportedAt: Double = Date().millisSinceEpoch,
                            names: ChatExportNames? = nil) -> String {
        let group = (names?.solo == true) ? nil : names
        let onceIds = Set(messages.filter { $0.once != nil }.map(\.id))
        var rows: [JSONValue] = []
        for m in messages {
            // A line about the chat itself: a row of its own kind.
            if let line = m.sys {
                rows.append(.object([
                    ("id", .string(m.id)),
                    ("at", .string(iso(m.ts))),
                    ("kind", .string("system")),
                    ("text", .string(names?.sys(line) ?? "Chat updated")),
                ]))
                continue
            }
            var kv: [(key: String, value: JSONValue)] = [
                ("id", .string(m.id)),
                ("at", .string(iso(m.ts))),
                ("from", .string(m.out ? "me" : "them")),
                ("kind", .string(m.kind?.rawValue ?? "text")),
            ]
            // A group chat: who of the members wrote it.
            if let group, !m.out, let sender = m.sender {
                kv.append(("sender", .string(group.member(sender))))
            }
            // A view-once message: that it was one, and nothing of what it said.
            let once = m.once != nil
            kv.append(("text", .string(once ? "" : m.text)))
            if once { kv.append(("viewOnce", .bool(true))) }
            if let edited = m.edited { kv.append(("editedAt", .string(iso(edited)))) }
            if m.deleted { kv.append(("deleted", .bool(true))) }
            if let media = m.media, !once, !m.deleted {
                var mv: [(key: String, value: JSONValue)] = [
                    ("kind", .string(media.kind.rawValue)),
                    ("mime", .string(media.mime)),
                    ("size", .number(Double(media.size))),
                ]
                if media.kind == .file { mv.append(("name", .string(media.fname ?? "file"))) }
                kv.append(("media", .object(mv)))
            }
            if let reply = m.reply {
                kv.append(("replyTo", .object([
                    ("id", .string(reply.id)),
                    ("kind", .string(reply.kind.rawValue)),
                    ("snippet", .string(quoteText(reply, knownOnce: onceIds.contains(reply.id)))),
                ])))
            }
            if !m.deleted, m.reactMe != nil || m.reactThem != nil || !(m.reacts ?? [:]).isEmpty {
                var rv: [(key: String, value: JSONValue)] = []
                if let me = m.reactMe { rv.append(("me", .string(me))) }
                if let them = m.reactThem { rv.append(("them", .string(them))) }
                // A group: the other members' reactions, with their names.
                if let group, let reacts = m.reacts, !reacts.isEmpty {
                    let members = reacts.sorted(by: { $0.key < $1.key })
                        .map { (group.member($0.key), JSONValue.string($0.value)) }
                    rv.append(("members", .object(members)))
                }
                kv.append(("reactions", .object(rv)))
            }
            rows.append(.object(kv))
        }
        let root = JSONValue.object([
            ("app", .string("cha7")),
            ("exportedAt", .string(iso(exportedAt))),
            ("chat", .object(group == nil
                ? [("peer", .string(peerName)), ("me", .string(myName))]
                : [("group", .string(peerName)), ("me", .string(myName))])),
            ("messages", .array(rows)),
        ])
        // The web's `JSON.stringify(value, null, 2)`: indented, one line per
        // key, and a final newline. A file a person can read, and a program
        // can still parse.
        return pretty(root) + "\n"
    }

    /// A JSON tree printed the way `JSON.stringify(value, null, 2)` prints it.
    private static func pretty(_ value: JSONValue, indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent)
        let padInner = String(repeating: "  ", count: indent + 1)
        switch value {
        case .array(let items):
            if items.isEmpty { return "[]" }
            let body = items.map { padInner + pretty($0, indent: indent + 1) }.joined(separator: ",\n")
            return "[\n" + body + "\n" + pad + "]"
        case .object(let kv):
            if kv.isEmpty { return "{}" }
            let body = kv.map { padInner + JSONValue.stringify(.string($0.key)) + ": " + pretty($0.value, indent: indent + 1) }
                .joined(separator: ",\n")
            return "{\n" + body + "\n" + pad + "}"
        default:
            return JSONValue.stringify(value)
        }
    }

    /// A moment as the web writes it: `new Date(ts).toISOString()`.
    private static func iso(_ ts: Double) -> String {
        let d = Date(timeIntervalSince1970: ts / 1000)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0)!
        let parts = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        let ms = Int((ts - (ts / 1000).rounded(.down) * 1000).rounded(.down))
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
                     parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1,
                     parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0, ms)
    }
    /// A safe file name, e.g. `cha7-Alice-2026-11-17.txt` (the web`s
    /// `exportName`).
    public static func fileName(_ peerName: String, ext: String, at: Date = Date()) -> String {
        let safe = peerName
            .replacingOccurrences(of: "[^\\p{L}\\p{N}_-]+", with: "-", options: .regularExpression)
            .replacingOccurrences(of: "^-+|-+$", with: "", options: .regularExpression)
            .prefix(40)
        let name = safe.isEmpty ? "chat" : String(safe)
        let cal = Calendar(identifier: .gregorian)
        let parts = cal.dateComponents([.year, .month, .day], from: at)
        let day = String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
        return "cha7-\(name)-\(day).\(ext)"
    }

    /// Two digits (the web`s `two`).
    private static func two(_ n: Int) -> String {
        n < 10 ? "0\(n)" : "\(n)"
    }
}

/// The calendar the export stamps with: the local one (the web uses the
/// local time too).
private extension Date {
    func getFullYear() -> Int { Calendar(identifier: .gregorian).component(.year, from: self) }
    func getMonth() -> Int { Calendar(identifier: .gregorian).component(.month, from: self) - 1 }
    func getDate() -> Int { Calendar(identifier: .gregorian).component(.day, from: self) }
    func getHours() -> Int { Calendar(identifier: .gregorian).component(.hour, from: self) }
    func getMinutes() -> Int { Calendar(identifier: .gregorian).component(.minute, from: self) }
}
