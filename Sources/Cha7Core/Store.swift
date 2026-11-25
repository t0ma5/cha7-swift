// The app's database: what the web client keeps in IndexedDB
// (`web/src/lib/db.ts`), kept in SQLite.
//
// The tables are the web client's object stores, one for one:
//
//   kv        — the `kv` store: the identity, the chain, the peers' keys
//   seen      — the `seen` store: every message id ever received, kept even
//               after the chat is deleted so a replayed envelope never shows up
//               twice
//   messages  — the `messages` store, keyed (peer, id), with the byPeerTs index
//   contacts  — the `contacts` store: the chat list
//
// The differences are the ones a database makes possible, and they are the
// reason this is not a JSON file:
//
//   * a row's fields are COLUMNS (`Rows.swift`), so the chat list is one
//     `SELECT … ORDER BY pinned DESC, last_ts DESC LIMIT n`. The web client
//     reads every contact it owns (`db.ts:643`) on every incoming frame and
//     sorts them in JS, because IndexedDB has no query.
//   * a page of a chat reads its page (`listMessagesBefore`), not its history.
//     In the browser that is a cursor walked backwards with a counter; here it
//     is one statement.
//   * the fat fields stay where they are: a list query names the columns it
//     wants and never touches `body`, so a chat with 500 messages does not
//     decode 500 payloads to draw 500 bubbles.
//   * decrypted media is not in here at all: photos and audio are files on
//     disk, and `messages.have` is the column that says so.
//
// The values in `kv` are the port's own JSON: the chain and the keys are JSON
// objects on both clients, and a chain key is base64url text — IndexedDB could
// hold a Uint8Array, this one holds the same bytes as text.

import Foundation

/// The half of a chat's ordering that a page needs: two messages can share a
/// millisecond, and then the id is what makes the order, and the paging, exact
/// (`db.ts:409-428`: the index is ordered by ts and then by the primary key, so
/// a cursor that only knew `ts` would skip or repeat the twins).
public struct ChatCursor: Sendable, Equatable {
    public var ts: Double
    public var id: String

    public init(ts: Double, id: String) {
        self.ts = ts; self.id = id
    }
}

/// The app's storage.
public final class Store: Sendable {
    public let db: Db

    /// The schema, one step per version. A step only runs when the file is
    /// behind it, so this is safe to call on every launch; one step is one
    /// transaction, so a file that fails halfway is still the file it was.
    ///
    /// Step 1 is what the first storage commit created and it stays untouched,
    /// the way the web client's `VERSION = 4` keeps its earlier versions: a
    /// device that already has a step-1 file is upgraded by step 2, and its
    /// messages are re-read by it rather than thrown away.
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
        [
            // The chat list. WITHOUT ROWID, which has a second benefit: SQLite
            // appends the primary key to every secondary index of such a table,
            // so `contacts_list` orders by (pinned, last_ts) and then by pub for
            // free. The web client's sort is `pinned, lastTs` and nothing else,
            // so two chats in the same millisecond come out in whatever order
            // the Map happened to have; here they have an order, and a chat does
            // not move down the list between one reload and the next.
            """
            CREATE TABLE contacts (pub TEXT PRIMARY KEY, name TEXT NOT NULL,
                                   alias TEXT NOT NULL DEFAULT '', status TEXT NOT NULL,
                                   added REAL NOT NULL DEFAULT 0, last_ts REAL NOT NULL DEFAULT 0,
                                   last_text TEXT NOT NULL DEFAULT '', last_out INTEGER NOT NULL DEFAULT 0,
                                   unread INTEGER NOT NULL DEFAULT 0, pinned INTEGER NOT NULL DEFAULT 0,
                                   muted INTEGER NOT NULL DEFAULT 0) WITHOUT ROWID
            """,
            "CREATE INDEX contacts_list ON contacts (pinned DESC, last_ts DESC)",

            // `pruneSeen` in the browser is a full scan of the store with a
            // cursor (`db.ts:750`): the age was never indexable there.
            "CREATE INDEX seen_at ON seen (at)",

            // A message's row, decomposed: the three clocks, the flags a screen
            // reads, and `body` — the payload's own JSON — last, because it is
            // the one field a list never wants.
            //
            // The old table is renamed, not dropped, and its index goes with it
            // by hand: renaming a table leaves its index names behind, and the
            // new table wants the good one.
            "DROP INDEX messages_by_peer_ts",
            "ALTER TABLE messages RENAME TO messages_v1",
            """
            CREATE TABLE messages (peer TEXT NOT NULL, id TEXT NOT NULL,
                                   out INTEGER NOT NULL DEFAULT 0, sender TEXT,
                                   ts REAL NOT NULL, sts REAL, rcv REAL,
                                   status TEXT NOT NULL, ptype TEXT, kind TEXT,
                                   text TEXT NOT NULL DEFAULT '', media TEXT,
                                   have INTEGER NOT NULL DEFAULT 0, reply TEXT, once TEXT,
                                   edited REAL, deleted INTEGER NOT NULL DEFAULT 0,
                                   starred INTEGER NOT NULL DEFAULT 0, fwd INTEGER NOT NULL DEFAULT 0,
                                   react_me TEXT, react_them TEXT, body TEXT,
                                   PRIMARY KEY (peer, id))
            """,
            // DESC in the index, so the newest page is a forward walk and the
            // tie-break by id is inside the key.
            "CREATE INDEX messages_by_peer_ts ON messages (peer, ts DESC, id DESC)",

            // The step-1 rows, read by the new shape. Their `at` was the
            // server's stamp and their `ts` the sender's claim, which are this
            // schema's `rcv` and `sts` — and `min(at, rcv)`, which is what the
            // new `ts` means, is `at` either way, so the chat keeps its order.
            //
            // What step 1 had no column for (once, reactions, the media record)
            // is taken out of `body` with SQLite's own JSON, which is how a
            // photo from the old build still knows it is a photo. Those rows
            // stay rows: step 1 wrote one for every delivery, including the ones
            // the app never showed, and a migration that deletes data to look
            // tidy is a migration with a bug in it. A row with no `kind` is
            // simply not a bubble.
            """
            INSERT INTO messages (peer, id, ts, sts, rcv, status, ptype, kind, text, media, fwd, body)
            SELECT peer, id, at, ts, at, 'received', ptype,
                   CASE WHEN json_valid(body) THEN
                        CASE json_extract(body, '$.t')
                             WHEN 'text'  THEN 'text'
                             WHEN 'media' THEN json_extract(body, '$.kind')
                        END
                   END,
                   COALESCE(CASE WHEN json_valid(body) THEN json_extract(body, '$.text') END,
                            CASE WHEN json_valid(body) THEN json_extract(body, '$.caption') END, ''),
                   CASE WHEN json_valid(body) AND json_extract(body, '$.t') = 'media' THEN
                        json_object('id', json_extract(body, '$.blob.id'),
                                    'key', json_extract(body, '$.blob.key'),
                                    'nb', json_extract(body, '$.blob.nb'),
                                    'n', json_extract(body, '$.blob.n'),
                                    'size', json_extract(body, '$.blob.size'),
                                    'at', json_extract(body, '$.blob.at'),
                                    'kind', json_extract(body, '$.kind'),
                                    'mime', json_extract(body, '$.mime'),
                                    'have', 0,
                                    'w', json_extract(body, '$.w'),
                                    'h', json_extract(body, '$.h'),
                                    'dur', json_extract(body, '$.dur'),
                                    'thumb', json_extract(body, '$.thumb'),
                                    'fname', json_extract(body, '$.fname'))
                   END,
                   CASE WHEN json_valid(body) THEN COALESCE(json_extract(body, '$.fwd'), 0) ELSE 0 END,
                   body
            FROM messages_v1
            """,
            "DROP TABLE messages_v1",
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

    // ---------- writing a row ----------

    /// A message, written whole — the equivalent of the web client's `put`
    /// (`db.ts:376`), which is what it uses for every change, partial or not.
    ///
    /// Whole-row means the caller read the row it is changing: an UPSERT that
    /// writes `starred` back as the copy it has will clear a star somebody else
    /// put there. A change of one field wants one statement, and `markAllSeen`
    /// is what that looks like.
    ///
    /// The one field a whole-row write does NOT replace is `body`. It is the
    /// payload as it arrived, and a screen that stars a message, or a download
    /// that reports itself, has no payload in its hand and must not erase it.
    /// A change of what the payload *says* — an edit — brings its own.
    @discardableResult
    public func save(_ m: Message, body: String? = nil) throws -> Int {
        try db.run(Self.putMessage, Self.params(m, body: body))
    }

    /// A contact, written whole. Same rule as a message's row.
    @discardableResult
    public func save(_ c: Contact) throws -> Int {
        try db.run(Self.putContact, Self.params(c))
    }

    // ---------- one chat ----------

    /// The newest `limit` messages of one chat, oldest first: the shape a chat
    /// window appends to. `listMessages` (`db.ts:399`) is the same thing, for
    /// the same reason — the tail is what a chat opens with.
    public func listMessages(peer: String, limit: Int = 500) throws -> [Message] {
        var out: [Message] = []
        try db.query("SELECT \(Self.columns) FROM messages WHERE peer = ? ORDER BY ts DESC, id DESC LIMIT ?",
                     [.text(peer), .integer(Int64(limit))]) { out.append(Self.row($0)) }
        return out.reversed()
    }

    /// The page just older than `cursor`, oldest first — what scrolling up asks
    /// for. Rows sharing the cursor's millisecond are ordered by id, and the
    /// cursor's own row and its later twins are left out (`db.ts:424`).
    public func listMessagesBefore(peer: String, cursor: ChatCursor, limit: Int = 100) throws -> [Message] {
        var out: [Message] = []
        try db.query("""
            SELECT \(Self.columns) FROM messages
            WHERE peer = ? AND (ts < ? OR (ts = ? AND id < ?))
            ORDER BY ts DESC, id DESC LIMIT ?
            """, [.text(peer), .real(cursor.ts), .real(cursor.ts), .text(cursor.id), .integer(Int64(limit))]) {
            out.append(Self.row($0))
        }
        return out.reversed()
    }

    /// The page just newer than `cursor`, oldest first: what a chat that was
    /// left open catches up with.
    public func listMessagesNewerThan(peer: String, cursor: ChatCursor, limit: Int = 100) throws -> [Message] {
        var out: [Message] = []
        try db.query("""
            SELECT \(Self.columns) FROM messages
            WHERE peer = ? AND (ts > ? OR (ts = ? AND id > ?))
            ORDER BY ts ASC, id ASC LIMIT ?
            """, [.text(peer), .real(cursor.ts), .real(cursor.ts), .text(cursor.id), .integer(Int64(limit))]) {
            out.append(Self.row($0))
        }
        return out
    }

    /// One row. nil when it is not here.
    public func message(peer: String, id: String) throws -> Message? {
        var out: Message?
        try db.query("SELECT \(Self.columns) FROM messages WHERE peer = ? AND id = ?",
                     [.text(peer), .text(id)]) { out = Self.row($0) }
        return out
    }

    /// How many rows of one chat are kept.
    public func messageCount(peer: String) throws -> Int {
        Int(try db.scalar("SELECT count(*) FROM messages WHERE peer = ?", [.text(peer)])?.integerValue ?? 0)
    }

    /// The payload of one row, opened. The list queries leave the body out on
    /// purpose; this is what a screen calls when it really needs it — to forward
    /// something, to re-fetch a file, or to say "a newer cha7 wrote this".
    public func payload(peer: String, id: String) throws -> Payload? {
        guard let text = try db.scalar("SELECT body FROM messages WHERE peer = ? AND id = ?",
                                       [.text(peer), .text(id)])?.textValue else { return nil }
        return Payload.decode(json: text).payload
    }

    /// Everything of theirs that I have not looked at becomes `seen`, and the
    /// count says how many — which is what a `read` receipt is made of.
    ///
    /// One statement, where the web client opens a cursor over the chat's whole
    /// history and rewrites every row it walks past (`db.ts:726`).
    @discardableResult
    public func markAllSeen(peer: String) throws -> Int {
        try db.run("UPDATE messages SET status = 'seen' WHERE peer = ? AND out = 0 AND status = 'received'",
                   [.text(peer)])
    }

    /// A chat's rows and its contact, keeping `seen`: the ids this app ever
    /// received stay, so what the server sends again does not come back as new
    /// (`db.ts:207`). The decrypted files go with the rows (they are files on
    /// disk, not rows, and their record lives inside the row that is going).
    @discardableResult
    public func deleteChat(peer: String) throws -> Int {
        try db.transaction { w in
            let gone = try w.run("DELETE FROM messages WHERE peer = ?", [.text(peer)])
            _ = try w.run("DELETE FROM contacts WHERE pub = ?", [.text(peer)])
            return gone
        }
    }

    // ---------- the chat list ----------

    /// The list, in the order the app shows it: pinned first, then by what
    /// arrived last. A chat waiting for an answer (`request`) is not in it —
    /// `requestList` is the other list (`chats.svelte.ts:293`).
    public func chatList(limit: Int? = nil) throws -> [Contact] {
        try contacts(where: "status <> 'request'", limit: limit)
    }

    /// The requests: people who messaged without being accepted. Same clock,
    /// their own list, and the badge counts them (`chats.svelte.ts:299`).
    public func requestList(limit: Int? = nil) throws -> [Contact] {
        try contacts(where: "status = 'request'", limit: limit)
    }

    private func contacts(where clause: String, limit: Int?) throws -> [Contact] {
        var out: [Contact] = []
        try db.query("""
            SELECT \(Self.contactColumns) FROM contacts WHERE \(clause)
            ORDER BY pinned DESC, last_ts DESC, pub LIMIT ?
            """, [.integer(Int64(limit ?? -1))]) { out.append(Self.contact($0)) }
        return out
    }

    /// The badge on the app's own icon: what has not been looked at, everywhere
    /// at once (`unreadTotal`, chats.svelte.ts:304). A chat I silenced is not
    /// nagging me, so it does not count; one I blocked never did. A chat I have
    /// not answered does.
    /// (A group adds two things — its `mentions`, and a pending invite counting
    /// as one — and gets them when the group port lands.)
    public func unreadTotal() throws -> Int {
        Int(try db.scalar("""
            SELECT COALESCE(SUM(CASE WHEN status = 'blocked' THEN 0
                                     WHEN muted <> 0 THEN 0
                                     ELSE unread END), 0)
            FROM contacts
            """)?.integerValue ?? 0)
    }

    public func contact(pub: String) throws -> Contact? {
        var out: Contact?
        try db.query("SELECT \(Self.contactColumns) FROM contacts WHERE pub = ?", [.text(pub)]) { out = Self.contact($0) }
        return out
    }

    // ---------- seen ----------

    /// Whether this message id was ever received from this sender: the rule that
    /// keeps a replayed envelope from showing up twice.
    public func hasSeen(peer: String, id: String) throws -> Bool {
        try db.scalar("SELECT 1 FROM seen WHERE peer = ? AND id = ? LIMIT 1", [.text(peer), .text(id)]) != nil
    }

    /// What the app forgets about having received: the markers older than
    /// `olderThan` (epoch ms) go, and with them the memory of a message the
    /// server could still send. The web client calls this once at startup with
    /// `RETENTION_MS + 2 days` (`chats.svelte.ts:371`), and the index on `at`
    /// makes it a range delete instead of a scan.
    @discardableResult
    public func pruneSeen(olderThan: Double) throws -> Int {
        try db.run("DELETE FROM seen WHERE at < ?", [.real(olderThan)])
    }

    // ---------- the row readers and writers ----------

    /// The columns a chat window and the chat list read. `body` is deliberately
    /// not among them: it is the whole payload, and 500 of them is a lot of JSON
    /// to decode in order to draw a list of bubbles.
    static let columns = "peer, id, out, sender, ts, sts, rcv, status, ptype, kind, text, media, have, "
        + "reply, once, edited, deleted, starred, fwd, react_me, react_them"

    static let contactColumns = "pub, name, alias, status, added, last_ts, last_text, last_out, unread, "
        + "pinned, muted"

    /// Which column holds what, as the same constants the SELECT list uses: a
    /// reader that counts by hand and a column list that grow apart is the classic
    /// way a row starts reading itself wrong, and the compiler cannot see it.
    private enum Column {
        static let peer = 0, id = 1, out = 2, sender = 3, ts = 4, sts = 5, rcv = 6, status = 7
        static let type = 8, kind = 9, text = 10, media = 11, have = 12, reply = 13, once = 14
        static let edited = 15, deleted = 16, starred = 17, fwd = 18, reactMe = 19, reactThem = 20
    }

    private static func row(_ r: Row) -> Message {
        var media: MediaMeta?
        if let text = r.text(Column.media), let json = JSONValue.tryParse(text) {
            media = MediaMeta.parse(json)
            // `have` lives in both places on purpose: inside the record, because
            // that is where the web client keeps it and an imported row arrives
            // with it there, and in its own column, because that is the one the
            // download queue's WHERE clause reads. Here, on the way out, the
            // column wins — so the file a screen is told about is the file the
            // queue believes in.
            media?.have = r.bool(Column.have)
        }
        var reply: Quote?
        if let text = r.text(Column.reply), let json = JSONValue.tryParse(text),
           case .some(let q) = Payload.parseQuote(json) { reply = q }
        var once: OnceInfo?
        if let text = r.text(Column.once), let json = JSONValue.tryParse(text) { once = OnceInfo.parse(json) }
        return Message(
            peer: r.text(Column.peer) ?? "", id: r.text(Column.id) ?? "", out: r.bool(Column.out),
            sender: r.text(Column.sender),
            ts: r.double(Column.ts), sts: r.optDouble(Column.sts), rcv: r.optDouble(Column.rcv),
            status: MessageStatus(rawValue: r.text(Column.status) ?? "") ?? .received,
            type: r.text(Column.type), kind: r.text(Column.kind).flatMap { MessageKind(rawValue: $0) },
            text: r.text(Column.text) ?? "", media: media, reply: reply, once: once,
            edited: r.optDouble(Column.edited), deleted: r.bool(Column.deleted),
            starred: r.bool(Column.starred), fwd: r.bool(Column.fwd),
            reactMe: r.text(Column.reactMe), reactThem: r.text(Column.reactThem)
        )
    }

    private static func contact(_ r: Row) -> Contact {
        Contact(pub: r.text(0) ?? "", name: r.text(1) ?? "", alias: r.text(2) ?? "",
                status: ContactStatus(rawValue: r.text(3) ?? "") ?? .request,
                added: r.double(4), lastTs: r.double(5), lastText: r.text(6) ?? "",
                lastOut: r.bool(7), unread: r.int(8), pinned: r.bool(9), muted: r.bool(10))
    }

    static func put(_ w: Runner, _ m: Message, body: String? = nil) throws {
        _ = try w.run(putMessage, params(m, body: body))
    }

    static let putMessage = """
        INSERT INTO messages (peer, id, out, sender, ts, sts, rcv, status, ptype, kind, text, media,
                              have, reply, once, edited, deleted, starred, fwd, react_me, react_them, body)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT (peer, id) DO UPDATE SET
            out = excluded.out, sender = excluded.sender, ts = excluded.ts, sts = excluded.sts,
            rcv = excluded.rcv, status = excluded.status, ptype = excluded.ptype, kind = excluded.kind,
            text = excluded.text, media = excluded.media, have = excluded.have, reply = excluded.reply,
            once = excluded.once, edited = excluded.edited, deleted = excluded.deleted,
            starred = excluded.starred, fwd = excluded.fwd, react_me = excluded.react_me,
            react_them = excluded.react_them, body = COALESCE(excluded.body, messages.body)
        """

    static let putContact = """
        INSERT INTO contacts (pub, name, alias, status, added, last_ts, last_text, last_out, unread,
                              pinned, muted)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT (pub) DO UPDATE SET
            name = excluded.name, alias = excluded.alias, status = excluded.status,
            added = excluded.added, last_ts = excluded.last_ts, last_text = excluded.last_text,
            last_out = excluded.last_out, unread = excluded.unread, pinned = excluded.pinned,
            muted = excluded.muted
        """

    /// The bindings of a row. A nil `body` means "the row keeps the one it has"
    /// (`putMessage`'s COALESCE): whoever changes one column has no payload in
    /// hand, and the payload that arrived is not its to erase.
    static func params(_ m: Message, body: String? = nil) -> [SQLValue] {
        [
            .text(m.peer), .text(m.id), .integer(m.out ? 1 : 0), .optText(m.sender),
            .real(m.ts), .optReal(m.sts), .optReal(m.rcv), .text(m.status.rawValue),
            .optText(m.type), .optText(m.kind?.rawValue), .text(m.text),
            .optText(m.media.map { JSONValue.stringify($0.json()) }),
            .integer(m.media?.have == true ? 1 : 0),
            .optText(m.reply.map { JSONValue.stringify($0.json()) }),
            .optText(m.once.map { JSONValue.stringify($0.json()) }),
            .optReal(m.edited), .integer(m.deleted ? 1 : 0), .integer(m.starred ? 1 : 0),
            .integer(m.fwd ? 1 : 0), .optText(m.reactMe), .optText(m.reactThem),
            .optText(body),
        ]
    }

    static func params(_ c: Contact) -> [SQLValue] {
        [.text(c.pub), .text(c.name), .text(c.alias), .text(c.status.rawValue), .real(c.added),
         .real(c.lastTs), .text(c.lastText), .integer(c.lastOut ? 1 : 0), .integer(Int64(c.unread)),
         .integer(c.pinned ? 1 : 0), .integer(c.muted ? 1 : 0)]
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

// ---------- the deliveries (what the driver hands over) ----------

extension Store: IncomingStore {
    /// The whole frame in ONE transaction, like the web client's `batchTx`
    /// (`db.ts:609`), and answered item by item.
    ///
    /// What it keeps is what the web client's planner keeps for the chat itself:
    /// a `text` or a `media` message becomes a row, and everything else this app
    /// understands leaves only the memory of having arrived. An unknown payload
    /// type leaves with nothing at all (`batch.ts:348`): a row would say
    /// "a message", and the web client would rather show nothing than an empty
    /// bubble.
    ///
    /// This is the driver's seam, not the app's plan. The planner that replaces
    /// it (`planBatch`) adds what the web client does in the same transaction —
    /// the contact's preview and unread count, the receipt to send back — and it
    /// answers `wait` for a payload this app cannot read, which needs to know
    /// who sent it and this writer cannot.
    public func store(_ items: [Incoming]) async -> [Taken] {
        if items.isEmpty { return [] }
        if let answers = try? write(items, now: Date().millisSinceEpoch) { return answers }
        // The web client's `receiveBatch` (`chats.svelte.ts:636`): a frame the
        // database refuses goes in again one by one, because the ninety-nine
        // good messages next to a bad one are not its fault. Each item that
        // still fails is `failed` on its own — no ack, so the server sends it
        // again.
        return items.map { item in (try? write([item], now: Date().millisSinceEpoch)) != nil ? .done : .failed }
    }

    /// One transaction: the whole batch, or nothing.
    private func write(_ items: [Incoming], now: Double) throws -> [Taken] {
        try db.transaction { w in
            var out: [Taken] = []
            for item in items {
                guard let m = Self.delivery(item, now: now) else {
                    out.append(.done)
                    continue
                }
                // The dedupe and the marker in one statement: `INSERT OR IGNORE`
                // answers whether this (sender, id) was here before by the rows
                // it changed. The web client needs both a lookup and a Set of
                // its own, because IndexedDB has nothing like this. A replay —
                // inside this frame or three reconnects later — is acked and
                // writes nothing, which is also what the web client does with
                // it: no second row, and no second receipt.
                let arrived = try w.run("INSERT OR IGNORE INTO seen (peer, id, at) VALUES (?, ?, ?)",
                                        [.text(item.from), .text(item.id), .real(now)])
                if arrived == 0 {
                    out.append(.done)
                    continue
                }
                // The payload travels with the row: the columns are what a list
                // draws, and this is what a screen opens when it wants the
                // message itself.
                try Self.put(w, m, body: item.payload.map { $0.jsonString() })
                out.append(.done)
            }
            return out
        }
    }

    /// What a delivery becomes: a row, or nothing at all.
    ///
    /// The clocks are the web client's (`batch.ts:414`): the chat's order is
    /// `min(the server's stamp, my clock now)` — a sender cannot backdate a
    /// message into the past, and a device that was away places the messages
    /// that waited for it where they belong, not all at the bottom. The
    /// sender's own clock is kept as the claim it is.
    ///
    /// Two things a delivery cannot say, and so this writer cannot know: who
    /// `me` is (a message of this device's own account would land here as
    /// somebody else's), and whether the chat is on screen (which decides
    /// `seen` against `received`, and whether the unread count moves). Both are
    /// the planner's.
    static func delivery(_ item: Incoming, now: Double) -> Message? {
        let ts = min(item.at, now)
        guard let payload = item.payload else { return nil }
        switch payload {
        case .text(let p):
            return Message(peer: item.from, id: item.id, out: false, ts: ts, sts: item.ts, rcv: now,
                           status: .received, type: "text", kind: .text, text: p.text, reply: p.reply,
                           once: p.once == true ? OnceInfo(st: .closed, k: OnceInfo.kind(of: .text, fname: nil)) : nil,
                           fwd: p.fwd == true)
        case .media(let p):
            let kind = MessageKind(rawValue: p.kind.rawValue)
            return Message(peer: item.from, id: item.id, out: false, ts: ts, sts: item.ts, rcv: now,
                           status: .received, type: "media", kind: kind, text: p.caption ?? "",
                           media: MediaMeta(p), reply: p.reply,
                           once: p.once == true
                                ? OnceInfo(st: .closed, k: OnceInfo.kind(of: kind ?? .text, fname: p.fname)) : nil,
                           fwd: p.fwd == true)
        default:
            // edit, delete, react, receipt, sync, hello, p2p: the web client
            // changes a row it already has, or sends something back, and that is
            // the planner's work. Not this writer's, and acked either way: the
            // server has done its job.
            return nil
        }
    }
}
