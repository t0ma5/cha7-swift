// The states of a chat that the web client says out loud: being out of a
// group, an account that is no longer there, and the empty list of a tab.
//
// The web is the authority, and these are its words:
//
//   - the line of a group I am not in (ChatView.svelte:92-93),
//   - the sub-line under the name of a group (ChatView.svelte:2744),
//   - what takes the composer's place when nothing can be sent
//     (ChatView.svelte:3839-3847),
//   - the empty list of a tab (ChatList.svelte:195).
//
// The rules live here, in one place, so the chat, the composer and the list
// say the same thing. Nothing here talks to the network: every word is
// decided by what the model already knows.

import Foundation
import Cha7Core

/// The words of the states a chat can be in.
///
/// A plain type, with no model in it: the same words are said wherever they
/// are needed, and they can be checked without a window or a network.
enum ChatStates {
    // ---------- the words ----------

    /// The account is gone: nothing can be sent any more (the web's
    /// "chats.status === 'removed'").
    static let accountRemovedText = "Account removed, sorry."

    /// The server turned this device away as forgotten, without proof (the
    /// web's "chats.status === 'unproven'").
    static let unprovenText = "This device is offline: the server says it was removed from your account."

    /// The line that says a group I am not in any more (the web's
    /// "gOutText", ChatView.svelte:92-93).
    ///
    /// "out" is the group's own word about me: "left", "removed" or
    /// "invited". An empty string when I am in the group.
    static func groupOutText(_ out: String?) -> String {
        guard let out else { return "" }
        switch out {
        case "left": return "You left this group."
        case "removed": return "You were removed from this group."
        default: return "You are not in this group."
        }
    }

    /// The sub-line under the name of a group (the web's line 2744): how many
    /// people are in it, or what happened to me.
    static func groupSubtitle(members: Int, out: String?) -> String {
        guard let out else { return "\(members) members · encrypted" }
        switch out {
        case "left": return "you left"
        case "removed": return "you were removed"
        default: return "invited"
        }
    }

    /// The empty list of a tab (the web's ChatList.svelte:195).
    static func emptyListText(tab: ChatTab, query: String) -> String {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { return "No chats match “\(q)”." }
        switch tab {
        case .unread: return "No unread chats."
        case .groups: return "No group chats yet."
        case .all:
            // The web's sentence, word for word (ChatList.svelte:198).
            return "No chats yet. Tap Add and paste a friend's contact link, "
                + "or share yours from Settings."
        }
    }

    // ---------- what a chat says ----------

    /// What takes the place of the composer when nothing can be sent (the
    /// web's lines 3839-3847).
    enum Block: Equatable {
        /// The account is gone.
        case accountRemoved
        /// The server turned this device away, without proof.
        case unproven
        /// I am not in the group: the line says which way.
        case groupOut(String)

        /// The words, as the web writes them.
        var text: String {
            switch self {
            case .accountRemoved: return ChatStates.accountRemovedText
            case .unproven: return ChatStates.unprovenText
            case .groupOut(let out): return ChatStates.groupOutText(out)
            }
        }

        /// The web's "note danger" for the account, and a plain note for the
        /// group.
        var danger: Bool {
            switch self {
            case .accountRemoved, .unproven: return true
            case .groupOut: return false
            }
        }
    }
}

@MainActor
extension AppModel {
    /// What takes the place of the composer in this chat, when there is
    /// something to say. nil when the composer is drawn.
    ///
    /// The web's order (ChatView.svelte:3839-3847): the account first, then
    /// the group.
    func chatBlock(for peer: String) -> ChatStates.Block? {
        if statusWord == "removed" { return .accountRemoved }
        if statusWord == "unproven" { return .unproven }
        guard let out = groupInfo(of: peer)?.out else { return nil }
        return .groupOut(out)
    }

    /// The sub-line under the name of this chat (the web's line 2744): the
    /// notes chat is only on my devices, a group says how many people are in
    /// it (or what happened to me), and a 1:1 chat is encrypted.
    func chatSubtitle(for peer: String) -> String {
        if isNotes(peer) { return "only on your devices" }
        guard let group = groupInfo(of: peer) else { return "encrypted" }
        return ChatStates.groupSubtitle(members: Groups.activeMembers(group).count,
                                         out: group.out)
    }
}
