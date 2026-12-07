// The gallery of one chat ("Shared in this chat"): the photos, the audio, the
// files and the links of one conversation, with a button on every row that
// brings the chat back to the message that row holds.
//
// The web client has it in `components/MediaGallery.svelte`, reading the WHOLE
// stored history of the chat (`listMedia` and `listWithLinks` in db.ts) and
// not only the page the chat window happens to hold. This port reads the same
// history from its own store (`Store.allMessages`), skips the rows the web
// skips (deleted ones, and view-once ones: never in the gallery), and shows
// the four tabs the web shows.
//
// The "Show in chat" button does what the web's `reveal` does: the message is
// brought into the window the chat holds (the window moves to it, the web's
// `loadAround`), and the log is then asked to scroll to it - the same
// `scroll(to:)` a quote and a search hit use.

import Foundation
import Cha7Core

/// One media message of a chat, as the gallery shows it.
struct GalleryMedia: Identifiable, Sendable {
    /// The message itself: the row of the gallery IS the message.
    let message: Message
    var id: String { message.id }
    /// The file it holds.
    var media: MediaMeta? { message.media }
}

/// One link of one message: a message can hold several.
struct GalleryLink: Identifiable, Sendable {
    /// The message that holds the link.
    let message: Message
    /// Which link of that message this is (0 is the first).
    let index: Int
    /// The address itself, as it was written.
    let href: String
    /// The link and its place in the message: what tells two links apart.
    var id: String { message.id + ":" + String(index) }
}

/// Everything the gallery of one chat shows.
struct GalleryContent: Sendable {
    /// How many media rows the gallery shows at most (the web's `listMedia`
    /// stops at a thousand).
    static let mediaLimit = 1000
    /// How many messages with links the gallery reads at most (the web's
    /// `listWithLinks` stops at a thousand).
    static let linkLimit = 1000

    /// The photo messages, newest first.
    var photos: [GalleryMedia] = []
    /// The audio messages, newest first.
    var audio: [GalleryMedia] = []
    /// The file messages, newest first.
    var files: [GalleryMedia] = []
    /// The links of the chat's texts, newest first.
    var links: [GalleryLink] = []
}

extension AppModel {
    /// The gallery of one chat: its photos, its audio, its files and its
    /// links, newest first, over the WHOLE stored history of that chat.
    ///
    /// The rows the web skips are skipped here too: a deleted row, and a
    /// view-once one (never in the gallery).
    ///
    /// The reading happens off the main thread: a chat with thousands of rows
    /// must not stop the window while the gallery opens.
    func galleryContent(peer: String) async -> GalleryContent {
        var content = GalleryContent()
        guard let store = store else { return content }
        let rows = await Task.detached(priority: .userInitiated) {
            (try? store.allMessages(peer: peer)) ?? []
        }.value
        // The web stops at a thousand rows of each kind (`listMedia` and
        // `listWithLinks`); so does this.
        var mediaRows = 0
        var linkRows = 0
        for message in rows.reversed() {
            // A deleted row is not there, and neither is a view-once one.
            guard !message.deleted, message.once == nil else { continue }
            if let media = message.media, mediaRows < GalleryContent.mediaLimit {
                mediaRows += 1
                let item = GalleryMedia(message: message)
                switch media.kind {
                case .image: content.photos.append(item)
                case .audio: content.audio.append(item)
                case .file: content.files.append(item)
                case .video: break
                }
            }
            // The links of a text are the ones the chat itself draws as links
            // (the web's `linksOf`): not the ones inside code or a spoiler.
            let hrefs = Cha7Core.linksOf(message.text)
            if !hrefs.isEmpty, linkRows < GalleryContent.linkLimit {
                linkRows += 1
                for (index, href) in hrefs.enumerated() {
                    content.links.append(GalleryLink(message: message, index: index, href: href))
                }
            }
        }
        return content
    }

    /// Brings a message of the open chat on screen: the gallery's "Show in
    /// chat".
    ///
    /// The message can be older than the window the chat holds, so the window
    /// is moved to it first (the web's `loadAround`), and the log is then
    /// asked to scroll to it.
    func showInChat(peer: String, messageId: String) {
        Task { @MainActor in
            if !messages.contains(where: { $0.id == messageId }) {
                loadWindow(around: messageId, peer: peer)
            }
            // The rows have to be on screen before the log can scroll to one.
            try? await Task.sleep(for: .milliseconds(80))
            scroll(to: messageId)
        }
    }

    /// The page of the chat around one message (the web's `loadAround`): the
    /// message and the rows around it, oldest first.
    private func loadWindow(around messageId: String, peer: String) {
        guard let store, let at = try? store.message(peer: peer, id: messageId) else { return }
        let cursor = ChatCursor(ts: at.ts, id: at.id)
        let older = (try? store.listMessagesBefore(peer: peer, cursor: cursor, limit: 100)) ?? []
        let newer = (try? store.listMessagesNewerThan(peer: peer, cursor: cursor, limit: 100)) ?? []
        messages = older + [at] + newer
    }
}
