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
    case receipt(peer: String, kind: MessageStatus, id: String)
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
    /// A P2P chat or a call is being set up. `age`: how long ago the server
    /// took it, ms. `late`: too old to act on, passed on only so a call that
    /// rang while this device was away shows as missed.
    case p2p(from: String, payload: Payload.P2pPayload, age: Double, late: Bool)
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
            try receipt(peer: item.from, kind: p.kind, ids: p.ids, at: min(item.at, ctx.now))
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
        case .groupState, .groupLeave, .groupJoin:
            // A group: the group port is not here yet, so the payload is
            // acknowledged and dropped.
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
            if p.g != nil { return false }        // a group: not here yet
            if item.from == ctx.me { return false }   // my own key: only a sync carries mine
            try message(item, payload: .text(p))
            return false
        case .media(let p):
            if p.g != nil { return false }        // a group: not here yet
            if item.from == ctx.me { return false }   // my own key: only a sync carries mine
            try message(item, payload: .media(p))
            return false
        case .contactCard(let p):
            // A contact shared in the chat: a row with no text of its own. The
            // card itself lives in the row's body (the payload), and the screen
            // that draws it is not here yet.
            if p.g != nil { return false }
            if item.from == ctx.me { return false }
            try message(item, payload: .contactCard(p))
            return false
        case .location(let p):
            if p.g != nil { return false }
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
        case .groupCall:
            // A voice call in a group chat: signalling, not a message (no row,
            // no receipt, no pop-up). The group port is not here yet, so it is
            // acknowledged and dropped.
            return false
        case .avatar(let p):
            // A profile photo: never a message (no row, no receipt, no
            // pop-up). It is kept on the chat's row, the way the web keeps it
            // on the contact's row.
            try avatar(item, p)
            return false
        case .edit(let p):
            if p.g != nil { return false }
            if item.from == ctx.me { return false }   // my own key: only a sync carries mine
            try change(item, id: p.id, text: p.text, isEdit: true)
            return false
        case .delete(let p):
            if p.g != nil { return false }
            if item.from == ctx.me { return false }   // my own key: only a sync carries mine
            try change(item, id: p.id, text: nil, isEdit: false)
            return false
        case .react(let p):
            if p.g != nil { return false }        // a group's reactions: not here yet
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
        if let stored = try w.scalar("SELECT v FROM kv WHERE k = ?", [.text(key)]),
           let text = stored.textValue, let json = JSONValue.tryParse(text) {
            pairs = json.object ?? []
        }
        for (name, value) in set {
            pairs.removeAll { $0.key == name }
            pairs.append((name, value))
        }
        try w.run("INSERT INTO kv (k, v) VALUES (?, ?) ON CONFLICT (k) DO UPDATE SET v = excluded.v",
                  [.text(key), .text(JSONValue.stringify(.object(pairs)))])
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
            effects.append(.receipt(peer: item.from, kind: viewing ? .read : .delivered, id: item.id))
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
                try w.run("UPDATE messages SET once = ?, status = ? WHERE peer = ? AND id = ?",
                          [.text(JSONValue.stringify(once.json())), .text(status.rawValue),
                           .text(peer), .text(id)])
                continue
            }
            // A receipt only ever moves a message forward.
            guard let want = MessageStatus(rawValue: kind.rawValue)?.rank,
                  let have = msg.status.rank, have < want else { continue }
            try w.run("UPDATE messages SET status = ? WHERE peer = ? AND id = ?",
                      [.text(kind.rawValue), .text(peer), .text(id)])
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
        let stored = try w.scalar("SELECT v FROM kv WHERE k = ?", [.text(ctx.invitesKey)])
        guard let text = stored?.textValue, let json = JSONValue.tryParse(text),
              let expiry = json[p.inv]?.numberValue, expiry > now else { return }
        let left = JSONValue.object((json.object ?? []).filter { $0.key != p.inv })
        try w.run("INSERT INTO kv (k, v) VALUES (?, ?) ON CONFLICT (k) DO UPDATE SET v = excluded.v",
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
        case .groupIgnore:
            // A group: the group port is not here yet.
            break
        }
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
