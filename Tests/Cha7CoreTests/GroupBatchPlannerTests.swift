// The group's half of the batch planner: the state of a group, the messages
// of its members, their reactions and their receipts.

import XCTest
@testable import Cha7Core

final class GroupBatchPlannerTests: XCTestCase {
    /// One person's account: a seed, the key it makes, and the power to sign.
    private struct Person {
        let identity: Identity
        var pub: String { identity.publicKeyB64 }

        init(_ byte: UInt8) throws {
            self.identity = try Identity(seed: Data(repeating: byte, count: 32))
        }

        /// A state of this person's group, signed by them.
        func sign(name: String, members: [String], owner: String, ver: Int) -> GroupState {
            GroupFlow.sign(GroupState(id: "AAAAAAAAAAAAAAAAAAAAAA", name: name,
                                      members: members, owner: owner, ver: ver, sig: ""),
                            by: identity)
        }
    }

    private let ann = try! Person(0xA1)   // the owner
    private let beto = try! Person(0xB2)  // me
    private let cara = try! Person(0xC3)  // another member
    private let xena = try! Person(0xE4)  // not in the group

    private let gid = "AAAAAAAAAAAAAAAAAAAAAA"
    private let now: Double = 1_700_000_000_000

    private func ctx(active: String? = nil, hidden: Bool = false) -> BatchCtx {
        BatchCtx(me: beto.pub, now: now, active: active, hidden: hidden, autoOk: { _ in false })
    }

    /// The state of the group, signed by its owner.
    private func state(ver: Int = 1, name: String = "Trip",
                       members: [String]? = nil) -> GroupState {
        ann.sign(name: name, members: members ?? [ann.pub, beto.pub, cara.pub],
                 owner: ann.pub, ver: ver)
    }

    /// The group's chat row, as it is after its first state was taken.
    private func groupRow(_ s: GroupState) -> Contact {
        var c = Contact(pub: gid, name: s.name, status: .accepted, added: now)
        c.group = GroupInfo(id: gid, name: s.name, members: s.members, owner: s.owner,
                            ver: s.ver, sig: s.sig)
        return c
    }

    /// A message of a member, as it arrives.
    private func message(_ id: String, _ body: String, from: String,
                          name: String = "Cy", mentions: [String]? = nil) -> Incoming {
        Incoming(id: id, from: from, ts: now - 1000, at: now - 999,
                 payload: .text(.init(text: body, name: name, g: gid, mentions: mentions)))
    }

    // ---------- the state ----------

    /// A group's state is taken: the chat's row says what the group is, and
    /// the chat shows the line about it.
    func testTheStateIsTakenAndTheChatSaysSo() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: ann.pub, name: "Ann", status: .accepted, added: now))
        let s = state()
        let incoming = Incoming(id: "s1", from: ann.pub, ts: now - 1000, at: now - 999,
                                payload: .groupState(.init(state: s)))
        await store.store([incoming], ctx: ctx())

        let chat = try XCTUnwrap(store.contact(pub: gid))
        XCTAssertEqual(chat.group?.members, [ann.pub, beto.pub, cara.pub])
        XCTAssertEqual(chat.group?.owner, ann.pub)
        XCTAssertEqual(chat.group?.ver, 1)
        // The line about the group itself: a row of the chat that is not a
        // bubble.
        let rows = try store.listMessages(peer: gid)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].sys, .create(by: ann.pub))
        XCTAssertFalse(rows[0].isBubble)
    }

    /// A state that nobody signed (or that its owner did not sign) is not
    /// taken: the chat is not a group because a stranger said so.
    func testAStateThatIsNotSignedIsNotTaken() async throws {
        let store = try Store(path: ":memory:")
        try store.save(Contact(pub: ann.pub, name: "Ann", status: .accepted, added: now))
        var forged = state()
        forged.sig = ""
        let incoming = Incoming(id: "s1", from: ann.pub, ts: now - 1000, at: now - 999,
                                payload: .groupState(.init(state: forged)))
        await store.store([incoming], ctx: ctx())
        XCTAssertNil(try store.contact(pub: gid)?.group)
    }

    // ---------- the messages ----------

    /// A message of a member is stored in the group, with who sent it, and
    /// the chat's preview says who wrote it.
    func testAMessageOfAMemberIsStoredInTheGroup() async throws {
        let store = try Store(path: ":memory:")
        try store.save(groupRow(state()))
        await store.store([message("m1", "hola", from: cara.pub)], ctx: ctx())

        let rows = try store.listMessages(peer: gid)
        let row = try XCTUnwrap(rows.first { $0.id == "m1" })
        XCTAssertEqual(row.peer, gid)
        XCTAssertEqual(row.sender, cara.pub)
        XCTAssertEqual(row.text, "hola")
        // The name they gave themselves is kept: it is how the chat names them.
        XCTAssertEqual(try store.contact(pub: gid)?.group?.name(of: cara.pub), "Cy")
        XCTAssertEqual(try store.contact(pub: gid)?.lastText, "Cy: hola")
    }

    /// A message of someone who is not in the group is dropped without a word.
    func testAMessageOfSomeoneElseIsDropped() async throws {
        let store = try Store(path: ":memory:")
        try store.save(groupRow(state()))
        await store.store([message("m1", "hola", from: xena.pub)], ctx: ctx())
        XCTAssertTrue(try store.listMessages(peer: gid).isEmpty)
    }

    /// A message of a group I am not in does not count either.
    func testAMessageOfAGroupIAmNotInIsDropped() async throws {
        let store = try Store(path: ":memory:")
        await store.store([message("m1", "hola", from: cara.pub)], ctx: ctx())
        XCTAssertTrue(try store.listMessages(peer: gid).isEmpty)
    }

    /// Only the members of the group are named by a mention.
    func testTheMentionsAreOnlyOfMembers() async throws {
        let store = try Store(path: ":memory:")
        try store.save(groupRow(state()))
        await store.store([message("m1", "hola", from: cara.pub,
                                   mentions: [ann.pub, xena.pub])], ctx: ctx())
        let row = try XCTUnwrap(try store.listMessages(peer: gid).first { $0.id == "m1" })
        XCTAssertEqual(row.mentions, [ann.pub])
    }

    // ---------- the reactions ----------

    /// A member's reaction is kept, one per member and message.
    func testAMemberReactionIsKept() async throws {
        let store = try Store(path: ":memory:")
        try store.save(groupRow(state()))
        await store.store([message("m1", "hola", from: cara.pub)], ctx: ctx())
        let incoming = Incoming(id: "r1", from: cara.pub, ts: now - 1000, at: now - 999,
                                payload: .react(.init(id: "m1", e: "\u{1F44D}", g: gid)))
        await store.store([incoming], ctx: ctx())
        let row = try XCTUnwrap(try store.listMessages(peer: gid).first { $0.id == "m1" })
        XCTAssertEqual(row.reacts?[cara.pub], "\u{1F44D}")
    }

    /// A reaction of someone who is not in the group does not count.
    func testAReactionOfSomeoneElseIsDropped() async throws {
        let store = try Store(path: ":memory:")
        try store.save(groupRow(state()))
        await store.store([message("m1", "hola", from: cara.pub)], ctx: ctx())
        let incoming = Incoming(id: "r1", from: xena.pub, ts: now - 1000, at: now - 999,
                                payload: .react(.init(id: "m1", e: "\u{1F44D}", g: gid)))
        await store.store([incoming], ctx: ctx())
        let row = try XCTUnwrap(try store.listMessages(peer: gid).first { $0.id == "m1" })
        XCTAssertNil(row.reacts)
    }

    // ---------- the receipts ----------

    /// A receipt of a member says what happened with that member's copy of a
    /// message of mine.
    func testAReceiptOfAMemberMovesThatCopy() async throws {
        let store = try Store(path: ":memory:")
        try store.save(groupRow(state()))
        // A message of mine in the group, with its two copies waiting.
        var mine = Message(peer: gid, id: "m2", out: true, ts: now - 1000, status: .sending,
                           type: "text", kind: .text, text: "hola")
        mine.mem = GroupBatch.pending(try XCTUnwrap(store.contact(pub: gid)?.group), me: beto.pub)
        try store.save(mine)

        let incoming = Incoming(id: "k1", from: cara.pub, ts: now - 1000, at: now - 999,
                                payload: .receipt(.init(kind: .delivered, ids: ["m2"], g: gid)))
        await store.store([incoming], ctx: ctx())
        let row = try XCTUnwrap(try store.listMessages(peer: gid).first { $0.id == "m2" })
        XCTAssertEqual(row.mem?[cara.pub]?.d != nil, true)
        // The other copy is still waiting, so the message is out but not read.
        XCTAssertEqual(row.status, .sent)
    }
}