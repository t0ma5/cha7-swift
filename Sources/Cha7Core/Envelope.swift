// One message on the wire: the envelope, and the two lines of key derivation
// that make it unreadable to the server. Mirrors web/src/lib/e2e.ts and the
// envelope half of shared/src/protocol.ts.
//
//   key, nonce = HKDF-SHA256( X25519(one-time, recipient's rotating key of k)
//                           || X25519(sender's account key, recipient's account key),
//                           info = from, to, k, one-time public key, rotating public key )
//
// The AEAD is XChaCha20-Poly1305 with the header as associated data, so a
// message cannot be moved to another sender, recipient, id, time or key. The
// fields are kept as the base64url strings the wire (and the canonical encoding)
// uses, so signing bytes are read off this struct directly.

import Foundation

public struct Envelope: Sendable, Equatable {
    public var v: Int
    /// 16 random bytes, base64url. Unique per sender.
    public var id: String
    /// Sender Ed25519 public key, base64url.
    public var from: String
    /// Recipient Ed25519 public key = its inbox id.
    public var to: String
    /// Sender clock, ms since epoch.
    public var ts: Int64
    /// Epoch of the recipient's rotating key this is sealed to (0: a handoff
    /// between devices of one account).
    public var k: Int
    /// The sender's one-time X25519 public key for this envelope.
    public var ek: String
    /// The sender's own rotating key and its epoch: how a contact learns it
    /// without asking the server.
    public var re: Int
    public var rk: String
    /// XChaCha20-Poly1305 of the payload, base64url.
    public var ct: String
    /// Ed25519 over `signingBytes`, base64url.
    public var sig: String

    public init(v: Int, id: String, from: String, to: String, ts: Int64, k: Int, ek: String, re: Int, rk: String, ct: String, sig: String) {
        self.v = v
        self.id = id
        self.from = from
        self.to = to
        self.ts = ts
        self.k = k
        self.ek = ek
        self.re = re
        self.rk = rk
        self.ct = ct
        self.sig = sig
    }

    /// Everything except the signature is covered, `to` included.
    public var signingBytes: Data {
        Canonical.bytes(context: Ctx.msg, fields: [String(v), id, from, to, String(ts), String(k), ek, String(re), rk, ct])
    }

    /// The associated data: the same fields, without the ciphertext.
    public var aeadAD: Data {
        Canonical.bytes(context: Ctx.aead, fields: [String(v), id, from, to, String(ts), String(k), ek, String(re), rk])
    }

    public var signatureIsValid: Bool {
        guard let sig = Base64URL.decode(sig), let from = Base64URL.decode(from) else { return false }
        return Identity.verify(signature: sig, message: signingBytes, publicKey: from)
    }

    public enum OpenError: Error, Equatable {
        case notForMe          // `to` is not my key
        case noKey(Int)        // my chain is past epoch k: the message is unreadable, by design
        case cannotDecrypt     // wrong key, tampered ciphertext, or junk
    }

    /// What the payload decrypts to, as bytes: decoding the JSON is Stage 1 of
    /// the port, and keeping it raw means these vectors test crypto, not JSON.
    public func open(recipient: Identity, recipientPub: String, secretFor: (Int) -> Data?) -> Result<Data, OpenError> {
        guard to == recipientPub else { return .failure(.notForMe) }
        guard let ct = Base64URL.decode(ct) else { return .failure(.cannotDecrypt) }
        guard let secret = secretFor(k) else { return .failure(.noKey(k)) }
        guard let derived = messageKey(secret: secret, accountOf: recipient, peerEdB64: from, rotatingB64: rotatingPub(of: secret)) else {
            return .failure(.cannotDecrypt)
        }
        guard let plain = XChaCha20Poly1305.open(ct, key: derived.key, nonce: derived.nonce, ad: aeadAD) else {
            return .failure(.cannotDecrypt)
        }
        return .success(plain)
    }

    /// The recipient's own key of epoch k, recomputed from the secret: `open`
    /// uses this rather than `rk`, so a swapped `rk` breaks the decryption.
    private func rotatingPub(of secret: Data) -> String? {
        guard let pub = Montgomery.publicKey(secret: secret) else { return nil }
        return Base64URL.encode(pub)
    }

    /// The X25519 of the two account keys (the same both ways). Costs a scalar
    /// multiplication, so a real client keeps it per peer like the web does.
    public static func accountSecret(_ id: Identity, peerEdB64: String) -> Data? {
        guard let mine = id.x25519Secret, let peerEd = Base64URL.decode(peerEdB64), peerEd.count == 32,
              let peerU = Montgomery.uCoordinate(ofEdwardsKey: peerEd)
        else { return nil }
        return Montgomery.sharedSecret(secret: mine, u: peerU)
    }

    /// The 32-byte key and 24-byte nonce of one envelope.
    public static func messageKey(oneTimeSecret: Data, rotatingB64: String, account: Data, from: String, to: String, k: Int, ekB64: String) -> (key: Data, nonce: Data)? {
        guard let rotating = Base64URL.decode(rotatingB64),
              let oneTime = Montgomery.sharedSecret(secret: oneTimeSecret, u: rotating)
        else { return nil }
        return key(from: oneTime, account: account, from: from, to: to, k: k, ekB64: ekB64, rotatingB64: rotatingB64)
    }

    /// The same derivation from the recipient's side, where the one-time DH uses
    /// the rotating secret and the public one-time key.
    private func messageKey(secret: Data, accountOf recipient: Identity, peerEdB64: String, rotatingB64: String?) -> (key: Data, nonce: Data)? {
        guard let rotatingB64, let ekBytes = Base64URL.decode(ek),
              let oneTime = Montgomery.sharedSecret(secret: secret, u: ekBytes),
              let account = Envelope.accountSecret(recipient, peerEdB64: peerEdB64)
        else { return nil }
        return Envelope.key(from: oneTime, account: account, from: from, to: to, k: k, ekB64: ek, rotatingB64: rotatingB64)
    }

    private static func key(from oneTime: Data, account: Data, from: String, to: String, k: Int, ekB64: String, rotatingB64: String) -> (key: Data, nonce: Data) {
        var ikm = oneTime
        ikm.append(account)
        let info = Canonical.bytes(context: Ctx.kdf, fields: [from, to, String(k), ekB64, rotatingB64])
        let out = Kdf.hkdfSha256(ikm: ikm, info: info, length: 56)
        return (out.subdata(in: 0..<32), out.subdata(in: 32..<56))
    }

    /// Seal a payload. `oneTimeSecret` is passed in rather than made here so a
    /// test can pin the ciphertext; a client calls `Cha7.randomBytes(32)`.
    public static func seal(
        payload: Data,
        sender: Identity,
        to: String,
        id: String,
        ts: Int64,
        epoch k: Int,
        rotating: String,
        senderEpoch re: Int,
        senderRotating rk: String,
        oneTimeSecret: Data
    ) -> Envelope? {
        guard let ekBytes = Montgomery.publicKey(secret: oneTimeSecret),
              let account = accountSecret(sender, peerEdB64: to),
              let (key, nonce) = messageKey(oneTimeSecret: oneTimeSecret, rotatingB64: rotating, account: account, from: sender.publicKeyB64, to: to, k: k, ekB64: Base64URL.encode(ekBytes))
        else { return nil }
        let header = Envelope(v: 3, id: id, from: sender.publicKeyB64, to: to, ts: ts, k: k, ek: Base64URL.encode(ekBytes), re: re, rk: rk, ct: "", sig: "")
        guard let sealed = try? XChaCha20Poly1305.seal(payload, key: key, nonce: nonce, ad: header.aeadAD) else { return nil }
        var env = header
        env.ct = Base64URL.encode(sealed)
        env.sig = Base64URL.encode(sender.signature(for: env.signingBytes))
        return env
    }
}
