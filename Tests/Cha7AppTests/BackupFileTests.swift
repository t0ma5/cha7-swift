// The backup file: what it is and how it opens again.

// The automatic backup seals its files with a key made earlier (the
// passphrase is asked once and never kept), so the path that matters most
// is the one that has no passphrase: the file is opened with the key, and
// the passphrase opens it too.

import XCTest
@testable import Cha7App
@testable import Cha7Core

final class BackupFileTests: XCTestCase {
    /// The passphrase of these tests: long enough for the rules, and nobody
    /// uses it.
    private let passphrase = "a passphrase long enough for the rules"
    private let seed = Data(repeating: 7, count: 32)
    private let chain = BackupCodec.Chain(e: 3, ck: Data(repeating: 9, count: 32))


    /// The automatic backup's file: sealed with a key made earlier. The
    /// passphrase opens it too, because the salt is in its header.
    func testTheFileOpensWithTheKey() throws {
        let salt = cha7RandomBytes(16)
        let key = try XCTUnwrap(Scrypt.derive(password: Data(passphrase.utf8), salt: salt,
                                                 N: BackupCodec.kdfN, r: BackupCodec.kdfR,
                                                 p: BackupCodec.kdfP, dkLen: 32))
        let text = try BackupCodec.makeFileText(seed: seed, name: "Ana", cert: "c", admin: false,
                                                created: 1_700_000_000_000, chain: chain,
                                                contacts: [], messages: [], invites: [:],
                                                key: key, salt: salt)
        // The passphrase opens it: the salt of the header is the one the key
        // was made with.
        let file = try BackupCodec.parseFile(String(decoding: text, as: UTF8.self), passphrase: passphrase)
        XCTAssertEqual(file.seed, seed)
        XCTAssertEqual(file.name, "Ana")
    }

    /// A message that disappears keeps its timer and the time it is due, and
    /// one whose time has passed does not travel (the web's rule for the
    /// messages of a backup file).
    func testTheTimerOfAMessageTravels() throws {
        let peer = String(repeating: "A", count: 43)
        let id = String(repeating: "B", count: 22)
        let now = Date().millisSinceEpoch

        let plain = Message(peer: peer, id: id, out: true, ts: 1_700_000_000_000, status: .sent)
        let alive = Message(peer: peer, id: id, out: true, ts: 1_700_000_000_000, status: .sent,
                            ttl: 60, exp: now + 600_000)
        let due = Message(peer: peer, id: id, out: true, ts: 1_700_000_000_000, status: .sent,
                          ttl: 60, exp: now - 1_000)

        // The one that is due does not go into the file; the other two do.
        XCTAssertEqual(BackupCodec.liveMessages([plain, alive, due], now: now).count, 2)

        // The timer and the time travel in the file.
        let row = JSONValue.object([
            ("peer", .string(peer)), ("id", .string(id)), ("out", .bool(true)),
            ("ts", .number(1_700_000_000_000)), ("status", .string(MessageStatus.sent.rawValue)),
            ("text", .string("hi")), ("ttl", .number(60)), ("exp", .number(now + 600_000)),
        ])
        let back = try XCTUnwrap(BackupCodec.messageFromJSON(row))
        XCTAssertEqual(back.ttl, 60)
        XCTAssertEqual(back.exp, now + 600_000)

        // A row whose time has passed does not come back at all.
        let gone = JSONValue.object([
            ("peer", .string(peer)), ("id", .string(id)), ("out", .bool(true)),
            ("ts", .number(1_700_000_000_000)), ("status", .string(MessageStatus.sent.rawValue)),
            ("text", .string("hi")), ("exp", .number(now - 1_000)),
        ])
        XCTAssertNil(BackupCodec.messageFromJSON(gone))
    }
}