// The group half of a batch: how a message of mine goes out to the members
// of a group, and what each member's copy and each member's receipt mean.
//
// The port of the web client's `groups.ts` (the parts about a message of
// mine: `otherMembers`, `memberCopy`, `memberReceipt`) and of the fan-out
// in `chats.svelte.ts` (`enqueue`: one copy per member, each one its own
// job in the outbox, retried by itself).
//
// Nothing here touches the database: these are the rules about who a group
// has and what a message of mine did with each of them, and the app asks them
// the same way the web client does. The group's own state (who is in it, its
// lines, its names) is in `Groups.swift` and `GroupFlow.swift`.

import Foundation

/// One copy of a message of mine, on its way to one member of a group.
public struct GroupCopy: Sendable, Equatable {
    /// The member this copy goes to: the inbox it is sealed for.
    public var member: String
    /// The payload, with the group's id in it: the same payload for every
    /// member, only the seal differs.
    public var payload: Payload

    public init(member: String, payload: Payload) {
        self.member = member
        self.payload = payload
    }
}

/// Where one member's copy of a message of mine stands.
public enum GroupCopyState: String, Sendable, Equatable {
    /// It is still on its way out.
    case sending
    /// It left.
    case sent
    /// It could not go.
    case failed
    /// It never goes: the member left or was removed while it waited.
    case gone
}

/// The rules of a group batch: the copies that go out, and what each member's
/// receipt says about the message.
public enum GroupBatch {
    // ---------- the copies that go out ----------

    /// The copies of a message of mine in a group: one per member that is in
    /// it now (`otherMembers`, groups.ts:31), each with the group's id in
    /// the payload (`payloadFor`, chats.svelte.ts:3350).
    ///
    /// The payload is the same for every member: the group id says which chat
    /// the copy belongs to, and the mentions say who it names.
    public static func copies(_ payload: Payload, group: GroupInfo, me: String) -> [GroupCopy] {
        guard let withGroup = withGroup(payload, gid: group.id) else { return [] }
        return Groups.otherMembers(group, me: me).map { GroupCopy(member: $0, payload: withGroup) }
    }

    /// The payload with the group's id in it. nil when the payload cannot name
    /// a group (a key handoff, a sync): there is no group chat to put it in.
    public static func withGroup(_ payload: Payload, gid: String) -> Payload? {
        switch payload {
        case .text(var p): p.g = gid; return .text(p)
        case .media(var p): p.g = gid; return .media(p)
        case .contactCard(var p): p.g = gid; return .contactCard(p)
        case .location(var p): p.g = gid; return .location(p)
        case .edit(var p): p.g = gid; return .edit(p)
        case .delete(var p): p.g = gid; return .delete(p)
        case .react(var p): p.g = gid; return .react(p)
        case .receipt(var p): p.g = gid; return .receipt(p)
        case .timer(var p): p.g = gid; return .timer(p)
        case .pin(var p): p.g = gid; return .pin(p)
        default: return nil
        }
    }

    /// The row's per-member state when a message of mine goes out: one entry
    /// per member, all of them still on their way (`enqueue`,
    /// chats.svelte.ts:2888).
    public static func pending(_ group: GroupInfo, me: String) -> [String: MemberState] {
        var mem: [String: MemberState] = [:]
        for member in Groups.otherMembers(group, me: me) {
            mem[member] = MemberState(st: GroupCopyState.sending.rawValue)
        }
        return mem
    }

    /// How one member's copy stands (`memberCopy`, groups.ts:106).
    ///
    /// A copy that could not go but whose receipt already arrived stays
    /// "sent": it did get there. A copy that never goes (the member left
    /// while it waited) is taken out of the row: they are no longer someone
    /// the message went to.
    ///
    /// nil when the message never went to that member: there is nothing to
    /// change.
    public static func memberCopy(_ mem: [String: MemberState]?, member: String,
                                  st: GroupCopyState) -> [String: MemberState]? {
        guard let cur = mem?[member] else { return nil }
        var next = mem ?? [:]
        switch st {
        case .sending:
            next[member] = cur
        case .sent:
            next[member] = MemberState(st: GroupCopyState.sent.rawValue, d: cur.d, r: cur.r, o: cur.o)
        case .failed:
            let state = (cur.d != nil || cur.r != nil) ? GroupCopyState.sent.rawValue : GroupCopyState.failed.rawValue
            next[member] = MemberState(st: state, d: cur.d, r: cur.r, o: cur.o)
        case .gone:
            next.removeValue(forKey: member)
        }
        return next
    }

    // ---------- what a member's receipt says ----------

    /// What one member's receipt does to the row's per-member state
    /// (`memberReceipt`, groups.ts:120).
    ///
    /// Only ever forward: a receipt that says what is already known changes
    /// nothing, and a receipt proves the copy arrived whatever this device
    /// thought of the send. A member the message never went to changes
    /// nothing at all.
    public static func memberReceipt(_ mem: [String: MemberState]?, from: String,
                                     kind: ReceiptKind, at: Double) -> [String: MemberState]? {
        guard let mem, let cur = mem[from] else { return nil }
        switch kind {
        case .opened:
            if cur.o != nil { return nil }
        case .delivered:
            if cur.d != nil || cur.r != nil { return nil }
        case .read:
            if cur.r != nil { return nil }
        }
        var next = cur
        next.st = GroupCopyState.sent.rawValue
        if next.d == nil { next.d = at }
        if kind == .read { next.r = at }
        if kind == .opened { next.o = at }
        var out = mem
        out[from] = next
        return out
    }

    /// The status a message of mine shows, from what is known per member
    /// (`groupStatus` over `countedMem`, groups.ts:46 and 68): the members
    /// who left or were removed no longer hold the ticks back, because their
    /// receipts are dropped.
    public static func status(_ mem: [String: MemberState]?, group: GroupInfo?) -> MessageStatus {
        let raw = Groups.groupStatus(Groups.countedMem(mem, group))
        return MessageStatus(rawValue: raw) ?? .sent
    }
}
