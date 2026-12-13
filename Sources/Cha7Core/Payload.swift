// What is inside an envelope's ciphertext: UTF-8 JSON, one of thirteen kinds.
//
// This mirrors shared/src/payload.ts function for function. The encode side is
// `JSON.stringify` of a struct whose fields are in the same order as the
// interface's; the decode side is a strict validator that returns a clean copy
// or nil, the same way the TypeScript one returns a clean object or null.
//
// Two habits of the TypeScript side are kept on purpose:
// - A malformed payload is nil, not an error, and an UNKNOWN `t` is a third
//   answer (`unknown: true` in the decode result): a message from a newer
//   cha7 is not an error, it is a message this app cannot read yet.
// - The clean copy drops what it did not validate. A payload can carry extra
//   keys — JSON.parse let them through — and the copy the app sees never has
//   them, so a future field cannot smuggle itself into the UI by accident.

import Foundation

// MARK: - Shared bits

/// What a media message carries. A `file` is any other file: it is only ever
/// offered for saving, never shown or played, whatever it really is.
public enum MediaKind: String, Sendable, Codable, CaseIterable {
    case image, audio, video, file
}

/// A quoted message (reply). The snippet travels along, so it shows even if
/// the original is gone.
public struct Quote: Sendable, Equatable {
    public var id: String
    /// Public key of whoever wrote the quoted message.
    public var author: String
    public var kind: MediaKindLike
    /// First characters of the quoted text or caption (a file: its name). Empty when `once` is set.
    public var snippet: String
    /// The quoted message is a view-once message: the quote says what kind it
    /// was and nothing of its content (`snippet` is "").
    public var once: Bool?
    /// The quoted message is a disappearing one: the quote carries nothing of
    /// it either (`snippet` is "").
    public var exp: Bool?

    /// A quote's kind is text-or-media, the same union the payload's kinds are.
    public enum MediaKindLike: String, Sendable, Equatable {
        case text
        case image, audio, video, file
    }

    public init(id: String, author: String, kind: MediaKindLike, snippet: String, once: Bool? = nil, exp: Bool? = nil) {
        self.id = id; self.author = author; self.kind = kind; self.snippet = snippet
        self.once = once; self.exp = exp
    }

    /// JSON.stringify of a Quote, field order included: the quote rides inside
    /// payloads the vectors check byte for byte.
    func json() -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("id", .string(id)), ("author", .string(author)),
            ("kind", .string(kind.rawValue)), ("snippet", .string(snippet)),
        ]
        if once == true { kv.append(("once", .bool(true))) }
        if exp == true { kv.append(("exp", .bool(true))) }
        return .object(kv)
    }
}

/// Encrypted file stored in an inbox, in chunks (the recipient's; for group
/// media the sender's own, see `at`). The key travels only here (E2EE).
public struct BlobRef: Sendable, Equatable {
    public var id: String
    /// XChaCha20-Poly1305 key, 32 bytes base64url.
    public var key: String
    /// 16-byte nonce prefix, base64url; chunk i uses prefix || u64be(i).
    public var nb: String
    /// Number of chunks.
    public var n: Int
    /// Plaintext size in bytes.
    public var size: Int
    /// Whose inbox holds the chunks, when it isn't the recipient's.
    public var at: String?
    /// The id the chunks are stored under, when it isn't `id`: a file forwarded
    /// to several chats is uploaded once, and each of my own rows (one per
    /// chat) keeps an id of its own for the copy on the device. Only between
    /// my own devices (the sync copy); everyone else gets the stored id as
    /// `id`.
    public var src: String?

    public init(id: String, key: String, nb: String, n: Int, size: Int, at: String? = nil, src: String? = nil) {
        self.id = id; self.key = key; self.nb = nb; self.n = n; self.size = size; self.at = at; self.src = src
    }

    func json() -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("id", .string(id)), ("key", .string(key)), ("nb", .string(nb)),
            ("n", .number(Double(n))), ("size", .number(Double(size))),
        ]
        if let at { kv.append(("at", .string(at))) }
        if let src { kv.append(("src", .string(src))) }
        return .object(kv)
    }
}

/// The state of a group chat (shared/src/groups.ts), from its owner to every
/// member. `sig` is the owner's Ed25519 over groupSigningBytes.
public struct GroupState: Sendable, Equatable {
    public var id: String
    public var name: String
    /// Account keys of the members, owner included, no duplicates.
    public var members: [String]
    public var owner: String
    /// Rises by one with every change.
    public var ver: Int
    public var sig: String

    public init(id: String, name: String, members: [String], owner: String, ver: Int, sig: String) {
        self.id = id; self.name = name; self.members = members; self.owner = owner; self.ver = ver; self.sig = sig
    }

    /// The state as JSON: what the group's own row keeps (`via`), and
    /// what the wire carries.
    public func json() -> JSONValue {
        .object([
            ("id", .string(id)), ("name", .string(name)),
            ("members", .array(members.map { .string($0) })),
            ("owner", .string(owner)), ("ver", .number(Double(ver))), ("sig", .string(sig)),
        ])
    }

    /// A state, read back from its JSON (the wire's `parseGroupState` and
    /// the group's own row).
    public static func parse(_ v: JSONValue?) -> GroupState? {
        guard let id = v?["id"]?.stringValue, !id.isEmpty,
              let name = v?["name"]?.stringValue,
              let members = v?["members"]?.arrayValue?.compactMap({ $0.stringValue }),
              let owner = v?["owner"]?.stringValue,
              let ver = v?["ver"]?.intValue,
              let sig = v?["sig"]?.stringValue else { return nil }
        return GroupState(id: id, name: name, members: members, owner: owner, ver: Int(ver), sig: sig)
    }
}

/// The six reactions, in the order the menu shows them.
public let reactions: [String] = ["👍", "❤️", "😅", "🙏", "👀", "🥲"]

/// What a view-once message is, for its closed bubble ("Photo · view once").
public enum OnceKind: String, Sendable, Equatable {
    case text, image, voice, audio, video, file

    /// Does this label kind go with this message kind? (Audio: a voice note, or an audio file.)
    func fits(kind: Payload.MediaOrTextKind) -> Bool {
        switch kind {
        case .text: return self == .text
        case .image: return self == .image
        case .file: return self == .file
        case .audio: return self == .voice || self == .audio
        case .video: return self == .video
        }
    }
}

/// Ticks: which message ids arrived / were read / (view once) were opened.
public enum ReceiptKind: String, Sendable, Equatable {
    case delivered, read, opened
}

// MARK: - Payload

/// The thirteen payload kinds. Each case carries a struct whose `json()` is
/// the byte-exact wire form; decoding is in `Payload.init?(decoding:)` below.
public enum Payload: Sendable, Equatable {
    case text(TextPayload)
    case media(MediaPayload)
    case edit(EditPayload)
    case delete(DeletePayload)
    case react(ReactPayload)
    case receipt(ReceiptPayload)
    case sync(SyncPayload)
    case hello(HelloPayload)
    case p2p(P2pPayload)
    case keys(KeysPayload)
    case groupState(GroupStatePayload)
    case groupLeave(GroupLeavePayload)
    case groupJoin(GroupJoinPayload)
    case timer(TimerPayload)
    case contactCard(ContactCardPayload)
    case location(LocationPayload)
    case pin(PinPayload)
    case avatar(AvatarPayload)
    case groupCall(GroupCallPayload)

    /// The kind union the quote and sync validators share: text or media.
    public enum MediaOrTextKind: String, Sendable, Equatable {
        case text
        case image, audio, video, file

        var asMedia: MediaKind? { MediaKind(rawValue: rawValue) }
    }

    /// The payload's type tag, as it travels in `t`.
    public var type: String {
        switch self {
        case .text: return "text"
        case .media: return "media"
        case .edit: return "edit"
        case .delete: return "delete"
        case .react: return "react"
        case .receipt: return "receipt"
        case .sync: return "sync"
        case .hello: return "hello"
        case .p2p: return "p2p"
        case .keys: return "keys"
        case .groupState: return "gstate"
        case .groupLeave: return "gleave"
        case .groupJoin: return "gjoin"
        case .timer: return "timer"
        case .contactCard: return "contact"
        case .location: return "loc"
        case .pin: return "pin"
        case .avatar: return "avatar"
        case .groupCall: return "gcall"
        }
    }

    /// Every payload type this app knows (anything else decrypts as "from a newer cha7").
    public static let knownTypes: [String] = [
        "text", "media", "edit", "delete", "react", "receipt", "sync", "hello", "p2p", "keys",
        "gstate", "gleave", "gjoin", "timer", "contact", "loc", "pin", "avatar", "gcall",
    ]

    // The payloads with no shared shape live at the bottom of this file, after
    // the validators. They are declared here so the enum reads as a table.

    public struct TextPayload: Sendable, Equatable {
        public var text: String
        /// Sender's display name, so a first message can introduce them. Untrusted.
        public var name: String
        public var reply: Quote?
        /// Forwarded from another chat (shown as "Forwarded").
        public var fwd: Bool?
        /// Group chat this message belongs to (its id).
        public var g: String?
        /// Group messages: members named with @ (their keys).
        public var mentions: [String]?
        /// View once: the receiving app shows it one time, then deletes it.
        public var once: Bool?
        /// Disappearing message: seconds after it was sent at which every
        /// device deletes it. One of the timers a chat can have.
        public var ttl: Int?

        public init(text: String, name: String, reply: Quote? = nil, fwd: Bool? = nil, g: String? = nil, mentions: [String]? = nil, once: Bool? = nil, ttl: Int? = nil) {
            self.text = text; self.name = name; self.reply = reply; self.fwd = fwd; self.g = g; self.mentions = mentions
            self.once = once; self.ttl = ttl
        }
        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [("t", .string("text")), ("text", .string(text)), ("name", .string(name))]
            if let reply { kv.append(("reply", reply.json())) }
            if fwd == true { kv.append(("fwd", .bool(true))) }
            if let g { kv.append(("g", .string(g))) }
            if let mentions { kv.append(("mentions", .array(mentions.map { .string($0) }))) }
            if once == true { kv.append(("once", .bool(true))) }
            if let ttl { kv.append(("ttl", .number(Double(ttl)))) }
            return .object(kv)
        }
    }

    public struct MediaPayload: Sendable, Equatable {
        public var kind: MediaKind
        public var name: String
        public var blob: BlobRef
        /// One of IMAGE_MIMES / AUDIO_MIMES; always FILE_MIME for a file.
        public var mime: String
        /// Image size in px. A Double: JS numbers are doubles, and the wire's
        /// 12.5 must survive a round trip (the payload vectors have one).
        public var w: Double?
        public var h: Double?
        /// Audio length in seconds.
        public var dur: Double?
        /// Tiny JPEG preview, base64url (images only).
        public var thumb: String?
        /// File name: required and cleaned for a file; a label for audio files.
        public var fname: String?
        public var caption: String?
        public var reply: Quote?
        public var fwd: Bool?
        public var g: String?
        public var mentions: [String]?
        /// View once: no preview picture travels with it.
        public var once: Bool?
        /// Disappearing message: seconds after it was sent at which every
        /// device deletes it.
        public var ttl: Int?
        /// Album: photos picked and sent together carry the same id, and the
        /// app draws them as one grid. Photos only, never with a view-once.
        public var al: String?
        /// A recorded voice note's waveform (48 bars). Only for an audio with
        /// no name: a recorded note, not a file that happens to be audio.
        public var wave: String?

        public init(kind: MediaKind, name: String, blob: BlobRef, mime: String, w: Double? = nil, h: Double? = nil, dur: Double? = nil, thumb: String? = nil, fname: String? = nil, caption: String? = nil, reply: Quote? = nil, fwd: Bool? = nil, g: String? = nil, mentions: [String]? = nil, once: Bool? = nil, ttl: Int? = nil, al: String? = nil, wave: String? = nil) {
            self.kind = kind; self.name = name; self.blob = blob; self.mime = mime; self.w = w; self.h = h; self.dur = dur
            self.thumb = thumb; self.fname = fname; self.caption = caption; self.reply = reply; self.fwd = fwd; self.g = g
            self.mentions = mentions; self.once = once; self.ttl = ttl; self.al = al
            self.wave = wave
        }
        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [
                ("t", .string("media")), ("kind", .string(kind.rawValue)), ("name", .string(name)),
                ("blob", blob.json()), ("mime", .string(mime)),
            ]
            if let w { kv.append(("w", .number(w))) }
            if let h { kv.append(("h", .number(h))) }
            if let dur { kv.append(("dur", .number(dur))) }
            if let wave { kv.append(("wave", .string(wave))) }
            if let thumb { kv.append(("thumb", .string(thumb))) }
            if let fname { kv.append(("fname", .string(fname))) }
            if let caption { kv.append(("caption", .string(caption))) }
            if let reply { kv.append(("reply", reply.json())) }
            if fwd == true { kv.append(("fwd", .bool(true))) }
            if let g { kv.append(("g", .string(g))) }
            if let mentions { kv.append(("mentions", .array(mentions.map { .string($0) }))) }
            if once == true { kv.append(("once", .bool(true))) }
            if let ttl { kv.append(("ttl", .number(Double(ttl)))) }
            if let al { kv.append(("al", .string(al))) }
            return .object(kv)
        }
    }

    /// The media part of a synced message: the payload without what the
    /// message row carries itself.
    public struct SyncMedia: Sendable, Equatable {
        public var kind: MediaKind
        public var blob: BlobRef
        public var mime: String
        public var w: Double?
        public var h: Double?
        public var dur: Double?
        public var thumb: String?
        public var fname: String?
        /// A recorded voice note's waveform (48 bars).
        public var wave: String?

        public init(kind: MediaKind, blob: BlobRef, mime: String, w: Double? = nil, h: Double? = nil, dur: Double? = nil, thumb: String? = nil, fname: String? = nil, wave: String? = nil) {
            self.kind = kind; self.blob = blob; self.mime = mime
            self.w = w; self.h = h; self.dur = dur; self.thumb = thumb; self.fname = fname
            self.wave = wave
        }

        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [("kind", .string(kind.rawValue)), ("blob", blob.json()), ("mime", .string(mime))]
            if let w { kv.append(("w", .number(w))) }
            if let h { kv.append(("h", .number(h))) }
            if let dur { kv.append(("dur", .number(dur))) }
            if let wave { kv.append(("wave", .string(wave))) }
            if let thumb { kv.append(("thumb", .string(thumb))) }
            if let fname { kv.append(("fname", .string(fname))) }
            return .object(kv)
        }
    }

    /// Change the text of one of my earlier messages (or its caption).
    public struct EditPayload: Sendable, Equatable {
        public var id: String
        public var text: String
        public var g: String?
        public init(id: String, text: String, g: String? = nil) { self.id = id; self.text = text; self.g = g }
        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [("t", .string("edit")), ("id", .string(id)), ("text", .string(text))]
            if let g { kv.append(("g", .string(g))) }
            return .object(kv)
        }
    }

    /// Ask the other side to remove one of my earlier messages.
    public struct DeletePayload: Sendable, Equatable {
        public var id: String
        public var g: String?
        public init(id: String, g: String? = nil) { self.id = id; self.g = g }
        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [("t", .string("delete")), ("id", .string(id))]
            if let g { kv.append(("g", .string(g))) }
            return .object(kv)
        }
    }

    /// My reaction to a message in this chat; "" takes it back.
    public struct ReactPayload: Sendable, Equatable {
        public var id: String
        public var e: String
        public var g: String?
        public init(id: String, e: String, g: String? = nil) { self.id = id; self.e = e; self.g = g }
        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [("t", .string("react")), ("id", .string(id)), ("e", .string(e))]
            if let g { kv.append(("g", .string(g))) }
            return .object(kv)
        }
    }

    /// Ticks: the recipient tells the sender which message ids arrived.
    public struct ReceiptPayload: Sendable, Equatable {
        public var kind: ReceiptKind
        public var ids: [String]
        public var g: String?
        public init(kind: ReceiptKind, ids: [String], g: String? = nil) { self.kind = kind; self.ids = ids; self.g = g }
        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [("t", .string("receipt")), ("kind", .string(kind.rawValue)), ("ids", .array(ids.map { .string($0) }))]
            if let g { kv.append(("g", .string(g))) }
            return .object(kv)
        }
    }

    /// First words of a new member to whoever invited them: "add me back".
    public struct HelloPayload: Sendable, Equatable {
        public var name: String
        /// inviteProof(token): the inviter's app matches it against invites it created.
        public var inv: String
        public init(name: String, inv: String) { self.name = name; self.inv = inv }
        func json() -> JSONValue { .object([("t", .string("hello")), ("name", .string(name)), ("inv", .string(inv))]) }
    }

    /// Setting up (or calling off) a P2P chat or a voice call. The four kinds
    /// with `sdp` carry the whole SDP with its ICE candidates (no trickle).
    public enum P2pPayload: Sendable, Equatable {
        case offer(sid: String, sdp: String)
        case answer(sid: String, sdp: String)
        case call(sid: String, sdp: String)
        case callAnswer(sid: String, sdp: String)
        case decline(sid: String)
        case end(sid: String)
        case taken(sid: String)

        var kindField: String {
            switch self {
            case .offer: return "offer"; case .answer: return "answer"
            case .call: return "call"; case .callAnswer: return "callanswer"
            case .decline: return "decline"; case .end: return "end"; case .taken: return "taken"
            }
        }
        /// The kind as it travels: "offer", "answer", "call", "callanswer",
        /// "decline", "end", "taken".
        public var kind: String { kindField }
        func json() -> JSONValue {
            switch self {
            case let .offer(sid, sdp): return .object([("t", .string("p2p")), ("kind", .string("offer")), ("sid", .string(sid)), ("sdp", .string(sdp))])
            case let .answer(sid, sdp): return .object([("t", .string("p2p")), ("kind", .string("answer")), ("sid", .string(sid)), ("sdp", .string(sdp))])
            case let .call(sid, sdp): return .object([("t", .string("p2p")), ("kind", .string("call")), ("sid", .string(sid)), ("sdp", .string(sdp))])
            case let .callAnswer(sid, sdp): return .object([("t", .string("p2p")), ("kind", .string("callanswer")), ("sid", .string(sid)), ("sdp", .string(sdp))])
            case let .decline(sid): return .object([("t", .string("p2p")), ("kind", .string("decline")), ("sid", .string(sid))])
            case let .end(sid): return .object([("t", .string("p2p")), ("kind", .string("end")), ("sid", .string(sid))])
            case let .taken(sid): return .object([("t", .string("p2p")), ("kind", .string("taken")), ("sid", .string(sid))])
            }
        }
    }
    /// A device of mine that holds the account key but not the chain asks the
    /// others for it: `ask` carries a one-time X25519 key, `give` the chain.
    public enum KeysPayload: Sendable, Equatable {
        case ask(hx: String, hm: String)
        case give(e: Int, ck: String)

        func json() -> JSONValue {
            switch self {
            case let .ask(hx, hm): return .object([("t", .string("keys")), ("op", .string("ask")), ("hx", .string(hx)), ("hm", .string(hm))])
            case let .give(e, ck): return .object([("t", .string("keys")), ("op", .string("give")), ("e", .number(Double(e))), ("ck", .string(ck))])
            }
        }
    }

    /// The group state, from its owner to every member. `via`: the state that
    /// made the sender owner, for a member who missed it. `names`: what the
    /// members call themselves (a hint; not signed, never trusted).
    public struct GroupStatePayload: Sendable, Equatable {
        public var state: GroupState
        public var via: GroupState?
        /// Member key -> cleaned name. Key order is kept: it is on the wire.
        public var names: [(key: String, value: String)]?
        /// Members of `state` who were added but haven't said yes yet.
        public var pending: [String]?

        public init(state: GroupState, via: GroupState? = nil, names: [(key: String, value: String)]? = nil, pending: [String]? = nil) {
            self.state = state; self.via = via; self.names = names; self.pending = pending
        }
        /// By hand: the `names` field is an ordered pair list (the wire keeps
        /// the order a dict's keys arrived in), and a labeled tuple is not
        /// Equatable, so the synthesized == cannot be built.
        public static func == (lhs: GroupStatePayload, rhs: GroupStatePayload) -> Bool {
            guard lhs.state == rhs.state, lhs.via == rhs.via, lhs.pending == rhs.pending else { return false }
            switch (lhs.names, rhs.names) {
            case (nil, nil): return true
            case let (a?, b?): return a.count == b.count && zip(a, b).allSatisfy { $0.key == $1.key && $0.value == $1.value }
            default: return false
            }
        }
        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [("t", .string("gstate")), ("state", state.json())]
            if let via { kv.append(("via", via.json())) }
            if let names { kv.append(("names", .object(names.map { ($0.key, .string($0.value)) }))) }
            if let pending { kv.append(("pending", .array(pending.map { .string($0) }))) }
            return .object(kv)
        }
    }

    /// A member tells every other member (and their own devices) they left.
    public struct GroupLeavePayload: Sendable, Equatable {
        public var g: String
        public init(g: String) { self.g = g }
        func json() -> JSONValue { .object([("t", .string("gleave")), ("g", .string(g))]) }
    }

    /// "Yes" to being added to a group. Until it arrives, the others don't
    /// write to the new member.
    public struct GroupJoinPayload: Sendable, Equatable {
        public var g: String
        /// The version of the state the member took.
        public var ver: Int
        public init(g: String, ver: Int) { self.g = g; self.ver = ver }
        func json() -> JSONValue { .object([("t", .string("gjoin")), ("g", .string(g)), ("ver", .number(Double(ver)))]) }
    }

    /// The disappearing-messages timer of a chat was changed: from one side of
    /// a 1:1 chat to the other, or (`g`) from a member of a group to every
    /// other member. `ttl`: one of the timers a chat can have, or 0 for off.
    /// `at`: when it was changed (the sender's clock).
    public struct TimerPayload: Sendable, Equatable {
        public var ttl: Int
        public var at: Int
        public var g: String?
        public init(ttl: Int, at: Int, g: String? = nil) {
            self.ttl = ttl; self.at = at; self.g = g
        }
        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [
                ("t", .string("timer")), ("ttl", .number(Double(ttl))), ("at", .number(Double(at))),
            ]
            if let g { kv.append(("g", .string(g))) }
            return .object(kv)
        }
    }

    /// A contact shared in a chat: someone's account key and the name they
    /// gave themselves (as the sender knows it; untrusted). The receiving app
    /// shows a card with "Add"; it never adds anyone by itself.
    public struct ContactCardPayload: Sendable, Equatable {
        public var pub: String
        /// The shared contact's name (cleaned; may be empty).
        public var cname: String
        /// The sender's display name.
        public var name: String
        public var reply: Quote?
        public var fwd: Bool?
        public var g: String?
        public var ttl: Int?
        public init(pub: String, cname: String, name: String, reply: Quote? = nil, fwd: Bool? = nil, g: String? = nil, ttl: Int? = nil) {
            self.pub = pub; self.cname = cname; self.name = name; self.reply = reply
            self.fwd = fwd; self.g = g; self.ttl = ttl
        }
        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [
                ("t", .string("contact")), ("pub", .string(pub)), ("cname", .string(cname)), ("name", .string(name)),
            ]
            if let reply { kv.append(("reply", reply.json())) }
            if fwd == true { kv.append(("fwd", .bool(true))) }
            if let g { kv.append(("g", .string(g))) }
            if let ttl { kv.append(("ttl", .number(Double(ttl)))) }
            return .object(kv)
        }
    }

    /// A place, sent once (never a live location): where the sender's device
    /// said it was. `lat` / `lon`: degrees, at most 5 decimals (about a
    /// metre). `acc`: how far off the device said it may be, in metres.
    public struct LocationPayload: Sendable, Equatable {
        public var lat: Double
        public var lon: Double
        public var acc: Double
        /// The sender's display name.
        public var name: String
        public var reply: Quote?
        public var g: String?
        public var ttl: Int?
        public init(lat: Double, lon: Double, acc: Double, name: String, reply: Quote? = nil, g: String? = nil, ttl: Int? = nil) {
            self.lat = lat; self.lon = lon; self.acc = acc; self.name = name
            self.reply = reply; self.g = g; self.ttl = ttl
        }
        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [
                ("t", .string("loc")), ("lat", .number(lat)), ("lon", .number(lon)),
                ("acc", .number(acc)), ("name", .string(name)),
            ]
            if let reply { kv.append(("reply", reply.json())) }
            if let g { kv.append(("g", .string(g))) }
            if let ttl { kv.append(("ttl", .number(Double(ttl)))) }
            return .object(kv)
        }
    }

    /// The pinned message of a chat was changed: from one side of a 1:1 chat
    /// to the other, or (`g`) from a member of a group to every other member.
    /// `id`: the message that is pinned now; without it, the chat has no pinned
    /// message any more. `at`: when it was changed (the sender's clock).
    public struct PinPayload: Sendable, Equatable {
        public var id: String?
        public var at: Int
        public var g: String?
        public init(id: String? = nil, at: Int, g: String? = nil) {
            self.id = id; self.at = at; self.g = g
        }
        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [("t", .string("pin"))]
            if let id { kv.append(("id", .string(id))) }
            kv.append(("at", .number(Double(at))))
            if let g { kv.append(("g", .string(g))) }
            return .object(kv)
        }
    }

    /// My profile photo was changed: to every accepted contact (one envelope
    /// each), and to my own devices. `img`: a small still WebP or JPEG,
    /// base64url (`Avatar` says what passes); empty: the photo was removed.
    /// `at`: when it was changed (the sender's clock); the newest change wins.
    /// Never stored as a message, never receipted.
    public struct AvatarPayload: Sendable, Equatable {
        public var at: Int
        public var img: String
        public init(at: Int, img: String) {
            self.at = at; self.img = img
        }
        func json() -> JSONValue {
            .object([("t", .string("avatar")), ("at", .number(Double(at))), ("img", .string(img))])
        }
    }

    /// A voice call in a group chat: the mesh of connections between its
    /// members. `ring`: I started a call. `join`: I am in it now. `offer` /
    /// `answer`: one connection of the mesh. `leave`: I am out. `end`: it is
    /// over. `sid` names the connection (or the time someone entered).
    /// Never stored as a message, never receipted.
    public struct GroupCallPayload: Sendable, Equatable {
        public enum Kind: String, Sendable, Equatable {
            case ring, join, leave, end, offer, answer
        }
        public var g: String
        public var kind: Kind
        public var sid: String
        /// The connection's SDP (an offer or an answer only).
        public var sdp: String?

        public init(g: String, kind: Kind, sid: String, sdp: String? = nil) {
            self.g = g; self.kind = kind; self.sid = sid; self.sdp = sdp
        }
        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [
                ("t", .string("gcall")), ("g", .string(g)), ("kind", .string(kind.rawValue)), ("sid", .string(sid)),
            ]
            if let sdp { kv.append(("sdp", .string(sdp))) }
            return .object(kv)
        }
    }

    /// A shared contact, as a message row and a sync copy carry it.
    public struct CardInfo: Sendable, Equatable {
        public var pub: String
        public var name: String
        public init(pub: String, name: String) { self.pub = pub; self.name = name }
        func json() -> JSONValue {
            .object([("pub", .string(pub)), ("name", .string(name))])
        }
    }

    /// A shared place, as a message row and a sync copy carry it.
    public struct LocInfo: Sendable, Equatable {
        public var lat: Double
        public var lon: Double
        public var acc: Double
        public init(lat: Double, lon: Double, acc: Double) {
            self.lat = lat; self.lon = lon; self.acc = acc
        }
        func json() -> JSONValue {
            .object([("lat", .number(lat)), ("lon", .number(lon)), ("acc", .number(acc))])
        }
    }

    /// Self-sync between my own devices (sent to my own inbox, from my own key).
    public enum SyncPayload: Sendable, Equatable {
        /// Keeps sent messages, edits, deletes, read state and contacts in
        /// step. `peer` is the chat: a contact's key, or a group id.
        case msg(peer: String, msg: SyncMessage)
        case edit(peer: String, id: String, text: String)
        case delete(peer: String, id: String)
        case react(peer: String, id: String, e: String)
        case read(peer: String)
        case contact(peer: String, status: Status, name: String, alias: String)
        case remove(peer: String)
        /// A device without this message's file asks the others to re-upload it.
        case want(peer: String, id: String)
        /// The file is on the server again: download it now.
        case ready(peer: String, id: String)
        /// I opened this view-once message on another device: delete it here.
        case opened(peer: String, id: String)
        /// I ignored being added to this group, up to this version.
        case groupIgnore(peer: String, ver: Int)
        /// I changed this chat's disappearing-messages timer.
        case timer(peer: String, ttl: Int, at: Int)
        /// I marked this contact's safety number as verified (or took the mark
        /// away).
        case verify(peer: String, on: Bool)
        /// I pinned / unpinned or archived / unarchived this chat.
        case chat(peer: String, pin: Bool, arch: Bool)
        /// I marked this chat as unread.
        case unread(peer: String)
        /// I pinned a message in this chat (`id`), or unpinned (no `id`).
        case pinMessage(peer: String, id: String?, at: Int)
        /// The name of one of my devices (`dev`): the one it gave itself
        /// (`auto`: true) or one the user typed (`auto`: false; '' takes it
        /// away again). The newest `at` wins.
        case devName(peer: String, dev: String, name: String, auto: Bool, at: Int)

        public enum Status: String, Sendable, Equatable { case accepted, blocked }

        /// The message row a synced copy carries. A view-once copy has no
        /// content: `text` is empty, no media, no fwd, and `once` says what
        /// kind it was.
        public struct SyncMessage: Sendable, Equatable {
            public var id: String
            public var ts: Int
            public var kind: MediaOrTextKind
            public var text: String
            public var reply: Quote?
            public var fwd: Bool?
            public var mentions: [String]?
            public var media: SyncMedia?
            public var once: OnceKind?
            /// The id of its file in my own inbox (group media), which this
            /// device counts as done.
            public var blob: String?
            /// Disappearing message: its timer in seconds.
            public var ttl: Int?
            /// A photo of an album.
            public var al: String?
            /// A shared contact (kind 'text', no text).
            public var card: CardInfo?
            /// A shared place (kind 'text', no text).
            public var loc: LocInfo?

            public init(id: String, ts: Int, kind: MediaOrTextKind, text: String, reply: Quote? = nil, fwd: Bool? = nil, mentions: [String]? = nil, media: SyncMedia? = nil, once: OnceKind? = nil, blob: String? = nil, ttl: Int? = nil, al: String? = nil, card: CardInfo? = nil, loc: LocInfo? = nil) {
                self.id = id; self.ts = ts; self.kind = kind; self.text = text; self.reply = reply; self.fwd = fwd
                self.mentions = mentions; self.media = media; self.once = once; self.blob = blob
                self.ttl = ttl; self.al = al; self.card = card; self.loc = loc
            }
            func json() -> JSONValue {
                var kv: [(key: String, value: JSONValue)] = [
                    ("id", .string(id)), ("ts", .number(Double(ts))), ("kind", .string(kind.rawValue)), ("text", .string(text)),
                ]
                if let reply { kv.append(("reply", reply.json())) }
                if fwd == true { kv.append(("fwd", .bool(true))) }
                if let mentions { kv.append(("mentions", .array(mentions.map { .string($0) }))) }
                if let media { kv.append(("media", media.json())) }
                if let once { kv.append(("once", .string(once.rawValue))) }
                if let blob { kv.append(("blob", .string(blob))) }
                if let ttl { kv.append(("ttl", .number(Double(ttl)))) }
                if let al { kv.append(("al", .string(al))) }
                if let card { kv.append(("card", card.json())) }
                if let loc { kv.append(("loc", loc.json())) }
                return .object(kv)
            }
        }

        func json() -> JSONValue {
            var kv: [(key: String, value: JSONValue)] = [("t", .string("sync"))]
            switch self {
            case let .msg(peer, msg): kv.append(contentsOf: [("op", .string("msg")), ("peer", .string(peer)), ("msg", msg.json())])
            case let .edit(peer, id, text): kv.append(contentsOf: [("op", .string("edit")), ("peer", .string(peer)), ("id", .string(id)), ("text", .string(text))])
            case let .delete(peer, id): kv.append(contentsOf: [("op", .string("delete")), ("peer", .string(peer)), ("id", .string(id))])
            case let .react(peer, id, e): kv.append(contentsOf: [("op", .string("react")), ("peer", .string(peer)), ("id", .string(id)), ("e", .string(e))])
            case let .read(peer): kv.append(contentsOf: [("op", .string("read")), ("peer", .string(peer))])
            case let .contact(peer, status, name, alias): kv.append(contentsOf: [("op", .string("contact")), ("peer", .string(peer)), ("status", .string(status.rawValue)), ("name", .string(name)), ("alias", .string(alias))])
            case let .remove(peer): kv.append(contentsOf: [("op", .string("remove")), ("peer", .string(peer))])
            case let .want(peer, id): kv.append(contentsOf: [("op", .string("want")), ("peer", .string(peer)), ("id", .string(id))])
            case let .ready(peer, id): kv.append(contentsOf: [("op", .string("ready")), ("peer", .string(peer)), ("id", .string(id))])
            case let .opened(peer, id): kv.append(contentsOf: [("op", .string("opened")), ("peer", .string(peer)), ("id", .string(id))])
            case let .groupIgnore(peer, ver): kv.append(contentsOf: [("op", .string("gignore")), ("peer", .string(peer)), ("ver", .number(Double(ver)))])
            case let .timer(peer, ttl, at): kv.append(contentsOf: [("op", .string("timer")), ("peer", .string(peer)), ("ttl", .number(Double(ttl))), ("at", .number(Double(at)))])
            case let .verify(peer, on): kv.append(contentsOf: [("op", .string("verify")), ("peer", .string(peer)), ("on", .bool(on))])
            case let .chat(peer, pin, arch): kv.append(contentsOf: [("op", .string("chat")), ("peer", .string(peer)), ("pin", .bool(pin)), ("arch", .bool(arch))])
            case let .unread(peer): kv.append(contentsOf: [("op", .string("unread")), ("peer", .string(peer))])
            case let .pinMessage(peer, id, at):
                kv.append(contentsOf: [("op", .string("pinmsg")), ("peer", .string(peer))])
                if let id { kv.append(("id", .string(id))) }
                kv.append(("at", .number(Double(at))))
            case let .devName(peer, dev, name, auto, at):
                kv.append(contentsOf: [("op", .string("devname")), ("peer", .string(peer)),
                                       ("dev", .string(dev)), ("name", .string(name)),
                                       ("auto", .bool(auto)), ("at", .number(Double(at)))])
            }
            return .object(kv)
        }
    }

    /// The wire bytes for a payload: `encodePayload` in the TypeScript, i.e.
    /// JSON.stringify then UTF-8. It throws when the payload is past the size
    /// limit — an oversized message is an error at the sender, and the vectors
    /// only ever encode payloads that fit.
    public func encoded() throws -> [UInt8] {
        let bytes = Array(jsonString().utf8)
        guard bytes.count <= Cha7Protocol.maxPayloadBytes else { throw PayloadError.tooLong }
        return bytes
    }

    /// The JSON string (what the payload vectors carry).
    public func jsonString() -> String {
        JSONValue.stringify(json())
    }

    private func json() -> JSONValue {
        switch self {
        case let .text(p): return p.json()
        case let .media(p): return p.json()
        case let .edit(p): return p.json()
        case let .delete(p): return p.json()
        case let .react(p): return p.json()
        case let .receipt(p): return p.json()
        case let .sync(p): return p.json()
        case let .hello(p): return p.json()
        case let .p2p(p): return p.json()
        case let .keys(p): return p.json()
        case let .groupState(p): return p.json()
        case let .groupLeave(p): return p.json()
        case let .groupJoin(p): return p.json()
        case let .timer(p): return p.json()
        case let .contactCard(p): return p.json()
        case let .location(p): return p.json()
        case let .pin(p): return p.json()
        case let .avatar(p): return p.json()
        case let .groupCall(p): return p.json()
        }
    }
}

public enum PayloadError: Error, Equatable {
    case tooLong
}

// MARK: - The result of decoding

/// What reading a payload answers. Three outcomes, not two: a type the app
/// doesn't know is not a broken message, it is a newer client's message, and
/// the app says so instead of "something went wrong".
public struct PayloadDecoding: Sendable, Equatable {
    public var payload: Payload?
    /// true: `t` is a type this app has never heard of.
    public var unknownType: Bool
    public var isKnownKnown: Bool { payload != nil }

    /// nil when the bytes are not a payload this app understands, broken or new.
    public init(payload: Payload?) {
        self.payload = payload
        self.unknownType = false
    }
    init(unknownType: Bool) {
        self.payload = nil
        self.unknownType = unknownType
    }
}

// MARK: - The pieces of a signalling payload

extension Payload.P2pPayload {
    /// The session this payload names: it tells which call (or which P2P
    /// chat) it is about.
    public var sid: String {
        switch self {
        case .offer(let s, _), .answer(let s, _), .call(let s, _), .callAnswer(let s, _),
             .decline(let s), .end(let s), .taken(let s):
            return s
        }
    }

    /// The SDP it carries, when it carries one (the four kinds with media).
    public var sdp: String? {
        switch self {
        case .offer(_, let d), .answer(_, let d), .call(_, let d), .callAnswer(_, let d):
            return d
        default:
            return nil
        }
    }
}
