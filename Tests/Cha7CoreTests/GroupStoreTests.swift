// The group columns of the storage: what a group chat's row holds and what a
// message of mine in a group holds.
//
// A group chat is stored like any other chat: a row in `contacts` whose `pub`
// is the group's id, and message rows whose `peer` is that id. What is new is
// what those rows carry: the group itself (its members, its owner, its
// version), and the per-member state of a message of mine.
//
// These tests pin the round trip: what goes in comes out the same, and a chat
// that is not a group says so (nil, not an empty group).

import XCTest
@testable import Cha7Core

final class GroupStoreTests: XCTestCase {
    /// A store in memory: the file's contents are not the subject here.
    private func store() throws -> Store {
        try Store(path: ":memory:")
    }

    /// The group's id: 22 characters, like a message id (not a key).
    private let gid = "aaaaaaaaaaaaaaaaaaaaaa"
    /// A member's key.
    private let alice = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    private let bob = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"

    /// A group with the two members and an owner.
    private func group() -> GroupInfo {
        GroupInfo(id: gid, name: "Familia", members: [alice, bob], owner: alice,
                  ver: 3, sig: "sig")
    }

    // ---------- the chat's row ----------

    /// A group chat's row keeps the group, and gives it back as it was.
    func testTheGroupComesBackAsItWent() throws {
        let db = try store()
        var c = Contact(pub: gid, name: "Familia", status: .accepted, added: 100)
        c.group = group()
        try db.save(c)

        let back = try XCTUnwrap(db.contact(pub: gid))
        XCTAssertEqual(back.group, group())
        XCTAssertEqual(back.group?.members, [alice, bob])
        XCTAssertEqual(back.group?.owner, alice)
        XCTAssertEqual(back.group?.ver, 3)
    }

    /// The names the members gave themselves keep their order: they are what
    /// an @mention inserts.
    func testTheNamesKeepTheirOrder() throws {
        let db = try store()
        var g = group()
        g.names = [(key: bob, value: "Bob"), (key: alice, value: "Alice")]
        var c = Contact(pub: gid, name: "Familia", status: .accepted, added: 100)
        c.group = g
        try db.save(c)

        let back = try XCTUnwrap(db.contact(pub: gid))
        XCTAssertEqual(back.group?.names?.map { $0.key }, [bob, alice])
        XCTAssertEqual(back.group?.names?.map { $0.value }, ["Bob", "Alice"])
    }

    /// A chat that is not a group says so: nothing, not an empty group.
    func testAChatThatIsNotAGroupHasNoGroup() throws {
        let db = try store()
        try db.save(Contact(pub: alice, name: "Alice", status: .accepted, added: 100))
        XCTAssertNil(try db.contact(pub: alice)?.group)
    }

    /// A group's row keeps its group when the chat list saves the row again
    /// without it: a chat that is a group does not stop being one because a
    /// screen wrote its name.
    func testSavingTheRowAgainKeepsTheGroup() throws {
        let db = try store()
        var c = Contact(pub: gid, name: "Familia", status: .accepted, added: 100)
        c.group = group()
        try db.save(c)

        var again = try XCTUnwrap(db.contact(pub: gid))
        again.name = "Familia (2)"
        again.group = nil
        try db.save(again)

        XCTAssertEqual(try db.contact(pub: gid)?.group, group())
        XCTAssertEqual(try db.contact(pub: gid)?.name, "Familia (2)")
    }

    /// The unread rows of a group say who wrote them: a read receipt of a
    /// group goes to whoever wrote the message (the web's `readAll`), so the
    /// author has to be known before the rows are marked seen.
    func testTheUnreadRowsSayWhoWroteThem() throws {
        let db = try store()
        var c = Contact(pub: gid, name: "Familia", status: .accepted, added: 100)
        c.group = group()
        try db.save(c)
        try db.save(Message(peer: gid, id: "m1", out: false, sender: alice, ts: 10,
                          status: .received, type: "text", kind: .text, text: "hola"))
        try db.save(Message(peer: gid, id: "m2", out: false, sender: bob, ts: 20,
                          status: .received, type: "text", kind: .text, text: "que tal"))
        try db.save(Message(peer: gid, id: "m3", out: true, ts: 30,
                          status: .sent, type: "text", kind: .text, text: "yo"))

        let rows = try db.unreadRows(peer: gid)
        XCTAssertEqual(rows.map { $0.id }, ["m1", "m2"])
        XCTAssertEqual(rows.map { $0.sender }, [alice, bob])

        // And once they are seen there is nobody left to tell.
        XCTAssertEqual(try db.markRead(peer: gid), ["m1", "m2"])
        XCTAssertEqual(try db.unreadRows(peer: gid).count, 0)
    }

    // ---------- the message's row ----------

    /// A message of mine in a group keeps how far it got with each member.
    func testTheMemberStatesComeBackAsTheyWent() throws {
        let db = try store()
        var m = Message(peer: gid, id: "m1", out: true, ts: 500, status: .sent)
        m.mem = [alice: MemberState(st: "sent", d: 600, r: 700),
                 bob: MemberState(st: "sent")]
        try db.save(m)

        let back = try XCTUnwrap(db.message(peer: gid, id: "m1"))
        XCTAssertEqual(back.mem?[alice]?.st, "sent")
        XCTAssertEqual(back.mem?[alice]?.d, 600)
        XCTAssertEqual(back.mem?[alice]?.r, 700)
        XCTAssertEqual(back.mem?[bob]?.st, "sent")
        XCTAssertNil(back.mem?[bob]?.r)
    }

    /// The line about the group itself is a row like any other: it has a type,
    /// a text and nothing else.
    func testTheSystemLineComesBackAsItWent() throws {
        let db = try store()
        var m = Message(peer: gid, id: "sys1", out: false, ts: 500, status: .received)
        m.sys = .join(who: alice)
        try db.save(m)

        let back = try XCTUnwrap(db.message(peer: gid, id: "sys1"))
        XCTAssertEqual(back.sys, .join(who: alice))
    }

    /// The other members' reactions and the members a message mentions.
    func testTheReactionsAndTheMentionsComeBack() throws {
        let db = try store()
        var m = Message(peer: gid, id: "m2", out: true, ts: 500, status: .sent)
        m.reacts = [bob: "\u{1F44D}"]
        m.mentions = [alice, bob]
        try db.save(m)

        let back = try XCTUnwrap(db.message(peer: gid, id: "m2"))
        XCTAssertEqual(back.reacts?[bob], "\u{1F44D}")
        XCTAssertEqual(back.mentions, [alice, bob])
    }

    /// A message of a 1:1 chat has none of that: nil, not empty.
    func testAOneToOneMessageHasNoneOfIt() throws {
        let db = try store()
        try db.save(Message(peer: alice, id: "m3", out: true, ts: 500, status: .sent))

        let back = try XCTUnwrap(db.message(peer: alice, id: "m3"))
        XCTAssertNil(back.mem)
        XCTAssertNil(back.reacts)
        XCTAssertNil(back.sys)
        XCTAssertNil(back.mentions)
    }

    /// The group's messages are the chat's messages: they come out of the same
    /// list, in the same order, as the ones of a 1:1.
    func testTheGroupsMessagesComeOutOfTheList() throws {
        let db = try store()
        try db.save(Message(peer: gid, id: "a", out: true, ts: 100, status: .sent))
        try db.save(Message(peer: gid, id: "b", out: false, ts: 200, status: .received))
        try db.save(Message(peer: alice, id: "c", out: true, ts: 300, status: .sent))

        // The oldest first, like the list of any other chat.
        let group = try db.listMessages(peer: gid)
        XCTAssertEqual(group.map { $0.id }, ["a", "b"])
        XCTAssertEqual(try db.messageCount(peer: gid), 2)
    }
}