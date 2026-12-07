// Making a group: the rule that says when it can be made, the state that is
// signed for it, and the chat that appears when it is.
//
// The web's side is `NewGroup.svelte` (the screen and its reasons) and
// `createGroup` in `chats.svelte.ts` (the state, the line and the timer).

import XCTest
@testable import Cha7Core

final class GroupCreateTests: XCTestCase {
    /// One person's account: a seed, the key it makes, and the power to sign.
    private struct Person {
        let identity: Identity
        var pub: String { identity.publicKeyB64 }
        init(_ byte: UInt8) throws {
            self.identity = try Identity(seed: Data(repeating: byte, count: 32))
        }
    }

    private let ann = try! Person(0xA1)   // the one who makes the group
    private let beto = try! Person(0xB2)  // a member
    private let cara = try! Person(0xC3)  // another member

    // ---------- the rule ----------

    /// Two contacts and a name: the group can be made.
    func testTheGroupCanBeMade() {
        XCTAssertNil(GroupFlow.createProblem(name: "Familia", picked: 2, pool: 3, maxGroup: 3))
    }

    /// One contact is not enough: a group needs three people.
    func testNotEnoughContacts() {
        XCTAssertEqual(GroupFlow.createProblem(name: "Familia", picked: 1, pool: 3, maxGroup: 3),
                       "Pick at least 2 contacts: a group needs 3 people.")
    }

    /// Fewer than two contacts to choose from: the web's own sentence.
    func testNoContactsToChooseFrom() {
        XCTAssertEqual(GroupFlow.createProblem(name: "Familia", picked: 0, pool: 1, maxGroup: 3),
                       "A group needs at least 3 people: add two contacts first.")
    }

    /// More people than the admin allows here.
    func testTheAdminLimit() {
        XCTAssertEqual(GroupFlow.createProblem(name: "Familia", picked: 3, pool: 4, maxGroup: 3),
                       "At most 3 people in a group here (you and 2 contacts).")
    }

    /// A name that is not a name.
    func testTheName() {
        XCTAssertEqual(GroupFlow.createProblem(name: "   ", picked: 2, pool: 3, maxGroup: 3),
                       "Give the group a name.")
    }

    /// The name is checked last: a group with too few people says that first,
    /// the way the web's screen does.
    func testTheFirstReasonIsTheFirst() {
        XCTAssertEqual(GroupFlow.createProblem(name: "", picked: 0, pool: 0, maxGroup: 3),
                       "A group needs at least 3 people: add two contacts first.")
    }

    // ---------- the state ----------

    /// The id of a group is twenty-two characters, like a message id and not
    /// like a contact's key.
    func testTheGroupsId() {
        let id = GroupFlow.newGroupId()
        XCTAssertEqual(id.count, 22)
        XCTAssertTrue(FieldPattern.isMsgId(id))
        XCTAssertNotEqual(id, GroupFlow.newGroupId(), "every group has its own id")
    }

    /// The state of a new group is version one, signed by its owner, and it
    /// verifies with the owner's key and with nobody else's.
    func testTheStateIsSigned() {
        let state = GroupFlow.newGroup(id: GroupFlow.newGroupId(), name: "Familia",
                                       members: [ann.pub, beto.pub, cara.pub],
                                       owner: ann.pub, identity: ann.identity)
        XCTAssertEqual(state.ver, 1)
        XCTAssertEqual(state.owner, ann.pub)
        XCTAssertTrue(GroupFlow.isWellFormed(state))
        XCTAssertTrue(GroupFlow.verifyGroupSignature(state, signer: ann.pub))
        XCTAssertFalse(GroupFlow.verifyGroupSignature(state, signer: beto.pub))
    }

    /// The three people are the app's rule, not the shape of a state: a
    /// state of two is well formed (the web's `parseGroupState` takes one
    /// member), and it is the screen that refuses to make it.
    func testTheThreePeopleAreTheAppsRule() {
        let state = GroupFlow.newGroup(id: GroupFlow.newGroupId(), name: "Familia",
                                       members: [ann.pub, beto.pub], owner: ann.pub,
                                       identity: ann.identity)
        XCTAssertTrue(GroupFlow.isWellFormed(state))
        XCTAssertNotNil(GroupFlow.createProblem(name: "Familia", picked: 1, pool: 3, maxGroup: 3),
                        "one contact is not a group")
    }

    // ---------- the chat that appears ----------

    /// The chat of a group that was just made: the row carries the group,
    /// and the chat says who made it.
    func testTheChatOfANewGroup() {
        let state = GroupFlow.newGroup(id: GroupFlow.newGroupId(), name: "Familia",
                                       members: [ann.pub, beto.pub, cara.pub],
                                       owner: ann.pub, identity: ann.identity)
        let update = GroupFlow.applyState(nil, next: state, me: ann.pub, now: 1000, out: false)
        XCTAssertEqual(update.chat.contact.pub, state.id)
        XCTAssertEqual(update.chat.contact.name, "Familia")
        XCTAssertEqual(update.chat.contact.group?.members.count, 3)
        XCTAssertEqual(update.chat.contact.group?.owner, ann.pub)
        XCTAssertEqual(update.lines, [.create(by: ann.pub)])
        XCTAssertEqual(Groups.sysText(update.lines[0], nameOf: { _ in "Ann" }, me: ann.pub),
                       "You created the group")
    }

    /// A member who was there from the start is in the group right away:
    /// nobody is waiting for an answer that was never asked.
    func testNobodyIsPending() {
        let state = GroupFlow.newGroup(id: GroupFlow.newGroupId(), name: "Familia",
                                       members: [ann.pub, beto.pub, cara.pub],
                                       owner: ann.pub, identity: ann.identity)
        let update = GroupFlow.applyState(nil, next: state, me: ann.pub, now: 1000, out: false)
        XCTAssertNil(update.chat.contact.group?.pending)
        XCTAssertEqual(Groups.activeMembers(update.chat.contact.group!).count, 3)
    }
}
