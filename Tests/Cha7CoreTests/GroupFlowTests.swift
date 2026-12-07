// The group's state machine: the signed state and the verdict on a new one,
// the lines the chat shows about the group, and the @mentions.
//
// The port of the web client's `scripts/groups-test.ts` (the parts that are
// pure: the signed state, the verdict, the lines and the mentions) and of the
// group half of `shared/src/groups.ts`. Every case has a name that says
// what it is about, the way the web's test has them.

import XCTest
@testable import Cha7Core

final class GroupFlowTests: XCTestCase {
    // ---------- people with real keys ----------

    /// One person's account: a seed, the key it makes, and the power to sign.
    private struct Person {
        let seed: Data
        let identity: Identity
        var pub: String { identity.publicKeyB64 }

        init(_ byte: UInt8) throws {
            self.seed = Data(repeating: byte, count: 32)
            self.identity = try Identity(seed: seed)
        }

        /// A state of this person's group, signed by them.
        func sign(_ id: String, name: String, members: [String], owner: String, ver: Int) -> GroupState {
            GroupFlow.sign(GroupState(id: id, name: name, members: members, owner: owner, ver: ver, sig: ""), by: identity)
        }
    }

    private let ann = try! Person(0xA1)   // the owner
    private let beto = try! Person(0xB2)  // me, in most checks
    private let cara = try! Person(0xC3)
    private let dan = try! Person(0xD4)
    private let xena = try! Person(0xE5) // not in the group

    private let gid = "AAAAAAAAAAAAAAAAAAAAAA" // 22 characters, like a group id

    private func v1() -> GroupState {
        ann.sign(gid, name: "Trip", members: [ann.pub, beto.pub, cara.pub], owner: ann.pub, ver: 1)
    }

    /// What this device holds of a group.
    private func held(_ s: GroupState, out: Bool = false) -> GroupHeld {
        GroupHeld(owner: s.owner, ver: s.ver, members: s.members, out: out ? true : nil)
    }

    /// The judge's answer, as the web test reads it.
    private func judge(_ next: GroupState, have: GroupHeld? = nil, via: GroupState? = nil,
                       me: String? = nil, from: String? = nil) -> GroupVerdict {
        GroupFlow.judgeGroupState(have: have, next: next, via: via, me: me ?? beto.pub, from: from ?? ann.pub)
    }

    /// The names of the people in the test, for the lines' text.
    private func nameOf(_ pub: String) -> String {
        [ann.pub: "Ann", beto.pub: "Bo", cara.pub: "Cy", dan.pub: "Di"][pub] ?? "?"
    }

    // ---------- the signed state ----------

    /// The signature covers every field: a name, a version, a member list or
    /// an owner changed after the signing does not verify.
    func testTheSignatureCoversEveryField() {
        let s = v1()
        XCTAssertTrue(GroupFlow.verifyGroupSignature(s, signer: ann.pub))
        var other = s; other.name = "Trap"
        XCTAssertFalse(GroupFlow.verifyGroupSignature(other, signer: ann.pub), "the name is in the signature")
        other = s; other.ver = 2
        XCTAssertFalse(GroupFlow.verifyGroupSignature(other, signer: ann.pub), "the version is in the signature")
        other = s; other.members = [ann.pub, beto.pub, cara.pub, dan.pub]
        XCTAssertFalse(GroupFlow.verifyGroupSignature(other, signer: ann.pub), "the member list is in the signature")
        other = s; other.owner = beto.pub
        XCTAssertFalse(GroupFlow.verifyGroupSignature(other, signer: ann.pub), "the owner is in the signature")
        XCTAssertFalse(GroupFlow.verifyGroupSignature(s, signer: beto.pub), "and only the owner's key signs it")
    }

    /// The bytes that are signed are the ones of the web client: the context,
    /// the id, the version, the owner, the name, the member count and the
    /// members.
    func testTheSigningBytes() {
        let s = v1()
        let bytes = GroupFlow.groupSigningBytes(s)
        XCTAssertEqual(bytes, Signing.groupBytes(id: s.id, version: s.ver, owner: s.owner, name: s.name, members: s.members))
        // The context comes first, and every part is length-prefixed.
        XCTAssertTrue(bytes.starts(with: Data([0, 0, 0, 13]) + Data("cha7-group-v1".utf8)))
    }

    /// A state that is not a state: no members, too many members, the same
    /// member twice, an owner who is no member, a version below one.
    func testTheShapeOfAState() {
        let s = v1()
        XCTAssertTrue(GroupFlow.isWellFormed(s))
        var bad = s; bad.members = []
        XCTAssertFalse(GroupFlow.isWellFormed(bad), "a group with nobody in it is not a group")
        bad = s; bad.members = (0..<11).map { _ in xena.pub }
        XCTAssertFalse(GroupFlow.isWellFormed(bad), "a group of eleven is too many")
        bad = s; bad.members = [ann.pub, beto.pub, beto.pub]
        XCTAssertFalse(GroupFlow.isWellFormed(bad), "the same member twice is not a member list")
        bad = s; bad.owner = xena.pub
        XCTAssertFalse(GroupFlow.isWellFormed(bad), "the owner has to be a member")
        bad = s; bad.ver = 0
        XCTAssertFalse(GroupFlow.isWellFormed(bad), "a version below one is no version")
        bad = s; bad.name = ""
        XCTAssertFalse(GroupFlow.isWellFormed(bad), "a group with no name is not a group")
        bad = s; bad.id = ann.pub
        XCTAssertFalse(GroupFlow.isWellFormed(bad), "a group id is 22 characters, a key is 43")
    }

    // ---------- the verdict ----------

    /// The first state of a group: from its owner, signed by them, and I am
    /// one of its members.
    func testTheFirstState() {
        XCTAssertEqual(judge(v1()), .accepted(out: false))
    }

    /// A state that did not come from the owner it names is refused.
    func testAStateFromSomeoneElse() {
        XCTAssertEqual(judge(v1(), from: cara.pub), .refused(why: .sender))
    }

    /// A state that names an owner but is signed by someone else is refused.
    func testAStateWithTheWrongSigner() {
        let forged = cara.sign(gid, name: "Trip", members: [ann.pub, beto.pub, cara.pub], owner: ann.pub, ver: 1)
        XCTAssertEqual(judge(forged), .refused(why: .signer))
    }

    /// A group I am not in cannot be put in front of me.
    func testAGroupIAmNotIn() {
        XCTAssertEqual(judge(v1(), me: xena.pub), .refused(why: .notmember))
    }

    /// A higher version signed by the owner is taken; the same or a lower one
    /// is not.
    func testTheVersionHasToRise() {
        let v2 = ann.sign(gid, name: "Trip 2", members: [ann.pub, beto.pub, cara.pub], owner: ann.pub, ver: 2)
        XCTAssertEqual(judge(v2, have: held(v1())), .accepted(out: false))
        XCTAssertEqual(judge(v1(), have: held(v2)), .refused(why: .old))
        XCTAssertEqual(judge(v2, have: held(v2)), .refused(why: .old), "the same version again is nothing new")
    }

    /// A member cannot take the group over with their own signature, and the
    /// owner's state passed on by another member is not taken either.
    func testOnlyTheOwnerChangesTheGroup() {
        let steal = cara.sign(gid, name: "Trip", members: [ann.pub, beto.pub, cara.pub], owner: cara.pub, ver: 2)
        XCTAssertNotEqual(judge(steal, have: held(v1()), from: cara.pub), .accepted(out: false),
                          "a member cannot take the group over with their own signature")
        let v2 = ann.sign(gid, name: "Trip 2", members: [ann.pub, beto.pub, cara.pub], owner: ann.pub, ver: 2)
        XCTAssertEqual(judge(v2, have: held(v1()), from: cara.pub), .refused(why: .sender))
    }

    /// A state changed after the signing does not verify.
    func testAStateChangedAfterSigning() {
        let v2 = ann.sign(gid, name: "Trip 2", members: [ann.pub, beto.pub, cara.pub], owner: ann.pub, ver: 2)
        var tampered = v2; tampered.members = [ann.pub, beto.pub]
        XCTAssertEqual(judge(tampered, have: held(v1())), .refused(why: .signer))
    }

    /// A state that no longer has me is taken, and says I am out of it.
    func testAStateThatNoLongerHasMe() {
        let kicked = ann.sign(gid, name: "Trip", members: [ann.pub, cara.pub], owner: ann.pub, ver: 2)
        XCTAssertEqual(judge(kicked, have: held(v1())), .accepted(out: true))
        XCTAssertEqual(judge(kicked), .refused(why: .notmember),
                       "but a group I never held is not one I am out of")
    }

    /// Handing the group over: the old owner signs the state that names the
    /// new one, and the new owner's next state is taken.
    func testTheHandover() {
        let v2 = ann.sign(gid, name: "Trip 2", members: [ann.pub, beto.pub, cara.pub], owner: ann.pub, ver: 2)
        let v3 = ann.sign(gid, name: "Trip 2", members: [ann.pub, beto.pub, cara.pub], owner: cara.pub, ver: 3)
        XCTAssertEqual(judge(v3, have: held(v2)), .accepted(out: false))
        let v4 = cara.sign(gid, name: "By C", members: [ann.pub, beto.pub, cara.pub], owner: cara.pub, ver: 4)
        XCTAssertEqual(judge(v4, have: held(v3), from: cara.pub), .accepted(out: false))
        // The old owner can no longer change the group.
        let stillA = ann.sign(gid, name: "Still A?", members: [ann.pub, beto.pub, cara.pub], owner: cara.pub, ver: 4)
        XCTAssertNotEqual(judge(stillA, have: held(v3)), .accepted(out: false))
    }

    /// A new owner's state without the handover is refused by a member who
    /// missed it, and taken when the handover comes along.
    func testTheHandoverHasToComeAlong() {
        let v2 = ann.sign(gid, name: "Trip 2", members: [ann.pub, beto.pub, cara.pub], owner: ann.pub, ver: 2)
        let v3 = ann.sign(gid, name: "Trip 2", members: [ann.pub, beto.pub, cara.pub], owner: cara.pub, ver: 3)
        let v4 = cara.sign(gid, name: "By C", members: [ann.pub, beto.pub, cara.pub], owner: cara.pub, ver: 4)
        XCTAssertNotEqual(judge(v4, have: held(v2), from: cara.pub), .accepted(out: false))
        XCTAssertEqual(judge(v4, have: held(v2), via: v3, from: cara.pub), .accepted(out: false))
        // A handover the old owner did not sign does not bridge.
        let fake = cara.sign(gid, name: "Trip 2", members: [ann.pub, beto.pub, cara.pub], owner: cara.pub, ver: 3)
        XCTAssertNotEqual(judge(v4, have: held(v2), via: fake, from: cara.pub), .accepted(out: false))
    }

    /// I was removed; the owner adds me again later.
    func testAddedAgainByTheOwner() {
        let out = ann.sign(gid, name: "Trip", members: [ann.pub, cara.pub], owner: ann.pub, ver: 2)
        let back = ann.sign(gid, name: "Trip", members: [ann.pub, beto.pub, cara.pub], owner: ann.pub, ver: 3)
        XCTAssertEqual(judge(back, have: held(out, out: true)), .accepted(out: false))
        // The group changed hands while I was out: its new owner (a member
        // when I left) adds me.
        let byC = cara.sign(gid, name: "Trip", members: [ann.pub, beto.pub, cara.pub], owner: cara.pub, ver: 9)
        XCTAssertEqual(judge(byC, have: held(out, out: true), from: cara.pub), .accepted(out: false))
        // A stranger cannot bring me back under their own name.
        let byX = xena.sign(gid, name: "Trip", members: [xena.pub, beto.pub], owner: xena.pub, ver: 9)
        XCTAssertNotEqual(judge(byX, have: held(out, out: true), from: xena.pub), .accepted(out: false))
    }

    /// A state that is not a state at all is refused before anything else.
    func testAMalformedState() {
        var broken = v1(); broken.members = [ann.pub, beto.pub, beto.pub]
        XCTAssertEqual(judge(broken), .refused(why: .shape))
        broken = v1(); broken.members = (0..<11).map { _ in xena.pub }
        XCTAssertEqual(judge(broken), .refused(why: .shape))
    }

    // ---------- the mentions of a message ----------

    /// Only members count as mentioned, and at most ten.
    func testTheMentionsOfAMessage() {
        let s = v1()
        XCTAssertEqual(GroupFlow.validMentions([beto.pub, xena.pub, cara.pub], members: s.members),
                       [beto.pub, cara.pub])
        XCTAssertEqual(GroupFlow.validMentions(nil, members: s.members), [])
        XCTAssertEqual(GroupFlow.validMentions([], members: s.members), [])
        XCTAssertEqual(GroupFlow.validMentions([beto.pub, beto.pub], members: s.members), [beto.pub],
                       "the same person twice is one mention")
        let eleven = (0..<11).map { i in String(repeating: "A", count: 42) + String(i) }
        XCTAssertEqual(GroupFlow.validMentions(eleven, members: eleven).count, 10,
                       "a message mentions at most ten people")
        XCTAssertEqual(GroupFlow.validMentions(eleven, members: eleven).first, eleven[0],
                       "and the first ten, in the order they were written")
    }

    // ---------- the lines about the group ----------

    /// The lines a new state adds to the chat, and what they say.
    func testTheLinesOfANewState() {
        let s = v1()
        let before = GroupBefore(name: s.name, members: s.members, owner: s.owner)
        func text(_ lines: [Groups.SysLine]) -> [String] {
            lines.map { line in Groups.sysText(line, nameOf: nameOf, me: beto.pub) }
        }

        XCTAssertEqual(text(GroupFlow.sysLines(old: nil, next: s, me: beto.pub)), ["Ann created the group"])
        XCTAssertEqual(text(GroupFlow.sysLines(old: nil, next: ann.sign(gid, name: "Trip 2", members: s.members, owner: ann.pub, ver: 2), me: beto.pub)),
                       ["Ann added you"], "joining an older group: who added me")
        XCTAssertEqual(text(GroupFlow.sysLines(old: before, next: ann.sign(gid, name: "Trip 2", members: s.members, owner: ann.pub, ver: 2), me: beto.pub)),
                       ["Ann named the group \u{201C}Trip 2\u{201D}"])
        // A member added after the group was made is asked first.
        let added = ann.sign(gid, name: "Trip", members: s.members + [dan.pub], owner: ann.pub, ver: 2)
        XCTAssertEqual(text(GroupFlow.sysLines(old: before, next: added, me: beto.pub)), ["Ann invited Di"])
        // Coming into a group I was out of is my own yes.
        XCTAssertEqual(text(GroupFlow.sysLines(old: GroupBefore(name: s.name, members: s.members, owner: s.owner, out: true),
                                                next: s, me: beto.pub)), ["You joined"])
        // A member removed.
        let removed = ann.sign(gid, name: "Trip", members: [ann.pub, beto.pub], owner: ann.pub, ver: 2)
        XCTAssertEqual(text(GroupFlow.sysLines(old: before, next: removed, me: beto.pub)), ["Ann removed Cy"])
        // Me removed.
        let meOut = ann.sign(gid, name: "Trip", members: [ann.pub, cara.pub], owner: ann.pub, ver: 2)
        XCTAssertEqual(text(GroupFlow.sysLines(old: before, next: meOut, me: beto.pub)), ["You were removed"])
        // Someone who left is not "removed" again.
        let gone = GroupBefore(name: s.name, members: s.members, owner: s.owner, gone: [cara.pub])
        XCTAssertEqual(GroupFlow.sysLines(old: gone, next: removed, me: beto.pub), [])
        // A new owner.
        let handed = ann.sign(gid, name: "Trip", members: s.members, owner: cara.pub, ver: 2)
        XCTAssertEqual(text(GroupFlow.sysLines(old: before, next: handed, me: beto.pub)), ["Cy is now the owner"])
        XCTAssertEqual(text(GroupFlow.sysLines(old: before, next: ann.sign(gid, name: "Trip", members: s.members, owner: beto.pub, ver: 2), me: beto.pub)),
                       ["You are now the owner"])
    }

    /// The text of a line says who did it, and "You" when it was me.
    func testTheTextOfALine() {
        XCTAssertEqual(Groups.sysText(.join(who: cara.pub), nameOf: nameOf, me: beto.pub), "Cy joined")
        XCTAssertEqual(Groups.sysText(.invite(who: beto.pub, by: ann.pub), nameOf: nameOf, me: beto.pub), "Ann invited you")
        XCTAssertEqual(Groups.sysText(.leave(who: cara.pub), nameOf: nameOf, me: beto.pub), "Cy left")
        XCTAssertEqual(Groups.sysText(.leave(who: beto.pub), nameOf: nameOf, me: beto.pub), "You left")
        XCTAssertEqual(Groups.sysText(.create(by: ann.pub), nameOf: nameOf, me: beto.pub), "Ann created the group")
    }

    /// A line whose text names a member nobody knows a name for falls back to
    /// the short key, so two members are never confused.
    func testTheTextOfALineWithoutAName() {
        let unknown = "ZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ"
        XCTAssertEqual(Groups.sysText(.join(who: unknown), nameOf: { pub in Groups.shortKey(pub) }, me: beto.pub),
                       "\(Groups.shortKey(unknown)) joined")
    }

    /// A line's row id is a message id, the same on every device.
    func testTheRowOfALine() {
        let row = GroupFlow.sysRow(gid: gid, ver: 3, tag: "0", line: .join(who: cara.pub), ts: 1000)
        XCTAssertEqual(row.peer, gid)
        XCTAssertEqual(row.id, Groups.sysId(ver: 3, tag: "0"))
        XCTAssertEqual(row.id.count, 22, "a row id is 22 characters, like a message id")
        XCTAssertEqual(row.sys, .join(who: cara.pub))
        XCTAssertFalse(row.isBubble, "a line about the group is not a bubble")
        XCTAssertEqual(row.id, GroupFlow.sysRow(gid: gid, ver: 3, tag: "0", line: .join(who: cara.pub), ts: 2000).id,
                       "the same state gives the same row")
        XCTAssertNotEqual(row.id, GroupFlow.sysRow(gid: gid, ver: 4, tag: "0", line: .join(who: cara.pub), ts: 1000).id)
        XCTAssertNotEqual(row.id, GroupFlow.sysRow(gid: gid, ver: 3, tag: "1", line: .join(who: cara.pub), ts: 1000).id)
        XCTAssertEqual(Groups.joinTag(cara.pub), "J\(String(cara.pub.prefix(11)))")
    }

    // ---------- the state machine ----------

    /// A group's row: the chat's row and the group's own state.
    private func chat(_ group: GroupInfo, name: String = "Trip") -> GroupChat {
        GroupChat(contact: Contact(pub: group.id, name: name, status: .accepted, added: 0), group: group)
    }

    private func group(_ members: [String], owner: String, ver: Int, pending: [String]? = nil) -> GroupInfo {
        GroupInfo(id: gid, name: "Trip", members: members, owner: owner, ver: ver, sig: "s", pending: pending)
    }

    /// The first state makes the chat and says who made the group.
    func testTakingTheFirstState() {
        let s = v1()
        let update = GroupFlow.applyState(nil, next: s, me: beto.pub, now: 1000, out: false)
        XCTAssertEqual(update.chat.group.members, s.members)
        XCTAssertEqual(update.chat.group.owner, ann.pub)
        XCTAssertEqual(update.chat.group.ver, 1)
        XCTAssertEqual(update.chat.group.sig, s.sig)
        XCTAssertEqual(update.chat.contact.name, "Trip")
        XCTAssertEqual(update.lines, [.create(by: ann.pub)])
        XCTAssertEqual(update.chat.contact.lastText, "Group created")
    }

    /// A state that adds someone asks them first: they are pending until they
    /// say yes. The owner tells who has not answered yet.
    func testWhoIsPending() {
        let s = v1()
        let update = GroupFlow.applyState(nil, next: s, me: beto.pub, now: 1000, out: false,
                                          pending: [cara.pub])
        XCTAssertEqual(update.chat.group.pending, [cara.pub],
                       "the owner is in, I am in, and she has not said yes yet")
        XCTAssertNil(update.chat.group.out)
        // A group this device already held: it knows by itself who is waiting.
        let held = GroupFlow.applyState(update.chat, next: ann.sign(gid, name: "Trip", members: s.members + [dan.pub], owner: ann.pub, ver: 2),
                                         me: beto.pub, now: 2000, out: false)
        XCTAssertEqual(held.chat.group.pending, [cara.pub, dan.pub],
                       "she was waiting, and he was added and is asked first")
    }

    /// A member who said yes is no longer pending, and the row says so.
    func testAMemberJoins() {
        let s = v1()
        let update = GroupFlow.applyState(nil, next: s, me: beto.pub, now: 1000, out: false, pending: [cara.pub])
        let joined = GroupFlow.memberJoined(update.chat, who: cara.pub)
        XCTAssertNil(joined.group.pending, "she is in the group now")
        XCTAssertEqual(GroupFlow.memberJoined(joined, who: cara.pub), joined,
                       "a second yes changes nothing")
        XCTAssertEqual(GroupFlow.memberJoined(update.chat, who: dan.pub), update.chat,
                       "someone who was not waiting stays as they were")
    }

    /// A "yes" from someone the list does not name yet is kept, so the state
    /// that adds them finds it.
    func testAnEarlyJoin() {
        let s = v1()
        let update = GroupFlow.applyState(nil, next: s, me: beto.pub, now: 1000, out: false)
        let early = GroupFlow.earlyJoin(update.chat, who: dan.pub)
        XCTAssertEqual(early.early, [dan.pub])
        XCTAssertEqual(GroupFlow.earlyJoin(early, who: dan.pub), early, "the same yes changes nothing")
    }

    /// The state a group's row holds, as it was signed.
    func testTheStateOfARow() {
        let s = v1()
        let update = GroupFlow.applyState(nil, next: s, me: beto.pub, now: 1000, out: false)
        let held = GroupFlow.stateOf(update.chat)
        XCTAssertEqual(held.id, gid)
        XCTAssertEqual(held.name, "Trip")
        XCTAssertEqual(held.members, s.members)
        XCTAssertEqual(held.owner, ann.pub)
        XCTAssertEqual(held.ver, 1)
        XCTAssertEqual(held.sig, s.sig)
    }

    /// My "yes" to a waiting invitation: the state is taken as if it had just
    /// arrived, and the chat says "You joined".
    func testAcceptingAnInvitation() {
        let s = v1()
        let update = GroupFlow.applyState(nil, next: s, me: beto.pub, now: 1000, out: false)
        var invited = update.chat
        invited.invite = GroupInvite(state: s, by: ann.pub, at: 900)
        invited.group.out = "invited"
        let accepted = GroupFlow.acceptInvite(invited, me: beto.pub, now: 1000)
        XCTAssertNotNil(accepted)
        XCTAssertEqual(accepted?.chat.group.out, nil, "I am in the group now")
        XCTAssertEqual(accepted?.lines, [.join(who: beto.pub)])
        XCTAssertNil(accepted?.chat.invite, "the invitation is answered")
        // Nothing to accept without an invitation.
        XCTAssertNil(GroupFlow.acceptInvite(update.chat, me: beto.pub, now: 1000))
    }

    /// A state I am not in makes the chat read-only, and the row says I left.
    func testAStateWithoutMe() {
        let s = v1()
        let update = GroupFlow.applyState(nil, next: s, me: beto.pub, now: 1000, out: false)
        let kicked = ann.sign(gid, name: "Trip", members: [ann.pub, cara.pub], owner: ann.pub, ver: 2)
        let out = GroupFlow.applyState(update.chat, next: kicked, me: beto.pub, now: 2000, out: true)
        XCTAssertEqual(out.chat.group.out, "removed")
        XCTAssertEqual(out.lines, [.remove(who: beto.pub, by: ann.pub)])
    }

    /// The names the members gave themselves are kept, and the owner's fill
    /// the gaps.
    func testTheNamesOfTheMembers() {
        let s = v1()
        let update = GroupFlow.applyState(nil, next: s, me: beto.pub, now: 1000, out: false,
                                          names: [(key: cara.pub, value: "Cyrus")])
        XCTAssertEqual(update.chat.group.names?.first(where: { $0.key == cara.pub })?.value, "Cyrus")
    }

    // ---------- @mentions ----------

    /// An "@" opens the mention list; an "@" inside a word does not.
    func testTheMentionQuery() {
        XCTAssertEqual(GroupFlow.mentionQuery("@", caret: 1)?.q, "")
        XCTAssertEqual(GroupFlow.mentionQuery("@an", caret: 3)?.q, "an")
        XCTAssertEqual(GroupFlow.mentionQuery("hi @a", caret: 5)?.start, 3)
        XCTAssertNil(GroupFlow.mentionQuery("me@site", caret: 7), "the \"@\" of an e-mail address is not a mention")
        XCTAssertNil(GroupFlow.mentionQuery("@ann\nmore", caret: 9), "a line break ends it")
        XCTAssertEqual(GroupFlow.mentionQuery("@ann and more", caret: 4)?.q, "ann", "only up to the cursor counts")
        XCTAssertNil(GroupFlow.mentionQuery("@" + String(repeating: "y", count: 33), caret: 34),
                       "what was typed after the \"@\" is at most 32 characters")
    }

    /// Picking a member writes "@Name " and puts the cursor behind it.
    func testInsertingAMention() {
        let r = GroupFlow.insertMention("hi @an there", start: 3, caret: 6, name: "Ann Lee")
        XCTAssertEqual(r.text, "hi @Ann Lee  there")
        XCTAssertEqual(r.caret, 12)
    }

    /// The offsets are UTF-16, as they are in the web client and in the
    /// system's text ranges: an emoji before the "@" counts as two.
    func testTheMentionOffsetsAreUTF16() {
        let text = "\u{1F600} @an"
        let q = GroupFlow.mentionQuery(text, caret: text.utf16.count)
        XCTAssertEqual(q?.start, 3, "the emoji takes two code units, so the \"@\" is at three")
        XCTAssertEqual(q?.q, "an")
        // A caret inside the emoji does not cut it in half.
        let half = GroupFlow.mentionQuery(text, caret: 1)
        XCTAssertNil(half)
    }

    /// The members whose name fits what was typed, the ones that start with
    /// it first.
    func testTheMentionMatches() {
        let members = [MentionCandidate(pub: "a", name: "Ann"),
                       MentionCandidate(pub: "j", name: "Joanna"),
                       MentionCandidate(pub: "b", name: "Bo")]
        XCTAssertEqual(GroupFlow.mentionMatches(members, q: "an").map(\.pub), ["a", "j"])
        XCTAssertEqual(GroupFlow.mentionMatches(members, q: "").count, 3)
        XCTAssertEqual(GroupFlow.mentionMatches(members, q: "o").map(\.pub), ["j", "b"])
    }
}
