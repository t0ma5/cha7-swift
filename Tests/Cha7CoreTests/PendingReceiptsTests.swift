// The receipts that wait: the queue of the web client.
//
// The web's side is `web/src/lib/receipts.ts` (the rules: how long a receipt
// waits and when it is due) and `chats.svelte.ts` (the queue itself:
// `noteReceipt`, `armReceipts`, `flushReceipts`, `queueReceipts` and
// `restorePending`).

import XCTest
@testable import Cha7Core

final class PendingReceiptsTests: XCTestCase {
    /// A moment: 2023-11-14, in epoch ms.
    private let now: Double = 1_700_000_000_000

    /// A receipt of a 1:1 chat waits three seconds; a group's waits a minute.
    /// "Opened" (a view-once message) never waits long, in any chat.
    func testHowLongItWaits() {
        var queue = PendingReceipts()
        queue.note(peer: "peer", kind: .read, id: "m1", group: nil,
                  read: true, groupRead: true, now: now)
        XCTAssertEqual(queue.batches["peer"]?.due, now + 3000)

        var group = PendingReceipts()
        group.note(peer: "peer", kind: .read, id: "m1", group: "gid",
                   read: true, groupRead: true, now: now)
        XCTAssertEqual(group.batches["peer gid"]?.due, now + 60_000)

        var opened = PendingReceipts()
        opened.note(peer: "peer", kind: .opened, id: "m1", group: "gid",
                    read: true, groupRead: true, now: now)
        XCTAssertEqual(opened.batches["peer gid"]?.due, now + 3000)
    }

    /// The first receipt of a batch sets its deadline, and the ones after it
    /// do not push it back: a run of messages is one answer.
    func testTheFirstReceiptSetsTheDeadline() {
        var queue = PendingReceipts()
        queue.note(peer: "peer", kind: .delivered, id: "m1", group: nil,
                  read: true, groupRead: true, now: now)
        queue.note(peer: "peer", kind: .delivered, id: "m2", group: nil,
                  read: true, groupRead: true, now: now + 1000)
        XCTAssertEqual(queue.batches["peer"]?.due, now + 3000)
        XCTAssertEqual(queue.batches["peer"]?.delivered, ["m1", "m2"])
    }

    /// A read takes its message out of the delivered set: the person is told
    /// once, and the read is what they are told.
    func testAReadTakesItsMessageOutOfDelivered() {
        var queue = PendingReceipts()
        queue.note(peer: "peer", kind: .delivered, id: "m1", group: nil,
                  read: true, groupRead: true, now: now)
        queue.note(peer: "peer", kind: .read, id: "m1", group: nil,
                  read: true, groupRead: true, now: now)
        XCTAssertEqual(queue.batches["peer"]?.delivered, [])
        XCTAssertEqual(queue.batches["peer"]?.read, ["m1"])
    }

    /// Read receipts off: a message seen as it arrives still says
    /// "delivered". A group has its own switch.
    func testReadReceiptsOffMakeItDelivered() {
        var queue = PendingReceipts()
        queue.note(peer: "peer", kind: .read, id: "m1", group: nil,
                  read: false, groupRead: false, now: now)
        XCTAssertEqual(queue.batches["peer"]?.delivered, ["m1"])
        XCTAssertEqual(queue.batches["peer"]?.read, [])

        var group = PendingReceipts()
        group.note(peer: "peer", kind: .read, id: "m1", group: "gid",
                   read: true, groupRead: false, now: now)
        XCTAssertEqual(group.batches["peer gid"]?.delivered, ["m1"])
        XCTAssertEqual(group.batches["peer gid"]?.read, [])
    }

    /// The key of a batch: the person, and the group too when it is one.
    func testTheKeysOfABatch() {
        XCTAssertEqual(PendingReceipts.key(peer: "peer", group: nil), "peer")
        XCTAssertEqual(PendingReceipts.key(peer: "peer", group: "gid"), "peer gid")
        XCTAssertEqual(PendingReceipts.person(of: "peer gid"), "peer")
        XCTAssertEqual(PendingReceipts.group(of: "peer gid"), "gid")
        XCTAssertNil(PendingReceipts.group(of: "peer"))
        XCTAssertEqual(Receipts.receiptPerson("peer gid"), "peer")
    }

    /// A 1:1 batch and a group's batch of the same person are kept apart,
    /// but they go to the same inbox.
    func testTheBatchesOfAPerson() {
        var queue = PendingReceipts()
        queue.note(peer: "peer", kind: .read, id: "m1", group: nil,
                  read: true, groupRead: true, now: now)
        queue.note(peer: "peer", kind: .read, id: "m2", group: "gid",
                  read: true, groupRead: true, now: now)
        queue.note(peer: "other", kind: .read, id: "m3", group: nil,
                  read: true, groupRead: true, now: now)
        XCTAssertEqual(queue.persons, ["other", "peer"])
        XCTAssertEqual(queue.batches.count, 3)
    }

    /// Which waiting batches leave at a given moment: the people whose batch
    /// is due (all their batches go together), and how long until the next
    /// one is due.
    func testWhichOnesAreDue() {
        var queue = PendingReceipts()
        queue.note(peer: "soon", kind: .read, id: "m1", group: nil,
                  read: true, groupRead: true, now: now)
        queue.note(peer: "later", kind: .read, id: "m2", group: nil,
                  read: true, groupRead: true, now: now + 10_000)
        // Nothing is due yet.
        let early = queue.due(now: now)
        XCTAssertEqual(early.people, [])
        XCTAssertEqual(early.wait, 3000)
        // Three seconds later the first one is due, and the other one is
        // still waiting.
        let later = queue.due(now: now + 3000)
        XCTAssertEqual(later.people, ["soon"])
        XCTAssertEqual(later.wait, 10_000)
    }

    /// A deadline further away than any receipt may wait (the clock was set
    /// back) counts as due.
    func testAClockSetBackCountsAsDue() {
        var queue = PendingReceipts()
        queue.note(peer: "peer", kind: .read, id: "m1", group: nil,
                  read: true, groupRead: true, now: now)
        let due = queue.due(now: now - 120_000)
        XCTAssertEqual(due.people, ["peer"])
        XCTAssertNil(due.wait)
    }

    /// The same rule, in the core's own words (the web's `receiptsDue`).
    func testTheDueOnes() {
        let batches = [("soon", now + 1000), ("later", now + 50_000)]
        let due = Receipts.receiptsDue(batches, now: now)
        XCTAssertEqual(due.people, [])
        XCTAssertEqual(due.wait, 1000)
        let after = Receipts.receiptsDue(batches, now: now + 2000)
        XCTAssertEqual(after.people, ["soon"])
        XCTAssertEqual(after.wait, 48_000)
        // A deadline further away than any receipt may wait (the clock was
        // set back) counts as due.
        let back = Receipts.receiptsDue([("far", now + 120_000)], now: now)
        XCTAssertEqual(back.people, ["far"])
        XCTAssertNil(back.wait)
    }

    /// A saved deadline after a restart: never later than a receipt noted
    /// now would be, and due at once if it was not saved with one.
    func testTheRestoredDeadline() {
        XCTAssertEqual(Receipts.restoredDue(now + 1000, now: now), now + 1000)
        XCTAssertEqual(Receipts.restoredDue(now + 120_000, now: now), now + 60_000)
        XCTAssertEqual(Receipts.restoredDue(nil, now: now), now)
        XCTAssertEqual(Receipts.restoredDue(.infinity, now: now), now)
    }

    /// What is waiting is kept, with the time it is due, and it comes back
    /// as it was.
    func testTheSavedQueue() {
        var queue = PendingReceipts()
        queue.note(peer: "peer", kind: .delivered, id: "m1", group: nil,
                  read: true, groupRead: true, now: now)
        queue.note(peer: "peer", kind: .read, id: "m2", group: "gid",
                  read: true, groupRead: true, now: now)
        let back = PendingReceipts.parse(queue.json())
        XCTAssertEqual(back.batches["peer"]?.delivered, ["m1"])
        XCTAssertEqual(back.batches["peer gid"]?.read, ["m2"])
        XCTAssertEqual(back.batches["peer gid"]?.due, now + 60_000)
    }

    /// A row that is kept is JSON: a deadline that is not a number (there is
    /// none yet) is left out, because JSON has no infinity.
    func testTheSavedQueueIsJSON() {
        let row = JSONValue.array([.string("peer"), .array([.string("m1")]),
                                   .array([]), .array([])])
        let queue = PendingReceipts.parse(.array([row]))
        XCTAssertEqual(queue.batches["peer"]?.delivered, ["m1"])
        let text = JSONValue.stringify(queue.json())
        XCTAssertFalse(text.contains("inf"))
        XCTAssertNoThrow(try JSONValue.parse(text))
    }

    /// What is waiting for one person leaves the queue, and only that
    /// person's: the 1:1 batch and the group's batch of the same person go
    /// together.
    func testTakeLeavesOnlyThatPerson() {
        var queue = PendingReceipts()
        queue.note(peer: "peer", kind: .read, id: "m1", group: nil,
                  read: true, groupRead: true, now: now)
        queue.note(peer: "peer", kind: .read, id: "m2", group: "gid",
                  read: true, groupRead: true, now: now)
        queue.note(peer: "other", kind: .read, id: "m3", group: nil,
                  read: true, groupRead: true, now: now)
        let taken = queue.take(only: "peer")
        XCTAssertEqual(taken.count, 2)
        XCTAssertEqual(taken.map { $0.peer }, ["peer", "peer"])
        XCTAssertEqual(taken.map { $0.group }, [nil, "gid"])
        XCTAssertEqual(queue.batches.count, 1)
        XCTAssertEqual(queue.batches["other"]?.read, ["m3"])
    }

    /// A receipt that could not go goes back in the queue, with the time it
    /// was due: it waits for the next try.
    func testHoldPutsItBack() {
        var queue = PendingReceipts()
        queue.hold(peer: "peer", kind: .read, ids: ["m1"], group: nil, due: now + 3000)
        XCTAssertEqual(queue.batches["peer"]?.read, ["m1"])
        XCTAssertEqual(queue.batches["peer"]?.due, now + 3000)
    }

    /// The receipts that were waiting when the app was closed come back: what
    /// was due meanwhile goes at once, and the rest waits where it was.
    func testRestore() {
        var saved = PendingReceipts()
        saved.note(peer: "peer", kind: .read, id: "m1", group: nil,
                   read: true, groupRead: true, now: now)
        var queue = PendingReceipts()
        queue.restore(saved, read: true, groupRead: true, now: now + 10_000)
        // The wait went on from where it was: the receipt was due three
        // seconds after it was noted, and that was ten seconds ago.
        XCTAssertEqual(queue.batches["peer"]?.read, ["m1"])
        XCTAssertEqual(queue.batches["peer"]?.due, now + 3000)
        XCTAssertEqual(queue.due(now: now + 10_000).people, ["peer"])
    }
}
