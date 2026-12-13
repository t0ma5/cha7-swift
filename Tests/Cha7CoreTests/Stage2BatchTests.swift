// The batch planner: what a frame of received messages does, in order.
//
// The rules are the web client's (`web/src/lib/batch.ts`), and what is pinned
// here is what a wrong answer would make expensive: a message shown twice, a
// receipt that goes backwards, a chat list that disagrees with the browser's,
// a stranger who gets a receipt, and an edit that lands outside its window.
//
// The storage is ours and not the web's: these tests read the database
// afterwards, because what matters is what is IN the database, not what the
// planner held in its head.

import XCTest
@testable import Cha7Core

final class Stage2BatchTests: XCTestCase {
    /// The clock of the fixtures. One reading for the whole batch, like the
    /// web's `takeBatch`.
    private let now: Double = 1_700_000_000_000
    private let day: Double = 24 * 3600 * 1000

    private func store() throws -> Store { try Store(path: ":memory:") }

    private func ctx(active: String? = nil, hidden: Bool = false, me: String = "me") -> BatchCtx {
        BatchCtx(me: me, now: now, active: active, hidden: hidden, autoOk: { _ in false })
    }

    /// A text as it arrives: the sender's clock and the server's stamp, both
    /// in the past, because that is how a message that waited on the server
    /// arrives.
    private func text(_ id: String, _ body: String = "hola", from peer: String = "ann",
                      name: String = "Ann", ts: Double? = nil, at: Double? = nil) -> Incoming {
        Incoming(id: id, from: peer, ts: ts ?? now - 1000, at: at ?? now - 999,
                 payload: .text(.init(text: body, name: name)))
    }

    /// A photo, with a file that has not arrived.
    private var blob: BlobRef {
        BlobRef(id: "blobid0000000000000000", key: String(repeating: "k", count: 43),
                nb: String(repeating: "n", count: 22), n: 3, size: 4_000_000)
    }

    private func photo(_ id: String = "p1", from peer: String = "ann",
                       ts: Double? = nil, at: Double? = nil) -> Incoming {
        Incoming(id: id, from: peer, ts: ts ?? now - 1000, at: at ?? now - 999,
                 payload: .media(.init(kind: .image, name: "Ann", blob: blob, mime: "image/jpeg",
                                       w: 800, h: 600, caption: "sunrise")))
    }

    /// A contact that is already accepted: the receipts go to it.
    private func accept(_ store: Store, _ pub: String = "ann", unread: Int = 0) throws {
        try store.save(Contact(pub: pub, name: "Ann", status: .accepted, added: now, unread: unread))
    }

    /// The receipts of a batch, as (peer, kind).
    private func receipts(_ effects: [BatchEffect]) -> [(String, MessageStatus)] {
        effects.compactMap { effect in
            if case .receipt(let peer, let kind, _, _) = effect { return (peer, kind) }
            return nil
        }
    }

    // ---------- the dedupe ----------

    /// The same id twice in one frame is one message and one receipt, and both
    /// are acked: the server's replay never doubles a message, and it never
    /// leaves the server waiting either.
    func testTheSameIdTwiceIsOneMessageAndOneReceipt() async throws {
        let store = try store()
        try accept(store)
        let answer = await store.store([text("m1"), text("m1")], ctx: ctx())
        XCTAssertEqual(answer.taken, [.done, .done])
        XCTAssertEqual(try store.messageCount(peer: "ann"), 1)
        XCTAssertEqual(receipts(answer.effects).count, 1, "one receipt, not two")

        // And a replay in a later frame writes nothing at all.
        let again = await store.store([text("m1")], ctx: ctx())
        XCTAssertEqual(again.taken, [.done])
        XCTAssertEqual(try store.messageCount(peer: "ann"), 1)
        XCTAssertEqual(receipts(again.effects).count, 0, "a replay asks for nothing")
    }

    // ---------- what a message becomes ----------

    /// The chat list's line: the plain text of the message (the markers out),
    /// the arrival, and the count of what has not been looked at.
    func testTheBatchWritesThePreviewTheArrivalAndTheUnreadCount() async throws {
        let store = try store()
        try accept(store)
        _ = await store.store([text("m1", "hola *there*")], ctx: ctx())
        let contact = try XCTUnwrap(try store.contact(pub: "ann"))
        XCTAssertEqual(contact.lastText, "hola there", "the preview is the plain text")
        XCTAssertEqual(contact.lastTs, now - 999, "the arrival at the server")
        XCTAssertEqual(contact.unread, 1)
        XCTAssertFalse(contact.lastOut)
    }

    /// The chat on screen and the app in front: the message is read, the
    /// unread count does not move, and the receipt says "read".
    func testTheChatOnScreenIsReadAndSaysRead() async throws {
        let store = try store()
        try accept(store)
        let answer = await store.store([text("m1")], ctx: ctx(active: "ann"))
        XCTAssertEqual(try store.message(peer: "ann", id: "m1")?.status, .seen)
        XCTAssertEqual(try store.contact(pub: "ann")?.unread, 0)
        XCTAssertEqual(receipts(answer.effects).map(\.1), [.read])
    }

    /// The chat on screen but the app in the background: the message is there
    /// and not looked at, and the receipt only says it arrived.
    func testTheChatOnScreenWithTheAppHiddenIsUnread() async throws {
        let store = try store()
        try accept(store)
        let answer = await store.store([text("m1")], ctx: ctx(active: "ann", hidden: true))
        XCTAssertEqual(try store.message(peer: "ann", id: "m1")?.status, .received)
        XCTAssertEqual(try store.contact(pub: "ann")?.unread, 1)
        XCTAssertEqual(receipts(answer.effects).map(\.1), [.delivered])
        // And there is a pop-up, because the app is in the background.
        let pops = answer.effects.compactMap { effect -> String? in
            if case .notify(let title, _, _) = effect { return title }
            return nil
        }
        XCTAssertEqual(pops, ["Ann"])
    }

    /// A stranger: a chat waiting for an answer, no receipt (they do not learn
    /// that I am active), and no pop-up with what they said.
    func testAStrangerIsARequestAndGetsNoReceipt() async throws {
        let store = try store()
        let answer = await store.store([text("m1", name: "Bob")], ctx: ctx(hidden: true))
        let contact = try XCTUnwrap(try store.contact(pub: "ann"))
        XCTAssertEqual(contact.status, .request)
        XCTAssertEqual(contact.name, "Bob")
        XCTAssertEqual(contact.unread, 1)
        XCTAssertTrue(receipts(answer.effects).isEmpty, "no receipt to someone I have not accepted")
        let pops = answer.effects.compactMap { effect -> (title: String, body: String)? in
            if case .notify(let title, let body, _) = effect { return (title, body) }
            return nil
        }
        XCTAssertEqual(pops.map(\.title), ["cha7"], "a stranger does not choose what pops up")
        XCTAssertEqual(pops.map(\.body), [""], "and does not say what they wrote")

        // And it is in the request list, not in the chat list, but the badge
        // counts it.
        XCTAssertEqual(try store.requestList().map(\.pub), ["ann"])
        XCTAssertTrue(try store.chatList().isEmpty)
        XCTAssertEqual(try store.unreadTotal(), 1)
    }

    /// A contact I blocked: nothing is written, and nothing is counted.
    func testABlockedContactGetsNothing() async throws {
        let store = try store()
        try store.save(Contact(pub: "ann", name: "Ann", status: .blocked, added: now, unread: 3))
        let answer = await store.store([text("m1")], ctx: ctx())
        XCTAssertEqual(answer.taken, [.done])
        XCTAssertEqual(try store.messageCount(peer: "ann"), 0)
        XCTAssertEqual(try store.contact(pub: "ann")?.unread, 3, "the count of a blocked chat does not move")
    }

    // ---------- what a receipt does ----------

    /// A receipt only ever moves a message forward: "read" wins over "sent",
    /// and a "delivered" that arrives afterwards does not go back.
    func testAReceiptOnlyMovesAMessageForward() async throws {
        let store = try store()
        try store.save(Message(peer: "ann", id: "m1", out: true, ts: now - 10,
                               status: .sent, kind: .text, text: "hola"))
        let read = Incoming(id: "r1", from: "ann", ts: now - 5, at: now - 5,
                            payload: .receipt(.init(kind: .read, ids: ["m1"])))
        _ = await store.store([read], ctx: ctx())
        XCTAssertEqual(try store.message(peer: "ann", id: "m1")?.status, .read)

        let delivered = Incoming(id: "r2", from: "ann", ts: now - 4, at: now - 4,
                                 payload: .receipt(.init(kind: .delivered, ids: ["m1"])))
        _ = await store.store([delivered], ctx: ctx())
        XCTAssertEqual(try store.message(peer: "ann", id: "m1")?.status, .read, "a receipt never goes back")
    }

    /// A receipt of someone else's message is nothing: only my own messages
    /// have a status that moves.
    func testAReceiptOfTheirMessageDoesNothing() async throws {
        let store = try store()
        try store.save(Message(peer: "ann", id: "m1", out: false, ts: now - 10,
                               status: .received, kind: .text, text: "hola"))
        let read = Incoming(id: "r1", from: "ann", ts: now - 5, at: now - 5,
                            payload: .receipt(.init(kind: .read, ids: ["m1"])))
        _ = await store.store([read], ctx: ctx())
        XCTAssertEqual(try store.message(peer: "ann", id: "m1")?.status, .received)
    }

    // ---------- an edit, a delete ----------

    /// A text and its edit in one frame: the row is the edited text, and both
    /// ids are seen (the edit is a message of its own).
    func testATextAndItsEditInOneBatchIsTheEditedText() async throws {
        let store = try store()
        try accept(store)
        let edit = Incoming(id: "e1", from: "ann", ts: now - 500, at: now - 500,
                            payload: .edit(.init(id: "m1", text: "corrigido")))
        let answer = await store.store([text("m1", "hola"), edit], ctx: ctx())
        XCTAssertEqual(answer.taken, [.done, .done])
        let row = try XCTUnwrap(try store.message(peer: "ann", id: "m1"))
        XCTAssertEqual(row.text, "corrigido")
        XCTAssertEqual(row.edited, now)
        XCTAssertTrue(try store.hasSeen(peer: "ann", id: "m1"))
        XCTAssertTrue(try store.hasSeen(peer: "ann", id: "e1"))
    }

    /// The edit window: fifteen minutes, and an edit that arrives later is
    /// refused (the row keeps what it said).
    func testAnEditOutsideTheWindowIsRefused() async throws {
        let store = try store()
        try accept(store)
        _ = await store.store([text("m1", "hola")], ctx: ctx())
        let late = Incoming(id: "e1", from: "ann", ts: now + 2 * 3600 * 1000, at: now + 2 * 3600 * 1000,
                            payload: .edit(.init(id: "m1", text: "tarde")))
        _ = await store.store([late], ctx: ctx())
        XCTAssertEqual(try store.message(peer: "ann", id: "m1")?.text, "hola")
        XCTAssertNil(try store.message(peer: "ann", id: "m1")?.edited)
    }

    /// A photo and its delete in one frame: a placeholder with no file, no
    /// caption and no reaction, and the file is let go of.
    func testAPhotoAndItsDeleteLeaveAPlaceholder() async throws {
        let store = try store()
        try accept(store)
        let del = Incoming(id: "d1", from: "ann", ts: now - 500, at: now - 500,
                            payload: .delete(.init(id: "p1")))
        let answer = await store.store([photo(), del], ctx: ctx())
        let row = try XCTUnwrap(try store.message(peer: "ann", id: "p1"))
        XCTAssertTrue(row.deleted)
        XCTAssertEqual(row.text, "")
        XCTAssertNil(row.media)
        XCTAssertNil(row.once)
        // The file goes with it.
        let files = answer.effects.compactMap { effect -> String? in
            if case .deleteFile(let id) = effect { return id }
            return nil
        }
        XCTAssertEqual(files, [blob.id])
    }

    /// The delete window: two days, and a delete that arrives later is
    /// refused.
    func testADeleteOutsideTheWindowIsRefused() async throws {
        let store = try store()
        try accept(store)
        _ = await store.store([photo()], ctx: ctx())
        let late = Incoming(id: "d1", from: "ann", ts: now + 3 * day, at: now + 3 * day,
                            payload: .delete(.init(id: "p1")))
        _ = await store.store([late], ctx: ctx())
        XCTAssertFalse(try store.message(peer: "ann", id: "p1")?.deleted ?? true)
        XCTAssertNotNil(try store.message(peer: "ann", id: "p1")?.media)
    }

    // ---------- a reaction ----------

    /// A reaction is stored, and it can be taken back.
    func testAReactionIsStoredAndTakenBack() async throws {
        let store = try store()
        try accept(store)
        _ = await store.store([text("m1")], ctx: ctx())
        let react = Incoming(id: "r1", from: "ann", ts: now - 500, at: now - 500,
                             payload: .react(.init(id: "m1", e: "\u{1F44D}")))
        _ = await store.store([react], ctx: ctx())
        XCTAssertEqual(try store.message(peer: "ann", id: "m1")?.reactThem, "\u{1F44D}")

        let back = Incoming(id: "r2", from: "ann", ts: now - 400, at: now - 400,
                            payload: .react(.init(id: "m1", e: "")))
        _ = await store.store([back], ctx: ctx())
        XCTAssertNil(try store.message(peer: "ann", id: "m1")?.reactThem)
    }

    /// A stranger's reaction is dropped.
    func testAStrangersReactionIsDropped() async throws {
        let store = try store()
        _ = await store.store([text("m1")], ctx: ctx())
        let react = Incoming(id: "r1", from: "ann", ts: now - 500, at: now - 500,
                             payload: .react(.init(id: "m1", e: "\u{1F44D}")))
        _ = await store.store([react], ctx: ctx())
        XCTAssertNil(try store.message(peer: "ann", id: "m1")?.reactThem)
    }

    // ---------- a message of a newer app ----------

    /// A payload this app does not know waits on the server only for someone
    /// it trusts: a stranger's is dropped, and it leaves no row and no marker.
    func testAMessageOfANewerAppWaitsOnlyForSomeoneTrusted() async throws {
        let store = try store()
        let unknown = Incoming(id: "u1", from: "ann", ts: now - 100, at: now - 99, payload: nil)
        var answer = await store.store([unknown], ctx: ctx())
        XCTAssertEqual(answer.taken, [.done], "a stranger's: dropped")
        XCTAssertEqual(try store.messageCount(peer: "ann"), 0)
        XCTAssertFalse(try store.hasSeen(peer: "ann", id: "u1"))

        // An accepted contact: it waits for a newer app.
        try accept(store)
        answer = await store.store([Incoming(id: "u2", from: "ann", ts: now - 100, at: now - 99, payload: nil)],
                                   ctx: ctx())
        XCTAssertEqual(answer.taken, [.wait])

        // And my own key: a message of my own account that this app cannot read.
        answer = await store.store([Incoming(id: "u3", from: "me", ts: now - 100, at: now - 99, payload: nil)],
                                   ctx: ctx())
        XCTAssertEqual(answer.taken, [.wait])
    }

    /// It waits for a few days, not forever: a message that waited more than
    /// seven days is dropped (and acked).
    func testAMessageOfANewerAppWaitsForAFewDaysOnly() async throws {
        let store = try store()
        try accept(store)
        let old = Incoming(id: "u1", from: "ann", ts: now - 8 * day, at: now - 8 * day, payload: nil)
        let answer = await store.store([old], ctx: ctx())
        XCTAssertEqual(answer.taken, [.done])
    }

    /// And only twenty of one sender: a modified app cannot park junk on my
    /// inbox.
    func testOnlyTwentyUnknownMessagesOfOneSenderWait() async throws {
        let store = try store()
        try accept(store)
        var answers: [Taken] = []
        for n in 0..<21 {
            let item = Incoming(id: "u\(n)", from: "ann", ts: now - 100, at: now - 99, payload: nil)
            let answer = await store.store([item], ctx: ctx())
            answers.append(answer.taken[0])
        }
        XCTAssertEqual(answers.filter { $0 == .wait }.count, 20)
        XCTAssertEqual(answers.last, .done, "the twenty-first is dropped")
    }

    // ---------- a replay ----------

    /// A replay older than the retention does nothing, and it is acked: the
    /// server has done its job.
    func testAReplayOlderThanTheRetentionIsAckedAndWritesNothing() async throws {
        let store = try store()
        let old = Incoming(id: "m1", from: "ann", ts: now - 40 * day, at: now - 40 * day,
                           payload: .text(.init(text: "hola", name: "Ann")))
        let answer = await store.store([old], ctx: ctx())
        XCTAssertEqual(answer.taken, [.done])
        XCTAssertEqual(try store.messageCount(peer: "ann"), 0)
        XCTAssertFalse(try store.hasSeen(peer: "ann", id: "m1"))
    }

    // ---------- a hello ----------

    /// A hello with one of my own invites accepts the contact; the invite is
    /// single use, and a hello without one is dropped.
    func testAHelloWithOneOfMyInvitesAcceptsTheContact() async throws {
        let store = try store()
        await store.set(BatchPlanner.myInvitesKey, .object([("tok", .number(now + 1000))]))
        let hello = Incoming(id: "h1", from: "ann", ts: now - 100, at: now - 99,
                             payload: .hello(.init(name: "Ann", inv: "tok")))
        let answer = await store.store([hello], ctx: ctx())
        XCTAssertEqual(answer.taken, [.done])
        let contact = try XCTUnwrap(try store.contact(pub: "ann"))
        XCTAssertEqual(contact.status, .accepted)
        XCTAssertEqual(contact.name, "Ann")
        XCTAssertEqual(contact.lastText, "Joined with your invite")

        // The invite is used up: the same token again does nothing.
        let again = await store.store([Incoming(id: "h2", from: "bob", ts: now - 100, at: now - 99,
                                                 payload: .hello(.init(name: "Bob", inv: "tok")))],
                                      ctx: ctx())
        XCTAssertEqual(again.taken, [.done])
        XCTAssertNil(try store.contact(pub: "bob"))
    }

    // ---------- what I did on another device ----------

    /// The name of a device of the account, told by another device of mine:
    /// it goes into the names this device keeps, and it is confirmed like any
    /// other message.
    ///
    /// The confirmation is the point: an item this app cannot read is left on
    /// the server for a newer app (a row per announcement), and a device that
    /// announces itself once a while would fill the server with rows nobody
    /// reads.
    func testTheNameOfADeviceIsKeptAndAcked() async throws {
        let store = try store()
        let dev = "d" + String(repeating: "a", count: 21)
        let sync = Incoming(id: "s1", from: "me", ts: now - 5, at: now - 5,
                            payload: .sync(.devName(peer: "me", dev: dev,
                                                    name: "cha7 for Mac", auto: true,
                                                    at: Int(now - 5))))
        let answer = await store.store([sync], ctx: ctx(me: "me"))
        XCTAssertEqual(answer.taken, [.done], "the name must be confirmed, not left on the server")
        // And the name is kept, to be shown in the list of devices.
        let names = Cha7DeviceNames.cleanAll(await store.get(Cha7DeviceNames.namesKey))
        XCTAssertEqual(names[dev]?.auto, "cha7 for Mac")
        XCTAssertEqual(Cha7DeviceNames.label(dev, names), "cha7 for Mac")
    }

    /// The names of the devices survive the lock.
    ///
    /// With it on, the row is sealed: a second name must not leave the first
    /// one behind (the row kept its old ciphertext, so the new name was lost
    /// and its plaintext stayed in the file), and the file must hold no
    /// name in the clear.
    func testTheNamesAreSealedWithTheLockOn() async throws {
        let store = try store()
        store.setDbKey(DbCrypto.newDbKey())
        let dev = "d" + String(repeating: "a", count: 21)
        let other = "e" + String(repeating: "b", count: 21)
        // The first name, and then a second one for another device.
        for (id, device, name) in [("s1", dev, "cha7 for Mac"), ("s2", other, "Safari on iPhone")] {
            let sync = Incoming(id: id, from: "me", ts: now - 5, at: now - 5,
                                payload: .sync(.devName(peer: "me", dev: device,
                                                        name: name, auto: true, at: Int(now - 5))))
            _ = await store.store([sync], ctx: ctx(me: "me"))
        }
        // Both names are there...
        let names = Cha7DeviceNames.cleanAll(await store.get(Cha7DeviceNames.namesKey))
        XCTAssertEqual(names[dev]?.auto, "cha7 for Mac", "the first name was lost")
        XCTAssertEqual(names[other]?.auto, "Safari on iPhone", "the second name was lost")
        // ...and the file holds no name in the clear.
        let row = try store.db.rows("SELECT v, sealed FROM kv WHERE k = ?", [.text(Cha7DeviceNames.namesKey)])
        XCTAssertEqual(row.first?.first?.textValue, "", "the names are in the file in the clear")
        XCTAssertNotNil(row.first?.last?.blobValue, "they are in the blob")
    }

    /// A name the user typed beats the one the device gave itself: both
    /// travel as the same kind of change (the web's `renameDevice`).
    func testATypedNameBeatsTheOneTheDeviceGaveItself() async throws {
        let store = try store()
        let dev = "d" + String(repeating: "a", count: 21)
        // The device's own name first, then the one the user typed.
        for (id, name, auto, at) in [("s1", "Safari on iPhone", true, now - 10),
                                    ("s2", "Work laptop", false, now - 5)] {
            let sync = Incoming(id: id, from: "me", ts: at, at: at,
                                payload: .sync(.devName(peer: "me", dev: dev, name: name,
                                                        auto: auto, at: Int(at))))
            _ = await store.store([sync], ctx: ctx(me: "me"))
        }
        let names = Cha7DeviceNames.cleanAll(await store.get(Cha7DeviceNames.namesKey))
        XCTAssertEqual(names[dev]?.auto, "Safari on iPhone", "the name the device gave itself is kept")
        XCTAssertEqual(names[dev]?.name, "Work laptop", "the one the user typed is kept too")
        XCTAssertEqual(Cha7DeviceNames.label(dev, names), "Work laptop", "and it is the one that is shown")
    }

    /// The name of a device of ANOTHER account changes nothing: it is filed
    /// under my own key, and only there.
    func testTheNameOfAnotherAccountIsRefused() async throws {
        let store = try store()
        let dev = "d" + String(repeating: "a", count: 21)
        let sync = Incoming(id: "s1", from: "me", ts: now - 5, at: now - 5,
                            payload: .sync(.devName(peer: "someone else", dev: dev,
                                                    name: "their device", auto: true,
                                                    at: Int(now - 5))))
        _ = await store.store([sync], ctx: ctx(me: "me"))
        let names = Cha7DeviceNames.cleanAll(await store.get(Cha7DeviceNames.namesKey))
        XCTAssertTrue(names.isEmpty, "a name of another account was kept: \(names)")
    }

    /// A message from my own key is not a message: what I do on another device
    /// arrives as a sync. A text of my own account changes nothing.
    func testATextFromMyOwnKeyChangesNothing() async throws {
        let store = try store()
        let mine = Incoming(id: "m1", from: "me", ts: now - 1000, at: now - 999,
                            payload: .text(.init(text: "hola", name: "yo")))
        let answer = await store.store([mine], ctx: ctx(me: "me"))
        XCTAssertEqual(answer.taken, [.done])
        XCTAssertEqual(try store.messageCount(peer: "me"), 0, "no row of my own")
        XCTAssertNil(try store.contact(pub: "me"))
        XCTAssertTrue(try store.hasSeen(peer: "me", id: "m1"), "but it was received")
    }

    /// A P2P chat is not a message: it leaves no row and no marker of having
    /// arrived (the session id stops the repeats).
    func testAP2PChatLeavesNoRowAndNoMarker() async throws {
        let store = try store()
        try accept(store)
        let p2p = Incoming(id: "s1", from: "ann", ts: now - 100, at: now - 99,
                           payload: .p2p(.offer(sid: "sess", sdp: "v=0")))
        let answer = await store.store([p2p], ctx: ctx())
        XCTAssertEqual(answer.taken, [.done])
        XCTAssertEqual(try store.messageCount(peer: "ann"), 0)
        XCTAssertFalse(try store.hasSeen(peer: "ann", id: "s1"), "no marker: the session id stops repeats")
        // And the signal is handed to the app.
        let signals = answer.effects.compactMap { effect -> String? in
            if case .p2p(let from, _, _, _) = effect { return from }
            return nil
        }
        XCTAssertEqual(signals, ["ann"])
    }

    /// A read on another device: the count goes to zero and the rows that were
    /// not looked at are read. One statement each, where the web client walks
    /// the whole chat.
    func testAReadOnAnotherDeviceClearsTheUnread() async throws {
        let store = try store()
        try accept(store, unread: 2)
        try store.save(Message(peer: "ann", id: "m1", out: false, ts: now - 10,
                               status: .received, kind: .text, text: "hola"))
        let sync = Incoming(id: "s1", from: "me", ts: now - 5, at: now - 5,
                            payload: .sync(.read(peer: "ann")))
        let answer = await store.store([sync], ctx: ctx(me: "me"))
        XCTAssertEqual(answer.taken, [.done])
        XCTAssertEqual(try store.contact(pub: "ann")?.unread, 0)
        XCTAssertEqual(try store.message(peer: "ann", id: "m1")?.status, .seen)
    }

    /// A message of mine, sent from another device: the row is mine, and the
    /// chat list says so.
    func testAMessageOfMineFromAnotherDeviceIsStored() async throws {
        let store = try store()
        let sync = Incoming(id: "s1", from: "me", ts: now - 5, at: now - 5,
                            payload: .sync(.msg(peer: "ann",
                                               msg: .init(id: "m1", ts: Int(now - 10), kind: .text, text: "hola"))))
        let answer = await store.store([sync], ctx: ctx(me: "me"))
        XCTAssertEqual(answer.taken, [.done])
        let row = try XCTUnwrap(try store.message(peer: "ann", id: "m1"))
        XCTAssertTrue(row.out)
        XCTAssertEqual(row.status, .sent)
        XCTAssertEqual(row.text, "hola")
        let contact = try XCTUnwrap(try store.contact(pub: "ann"))
        XCTAssertTrue(contact.lastOut, "the newest message of the chat is mine")
        XCTAssertEqual(contact.lastText, "hola")
    }

    /// A sync from someone else is ignored: only my own key may sync.
    func testASyncFromSomeoneElseIsIgnored() async throws {
        let store = try store()
        let sync = Incoming(id: "s1", from: "ann", ts: now - 5, at: now - 5,
                            payload: .sync(.read(peer: "ann")))
        let answer = await store.store([sync], ctx: ctx(me: "me"))
        XCTAssertEqual(answer.taken, [.done])
        XCTAssertNil(try store.contact(pub: "ann"), "nothing happened")
        XCTAssertTrue(try store.hasSeen(peer: "ann", id: "s1"), "but it was received")
    }

    // ---------- the chat list after a change ----------

    /// An edit moves the preview: the chat list shows the new text of the
    /// newest message, not the old one.
    func testAnEditMovesThePreviewOfTheChat() async throws {
        let store = try store()
        try accept(store)
        _ = await store.store([text("m1", "hola"), text("m2", "adios")], ctx: ctx())
        XCTAssertEqual(try store.contact(pub: "ann")?.lastText, "adios")
        let edit = Incoming(id: "e1", from: "ann", ts: now - 500, at: now - 500,
                            payload: .edit(.init(id: "m2", text: "hasta luego")))
        _ = await store.store([edit], ctx: ctx())
        XCTAssertEqual(try store.contact(pub: "ann")?.lastText, "hasta luego")
    }
}
