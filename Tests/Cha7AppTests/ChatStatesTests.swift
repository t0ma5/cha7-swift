// The states of a chat that the web client says out loud: the sub-line of a
// group, the line that takes the composer's place when I am out of the group
// or the account is gone, and the empty list of a tab.
//
// The words are the web's (ChatView.svelte:92-93, :2744, :3839-3847 and
// ChatList.svelte:195), and they are pinned here so they cannot drift.
//
// Nothing here needs a network or a window: the rules are about what the
// model already knows.

import XCTest
@testable import Cha7App
@testable import Cha7Core

@MainActor
final class ChatStatesTests: XCTestCase {
    /// A group with these members, and me in it (or not).
    private func group(members: [String], out: String? = nil,
                       pending: [String]? = nil, gone: [String]? = nil) -> GroupInfo {
        GroupInfo(id: "g1", name: "Team", members: members, owner: members[0],
                  ver: 1, sig: "sig", gone: gone, out: out, pending: pending)
    }

    /// The chat of that group, as the store keeps it.
    private func chat(_ g: GroupInfo) -> Contact {
        Contact(pub: g.id, name: g.name, status: .accepted, added: 0, group: g)
    }

    // ---------- the sub-line of the header ----------

    /// A group says how many people are in it, and that it is encrypted (the
    /// web's "4 members · encrypted").
    func testTheSubtitleOfAGroupSaysHowManyMembersAreInIt() {
        let model = AppModel()
        model.chats = [chat(group(members: ["a", "b", "c"]))]
        XCTAssertEqual(model.chatSubtitle(for: "g1"), "3 members · encrypted")
    }

    /// The people who are in the group are the ones who said yes: the ones
    /// who left and the ones who have not said yes do not count.
    func testTheMembersThatCountAreTheOnesInTheGroup() {
        let model = AppModel()
        model.chats = [chat(group(members: ["a", "b", "c"], pending: ["c"]))]
        XCTAssertEqual(model.chatSubtitle(for: "g1"), "2 members · encrypted")

        model.chats = [chat(group(members: ["a", "b", "c"], gone: ["b"]))]
        XCTAssertEqual(model.chatSubtitle(for: "g1"), "2 members · encrypted")
    }

    /// A chat of two people is only "encrypted": there is no count in it.
    func testTheSubtitleOfAPersonIsEncrypted() {
        let model = AppModel()
        model.chats = [Contact(pub: "p1", name: "Ana", status: .accepted, added: 0)]
        XCTAssertEqual(model.chatSubtitle(for: "p1"), "encrypted")
    }

    /// A group I am out of says what happened to me (the web's "you left",
    /// "you were removed" and "invited").
    func testTheSubtitleSaysWhatHappenedToMeInTheGroup() {
        let model = AppModel()
        model.chats = [chat(group(members: ["a", "b", "c"], out: "left"))]
        XCTAssertEqual(model.chatSubtitle(for: "g1"), "you left")

        model.chats = [chat(group(members: ["a", "b", "c"], out: "removed"))]
        XCTAssertEqual(model.chatSubtitle(for: "g1"), "you were removed")

        model.chats = [chat(group(members: ["a", "b", "c"], out: "invited"))]
        XCTAssertEqual(model.chatSubtitle(for: "g1"), "invited")
    }

    // ---------- what takes the composer's place ----------

    /// A group I am not in has no composer: a line says why (the web's
    /// "gOutText").
    func testTheLineOfAGroupIAmOutOf() {
        let model = AppModel()
        model.chats = [chat(group(members: ["a", "b", "c"], out: "left"))]
        XCTAssertEqual(model.chatBlock(for: "g1")?.text, "You left this group.")

        model.chats = [chat(group(members: ["a", "b", "c"], out: "removed"))]
        XCTAssertEqual(model.chatBlock(for: "g1")?.text, "You were removed from this group.")

        model.chats = [chat(group(members: ["a", "b", "c"], out: "invited"))]
        XCTAssertEqual(model.chatBlock(for: "g1")?.text, "You are not in this group.")
    }

    /// A group I am in has its composer: there is no line.
    func testAGroupIAmInHasNoLine() {
        let model = AppModel()
        model.chats = [chat(group(members: ["a", "b", "c"]))]
        XCTAssertNil(model.chatBlock(for: "g1"))
    }

    /// The account is gone: nothing can be sent, and the line says so (the
    /// web's "Account removed, sorry.").
    func testTheLineOfAnAccountThatIsGone() {
        let model = AppModel()
        model.statusWord = "removed"
        XCTAssertEqual(model.chatBlock(for: "p1")?.text, "Account removed, sorry.")
        XCTAssertEqual(model.chatBlock(for: "p1")?.danger, true)
    }

    /// The server turned this device away as forgotten, without proof: the
    /// web's own sentence.
    func testTheLineOfADeviceTurnedAwayWithoutProof() {
        let model = AppModel()
        model.statusWord = "unproven"
        XCTAssertEqual(model.chatBlock(for: "p1")?.text,
                       "This device is offline: the server says it was removed from your account.")
    }

    /// A chat of two people that is fine has no line either.
    func testAPersonHasNoLine() {
        let model = AppModel()
        model.chats = [Contact(pub: "p1", name: "Ana", status: .accepted, added: 0)]
        XCTAssertNil(model.chatBlock(for: "p1"))
    }

    // ---------- the empty list of a tab ----------

    /// Each tab says its own thing when it is empty (the web's ChatList.
    /// svelte:195).
    func testTheEmptyListOfEachTab() {
        XCTAssertEqual(ChatStates.emptyListText(tab: .unread, query: ""),
                       "No unread chats.")
        XCTAssertEqual(ChatStates.emptyListText(tab: .groups, query: ""),
                       "No group chats yet.")
        XCTAssertEqual(ChatStates.emptyListText(tab: .all, query: ""),
                       "No chats yet. Tap Add and paste a friend's contact link, "
                       + "or share yours from Settings.")
    }

    /// What was typed comes first: the list says that nothing matched it.
    func testTheEmptyListOfASearch() {
        XCTAssertEqual(ChatStates.emptyListText(tab: .unread, query: "ana"),
                       "No chats match “ana”.")
    }
}
