// The account key, and the chain of rotating keys that gives cha7 its (light)
// forward secrecy. Mirrors web/src/lib/identity.ts, web/src/lib/e2e.ts and
// shared/src/rkey.ts.
//
// One 32-byte seed is the whole account. Ed25519 signs with it; the same seed,
// hashed and clamped, is the X25519 secret (Montgomery) used for encryption. In
// macOS this seed belongs in the Keychain, not in a table.

import CryptoKit
import Foundation

/// The user's identity: one seed, two uses.
public struct Identity: Sendable, Equatable {
    public let seed: Data
    /// The deterministic signer: the seed hashed once, its scalar and nonce
    /// prefix split apart, and its public key already multiplied out.
    private let signer: Ed25519Signer
    /// CryptoKit's copy, used only to check signatures other people made.
    private let signing: Curve25519.Signing.PrivateKey

    public enum KeyError: Error { case badLength }

    /// Two identities are the same when the seed is: CryptoKit's key type has no
    /// `==` of its own, and the seed is the only state that matters.
    public static func == (lhs: Identity, rhs: Identity) -> Bool { lhs.seed == rhs.seed }

    public init(seed: Data) throws {
        guard seed.count == 32, let signer = Ed25519Signer(seed: seed) else { throw KeyError.badLength }
        self.seed = seed
        self.signer = signer
        self.signing = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    }

    /// Ed25519 public key, 32 bytes: also the inbox id. Derived by the signer,
    /// which is the point multiplication CryptoKit does the same way.
    public var publicKey: Data { signer.publicKey }
    public var publicKeyB64: String { Base64URL.encode(publicKey) }

    public func signature(for message: Data) -> Data {
        signer.signature(for: message)
    }

    /// Ed25519 verify. A wrong length is false and not an exception (the web
    /// client's noble throws, and its caller swallows it: same visible result).
    public static func verify(signature: Data, message: Data, publicKey: Data) -> Bool {
        guard signature.count == 64, publicKey.count == 32,
              let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        else { return false }
        return pub.isValidSignature(signature, for: message)
    }

    /// The X25519 secret of the account: the Ed25519 scalar (seed hashed, then
    /// clamped). Never leaves the process.
    public var x25519Secret: Data? { Montgomery.secret(fromEd25519Seed: seed) }

    /// The account's X25519 public key: its Ed25519 key, converted. This is how
    /// a contact's encryption key is obtained from the key their link carries.
    public var montgomeryPublicKey: Data? { Montgomery.uCoordinate(ofEdwardsKey: publicKey) }
}

/// The chain of one account's rotating X25519 keys, one per UTC day: everything
/// from epoch `epoch` on follows from `chainKey`, and nothing before it does.
public struct Chain: Sendable, Equatable {
    /// The oldest epoch still held.
    public var epoch: Int
    /// The chain key of that epoch, 32 bytes.
    public var chainKey: Data

    public init(epoch: Int, chainKey: Data) {
        self.epoch = epoch
        self.chainKey = chainKey
    }

    /// `newChain(now)` in the web client: a chain that starts today, with a
    /// fresh 32-byte key. The vectors' `chain_fresh` pins the shape (the two
    /// fields above, which is why they are the whole struct) and the epoch;
    /// the key is random here, as it is there.
    public static func fresh(now: Double = Date().millisSinceEpoch) -> Chain {
        Chain(epoch: Cha7Protocol.epochOf(now), chainKey: cha7RandomBytes(32))
    }
}

extension Date {
    /// `Date.now()`: milliseconds since the Unix epoch. The whole protocol
    /// counts in these, not in seconds.
    public var millisSinceEpoch: Double { timeIntervalSince1970 * 1000 }
}

/// The public half of a pair of rotating keys: what a message is sealed to,
/// and what an envelope announces (`PubKeys` in the web client).
public struct PubKeys: Sendable, Equatable {
    public var x: String
    public var m: String

    public init(x: String, m: String) {
        self.x = x
        self.m = m
    }
}

/// A pair of rotating keys with its secrets (`KeyPair` in the web client).
public struct KeyPair: Sendable {
    /// The X25519 secret, 32 bytes.
    public let x: Data
    /// The ML-KEM-768 key pair: its seed is what the chain derived.
    public let kem: MLKEM.KeyPair
    /// Both public keys, base64url.
    public let pub: PubKeys
}

/// Public rotating keys and their epoch: what an envelope is sealed to, or
/// announces (`EpochKeys` in the web client).
public struct EpochKeys: Sendable, Equatable {
    public var e: Int
    public var x: String
    public var m: String

    public init(e: Int, x: String, m: String) {
        self.e = e
        self.x = x
        self.m = m
    }
}

public enum RotatingKeys {
    /// A chain is never walked further than this in one go (27 years of days).
    public static let maxSteps = 10_000

    /// The chain moved on to epoch `e` (unchanged if it is there already).
    /// nil: too far ahead, so a bogus epoch cannot freeze the app.
    public static func chain(_ c: Chain, at e: Int) -> Chain? {
        if e <= c.epoch { return c }
        if e - c.epoch > maxSteps { return nil }
        var ck = c.chainKey
        for _ in c.epoch..<e {
            ck = Kdf.hkdfSha256(ikm: ck, info: Data(Ctx.chainStep.utf8), length: 32)
        }
        return Chain(epoch: e, chainKey: ck)
    }

    /// The X25519 secret of epoch `e`, or nil if the chain is already past it:
    /// that key is gone for good, which is the point of the whole exercise.
    public static func secret(_ c: Chain, _ e: Int) -> Data? {
        guard e >= c.epoch, let at = chain(c, at: e) else { return nil }
        return Kdf.hkdfSha256(ikm: at.chainKey, info: Data(Ctx.chainKey.utf8), length: 32)
    }

    /// The public key of epoch `e`, base64url: what goes in `rk` and in an
    /// `rkeys` frame.
    public static func publicKey(_ c: Chain, _ e: Int) -> String? {
        guard let s = secret(c, e), let pub = Montgomery.publicKey(secret: s) else { return nil }
        return Base64URL.encode(pub)
    }

    /// The seed the ML-KEM-768 key pair of epoch `e` is made from (64 bytes),
    /// or nil if the chain is already past it. A different label from the
    /// X25519 secret: knowing one gives neither the other nor the chain key.
    public static func kemSeed(_ c: Chain, _ e: Int) -> Data? {
        guard e >= c.epoch, let at = chain(c, at: e) else { return nil }
        return Kdf.hkdfSha256(ikm: at.chainKey, info: Data(Ctx.chainKem.utf8), length: MLKEM.seedBytes)
    }

    /// A pair from an X25519 secret and the seed of an ML-KEM key pair (the
    /// handoff between my own devices).
    public static func keyPair(x: Data, kemSeed: Data) -> KeyPair? {
        guard let kem = try? MLKEM.keyPair(seed: kemSeed),
              let xPub = Montgomery.publicKey(secret: x) else { return nil }
        return KeyPair(x: x, kem: kem, pub: PubKeys(x: Base64URL.encode(xPub), m: Base64URL.encode(kem.publicKey)))
    }

    /// Both rotating keys of epoch `e`, or nil if the chain is already past it.
    public static func keyPair(_ c: Chain, _ e: Int) -> KeyPair? {
        guard let x = secret(c, e), let seed = kemSeed(c, e) else { return nil }
        return keyPair(x: x, kemSeed: seed)
    }

    /// The bytes an rkey record signs: the account, the epoch, and BOTH keys.
    public static func signingBytes(pub: String, epoch e: Int, x: String, m: String) -> Data {
        Canonical.bytes(context: Ctx.rkey, fields: [pub, String(e), x, m])
    }

    /// The record to publish for epoch `e`: both public keys, signed together
    /// by the account.
    public static func signRkey(_ id: Identity, chain c: Chain, epoch e: Int) -> Rkey? {
        guard let k = keyPair(c, e)?.pub else { return nil }
        let sig = id.signature(for: signingBytes(pub: id.publicKeyB64, epoch: e, x: k.x, m: k.m))
        return Rkey(epoch: e, x: k.x, m: k.m, sig: Base64URL.encode(sig))
    }

    public static func verifyRkey(pub: String, e: Int, x: String, m: String, sig: String) -> Bool {
        guard let sigBytes = Base64URL.decode(sig), let pubBytes = Base64URL.decode(pub), pubBytes.count == 32 else { return false }
        return Identity.verify(signature: sigBytes, message: signingBytes(pub: pub, epoch: e, x: x, m: m), publicKey: pubBytes)
    }
}
