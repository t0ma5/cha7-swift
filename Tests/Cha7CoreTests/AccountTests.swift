// The account of this device: the seed's home and the row that says what
// it is (Cha7Core/Account.swift).

import XCTest
@testable import Cha7Core

final class AccountTests: XCTestCase {
    /// The row as an install from before the Keychain writes it.
    private func oldRow(seed: Data, name: String = "Sam") -> JSONValue {
        .object([
            ("v", .number(1)),
            ("seed", .string(Base64URL.encode(seed))),
            ("name", .string(name)),
            ("cert", .string("")),
            ("admin", .bool(false)),
            ("created", .number(1_700_000_000_000)),
            ("backedUpAt", .null),
        ])
    }

    /// A new install: the seed goes to the seed's home, and not to the
    /// database.
    func testANewAccountKeepsItsSeedOutOfTheDatabase() async throws {
        let store = try Store(path: ":memory:")
        let seeds = MemorySeeds()
        let (identity, name) = try await Account.load(store: store, seeds: seeds)
        XCTAssertFalse(name.isEmpty)
        let read = try await seeds.seed()
        let kept = try XCTUnwrap(read)
        XCTAssertEqual(try Identity(seed: kept).publicKeyB64, identity.publicKeyB64)
        let row = await store.get("identity")
        XCTAssertNotNil(row)
        XCTAssertNil(row?["seed"]?.stringValue, "the seed is not in the database")
        XCTAssertEqual(row?["name"]?.stringValue, name)
    }

    /// An install from before the Keychain: the seed moves to its home and
    /// leaves the row.
    func testTheSeedMovesOutOfTheRow() async throws {
        let store = try Store(path: ":memory:")
        let seed = cha7RandomBytes(32)
        await store.set("identity", oldRow(seed: seed))
        let seeds = MemorySeeds()
        let (identity, name) = try await Account.load(store: store, seeds: seeds)
        XCTAssertEqual(name, "Sam")
        XCTAssertEqual(identity.publicKeyB64, try Identity(seed: seed).publicKeyB64)
        let moved = try await seeds.seed()
        XCTAssertEqual(moved, seed, "the seed moved to its home")
        let row = await store.get("identity")
        XCTAssertNil(row?["seed"]?.stringValue, "the seed left the database")
        XCTAssertEqual(row?["name"]?.stringValue, "Sam", "the rest of the row stayed")
    }

    /// A row that says there was an account and no key anywhere: the key is
    /// gone, and the app must NOT make a new one.
    func testALostKeyIsALostKey() async throws {
        let store = try Store(path: ":memory:")
        await store.set("identity", .object([
            ("v", .number(1)), ("name", .string("Sam")), ("cert", .string("")),
            ("admin", .bool(false)), ("created", .number(1)), ("backedUpAt", .null),
        ]))
        do {
            _ = try await Account.load(store: store, seeds: MemorySeeds())
            XCTFail("a lost key must not become a new account")
        } catch is SeedLost {
            // What the app does with it: the first screen, and no new account.
        }
    }

    /// The seed of an account, wherever it is.
    func testTheSeedIsFoundInEitherPlace() async throws {
        let home = cha7RandomBytes(32)
        let store = try Store(path: ":memory:")
        let seeds = MemorySeeds(seed: home)
        let fromHome = await Account.seed(store: store, seeds: seeds)
        XCTAssertEqual(fromHome, home)

        let old = cha7RandomBytes(32)
        let older = try Store(path: ":memory:")
        await older.set("identity", oldRow(seed: old))
        let fromRow = await Account.seed(store: older, seeds: MemorySeeds())
        XCTAssertEqual(fromRow, old, "an install from before the Keychain still has it")
    }

    /// Another device's account becomes this device's account: the seed goes
    /// to its home, and the row says what the account is.
    func testAnAdoptedAccount() async throws {
        let store = try Store(path: ":memory:")
        let seeds = MemorySeeds()
        let seed = cha7RandomBytes(32)
        await Account.adopt(store: store, seeds: seeds, seed: seed, name: "Ann",
                            cert: "cert", admin: true, created: 42)
        let kept = try await seeds.seed()
        XCTAssertEqual(kept, seed)
        let row = await store.get("identity")
        XCTAssertEqual(row?["name"]?.stringValue, "Ann")
        XCTAssertEqual(row?["cert"]?.stringValue, "cert")
        XCTAssertEqual(row?["admin"]?.boolValue, true)
        XCTAssertEqual(row?["created"]?.numberValue, 42)
        XCTAssertNil(row?["seed"]?.stringValue)
    }
    /// A gate that says yes: the seed is read without anything else.
    private struct YesGate: SeedGate {
        var available: Bool { true }
        func open() async throws -> SeedGrant { SeedGrant() }
    }

    /// A gate that says no: the finger was not put on.
    private struct NoGate: SeedGate {
        var available: Bool { true }
        func open() async throws -> SeedGrant { throw SeedNotOpened() }
    }

    /// A gate that is not asked, because this Mac has no finger.
    private struct NoFingerGate: SeedGate {
        var available: Bool { false }
        func open() async throws -> SeedGrant { SeedGrant() }
    }

    /// The finger was not put on: the account is not lost, and the app asks
    /// again.
    func testASeedThatWasNotOpenedIsNotLost() async throws {
        let store = try Store(path: ":memory:")
        let seed = cha7RandomBytes(32)
        let seeds = MemorySeeds(seed: seed)
        // A store whose seed is behind a gate that says no.
        struct Gated: SeedKeeping {
            let inner: SeedKeeping
            let gate: SeedGate
            func seed() async throws -> Data? {
                _ = try await gate.open()
                return try await inner.seed()
            }
            func put(_ seed: Data) throws { try inner.put(seed) }
            func clear() throws { try inner.clear() }
        }
        let gated = Gated(inner: seeds, gate: NoGate())
        do {
            _ = try await Account.load(store: store, seeds: gated)
            XCTFail("a finger that was not put on is not an open account")
        } catch is SeedNotOpened {
            // The seed is still there: nothing was lost.
            let still = try await seeds.seed()
            XCTAssertEqual(still, seed)
        }
    }

    /// The gate that says yes: the account opens.
    func testTheGateThatSaysYesOpensTheAccount() async throws {
        let store = try Store(path: ":memory:")
        let seed = cha7RandomBytes(32)
        let seeds = MemorySeeds(seed: seed)
        struct Gated: SeedKeeping {
            let inner: SeedKeeping
            let gate: SeedGate
            func seed() async throws -> Data? {
                _ = try await gate.open()
                return try await inner.seed()
            }
            func put(_ seed: Data) throws { try inner.put(seed) }
            func clear() throws { try inner.clear() }
        }
        let gated = Gated(inner: seeds, gate: YesGate())
        let (identity, _) = try await Account.load(store: store, seeds: gated)
        XCTAssertEqual(identity.publicKeyB64, try Identity(seed: seed).publicKeyB64)
    }

    /// A Mac without a finger: the gate is not asked, and the account opens.
    func testWithoutAFingerTheGateIsNotAsked() async throws {
        let store = try Store(path: ":memory:")
        let seed = cha7RandomBytes(32)
        let seeds = MemorySeeds(seed: seed)
        struct Gated: SeedKeeping {
            let inner: SeedKeeping
            let gate: SeedGate
            func seed() async throws -> Data? {
                _ = try await gate.open()
                return try await inner.seed()
            }
            func put(_ seed: Data) throws { try inner.put(seed) }
            func clear() throws { try inner.clear() }
        }
        let gated = Gated(inner: seeds, gate: NoFingerGate())
        let (identity, _) = try await Account.load(store: store, seeds: gated)
        XCTAssertEqual(identity.publicKeyB64, try Identity(seed: seed).publicKeyB64)
    }
}