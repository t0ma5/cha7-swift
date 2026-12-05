// A published rotating key: the account's X25519 key AND its ML-KEM-768 key of
// one epoch, both under one signature of its identity key (shared/src/rkey.ts).
// The signing and the chain are in Keys.swift; this is the record's shape, its
// strict parser, and the two questions the app asks a list of them.

import Foundation

/// `{ e, x, m, sig }`: epoch, X25519 public key (base64url), ML-KEM-768 public
/// key (base64url), and the Ed25519 signature over `Cha7Protocol`'s rkey
/// context with the account's pubkey in it — ONE signature over both keys, so
/// neither can be swapped for another.
public struct Rkey: Sendable, Equatable {
    public var epoch: Int
    public var x: String
    /// The ML-KEM-768 public key of the epoch, base64url (1579 characters).
    public var m: String
    public var sig: String

    public init(epoch: Int, x: String, m: String, sig: String) {
        self.epoch = epoch
        self.x = x
        self.m = m
        self.sig = sig
    }

    public var json: JSONValue {
        .object([("e", .number(Double(epoch))), ("x", .string(x)), ("m", .string(m)), ("sig", .string(sig))])
    }

    /// `parseRkey`: strict. The signature is checked by whoever uses the key,
    /// not here; this only refuses a shape that could not carry one. A record
    /// without an ML-KEM key is not a record: it was published by an app from
    /// before hybrid sealing.
    public static func parse(_ v: JSONValue?) -> Rkey? {
        guard let v, case .object = v else { return nil }
        guard let e = v["e"]?.intValue, e > Int64(Cha7Protocol.handoffEpoch) else { return nil }
        guard let x = v["x"]?.stringValue, FieldPattern.isXKey(x) else { return nil }
        guard let m = v["m"]?.stringValue, FieldPattern.isMKey(m) else { return nil }
        guard let sig = v["sig"]?.stringValue, FieldPattern.isSignature(sig) else { return nil }
        return Rkey(epoch: Int(e), x: x, m: m, sig: sig)
    }

    /// `rkeyWithoutPq`: a record published by an app from before hybrid
    /// sealing — a valid X25519 key and NO ML-KEM key at all (an `m` that is
    /// present but null is not this). Nothing is ever sealed to it; the sender
    /// is told that the other side has to update.
    public static func withoutPq(_ v: JSONValue?) -> Bool {
        guard let v, case .object = v else { return false }
        guard let x = v["x"]?.stringValue, FieldPattern.isXKey(x) else { return false }
        return v["m"] == nil
    }
}

/// What an inbox tells its owner about the published keys: one record and the
/// last epoch it holds. (`Rkey & { to }` in the TypeScript.)
public struct RkeyState: Sendable, Equatable {
    public var key: Rkey
    /// The last epoch stored, so the owner knows how far ahead it published.
    public var to: Int

    public init(key: Rkey, to: Int) {
        self.key = key
        self.to = to
    }

    public var json: JSONValue {
        // The key's four fields first, then `to`: the key order of the
        // TypeScript's spread, which is what goes on the wire.
        var kv: [(key: String, value: JSONValue)] = [
            ("e", .number(Double(key.epoch))), ("x", .string(key.x)), ("m", .string(key.m)), ("sig", .string(key.sig)),
        ]
        kv.append(("to", .number(Double(to))))
        return .object(kv)
    }

    /// `parseRkeyState`: a record, plus a `to` that is at least its epoch.
    public static func parse(_ v: JSONValue?) -> RkeyState? {
        guard let key = Rkey.parse(v), let to = v?["to"]?.intValue, to >= Int64(key.epoch) else { return nil }
        return RkeyState(key: key, to: Int(to))
    }
}

extension Rkey {
    /// The record a sender should use now: the key of the current epoch, or
    /// the newest older one still usable. nil: nothing usable is published
    /// (`currentRkey`). The chain of keys the app holds is walked with
    /// `RotatingKeys.keyPair`, which takes the whole `Chain`.
    public static func current(_ list: [Rkey], now: Double) -> Rkey? {
        let cur = Cha7Protocol.epochOf(now)
        var best: Rkey?
        for r in list where r.epoch <= cur && Cha7Protocol.rkeyUsable(r.epoch, now: now) {
            if best == nil || r.epoch > best!.epoch { best = r }
        }
        return best
    }

    /// The oldest epoch whose private key must still be kept: every older one
    /// is past expiry + the server's retention + the margin, so no message
    /// sealed to it can still arrive (`oldestNeeded`).
    public static func oldestNeeded(now: Double, keepMs: Double) -> Int {
        max(1, Int(floor((now - Cha7Protocol.rkeyGraceMs - keepMs - Cha7Protocol.rkeyMarginMs) / Cha7Protocol.rotateMs)))
    }
}
