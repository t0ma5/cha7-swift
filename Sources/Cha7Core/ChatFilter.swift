// The tabs above the chat list: All, Unread and Groups.
//
// The port of the web client's `web/src/lib/chatfilter.ts`: the rules are
// pure, so they are tested apart from the app (the web tests them in
// `scripts/share-test.ts`).
//
// The filter is this device's own: nothing of it is synced.

import Foundation

/// The tab in use above the chat list.
public enum ChatTab: String, Sendable, CaseIterable {
    case all
    case unread
    case groups
}

/// What of a chat's row the tabs look at.
public struct TabChat: Sendable, Equatable {
    /// The chat's key (a group's id, when it is a group).
    public var pub: String
    /// The chat's state: a blocked contact is never in "Unread".
    public var status: ContactStatus
    /// The messages not read yet.
    public var unread: Int
    /// My own "Mark as unread".
    public var marked: Bool
    /// The group, when the chat is one: a mention is unread too.
    public var group: GroupInfo?

    public init(pub: String, status: ContactStatus = .accepted, unread: Int = 0,
                marked: Bool = false, group: GroupInfo? = nil) {
        self.pub = pub; self.status = status; self.unread = unread
        self.marked = marked; self.group = group
    }
}

/// The rules of the tabs.
public enum ChatFilter {
    /// The tabs show from this many chats on (archived ones count): below it
    /// there is nothing worth filtering.
    public static let tabMinChats = 6

    /// Unread: messages not read yet, a mention, or my own "Mark as unread".
    /// Never a blocked contact.
    public static func isUnreadChat(_ c: TabChat) -> Bool {
        if c.status == .blocked { return false }
        return c.unread > 0 || c.marked || (c.group?.mentions ?? 0) > 0
    }

    /// Is this chat in the tab? `active`: the open chat, which stays in
    /// "Unread" while it is open (opening it reads it; it must not vanish
    /// under the finger).
    public static func inTab(_ c: TabChat, _ tab: ChatTab, active: String? = nil) -> Bool {
        switch tab {
        case .all: return true
        case .unread: return isUnreadChat(c) || (active != nil && c.pub == active)
        case .groups: return c.group != nil
        }
    }
}
