// What this device remembers about the passkey backup.
//
// The web client has this in web/src/lib/passkey.ts: the `PasskeyState` row
// (the passkeys the account has saved, the hash of the data this device last
// uploaded, and the two times that say when an upload is due), the strict
// check `isState`, and the three moves the app makes on it: `passkeyOk`,
// `passkeyStale` and `passkeyRestored`.
//
// Nothing here reads or writes anything: the web keeps the row in its kv
// store ("passkeyBackup"), sealed like every other row while the app lock is
// on; the app keeps it where it keeps its own rows. This file is the row and
// the rules about it, and nothing else.

import Foundation

/// What this device remembers of the passkey backup.
public struct PasskeyState: Sendable, Equatable {
    /// The version of this row. There is only one.
    public static let version = 1

    /// Passkeys saved for this account, as last heard from the server.
    public var n: Int
    /// Hash of the data last uploaded from this device ("" when none yet).
    public var hash: String
    /// When the data at the server was last known to be fresh (uploaded here,
    /// or seen there).
    public var at: Double
    /// When this device last looked whether an upload is due.
    public var seen: Double
    /// The account's keys changed: upload at the next chance, not a day later.
    public var stale: Bool?
    /// When the last upload failed.
    public var tried: Double?
    /// Why the backup is not being kept fresh (cleared by the next upload that
    /// works).
    public var error: String?

    public init(n: Int, hash: String, at: Double, seen: Double,
                stale: Bool? = nil, tried: Double? = nil, error: String? = nil) {
        self.n = n; self.hash = hash; self.at = at; self.seen = seen
        self.stale = stale; self.tried = tried; self.error = error
    }

    // MARK: - The row, in and out

    /// The row as it is kept, in the web's key order.
    public func json() -> JSONValue {
        var kv: [(key: String, value: JSONValue)] = [
            ("v", .number(Double(PasskeyState.version))),
            ("n", .number(Double(n))),
            ("hash", .string(hash)),
            ("at", .number(at)),
            ("seen", .number(seen)),
        ]
        if let stale { kv.append(("stale", .bool(stale))) }
        if let tried { kv.append(("tried", .number(tried))) }
        if let error { kv.append(("error", .string(error))) }
        return .object(kv)
    }

    /// The strict check of the web's `isState`: the version, the count, the
    /// hash and the two times. Nothing else is looked at.
    public static func isState(_ x: JSONValue?) -> Bool {
        guard let x, case .object = x else { return false }
        guard x["v"]?.intValue == Int64(version) else { return false }
        guard x["n"]?.numberValue != nil else { return false }
        guard x["hash"]?.stringValue != nil else { return false }
        guard x["at"]?.numberValue != nil else { return false }
        guard x["seen"]?.numberValue != nil else { return false }
        return true
    }

    /// The state as it is remembered, or nil when there is none (the web's
    /// `loadPasskeyState`): a row that is not one, or one that says there
    /// are no passkeys, is no state.
    public static func load(_ x: JSONValue?) -> PasskeyState? {
        guard isState(x), let x else { return nil }
        guard (x["n"]?.numberValue ?? 0) > 0 else { return nil }
        return PasskeyState(n: Int(x["n"]?.numberValue ?? 0),
                            hash: x["hash"]?.stringValue ?? "",
                            at: x["at"]?.numberValue ?? 0,
                            seen: x["seen"]?.numberValue ?? 0,
                            stale: x["stale"]?.boolValue,
                            tried: x["tried"]?.numberValue,
                            error: x["error"]?.stringValue)
    }

    // MARK: - The three moves

    /// A passkey backup is on and its data is being kept fresh: the "No
    /// backup yet" reminder stays away (the web's `passkeyOk`).
    public static func ok(_ s: PasskeyState?) -> Bool {
        guard let s else { return false }
        return s.n > 0 && s.error == nil
    }

    /// The account's keys changed (a new chain of rotating keys): the data at
    /// the server is refreshed at the next chance (the web's `passkeyStale`).
    /// nil stays nil: there was nothing to mark.
    public static func stale(_ s: PasskeyState?) -> PasskeyState? {
        guard let s else { return nil }
        var out = s
        out.stale = true
        return out
    }

    /// This device was just restored from a passkey: it knows there is one,
    /// and refreshes the data soon (the web's `passkeyRestored`).
    public static func restored() -> PasskeyState {
        PasskeyState(n: 1, hash: "", at: 0, seen: 0)
    }
}
