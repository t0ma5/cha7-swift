// The passkey's model (Cha7Core/PasskeyStore.swift), with the vault kept in
// memory: nothing here touches the Keychain, which is the user's, not the
// test's.

import XCTest
@testable import Cha7Core

final class PasskeyStoreTests: XCTestCase {

    // ---------- keeping ----------

    /// A passkey that is kept is listed, and can be taken away again.
    func testSaveListAndDelete() throws {
        let vault = MemoryPasskeyVault()
        XCTAssertEqual(try vault.records().count, 0)

        let record = try vault.save(label: "Saved on this Mac", host: "cha7.example")
        XCTAssertEqual(try vault.records().count, 1)
        XCTAssertEqual(try vault.records().first, record)
        XCTAssertEqual(record.label, "Saved on this Mac")
        XCTAssertEqual(record.host, "cha7.example")
        XCTAssertGreaterThan(record.created, 0)

        try vault.delete(record)
        XCTAssertEqual(try vault.records().count, 0)
    }

    /// The secret of one passkey is not the secret of another.
    func testSecretsDoNotMix() async throws {
        let vault = MemoryPasskeyVault()
        let one = try vault.save(label: "Saved on this Mac", host: "cha7.example")
        let two = try vault.save(label: "Saved on this Mac", host: "cha7.example")

        let secretOne = try await vault.secret(for: one)
        let secretTwo = try await vault.secret(for: two)

        XCTAssertEqual(secretOne.count, 32)
        XCTAssertEqual(secretTwo.count, 32)
        XCTAssertNotEqual(secretOne, secretTwo)
        // The secret that comes back is the one that was made for it.
        let again = try await vault.secret(for: one)
        XCTAssertEqual(again, secretOne)
    }

    /// The id of a record is the id of its wrap: HKDF of the secret, the
    /// same 16 bytes the web computes.
    func testTheIdIsTheWrapsId() async throws {
        let vault = MemoryPasskeyVault()
        let record = try vault.save(label: "Saved on this Mac", host: "cha7.example")
        let secret = try await vault.secret(for: record)
        XCTAssertEqual(record.id, try PasskeyBackup.id(prf: secret))
        XCTAssertEqual(record.id.count, 22)
    }

    /// The credential id is 16 random bytes, and it is not the same for two
    /// passkeys.
    func testTheCredentialIdIsItsOwn() throws {
        let vault = MemoryPasskeyVault()
        let one = try vault.save(label: "a", host: "h")
        let two = try vault.save(label: "a", host: "h")
        XCTAssertNotEqual(one.cred, two.cred)
        XCTAssertEqual(Base64URL.decode(one.cred)?.count, 16)
        XCTAssertEqual(Base64URL.decode(two.cred)?.count, 16)
    }

    /// The record says what the list shows: the secret is not in it.
    func testTheRecordHasNoSecret() throws {
        let vault = MemoryPasskeyVault()
        let record = try vault.save(label: "Saved on this Mac", host: "cha7.example")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record))
        let keys = try XCTUnwrap(json as? [String: Any])
        XCTAssertEqual(Set(keys.keys), ["id", "cred", "label", "host", "created"])
    }

    // ---------- the lines ----------

    /// Every failure of the crypto has its own line, word for word as the
    /// web's client has them.
    func testTheLinesOfTheFailures() {
        XCTAssertEqual(PasskeyStore.pkLine(PasskeyBackup.Fail.prf),
                       "This password manager can't keep a key for cha7.")
        XCTAssertEqual(PasskeyStore.pkLine(PasskeyBackup.Fail.version),
                       "This backup was made by a newer cha7. Update the app and try again.")
        XCTAssertEqual(PasskeyStore.pkLine(PasskeyBackup.Fail.big),
                       "Too many contacts and groups for a passkey backup. Use a backup file.")
        XCTAssertEqual(PasskeyStore.pkLine(PasskeyBackup.Fail.wrap),
                       "This backup doesn't open. It was changed, or it belongs to another passkey.")
        XCTAssertEqual(PasskeyStore.pkLine(PasskeyBackup.Fail.account),
                       "This backup doesn't open. It was changed, or it belongs to another passkey.")
        XCTAssertEqual(PasskeyStore.pkLine(PasskeyBackup.Fail.data),
                       "This backup doesn't open. It was changed, or it belongs to another passkey.")
    }

    /// The lines are the web's, character for character.
    func testTheLinesAreTheWebs() {
        XCTAssertEqual(PasskeyStore.noKey, "This password manager can't keep a key for cha7.")
        XCTAssertEqual(PasskeyStore.deviceOnly,
                       "This passkey stays on this device only, so it is no backup.")
        XCTAssertEqual(PasskeyStore.noOpen,
                       "This backup doesn't open. It was changed, or it belongs to another passkey.")
        XCTAssertEqual(PasskeyStore.newer,
                       "This backup was made by a newer cha7. Update the app and try again.")
        XCTAssertEqual(PasskeyStore.tooBig,
                       "Too many contacts and groups for a passkey backup. Use a backup file.")
    }

    // ---------- device only ----------

    /// A vault that cannot put its passkeys in the iCloud Keychain keeps
    /// them here: that is not a backup, and the app says so.
    func testAVaultThatCannotSyncIsDeviceOnly() {
        let here = MemoryPasskeyVault(canSyncToICloud: false)
        XCTAssertFalse(PasskeyStore.travels(here))
        XCTAssertEqual(PasskeyStore.backupLine(for: here),
                       "This passkey stays on this device only, so it is no backup.")
    }

    /// A vault that travels is a backup: there is nothing to say.
    func testAVaultThatTravelsHasNothingToSay() {
        let anywhere = MemoryPasskeyVault(canSyncToICloud: true)
        XCTAssertTrue(PasskeyStore.travels(anywhere))
        XCTAssertEqual(PasskeyStore.backupLine(for: anywhere), "")
    }

    // ---------- the finger ----------

    /// A passkey behind a finger that was not put on it is not lost: it
    /// says so, and asks again later.
    func testTheFingerIsAskedAndItsNoIsNotALoss() async throws {
        let vault = MemoryPasskeyVault(gate: RefusingGate())
        let record = try vault.save(label: "Saved on this Mac", host: "cha7.example")
        do {
            _ = try await vault.secret(for: record)
            XCTFail("the secret came out without the finger")
        } catch let error as PasskeyVaultError {
            XCTAssertEqual(error, .notOpened)
        }
        // The passkey is still there.
        XCTAssertEqual(try vault.records().count, 1)
    }

    /// A passkey that is not here says so, instead of answering with
    /// another passkey's secret.
    func testAMissingPasskeyIsNotFound() async throws {
        let vault = MemoryPasskeyVault()
        let record = try vault.save(label: "Saved on this Mac", host: "cha7.example")
        try vault.delete(record)
        do {
            _ = try await vault.secret(for: record)
            XCTFail("a secret came out of nowhere")
        } catch let error as PasskeyVaultError {
            XCTAssertEqual(error, .notFound)
        }
    }

    // ---------- the gate of the tests ----------

    /// A finger that is never put on it.
    private struct RefusingGate: SeedGate {
        var available: Bool { true }
        func open() async throws -> SeedGrant { throw SeedNotOpened() }
    }
}
