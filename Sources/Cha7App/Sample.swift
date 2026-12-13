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

    /// The keys of the sample chats: real base64url keys, because a key that
    /// is not a key cannot have a safety number (and the picture of that
    /// screen has to show one).
    static let peerAKey = "DLf31VsQHx-f78lltaYHgTycvuSylZwxGZj9tqLlWGY"
    static let peerBKey = "C2gHTIL0zw0dr6H2cLwzVn-cAZnCvI_cARK0dBXUAvM"
    static let peerCKey = "EoShIlmm9vEQID3JL1GElfDSf6Cs5kHCmQCldKRlYl0"
    static let peerDKey = "HPFqEBQA6CRyZsvNsTs3scLoXgAi17UigXNMqPWW-ro"
    /// Two more chats, so the list has enough of them for the tabs to show
    /// (the web's `TAB_MIN_CHATS`: six chats on, archived ones counted).
    static let peerEKey = "K7d9Qm2LxA5vB8nC0rT3wY6uI9oP1sD4fG7hJ2kL5mN"
    static let peerFKey = "Z4xC7vB2nM6qR9tW3yH5jK1lP8sD0fG4aU7bN2cV5eT"
    /// The id of the sample group that waits for my answer: twenty-two
    /// characters, like a message id.
    static let inviteGroupId = "BBBBBBBBBBBBBBBBBBBBBB"
    /// The id of the sample group: twenty-two characters, like a message id
    /// and not like a contact's key.
    static let groupId = "AAAAAAAAAAAAAAAAAAAAAA"

    /// A picture for the sample chat: the file the media stage writes, made
    /// here so the app's own picture shows a photo and not only the words
    /// "loading". A sunset, as the caption says: a warm band at the bottom,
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
    /// A group chat: me and two contacts, the line that says who made it,
    /// and a word from each of the others.
    ///
    /// The picture of it shows what a group looks like: the name of the
    /// sender over its bubble, with that member's colour, and the line the
    /// chat says about itself.
    static func populateGroup(_ store: Store, me: String) {
        let now = Date().millisSinceEpoch
        let gid = Sample.groupId
        let members = [me, Sample.peerAKey, Sample.peerBKey]
        let group = GroupInfo(id: gid, name: "Trip", members: members, owner: me, ver: 1,
                              sig: Base64URL.encode(Data(repeating: 7, count: 86)))
        _ = try? store.save(Contact(pub: gid, name: "Trip", status: .accepted,
                                    added: now - 2 * 3600_000,
                                    lastTs: now - 100_000,
                                    lastText: "ok, see you at the square",
                                    lastOut: true, group: group))
        // The line that says who made the group.
        _ = try? store.save(Message(peer: gid, id: Groups.sysId(ver: 1, tag: "0"), out: false,
                                    ts: now - 2 * 3600_000, status: .seen, sys: .create(by: me)))
        // And a word from each of the others.
        _ = try? store.save(Message(peer: gid, id: "g1", out: false, sender: Sample.peerAKey,
                                    ts: now - 600_000, status: .received, type: "text", kind: .text,
                                    text: "Shall we leave at 8?"))
        _ = try? store.save(Message(peer: gid, id: "g2", out: false, sender: Sample.peerBKey,
                                    ts: now - 300_000, status: .received, type: "text", kind: .text,
                                    text: "I'll bring the map"))
        // My own message in the group: what it did with each member's copy
        // is what the ticks say ("Read by 2 of 2").
        var mine = Message(peer: gid, id: "g3", out: true, sender: me,
                           ts: now - 100_000, status: .read, type: "text", kind: .text,
                           text: "ok, see you at the square")
        mine.mem = [Sample.peerAKey: MemberState(st: "sent", d: now - 90_000, r: now - 60_000),
                    Sample.peerBKey: MemberState(st: "sent", d: now - 95_000, r: now - 70_000)]
        _ = try? store.save(mine)
    }

    /// A group that waits for my answer: someone added me, and nobody is told
    /// until I say yes.
    ///
    /// The picture of it shows the invitation: the bar with Join and Ignore over
    /// a log that is empty, because nothing of that group arrived.
    static func populateInvite(_ store: Store, me: String) {
        let now = Date().millisSinceEpoch
        let gid = Sample.inviteGroupId
        let state = GroupState(id: gid, name: "Movie night", members: [Sample.peerAKey, me, Sample.peerDKey],
                               owner: Sample.peerAKey, ver: 2,
                               sig: Base64URL.encode(Data(repeating: 9, count: 86)))
        var group = GroupInfo(id: gid, name: "Cine", members: state.members, owner: state.owner,
                              ver: state.ver, sig: state.sig)
        group.out = "invited"
        group.invite = GroupInvite(state: state, by: Sample.peerAKey, at: now - 60_000)
        _ = try? store.save(Contact(pub: gid, name: "Movie night", status: .accepted,
                                    added: now - 60_000, lastTs: now - 60_000,
                                    lastText: "Ann García added you", group: group))
    }

    /// Two chats, a request, and a chat with messages in it.
    static func populate(_ store: Store) {
        let now = Date().millisSinceEpoch
        let day: Double = 24 * 3600 * 1000
        // The safety number of this one was compared already: the tick shows
        // next to the name, in the list and in the chat's header.
        _ = try? store.save(Contact(pub: Sample.peerAKey, name: "Ann García", status: .accepted, added: now - 30 * day,
                                    lastTs: now - 30_000, lastText: "are you coming to pick them up?", unread: 2,
                                    verified: true))
        _ = try? store.save(Contact(pub: Sample.peerBKey, name: "Bob", alias: "Rob", status: .accepted, added: now - 12 * day,
                                    lastTs: now - 3_600_000, lastText: "tomorrow at 10?", lastOut: true,
                                    unread: 1, pinned: true))
        _ = try? store.save(Contact(pub: Sample.peerCKey, name: "Carla", status: .request, added: now - 600_000,
                                    lastText: "hi, I'm Carla", unread: 1))
        _ = try? store.save(Contact(pub: Sample.peerDKey, name: "Dani", status: .accepted, added: now - 40 * day,
                                    lastTs: now - 4 * day, lastText: "see you on Thursday", muted: true))
        // Two more chats, so the tabs above the list show (the web's rule:
        // six chats on, and the archived ones count).
        _ = try? store.save(Contact(pub: Sample.peerEKey, name: "Eva", status: .accepted, added: now - 20 * day,
                                    lastTs: now - 2 * day, lastText: "I'll send you the book"))
        _ = try? store.save(Contact(pub: Sample.peerFKey, name: "Nico", status: .accepted, added: now - 8 * day,
                                    lastTs: now - 5 * day, lastText: "it's at the bar downstairs"))
        // The open chat: a text, an answer, and a photo.
        _ = try? store.save(Message(peer: Sample.peerAKey, id: "m1", out: false, ts: now - 180_000,
                                    status: .seen, type: "text", kind: .text,
                                    text: "shall we meet at 8? at https://cha7.pages.dev/x"))
        _ = try? store.save(Message(peer: Sample.peerAKey, id: "m2", out: true, ts: now - 120_000,
                                    status: .read, type: "text", kind: .text,
                                    text: "yes, I'll be *there* — with `code`",
                                    rc: ReceiptTimes(d: now - 115_000, r: now - 110_000)))
        // Two rows are unread: the photo and the line after it, which is what
        // the contact's count says. `lastText` is the preview the planner writes
        // for the newest of them.
        _ = try? store.save(Message(peer: Sample.peerAKey, id: "m3", out: false, ts: now - 60_000,
                                    status: .received, type: "media", kind: .image,
                                    text: "sunset",
                                    media: MediaMeta(id: "blobid0000000000000000",
                                                    key: String(repeating: "k", count: 43),
                                                    nb: String(repeating: "n", count: 22),
                                                    n: 3, size: 4_000_000,
                                                    kind: .image, mime: "image/jpeg", w: 800, h: 600)))
        _ = try? store.save(Message(peer: Sample.peerAKey, id: "m4", out: false, ts: now - 30_000,
                                    status: .received, type: "text", kind: .text,
                                    text: "are you coming to pick them up?",
                                    // A reaction of theirs and mine: the pill under
                                    // the bubble shows the old-school emoticons.
                                    reactMe: "\u{1F44D}", reactThem: "\u{1F44D}"))
        // A message that is only one emoji: it is drawn large and without a
        // bubble (the web's `big`).
        _ = try? store.save(Message(peer: Sample.peerAKey, id: "m7", out: true, ts: now - 25_000,
                                    status: .read, type: "text", kind: .text,
                                    text: "\u{1F605}"))
        // A link to a known site: it is drawn as the site's label ("YouTube ·
        // video") instead of the address.
        _ = try? store.save(Message(peer: Sample.peerAKey, id: "m8", out: false, ts: now - 22_000,
                                    status: .received, type: "text", kind: .text,
                                    text: "look at https://www.youtube.com/watch?v=dQw4w9WgXcQ"))
        // An album of three photos picked together, sharing an album id: the
        // log draws them as one grid, the lead photo carrying the caption.
        let albumAl = "albumsample00000000000"
        for n in 1...3 {
            let blobId = "sample000000000000000" + String(n)
            let key = String(repeating: "k", count: 43)
            let nb = String(repeating: "n", count: 22)
            let row = Message(peer: Sample.peerAKey, id: "m6\(n)", out: false, ts: now - 10_000 + Double(n) * 5_000,
                              status: .seen, type: "media", kind: .image,
                              text: n == 1 ? "sunset x3" : "",
                              media: MediaMeta(id: blobId, key: key, nb: nb, n: 3,
                                               size: 4_200_000, kind: .image,
                                               mime: "image/jpeg", w: 800, h: 600))
            // The body is the wire payload as the sender sealed it: written
            // by hand, like the web's own sample data would, so the album id
            // is read back the same way a received album is.
            let body = "{\"t\":\"media\",\"kind\":\"image\",\"name\":\"sunset\",\"blob\":{\"id\":\"" + blobId + "\",\"key\":\"" + key + "\",\"nb\":\"" + nb + "\",\"n\":3,\"size\":4200000},\"mime\":\"image/jpeg\",\"w\":800,\"h\":600,\"al\":\"" + albumAl + "\"}"
            _ = try? store.save(row, body: body)
        }
        // A view-once message of theirs, still closed: the bubble says what it
        // was and nothing else, and one tap opens it.
        _ = try? store.save(Message(peer: Sample.peerAKey, id: "m5", out: false, ts: now - 10_000,
                                    status: .received, type: "media", kind: .image,
                                    text: "this one disappears",
                                    media: MediaMeta(id: "blobid0000000000000001",
                                                    key: String(repeating: "k", count: 43),
                                                    nb: String(repeating: "n", count: 22),
                                                    n: 1, size: 120_000,
                                                    kind: .image, mime: "image/jpeg", w: 800, h: 600),
                                    once: OnceInfo(st: .closed, k: .image)))
    }

    /// The admin's usage card, with the numbers a real answer would carry: the
    /// picture of that panel is the only proof that the card draws.
    static func usage() -> Net.TodayUsage {
        let now = Date().millisSinceEpoch
        return Net.TodayUsage(
            setup: true,
            at: Int64(now),
            lines: [
                UsageLine(key: .requests, used: 12_345, limit: 100_000),
                UsageLine(key: .doRequests, used: 8_765, limit: 100_000),
                UsageLine(key: .rowsRead, used: 120_000, limit: 5_000_000),
                UsageLine(key: .rowsWritten, used: 3_210, limit: 100_000),
                UsageLine(key: .storedBytes, used: 1_500_000_000, limit: 5_000_000_000),
            ],
            parts: UsageParts(worker: 9_000, pages: 3_345, own: 2_100,
                              scripts: [UsageScript(name: "pages-worker--abc-production", requests: 2_100),
                                        UsageScript(name: "pages-worker--def-production", requests: 1_245)],
                              ownScript: "pages-worker--abc-production"),
            turn: UsageTurn(used: 320_000_000_000, limit: 1_000_000_000_000),
            own: UsageOwn(members: 3, registryReads: 120, registryReadLimit: 1_000, inboxReadLimit: 500),
            store: UsageStore(db: 12_500_000, msgs: 42, msgBytes: 180_000, files: 7, fileBytes: 4_200_000,
                              oldest: Int64(now - 5 * 3_600_000), idle: 1, asked: 3, answered: 2))
    }

}
