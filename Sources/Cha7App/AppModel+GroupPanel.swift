// The group panel's own rules: the words it draws and the confirmation every
// destructive action of it uses.
//
// The web draws this panel in the group half of the chat's info page
// (`components/ChatView.svelte`): the members of the group, and what the
// owner can do with them. Here it is a sheet of its own, so the words and
// the confirmation live in values the panel reads: that way a test can check
// them without a window, and the panel cannot drift from the web by a
// letter.

import Foundation
import Cha7Core

/// The words of the group panel, exactly as the web draws them.
///
/// They are the web's, word for word: the same person reads them in both
/// clients, and a difference is a bug, not a variant.
enum GroupPanelText {
    /// What a group is, under its name (the web's group page).
    static let about = "Every message goes to each member separately, end-to-end encrypted. Only the owner can rename the group, add or remove members."
    /// The note under the list while the change of owner waits for its answer.
    static let newOwner = "The new owner alone can then rename the group, add and remove members. You stay a member."
    /// A member who is a contact of mine: the chat with them alone.
    static let message = "Message"
    /// A member who is not a contact of mine: they become one.
    static let addContact = "Add contact"
    /// The owner of the group becomes this member.
    static let makeOwner = "Make owner"
    /// This member is not in the group any more.
    static let remove = "Remove"
    /// The answer that does it: this member is the owner now.
    static let yesMakeOwner = "Yes, make owner"
    /// The answer that does it: this member is out of the group.
    static let yesRemove = "Yes, remove"
    /// The answer that does nothing.
    static let keep = "Keep"
    /// The people who can join the group.
    static let addMembers = "Add members"
    /// The answer that adds the people who were picked: with how many of them,
    /// like the web's `Add {n}`.
    static func add(_ n: Int) -> String {
        n > 0 ? "Add \(n)" : "Add"
    }
    /// The answer that does it: I leave the group.
    /// The web's note under the list when I own the group: I have to hand it
    /// over before I leave it.
    static let ownerWarning = "You own this group: make another member the owner before you leave."

    static let yesLeave = "Yes, leave group"
    /// The answer that does nothing: I stay in the group.
    static let stay = "Stay"
}

/// What the panel is waiting to confirm (the web's `gConfirm`).
enum GroupPanelConfirm: Equatable {
    /// Nothing waits.
    case none
    /// This member becomes the owner.
    case makeOwner(pub: String)
    /// This member is out of the group.
    case remove(pub: String)
    /// I leave the group.
    case leaveGroup

    /// The member this is about, when it is about one.
    var pub: String? {
        switch self {
        case .makeOwner(let pub), .remove(let pub): return pub
        case .leaveGroup, .none: return nil
        }
    }
}

/// The confirmation the panel is waiting for.
///
/// The web asks for the second answer before every destructive action of
/// its group page, and it keeps the question in one place (`gConfirm`). This
/// is that place: the first tap asks, the second one ("Yes, …") does the
/// action, and the answer that does nothing ("Keep", "Stay") drops it.
struct GroupPanelConfirmState: Equatable {
    /// The action that waits for its second answer (`.none` when none does).
    private(set) var pending: GroupPanelConfirm = .none

    /// The first tap: the action asks before it happens.
    mutating func ask(_ what: GroupPanelConfirm) {
        pending = what
    }

    /// The second tap: the action may happen, and only once.
    mutating func confirm() -> GroupPanelConfirm? {
        guard pending != .none else { return nil }
        let what = pending
        pending = .none
        return what
    }

    /// The answer that does nothing ("Keep", "Stay").
    mutating func cancel() {
        pending = .none
    }

    /// Whether this member's row is the one that waits.
    func isPending(_ pub: String) -> Bool {
        switch pending {
        case .makeOwner(let p), .remove(let p): return p == pub
        case .leaveGroup, .none: return false
        }
    }

    /// Whether the change of owner is the one that waits (the web's note
    /// under the list of members).
    var asksForOwner: Bool {
        if case .makeOwner = pending { return true }
        return false
    }
}

@MainActor
extension AppModel {
    /// Whether this person is a contact of mine (the web's `isContact`).
    ///
    /// Only an accepted contact counts: someone who wrote to me and is still
    /// waiting for an answer is not one, and neither is one I blocked.
    func isMyContact(_ pub: String) -> Bool {
        storedContact(pub)?.status == .accepted
    }

    /// The name a member gave themselves (the web's `memberOwnName`): what an
    /// @mention inserts, and the name a contact of mine is saved with.
    func memberOwnName(_ pub: String, of gid: String) -> String {
        guard let group = groupInfo(of: gid) else { return "" }
        return Groups.ownName(pub: pub, name: storedContact(pub)?.name, group: group)
    }

    /// A member of a group becomes a contact of mine (the web's
    /// `chats.add(p, chats.memberOwnName(p, gid))`).
    ///
    /// The name is the one the member gave themselves, so the contact is not
    /// a row with an empty name.
    func addGroupMemberAsContact(gid: String, pub: String) async throws {
        _ = try await addContact(pub: pub, name: memberOwnName(pub, of: gid))
    }
}
