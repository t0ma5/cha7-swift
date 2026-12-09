// The rule of the queue of controls: when a new control makes an older one,
// still waiting, pointless.
//
// The web's side is `web/src/lib/outbox.ts` (`replacesQueued`) and the code
// that uses it: `queueControl` in `chats.svelte.ts`.

import XCTest
@testable import Cha7Core

final class ControlQueueTests: XCTestCase {
    /// A reaction replaces a reaction about the same message: one reaction
    /// goes out, with the last choice (tapping through the row offline, or
    /// on and off again).
    func testAReactionReplacesTheOneThatWaits() {
        let older = Payload.react(.init(id: "m1", e: "👍"))
        let newer = Payload.react(.init(id: "m1", e: "🎉"))
        XCTAssertTrue(ControlQueue.replacesQueued(newer, older))
        XCTAssertTrue(ControlQueue.replacesQueued(older, newer))
    }

    /// A reaction about another message is another sentence: it waits too.
    func testAReactionAboutAnotherMessageWaits() {
        let older = Payload.react(.init(id: "m1", e: "👍"))
        let newer = Payload.react(.init(id: "m2", e: "👍"))
        XCTAssertFalse(ControlQueue.replacesQueued(newer, older))
    }

    /// An edit replaces an edit about the same message: the newer text is the
    /// one that counts.
    func testAnEditReplacesTheEditThatWaits() {
        let older = Payload.edit(.init(id: "m1", text: "one"))
        let newer = Payload.edit(.init(id: "m1", text: "two"))
        XCTAssertTrue(ControlQueue.replacesQueued(newer, older))
    }

    /// A delete replaces a delete about the same message.
    func testADeleteReplacesTheDeleteThatWaits() {
        let older = Payload.delete(.init(id: "m1"))
        let newer = Payload.delete(.init(id: "m1"))
        XCTAssertTrue(ControlQueue.replacesQueued(newer, older))
    }

    /// Two different kinds are two different sentences about the same
    /// message, and both of them have to go.
    func testDifferentKindsDoNotReplaceEachOther() {
        let reaction = Payload.react(.init(id: "m1", e: "👍"))
        let edit = Payload.edit(.init(id: "m1", text: "one"))
        let delete = Payload.delete(.init(id: "m1"))
        XCTAssertFalse(ControlQueue.replacesQueued(edit, reaction))
        XCTAssertFalse(ControlQueue.replacesQueued(delete, reaction))
        XCTAssertFalse(ControlQueue.replacesQueued(reaction, edit))
        XCTAssertFalse(ControlQueue.replacesQueued(reaction, delete))
    }

    /// The group counts too: in a group the same message has a copy per
    /// member, and a control about one member's copy is not about another's.
    func testTheGroupCounts() {
        let older = Payload.react(.init(id: "m1", e: "👍", g: "gid"))
        let newer = Payload.react(.init(id: "m1", e: "🎉", g: "gid"))
        let elsewhere = Payload.react(.init(id: "m1", e: "🎉", g: "other"))
        XCTAssertTrue(ControlQueue.replacesQueued(newer, older))
        XCTAssertFalse(ControlQueue.replacesQueued(elsewhere, older))
    }

    /// The message a control speaks about: the reaction, the edit and the
    /// delete name it. A control with no message (a timer) is about the chat.
    func testTheMessageAControlIsAbout() {
        XCTAssertEqual(ControlQueue.target(of: .react(.init(id: "m1", e: "👍"))), "m1")
        XCTAssertEqual(ControlQueue.target(of: .edit(.init(id: "m2", text: "one"))), "m2")
        XCTAssertEqual(ControlQueue.target(of: .delete(.init(id: "m3"))), "m3")
        XCTAssertNil(ControlQueue.target(of: .timer(.init(ttl: 60, at: 1))))
    }
}
