// "Notes": the chat with myself.
//
// The web client keeps a chat with its own key (`web/src/lib/chats.svelte.ts`:
// NOTES_NAME, isNotes, ensureNotes): nobody else has it, my other devices do,
// and it is where the todo lists live. This file is the app's half: the row
// that holds it, the rules of what may be done in it, and the sending of a
// note (which never goes to the server: only to my own devices).

import Foundation
import Cha7Core

extension AppModel {
    /// Whether this chat is the one with myself (the web's `isNotes`).
    func isNotes(_ peer: String?) -> Bool {
        Cha7Core.isNotes(peer, myPub)
    }

    /// The chat with myself exists as soon as the account does: the web
    /// creates it when it starts (`ensureNotes`), and it is pinned, so it is
    /// the first among the pinned chats.
    ///
    /// An existing chat keeps the name I gave it; one still called like the
    /// old defaults is renamed to "Notes".
    func ensureNotes() {
        guard let store, !myPub.isEmpty else { return }
        if let have = try? store.contact(pub: myPub) {
            let name = notesName(have.name)
            if name != have.name {
                var next = have
                next.name = name
                _ = try? store.save(next)
                reload()
            }
            return
        }
        _ = try? store.save(notesContact(myPub, now: DeviceClock.now()))
        reload()
    }

    /// The notes chat, if this account has one.
    var notesChat: Contact? {
        guard !myPub.isEmpty else { return nil }
        return try? store?.contact(pub: myPub)
    }

    /// A note may be rewritten for ever: nobody else has a copy, and my
    /// devices take the edit whenever it comes (the web's `canEdit`).
    func canEditNote(_ message: Message) -> Bool {
        message.out && !message.deleted && message.once == nil && isNotes(message.peer)
    }

    /// A note has no "everyone": it is deleted here and on my other devices
    /// (the web's `canDeleteForAll`, which says no in the notes).
    func canDeleteNoteForAll(_ message: Message) -> Bool {
        false
    }

    /// Rewrites a note, and tells my other devices about it. The note never
    /// goes to a server: the only copy that travels is the sync one (the
    /// web's `edit` in the notes).
    func editNote(to peer: String, id: String, text: String) async {
        guard let store, var row = try? store.message(peer: peer, id: id) else { return }
        guard canEditNote(row) else {
            errorText = "This note can not be changed."
            return
        }
        let body = LinkClean.cleanLinks(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard body.utf8.count <= Cha7Protocol.maxTextBytes else {
            errorText = "Message is over 10 KB."
            return
        }
        guard !body.isEmpty else {
            errorText = "Message is empty."
            return
        }
        row.text = body
        row.edited = DeviceClock.now()
        draft.clear()
        put(row)
        refreshLast(peer)
        // My other devices take the edit whenever it comes.
        await syncToSelf(.edit(peer: peer, id: id, text: body))
    }

    /// Deletes a note here and on my other devices: nobody else has it, so
    /// there is no "for everyone" to ask for (the web's `deleteForMe` in the
    /// notes, which also syncs the delete).
    func deleteNote(id: String) async {
        guard let store, let peer = openPeer, isNotes(peer),
              let row = try? store.message(peer: peer, id: id) else { return }
        var wiped = row
        wiped.text = ""
        wiped.media = nil
        wiped.reply = nil
        wiped.edited = nil
        wiped.once = nil
        wiped.reactMe = nil
        wiped.reactThem = nil
        wiped.deleted = true
        put(wiped)
        refreshLast(peer)
        await syncToSelf(.delete(peer: peer, id: id))
    }

    /// Ticks one box of a note: the text changes and the note is rewritten,
    /// so the tick travels to my other devices (the web's `tickTask`).
    func tickTask(peer: String, id: String, box: Int) async {
        guard let store, let row = try? store.message(peer: peer, id: id) else { return }
        guard let next = toggleTask(row.text, box) else { return }
        await editNote(to: peer, id: id, text: next)
    }

    /// The text that goes out of the composer when the todo switch is on:
    /// every line typed becomes a task (the web's `todoText`).
    func todoDraft(_ text: String) -> String {
        isNotes(openPeer) ? todoText(text) : text
    }
}