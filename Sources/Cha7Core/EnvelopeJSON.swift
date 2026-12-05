// Envelopes as the wire sends them: the JSON an inbox holds and the socket
// pushes. The struct lives in Envelope.swift; this is `parseEnvelope` from
// shared/src/protocol.ts — the strict shape check that answers null for
// anything that is not exactly twelve fields of the right shape (thirteen when
// the sender's ML-KEM key rides along).
//
// The vectors' `envelope_rejects` section is a test of this function and
// nothing else: version 3, an extra key, a ts that is a string. A client that
// is loose here accepts a body the server would have refused, and then fails
// somewhere worse: at the signature.

import Foundation

extension Envelope {
    /// The strict shape check (`parseEnvelope`): a clean copy or nil.
    public static func parse(_ json: String) -> Envelope? {
        guard let root = JSONValue.tryParse(json) else { return nil }
        return parse(root)
    }

    /// The same, from bytes; nil if they are not even valid UTF-8 JSON.
    public static func parse(bytes: [UInt8]) -> Envelope? {
        guard let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        return parse(text)
    }

    public static func parse(_ root: JSONValue) -> Envelope? {
        guard case .object(let kv) = root, kv.count == 12 || kv.count == 13 else { return nil }
        let o = root
        guard let v = o["v"]?.intValue, v == Int64(Cha7Protocol.protocolVersion) else { return nil }
        guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
        guard let from = o["from"]?.stringValue, FieldPattern.isPubkey(from) else { return nil }
        guard let to = o["to"]?.stringValue, FieldPattern.isPubkey(to) else { return nil }
        guard let ts = o["ts"]?.intValue, ts > 0 else { return nil }
        guard let k = o["k"]?.intValue, k >= Int64(Cha7Protocol.handoffEpoch) else { return nil }
        guard let ek = o["ek"]?.stringValue, FieldPattern.isPubkey(ek) else { return nil }
        guard let kc = o["kc"]?.stringValue, FieldPattern.isMCt(kc) else { return nil }
        guard let re = o["re"]?.intValue, re > Int64(Cha7Protocol.handoffEpoch) else { return nil }
        guard let rk = o["rk"]?.stringValue, FieldPattern.isPubkey(rk) else { return nil }
        // The thirteenth field is the sender's ML-KEM key, and it is there or
        // it is not: twelve keys with an `rm` in them is not an envelope.
        let rm: String?
        if kv.count == 13 {
            guard let m = o["rm"]?.stringValue, FieldPattern.isMKey(m) else { return nil }
            rm = m
        } else {
            guard o["rm"] == nil else { return nil }
            rm = nil
        }
        guard case .string(let ct)? = o["ct"], FieldPattern.isCiphertext(ct) else { return nil }
        guard let sig = o["sig"]?.stringValue, FieldPattern.isSignature(sig) else { return nil }
        return Envelope(v: Cha7Protocol.protocolVersion, id: id, from: from, to: to, ts: Int(ts), k: Int(k),
                        ek: ek, kc: kc, re: Int(re), rk: rk, rm: rm, ct: ct, sig: sig)
    }

    /// The wire JSON of an envelope the app made. Field order is the
    /// interface's order in the TypeScript; the worker only reads keys, but
    /// the byte-exactness tests compare stringify output, so the order is kept.
    public func jsonString() -> String { JSONValue.stringify(jsonValue) }
}

extension Envelope {
    /// The envelope as a JSON tree, in the interface's field order. The
    /// signature is part of it: this is the whole wire object.
    public var jsonValue: JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("v", .number(Double(v))), ("id", .string(id)), ("from", .string(from)), ("to", .string(to)),
            ("ts", .number(Double(ts))), ("k", .number(Double(k))), ("ek", .string(ek)), ("kc", .string(kc)),
            ("re", .number(Double(re))), ("rk", .string(rk)),
        ]
        if let rm { kv.append(("rm", .string(rm))) }
        kv.append(("ct", .string(ct)))
        kv.append(("sig", .string(sig)))
        return .object(kv)
    }
}
