// The restore rules of the passkey backup: which of this Mac's passkeys
// brings the account back (Cha7App/AppModel+Passkey.swift).
//
// The web does the same with `ask([])`: the browser shows every passkey of
// this address, the picked one gives its secret, and the account comes back
// from what the server holds for it. Here the passkeys are this Mac's own
// items of the Keychain, and they are tried one by one.

import XCTest
import Cha7Core
@testable import Cha7App

/// A box the closures can write to (the closures are Sendable).
private final class Box: @unchecked Sendable {
    var ids: [String] = []
}

final class PasskeyRestoreTests: XCTestCase {
    private let seed = Data((0..<32).map { UInt8($0) })
    private let prf = Data((0..<32).map { UInt8(255 - Int($0)) })
    /// The secret of the passkey that is not this one.
    private let otherSecret = Data(repeating: 5, count: 32)
    /// The secret of a passkey whose wrap was made with another secret.
    private let wrongSecret = Data(repeating: 9, count: 32)

    /// A passkey of this Mac: its secret, and the record that stands for it.
    private func record(secret: Data, cred: String) -> PasskeyRecord {
        PasskeyRecord(id: (try? PasskeyBackup.id(prf: secret)) ?? "",
                      cred: cred, label: "Saved on this Mac", host: "cha7.pages.dev",
                      created: 1_700_000_000_000)
    }

    /// What the server holds for a passkey: its wrap and the data blob.
    private func stored(secret: Data) throws -> PkGetAnswer {
        let made = try PasskeyBackup.makeWrap(prf: secret, seed: seed)
        let json = PasskeyPayload.makeJSON(
            identity: PasskeyIdentity(name: "Ana", cert: "cert", admin: false, created: 1),
            chain: Chain(epoch: 20_000, chainKey: Data(repeating: 3, count: 32)),
            contacts: [])
        return PkGetAnswer(wrap: made.wrap, data: try PasskeyBackup.sealData(seed: seed, json: json))
    }

    /// With no passkey here there is nothing to restore from.
    func testWithoutAPasskeyThereIsNothingToRestore() async {
        do {
            _ = try await AppModel.restoreFrom(records: [],
                                               secret: { _ in Data() },
                                               fetch: { _ in nil })
            XCTFail("there is no passkey to restore from")
        } catch let failure as PasskeyFailure {
            XCTAssertEqual(failure.message,
                           "No cha7 backup on this Mac. Use the Mac where you saved it, or a backup file.")
        } catch {
            XCTFail("a failure, not a crash: \(error)")
        }
    }

    /// The passkey whose wrap is at the server brings the account back.
    func testThePasskeyThatOpensBringsTheAccount() async throws {
        let secret = prf
        let record = record(secret: secret, cred: "cred-one")
        let answer = try stored(secret: secret)
        let restored = try await AppModel.restoreFrom(
            records: [record],
            secret: { _ in secret },
            fetch: { id in id == record.id ? answer : nil })
        XCTAssertEqual(restored.seed, seed)
        XCTAssertEqual(restored.identity.name, "Ana")
        XCTAssertEqual(restored.chain.epoch, 20_000)
    }

    /// A passkey of another address (the server holds nothing under its id)
    /// is stepped over: the next one is tried.
    func testAPasskeyOfAnotherAddressIsSteppedOver() async throws {
        let secret = prf
        let mineSecret = otherSecret
        let other = record(secret: secret, cred: "cred-other")
        let mine = record(secret: mineSecret, cred: "cred-mine")
        let answer = try stored(secret: mineSecret)
        let asked = Box()
        let restored = try await AppModel.restoreFrom(
            records: [other, mine],
            secret: { record in record.cred == "cred-other" ? secret : mineSecret },
            fetch: { id in
                asked.ids.append(id)
                return id == mine.id ? answer : nil
            })
        XCTAssertEqual(restored.seed, seed)
        XCTAssertEqual(asked.ids.count, 2, "the first passkey is tried before the second")
        XCTAssertNotEqual(asked.ids[0], asked.ids[1], "each passkey asks for its own id")
    }

    /// A passkey whose secret does not open the wrap is refused with the
    /// web's line, and not with a crash.
    func testAPasskeyThatDoesNotOpenIsRefused() async {
        let secret = prf
        let record = record(secret: secret, cred: "cred-one")
        let answer = try? stored(secret: wrongSecret)
        do {
            _ = try await AppModel.restoreFrom(
                records: [record],
                secret: { _ in secret },
                fetch: { _ in answer })
            XCTFail("a wrap that does not open is not an account")
        } catch let failure as PasskeyFailure {
            XCTAssertEqual(failure.message, PasskeyStore.noOpen)
        } catch {
            XCTFail("a failure, not a crash: \(error)")
        }
    }
}
