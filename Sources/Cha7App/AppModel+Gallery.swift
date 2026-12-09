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

/// How much "Clean up" would free in one chat, per kind (the web's
/// `mediaStats`).
struct GalleryCleanStats: Equatable {
    /// One kind: how many files, and how many bytes.
    struct Count: Equatable {
        var n: Int = 0
        var bytes: Int = 0
    }

    var photo = Count()
    var video = Count()
    var audio = Count()
    var file = Count()

    /// Adds one file of a kind.
    mutating func add(_ kind: MediaKind, bytes: Int) {
        switch kind {
        case .image: photo.n += 1; photo.bytes += bytes
        case .video: video.n += 1; video.bytes += bytes
        case .audio: audio.n += 1; audio.bytes += bytes
        case .file: file.n += 1; file.bytes += bytes
        }
    }

    /// The count of one kind (the web's `sumOf` for a single kind).
    func count(of kind: MediaKind) -> Count {
        switch kind {
        case .image: return photo
        case .video: return video
        case .audio: return audio
        case .file: return file
        }
    }

    /// The count of a choice of kinds (the web's `sumOf`).
    func count(of kinds: Set<MediaKind>) -> Count {
        var total = Count()
        for kind in kinds {
            let one = count(of: kind)
            total.n += one.n
            total.bytes += one.bytes
        }
        return total
    }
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
    /// The video messages, newest first.
    var videos: [GalleryMedia] = []
    /// The audio messages, newest first.
    var audio: [GalleryMedia] = []
    /// The file messages, newest first.
    var files: [GalleryMedia] = []
    /// The links of the chat's texts, newest first.
    var links: [GalleryLink] = []
}

extension AppModel {
    /// The gallery of one chat: its photos, its videos, its audio, its files
    /// and its links, newest first, over the WHOLE stored history of that chat.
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
                case .video: content.videos.append(item)
                case .audio: content.audio.append(item)
                case .file: content.files.append(item)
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

    // ---------- "Clean up" ----------

    /// What "Clean up" would free in one chat, per kind (the web's
    /// `mediaStats`): the files this device holds and their size.
    func galleryMediaStats(peer: String) async -> GalleryCleanStats? {
        var stats = GalleryCleanStats()
        guard let store else { return nil }
        let rows = await Task.detached(priority: .userInitiated) {
            (try? store.allMessages(peer: peer)) ?? []
        }.value
        for message in rows {
            guard let media = message.media, cleanable(message, media) else { continue }
            stats.add(media.kind, bytes: media.size)
        }
        return stats
    }

    /// "Clean up": takes this chat's stored files of these kinds off this
    /// device (the web's `cleanMedia`).
    ///
    /// The messages stay and say "Removed from this device". Nothing else
    /// is touched: not the server, not my other devices, not the other side.
    /// Returns how many files went.
    @discardableResult
    func cleanGalleryMedia(peer: String, kinds: Set<MediaKind>) async -> Int {
        guard let store, let mediaStore, !kinds.isEmpty else { return 0 }
        let rows = await Task.detached(priority: .userInitiated) {
            (try? store.allMessages(peer: peer)) ?? []
        }.value
        // Every row that holds a file: a file another row keeps is not taken
        // away (the app's own rule for the old-media clean-up).
        var holders: [String: [Message]] = [:]
        for message in rows {
            guard let media = message.media, media.have else { continue }
            holders[media.id, default: []].append(message)
        }
        var gone = 0
        for (fileId, held) in holders {
            let mine = held.filter { message in
                guard let media = message.media, kinds.contains(media.kind) else { return false }
                return cleanable(message, media)
            }
            // Every row that holds this file has to go with it.
            guard !mine.isEmpty, mine.count == held.count else { continue }
            mediaStore.remove(fileId)
            gone += 1
            for message in held { markRemoved(message) }
        }
        // The chat on screen shows the files that are gone.
        if openPeer == peer { loadMessages() }
        return gone
    }

    /// The web's `cleanable`: a stored file that "Clean up" may take off
    /// this device — not a view-once one, not a deleted one, and mine only
    /// when it has gone out.
    private func cleanable(_ message: Message, _ media: MediaMeta) -> Bool {
        guard media.have, !message.deleted, message.once == nil else { return false }
        if message.out && media.uploaded != true { return false }
        return true
    }

    /// One row says its file is gone from this device (the web's
    /// `media.removed`): the message stays, the file is not here any more.
    private func markRemoved(_ message: Message) {
        guard let store, var media = message.media else { return }
        media.have = false
        media.removed = true
        media.error = nil
        media.asked = nil
        var row = message
        row.media = media
        _ = try? store.save(row)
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
