// The app's database: what the web client keeps in IndexedDB
// (`web/src/lib/db.ts`), kept in SQLite.
//
// The shape is the web client's, table for table:
//
//   kv        — the `kv` object store: the identity, the chain, the peers' keys
//   seen      — the `seen` store: every message id ever received, kept even
//               when the chat is deleted so a replayed old envelope never
//               shows up twice
//   messages  — the `messages` store, keyed (peer, id) with the byPeerTs index
//
// The values in `kv` are JSON: the port's own serializer (JSONValue), because
// the chain and the keys are JSON objects on both clients, and the bytes of a
// chain key are base64url — IndexedDB can hold a Uint8Array and this one holds
// text.
//
// Decrypted media is NOT here: photos and audio are files on disk (stage 2's
// "media as files on disk"), and a 4 MB photo in a chat table is a bad idea on
// any client.

import Foundation

/// A message this device received, as it is kept.
public struct ReceivedMessage: Sendable, Equatable {
    /// Whose chat it belongs to: the sender (a group message is under the
    /// member who sent it, like the web client keys it).
    public var peer: String
    /// The envelope's id (the sender's).
    public var id: String
    /// The sender's clock (claimed).
    public var ts: Double
    /// When the server got it (its stamp), else when it arrived here.
    public var at: Double
    /// What it says. nil: a payload type this app does not know — the message
    /// is here, but its body is only readable by a newer cha7.
    public var payload: Payload?
    /// The payload's type tag ("text", "media", …), kept so a screen can tell
    /// a photo from a note without decoding 500 bodies. nil when the payload
    /// type is one this app does not know.
    public var type: String?

    public init(peer: String, id: String, ts: Double, at: Double, payload: Payload?, type: String?) {
        self.peer = peer
        self.id = id
        self.ts = ts
        self.at = at
        self.payload = payload
        self.type = type
    }
}

/// The app's storage.
public final class Store: Sendable {
    public let db: Db

    /// The schema, one step per version. A step only runs when the file is
    /// behind it, so this is safe to call on every launch.
    public static let steps: [[String]] = [
        [
            "CREATE TABLE kv (k TEXT PRIMARY KEY, v TEXT NOT NULL) WITHOUT ROWID",
            """
            CREATE TABLE seen (peer TEXT NOT NULL, id TEXT NOT NULL, at REAL NOT NULL,
                               PRIMARY KEY (peer, id)) WITHOUT ROWID
            """,
            """
            CREATE TABLE messages (peer TEXT NOT NULL, id TEXT NOT NULL, ts REAL NOT NULL,
                                   at REAL NOT NULL, ptype TEXT, body TEXT,
                                   PRIMARY KEY (peer, id))
            """,
            "CREATE INDEX messages_by_peer_ts ON messages (peer, ts)",
        ],
    ]

    /// Opens the database at `path` (a file, or ":memory:") and brings the
    /// schema up to date.
    public init(path: String) throws {
        db = try Db.open(path: path)
        try db.migrate(Self.steps)
    }

    /// Wraps a database that is already open (a test with two stores on one
    /// file, an app that hands the same connection to several stores).
    public init(db: Db) throws {
        self.db = db
        try db.migrate(Self.steps)
    }

    /// Where the app's file goes: `~/Library/Application Support/cha7/cha7.sqlite`.
    public static func defaultPath(fileManager: FileManager = .default) -> String? {
        guard let dir = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("cha7", isDirectory: true)
            .appendingPathComponent("cha7.sqlite").path
    }

    // ---------- the reads the app needs ----------

    /// The newest messages of one chat, newest first (the screen's shape;
    /// `before` is the ts to page from).
    public func messages(peer: String, limit: Int, before: Double? = nil) throws -> [ReceivedMessage] {
        var out: [ReceivedMessage] = []
        let sql = before == nil
            ? "SELECT peer, id, ts, at, ptype, body FROM messages WHERE peer = ? ORDER BY ts DESC LIMIT ?"
            : "SELECT peer, id, ts, at, ptype, body FROM messages WHERE peer = ? AND ts < ? ORDER BY ts DESC LIMIT ?"
        let params: [SQLValue]
        if let before {
            params = [.text(peer), .real(before), .integer(Int64(limit))]
        } else {
            params = [.text(peer), .integer(Int64(limit))]
        }
        try db.query(sql, params) { out.append(Store.row($0)) }
        return out
    }

    /// How many messages of one chat are kept.
    public func messageCount(peer: String) throws -> Int {
        Int((try db.scalar("SELECT count(*) FROM messages WHERE peer = ?", [.text(peer)])?.integerValue ?? 0))
    }

    /// Whether this message id was ever received in this chat (the rule that
    /// keeps a replayed envelope from showing up twice).
    public func hasSeen(peer: String, id: String) throws -> Bool {
        try db.scalar("SELECT 1 FROM seen WHERE peer = ? AND id = ? LIMIT 1", [.text(peer), .text(id)]) != nil
    }

    private static func row(_ r: Row) -> ReceivedMessage {
        // The body is the payload's own JSON, read back by the same decoder
        // that reads what arrives off the wire.
        var payload: Payload?
        if let body = r.text(5) { payload = Payload.decode(json: body).payload }
        return ReceivedMessage(peer: r.text(0) ?? "", id: r.text(1) ?? "", ts: r.double(2), at: r.double(3),
                               payload: payload, type: r.text(4))
    }
}

// ---------- the keys' store (the web client's `kv`) ----------

extension Store: KeyStore {
    public func get(_ key: String) async -> JSONValue? {
        guard let text = try? db.scalar("SELECT v FROM kv WHERE k = ?", [.text(key)])?.textValue else { return nil }
        return JSONValue.tryParse(text)
    }

    public func set(_ key: String, _ value: JSONValue) async {
        // The key order of what was set is what comes back: the port's own
        // serializer is what writes it.
        _ = try? db.run("INSERT INTO kv (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v",
                    [.text(key), .text(JSONValue.stringify(value))])
    }

    public func del(_ key: String) async {
        _ = try? db.run("DELETE FROM kv WHERE k = ?", [.text(key)])
    }
}

// ---------- the messages (the web client's one batch, one transaction) ----------

extension Store: IncomingStore {
    /// The whole frame in ONE transaction, like the web client's `batchTx`: a
    /// message that is already `seen` is acked but not written twice, and a
    /// message this app cannot read keeps its row without a body.
    ///
    /// A batch the database refuses goes in again ONE by one, which is what the
    /// web client's `receiveBatch` does: the ninety-nine good messages next to
    /// a bad one are not its fault, and each one that still fails is `failed`
    /// alone — no ack, so the server sends it again.
    public func store(_ items: [Incoming]) async -> [Taken] {
        if items.isEmpty { return [] }
        if let answers = try? write(items) { return answers }
        return items.map { item in (try? write([item])) != nil ? .done : .failed }
    }

    /// One transaction: the whole batch, or nothing.
    private func write(_ items: [Incoming]) throws -> [Taken] {
        try db.transaction { w in
            var out: [Taken] = []
            for item in items {
                let already = try w.scalar("SELECT 1 FROM seen WHERE peer = ? AND id = ? LIMIT 1",
                                           [.text(item.from), .text(item.id)]) != nil
                if already {
                    out.append(.done)      // a replay: ack it, write nothing
                    continue
                }
                try w.run("INSERT INTO seen (peer, id, at) VALUES (?, ?, ?)",
                          [.text(item.from), .text(item.id), .real(item.at)])
                try w.run("INSERT INTO messages (peer, id, ts, at, ptype, body) VALUES (?, ?, ?, ?, ?, ?)",
                          [.text(item.from), .text(item.id), .real(item.ts), .real(item.at),
                           .optText(item.payload?.type), .optText(item.payload?.jsonString())])
                out.append(.done)
            }
            return out
        }
    }
}
