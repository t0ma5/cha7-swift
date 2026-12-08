// The passkey's home: what a passkey is, where it is kept, and the lines
// the screen shows about it.
//
// The web client keeps the backup in the browser's password manager: the
// credential is a WebAuthn credential, and the key it gives (the PRF
// extension) is what opens the wrap. macOS has no PRF extension in WebAuthn,
// so the platform's equivalent is the system's own Keychain: the secret lives
// in an item of this app's, behind the finger (the gate in
// Cha7App/Biometrics.swift), and the credential is that item's account.
//
// What stays the same as the web: the id of the wrap (HKDF of the secret, 16
// bytes), the lines the screen shows, and the upstream's own rule: a passkey
// that stays on one device is not a backup.
//
// Nothing here talks to the Keychain: the model is pure, and the vault is
// the seam (see Cha7App/KeychainPasskeyVault.swift for the real one and
// MemoryPasskeyVault below for the one the tests use).

import Foundation

/// What a passkey backup keeps about one passkey.
///
/// The secret of the passkey is NOT in here: it is in the Keychain (or, in
/// the tests, in memory). What is here is what the list shows and what the
/// server is asked for.
public struct PasskeyRecord: Codable, Sendable, Equatable {
    /// Where the wrap of this passkey is kept at the server: HKDF of the
    /// secret, 16 bytes, base64url (the web's pkId).
    public var id: String
    /// The credential's id: 16 random bytes, base64url. It is the web's
    /// WebAuthn credential id, and it is the account of the Keychain item.
    public var cred: String
    /// What the list says about it ("Saved on this Mac").
    public var label: String
    /// The address it works on (the RP ID).
    public var host: String
    /// When it was made (ms).
    public var created: Double

    public init(id: String, cred: String, label: String, host: String, created: Double) {
        self.id = id
        self.cred = cred
        self.label = label
        self.host = host
        self.created = created
    }
}

/// What a vault can say no with.
public enum PasskeyVaultError: Error, Equatable, Sendable {
    /// There is no passkey with that id here.
    case notFound
    /// The finger was not put on it (or the system could not ask). The
    /// passkey is NOT lost: asking again is all it takes.
    case notOpened
    /// What the system said, as its own code.
    case status(Int32)
}

/// Where the passkeys of this device are kept.
///
/// The web's password manager is the vault there; on this Mac it is the
/// system's Keychain. Both are asked the same three questions: can this
/// vault keep a passkey, can it give its secret back, and can it travel to
/// another device.
public protocol PasskeyVault: Sendable {
    /// Whether the passkeys kept here can travel to another Mac (the iCloud
    /// Keychain). Measured, never assumed: an app whose signature has no
    /// iCloud entitlement cannot put an item there at all.
    var canSyncToICloud: Bool { get }

    /// Whether the passkeys kept here are behind the fingerprint.
    var behindFingerprint: Bool { get }

    /// Keeps a new passkey: the secret is made here, and the record of it
    /// comes back.
    ///
    /// The id of the record is the id of the wrap (HKDF of the secret), so
    /// the server can be asked for that wrap later.
    func save(label: String, host: String) throws -> PasskeyRecord

    /// The secret of a passkey: what the web's PRF extension gives, and what
    /// opens the wrap.
    func secret(for record: PasskeyRecord) async throws -> Data

    /// The passkeys kept here.
    func records() throws -> [PasskeyRecord]

    /// A passkey is gone. It is not an error when it was already gone.
    func delete(_ record: PasskeyRecord) throws
}

/// A passkey vault kept in memory: what the tests use (the Keychain is the
/// user's, not the test's).
public final class MemoryPasskeyVault: PasskeyVault, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: Data] = [:]
    private var rows: [PasskeyRecord] = []
    /// The finger in front of the secrets, when there is one.
    private let gate: SeedGate?

    /// - Parameter canSyncToICloud: whether these passkeys travel to another
    ///   Mac (the tests set this to false for the device-only case).
    /// - Parameter behindFingerprint: whether these passkeys are behind the
    ///   finger.
    /// - Parameter gate: what has to say yes before a secret comes out.
    public init(canSyncToICloud: Bool = true, behindFingerprint: Bool = true,
                gate: SeedGate? = nil) {
        self.canSyncToICloud = canSyncToICloud
        self.behindFingerprint = behindFingerprint
        self.gate = gate
    }

    public let canSyncToICloud: Bool
    public let behindFingerprint: Bool

    public func save(label: String, host: String) throws -> PasskeyRecord {
        let secret = cha7RandomBytes(32)
        let cred = Base64URL.encode(cha7RandomBytes(16))
        let id = try PasskeyBackup.id(prf: secret)
        let record = PasskeyRecord(id: id, cred: cred, label: label, host: host,
                                   created: Date().millisSinceEpoch)
        lock.withLock {
            secrets[cred] = secret
            rows.append(record)
        }
        return record
    }

    public func secret(for record: PasskeyRecord) async throws -> Data {
        if let gate, gate.available {
            // The finger was not put on it: the passkey is not lost.
            do { _ = try await gate.open() }
            catch { throw PasskeyVaultError.notOpened }
        }
        guard let secret = lock.withLock({ secrets[record.cred] }) else {
            throw PasskeyVaultError.notFound
        }
        return secret
    }

    public func records() throws -> [PasskeyRecord] {
        lock.withLock { rows }
    }

    public func delete(_ record: PasskeyRecord) throws {
        lock.withLock {
            secrets.removeValue(forKey: record.cred)
            rows.removeAll { $0.cred == record.cred }
        }
    }
}

/// The passkey backup, as the web's client has it.
public enum PasskeyStore {
    /// The password manager gave no key.
    public static let noKey = "This password manager can't keep a key for cha7."
    /// The passkey stays on this device: it is not a backup.
    public static let deviceOnly = "This passkey stays on this device only, so it is no backup."
    /// The backup did not open.
    public static let noOpen = "This backup doesn't open. It was changed, or it belongs to another passkey."
    /// The backup was made by a newer cha7.
    public static let newer = "This backup was made by a newer cha7. Update the app and try again."
    /// The backup is over the server's limit.
    public static let tooBig = "Too many contacts and groups for a passkey backup. Use a backup file."
    /// What a failure of something else says.
    public static let didNotWork = "That did not work. Try again."

    /// Any failure of the crypto as one short line (the web's pkLine).
    public static func pkLine(_ fail: PasskeyBackup.Fail) -> String {
        switch fail {
        case .prf: return noKey
        case .version: return newer
        case .big: return tooBig
        case .wrap, .account, .data: return noOpen
        }
    }

    /// Any failure at all as one short line (the web's pkLine).
    public static func pkLine(_ error: any Error) -> String {
        if let fail = error as? PasskeyBackup.Fail { return pkLine(fail) }
        if let message = (error as? NSError)?.userInfo[NSLocalizedDescriptionKey] as? String,
           !message.isEmpty { return message }
        return didNotWork
    }

    /// Whether the passkeys kept here are a backup that travels: only a
    /// vault that can put them in the iCloud Keychain is.
    ///
    /// This is the upstream's own rule (web/src/lib/passkey.ts): a passkey
    /// that stays on this device is no backup.
    public static func travels(_ vault: any PasskeyVault) -> Bool {
        vault.canSyncToICloud
    }

    /// The line the screen shows about this device's passkeys: empty when
    /// they can be a backup that travels, DEVICE_ONLY when they stay here.
    public static func backupLine(for vault: any PasskeyVault) -> String {
        travels(vault) ? "" : deviceOnly
    }
}
