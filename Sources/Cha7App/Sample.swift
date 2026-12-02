// The data the app draws itself with.
//
// The window is drawn from the database, and a fresh account has no chats: so
// the picture modes (the render and the snapshot) fill a throwaway database
// with what a real account looks like after a day of talking. It is the only
// fake data in the app, and it never touches the real database.

import AppKit
import Foundation
import Cha7Core

enum Sample {
    /// The sample photo's own blob id (`populate` writes the row that names it).
    static let photoBlobId = "blobid0000000000000000"

    /// A picture for the sample chat: the file the media stage writes, made
    /// here so the app's own picture shows a photo and not only the words
    /// "loading". An atardecer, as the caption says: a warm band at the bottom,
    /// a cool one at the top.
    static func sunset() -> Data? {
        let size = NSSize(width: 800, height: 600)
        let image = NSImage(size: size)
        image.lockFocus()
        let gradient = NSGradient(colors: [NSColor(calibratedRed: 0.16, green: 0.20, blue: 0.36, alpha: 1),
                                           NSColor(calibratedRed: 0.95, green: 0.55, blue: 0.24, alpha: 1),
                                           NSColor(calibratedRed: 0.85, green: 0.26, blue: 0.20, alpha: 1)])
        gradient?.draw(in: NSRect(origin: .zero, size: size), angle: 90)
        NSColor(calibratedWhite: 1, alpha: 0.9).setFill()
        NSBezierPath(ovalIn: NSRect(x: 330, y: 150, width: 140, height: 140)).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
    /// Two chats, a request, and a chat with messages in it.
    static func populate(_ store: Store) {
        let now = Date().millisSinceEpoch
        let day: Double = 24 * 3600 * 1000
        _ = try? store.save(Contact(pub: "peerA", name: "Ann García", status: .accepted, added: now - 30 * day,
                                    lastTs: now - 30_000, lastText: "¿vienes a buscarlas?", unread: 2))
        _ = try? store.save(Contact(pub: "peerB", name: "Bob", alias: "Beto", status: .accepted, added: now - 12 * day,
                                    lastTs: now - 3_600_000, lastText: "mañana a las 10?", lastOut: true,
                                    unread: 1, pinned: true))
        _ = try? store.save(Contact(pub: "peerC", name: "Carla", status: .request, added: now - 600_000,
                                    lastText: "hola, soy Carla", unread: 1))
        _ = try? store.save(Contact(pub: "peerD", name: "Dani", status: .accepted, added: now - 40 * day,
                                    lastTs: now - 4 * day, lastText: "nos vemos el jueves", muted: true))
        // The open chat: a text, an answer, and a photo.
        _ = try? store.save(Message(peer: "peerA", id: "m1", out: false, ts: now - 180_000,
                                    status: .seen, type: "text", kind: .text,
                                    text: "¿nos vemos a las 8? en https://cha7.pages.dev/x"))
        _ = try? store.save(Message(peer: "peerA", id: "m2", out: true, ts: now - 120_000,
                                    status: .read, type: "text", kind: .text,
                                    text: "sí, *allí* estaré — con `código`"))
        // Two rows are unread: the photo and the line after it, which is what
        // the contact's count says. `lastText` is the preview the planner writes
        // for the newest of them.
        _ = try? store.save(Message(peer: "peerA", id: "m3", out: false, ts: now - 60_000,
                                    status: .received, type: "media", kind: .image,
                                    text: "atardecer",
                                    media: MediaMeta(id: "blobid0000000000000000",
                                                    key: String(repeating: "k", count: 43),
                                                    nb: String(repeating: "n", count: 22),
                                                    n: 3, size: 4_000_000,
                                                    kind: .image, mime: "image/jpeg", w: 800, h: 600)))
        _ = try? store.save(Message(peer: "peerA", id: "m4", out: false, ts: now - 30_000,
                                    status: .received, type: "text", kind: .text,
                                    text: "¿vienes a buscarlas?"))
        // An album of three photos picked together, sharing an album id: the
        // log draws them as one grid, the lead photo carrying the caption.
        let albumAl = "albumsample00000000000"
        for n in 1...3 {
            let blobId = "sample000000000000000" + String(n)
            let key = String(repeating: "k", count: 43)
            let nb = String(repeating: "n", count: 22)
            let row = Message(peer: "peerA", id: "m6\(n)", out: false, ts: now - 10_000 + Double(n) * 5_000,
                              status: .seen, type: "media", kind: .image,
                              text: n == 1 ? "atardecer x3" : "",
                              media: MediaMeta(id: blobId, key: key, nb: nb, n: 3,
                                               size: 4_200_000, kind: .image,
                                               mime: "image/jpeg", w: 800, h: 600))
            // The body is the wire payload as the sender sealed it: written
            // by hand, like the web's own sample data would, so the album id
            // is read back the same way a received album is.
            let body = "{\"t\":\"media\",\"kind\":\"image\",\"name\":\"atardecer\",\"blob\":{\"id\":\"" + blobId + "\",\"key\":\"" + key + "\",\"nb\":\"" + nb + "\",\"n\":3,\"size\":4200000},\"mime\":\"image/jpeg\",\"w\":800,\"h\":600,\"al\":\"" + albumAl + "\"}"
            _ = try? store.save(row, body: body)
        }
        // A view-once message of theirs, still closed: the bubble says what it
        // was and nothing else, and one tap opens it.
        _ = try? store.save(Message(peer: "peerA", id: "m5", out: false, ts: now - 10_000,
                                    status: .received, type: "media", kind: .image,
                                    text: "esto se borra",
                                    media: MediaMeta(id: "blobid0000000000000001",
                                                    key: String(repeating: "k", count: 43),
                                                    nb: String(repeating: "n", count: 22),
                                                    n: 1, size: 120_000,
                                                    kind: .image, mime: "image/jpeg", w: 800, h: 600),
                                    once: OnceInfo(st: .closed, k: .image)))
    }
}
