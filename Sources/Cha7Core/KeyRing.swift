// This device's rotating keys (forward secrecy, see e2e.ts and
// shared/src/rkey.ts): the chain all my devices share, what the server holds
// of it, and the rotating keys of the people I write to. Mirrors
// web/src/lib/keys.ts.
//
// The chain lives in the store under "fs" as { e, ck, ok }: the chain key
// `ck` of the oldest epoch `e` still needed. Later epochs are worked out
// from it; moving it on (prune) is what deletes old keys. Nothing here
// talks to the network: `sync` says what to send (the driver sends it).
//
// Where a chain comes from:
//  - a device link or a backup carries it (the usual way to a second
//    device);
//  - the first device of an account makes one and publishes it with `first`,
//    which the inbox takes only while it holds none. If two devices try at
//    once, one is refused and asks the other;
//  - a device that has the account key but no chain (it was in use before
//    rotating keys existed, and another device of the account made the
//    chain first) asks my other devices: `keys` payloads `ask` / `give`, the
//    answer sealed to a one-time key of the asking device;
//  - if no other device is left (or nothing usable is published any more),
//    the device starts a new chain and publishes it with `reset`.

import Foundation

/// Where the keys are kept. The TypeScript's `KeyStore` (IndexedDB kv; a Map
/// in the tests).
///
/// The values are JSON: the web client stores the chain key as bytes (a
/// `Uint8Array` in IndexedDB), and this one stores it base64url — the
/// store is this device's own, and nothing outside it reads the bytes.
public protocol KeyStore: Sendable {
    func get(_ key: String) async -> JSONValue?
    func set(_ key: String, _ value: JSONValue) async
    func del(_ key: String) async
}

/// The store the app uses in production (SQLite/Keychain) is plugged in
/// here; the tests use `MemoryKeyStore`.
public actor MemoryKeyStore: KeyStore {
    private var values: [String: JSONValue] = [:]

    public init() {}

    public func get(_ key: String) async -> JSONValue? { values[key] }

    public func set(_ key: String, _ value: JSONValue) async { values[key] = value }

    public func del(_ key: String) async { values.removeValue(forKey: key) }

    /// Everything in the store, for a test that looks at it.
    public var all: [String: JSONValue] { values }
}

/// The state of this device's keys (the TypeScript's `KeyState`).
public enum KeyState: String, Sendable, Equatable {
    /// This device can open what arrives.
    case ready
    /// It asked another device of the account for the chain.
    case waiting
    /// Neither yet.
    case starting
}

/// What to do after looking at the server's state: publish keys, and/or ask
/// my other devices with this one-time key.
public struct KeyNext: Sendable, Equatable {
    /// The `rkeys` frame to send (the TS's `Next.publish`).
    public var publish: ClientFrame?
    /// The one-time public key to ask my other devices with (the TS's
    /// `Next.ask`).
    public var ask: String?

    public init(publish: ClientFrame? = nil, ask: String? = nil) {
        self.publish = publish
        self.ask = ask
    }

    public static let none = KeyNext()
}

/// This device's rotating keys.
public actor KeyRing {
    /// The chain key of the oldest epoch `epoch` still held.
    private var chain: Chain?
    /// A chain made here whose publish the server hasn't confirmed. Not used
    /// for anything until it has.
    private var trial: Chain?
    /// The pending ask: the one-time key the answer would be sealed to, and
    /// when it last went out.
    private var asking: StoredAsk?
    /// What the inbox said it holds (signature checked), and whether this is
    /// the account's only device.
    private var srv: RkeyState?
    private var secrets: [Int: Data] = [:]
    private var pubs: [Int: String] = [:]
    private var peers: [String: PeerKey] = [:]
    /// One-time keys already answered this session (a replayed ask gets
    /// nothing new).
    private var given: Set<String> = []

    /// Called when this device got its chain by making it or by a handoff
    /// (not from a link or backup).
    public var onNew: (@Sendable () -> Void)?

    private let me: Identity
    private let store: KeyStore

    private struct StoredAsk: Sendable {
        /// One-time X25519 secret the answer is sealed to.
        let hx: Data
        /// When the ask last went out.
        var at: Double
    }

    /// A rotating key of someone else: epoch, public key, and the time of
    /// the envelope (or lookup) it came with.
    private struct PeerKey: Sendable {
        let e: Int
        let x: String
        let at: Double
    }

    public init(me: Identity, store: KeyStore) {
        self.me = me
        self.store = store
    }

    // ---------- the store's keys ----------

    private static let chainSlot = "fs"
    private static let askSlot = "fsAsk"
    private static func peerSlot(_ pub: String) -> String { "rk:\(pub)" }

    /// An unanswered ask is repeated after this long (the first one waits on
    /// the server for my other devices anyway).
    public static let askAgainMs: Double = 24 * 3600_000

    // ---------- loading ----------

    public func load() async {
        if let c = await store.get(Self.chainSlot),
           let e = c["e"]?.intValue, e > 0,
           let ck = c["ck"]?.stringValue, let ckBytes = Base64URL.decode(ck), ckBytes.count == 32 {
            let stored = Chain(epoch: Int(e), chainKey: ckBytes)
            if c["ok"]?.boolValue == true { chain = stored } else { trial = stored }
        }
        if let a = await store.get(Self.askSlot),
           let hx = a["hx"]?.stringValue, let hxBytes = Base64URL.decode(hx), hxBytes.count == 32 {
            asking = StoredAsk(hx: hxBytes, at: a["at"]?.numberValue ?? 0)
        }
    }

    /// This device can seal and open messages.
    public var ready: Bool { chain != nil }

    /// No chain here, and another device has to hand it over.
    public var waiting: Bool { chain == nil && asking != nil }

    // ---------- my own rotating key ----------

    /// My own rotating key of the current epoch: what an envelope to myself
    /// is sealed to, and what every envelope announces as mine. Without a
    /// chain it is the one the server holds (only good for asking my other
    /// devices).
    public func mine(now: Double) -> (e: Int, x: String)? {
        guard let chain else {
            guard let srv, Cha7Protocol.rkeyUsable(srv.key.epoch, now: now) else { return nil }
            return (srv.key.epoch, srv.key.x)
        }
        let e = max(Cha7Protocol.epochOf(now), chain.epoch)
        if let x = pubs[e] { return (e, x) }
        guard let x = RotatingKeys.publicKey(chain, e) else { return nil }
        if pubs.count > 100 { pubs.removeAll() }
        pubs[e] = x
        return (e, x)
    }

    /// My X25519 secret for epoch `k` (0: the one-time key of a handoff I
    /// asked for). nil: gone, or never mine.
    public func secretFor(_ k: Int, now: Double) -> Data? {
        if k == Cha7Protocol.handoffEpoch { return asking?.hx }
        // Nothing is ever sealed to an epoch further ahead than what gets
        // published.
        guard let chain, k <= Cha7Protocol.epochOf(now) + Cha7Protocol.rkeyAhead + 2 else { return nil }
        if let hit = secrets[k] { return hit }
        guard let s = RotatingKeys.secret(chain, k) else { return nil }
        if secrets.count > 200 { secrets.removeAll() }
        secrets[k] = s
        return s
    }

    // ---------- the server's state and mine ----------

    /// Does the server's record belong to chain `c`? nil: can't tell (it is
    /// older than what `c` still holds).
    private func fits(_ c: Chain, _ srv: Rkey) -> Bool? {
        if srv.epoch < c.epoch { return nil }
        return RotatingKeys.publicKey(c, srv.epoch) == srv.x
    }

    private func records(_ c: Chain, from: Int, to: Int) -> [Rkey] {
        var out: [Rkey] = []
        var at = RotatingKeys.chain(c, at: from)
        var e = from
        while e <= to, let current = at {
            if let r = RotatingKeys.signRkey(me, chain: current, epoch: e) {
                out.append(Rkey(epoch: r.e, x: r.x, sig: r.sig))
            }
            at = RotatingKeys.chain(current, at: e + 1)
            e += 1
        }
        return out
    }

    /// More epochs for the server, once it runs low (about once a week).
    private func topUp(now: Double) -> ClientFrame? {
        guard let chain else { return nil }
        let cur = max(Cha7Protocol.epochOf(now), chain.epoch)
        let have = srv?.to ?? 0
        if have >= cur + Cha7Protocol.rkeyAhead - Cha7Protocol.rkeyTopup { return nil }
        let keys = records(chain, from: max(cur, have + 1), to: cur + Cha7Protocol.rkeyAhead)
        return .rkeys(mode: .add, keys: keys)
    }

    private func confirm(_ c: Chain) async {
        chain = c
        trial = nil
        asking = nil
        secrets.removeAll()
        pubs.removeAll()
        await store.set(Self.chainSlot, .object([
            ("e", .number(Double(c.epoch))),
            ("ck", .string(Base64URL.encode(c.chainKey))),
            ("ok", .bool(true)),
        ]))
        await store.del(Self.askSlot)
        onNew?()
    }

    /// Compares what the inbox holds (`raw`: the `rk` of its hello, or of its
    /// answer to my `rkeys` frame) with what this device has, and says what
    /// to send.
    ///
    /// `alone`: the account has no other device. `reply`: this is the answer
    /// to a publish, so nothing is published again on it.
    public func sync(raw: JSONValue?, alone: Bool, now: Double, reply: Bool = false) async -> KeyNext {
        var srv: RkeyState?
        if let parsed = RkeyState.parse(raw) {
            // `verifyRkey(this.me.pub, parsed)`: the record has to be the
            // account's own, signed by it.
            if RotatingKeys.verifyRkey(pub: me.publicKeyB64, e: parsed.key.epoch, x: parsed.key.x, sig: parsed.key.sig) {
                srv = parsed
            }
        }
        self.srv = srv
        if let chain {
            if srv == nil || fits(chain, srv!.key) != false {
                return reply ? KeyNext.none : KeyNext(publish: topUp(now: now))
            }
            // Two chains for one account (should not happen): the published
            // one is the account's.
            self.chain = nil
            secrets.removeAll()
            pubs.removeAll()
            await store.del(Self.chainSlot)
        }
        if let trial, let srv, fits(trial, srv.key) == true {
            // The chain started on this device.
            await confirm(trial)
            return reply ? KeyNext.none : KeyNext(publish: topUp(now: now))
        }
        if reply && srv == nil {
            // The publish wasn't taken and nothing is there: the next
            // connect tries again.
            return KeyNext.none
        }
        if srv == nil { return await begin(mode: .first, now: now) }
        // Nobody else can have the chain (or nothing usable is published any
        // more): start over.
        if !reply && (alone || !Cha7Protocol.rkeyUsable(srv!.key.epoch, now: now)) {
            return await begin(mode: .reset, now: now)
        }
        return await askOthers(now: now)
    }

    private func begin(mode: RkeysMode, now: Double) async -> KeyNext {
        // `first` reuses a chain made earlier: if that publish did arrive,
        // the next hello confirms it.
        let c = (mode == .first && trial != nil) ? trial! : Chain.fresh(now: now)
        trial = c
        await store.set(Self.chainSlot, .object([
            ("e", .number(Double(c.epoch))),
            ("ck", .string(Base64URL.encode(c.chainKey))),
            ("ok", .bool(false)),
        ]))
        let cur = max(Cha7Protocol.epochOf(now), c.epoch)
        let keys = records(c, from: cur, to: cur + Cha7Protocol.rkeyAhead)
        return KeyNext(publish: .rkeys(mode: mode, keys: keys))
    }

    private func askOthers(now: Double) async -> KeyNext {
        if trial != nil {
            trial = nil
            await store.del(Self.chainSlot)
        }
        if asking == nil {
            asking = StoredAsk(hx: cha7RandomBytes(32), at: 0)
        }
        if now - asking!.at < Self.askAgainMs { return KeyNext.none }
        asking!.at = now
        await store.set(Self.askSlot, .object([
            ("hx", .string(Base64URL.encode(asking!.hx))),
            ("at", .number(asking!.at)),
        ]))
        guard let hxPub = Montgomery.publicKey(secret: asking!.hx) else { return KeyNext.none }
        return KeyNext(ask: Base64URL.encode(hxPub))
    }

    /// The ask could not be sent: try again on the next connect.
    public func askFailed() async {
        guard asking != nil else { return }
        asking!.at = 0
        await store.set(Self.askSlot, .object([
            ("hx", .string(Base64URL.encode(asking!.hx))),
            ("at", .number(asking!.at)),
        ]))
    }

    /// Another device of mine asks for the chain: the answer, or nil (no
    /// chain here, or already answered).
    public func give(_ hx: String) -> Payload.KeysPayload? {
        guard let chain, !given.contains(hx) else { return nil }
        if given.count > 100 { given.removeAll() }
        given.insert(hx)
        return .give(e: chain.epoch, ck: Base64URL.encode(chain.chainKey))
    }

    /// The chain another device of mine handed over. false: not wanted, or
    /// not the published one.
    public func install(_ p: Payload.KeysPayload) async -> Bool {
        guard case let .give(e, ckB64) = p else { return false }
        guard chain == nil, asking != nil, let ck = Base64URL.decode(ckB64), ck.count == 32 else { return false }
        let c = Chain(epoch: e, chainKey: ck)
        if let srv, fits(c, srv.key) == false { return false }
        await confirm(c)
        return true
    }

    /// Deletes the keys of epochs no message can still arrive for: the chain
    /// moves on to the oldest epoch still needed and the old chain key is
    /// overwritten. `keepMs`: how long the server holds undelivered
    /// messages.
    ///
    /// Call only when the clock is known to be right (just after the inbox
    /// accepted a signed connect): a clock far in the future would delete
    /// keys that are still needed.
    public func prune(now: Double, keepMs: Double) async {
        guard let chain else { return }
        let oldest = Rkey.oldestNeeded(now: now, keepMs: keepMs)
        if oldest <= chain.epoch { return }
        guard let next = RotatingKeys.chain(chain, at: oldest) else { return }
        self.chain = next
        for k in secrets.keys where k < oldest { secrets.removeValue(forKey: k) }
        await store.set(Self.chainSlot, .object([
            ("e", .number(Double(next.epoch))),
            ("ck", .string(Base64URL.encode(next.chainKey))),
            ("ok", .bool(true)),
        ]))
    }

    // ---------- other people's rotating keys ----------

    /// A contact's rotating key, as announced in an envelope they signed (or
    /// as looked up). Kept if it is usable now and newer than what is
    /// known.
    public func learn(pub: String, e: Int, x: String, at: Double, now: Double) async {
        guard pub != me.publicKeyB64, Cha7Protocol.rkeyUsable(e, now: now) else { return }
        if let cur = peers[pub], e < cur.e || (e == cur.e && (x == cur.x || at <= cur.at)) { return }
        if peers.count > 5000 { peers.removeAll() }
        peers[pub] = PeerKey(e: e, x: x, at: at)
        await store.set(Self.peerSlot(pub), .object([
            ("e", .number(Double(e))),
            ("x", .string(x)),
            ("at", .number(at)),
        ]))
    }

    /// A looked-up record: taken only if `pub` signed it and it is usable
    /// now.
    public func learnRecord(pub: String, raw: JSONValue?, now: Double) async -> Bool {
        guard let r = Rkey.parse(raw) else { return false }
        guard RotatingKeys.verifyRkey(pub: pub, e: r.epoch, x: r.x, sig: r.sig) else { return false }
        guard Cha7Protocol.rkeyUsable(r.epoch, now: now) else { return false }
        await learn(pub: pub, e: r.epoch, x: r.x, at: now, now: now)
        return true
    }

    /// The key to seal to for `pub`, if one that may still be used is known.
    public func peer(_ pub: String, now: Double) async -> (e: Int, x: String)? {
        var k = peers[pub]
        if k == nil {
            if let saved = await store.get(Self.peerSlot(pub)),
               let e = saved["e"]?.intValue,
               let x = saved["x"]?.stringValue {
                k = PeerKey(e: Int(e), x: x, at: saved["at"]?.numberValue ?? 0)
                peers[pub] = k!
            }
        }
        guard let key = k, Cha7Protocol.rkeyUsable(key.e, now: now) else { return nil }
        return (key.e, key.x)
    }

    /// The server said this key is too old (or the contact started over):
    /// look it up again next time.
    public func forgetPeer(_ pub: String) async {
        peers.removeValue(forKey: pub)
        await store.del(Self.peerSlot(pub))
    }
}
