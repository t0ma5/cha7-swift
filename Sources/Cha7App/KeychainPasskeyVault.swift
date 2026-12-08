// The passkey's vault on this Mac: the system's own Keychain.
//
// The web client keeps the backup in the browser's password manager. Here
// the secret lives in an item of this app's in the Keychain, and the finger
// (BiometricGate) opens it, exactly like the seed's item. One item per
// passkey: the account is the credential's id, the value is the secret (32
// bytes). The list of what is kept is one more item (the index): the records
// are not secret, and keeping them apart means the secrets never share an
// item.
//
// Two questions are asked of the system, and both are measured, never
// assumed:
//
//   - can this signature put an item in the iCloud Keychain? An app without
//     the iCloud entitlement gets errSecMissingEntitlement (-34018), so the
//     probe is the answer. When the answer is no, the passkey stays on this
//     Mac: it is not a backup, and the app says the upstream's line.
//   - can this signature put an item behind the finger? The same answer for
//     the data protection keychain (KeychainItem.dataProtectionAvailable).
//
// Nothing here is fatal: a Keychain that refuses an item is a refusal the
// app can show, not a crash.

import Foundation
import Security
import Cha7Core

/// The passkeys of this device, in the system's Keychain.
public struct KeychainPasskeyVault: PasskeyVault {
    /// The item with the list of the records (not secret).
    public static let indexAccount = "passkeys"
    /// What the list says about a passkey made here.
    public static let defaultLabel = "Saved on this Mac"

    /// The finger, when there is one.
    private let gate: SeedGate?

    /// - Parameter gate: what has to say yes before a secret comes out.
    ///   nil means the Keychain's own password is the only thing in the way.
    public init(gate: SeedGate? = nil) { self.gate = gate }

    // ---------- what this vault can do ----------

    public var canSyncToICloud: Bool { Self.iCloudAvailable }

    public var behindFingerprint: Bool { KeychainItem.dataProtectionAvailable }

    /// Whether this app's signature may keep an item in the iCloud Keychain.
    ///
    /// Measured with a throwaway item that is removed again: the item is
    /// written with kSecAttrSynchronizable, and the system's answer is
    /// taken as it is. An app whose signature has no iCloud entitlement
    /// gets errSecMissingEntitlement (-34018) and the answer is no: the
    /// passkey stays on this Mac, and it is no backup.
    public static let iCloudAvailable: Bool = {
        let account = "probe-\(UUID().uuidString)"
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainItem.service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: Data([0]),
        ]
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return false }
        let remove: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainItem.service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(remove as CFDictionary)
        return true
    }()

    // ---------- keeping ----------

    public func save(label: String, host: String) throws -> PasskeyRecord {
        let secret = cha7RandomBytes(32)
        let cred = Base64URL.encode(cha7RandomBytes(16))
        let id = try PasskeyBackup.id(prf: secret)
        let record = PasskeyRecord(id: id, cred: cred, label: label, host: host,
                                   created: Date().millisSinceEpoch)
        // The secret first, then the list: an item with no record is a
        // secret nobody can use, and a record with no item is a line that
        // opens nothing.
        try writeSecret(secret, cred: cred)
        do {
            var rows = try readIndex()
            rows.append(record)
            try writeIndex(rows)
        } catch {
            // The list did not take it: the secret goes away with it.
            try? KeychainItem(account: cred, home: .login).clear()
            try? KeychainItem(account: cred, home: .dataProtection).clear()
            throw error
        }
        return record
    }

    public func delete(_ record: PasskeyRecord) throws {
        try? KeychainItem(account: record.cred, home: .login).clear()
        try? KeychainItem(account: record.cred, home: .dataProtection).clear()
        let rows = (try? readIndex()) ?? []
        let left = rows.filter { $0.cred != record.cred }
        if left.count != rows.count { try writeIndex(left) }
    }

    public func records() throws -> [PasskeyRecord] {
        let rows = try readIndex()
        // A record whose secret is gone opens nothing: it is not listed.
        return rows.filter { itemExists($0.cred) }
    }

    // ---------- the secret ----------

    public func secret(for record: PasskeyRecord) async throws -> Data {
        // Behind the finger: the system asks, and the answer comes with the
        // item.
        if KeychainItem.dataProtectionAvailable {
            do {
                if let data = try KeychainItem(account: record.cred, home: .dataProtection).read() {
                    return data
                }
            } catch let KeychainItem.Failure.status(code)
                where code == errSecUserCanceled || code == errSecAuthFailed
                    || code == errSecInteractionNotAllowed {
                // The finger was not accepted. The passkey is NOT lost.
                throw PasskeyVaultError.notOpened
            }
        }
        // The local item: the finger opens it, and the answer goes with the
        // read, so the Mac's password is not asked for.
        let grant = try await openGate(cred: record.cred)
        do {
            guard let data = try KeychainItem(account: record.cred, home: .login).read(grant: grant) else {
                throw PasskeyVaultError.notFound
            }
            refreshIdentityIfNeeded(data, cred: record.cred)
            return data
        } catch let KeychainItem.Failure.status(code) {
            if code == errSecUserCanceled || code == errSecAuthFailed
                || code == errSecInteractionNotAllowed {
                throw PasskeyVaultError.notOpened
            }
            throw PasskeyVaultError.status(code)
        }
    }

    /// The finger is asked only when there is something to open: a first
    /// passkey has no secret yet, and asking before that would ask for
    /// nothing.
    private func openGate(cred: String) async throws -> SeedGrant? {
        guard let gate, gate.available, itemExists(cred) else { return nil }
        do { return try await gate.open() }
        catch { throw PasskeyVaultError.notOpened }
    }

    // ---------- the items ----------

    /// The secret goes behind the finger when the system lets this app put
    /// an item there; otherwise it goes to the local item, which works
    /// today (and which is why the app can say DEVICE_ONLY instead of
    /// failing).
    private func writeSecret(_ secret: Data, cred: String) throws {
        if KeychainItem.dataProtectionAvailable {
            do {
                try KeychainItem(account: cred, home: .dataProtection).write(secret)
                return
            } catch let KeychainItem.Failure.status(code) where code == errSecMissingEntitlement {
                // The system said no (no entitlement): the local item it is.
            }
        }
        do {
            try KeychainItem(account: cred, home: .login).write(secret)
        } catch let KeychainItem.Failure.status(code) {
            throw PasskeyVaultError.status(code)
        }
    }

    /// Whether the secret of this passkey is here, without asking anyone.
    private func itemExists(_ cred: String) -> Bool {
        KeychainItem(account: cred, home: .login).existsWithoutAsking()
            || KeychainItem(account: cred, home: .dataProtection).existsWithoutAsking()
    }

    // ---------- the list of the records ----------

    private func readIndex() throws -> [PasskeyRecord] {
        guard let data = try KeychainItem(account: Self.indexAccount, home: .login).read() else {
            return []
        }
        // The index is an item of the Keychain like any other: it is written
        // again when the app's identity has changed (see below).
        refreshIndexIfNeeded(data)
        let rows = (try? JSONDecoder().decode([PasskeyRecord].self, from: data)) ?? []
        return rows
    }

    private func writeIndex(_ rows: [PasskeyRecord]) throws {
        let data = try JSONEncoder().encode(rows)
        do {
            try KeychainItem(account: Self.indexAccount, home: .login).write(data)
        } catch let KeychainItem.Failure.status(code) {
            throw PasskeyVaultError.status(code)
        }
    }

    // ---------- the identity of the app ----------

    /// The item written again under the app's current identity.
    ///
    /// An item of the Keychain belongs to the app that wrote it, so when
    /// the app is built again macOS asks for the password of the Mac once
    /// more ("cha7 wants to use your confidential information"). So when the
    /// identity has changed, the item is written again: the copy that is
    /// written first is the one that stays if anything goes wrong, and the
    /// old item goes only when the new one is there.
    ///
    /// The identity is the certificate, so this happens once (when the app
    /// starts being signed with it) and not on every build. It is the same
    /// criterion the seed uses (see KeychainSeeds.refreshIdentityIfNeeded).
    private func refreshIdentityIfNeeded(_ secret: Data, cred: String) {
        guard let now = KeychainItem.identityFingerprint() else { return }
        let marker = "cha7-passkey-keychain-identity"
        let key = marker + "." + cred
        if UserDefaults.standard.string(forKey: key) == now { return }
        let item = KeychainItem(account: cred, home: .login)
        let moved = KeychainItem(account: cred + "-moved", home: .login)
        guard (try? moved.write(secret)) != nil else { return }
        try? item.clear()
        try? item.write(secret)
        try? moved.clear()
        UserDefaults.standard.set(now, forKey: key)
    }

    /// The index written again under the app's current identity: the same
    /// criterion as the secret's item above.
    private func refreshIndexIfNeeded(_ data: Data) {
        guard let now = KeychainItem.identityFingerprint() else { return }
        let key = "cha7-passkey-keychain-identity.index"
        if UserDefaults.standard.string(forKey: key) == now { return }
        let item = KeychainItem(account: Self.indexAccount, home: .login)
        let moved = KeychainItem(account: Self.indexAccount + "-moved", home: .login)
        guard (try? moved.write(data)) != nil else { return }
        try? item.clear()
        try? item.write(data)
        try? moved.clear()
        UserDefaults.standard.set(now, forKey: key)
    }
}
