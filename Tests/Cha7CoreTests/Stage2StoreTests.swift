// The store: the web client's IndexedDB shapes (kv, seen, messages) as SQLite,
// and the rules that go with them.
//
// What is pinned here is what a wrong answer would make expensive: a chain key
// that comes back changed, a replayed envelope shown twice, a batch that
// answers "stored" when the database said no.

import XCTest
@testable import Cha7Core

final class Stage2StoreTests: XCTestCase {
    private var files: [URL] = []
    /// A fixed clock: an epoch of the chain, and the "now" the keyring reads.
    private let now: Double = 1_700_000_000_000

    private var seedA: Data { Data(repeating: 7, count: 32) }

    override func tearDown() {
        for url in files {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-wal"))
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-shm"))
        }
        files.removeAll()
    }

    private func fileStore() throws -> Store {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cha7-tests", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("store-\(UUID().uuidString).sqlite")
        files.append(url)
        return try Store(path: url.path)
    }

    private func message(_ id: String, from peer: String = "peerA", ts: Double = 1, text: String = "hi") -> Incoming {
        Incoming(id: id, from: peer, ts: ts, at: ts + 1, payload: .text(.init(text: text, name: "me")))
    }

    // ---------- the messages ----------

    /// A batch goes in as one answer: every item is stored and every item is
    /// acked (`done` is what makes the driver send the `ack` frame).
    func testABatchIsStoredAndAnsweredItemByItem() async throws {
        let store = try Store(path: ":memory:")
        let taken = await store.store([message("m1", ts: 10), message("m2", ts: 20), message("m3", ts: 30)])
        XCTAssertEqual(taken, [.done, .done, .done])
        XCTAssertEqual(try store.messageCount(peer: "peerA"), 3)

        // Newest first, the screen's shape, and the text is the text.
        let newest = try store.messages(peer: "peerA", limit: 2)
        XCTAssertEqual(newest.map(\.id), ["m3", "m2"])
        XCTAssertEqual(newest.first?.payload, .text(.init(text: "hi", name: "me")))
        XCTAssertEqual(newest.first?.type, "text")
        XCTAssertEqual(newest.first?.at, 31)

        // Paging: what is older than m2.
        let older = try store.messages(peer: "peerA", limit: 10, before: newest[1].ts)
        XCTAssertEqual(older.map(\.id), ["m1"])
    }

    /// The rule of the `seen` store: an id that was already received is acked
    /// and written once — the server's replay never doubles a message.
    func testAReplayedMessageIsAckedButNotWrittenTwice() async throws {
        let store = try Store(path: ":memory:")
        _ = await store.store([message("dup", ts: 5)])
        // The same id again, in a later frame, and one frame that holds the
        // duplicate twice itself.
        let again = await store.store([message("dup", ts: 5), message("fresh", ts: 6)])
        XCTAssertEqual(again, [.done, .done])
        let inside = await store.store([message("dup", ts: 5), message("dup", ts: 5)])
        XCTAssertEqual(inside, [.done, .done])

        XCTAssertEqual(try store.messageCount(peer: "peerA"), 2)
        XCTAssertTrue(try store.hasSeen(peer: "peerA", id: "dup"))
        XCTAssertFalse(try store.hasSeen(peer: "peerA", id: "never"))
    }

    /// Two chats are two chats: the same id in both is two messages.
    func testTheSameIdInTwoChatsIsTwoMessages() async throws {
        let store = try Store(path: ":memory:")
        _ = await store.store([message("same", from: "alice"), message("same", from: "bob")])
        XCTAssertEqual(try store.messageCount(peer: "alice"), 1)
        XCTAssertEqual(try store.messageCount(peer: "bob"), 1)
        XCTAssertEqual(try store.messages(peer: "alice", limit: 5).first?.peer, "alice")
    }

    /// A payload type from a newer cha7 keeps its row and its id, and no body:
    /// it is here, it is not shown as a message this app can read.
    func testAMessageThisAppCannotReadKeepsItsRowWithoutABody() async throws {
        let store = try Store(path: ":memory:")
        let unknown = Incoming(id: "u1", from: "peerA", ts: 1, at: 2, payload: nil)
        let taken = await store.store([unknown])
        XCTAssertEqual(taken, [.done])
        let rows = try store.messages(peer: "peerA", limit: 5)
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows[0].payload)
        XCTAssertNil(rows[0].type)
        XCTAssertEqual(rows[0].id, "u1")
        // And it is seen, so it does not come back.
        XCTAssertTrue(try store.hasSeen(peer: "peerA", id: "u1"))
    }

    /// When the database refuses the batch, the answer is `failed` for every
    /// item — which is what leaves them on the server to be sent again.
    func testABatchTheDatabaseRefusesIsNotAcked() async throws {
        let store = try Store(path: ":memory:")
        let kept = await store.store([message("kept")])
        XCTAssertEqual(kept, [.done])
        // The table is gone: nothing can be written now.
        try store.db.exec("DROP TABLE messages")
        let taken = await store.store([message("lost1"), message("lost2")])
        XCTAssertEqual(taken, [.failed, .failed])
        // The seen markers of that batch went back with it: no half-written
        // trace of a message that was never kept.
        XCTAssertFalse(try store.hasSeen(peer: "peerA", id: "lost1"))
    }

    /// One bad row does not fail the batch it travelled in: the web client's
    /// `receiveBatch` puts the frame in again one by one, and only the message
    /// that fails on its own is left for the server to send again.
    func testOneBadRowDoesNotFailTheBatchAroundIt() async throws {
        let store = try Store(path: ":memory:")
        // The database itself refuses one id, so the refusal is the database's
        // and not the store's.
        try store.db.exec("""
            CREATE TRIGGER no_second BEFORE INSERT ON messages
            BEGIN SELECT CASE WHEN NEW.id = 'm2' THEN RAISE(ABORT, 'not m2') END; END
            """)
        let taken = await store.store([message("m1", ts: 1), message("m2", ts: 2), message("m3", ts: 3)])
        XCTAssertEqual(taken, [.done, .failed, .done])
        XCTAssertEqual(try store.messages(peer: "peerA", limit: 5).map(\.id), ["m3", "m1"])
        XCTAssertTrue(try store.hasSeen(peer: "peerA", id: "m1"))
        XCTAssertFalse(try store.hasSeen(peer: "peerA", id: "m2"))   // no marker: it comes again
        XCTAssertTrue(try store.hasSeen(peer: "peerA", id: "m3"))
    }

    // ---------- the kv (the keys' home) ----------

    /// The keys' JSON comes back exactly as it went: same keys, same order,
    /// same numbers. This is the slot the chain lives in.
    func testTheKeysJsonComesBackAsItWent() async throws {
        let store = try Store(path: ":memory:")
        let value: JSONValue = .object([
            ("e", .number(4123)),
            ("ck", .string("3q2_78wyzAhJ8l4j-AbCdEfGhIjKlMnOpQrStUvWxYz0")),
            ("ok", .bool(true)),
            ("peers", .array([.object([("pub", .string("A")), ("e", .number(4122))]), .number(-1)])),
            ("none", .null),
        ])
        await store.set("fs", value)
        let back = await store.get("fs")
        XCTAssertEqual(back, value)
        XCTAssertEqual(back.map { JSONValue.stringify($0) }, JSONValue.stringify(value))

        // Set again: it is replaced, not added to.
        await store.set("fs", .object([("e", .number(4124))]))
        let replaced = await store.get("fs")
        XCTAssertEqual(replaced, .object([("e", .number(4124))]))
        XCTAssertEqual(try store.db.scalar("SELECT count(*) FROM kv")?.integerValue, 1)

        // A key that was never written is nil, and a delete is a delete.
        let missing = await store.get("nope")
        XCTAssertNil(missing)
        await store.del("fs")
        let deleted = await store.get("fs")
        XCTAssertNil(deleted)
    }

    /// A chain written by one keyring is read back by another, over a file:
    /// the same chain, so the same rotating key. That is what "the device
    /// remembers its keys after a restart" means.
    func testAChainSurvivesARestartThroughTheFile() async throws {
        let store = try fileStore()
        let me = try Identity(seed: seedA)
        let chain = Chain(epoch: Cha7Protocol.epochOf(now), chainKey: Data((0..<32).map { UInt8($0 &+ 3) }))
        let slot: JSONValue = .object([
            ("e", .number(Double(chain.epoch))),
            ("ck", .string(Base64URL.encode(chain.chainKey))),
            ("ok", .bool(true)),
        ])
        await store.set("fs", slot)

        // The same file, a new store and a new keyring: it loads the chain.
        let again = try Store(path: store.db.path)
        let ring = KeyRing(me: me, store: again)
        await ring.load()
        let isReady = await ring.ready
        XCTAssertTrue(isReady)
        let mine = await ring.mine(now: now)
        XCTAssertNotNil(mine)

        // And the key it derives is the key the same chain gives in memory.
        let plain = MemoryKeyStore()
        await plain.set("fs", slot)
        let twin = KeyRing(me: me, store: plain)
        await twin.load()
        let twinKey = await twin.mine(now: now)
        XCTAssertEqual(mine?.e, twinKey?.e)
        XCTAssertEqual(mine?.x, twinKey?.x)
        XCTAssertEqual(mine?.x.count, 43)     // base64url of 32 bytes
    }

    /// An empty store is a fresh device: no chain, not waiting, nothing to
    /// lose by opening the same file twice.
    func testOpeningTheSameFileTwiceKeepsWhatIsThere() async throws {
        let store = try fileStore()
        _ = await store.store([message("one", ts: 1), message("two", ts: 2)])
        let reopened = try Store(path: store.db.path)
        XCTAssertEqual(try reopened.messageCount(peer: "peerA"), 2)
        XCTAssertEqual(try reopened.db.userVersion, Store.steps.count)
        // And the schema is not rebuilt under it: the same two rows.
        _ = await reopened.store([message("three", ts: 3)])
        XCTAssertEqual(try Store(path: store.db.path).messageCount(peer: "peerA"), 3)
    }

    /// The path the app uses is inside its own Application Support folder.
    func testTheAppFileIsInTheApplicationsFolder() throws {
        guard let path = Store.defaultPath() else { return XCTFail("no Application Support") }
        XCTAssertTrue(path.hasSuffix("cha7/cha7.sqlite"), path)
        XCTAssertTrue(path.contains("Library/Application Support"), path)
    }
}
