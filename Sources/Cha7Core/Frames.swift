// The WebSocket frames: what my inbox sends me and what I send it
// (shared/src/protocol.ts). Pure parsing, like the TypeScript: the socket
// reads a string and this decides what it is.
//
// Both directions are strict — a frame that is not exactly the shape the
// worker wrote is dropped, not guessed at — and both print the key order the
// TypeScript writes, because a frame is JSON on the wire and the byte-exact
// tests compare strings, not meanings.

import Foundation

/// How the inbox treats a sender. Anyone not listed is a stranger. `group`:
/// not a contact, but a member of a group chat the owner is in — treated like
/// `accepted`, and it never replaces one.
public enum ContactState: String, Sendable {
    case accepted
    case blocked
    case group
}

extension ContactState {
    /// The strict read the frames use: a known word or nothing (null is a
    /// removal, and that is the caller's to tell apart from a bad value).
    static func parse(_ x: JSONValue?) -> ContactState?? {
        guard let x, x != .null else { return .some(nil) }
        guard case .string(let s) = x, let v = ContactState(rawValue: s) else { return nil }
        return .some(v)
    }
}

/// Server -> client. `hello` comes first on every connect.
public enum ServerFrame: Sendable, Equatable {
    /// `keys`: the stored seq of each envelope (0 = pushed live, not stored);
    /// echo it in the ack.
    /// The envelopes of a `msgs` frame, RAW: the TypeScript's `onFrame`
    /// works on `f.envs` as it arrived and parses each one itself, because
    /// an envelope this app cannot read is still ACKed (by the from/id it
    /// carried) — the server must not keep offering it forever. A decoder
    /// that dropped the unreadable ones would leave them on the server for
    /// good.
    case messages(envs: [JSONValue], keys: [Int]?)
    /// The state of my inbox at connect: my devices, the admin's limits, and
    /// what the inbox holds of my rotating keys (nil: nothing published yet).
    case hello(Hello)
    /// Answer to an `rkeys` frame: 200 stored, 409 refused; `rk` after the change.
    /// `rk` is RAW, like the hello's: the key ring has to see a record it
    /// cannot parse (one from before hybrid sealing) to tell it from
    /// "nothing published".
    case rkeys(s: Int, rk: JSONValue?)
    case error(code: String)
    /// Answer to a `self` frame: HTTP-like status (202 = held for my other devices).
    case sent(id: String, s: Int)
    /// Answer to `pushtest`: per device with push, the push service's host and
    /// its HTTP status. `s` 429 = asked too often.
    case pushtest(s: Int, results: [PushResult])
    /// To a device another device of the account forgot, right before the
    /// socket is closed with 4003: the signed statement (an UnlinkProof). The
    /// device wipes itself only if it checks out; 4003 alone proves nothing.
    case unlinked(id: String, ts: Int64, sig: String)
    /// To my other connected devices when device `id` connects and its "last
    /// seen" was rewritten (a new device, or one away for over an hour):
    /// their list from `hello` would call it away while it is here. Nothing
    /// is read or written for it.
    case devseen(id: String, seen: Int)
}

public struct Hello: Sendable, Equatable {
    public struct Device: Sendable, Equatable {
        public var id: String
        public var added: Int
        public var seen: Int
        public var push: Bool
        /// Connected right now. `seen` is only written on connect, so a
        /// device with an open socket can have an old one.
        public var on: Bool
        public init(id: String, added: Int, seen: Int, push: Bool, on: Bool = false) {
            self.id = id; self.added = added; self.seen = seen; self.push = push; self.on = on
        }
        var json: JSONValue {
            .object([("id", .string(id)), ("added", .number(Double(added))), ("seen", .number(Double(seen))), ("push", .bool(push)), ("on", .bool(on))])
        }
        /// The strict read; nil for a device that is not shaped like one.
        static func parse(_ x: JSONValue) -> Device? {
            guard case .object = x else { return nil }
            guard let id = x["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
            guard let added = x["added"]?.intValue, added >= 0 else { return nil }
            guard let seen = x["seen"]?.intValue, seen >= 0 else { return nil }
            guard let push = x["push"]?.boolValue else { return nil }
            // `on` says the device is connected right now. A server that
            // does not send it (one from before) means "not connected".
            let on = x["on"]?.boolValue ?? false
            return Device(id: id, added: Int(added), seen: Int(seen), push: push, on: on)
        }
    }

    public var device: String
    public var devices: [Device]
    /// The VAPID public key, for Web Push. Empty string when the server has none.
    public var vapid: String
    /// Largest photo, audio or file this inbox accepts, in bytes (admin setting).
    public var maxFile: Int?
    /// How long undelivered things wait on the server, in ms (admin setting).
    public var keep: Int?
    /// The server forgets a device not seen for this many days (admin
    /// setting). 0 or absent: the rule is left out.
    public var forgetDays: Int?
    /// Most members a group chat may have, owner included (admin setting).
    public var maxGroup: Int?
    /// What the inbox holds of my rotating keys, as it came (nil: nothing
    /// published yet). RAW on purpose: `inbox.ts` hands `h.rk` to the key
    /// ring untouched, and the ring tells a record from before hybrid sealing
    /// (no `m`) from no record at all by looking at it.
    public var rk: JSONValue?

    public init(device: String, devices: [Device], vapid: String, maxFile: Int? = nil, keep: Int? = nil, maxGroup: Int? = nil, forgetDays: Int? = nil, rk: JSONValue? = nil) {
        self.device = device; self.devices = devices; self.vapid = vapid
        self.maxFile = maxFile; self.keep = keep; self.maxGroup = maxGroup; self.forgetDays = forgetDays; self.rk = rk
    }

    /// The wire form: only the fields that are set, in the order the worker's
    /// object literal writes them.
    public var json: JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("t", .string("hello")), ("device", .string(device)),
            ("devices", .array(devices.map { $0.json })), ("vapid", .string(vapid)),
        ]
        if let maxFile { kv.append(("maxFile", .number(Double(maxFile)))) }
        if let keep { kv.append(("keep", .number(Double(keep)))) }
        if let maxGroup { kv.append(("maxGroup", .number(Double(maxGroup)))) }
        if let forgetDays { kv.append(("forgetDays", .number(Double(forgetDays)))) }
        kv.append(("rk", rk ?? .null))
        return .object(kv)
    }
}

public struct PushResult: Sendable, Equatable {
    public var device: String
    public var host: String
    /// 201 = accepted; 0 = not reached; 404/410 = the subscription is gone.
    public var status: Int
    public init(device: String, host: String, status: Int) {
        self.device = device; self.host = host; self.status = status
    }
    var json: JSONValue {
        .object([("device", .string(device)), ("host", .string(host)), ("status", .number(Double(status)))])
    }
}

public enum RkeysMode: String, Sendable {
    /// Only if this inbox holds none: the first device of an account starts its chain.
    case first
    /// More epochs of the same chain.
    case add
    /// Replace them all: no device has the old chain any more.
    case reset
}

/// Client -> server.
public enum ClientFrame: Sendable, Equatable {
    /// Delete delivered messages from the inbox; `k` is the seq from a `msgs` frame.
    case ack(keys: [AckKey])
    /// The app went to the background / came back: a hidden device counts as offline.
    case away
    case here
    /// A blob I uploaded is fully stored; the inbox can stop holding its chunks.
    case blobdone(id: String)
    /// This device's Web Push subscription, or (endpoint nil) to stop pushes.
    /// `p256dh`, `auth`: the subscription's public key and auth secret, which
    /// the inbox needs to encrypt the one push that has a payload (a call
    /// ringing).
    case push(endpoint: String, p256dh: String, auth: String)
    case pushStop
    /// Forget another device of this account (it stops holding messages, and
    /// wipes itself). `ts`, `sig`: the statement signed by the account key
    /// that the forgotten device asks to see.
    case unlink(id: String, ts: Int64, sig: String)
    /// Send a test push to every device of this account with push set up.
    case pushtest
    /// Replace the whole accept/block/group list (the client is the source of truth).
    case contacts(accepted: [String], blocked: [String], group: [String])
    /// Change one entry; nil state removes it (back to stranger).
    case contact(pub: String, state: ContactState?)
    /// An envelope from me to me, over the socket that is already open.
    /// `retry`: tried before (see RETRY_HEADER).
    case selfEnvelope(Envelope, retry: Bool)
    /// Publish signed rotating keys.
    case rkeys(mode: RkeysMode, keys: [Rkey])
}

/// One acked message: who sent it, its id, and the seq the inbox gave it.
public struct AckKey: Sendable, Equatable {
    public var from: String
    public var id: String
    public var k: Int?
    public init(from: String, id: String, k: Int? = nil) {
        self.from = from; self.id = id; self.k = k
    }
    var json: JSONValue {
        var kv: [(key: String, value: JSONValue)] = [("from", .string(from)), ("id", .string(id))]
        // `k ? {from,id,k} : {from,id}` in the TypeScript: a 0 is not printed,
        // and the parser reads the missing key back as "no seq".
        if let k, k != 0 { kv.append(("k", .number(Double(k)))) }
        return .object(kv)
    }
}

// MARK: - Reading

extension ServerFrame {
    /// The strict read of one text frame; nil for anything the app cannot act on.
    public static func parse(_ text: String) -> ServerFrame? {
        parse(text, droppingJunk: false)
    }

    /// With `droppingJunk`, an `msgs` frame keeps the envelopes it can read
    /// and loses the rest: an envelope from before an app update waits on the
    /// server until the client that can read it connects, and `onFrame` acks
    /// the junk and carries on (`junkKey`). The plain read refuses the whole
    /// frame instead, which is the stricter of the two answers.
    public static func parse(_ text: String, droppingJunk: Bool) -> ServerFrame? {
        guard let o = JSONValue.tryParse(text), case .object = o else { return nil }
        guard case .string(let t)? = o["t"] else { return nil }
        switch t {
        case "msgs":
            // The envelopes stay raw: the app parses each one, and the ones
            // it cannot read are acked anyway (the TypeScript's `junkKey`).
            guard case .array(let items)? = o["envs"] else { return nil }
            let envs = items
            // `ks` is optional; when present it is a list of numbers, and the
            // app pairs them with the envelopes by position.
            var keys: [Int]?
            if let ks = o["ks"], ks != .null {
                guard case .array(let ns) = ks else { return nil }
                var out = [Int]()
                for n in ns {
                    guard let v = n.numberValue, v >= 0 else { return nil }
                    out.append(Int(v))
                }
                keys = out
            }
            return .messages(envs: envs, keys: keys)
        case "hello":
            guard let device = o["device"]?.stringValue, FieldPattern.isMsgId(device) else { return nil }
            guard case .array(let ds)? = o["devices"] else { return nil }
            var devices = [Hello.Device]()
            for d in ds {
                guard let dev = Hello.Device.parse(d) else { return nil }
                devices.append(dev)
            }
            guard let vapid = o["vapid"]?.stringValue else { return nil }
            var maxFile: Int?
            if let x = o["maxFile"], x != .null {
                guard let n = x.intValue else { return nil }
                maxFile = Int(n)
            }
            var keep: Int?
            if let x = o["keep"], x != .null {
                guard let n = x.intValue else { return nil }
                keep = Int(n)
            }
            var maxGroup: Int?
            if let x = o["maxGroup"], x != .null {
                guard let n = x.intValue else { return nil }
                maxGroup = Int(n)
            }
            // `forgetDays`: the server forgets a device not seen for this
            // many days. A value this app cannot use (0, or one that is not a
            // number) leaves the rule out; it never costs the whole hello
            // (the web reads it the same way).
            var forgetDays: Int?
            if let x = o["forgetDays"], x != .null,
               let n = x.intValue, n > 0 {
                forgetDays = Int(n)
            }
            // `rk` is null or whatever the server holds. Absent means null: the
            // worker always writes the key, and a hello that lacks one is from
            // a server the app does not know, so it is read the way the
            // TypeScript reads `rk: undefined` — nothing published. It is NOT
            // parsed here: a record this app cannot read (one published before
            // hybrid sealing) must not cost the whole hello, and the key ring
            // is the place that knows what to make of it.
            let rk: JSONValue? = (o["rk"] == nil || o["rk"] == .null) ? nil : o["rk"]
            return .hello(Hello(device: device, devices: devices, vapid: vapid, maxFile: maxFile, keep: keep, maxGroup: maxGroup, forgetDays: forgetDays, rk: rk))
        case "rkeys":
            guard let s = o["s"]?.intValue else { return nil }
            let rk: JSONValue? = (o["rk"] == nil || o["rk"] == .null) ? nil : o["rk"]
            return .rkeys(s: Int(s), rk: rk)
        case "error":
            guard let code = o["code"]?.stringValue else { return nil }
            return .error(code: code)
        case "sent":
            guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
            guard let s = o["s"]?.intValue else { return nil }
            return .sent(id: id, s: Int(s))
        case "pushtest":
            guard let s = o["s"]?.intValue else { return nil }
            guard case .array(items: let items)? = o["results"] else { return nil }
            var results = [PushResult]()
            for item in items {
                guard case .object = item else { return nil }
                guard let device = item["device"]?.stringValue, FieldPattern.isMsgId(device) else { return nil }
                guard let host = item["host"]?.stringValue else { return nil }
                guard let status = item["status"]?.intValue else { return nil }
                results.append(PushResult(device: device, host: host, status: Int(status)))
            }
            return .pushtest(s: Int(s), results: results)
        case "unlinked":
            guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
            guard let ts = o["ts"]?.intValue, ts > 0 else { return nil }
            guard let sig = o["sig"]?.stringValue, FieldPattern.isSignature(sig) else { return nil }
            return .unlinked(id: id, ts: ts, sig: sig)
        case "devseen":
            // Another device of the account just connected: its "last seen"
            // was rewritten, so the list this device has is out of date.
            // The id is a device id (the server's own form), and the time is
            // the server's stamp: a value this app cannot use costs the
            // frame, not the connection.
            guard let id = o["id"]?.stringValue, FieldPattern.isDeviceId(id) else { return nil }
            guard let seen = o["seen"]?.intValue, seen >= 0 else { return nil }
            return .devseen(id: id, seen: Int(seen))
        default:
            return nil
        }
    }
}

extension ClientFrame {
    /// `parseClientFrame`: the strict read the server runs, ported so the app
    /// can test its own frames against the same rules the worker applies.
    public static func parse(_ raw: String) -> ClientFrame? {
        guard let o = JSONValue.tryParse(raw), case .object = o else { return nil }
        guard case .string(let t)? = o["t"] else { return nil }
        switch t {
        case "ack":
            guard case .array(let items)? = o["keys"], items.count <= Cha7Protocol.maxAckKeys else { return nil }
            var keys = [AckKey]()
            for key in items {
                guard case .object = key else { return nil }
                guard let from = key["from"]?.stringValue, FieldPattern.isPubkey(from) else { return nil }
                guard let id = key["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
                var k: Int?
                if let raw = key["k"], raw != .null {
                    guard let n = raw.intValue, n >= 0 else { return nil }
                    k = Int(n)
                }
                keys.append(AckKey(from: from, id: id, k: k))
            }
            return .ack(keys: keys)
        case "push":
            if o["endpoint"] == .null || o["endpoint"] == nil { return .pushStop }
            guard let e = o["endpoint"]?.stringValue, e.count <= 1024 else { return nil }
            guard let key = o["p256dh"]?.stringValue, FieldPattern.matches(key, base64Len: 87) else { return nil }
            guard let auth = o["auth"]?.stringValue, FieldPattern.matches(auth, base64Len: 22) else { return nil }
            return .push(endpoint: e, p256dh: key, auth: auth)
        case "unlink":
            guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
            guard let ts = o["ts"]?.intValue, ts > 0 else { return nil }
            guard let sig = o["sig"]?.stringValue, FieldPattern.isSignature(sig) else { return nil }
            return .unlink(id: id, ts: ts, sig: sig)
        case "blobdone":
            guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
            return .blobdone(id: id)
        case "contacts":
            guard let accepted = pubList(o["accepted"]), let blocked = pubList(o["blocked"]) else { return nil }
            let group: [String]
            if o["group"] == nil || o["group"] == .null { group = [] }
            else if let g = pubList(o["group"]) { group = g }
            else { return nil }
            guard accepted.count + blocked.count + group.count <= Cha7Protocol.maxContacts else { return nil }
            return .contacts(accepted: accepted, blocked: blocked, group: group)
        case "away": return .away
        case "here": return .here
        case "pushtest": return .pushtest
        case "self":
            guard let env = Envelope.parse(o["env"] ?? .null), env.from == env.to else { return nil }
            // `retry` is only there when it is true.
            return .selfEnvelope(env, retry: o["retry"] == .bool(true))
        case "rkeys":
            guard case .string(let mode)? = o["mode"], let m = RkeysMode(rawValue: mode) else { return nil }
            guard case .array(let items)? = o["keys"], !items.isEmpty, items.count <= Cha7Protocol.maxRkeys else { return nil }
            var keys = [Rkey]()
            for item in items {
                guard let r = Rkey.parse(item) else { return nil }
                keys.append(r)
            }
            return .rkeys(mode: m, keys: keys)
        case "contact":
            guard let pub = o["pub"]?.stringValue, FieldPattern.isPubkey(pub) else { return nil }
            guard let state = ContactState.parse(o["state"]) else { return nil }
            return .contact(pub: pub, state: state)
        default:
            return nil
        }
    }

    /// `pubList`: a list of pubkeys, capped, or malformed.
    private static func pubList(_ x: JSONValue?) -> [String]? {
        guard case .array(let items)? = x, items.count <= Cha7Protocol.maxContacts else { return nil }
        var out = [String]()
        for item in items {
            guard case .string(let s) = item, FieldPattern.isPubkey(s) else { return nil }
            out.append(s)
        }
        return out
    }
}

// MARK: - Writing

extension ServerFrame {
    /// The wire JSON, in the worker's key order.
    public var json: JSONValue {
        switch self {
        case let .messages(envs, keys):
            var kv: [(key: String, value: JSONValue)] = [("t", .string("msgs")), ("envs", .array(envs))]
            if let keys { kv.append(("ks", .array(keys.map { .number(Double($0)) }))) }
            return .object(kv)
        case let .hello(h):
            return h.json
        case let .rkeys(s, rk):
            return .object([("t", .string("rkeys")), ("s", .number(Double(s))), ("rk", rk ?? .null)])
        case let .error(code):
            return .object([("t", .string("error")), ("code", .string(code))])
        case let .sent(id, s):
            return .object([("t", .string("sent")), ("id", .string(id)), ("s", .number(Double(s)))])
        case let .pushtest(s, results):
            return .object([("t", .string("pushtest")), ("s", .number(Double(s))), ("results", .array(results.map { $0.json }))])
        case let .unlinked(id, ts, sig):
            return .object([("t", .string("unlinked")), ("id", .string(id)), ("ts", .number(Double(ts))), ("sig", .string(sig))])
        case let .devseen(id, seen):
            return .object([("t", .string("devseen")), ("id", .string(id)), ("seen", .number(Double(seen)))])
        }
    }

    public var jsonString: String { JSONValue.stringify(json) }
}

extension ClientFrame {
    /// The wire JSON, in the TypeScript's key order.
    public var json: JSONValue {
        switch self {
        case let .ack(keys):
            return .object([("t", .string("ack")), ("keys", .array(keys.map { $0.json }))])
        case .away: return .object([("t", .string("away"))])
        case .here: return .object([("t", .string("here"))])
        case let .blobdone(id): return .object([("t", .string("blobdone")), ("id", .string(id))])
        case let .push(endpoint, p256dh, auth):
            return .object([("t", .string("push")), ("endpoint", .string(endpoint)), ("p256dh", .string(p256dh)), ("auth", .string(auth))])
        case .pushStop:
            return .object([("t", .string("push")), ("endpoint", .null)])
        case let .unlink(id, ts, sig):
            return .object([("t", .string("unlink")), ("id", .string(id)), ("ts", .number(Double(ts))), ("sig", .string(sig))])
        case .pushtest: return .object([("t", .string("pushtest"))])
        case let .contacts(accepted, blocked, group):
            var kv: [(key: String, value: JSONValue)] = [
                ("t", .string("contacts")),
                ("accepted", .array(accepted.map { .string($0) })),
                ("blocked", .array(blocked.map { .string($0) })),
            ]
            // `...(group.length ? { group } : {})`: an empty list is not sent.
            if !group.isEmpty { kv.append(("group", .array(group.map { .string($0) }))) }
            return .object(kv)
        case let .contact(pub, state):
            return .object([("t", .string("contact")), ("pub", .string(pub)), ("state", state.map { .string($0.rawValue) } ?? .null)])
        case let .selfEnvelope(env, retry):
            // `retry` is only written when it is true.
            return .object([("t", .string("self")), ("env", env.jsonValue)] + (retry ? [("retry", .bool(true))] : []))
        case let .rkeys(mode, keys):
            return .object([("t", .string("rkeys")), ("mode", .string(mode.rawValue)), ("keys", .array(keys.map { $0.json }))])
        }
    }

    public var jsonString: String { JSONValue.stringify(json) }
}
