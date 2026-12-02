// Forgetting a device: the signed proof (shared/src/devices.ts). A device that
// forgets another device signs a statement with the account key, and the
// forgotten device wipes itself only if the statement is by its own account
// key and names its own device id. The statement stays true for good, so the
// only rule is: it may not name a time in the future beyond the skew.
//
// The web's functions are ports one-for-one; the check order is the web's
// (strict parse, device id, future rule, then the Ed25519 verify).

import Foundation

public enum Unlink {
    /// The signed statement: device `id` of this account is forgotten (signed at `ts`).
    public struct Proof: Sendable, Equatable {
        public var id: String
        public var ts: Int64
        public var sig: String

        public init(id: String, ts: Int64, sig: String) {
            self.id = id
            self.ts = ts
            self.sig = sig
        }
    }

    /// Device id: 16 random bytes, base64url (22 chars). DEVICE_RE in devices.ts.
    public static let devicePattern = "^[A-Za-z0-9_-]{22}$"
    /// Ed25519 signature, 64 bytes as base64url (86 chars). SIG_RE in protocol.ts.
    public static let sigPattern = "^[A-Za-z0-9_-]{86}$"

    /**
     * The bytes the inbox signs for the statement. The context is unlink, the
     * fields are the account, the device id and the timestamp — the order the
     * web signs in.
     */
    public static func signingBytes(inbox: String, device: String, ts: Int64) -> Data {
        Canonical.bytes(context: Ctx.unlink, fields: [inbox, device, String(ts)])
    }

    /// Strict shape check. Returns a clean copy or nil. The web's parseUnlinkProof.
    public static func parse(_ x: JSONValue?) -> Proof? {
        guard case .object(let kv)? = x else { return nil }
        var id: String?
        var ts: Int64?
        var sig: String?
        for (key, value) in kv {
            switch key {
            case "id":
                if case .string(let s) = value { id = s }
            case "ts":
                // The web: typeof number, Number.isSafeInteger, ts > 0.
                ts = value.intValue
            case "sig":
                if case .string(let s) = value { sig = s }
            default:
                break
            }
        }
        guard let id = id, matches(devicePattern, id),
              let ts = ts, ts > 0,
              let sig = sig, matches(sigPattern, sig)
        else { return nil }
        return Proof(id: id, ts: ts, sig: sig)
    }

    /**
     * Does `x` prove that the account `inbox` forgot the device `device`? The
     * statement stays true for good (a forgotten device never comes back under
     * its id), so it has no expiry: only one stamped in the future is refused.
     * `verify`: an Ed25519 check (the app's or the server's).
     *
     * The web's unlinkProofOk; the order of the checks is the web's.
     */
    public static func proofOk(
        _ x: JSONValue?,
        inbox: String,
        device: String,
        now: Int64,
        verify: (_ inbox: String, _ sig: String, _ data: Data) -> Bool
    ) -> Bool {
        guard let p = parse(x), p.id == device, Double(p.ts) <= Double(now) + Cha7Protocol.authSkewMs else {
            return false
        }
        return verify(inbox, p.sig, signingBytes(inbox: inbox, device: device, ts: p.ts))
    }

    private static func matches(_ pattern: String, _ s: String) -> Bool {
        guard let re = try? NSRegularExpression(pattern: pattern) else {
            return false
        }
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        // Anchored: the whole string must match the pattern.
        return re.firstMatch(in: s, range: range) != nil
    }
}
