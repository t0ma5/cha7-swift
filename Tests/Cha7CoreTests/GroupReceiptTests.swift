// The receipts: what a message of mine did, and what the ticks say.
//
// The web's side is `web/src/lib/receipts.ts` (the rules and the words) and
// the group's half of `web/src/lib/groups.ts` (the line of each member).

import XCTest
@testable import Cha7Core

final class GroupReceiptTests: XCTestCase {
    /// A clock that says "21:07" and the like, without a calendar.
    private func clock(_ ms: Double) -> String {
        let minutes = Int(ms / 60000) % (24 * 60)
        return String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    /// 21:04, in epoch ms.
    private let delivered: Double = 21 * 3600 * 1000 + 4 * 60 * 1000
    /// 21:07, in epoch ms.
    private let read: Double = 21 * 3600 * 1000 + 7 * 60 * 1000

    // ---------- the two switches ----------

    /// Read receipts are two-way: where I do not send "read", I do not see
    /// theirs either. A group has its own switch, off unless turned on, and
    /// it only counts while the main one is on.
    func testTheTwoSwitches() {
        XCTAssertTrue(Receipts.readOn(read: true, groupRead: false, group: false))
        XCTAssertFalse(Receipts.readOn(read: true, groupRead: false, group: true))
        XCTAssertTrue(Receipts.readOn(read: true, groupRead: true, group: true))
        // The main switch off: nowhere.
        XCTAssertFalse(Receipts.readOn(read: false, groupRead: true, group: false))
        XCTAssertFalse(Receipts.readOn(read: false, groupRead: true, group: true))
    }

    /// Where read receipts are off, a message seen as it arrives still says
    /// "delivered". "Opened" (a view-once message) always goes: it is what
    /// tells the sender the one view was used.
    func testWhatGoesOut() {
        XCTAssertEqual(Receipts.receiptOut(.read, read: true, groupRead: false, group: true), .delivered)
        XCTAssertEqual(Receipts.receiptOut(.read, read: true, groupRead: true, group: true), .read)
        XCTAssertEqual(Receipts.receiptOut(.read, read: false, groupRead: false, group: false), .delivered)
        XCTAssertEqual(Receipts.receiptOut(.delivered, read: false, groupRead: false, group: false), .delivered)
        XCTAssertEqual(Receipts.receiptOut(.opened, read: false, groupRead: false, group: true), .opened)
    }

    /// A receipt of a group waits longer: every member answers the author for
    /// every message, so a run of messages gets one answer.
    func testHowLongAReceiptWaits() {
        XCTAssertEqual(Receipts.receiptDelay(.read, group: false), 3000)
        XCTAssertEqual(Receipts.receiptDelay(.read, group: true), 60_000)
        // A view-once message never waits long, in any chat.
        XCTAssertEqual(Receipts.receiptDelay(.opened, group: true), 3000)
    }

    /// A time once noted stays: a repeat changes nothing. "Read" proves it
    /// arrived too.
    func testTheTimesAreNoted() {
        let first = Receipts.times(nil, kind: .delivered, at: delivered)
        XCTAssertEqual(first.d, delivered)
        XCTAssertNil(first.r)
        let second = Receipts.times(first, kind: .read, at: read)
        XCTAssertEqual(second.d, delivered, "the delivery keeps its time")
        XCTAssertEqual(second.r, read)
        let again = Receipts.times(second, kind: .delivered, at: read + 1000)
        XCTAssertEqual(again.d, delivered, "a repeat changes nothing")
        XCTAssertEqual(again.r, read)
    }

    /// The times survive the round trip through the row's JSON.
    func testTheTimesComeBackAsTheyWent() {
        let rc = ReceiptTimes(d: delivered, r: read)
        let back = ReceiptTimes.parse(rc.json())
        XCTAssertEqual(back, rc)
        XCTAssertNil(ReceiptTimes.parse(nil))
    }

    // ---------- the words ----------

    /// What the ticks of a 1:1 message of mine say when pointed at:
    /// "Read 21:07", "Delivered 21:04", or just the word.
    func testTheWordsOfTheTicks() {
        XCTAssertEqual(Receipts.tickText(.sent, nil, clock: clock), "Sent")
        XCTAssertEqual(Receipts.tickText(.delivered, nil, clock: clock), "Delivered")
        XCTAssertEqual(Receipts.tickText(.delivered, ReceiptTimes(d: delivered), clock: clock),
                       "Delivered 21:04")
        XCTAssertEqual(Receipts.tickText(.read, ReceiptTimes(d: delivered, r: read), clock: clock),
                       "Read 21:07")
    }

    /// The same for a group message of mine: "Read by 3 of 4 · last 21:07",
    /// or "Delivered to 2 of 4 · last 21:04" while nobody read it (or where
    /// read receipts are off).
    func testTheWordsOfAGroup() {
        XCTAssertEqual(Receipts.groupTickText([:], showRead: true, clock: clock), "Sent")
        let one = ["ann": MemberState(st: "sent", d: delivered)]
        XCTAssertEqual(Receipts.groupTickText(one, showRead: true, clock: clock),
                       "Delivered to 1 of 1 · last 21:04")
        let three = ["ann": MemberState(st: "sent", d: delivered, r: read),
                     "bob": MemberState(st: "sent", d: delivered, r: read),
                     "cid": MemberState(st: "sent", d: delivered)]
        XCTAssertEqual(Receipts.groupTickText(three, showRead: true, clock: clock),
                       "Read by 2 of 3 · last 21:07")
        // Read receipts off: theirs are not shown either.
        XCTAssertEqual(Receipts.groupTickText(three, showRead: false, clock: clock),
                       "Delivered to 3 of 3 · last 21:04")
    }

    /// One member's line under "Delivered N/M": how far my message got with
    /// them, with the time.
    func testTheLineOfAMember() {
        XCTAssertEqual(Groups.memberLine(MemberState(st: "failed"), showRead: true, clock: clock),
                       "not delivered")
        XCTAssertEqual(Groups.memberLine(MemberState(st: "sending"), showRead: true, clock: clock),
                       "waiting to send")
        XCTAssertEqual(Groups.memberLine(MemberState(st: "sent"), showRead: true, clock: clock), "sent")
        XCTAssertEqual(Groups.memberLine(MemberState(st: "sent", d: delivered), showRead: true, clock: clock),
                       "delivered 21:04")
        XCTAssertEqual(Groups.memberLine(MemberState(st: "sent", d: delivered, r: read),
                                         showRead: true, clock: clock), "read 21:07")
        // Read receipts off: theirs are not shown either.
        XCTAssertEqual(Groups.memberLine(MemberState(st: "sent", d: delivered, r: read),
                                         showRead: false, clock: clock), "delivered 21:04")
        // A view-once message they opened: told whatever the receipts are.
        XCTAssertEqual(Groups.memberLine(MemberState(st: "sent", d: delivered, o: delivered),
                                         showRead: false, clock: clock), "opened 21:04")
    }

    /// The count under the ticks: "Delivered 2/3 · Read 1/3", and without the
    /// read part where my read receipts are off.
    func testTheCount() {
        let mem = ["ann": MemberState(st: "sent", d: delivered),
                   "bob": MemberState(st: "sent", d: delivered, r: read),
                   "cid": MemberState(st: "sending")]
        XCTAssertEqual(Groups.groupTally(mem, showRead: true), "Delivered 2/3 · Read 1/3")
        XCTAssertEqual(Groups.groupTally(mem, showRead: false), "Delivered 2/3")
        XCTAssertEqual(Groups.groupTally([:], showRead: true), "")
    }

    // ---------- the members that count ----------

    /// The members that count for the ticks: those in the group now, and not
    /// someone I blocked. Whoever left or was removed no longer holds the
    /// ticks back.
    func testTheMembersThatCount() {
        let group = GroupInfo(id: "g", name: "Trip", members: ["ann", "bob", "cid"],
                              owner: "ann", ver: 1, sig: "s")
        let mem = ["ann": MemberState(st: "sent", d: delivered),
                   "bob": MemberState(st: "sent", d: delivered),
                   "cid": MemberState(st: "sent", d: delivered)]
        XCTAssertEqual(Groups.countedMem(mem, group).count, 3)
        // Someone blocked does not count.
        let blocked = Groups.countedMem(mem, group) { $0 == "bob" }
        XCTAssertEqual(blocked.count, 2)
        XCTAssertNil(blocked["bob"])
        // Someone who left does not count either.
        var gone = group
        gone.gone = ["cid"]
        XCTAssertEqual(Groups.countedMem(mem, gone).count, 2)
        // And someone who has not said yes yet.
        var waiting = group
        waiting.pending = ["cid"]
        XCTAssertEqual(Groups.countedMem(mem, waiting).count, 2)
    }
}
