// The receipts that wait before they go out.
//
// The web client holds a receipt for a while before it sends it: three
// seconds in a 1:1 chat, a minute in a group. The point is that a run of
// messages is one answer instead of one answer per message, and that the
// answer can ride along with the next message to that person.
//
// The core holds what is waiting (`PendingReceipts`); this file is the Mac
// half: the timer that brings a batch out, the request that carries it, and
// the place where it is kept, so a receipt that was waiting when the app
// closed is still sent.

import Foundation
import ObjectiveC
import Cha7Core

/// A receipt on its way out: the envelope, and the ids it carries, so a
/// failure can put it back in the queue.
struct PendingReceiptOut: Sendable {
    /// The person it goes to.
    var peer: String
    var envelope: InboxDriver.Outgoing
    var kind: ReceiptKind
    var ids: [String]
    /// The group it speaks of, when it speaks of one.
    var group: String?
    /// When the batch it came from was due.
    var due: Double
}

/// What is waiting, and the timer that brings it out.
@MainActor
final class ReceiptState {
    /// The receipts that are waiting, per person.
    var pending = PendingReceipts()
    /// The timer for the batch that is due first.
    var timer: Task<Void, Never>?
    /// When that timer is set for (epoch ms).
    var flushAt: Double = 0
    /// The wait a receipt that failed gets before the next try: five
    /// seconds, doubled every time, up to a minute (the web's outbox
    /// ladder).
    var delay: Double = ReceiptState.retryFloor

    /// The web's `RETRY_MIN_MS` and `RETRY_MAX_MS`, in milliseconds.
    static let retryFloor: Double = 5000
    static let retryCeiling: Double = 60_000
    /// The writes of the queue, one after the other (the web's `pendingSave`).
    var save: Task<Void, Never>?
}

@MainActor
extension AppModel {
    /// This model's receipts.
    var receipts: ReceiptState {
        if let held = objc_getAssociatedObject(self, &receiptStateKey) as? ReceiptState { return held }
        let fresh = ReceiptState()
        objc_setAssociatedObject(self, &receiptStateKey, fresh, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return fresh
    }

    /// A receipt is noted: it waits for its moment and then goes out.
    ///
    /// The web's `noteReceipt`: the receipt joins the batch of the person it
    /// goes to (in a group, of whoever wrote the message), and the batch is
    /// due three seconds later (a minute in a group) unless it was due
    /// sooner. Where read receipts are off, a "read" goes out as a
    /// "delivered" (the web's `receiptOut`).
    func noteReceipt(peer: String, kind: ReceiptKind, ids: [String], group: String? = nil) {
        guard !ids.isEmpty else { return }
        let now = DeviceClock.now()
        for id in ids {
            receipts.pending.note(peer: peer, kind: kind, id: id, group: group,
                                 read: readReceipts, groupRead: groupReadReceipts, now: now)
        }
        savePendingReceipts()
        armReceipts()
    }

    /// The timer: the batch that is due first sets it, and a timer already
    /// set for that time or sooner stays.
    func armReceipts() {
        let now = DeviceClock.now()
        let (people, wait) = receipts.pending.due(now: now)
        let delay: Double
        if !people.isEmpty {
            delay = 0
        } else if let wait {
            delay = wait
        } else {
            return
        }
        let at = now + delay
        if receipts.timer != nil, receipts.flushAt <= at { return }
        receipts.timer?.cancel()
        receipts.flushAt = at
        receipts.timer = Task { @MainActor [weak self] in
            // A cancelled sleep RETURNS, it does not stop the body.
            try? await Task.sleep(nanoseconds: UInt64(max(0, min(delay, Receipts.groupDelayMs)) * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.receipts.timer = nil
            await self.flushReceipts()
        }
    }

    /// The receipts that are due go out, one request per person.
    ///
    /// `all`: everything goes, whatever its time (the web's `flushReceipts
    /// (true)`, which the page does when it goes to the background).
    func flushReceipts(all: Bool = false) async {
        guard let driver else { return }
        let now = DeviceClock.now()
        let people = all ? receipts.pending.persons : receipts.pending.due(now: now).people
        var failed = false
        for person in people {
            let batch = takeReceipts(for: person)
            guard !batch.isEmpty else { continue }
            let results = await driver.sendMany(to: person, items: batch.map { $0.envelope })
            // What did not go goes back in the queue: the other side has to
            // learn that the message was read.
            for (i, result) in results.enumerated() where i < batch.count {
                guard let error = result, error.retry else { continue }
                failed = true
                holdBack(batch[i])
            }
        }
        // Nothing failed: the next failure starts short again (the web's
        // `nextRetry`).
        if !failed { receipts.delay = ReceiptState.retryFloor }
        savePendingReceipts()
        armReceipts()
    }

    /// The receipts waiting for this person, out of the queue and ready to
    /// go: they ride along with the next message to them (the web's
    /// `queueReceipts` before the message is queued).
    func takeReceipts(for person: String) -> [PendingReceiptOut] {
        let batches = receipts.pending.take(only: person)
        var out: [PendingReceiptOut] = []
        for batch in batches {
            for kind in [ReceiptKind.delivered, .read, .opened] {
                let ids = batch.batch.ids(of: kind).sorted()
                guard !ids.isEmpty else { continue }
                for chunk in Self.pieces(ids, size: Cha7Protocol.maxReceiptIds) {
                    out.append(PendingReceiptOut(
                        peer: batch.peer,
                        envelope: InboxDriver.Outgoing(id: Base64URL.encode(cha7RandomBytes(16)),
                                                       ts: DeviceClock.now(),
                                                       payload: .receipt(.init(kind: kind, ids: chunk, g: batch.group))),
                        kind: kind, ids: chunk, group: batch.group, due: batch.batch.due))
                }
            }
        }
        return out
    }

    /// A receipt that did not go goes back in the queue, with the wait it
    /// gets: five seconds, doubled every time, up to a minute (the web's
    /// outbox ladder).
    ///
    /// The wait is the point: a receipt that was due and failed would go
    /// again at once, and a server that is saying "later" would be asked
    /// again and again.
    private func holdBack(_ one: PendingReceiptOut) {
        let wait = receipts.delay
        receipts.delay = min(ReceiptState.retryCeiling, wait * 2)
        receipts.pending.hold(peer: one.peer, kind: one.kind, ids: one.ids,
                              group: one.group, due: DeviceClock.now() + wait)
    }

    /// A message goes out, and the receipts waiting for that person ride
    /// along with it: one request for both (the web's `queueReceipts`
    /// before the message is queued).
    ///
    /// The error is the message's own: the receipts are a side effect, and
    /// one that fails waits for the next try.
    func sendWithReceipts(to peer: String, id: String, ts: Double, payload: Payload,
                          push: Bool = false, person: Bool = false) async -> SendError? {
        guard let driver else { return SendError("Could not send.", retry: true) }
        let riding = takeReceipts(for: peer)
        guard !riding.isEmpty else {
            return await driver.send(to: peer, id: id, ts: ts, payload: payload, push: push, person: person)
        }
        var items = riding.map { $0.envelope }
        items.append(InboxDriver.Outgoing(id: id, ts: ts, payload: payload, push: push))
        let results = await driver.sendMany(to: peer, items: items, person: person)
        for (i, result) in results.enumerated() where i < riding.count {
            guard let error = result, error.retry else { continue }
            holdBack(riding[i])
        }
        savePendingReceipts()
        return results.last ?? nil
    }

    /// The waiting receipts are kept, with the time they are due: the
    /// messages are already marked read here, so a receipt lost with the app
    /// would never be sent.
    func savePendingReceipts() {
        guard let store else { return }
        let value = receipts.pending.json()
        let empty = receipts.pending.isEmpty
        let previous = receipts.save
        // One write after the other: two saves that finish out of order would
        // leave a queue that is not the one (the web's `pendingSave`).
        receipts.save = Task { @MainActor in
            _ = await previous?.value
            // Nothing waits: the row goes (the web's `kvDel`).
            if empty { await store.del("pendingReceipts") }
            else { await store.set("pendingReceipts", value) }
        }
    }

    /// The receipts that were waiting when the app was closed come back:
    /// what was due meanwhile goes at once, and the rest waits where it was.
    func restorePendingReceipts() async {
        guard let store else { return }
        guard let saved = await store.get("pendingReceipts") else { return }
        let pending = PendingReceipts.parse(saved)
        guard !pending.isEmpty else { return }
        receipts.pending.restore(pending, read: readReceipts, groupRead: groupReadReceipts,
                                now: DeviceClock.now())
        savePendingReceipts()
        armReceipts()
    }

    /// The ids of a list, in pieces of at most `size` (the web's
    /// `MAX_RECEIPT_IDS` chunks).
    static func pieces(_ ids: [String], size: Int) -> [[String]] {
        guard size > 0, ids.count > size else { return ids.isEmpty ? [] : [ids] }
        var out: [[String]] = []
        var i = 0
        while i < ids.count {
            out.append(Array(ids[i..<min(i + size, ids.count)]))
            i += size
        }
        return out
    }
}

/// The associated object's key.
@MainActor private var receiptStateKey: UInt8 = 0
