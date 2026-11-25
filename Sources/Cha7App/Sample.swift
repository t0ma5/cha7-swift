// The data the app draws itself with.
//
// The window is drawn from the database, and a fresh account has no chats: so
// the picture modes (the render and the snapshot) fill a throwaway database
// with what a real account looks like after a day of talking. It is the only
// fake data in the app, and it never touches the real database.

import Foundation
import Cha7Core

enum Sample {
    /// Two chats, a request, and a chat with messages in it.
    static func populate(_ store: Store) {
        let now = Date().millisSinceEpoch
        let day: Double = 24 * 3600 * 1000
        _ = try? store.save(Contact(pub: "peerA", name: "Ann García", status: .accepted, added: now - 30 * day,
                                    lastTs: now - 60_000, lastText: "Photo: atardecer", unread: 2))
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
        _ = try? store.save(Message(peer: "peerA", id: "m3", out: false, ts: now - 60_000,
                                    status: .received, type: "media", kind: .image,
                                    text: "atardecer",
                                    media: MediaMeta(id: "blobid0000000000000000",
                                                    key: String(repeating: "k", count: 43),
                                                    nb: String(repeating: "n", count: 22),
                                                    n: 3, size: 4_000_000,
                                                    kind: .image, mime: "image/jpeg", w: 800, h: 600)))
    }
}
