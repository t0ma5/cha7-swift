// The fan-out of a message of mine in a group: the copies that go out, and
// what each member's copy and receipt do to the row.

import XCTest
@testable import Cha7Core

final class GroupFanOutTests: XCTestCase {
    private let gid = "aaaaaaaaaaaaaaaaaaaaaa"
    private let me = "MMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMM"
    private let alice = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    private let bob = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"

    /// A group of three: me, Alice and Beto.
    private func group() -> GroupInfo {
        GroupInfo(id: gid, name: "Familia", members: [me, alice, bob], owner: me, ver: 1, sig: "s")
    }

    /// One copy per member, and the same payload for all of them: the group
    /// id says which chat the copy belongs to.
    func testOneCopyPerMember() {
        let copies = GroupBatch.copies(.text(.init(text: "hola", name: "Yo")), group: group(), me: me)
        XCTAssertEqual(copies.map { $0.member }, [alice, bob])
        for copy in copies {
            guard case .text(let p) = copy.payload else {
                return XCTFail("the copy is a text message")
            }
            XCTAssertEqual(p.g, gid)
            XCTAssertEqual(p.text, "hola")
        }
    }

    /// I am not a copy of my own message.
    func testIMyOwnCopy() {
        let copies = GroupBatch.copies(.text(.init(text: "hola", name: "Yo")), group: group(), me: me)
        XCTAssertFalse(copies.contains { $0.member == me })
    }

    /// A payload that cannot name a group has no copies: the signalling of a
    /// call is not a message of the group.
    func testAPayloadThatCannotBeInAGroupHasNoCopies() {
        let call = Payload.groupCall(.init(g: gid, kind: .ring, sid: "s"))
        XCTAssertTrue(GroupBatch.copies(call, group: group(), me: me).isEmpty)
    }

    /// The row says that every member is waiting for the message.
    func testThePendingStateIsOnePerMember() {
        let mem = GroupBatch.pending(group(), me: me)
        XCTAssertEqual(mem.keys.sorted(), [alice, bob])
        XCTAssertEqual(mem[alice]?.st, "sending")
    }

    /// A copy that left is "sent"; one that failed stays failed; one that
    /// already arrived stays sent, whatever the send said.
    func testWhatEachCopyDoes() {
        let mem = GroupBatch.pending(group(), me: me)
        XCTAssertEqual(GroupBatch.memberCopy(mem, member: alice, st: .sent)?[alice]?.st, "sent")
        XCTAssertEqual(GroupBatch.memberCopy(mem, member: alice, st: .failed)?[alice]?.st, "failed")
        XCTAssertNil(GroupBatch.memberCopy(mem, member: "C", st: .sent), "a member the message never went to")
        // The member left while the copy waited: they are no longer someone
        // the message went to.
        XCTAssertNil(GroupBatch.memberCopy(mem, member: bob, st: .gone)?[bob])
    }

    /// A receipt only ever moves the message forward.
    func testWhatEachReceiptDoes() {
        let mem = GroupBatch.pending(group(), me: me)
        let delivered = GroupBatch.memberReceipt(mem, from: alice, kind: .delivered, at: 100)
        XCTAssertEqual(delivered?[alice]?.d, 100)
        XCTAssertEqual(delivered?[alice]?.r, nil)
        // The same receipt again changes nothing.
        XCTAssertNil(GroupBatch.memberReceipt(delivered, from: alice, kind: .delivered, at: 200))
        let read = GroupBatch.memberReceipt(delivered, from: alice, kind: .read, at: 300)
        XCTAssertEqual(read?[alice]?.r, 300)
        // A member the message never went to: nothing.
        XCTAssertNil(GroupBatch.memberReceipt(mem, from: "C", kind: .read, at: 300))
    }

    /// The status the bubble shows is the summary of what is known per
    /// member.
    func testTheStatusIsTheSummary() {
        XCTAssertEqual(GroupBatch.status(GroupBatch.pending(group(), me: me), group: group()), .sending)
        var mem = GroupBatch.pending(group(), me: me)
        mem = GroupBatch.memberCopy(mem, member: alice, st: .sent) ?? mem
        mem = GroupBatch.memberCopy(mem, member: bob, st: .sent) ?? mem
        XCTAssertEqual(GroupBatch.status(mem, group: group()), .sent)
        mem = GroupBatch.memberReceipt(mem, from: alice, kind: .delivered, at: 1) ?? mem
        mem = GroupBatch.memberReceipt(mem, from: bob, kind: .delivered, at: 1) ?? mem
        XCTAssertEqual(GroupBatch.status(mem, group: group()), .delivered)
        mem = GroupBatch.memberReceipt(mem, from: alice, kind: .read, at: 2) ?? mem
        mem = GroupBatch.memberReceipt(mem, from: bob, kind: .read, at: 2) ?? mem
        XCTAssertEqual(GroupBatch.status(mem, group: group()), .read)
    }
}