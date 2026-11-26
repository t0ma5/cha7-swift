// scrypt: the password-based key derivation.
//
// The device link uses it: the bundle's key is scrypt of the link's secret and
// the code the other device shows, so a leaked link (a screenshot, a search
// engine, a forwarded message) opens nothing on its own. The backup file will
// use it too.
//
// RFC 7914: PBKDF2-HMAC-SHA256 for the expensive part, and a ROMix over
// Salsa20/8 for the memory-hard part. The vectors the web client writes (the
// `scrypt` section) are the proof: the same bytes, or the link's key is wrong
// and the bundle does not open.
//
// The words are little-endian, because that is what the reference
// implementation does and what the bytes of the spec's test vectors mean.

import Foundation
import CryptoKit

public enum Scrypt {
    /// The derived key, `dkLen` bytes. nil when the parameters are impossible
    /// (N not a power of two, r or p zero, or dkLen zero).
    public static func derive(password: Data, salt: Data, N: Int, r: Int, p: Int, dkLen: Int) -> Data? {
        guard N > 1, N & (N - 1) == 0, r > 0, p > 0, dkLen > 0 else { return nil }
        let words = 32 * r                       // 64 bytes per block, in 32-bit words
        guard let expanded = pbkdf2(password: password, salt: salt, iterations: 1,
                                    keyLength: p * 128 * r) else { return nil }

        // The bytes are the words, little-endian.
        var b = [UInt32](repeating: 0, count: p * words)
        expanded.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<(p * words) {
                let j = i * 4
                b[i] = UInt32(bytes[j]) | (UInt32(bytes[j + 1]) << 8)
                    | (UInt32(bytes[j + 2]) << 16) | (UInt32(bytes[j + 3]) << 24)
            }
        }

        // V is the memory the whole point of the function is: N blocks of the
        // same size.
        var v = [UInt32](repeating: 0, count: N * words)
        v.withUnsafeMutableBufferPointer { vp in
            b.withUnsafeMutableBufferPointer { bp in
                for i in 0..<p {
                    romix(bp.baseAddress! + i * words, N: N, r: r, v: vp.baseAddress!)
                }
            }
        }

        // And back to bytes, for the second PBKDF2.
        var mixed = Data(count: p * 128 * r)
        mixed.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<(p * words) {
                let w = b[i]
                let j = i * 4
                bytes[j] = UInt8(w & 0xff)
                bytes[j + 1] = UInt8((w >> 8) & 0xff)
                bytes[j + 2] = UInt8((w >> 16) & 0xff)
                bytes[j + 3] = UInt8((w >> 24) & 0xff)
            }
        }
        return pbkdf2(password: password, salt: mixed, iterations: 1, keyLength: dkLen)
    }

    /// The scratch the mixing needs: X (the block being mixed), T (one round's
    /// input) and Y (the mixed blocks).
    ///
    /// A box, not three `inout` arrays: the buffers are shared by every
    /// BlockMix of a mix, and Swift's exclusivity rules would not let an
    /// `inout` array be passed down while the closure that owns it is still
    /// running.
    private final class Scratch {
        var x = [UInt32](repeating: 0, count: 16)
        var t = [UInt32](repeating: 0, count: 16)
        var y = [UInt32](repeating: 0, count: 0)
    }

    /// ROMix with BlockMix and Salsa20/8 (RFC 7914 §5).
    private static func romix(_ b: UnsafeMutablePointer<UInt32>, N: Int, r: Int,
                               v: UnsafeMutablePointer<UInt32>) {
        let words = 32 * r
        let scratch = Scratch()
        scratch.y = [UInt32](repeating: 0, count: 32 * r)
        var x = [UInt32](repeating: 0, count: words)
        x.withUnsafeMutableBufferPointer { xp in
            let xb = xp.baseAddress!
            for k in 0..<words { xb[k] = b[k] }
            for i in 0..<N {
                for k in 0..<words { v[i * words + k] = xb[k] }   // V_i = X
                blockMix(xb, r: r, scratch)
            }
            for _ in 0..<N {
                // Integerify: the LAST 64-byte block, its first 8 bytes as a
                // little-endian 64-bit number.
                let last = (2 * r - 1) * 16
                let j = Int((UInt64(xb[last]) | (UInt64(xb[last + 1]) << 32)) & UInt64(N - 1))
                for k in 0..<words { xb[k] ^= v[j * words + k] }
                blockMix(xb, r: r, scratch)
            }
            for k in 0..<words { b[k] = xb[k] }
        }
    }

    /// BlockMix: Salsa20/8 over each 64-byte block, then the even blocks
    /// first and the odd ones after.
    ///
    /// The blocks are mixed into a SEPARATE array and copied back at the end:
    /// the output is the even blocks first, so writing it in place would
    /// overwrite a block that has not been read yet (with r = 1 it happens to
    /// be safe, with r = 8 it is not — and the RFC's first vector has r = 1,
    /// which is exactly how this hid).
    private static func blockMix(_ b: UnsafeMutablePointer<UInt32>, r: Int, _ scratch: Scratch) {
        let xb = scratch.x.withUnsafeMutableBufferPointer { $0.baseAddress! }
        let tb = scratch.t.withUnsafeMutableBufferPointer { $0.baseAddress! }
        let yb = scratch.y.withUnsafeMutableBufferPointer { $0.baseAddress! }
        // X = B[2r-1]
        for k in 0..<16 { xb[k] = b[(2 * r - 1) * 16 + k] }
        for i in 0..<(2 * r) {
            for k in 0..<16 { tb[k] = xb[k] ^ b[i * 16 + k] }   // T = X xor B[i]
            salsa20_8(tb, xb)                                   // X = Salsa20/8(T)
            for k in 0..<16 { yb[i * 16 + k] = xb[k] }           // Y[i] = X
        }
        // (Y[0], Y[2], ..., Y[2r-2], Y[1], Y[3], ..., Y[2r-1])
        for i in 0..<r {
            for k in 0..<16 { b[i * 16 + k] = yb[(2 * i) * 16 + k] }
            for k in 0..<16 { b[(r + i) * 16 + k] = yb[(2 * i + 1) * 16 + k] }
        }
    }

    /// Salsa20/8: eight rounds on the 16 words, and the input added back.
    ///
    /// The rounds are the standard Salsa20 column and row rounds; eight of
    /// them instead of twenty, which is what scrypt asks for.
    private static func salsa20_8(_ input: UnsafeMutablePointer<UInt32>,
                                  _ output: UnsafeMutablePointer<UInt32>) {
        var state = [UInt32](repeating: 0, count: 16)
        for k in 0..<16 { state[k] = input[k] }
        let original = state
        state.withUnsafeMutableBufferPointer { xp in
            let x = xp.baseAddress!
            for _ in 0..<4 {
                // The column rounds.
                x[4] ^= rotl(x[0] &+ x[12], 7)
                x[8] ^= rotl(x[4] &+ x[0], 9)
                x[12] ^= rotl(x[8] &+ x[4], 13)
                x[0] ^= rotl(x[12] &+ x[8], 18)
                x[9] ^= rotl(x[5] &+ x[1], 7)
                x[13] ^= rotl(x[9] &+ x[5], 9)
                x[1] ^= rotl(x[13] &+ x[9], 13)
                x[5] ^= rotl(x[1] &+ x[13], 18)
                x[14] ^= rotl(x[10] &+ x[6], 7)
                x[2] ^= rotl(x[14] &+ x[10], 9)
                x[6] ^= rotl(x[2] &+ x[14], 13)
                x[10] ^= rotl(x[6] &+ x[2], 18)
                x[3] ^= rotl(x[15] &+ x[11], 7)
                x[7] ^= rotl(x[3] &+ x[15], 9)
                x[11] ^= rotl(x[7] &+ x[3], 13)
                x[15] ^= rotl(x[11] &+ x[7], 18)
                // The row rounds.
                x[1] ^= rotl(x[0] &+ x[3], 7)
                x[2] ^= rotl(x[1] &+ x[0], 9)
                x[3] ^= rotl(x[2] &+ x[1], 13)
                x[0] ^= rotl(x[3] &+ x[2], 18)
                x[6] ^= rotl(x[5] &+ x[4], 7)
                x[7] ^= rotl(x[6] &+ x[5], 9)
                x[4] ^= rotl(x[7] &+ x[6], 13)
                x[5] ^= rotl(x[4] &+ x[7], 18)
                x[11] ^= rotl(x[10] &+ x[9], 7)
                x[8] ^= rotl(x[11] &+ x[10], 9)
                x[9] ^= rotl(x[8] &+ x[11], 13)
                x[10] ^= rotl(x[9] &+ x[8], 18)
                x[12] ^= rotl(x[15] &+ x[14], 7)
                x[13] ^= rotl(x[12] &+ x[15], 9)
                x[14] ^= rotl(x[13] &+ x[12], 13)
                x[15] ^= rotl(x[14] &+ x[13], 18)
            }
            for i in 0..<16 { output[i] = original[i] &+ x[i] }
        }
    }

    private static func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x << n) | (x >> (32 - n))
    }

    /// PBKDF2-HMAC-SHA256 (RFC 8018), one iteration: scrypt uses it as the
    /// "expensive" step around the memory-hard one.
    private static func pbkdf2(password: Data, salt: Data, iterations: Int, keyLength: Int) -> Data? {
        guard iterations > 0, keyLength > 0 else { return nil }
        var out = Data()
        var block: UInt32 = 1
        while out.count < keyLength {
            var message = salt
            withUnsafeBytes(of: block.bigEndian) { message.append(contentsOf: $0) }
            var u = Kdf.hmacSha256(key: password, message: message)
            var t = u
            if iterations > 1 {
                for _ in 1..<iterations {
                    u = Kdf.hmacSha256(key: password, message: u)
                    for i in 0..<t.count { t[i] ^= u[i] }
                }
            }
            out.append(t)
            block += 1
        }
        return out.prefix(keyLength)
    }
}
