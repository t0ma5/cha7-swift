// The groups' pure rules: who is in a group, what a message of mine did with
// each member, and the lines the chat shows about the group itself.
//
// The port of the web client's `groups.ts` (the pure half) — and the same
// words, because the lines are what a person reads.

import XCTest
@testable import Cha7Core

final class GroupsTests: XCTestCase {
    private let ann = String(repeating: "A", count: 43)
    private let beto = String(repeating: "B", count: 43)
    private let cara = String(repeating: "C", count: 43)

    /// A group of three, with one who has not said yes yet.
    private func group() -> GroupInfo {
        GroupInfo(id: String(repeating: "g", count: 22), name: "Los cuatro", members: [ann, beto, cara],
                  owner: ann, ver: 2, sig: "s",
                  pending: [cara],
                  names: [(key: beto, value: "Beto")])
    }

    /// Everyone on the list: the signed list minus those who said they left.
    func testTheMembers() {
        var g = group()
        XCTAssertEqual(Groups.listedMembers(g), [ann, beto, cara])
        XCTAssertEqual(Groups.activeMembers(g), [ann, beto], "the one who has not said yes is not in it yet")
        XCTAssertEqual(Groups.otherMembers(g, me: ann), [beto])

        g.gone = [beto]
        XCTAssertEqual(Groups.listedMembers(g), [ann, cara], "the one who left is off the list")
        XCTAssertEqual(Groups.activeMembers(g), [ann])
    }

    /// A group's id is 22 characters, like a message id; a contact's key is 43.
    func testTheGroupId() {
        XCTAssertTrue(Groups.isGroupId(String(repeating: "g", count: 22)))
        XCTAssertFalse(Groups.isGroupId(ann))
        XCTAssertFalse(Groups.isGroupId(nil))
    }

    /// The status of a message of mine, from what is known per member: one
    /// copy that left is enough for `sent`, and a copy that still waits holds
    /// the ticks there.
    func testTheStatusOfAMessageOfMine() {
        var mem: [String: MemberState] = [:]
        XCTAssertEqual(Groups.groupStatus(mem), "sent", "nothing is known: the message is out")
        mem[ann] = MemberState(st: "sending")
        XCTAssertEqual(Groups.groupStatus(mem), "sending", "no copy has left yet")
        mem[beto] = MemberState(st: "sent", d: 10)
        XCTAssertEqual(Groups.groupStatus(mem), "sent", "one copy has left")
        mem[ann] = MemberState(st: "sent", d: 10)
        mem[beto] = MemberState(st: "sent", d: 10)
        XCTAssertEqual(Groups.groupStatus(mem), "delivered")
        mem[ann] = MemberState(st: "sent", d: 10, r: 20)
        mem[beto] = MemberState(st: "sent", d: 10, r: 20)
        XCTAssertEqual(Groups.groupStatus(mem), "read")
        // A copy that could not go at all: nobody got it.
        let failed = [ann: MemberState(st: "failed"), beto: MemberState(st: "failed")]
        XCTAssertEqual(Groups.groupStatus(failed), "failed")
    }

    /// The tally: how many members got it, how many read it.
    func testTheTally() {
        let mem = [ann: MemberState(st: "sent", d: 1, r: 2),
                   beto: MemberState(st: "sent", d: 1),
                   cara: MemberState(st: "sending")]
        XCTAssertEqual(Groups.groupTally(mem, showRead: true), "Delivered 2/3 · Read 1/3")
        XCTAssertEqual(Groups.groupTally(mem, showRead: false), "Delivered 2/3")
        XCTAssertEqual(Groups.unreached(mem), [])
        XCTAssertEqual(Groups.waitingFor(mem), [cara])
    }

    /// The members who left are not counted: their receipts are dropped, so
    /// they would hold the ticks back for ever.
    func testTheMembersWhoLeftAreNotCounted() {
        var g = group()
        g.pending = nil
        let mem = [ann: MemberState(st: "sent", d: 1),
                   beto: MemberState(st: "sent", d: 1),
                   cara: MemberState(st: "sent", d: 1)]
        XCTAssertEqual(Groups.countedMem(mem, g).count, 3)
        g.gone = [cara]
        XCTAssertEqual(Set(Groups.countedMem(mem, g).keys), [ann, beto])
    }

    /// A member's name: mine for them if they are a contact, else the name
    /// they gave themselves, else a short key.
    func testTheMemberNames() {
        let g = group()
        XCTAssertEqual(Groups.memberName(pub: beto, alias: "B", name: "Roberto", group: g), "B")
        XCTAssertEqual(Groups.memberName(pub: beto, alias: nil, name: "Roberto", group: g), "Roberto")
        XCTAssertEqual(Groups.memberName(pub: beto, alias: nil, name: nil, group: g), "Beto", "the name the group knows")
        XCTAssertEqual(Groups.memberName(pub: cara, alias: nil, name: nil, group: g),
                       Groups.shortKey(cara), "nobody knows this one")
        XCTAssertEqual(Groups.shortKey(ann), "AAAAAA…AAAA")
    }

    /// The colour of a member is the same on every device: it comes from the
    /// key and nothing else.
    func testTheMemberColour() {
        XCTAssertEqual(Groups.memberColour(ann), Groups.memberColour(ann))
        XCTAssertLessThan(Groups.memberColour(ann), Groups.memberColours)
        XCTAssertNotEqual(Groups.memberColour(ann), Groups.memberColour(beto))
    }

    /// The lines about the group itself, in the web client's words.
    func testTheLinesAboutTheGroup() {
        let nameOf: (String) -> String = { [beto, cara] p in p == beto ? "Beto" : (p == cara ? "Cara" : "Ann") }
        XCTAssertEqual(Groups.sysText(.create(by: ann), nameOf: nameOf, me: cara), "Ann created the group")
        XCTAssertEqual(Groups.sysText(.add(who: cara, by: ann), nameOf: nameOf, me: cara), "Ann added you")
        XCTAssertEqual(Groups.sysText(.add(who: beto, by: ann), nameOf: nameOf, me: cara), "Ann added Beto")
        XCTAssertEqual(Groups.sysText(.invite(who: cara, by: ann), nameOf: nameOf, me: cara), "Ann invited you")
        XCTAssertEqual(Groups.sysText(.join(who: cara), nameOf: nameOf, me: cara), "You joined")
        XCTAssertEqual(Groups.sysText(.join(who: beto), nameOf: nameOf, me: cara), "Beto joined")
        XCTAssertEqual(Groups.sysText(.remove(who: cara, by: ann), nameOf: nameOf, me: cara), "You were removed")
        XCTAssertEqual(Groups.sysText(.remove(who: beto, by: ann), nameOf: nameOf, me: cara), "Ann removed Beto")
        XCTAssertEqual(Groups.sysText(.leave(who: cara), nameOf: nameOf, me: cara), "You left")
        XCTAssertEqual(Groups.sysText(.leave(who: beto), nameOf: nameOf, me: cara), "Beto left")
        XCTAssertEqual(Groups.sysText(.rename(name: "Los cuatro", by: ann), nameOf: nameOf, me: cara),
                       "Ann named the group “Los cuatro”")
        XCTAssertEqual(Groups.sysText(.owner(who: cara), nameOf: nameOf, me: cara), "You are now the owner")
        XCTAssertEqual(Groups.sysText(.owner(who: beto), nameOf: nameOf, me: cara), "Beto is now the owner")
        // The two lines a 1:1 chat also has: the timer and the pinned message.
        XCTAssertEqual(Groups.sysText(.timer(by: ann, ttl: 3600), nameOf: nameOf, me: cara),
                       "Ann set disappearing messages to 1 hour")
        XCTAssertEqual(Groups.sysText(.timer(by: ann, ttl: nil), nameOf: nameOf, me: cara),
                       "Ann turned off disappearing messages")
        XCTAssertEqual(Groups.sysText(.timer(by: cara, ttl: 3600), nameOf: nameOf, me: cara),
                       "You set disappearing messages to 1 hour")
        XCTAssertEqual(Groups.sysText(.pin(by: ann), nameOf: nameOf, me: cara), "Ann pinned a message")
    }

    /// A line survives the trip to the row and back, with its own kind: the
    /// two lines of a 1:1 chat included.
    func testTheLineComesBackAsItWent() {
        let lines: [Groups.SysLine] = [
            .create(by: ann), .add(who: cara, by: ann), .invite(who: cara, by: ann),
            .join(who: cara), .remove(who: cara, by: ann), .leave(who: cara),
            .rename(name: "Los cuatro", by: ann), .owner(who: cara),
            .timer(by: ann, ttl: 3600), .timer(by: ann, ttl: nil), .pin(by: ann),
        ]
        for line in lines {
            XCTAssertEqual(Groups.SysLine.parse(line.json()), line)
        }
    }

    /// The line without names, where there are none to hand: the chat list and
    /// the notifications.
    func testTheLineWithoutNames() {
        XCTAssertEqual(Groups.sysPreview(.timer(by: ann, ttl: 3600)), "Disappearing messages on")
        XCTAssertEqual(Groups.sysPreview(.timer(by: ann, ttl: nil)), "Disappearing messages off")
        XCTAssertEqual(Groups.sysPreview(.pin(by: ann)), "Message pinned")
    }

    /// The line's id is made from the group's version and the line, so the
    /// same state taken twice gives the same rows.
    func testTheLineId() {
        let id = Groups.sysId(ver: 2, tag: "J" + String(beto.prefix(11)))
        XCTAssertEqual(id.count, 22, "every message id is 22 characters")
        XCTAssertEqual(id, Groups.sysId(ver: 2, tag: "J" + String(beto.prefix(11))), "the same state, the same row")
        XCTAssertNotEqual(id, Groups.sysId(ver: 3, tag: "J" + String(beto.prefix(11))))
    }
}
