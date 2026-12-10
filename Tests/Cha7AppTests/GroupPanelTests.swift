// The group panel: the words it draws and the confirmation every destructive
// action of it uses.
//
// The web draws this panel in the group half of the chat's info page
// (`components/ChatView.svelte`), and the two clients are meant to say the
// same thing. Here the words are values and the confirmation is a rule, so
// both can be checked as they are: no window, no network.

import XCTest
@testable import Cha7App

final class GroupPanelTests: XCTestCase {

    // ---------- the words ----------

    /// The words of the panel are the web's, word for word.
    func testTheWordsAreTheWebs() {
        XCTAssertEqual(GroupPanelText.message, "Message")
        XCTAssertEqual(GroupPanelText.addContact, "Add contact")
        XCTAssertEqual(GroupPanelText.makeOwner, "Make owner")
        XCTAssertEqual(GroupPanelText.remove, "Remove")
        XCTAssertEqual(GroupPanelText.yesMakeOwner, "Yes, make owner")
        XCTAssertEqual(GroupPanelText.yesRemove, "Yes, remove")
        XCTAssertEqual(GroupPanelText.keep, "Keep")
        XCTAssertEqual(GroupPanelText.addMembers, "Add members")
        XCTAssertEqual(GroupPanelText.yesLeave, "Yes, leave group")
        XCTAssertEqual(GroupPanelText.stay, "Stay")
    }

    /// The button that adds the people who were picked says how many of them
    /// there are, like the web's `Add {n}`.
    func testTheAddButtonSaysHowMany() {
        XCTAssertEqual(GroupPanelText.add(0), "Add")
        XCTAssertEqual(GroupPanelText.add(1), "Add 1")
        XCTAssertEqual(GroupPanelText.add(3), "Add 3")
    }

    /// What the panel says about a group, and about the change of owner.
    func testWhatThePanelSaysAboutTheGroup() {
        XCTAssertEqual(GroupPanelText.about,
                       "Every message goes to each member separately, end-to-end encrypted. Only the owner can rename the group, add or remove members.")
        XCTAssertEqual(GroupPanelText.newOwner,
                       "The new owner alone can then rename the group, add and remove members. You stay a member.")
    }

    // ---------- the confirmation ----------

    /// A destructive action asks first: the first tap only asks, and the
    /// action happens on the second one, and only once.
    func testTheDestructiveActionWaitsForItsSecondAnswer() {
        var confirm = GroupPanelConfirmState()
        XCTAssertEqual(confirm.pending, GroupPanelConfirm.none)

        // The first tap: the question, and nothing else.
        confirm.ask(.remove(pub: "ann"))
        XCTAssertEqual(confirm.pending, GroupPanelConfirm.remove(pub: "ann"))
        XCTAssertTrue(confirm.isPending("ann"))

        // The second tap: the action, once.
        XCTAssertEqual(confirm.confirm(), GroupPanelConfirm.remove(pub: "ann"))
        XCTAssertEqual(confirm.pending, GroupPanelConfirm.none)
        XCTAssertNil(confirm.confirm())
    }

    /// The answer that does nothing ("Keep", "Stay") drops the question: the
    /// action does not happen.
    func testTheAnswerThatDoesNothingDropsTheQuestion() {
        var confirm = GroupPanelConfirmState()
        confirm.ask(.leaveGroup)
        XCTAssertEqual(confirm.pending, GroupPanelConfirm.leaveGroup)
        confirm.cancel()
        XCTAssertEqual(confirm.pending, GroupPanelConfirm.none)
        XCTAssertNil(confirm.confirm())
    }

    /// Only the row of the member it is about waits for its answer, and the
    /// note under the list is the one of the change of owner.
    func testOnlyTheRowsOwnMemberWaits() {
        var confirm = GroupPanelConfirmState()
        confirm.ask(.makeOwner(pub: "ann"))
        XCTAssertTrue(confirm.isPending("ann"))
        XCTAssertFalse(confirm.isPending("beto"))
        XCTAssertTrue(confirm.asksForOwner)

        // The removal is not the change of owner: that note goes away.
        confirm.ask(.remove(pub: "ann"))
        XCTAssertFalse(confirm.asksForOwner)
        XCTAssertTrue(confirm.isPending("ann"))

        // And the leaving of the group is about no member at all.
        confirm.ask(.leaveGroup)
        XCTAssertFalse(confirm.isPending("ann"))
        XCTAssertFalse(confirm.asksForOwner)
    }
}
