// The rows the app keeps: the web client's `db.ts` types — Message, Contact,
// MediaMeta, OnceInfo — field for field, with the unit each one carries.
//
// They are here as types with named fields, and in SQLite as named columns,
// instead of one JSON blob per row, for one reason: the chat list sorts,
// filters and counts, and the browser cannot do any of that in its database.
// The web client loads every contact and every message of a chat into a Map on
// every frame (`db.ts:643`) and sorts in JS. A Mac app asks for the page it is
// going to draw. That is only possible if the fields are columns, so this file
// is the difference between the port and a copy.
//
// A message has three clocks and the difference between them is a rule, not a
// detail (`db.ts:175-184`):
//
//   ts    where the message sits in the chat: min(the server's stamp for it,
//       this device's clock when it landed). A sender cannot backdate a message
//       into the past, and a device catching up places what waited for it
//       where it belongs, not all at the bottom.
//   sts   the sender's own clock — a claim. Never sorted on, never trusted; it
//       is what the edit and delete windows are measured against.
//   rcv   this device's clock at the moment of arrival.
//
// The nested fields (media, reply, once) are stored as the port's own JSON, in
// the web client's key order: what this app writes, the web client's importer
// can read, and the reverse.

import Foundation

// MARK: - The small unions

/// Where a message stands (`MessageStatus`, db.ts:117).
public enum MessageStatus: String, Sendable, Equatable, CaseIterable {
    /// On this device, not on the server yet.
    case sending
    /// On the server.
    case sent
    /// The recipient's device took it off the server (its `delivered` receipt).
    case delivered
    /// Someone read it (their `read` receipt).
    case read
    /// It did not go, and will not go by itself.
    case failed
    /// Mine, of someone else's: it is here and I have not looked at it.
    case received
    /// Mine, of someone else's: I have looked at it.
    case seen

    /// `RANK` (batch.ts:58): how far a message has come, and the rule that a
    /// receipt only ever moves it forward. `sending` and `failed` share a floor,
    /// so any receipt lifts them. `received` and `seen` are the other side of
    /// the conversation and are not on this ladder at all.
    public var rank: Int? {
        switch self {
        case .sending, .failed: return 0
        case .sent: return 1
        case .delivered: return 2
        case .read: return 3
        case .received, .seen: return nil
        }
    }
}

/// What a bubble is (`Message['kind']`, db.ts:156). It is the same text-or-media
/// union the payload validators use, so a stored row and what arrived on the
/// wire cannot disagree about what a message is.
public typealias MessageKind = Payload.MediaOrTextKind

/// A contact's state (`ContactStatus`, db.ts:11).
public enum ContactStatus: String, Sendable, Equatable, CaseIterable {
    case accepted
    case blocked
    /// Someone I have not answered yet. They count towards the badge, but a
    /// message of theirs cannot rename someone I already know.
    case request
}

/// A view-once message's state (`OnceInfo.st`, db.ts:78).
public enum OnceStatus: String, Sendable, Equatable, CaseIterable {
    /// Here, closed, not opened yet.
    case closed
    /// Opened here; its content is gone from the row (`onceScrub`).
    case opened
    /// `closed` for longer than ONCE_TTL_MS (14 days), so it will not be opened.
    case expired
    /// The web spells it `none`, which in Swift would read as "this message has
    /// no view-once information". Same string in the column; only a backup or a
    /// shared link writes it (once.ts's `carryOnce`).
    case noOnce = "none"
    /// Mine, and every copy of it has left its recipient's hands.
    case out
}

// MARK: - The nested fields

/// A message's file, as the app keeps it (`MediaMeta`, db.ts:119): the blob's
/// own fields — what to fetch, and with what key — plus what a screen needs
/// before it fetches, and the flags that say where the bytes are.
///
/// The web client keeps the decrypted bytes in a `media` object store. Here
/// they are a file on disk (stage 2's plan), and `have` is the column that says
/// so — the one field promoted out of the JSON, because the download queue's
/// question ("which messages have a file and do not have it yet?") is a query,
/// and a query wants a column.
public struct MediaMeta: Sendable, Equatable {
    /// Blob id: what to fetch.
    public var id: String
    /// XChaCha20-Poly1305 key, 32 bytes base64url. It travels in the message,
    /// which is what makes the server unable to read it.
    public var key: String
    /// 16-byte nonce prefix, base64url; chunk i uses prefix || u64be(i).
    public var nb: String
    /// How many chunks.
    public var n: Int
    /// Plaintext size, in bytes.
    public var size: Int
    /// Whose inbox holds the chunks, when it isn't the recipient's (group media).
    public var at: String?
    /// The id the chunks are stored under, when it isn't `id`: a file forwarded
    /// to several chats is uploaded once, and each of my own rows keeps an id
    /// of its own for the copy on the device.
    public var src: String?
    /// Who may read a file that lives in MY inbox (the web's `rd`): the
    /// people of every chat a forwarded file went to.
    ///
    /// It never leaves this device: it is not in the payload anybody else
    /// reads, and it is dropped from the row as soon as the file is uploaded.
    public var rd: [String]?

    public var kind: MediaKind
    /// Always application/octet-stream for a file.
    public var mime: String
    /// Image size, in px.
    public var w: Double?
    public var h: Double?
    /// Audio length in SECONDS — not ms, unlike every other time here.
    public var dur: Double?
    /// Tiny JPEG preview, base64url (images only).
    public var thumb: String?
    /// A file's name (cleaned); a label for an audio file. Its absence is what
    /// makes an audio message a recorded voice note.
    public var fname: String?
    /// A recorded voice note's waveform (48 bars, the web's `wave`).
    public var wave: String?

    /// The decrypted file is on this device.
    public var have: Bool
    /// Mine: every chunk is uploaded to the recipient.
    public var uploaded: Bool?
    /// Theirs: the download failed, with this reason.
    public var error: String?
    /// Not here and gone from the server: when I asked my other devices to send
    /// it again (epoch ms).
    public var asked: Double?
    /// I removed the file from this device ("Clean up" in the chat's media):
    /// the message stays, the file is gone here (the web's `removed`).
    ///
    /// It is what tells "removed from this device" from "not downloaded yet":
    /// both are a file that is not here, and only one of them was taken away
    /// on purpose.
    public var removed: Bool?

    public init(id: String, key: String, nb: String, n: Int, size: Int, at: String? = nil, src: String? = nil,
                rd: [String]? = nil,
                kind: MediaKind, mime: String, w: Double? = nil, h: Double? = nil, dur: Double? = nil,
                thumb: String? = nil, fname: String? = nil, wave: String? = nil,
                have: Bool = false, uploaded: Bool? = nil,
                error: String? = nil, asked: Double? = nil, removed: Bool? = nil) {
        self.id = id; self.key = key; self.nb = nb; self.n = n; self.size = size; self.at = at; self.src = src
        self.rd = rd
        self.kind = kind; self.mime = mime; self.w = w; self.h = h; self.dur = dur
        self.thumb = thumb; self.fname = fname; self.wave = wave
        self.have = have; self.uploaded = uploaded
        self.error = error; self.asked = asked; self.removed = removed
    }

    /// `metaFrom` (batch.ts:81): what a media payload becomes when it is stored.
    /// `have: false`, always — the true arrives later, from the download.
    public init(_ p: Payload.MediaPayload, have: Bool = false) {
        self.init(id: p.blob.id, key: p.blob.key, nb: p.blob.nb, n: p.blob.n, size: p.blob.size,
                  at: p.blob.at, src: p.blob.src, kind: p.kind, mime: p.mime, w: p.w, h: p.h, dur: p.dur,
                  thumb: p.thumb, fname: p.fname, wave: p.wave, have: have)
    }

    /// The same fields as a blob, for the code that fetches chunks and does not
    /// care what the file is.
    public var blob: BlobRef { BlobRef(id: id, key: key, nb: nb, n: n, size: size, at: at, src: src) }

    /// The blob as the OTHER side sees it (the web's `payloadFor`): the id
    /// the chunks are stored under, and no `src` at all.
    ///
    /// `src` is this device's own bookkeeping — the id of the shared upload
    /// behind this row — and it travels only in the copy of the message that
    /// goes to my own other devices. Everybody else gets the stored id.
    public var wireBlob: BlobRef { BlobRef(id: storedId, key: key, nb: nb, n: n, size: size, at: at) }

    /// The id the chunks are stored under on the server: the shared upload's
    /// id when there is one, else this row's own.
    public var storedId: String { src ?? id }

    func json() -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("id", .string(id)), ("key", .string(key)), ("nb", .string(nb)),
            ("n", .number(Double(n))), ("size", .number(Double(size))),
        ]
        if let at { kv.append(("at", .string(at))) }
        if let src { kv.append(("src", .string(src))) }
        if let rd, !rd.isEmpty { kv.append(("rd", .array(rd.map { .string($0) }))) }
        kv.append(("kind", .string(kind.rawValue)))
        kv.append(("mime", .string(mime)))
        kv.append(("have", .bool(have)))
        if let w { kv.append(("w", .number(w))) }
        if let h { kv.append(("h", .number(h))) }
        if let dur { kv.append(("dur", .number(dur))) }
        if let thumb { kv.append(("thumb", .string(thumb))) }
        if let fname { kv.append(("fname", .string(fname))) }
        if let wave { kv.append(("wave", .string(wave))) }
        if uploaded == true { kv.append(("uploaded", .bool(true))) }
        if let error { kv.append(("error", .string(error))) }
        if let asked { kv.append(("asked", .number(asked))) }
        if removed == true { kv.append(("removed", .bool(true))) }
        return .object(kv)
    }

    /// nil when the JSON is not a media record. A row does not become unreadable
    /// because of it: the message is still there, only its file is a mystery.
    static func parse(_ v: JSONValue) -> MediaMeta? {
        guard let id = v["id"]?.stringValue, let key = v["key"]?.stringValue, let nb = v["nb"]?.stringValue,
              let n = v["n"]?.intValue, let size = v["size"]?.intValue,
              let kindRaw = v["kind"]?.stringValue, let kind = MediaKind(rawValue: kindRaw),
              let mime = v["mime"]?.stringValue
        else { return nil }
        return MediaMeta(
            id: id, key: key, nb: nb, n: Int(n), size: Int(size), at: v["at"]?.stringValue, src: v["src"]?.stringValue,
            rd: v["rd"]?.arrayValue?.compactMap { $0.stringValue },
            kind: kind, mime: mime, w: v["w"]?.numberValue, h: v["h"]?.numberValue,
            dur: v["dur"]?.numberValue, thumb: v["thumb"]?.stringValue, fname: v["fname"]?.stringValue,
            wave: v["wave"]?.stringValue,
            have: v["have"]?.boolValue ?? false, uploaded: v["uploaded"]?.boolValue,
            error: v["error"]?.stringValue, asked: v["asked"]?.numberValue,
            removed: v["removed"]?.boolValue
        )
    }
}

/// Why a file is not on this device — the states the web's media view draws,
/// in the order it tries them (`MediaView.svelte:128-290`).
///
/// The words themselves belong to the screen: this is only the rule that says
/// which one of them a row is in, so that the rule can be tested and the
/// screen can draw it.
public enum MediaFileState: Sendable, Equatable {
    /// The download failed, with this reason (the web's `media.error`).
    case error(String)
    /// I asked my other devices for it and one that has it has not answered
    /// yet (the web's `askedDevices`).
    case asked
    /// I took it off this device ("Clean up"): the message stays, the file is
    /// gone here (the web's `removed`).
    case removed
    /// It is not here and the server does not have it any more (the web's
    /// `expired`).
    case expired
    /// It is this device's job to bring it down, with a tap (the web's
    /// `waiting`).
    case tapToLoad
    /// Mine, and the bytes are not up yet (the web's "…").
    case uploading
    /// It is coming down by itself (the web's "Loading…").
    case loading
}

extension MediaMeta {
    /// The web's `askedDevices`: I asked my other devices for this file and
    /// one that has it has not answered yet.
    ///
    /// An error wins over the asking: the file failed to come down, so the
    /// screen says why, not that it is waiting for a device.
    public var askedDevices: Bool { !have && asked != nil && error == nil }

    /// The web's `removed`: I took this file off this device myself.
    public var removedFromDevice: Bool { !have && removed == true }

    /// The web's `missing`: the file is not here, and the message is still
    /// there — it failed, it expired, or I took it off this device.
    public func isMissing(deleted: Bool, expired: Bool) -> Bool {
        !have && !deleted && (error != nil || expired || removedFromDevice)
    }

    /// The web's `canAsk`: the file is missing and the account has another
    /// device that may still have it.
    public func canAsk(deleted: Bool, expired: Bool, multi: Bool) -> Bool {
        isMissing(deleted: deleted, expired: expired) && multi
    }

    /// The state of a file that is not here, in the web's order: the error
    /// first, then the asking, then the removal, then the expiry, and only
    /// then what is left to do about it.
    ///
    /// `waiting` says that this device is the one that brings the file down
    /// (the web's own rule), and `out` that the file is mine — whose bytes
    /// are not up yet.
    public func fileState(expired: Bool, waiting: Bool, out: Bool) -> MediaFileState {
        if let error { return .error(error) }
        if askedDevices { return .asked }
        if removedFromDevice { return .removed }
        if expired { return .expired }
        if waiting { return .tapToLoad }
        if out { return .uploading }
        return .loading
    }
}

/// A view-once message, as the row keeps it (`OnceInfo`, db.ts:77). While it is
/// `closed` the row holds no text and no media: what is here is the label of
/// the closed bubble and the state.
public struct OnceInfo: Sendable, Equatable {
    public var st: OnceStatus
    /// What kind of thing it was, for the closed bubble ("Photo · view once").
    public var k: OnceKind
    /// Epoch ms: when it was opened or expired HERE. On a message of mine, when
    /// the other side opened it (their `opened` receipt wrote it).
    public var at: Double?

    public init(st: OnceStatus, k: OnceKind, at: Double? = nil) {
        self.st = st; self.k = k; self.at = at
    }

    /// `onceKindOf` (once.ts:44): the label a closed bubble shows. An audio file
    /// carries a name; a recorded voice note carries none, and that is the whole
    /// difference between "Audio" and "Voice message".
    public static func kind(of kind: MessageKind, fname: String?) -> OnceKind {
        switch kind {
        case .image: return .image
        case .file: return .file
        case .video: return .video
        case .audio: return fname == nil || fname!.isEmpty ? .voice : .audio
        case .text: return .text
        }
    }

    func json() -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = [("st", .string(st.rawValue)), ("k", .string(k.rawValue))]
        if let at { kv.append(("at", .number(at))) }
        return .object(kv)
    }

    static func parse(_ v: JSONValue) -> OnceInfo? {
        guard let stRaw = v["st"]?.stringValue, let st = OnceStatus(rawValue: stRaw),
              let kRaw = v["k"]?.stringValue, let k = OnceKind(rawValue: kRaw)
        else { return nil }
        return OnceInfo(st: st, k: k, at: v["at"]?.numberValue)
    }
}

// MARK: - Message

/// A line of a chat (`Message`, db.ts:139). Keyed by (peer, id), where `peer`
/// is the chat: the other person's key, or, later, a group's id.
///
/// The web client has no partial update: every change rewrites the whole object
/// (`db.ts:376`), including up to 8 KB of base64 thumbnail. Here an edit is
/// `UPDATE messages SET text = ?, edited = ?`, which is why `Store` has one
/// writer per kind of change instead of one `put`.
public struct Message: Sendable, Equatable {
    /// The chat this line belongs to.
    public var peer: String
    /// The message id — the sender's, and the id the receipts and edits speak of.
    public var id: String
    /// Mine, or theirs.
    public var out: Bool
    /// Who sent it. Kept when it says something a group chat needs; in a 1:1
    /// the peer is the sender and the web client leaves it out (db.ts:144).
    public var sender: String?

    public var ts: Double
    public var sts: Double?
    public var rcv: Double?

    public var status: MessageStatus
    /// The payload's type tag ("text", "media", "edit"…). The row keeps it so a
    /// screen can tell what a line is without decoding a body — and so "a newer
    /// cha7 wrote this" is a fact about the row, not a guess.
    public var type: String?
    /// What the bubble is, or nil when the row is not a bubble at all.
    public var kind: MessageKind?
    /// The text, or a media message's caption. "" when it is deleted, when a
    /// view-once message was scrubbed, or when a photo came without a caption.
    public var text: String

    public var media: MediaMeta?
    public var reply: Quote?
    public var once: OnceInfo?

    /// Epoch ms of the last edit. Its absence is the normal case.
    public var edited: Double?
    /// Deleted for everyone: the row stays as the placeholder that says so.
    public var deleted: Bool
    /// Starred, on this device only — never synced, never sent (db.ts:163).
    public var starred: Bool
    /// Forwarded from another chat.
    public var fwd: Bool
    /// My reaction and theirs, one emoji each. The two fields a 1:1 react writes
    /// (batch.ts:389); a group's per-member reactions are a different thing.
    public var reactMe: String?
    public var reactThem: String?

    /// A disappearing message: the timer it was sent under, in seconds. nil
    /// when the message does not disappear (the web's `ttl`).
    public var ttl: Int?
    /// A disappearing message: when this device deletes it (the row and its
    /// file). nil when the message does not disappear (the web's `exp`).
    public var exp: Double?

    /// A shared contact: the key and the name that came with it (the web's
    /// `card`). The row has no text: the card IS the message.
    public var card: Payload.CardInfo?
    /// A shared place: where the sender's device said it was (the web's
    /// `loc`). The row has no text either.
    public var loc: Payload.LocInfo?

    /// An imported message: where it came from ("whatsapp" or "telegram").
    /// The bubble says so next to its time (the web's `imported`), and an
    /// imported message has no time of its own edit.
    public var imported: String?

    /// A group chat, my message: how far it got with each member it went to
    /// (the web's `mem`, `db.ts:218`). The row's `status` is the summary of
    /// it (`Groups.groupStatus`).
    public var mem: [String: MemberState]?
    /// A group chat: the other members' reactions, one emoji each (the web's
    /// `reacts`, `db.ts:222`).
    public var reacts: [String: String]?
    /// A group chat: a line about the group itself, not a message (the web's
    /// `sys`, `db.ts:224`). A row with one is not a bubble.
    public var sys: Groups.SysLine?
    /// A group chat: the members this message mentions with @ (the web's
    /// `mentions`, `db.ts:216`).
    public var mentions: [String]?

    /// When the receipts of a message of mine came: `d` delivered, `r` read
    /// (the web's `rc`, `db.ts:145`). The ticks say "Read 21:07" with it.
    public var rc: ReceiptTimes?

    public init(peer: String, id: String, out: Bool, sender: String? = nil, ts: Double, sts: Double? = nil,
                rcv: Double? = nil, status: MessageStatus, type: String? = nil, kind: MessageKind? = nil,
                text: String = "", media: MediaMeta? = nil, reply: Quote? = nil, once: OnceInfo? = nil,
                edited: Double? = nil, deleted: Bool = false, starred: Bool = false, fwd: Bool = false,
                reactMe: String? = nil, reactThem: String? = nil,
                ttl: Int? = nil, exp: Double? = nil,
                card: Payload.CardInfo? = nil, loc: Payload.LocInfo? = nil,
                mem: [String: MemberState]? = nil, reacts: [String: String]? = nil,
                sys: Groups.SysLine? = nil, mentions: [String]? = nil,
                rc: ReceiptTimes? = nil, imported: String? = nil) {
        self.peer = peer; self.id = id; self.out = out; self.sender = sender; self.ts = ts
        self.sts = sts; self.rcv = rcv; self.status = status; self.type = type; self.kind = kind
        self.text = text; self.media = media; self.reply = reply; self.once = once; self.edited = edited
        self.deleted = deleted; self.starred = starred; self.fwd = fwd
        self.reactMe = reactMe; self.reactThem = reactThem
        self.ttl = ttl; self.exp = exp
        self.card = card; self.loc = loc
        self.mem = mem; self.reacts = reacts; self.sys = sys; self.mentions = mentions
        self.rc = rc; self.imported = imported
    }

    /// Is this a line a chat window draws? Rows the app keeps for other reasons
    /// have no kind, and a screen that shows them would show an empty bubble.
    public var isBubble: Bool { kind != nil }
}

// MARK: - Contact

/// A chat, and what the list next to it says (`Contact`, db.ts:91). Keyed by the
/// account's key — or, for a group, by the group's id.
///
/// Two names, and the local one wins: `name` is what they called themselves
/// (never trusted; `cleanName` caps it), `alias` is what I call them.
///
/// `pinned` and `muted` are this device's business: the web client never syncs
/// them, and neither does this one.
public struct Contact: Sendable, Equatable {
    public var pub: String
    public var name: String
    public var alias: String
    public var status: ContactStatus
    /// Epoch ms of when the contact was added.
    public var added: Double
    /// Epoch ms of the newest message, and what the list orders by. It is a
    /// running max of what arrived, never the sender's claim.
    public var lastTs: Double
    /// The one-line preview, cut at 120 characters. It is what the batch last
    /// wrote, which after an out-of-order arrival can describe a message older
    /// than `lastTs` (batch.ts:427 assigns it without condition).
    public var lastText: String
    /// The newest message is mine, which is what makes the list show "You: …".
    public var lastOut: Bool
    /// What has not been looked at. It only ever goes up by one and back to
    /// zero: there is no "mark one as read" in the badge.
    public var unread: Int
    public var pinned: Bool
    public var muted: Bool
    /// I compared this contact's safety number with them, in person or on a
    /// call, and the numbers were the same (the web's `verified`).
    ///
    /// It is kept on my devices only: the contact and the server never learn
    /// of it, and it travels to my other devices as a sync frame.
    public var verified: Bool
    /// The chat is archived: out of the list, behind its "Archived" entry
    /// (the web's `archived`).
    ///
    /// It stays there when a new message comes, and it travels to my other
    /// devices as a sync frame, like the pin.
    public var archived: Bool
    /// Set on a group chat: what the group knows about itself (the web's
    /// `group` on the chat record, `db.ts:173`). A chat without it is a 1:1.
    public var group: GroupInfo?

    public init(pub: String, name: String, alias: String = "", status: ContactStatus, added: Double,
                lastTs: Double = 0, lastText: String = "", lastOut: Bool = false, unread: Int = 0,
                pinned: Bool = false, muted: Bool = false, verified: Bool = false,
                archived: Bool = false, group: GroupInfo? = nil) {
        self.pub = pub; self.name = name; self.alias = alias; self.status = status; self.added = added
        self.lastTs = lastTs; self.lastText = lastText; self.lastOut = lastOut; self.unread = unread
        self.pinned = pinned; self.muted = muted; self.verified = verified
        self.archived = archived
        self.group = group
    }

    /// `blankContact` (batch.ts:77): a chat that starts because a stranger
    /// messaged, or because a sync named them.
    public init(pub: String, name: String, status: ContactStatus, now: Double) {
        self.init(pub: pub, name: name, status: status, added: now)
    }

    /// `displayName` (batch.ts:62): mine, then theirs, then the shortest thing
    /// that still tells two keys apart.
    public var displayName: String {
        if !alias.isEmpty { return alias }
        if !name.isEmpty { return name }
        let head = String(pub.prefix(6))
        let tail = String(pub.suffix(4))
        return head + "…" + tail
    }
}

// MARK: - Identifiable (SwiftUI's lists)

/// A message already has an `id`, so the conformance is the default one.
extension Message: Identifiable {}

extension Contact: Identifiable {
    /// The chat's key: a contact's, or a group's.
    public var id: String { pub }
}
