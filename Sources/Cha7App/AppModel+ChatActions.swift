// The chat's own actions: the ones the chat-info page and the bubble menu
// do to a chat.
//
// They are the web client's (`chats.svelte.ts`), word for word where the
// web has words: a chat can be renamed on this device, its history can be
// cleared, it can be marked as unread, a message can be pinned in it, and a
// message can be deleted from this device only.
//
// What differs is where the work happens. The web keeps everything in
// IndexedDB and in its in-memory Maps; this one has a database and a
// window, so every action reads the row it is about, writes one row, and
// redraws what changed. The rules are the web's: an alias is cleaned like a
// name, a pinned message is one per chat and travels to the other side, and
// "deleted for me" says nothing to anybody but this device.
//
// Every action here is synchronous: the window asks, and the model does it
// now. The parts that need the network (the other side, my other devices)
// go out in a Task, exactly like the rest of the app.

import Foundation
import Cha7Core

@MainActor
extension AppModel {
    // ---------- the chat-info page ----------

    /// The name this device calls a contact (the web's `rename`): what I
    /// call them, here and nowhere else. An empty alias clears it.
    ///
    /// The alias is cleaned like a name (no control characters, no runs of
    /// whitespace) and capped at 64 characters, which is what the field
    /// allows.
    func rename(peer: String, alias: String) {
        guard let store, var chat = try? store.contact(pub: peer) else { return }
        let cleaned = Names.cleanName(alias, max: 64)
        guard chat.alias != cleaned else { return }
        chat.alias = cleaned
        _ = try? store.save(chat)
        // My other devices call them the same (the web's `syncContact`).
        Task { await syncContact(chat) }
        reload()
    }

    /// The chat's history, gone from this device (the web's `clearHistory`):
    /// the messages and their files go, the contact stays, and the pinned
    /// message goes with them.
    ///
    /// Nothing is said to the other side: their copy is theirs.
    func clearHistory(peer: String) {
        guard let store else { return }
        // The files first: they are named by the rows that are about to go.
        var blobs: [String] = []
        try? store.db.query("SELECT media FROM messages WHERE peer = ? AND media IS NOT NULL",
                            [.text(peer)]) { row in
            guard let text = row.text(0), let json = JSONValue.tryParse(text),
                  let id = json["id"]?.stringValue else { return }
            blobs.append(id)
        }
        for id in Set(blobs) { mediaStore?.remove(id) }
        _ = try? store.db.run("DELETE FROM messages WHERE peer = ?", [.text(peer)])
        // The chat is still a chat: it goes back to the top of the list with
        // nothing in it.
        if var chat = try? store.contact(pub: peer) {
            chat.lastText = ""
            chat.lastTs = 0
            chat.lastOut = false
            chat.unread = 0
            _ = try? store.save(chat)
        }
        // The pinned message went with the rest: nothing is pinned here now.
        try? store.setChatState(peer, [("pinMsg", .null)])
        if openPeer == peer {
            messages = []
            unreadFrom = nil
            pinnedMessageId = nil
        }
        reload()
    }

    /// Marks a chat as unread: a dot in the chat list and one more in the
    /// badge, until the chat is opened (the web's `setMarked`).
    ///
    /// Nothing of it reaches the other side: no receipt is taken back.
    func markUnread(peer: String) {
        guard let store else { return }
        guard let chat = try? store.contact(pub: peer), chat.status == .accepted else { return }
        try? store.setChatState(peer, [("marked", .bool(true))])
        // My other devices show the dot too (the web's `syncOut`).
        Task { await syncToSelf(.unread(peer: peer)) }
        reload()
    }

    /// Takes the dot away (the web's `setMarked(pub, false)`).
    func markRead(peer: String) {
        guard let store else { return }
        try? store.setChatState(peer, [("marked", .bool(false))])
        Task { await syncToSelf(.read(peer: peer)) }
        reload()
    }

    /// Whether this chat was marked as unread: a dot in the chat list until
    /// it is opened (the web's `marked`).
    func isMarkedUnread(_ peer: String) -> Bool {
        store?.isMarkedUnread(peer: peer) ?? false
    }

    // ---------- the pinned message ----------

    /// Pins a message in the open chat: one per chat, in a bar under the
    /// header (the web's `pinMessage`).
    ///
    /// The other side is told inside an encrypted message, and my other
    /// devices are told too, so the bar is the same everywhere.
    func pinMessage(id: String) {
        guard let peer = openPeer, let store else { return }
        guard let row = try? store.message(peer: peer, id: id) else { return }
        // Not a deleted one, not a view-once one (the web's `pinnable`).
        guard !row.deleted, row.once == nil else { return }
        putPin(peer: peer, id: id)
    }

    /// Takes the pinned message away, for everyone in the chat (the web's
    /// `unpinMessage`).
    func unpinMessage() {
        guard let peer = openPeer else { return }
        putPin(peer: peer, id: nil)
    }

    /// The pinned message itself, as the bar under the header shows it.
    ///
    /// The loaded page first, and the database when the message is not on
    /// it (the web's `pinnedMessage`); nil when this device does not hold
    /// it at all.
    var pinnedMessage: Message? {
        guard let id = pinnedMessageId, let peer = openPeer else { return nil }
        if let row = messages.first(where: { $0.id == id }) { return row }
        return try? store?.message(peer: peer, id: id)
    }

    /// The pin itself: the chat's row says which message is pinned and when
    /// that changed, and the change travels to the other side and to my
    /// other devices.
    ///
    /// A change older than the one the others know is ignored, so the stamp
    /// is always newer than what this device has (the web's rule).
    private func putPin(peer: String, id: String?) {
        guard let store else { return }
        guard let chat = try? store.contact(pub: peer) else { return }
        // Where nothing can be sent, nothing is pinned: a chat that is not
        // accepted yet is one of those (the web's `putPin`).
        let tell = chat.status == .accepted
        if id != nil, !tell {
            errorText = "Accept this contact first."
            return
        }
        let now = Int(Date().millisSinceEpoch)
        let at = max(now, Int(store.pinnedMessageAt(peer: peer)) + 1)
        try? store.setChatState(peer, [
            ("pinMsg", id.map { JSONValue.string($0) } ?? .null),
            ("pinMsgAt", .number(Double(at))),
        ])
        pinnedMessageId = id
        // The other side: the `pin` payload. And my other devices: the sync.
        if tell {
            Task { _ = await sendControl(to: peer, payload: .pin(.init(id: id, at: at))) }
        }
        Task { await syncToSelf(.pinMessage(peer: peer, id: id, at: at)) }
    }

    // ---------- deleted for me ----------

    /// Deletes messages from this device only (the web's `deleteForMe`):
    /// nothing is said to the other side, and the rows and their files go.
    ///
    /// The bar under the log says what happened and offers the undo, for as
    /// long as the web offers it.
    func deleteForMe(ids: [String]) {
        guard let store, let peer = openPeer else { return }
        var removed: [Message] = []
        for id in ids {
            guard let row = try? store.message(peer: peer, id: id) else { continue }
            // The file goes with the row (the web's `removeLocal`): a row
            // that claims a file that is not here is worse than one that
            // claims none.
            if let media = row.media {
                mediaStore?.remove(media.id)
                // A file that was never downloaded is not here to delete,
                // and the inbox may stop holding it.
                if !row.out, !media.have {
                    Task { await driver?.send(.blobdone(id: media.storedId)) }
                }
            }
            _ = try? store.deleteMessage(peer: peer, id: id)
            removed.append(row)
        }
        guard !removed.isEmpty else { return }
        // The chat's one line is the newest row that is left.
        refreshLast(peer)
        loadMessages()
        // The bar: the rows that can come back. Everything but media and
        // unsent rows can (the web's `undoable`).
        let undoable = removed.filter {
            $0.media == nil && !$0.deleted && $0.status != .sending && $0.status != .failed
        }
        deletedRows = undoable
        deletedForYou = undoable.isEmpty ? nil : undoable.map(\.id)
        armUndoTimer()
    }

    /// Puts the deleted messages back (the web's `restoreMany`).
    func undoDeleteForMe() {
        guard let store, !deletedRows.isEmpty else {
            dismissDeletedForYou()
            return
        }
        let rows = deletedRows
        for row in rows { _ = try? store.save(row) }
        let peers = Set(rows.map(\.peer))
        dismissDeletedForYou()
        for peer in peers { refreshLast(peer) }
        loadMessages()
    }

    /// The bar goes away, and the messages stay gone (the web's
    /// `dismissUndo`).
    func dismissDeletedForYou() {
        undoTimer?.cancel()
        undoTimer = nil
        deletedRows = []
        deletedForYou = nil
    }

    /// The bar's own six seconds (the web's `showUndo`).
    private func armUndoTimer() {
        undoTimer?.cancel()
        guard deletedForYou != nil else { return }
        undoTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6 * 1_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.deletedRows = []
            self.deletedForYou = nil
        }
    }

    // ---------- selection ----------

    /// Selection mode starts (the web's `startSelect`).
    func startSelect() {
        selecting = true
        selected = []
    }

    /// Selection mode ends (the web's `endSelect`).
    func endSelect() {
        selecting = false
        selected = []
    }

    /// One message is picked, or put back (the web's `togglePick`).
    func toggleSelect(_ id: String) {
        if selected.contains(id) {
            selected.remove(id)
        } else {
            selected.insert(id)
        }
    }

    // ---------- the drafts ----------

    /// The draft of one chat (the web's `draft:<pub>` row).
    ///
    /// The web keeps one per chat, so switching chats does not lose what was
    /// being written; this one keeps them in the model and on the disk.
    func draft(for peer: String) -> String {
        drafts[peer] ?? ""
    }

    /// Sets the draft of one chat and saves it (the web's `kvSet`).
    func setDraft(_ text: String, for peer: String) {
        drafts[peer] = text
        Task { await saveDraft(text, for: peer) }
    }

    /// The draft of one chat, read from the disk (the web reads its row when
    /// the chat opens).
    func loadDraft(for peer: String) async {
        guard let store else { return }
        let text = (await store.get("draft:" + peer))?.stringValue ?? ""
        drafts[peer] = text
    }

    /// The draft, saved (or taken away when it is empty: the web's
    /// `kvDel`).
    private func saveDraft(_ text: String, for peer: String) async {
        guard let store else { return }
        if text.isEmpty {
            await store.del("draft:" + peer)
        } else {
            await store.set("draft:" + peer, .string(text))
        }
    }
}
