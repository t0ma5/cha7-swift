// REMOVE AFTER 2026-12-17: delete this file and the place that calls it
// (InboxDriver's `handleMessages`, marked with the same words), and
// scripts/legacy-test.ts on the web side.
//
// Envelopes of protocol v3 (sealed with X25519 only, before hybrid sealing)
// that were already waiting in an inbox when the update went out. They can
// still be opened for `Cha7Protocol.legacyWindowMs` after the cutoff; then they
// are junk like any other envelope of an old version. Nothing is ever SENT in
// v3, and the server takes no new v3 envelope. Mirrors web/src/lib/legacy.ts.

import Foundation

public struct LegacyEnvelope: Sendable, Equatable {
    public static let version = 3

    public var id: String
    public var from: String
    public var to: String
    public var ts: Int
    public var k: Int
    public var ek: String
    public var re: Int
    public var rk: String
    public var ct: String
    public var sig: String

    /// Is the window still open? The web client's first line of `openOld`.
    public static func isOpen(now: Double) -> Bool { now < Cha7Protocol.legacyEndMs }

    /// `parseOld`: exactly eleven fields, version 3, and NO key handoff (epoch
    /// 0) — a device asks again in the new format.
    public static func parse(_ root: JSONValue) -> LegacyEnvelope? {
        guard case .object(let kv) = root, kv.count == 11 else { return nil }
        let o = root
        guard o["v"]?.intValue == Int64(Self.version) else { return nil }
        guard let id = o["id"]?.stringValue, FieldPattern.isMsgId(id) else { return nil }
        guard let from = o["from"]?.stringValue, FieldPattern.isPubkey(from) else { return nil }
        guard let to = o["to"]?.stringValue, FieldPattern.isPubkey(to) else { return nil }
        guard let ts = o["ts"]?.intValue, ts > 0 else { return nil }
        guard let k = o["k"]?.intValue, k > Int64(Cha7Protocol.handoffEpoch) else { return nil }
        guard let ek = o["ek"]?.stringValue, FieldPattern.isXKey(ek) else { return nil }
        guard let re = o["re"]?.intValue, re > Int64(Cha7Protocol.handoffEpoch) else { return nil }
        guard let rk = o["rk"]?.stringValue, FieldPattern.isXKey(rk) else { return nil }
        guard case .string(let ct)? = o["ct"], FieldPattern.isCiphertext(ct) else { return nil }
        guard let sig = o["sig"]?.stringValue, FieldPattern.isSignature(sig) else { return nil }
        return LegacyEnvelope(id: id, from: from, to: to, ts: Int(ts), k: Int(k), ek: ek, re: Int(re), rk: rk, ct: ct, sig: sig)
    }

    /// The nine header fields, as the v3 canonical encodings take them.
    private var header: [String] {
        [String(Self.version), id, from, to, String(ts), String(k), ek, String(re), rk]
    }

    /// The signature is over the header and the ciphertext, under the message
    /// context (unchanged since v1).
    public var signingBytes: Data {
        Canonical.bytes(context: Ctx.msg, fields: header + [ct])
    }

    /// The associated data of v3: the header alone.
    public var aeadAD: Data {
        Canonical.bytes(context: Ctx.aeadV3, fields: header)
    }

    public var signatureIsValid: Bool {
        guard let sigBytes = Base64URL.decode(sig), let pub = Base64URL.decode(from) else { return false }
        return Identity.verify(signature: sigBytes, message: signingBytes, publicKey: pub)
    }

    /// The payload, opened with my keys of epoch `k`. nil: it does not decrypt.
    public func open(recipient: Identity, keys: KeyPair) -> Data? {
        guard let ctBytes = Base64URL.decode(ct), ctBytes.count >= 17,
              let ekBytes = Base64URL.decode(ek),
              let oneTime = Montgomery.sharedSecret(secret: keys.x, u: ekBytes),
              let account = Envelope.accountSecret(recipient, peerEdB64: from)
        else { return nil }
        var ikm = oneTime
        ikm.append(account)
        let info = Canonical.bytes(context: Ctx.kdfV3, fields: [from, to, String(k), ek, keys.pub.x])
        let out = Kdf.hkdfSha256(ikm: ikm, info: info, length: 56)
        return XChaCha20Poly1305.open(ctBytes, key: out.subdata(in: 0..<32), nonce: out.subdata(in: 32..<56), ad: aeadAD)
    }
}
