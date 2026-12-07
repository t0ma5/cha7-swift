// The chat list's half of the model: the search field, and what the sidebar's
// actions do to a chat.
//
// One extension of the model per screen is the layout the README describes:
// `AppModel` holds what the window shows and the life of the app, and what a
// screen can DO hangs off it here. These are the actions a chat has before it
// is even open.
//
// The rules are the web client's (`chats.svelte.ts`), including which of them
// talk to the server. Accept, block and unblock write the contact row AND send
// a `contact` frame, because the inbox's own accept/block list is what decides
// whether this person's next message reaches me at all: a status changed only
// in my database changes nothing about what arrives. Pin and mute write the row
// and say nothing to anyone — they are this device's business, the web client
// does not sync them, and so these two are not `async`: there is nothing to
// wait for. Deleting a chat sends the removal, which is a `contact` frame whose
// state is nil: the key is a stranger to my inbox again.
//
// Two of the web's steps are shared rather than repeated: telling my OWN other
// devices about a contact change (`syncContact`, which `AppModel+Contacts.swift`
// wraps) and reading a chat that is on screen (`openChat`, in `AppModel`). The
// web does both after an accept, so this file calls them instead of drawing a
// second copy of their rules.

import Foundation
import ObjectiveC
import Cha7Core

/// The chats marked as unread, read once per reload.
@MainActor
final class MarkedState {
    var peers: Set<String> = []
}

/// The associated object's key.
@MainActor private var markedStateKey: UInt8 = 0

extension AppModel {
    // ---------- the search field ----------

    /// What the sidebar's field holds. Empty means "show everything".
    ///
    /// It is on the model and not in the view because the list it filters is
    /// the model's, and because an extension cannot add a stored property: the
    /// text lives in a box hung off the model by the Objective-C association
    /// table, and the setter says so itself — `@Published` is not available
    /// here, so `objectWillChange` is sent by hand.
    var searchText: String {
        get { searchBox.text }
        set {
            guard searchBox.text != newValue else { return }
            searchBox.text = newValue
            objectWillChange.send()
        }
    }

    /// The chats the filter leaves standing, in the store's order.
    ///
    /// The filtering happens HERE, over what is loaded, because the store has
    /// no search: `chatList` orders and limits and has nothing to say about
    /// text. That is also what the web does — `chats.sorted.filter(hit)` is a
    /// pass over the contacts it already has in memory.
    var filteredChats: [Contact] { chats.filter(matchesSearch) }

    /// The requests the filter leaves standing.
    var filteredRequests: [Contact] { requests.filter(matchesSearch) }

    /// The chats marked as unread (the web's `marked`): the dot in the list
    /// until the chat is opened.
    ///
    /// Read once per reload and not once per row: the tabs ask about every
    /// chat of the list, and a query per chat is a query per chat.
    var markedUnread: Set<String> {
        if let held = objc_getAssociatedObject(self, &markedStateKey) as? MarkedState { return held.peers }
        let fresh = MarkedState()
        objc_setAssociatedObject(self, &markedStateKey, fresh, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return fresh.peers
    }

    /// The list is read again: the marked chats are read with it.
    ///
    /// The box is made if it is not there yet: the list can be read before
    /// anything has asked for the marked chats, and a box that did not exist
    /// would drop what was just read.
    func reloadMarkedUnread() {
        guard let store else { return }
        let peers = store.markedUnreadPeers()
        let held: MarkedState
        if let existing = objc_getAssociatedObject(self, &markedStateKey) as? MarkedState {
            held = existing
        } else {
            held = MarkedState()
            objc_setAssociatedObject(self, &markedStateKey, held, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        held.peers = peers
    }

    /// The chat as the tabs above the list see it (the web's `TabChat`).
    func tabChat(_ chat: Contact) -> TabChat {
        TabChat(pub: chat.pub, status: chat.status, unread: chat.unread,
                marked: markedUnread.contains(chat.pub), group: chat.group)
    }



    /// The web's `hit` (ChatList.svelte:11): the name or the preview,
    /// case-insensitive, and nothing else. The web also reads a group invite's
    /// name here, and hides a pending invite's preview; both wait for groups.
    ///
    /// Nor does any last line while the previews are hidden: a search must
    /// not tell what they say.
    func matchesSearch(_ chat: Contact) -> Bool {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return true }
        if chat.displayName.lowercased().contains(q) { return true }
        // A group that waits for my answer is found by its name: the state
        // that invites me carries it.
        if let name = chat.group?.invite?.state.name, name.lowercased().contains(q) { return true }
        if hidePreviews { return false }
        // A group that waits for my answer shows nothing of its chat, so
        // its last line does not match either (the web's `hit`).
        if chat.group?.invite != nil { return false }
        return chat.lastText.lowercased().contains(q)
    }

    /// The chat list's one line (the web's own wording, with the previews
    /// hidden): a request reads "Message request", and a chat reads "New
    /// message" (or "New {n} messages") when something is unread, and
    /// nothing at all when nothing is.
    func previewText(for chat: Contact) -> String {
        if chat.status == .request {
            return hidePreviews ? "Message request" : chat.lastText
        }
        guard hidePreviews else { return chat.lastText }
        if chat.unread > 0 {
            return chat.unread == 1 ? "New message" : "New \(chat.unread) messages"
        }
        return ""
    }

    /// The selected chat, as the sidebar sees it. The toolbar's menu needs it;
    /// `ChatView` finds its title the same way. (The action that OPENS a chat is
    /// `openChat(_:)` in `AppModel` — this is the one already open.)
    var selectedChat: Contact? {
        guard let peer = openPeer else { return nil }
        return chats.first { $0.pub == peer } ?? requests.first { $0.pub == peer }
    }

    // ---------- the actions ----------

    /// Answers a request: the chat leaves the Requests section, and the inbox
    /// starts letting this person through.
    func acceptRequest(pub: String) async {
        guard var chat = storedContact(pub) else { return }
        chat.status = .accepted
        writeContact(chat)
        // The web's `accept` reads the chat when it is the one on screen: what
        // I am looking at is not unread, and the other side is told. That step
        // is `openChat`'s, already, so it is called and not repeated here.
        if openPeer == pub { await openChat(pub) }
        reload()
        await tellServer(pub: pub, state: .accepted)
        // And my other devices: a contact I changed is the same contact on all
        // of them, which is what the web's `syncContact` is for.
        await syncContact(chat)
        // A chat that begins on this device starts with the default timer (the
        // web's `startTimer`).
        await startTimer(peer: pub)
    }

    /// Blocks someone: their messages stop arriving, and this chat stops
    /// counting in the badge.
    func blockContact(pub: String) async {
        // The web can block a key it has never met (a blank contact, blocked),
        // so blocking does not need the chat to exist first.
        var chat = storedContact(pub) ?? Contact(pub: pub, name: "", status: .blocked,
                                                 now: Date().millisSinceEpoch)
        chat.status = .blocked
        chat.unread = 0
        writeContact(chat)
        reload()
        await tellServer(pub: pub, state: .blocked)
        await syncContact(chat)
    }

    /// Unblocks: back to accepted, which is what the web does too — an unblock
    /// is not a return to "waiting for an answer", it is a decision the other
    /// way.
    func unblockContact(pub: String) async {
        guard var chat = storedContact(pub) else { return }
        chat.status = .accepted
        writeContact(chat)
        reload()
        await tellServer(pub: pub, state: .accepted)
        await syncContact(chat)
    }

    /// Pins a chat to the top of the list.
    ///
    /// My other devices follow: the web's `setPinned` sends the pin with
    /// the archive, in one sync frame.
    func setPinned(pub: String, pinned: Bool) {
        guard var chat = storedContact(pub) else { return }
        chat.pinned = pinned
        // A pinned chat is in the list: pinning takes it out of the archive.
        if pinned { chat.archived = false }
        writeContact(chat)
        // The row MOVES — the order is `pinned DESC, last_ts DESC` — so the
        // list is re-read rather than patched in place.
        reload()
        Task { await syncFlags(chat) }
    }

    /// Archives a chat: out of the list, behind its "Archived" entry.
    ///
    /// It stays there when a new message comes (the entry shows the unread
    /// count), and archiving unpins: a pinned chat is in the list. My other
    /// devices follow (the web's `setArchived`).
    func setArchived(pub: String, archived: Bool) async {
        guard var chat = storedContact(pub) else { return }
        guard chat.status != .request, chat.archived != archived else { return }
        chat.archived = archived
        // Archiving takes the pin away: a pinned chat is in the list.
        if archived { chat.pinned = false }
        writeContact(chat)
        reload()
        // My other devices follow: the web's `saveFlags` sends the two flags
        // in one sync frame.
        await syncFlags(chat)
    }

    /// The two flags of a chat, on my other devices (the web's `saveFlags`).
    ///
    /// The pin and the archive travel in one sync frame, so a device that
    /// gets it shows the chat in the same place this one does.
    func syncFlags(_ chat: Contact) async {
        await syncToSelf(.chat(peer: chat.pub, pin: chat.pinned, arch: chat.archived))
    }

    /// The archived chats, newest first.
    var archivedChats: [Contact] {
        ((try? store?.archivedList()) ?? []).sorted { $0.lastTs > $1.lastTs }
    }
    /// Mutes a chat: no pop-ups, and it stops counting in the badge. This
    /// device only; the badge itself is `unreadTotal`'s rule, not this screen's.
    func setMuted(pub: String, muted: Bool) {
        guard var chat = storedContact(pub) else { return }
        chat.muted = muted
        writeContact(chat)
        reload()
    }

    /// Deletes a chat: its messages and its contact, and the inbox's entry for
    /// them.
    func deleteChat(pub: String) async {
        let chat = storedContact(pub)
        _ = try? store?.deleteChat(peer: pub)
        if openPeer == pub { openPeer = nil }
        // The draft goes with the chat (the web's `kvDel('draft:' + pub)`).
        drafts[pub] = ""
        Task { await store?.del("draft:" + pub) }
        // A blocked contact stays blocked (the web keeps the row for exactly
        // this reason): deleting the history is not the same decision as
        // letting someone write to me, and dropping the row here would quietly
        // unblock them the next time they messaged. `deleteChat` took the row
        // with the messages, so the row comes back — emptied, and still blocked
        // on the server.
        if let chat, chat.status == .blocked {
            var emptied = chat
            emptied.lastText = ""
            emptied.lastTs = 0
            emptied.lastOut = false
            emptied.unread = 0
            writeContact(emptied)
            reload()
            await tellServer(pub: pub, state: .blocked)
        } else {
            reload()
            await tellServer(pub: pub, state: nil)
        }
        // My other devices forget the chat too. This is the web's `remove` sync,
        // and it is NOT a contact sync: the sentence is "this chat is gone", not
        // "this contact is accepted", and on a blocked chat the contact clearly
        // did not go.
        await syncRemoved(pub)
    }
}

// ---------- the plumbing these actions share ----------

/// The box the search text lives in. Not observable: the model is the one
/// SwiftUI watches, and it is the model's setter that sends the change.
@MainActor
private final class SearchBox {
    var text = ""
}

/// A stable address to hang the box off; never read, never written.
private nonisolated(unsafe) var searchBoxKey: UInt8 = 0

private extension AppModel {
    var searchBox: SearchBox {
        if let box = objc_getAssociatedObject(self, &searchBoxKey) as? SearchBox { return box }
        let box = SearchBox()
        objc_setAssociatedObject(self, &searchBoxKey, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return box
    }
}

// MARK: - The rows of the chats

extension AppModel {
    /// A chat as the store has it, whole. Reading it first is not a formality:
    /// `Store.save` writes the whole row, so changing one field means having
    /// the other ten, and a contact built from the list on screen could carry a
    /// preview another device has already replaced.
    func storedContact(_ pub: String) -> Contact? {
        guard let store else { return nil }
        return (try? store.contact(pub: pub)) ?? nil
    }

    func writeContact(_ chat: Contact) {
        guard let store else { return }
        _ = try? store.save(chat)
    }

    /// The one frame a contact change is, on the wire: `{t:'contact', pub,
    /// state}`. A nil state is the removal, and the driver's own queue keeps a
    /// frame that finds no socket, so acting while offline is not acting twice.
    func tellServer(pub: String, state: ContactState?) async {
        guard let driver else { return }
        await driver.send(.contact(pub: pub, state: state))
    }

    /// My other devices forget this chat: a `sync` envelope addressed to my own
    /// inbox (`{t:'sync', op:'remove', peer}` in the web's `remove`).
    func syncRemoved(_ pub: String) async {
        guard let driver else { return }
        let id = Base64URL.encode(cha7RandomBytes(16))
        _ = await driver.send(to: myPub, id: id, ts: DeviceClock.now(),
                              payload: .sync(.remove(peer: pub)))
    }
}

// MARK: - The members of a group

extension AppModel {
    /// The members of a group changed: my inbox has to know who is in it, so
    /// their messages are not taken as a stranger's (the web's `tellMembers`).
    ///
    /// A contact of mine keeps its own state; the others are "group" while we
    /// share a group, and strangers again when that ends.
    func tellMembers(_ pubs: [String]) async {
        for pub in Set(pubs) where pub != myPub {
            if let chat = storedContact(pub), chat.status == .accepted || chat.status == .blocked {
                continue
            }
            let shared = chats.contains { row in
                guard let group = row.group, group.out == nil else { return false }
                return group.members.contains(pub)
            }
            await tellServer(pub: pub, state: shared ? .group : nil)
        }
    }
}
