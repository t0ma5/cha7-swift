// The state machine of a group chat: what a group's signed state is, whether
// a new state may be taken, what the group's row becomes when one arrives,
// the lines the chat shows about the group itself, and the @mentions.
//
// The port of the web client's `shared/src/groups.ts` (the signed state, the
// verdict on a new one and the mentions) and of the state half of
// `web/src/lib/groups.ts` (`applyState`, `acceptInvite`, `memberJoined`,
// `earlyJoin`, `stateOf`, `sysLines` and the mention helpers). The reading
// half — who is in the group, the names, the colours, the text of a line — is
// already in `Groups.swift`, and the lines' own kinds are `Groups.SysLine`.
//
// Nothing here touches the database or the network: these are the rules, and
// the app asks them the same way the web client does.

import Foundation

// MARK: - What a group is

/// A group chat as this device holds it: the chat's own row and the group's
/// state. The web client keeps the second half inside the contact row
/// (`Contact.group`, db.ts:39); the native contact row has no group column
/// yet, so the state machine takes and returns the pair.
public struct GroupChat: Sendable, Equatable {
    /// The chat's row: its `pub` is the group's id, its name the group's name.
    public var contact: Contact
    /// The group's own state: the signed member list and what this device
    /// knows about it.
    public var group: GroupInfo
    /// People whose "yes" came before the state that lists them (at most 10):
    /// they are not pending when that state arrives.
    public var early: [String]?
    /// A state that adds me while I am out of the group, waiting for my yes.
    public var invite: GroupInvite?
    /// The highest version of an invitation I ignored: only a later one asks
    /// again.
    public var declined: Int?
    /// The state that made the current owner the owner; an owner sends it
    /// along with later states.
    public var via: GroupState?

    public init(contact: Contact, group: GroupInfo, early: [String]? = nil,
                invite: GroupInvite? = nil, declined: Int? = nil, via: GroupState? = nil) {
        self.contact = contact; self.group = group; self.early = early
        self.invite = invite; self.declined = declined; self.via = via
    }
}

/// A checked group state that adds me while I am out of the group: applied
/// only when I tap Join (db.ts:71).
public struct GroupInvite: Sendable, Equatable {
    /// The state that adds me.
    public var state: GroupState
    /// Who sent it (the group's owner).
    public var by: String
    /// When it arrived.
    public var at: Double
    /// The names that came with it.
    public var names: [(key: String, value: String)]?
    /// Members of that state who have not said yes yet.
    public var pending: [String]?

    public init(state: GroupState, by: String, at: Double,
                names: [(key: String, value: String)]? = nil, pending: [String]? = nil) {
        self.state = state; self.by = by; self.at = at; self.names = names; self.pending = pending
    }

    /// By hand: the `names` field is an ordered pair list, and a labeled
    /// tuple is not Equatable, so the synthesized `==` cannot be built (the
    /// same reason `GroupInfo` writes its own).
    public static func == (lhs: GroupInvite, rhs: GroupInvite) -> Bool {
        guard lhs.state == rhs.state, lhs.by == rhs.by, lhs.at == rhs.at,
              lhs.pending == rhs.pending else { return false }
        switch (lhs.names, rhs.names) {
        case (nil, nil): return true
        case let (a?, b?): return a.count == b.count && zip(a, b).allSatisfy { $0.key == $1.key && $0.value == $1.value }
        default: return false
        }
    }

    /// The invitation as JSON: what the group's own row keeps.
    public func json() -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("state", state.json()),
            ("by", .string(by)),
            ("at", .number(at)),
        ]
        if let names { kv.append(("names", .object(names.map { ($0.key, .string($0.value)) }))) }
        if let pending { kv.append(("pending", .array(pending.map { .string($0) }))) }
        return .object(kv)
    }

    /// An invitation, read back from its JSON.
    public static func parse(_ v: JSONValue?) -> GroupInvite? {
        guard let state = GroupState.parse(v?["state"]),
              let by = v?["by"]?.stringValue,
              let at = v?["at"]?.numberValue else { return nil }
        let names = v?["names"]?.object?.map { ($0.key, $0.value.stringValue ?? "") }
        let pending = v?["pending"]?.arrayValue?.compactMap { $0.stringValue }
        return GroupInvite(state: state, by: by, at: at, names: names, pending: pending)
    }
}

/// What a device holds of a group, as the judge sees it (`HeldGroup` in
/// shared/src/groups.ts): the owner it knows, the version it has, the members
/// that version named, and whether I am out of it.
public struct GroupHeld: Sendable, Equatable {
    public var owner: String
    public var ver: Int
    public var members: [String]
    /// I am no longer in it (I left, or was removed).
    public var out: Bool?

    public init(owner: String, ver: Int, members: [String], out: Bool? = nil) {
        self.owner = owner; self.ver = ver; self.members = members; self.out = out
    }

    /// What the row holds: out of it means I left or was removed. "invited"
    /// is not out — I never was, and the app asks me first.
    public init(_ chat: GroupChat) {
        self.init(owner: chat.group.owner, ver: chat.group.ver, members: chat.group.members,
                  out: (chat.group.out == "left" || chat.group.out == "removed") ? true : nil)
    }
}

/// What a group looked like before a new state, as far as the lines need it
/// (`GroupBefore` in web/src/lib/groups.ts).
public struct GroupBefore: Sendable, Equatable {
    /// The group's name before.
    public var name: String
    /// The signed member list before.
    public var members: [String]
    /// The owner before.
    public var owner: String
    /// Members who said they left since that version.
    public var gone: [String]?
    /// I was out of it (I left, was removed, or was only invited).
    public var out: Bool?

    public init(name: String, members: [String], owner: String, gone: [String]? = nil, out: Bool? = nil) {
        self.name = name; self.members = members; self.owner = owner; self.gone = gone; self.out = out
    }

    /// What the row holds. The group's own name is the one the group says
    /// (the native `GroupInfo` has it); the chat row's name is the fallback
    /// for a row that does not carry it yet.
    public init(_ chat: GroupChat) {
        let name = chat.group.name.isEmpty ? chat.contact.name : chat.group.name
        self.init(name: name, members: chat.group.members, owner: chat.group.owner,
                  gone: chat.group.gone, out: chat.group.out != nil ? true : nil)
    }
}

/// Why a new state was not taken (`GroupVerdict.why` in shared/src/groups.ts).
public enum GroupRefusal: String, Sendable, Equatable {
    /// The state is about another group.
    case id
    /// Its version does not rise.
    case old
    /// It did not come from the owner it names.
    case sender
    /// The owner did not sign it.
    case signer
    /// I am not one of its members.
    case notmember
    /// The state is not a state: a member twice, too many members, an owner
    /// who is not a member, a version below one.
    case shape
}

/// The verdict on a new state (`GroupVerdict` in shared/src/groups.ts).
public enum GroupVerdict: Sendable, Equatable {
    /// It may be taken. `out`: I am not in the new member list, so the chat
    /// becomes read-only.
    case accepted(out: Bool)
    /// It may not.
    case refused(why: GroupRefusal)
}

/// What a new state does to a group chat: the row as it becomes, and the
/// lines the chat shows about it.
public struct GroupUpdate: Sendable, Equatable {
    public var chat: GroupChat
    public var lines: [Groups.SysLine]

    public init(chat: GroupChat, lines: [Groups.SysLine]) {
        self.chat = chat; self.lines = lines
    }
}

// MARK: - @mentions

/// What the user has typed after an "@": where the mention starts and what
/// was typed after it (`mentionQuery` in web/src/lib/groups.ts).
public struct MentionQuery: Sendable, Equatable {
    /// Where the "@" is, as an offset in characters.
    public var start: Int
    /// What was typed after it.
    public var q: String

    public init(start: Int, q: String) {
        self.start = start; self.q = q
    }
}

/// A member of a group, as the @mention list shows them.
public struct MentionCandidate: Sendable, Equatable {
    public var pub: String
    public var name: String

    public init(pub: String, name: String) {
        self.pub = pub; self.name = name
    }
}

/// The text with a member's mention in it, and where the cursor goes
/// (`insertMention` in web/src/lib/groups.ts).
public struct MentionInsertion: Sendable, Equatable {
    public var text: String
    public var caret: Int

    public init(text: String, caret: Int) {
        self.text = text; self.caret = caret
    }
}

/// A piece of a message's text: plain words, or the mention of a member.
///
/// The port of the web's `mentionParts` (`web/src/lib/groups.ts:383`): the
/// text is split at the "@Name" tokens of the members, so that the ones that
/// are a mention can be drawn in their own colour.
public struct MentionPart: Sendable, Equatable {
    /// The words of the piece.
    public var text: String
    /// The piece is the "@Name" of a member.
    public var isMention: Bool

    public init(text: String, isMention: Bool = false) {
        self.text = text
        self.isMention = isMention
    }
}

// MARK: - The rules

public enum GroupFlow {
    // ---------- the signed state ----------

    /// The bytes the owner signs over a group's state (`groupSigningBytes` in
    /// shared/src/groups.ts): the id, the version, the owner, the name, the
    /// member count and the members. The member count is in there so a name
    /// or a member cannot move from one field to another.
    public static func groupSigningBytes(_ s: GroupState) -> Data {
        Signing.groupBytes(id: s.id, version: s.ver, owner: s.owner, name: s.name, members: s.members)
    }

    /// The owner's signature over a state: the state with its `sig` filled
    /// in (`A.sign` in the web client's group tests).
    public static func sign(_ s: GroupState, by identity: Identity) -> GroupState {
        var out = s
        out.sig = Base64URL.encode(identity.signature(for: groupSigningBytes(s)))
        return out
    }

    /// A group's id: sixteen random bytes, base64url — twenty-two characters,
    /// the shape a message id has. A contact's key has forty-three, so the
    /// two never mix.
    ///
    /// (The web's `toB64url(randomBytes(16))` in `createGroup`.)
    public static func newGroupId() -> String {
        Base64URL.encode(cha7RandomBytes(16))
    }

    /// The state of a group that is being made: version one, signed by the
    /// owner who makes it (the web's `signState`).
    public static func newGroup(id: String, name: String, members: [String], owner: String,
                                 identity: Identity) -> GroupState {
        let state = GroupState(id: id, name: name, members: members, owner: owner, ver: 1, sig: "")
        return sign(state, by: identity)
    }

    /// Why a group cannot be made yet, in the web's words (nil: it can).
    ///
    /// The three rules of `NewGroup.svelte`: three people at least (the one
    /// who makes it and two contacts), the admin's "max group size" at most,
    /// and a name that is a name.
    ///
    /// - Parameters:
    ///   - picked: how many contacts were chosen.
    ///   - pool: how many contacts there are to choose from.
    ///   - maxGroup: the admin's limit for a group here.
    public static func createProblem(name: String, picked: Int, pool: Int, maxGroup: Int) -> String? {
        let least = Cha7Protocol.minGroupCreate
        if pool < least - 1 {
            return "A group needs at least \(least) people: add two contacts first."
        }
        if picked + 1 < least {
            return "Pick at least \(least - 1) contacts: a group needs \(least) people."
        }
        if picked + 1 > maxGroup {
            return "At most \(maxGroup) people in a group here (you and \(maxGroup - 1) contacts)."
        }
        if Names.cleanName(name).isEmpty { return "Give the group a name." }
        return nil
    }

    /// Is this state signed by that signer? The check the web client hands
    /// to `judgeGroupState` as `sigOk`, done here with the Ed25519 the
    /// account already has.
    public static func verifyGroupSignature(_ s: GroupState, signer: String) -> Bool {
        guard let sig = Base64URL.decode(s.sig), let pub = Base64URL.decode(signer) else { return false }
        return Identity.verify(signature: sig, message: groupSigningBytes(s), publicKey: pub)
    }

    /// Is this a state at all? The shape the web client checks when it
    /// parses one (`parseGroupState` in shared/src/groups.ts): a group's id,
    /// a clean name, one to ten members with no one twice, an owner who is a
    /// member, a version of at least one, and a signature of the right size.
    ///
    /// The web client does this before the judge; here the judge does it, so
    /// there is one gate and not two.
    public static func isWellFormed(_ s: GroupState) -> Bool {
        guard FieldPattern.isMsgId(s.id) else { return false }
        guard !s.name.isEmpty, s.name.utf16.count <= 200, Names.cleanName(s.name) == s.name else { return false }
        guard !s.members.isEmpty, s.members.count <= Cha7Protocol.maxGroupMembers else { return false }
        guard s.members.allSatisfy({ FieldPattern.isPubkey($0) }) else { return false }
        guard Set(s.members).count == s.members.count else { return false }
        guard s.members.contains(s.owner) else { return false }
        guard s.ver >= 1, s.ver <= Cha7Protocol.maxGroupVer else { return false }
        guard FieldPattern.isSignature(s.sig) else { return false }
        return true
    }

    /// May this device take `next` as the group's state? (`judgeGroupState`
    /// in shared/src/groups.ts.)
    ///
    /// - A group this device doesn't hold: signed by the `owner` it names,
    ///   sent by that owner, and I am one of its members.
    /// - A group it holds: a higher `ver`, signed by the owner this device
    ///   knows and sent by them. (A handover is such a state: signed by the
    ///   old owner, naming the new one.) If the owner changed and this device
    ///   missed that state, `via` (the handover state, which the new owner
    ///   sends along) bridges one step: `via` signed by the owner I know,
    ///   `next` by the owner `via` names.
    /// - A group I am out of (left or removed): either of the above; the
    ///   first one then also needs a higher `ver` and an owner who was a
    ///   member when I left.
    public static func judgeGroupState(have: GroupHeld? = nil, next: GroupState, via: GroupState? = nil,
                                       me: String, from: String,
                                       sigOk: @Sendable (String, GroupState) -> Bool = { signer, state in
                                           verifyGroupSignature(state, signer: signer)
                                       }) -> GroupVerdict {
        guard isWellFormed(next) else { return .refused(why: .shape) }
        let out = !next.members.contains(me)
        func fresh() -> GroupVerdict {
            if out { return .refused(why: .notmember) }
            if from != next.owner { return .refused(why: .sender) }
            if !sigOk(next.owner, next) { return .refused(why: .signer) }
            return .accepted(out: false)
        }
        guard let have else { return fresh() }
        if next.ver <= have.ver { return .refused(why: .old) }
        if from == have.owner {
            if sigOk(have.owner, next) { return .accepted(out: out) }
        } else if let via, via.id == next.id, via.ver > have.ver, via.ver < next.ver,
                  via.owner == from, next.owner == from,
                  sigOk(have.owner, via), sigOk(from, next) {
            return .accepted(out: out)
        }
        // Out of the group, and whoever owns it now adds me again.
        if have.out == true, have.members.contains(next.owner) { return fresh() }
        return .refused(why: (from == have.owner || from == next.owner) ? .signer : .sender)
    }

    /// The mentions of a message that name members of its group (others are
    /// dropped), at most `maxMentions` (`validMentions` in
    /// shared/src/groups.ts).
    public static func validMentions(_ mentions: [String]?, members: [String]) -> [String] {
        guard let mentions, !mentions.isEmpty else { return [] }
        let set = Set(members)
        var seen = Set<String>()
        var out: [String] = []
        for m in mentions where seen.insert(m).inserted {
            guard set.contains(m) else { continue }
            out.append(m)
            if out.count >= Cha7Protocol.maxMentions { break }
        }
        return out
    }

    /// The next version of a group's state, signed by its owner (the web's
    /// `change` in chats.svelte.ts): the same group, one version higher, with
    /// what changed.
    public static func nextState(_ chat: GroupChat, name: String? = nil, members: [String]? = nil,
                                  owner: String? = nil, identity: Identity) -> GroupState {
        let state = stateOf(chat)
        return sign(GroupState(id: state.id,
                               name: name ?? state.name,
                               members: members ?? state.members,
                               owner: owner ?? state.owner,
                               ver: state.ver + 1,
                               sig: ""), by: identity)
    }

    /// The state a group's row holds, as it was signed (`stateOf` in the
    /// web client): the signed fields, with the group's own id and name.
    public static func stateOf(_ chat: GroupChat) -> GroupState {
        GroupState(id: chat.group.id.isEmpty ? chat.contact.pub : chat.group.id,
                   name: chat.group.name.isEmpty ? chat.contact.name : chat.group.name,
                   members: chat.group.members, owner: chat.group.owner,
                   ver: chat.group.ver, sig: chat.group.sig)
    }

    // ---------- the lines about the group itself ----------

    /// The lines a new state adds to the chat: who made the group, was
    /// invited or removed, the new name, the new owner. (That someone joined
    /// is said when their "yes" arrives, not here.)
    ///
    /// (`sysLines` in web/src/lib/groups.ts.)
    public static func sysLines(old: GroupBefore?, next: GroupState, me: String) -> [Groups.SysLine] {
        guard let old else {
            // A group I wasn't in: one line says it.
            guard next.members.contains(me) else { return [] }
            return [next.ver == 1 ? .create(by: next.owner) : .add(who: me, by: next.owner)]
        }
        // Coming into a group I was out of (or was invited to) is my own "yes".
        if old.out == true {
            guard next.members.contains(me) else { return [] }
            return [.join(who: me)]
        }
        var lines: [Groups.SysLine] = []
        if old.name != next.name { lines.append(.rename(name: next.name, by: old.owner)) }
        // Added after the group was made: they are asked first.
        for p in next.members where !old.members.contains(p) {
            lines.append(.invite(who: p, by: old.owner))
        }
        // Someone who already said they left got their line then.
        for p in old.members where !next.members.contains(p) && !(old.gone?.contains(p) ?? false) {
            lines.append(.remove(who: p, by: old.owner))
        }
        if old.owner != next.owner { lines.append(.owner(who: next.owner)) }
        return lines
    }

    /// The row of a line (`sysRow` in web/src/lib/groups.ts): a row of the
    /// chat that carries the line and no text. The row's id is made from the
    /// group's version and the line, so the same state gives the same row on
    /// every device.
    ///
    /// The row has no kind: a line about the group is not a bubble (the
    /// native `Message.isBubble`), it is the chat saying something about
    /// itself.
    public static func sysRow(gid: String, ver: Int, tag: String, line: Groups.SysLine, ts: Double) -> Message {
        Message(peer: gid, id: Groups.sysId(ver: ver, tag: tag), out: false, ts: ts,
                status: .seen, sys: line)
    }

    // ---------- the state machine ----------

    /// Takes a (checked) state into the chat's row: the new member list, name
    /// and owner, and the lines for the chat.
    ///
    /// `out`: I am not in it any more. `pending`: who hasn't said yes yet,
    /// as the owner tells it (used only when this device wasn't in the group
    /// before; otherwise it knows by itself).
    ///
    /// (`applyState` in web/src/lib/groups.ts.)
    public static func applyState(_ old: GroupChat?, next: GroupState, me: String, now: Double,
                                  out: Bool, names: [(key: String, value: String)]? = nil,
                                  pending: [String]? = nil) -> GroupUpdate {
        let oldGroup = old?.group
        // Who is on the list without having said yes: whoever this state adds
        // (after the group was made), and whoever was already waiting. A "yes"
        // that came before this state counts.
        let waits: (String) -> Bool = { p in p != me && p != next.owner && next.members.contains(p) }
        let oldPending = oldGroup?.pending ?? []
        let oldEarly = oldGroup?.early ?? old?.early ?? []
        let inGroup = old != nil && oldGroup?.out == nil
        let newPending: [String] = inGroup
            ? next.members.filter { p in
                waits(p) && (oldPending.contains(p) || (!oldGroup!.members.contains(p) && !oldEarly.contains(p)))
              }
            : (pending ?? []).filter(waits)
        let newEarly = oldEarly.filter { !next.members.contains($0) }

        let before = old.map { GroupBefore($0) }
        let lines = sysLines(old: before, next: next, me: me)

        // Names I already hold win (they came from the members' own messages);
        // the owner's fill the gaps. Former members keep theirs, so
        // "Ann removed Cat" still names Cat (bounded: oldest dropped).
        let newNames = mergeNames(oldGroup?.names, names, members: next.members)

        // The state that made someone else owner is kept: the new owner sends
        // it along (see judgeGroupState).
        let via: GroupState? = if let oldGroup {
            oldGroup.owner != next.owner ? next : old?.via
        } else { nil }

        // The group's fields come from the new state alone: the members who
        // said they left are not carried over (the owner's next version drops
        // them), the same way the web client's `applyState` builds the group.
        var group = GroupInfo(id: next.id, name: next.name, members: next.members, owner: next.owner,
                              ver: next.ver, sig: next.sig)
        if !newPending.isEmpty, !out { group.pending = newPending }
        if !newNames.isEmpty { group.names = newNames }
        // Removed, unless I had left myself. (A waiting invitation, or an
        // ignored one, ends here either way.)
        if out { group.out = oldGroup?.out == "left" ? "left" : "removed" }
        if let m = oldGroup?.mentions, m > 0, !out { group.mentions = m }
        // The state that made the owner the owner is kept with the group: it
        // goes along with the next state, so a member who missed that one can
        // still take it.
        if let via { group.via = via }
        // The early yes answers are the app's own book-keeping, not the
        // group's state: they go with the row, and only while I am in it.
        if !out, !newEarly.isEmpty { group.early = newEarly }

        var contact = old?.contact ?? Contact(pub: next.id, name: next.name, status: .accepted, now: now)
        contact.name = next.name
        contact.status = .accepted
        // The chat's row carries the group: that is what makes the chat a group
        // (the web keeps the same pair in the contact record).
        contact.group = group
        if let last = lines.last {
            contact.lastTs = max(contact.lastTs, now)
            contact.lastText = Groups.sysPreview(last)
            contact.lastOut = false
        }
        // The early "yes" answers are the app's own book-keeping, not the
        // group's state: they go with the row, and only while I am in it.
        let chat = GroupChat(contact: contact, group: group, early: (out || newEarly.isEmpty) ? nil : newEarly,
                             invite: nil, declined: nil, via: via)
        return GroupUpdate(chat: chat, lines: lines)
    }

    /// My "yes" to a waiting invitation: its state is taken as if it had just
    /// arrived, and the chat says "You joined". nil if there is nothing to
    /// accept. (`acceptInvite` in web/src/lib/groups.ts.)
    public static func acceptInvite(_ chat: GroupChat, me: String, now: Double) -> GroupUpdate? {
        guard let inv = chat.group.invite ?? chat.invite, chat.group.out != nil,
              inv.state.members.contains(me) else { return nil }
        var stripped = chat
        stripped.invite = nil
        stripped.declined = nil
        stripped.group.invite = nil
        stripped.group.declined = nil
        return applyState(stripped, next: inv.state, me: me, now: now, out: false,
                          names: inv.names, pending: inv.pending)
    }

    /// A member said yes (or wrote to the group, which says the same): no
    /// longer pending. Returns the same row if they weren't.
    /// (`memberJoined` in web/src/lib/groups.ts.)
    public static func memberJoined(_ chat: GroupChat, who: String) -> GroupChat {
        guard let pending = chat.group.pending, pending.contains(who) else { return chat }
        var next = chat
        let rest = pending.filter { $0 != who }
        next.group.pending = rest.isEmpty ? nil : rest
        return next
    }

    /// A "yes" from someone the list doesn't name (yet): kept, so the state
    /// that adds them finds it. (`earlyJoin` in web/src/lib/groups.ts.)
    public static func earlyJoin(_ chat: GroupChat, who: String) -> GroupChat {
        let early = chat.group.early ?? chat.early ?? []
        guard !early.contains(who) else { return chat }
        var next = chat
        // At most this many early "yes" answers are kept per group.
        let kept = (early + [who]).suffix(10).map { $0 }
        next.group.early = kept
        next.early = kept
        return next
    }

    /// The members a text names with @: those whose "@Name" is in it, as
    /// `mentionParts` finds them (so "@Ann Lee" names Ann Lee, not Ann). At
    /// most `maxMentions`.
    ///
    /// (`mentionsIn` in web/src/lib/groups.ts.)
    public static func mentionsIn(_ text: String, members: [MentionCandidate]) -> [String] {
        guard text.contains("@") else { return [] }
        let names = members.map { $0.name }.filter { !$0.isEmpty }
        let found = mentionedNames(text, names: names)
        var out: [String] = []
        for member in members where !member.name.isEmpty && found.contains(member.name) {
            out.append(member.pub)
            if out.count >= Cha7Protocol.maxMentions { break }
        }
        return out
    }

    /// The text split at the "@Name" tokens of the members, for the
    /// highlight.
    ///
    /// The longest names first, so "@Ann Lee" is not cut at "@Ann". A mention
    /// starts the text or follows a space or an opening bracket or quote (not
    /// the "@" of an e-mail address) and does not run on into a longer word
    /// ("@Bobby" is not Bo).
    ///
    /// (`mentionParts` in web/src/lib/groups.ts:383.)
    ///
    /// The offsets are UTF-16, as they are in the web client.
    public static func mentionParts(_ text: String, names: [String]) -> [MentionPart] {
        let units = Array(text.utf16)
        // The tokens, longest first (and by name, so the split is the same
        // on every device).
        let toks = Array(Set(names.filter { !$0.isEmpty }))
            .sorted { a, b in
                a.utf16.count != b.utf16.count ? a.utf16.count > b.utf16.count : a < b
            }
            .map { Array("@\($0)".utf16) }
        guard !toks.isEmpty, units.contains(0x40) else { return [MentionPart(text: text)] }
        var out: [MentionPart] = []
        // Where the plain words run from.
        var plainStart = 0
        var i = 0
        while i < units.count {
            let opens = units[i] == 0x40 && (i == 0 || isMentionOpener(units[i - 1]))
            if opens, let tok = toks.first(where: { token in
                guard i + token.count <= units.count else { return false }
                guard Array(units[i..<(i + token.count)]) == token else { return false }
                // The token must not run on into a longer word.
                let after = i + token.count
                guard after < units.count else { return true }
                return !isWordUnit(units[after])
            }) {
                if i > plainStart {
                    out.append(MentionPart(text: String(decoding: units[plainStart..<i], as: UTF16.self)))
                }
                out.append(MentionPart(text: String(decoding: tok, as: UTF16.self), isMention: true))
                i += tok.count
                plainStart = i
                continue
            }
            i += 1
        }
        if plainStart < units.count {
            out.append(MentionPart(text: String(decoding: units[plainStart...], as: UTF16.self)))
        }
        return out
    }

    /// The names a text names with @, as a set.
    ///
    /// The longest names first, so "@Ann Lee" is not cut at "@Ann". A
    /// mention starts the text or follows a space or an opening bracket or
    /// quote (not the "@" of an e-mail address), and does not run on into a
    /// longer word ("@Bobby" is not Bo).
    ///
    /// (`mentionParts` in web/src/lib/groups.ts.)
    private static func mentionedNames(_ text: String, names: [String]) -> Set<String> {
        let units = Array(text.utf16)
        // The tokens, longest first.
        let toks = Array(Set(names.filter { !$0.isEmpty }))
            .sorted { $0.utf16.count > $1.utf16.count }
            .map { Array("@\($0)".utf16) }
        guard !toks.isEmpty, units.contains(0x40) else { return [] }
        var found = Set<String>()
        var i = 0
        while i < units.count {
            let opens = units[i] == 0x40 && (i == 0 || isMentionOpener(units[i - 1]))
            if opens, let tok = toks.first(where: { token in
                guard i + token.count <= units.count else { return false }
                guard Array(units[i..<(i + token.count)]) == token else { return false }
                // The token must not run on into a longer word.
                let after = i + token.count
                guard after < units.count else { return true }
                return !isWordUnit(units[after])
            }) {
                found.insert(String(decoding: tok.dropFirst(), as: UTF16.self))
                i += tok.count
                continue
            }
            i += 1
        }
        return found
    }

    /// The characters before an "@" that open a mention: a space or an opening
    /// bracket or quote.
    private static func isMentionOpener(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x20, 0x09, 0x0A, 0x0D: return true       // the white space
        case 0x28, 0x5B, 0x7B: return true             // ( [ {
        case 0x22, 0x27, 0x60: return true             // " ' `
        case 0x201C, 0x2018: return true               // “ ‘
        default: return false
        }
    }

    /// A letter, a digit or an underscore: the token must not run into one.
    private static func isWordUnit(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return true   // 0-9 A-Z a-z
        case 0x5F: return true                                    // _
        case 0xC0...0x24F: return true                            // the latin letters
        case 0x370...0x3FF, 0x400...0x4FF: return true            // greek, cyrillic
        case 0x3040...0x30FF: return true                         // japanese
        default: return false
        }
    }

    // ---------- @mentions ----------

    /// Is the cursor in an @mention being typed? An "@" at the start of the
    /// text or after a space, then up to 32 characters without a line break,
    /// up to the cursor. Returns where the "@" is and what was typed after it.
    /// (`mentionQuery` in web/src/lib/groups.ts.)
    ///
    /// The offsets are UTF-16, as they are in the web client (a JavaScript
    /// string index) and as they are in the system's text ranges: that way the
    /// composer hands them over without changing them.
    public static func mentionQuery(_ text: String, caret: Int) -> MentionQuery? {
        let units = Array(text.utf16)
        let cut = boundary(units, caret)
        let before = String(decoding: units[0..<cut], as: UTF16.self)
        guard let at = before.lastIndex(of: "@") else { return nil }
        let head = before[..<at]
        let start = head.utf16.count
        if start > 0 {
            // The "@" of an e-mail address is not a mention.
            guard let prev = head.last, prev.isWhitespace else { return nil }
        }
        let q = String(before[before.index(after: at)...])
        // At most 32 characters, and no line break and no second "@".
        if q.utf16.count > 32 || q.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "@" }) { return nil }
        return MentionQuery(start: start, q: q)
    }

    /// Members whose name starts with (or contains) what was typed, best
    /// first. (`mentionMatches` in web/src/lib/groups.ts.)
    public static func mentionMatches(_ members: [MentionCandidate], q: String) -> [MentionCandidate] {
        let s = q.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return members }
        let starts = members.filter { $0.name.lowercased().hasPrefix(s) }
        let startPubs = Set(starts.map(\.pub))
        let has = members.filter { !startPubs.contains($0.pub) && $0.name.lowercased().contains(s) }
        return starts + has
    }

    /// Puts "@Name " where the mention was being typed. Returns the new text
    /// and cursor. (`insertMention` in web/src/lib/groups.ts.)
    ///
    /// The offsets are UTF-16, as they are in `mentionQuery`.
    public static func insertMention(_ text: String, start: Int, caret: Int, name: String) -> MentionInsertion {
        let units = Array(text.utf16)
        let s = boundary(units, start)
        let c = boundary(units, caret)
        let ins = "@\(name) "
        let head = String(decoding: units[0..<s], as: UTF16.self)
        let tail = String(decoding: units[c...], as: UTF16.self)
        return MentionInsertion(text: head + ins + tail, caret: s + ins.utf16.count)
    }

    /// An offset moved back to a character boundary: a caret cannot be in
    /// the middle of a character (an emoji is two code units), but an offset
    /// can, and cutting there would lose half of it.
    private static func boundary(_ units: [UInt16], _ offset: Int) -> Int {
        var cut = max(0, min(offset, units.count))
        if cut > 0, cut < units.count {
            let last = units[cut - 1]
            // A high surrogate: the pair it belongs to is not finished.
            if last >= 0xD800, last <= 0xDBFF { cut -= 1 }
        }
        return cut
    }

    // ---------- helpers ----------

    /// The names the members have, in the order they arrived: what this
    /// device holds wins over what the owner sent, and a former member keeps
    /// theirs (so a "removed" line still names them). The list is bounded:
    /// only the oldest names of people who are no longer members are dropped.
    private static func mergeNames(_ mine: [(key: String, value: String)]?,
                                   _ theirs: [(key: String, value: String)]?,
                                   members: [String]) -> [(key: String, value: String)] {
        var out = mine ?? []
        for p in members {
            let had = nameValue(out, p) ?? ""
            let offered = nameValue(theirs, p) ?? ""
            let value = had.isEmpty ? offered : had
            if value.isEmpty { continue }
            if had.isEmpty {
                // A member I had no name for: the owner's name goes in, and
                // the key keeps its place if it was there with an empty name.
                if let i = out.firstIndex(where: { $0.key == p }) { out[i] = (key: p, value: value) }
                else { out.append((key: p, value: value)) }
            }
        }
        let limit = 4 * Cha7Protocol.maxGroupMembers
        let over = max(0, out.count - limit)
        guard over > 0 else { return out }
        let drop = Set(out.prefix(over).map(\.key).filter { !members.contains($0) })
        return out.filter { !drop.contains($0.key) }
    }

    /// The name one member has, in an ordered pair list.
    private static func nameValue(_ names: [(key: String, value: String)]?, _ pub: String) -> String? {
        names?.first(where: { $0.key == pub })?.value
    }
}
