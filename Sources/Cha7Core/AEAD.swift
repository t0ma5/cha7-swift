// The AEAD of cha7: XChaCha20-Poly1305, and only that (never AES-GCM).
//
// CryptoKit has ChaChaPoly with a 12-byte nonce; cha7 uses a 24-byte one, so
// the missing piece is HChaCha20: squeeze the key and the first 16 bytes of the
// nonce into a subkey, then run ordinary ChaCha20-Poly1305 with the remaining 8
// bytes after four zero bytes. That is the whole construction, and it is what
// libsodium calls XChaCha20-Poly1305.
//
// Doing it here instead of taking a library keeps the app dependency-free, and
// vectors.json pins it: a wrong HChaCha20 changes every byte of the ciphertext.

import CryptoKit
import Foundation

public enum XChaCha20Poly1305 {
    public enum Error: Swift.Error { case badKey, badNonce, refused }

    /// 32-byte subkey from a 32-byte key and a 16-byte input.
    public static func hchacha20(key: Data, input: Data) throws -> Data {
        guard key.count == 32, input.count == 16 else { throw Error.badKey }
        let k = [UInt8](key)
        let n = [UInt8](input)
        // The state layout is ChaCha's: constants, the whole 32-byte key, then
        // the 16-byte input where a normal ChaCha20 would keep its counter and
        // nonce. Nothing else distinguishes HChaCha20 from ChaCha20: the rounds
        // are the same twenty, and the output is the raw permutation (no adding
        // the initial state back) truncated to words 0...3 and 12...15.
        var state: [UInt32] = [
            0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574,   // "expand 32-byte k"
            littleWord(k, 0), littleWord(k, 4), littleWord(k, 8), littleWord(k, 12),
            littleWord(k, 16), littleWord(k, 20), littleWord(k, 24), littleWord(k, 28),
            littleWord(n, 0), littleWord(n, 4), littleWord(n, 8), littleWord(n, 12),
        ]
        for _ in 0..<10 {
            quarter(&state, 0, 4, 8, 12)
            quarter(&state, 1, 5, 9, 13)
            quarter(&state, 2, 6, 10, 14)
            quarter(&state, 3, 7, 11, 15)
            quarter(&state, 0, 5, 10, 15)
            quarter(&state, 1, 6, 11, 12)
            quarter(&state, 2, 7, 8, 13)
            quarter(&state, 3, 4, 9, 14)
        }
        // HChaCha20 truncates: words 0...3 and 12...15, with no feed-forward.
        var out = Data(capacity: 32)
        for i in [0, 1, 2, 3, 12, 13, 14, 15] { putLittleWord(state[i], &out) }
        return out
    }

    /// Encrypt and authenticate: the wire format is ciphertext || 16-byte tag,
    /// which is what `ct` holds in an envelope and in a stored blob chunk.
    public static func seal(_ plaintext: Data, key: Data, nonce: Data, ad: Data) throws -> Data {
        let (subkey, prefix) = try split(key: key, nonce: nonce)
        let box = try ChaChaPoly.seal(
            plaintext,
            using: SymmetricKey(data: subkey),
            nonce: ChaChaPoly.Nonce(data: prefix),
            authenticating: ad
        )
        return box.ciphertext + box.tag
    }

    /// nil when the tag does not check out, or the input is too short to hold one.
    public static func open(_ sealed: Data, key: Data, nonce: Data, ad: Data) -> Data? {
        guard sealed.count >= 16, let (subkey, prefix) = try? split(key: key, nonce: nonce) else { return nil }
        var combined = prefix
        combined.append(sealed)
        guard let box = try? ChaChaPoly.SealedBox(combined: combined) else { return nil }
        return try? ChaChaPoly.open(box, using: SymmetricKey(data: subkey), authenticating: ad)
    }

    /// The subkey, and the 12-byte ChaChaPoly nonce: four zero bytes then the
    /// last 8 bytes of the 24-byte nonce (the counter, which stays at zero
    /// because a cha7 message never runs past one block's worth of plaintext).
    private static func split(key: Data, nonce: Data) throws -> (subkey: Data, prefix: Data) {
        guard nonce.count == 24 else { throw Error.badNonce }
        let n = [UInt8](nonce)
        let subkey = try hchacha20(key: key, input: Data(n[0..<16]))
        var twelve = [UInt8](repeating: 0, count: 4)
        twelve.append(contentsOf: n[16..<24])
        return (subkey, Data(twelve))
    }

    private static func littleWord(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24
    }

    private static func putLittleWord(_ w: UInt32, _ out: inout Data) {
        out.append(UInt8(w & 0xff))
        out.append(UInt8((w >> 8) & 0xff))
        out.append(UInt8((w >> 16) & 0xff))
        out.append(UInt8((w >> 24) & 0xff))
    }

    private static func quarter(_ s: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        s[a] = s[a] &+ s[b]; s[d] = rotl(s[d] ^ s[a], 16)
        s[c] = s[c] &+ s[d]; s[b] = rotl(s[b] ^ s[c], 12)
        s[a] = s[a] &+ s[b]; s[d] = rotl(s[d] ^ s[a], 8)
        s[c] = s[c] &+ s[d]; s[b] = rotl(s[b] ^ s[c], 7)
    }

    /// ChaCha's rotate. Spelled out rather than reached for: `rotatingLeft` is
    /// not on `UInt32` in every toolchain, and this one cannot be wrong.
    private static func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }
}

/// HKDF-SHA256 and HMAC-SHA256, in the shapes cha7 uses: no salt (the RFC's
/// empty salt), and one call for the 56 bytes a message key needs (32 of key
/// and 24 of nonce), which is two blocks of SHA-256.
public enum Kdf {
    public static func hkdfSha256(ikm: Data, info: Data, length: Int, salt: Data = Data()) -> Data {
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm),
            salt: salt,
            info: info,
            outputByteCount: length
        )
        return key.withUnsafeBytes { Data($0) }
    }

    public static func hmacSha256(key: Data, message: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key)))
    }

    public static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
    public static func sha512(_ data: Data) -> Data { Data(SHA512.hash(data: data)) }
}
