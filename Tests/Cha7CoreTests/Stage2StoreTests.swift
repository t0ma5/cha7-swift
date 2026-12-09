// The store: the web client's IndexedDB shapes (kv, seen, messages, contacts)
// as SQLite, and the rules that go with them.
//
// What is pinned here is what a wrong answer would make expensive: a chain key
// that comes back changed, a replayed envelope shown twice, a batch that answers
// "stored" when the database said no, a chat list in an order that changes
// between two reloads, and a build's file that the next build's schema reads
// wrong.

import XCTest
@testable import Cha7Core

final class Stage2StoreTests: XCTestCase {
    private var files: [URL] = []
    /// A fixed clock, the one the keyring tests use: `mine(now:)` only gives a
    /// key for the epoch the chain was made in.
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

    /// A message as it arrives: the times are relative to the test's clock and
    /// in the past, because the server's stamp is what orders the chat and it
    /// is always older than this device's clock.
    private func message(_ id: String, from peer: String = "peerA", ts: Double = 1, at: Double? = nil,
                         text: String = "hi") -> Incoming {
        let stamp = at ?? ts
        return Incoming(id: id, from: peer, ts: now - 1000 + ts, at: now - 1000 + stamp,
                        payload: .text(.init(text: text, name: "me")))
    }

    /// A real-shaped blob: 22 base64url chars of id, 43 of key, 22 of nonce.
    /// A fixture the validators reject would test the store against a payload
    /// that could never arrive on the wire.
    private var blob: BlobRef {
        BlobRef(id: "blobid0000000000000000", key: String(repeating: "k", count: 43),
                nb: String(repeating: "n", count: 22), n: 3, size: 4_000_000)
    }

    private func photo(caption: String? = "sunrise", fwd: Bool? = nil, once: Bool? = nil) -> Payload {
        .media(.init(kind: .image, name: "me", blob: blob, mime: "image/jpeg", w: 800, h: 600,
                     thumb: "aabbccddee", caption: caption, fwd: fwd, once: once))
    }

    private func haveCount(_ store: Store) throws -> Int {
        Int(try store.db.scalar("SELECT count(*) FROM messages WHERE media IS NOT NULL AND have = 0")?
            .integerValue ?? 0)
    }

    // ---------- what a frame becomes ----------

    /// A frame is answered item by item (`done` is what makes the driver send
    /// the `ack`), and the chat reads back oldest first — the shape a window
    /// appends to, like the web client's `listMessages`.
    func testAFrameBecomesRowsAndAnAnswerForEachItem() async throws {
        let store = try Store(path: ":memory:")
        let taken = await store.store([message("m1", ts: 10), message("m2", ts: 20), message("m3", ts: 30)], now: now)
        XCTAssertEqual(taken, [.done, .done, .done])
        XCTAssertEqual(try store.messageCount(peer: "peerA"), 3)

        let rows = try store.listMessages(peer: "peerA", limit: 10)
        XCTAssertEqual(rows.map(\.id), ["m1", "m2", "m3"])
        XCTAssertEqual(rows.last?.text, "hi")
        XCTAssertEqual(rows.last?.type, "text")
        XCTAssertEqual(rows.last?.kind, .text)
        XCTAssertTrue(rows.allSatisfy(\.isBubble))
        XCTAssertFalse(rows.last!.out)

        // The payload is kept beside the columns, for the screen that wants the
        // message itself rather than the bubble.
        let opened = try store.payload(peer: "peerA", id: "m3")
        XCTAssertEqual(opened, .text(.init(text: "hi", name: "me")))
    }

    /// The rule of the `seen` store: an id that was already received is acked
    /// and written once — the server's replay never doubles a message.
    func testAReplayedMessageIsAckedButNotWrittenTwice() async throws {
        let store = try Store(path: ":memory:")
        _ = await store.store([message("dup", ts: 5)], now: now)
        let again = await store.store([message("dup", ts: 5), message("fresh", ts: 6)], now: now)
        XCTAssertEqual(again, [.done, .done])
        // And inside one frame, the same id twice is still one message.
        let inside = await store.store([message("dup", ts: 5), message("dup", ts: 5)], now: now)
        XCTAssertEqual(inside, [.done, .done])

        XCTAssertEqual(try store.messageCount(peer: "peerA"), 2)
        XCTAssertTrue(try store.hasSeen(peer: "peerA", id: "dup"))
        XCTAssertFalse(try store.hasSeen(peer: "peerA", id: "never"))
    }

    /// Two senders are two chats: the same id in both is two messages.
    func testTheSameIdFromTwoSendersIsTwoMessages() async throws {
        let store = try Store(path: ":memory:")
        _ = await store.store([message("same", from: "alice"), message("same", from: "bob")], now: now)
        XCTAssertEqual(try store.messageCount(peer: "alice"), 1)
        XCTAssertEqual(try store.messageCount(peer: "bob"), 1)
        XCTAssertEqual(try store.listMessages(peer: "alice", limit: 5).first?.peer, "alice")
    }

    /// A payload type this app does not know is acked and left out of the chat
    /// entirely — no row, and no marker of having seen it either (`batch.ts:348`):
    /// the web client shows nothing rather than an empty bubble, and the message
    /// either waited on the server for an update or was dropped with an ack.
    func testAMessageFromANewerAppIsAckedAndLeftOut() async throws {
        let store = try Store(path: ":memory:")
        let unknown = Incoming(id: "u1", from: "peerA", ts: now - 999, at: now - 998, payload: nil)
        let answers = await store.store([unknown], now: now)
        XCTAssertEqual(answers, [.done])
        XCTAssertEqual(try store.messageCount(peer: "peerA"), 0)
        XCTAssertFalse(try store.hasSeen(peer: "peerA", id: "u1"))
    }

    /// Something that is not a bubble — a receipt, an edit, a hello — leaves
    /// only the memory of having arrived: it changes rows that are already here
    /// (and there are none), and it is acked either way: the server has done
    /// its job.
    func testSomethingThatIsNotABubbleIsAckedWithoutARow() async throws {
        let store = try Store(path: ":memory:")
        let receipt = Incoming(id: "r1", from: "peerA", ts: now - 999, at: now - 998,
                               payload: .receipt(.init(kind: .delivered, ids: ["x"])))
        let acked = await store.store([receipt], now: now)
        XCTAssertEqual(acked, [.done])
        XCTAssertEqual(try store.messageCount(peer: "peerA"), 0)
        // A photo, next to it, is a bubble and is kept.
        _ = await store.store([Incoming(id: "p1", from: "peerA", ts: now - 999, at: now - 998, payload: photo())], now: now)
        XCTAssertEqual(try store.listMessages(peer: "peerA", limit: 5).map(\.id), ["p1"])
    }

    /// The three clocks, and which one orders the chat (`batch.ts:414`): the
    /// server's stamp, cut off at this device's clock. A sender's claim does not
    /// move a message, and a stamp from the future cannot put one after now.
    func testTheChatOrderIsTheServersStampCutAtMyClock() async throws {
        let store = try Store(path: ":memory:")
        // The server stamped it a moment ago; the sender's own clock runs ahead
        // of mine, and that claim never moves the message.
        let item = Incoming(id: "x", from: "peerA", ts: now + 10_000, at: now - 5,
                            payload: .text(.init(text: "hi", name: "me")))
        let answer = await store.store([item], ctx: BatchCtx(me: "me", now: now))
        XCTAssertEqual(answer.taken, [.done])
        let row = try XCTUnwrap(try store.message(peer: "peerA", id: "x"))
        XCTAssertEqual(row.ts, now - 5, "the chat is ordered by where it arrived at the server")
        XCTAssertEqual(row.sts, now + 10_000, "the sender's clock is kept as the claim it is")
        XCTAssertEqual(row.rcv, now)

        // And a stamp from the future cannot put a message after now.
        let ahead = Incoming(id: "y", from: "peerA", ts: now + 10_000, at: now + 5_000,
                             payload: .text(.init(text: "hi", name: "me")))
        _ = await store.store([ahead], ctx: BatchCtx(me: "me", now: now))
        let later = try XCTUnwrap(try store.message(peer: "peerA", id: "y"))
        XCTAssertEqual(later.ts, now)
    }

    /// Two messages in one millisecond have an order (the id), and a page that
    /// stops in the middle of them neither skips nor repeats a twin
    /// (`db.ts:409-428`).
    func testTwoMessagesInOneMillisecondHaveAnOrderAndAPage() async throws {
        let store = try Store(path: ":memory:")
        _ = await store.store([message("b", ts: 3), message("a", ts: 4, at: 5), message("c", ts: 4, at: 5)], now: now)
        let all = try store.listMessages(peer: "peerA", limit: 10)
        XCTAssertEqual(all.map(\.id), ["b", "a", "c"])

        let beforeC = try store.listMessagesBefore(peer: "peerA", cursor: ChatCursor(ts: now - 995, id: "c"))
        XCTAssertEqual(beforeC.map(\.id), ["b", "a"], "the cursor's row and its later twins stay out")
        let beforeA = try store.listMessagesBefore(peer: "peerA", cursor: ChatCursor(ts: now - 995, id: "a"))
        XCTAssertEqual(beforeA.map(\.id), ["b"])
        let afterA = try store.listMessagesNewerThan(peer: "peerA", cursor: ChatCursor(ts: now - 995, id: "a"))
        XCTAssertEqual(afterA.map(\.id), ["c"])
    }

    /// One bad row does not fail the batch around it: the web client's
    /// `receiveBatch` puts the frame in again one by one, and only the message
    /// that fails on its own is left for the server to send again.
    func testOneBadRowDoesNotFailTheBatchAroundIt() async throws {
        let store = try Store(path: ":memory:")
        // The database itself refuses one id, so the refusal is the database's
        // and not the store's.
        // The rows live behind a view now (the sealed one), and a view has
        // no BEFORE trigger: the refusal comes from an INSTEAD OF one.
        try store.db.exec("""
            CREATE TRIGGER no_second INSTEAD OF INSERT ON messages
            BEGIN SELECT CASE WHEN NEW.id = 'm2' THEN RAISE(ABORT, 'not m2') END; END
            """)
        let taken = await store.store([message("m1", ts: 1), message("m2", ts: 2), message("m3", ts: 3)], now: now)
        XCTAssertEqual(taken, [.done, .failed, .done])
        XCTAssertEqual(try store.listMessages(peer: "peerA", limit: 5).map(\.id), ["m1", "m3"])
        XCTAssertTrue(try store.hasSeen(peer: "peerA", id: "m1"))
        XCTAssertTrue(try store.hasSeen(peer: "peerA", id: "m3"))
        XCTAssertFalse(try store.hasSeen(peer: "peerA", id: "m2"), "no marker: it comes again")
    }

    /// When the database refuses the whole batch and the item-by-item retry
    /// fails too, the answer is `failed` — which is what leaves them on the
    /// server to be sent again.
    func testABatchTheDatabaseRefusesIsNotAcked() async throws {
        let store = try Store(path: ":memory:")
        _ = await store.store([message("kept")], now: now)
        // The rows live behind a view now (the sealed one), so the view is
        // what goes: the database refuses the batch, which is the point.
        try store.db.exec("DROP VIEW messages")
        let taken = await store.store([message("lost1"), message("lost2")], now: now)
        XCTAssertEqual(taken, [.failed, .failed])
    }

    /// A chat's own rows go, its `seen` markers do not: what the server sends
    /// again after a deleted chat must not look new (`db.ts:207`).
    func testDeletingAChatKeepsTheMemoryOfHavingReceived() async throws {
        let store = try Store(path: ":memory:")
        _ = await store.store([message("gone", ts: 1), message("kept", ts: 2)], now: now)
        try store.save(Contact(pub: "peerA", name: "Ann", status: .accepted, added: 10, lastTs: 20, unread: 2))
        XCTAssertEqual(try store.deleteChat(peer: "peerA"), 2)
        XCTAssertEqual(try store.messageCount(peer: "peerA"), 0)
        XCTAssertNil(try store.contact(pub: "peerA"))
        XCTAssertTrue(try store.hasSeen(peer: "peerA", id: "gone"))

        // And the replay of an old envelope after that is acked without coming
        // back as a message.
        let again = await store.store([message("gone", ts: 1)], now: now)
        XCTAssertEqual(again, [.done])
        XCTAssertEqual(try store.messageCount(peer: "peerA"), 0)
    }

    /// The markers the app is allowed to forget: what arrived before the
    /// retention window, which is where the server stops sending it again.
    func testSeenMarkersOlderThanTheRetentionGo() async throws {
        let store = try Store(path: ":memory:")
        // The marker is written with the batch's clock, so the batch runs with
        // the wall clock here: the marker has to be as recent as the cutoff.
        let wall = Date().millisSinceEpoch
        _ = await store.store([Incoming(id: "fresh", from: "peerA", ts: wall - 1000, at: wall - 999,
                                        payload: .text(.init(text: "hi", name: "me")))], now: wall)
        let day: Double = 24 * 3600_000
        // A cutoff in the past keeps the marker: this message could still come again.
        XCTAssertEqual(try store.pruneSeen(olderThan: Date().millisSinceEpoch - 30 * day), 0)
        XCTAssertTrue(try store.hasSeen(peer: "peerA", id: "fresh"))
        // One ahead of now forgets everything, and with it the replay protection.
        XCTAssertEqual(try store.pruneSeen(olderThan: Date().millisSinceEpoch + day), 1)
        XCTAssertFalse(try store.hasSeen(peer: "peerA", id: "fresh"))
    }

    /// Everything of theirs that I have not looked at becomes `seen`, and the
    /// count is what a `read` receipt is made of. One statement, where the web
    /// client walks a cursor over the chat's whole history.
    func testMarkAllSeenCountsOnlyTheirUnreadRows() async throws {
        let store = try Store(path: ":memory:")
        _ = await store.store([message("a", ts: 1), message("b", ts: 2)], now: now)
        // One of mine, and one already seen: neither counts.
        try store.save(Message(peer: "peerA", id: "mine", out: true, ts: 3, status: .sent, kind: .text, text: "mine"))
        var seen = try XCTUnwrap(try store.message(peer: "peerA", id: "a"))
        seen.status = .seen
        try store.save(seen)

        XCTAssertEqual(try store.markAllSeen(peer: "peerA"), 1)
        XCTAssertEqual(try store.message(peer: "peerA", id: "b")?.status, .seen)
        XCTAssertEqual(try store.message(peer: "peerA", id: "mine")?.status, .sent)
        XCTAssertEqual(try store.markAllSeen(peer: "peerA"), 0, "and nothing the second time")
    }

    /// A photo's row says what it is before the file is anywhere near this
    /// device, and `have` is a column so "what do I still need to download?" is
    /// a query instead of a decode of every media record.
    func testAPhotoIsKnownBeforeItsFileArrives() async throws {
        let store = try Store(path: ":memory:")
        _ = await store.store([Incoming(id: "p1", from: "peerA", ts: now - 999, at: now - 998, payload: photo())], now: now)
        let row = try XCTUnwrap(try store.message(peer: "peerA", id: "p1"))
        XCTAssertEqual(row.kind, .image)
        XCTAssertEqual(row.text, "sunrise", "the caption is the text")
        XCTAssertEqual(row.media?.id, blob.id)
        XCTAssertEqual(row.media?.size, 4_000_000)
        XCTAssertEqual(row.media?.thumb, "aabbccddee")
        XCTAssertEqual(row.media?.have, false)
        XCTAssertEqual(try haveCount(store), 1)

        // The download reports itself: one column changes, and the payload that
        // arrived is still there afterwards.
        var arrived = row
        arrived.media?.have = true
        try store.save(arrived)
        XCTAssertEqual(try haveCount(store), 0)
        XCTAssertEqual(try store.message(peer: "peerA", id: "p1")?.media?.have, true)
        XCTAssertEqual(try store.payload(peer: "peerA", id: "p1"), photo())
    }

    /// A view-once message is kept closed: no caption shown as text, and the
    /// state that says what it was.
    func testAViewOnceMessageIsStoredClosed() async throws {
        let store = try Store(path: ":memory:")
        _ = await store.store([
            Incoming(id: "v1", from: "peerA", ts: now - 999, at: now - 998, payload: .text(.init(text: "secret", name: "me", once: true))),
            Incoming(id: "v2", from: "peerA", ts: now - 999, at: now - 998, payload: photo(caption: nil, once: true)),
            Incoming(id: "v3", from: "peerA", ts: now - 999, at: now - 998,
                     payload: .media(.init(kind: .audio, name: "me", blob: blob, mime: "audio/opus", once: true))),
        ], now: now)
        let once = try store.listMessages(peer: "peerA", limit: 5)
        XCTAssertEqual(once.map { $0.once?.st }, [.closed, .closed, .closed])
        XCTAssertEqual(once.map { $0.once?.k }, [.text, .image, .voice])
        XCTAssertEqual(once.map(\.id), ["v1", "v2", "v3"])
    }

    // ---------- the chat list ----------

    /// The list the app shows: pinned first, then by what arrived last, and the
    /// ones waiting for an answer in their own list. Two chats in the same
    /// millisecond keep an order of their own, which the browser's sort (Map
    /// order, nothing else) does not give it.
    func testTheChatListPutsPinnedFirstAndTheNewestNext() async throws {
        let store = try Store(path: ":memory:")
        func contact(_ pub: String, _ status: ContactStatus, lastTs: Double, unread: Int = 0,
                     pinned: Bool = false, muted: Bool = false) throws {
            try store.save(Contact(pub: pub, name: pub.uppercased(), status: status, added: 1,
                                   lastTs: lastTs, unread: unread, pinned: pinned, muted: muted))
        }
        try contact("alice", .accepted, lastTs: 30, unread: 2)
        try contact("bob", .accepted, lastTs: 50, unread: 1, pinned: true)
        try contact("carl", .accepted, lastTs: 40, muted: true)
        try contact("dana", .request, lastTs: 60, unread: 3)
        try contact("erin", .accepted, lastTs: 40)
        // Blocked is not hidden: the web client's list filters out only the ones
        // waiting for an answer (and a group's pending invite). It is the badge
        // that ignores a blocked chat.
        try contact("fred", .blocked, lastTs: 70, unread: 9)

        XCTAssertEqual(try store.chatList().map(\.pub), ["bob", "fred", "carl", "erin", "alice"],
                       "pinned, then newest; carl before erin (same millisecond) by key")
        XCTAssertEqual(try store.requestList().map(\.pub), ["dana"])
        // The badge: blocked never counts, a silenced chat does not nag, and a
        // stranger who messaged does.
        XCTAssertEqual(try store.unreadTotal(), 6)

        // The list is what a screen asks for, and the LIMIT is honored.
        XCTAssertEqual(try store.chatList(limit: 2).map(\.pub), ["bob", "fred"])
    }

    /// A contact is written whole, like the web client's `put`: a second write
    /// replaces the row instead of adding one beside it.
    func testAContactIsWrittenWholeAndNotDuplicated() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: "alice", name: "Alice", status: .request, added: 10, lastTs: 20, unread: 2))
        var c = try XCTUnwrap(try store.contact(pub: "alice"))
        c.status = .accepted
        c.alias = "Al"
        c.unread = 0
        c.pinned = true
        try store.save(c)

        XCTAssertEqual(try store.db.scalar("SELECT count(*) FROM contacts")?.integerValue, 1)
        let back = try XCTUnwrap(try store.contact(pub: "alice"))
        XCTAssertEqual(back, c)
        XCTAssertEqual(back.displayName, "Al", "the name I gave them wins")
        XCTAssertEqual(Contact(pub: "alice", name: "", status: .accepted, added: 10).displayName,
                       "alice…lice")
    }

    /// The stars of a chat: the rows with the mark, newest first, and only
    /// those of that chat (`listStarred`).
    ///
    /// A star is a note of this device: it is never sent and never synced,
    /// so the list is this device's own rows.
    func testTheStarredMessagesOfAChat() async throws {
        let store = try Store(path: ":memory:")
        _ = await store.store([message("a", ts: 1), message("b", ts: 2), message("c", ts: 3)], now: now)
        XCTAssertEqual(try store.listStarred(peer: "peerA").map(\.id), [], "nothing is starred yet")

        // One of them is starred: the row keeps the mark and the list shows it.
        var row = try XCTUnwrap(try store.message(peer: "peerA", id: "b"))
        row.starred = true
        _ = try store.save(row)
        XCTAssertEqual(try store.listStarred(peer: "peerA").map(\.id), ["b"])
        XCTAssertEqual(try XCTUnwrap(try store.message(peer: "peerA", id: "b")).starred, true)

        // A star that is taken off is gone from the list, and the row is as
        // it was.
        row.starred = false
        _ = try store.save(row)
        XCTAssertEqual(try store.listStarred(peer: "peerA").map(\.id), [])

        // Another chat's star is not this chat's list.
        _ = await store.store([message("d", from: "peerB", ts: 4)], now: now)
        var other = try XCTUnwrap(try store.message(peer: "peerB", id: "d"))
        other.starred = true
        _ = try store.save(other)
        XCTAssertEqual(try store.listStarred(peer: "peerA").map(\.id), [])
        XCTAssertEqual(try store.listStarred(peer: "peerB").map(\.id), ["d"])

        // A deleted row is left out: there is nothing to star.
        var deleted = try XCTUnwrap(try store.message(peer: "peerB", id: "d"))
        deleted.deleted = true
        _ = try store.save(deleted)
        XCTAssertEqual(try store.listStarred(peer: "peerB").map(\.id), [])
    }

    /// The SELECT list and the reader's column numbers are one list, not two
    /// files that drift apart (`Store.row` reads by index).
    func testTheColumnListIsWhatTheReaderReads() throws {
        let names = Store.columns.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertEqual(names, ["peer", "id", "out", "sender", "ts", "sts", "rcv", "status", "ptype", "kind",
                               "text", "media", "have", "reply", "once", "edited", "deleted", "starred",
                               "fwd", "react_me", "react_them", "ttl", "exp", "card", "loc",
                               // A group chat: how far the message got with each
                               // member, the lines about the group, the other
                               // members' reactions and who it mentions.
                               "mem", "sys", "reacts", "mentions",
                               // When the receipts of a message of mine came.
                               "rc",
                               // Where an imported message came from.
                               "imported"])
        XCTAssertEqual(Store.contactColumns.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) },
                       ["pub", "name", "alias", "status", "added", "last_ts", "last_text", "last_out",
                        "unread", "pinned", "muted", "verified", "archived",
                        // A group chat: what the group knows about itself.
                        "grp"])
    }

    // ---------- the kv (the keys' home) ----------

    /// The keys' JSON comes back exactly as it went: same keys, same order, same
    /// numbers. This is the slot the chain lives in.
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

    /// A chain written by one keyring is read back by another, over a file: the
    /// same chain, so the same rotating key. That is what "the device remembers
    /// its keys after a restart" means.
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

    /// An empty store is a fresh device: no chain, not waiting, and nothing to
    /// lose by opening the same file twice.
    func testOpeningTheSameFileTwiceKeepsWhatIsThere() async throws {
        let store = try fileStore()
        _ = await store.store([message("one", ts: 1), message("two", ts: 2)], now: now)
        let reopened = try Store(path: store.db.path)
        XCTAssertEqual(try reopened.messageCount(peer: "peerA"), 2)
        XCTAssertEqual(try reopened.db.userVersion, Store.steps.count)
        // And the schema is not rebuilt under it: the same two rows.
        _ = await reopened.store([message("three", ts: 3)], now: now)
        XCTAssertEqual(try Store(path: store.db.path).messageCount(peer: "peerA"), 3)
    }

    /// The path the app uses is inside its own Application Support folder.
    func testTheAppFileIsInTheApplicationsFolder() throws {
        guard let path = Store.defaultPath() else { return XCTFail("no Application Support") }
        XCTAssertTrue(path.hasSuffix("cha7/cha7.sqlite"), path)
        XCTAssertTrue(path.contains("Library/Application Support"), path)
    }

    // ---------- the upgrade ----------

    /// A file from the first build (step 1: one `ts`, one `at`, one `body`) is
    /// read by the new shape rather than thrown away: the clocks find their new
    /// columns, a photo from the old build still knows it is a photo, and the
    /// rows the old build wrote for deliveries it never showed are still there —
    /// simply not bubbles.
    func testAFileFromTheFirstBuildIsUpgradedAndNotRewritten() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cha7-tests", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("v1-\(UUID().uuidString).sqlite")
        files.append(url)

        let db = try Db.open(path: url.path)
        try db.migrate([Store.steps[0]])            // the first build's schema
        XCTAssertEqual(try db.userVersion, 1)
        func v1(_ id: String, _ ts: Double, _ at: Double, _ ptype: String, _ body: String) throws {
            try db.run("INSERT INTO messages (peer, id, ts, at, ptype, body) VALUES (?, ?, ?, ?, ?, ?)",
                       [.text("peerA"), .text(id), .real(ts), .real(at), .text(ptype), .text(body)])
        }
        try v1("t1", 111, 222, "text", Payload.text(.init(text: "hola", name: "me")).jsonString())
        try v1("m1", 333, 444, "media", photo(fwd: true).jsonString())
        try v1("r1", 555, 666, "receipt",
               Payload.receipt(.init(kind: .delivered, ids: ["x"])).jsonString())
        db.close()

        let store = try Store(path: url.path)
        XCTAssertEqual(try store.db.userVersion, Store.steps.count)
        XCTAssertEqual(try store.messageCount(peer: "peerA"), 3, "a migration does not delete to look tidy")

        let note = try XCTUnwrap(try store.message(peer: "peerA", id: "t1"))
        XCTAssertEqual(note.kind, .text)
        XCTAssertEqual(note.text, "hola")
        XCTAssertEqual(note.ts, 222, "the old `at` was already the arrival, which is the new order")
        XCTAssertEqual(note.sts, 111, "the old `ts` was the sender's claim, which is the new `sts`")
        XCTAssertEqual(note.rcv, 222)
        XCTAssertEqual(note.status, .received)
        XCTAssertEqual(try store.payload(peer: "peerA", id: "t1"), .text(.init(text: "hola", name: "me")))

        let picture = try XCTUnwrap(try store.message(peer: "peerA", id: "m1"))
        XCTAssertEqual(picture.kind, .image)
        XCTAssertEqual(picture.text, "sunrise")
        XCTAssertEqual(picture.media?.id, blob.id)
        XCTAssertEqual(picture.media?.thumb, "aabbccddee")
        XCTAssertEqual(picture.media?.have, false)
        XCTAssertEqual(picture.fwd, true)

        let receipt = try XCTUnwrap(try store.message(peer: "peerA", id: "r1"))
        XCTAssertFalse(receipt.isBubble, "a row with no kind is not a bubble")
        XCTAssertEqual(receipt.type, "receipt")
    }

    /// Reading a chat is ONE write, and it clears both halves of it: the rows
    /// and the number the list shows. The web client needs two writes for the
    /// same job, and a chat that got only the first one keeps a badge over
    /// messages that are all read.
    func testReadingAChatClearsTheRowsAndTheCounter() throws {
        let now = Date().millisSinceEpoch
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: "peerA", name: "Ann", status: .accepted, added: now,
                               lastTs: now, lastText: "adiós", unread: 2))
        try store.save(Message(peer: "peerA", id: "t1", out: false, ts: now - 2000, status: .received,
                               type: "text", kind: .text, text: "hola"))
        try store.save(Message(peer: "peerA", id: "t2", out: false, ts: now - 1000, status: .received,
                               type: "text", kind: .text, text: "adiós"))
        // One of mine: never unread, and reading the chat does not touch it.
        try store.save(Message(peer: "peerA", id: "o1", out: true, ts: now, status: .sent,
                               type: "text", kind: .text, text: "yo"))

        let ids = try store.markRead(peer: "peerA")
        XCTAssertEqual(ids, ["t1", "t2"], "oldest first: that is what a read receipt carries")
        XCTAssertEqual(try store.unreadIds(peer: "peerA"), [])
        XCTAssertEqual(try store.chatList().first?.unread, 0, "the badge goes with the rows")
        XCTAssertEqual(try store.message(peer: "peerA", id: "o1")?.status, .sent)

        // Read it again: nothing to flip, and the counter stays where it is.
        XCTAssertEqual(try store.markRead(peer: "peerA"), [])
        XCTAssertEqual(try store.unreadTotal(), 0)
    }

    /// The rows that are still waiting to be opened: the received view-once
    /// messages nobody opened. The web client walks every message it holds in
    /// memory; here it is one statement over the column.
    func testTheViewOnceRowsThatAreStillClosedAreAQuery() throws {
        let now = Date().millisSinceEpoch
        let store = try Store(path: ":memory:")
        let media = MediaMeta(id: "blobid0000000000000000", key: String(repeating: "k", count: 43),
                              nb: String(repeating: "n", count: 22), n: 1, size: 1000,
                              kind: .image, mime: "image/jpeg", have: true)
        // A closed one of theirs, and one of mine: mine is not waiting for
        // anything, and an opened one is done.
        try store.save(Message(peer: "ann", id: "v1", out: false, ts: now, status: .received,
                               type: "media", kind: .image, text: "atardecer", media: media,
                               once: OnceInfo(st: .closed, k: .image)))
        try store.save(Message(peer: "ann", id: "v2", out: false, ts: now, status: .received,
                               type: "media", kind: .image, text: "ya", media: media,
                               once: OnceInfo(st: .opened, k: .image, at: now)))
        try store.save(Message(peer: "ann", id: "v3", out: true, ts: now, status: .sent,
                               type: "media", kind: .image, text: "mio", media: media,
                               once: OnceInfo(st: .out, k: .image)))
        try store.save(Message(peer: "ann", id: "t1", out: false, ts: now, status: .received,
                               type: "text", kind: .text, text: "hola"))

        let closed = try store.onceClosed()
        XCTAssertEqual(closed.map(\.id), ["v1"], "only the closed one of theirs waits")
    }
}
