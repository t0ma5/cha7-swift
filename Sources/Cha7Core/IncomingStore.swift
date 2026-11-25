// Where received messages go. The TypeScript's `Incoming` / `Taken` /
// `onBatch` (web/src/lib/inbox.ts), with the store itself left open: the
// web client writes to IndexedDB (web/src/lib/db.ts), the native client
// writes to SQLite. What both do is the same, and that is what lives here:
// the messages of one frame go in as a BATCH, and what became of each comes
// back.

import Foundation

/// One message that arrived.
public struct Incoming: Sendable, Equatable {
    /// The envelope's id (the sender's).
    public var id: String
    /// The sender's public key.
    public var from: String
    /// The sender's clock (claimed).
    public var ts: Double
    /// When the server got it: its stamp for stored messages, else now (the
    /// live one). The sender can't set this.
    public var at: Double
    /// nil: it decrypted fine but its type is unknown, so this app may be out
    /// of date. From people I trust it can be left on the server for a newer
    /// app; from anyone else it is junk.
    public var payload: Payload?

    public init(id: String, from: String, ts: Double, at: Double, payload: Payload?) {
        self.id = id
        self.from = from
        self.ts = ts
        self.at = at
        self.payload = payload
    }
}

/// What became of one received message.
public enum Taken: String, Sendable, Equatable {
    /// Stored, or dropped for good (ack it).
    case done
    /// Left on the server for a newer app (no ack).
    case wait
    /// Could not be stored (no ack: it comes again later).
    case failed
}

/// Where received messages go.
///
/// The messages of one frame, in order (up to 200 that waited on the server,
/// or 1 live one). It must resolve once they are safely stored, with what
/// became of each; a rejection counts as `failed` for all of them.
public protocol IncomingStore: Sendable {
    /// The batch, stored. The answer per message, and what is left to do
    /// outside the database (a receipt to send, a file to fetch, a pop-up).
    func store(_ items: [Incoming], ctx: BatchCtx) async -> BatchResult
}

/// The store of the tests (and of an app that does not persist anything):
/// everything in memory, everything stored.
public actor MemoryIncomingStore: IncomingStore {
    private var stored: [Incoming] = []
    /// What the next `store` answers, per item (the tests steer it).
    private var answers: [Taken] = []
    /// How many times the store was asked.
    private(set) var batches = 0

    public init(answers: [Taken] = []) {
        self.answers = answers
    }

    public func store(_ items: [Incoming], ctx: BatchCtx) async -> BatchResult {
        batches += 1
        let taken = items.enumerated().map { index, _ in
            index < answers.count ? answers[index] : .done
        }
        for (index, item) in items.enumerated() where taken[index] == .done {
            stored.append(item)
        }
        return BatchResult(taken: taken)
    }

    /// Everything that was stored.
    public var messages: [Incoming] { stored }

    /// The messages of one sender.
    public func messages(from pub: String) -> [Incoming] {
        stored.filter { $0.from == pub }
    }
}
