// "Notes": the chat with myself.
//
// A chat with my own key: nobody else has it, and my other devices do. The
// web client's `web/src/lib/chats.svelte.ts` (NOTES_NAME, isNotes,
// ensureNotes) and the rules that follow from it. This file is the part of
// it that needs no window: the name, when the chat exists, what may be done
// in it, and how it sits in the list.

import Foundation

/// The name of the chat with myself (the web's `NOTES_NAME`).
public let NOTES_NAME = "Notes"
/// The names it had before: a chat still called so is renamed (the web's
/// `OLD_NOTES_NAMES`).
public let OLD_NOTES_NAMES = ["Saved Messages", "Notes to self"]
/// What the chat says about itself the first time (the web's `ensureNotes`).
public let NOTES_FIRST_TEXT = "Messages to yourself, on all your devices"

/// The chat with myself: a chat with my own key (the web's `isNotes`).
public func isNotes(_ pub: String?, _ me: String) -> Bool {
    guard let pub else { return false }
    return pub == me
}

/// The row of the notes chat, when it does not exist yet: my own key, the
/// name, accepted, pinned (it goes first among the pinned chats) and the one
/// line that says what it is. The web's `ensureNotes`.
public func notesContact(_ me: String, now: Double) -> Contact {
    Contact(pub: me, name: NOTES_NAME, status: .accepted, added: now,
            lastText: NOTES_FIRST_TEXT, pinned: true)
}

/// The name the notes chat has to show: the one I chose, or the default. A
/// name that is one of the old defaults is renamed to "Notes"; a name I
/// chose stays.
public func notesName(_ name: String) -> String {
    OLD_NOTES_NAMES.contains(name) ? NOTES_NAME : name
}

/// The order of the chat list: pinned first, my notes first among the pinned
/// (unpinned, they sort like any chat), then by what arrived last.
/// The web's `chats.svelte.ts:441`.
public func chatListOrder(_ a: Contact, _ b: Contact, _ me: String) -> Bool {
    if a.pinned != b.pinned { return a.pinned }
    if a.pinned {
        let an = isNotes(a.pub, me)
        let bn = isNotes(b.pub, me)
        if an != bn { return an }
    }
    return a.lastTs > b.lastTs
}