// The size padding of a sealed payload (shared/src/protocol.ts: padPlain /
// unpadPlain, and the buckets they name).
//
// The server sees how long the ciphertext is. Unpadded, that told a receipt
// from a short text from a long one. So the payload is framed before it is
// sealed:
//
//   [ length of the payload, 4 bytes big-endian ][ payload ][ zeros ]
//
// up to the smallest of a few fixed sizes ("buckets") it fits in. The whole
// frame is inside the cipher (XChaCha20-Poly1305): the length and the zeros
// are encrypted and authenticated with the payload, so nobody can change or
// probe them (no padding oracle), and encrypted zeros look like anything
// else. Zeros, not random bytes: nothing is compressed before or after
// sealing, they cost no randomness, and the recipient can check them.
//
// Buckets: 512 bytes, then doubling, and the last one is the largest payload
// (14 KB) plus the length. 512 holds every receipt, reaction, delete, key
// frame and a text up to about 400 Latin letters, so those all look alike:
// it adds about 0.6 KB to an envelope of 1.9 to 2 KB (the ML-KEM ciphertext
// is most of that), and 200 of those still fit one delivery frame of the
// inbox (512 KB), so a backlog costs no extra reads.

import Foundation

/// The padding of a payload, ported from shared/src/protocol.ts. The sizes
/// live in `Cha7Protocol` (one place for the numbers both sides share).
public enum Cha7Padding {
    /// The padded size of a payload of `n` bytes, or nil if it is over the
    /// largest payload (or the length makes no sense at all).
    public static func padBucket(_ n: Int) -> Int? {
        guard n >= 0 else { return nil }
        for b in Cha7Protocol.padBuckets where n + Cha7Protocol.padLenBytes <= b { return b }
        return nil
    }

    /// Payload bytes -> the padded frame that gets sealed. nil if the payload
    /// is too long (the web client throws "Message is too long." there).
    public static func pad(_ plain: Data) -> Data? {
        guard let size = padBucket(plain.count) else { return nil }
        var out = Data(repeating: 0, count: size)
        var len = UInt32(plain.count).bigEndian
        withUnsafeBytes(of: &len) { out.replaceSubrange(0..<Cha7Protocol.padLenBytes, with: $0) }
        if !plain.isEmpty {
            out.replaceSubrange(Cha7Protocol.padLenBytes..<(Cha7Protocol.padLenBytes + plain.count), with: plain)
        }
        return out
    }

    /// A padded frame -> the payload bytes, or nil if anything is off: not
    /// one of the sizes, a length that doesn't fit, a payload that belongs in
    /// another size, or padding that isn't zeros. Strict, so one payload has
    /// exactly one frame.
    public static func unpad(_ padded: Data) -> Data? {
        guard Cha7Protocol.padBuckets.contains(padded.count), padded.count >= Cha7Protocol.padLenBytes else { return nil }
        let bytes = [UInt8](padded)
        let n = Int(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        // The length must name this very bucket: a payload that fits in a
        // smaller one, or in none, is not this frame.
        guard padBucket(n) == padded.count else { return nil }
        let end = Cha7Protocol.padLenBytes + n
        guard end <= padded.count else { return nil }
        for i in end..<padded.count where bytes[i] != 0 { return nil }
        return Data(bytes[Cha7Protocol.padLenBytes..<end])
    }
}
