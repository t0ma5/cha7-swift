// The search in the open chat (the web's `Ctrl/Cmd+F`).
//
// The web client has a search bar over the log: the words you type are found
// in the chat, a counter says which one you are on, and two buttons walk
// through the hits. It is the same search in the native app, with one honest
// difference: the web scans the whole database of this chat, while the native
// app searches the page it has loaded (the newest 200 rows) — the rows it can
// also scroll to. The counter therefore says how many hits are in the loaded
// page, and that is what it means.

import Foundation
import SwiftUI

extension AppModel {
    /// The counter the web shows: `{n} / {total}`, or nothing while the box
    /// is empty.
    var searchCounter: String? {
        guard !chatSearchText.isEmpty else { return nil }
        guard !chatSearchHits.isEmpty else { return "None" }
        return "\(chatSearchIndex + 1) / \(chatSearchHits.count)"
    }

    /// The search bar opens.
    func openSearch() {
        chatSearchVisible = true
        if chatSearchText.isEmpty { chatSearchHits = []; chatSearchIndex = -1 }
    }

    /// It closes, and the chat is a chat again.
    func closeSearch() {
        chatSearchVisible = false
        chatSearchText = ""
        chatSearchHits = []
        chatSearchIndex = -1
    }

    /// What was typed changes what is found.
    func searchFor(_ text: String) {
        chatSearchText = text
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else {
            chatSearchHits = []
            chatSearchIndex = -1
            return
        }
        // The words of the row: its text (a caption for a photo) and the name
        // of its file. Case does not matter, as in the web's own filter.
        let needle = words.lowercased()
        chatSearchHits = messages.filter { row in
            let body = (row.text + " " + (row.media?.fname ?? "")).lowercased()
            return body.contains(needle)
        }.map { $0.id }
        chatSearchIndex = chatSearchHits.isEmpty ? -1 : 0
    }

    /// The next hit (and the first, when it was the last one).
    func searchNext() {
        guard !chatSearchHits.isEmpty else { return }
        chatSearchIndex = (chatSearchIndex + 1) % chatSearchHits.count
    }

    /// The previous one (and the last, when it was the first).
    func searchPrevious() {
        guard !chatSearchHits.isEmpty else { return }
        chatSearchIndex = (chatSearchIndex - 1 + chatSearchHits.count) % chatSearchHits.count
    }

    /// The id of the hit the counter is on, if any.
    var currentSearchHit: String? {
        guard chatSearchIndex >= 0, chatSearchIndex < chatSearchHits.count else { return nil }
        return chatSearchHits[chatSearchIndex]
    }
}

extension AppModel {
    /// The message the log has to scroll to (the web: tapping a quote scrolls
    /// to the message it quotes and flashes it). The window watches this and
    /// does the scrolling; whoever asks for it only says which row.

    /// Ask the log to bring a message on screen.
    func scroll(to id: String) {
        scrollToMessageId = id
    }
}
