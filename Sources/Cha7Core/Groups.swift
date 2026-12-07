// Group chats, the pure part: who is in a group, what a message of mine did
// with each member, the lines the chat shows about the group itself, the
// members' names and colours, and the @mentions.
//
// The port of the web client's `groups.ts` (its pure half). A group chat is
// stored like any chat: a row in `contacts` whose `pub` is the group's id (22
// characters, like a message id) and which carries the group, and message rows
// whose `peer` is that id.
//
// Nothing here touches the database or the network: the rules are about what a
// group's members are and what its lines say, and the app asks them the same
// way the web client does.

import Foundation

/// What a group chat knows about itself.
public struct GroupInfo: Sendable, Equatable {
    /// The signed member list (account keys, the owner included).
    public var members: [String]
    /// The group's owner.
    public var owner: String
    /// The version of the signed list.
    public var ver: Int
    /// The owner's signature over that version.
    public var sig: String
    /// The group's id (the chat's `pub`).
    public var id: String
    /// The group's name.
    public var name: String
    /// Members who said they left since this version (the owner's next
    /// version drops them).
    public var gone: [String]?
    /// I am not in it: the chat is read-only. `invited` means I never was
    /// (someone added me to an existing group and I have not said yes).
    public var out: String?
    /// Members of the signed list who were added but have not said yes yet.
    public var pending: [String]?
    /// The names the members gave themselves (from their messages, or the
    /// owner): for the members who are not my contacts.
    public var names: [(key: String, value: String)]?
    /// Unread messages that mention me.
    public var mentions: Int?
    /// The state that made the current owner the owner: it goes along with the
    /// next state, so a member who missed that one can still take it (the
    /// web's `via`).
    public var via: GroupState?
    /// A state that adds me while I am out of the group, waiting for my yes.
    public var invite: GroupInvite?
    /// The highest version of an invitation I ignored: only a later one asks again.
    public var declined: Int?
    /// The yes answers that came before the state that lists them (at most 10).
    public var early: [String]?

    public init(id: String, name: String, members: [String], owner: String, ver: Int, sig: String,
                gone: [String]? = nil, out: String? = nil, pending: [String]? = nil,
                names: [(key: String, value: String)]? = nil, mentions: Int? = nil,
                via: GroupState? = nil, invite: GroupInvite? = nil,
                declined: Int? = nil, early: [String]? = nil) {
        self.id = id; self.name = name; self.members = members; self.owner = owner
        self.ver = ver; self.sig = sig; self.gone = gone; self.out = out
        self.pending = pending; self.names = names; self.mentions = mentions
        self.via = via; self.invite = invite; self.declined = declined; self.early = early
    }

    /// The name a member gave themselves, if it is known.
    public func name(of pub: String) -> String? {
        names?.first(where: { $0.key == pub })?.value
    }

    /// By hand: the `names` field is an ordered pair list (the wire keeps the
    /// order a dict's keys arrived in), and a labeled tuple is not
    /// Equatable, so the synthesized `==` cannot be built.
    public static func == (lhs: GroupInfo, rhs: GroupInfo) -> Bool {
        guard lhs.id == rhs.id, lhs.name == rhs.name, lhs.members == rhs.members,
              lhs.owner == rhs.owner, lhs.ver == rhs.ver, lhs.sig == rhs.sig,
              lhs.gone == rhs.gone, lhs.out == rhs.out, lhs.pending == rhs.pending,
              lhs.mentions == rhs.mentions, lhs.via == rhs.via else { return false }
        if lhs.invite != rhs.invite || lhs.declined != rhs.declined || lhs.early != rhs.early { return false }
        switch (lhs.names, rhs.names) {
        case (nil, nil): return true
        case let (a?, b?): return a.count == b.count && zip(a, b).allSatisfy { $0.key == $1.key && $0.value == $1.value }
        default: return false
        }
    }

    /// The group as JSON: what the chat's row keeps (the web's `group` on the
    /// contact record, `db.ts:173`).
    public func json() -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("id", .string(id)),
            ("name", .string(name)),
            ("members", .array(members.map { .string($0) })),
            ("owner", .string(owner)),
            ("ver", .number(Double(ver))),
            ("sig", .string(sig)),
        ]
        if let gone { kv.append(("gone", .array(gone.map { .string($0) }))) }
        if let out { kv.append(("out", .string(out))) }
        if let pending { kv.append(("pending", .array(pending.map { .string($0) }))) }
        if let names { kv.append(("names", .object(names.map { ($0.key, .string($0.value)) }))) }
        if let mentions { kv.append(("mentions", .number(Double(mentions)))) }
        if let via { kv.append(("via", via.json())) }
        if let invite { kv.append(("invite", invite.json())) }
        if let declined { kv.append(("declined", .number(Double(declined)))) }
        if let early { kv.append(("early", .array(early.map { .string($0) }))) }
        return .object(kv)
    }

    /// A group, read back from its row. nil when the row holds no group (or
    /// one without an id: it is not a chat then).
    public static func parse(_ v: JSONValue?) -> GroupInfo? {
        guard let id = v?["id"]?.stringValue, !id.isEmpty else { return nil }
        let members = v?["members"]?.arrayValue?.compactMap { $0.stringValue } ?? []
        let names = v?["names"]?.object?.map { ($0.key, $0.value.stringValue ?? "") }
        return GroupInfo(id: id,
                         name: v?["name"]?.stringValue ?? "",
                         members: members,
                         owner: v?["owner"]?.stringValue ?? "",
                         ver: Int(v?["ver"]?.numberValue ?? 0),
                         sig: v?["sig"]?.stringValue ?? "",
                         gone: v?["gone"]?.arrayValue?.compactMap { $0.stringValue },
                         out: v?["out"]?.stringValue,
                         pending: v?["pending"]?.arrayValue?.compactMap { $0.stringValue },
                         names: names,
                         mentions: v?["mentions"]?.numberValue.map { Int($0) },
                         via: GroupState.parse(v?["via"]),
                         invite: GroupInvite.parse(v?["invite"]),
                         declined: v?["declined"]?.numberValue.map { Int($0) },
                         early: v?["early"]?.arrayValue?.compactMap { $0.stringValue })
    }
}

/// One member's copy of a message of mine.
public struct MemberState: Sendable, Equatable {
    /// Where the copy is: sent, failed, or still going.
    public var st: String?
    /// When it arrived (delivered).
    public var d: Double?
    /// When it was read.
    public var r: Double?
    /// When a view-once message of mine was opened.
    public var o: Double?

    public init(st: String? = nil, d: Double? = nil, r: Double? = nil, o: Double? = nil) {
        self.st = st; self.d = d; self.r = r; self.o = o
    }

    /// The JSON the row keeps it as.
    public func json() -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = []
        if let st { kv.append(("st", .string(st))) }
        if let d { kv.append(("d", .number(d))) }
        if let r { kv.append(("r", .number(r))) }
        if let o { kv.append(("o", .number(o))) }
        return .object(kv)
    }

    /// A member's copy, read back.
    public static func parse(_ v: JSONValue?) -> MemberState? {
        guard case .object = v else { return nil }
        return MemberState(st: v?["st"]?.stringValue, d: v?["d"]?.numberValue,
                           r: v?["r"]?.numberValue, o: v?["o"]?.numberValue)
    }
}

public enum Groups {
    /// Is this the id of a group? A group's id is 22 characters, like a
    /// message id; a contact's key is 43.
    public static func isGroupId(_ s: String?) -> Bool {
        guard let s else { return false }
        return FieldPattern.isMsgId(s)
    }

    /// Everyone on the group's list: the signed list minus those who said they
    /// left since. Some of them may not have said yes yet.
    public static func listedMembers(_ g: GroupInfo) -> [String] {
        guard let gone = g.gone, !gone.isEmpty else { return g.members }
        return g.members.filter { !gone.contains($0) }
    }

    /// The members who are in the group: the list minus those who were added
    /// but have not said yes yet.
    public static func activeMembers(_ g: GroupInfo) -> [String] {
        let listed = listedMembers(g)
        guard let pending = g.pending, !pending.isEmpty else { return listed }
        return listed.filter { !pending.contains($0) }
    }

    /// Everyone a message of mine goes to.
    public static func otherMembers(_ g: GroupInfo, me: String) -> [String] {
        activeMembers(g).filter { $0 != me }
    }

    /// The members of `mem` that still count for a message's ticks: those who
    /// are in the group now. Left out: whoever left or was removed since (their
    /// receipts are dropped, so they would hold the ticks back for ever),
    /// whoever is on the list again but has not said yes, and whoever I blocked
    /// (`blocked`, the web's `countedMem`).
    public static func countedMem(_ mem: [String: MemberState]?, _ g: GroupInfo?,
                                   blocked: (String) -> Bool = { _ in false }) -> [String: MemberState] {
        let all = mem ?? [:]
        guard let g else { return all }
        let active = Set(activeMembers(g))
        let keep = all.filter { active.contains($0.key) && !blocked($0.key) }
        return keep.count == all.count ? all : keep
    }

    /// The one status a group message of mine shows, from what is known per
    /// member: `sending` only while no copy has left yet; `failed` if none
    /// could be sent; `sent` as soon as one copy has left; `delivered` / `read`
    /// once every member has / read it.
    ///
    /// A copy that still waits (that member's inbox is busy or full, or they
    /// have no key published) holds the ticks at `sent`: the message is out,
    /// and the others' copies are not held up by it.
    public static func groupStatus(_ mem: [String: MemberState]?) -> String {
        let all = mem?.values ?? [:].values
        guard !all.isEmpty else { return "sent" }
        let states = Array(all)
        let reached = states.filter { $0.st == "sent" }
        let waiting = states.contains { $0.st == "sending" }
        if reached.isEmpty { return waiting ? "sending" : "failed" }
        if waiting { return "sent" }
        if reached.allSatisfy({ $0.r != nil }) { return "read" }
        if reached.allSatisfy({ $0.d != nil || $0.r != nil }) { return "delivered" }
        return "sent"
    }

    /// "Delivered 2/3 · Read 1/3" for the message menu. `showRead` false: my
    /// read receipts are off, so theirs are not shown either.
    public static func groupTally(_ mem: [String: MemberState]?, showRead: Bool) -> String {
        let states = Array(mem?.values ?? [:].values)
        guard !states.isEmpty else { return "" }
        let delivered = states.filter { $0.d != nil || $0.r != nil }.count
        let read = states.filter { $0.r != nil }.count
        return showRead ? "Delivered \(delivered)/\(states.count) · Read \(read)/\(states.count)"
                         : "Delivered \(delivered)/\(states.count)"
    }

    /// One member's line under "Delivered N/M": how far my message got with
    /// them, with the time (the web's `memberLine`).
    ///
    /// `showRead` false: my read receipts are off, so theirs are not shown
    /// either.
    public static func memberLine(_ s: MemberState, showRead: Bool,
                                   clock: (Double) -> String) -> String {
        if s.st == "failed" { return "not delivered" }
        if s.st == "sending" { return "waiting to send" }
        // A view-once message they opened (told whatever the read-receipts
        // settings are).
        if let o = s.o { return "opened " + clock(o) }
        // My read receipts off: theirs are not shown either.
        if let r = s.r, showRead { return "read " + clock(r) }
        if let d = s.d ?? s.r { return "delivered " + clock(d) }
        return "sent"
    }

    /// The members a message of mine could not be sent to.
    public static func unreached(_ mem: [String: MemberState]?) -> [String] {
        (mem ?? [:]).filter { $0.value.st == "failed" }.map(\.key).sorted()
    }

    /// The members whose copy of a message of mine still waits to go out.
    public static func waitingFor(_ mem: [String: MemberState]?) -> [String] {
        (mem ?? [:]).filter { $0.value.st == "sending" }.map(\.key).sorted()
    }

    // ---------- names and colours ----------

    /// A member's name: mine for them if they are a contact, else the name
    /// they gave themselves (as their messages or the owner told it), else a
    /// short key.
    public static func memberName(pub: String, alias: String?, name: String?, group: GroupInfo?) -> String {
        if let alias, !alias.isEmpty { return alias }
        if let name, !name.isEmpty { return name }
        if let known = group?.name(of: pub), !known.isEmpty { return known }
        return shortKey(pub)
    }

    /// The name a member gave themselves, if known (what an @mention inserts,
    /// so every member's app recognises it).
    public static func ownName(pub: String, name: String?, group: GroupInfo?) -> String {
        if let name, !name.isEmpty { return name }
        return group?.name(of: pub) ?? ""
    }

    /// `6 chars…4 chars` of a key.
    public static func shortKey(_ pub: String) -> String {
        guard pub.count >= 10 else { return pub }
        return String(pub.prefix(6)) + "…" + String(pub.suffix(4))
    }

    /// How many name colours there are.
    public static let memberColours = 8

    /// A stable colour number per member: the same on every device, whatever
    /// the group.
    public static func memberColour(_ pub: String) -> Int {
        var h: UInt32 = 0
        for unit in pub.utf16 {
            h = h &* 31 &+ UInt32(unit)
        }
        return Int(h % UInt32(memberColours))
    }

    // ---------- the lines about the group itself ----------

    /// A line the chat shows about the group itself.
    public enum SysLine: Sendable, Equatable {
        case create(by: String)
        case add(who: String, by: String)
        case invite(who: String, by: String)
        case join(who: String)
        case remove(who: String, by: String)
        case leave(who: String)
        case rename(name: String, by: String)
        case owner(who: String)
        /// The disappearing-messages timer of the chat was changed. It is a
        /// line of a 1:1 chat too (the web's `timer`).
        case timer(by: String, ttl: Int?)
        /// A message of the chat was pinned. It is a line of a 1:1 chat too
        /// (the web's `pin`).
        case pin(by: String)

        /// The line's JSON (the row keeps it).
        public func json() -> JSONValue {
            switch self {
            case .create(let by): return .object([("t", .string("create")), ("by", .string(by))])
            case .add(let who, let by): return .object([("t", .string("add")), ("who", .string(who)), ("by", .string(by))])
            case .invite(let who, let by): return .object([("t", .string("invite")), ("who", .string(who)), ("by", .string(by))])
            case .join(let who): return .object([("t", .string("join")), ("who", .string(who))])
            case .remove(let who, let by): return .object([("t", .string("remove")), ("who", .string(who)), ("by", .string(by))])
            case .leave(let who): return .object([("t", .string("leave")), ("who", .string(who))])
            case .rename(let name, let by): return .object([("t", .string("rename")), ("name", .string(name)), ("by", .string(by))])
            case .owner(let who): return .object([("t", .string("owner")), ("who", .string(who))])
            case .timer(let by, let ttl):
                var kv: [(key: String, value: JSONValue)] = [("t", .string("timer")), ("by", .string(by))]
                if let ttl { kv.append(("ttl", .number(Double(ttl)))) }
                return .object(kv)
            case .pin(let by): return .object([("t", .string("pin")), ("by", .string(by))])
            }
        }

        /// A line, read back.
        public static func parse(_ v: JSONValue?) -> SysLine? {
            guard let t = v?["t"]?.stringValue else { return nil }
            switch t {
            case "create": return .create(by: v?["by"]?.stringValue ?? "")
            case "add": return .add(who: v?["who"]?.stringValue ?? "", by: v?["by"]?.stringValue ?? "")
            case "invite": return .invite(who: v?["who"]?.stringValue ?? "", by: v?["by"]?.stringValue ?? "")
            case "join": return .join(who: v?["who"]?.stringValue ?? "")
            case "remove": return .remove(who: v?["who"]?.stringValue ?? "", by: v?["by"]?.stringValue ?? "")
            case "leave": return .leave(who: v?["who"]?.stringValue ?? "")
            case "rename": return .rename(name: v?["name"]?.stringValue ?? "", by: v?["by"]?.stringValue ?? "")
            case "owner": return .owner(who: v?["who"]?.stringValue ?? "")
            case "timer": return .timer(by: v?["by"]?.stringValue ?? "", ttl: v?["ttl"]?.numberValue.map { Int($0) })
            case "pin": return .pin(by: v?["by"]?.stringValue ?? "")
            default: return nil
            }
        }
    }

    /// The id of a line's row: made from the group's version and the line (not
    /// random), so the same state taken twice, or on two devices, gives the
    /// same rows. 22 characters, like every message id.
    public static func sysId(ver: Int, tag: String) -> String {
        let verText = String(ver, radix: 36)
        let padded = String(repeating: "0", count: max(0, 7 - verText.count)) + verText
        let clean = tag.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let tail = String(repeating: "0", count: max(0, 12 - clean.count)) + clean
        return "sys" + String(padded.suffix(7)) + String(tail.prefix(12))
    }

    /// The tag of the line "X joined" (with the group's version it is the
    /// row's id: the same on every device).
    public static func joinTag(_ who: String) -> String {
        "J" + String(who.prefix(11))
    }

    /// A line as text. `nameOf` is a member's name ("You" is put in here for
    /// my own key).
    public static func sysText(_ s: SysLine, nameOf: (String) -> String, me: String) -> String {
        func who(_ p: String) -> String { p == me ? "You" : nameOf(p) }
        switch s {
        case .create(let by): return "\(who(by)) created the group"
        case .add(let w, let by): return w == me ? "\(who(by)) added you" : "\(who(by)) added \(who(w))"
        case .invite(let w, let by): return w == me ? "\(who(by)) invited you" : "\(who(by)) invited \(who(w))"
        case .join(let w): return w == me ? "You joined" : "\(who(w)) joined"
        case .remove(let w, let by): return w == me ? "You were removed" : "\(who(by)) removed \(who(w))"
        case .leave(let w): return w == me ? "You left" : "\(who(w)) left"
        case .rename(let name, let by): return "\(who(by)) named the group “\(name)”"
        case .owner(let w): return w == me ? "You are now the owner" : "\(who(w)) is now the owner"
        // The two lines of a 1:1 chat: the timer and the pinned message.
        case .timer(let by, let ttl): return Cha7Expire.timerText(by: who(by), ttl: ttl)
        case .pin(let by): return "\(who(by)) pinned a message"
        }
    }

    /// A line without names, where there are none to hand (the chat list, the
    /// notifications).
    public static func sysPreview(_ s: SysLine) -> String {
        switch s {
        case .create: return "Group created"
        case .add: return "Member added"
        case .invite: return "Member invited"
        case .join: return "Member joined"
        case .remove: return "Member removed"
        case .leave: return "Member left"
        case .rename: return "Group renamed"
        case .owner: return "New owner"
        // The web's rule: a timer that is there is on, and none (or zero) is off.
        case .timer(let by, let ttl): return (ttl ?? 0) == 0 ? "Disappearing messages off" : "Disappearing messages on"
        case .pin: return "Message pinned"
        }
    }
}
