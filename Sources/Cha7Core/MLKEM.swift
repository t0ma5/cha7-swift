// ML-KEM-768 (FIPS 203) as CryptoKit gives it: the post-quantum half of every
// envelope since protocol v4 (web/src/lib/e2e.ts's `ml_kem768`).
//
// Nothing here is ours: Apple's implementation is the one the app links, and it
// is byte-compatible with @noble/post-quantum's — the same 64-byte seed gives
// the same 1184-byte public key, which the `mlkem768_keygen` vectors prove.
// CryptoKit has had it since macOS 26, which is why the package asks for that.
//
// A private key is kept as the 64-byte SEED it was made from, not as the
// 2400-byte expanded form: the seed is what the chain derives, it is what a
// handoff between my own devices stores, and the key is rebuilt from it.

import CryptoKit
import Foundation

public enum MLKEM {
    /// The seed a key pair is made from (`d || z`), in bytes.
    public static let seedBytes = 64
    /// A public key: the `m` of an rkey record, the `rm` of an envelope.
    public static let publicKeyBytes = 1184
    /// A ciphertext: the `kc` of an envelope.
    public static let ciphertextBytes = 1088
    /// What both sides end up with.
    public static let sharedSecretBytes = 32

    public enum Failure: Error, Equatable {
        case badSeed
        case badPublicKey
        case badCiphertext
    }

    /// A key pair: the seed it came from, its public key, and CryptoKit's own
    /// private key (rebuilt from the seed, so the seed is the only state).
    public struct KeyPair: Sendable {
        public let seed: Data
        public let publicKey: Data
        fileprivate let privateKey: MLKEM768.PrivateKey
    }

    /// A key pair from its seed. The seed is left as it is (the caller zeroes
    /// it when it is done with it, as the web client does).
    public static func keyPair(seed: Data) throws -> KeyPair {
        guard seed.count == seedBytes else { throw Failure.badSeed }
        let sk = try MLKEM768.PrivateKey(seedRepresentation: seed, publicKey: nil)
        return KeyPair(seed: seed, publicKey: sk.publicKey.rawRepresentation, privateKey: sk)
    }

    /// A fresh encapsulation for `publicKey`: the ciphertext that goes on the
    /// wire and the secret both sides derive. The randomness is CryptoKit's,
    /// as it is noble's on the other side.
    public static func encapsulate(to publicKey: Data) throws -> (ciphertext: Data, sharedSecret: Data) {
        guard publicKey.count == publicKeyBytes, let pk = try? MLKEM768.PublicKey(rawRepresentation: publicKey) else {
            throw Failure.badPublicKey
        }
        let result = try pk.encapsulate()
        return (result.encapsulated, result.sharedSecret.withUnsafeBytes { Data($0) })
    }

    /// The shared secret of a ciphertext and the key it was made for. A
    /// ciphertext of the wrong length is refused; one of the right length that
    /// was made for another key still gives a secret, and the AEAD is what
    /// refuses it then (the web client's behaviour, and the point of it).
    public static func decapsulate(_ ciphertext: Data, with key: KeyPair) throws -> Data {
        guard ciphertext.count == ciphertextBytes else { throw Failure.badCiphertext }
        let secret = try key.privateKey.decapsulate(ciphertext)
        return secret.withUnsafeBytes { Data($0) }
    }

    /// Is this a public key ML-KEM will take? Its length is not enough: the
    /// bytes are checked, the way noble checks them.
    public static func isPublicKey(_ data: Data) -> Bool {
        data.count == publicKeyBytes && (try? MLKEM768.PublicKey(rawRepresentation: data)) != nil
    }
}
