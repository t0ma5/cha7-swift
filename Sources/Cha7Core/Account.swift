// This device's account: the seed, and the row that says what it is.
//
// The account IS the seed: whoever holds it is the account. The seed used to
// be a line in the app's own database, in the user's own folder, where any
// process on the machine could read it. It lives in the Keychain now, and the
// row keeps only what is not secret: the name, the certificate, the admin
// flag, and when the account was made.
//
// The Keychain is the system's own answer, not an invention of this app: the
// item belongs to this application, it is unlocked with the login keychain,
// and it does not travel to another Mac (the backup file is how an account
// travels).

import Foundation
import Security

/// Where the seed of this device's account is kept.
public protocol SeedKeeping: Sendable {
    /// The seed, or nil when there is none.
    func seed() async throws -> Data?
    /// The seed is kept (replacing what was there).
    func put(_ seed: Data) throws
    /// The seed is gone.
    func clear() throws

    /// Whether the seed is behind the fingerprint (the data protection
    /// keychain). False for the stores that have no such thing.
    var guardedByFingerprint: Bool { get }
}

extension SeedKeeping {
    /// Nothing here is behind the finger.
    public var guardedByFingerprint: Bool { false }
}

/// What the gate gives the Keychain: the extra words for its query.
///
/// The gate is the finger (the app asks it), and the answer travels to the
/// Keychain as the context that says "this person was already verified", so
/// the Keychain does not ask for the password of the Mac.
public struct SeedGrant: @unchecked Sendable {
    public let query: [String: Any]
    public init(query: [String: Any] = [:]) { self.query = query }
}

/// What has to say yes before the seed is read.
///
/// The default is a gate that always says yes: then the Keychain's own
/// password is the only thing in the way. The app's own gate is the finger
/// (see Cha7App/Biometrics.swift).
public protocol SeedGate: Sendable {
    /// Whether there is a gate here at all: a Mac without a finger has none.
    var available: Bool { get }
    /// Asks the person. Throws SeedNotOpened when the answer was no.
    func open() async throws -> SeedGrant
}

/// Where an item of this app lives in the system's Keychain.
public enum KeychainHome: String, Sendable {
    /// The login keychain: the system's own file, unlocked with the password
    /// of the user. It is what an app without a special signature uses.
    case login
    /// The data protection keychain: unlocked with the passcode of this
    /// device or with the finger on it, and it never asks for the login
    /// keychain. macOS only lets an app in when its signature carries a
    /// keychain access group that the system authorises (a provisioning
    /// profile, or a Developer ID); without one the system refuses
    /// (errSecMissingEntitlement).
    case dataProtection
}

/// An item of this app's own in the system's Keychain.
///
/// The seed has its own item ("identity") and the automatic backup's key
/// another one ("autoBackup"): a secret of the app is never in the
/// database, because the rows of this app are plain text.
public struct KeychainItem: Sendable {
    /// The item's service: this app's own.
    public static let service = "app.cha7.mac"
    /// The item's account: what says which one it is.
    public let account: String
    /// Which Keychain it is in.
    public let home: KeychainHome

    public init(account: String, home: KeychainHome = .login) {
        self.account = account
        self.home = home
    }

    /// What the system said, as its own code.
    public enum Failure: Error, Equatable {
        case status(Int32)
    }

    private func query() -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
        ]
        if home == .dataProtection {
            q[kSecUseDataProtectionKeychain as String] = true
        }
        return q
    }

    /// The bytes of the item, or nil when it is not there.
    ///
    /// The grant is what the gate gave: it rides along in the query, so the
    /// Keychain opens the item with the answer the person already gave (the
    /// finger) instead of asking for the password of the Mac.
    public func read(grant: SeedGrant? = nil) throws -> Data? {
        var q = query()
        if let grant { for (key, value) in grant.query { q[key] = value } }
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.status(status) }
        return out as? Data
    }

    /// Whether the item is there, without asking for the finger: when it is
    /// behind the finger, the system says "it is there and it wants you"
    /// instead of opening it.
    public func existsWithoutAsking() -> Bool {
        var q = query()
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        let status = SecItemCopyMatching(q as CFDictionary, nil)
        // errSecInteractionNotAllowed: it is there, and it needs the person.
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    /// The item is (re)written with these bytes.
    public func write(_ data: Data) throws {
        var q = query()
        q[kSecValueData as String] = data
        switch home {
        case .login:
            // Unlocked with the login keychain, and never on another Mac.
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        case .dataProtection:
            // The finger (or the passcode) opens it, and never on another Mac.
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .userPresence, &error)
            else { throw Failure.status(errSecParam) }
            q[kSecAttrAccessControl as String] = access
        }
        let status = SecItemAdd(q as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let up = SecItemUpdate(query() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            guard up == errSecSuccess else { throw Failure.status(up) }
            return
        }
        guard status == errSecSuccess else { throw Failure.status(status) }
    }

    /// The item is gone.
    public func clear() throws {
        let status = SecItemDelete(query() as CFDictionary)
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess else { throw Failure.status(status) }
    }

    /// The app's own identity, as the system sees it: the fingerprint of the
    /// certificate it is signed with.
    ///
    /// This is what tells the Keychain that this build is the same app as the
    /// one that wrote the item: the certificate stays the same from build to
    /// build, so the item does not have to be written again (and the person
    /// is not asked for the password of the Mac after every change). The
    /// hash of the code itself is no good for this: it changes with every
    /// build.
    ///
    /// nil when there is no bundle to ask about (the dev build) or when the
    /// app is signed ad-hoc: then there is no identity to keep, and the item
    /// is left alone.
    public static func identityFingerprint() -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess,
              let code
        else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &info) == errSecSuccess,
              let info
        else { return nil }
        let attrs = info as NSDictionary
        guard let chain = attrs[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = chain.first
        else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        return der.map { String(format: "%02x", $0) }.joined()
    }

    /// Whether this app may use the data protection keychain at all.
    ///
    /// The system says no (errSecMissingEntitlement, -34018) when the
    /// signature does not carry a keychain access group that it authorises,
    /// and it kills the app when one claims a group it does not have. So the
    /// answer is measured, not assumed: a throwaway item is written and
    /// removed. The answer does not change while the app runs.
    public static let dataProtectionAvailable: Bool = {
        let probe = KeychainItem(account: "probe-\(UUID().uuidString)", home: .dataProtection)
        do {
            try probe.write(Data([0]))
            try? probe.clear()
            return true
        } catch {
            return false
        }
    }()
}

/// The Keychain, the system's own answer.
public struct KeychainSeeds: SeedKeeping {
    /// The item's service: this app's own.
    public static let service = KeychainItem.service
    /// The item's account: the identity of this device.
    public static let account = "identity"

    /// The item in the login keychain.
    private let login = KeychainItem(account: account, home: .login)
    /// The item behind the finger.
    private let secure = KeychainItem(account: account, home: .dataProtection)
    /// The copy that is left behind while the item is written again.
    private let moved = KeychainItem(account: account + "-moved", home: .login)
    /// The finger, when there is one.
    private let gate: SeedGate?
    /// Whether there is a seed in this Mac's Keychain at all.
    public static func storedSeedExists() -> Bool {
        KeychainItem(account: account, home: .login).existsWithoutAsking()
            || KeychainItem(account: account, home: .dataProtection).existsWithoutAsking()
    }

    /// - Parameter gate: what has to say yes before the seed is read. nil
    ///   means the Keychain's own password is the only thing in the way.
    public init(gate: SeedGate? = nil) { self.gate = gate }

    /// What the system said, as its own code.
    public enum Failure: Error, Equatable {
        case status(Int32)
        /// The person did not open the item with the finger (or the system
        /// could not ask). The seed is still there.
        case notOpened
    }

    public func seed() async throws -> Data? {
        if KeychainItem.dataProtectionAvailable {
            do {
                if let data = try secure.read() {
                    // The item behind the finger has just been read: the copy
                    // in the login keychain goes away now.
                    try? login.clear()
                    return data
                }
            } catch let KeychainItem.Failure.status(code)
                where code == errSecUserCanceled || code == errSecAuthFailed
                    || code == errSecInteractionNotAllowed {
                // The finger was not accepted. The account is NOT lost.
                throw SeedNotOpened()
            }
            // The copy in the login keychain: the finger opens it, and the
            // answer goes with the read.
            let grant = try await openGate()
            if let data = try login.read(grant: grant) {
                // It moves to the item behind the finger. The old copy stays
                // until the new one has been read once, so nothing is ever
                // lost in the move.
                try? secure.write(data)
                refreshIdentityIfNeeded(data)
                return data
            }
            // A move that was interrupted: the copy that was left behind.
            if let data = try? moved.read(grant: grant) { return data }
            return nil
        }
        let grant = try await openGate()
        do {
            guard let data = try login.read(grant: grant) else {
                // A move that was interrupted: the copy that was left behind.
                return try? moved.read(grant: grant)
            }
            refreshIdentityIfNeeded(data)
            return data
        }
        catch let KeychainItem.Failure.status(code) { throw Failure.status(code) }
    }

    /// The gate says yes, or the finger was not put on it.
    ///
    /// It is not asked when there is nothing behind it: a first run has no
    /// seed yet, and asking for the finger before there is anything to open
    /// would be asking for nothing.
    private func openGate() async throws -> SeedGrant? {
        guard let gate, gate.available, Self.storedSeedExists() else { return nil }
        return try await gate.open()
    }

    public func put(_ seed: Data) throws {
        if KeychainItem.dataProtectionAvailable {
            do { try secure.write(seed) }
            catch let KeychainItem.Failure.status(code) { throw Failure.status(code) }
            try? login.clear()
            return
        }
        do { try login.write(seed) }
        catch let KeychainItem.Failure.status(code) { throw Failure.status(code) }
    }

    public func clear() throws {
        do { try secure.clear() } catch { /* it may never have been there */ }
        do { try login.clear() }
        catch let KeychainItem.Failure.status(code) { throw Failure.status(code) }
    }

    /// The item written again under the app's current identity.
    ///
    /// The item of the Keychain belongs to the app that wrote it, so when the
    /// app is built again macOS asks for the password once more ("cha7 wants
    /// to use your confidential information") and the user has to answer it
    /// after every change. So when the identity has changed, the item is
    /// written again: the copy that is written first is the one that stays
    /// if anything goes wrong, and the old item goes only when the new one
    /// is there.
    ///
    /// The identity is the certificate, so this happens once (when the app
    /// starts being signed with it) and not on every build.
    private func refreshIdentityIfNeeded(_ data: Data) {
        guard let now = KeychainItem.identityFingerprint() else { return }
        let marker = "cha7-keychain-identity"
        if UserDefaults.standard.string(forKey: marker) == now { return }
        guard (try? moved.write(data)) != nil else { return }
        try? login.clear()
        try? login.write(data)
        try? moved.clear()
        UserDefaults.standard.set(now, forKey: marker)
    }

    /// Whether the seed is behind the finger right now.
    public var guardedByFingerprint: Bool {
        if gate?.available == true { return true }
        return KeychainItem.dataProtectionAvailable && secure.existsWithoutAsking()
    }
}

/// A seed kept in memory: what the tests use (the Keychain is the user's, not
/// the test's).
public final class MemorySeeds: SeedKeeping, @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Data?

    public init(seed: Data? = nil) { self.bytes = seed }

    public func seed() async throws -> Data? {
        lock.withLock { bytes }
    }

    public func put(_ seed: Data) throws {
        lock.lock(); defer { lock.unlock() }
        bytes = seed
    }

    public func clear() throws {
        lock.lock(); defer { lock.unlock() }
        bytes = nil
    }
}

/// This device had an account and its key can no longer be read.
public struct SeedLost: Error, Equatable {
    public init() {}
}

/// The key is there, behind the fingerprint, and the person did not put the
/// finger on it. The account is NOT lost: asking again is all it takes.
public struct SeedNotOpened: Error, Equatable {
    public init() {}
}

/// This device's account: the seed and the row.
public enum Account {
    /// The row that holds what is not secret about the account.
    public static let rowKey = "identity"

    /// This device's identity and name.
    ///
    /// - An install from before the Keychain: the seed is in the row. It moves
    ///   to the seed's home and leaves the row.
    /// - Otherwise the seed's home is asked.
    /// - A row that says there was an account but no seed anywhere means the
    ///   key is gone: that throws. The app must NOT make a new account then
    ///   (it would be a different one, and the old one's messages would stay
    ///   unreadable for ever).
    /// - With no row at all, a new account is made, and its seed goes to the
    ///   seed's home (and to the row too, if the home refused it).
    public static func load(store: Store, seeds: SeedKeeping) async throws -> (identity: Identity, name: String) {
        let row = await store.get(rowKey)
        let name = row?["name"]?.stringValue ?? ""
        // An install from before the Keychain: the seed is in the row.
        if let seedText = row?["seed"]?.stringValue, let seed = Base64URL.decode(seedText),
           let identity = try? Identity(seed: seed) {
            if let row, (try? seeds.put(seed)) != nil {
                await store.set(rowKey, withoutSeed(row))
            }
            return (identity, name)
        }
        // The seed's home.
        do {
            if let seed = try await seeds.seed(), let identity = try? Identity(seed: seed) {
                return (identity, name)
            }
        } catch is SeedNotOpened {
            // It is behind the finger and the finger was not put on it: the
            // account is not lost, and the app asks again.
            throw SeedNotOpened()
        }
        // The row says this device had an account, and the key is nowhere.
        if row != nil { throw SeedLost() }
        // No account yet.
        let seed = cha7RandomBytes(32)
        let identity = try Identity(seed: seed)
        let newName = NSFullUserName()
        let kept = (try? seeds.put(seed)) != nil
        await store.set(rowKey, identityRow(name: newName, cert: "", admin: false,
                                            created: Date().millisSinceEpoch,
                                            backedUpAt: nil, seed: kept ? nil : seed))
        return (identity, newName)
    }

    /// The account of another device becomes this device's account: the seed
    /// goes to the seed's home, and the row says what the account is.
    public static func adopt(store: Store, seeds: SeedKeeping, seed: Data, name: String,
                              cert: String, admin: Bool, created: Double) async {
        let kept = (try? seeds.put(seed)) != nil
        await store.set(rowKey, identityRow(name: name, cert: cert, admin: admin,
                                            created: created, backedUpAt: nil,
                                            seed: kept ? nil : seed))
    }

    /// The seed of this device's account, wherever it is: the seed's home
    /// first, then the row (an install from before the Keychain).
    public static func seed(store: Store, seeds: SeedKeeping) async -> Data? {
        if let seed = (try? await seeds.seed()) ?? nil { return seed }
        let row = await store.get(rowKey)
        if let text = row?["seed"]?.stringValue { return Base64URL.decode(text) }
        return nil
    }

    /// The row of an account: what is not secret about it.
    public static func identityRow(name: String, cert: String, admin: Bool, created: Double,
                                    backedUpAt: Double?, seed: Data?) -> JSONValue {
        var pairs: [(key: String, value: JSONValue)] = [
            ("v", .number(1)),
            ("name", .string(name)),
            ("cert", .string(cert)),
            ("admin", .bool(admin)),
            ("created", .number(created)),
            ("backedUpAt", backedUpAt.map { JSONValue.number($0) } ?? .null),
        ]
        if let seed { pairs.append(("seed", .string(Base64URL.encode(seed)))) }
        return .object(pairs)
    }

    /// The same row without its seed: the seed is out of the database.
    private static func withoutSeed(_ row: JSONValue) -> JSONValue {
        guard var pairs = row.object else { return row }
        pairs.removeAll { $0.key == "seed" }
        return .object(pairs)
    }
}
