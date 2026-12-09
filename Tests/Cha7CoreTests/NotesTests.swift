// The chat with myself (the port of the web's `web/src/lib/chats.svelte.ts`:
// NOTES_NAME, isNotes, ensureNotes, and the order of the chat list).

import XCTest
@testable import Cha7Core

final class NotesTests: XCTestCase {
    private let me = "me-key"

    func testIsNotesIsTheChatWithMyOwnKey() {
        XCTAssertTrue(isNotes(me, me))
        XCTAssertFalse(isNotes("other", me))
        XCTAssertFalse(isNotes(nil, me))
    }

    func testTheChatIsCreatedAcceptedAndPinned() {
        let c = notesContact(me, now: 1000)
        XCTAssertEqual(c.pub, me)
        XCTAssertEqual(c.name, NOTES_NAME)
        XCTAssertEqual(c.status, .accepted)
        XCTAssertTrue(c.pinned)
        XCTAssertEqual(c.lastText, NOTES_FIRST_TEXT)
    }

    func testAnOldDefaultNameBecomesNotes() {
        XCTAssertEqual(notesName("Saved Messages"), NOTES_NAME)
        XCTAssertEqual(notesName("Notes to self"), NOTES_NAME)
        // A name I chose stays.
        XCTAssertEqual(notesName("Shopping"), "Shopping")
    }

    func testTheOrderPutsTheNotesFirstAmongThePinned() {
        var notes = notesContact(me, now: 1000)
        notes.lastTs = 10
        var other = Contact(pub: "other", name: "Other", status: .accepted, added: 1000,
                          lastTs: 500, pinned: true)
        other.pinned = true
        // Both pinned: the notes come first, even with an older message.
        XCTAssertTrue(chatListOrder(notes, other, me))
        XCTAssertFalse(chatListOrder(other, notes, me))
    }

    func testTheOrderPutsThePinnedBeforeTheRest() {
        let notes = notesContact(me, now: 1000)
        // Another chat, not pinned: it goes after the notes, whatever its clock.
        let other = Contact(pub: "other", name: "Other", status: .accepted, added: 1000,
                           lastTs: 5000)
        XCTAssertTrue(chatListOrder(notes, other, me))
        XCTAssertFalse(chatListOrder(other, notes, me))
    }

    func testTheOrderAmongTheUnpinnedIsTheNewest() {
        let a = Contact(pub: "a", name: "A", status: .accepted, added: 1000, lastTs: 900)
        let b = Contact(pub: "b", name: "B", status: .accepted, added: 1000, lastTs: 500)
        XCTAssertTrue(chatListOrder(a, b, me))
        XCTAssertFalse(chatListOrder(b, a, me))
    }
}