// The search in the open chat (the web's `Ctrl/Cmd+F`).
//
// The web client has a search bar over the log: the words you type are found
// in the chat, a counter says which one is on, and two buttons walk through
// the hits. It is the same search in the native app, with one difference in
// how it is done: the web scans the whole database of this chat in the
// background (IndexedDB) while the loaded window answers at once, and the
// counter says "…" while the scan runs. This one does the same: the loaded
// page answers at once, and the whole stored history is scanned behind it
// (one statement per page, the same paging the chat window uses).

import Foundation
import SwiftUI
import Cha7Core

extension AppModel {
    /// The counter the web shows: `{n}/{total}`, "…" while the whole
    /// history is being scanned, or nothing while the box is empty. The web
    /// writes it without spaces around the slash.
    var searchCounter: String? {
        guard !chatSearchText.isEmpty else { return nil }
        if searchScanning { return "…" }
        guard !chatSearchHits.isEmpty else { return "None" }
        return "\(chatSearchIndex + 1)/\(searchTotal)"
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
        searchScanning = false
        searchTotal = 0
    }

    /// What was typed changes what is found.
    ///
    /// The loaded page answers at once; the whole stored history is scanned
    /// after it, and the counter says "…" until that scan lands (the web's
    /// `searchHistory`).
    func searchFor(_ text: String) {
        chatSearchText = text
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else {
            chatSearchHits = []
            chatSearchIndex = -1
            searchTotal = 0
            searchScanning = false
            return
        }
        // The words of the row: its text (a caption for a photo) and the name
        // of its file. Case does not matter, as in the web's own filter, and
        // a deleted or view-once message is never found.
        let needle = words.lowercased()
        chatSearchHits = messages.filter { Store.isSearchHit($0, needle) }.map { $0.id }
        chatSearchIndex = chatSearchHits.isEmpty ? -1 : 0
        searchTotal = chatSearchHits.count
        searchScanning = true
        let peer = openPeer
        Task { @MainActor [weak self] in
            guard let self, let peer, let store = self.store else { return }
            let ids = (try? store.searchMessages(peer: peer, query: words)) ?? []
            // Another word came while the scan ran: these are not its hits.
            guard self.chatSearchText == text else { return }
            self.chatSearchHits = ids
            self.searchTotal = ids.count
            self.chatSearchIndex = ids.isEmpty ? -1 : 0
            self.searchScanning = false
        }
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
