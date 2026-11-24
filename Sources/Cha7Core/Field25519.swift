// The piece of Curve25519 CryptoKit does not give us: turning an Ed25519 public
// key (a twisted-Edwards y coordinate) into the X25519 u coordinate
//
//     u = (1 + y) / (1 - y)   mod 2^255 - 19
//
// cha7 keeps ONE 32-byte seed per account and uses it for both: Ed25519 signs
// everything and the same key, converted, does the X25519 for encryption
// (web/src/lib/identity.ts says why: a contact link or a backup carries one
// key, not two). So a native client has to do this conversion, and do it
// exactly like @noble/curves does — the vectors pin it.
//
// 255-bit arithmetic in four 64-bit limbs. Nothing here is constant-time: it is
// only used for public keys, never for a secret. (The secret goes straight into
// CryptoKit's X25519, which is constant-time.)

import CryptoKit
import Foundation

struct Field25519: Equatable, Hashable {
    /// Little-endian limbs. Kept below 2^256 at all times and reduced mod p on
    /// the way out, so a value can sit a few times p above zero in between.
    private var w: [UInt64]

    /// 2^255 - 19. The first limb carries the -19: 2^64 - 19 = ...ffed, and the
    /// other three are all ones. Getting this digit wrong makes every inverse
    /// wrong while leaving 3*3 = 9 perfectly happy.
    static let p: [UInt64] = [0xffff_ffff_ffff_ffed, 0xffff_ffff_ffff_ffff, 0xffff_ffff_ffff_ffff, 0x7fff_ffff_ffff_ffff]
    /// 2^256 mod p = 38: the whole reason reduction is cheap.
    private static let beta: UInt64 = 38

    static let zero = Field25519(w: [0, 0, 0, 0])
    static let one = Field25519(w: [1, 0, 0, 0])

    init(w: [UInt64]) {
        precondition(w.count == 4)
        self.w = w
    }

    /// From 32 little-endian bytes, with the high bit masked the way RFC 7748
    /// says to (that bit is the sign of x in an Edwards key, and in a u
    /// coordinate it is spare): no input is refused, exactly like the ladder.
    init(leBytes bytes: Data) {
        precondition(bytes.count == 32, "a curve point is 32 bytes")
        var limbs = [UInt64](repeating: 0, count: 4)
        let b = [UInt8](bytes)
        for i in 0..<32 { limbs[i / 8] |= UInt64(b[i] & (i == 31 ? 0x7f : 0xff)) << (8 * (i % 8)) }
        self.init(w: limbs)
    }

    /// Little-endian, reduced: a value sitting a few times p above zero still
    /// has to come out as the field element it means.
    var leBytes: Data {
        var out = Data(capacity: 32)
        for limb in reduced().w {
            for i in 0..<8 { out.append(UInt8((limb >> (8 * i)) & 0xff)) }
        }
        return out
    }

    // ---------- arithmetic ----------

    func adding(_ other: Field25519) -> Field25519 {
        var out = [UInt64](repeating: 0, count: 4)
        var carry: UInt64 = 0
        for i in 0..<4 {
            let (s, c1) = w[i].addingReportingOverflow(other.w[i])
            let (s2, c2) = s.addingReportingOverflow(carry)
            out[i] = s2
            carry = (c1 ? 1 : 0) + (c2 ? 1 : 0)
        }
        // At most 2p fits, so a couple of subtractions finish the job.
        return Field25519(w: out).reduced()
    }

    func subtracting(_ other: Field25519) -> Field25519 {
        adding(Field25519(w: Field25519.p).subtractingModP(other.reduced()))
    }

    /// `other` already reduced: plain 256-bit subtraction, no borrow out.
    private func subtractingModP(_ other: Field25519) -> Field25519 {
        var out = [UInt64](repeating: 0, count: 4)
        var borrow: UInt64 = 0
        for i in 0..<4 {
            let (s, b1) = w[i].subtractingReportingOverflow(other.w[i])
            let (s2, b2) = s.subtractingReportingOverflow(borrow)
            out[i] = s2
            borrow = (b1 ? 1 : 0) + (b2 ? 1 : 0)
        }
        return Field25519(w: out)
    }

    func multiplied(by other: Field25519) -> Field25519 {
        // Schoolbook into 8 limbs, then fold the top half back with 2^256 = 38.
        // 64x64 products go through `multipliedFullWidth`: `UInt128` would read
        // better but it wants macOS 15, and this file has no reason to ask for it.
        var acc = [UInt64](repeating: 0, count: 8)
        for i in 0..<4 {
            var carry: UInt64 = 0
            for j in 0..<4 {
                let (low, high) = Self.mul64(w[i], other.w[j], adding: acc[i + j], carry)
                acc[i + j] = low
                carry = high
            }
            var at = i + 4
            while carry != 0 && at < 8 {
                let (sum, overflowed) = acc[at].addingReportingOverflow(carry)
                acc[at] = sum
                carry = overflowed ? 1 : 0
                at += 1
            }
        }
        return Field25519.reduce8(acc)
    }

    /// 64 x 64 + lo + carry, as a 128-bit result in two words. The carry in and
    /// the carry out are each at most a few tens, so one word is enough.
    private static func mul64(_ a: UInt64, _ b: UInt64, adding lo: UInt64, _ carry: UInt64) -> (low: UInt64, high: UInt64) {
        let full = a.multipliedFullWidth(by: b)
        let (low1, over1) = full.low.addingReportingOverflow(lo)
        var high = full.high &+ (over1 ? 1 : 0)
        let (low2, over2) = low1.addingReportingOverflow(carry)
        high &+= over2 ? 1 : 0
        return (low2, high)
    }

    func squared() -> Field25519 { multiplied(by: self) }

    /// a^(p-2): Fermat, because a constant-time exponent isn't needed here.
    func inverse() -> Field25519 {
        // p - 2 = 2^255 - 21, as limbs, little-endian.
        var e = Field25519.p
        e[0] = e[0] &- 2
        var result = Field25519.one
        var started = false
        for i in stride(from: 254, through: 0, by: -1) {
            if started { result = result.squared() }
            let bit = (e[i / 64] >> UInt64(i % 64)) & 1
            if bit == 1 {
                result = started ? result.multiplied(by: self) : self
                started = true
            }
        }
        return started ? result : .one
    }

    var isZero: Bool { reduced().w.allSatisfy { $0 == 0 } }

    /// 0 - self, which is what a minus sign means mod p.
    func negated() -> Field25519 { Field25519.zero.subtracting(self) }

    /// The low bit of the reduced value: the sign an Edwards encoding stores in
    /// the top bit of its 32 bytes.
    var isOdd: Bool { reduced().w[0] & 1 == 1 }

    // ---------- reduction ----------

    /// Bring a value below p by taking p away as many times as it takes (few).
    private func reduced() -> Field25519 {
        var x = self
        while Field25519.compare(x.w, Field25519.p) != .lt {
            x = x.subtractingModP(Field25519(w: Field25519.p))
        }
        return x
    }

    /// value = lo + hi * 2^256, and 2^256 = 38 (mod p): fold the top half down,
    /// which leaves a carry of a few tens to fold again, twice at most.
    private static func reduce8(_ acc: [UInt64]) -> Field25519 {
        var limbs = Array(acc[0..<4])
        var high = Array(acc[4..<8])
        var rounds = 0
        while high.contains(where: { $0 != 0 }) {
            rounds += 1
            // Each round shrinks 256 bits to a handful, so three is plenty; the
            // guard is here so a mistake shows up as a crash and not a wrong key.
            precondition(rounds <= 3, "field reduction did not converge")
            var carry: UInt64 = 0
            for i in 0..<4 {
                let (low, up) = mul64(high[i], beta, adding: limbs[i], carry)
                limbs[i] = low
                carry = up
            }
            high = [carry, 0, 0, 0]
        }
        return Field25519(w: limbs).reduced()
    }

    private enum Ordering { case lt, eq, gt }

    private static func compare(_ a: [UInt64], _ b: [UInt64]) -> Ordering {
        for i in stride(from: 3, through: 0, by: -1) {
            if a[i] != b[i] { return a[i] < b[i] ? .lt : .gt }
        }
        return .eq
    }
}

/// The Edwards-to-Montgomery conversion, and the X25519 that uses it.
public enum Montgomery {
    /// u = (1 + y) / (1 - y). nil only for input that is not 32 bytes.
    public static func uCoordinate(ofEdwardsKey ed: Data) -> Data? {
        guard ed.count == 32 else { return nil }
        let y = Field25519(leBytes: ed)
        let num = Field25519.one.adding(y)
        let den = Field25519.one.subtracting(y)
        return num.multiplied(by: den.inverse()).leBytes
    }

    /// The X25519 secret of an account: the Ed25519 scalar, which is the seed
    /// hashed and clamped (noble's `toMontgomerySecret`, pinned by vectors.json).
    public static func secret(fromEd25519Seed seed: Data) -> Data? {
        guard seed.count == 32 else { return nil }
        var h = [UInt8](SHA512.hash(data: seed).prefix(32))
        h[0] &= 248
        h[31] &= 127
        h[31] |= 64
        return Data(h)
    }

    /// X25519. nil is the failure the web client treats the same way: a small
    /// order point (the shared secret comes out all zero) or a key the OS
    /// refuses. vectors.json pins which of the awkward inputs are which.
    public static func sharedSecret(secret: Data, u: Data) -> Data? {
        guard secret.count == 32, u.count == 32,
              let priv = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: maskHighBit(secret)),
              let pub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: maskHighBit(u))
        else { return nil }
        guard let shared = try? priv.sharedSecretFromKeyAgreement(with: pub) else { return nil }
        let bytes = shared.withUnsafeBytes { Data($0) }
        if bytes.count != 32 || bytes.allSatisfy({ $0 == 0 }) { return nil }
        return bytes
    }

    /// The X25519 public key of a secret (a one-time key, a rotating key).
    public static func publicKey(secret: Data) -> Data? {
        guard secret.count == 32, let priv = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: maskHighBit(secret)) else { return nil }
        return priv.publicKey.rawRepresentation
    }

    /// The ladder ignores the top bit; masking it first is what RFC 7748 says
    /// and what makes a non-canonical encoding decode the same here as there.
    private static func maskHighBit(_ u: Data) -> Data {
        var b = [UInt8](u)
        if !b.isEmpty { b[b.count - 1] &= 0x7f }
        return Data(b)
    }
}
