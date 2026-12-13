// The outbox: the messages that did not go out, and what brings them back.
//
// The web client keeps its queue in IndexedDB's `kv` as a list of "peer id"
// strings (`outbox.ts`) and flushes it oldest first (`flushOutbox`,
// chats.svelte.ts:2494). This port does not need the list: a message that has
// not reached the server IS a row, and its status already says so. The queue
// here is a query — mine, `sending` or `failed`, oldest first, per inbox — and
// it survives a quit, a crash and a restart for free, which is the only reason
// the web's outbox is persistent at all. (`outbox.ts`'s other entries, the
// receipt and the edit that wait, belong to the receipt and edit stages.)
//
// The row keeps its id and its `ts` when it goes again, and that is the whole
// trick: the other side has seen that id or it has not, and `seen` drops the
// copy it has already, so a retry is never a message shown twice.
//
// Two answers, and `SendError.retry` is what tells them apart. A failure that
// can go away (no network, a 5xx, an inbox that said "slow down", a recipient
// who has not opened this version yet) leaves the row at `sending`: still
// queued, still the clock the web shows, retried by the ladder. A failure that
// cannot (over 10 KB, not a contact key) leaves it at `failed`, with the reason
// in `errorText`, waiting for a tap. `AppModel.send` has only one answer —
// anything that came back is `failed` — so the first failure of a message shows
// the warning triangle until the outbox, which does know, tries it once.

import Foundation
import ObjectiveC
import Cha7Core

// MARK: - The queue's bookkeeping

/// What a flush needs to remember between one call and the next. An extension
/// cannot add a stored property to `AppModel`, and `AppModel.swift` is not this
/// file's to edit, so it rides along as an associated object: one per model,
/// the way a model has one database.
@MainActor
final class OutboxState {
    /// Inboxes with a flush running. The web client has one flag because it has
    /// one queue for everyone; a flush here is per chat, so a chat that waits
    /// does not hold up the one on screen.
    var flushing: Set<String> = []
    /// Chats someone asked to flush while that chat's flush was running (the
    /// web's `flushAgain`).
    var again: Set<String> = []
    /// `peer id` — the web's `messageKey` — for what is on the wire right now,
    /// so a ladder step and a tap do not put the same envelope on it twice.
    var inFlight: Set<String> = []
    /// Whether the startup flush has run (see `resumeOutbox`).
    var resumed = false
    /// The web's `retryDelay`: what the NEXT wait is, doubled every time.
    var delay: TimeInterval = OutboxState.retryFloor
    /// The ladder's current wait (the web's `retryTimer`).
    var timer: Task<Void, Never>?

    /// The web's `RETRY_MIN_MS` and `RETRY_MAX_MS`, in seconds.
    static let retryFloor: TimeInterval = 5
    static let retryCeiling: TimeInterval = 60

    /// A message's place in the queue, in the web client's own shape.
    static func key(_ message: Message) -> String { "\(message.peer) \(message.id)" }
}

// MARK: - What the window asks the queue

@MainActor
extension AppModel {
    /// What the composer's box says about its chat.
    enum ComposerPhase: Equatable {
        /// Nothing of mine is waiting.
        case ready
        /// One is on its way: the clock the web's bubble shows.
        case sending
        /// One stopped, and it will not start again by itself.
        case failed
    }

    /// A row of mine that has not reached the server. `sending` (on its way, or
    /// waiting on the ladder) and `failed` (it stopped, waiting for a tap) are
    /// the same thing to the queue and different things to the person; `RANK`
    /// (batch.ts:58) puts both on the floor, so any receipt lifts either.
    static func isQueued(_ message: Message) -> Bool {
        message.out && !message.deleted && message.isBubble
            && (message.status == .sending || message.status == .failed)
    }

    /// Mine, in the open chat, that are not on the server — oldest first, which
    /// is the order they go out in. Read off the page the window is already
    /// holding, so a chat with a hundred bubbles does not ask the database a
    /// hundred questions to paint one line.
    var queuedMessages: [Message] {
        messages.filter { Self.isQueued($0) }
    }

    /// The composer's state, worked out instead of stored: the way everything
    /// else here is worked out from what the store says, because a flag that
    /// says "sending" is one more thing that can disagree with the row. It is
    /// the chat's queue, not one message — the bubbles carry the per-message
    /// truth, and `RetryButton` is where a bubble offers to send one again.
    var composerPhase: ComposerPhase {
        let waiting = queuedMessages
        if waiting.contains(where: { $0.status == .sending }) { return .sending }
        if !waiting.isEmpty { return .failed }
        return .ready
    }

    /// How many of mine are waiting, everywhere: the port's `countQueued`
    /// (outbox.ts:52), which the web client counts out of its list of keys.
    var queuedCount: Int {
        guard let store else { return 0 }
        guard let value = try? store.db.scalar(Self.queuedCountSQL) else { return 0 }
        return Int(value.integerValue ?? 0)
    }

    /// A status of one row, and nothing else.
    ///
    /// One column, one statement: a whole-row `save` writes back the copy of the
    /// row this call read a second ago, and a star or an upload flag that landed
    /// in between would go with it (`Store.save`'s own comment says so).
    /// `markAllSeen` is the precedent.
    ///
    /// The window is told by swapping the row it is already holding, not by
    /// re-reading the chat: a flush changes a status a dozen times in a row, and
    /// a fresh page each time would throw away the older pages the person had
    /// scrolled to.
    func setMessageStatus(_ message: Message, _ status: MessageStatus) {
        guard let store else { return }
        _ = try? store.db.run(Self.statusSQL,
                              [.text(status.rawValue), .text(message.peer), .text(message.id)])
        guard status != message.status else { return }
        var updated = message
        updated.status = status
        if openPeer != message.peer { return }        // a chat nobody sees
        if let n = messages.firstIndex(where: { $0.id == message.id }) {
            messages[n] = updated                      // `deliver`'s in-place swap
        } else {
            // It waited below the page the window is holding. Read it in: the
            // composer's line is counted off this list, so a row it cannot see
            // is a row it cannot count.
            loadMessages()
        }
    }

    static let statusSQL = "UPDATE messages SET status = ? WHERE peer = ? AND id = ?"
    static let queuedCountSQL = "SELECT count(*) FROM messages WHERE out = 1 AND status IN ('sending','failed')"
    static let queuedPeersSQL = """
        SELECT DISTINCT peer FROM messages WHERE out = 1 AND status IN ('sending','failed') ORDER BY peer
        """
}

// MARK: - Sending one that waited

@MainActor
extension AppModel {
    /// Send a stored row again: its own payload, its own id and clock, to its
    /// own chat. nil means it went; anything else is the reason to show.
    ///
    /// This is the web's `retry` (chats.svelte.ts:2271), minus the outbox key:
    /// the row is already the queue, so the only bookkeeping is the status.
    ///
    /// `inFlight` is this file's own traffic, so it keeps a ladder step and a
    /// tap off the same envelope; a send started by `AppModel.send` is not in it,
    /// and if the ladder happens to fire while one is on its way the same id goes
    /// out twice — which `seen` answers by dropping the second copy.
    @discardableResult
    func retry(message: Message, person: Bool = false) async -> SendError? {
        guard driver != nil, Self.isQueued(message) else { return nil }
        let key = OutboxState.key(message)
        guard !outbox.inFlight.contains(key) else { return nil }   // already on the wire
        guard let payload = payload(for: message) else {
            // The row is here; what it says is not. A view-once message that
            // came with a backup is this case, and the web says the same.
            setMessageStatus(message, .failed)
            errorText = "This message is no longer on this device. Delete it and send it again."
            return SendError(errorText ?? "Send failed.", retry: false)
        }
        outbox.inFlight.insert(key)
        defer { outbox.inFlight.remove(key) }
        setMessageStatus(message, .sending)   // the clock, while it tries
        // The file goes first: the message that announces it must not arrive
        // before its bytes (the web's `payloadFor`, chats.svelte.ts:2292). A
        // file that is not on this device any more will never be, so that
        // failure waits for a tap instead of the ladder.
        if let error = await uploadMedia(for: message, group: groupInfo(of: message.peer)) {
            errorText = error.message
            setMessageStatus(message, error.retry ? .sending : .failed)
            return error
        }
        // Push: a message that waited is the one worth waking a phone for, and
        // `prepareOutbox` sends the queue with push while the composer does not.
        // A message of mine in a group goes out once per member: the same
        // envelope, sealed for each one, and the row keeps what happened with
        // each copy.
        if let group = groupInfo(of: message.peer) {
            return await retryToGroup(message, payload: payload, group: group)
        }
        // The receipts waiting for this person ride along with the message
        // that waited (the web's `prepareOutbox`).
        let error = await sendWithReceipts(to: message.peer, id: message.id, ts: message.ts,
                                           payload: payload, push: true, person: person)
        guard let error else {
            setMessageStatus(message, .sent)
            // The message left: this device drops its own copy of the content
            // of a view-once message.
            dropOnceContent(peer: message.peer, id: message.id)
            // A reaction that waited behind this message goes now, right
            // behind it (the web's `prepareOutbox`: the copy of a message
            // that has not gone out yet keeps waiting).
            await flushControls(peer: message.peer)
            return nil
        }
        errorText = error.message
        NSLog("cha7: retry failed (%d, retry %@): %@", error.status,
              error.retry ? "yes" : "no", error.message)
        // The two answers. `retry` is the server's own word for which one this
        // is: no network, a 5xx, an inbox that is full or slow, a recipient
        // without a usable key yet — all of those leave the row queued and let
        // the ladder try again. Over 10 KB and "not a contact key" never change
        // their mind, and the person gets the triangle.
        setMessageStatus(message, error.retry ? .sending : .failed)
        return error
    }

    /// One chat's queue, oldest first.
    ///
    /// The walk stops at the first failure that may go away, which is the web's
    /// rule read on one inbox: "no network" stops the whole flush and a busy
    /// inbox (429, 503, any 5xx) pauses only that peer, and both mean "nothing
    /// later in this chat is going through either". A failure that cannot go
    /// away stops the bubble, not the queue, so the rest of the chat goes on.
    func resendFailed(peer: String) async {
        guard store != nil, driver != nil else { return }
        let state = outbox
        guard !state.flushing.contains(peer) else { state.again.insert(peer); return }
        state.flushing.insert(peer)
        defer { state.flushing.remove(peer) }
        repeat {
            state.again.remove(peer)
            // The newest 500 rows of the chat. One that waited under those is
            // off the page the window draws as well, and its bubble's retry is
            // how it comes back.
            guard let rows = try? store?.listMessages(peer: peer) else { break }
            var stopped = false
            for row in rows where Self.isQueued(row) {
                guard let error = await retry(message: row) else { continue }
                if error.retry { stopped = true; break }
            }
            // The controls of this chat go out behind its messages: a
            // reaction to a message of mine that has not gone out yet waits
            // for it (the web's `prepareOutbox`).
            if !stopped { await flushControls(peer: peer) }
        } while state.again.contains(peer)
        armOutboxRetry()
    }

    /// Every chat with something waiting — the web's `flushOutbox`, which is
    /// one global pass over one global list. Chats are walked one at a time so
    /// a send to one inbox is never in flight beside a send to another.
    func resendAllFailed() async {
        guard let store else { return }
        // The controls that wait are a queue of their own: the chats that
        // have one are walked too (the web's `flushOutbox` is one pass over
        // one list).
        await restoreControls()
        var peers: [String] = []
        try? store.db.query(Self.queuedPeersSQL) { row in
            if let peer = row.text(0), !peer.isEmpty { peers.append(peer) }
        }
        for peer in controlQueue.controls.map(\.peer) where !peers.contains(peer) {
            peers.append(peer)
        }
        for peer in peers { await resendFailed(peer: peer) }
    }

    /// The composer's own send: `AppModel.send`, then the queue.
    ///
    /// `send` writes the row, puts the envelope on the wire and calls anything
    /// that came back a failure, and it has no room in it for the ladder. So
    /// this is the line where a composer hands a message that did not go to the
    /// outbox, which knows what a failure means.
    func sendFromComposer(_ text: String) async {
        // The composer's box answers one of three things: a message, a quote,
        // or one of mine being rewritten. The draft says which, and only the
        // first of these is `send`.
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let peer = openPeer, let quoted = draft.editing {
            await edit(to: peer, id: quoted.id, text: body)
        } else if let peer = openPeer, let quote = draft.reply {
            await sendReply(to: peer, quote: quote, text: body)
        } else {
            await send(text)
        }
        guard queuedCount > 0 || !controlQueue.controls.isEmpty else {
            outbox.delay = OutboxState.retryFloor   // empty queue: the next burst starts short again
            return
        }
        armOutboxRetry()
    }

    /// The rows that were already waiting when this run started get another
    /// try. The web needs no call like it — its queue outlives the page — and
    /// here the rows do too, but nothing would look at them until a chat was
    /// opened or a bubble tapped without it.
    func resumeOutbox() async {
        guard store != nil, !outbox.resumed else { return }
        outbox.resumed = true
        // The controls that did not go out are in the kv table: they come
        // back with the rows.
        await restoreControls()
        await resendAllFailed()
    }

    /// The web's `scheduleRetry` (chats.svelte.ts:2590): something is still
    /// queued after a flush, so try again by yourself — 5 s, then 10, up to a
    /// minute — instead of waiting for a reconnect or a tap. Only one wait is
    /// ever armed, which is what the web's `if (this.retryTimer) return` means.
    func armOutboxRetry() {
        let state = outbox
        guard state.timer == nil else { return }
        // The messages that wait, or the controls that wait: the ladder
        // brings both back (the web has one queue and it holds both).
        guard queuedCount > 0 || !controlQueue.controls.isEmpty else {
            state.delay = OutboxState.retryFloor
            return
        }
        let wait = state.delay
        state.delay = min(OutboxState.retryCeiling, wait * 2)
        state.timer = Task { @MainActor [weak self] in
            // A cancelled sleep RETURNS, it does not stop the body; the check is
            // the `clearTimeout` that means "say nothing".
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.outbox.timer = nil
            await self.resendAllFailed()
        }
    }

    /// The payload to put back on the wire for one row.
    ///
    /// `body` first: for a row that arrived here it is the payload as it
    /// arrived, and `store.payload(peer:id:)` opens it back up. For a row this
    /// app WROTE there is often no body at all — `send` writes the row before
    /// there is one to store — and then it is rebuilt from the columns, which is
    /// exactly what the web client does for every queued send (`payloadFor`,
    /// chats.svelte.ts:2292): IndexedDB has no body column either, so rebuilding
    /// is not a fallback the port invented.
    ///
    /// A media row's payload is rebuilt from its `MediaMeta`, but the upload the
    /// send depends on is not here: `prepareOutbox` uploads a file first, and
    /// until the media stage lands, a photo that never went fails again here.
    func payload(for row: Message) -> Payload? {
        if let store {
            if let found = try? store.payload(peer: row.peer, id: row.id) {
                return found
            }
        }
        let once = row.once == nil ? nil : true
        switch row.kind {
        case .none:
            return nil            // not a bubble: nothing to send
        case .some(.text):
            return .text(.init(text: row.text, name: myName, reply: row.reply,
                               fwd: row.fwd ? true : nil, once: once,
                               ttl: row.ttl))
        case let .some(kind):
            guard let media = row.media, let asMedia = MediaKind(rawValue: kind.rawValue) else { return nil }
            // The blob as the other side sees it: the id the chunks are stored
            // under, and no `src` (that one is this device's own bookkeeping).
            return .media(.init(kind: asMedia, name: myName, blob: media.wireBlob, mime: media.mime,
                                w: media.w, h: media.h, dur: media.dur, thumb: media.thumb,
                                fname: media.fname,
                                caption: row.text.isEmpty ? nil : row.text,
                                reply: row.reply, fwd: row.fwd ? true : nil, once: once,
                                ttl: row.ttl, al: albumId(for: row),
                                // A view-once message carries no waveform (the
                                // web's rule, and the parser's).
                                wave: once == nil ? media.wave : nil))
        }
    }
}

/// The associated object's key.
@MainActor private var outboxStateKey: UInt8 = 0

extension AppModel {
    /// This model's queue.
    var outbox: OutboxState {
        if let held = objc_getAssociatedObject(self, &outboxStateKey) as? OutboxState { return held }
        let fresh = OutboxState()
        objc_setAssociatedObject(self, &outboxStateKey, fresh, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return fresh
    }
}
