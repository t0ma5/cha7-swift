// The receipts that are waiting to go out.
//
// The web client holds a receipt for a while before it sends it: three
// seconds in a 1:1 chat, a minute in a group (`web/src/lib/receipts.ts`).
// The point is that a run of messages is one answer instead of one answer
// per message, and that the answer can ride along with the next message to
// that person.
//
// The queue is per person: a batch for "a person" (a 1:1 chat) and a batch
// for "a person in a group" are kept apart, and everything waiting for one
// person goes out in one request.

import Foundation

/// The receipts waiting to go out, one batch per person (and group).
public struct PendingReceipts: Sendable, Equatable {
    /// What one person is to be told, and when it must go.
    public struct Batch: Sendable, Equatable {
        /// The messages that arrived.
        public var delivered: Set<String> = []
        /// The messages that were read.
        public var read: Set<String> = []
        /// The view-once messages that were opened.
        public var opened: Set<String> = []
        /// When this batch must go out.
        public var due: Double = .infinity

        /// The ids of one kind.
        public func ids(of kind: ReceiptKind) -> Set<String> {
            switch kind {
            case .delivered: return delivered
            case .read: return read
            case .opened: return opened
            }
        }
    }

    /// The batches, by key: a person, or a person and a group.
    public private(set) var batches: [String: Batch] = [:]

    public init() {}

    /// Whether there is anything waiting at all.
    public var isEmpty: Bool { batches.isEmpty }

    /// The people something is waiting for.
    public var persons: [String] {
        var out: [String] = []
        for key in batches.keys.sorted() {
            let person = PendingReceipts.person(of: key)
            if !out.contains(person) { out.append(person) }
        }
        return out
    }

    /// The key of a batch: "<person>" for a 1:1 chat, "<person> <group>"
    /// for a group's.
    public static func key(peer: String, group: String?) -> String {
        group.map { peer + " " + $0 } ?? peer
    }

    /// The person of a key: its first part.
    public static func person(of key: String) -> String {
        key.split(separator: " ").first.map(String.init) ?? key
    }

    /// The group of a key: its second part, when it has one.
    public static func group(of key: String) -> String? {
        let parts = key.split(separator: " ", maxSplits: 1)
        return parts.count > 1 ? String(parts[1]) : nil
    }

    /// A receipt is added to the batch of the person it goes to.
    ///
    /// Where read receipts are off, a "read" goes out as a "delivered"
    /// (the web's `receiptOut`), and a "read" takes its message out of the
    /// "delivered" set: the person is only told once.
    ///
    /// The deadline of the batch is the most urgent of the receipts in it:
    /// the first receipt of a batch sets it, and the rest do not push it
    /// back (the web's `receiptDue`).
    public mutating func note(peer: String, kind: ReceiptKind, id: String,
                              group: String?, read: Bool, groupRead: Bool, now: Double) {
        let kind = Receipts.receiptOut(kind, read: read, groupRead: groupRead, group: group != nil)
        let key = PendingReceipts.key(peer: peer, group: group)
        var batch = batches[key] ?? Batch()
        switch kind {
        case .delivered: batch.delivered.insert(id)
        case .read:
            batch.read.insert(id)
            batch.delivered.remove(id)
        case .opened: batch.opened.insert(id)
        }
        batch.due = Receipts.receiptDue(batch.due, kind: kind, group: group != nil, now: now)
        batches[key] = batch
    }

    /// The deadline of a batch is brought forward (the web's `restoredDue`
    /// applied to a batch that comes back after a restart).
    public mutating func bringForward(key: String, due: Double) {
        guard var batch = batches[key] else { return }
        batch.due = min(batch.due, due)
        batches[key] = batch
    }

    /// Which waiting batches leave at `now`: the people whose batch is due
    /// (all their batches go together, in one request) and how long until
    /// the next one is due (nil: nothing else waits).
    ///
    /// A deadline further away than any receipt may wait (the clock was set
    /// back) counts as due.
    public func due(now: Double) -> (people: [String], wait: Double?) {
        let all = batches.map { (key: $0.key, due: $0.value.due) }
        let late: (Double) -> Bool = { due in !(due > now) || due > now + Receipts.groupDelayMs }
        var people: [String] = []
        for batch in all where late(batch.due) {
            let person = PendingReceipts.person(of: batch.key)
            if !people.contains(person) { people.append(person) }
        }
        var wait: Double?
        for batch in all {
            let person = PendingReceipts.person(of: batch.key)
            if people.contains(person) { continue }
            wait = min(wait ?? .infinity, batch.due - now)
        }
        return (people, wait == .infinity ? nil : wait)
    }

    /// The batches of one person (or of everyone) leave the queue: what has
    /// to be sent goes with them.
    public mutating func take(only person: String?) -> [(peer: String, group: String?, batch: Batch)] {
        var out: [(peer: String, group: String?, batch: Batch)] = []
        for key in batches.keys.sorted() {
            if let person, PendingReceipts.person(of: key) != person { continue }
            guard let batch = batches.removeValue(forKey: key) else { continue }
            out.append((peer: PendingReceipts.person(of: key), group: PendingReceipts.group(of: key), batch: batch))
        }
        return out
    }

    /// A receipt that could not go goes back to the queue, with the deadline
    /// it is given: it waits for the next try.
    ///
    /// The deadline is the one it takes, not the earliest of the two: a
    /// receipt that failed goes back with a wait (the app's ladder), and a
    /// deadline that was already due would send it again at once.
    public mutating func hold(peer: String, kind: ReceiptKind, ids: [String],
                              group: String?, due: Double) {
        let key = PendingReceipts.key(peer: peer, group: group)
        var batch = batches[key] ?? Batch()
        for id in ids {
            switch kind {
            case .delivered: batch.delivered.insert(id)
            case .read: batch.read.insert(id)
            case .opened: batch.opened.insert(id)
            }
        }
        batch.due = due
        batches[key] = batch
    }

    /// The waiting receipts, kept (the web's `pendingReceipts` row).
    public func json() -> JSONValue {
        .array(batches.keys.sorted().map { key in
            let batch = batches[key] ?? Batch()
            var row: [JSONValue] = [.string(key),
                                    .array(batch.delivered.sorted().map { .string($0) }),
                                    .array(batch.read.sorted().map { .string($0) }),
                                    .array(batch.opened.sorted().map { .string($0) })]
            // A deadline that is not a number (there is none yet) is left
            // out: JSON has no infinity, and a row that cannot be read back
            // is a receipt that never goes out.
            if batch.due.isFinite { row.append(.number(batch.due)) }
            return .array(row)
        })
    }

    /// The waiting receipts, read back.
    public static func parse(_ v: JSONValue?) -> PendingReceipts {
        var out = PendingReceipts()
        guard let rows = v?.arrayValue else { return out }
        for row in rows {
            guard let parts = row.arrayValue, parts.count >= 4,
                  let key = parts[0].stringValue else { continue }
            var batch = Batch()
            batch.delivered = Set(parts[1].arrayValue?.compactMap { $0.stringValue } ?? [])
            batch.read = Set(parts[2].arrayValue?.compactMap { $0.stringValue } ?? [])
            batch.opened = Set(parts[3].arrayValue?.compactMap { $0.stringValue } ?? [])
            batch.due = parts.count > 4 ? (parts[4].numberValue ?? .infinity) : .infinity
            out.batches[key] = batch
        }
        return out
    }

    /// The waiting receipts come back after a restart: what was due while
    /// the app was closed goes at once, and the rest waits where it was.
    public mutating func restore(_ saved: PendingReceipts, read: Bool, groupRead: Bool, now: Double) {
        for key in saved.batches.keys.sorted() {
            guard let batch = saved.batches[key] else { continue }
            let peer = PendingReceipts.person(of: key)
            let group = PendingReceipts.group(of: key)
            for id in batch.delivered {
                note(peer: peer, kind: .delivered, id: id, group: group, read: read, groupRead: groupRead, now: now)
            }
            for id in batch.read {
                note(peer: peer, kind: .read, id: id, group: group, read: read, groupRead: groupRead, now: now)
            }
            for id in batch.opened {
                note(peer: peer, kind: .opened, id: id, group: group, read: read, groupRead: groupRead, now: now)
            }
            bringForward(key: key, due: Receipts.restoredDue(batch.due, now: now))
        }
    }
}

extension Receipts {
    /// When a batch must leave, once this receipt is added to it at `now`:
    /// as soon as the most urgent one in it.
    public static func receiptDue(_ due: Double?, kind: ReceiptKind, group: Bool, now: Double) -> Double {
        min(due ?? .infinity, now + receiptDelay(kind, group: group))
    }

    /// The person a batch of receipts goes to: the key is "<person>" or
    /// "<person> <group>".
    public static func receiptPerson(_ key: String) -> String {
        key.split(separator: " ").first.map(String.init) ?? key
    }

    /// Which waiting batches leave at `now`: the people whose batch is due
    /// (all their batches go together, in one request) and how long until
    /// the next one is due (nil: nothing else waits).
    public static func receiptsDue(_ batches: [(key: String, due: Double)],
                                   now: Double) -> (people: [String], wait: Double?) {
        let late: (Double) -> Bool = { due in !(due > now) || due > now + groupDelayMs }
        var people: [String] = []
        for batch in batches where late(batch.due) {
            let person = receiptPerson(batch.key)
            if !people.contains(person) { people.append(person) }
        }
        var wait: Double?
        for batch in batches {
            let person = receiptPerson(batch.key)
            if people.contains(person) { continue }
            wait = min(wait ?? .infinity, batch.due - now)
        }
        return (people, wait == .infinity ? nil : wait)
    }

    /// A saved batch's deadline after a restart: never later than a receipt
    /// noted now would be, and due at once if it wasn't saved with one.
    public static func restoredDue(_ saved: Double?, now: Double) -> Double {
        guard let saved, saved.isFinite else { return now }
        return min(saved, now + groupDelayMs)
    }
}
