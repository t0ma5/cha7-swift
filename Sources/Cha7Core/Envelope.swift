// One message on the wire: the envelope, and the key derivation that makes it
// unreadable to the server. Mirrors web/src/lib/e2e.ts and the envelope half
// of shared/src/protocol.ts.
//
//   key, nonce = HKDF-SHA256( X25519(one-time, recipient's rotating key of k)
//                           || ML-KEM-768 shared secret (kc, for the recipient's
//                              ML-KEM key of k)
//                           || X25519(sender's account key, recipient's account key),
//                           info = from, to, k, one-time public key, rotating
//                                  X25519 public key, kc, rotating ML-KEM key )
//
// One message is sealed twice over (hybrid): whoever wants the key has to
// break both halves. The AEAD is XChaCha20-Poly1305 with the header as
// associated data, so a message cannot be moved to another sender, recipient,
// id, time or key. The one-time secret is dropped after sealing, so the sender
// cannot open its own envelope later. The fields are kept as the base64url
// strings the wire (and the canonical encoding) uses, so signing bytes are
// read off this struct directly.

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
    public var ts: Int
    /// Epoch of the recipient's rotating keys this is sealed to (0: a handoff
    /// between devices of one account).
    public var k: Int
    /// The sender's one-time X25519 public key for this envelope.
    public var ek: String
    /// ML-KEM-768 ciphertext for the recipient's ML-KEM key of epoch `k`.
    public var kc: String
    /// The sender's own rotating X25519 key and its epoch: how a contact learns
    /// it without asking the server.
    public var re: Int
    public var rk: String
    /// The ML-KEM-768 key that goes with `rk`. It is big (1.6 KB), so it rides
    /// along once per contact and epoch, not in every envelope: without it a
    /// contact goes on using the keys it holds.
    public var rm: String?
    /// XChaCha20-Poly1305 of the padded payload, base64url: one of the
    /// padded sizes (Cha7Protocol.ctChars), never a length of its own.
    public var ct: String
    /// Ed25519 over `signingBytes`, base64url.
    public var sig: String

    public init(v: Int = Cha7Protocol.protocolVersion, id: String, from: String, to: String, ts: Int, k: Int,
                ek: String, kc: String, re: Int, rk: String, rm: String? = nil, ct: String, sig: String) {
        self.v = v
        self.id = id
        self.from = from
        self.to = to
        self.ts = ts
        self.k = k
        self.ek = ek
        self.kc = kc
        self.re = re
        self.rk = rk
        self.rm = rm
        self.ct = ct
        self.sig = sig
    }

    /// Everything except the signature is covered, `to` included.
    public var signingBytes: Data {
        Canonical.bytes(context: Ctx.msg, fields: [String(v), id, from, to, String(ts), String(k), ek, kc, String(re), rk, rm ?? "", ct])
    }

    /// The associated data: the same fields, without the ciphertext.
    public var aeadAD: Data {
        Canonical.bytes(context: Ctx.aead, fields: [String(v), id, from, to, String(ts), String(k), ek, kc, String(re), rk, rm ?? ""])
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
    ///
    /// The padding comes off before the bytes are handed back: what the
    /// caller gets is the payload, not the frame. The frame is checked only
    /// after the cipher accepted all of it, so there is nothing to probe.
    ///
    /// `keysFor(k)` answers my keys of the epoch the envelope names: the
    /// recipient's own X25519 secret AND its ML-KEM key, never what the
    /// envelope says they are (`rk`, `rm`), so a swapped key breaks the
    /// decryption. A changed `kc` still decapsulates, to a secret nobody else
    /// has: the cipher is what refuses it then.
    public func open(recipient: Identity, recipientPub: String, keysFor: (Int) -> KeyPair?) -> Result<Data, OpenError> {
        guard to == recipientPub else { return .failure(.notForMe) }
        guard let mine = keysFor(k) else { return .failure(.noKey(k)) }
        guard let ctBytes = Base64URL.decode(ct),
              Cha7Protocol.padBuckets.contains(ctBytes.count - Cha7Protocol.aeadTagBytes),
              let kcBytes = Base64URL.decode(kc), kcBytes.count == MLKEM.ciphertextBytes,
              let ekBytes = Base64URL.decode(ek),
              let oneTime = Montgomery.sharedSecret(secret: mine.x, u: ekBytes),
              let account = Envelope.accountSecret(recipient, peerEdB64: from),
              let kem = try? MLKEM.decapsulate(kcBytes, with: mine.kem)
        else { return .failure(.cannotDecrypt) }
        let derived = Envelope.messageKey(oneTime: oneTime, kem: kem, account: account, from: from, to: to, k: k,
                                          ekB64: ek, kcB64: kc, toKeys: mine.pub)
        guard let padded = XChaCha20Poly1305.open(ctBytes, key: derived.key, nonce: derived.nonce, ad: aeadAD) else {
            return .failure(.cannotDecrypt)
        }
        // The padding is checked only after the cipher accepted the whole
        // frame: nothing to probe.
        guard let plain = Cha7Padding.unpad(padded) else { return .failure(.cannotDecrypt) }
        return .success(plain)
    }

    /// The X25519 of the two account keys (the same both ways). Costs a scalar
    /// multiplication, so a real client keeps it per peer like the web does.
    public static func accountSecret(_ id: Identity, peerEdB64: String) -> Data? {
        guard let mine = id.x25519Secret, let peerEd = Base64URL.decode(peerEdB64), peerEd.count == 32,
              let peerU = Montgomery.uCoordinate(ofEdwardsKey: peerEd)
        else { return nil }
        return Montgomery.sharedSecret(secret: mine, u: peerU)
    }

    /// The 32-byte key and 24-byte nonce of one envelope. Both public keys of
    /// the recipient and the ML-KEM ciphertext are bound in, so the key belongs
    /// to this exchange and no other.
    public static func messageKey(oneTime: Data, kem: Data, account: Data, from: String, to: String, k: Int,
                                  ekB64: String, kcB64: String, toKeys: PubKeys) -> (key: Data, nonce: Data) {
        var ikm = oneTime
        ikm.append(kem)
        ikm.append(account)
        let info = Canonical.bytes(context: Ctx.kdf, fields: [from, to, String(k), ekB64, toKeys.x, kcB64, toKeys.m])
        let out = Kdf.hkdfSha256(ikm: ikm, info: info, length: 56)
        return (out.subdata(in: 0..<32), out.subdata(in: 32..<56))
    }

    /// Seal a payload to `toKeys`, the recipient's public keys of epoch `k`
    /// (verified by the caller).
    ///
    /// The payload is padded to one of the fixed sizes first (Cha7Padding),
    /// so the size of the envelope says little about what is inside it. A
    /// payload over the limit cannot be padded, and there is no envelope.
    ///
    /// `oneTimeSecret` is passed in rather than made here so a test can pin the
    /// ciphertext; a client calls `cha7RandomBytes(32)`. `kem` is the
    /// encapsulation for `toKeys.m` — nil makes one here, with fresh randomness
    /// inside, as the web client's is. A recipient without an ML-KEM key gets
    /// nothing: X25519 alone is never enough again.
    public static func seal(
        payload: Data,
        sender: Identity,
        to: String,
        id: String,
        ts: Int,
        epoch k: Int,
        toKeys: PubKeys,
        senderEpoch re: Int,
        senderRotating rk: String,
        senderRotatingKem rm: String? = nil,
        oneTimeSecret: Data,
        kem: (ciphertext: Data, sharedSecret: Data)? = nil
    ) -> Envelope? {
        guard let ekBytes = Montgomery.publicKey(secret: oneTimeSecret),
              let padded = Cha7Padding.pad(payload),
              let account = accountSecret(sender, peerEdB64: to),
              let toX = Base64URL.decode(toKeys.x), toX.count == 32,
              let oneTime = Montgomery.sharedSecret(secret: oneTimeSecret, u: toX)
        else { return nil }
        let encapsulation: (ciphertext: Data, sharedSecret: Data)
        if let kem {
            encapsulation = kem
        } else {
            guard let made = try? MLKEM.encapsulate(to: Base64URL.decode(toKeys.m) ?? Data()) else { return nil }
            encapsulation = made
        }
        let header = Envelope(v: Cha7Protocol.protocolVersion, id: id, from: sender.publicKeyB64, to: to, ts: ts, k: k,
                              ek: Base64URL.encode(ekBytes), kc: Base64URL.encode(encapsulation.ciphertext),
                              re: re, rk: rk, rm: rm, ct: "", sig: "")
        let derived = messageKey(oneTime: oneTime, kem: encapsulation.sharedSecret, account: account,
                                 from: header.from, to: to, k: k, ekB64: header.ek, kcB64: header.kc, toKeys: toKeys)
        guard let sealed = try? XChaCha20Poly1305.seal(padded, key: derived.key, nonce: derived.nonce, ad: header.aeadAD) else { return nil }
        var env = header
        env.ct = Base64URL.encode(sealed)
        env.sig = Base64URL.encode(sender.signature(for: env.signingBytes))
        return env
    }
}
