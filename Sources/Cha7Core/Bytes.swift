// Bytes, base64url and the canonical encoding: the three things every part of
// the protocol is built from. Mirrors shared/src/bytes.ts and the constants of
// shared/src/protocol.ts one for one.

import Foundation

/// Hex, for tests and for `vectors.json`. Not used on the wire (that is base64url).
extension Data {
    init?(hex: String) {
        let chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let byte = UInt8(String(chars[i...i + 1]), radix: 16) else { return nil }
            out.append(byte)
            i += 2
        }
        self = out
    }

    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }

    /// The one spelling the wire uses for keys, ids and signatures.
    var base64URL: String { Base64URL.encode(self) }
}

/// base64url without padding, strict about its alphabet: the same rules as
/// `fromB64url` in shared/src/bytes.ts, including accepting the spare bits of
/// the last character (several spellings decode to the same key).
public enum Base64URL {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")

    public static func encode(_ data: Data) -> String {
        let bytes = [UInt8](data)
        var out = ""
        out.reserveCapacity(bytes.count * 4 / 3 + 4)
        var i = 0
        while i < bytes.count {
            let b0 = bytes[i]
            let b1 = i + 1 < bytes.count ? bytes[i + 1] : 0
            let b2 = i + 2 < bytes.count ? bytes[i + 2] : 0
            let n = UInt32(b0) << 16 | UInt32(b1) << 8 | UInt32(b2)
            let left = bytes.count - i
            out.append(alphabet[Int((n >> 18) & 63)])
            out.append(alphabet[Int((n >> 12) & 63)])
            if left > 1 { out.append(alphabet[Int((n >> 6) & 63)]) }
            if left > 2 { out.append(alphabet[Int(n & 63)]) }
            i += 3
        }
        return out
    }

    /// nil for anything outside the alphabet, for a length of 1 mod 4, or for a
    /// trailing group that cannot hold whole bytes.
    public static func decode(_ s: String) -> Data? {
        var values: [UInt8] = []
        values.reserveCapacity(s.utf8.count)
        for c in s.utf8 {
            guard let v = value(c) else { return nil }
            values.append(v)
        }
        let n = values.count
        if n % 4 == 1 { return nil }
        var out = Data(capacity: n * 3 / 4)
        var i = 0
        while i + 4 <= n {
            out.append(UInt8(values[i] << 2 | values[i + 1] >> 4))
            out.append(UInt8(values[i + 1] << 4 | values[i + 2] >> 2))
            out.append(UInt8(values[i + 2] << 6 | values[i + 3]))
            i += 4
        }
        switch n - i {
        case 2:
            // 1 byte: the 4 low bits of the second character are spare.
            out.append(UInt8(values[i] << 2 | values[i + 1] >> 4))
        case 3:
            // 2 bytes: the 2 low bits of the third character are spare.
            out.append(UInt8(values[i] << 2 | values[i + 1] >> 4))
            out.append(UInt8(values[i + 1] << 4 | values[i + 2] >> 2))
        case 0:
            break
        default:
            return nil
        }
        return out
    }

    /// The canonical spelling of exactly `bytes` bytes, or nil: what
    /// `canonB64url` does, and the only spelling that names an inbox.
    public static func canonical(_ s: String, bytes: Int) -> String? {
        guard let d = decode(s), d.count == bytes else { return nil }
        return encode(d)
    }

    private static func value(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x41...0x5a: return c - 0x41            // A-Z
        case 0x61...0x7a: return c - 0x61 + 26       // a-z
        case 0x30...0x39: return c - 0x30 + 52       // 0-9
        case 0x2d: return 62                         // -
        case 0x5f: return 63                         // _
        default: return nil
        }
    }
}

/// The canonical, unambiguous encoding of shared/src/protocol.ts: each part is
/// a 4-byte big-endian length and then its UTF-8 bytes, the context first.
/// Every signature in cha7 is over this, so the encoding is the security model.
public enum Canonical {
    public static func bytes(context: String, fields: [String]) -> Data {
        var out = Data()
        for part in [context] + fields {
            let utf = Data(part.utf8)
            var len = UInt32(utf.count).bigEndian
            withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
            out.append(utf)
        }
        return out
    }
}

/// The signature and encryption contexts. Reusing one where another belongs is
/// the whole attack surface of a replay, so they are named here once.
public enum Ctx {
    public static let auth = "cha7-auth-v1"
    public static let msg = "cha7-msg-v1"
    public static let aead = "cha7-aead-v4"
    public static let kdf = "cha7-msgkey-v4"
    public static let rkey = "cha7-rkey-v2"
    public static let rkeyGet = "cha7-rkey-get-v1"
    public static let cert = "cha7-cert-v1"
    public static let join = "cha7-join-v1"
    public static let admin = "cha7-admin-v1"
    public static let group = "cha7-group-v1"
    public static let blobPut = "cha7-blobput-v1"
    public static let blobShare = "cha7-blobshare-v1"
    public static let blobGet = "cha7-blobget-v1"
    public static let blobAead = "cha7-blob-v1"
    public static let linkPut = "cha7-linkput-v1"
    public static let linkAead = "cha7-link-v1"
    /// Forgetting a device: the signed statement that says this device of the
    /// account is forgotten (shared/src/devices.ts).
    public static let unlink = "cha7-unlink-v1"
    /// The app lock: a signed lock request (shared/src/lock.ts). v2: the
    /// `set` answer carries an unlock token the device has to keep.
    public static let lock = "cha7-lock-v2"
    /// The chain of rotating keys (web/src/lib/e2e.ts). Not on the wire: they
    /// only ever feed HKDF, and they are here because they are part of the key
    /// hierarchy, so changing one is a protocol change.
    public static let chainStep = "cha7-fs-chain-v1"
    public static let chainKey = "cha7-fs-key-v1"
    /// The seed of the epoch's ML-KEM-768 key pair: a different label from the
    /// X25519 secret, so knowing one gives neither the other nor the chain key.
    public static let chainKem = "cha7-fs-mlkem-v1"
    /// The passkey backup: the seed of an account wrapped under a passkey's
    /// secret, the account's data under its seed, and a passkey's label
    /// (the web's passkeycrypto.ts).
    public static let pkWrap = "cha7-pk-wrap-v1"
    public static let pkData = "cha7-pk-data-v1"
    public static let pkMeta = "cha7-pk-meta-v1"
    /// What an account signs to upload its data blob (shared/src/passkey.ts).
    public static let pkDataSig = "cha7-pkdata-v1"
}

/// The numbers a client must not invent its own version of.
public enum Cha7Time {
    public static let rotateMs: Int64 = 24 * 60 * 60 * 1_000
    public static let rkeyGraceMs: Int64 = 7 * rotateMs
    public static let rkeyMarginMs: Int64 = 2 * rotateMs
    public static let maxFutureMs: Int64 = 10 * 60 * 1_000
    public static let handoffEpoch: Int = 0

    /// Time cut into UTC days.
    public static func epoch(ofMs ms: Int64) -> Int { Int(floor(Double(ms) / Double(rotateMs))) }

    /// Fixed by the epoch, and the epoch is inside the signature: nobody can
    /// stretch it, the server included.
    public static func rkeyExpiry(_ e: Int) -> Int64 { Int64(e + 1) * rotateMs + rkeyGraceMs }

    /// May a message be sealed to the key of epoch `e` now?
    public static func rkeyUsable(_ e: Int, now: Int64) -> Bool {
        e > handoffEpoch && e <= epoch(ofMs: now) + 1 && now < rkeyExpiry(e)
    }

    /// The oldest epoch whose private key still has to be kept.
    public static func oldestNeeded(now: Int64, keepMs: Int64) -> Int {
        max(1, Int(floor(Double(now - rkeyGraceMs - keepMs - rkeyMarginMs) / Double(rotateMs))))
    }

    /// The record a sender should get now: the key of the current epoch, or the
    /// newest older one still usable. nil: nothing usable is published.
    public static func currentRkey(_ epochs: [Int], now: Int64) -> Int? {
        let cur = epoch(ofMs: now)
        var best: Int?
        for e in epochs where e <= cur && rkeyUsable(e, now: now) {
            if best == nil || e > best! { best = e }
        }
        return best
    }
}

/// The only randomness the client needs (X25519 clamps what it is given).
public func cha7RandomBytes(_ n: Int) -> Data {
    var bytes = [UInt8](repeating: 0, count: n)
    for i in 0..<n { bytes[i] = UInt8.random(in: 0...255) }
    return Data(bytes)
}
