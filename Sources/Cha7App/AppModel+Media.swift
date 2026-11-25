// The files, from the server to the disk.
//
// The planner says "fetch this row's file" (`BatchEffect.fetch`), and this is
// what happens next: the chunks come down one by one, they are opened with
// the file's own key, and the file is written whole. Then the row is told
// that it is here (`have`), and the bubble can draw it.
//
// The download is a download from MY inbox: the file of a message that was
// sent to me lies in my own inbox, and the signature that asks for it is
// mine. (A file shared with a group lives in the owner's inbox, and that one
// needs the membership certificate — the certificate stage is not here yet.)
//
// A file that is not on the server any more is not an error to shout about:
// the web client says "No longer on the server" and leaves the row as it is,
// so the message is still there and the file is simply not here.

import Foundation
import Cha7Core

extension AppModel {
    /// The file of a message: fetched, opened and written.
    ///
    /// The row is updated at the end, and only if the file is really here: a
    /// row that says it has a file it does not have is worse than a row that
    /// says it does not.
    func fetchMedia(_ message: Message) async {
        guard let media = message.media, !media.have else { return }
        guard let identity, let net, let mediaStore else { return }
        // The file is in my own inbox: the message was sent to me.
        let at = media.at ?? identity.publicKeyB64
        var chunks: [Data] = []
        for index in 0..<media.n {
            let answer = await net.blobGet(me: identity, cert: "", at: at, id: media.id, index: index)
            switch answer {
            case .chunk(let data):
                chunks.append(data)
            case .gone:
                // It is gone from the server: the row keeps saying that it has
                // a file, and the screen says it is not here.
                return
            case .error:
                return
            }
        }
        let bytes: Data
        do {
            bytes = try MediaFile.open(chunks: chunks, ref: media.blob)
        } catch {
            return
        }
        do {
            try mediaStore.store(bytes, for: media.id)
        } catch {
            return
        }
        // And now the row says so.
        if let store, var row = try? store.message(peer: message.peer, id: message.id), var m = row.media {
            m.have = true
            row.media = m
            _ = try? store.save(row)
        }
        reload()
    }
}
