// The notice that says a message arrived: its words, and the chat it
// carries.
//
// The web client shows the same notice and opens the chat it is about when
// it is clicked (`lib/notify.ts`, `Home.svelte`'s `onNotify`). These
// are the rules the native notice follows, so they are written down here:
// the words of the notice, and the chat that travels with it.

import XCTest
import UserNotifications
@testable import Cha7App

@MainActor
final class NotificationTests: XCTestCase {
    /// The notice carries the chat it is about: that is what a tap on it
    /// opens, and it is the same thing the web carries (`data: { pub }`).
    func testTheNoticeCarriesItsChat() {
        let peer = String(repeating: "a", count: 43)
        let content = Notice.content(title: "Ada", text: "New message", peer: peer)
        XCTAssertEqual(content.userInfo[Notice.peerKey] as? String, peer)
        XCTAssertEqual(content.title, "Ada")
        XCTAssertEqual(content.body, "New message")
    }

    /// The words are the web's: a message from a stranger is a request, and
    /// the text of a message is in the notice only when the preview is on.
    func testTheWordsOfTheNotice() {
        XCTAssertEqual(Notice.text("", preview: true), "New message request")
        XCTAssertEqual(Notice.text("", preview: false), "New message request")
        XCTAssertEqual(Notice.text("hello", preview: false), "New message")
        XCTAssertEqual(Notice.text("hello", preview: true), "hello")
    }

    /// The preview is cut at 140 characters, the way the web cuts it
    /// (`body.slice(0, 140)`).
    func testThePreviewIsCutAt140() {
        let long = String(repeating: "x", count: 300)
        XCTAssertEqual(Notice.text(long, preview: true).count, 140)
        XCTAssertEqual(Notice.text(String(repeating: "x", count: 100), preview: true).count, 100)
    }

    /// A chat's id is a public key (43 characters) or a group's id (22), and
    /// nothing else: a notice that carries something else is not opened.
    func testOnlyAChatsIdIsAccepted() {
        XCTAssertTrue(Notice.isChatId(String(repeating: "a", count: 43)))
        XCTAssertTrue(Notice.isChatId(String(repeating: "b", count: 22)))
        XCTAssertTrue(Notice.isChatId("_-0123456789abcdefghijklmnopqrstuvwxyzABCDE"))
        XCTAssertFalse(Notice.isChatId(""))
        XCTAssertFalse(Notice.isChatId("ada"))
        XCTAssertFalse(Notice.isChatId(String(repeating: "a", count: 44)))
        XCTAssertFalse(Notice.isChatId(String(repeating: "a", count: 42) + "!"))
    }
}
