// Deterministic Ed25519 signing.
//
// CryptoKit signs, but not twice the same way: its Ed25519 on this OS is the
// randomized variant (BoringSSL's EVP path), so three calls with one key and one
// message give three different signatures. All of them verify — but cha7 puts
// the signature on the wire, the web client (@noble/curves) is deterministic per
// RFC 8032, and Stage 0's whole premise is that the two clients agree byte for
// byte. So the sign lives here. Verification stays with CryptoKit: it accepts
// both kinds, and it is constant-time, which matters more for a key that arrives
// from the network.
//
// The curve arithmetic is the plain one from Field25519, in extended twisted
// Edwards coordinates. It is not constant-time, and it does not need to be: the
// only secret it ever touches is the app's own seed, held in a process on a
// machine the user is sitting in front of. (X25519, which does see network
// input, goes to CryptoKit's ladder.)

import Foundation



/// Scalars mod the group order. Nothing fancy: reduce bit by bit, which needs no
/// Barrett constant to get wrong, and multiply with schoolbook and reduce the
/// same way. A signature costs three of these, and a signature is not what this
/// app spends its time on.
enum ScalarModL {
    /// The order of the curve, 2^252 + 27742317777372353535851937790883648493,
    /// limbs little-endian: limb 3 is 2^60 because the number is 2^252 and
    /// change, and the low 128 bits are the part with digits in it. Both of
    /// those are easy to mistype, and a mistyped digit here only shows up as a
    /// wrong public key, so `testScalarOrderIsTheCurveOrder` checks the property
    /// (base point times order is the identity) instead of the digits.
    static let order: [UInt64] = [0x5812_631a_5cf5_d3ed, 0x14de_f9de_a2f7_9cd6, 0x0000_0000_0000_0000, 0x1000_0000_0000_0000]

    /// Reduce a little-endian byte string of any length (up to 64 bytes).
    ///
    /// The accumulator stays under the order at all times, and since the order is
    /// under 2^252, doubling it plus one bit still fits in 256 bits: no overflow
    /// word to track.
    static func reduce(_ bytes: Data) -> [UInt64] {
        let b = [UInt8](bytes)
        var acc = [UInt64](repeating: 0, count: 4)
        for index in stride(from: b.count * 8 - 1, through: 0, by: -1) {
            let bit = UInt64((b[index / 8] >> UInt32(index % 8)) & 1)
            shift(&acc, bit)
            if compare(acc, Self.order) != .lt { subtract(&acc, Self.order) }
        }
        return acc
    }

    static func add(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        var out = [UInt64](repeating: 0, count: 4)
        var carry: UInt64 = 0
        for i in 0..<4 {
            let (s1, c1) = a[i].addingReportingOverflow(b[i])
            let (s2, c2) = s1.addingReportingOverflow(carry)
            out[i] = s2
            carry = (c1 ? 1 : 0) + (c2 ? 1 : 0)
        }
        // Both inputs are under the order, so the sum is under twice the order,
        // which is under 2^253: the carry out is always zero here.
        if carry != 0 || compare(out, Self.order) != .lt { subtract(&out, Self.order) }
        return out
    }

    static func multiplied(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        var acc = [UInt64](repeating: 0, count: 8)
        for i in 0..<4 {
            var carry: UInt64 = 0
            for j in 0..<4 {
                let full = a[i].multipliedFullWidth(by: b[j])
                let (low1, over1) = full.low.addingReportingOverflow(acc[i + j])
                let (low2, over2) = low1.addingReportingOverflow(carry)
                acc[i + j] = low2
                var high = full.high &+ (over1 ? 1 : 0)
                high &+= over2 ? 1 : 0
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
        return reduceBytes(acc)
    }

    /// Little-endian: limb 0 is the low word, so the byte string is the limbs
    /// laid out in order.
    private static func reduceBytes(_ limbs: [UInt64]) -> [UInt64] {
        var bytes = Data(capacity: 8 * 8)
        for limb in limbs {
            for i in 0..<8 { bytes.append(UInt8((limb >> (8 * i)) & 0xff)) }
        }
        return reduce(bytes)
    }

    private static func shift(_ v: inout [UInt64], _ bit: UInt64) {
        var carry = bit
        for i in 0..<4 {
            let next = v[i] >> 63
            v[i] = (v[i] << 1) | carry
            carry = next
        }
    }

    private static func subtract(_ v: inout [UInt64], _ m: [UInt64]) {
        var borrow: UInt64 = 0
        for i in 0..<4 {
            let (s1, b1) = v[i].subtractingReportingOverflow(m[i])
            let (s2, b2) = s1.subtractingReportingOverflow(borrow)
            v[i] = s2
            borrow = (b1 ? 1 : 0) + (b2 ? 1 : 0)
        }
    }

    private enum Ordering { case lt, ge }

    private static func compare(_ a: [UInt64], _ b: [UInt64]) -> Ordering {
        for i in stride(from: 3, through: 0, by: -1) {
            if a[i] != b[i] { return a[i] < b[i] ? .lt : .ge }
        }
        return .ge
    }

    static func leBytes(_ v: [UInt64]) -> Data {
        var out = Data(capacity: 32)
        for limb in v {
            for i in 0..<8 { out.append(UInt8((limb >> (8 * i)) & 0xff)) }
        }
        return out
    }
}

/// A point in extended coordinates (X:Y:Z:T), where x = X/Z, y = Y/Z and
/// xy = T/Z: the shape that lets the ladder add and double without inverting.
struct EdwardsPoint: Equatable {
    var x, y, z, t: Field25519

    static let identity = EdwardsPoint(x: .zero, y: .one, z: .one, t: .zero)

    /// The base point: y = 4/5, with x the one Ed25519's encoding picks. Both
    /// coordinates are written as the field elements they are, so nothing here
    /// depends on decoding.
    static let basePoint: EdwardsPoint = {
        let gx = Field25519(leBytes: Data(hex: "1ad5258f602d56c9b2a7259560c72c695cdcd6fd31e2a4c0fe536ecdd3366921")!)
        let gy = Field25519(leBytes: Data(hex: "5866666666666666666666666666666666666666666666666666666666666666")!)
        return EdwardsPoint(x: gx, y: gy, z: .one, t: gx.multiplied(by: gy))
    }()

    /// d, the curve's own constant, twice: the addition formula wants 2d and the
    /// doubling one wants 2·Z², so keeping 2d saves a doubling per add.
    private static let twoD = Field25519(leBytes: Data(hex: "59f1b226949bd6eb56b183829a14e00030d1f3eef2808e19e7fcdf56dcd90624")!)

    /// add-2008-hwcd-3 for a = -1. These formulas are complete for this curve:
    /// they handle the identity, doubling and equal-and-opposite points without
    /// a special case, which is why there is no branch below.
    func adding(_ q: EdwardsPoint) -> EdwardsPoint {
        let a = y.subtracting(x).multiplied(by: q.y.subtracting(q.x))
        let b = y.adding(x).multiplied(by: q.y.adding(q.x))
        let c = t.multiplied(by: Self.twoD).multiplied(by: q.t)
        let d = z.multiplied(by: q.z).adding(z.multiplied(by: q.z))
        let e = b.subtracting(a)
        let f = d.subtracting(c)
        let g = d.adding(c)
        let h = b.adding(a)
        return EdwardsPoint(x: e.multiplied(by: f), y: g.multiplied(by: h), z: f.multiplied(by: g), t: e.multiplied(by: h))
    }

    /// dbl-2008-hwcd-3 for a = -1 (so D = -X², the one place the -1 shows up).
    func doubled() -> EdwardsPoint {
        let a = x.squared()
        let b = y.squared()
        let c = z.squared().adding(z.squared())
        let d = a.negated()
        let e = x.adding(y).squared().subtracting(a).subtracting(b)
        let g = d.adding(b)
        let f = g.subtracting(c)
        let h = d.subtracting(b)
        return EdwardsPoint(x: e.multiplied(by: f), y: g.multiplied(by: h), z: f.multiplied(by: g), t: e.multiplied(by: h))
    }

    /// Double and add, most significant bit first: 256 doublings and about half
    /// as many additions, and no precomputed table to get wrong.
    func multiplied(byScalar scalar: [UInt64]) -> EdwardsPoint {
        var result = EdwardsPoint.identity
        for bit in stride(from: 255, through: 0, by: -1) {
            result = result.doubled()
            if (scalar[bit / 64] >> UInt64(bit % 64)) & 1 == 1 { result = result.adding(self) }
        }
        return result
    }

    /// The 32-byte encoding: y little-endian, with the low bit of x in the top
    /// bit — what the wire and the web client both call an Ed25519 public key.
    func compressed() -> Data {
        let zi = z.inverse()
        let x = self.x.multiplied(by: zi)
        let y = self.y.multiplied(by: zi)
        var bytes = [UInt8](y.leBytes)
        if x.isOdd { bytes[31] |= 0x80 }
        return Data(bytes)
    }
}

/// A signing key: the seed hashed once, its two halves split into the scalar and
/// the nonce prefix, and the public key derived on `init` so signing is only
/// ever the point multiplication the message asked for.
public struct Ed25519Signer: Sendable, Equatable {
    /// The clamped first half of SHA-512(seed), reduced mod the order (the
    /// reduction is only for `S = r + k·a`, where the multiplication needs it).
    private let scalar: [UInt64]
    /// The second half: the prefix that makes this key's nonces its own.
    private let prefix: Data
    /// The public key: the scalar times the base point, encoded.
    public let publicKey: Data

    public init?(seed: Data) {
        guard seed.count == 32 else { return nil }
        let h = Kdf.sha512(seed)
        var clamped = [UInt8](h.prefix(32))
        clamped[0] &= 248
        clamped[31] &= 127
        clamped[31] |= 64
        let scalar = ScalarModL.reduce(Data(clamped))
        self.scalar = scalar
        self.prefix = Data(h.suffix(32))
        self.publicKey = EdwardsPoint.basePoint.multiplied(byScalar: scalar).compressed()
    }

    /// RFC 8032, section 5.1.5: `R` from the prefix and the message, `k` over
    /// `R ‖ A ‖ M`, and `S = r + k·a`. Deterministic, so 64 bytes that mean the
    /// same thing to the web client as to this one.
    public func signature(for message: Data) -> Data {
        var toHash = prefix
        toHash.append(message)
        let r = ScalarModL.reduce(Kdf.sha512(toHash))
        let bigR = EdwardsPoint.basePoint.multiplied(byScalar: r).compressed()
        var challenge = bigR
        challenge.append(publicKey)
        challenge.append(message)
        let k = ScalarModL.reduce(Kdf.sha512(challenge))
        let s = ScalarModL.add(r, ScalarModL.multiplied(k, scalar))
        var sig = bigR
        sig.append(ScalarModL.leBytes(s))
        return sig
    }
}
