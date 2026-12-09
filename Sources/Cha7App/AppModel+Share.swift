// What another app shared into cha7.
//
// On the web the manifest's `share_target` takes the files and the text, the
// service worker keeps them in a cache of its own on this device, and the
// app reads that cache, empties it, and asks which chat it is for. On a Mac
// the share extension is the one that receives them, and it leaves them in
// the folder both know (see `Cha7Share`).
//
// Nothing of it is sent anywhere before the person picks a chat and taps
// Send there.

import Foundation
import Cha7Core

/// The share that is waiting for a chat to be picked.
final class ShareState: ObservableObject {
    /// What was shared (nil: nothing waits).
    @Published var shared: SharedIn?
}

extension AppModel {
    /// The share that is waiting.
    static let shareState = ShareState()

    /// Takes what was shared out of the folder: read into memory, then
    /// deleted, so it is offered once (the web's `takeShared`).
    ///
    /// nil: nothing waits (or it waited too long and is gone now).
    @MainActor
    func takeShared() -> SharedIn? {
        guard let folder = ShareFolder.url() else { return nil }
        let note = folder.appendingPathComponent("meta.json")
        guard let json = try? String(contentsOf: note, encoding: .utf8),
              let meta = parseShareMeta(json, now: Date().millisSinceEpoch)
        else {
            dropStaleShare()
            return nil
        }
        var files: [SharedFile] = []
        for file in meta.files {
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            files.append(file)
        }
        let text = shareText(title: meta.title, text: meta.text, url: meta.url)
        // It is gone once taken.
        dropStaleShare()
        guard !files.isEmpty || !text.isEmpty else { return nil }
        return SharedIn(files: files, text: text, more: meta.more)
    }

    /// Takes a share that is waiting, if there is one and none is on
    /// screen already.
    @MainActor
    func takeShareIfAny() {
        guard AppModel.shareState.shared == nil else { return }
        if let shared = takeShared() {
            AppModel.shareState.shared = shared
        }
    }

    /// Deletes a share that waited too long (the web's `dropStaleShare`).
    func dropStaleShare() {
        guard let folder = ShareFolder.url() else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// The share goes to a chat: its text is what the message says and its
    /// files are the ones waiting to be sent (the web's `takeFiles`).
    ///
    /// Nothing goes out until the person taps Send in that chat.
    @MainActor
    func shareTo(_ peer: String, shared: SharedIn) async {
        let text = shared.text
        let urls = shared.files.map { URL(fileURLWithPath: $0.path) }
        if urls.count == 1, let url = urls.first {
            if let prepared = try? await prepareMedia(from: url) {
                PendingAttachment.shared.album = []
                PendingAttachment.shared.media = prepared
                // With files, the text is their caption (the web's rule), not
                // a draft of its own.
                PendingAttachment.shared.caption = text
            }
        } else if urls.count > 1 {
            // Several: only the photos pass through (the web's album).
            var photos: [PreparedMedia] = []
            for url in urls {
                guard let prepared = try? await prepareMedia(from: url),
                      prepared.kind == .image else { continue }
                photos.append(prepared)
            }
            if photos.count > Cha7Protocol.maxAlbum {
                photos.removeLast(photos.count - Cha7Protocol.maxAlbum)
            }
            if photos.count >= 2 {
                PendingAttachment.shared.media = nil
                PendingAttachment.shared.album = photos
                PendingAttachment.shared.caption = text
            } else if photos.count == 1 {
                PendingAttachment.shared.album = []
                PendingAttachment.shared.media = photos[0]
                PendingAttachment.shared.caption = text
            }
        }
        // Without files, the text is the message that is waiting to be sent.
        // It is saved BEFORE the chat opens: the composer reads the draft of
        // the chat when it opens, and the saved one is the one it reads.
        if urls.isEmpty, !text.isEmpty {
            drafts[peer] = text
            await saveDraft(text, for: peer)
        }
        openPeer = peer
    }
}
