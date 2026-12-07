// The tabs above the chat list: All, Unread and Groups.
//
// The web's side is `web/src/lib/chatfilter.ts`, and its checks are in
// `scripts/share-test.ts`.

import XCTest
@testable import Cha7Core

final class ChatFilterTests: XCTestCase {
    /// A chat, as the tabs see it.
    private func chat(_ over: TabChat = TabChat(pub: "ann")) -> TabChat { over }
    /// A group: the tabs only look at its mentions.
    private func group(mentions: Int = 0) -> GroupInfo {
        GroupInfo(id: "gid", name: "Familia", members: ["a"], owner: "a",
                  ver: 1, sig: "sig", mentions: mentions)
    }

    /// The tabs are these three, and nothing else.
    func testTheTabNames() {
        XCTAssertNotNil(ChatTab(rawValue: "all"))
        XCTAssertNotNil(ChatTab(rawValue: "unread"))
        XCTAssertNotNil(ChatTab(rawValue: "groups"))
        XCTAssertNil(ChatTab(rawValue: "x"))
        XCTAssertNil(ChatTab(rawValue: ""))
    }

    /// The tabs show from six chats on.
    func testTabsShowFromSixChatsOn() {
        XCTAssertEqual(ChatFilter.tabMinChats, 6)
    }

    /// "All" holds every chat, groups included.
    func testAllHoldsEveryChat() {
        XCTAssertTrue(ChatFilter.inTab(chat(), .all))
        XCTAssertTrue(ChatFilter.inTab(chat(TabChat(pub: "g", group: group())), .all))
    }

    /// Unread: the messages not read yet.
    func testUnreadMeansNotReadYet() {
        XCTAssertTrue(ChatFilter.isUnreadChat(chat(TabChat(pub: "a", unread: 2))))
        XCTAssertFalse(ChatFilter.isUnreadChat(chat()))
    }

    /// Unread: marked as unread, or a mention in a group.
    func testUnreadMeansMarkedOrMentioned() {
        XCTAssertTrue(ChatFilter.isUnreadChat(chat(TabChat(pub: "a", marked: true))))
        XCTAssertTrue(ChatFilter.isUnreadChat(chat(TabChat(pub: "g", group: group(mentions: 1)))))
        XCTAssertFalse(ChatFilter.isUnreadChat(chat(TabChat(pub: "g", group: group(mentions: 0)))))
    }

    /// A blocked contact is never unread.
    func testABlockedContactIsNeverUnread() {
        XCTAssertFalse(ChatFilter.isUnreadChat(chat(TabChat(pub: "a", status: .blocked, unread: 3))))
    }

    /// "Unread" keeps the open chat while it is open: reading it must not
    /// make it jump away under the finger.
    func testUnreadKeepsTheOpenChat() {
        XCTAssertFalse(ChatFilter.inTab(chat(), .unread))
        XCTAssertTrue(ChatFilter.inTab(chat(), .unread, active: "ann"))
        XCTAssertFalse(ChatFilter.inTab(chat(), .unread, active: "bob"))
        XCTAssertTrue(ChatFilter.inTab(chat(TabChat(pub: "a", unread: 1)), .unread))
    }

    /// "Groups" holds group chats only.
    func testGroupsHoldsGroupChatsOnly() {
        XCTAssertTrue(ChatFilter.inTab(chat(TabChat(pub: "g", group: group())), .groups))
        XCTAssertFalse(ChatFilter.inTab(chat(TabChat(pub: "a", unread: 5)), .groups))
    }
}
