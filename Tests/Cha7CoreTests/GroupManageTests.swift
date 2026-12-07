// Changing a group: the next version of its state, the lines it adds to the
// chat, and the handover of the ownership.
//
// The web's side is `change`, `renameGroup`, `addMembers`,
// `removeMember` and `transferGroup` in `chats.svelte.ts`, and the state
// machine of `shared/src/groups.ts`.

import XCTest
@testable import Cha7Core

final class GroupManageTests: XCTestCase {
    /// One person's account: a seed, the key it makes, and the power to sign.
    private struct Person {
        let identity: Identity
        var pub: String { identity.publicKeyB64 }
        init(_ byte: UInt8) throws {
            self.identity = try Identity(seed: Data(repeating: byte, count: 32))
        }
    }

    private let ann = try! Person(0xA1)   // the owner
    private let beto = try! Person(0xB2)  // a member
    private let cara = try! Person(0xC3)  // another member
    private let dan = try! Person(0xD4)   // one to add

    private let gid = "AAAAAAAAAAAAAAAAAAAAAA"

    /// The group as this device holds it: me (Ann) and two others.
    private func chat(ver: Int = 1) -> GroupChat {
        let state = GroupFlow.sign(GroupState(id: gid, name: "Viaje",
                                              members: [ann.pub, beto.pub, cara.pub],
                                              owner: ann.pub, ver: ver, sig: ""), by: ann.identity)
        let group = GroupInfo(id: gid, name: state.name, members: state.members,
                              owner: state.owner, ver: state.ver, sig: state.sig)
        return GroupChat(contact: Contact(pub: gid, name: "Viaje", status: .accepted, added: 0),
                         group: group)
    }

    // ---------- the next version ----------

    /// The next state is the same group, one version higher, and it is signed
    /// by its owner.
    func testTheNextVersion() {
        let next = GroupFlow.nextState(chat(), name: "Excursion", identity: ann.identity)
        XCTAssertEqual(next.ver, 2)
        XCTAssertEqual(next.name, "Excursion")
        XCTAssertEqual(next.members, [ann.pub, beto.pub, cara.pub])
        XCTAssertEqual(next.owner, ann.pub)
        XCTAssertTrue(GroupFlow.isWellFormed(next))
        XCTAssertTrue(GroupFlow.verifyGroupSignature(next, signer: ann.pub))
    }

    /// What did not change stays: the next state of a group that only gets a
    /// new member keeps the name and the owner.
    func testWhatDidNotChangeStays() {
        let next = GroupFlow.nextState(chat(), members: [ann.pub, beto.pub, cara.pub, dan.pub],
                                       identity: ann.identity)
        XCTAssertEqual(next.name, "Viaje")
        XCTAssertEqual(next.owner, ann.pub)
        XCTAssertEqual(next.members.count, 4)
    }

    /// The chat says what changed: the new name, the member that came, the
    /// one that went, and the new owner.
    func testTheLinesOfAChange() {
        let before = chat()
        // A new name and a new member.
        let renamed = GroupFlow.nextState(before, name: "Excursion",
                                          members: [ann.pub, beto.pub, cara.pub, dan.pub],
                                          identity: ann.identity)
        let update = GroupFlow.applyState(before, next: renamed, me: ann.pub, now: 1000, out: false)
        XCTAssertEqual(update.lines, [.rename(name: "Excursion", by: ann.pub),
                                      .invite(who: dan.pub, by: ann.pub)])
        // A member that goes.
        let removed = GroupFlow.nextState(before, members: [ann.pub, beto.pub], identity: ann.identity)
        let gone = GroupFlow.applyState(before, next: removed, me: ann.pub, now: 1000, out: false)
        XCTAssertEqual(gone.lines, [.remove(who: cara.pub, by: ann.pub)])
        // And a new owner.
        let handed = GroupFlow.nextState(before, owner: beto.pub, identity: ann.identity)
        let newOwner = GroupFlow.applyState(before, next: handed, me: ann.pub, now: 1000, out: false)
        XCTAssertEqual(newOwner.lines, [.owner(who: beto.pub)])
    }

    /// The state that made the owner the owner is kept with the group, so the
    /// next state can carry it along (the web's `via`).
    func testTheHandoverIsKept() {
        let before = chat()
        let handed = GroupFlow.nextState(before, owner: beto.pub, identity: ann.identity)
        let update = GroupFlow.applyState(before, next: handed, me: ann.pub, now: 1000, out: false)
        XCTAssertEqual(update.chat.contact.group?.via?.owner, beto.pub)
        XCTAssertEqual(update.chat.contact.group?.via?.ver, 2)
        // And it survives the round trip through the row's JSON.
        let again = GroupInfo.parse(update.chat.contact.group?.json())
        XCTAssertEqual(again?.via?.owner, beto.pub)
        XCTAssertEqual(again?.via?.sig, handed.sig)
    }

    /// A member who is out of the group: the chat is read-only and the state
    /// says so.
    func testTheMemberThatIsOut() {
        let before = chat()
        let withoutMe = GroupFlow.nextState(before, members: [beto.pub, cara.pub], identity: ann.identity)
        let update = GroupFlow.applyState(before, next: withoutMe, me: ann.pub, now: 1000, out: true)
        XCTAssertEqual(update.chat.contact.group?.out, "removed")
        XCTAssertEqual(update.lines, [.remove(who: ann.pub, by: ann.pub)])
    }

    /// The member that has not said yes yet is not in the group yet: the
    /// active members are the ones that said yes.
    func testTheMemberThatHasNotSaidYes() {
        var group = chat().group
        group.pending = [dan.pub]
        group.members = [ann.pub, beto.pub, cara.pub, dan.pub]
        XCTAssertEqual(Groups.activeMembers(group).count, 3)
        XCTAssertEqual(Groups.listedMembers(group).count, 4)
        XCTAssertEqual(Groups.otherMembers(group, me: ann.pub).count, 2)
    }
}
