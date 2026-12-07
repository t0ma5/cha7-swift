// View once: the promise the app keeps.
//
// A message that goes out as view-once is shown to the other side once, and
// then its content is deleted from this device too: the text from the row, the
// file from the media store. What stays is a row that says what it was and
// that it was opened.
//
// Four moments (the web's `once.ts` and `chats.svelte.ts`):
//
//  - the toggle is armed, and the NEXT message carries `once: true`;
//  - the message leaves, and this device drops its own copy of the content
//    (`onceLeft`);
//  - the other side opens it, and this device takes the content out of the
//    database BEFORE showing it (`openOnce`), tells the sender, and tells my
//    other devices;
//  - and a message nobody opened in fourteen days expires (`expireOnce`).
//
// This is the app keeping a promise, not a lock: whoever sees a message can
// photograph the screen, and a modified app can keep what it was sent.

import Foundation
import Cha7Core

@MainActor
extension AppModel {
    /// The content of a view-once message, as it is shown: in memory, because
    /// the copy on the disk is deleted the moment it is opened.
    struct OnceContent: Identifiable {
        /// What it was: a photo, a voice note, a file, words.
        var kind: OnceKind
        /// The words, for a text.
        var text: String
        /// The file's bytes, for a photo, an audio or a file.
        var bytes: Data?
        /// The file's type.
        var mime: String
        /// The file's name.
        var name: String?
        /// The audio's length, in seconds.
        var duration: Double?
        /// The chat this content belongs to, so a reply goes back to the right
        /// chat. A reply in the viewer does not carry the original's quote or
        /// text. It defaults empty for callers that only show the content.
        var peer: String = ""
        /// The sheet's own identity: one content is on screen at a time.
        var id: String { UUID().uuidString }
    }

    /// The view-once hint, the first time the toggle is switched on.
    ///
    /// The web shows it once and then never again (`ONCE_HINT`), and the flag
    /// that says so is kept in the database: it is a fact about this account,
    /// not about this run.
    func showOnceHint() async -> Bool {
        if onceHintShown { return false }
        onceHintShown = true
        if let store { await store.set("onceHintShown", .bool(true)) }
        return true
    }

    /// And the flag is read when the app starts.
    func loadOnceHint() async {
        guard let store else { return }
        onceHintShown = (await store.get("onceHintShown"))?.boolValue == true
    }

    /// Opens a view-once message of theirs.
    ///
    /// The order is the web's (`openOnce`, chats.svelte.ts:2140) and it is the
    /// order that matters: the file comes if it is not here, the content goes
    /// into MEMORY, the row is scrubbed and the file is deleted, and only then
    /// is anything shown. A crash between the scrub and the showing loses the
    /// content, which is the promise: it is shown once.
    func openOnce(_ message: Message) async -> OnceContent? {
        guard let store else { return nil }
        let now = DeviceClock.now()
        guard var row = try? store.message(peer: message.peer, id: message.id),
              let once = row.once, !row.out, !row.deleted, once.st == .closed else { return nil }

        // It is past its time: it expires instead of opening.
        if Once.expired(row, now: now) {
            await expireOnce(row)
            return nil
        }

        var bytes: Data?
        if let media = row.media {
            if !media.have {
                // The file comes first: it is the content.
                await fetchMedia(row)
                guard let fresh = try? store.message(peer: message.peer, id: message.id),
                      let again = fresh.media, again.have else { return nil }
                row = fresh
            }
            guard let files = mediaStore, let file = try? files.load(media.id) else { return nil }
            bytes = file
        }

        // Opened elsewhere in the meantime (another device of mine)? Then not
        // here: the other one already took it.
        guard let fresh = try? store.message(peer: message.peer, id: message.id),
              fresh.once?.st == .closed else { return nil }

        // The row without the content, and the file gone.
        let blob = row.media?.id
        let scrubbed = Once.scrub(fresh, to: .opened, at: now)
        _ = try? store.save(scrubbed)
        if let blob { mediaStore?.remove(blob) }

        // The sender learns it was opened, whatever the read-receipts setting
        // is, and my other devices delete their copy.
        await sendOpenedReceipt(peer: message.peer, id: message.id)
        await sendOpenedSync(peer: message.peer, id: message.id)

        let content = OnceContent(kind: once.k, text: row.text, bytes: bytes,
                                  mime: row.media?.mime ?? "", name: row.media?.fname,
                                  duration: row.media?.dur, peer: message.peer)
        reload()
        return content
    }

    /// A received view-once message nobody opened in time: its content goes and
    /// the row says "Expired" (the web's `expireOnce`).
    func expireOnce(_ message: Message) async {
        guard let store, message.once != nil, !message.out else { return }
        let now = DeviceClock.now()
        guard Once.expired(message, now: now) else { return }
        let blob = message.media?.id
        let scrubbed = Once.scrub(message, to: .expired, at: now)
        _ = try? store.save(scrubbed)
        if let blob { mediaStore?.remove(blob) }
        reload()
    }

    /// The sweep: every received view-once message nobody opened in fourteen
    /// days expires. The web does it at most once a day (`sweepOnce`), and it
    /// walks every message it holds; here it is one query.
    func sweepOnce() async {
        guard let store else { return }
        guard let rows = try? store.onceClosed() else { return }
        for row in rows { await expireOnce(row) }
    }

    /// The sweep, over and over: a day is the web's own rule (the app does it
    /// at most once a day), and the app does it again when it comes back to
    /// the front. The sleep is a Task that can be cut when the app goes away,
    /// and the check after it is the generation's way of saying nothing.
    func sweepOnceEveryDay() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 24 * 60 * 60 * 1_000_000_000)
            if Task.isCancelled { return }
            await sweepOnce()
        }
    }

    /// My own view-once message has left (every copy): this device drops its
    /// content too (the web's `onceLeft`).
    ///
    /// While a copy still waits — the row is still `sending`, or it failed and
    /// can be tried again — the content stays: it is what would be sent. But it
    /// is never shown: the bubble shows the closed words.
    func dropOnceContent(peer: String, id: String) {
        guard let store, let row = try? store.message(peer: peer, id: id),
              row.once != nil, row.out, !row.deleted, Once.hasContent(row) else { return }
        guard row.status == .sent || row.status == .delivered || row.status == .read else { return }
        let blob = row.media?.id
        let scrubbed = Once.scrub(row)
        _ = try? store.save(scrubbed)
        if let blob { mediaStore?.remove(blob) }
    }

    /// The reply typed in the once viewer: an ordinary text message sent as
    /// view once, with the once flag forced on.
    ///
    /// The draft toggle is NOT consumed — it belongs to the composer's next
    /// message and must survive this reply (a swallowed toggle would log a
    /// surprise "view once" on that message). The reply rides the same
    /// machinery as a composer reply (row first, then the wire) and carries no
    /// quote of the once message. Returns true when the send went out.
    func sendOnceReply(to peer: String, text: String) async -> Bool {
        guard !peer.isEmpty, store != nil, driver != nil else { return false }
        let body = LinkClean.cleanLinks(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !body.isEmpty else { return false }
        let row = Message(peer: peer, id: Base64URL.encode(cha7RandomBytes(16)), out: true,
                          ts: DeviceClock.now(), status: .sending,
                          type: "text", kind: .text, text: body,
                          once: OnceInfo(st: .out, k: .text))
        return await deliver(row, payload: .text(.init(text: body, name: myName,
                                                       once: true)))
    }

    /// The sender is told that its view-once message was opened: the receipt
    /// kind the protocol carries for it.
    ///
    /// In a group the receipt goes to whoever wrote it and it names the group;
    /// out of the group nobody is told. In a 1:1 chat it goes to the person,
    /// but only to one whose request was accepted (the web's `queueReceipt`).
    ///
    /// It waits for its moment like any other receipt: "opened" waits three
    /// seconds, even in a group.
    private func sendOpenedReceipt(peer: String, id: String) async {
        guard let store else { return }
        if let group = storedContact(peer)?.group {
            guard group.out == nil else { return }
            guard let author = (try? store.message(peer: peer, id: id))?.sender,
                  !author.isEmpty else { return }
            noteReceipt(peer: author, kind: .opened, ids: [id], group: peer)
            return
        }
        guard let contact = try? store.contact(pub: peer), contact.status == .accepted else { return }
        noteReceipt(peer: peer, kind: .opened, ids: [id])
    }

    /// And my other devices: they delete their copy of what I just opened (the
    /// web's `syncOut({ t: 'sync', op: 'opened', … })`).
    private func sendOpenedSync(peer: String, id: String) async {
        guard let driver, !myPub.isEmpty else { return }
        let payload = Payload.sync(.opened(peer: peer, id: id))
        let envelopeId = Base64URL.encode(cha7RandomBytes(16))
        _ = await driver.send(to: myPub, id: envelopeId, ts: DeviceClock.now(), payload: payload)
    }
}
