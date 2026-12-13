// The batch planner: what a frame of received messages does, in order.
//
// The port of `web/src/lib/batch.ts` (the pure part) and of the transaction
// around it (`db.ts`'s `batchTx`). The web client loads every contact and
// every message of a chat into a Map, decides there, and writes the whole Maps
// back. This one asks the database for the rows a batch needs, decides with
// the same rules, and writes with one statement per change. The decisions are
// the contract; the storage is ours.
//
// What has to be the same as the web, to the letter:
//
//   * the three clocks (`ts` places the message in the chat, `sts` is the
//     sender's claim, `rcv` is this device's clock when it landed),
//   * `ts = min(the server's stamp, my clock)`: a sender cannot backdate a
//     message into the past, and a device that was away places what waited for
//     it where it belongs,
//   * the preview of a chat: the plain text of its newest message, cut at 120
//     characters (`plainText`, so the markers are out),
//   * the unread count, the receipts, and the windows of the edits and the
//     deletes,
//   * what a receipt may do: only move a message forward,
//   * the dedupe: a message id that was already received writes nothing and
//     asks for nothing,
//   * the unknown payload: it waits on the server only for someone trusted,
//     only for seven days, and only twenty per sender.
//
// What is not here yet: the group chats. Their payloads are acknowledged and
// dropped (the group port is a later stage); every other kind of message is
// handled exactly as the web client handles it, and the group branches keep
// their shape so the port has somewhere to land.

import Foundation

// MARK: - What the planner needs to know

/// What the planner decides that only the app knows: who I am, what time it
/// is, which chat is on screen, and whether the app is in the background.
public struct BatchCtx: Sendable {
    /// My own key.
    public var me: String
    /// One clock reading for the whole batch: a second run plans the same.
    public var now: Double
    /// The open chat, or nil.
    public var active: String?
    /// The app is in the background (the web's `document.hidden`).
    public var hidden: Bool
    /// May this photo/audio download without a tap?
    public var autoOk: @Sendable (MediaMeta) -> Bool
    /// The kv key of the invites this device created (a `hello` is checked
    /// against them): the web's `MY_INVITES_KEY`.
    public var invitesKey: String

    public init(me: String, now: Double, active: String? = nil, hidden: Bool = false,
                autoOk: @escaping @Sendable (MediaMeta) -> Bool = { _ in false },
                invitesKey: String = BatchPlanner.myInvitesKey) {
        self.me = me
        self.now = now
        self.active = active
        self.hidden = hidden
        self.autoOk = autoOk
        self.invitesKey = invitesKey
    }
}

/// What the planner decided outside the database, in the order it decided it.
public enum BatchEffect: Sendable {
    /// A receipt to send back: the other side's message arrived, or was read.
    /// `g` is the group it belongs to, when it is a group's message: the
    /// other side then knows which member's copy it speaks of.
    case receipt(peer: String, kind: MessageStatus, id: String, g: String?)
    /// A pop-up: the app is in the background and something arrived.
    case notify(title: String, body: String, pub: String)
    /// Download this row's file (the row as it is at the end of the batch).
    case fetch(Message)
    /// A frame to send to the server.
    case frame(ClientFrame)
    /// The file of a deleted message: let go of it.
    case deleteFile(id: String)
    /// Another device of mine wants this message's file.
    case share(peer: String, id: String)
    /// Tell my other devices about this contact.
    case syncContact(pub: String)
    /// The members of a group changed: my inbox has to know who is in it, so
    /// their messages are not taken as a stranger's (the web's `members`).
    case members(pubs: [String])
    /// A member of one of my groups is in: it has to be told the group's timer
    /// (the web's `gtimer`).
    case groupTimer(gid: String, who: String)
    /// A P2P chat or a call is being set up. `age`: how long ago the server
    /// took it, ms. `late`: too old to act on, passed on only so a call that
    /// rang while this device was away shows as missed.
    case p2p(from: String, payload: Payload.P2pPayload, age: Double, late: Bool)
    /// A voice call in a group: the signalling of one of the connections of
    /// its mesh. `age`: how long ago the server took it, ms. `late`: too old
    /// to act on, passed on only so a call that rang while this device was
    /// away shows as missed.
    case groupCall(from: String, group: String, payload: Payload.GroupCallPayload, age: Double, late: Bool)
}

/// What became of a batch: the answer per message, and what is left to do.
public struct BatchResult: Sendable {
    public var taken: [Taken]
    public var effects: [BatchEffect]

    public init(taken: [Taken], effects: [BatchEffect] = []) {
        self.taken = taken
        self.effects = effects
    }
}

// MARK: - The planner

/// The rules of each kind of message, run inside the store's transaction.
///
/// It reads through the same connection the writes go through, so a rule sees
/// what the rules before it wrote: a text and its edit in one batch, a message
/// and the receipt that follows it, a chat read on another device and the
/// message that arrives after it.
public final class BatchPlanner {
    /// The kv key of the invites this device created (the web's
    /// `MY_INVITES_KEY`).
    public static let myInvitesKey = "myInvites"

    /// How long a message of an unknown type may wait on the server for a newer
    /// app (the web's `UNKNOWN_WAIT_MS`): a modified app cannot park junk on my
    /// inbox for thirty days.
    public static let unknownWaitMs = 7.0 * 24 * 3600 * 1000
    /// How many unknown messages of one sender may wait (the web's
    /// `MAX_UNKNOWN_PER_SENDER`).
    public static let maxUnknownPerSender = 20

    /// Slack for clock differences when checking the edit and delete windows
    /// (the web's `WINDOW_SLACK_MS`).
    public static let windowSlackMs = 60_000.0

    private let w: Runner
    private let ctx: BatchCtx
    private var effects: [BatchEffect] = []
    /// The ids of the unknown messages of each sender that are waiting, and
    /// the ones that may not wait any more (the web's `unknownIds`).
    private let unknown: UnknownIds

    public init(_ w: Runner, ctx: BatchCtx, unknown: UnknownIds = UnknownIds()) {
        self.w = w
        self.ctx = ctx
        self.unknown = unknown
    }

    /// The whole frame, in order. What each message became is the answer.
    ///
    /// A message of a type this app does not know, from someone it trusts,
    /// waits on the server for a newer app: `wait` means no ack, and the
    /// server keeps it. The limits are the web's (`mayWait`): a few days, and
    /// twenty per sender.
    public func run(_ items: [Incoming]) throws -> [Taken] {
        var out: [Taken] = []
        for item in items {
            let trusted = try take(item)
            if trusted, unknown.allows(item.from, item.id, at: item.at, now: ctx.now) {
                out.append(.wait)
            } else {
                out.append(.done)
            }
        }
        return out
    }

    /// What the planner decided outside the database.
    public var plannedEffects: [BatchEffect] { effects }

    // ---------- the message that arrived ----------

    /// One received message. Returns true when it is of a type this app does
    /// not know, from someone it trusts: it may wait on the server for a newer
    /// app, and the caller applies the limits.
    func take(_ item: Incoming) throws -> Bool {
        guard let payload = item.payload else {
            // A type this app has never heard of. Only people I trust can
            // make a message wait for an app update.
            if item.from == ctx.me { return true }
            return try contact(item.from)?.status == .accepted
        }
        switch payload {
        case .keys:
            // The chain handoff between my own devices: answered by the inbox,
            // never stored.
            return false
        case .receipt(let p):
            // A receipt is not a message: it changes rows that are already
            // here, and it leaves no marker of its own.
            if let g = p.g {
                // A group's receipt says what happened with ONE member's copy.
                try groupReceipt(peer: item.from, kind: p.kind, ids: p.ids,
                                 at: min(item.at, ctx.now), gid: g)
            } else {
                try receipt(peer: item.from, kind: p.kind, ids: p.ids, at: min(item.at, ctx.now))
            }
            return false
        default:
            break
        }
        // A replay: the server refuses old envelopes, but don't trust it. (The
        // future side is the server's job: the message is stored with my
        // clock.)
        if item.ts < ctx.now - Cha7Protocol.retentionMs - 24 * 3600 * 1000 { return false }
        // The dedupe: this (sender, id) was already received — inside this
        // frame or three reconnects later. It writes nothing and asks for
        // nothing, and the answer is "done": the server has done its job.
        //
        // The check and the marker are one statement, which is what a database
        // can do and a Map of Set cannot - except for the kinds that leave no
        // marker (a P2P chat), which get the lookup alone.
        let isP2P: Bool
        if case .p2p = payload { isP2P = true } else { isP2P = false }
        if isP2P, item.from != ctx.me {
            // A P2P chat is not a message: it leaves no marker of having
            // arrived (the session id stops repeats), but it is still checked
            // against the ones that are there.
            if try hasSeen(item) { return false }
        } else {
            guard try markSeen(item) else { return false }
        }
        switch payload {
        case .sync(let p):
            // Only my own key may sync: what I did on another device of mine.
            if item.from == ctx.me { try sync(p) }
            return false
        case .groupState(let p):
            // A group's state from its owner (or from my own key, when another
            // device of mine did it): judged, and taken if it may be.
            try groupState(item, p)
            return false
        case .groupLeave(let p):
            // I left the group: the chat becomes read-only and stays.
            try groupLeave(item, p)
            return false
        case .groupJoin(let p):
            // A member said yes (or wrote to the group, which says the same).
            try groupJoin(item, p)
            return false
        case .p2p(let p):
            // Setting up a P2P chat. Not a message: no row, no receipt, no
            // pop-up, nothing written (not even a seen marker; the session id
            // stops repeats).
            //
            // Only from accepted contacts, and only fresh: one that waited on
            // the server for a device that was away is dropped (`at` is the
            // server's stamp; the sender's own clock gets the usual
            // allowance).
            //
            // A call's offer has its own limit: it rings until it is
            // CALL_RING_MS old, also on an app that was closed and is opened
            // from the "Incoming call" push.
            let ttl = p.kind == "call" ? Cha7Protocol.callRingMs - Cha7Protocol.callMinRingMs : Cha7Protocol.p2pSignalTtlMs
            let age = max(0, ctx.now - item.at)
            let fresh = age <= ttl && ctx.now - item.ts <= ttl + Cha7Protocol.authSkewMs
            // Too old to act on, but passed on all the same: a call that rang
            // while this device was away shows as missed.
            let late = !fresh && (p.kind == "call" || p.kind == "taken")
            if (fresh || late), item.from != ctx.me, try contact(item.from)?.status == .accepted {
                effects.append(.p2p(from: item.from, payload: p, age: age, late: late))
            }
            return false
        case .text(let p):
            if let g = p.g {
                try groupMessage(item, payload: .text(p), gid: g)
                return false
            }
            if item.from == ctx.me { return false }   // my own key: only a sync carries mine
            try message(item, payload: .text(p))
            return false
        case .media(let p):
            if let g = p.g {
                try groupMessage(item, payload: .media(p), gid: g)
                return false
            }
            if item.from == ctx.me { return false }   // my own key: only a sync carries mine
            try message(item, payload: .media(p))
            return false
        case .contactCard(let p):
            // A contact shared in the chat: a row with no text of its own. The
            // card itself lives in the row's body (the payload), and the screen
            // that draws it is not here yet.
            if let g = p.g {
                try groupMessage(item, payload: .contactCard(p), gid: g)
                return false
            }
            if item.from == ctx.me { return false }
            try message(item, payload: .contactCard(p))
            return false
        case .location(let p):
            if let g = p.g {
                try groupMessage(item, payload: .location(p), gid: g)
                return false
            }
            if item.from == ctx.me { return false }
            try message(item, payload: .location(p))
            return false
        case .timer(let p):
            // The chat's disappearing-messages timer was changed.
            try chatState(peer: p.g ?? item.from, set: [("ttl", .number(Double(p.ttl))),
                                                        ("ttlAt", .number(Double(p.at)))])
            return false
        case .pin(let p):
            // The chat's pinned message was changed (or taken away).
            try chatState(peer: p.g ?? item.from, set: [("pinMsg", p.id.map { .string($0) } ?? .null),
                                                        ("pinMsgAt", .number(Double(p.at)))])
            return false
        case .groupCall(let p):
            // A voice call in a group chat: signalling, not a message (no row,
            // no receipt, no pop-up).
            //
            // The ring has the same limit as a 1:1 call: it rings until it is
            // CALL_RING_MS old, also on an app that was closed and is opened
            // from the "Incoming call" push. The rest of the signalling (the
            // join, the offers, the end) is only fresh: a late one is of no
            // use to anybody.
            let ttl = p.kind == .ring ? Cha7Protocol.callRingMs - Cha7Protocol.callMinRingMs : Cha7Protocol.p2pSignalTtlMs
            let age = max(0, ctx.now - item.at)
            let fresh = age <= ttl && ctx.now - item.ts <= ttl + Cha7Protocol.authSkewMs
            let late = !fresh && p.kind == .ring
            // Only the members of a group of mine: the payload says who it is
            // for, and a group I am not in is none of my business.
            let group = try contact(p.g)
            let members = group?.group?.members ?? []
            if (fresh || late), item.from != ctx.me, group?.group != nil, members.contains(item.from) {
                effects.append(.groupCall(from: item.from, group: p.g, payload: p, age: age, late: late))
            }
            return false
        case .avatar(let p):
            // A profile photo: never a message (no row, no receipt, no
            // pop-up). It is kept on the chat's row, the way the web keeps it
            // on the contact's row.
            try avatar(item, p)
            return false
        case .edit(let p):
            if let g = p.g {
                try groupChange(item, id: p.id, text: p.text, isEdit: true, gid: g)
                return false
            }
            if item.from == ctx.me { return false }   // my own key: only a sync carries mine
            try change(item, id: p.id, text: p.text, isEdit: true)
            return false
        case .delete(let p):
            if let g = p.g {
                try groupChange(item, id: p.id, text: nil, isEdit: false, gid: g)
                return false
            }
            if item.from == ctx.me { return false }   // my own key: only a sync carries mine
            try change(item, id: p.id, text: nil, isEdit: false)
            return false
        case .react(let p):
            if let g = p.g {
                // A group's reaction: one per member and message.
                try groupReact(item.from, gid: g, id: p.id, e: p.e)
                return false
            }
            if item.from == ctx.me { return false }   // my own key: only a sync carries mine
            // Only accepted contacts can react (a stranger's reaction is
            // dropped).
            if try contact(item.from)?.status == .accepted {
                try react(peer: item.from, id: p.id, column: .them, e: p.e)
            }
            return false
        case .hello(let p):
            if item.from == ctx.me { return false }   // my own key: nothing to join
            try hello(item.from, item.id, p)
            return false
        default:
            return false
        }
    }

    /// The marker of a message that was received, and whether it was new.
    ///
    /// `INSERT OR IGNORE` answers both: the rows it changed are zero when the
    /// (sender, id) was already there.
    private func markSeen(_ item: Incoming) throws -> Bool {
        let inserted = try w.run("INSERT OR IGNORE INTO seen (peer, id, at) VALUES (?, ?, ?)",
                                 [.text(item.from), .text(item.id), .real(ctx.now)])
        return inserted > 0
    }

    /// Whether this message id was already received from this sender, without
    /// leaving a marker of its own.
    private func hasSeen(_ item: Incoming) throws -> Bool {
        try w.exists("SELECT 1 FROM seen WHERE peer = ? AND id = ? LIMIT 1",
                     [.text(item.from), .text(item.id)])
    }

    // ---------- the state of a chat that is not a message ----------

    /// The state a chat carries besides its messages: the disappearing timer,
    /// the pinned message, the verified mark, the archived flag, the "marked
    /// unread" dot.
    ///
    /// It lives in the `kv` table, one row per chat: these are facts about the
    /// chat, not about a message, and the messages table has no column for
    /// them yet. The key is the chat's own (`chat:<peer>`), so a group and a
    /// contact do not collide.
    private func chatState(peer: String, set: [(String, JSONValue)]) throws {
        let key = "chat:" + peer
        var pairs: [(key: String, value: JSONValue)] = []
        // A sealed row has an empty `v`: it is read the way the store reads
        // it, through the function that opens it.
        if let stored = try w.scalar("SELECT CASE WHEN sealed IS NULL THEN v ELSE cha7_open('kv', k, sealed) END FROM kv WHERE k = ?", [.text(key)]),
           let text = stored.textValue, let json = JSONValue.tryParse(text) {
            pairs = json.object ?? []
        }
        for (name, value) in set {
            pairs.removeAll { $0.key == name }
            pairs.append((name, value))
        }
        // The row is re-sealed: the trigger that seals it only fires when
        // `sealed` is NULL, and a row that keeps its old ciphertext would
        // keep the old value (and leave the new one in the clear).
        try w.run("INSERT INTO kv (k, v, sealed) VALUES (?, ?, NULL) ON CONFLICT (k) DO UPDATE SET v = excluded.v, sealed = NULL",
                  [.text(key), .text(JSONValue.stringify(.object(pairs)))])
    }

    /// A chat's own row (the kv table's "chat:<peer>"), as fields.
    private func chatStateOf(_ peer: String) throws -> [String: JSONValue] {
        guard let stored = try w.scalar("SELECT v FROM kv WHERE k = ?", [.text("chat:" + peer)]),
              let text = stored.textValue, let json = JSONValue.tryParse(text) else { return [:] }
        var out: [String: JSONValue] = [:]
        for pair in json.object ?? [] { out[pair.key] = pair.value }
        return out
    }

    /// A profile photo: the newest change wins (`at`), never one from this
    /// device's future. It lives on the chat's row (the web keeps it on the
    /// contact's row): it is a fact about the person, not a message.
    ///
    /// Nobody without a row here (or blocked) gets one: the photo of a
    /// stranger is not kept.
    private func avatar(_ item: Incoming, _ p: Payload.AvatarPayload) throws {
        guard let c = try contact(item.from), c.status != .blocked else { return }
        let at = min(Double(p.at), ctx.now)
        let key = "chat:" + item.from
        // An older change that arrives late is ignored.
        if let stored = try w.scalar("SELECT v FROM kv WHERE k = ?", [.text(key)]),
           let text = stored.textValue, let json = JSONValue.tryParse(text),
           let old = json["avAt"]?.numberValue, old >= at { return }
        try chatState(peer: item.from, set: [("avAt", .number(at)), ("avImg", .string(p.img))])
    }

    // ---------- a group ----------

    /// The group chat this device holds, or nil when the chat is not a group.
    ///
    /// A group is a chat like any other: the chat's row, whose `pub` is the
    /// group's id, carries the group (the web keeps the same pair in the
    /// contact record).
    private func groupChat(_ gid: String) throws -> GroupChat? {
        guard let c = try contact(gid), let g = c.group else { return nil }
        return GroupChat(contact: c, group: g)
    }

    /// Is this someone whose group payloads count here? On the list of a group
    /// I am in (someone still waiting counts: writing to the group is a
    /// "yes"). Never for a group I am out of: leaving is final. A block
    /// always wins.
    ///
    /// (`member` in web/src/lib/batch.ts.)
    private func member(_ gid: String, _ from: String) throws -> Bool {
        guard let chat = try groupChat(gid) else { return false }
        guard chat.group.out == nil else { return false }
        guard Groups.listedMembers(chat.group).contains(from) else { return false }
        if try contact(from)?.status == .blocked { return false }
        return true
    }

    /// A group's state: judged, and taken if it may be. The chat's row and
    /// the lines about the group are written.
    ///
    /// (`gstate` in web/src/lib/batch.ts, `applyState` in groups.ts.)
    private func groupState(_ item: Incoming, _ p: Payload.GroupStatePayload) throws {
        let next = p.state
        // A chat that is not a group never becomes one.
        let known = try contact(next.id)
        if let known, known.group == nil { return }
        // Nobody I blocked may put me in a group.
        if item.from != ctx.me, try contact(item.from)?.status == .blocked { return }
        let at = min(item.at, ctx.now)
        var old: GroupChat?
        if let known, let g = known.group {
            old = GroupChat(contact: known, group: g, early: g.early, invite: g.invite,
                            declined: g.declined, via: g.via)
        }
        // Out of it: nothing a state says is taken. A state that adds me
        // again asks first (the web's `gstateOut`).
        if let old, old.group.out != nil {
            try groupStateOut(item, p, old, at)
            return
        }
        let verdict = GroupFlow.judgeGroupState(have: old.map { GroupHeld($0) }, next: next,
                                                via: p.via, me: ctx.me, from: item.from)
        guard case .accepted(let out) = verdict else { return }
        if old == nil, item.from != ctx.me {
            // Into a group only by someone I accepted as a contact: otherwise
            // anyone who knows my key could put me in a group and write to me
            // around the message-request limits.
            guard try contact(item.from)?.status == .accepted else { return }
            // A group that already existed (not its first version): I am
            // asked first. Only a group made with me in it is joined at once.
            if next.ver > 1 {
                try invite(item, p, known, at)
                return
            }
        }
        let before = old?.group.members ?? []
        let update = GroupFlow.applyState(old, next: next, me: ctx.me, now: at,
                                          out: out, names: p.names, pending: p.pending)
        try save(update.chat.contact)
        // The members of the group changed: my inbox has to know who is in it.
        let members = Set(before + next.members).subtracting([ctx.me]).sorted()
        effects.append(.members(pubs: members))
        // The lines about the group itself: one row each, with an id made
        // from the version and the line, so the same state gives the same
        // rows on every device.
        for (i, line) in update.lines.enumerated() {
            let row = GroupFlow.sysRow(gid: next.id, ver: next.ver, tag: String(i), line: line, ts: at)
            try Store.put(w, row)
        }
        try refreshLast(next.id)
    }

    /// A state for a group I am out of (I left, was removed, or was invited
    /// and have not answered). The chat does not change: only the invitation
    /// does.
    ///
    /// (the web's `gstateOut`.)
    private func groupStateOut(_ item: Incoming, _ p: Payload.GroupStatePayload,
                                _ old: GroupChat, _ at: Double) throws {
        let me = ctx.me
        // I cannot own a group I am out of.
        if item.from == me { return }
        let next = p.state
        let inv = old.group.invite
        func judge(_ have: GroupHeld) -> Bool {
            if case .accepted = GroupFlow.judgeGroupState(have: have, next: next, via: p.via,
                                                          me: me, from: item.from) { return true }
            return false
        }
        let onInvite = inv.map {
            judge(GroupHeld(owner: $0.state.owner, ver: $0.state.ver, members: $0.state.members))
        } ?? false
        if !next.members.contains(me) {
            // The invitation is taken back.
            if onInvite { try uninvite(old) }
            return
        }
        // A row that is only an invitation holds nothing else: only that
        // chain counts.
        let onHeld = old.group.out != "invited"
            && judge(GroupHeld(owner: old.group.owner, ver: old.group.ver,
                               members: old.group.members, out: true))
        if !onInvite && !onHeld { return }
        // A state that is not newer than the one I ignored does not ask again.
        if next.ver <= max(old.group.declined ?? 0, inv?.state.ver ?? 0) { return }
        if try contact(item.from)?.status != .accepted { return }
        try invite(item, p, old.contact, at)
    }

    /// Keeps a checked state that adds me as an invitation: on the group's row
    /// if I was in it before, else on a new row that is nothing but the
    /// invitation.
    ///
    /// (the web's `invite`.)
    private func invite(_ item: Incoming, _ p: Payload.GroupStatePayload, _ c: Contact?, _ at: Double) throws {
        let next = p.state
        let invitation = GroupInvite(state: next, by: item.from, at: at,
                                    names: p.names, pending: p.pending)
        let back = c?.group != nil && c?.group?.out != "invited"
        var row: Contact
        if let c, let existing = c.group, back {
            var g = existing
            g.invite = invitation
            row = c
            row.group = g
        } else {
            var g = GroupInfo(id: next.id, name: next.name, members: next.members,
                              owner: next.owner, ver: next.ver, sig: next.sig)
            g.out = "invited"
            g.invite = invitation
            row = c ?? Contact(pub: next.id, name: next.name, status: .accepted, added: at)
            row.name = next.name
            row.group = g
            row.lastTs = at
        }
        try save(row)
        // The app is in the background: a pop-up says who added me, and asks.
        if ctx.hidden, !row.muted {
            let who = Groups.memberName(pub: item.from, alias: nil,
                                         name: try contact(item.from)?.name, group: nil)
            // "added you back": the row was a group I was in before.
            let back = (c?.group?.out != nil && c?.group?.out != "invited") ? " back" : ""
            effects.append(.notify(title: next.name,
                                   body: "\(who) added you\(back). Join?", pub: next.id))
        }
    }

    /// An invitation is gone (taken back, or ignored on another device of
    /// mine). A row that was only the invitation goes with it.
    ///
    /// `declined`: the version that was ignored, so only a later one asks
    /// again.
    ///
    /// (the web's `uninvite`.)
    private func uninvite(_ old: GroupChat, declined: Int? = nil) throws {
        if old.group.out == "invited" {
            // The row was nothing but the invitation: it goes with it.
            try w.run("DELETE FROM contacts WHERE pub = ?", [.text(old.contact.pub)])
            return
        }
        var g = old.group
        g.invite = nil
        if let declined { g.declined = max(g.declined ?? 0, declined) }
        var c = old.contact
        c.group = g
        try save(c)
    }

    /// I left the group: the chat stays, and it is read-only from now on.
    ///
    /// (`gleave` in web/src/lib/batch.ts.)
    private func groupLeave(_ item: Incoming, _ p: Payload.GroupLeavePayload) throws {
        guard let chat = try groupChat(p.g) else { return }
        // Only from a member of it: a stranger cannot empty my group.
        guard try member(p.g, item.from) else { return }
        var g = chat.group
        g.out = "left"
        var c = chat.contact
        c.group = g
        c.lastTs = max(c.lastTs, min(item.at, ctx.now))
        c.lastText = Groups.sysPreview(.leave(who: ctx.me))
        c.lastOut = false
        try save(c)
        // The members of the group changed: my inbox has to know who is in it.
        effects.append(.members(pubs: Set(g.members).subtracting([ctx.me]).sorted()))
    }

    /// A member said yes (or wrote to the group, which says the same): they
    /// are not waiting for an answer any more.
    ///
    /// (`gjoin` in web/src/lib/batch.ts, `memberJoined` in groups.ts.)
    private func groupJoin(_ item: Incoming, _ p: Payload.GroupJoinPayload) throws {
        guard let chat = try groupChat(p.g) else { return }
        let me = ctx.me
        let at = min(item.at, ctx.now)
        if item.from == me {
            // Another device of mine tapped Join: the invitation this device
            // holds is accepted here too.
            guard let done = GroupFlow.acceptInvite(chat, me: me, now: at) else { return }
            try save(done.chat.contact)
            // The members of the group changed: my inbox has to know who is in it.
            let members = Set(done.chat.contact.group?.members ?? []).subtracting([me]).sorted()
            effects.append(.members(pubs: members))
            for line in done.lines {
                let row = GroupFlow.sysRow(gid: p.g, ver: done.chat.contact.group?.ver ?? chat.group.ver,
                                           tag: Groups.joinTag(me), line: line, ts: at)
                try Store.put(w, row)
            }
            return
        }
        if chat.group.out != nil {
            // Out of it: final. Only the waiting invitation learns that
            // someone else who was added has said yes meanwhile: their yes
            // went to everyone on the list once, me included.
            guard let inv = chat.group.invite, let pending = inv.pending,
                  pending.contains(item.from), inv.state.members.contains(item.from) else { return }
            var g = chat.group
            g.invite?.pending = pending.filter { $0 != item.from }
            var c = chat.contact
            c.group = g
            try save(c)
            return
        }
        if try contact(item.from)?.status == .blocked { return }
        // Someone the list does not name yet: remembered, so the state that
        // adds them finds it.
        if !chat.group.members.contains(item.from) {
            let next = GroupFlow.earlyJoin(chat, who: item.from)
            guard next.group.early != chat.group.early else { return }
            var c = next.contact
            c.group = next.group
            try save(c)
            return
        }
        // Someone who already said they left does not come back with a "yes".
        if chat.group.gone?.contains(item.from) == true { return }
        // A member of the group said yes: they are in, and the chat says so.
        let next = GroupFlow.memberJoined(chat, who: item.from)
        guard next.group.pending != chat.group.pending else { return }
        var c = next.contact
        c.group = next.group
        c.lastTs = max(c.lastTs, at)
        let line = Groups.SysLine.join(who: item.from)
        c.lastText = Groups.sysPreview(line)
        c.lastOut = false
        try save(c)
        let row = GroupFlow.sysRow(gid: p.g, ver: next.group.ver, tag: Groups.joinTag(item.from),
                                    line: line, ts: at)
        try Store.put(w, row)
        // The group has a timer and it is mine: the member that just came in
        // has to be told (the web's `gtimer`).
        if next.group.owner == me, (try chatStateOf(p.g)["ttlAt"]?.numberValue ?? 0) > 0 {
            effects.append(.groupTimer(gid: p.g, who: item.from))
        }
    }

    /// The members a payload names with @, when it is a message that can name
    /// them.
    private func mentions(of payload: Payload) -> [String]? {
        switch payload {
        case .text(let p): return p.mentions
        case .media(let p): return p.mentions
        default: return nil
        }
    }

    /// A text, a photo, a file, a shared contact or a shared place in a group
    /// chat, from another member.
    ///
    /// (`groupMessage` in web/src/lib/batch.ts.)
    private func groupMessage(_ item: Incoming, payload: Payload, gid: String) throws {
        // Not a group of mine, or not from one of its members: dropped
        // without a word.
        guard try member(gid, item.from) else { return }
        guard let chat = try groupChat(gid) else { return }
        // An id this chat already has is never written over.
        if try messageRow(peer: gid, id: item.id) != nil { return }
        let viewing = ctx.active == gid && !ctx.hidden
        let arrived = min(item.at, ctx.now)
        var group = chat.group
        // Their "yes" did not get here (or comes later): a message says the
        // same.
        if let pending = group.pending, pending.contains(item.from) {
            group.pending = pending.filter { $0 != item.from }
        }
        // Only the members of the group are named by a mention.
        let mentions = GroupFlow.validMentions(mentions(of: payload), members: group.members)
        guard var row = try build(item: item, payload: payload, arrived: arrived,
                                  viewing: viewing, accepted: true) else { return }
        row.peer = gid
        row.sender = item.from
        if !mentions.isEmpty { row.mentions = mentions }
        // The name they give themselves: shown where they are no contact of mine.
        if let theirName = name(of: payload), !theirName.isEmpty,
           group.name(of: item.from) != theirName {
            var names = group.names ?? []
            names.removeAll { $0.key == item.from }
            names.append((item.from, theirName))
            group.names = names
        }
        // A message that names me counts as a mention of the chat.
        let mine = mentions.contains(ctx.me)
        if mine, !viewing { group.mentions = (group.mentions ?? 0) + 1 }
        var c = chat.contact
        c.group = group
        c.lastTs = max(c.lastTs, arrived)
        c.lastText = BatchPlanner.cut120(groupLine(row, group: group))
        c.lastOut = false
        if !viewing { c.unread += 1 }
        try Store.put(w, row, body: item.payload?.jsonString())
        try save(c)
        // The receipt goes to the sender alone, like in any chat, and it
        // carries the group: the other side then knows whose copy it speaks of.
        effects.append(.receipt(peer: item.from, kind: viewing ? .read : .delivered,
                                 id: item.id, g: gid))
        if let media = row.media, ctx.autoOk(media) {
            effects.append(.fetch(row))
        }
        // A muted group stays quiet, except when the message names me.
        if ctx.hidden, (!c.muted || mine) {
            effects.append(.notify(title: c.displayName,
                                   body: groupLine(row, group: group), pub: gid))
        }
    }

    /// The line of a group chat: who wrote it, and what.
    ///
    /// (`chatLine` in web/src/lib/batch.ts.)
    private func groupLine(_ m: Message, group: GroupInfo) -> String {
        let from = m.sender ?? ""
        let contact = try? contact(from)
        let who = Groups.memberName(pub: from, alias: contact?.alias,
                                     name: contact?.name, group: group)
        return "\(who): \(messagePreview(m))"
    }

    /// Another member's reaction in a group chat (one per member and message;
    /// an empty one takes it back).
    ///
    /// (`groupReact` in web/src/lib/batch.ts.)
    private func groupReact(_ from: String, gid: String, id: String, e: String) throws {
        guard try member(gid, from) else { return }
        guard let cur = try messageRow(peer: gid, id: id), !cur.deleted, cur.sys == nil else { return }
        var reacts = cur.reacts ?? [:]
        if e.isEmpty { reacts.removeValue(forKey: from) } else { reacts[from] = e }
        let json = JSONValue.stringify(.object(reacts.sorted(by: { $0.key < $1.key })
                                                  .map { ($0.key, JSONValue.string($0.value)) }))
        try w.run("UPDATE messages SET reacts = ? WHERE peer = ? AND id = ?",
                  [.optText(reacts.isEmpty ? nil : json), .text(gid), .text(id)])
    }

    /// A receipt from one member of a group: what it says about that
    /// member's copy of a message of mine.
    ///
    /// (`memberReceipt` in groups.ts.)
    private func groupReceipt(peer: String, kind: ReceiptKind, ids: [String],
                               at: Double, gid: String) throws {
        // Out of the group: its receipts are dropped like everything else.
        if let chat = try groupChat(gid), chat.group.out != nil { return }
        for id in ids {
            guard let msg = try messageRow(peer: gid, id: id), msg.out else { continue }
            var mem = msg.mem ?? [:]
            if let next = GroupBatch.memberReceipt(mem, from: peer, kind: kind, at: at) {
                mem = next
            }
            let status = GroupBatch.status(mem, group: try groupChat(gid)?.group)
            let json = JSONValue.stringify(.object(mem.sorted(by: { $0.key < $1.key })
                                                        .map { ($0.key, $0.value.json()) }))
            try w.run("UPDATE messages SET mem = ?, status = ? WHERE peer = ? AND id = ?",
                      [.text(json), .text(status.rawValue), .text(gid), .text(id)])
        }
    }

    /// The other side edited or deleted one of their own messages in a group.
    ///
    /// (`change` in web/src/lib/batch.ts, with the group's chat.)
    private func groupChange(_ item: Incoming, id: String, text: String?,
                              isEdit: Bool, gid: String) throws {
        guard try member(gid, item.from) else { return }
        guard let orig = try messageRow(peer: gid, id: id) else { return }
        // Only their own messages, and only ones that are still there.
        guard !orig.out, !orig.deleted, orig.sender == item.from else { return }
        let age = item.ts - (orig.sts ?? orig.ts)
        let realAge = item.at - orig.ts
        if isEdit {
            let max = Cha7Protocol.editWindowMs + BatchPlanner.windowSlackMs
            if orig.once != nil { return }
            if age > max || realAge > max || ((text ?? "").isEmpty && orig.media == nil) { return }
            try w.run("UPDATE messages SET text = ?, edited = ? WHERE peer = ? AND id = ?",
                      [.text(text ?? ""), .real(ctx.now), .text(gid), .text(id)])
        } else {
            let max = Cha7Protocol.deleteWindowMs + BatchPlanner.windowSlackMs
            if age > max || realAge > max { return }
            try wipe(orig)
        }
        try refreshLast(gid)
    }
    // ---------- a text, a photo, a file ----------

    /// A text, photo, audio or file from someone else.
    private func message(_ item: Incoming, payload: Payload) throws {
        let known = try contact(item.from)
        if known?.status == .blocked { return }
        // An id this chat already has (a message of mine, or an older one of
        // theirs) is never written over.
        if let _ = try messageRow(peer: item.from, id: item.id) { return }
        let theirName = name(of: payload) ?? ""
        var c = known ?? Contact(pub: item.from, name: Names.cleanName(theirName),
                                 status: .request, now: ctx.now)
        // Accepted contacts keep the name you know them by: they can't rename
        // themselves into someone else.
        if c.status == .request { c.name = theirName }
        let viewing = ctx.active == item.from && !ctx.hidden
        let accepted = c.status == .accepted
        // Ordered by arrival time at the SERVER (its queue key; "now" for a
        // live delivery): a sender can't backdate a message into the past, and
        // a device catching up after a while places the waiting messages where
        // they belong among my own (synced) ones, not all at the bottom.
        // No receipts to people you haven't accepted: they don't learn you're
        // active.
        let arrived = min(item.at, ctx.now)
        guard let msg = try build(item: item, payload: payload, arrived: arrived,
                                  viewing: viewing && accepted, accepted: accepted) else {
            // A disappearing message that arrived after its time: nothing is
            // stored or shown (the web's `late`).
            return
        }
        c.lastTs = max(c.lastTs, arrived)
        c.lastText = BatchPlanner.cut120(messagePreview(msg))
        c.lastOut = false
        // Counted on the contact as it is in this transaction: a second run
        // can't count twice.
        if !viewing { c.unread += 1 }
        try Store.put(w, msg, body: item.payload?.jsonString())
        try save(c)
        if accepted {
            effects.append(.receipt(peer: item.from, kind: viewing ? .read : .delivered,
                                 id: item.id, g: nil))
        }
        // Photos, audio and files from contacts download by themselves (if the
        // setting allows); requests wait for a tap.
        if let media = msg.media, accepted, ctx.autoOk(media) {
            effects.append(.fetch(msg))
        }
        if ctx.hidden, !c.muted {
            // Strangers don't get to choose what pops up on your screen.
            effects.append(.notify(title: accepted ? c.displayName : "cha7",
                                   body: accepted ? messagePreview(msg) : "",
                                   pub: item.from))
        }
    }

    /// The row a message becomes.
    private func build(item: Incoming, payload: Payload, arrived: Double,
                       viewing: Bool, accepted: Bool) throws -> Message? {
        switch payload {
        case .text(let p):
            // A disappearing message counts from when it was sent. One that is
            // past its time already (it waited too long on the way) is never
            // shown (the web's `late`).
            let exp = Cha7Expire.expiry(sent: item.ts, ttl: p.ttl, now: ctx.now)
            if let exp, exp <= ctx.now { return nil }
            return Message(peer: item.from, id: item.id, out: false, ts: arrived, sts: item.ts,
                           rcv: ctx.now, status: viewing ? .seen : .received, type: "text",
                           kind: .text, text: p.text, reply: try quote(peer: item.from, p.reply),
                           once: p.once == true ? OnceInfo(st: .closed, k: .text) : nil,
                           fwd: p.fwd == true,
                           ttl: p.ttl, exp: exp)
        case .media(let p):
            let kind = MessageKind(rawValue: p.kind.rawValue)
            let once = p.once == true
                ? OnceInfo(st: .closed, k: OnceInfo.kind(of: kind ?? .text, fname: p.fname))
                : nil
            let exp = Cha7Expire.expiry(sent: item.ts, ttl: p.ttl, now: ctx.now)
            if let exp, exp <= ctx.now { return nil }
            return Message(peer: item.from, id: item.id, out: false, ts: arrived, sts: item.ts,
                           rcv: ctx.now, status: viewing ? .seen : .received, type: "media",
                           kind: kind, text: p.caption ?? "", media: MediaMeta(p),
                           reply: try quote(peer: item.from, p.reply), once: once,
                           fwd: p.fwd == true,
                           ttl: p.ttl, exp: exp)
        case .contactCard(let p):
            // A shared contact: the row has no text of its own, the card IS
            // the message (the web's `contentOf`).
            return Message(peer: item.from, id: item.id, out: false, ts: arrived, sts: item.ts,
                           rcv: ctx.now, status: viewing ? .seen : .received, type: "contact",
                           kind: .text, text: "",
                           card: Payload.CardInfo(pub: p.pub, name: p.cname))
        case .location(let p):
            // A shared place: the same, with the coordinates.
            return Message(peer: item.from, id: item.id, out: false, ts: arrived, sts: item.ts,
                           rcv: ctx.now, status: viewing ? .seen : .received, type: "loc",
                           kind: .text, text: "",
                           loc: Payload.LocInfo(lat: p.lat, lon: p.lon, acc: p.acc))
        default:
            throw BatchError.notAMessage
        }
    }

    /// The name the sender gave themselves.
    private func name(of payload: Payload) -> String? {
        switch payload {
        case .text(let p): return p.name
        case .media(let p): return p.name
        default: return nil
        }
    }

    /// A reply's quote as it is stored.
    ///
    /// If it points to a message this device holds as view once (closed,
    /// opened, expired, or one I sent), the quote is made content-free here,
    /// whatever the sender's app put in it: `once`, no snippet. Decided when
    /// the reply arrives, from the stored row, so it holds for a quoted
    /// message that isn't in the loaded part of the chat too.
    private func quote(peer: String, _ q: Quote?) throws -> Quote? {
        guard let q else { return nil }
        if q.once == true { return q }
        guard let row = try messageRow(peer: peer, id: q.id), row.once != nil else { return q }
        return Quote(id: q.id, author: q.author, kind: q.kind, snippet: "", once: true)
    }

    // ---------- an edit, a delete ----------

    /// The other side edited or deleted one of their own messages.
    private func change(_ item: Incoming, id: String, text: String?, isEdit: Bool) throws {
        let peer = item.from
        guard let c = try contact(peer), c.status != .blocked else { return }
        guard let orig = try messageRow(peer: peer, id: id) else { return }
        // Only their own messages.
        guard !orig.out, !orig.deleted else { return }
        // Only inside the window (by their clock: both stamps are theirs).
        let age = item.ts - (orig.sts ?? orig.ts)
        // Also by times the sender can't set: when the server got the change,
        // after the original arrived here. (A late delivery of both is never
        // refused: the original then arrived late too.) Stops a modified app
        // backdating its stamps.
        let realAge = item.at - orig.ts
        if isEdit {
            let max = Cha7Protocol.editWindowMs + BatchPlanner.windowSlackMs
            // A view-once message is never edited: what was sent is what is
            // shown, once.
            if orig.once != nil { return }
            if age > max || realAge > max || ((text ?? "").isEmpty && orig.media == nil) { return }
            try w.run("UPDATE messages SET text = ?, edited = ? WHERE peer = ? AND id = ?",
                      [.text(text ?? ""), .real(ctx.now), .text(peer), .text(id)])
        } else {
            let max = Cha7Protocol.deleteWindowMs + BatchPlanner.windowSlackMs
            if age > max || realAge > max { return }
            try wipe(orig)
        }
        try refreshLast(peer)
    }

    /// Turns a message into a "deleted" placeholder and drops its file.
    private func wipe(_ m: Message) throws {
        if let media = m.media {
            effects.append(.deleteFile(id: media.id))
            if !m.out && !media.have {
                effects.append(.frame(.blobdone(id: media.storedId)))
            }
        }
        // Reactions go with the message: a pill on a placeholder couldn't be
        // taken back. So does everything else that pointed at the content.
        try w.run("""
            UPDATE messages SET deleted = 1, text = '', media = NULL, have = 0, reply = NULL,
                                once = NULL, edited = NULL, react_me = NULL, react_them = NULL
            WHERE peer = ? AND id = ?
            """, [.text(m.peer), .text(m.id)])
    }

    /// A view-once message is done with on this device (opened on another
    /// device of mine): its content goes, the row stays as "Opened".
    private func consume(_ m: Message) throws {
        if let media = m.media {
            effects.append(.deleteFile(id: media.id))
            // Never loaded here: this device won't ask for it any more.
            if !media.have { effects.append(.frame(.blobdone(id: media.storedId))) }
        }
        let k = m.once?.k ?? OnceInfo.kind(of: m.kind ?? .text, fname: m.media?.fname)
        let once = OnceInfo(st: .opened, k: k, at: ctx.now)
        try w.run("UPDATE messages SET text = '', media = NULL, have = 0, edited = NULL, once = ? WHERE peer = ? AND id = ?",
                  [.text(JSONValue.stringify(once.json())), .text(m.peer), .text(m.id)])
    }

    /// Recomputes the chat-list preview from the newest message.
    ///
    /// One row and one statement, where the web client walks every row it
    /// holds for that chat. The newest row is the one the index points at.
    private func refreshLast(_ peer: String) throws {
        guard try contact(peer) != nil else { return }
        guard let last = try newestRow(peer: peer) else {
            try w.run("UPDATE contacts SET last_text = '', last_out = 0 WHERE pub = ?", [.text(peer)])
            return
        }
        try w.run("UPDATE contacts SET last_text = ?, last_out = ? WHERE pub = ?",
                  [.text(BatchPlanner.cut120(messagePreview(last))), .integer(last.out ? 1 : 0), .text(peer)])
    }

    // ---------- a reaction ----------

    /// Which side of the conversation a reaction is.
    enum ReactColumn {
        case me, them
    }

    private func react(peer: String, id: String, column: ReactColumn, e: String) throws {
        guard let cur = try messageRow(peer: peer, id: id), !cur.deleted else { return }
        let sql = column == .me
            ? "UPDATE messages SET react_me = ? WHERE peer = ? AND id = ?"
            : "UPDATE messages SET react_them = ? WHERE peer = ? AND id = ?"
        try w.run(sql, [.optText(e.isEmpty ? nil : e), .text(peer), .text(id)])
    }

    // ---------- a receipt ----------

    /// Ticks for my own messages: only ever forward (delivered, then read).
    private func receipt(peer: String, kind: ReceiptKind, ids: [String], at: Double) throws {
        for id in ids {
            guard let msg = try messageRow(peer: peer, id: id), msg.out else { continue }
            // "Opened" is only ever said of a view-once message of mine.
            if kind == .opened {
                guard msg.once?.st == .out, msg.once?.at == nil else { continue }
                var once = msg.once!
                once.at = at
                // Opened means it arrived; whether it shows as "read" stays
                // with the read receipt.
                let status = (msg.status.rank ?? 0) >= (MessageStatus.delivered.rank ?? 0)
                    ? msg.status : .delivered
                // It arrived, so the time is noted (the web's `receiptTimes`).
                let rc = Receipts.times(msg.rc, kind: .delivered, at: at)
                try w.run("UPDATE messages SET once = ?, status = ?, rc = ? WHERE peer = ? AND id = ?",
                          [.text(JSONValue.stringify(once.json())), .text(status.rawValue),
                           .optText(JSONValue.stringify(rc.json())),
                           .text(peer), .text(id)])
                continue
            }
            // A receipt only ever moves a message forward.
            guard let want = MessageStatus(rawValue: kind.rawValue)?.rank,
                  let have = msg.status.rank, have < want else { continue }
            // The time is kept with it: the ticks say "Read 21:07".
            let rc = Receipts.times(msg.rc, kind: kind, at: at)
            try w.run("UPDATE messages SET status = ?, rc = ? WHERE peer = ? AND id = ?",
                      [.text(kind.rawValue), .optText(JSONValue.stringify(rc.json())),
                       .text(peer), .text(id)])
        }
    }

    // ---------- a hello ----------

    /// Someone joined with one of my invites: add them as a contact. Only a
    /// proof from an invite this device created counts; anything else is
    /// dropped silently (a stranger can't use "hello" to skip the request
    /// list).
    private func hello(_ from: String, _ id: String, _ p: Payload.HelloPayload) throws {
        let now = ctx.now
        // The invites this device created: a token and when it stops working.
        let stored = try w.scalar("SELECT CASE WHEN sealed IS NULL THEN v ELSE cha7_open('kv', k, sealed) END FROM kv WHERE k = ?", [.text(ctx.invitesKey)])
        guard let text = stored?.textValue, let json = JSONValue.tryParse(text),
              let expiry = json[p.inv]?.numberValue, expiry > now else { return }
        let left = JSONValue.object((json.object ?? []).filter { $0.key != p.inv })
        try w.run("INSERT INTO kv (k, v, sealed) VALUES (?, ?, NULL) ON CONFLICT (k) DO UPDATE SET v = excluded.v, sealed = NULL",
                  [.text(ctx.invitesKey), .text(JSONValue.stringify(left))])
        let existing = try contact(from)
        if existing?.status == .blocked { return }
        // An id this chat already has (a message of mine, or an older one of
        // theirs) is never written over.
        if let _ = try messageRow(peer: from, id: id) { return }
        var c = existing ?? Contact(pub: from, name: Names.cleanName(p.name),
                                    status: .accepted, now: now)
        if c.status == .request || c.name.isEmpty { c.name = p.name }
        c.status = .accepted
        c.lastTs = max(c.lastTs, now)
        c.lastText = "Joined with your invite"
        c.lastOut = false
        try save(c)
        effects.append(.frame(.contact(pub: from, state: .accepted)))
        effects.append(.syncContact(pub: from))
        if ctx.hidden, !c.muted {
            effects.append(.notify(title: c.displayName, body: "Joined with your invite", pub: from))
        }
    }

    // ---------- what I did on another device ----------

    /// Something I did on another device of mine.
    private func sync(_ p: Payload.SyncPayload) throws {
        switch p {
        case .msg(let peer, let msg):
            try syncMessage(peer: peer, msg: msg)
        case .edit(let peer, let id, let text):
            try syncEdit(peer: peer, id: id, text: text)
        case .delete(let peer, let id):
            try syncDelete(peer: peer, id: id)
        case .react(let peer, let id, let e):
            try react(peer: peer, id: id, column: .me, e: e)
        case .read(let peer):
            try syncRead(peer: peer)
        case .contact(let peer, let status, let name, let alias):
            try syncContact(peer: peer, status: status, name: name, alias: alias)
        case .remove(let peer):
            try syncRemove(peer: peer)
        case .want(let peer, let id):
            effects.append(.share(peer: peer, id: id))
        case .ready(let peer, let id):
            if let m = try messageRow(peer: peer, id: id), let media = m.media,
               !media.have, !m.deleted {
                effects.append(.fetch(m))
            }
        case .opened(let peer, let id):
            if let m = try messageRow(peer: peer, id: id), !m.out, !m.deleted,
               m.once?.st == .closed {
                try consume(m)
            }
        case .timer(let peer, let ttl, let at):
            // The disappearing-messages timer of this chat.
            try chatState(peer: peer, set: [("ttl", .number(Double(ttl))), ("ttlAt", .number(Double(at)))])
        case .verify(let peer, let on):
            // The safety number of this contact was marked verified (or not),
            // on another device of mine. It is the contact's row that says
            // so, the web's way (batch.ts:1131).
            guard var c = try contact(peer), c.verified != on else { return }
            c.verified = on
            try save(c)
        case .chat(let peer, let pin, let arch):
            // This chat was pinned, unpinned, archived or unarchived.
            var set: [(String, JSONValue)] = []
            set.append(("pinned", .bool(pin)))
            set.append(("archived", .bool(arch)))
            try chatState(peer: peer, set: set)
            // And the chat's own row, which is where the list reads the
            // pin and the archive from (the web keeps both on the contact).
            if var c = try contact(peer) {
                c.pinned = pin
                c.archived = arch
                try save(c)
            }
        case .unread(let peer):
            // This chat was marked unread (a dot in the chat list until it is
            // opened again).
            try chatState(peer: peer, set: [("marked", .bool(true))])
        case .pinMessage(let peer, let id, let at):
            // The pinned message of this chat.
            try chatState(peer: peer, set: [("pinMsg", id.map { .string($0) } ?? .null),
                                             ("pinMsgAt", .number(Double(at)))])
        case .groupIgnore(let peer, let ver):
            // Another device of mine ignored the invitation: it goes here too
            // (unless a newer one came since).
            guard let c = try contact(peer), let g = c.group, g.out != nil,
                  let inv = g.invite, inv.state.ver <= ver else { break }
            try uninvite(GroupChat(contact: c, group: g, invite: inv, declined: g.declined),
                         declined: ver)
        case .devName(let peer, let dev, let name, let auto, let at):
            // The name of one of my devices, as another device of mine says
            // it. It is filed under my own key: a sync that names another
            // account is none of this one's business (the web's `batch.ts`).
            guard peer == ctx.me else { return }
            try syncDeviceName(dev: dev, name: name, auto: auto, at: at)
        }
    }

    /// The name of one of my devices, as another device of mine says it: it
    /// goes into the names this device keeps (the kv row), and the newest
    /// change wins. An older one changes nothing.
    ///
    /// A name is not a message: no row, no receipt, no pop-up.
    private func syncDeviceName(dev: String, name: String, auto: Bool, at: Int) throws {
        let key = Cha7DeviceNames.namesKey
        var names: DeviceNames = [:]
        // The row is sealed when the lock is on, and then its `v` is empty:
        // the row is read the way the store reads it (`cha7_open`).
        if let stored = try w.scalar("SELECT CASE WHEN sealed IS NULL THEN v ELSE cha7_open('kv', k, sealed) END FROM kv WHERE k = ?", [.text(key)]),
           let text = stored.textValue, let json = JSONValue.tryParse(text) {
            names = Cha7DeviceNames.cleanAll(json)
        }
        let change = DeviceNameChange(dev: dev, name: name, auto: auto, at: Double(at))
        guard let next = Cha7DeviceNames.apply(names, change, now: ctx.now) else { return }
        try w.run("INSERT INTO kv (k, v, sealed) VALUES (?, ?, NULL) ON CONFLICT (k) DO UPDATE SET v = excluded.v, sealed = NULL",
                  [.text(key), .text(JSONValue.stringify(Cha7DeviceNames.encode(next)))])
    }

    /// My own message, sent from another device of mine.
    private func syncMessage(peer: String, msg: Payload.SyncPayload.SyncMessage) throws {
        if let existing = try messageRow(peer: peer, id: msg.id) {
            // My own copy: tell my inbox this device has the file.
            if let media = existing.media, media.have {
                effects.append(.frame(.blobdone(id: media.storedId)))
            }
            return
        }
        let c = (try contact(peer)) ?? Contact(pub: peer, name: "", status: .accepted, now: ctx.now)
        // Its clock may run ahead of mine: never place it in my future.
        let ts = min(Double(msg.ts), ctx.now)
        let kind = MessageKind(rawValue: msg.kind.rawValue)
        var media: MediaMeta?
        if let m = msg.media {
            media = MediaMeta(id: m.blob.id, key: m.blob.key, nb: m.blob.nb, n: m.blob.n,
                              size: m.blob.size, at: m.blob.at, src: m.blob.src, kind: m.kind, mime: m.mime,
                              w: m.w, h: m.h, dur: m.dur, thumb: m.thumb, fname: m.fname,
                              have: false, uploaded: true)
        }
        let row = Message(peer: peer, id: msg.id, out: true, ts: ts, status: .sent,
                          type: kind == .text ? "text" : "media", kind: kind, text: msg.text,
                          media: media, reply: msg.reply,
                          once: msg.once.map { OnceInfo(st: .out, k: $0) },
                          fwd: msg.fwd == true)
        // Its file lies in my own inbox for the group's readers: this device
        // will never fetch it.
        if let blob = msg.blob { effects.append(.frame(.blobdone(id: blob))) }
        try Store.put(w, row)
        var next = c
        next.lastTs = max(next.lastTs, row.ts)
        next.lastText = BatchPlanner.cut120(messagePreview(row))
        next.lastOut = true
        try save(next)
        if let m = row.media, ctx.autoOk(m) { effects.append(.fetch(row)) }
    }

    /// My own message, edited on another device.
    private func syncEdit(peer: String, id: String, text: String) throws {
        guard let orig = try messageRow(peer: peer, id: id), orig.out else { return }
        // A view-once message is never edited.
        if orig.once != nil { return }
        try w.run("UPDATE messages SET text = ?, edited = ? WHERE peer = ? AND id = ?",
                  [.text(text), .real(ctx.now), .text(peer), .text(id)])
        try refreshLast(peer)
    }

    /// My own message, deleted on another device.
    private func syncDelete(peer: String, id: String) throws {
        guard let orig = try messageRow(peer: peer, id: id), orig.out else { return }
        try wipe(orig)
        try refreshLast(peer)
    }

    /// The chat was read on another device.
    private func syncRead(peer: String) throws {
        if let c = try contact(peer), c.unread > 0 {
            try w.run("UPDATE contacts SET unread = 0 WHERE pub = ?", [.text(peer)])
        }
        // The dot of a chat marked as unread goes with it (the web's `read`
        // sync clears the mark too).
        try chatState(peer: peer, set: [("marked", .bool(false))])
        // One statement for the whole chat, where the web client walks every
        // row of it and rewrites each one.
        try w.run("UPDATE messages SET status = 'seen' WHERE peer = ? AND out = 0 AND status = 'received'",
                  [.text(peer)])
    }

    /// A contact was accepted or blocked on another device.
    private func syncContact(peer: String, status: Payload.SyncPayload.Status,
                             name: String, alias: String) throws {
        let c = (try contact(peer)) ?? Contact(pub: peer, name: "", status: .accepted, now: ctx.now)
        var next = c
        next.status = status == .blocked ? .blocked : .accepted
        if next.name.isEmpty { next.name = name }
        next.alias = alias
        try save(next)
        // Tell the server too (idempotent): the device that made the change
        // may have been offline.
        effects.append(.frame(.contact(pub: peer, state: status == .blocked ? .blocked : .accepted)))
    }

    /// Another device of mine removed this chat: its rows go, and the contact
    /// unless it is blocked.
    private func syncRemove(peer: String) throws {
        let rows = try w.rows("SELECT media FROM messages WHERE peer = ? AND media IS NOT NULL",
                              [.text(peer)])
        for row in rows {
            if let text = row.first?.textValue, let json = JSONValue.tryParse(text),
               let media = MediaMeta.parse(json) {
                effects.append(.deleteFile(id: media.id))
            }
        }
        try w.run("DELETE FROM messages WHERE peer = ?", [.text(peer)])
        if let c = try contact(peer), c.status != .blocked {
            try w.run("DELETE FROM contacts WHERE pub = ?", [.text(peer)])
        }
    }

    // ---------- reading and writing ----------

    /// A contact, as it is now.
    func contact(_ pub: String) throws -> Contact? {
        var out: Contact?
        try w.query("SELECT \(Store.contactColumns) FROM contacts WHERE pub = ?", [.text(pub)]) {
            out = Store.contact($0)
        }
        return out
    }

    /// A message row, as it is now.
    func messageRow(peer: String, id: String) throws -> Message? {
        var out: Message?
        try w.query("SELECT \(Store.columns) FROM messages WHERE peer = ? AND id = ?",
                    [.text(peer), .text(id)]) { out = Store.row($0) }
        return out
    }

    /// The newest row of a chat: the one the index points at.
    func newestRow(peer: String) throws -> Message? {
        var out: Message?
        try w.query("SELECT \(Store.columns) FROM messages WHERE peer = ? ORDER BY ts DESC, id DESC LIMIT 1",
                    [.text(peer)]) { out = Store.row($0) }
        return out
    }

    /// A contact, written whole (the web's `put`).
    private func save(_ c: Contact) throws {
        try w.run(Store.putContact, Store.params(c))
    }
}

// MARK: - The rules that are not about the database

/// The one-line summary of a message: what the chat list, a notification and
/// a quote show (`preview`, batch.ts:66).
///
/// The formatting markers are out (`plainText`): the web client stores this
/// text, and a native client that left the markers in would write a different
/// preview for the same chat.
public func messagePreview(_ m: Message) -> String {
    if m.deleted { return "Message deleted" }
    // View once: never its text, its caption or a file's name.
    if m.once != nil { return BatchPlanner.oncePreview }
    switch m.kind {
    case .image:
        return m.text.isEmpty ? "Photo" : "Photo: " + plainText(m.text)
    case .audio:
        return m.media?.fname.map { "Audio: \($0)" } ?? "Voice message"
    case .video:
        return m.text.isEmpty ? "Video" : "Video: " + plainText(m.text)
    case .file:
        return m.media?.fname.map { "File: \($0)" } ?? "File"
    case .text:
        // A checklist: how far it is, and what it is ("✓ 3/5 · Packing list").
        if let todo = taskSummary(m.text) {
            let tail = todo.first.isEmpty ? "" : " · \(todo.first)"
            return "\(BOX_DONE) \(todo.done)/\(todo.total)\(tail)"
        }
        return plainText(m.text)
    case nil:
        return ""
    }
}

public extension BatchPlanner {
    /// What the chat list, a notification, a reply quote and an export say
    /// instead of the content of a view-once message (the web's
    /// `ONCE_PREVIEW`).
    static let oncePreview = "View once message"

    /// `slice(0, 120)` in UTF-16 units, like the web's: a preview is cut at
    /// 120 characters, and JavaScript counts code units.
    static func cut120(_ s: String) -> String {
        let ns = s as NSString
        return ns.length <= 120 ? s : ns.substring(to: 120)
    }
}

/// What the planner could not do.
public enum BatchError: Error, Equatable {
    case notAMessage
}

// MARK: - The unknown messages that wait

/// The ids of the unknown messages of each sender that are waiting on the
/// server (the web's `unknownIds`).
///
/// It is not in the database: the web keeps it in memory too, because it is a
/// property of this session's inbox, not of the chat.
public final class UnknownIds: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [String: Set<String>] = [:]

    public init() {}

    /// Whether this message of an unknown type may wait on the server: only
    /// for a few days, and only twenty per sender.
    public func allows(_ from: String, _ id: String, at: Double, now: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if now - at > BatchPlanner.unknownWaitMs { return false }
        var set = ids[from] ?? []
        if !set.contains(id) && set.count >= BatchPlanner.maxUnknownPerSender { return false }
        set.insert(id)
        ids[from] = set
        return true
    }
}
