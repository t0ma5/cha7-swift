// What a bubble's menu does: reply, react, edit, delete, forward, star, copy.
//
// The web client keeps these beside the rows, in `chats.svelte.ts`, and every
// one of them is the same three steps: read the row again, write the new one,
// send the payload that tells the other side. Reading it again is not paranoia
// — the row on screen may be older than the row in the database (a batch landed
// while the window was open), and a whole-row write would quietly undo what the
// planner just stored. So each action starts from `store.message`, exactly like
// the web's `getMessage(m.peer, m.id)`.
//
// Only three of the seven send anything: a react, an edit and a delete are the
// payloads the other side's app turns into a pill, an "edited" mark and a
// "This message was deleted" placeholder. The rest are this device's business:
// a star is never sent and never synced (db.ts:163), and a copy goes to the
// pasteboard and nowhere else.
//
// What is not here is the web's `syncOut` — the copy of every change that goes
// to my own other devices — and a queue for the three control payloads. A
// MESSAGE that did not go is picked up again by the outbox (`AppModel+Outbox`);
// a react, an edit or a delete that did not go is not repeated yet, and the
// other side keeps the old version until something sends it again. Neither is
// needed for the row written here, or for the payload, to be right.

import AppKit
import SwiftUI
import Cha7Core

/// What the field at the bottom of a chat is doing: writing a new message,
/// answering one, or fixing one of mine (the web's `replyTo` and `editing`).
///
/// The bubble's Reply and Edit items set it and the composer reads it, which is
/// why it is not a `@Published` on `AppModel`: an extension cannot add a stored
/// property. One chat window is open at a time, so one shared draft is the
/// whole truth, and keeping it in one place is what lets the two files that
/// need it (this one and `MessageBubble`) stay out of each other's way.
@MainActor
final class ComposerDraft: ObservableObject {
    /// The chat window's draft. Shared because there is one window with a
    /// composer, exactly as the web client has one `replyTo` per ChatView.
    static let shared = ComposerDraft()

    /// The quote the composer is answering. The quote, not the message: it is
    /// built once, when Reply is picked, so a message that is edited or deleted
    /// meanwhile cannot change what the reply says it answers.
    @Published var reply: Quote?
    /// One of mine, being rewritten. The composer starts from its `text`.
    @Published var editing: Message?
    /// The view-once toggle is armed: the NEXT message is shown to the other
    /// side once, and then deleted from both sides. It applies to one message
    /// only, and then switches itself off (the web's `onceOn`).
    @Published var onceArmed = false
    /// The todo switch is armed: the NEXT message of the notes chat sends every
    /// line typed as a task. It applies to one message only, and then switches
    /// itself off (the web's `todoOn`).
    @Published var todoArmed = false

    /// Answering and rewriting are never both: the web's `startReply` and
    /// `startEdit` each clear the other.
    func beginReply(_ quote: Quote) {
        editing = nil
        reply = quote
    }

    func beginEdit(_ message: Message) {
        reply = nil
        editing = message
    }

    /// Back to writing an ordinary message.
    func clear() {
        reply = nil
        editing = nil
        onceArmed = false
        todoArmed = false
    }
}

extension AppModel {
    /// The draft the composer and the bubbles' menus share.
    var draft: ComposerDraft { ComposerDraft.shared }

    // ---------- the two window actions that need no send ----------

    /// Pick this message up to answer it: the composer shows the quote until
    /// the answer goes out.
    func beginReply(_ message: Message) {
        draft.beginReply(quote(of: message))
    }

    /// Start rewriting one of mine. The window is the one that decides whether
    /// the offer appears at all — see `canEdit`.
    func beginEdit(_ message: Message) {
        draft.beginEdit(message)
    }

    // ---------- answering one ----------

    /// A message that answers another: the same path as `send`, with the quote
    /// riding along (`Payload.TextPayload.reply`).
    ///
    /// The quote is made here, from the row as it is now, and it travels in the
    /// payload: the other side draws the snippet that comes with it, so a quoted
    /// message that is gone over there still shows what it said.
    func sendReply(to peer: String, replyingTo quoted: Message, text: String) async {
        await sendReply(to: peer, quote: quote(of: quoted), text: text)
    }

    /// The same, from a quote the draft is already holding — which is the case
    /// that matters, because the quote is made when Reply is picked and must not
    /// be re-read afterwards (`ComposerDraft.reply`'s comment).
    func sendReply(to peer: String, quote: Quote, text: String) async {
        guard store != nil, driver != nil else { return }
        // The links lose their trackers and their AMP wrappers before the
        // text is sealed (the web client's `send` does `cleanLinks` first).
        let body = LinkClean.cleanLinks(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !body.isEmpty else { return }
        // View once: the toggle is for the NEXT message only. It is read
        // before the draft is cleared, because clearing it turns the toggle
        // off.
        let once = draft.onceArmed
        let row = Message(peer: peer, id: Base64URL.encode(cha7RandomBytes(16)), out: true,
                          ts: DeviceClock.now(), status: .sending,
                          type: "text", kind: .text, text: body, reply: quote,
                          once: once ? OnceInfo(st: .out, k: .text) : nil)
        draft.clear()
        await deliver(row, payload: .text(.init(text: body, name: myName, reply: quote,
                                                once: once ? true : nil)))
    }

    /// Send a copy of one message to another chat (`Forward`), as its own newest
    /// message with `fwd` set — which is what makes the other chat's bubble say
    /// "Forwarded".
    ///
    /// A text message goes out as text, exactly as it always has: the same body
    /// and `fwd: true`. A media message goes out as a media message — a fresh
    /// blob for the copy (new id and key, like the web's fresh `ref` per
    /// forwarded message), sealed and uploaded by the same machinery the normal
    /// send path uses, with the caption carried as the caption and the album left
    /// behind (one forward is one message). A view-once message is not offered
    /// (the web does not offer it either: what was sent was shown once, and a
    /// copy would say the same thing twice).
    func forward(_ message: Message, to peer: String) async {
        guard store != nil, driver != nil, peer != message.peer else { return }
        if message.media != nil {
            await forwardMedia(message, to: peer)
            return
        }
        let caption = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = caption.isEmpty ? messagePreview(message) : caption
        guard !body.isEmpty else { return }
        let row = Message(peer: peer, id: Base64URL.encode(cha7RandomBytes(16)), out: true,
                          ts: DeviceClock.now(), status: .sending,
                          type: "text", kind: .text, text: body, fwd: true)
        await deliver(row, payload: .text(.init(text: body, name: myName, fwd: true)))
    }

    /// The media half of `forward`: the file the person is forwarding is on
    /// this device (the web's `getMedia`), so it is sealed and uploaded again
    /// — as a new blob, never as the original upload. The row gets a fresh id,
    /// `fwd: true`, and the caption carried (the same rules as the normal send:
    /// links cleaned, caption capped). If the file is gone, nothing goes out —
    /// the web skips the message, and so does this, with the same reason.
    private func forwardMedia(_ message: Message, to peer: String) async {
        guard let media = message.media, let store else { return }
        guard let mediaStore, let bytes = try? mediaStore.load(media.id), !bytes.isEmpty else {
            errorText = MediaSendError.noLocalCopy.message
            return
        }
        let fresh: BlobRef
        do {
            fresh = try MediaFile.newRef(size: bytes.count)
        } catch {
            errorText = MediaSendError.noLocalCopy.message
            return
        }
        let body = LinkClean.cleanLinks(message.text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard body.utf8.count <= Cha7Protocol.maxCaptionBytes else {
            errorText = "Caption is over 2 KB."
            return
        }
        // The file of the copy goes on disk under the copy's own blob id, the
        // same way the normal send writes it.
        _ = try? mediaStore.store(bytes, for: fresh.id)
        let mediaMeta = MediaMeta(id: fresh.id, key: fresh.key, nb: fresh.nb, n: fresh.n,
                                  size: fresh.size, kind: media.kind, mime: media.mime,
                                  w: media.w, h: media.h, dur: media.dur,
                                  thumb: media.thumb, fname: media.fname,
                                  have: true, uploaded: false)
        let id = Base64URL.encode(cha7RandomBytes(16))
        let ts = DeviceClock.now()
        var row = Message(peer: peer, id: id, out: true, ts: ts, status: .sending,
                          type: media.kind.rawValue,
                          kind: MessageKind(rawValue: media.kind.rawValue),
                          text: body, media: mediaMeta, fwd: true)
        put(row)
        // The bytes go up before the message that announces them.
        if let error = await uploadMedia(for: row) {
            errorText = error.message
            row.status = error.retry ? .sending : .failed
            _ = try? store.save(row)
            if openPeer == row.peer, let n = messages.firstIndex(where: { $0.id == row.id }) { messages[n] = row }
            refreshLast(row.peer)
            return
        }
        guard let payload = payload(for: row) else {
            row.status = .failed
            _ = try? store.save(row)
            if openPeer == row.peer, let n = messages.firstIndex(where: { $0.id == row.id }) { messages[n] = row }
            errorText = "This message is no longer on this device. Delete it and send it again."
            refreshLast(row.peer)
            return
        }
        // The receipts waiting for this person ride along with the copy.
        let error = await sendWithReceipts(to: peer, id: row.id, ts: row.ts, payload: payload)
        // The same two answers as everywhere else: a failure that can go away
        // leaves the row queued, and the ladder tries it again.
        row.status = error == nil ? .sent : (error?.retry == true ? .sending : .failed)
        _ = try? store.save(row)
        if openPeer == row.peer, let n = messages.firstIndex(where: { $0.id == row.id }) { messages[n] = row }
        if let error {
            errorText = error.message
            if error.retry { armOutboxRetry() }
        }
        refreshLast(row.peer)
    }

    // ---------- reacting ----------

    /// React to a message with one of the six, or take it back by choosing the
    /// same one again.
    ///
    /// `mine` says whose half of the pill it is. Only mine is ever sent: theirs
    /// is their choice, and the payload that carried it is what wrote it here.
    /// `react(to:id:emoji:mine:)` exists for the other half because a sync or a
    /// group's reaction list writes the same column, and the rules about it
    /// (a deleted message holds no reaction) belong in one place.
    func react(to peer: String, id: String, emoji: String, mine: Bool = true) async {
        guard let store, var row = try? store.message(peer: peer, id: id), !row.deleted else { return }
        let held = mine ? row.reactMe : row.reactThem
        let next = held == emoji ? "" : emoji
        if mine { row.reactMe = next.isEmpty ? nil : next } else { row.reactThem = next.isEmpty ? nil : next }
        put(row)
        guard mine else { return }
        // My own message that has not gone out (sending or failed): nobody has
        // it, so a reaction now would point at nothing over there. The web
        // queues the control to go right behind the message; this queue carries
        // messages and not controls, so the pill stays on this device — and when
        // the message finally goes, the other side simply never gets it. Tapping
        // the reaction again, once, sends it.
        if row.out, row.status == .sending || row.status == .failed { return }
        _ = await sendControl(to: peer, payload: .react(.init(id: id, e: next)))
    }

    // ---------- editing and deleting, and the windows they live in ----------

    /// An edit is offered for an hour, a delete for everyone for
    /// two days, and both are measured from `ts` — where the message sits in the
    /// chat — because this is the sender's own app, and `ts` is the only stamp of
    /// its own that it has. (The side that RECEIVES the change is the one that
    /// has to distrust a clock: that check is `sts`, in `Batch`.)
    ///
    /// A view-once message is never edited: what was sent is what was shown,
    /// once.
    func canEdit(_ message: Message) -> Bool {
        // An imported message is never edited: the server never saw it, and
        // an edit would ask the server to change a message it does not know
        // (the web's `canEdit`).
        guard message.imported == nil else { return false }
        // My notes: for ever. Nobody else has a copy, and my devices take the
        // edit whenever it comes (the web's `canEdit`).
        if isNotes(message.peer) {
            return message.out && !message.deleted && message.once == nil
        }
        return message.out && !message.deleted && message.once == nil
            && DeviceClock.now() - message.ts <= Cha7Protocol.editWindowMs
            // A frozen chat: nothing can be changed in it (the web's
            // `frozen` — a blocked contact, or a group I am out of).
            && !isFrozen(message.peer)
    }

    /// Deleted for everyone: their app hides it, and if they already saw it or
    /// saved a copy, that cannot be undone. The web says so before it asks.
    func canDeleteForAll(_ message: Message) -> Bool {
        // My notes have no "everyone": a delete there goes to all my devices
        // anyway (the web's `canDeleteForAll`, which says no in the notes).
        if isNotes(message.peer) { return false }
        // An imported message is only here: the server never saw it, so
        // there is no one to ask (the web's `canDeleteForAll`).
        guard message.imported == nil else { return false }
        return message.out && !message.deleted
            && DeviceClock.now() - message.ts <= Cha7Protocol.deleteWindowMs
            // A frozen chat: nothing can be changed in it.
            && !isFrozen(message.peer)
    }

    /// Whether this chat is frozen: nothing can be sent or changed in it.
    ///
    /// The web's rule (ChatView.svelte:83) is a blocked contact or a group
    /// I am out of; there are no groups here yet, so it is the block.
    func isFrozen(_ peer: String) -> Bool {
        guard let store, let chat = try? store.contact(pub: peer) else { return false }
        return chat.status == .blocked
    }

    /// Rewrite one of mine. The row keeps the new text and the stamp that says
    /// it was edited; `Payload.edit` carries the same text to the other side,
    /// which checks it against its own windows before it believes it.
    func edit(to peer: String, id: String, text: String) async {
        guard let store, var row = try? store.message(peer: peer, id: id) else { return }
        guard canEdit(row) else {
            errorText = "Messages can only be edited for an hour."
            return
        }
        // The links lose their trackers and their AMP wrappers before the
        // text is sealed (the web client's `edit` does `cleanLinks` first).
        let body = LinkClean.cleanLinks(text.trimmingCharacters(in: .whitespacesAndNewlines))
        // A media message's text is its caption, and a caption is capped far
        // below a text message.
        let isCaption = row.media != nil
        let limit = isCaption ? Cha7Protocol.maxCaptionBytes : Cha7Protocol.maxTextBytes
        guard body.utf8.count <= limit else {
            errorText = isCaption ? "Caption is over 2 KB." : "Message is over 10 KB."
            return
        }
        guard !body.isEmpty || isCaption else {
            errorText = "Message is empty."
            return
        }
        row.text = body
        row.edited = DeviceClock.now()
        draft.clear()
        put(row)
        refreshLast(peer)
        // My other devices are told the edit too, whether the message has left
        // or not: they apply it to their copy of the message, and drop any
        // queued copy that would carry the old text. Same envelope as the read
        // sync — an edit is just another sentence to my own inbox.
        await syncToSelf(.edit(peer: peer, id: id, text: body))
        // Not sent yet: the message simply goes out with the new text, so there
        // is nothing to tell them about.
        if row.status == .sending || row.status == .failed { return }
        _ = await sendControl(to: peer, payload: .edit(.init(id: id, text: body)))
    }

    /// Delete one of mine for everyone: the row stays as the placeholder that
    /// says so, and the other side is asked to do the same.
    func delete(to peer: String, id: String) async {
        guard let store, let row = try? store.message(peer: peer, id: id) else { return }
        guard canDeleteForAll(row) else {
            errorText = "Messages can only be deleted for everyone within 2 days."
            return
        }
        let unsent = row.status == .sending || row.status == .failed
        // The web's `wipe`: everything that described the content goes with it,
        // reactions included — a pill on a placeholder could not be taken back,
        // and the file it named is not coming back either.
        var wiped = row
        let file = row.media?.id
        wiped.text = ""
        wiped.media = nil
        wiped.reply = nil
        wiped.edited = nil
        wiped.once = nil
        wiped.reactMe = nil
        wiped.reactThem = nil
        wiped.deleted = true
        put(wiped)
        refreshLast(peer)
        // The file goes with the content: a placeholder has no file, and this is
        // the one change that can free the bytes on disk (`onceScrub`'s caller
        // does the same in the web client).
        if let file { mediaStore?.remove(file) }
        if unsent { return }
        _ = await sendControl(to: peer, payload: .delete(.init(id: id)))
    }

    // ---------- the two that never leave this device ----------

    /// Star it, or take the star off. Nothing is sent and nothing is synced: a
    /// star is a note this person made on this device.
    ///
    /// Not `async` for the same reason: there is nothing to wait for.
    func star(to peer: String, id: String) {
        guard let store, var row = try? store.message(peer: peer, id: id) else { return }
        row.starred.toggle()
        put(row)
    }

    /// The starred messages of this chat, newest first (the web's
    /// `starred`).
    ///
    /// A star is a note this person made on this device: it is never sent
    /// and never synced, so the list is this device's own rows.
    func starredMessages(peer: String) -> [Message] {
        guard let store else { return [] }
        return (try? store.listStarred(peer: peer)) ?? []
    }

    /// Put a message's text on the pasteboard and hand back what went there.
    ///
    /// The text as it was written, markers and all: the web copies `m.text` for
    /// the same reason — the markers are what the text is made of, and whoever
    /// receives the paste can use them again.
    @discardableResult
    func copyText(of message: Message) -> String {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(message.text, forType: .string)
        return message.text
    }

    // ---------- the parts the actions are made of ----------

    /// The quote a reply to this message carries (`quoteOf`, chats.svelte.ts).
    ///
    /// A snippet, cut at the protocol's limit, or a file's name, or nothing at
    /// all for a view-once message: what a quoted one says is only that there
    /// was one, and of what kind.
    func quote(of message: Message) -> Quote {
        let author = message.out ? myPub : (message.sender ?? message.peer)
        let kind = Quote.MediaKindLike(rawValue: message.kind?.rawValue ?? "text") ?? .text
        if message.once != nil, !message.deleted {
            return Quote(id: message.id, author: author, kind: kind, snippet: "", once: true)
        }
        // A file is quoted by its name; the icon next to it says it is a file.
        let what = message.kind == .file && !message.deleted
            ? (message.media?.fname ?? "File")
            : messagePreview(message)
        return Quote(id: message.id, author: author, kind: kind, snippet: cut(what, Cha7Protocol.maxSnippetChars))
    }

    /// Whether this quote is one whose content must not be shown: its own `once`
    /// flag, or the message it points to being a view-once one here (`quoteText`
    /// with the web's `knownOnce`, which is built from the messages on screen).
    func showsOnce(_ quote: Quote) -> Bool {
        if quote.once == true { return true }
        guard let peer = openPeer, let row = try? store?.message(peer: peer, id: quote.id) else { return false }
        return row.once != nil
    }

    /// The name a quote shows for whoever wrote the quoted message: "You", or
    /// this chat's name, because in a 1:1 the only other author is the chat.
    /// (A group quotes by the member's name, which is the group stage's.)
    func quoteAuthor(_ quote: Quote) -> String {
        if quote.author == myPub { return "You" }
        if let contact = chats.first(where: { $0.pub == quote.author })
            ?? requests.first(where: { $0.pub == quote.author }) {
            return contact.displayName
        }
        // Someone this device has no name for: the shortest thing that still
        // tells two keys apart, which is what a contact line does.
        let head = String(quote.author.prefix(6))
        let tail = String(quote.author.suffix(4))
        return head + "…" + tail
    }

    // ---------- the machinery below the actions ----------

    // ---------- a message of mine in a group ----------

    /// The group a chat is, when it is one.
    ///
    /// nil for a 1:1 chat: a group is a chat whose row carries the group.
    func groupInfo(of peer: String) -> GroupInfo? {
        // A group that waits for my answer is in the requests, not in the
        // chats: its row is the invitation's home.
        chats.first { $0.pub == peer }?.group ?? requests.first { $0.pub == peer }?.group
    }

    /// A message of mine in a group goes out once per member: the same
    /// envelope, sealed for each one (the web's `enqueue`,
    /// chats.svelte.ts:2888).
    ///
    /// The row keeps what happened with each copy (`mem`), and the bubble shows
    /// the summary of it. A copy that could not go leaves its member in
    /// `failed` (or in `sending`, when the failure may go away), and the
    /// outbox brings it back on its own.
    @discardableResult
    func deliverToGroup(_ row: Message, payload: Payload, group: GroupInfo) async -> Bool {
        guard driver != nil else { return false }
        var row = row
        let copies = GroupBatch.copies(payload, group: group, me: myPub)
        // Every member the message goes to is waiting for it.
        row.mem = GroupBatch.pending(group, me: myPub)
        put(row)
        var allSent = true
        for copy in copies {
            // The receipts waiting for this member ride along with their copy
            // of the message: one request for both (the web's `queueReceipts`).
            let error = await sendWithReceipts(to: copy.member, id: row.id, ts: row.ts,
                                               payload: copy.payload)
            let state: GroupCopyState = error == nil ? .sent
                : (error?.retry == true ? .sending : .failed)
            row.mem = GroupBatch.memberCopy(row.mem, member: copy.member, st: state) ?? row.mem
            if let error {
                allSent = false
                errorText = error.message
                armOutboxRetry()
            }
        }
        row.status = GroupBatch.status(row.mem, group: group)
        _ = try? store?.save(row)
        if openPeer == row.peer, let n = messages.firstIndex(where: { $0.id == row.id }) {
            messages[n] = row
        }
        if allSent {
            // The message left: this device drops its own copy of the content
            // of a view-once message.
            dropOnceContent(peer: row.peer, id: row.id)
            // My other devices learn about the outbound message from this sync
            // (the web's `syncOut`).
            await syncOutgoing(row: row, text: row.text, al: nil)
        }
        refreshLast(row.peer)
        return allSent
    }

    /// A message of mine in a group, tried again: one copy per member, and
    /// the row keeps what happened with each one.
    ///
    /// The first failure is the one that is told about: the others are tried
    /// anyway, because a member whose inbox is busy says nothing about the
    /// rest of the group.
    @discardableResult
    func retryToGroup(_ message: Message, payload: Payload, group: GroupInfo) async -> SendError? {
        guard driver != nil else { return nil }
        var row = message
        var firstError: SendError?
        for copy in GroupBatch.copies(payload, group: group, me: myPub) {
            // The receipts waiting for this member ride along with their copy.
            let error = await sendWithReceipts(to: copy.member, id: row.id, ts: row.ts,
                                               payload: copy.payload, push: true)
            let state: GroupCopyState = error == nil ? .sent
                : (error?.retry == true ? .sending : .failed)
            row.mem = GroupBatch.memberCopy(row.mem, member: copy.member, st: state) ?? row.mem
            if let error, firstError == nil { firstError = error }
        }
        row.status = GroupBatch.status(row.mem, group: group)
        _ = try? store?.save(row)
        if let firstError {
            errorText = firstError.message
            setMessageStatus(row, firstError.retry ? .sending : .failed)
        } else {
            setMessageStatus(row, row.status)
            // The message left: this device drops its own copy of the content
            // of a view-once message.
            dropOnceContent(peer: row.peer, id: row.id)
        }
        return firstError
    }

    /// A new message: the row first, as "sending", then the wire, then the row
    /// again with what happened. The three steps of `AppModel.send`, for the
    /// actions that make a message of their own (a reply, a forward).
    ///
    /// A message that did not go stays queued, which is all the bubble needs to
    /// say `Not sent · retry`; `armOutboxRetry` is called so it does not need a
    /// tap either — the ladder will bring it back, and `payload(for:)` rebuilds
    /// its payload from the row, quote and `fwd` included.
    ///
    /// true when the send went out; false when it did not (no driver, or a
    /// send error — the reason lands in `errorText` either way).
    @discardableResult
    func deliver(_ row: Message, payload: Payload) async -> Bool {
        guard driver != nil else { return false }
        // A message of mine in a group goes out once per member.
        if let group = groupInfo(of: row.peer) {
            return await deliverToGroup(row, payload: payload, group: group)
        }
        var row = row
        put(row)
        // The receipts waiting for this person ride along with the message:
        // one request for both (the web's `queueReceipts`).
        let error = await sendWithReceipts(to: row.peer, id: row.id, ts: row.ts, payload: payload)
        // Two answers, and `SendError.retry` is what tells them apart: a
        // failure that can go away (no network, a 5xx, an inbox that is full,
        // a key that is too old) leaves the row QUEUED — the ladder tries it
        // again — and one that cannot (over 10 KB, not a contact key) leaves
        // it failed, with the reason in `errorText`, waiting for a tap.
        row.status = error == nil ? .sent : (error?.retry == true ? .sending : .failed)
        _ = try? store?.save(row)
        if openPeer == row.peer {
            if let n = messages.firstIndex(where: { $0.id == row.id }) { messages[n] = row }
        }
        if let error {
            errorText = error.message
            armOutboxRetry()
        } else {
            // The message left: this device drops its own copy of the content
            // of a view-once message.
            dropOnceContent(peer: row.peer, id: row.id)
            // My other devices learn about the outbound message from this
            // sync (the web's `syncOut`): the same row, so the other screen
            // shows it too.
            await syncOutgoing(row: row, text: row.text, al: nil)
        }
        refreshLast(row.peer)
        return error == nil
    }

    /// The `sync` frame the web client sends to its own inbox when a message
    /// goes out: my other devices apply it and store the row there too.
    /// Never addressed to anyone else, and never a second copy of the file.
    func syncOutgoing(row: Message, text: String, al: String?) async {
        guard let kind = row.kind else { return }
        let msg: Payload.SyncPayload.SyncMessage
        if let once = row.once {
            // A view-once copy carries no content: the kind of thing it was,
            // and the id of the file lying in my own inbox (a file's readers).
            // The id of the file in my own inbox: the file's copy may lie
            // there for a group's readers (the web's rule).
            let blob = (row.media != nil && (row.media?.at ?? myPub) == myPub) ? row.media?.id : nil
            msg = .init(id: row.id, ts: Int(row.ts), kind: kind, text: "", once: once.k, blob: blob)
        } else if let media = row.media {
            let syncMedia = Payload.SyncMedia(kind: media.kind, blob: media.blob,
                                                          mime: media.mime, w: media.w, h: media.h,
                                                          dur: media.dur, thumb: media.thumb,
                                                          fname: media.fname, wave: media.wave)
            msg = .init(id: row.id, ts: Int(row.ts), kind: kind, text: text,
                        reply: row.reply, fwd: row.fwd ? true : nil,
                        media: syncMedia, ttl: row.ttl, al: al)
        } else {
            msg = .init(id: row.id, ts: Int(row.ts), kind: kind, text: text,
                        reply: row.reply, fwd: row.fwd ? true : nil, ttl: row.ttl)
        }
        await syncToSelf(.msg(peer: row.peer, msg: msg))
    }

    /// The same envelope the other-device syncs use: `{t:'sync', op:…}`, sent
    /// to my own inbox from my own key. My other devices read it out of there,
    /// apply the sentence to their copy of whatever it names, and drop what it
    /// makes obsolete. Never addressed to anyone else: a sync is my device's
    /// business.
    func syncToSelf(_ sync: Payload.SyncPayload) async {
        guard let driver, !myPub.isEmpty else { return }
        let id = Base64URL.encode(cha7RandomBytes(16))
        _ = await driver.send(to: myPub, id: id, ts: DeviceClock.now(),
                              payload: .sync(sync))
    }

    /// One of the three payloads that tell the other side something. Its own
    /// envelope id, and the sender's own clock: the message it speaks about is
    /// named inside it, and its age is checked there, not here.
    @discardableResult
    func sendControl(to peer: String, payload: Payload) async -> Bool {
        guard driver != nil else { return false }
        let id = Base64URL.encode(cha7RandomBytes(16))
        // The receipts waiting for this person ride along with it: one request
        // for both (the web's `queueControl`).
        let error = await sendWithReceipts(to: peer, id: id, ts: DeviceClock.now(), payload: payload)
        if let error { errorText = error.message }
        return error == nil
    }

    /// The row goes to the database and, when its chat is the one on screen,
    /// onto the screen too.
    ///
    /// Onto the screen *in place*: `loadMessages()` would read the newest page
    /// again and drop whatever the person had scrolled back to, and a reaction
    /// to a message that is already there should not move the window. Only a row
    /// that is genuinely new is worth a reload, and that is what appends.
    /// The row goes to the database and, when its chat is the one on screen,
    /// onto the screen too. Not private: the notes chat writes its rows here
    /// too (`AppModel+Notes.swift`).
    func put(_ row: Message) {
        guard let store else { return }
        _ = try? store.save(row)
        guard openPeer == row.peer else { return }
        if let n = messages.firstIndex(where: { $0.id == row.id }) { messages[n] = row }
        else { loadMessages() }
    }

    /// The chat list's one-line preview, from the newest row (the web's
    /// `refreshLast`). The planner writes it when a batch lands, so it is only
    /// these actions that can leave it stale: an edit changes what the newest
    /// message says, and a delete turns it into "Message deleted".
    func refreshLast(_ peer: String) {
        guard let store, var contact = try? store.contact(pub: peer),
              let last = (try? store.listMessages(peer: peer, limit: 1))?.last else { return }
        // Cut at 120 characters, like the planner does (batch.ts:114): the
        // chat list's one line is the web's `preview(m).slice(0, 120)`.
        contact.lastText = BatchPlanner.cut120(messagePreview(last))
        contact.lastOut = last.out
        _ = try? store.save(contact)
        if let n = chats.firstIndex(where: { $0.pub == peer }) { chats[n] = contact }
        else if let n = requests.firstIndex(where: { $0.pub == peer }) { requests[n] = contact }
    }

    /// `slice(0, n)` in UTF-16 units, like the web's: a snippet is cut at a
    /// number of JavaScript characters, and an emoji is two of them.
    func cut(_ text: String, _ characters: Int) -> String {
        let ns = text as NSString
        return ns.length <= characters ? text : ns.substring(to: characters)
    }
}
