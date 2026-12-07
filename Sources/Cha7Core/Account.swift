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
    func seed() throws -> Data?
    /// The seed is kept (replacing what was there).
    func put(_ seed: Data) throws
    /// The seed is gone.
    func clear() throws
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

    public init(account: String) { self.account = account }

    /// What the system said, as its own code.
    public enum Failure: Error, Equatable {
        case status(Int32)
    }

    private func query() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
        ]
    }

    /// The bytes of the item, or nil when it is not there.
    public func read() throws -> Data? {
        var q = query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.status(status) }
        return out as? Data
    }

    /// The item is (re)written with these bytes.
    public func write(_ data: Data) throws {
        var q = query()
        q[kSecValueData as String] = data
        // Unlocked with the login keychain, and never on another Mac.
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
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
}

/// The Keychain, the system's own answer.
public struct KeychainSeeds: SeedKeeping {
    /// The item's service: this app's own.
    public static let service = KeychainItem.service
    /// The item's account: the identity of this device.
    public static let account = "identity"

    /// The item itself.
    private let item = KeychainItem(account: account)

    public init() {}

    /// What the system said, as its own code.
    public enum Failure: Error, Equatable {
        case status(Int32)
    }

    public func seed() throws -> Data? {
        do { return try item.read() }
        catch let KeychainItem.Failure.status(code) { throw Failure.status(code) }
    }

    public func put(_ seed: Data) throws {
        do { try item.write(seed) }
        catch let KeychainItem.Failure.status(code) { throw Failure.status(code) }
    }

    public func clear() throws {
        do { try item.clear() }
        catch let KeychainItem.Failure.status(code) { throw Failure.status(code) }
    }
}

/// A seed kept in memory: what the tests use (the Keychain is the user's, not
/// the test's).
public final class MemorySeeds: SeedKeeping, @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Data?

    public init(seed: Data? = nil) { self.bytes = seed }

    public func seed() throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        return bytes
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
        if let seed = (try? seeds.seed()) ?? nil, let identity = try? Identity(seed: seed) {
            return (identity, name)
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
        if let seed = (try? seeds.seed()) ?? nil { return seed }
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
