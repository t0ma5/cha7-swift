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

import CSQLite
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

    /// The unknown messages of each sender that are waiting on the server (the
    /// web's `unknownIds`): it is a property of this session's inbox, not of
    /// the chat, so it is not in the database.
    let unknownIds = UnknownIds()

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
        [
            // The safety number's mark: "I compared the sixty digits with
            // them and they were the same". It is a fact about the PERSON and
            // not about a message, so it lives on the contact's row, next to
            // the name and the pin.
            //
            // The web keeps it on the chat record (db.ts:143) and the chat
            // record is the contact's row here. The ALTER leaves the rows
            // that are already there exactly as they were, with the mark
            // off.
            "ALTER TABLE contacts ADD COLUMN verified INTEGER NOT NULL DEFAULT 0",
        ],
        [
            // A disappearing message: the timer it was sent under (`ttl`) and
            // the hour this device deletes it (`exp`).
            //
            // They are two columns and not a column of JSON because the sweep
            // asks one question of the whole table (`which rows are due?`) and
            // an index answers it without opening any of the other rows — the
            // web's `byExp` index does the same over its object store.
            "ALTER TABLE messages ADD COLUMN ttl INTEGER",
            "ALTER TABLE messages ADD COLUMN exp REAL",
            "CREATE INDEX messages_by_exp ON messages (exp) WHERE exp IS NOT NULL",
        ],
        [
            // A shared contact and a shared place: the two messages that are
            // not text and not media, and whose content IS the row.
            //
            // They are columns of JSON (the web keeps them on the message
            // object, `db.ts:139`) and not text: the bubble draws them, and
            // nothing else reads them.
            "ALTER TABLE messages ADD COLUMN card TEXT",
            "ALTER TABLE messages ADD COLUMN loc TEXT",
        ],
        [
            // An archived chat: out of the list, behind its "Archived" entry.
            //
            // It is a column of the chat's row, like the pin and the mute, and
            // it travels to my other devices as a sync frame.
            "ALTER TABLE contacts ADD COLUMN archived INTEGER NOT NULL DEFAULT 0",
        ],
        [
            // A group chat. Two things are new: the chat's row says what the
            // group knows about itself (its members, its owner, its version),
            // and a message of mine says how far it got with each member it
            // went to.
            //
            // They are columns of JSON, like `card` and `loc`: the chat reads
            // them and the list does not. A group chat is stored like any
            // chat — a row in `contacts` whose `pub` is the group's id and
            // message rows whose `peer` is that id — so nothing else moves.
            "ALTER TABLE contacts ADD COLUMN grp TEXT",
            "ALTER TABLE messages ADD COLUMN mem TEXT",
            "ALTER TABLE messages ADD COLUMN sys TEXT",
            "ALTER TABLE messages ADD COLUMN reacts TEXT",
            "ALTER TABLE messages ADD COLUMN mentions TEXT",
        ],
        [
            // When the receipts of a message of mine came: `d` delivered, `r`
            // read (the web's `rc`, `db.ts:145`). The ticks say "Read 21:07"
            // with it, and it is a column of JSON because only the bubble
            // reads it.
            "ALTER TABLE messages ADD COLUMN rc TEXT",
        ],
        [
            // An imported message: where it came from ("whatsapp" or
            // "telegram"). The bubble says so next to its time (the web's
            // `imported`, db.ts:143), and an imported message has no time of
            // its own edit.
            //
            // It is a column of its own and not a column of JSON because the
            // line of time reads it on its own: the ALTER leaves the rows
            // that are already there exactly as they were, with the mark
            // off.
            "ALTER TABLE messages ADD COLUMN imported TEXT",
        ],
        [
            // The app lock: the content of a row leaves the clear columns and
            // goes into a sealed blob.
            //
            // The tables become views over the tables as they are on disk: the
            // columns the database orders, pages by and filters on stay in the
            // clear (they are metadata, and a query must not have to open a
            // row to answer), and the content — the text of a message, the
            // quote it answers, the name of a chat — is sealed into one blob
            // with the database key.
            //
            // The view is what opens it again: the app reads the same rows it
            // always read, and the seal happens inside SQLite's own triggers,
            // so the plaintext never reaches the file.
            "ALTER TABLE messages RENAME TO messages_raw",
            "ALTER TABLE messages_raw ADD COLUMN sealed BLOB",
            "ALTER TABLE contacts RENAME TO contacts_raw",
            "ALTER TABLE contacts_raw ADD COLUMN sealed BLOB",
            "ALTER TABLE kv ADD COLUMN sealed BLOB",
            Store.messagesView,
            Store.messagesInsert,
            Store.messagesUpdate,
            Store.messagesDelete,
            Store.contactsView,
            Store.contactsInsert,
            Store.contactsUpdate,
            Store.contactsDelete,
            Store.kvSealInsert,
            Store.kvSealUpdate,
        ],
    ]

    // MARK: - The app lock: the sealed views

    /// The messages the app reads: the rows as they are, with the content
    /// opened.
    ///
    /// A row with no `sealed` blob is a plain row, and the plain columns are
    /// what it shows; a row with one is sealed, and the content comes out of
    /// the blob. The columns the database orders, pages by and filters on are
    /// never sealed.
    static let messagesView = """
        CREATE VIEW messages AS
        SELECT peer, id, out, sender, ts, sts, rcv, status, ptype, kind,
               CASE WHEN sealed IS NULL THEN text
                    ELSE json_extract(cha7_open('messages', peer || '|' || id, sealed), '$.text') END AS text,
               media, have,
               CASE WHEN sealed IS NULL THEN reply
                    ELSE json_extract(cha7_open('messages', peer || '|' || id, sealed), '$.reply') END AS reply,
               once, edited, deleted, starred, fwd, react_me, react_them, ttl, exp,
               CASE WHEN sealed IS NULL THEN card
                    ELSE json_extract(cha7_open('messages', peer || '|' || id, sealed), '$.card') END AS card,
               CASE WHEN sealed IS NULL THEN loc
                    ELSE json_extract(cha7_open('messages', peer || '|' || id, sealed), '$.loc') END AS loc,
               mem, sys,
               CASE WHEN sealed IS NULL THEN reacts
                    ELSE json_extract(cha7_open('messages', peer || '|' || id, sealed), '$.reacts') END AS reacts,
               CASE WHEN sealed IS NULL THEN mentions
                    ELSE json_extract(cha7_open('messages', peer || '|' || id, sealed), '$.mentions') END AS mentions,
               rc, imported,
               CASE WHEN sealed IS NULL THEN body
                    ELSE json_extract(cha7_open('messages', peer || '|' || id, sealed), '$.body') END AS body
        FROM messages_raw
        """

    /// A message that is written: the row goes in, and the trigger seals the
    /// content into the blob (or leaves it in the clear, when the lock is
    /// off). The payload that arrived is kept when the writer has none: a
    /// change of one field must not erase it.
    static let messagesInsert = """
        CREATE TRIGGER messages_insert INSTEAD OF INSERT ON messages
        BEGIN
            INSERT OR IGNORE INTO messages_raw (peer, id, out, sender, ts, sts, rcv, status, ptype, kind,
                                               text, media, have, reply, once, edited, deleted, starred, fwd,
                                               react_me, react_them, ttl, exp, card, loc, mem, sys, reacts,
                                               mentions, rc, imported, body, sealed)
            VALUES (NEW.peer, NEW.id, COALESCE(NEW.out, 0), NEW.sender, COALESCE(NEW.ts, 0), NEW.sts, NEW.rcv,
                    COALESCE(NEW.status, 'received'), NEW.ptype,
                    NEW.kind, '', NEW.media, COALESCE(NEW.have, 0), NULL, NEW.once, NEW.edited,
                    COALESCE(NEW.deleted, 0), COALESCE(NEW.starred, 0),
                    COALESCE(NEW.fwd, 0), NEW.react_me, NEW.react_them, NEW.ttl, NEW.exp, NULL, NULL, NEW.mem, NEW.sys,
                    NULL, NULL, NEW.rc, NEW.imported, NULL, NULL);
            UPDATE messages_raw SET
                out = COALESCE(NEW.out, 0), sender = NEW.sender, ts = COALESCE(NEW.ts, 0), sts = NEW.sts, rcv = NEW.rcv,
                status = COALESCE(NEW.status, 'received'), ptype = NEW.ptype, kind = NEW.kind,
                text = CASE WHEN cha7_locked() = 1 THEN '' ELSE COALESCE(NEW.text, '') END,
                media = NEW.media, have = COALESCE(NEW.have, 0),
                reply = CASE WHEN cha7_locked() = 1 THEN NULL ELSE NEW.reply END,
                once = NEW.once, edited = NEW.edited, deleted = COALESCE(NEW.deleted, 0),
                starred = COALESCE(NEW.starred, 0), fwd = COALESCE(NEW.fwd, 0),
                react_me = NEW.react_me, react_them = NEW.react_them, ttl = NEW.ttl, exp = NEW.exp,
                card = CASE WHEN cha7_locked() = 1 THEN NULL ELSE NEW.card END,
                loc = CASE WHEN cha7_locked() = 1 THEN NULL ELSE NEW.loc END,
                mem = NEW.mem, sys = NEW.sys,
                reacts = CASE WHEN cha7_locked() = 1 THEN NULL ELSE NEW.reacts END,
                mentions = CASE WHEN cha7_locked() = 1 THEN NULL ELSE NEW.mentions END,
                rc = NEW.rc, imported = NEW.imported,
                body = CASE WHEN cha7_locked() = 1 THEN NULL ELSE COALESCE(NEW.body, messages_raw.body) END,
                sealed = CASE WHEN cha7_locked() = 1
                    THEN cha7_seal('messages', NEW.peer || '|' || NEW.id,
                        json_object('text', NEW.text, 'reply', NEW.reply, 'card', NEW.card, 'loc', NEW.loc,
                                    'sys', NEW.sys, 'reacts', NEW.reacts, 'mentions', NEW.mentions,
                                    'body', COALESCE(NEW.body,
                                        json_extract(cha7_open('messages', NEW.peer || '|' || NEW.id, messages_raw.sealed), '$.body'))))
                    ELSE NULL END
            WHERE peer = NEW.peer AND id = NEW.id;
        END
        """

    /// A message that is changed: the whole row is written again, and the
    /// content is sealed again with it. The values the writer did not name
    /// come from the view, which already has them open.
    static let messagesUpdate = """
        CREATE TRIGGER messages_update INSTEAD OF UPDATE ON messages
        BEGIN
            UPDATE messages_raw SET
                peer = NEW.peer, id = NEW.id,
                out = COALESCE(NEW.out, 0), sender = NEW.sender, ts = COALESCE(NEW.ts, 0), sts = NEW.sts, rcv = NEW.rcv,
                status = COALESCE(NEW.status, 'received'), ptype = NEW.ptype, kind = NEW.kind,
                text = CASE WHEN cha7_locked() = 1 THEN '' ELSE COALESCE(NEW.text, '') END,
                media = NEW.media, have = COALESCE(NEW.have, 0),
                reply = CASE WHEN cha7_locked() = 1 THEN NULL ELSE NEW.reply END,
                once = NEW.once, edited = NEW.edited, deleted = COALESCE(NEW.deleted, 0),
                starred = COALESCE(NEW.starred, 0), fwd = COALESCE(NEW.fwd, 0),
                react_me = NEW.react_me, react_them = NEW.react_them, ttl = NEW.ttl, exp = NEW.exp,
                card = CASE WHEN cha7_locked() = 1 THEN NULL ELSE NEW.card END,
                loc = CASE WHEN cha7_locked() = 1 THEN NULL ELSE NEW.loc END,
                mem = NEW.mem, sys = NEW.sys,
                reacts = CASE WHEN cha7_locked() = 1 THEN NULL ELSE NEW.reacts END,
                mentions = CASE WHEN cha7_locked() = 1 THEN NULL ELSE NEW.mentions END,
                rc = NEW.rc, imported = NEW.imported,
                body = CASE WHEN cha7_locked() = 1 THEN NULL ELSE COALESCE(NEW.body, messages_raw.body) END,
                sealed = CASE WHEN cha7_locked() = 1
                    THEN cha7_seal('messages', NEW.peer || '|' || NEW.id,
                        json_object('text', NEW.text, 'reply', NEW.reply, 'card', NEW.card, 'loc', NEW.loc,
                                    'sys', NEW.sys, 'reacts', NEW.reacts, 'mentions', NEW.mentions,
                                    'body', COALESCE(NEW.body,
                                        json_extract(cha7_open('messages', NEW.peer || '|' || NEW.id, messages_raw.sealed), '$.body'))))
                    ELSE NULL END
            WHERE peer = OLD.peer AND id = OLD.id;
        END
        """

    /// A message that is gone.
    static let messagesDelete = """
        CREATE TRIGGER messages_delete INSTEAD OF DELETE ON messages
        BEGIN
            DELETE FROM messages_raw WHERE peer = OLD.peer AND id = OLD.id;
        END
        """

    /// The chats the app reads: the rows as they are, with the name, the
    /// alias and the preview opened. What the list orders and filters on
    /// (the status, the pin, the hour of the newest message, the unread
    /// count) stays in the clear.
    static let contactsView = """
        CREATE VIEW contacts AS
        SELECT pub,
               CASE WHEN sealed IS NULL THEN name
                    ELSE json_extract(cha7_open('contacts', pub, sealed), '$.name') END AS name,
               CASE WHEN sealed IS NULL THEN alias
                    ELSE json_extract(cha7_open('contacts', pub, sealed), '$.alias') END AS alias,
               status, added, last_ts,
               CASE WHEN sealed IS NULL THEN last_text
                    ELSE json_extract(cha7_open('contacts', pub, sealed), '$.last_text') END AS last_text,
               last_out, unread, pinned, muted, verified, archived, grp
        FROM contacts_raw
        """

    /// A chat that is written.
    static let contactsInsert = """
        CREATE TRIGGER contacts_insert INSTEAD OF INSERT ON contacts
        BEGIN
            INSERT OR IGNORE INTO contacts_raw (pub, name, alias, status, added, last_ts, last_text, last_out,
                                                unread, pinned, muted, verified, archived, grp, sealed)
            VALUES (NEW.pub, '', '', COALESCE(NEW.status, 'request'), COALESCE(NEW.added, 0),
                    COALESCE(NEW.last_ts, 0), '', COALESCE(NEW.last_out, 0), COALESCE(NEW.unread, 0),
                    COALESCE(NEW.pinned, 0), COALESCE(NEW.muted, 0), COALESCE(NEW.verified, 0),
                    COALESCE(NEW.archived, 0), NEW.grp, NULL);
            UPDATE contacts_raw SET
                name = CASE WHEN cha7_locked() = 1 THEN '' ELSE COALESCE(NEW.name, '') END,
                alias = CASE WHEN cha7_locked() = 1 THEN '' ELSE COALESCE(NEW.alias, '') END,
                status = COALESCE(NEW.status, 'request'), added = COALESCE(NEW.added, 0), last_ts = COALESCE(NEW.last_ts, 0),
                last_text = CASE WHEN cha7_locked() = 1 THEN '' ELSE COALESCE(NEW.last_text, '') END,
                last_out = COALESCE(NEW.last_out, 0), unread = COALESCE(NEW.unread, 0),
                pinned = COALESCE(NEW.pinned, 0), muted = COALESCE(NEW.muted, 0),
                verified = COALESCE(NEW.verified, 0), archived = COALESCE(NEW.archived, 0),
                grp = COALESCE(NEW.grp, grp),
                sealed = CASE WHEN cha7_locked() = 1
                    THEN cha7_seal('contacts', NEW.pub,
                        json_object('name', NEW.name, 'alias', NEW.alias, 'last_text', NEW.last_text))
                    ELSE NULL END
            WHERE pub = NEW.pub;
        END
        """

    /// A chat that is changed.
    static let contactsUpdate = """
        CREATE TRIGGER contacts_update INSTEAD OF UPDATE ON contacts
        BEGIN
            UPDATE contacts_raw SET
                pub = NEW.pub,
                name = CASE WHEN cha7_locked() = 1 THEN '' ELSE COALESCE(NEW.name, '') END,
                alias = CASE WHEN cha7_locked() = 1 THEN '' ELSE COALESCE(NEW.alias, '') END,
                status = COALESCE(NEW.status, 'request'), added = COALESCE(NEW.added, 0), last_ts = COALESCE(NEW.last_ts, 0),
                last_text = CASE WHEN cha7_locked() = 1 THEN '' ELSE COALESCE(NEW.last_text, '') END,
                last_out = COALESCE(NEW.last_out, 0), unread = COALESCE(NEW.unread, 0),
                pinned = COALESCE(NEW.pinned, 0), muted = COALESCE(NEW.muted, 0),
                verified = COALESCE(NEW.verified, 0), archived = COALESCE(NEW.archived, 0),
                grp = COALESCE(NEW.grp, grp),
                sealed = CASE WHEN cha7_locked() = 1
                    THEN cha7_seal('contacts', NEW.pub,
                        json_object('name', NEW.name, 'alias', NEW.alias, 'last_text', NEW.last_text))
                    ELSE NULL END
            WHERE pub = OLD.pub;
        END
        """

    /// A chat that is gone.
    static let contactsDelete = """
        CREATE TRIGGER contacts_delete INSTEAD OF DELETE ON contacts
        BEGIN
            DELETE FROM contacts_raw WHERE pub = OLD.pub;
        END
        """

    /// A value of the kv store that is written: it is sealed there and then,
    /// so that every writer of a value (this store's, or the planner's) is
    /// sealed the same way. The rows that stay in the clear are the ones the
    /// app must read while the lock is on.
    static let kvSealInsert = """
        CREATE TRIGGER kv_seal_insert AFTER INSERT ON kv
        WHEN cha7_locked() = 1 AND cha7_plain_key(NEW.k) = 0 AND NEW.sealed IS NULL
        BEGIN
            UPDATE kv SET sealed = cha7_seal('kv', NEW.k, NEW.v), v = '' WHERE k = NEW.k;
        END
        """

    /// A value of the kv store that is changed.
    static let kvSealUpdate = """
        CREATE TRIGGER kv_seal_update AFTER UPDATE ON kv
        WHEN cha7_locked() = 1 AND cha7_plain_key(NEW.k) = 0 AND NEW.sealed IS NULL
        BEGIN
            UPDATE kv SET sealed = cha7_seal('kv', NEW.k, NEW.v), v = '' WHERE k = NEW.k;
        END
        """

    /// The kv rows that stay in the clear: the lock's own record (the app
    /// reads it while the lock is on), the row of the locks it dropped, and
    /// the folder of the automatic backup. The web client keeps the same
    /// three plain (`PLAIN_KV` in `db.ts`).
    static let plainKvKeys: Set<String> = ["lock", "lockDrop", "autoBackupDir"]

    /// The database key, as the connection sees it: what the sealed views and
    /// triggers read, and what `setDbKey` writes.
    ///
    /// It is never logged and never written down: the key lives in the memory
    /// of the process and nowhere else.
    private let keyBox = DbKeyBox()

    /// Which way the rows go when the lock is turned on or off.
    public enum RecryptTarget: String, Sendable, Equatable {
        /// Sealed: the content is encrypted with the database key.
        case sealed
        /// Plain: the content is in the clear, as it was before the lock.
        case plain
    }

    /// The database key, or nil when the lock is off.
    ///
    /// With a key, the rows are sealed: what is written is encrypted and what
    /// is read is opened. Without one, the rows are plain, exactly as they
    /// were before the lock existed.
    ///
    /// `sealing: false` is the web client's "the key is known, but do not
    /// seal yet": the rows are read and written in the clear while the key is
    /// there, which is what `recryptAll(to: .plain)` needs.
    public func setDbKey(_ key: Data?, sealing: Bool = true) {
        keyBox.set(key: key, sealing: sealing && key != nil)
    }

    /// The database key in use, nil when the rows are plain.
    public var currentDbKey: Data? { keyBox.current().key }

    /// Whether the rows are being sealed right now.
    public var isSealed: Bool {
        let now = keyBox.current()
        return now.sealing && now.key != nil
    }

    /// Every value and every row, one way or the other: the web client's
    /// `recryptAll` (`db.ts`).
    ///
    /// The rows are written a chat at a time, so a big database is a series of
    /// small transactions, and the progress is reported as a fraction of the
    /// work done.
    ///
    /// The key must be there: sealing needs it, and un-sealing needs it to
    /// open what is sealed.
    public func recryptAll(to target: RecryptTarget, progress: ((Double) -> Void)? = nil) throws {
        let before = keyBox.current()
        guard let key = before.key else { return }         // no key: nothing is sealed
        keyBox.set(key: key, sealing: target == .sealed)
        defer { keyBox.set(key: key, sealing: before.sealing) }

        let kvCount = Int(try db.scalar("SELECT count(*) FROM kv")?.integerValue ?? 0)
        let messageCount = Int(try db.scalar("SELECT count(*) FROM messages")?.integerValue ?? 0)
        let contactCount = Int(try db.scalar("SELECT count(*) FROM contacts")?.integerValue ?? 0)
        let total = Double(max(1, kvCount + messageCount + contactCount))
        var done = 0.0

        // The values of the kv store: the identity, the chain, the peers' keys.
        for key in try db.rows("SELECT k FROM kv").compactMap({ $0.first?.textValue }) {
            try recryptValue(key: key)
            done += 1
            progress?(done / total)
        }
        // The messages, a chat at a time.
        for peer in try db.rows("SELECT DISTINCT peer FROM messages ORDER BY peer").compactMap({ $0.first?.textValue }) {
            try db.run("""
                UPDATE messages SET text = text, reply = reply, card = card, loc = loc,
                                   sys = sys, reacts = reacts, mentions = mentions, body = body
                WHERE peer = ?
                """, [.text(peer)])
            done += 1
            progress?(done / total)
        }
        // The chats.
        for pub in try db.rows("SELECT pub FROM contacts").compactMap({ $0.first?.textValue }) {
            try db.run("UPDATE contacts SET name = name, alias = alias, last_text = last_text WHERE pub = ?",
                       [.text(pub)])
            done += 1
            progress?(done / total)
        }
        progress?(1)
    }

    /// One value of the kv store, written the way it is to be: in the clear,
    /// and sealed again by the trigger when the lock is on.
    private func recryptValue(key: String) throws {
        guard let dk = keyBox.current().key else { return }
        var value = ""
        var sealed: Data?
        try db.query("SELECT v, sealed FROM kv WHERE k = ?", [.text(key)]) { row in
            value = row.text(0) ?? ""
            sealed = row.blob(1)
        }
        if let sealed,
           let opened = DbCrypto.open(key: dk, ad: DbCrypto.rowAD(store: .kv, key: key), sealed: sealed),
           let text = String(data: opened, encoding: .utf8) {
            value = text
        }
        try db.run("UPDATE kv SET v = ?, sealed = NULL WHERE k = ?", [.text(value), .text(key)])
    }

    /// A value of the kv store, opened: the sealed one is decrypted, the
    /// plain one is read as it is.
    private func kvJSON(_ key: String, _ v: String?, _ sealed: Data?) -> JSONValue? {
        if let sealed, let dk = keyBox.current().key,
           let opened = DbCrypto.open(key: dk, ad: DbCrypto.rowAD(store: .kv, key: key), sealed: sealed) {
            return DbCrypto.unpackJson(opened)
        }
        guard let v else { return nil }
        return JSONValue.tryParse(v)
    }

    /// The functions the sealed views and triggers use: `cha7_locked`,
    /// `cha7_plain_key`, `cha7_seal` and `cha7_open`.
    ///
    /// They are SQLite's own functions, registered on this connection, and
    /// they read the key from the box the store keeps: the key is never in
    /// the SQL and never in the file.
    private static func installLockFunctions(on db: OpaquePointer, box: DbKeyBox) {
        let app = Unmanaged.passRetained(box).toOpaque()
        let destroy: @convention(c) (UnsafeMutableRawPointer?) -> Void = { ptr in
            guard let ptr else { return }
            Unmanaged<DbKeyBox>.fromOpaque(ptr).release()
        }
        // cha7_locked(): 1 when the rows are being sealed.
        sqlite3_create_function_v2(db, "cha7_locked", 0, SQLITE_UTF8, app, { ctx, _, _ in
            guard let ctx else { return }
            let now = Store.lockBox(ctx).map { $0.current() }
            sqlite3_result_int(ctx, (now?.sealing == true && now?.key != nil) ? 1 : 0)
        }, nil, nil, destroy)
        // cha7_plain_key(k): 1 for the rows that stay in the clear.
        sqlite3_create_function_v2(db, "cha7_plain_key", 1, SQLITE_UTF8, app, { ctx, argc, argv in
            guard let ctx else { return }
            var key = ""
            if let argv, let first = argv[0] { key = Store.textValue(first) ?? "" }
            sqlite3_result_int(ctx, Store.plainKvKeys.contains(key) ? 1 : 0)
        }, nil, nil, nil)
        // cha7_seal(store, key, json): the bytes, sealed.
        sqlite3_create_function_v2(db, "cha7_seal", 3, SQLITE_UTF8, app, { ctx, argc, argv in
            guard let ctx else { return }
            guard let values = argv, argc == 3,
                  let dk = Store.lockBox(ctx)?.current().key,
                  let store = Store.textValue(values[0]), let rowKey = Store.textValue(values[1]),
                  let json = Store.textValue(values[2]),
                  let rowStore = DbCrypto.RowStore(rawValue: store),
                  let sealed = DbCrypto.seal(key: dk, ad: DbCrypto.rowAD(store: rowStore, key: rowKey),
                                            plaintext: Data(json.utf8))
            else {
                sqlite3_result_null(ctx)
                return
            }
            sealed.withUnsafeBytes { buffer in
                sqlite3_result_blob(ctx, buffer.baseAddress, Int32(buffer.count), SQLITE_TRANSIENT)
            }
        }, nil, nil, nil)
        // cha7_open(store, key, blob): the bytes back.
        sqlite3_create_function_v2(db, "cha7_open", 3, SQLITE_UTF8, app, { ctx, argc, argv in
            guard let ctx else { return }
            guard let values = argv, argc == 3,
                  let dk = Store.lockBox(ctx)?.current().key,
                  let store = Store.textValue(values[0]), let rowKey = Store.textValue(values[1]),
                  let sealed = Store.blobValue(values[2]),
                  let rowStore = DbCrypto.RowStore(rawValue: store),
                  let plain = DbCrypto.open(key: dk, ad: DbCrypto.rowAD(store: rowStore, key: rowKey), sealed: sealed)
            else {
                sqlite3_result_null(ctx)
                return
            }
            plain.withUnsafeBytes { buffer in
                sqlite3_result_text(ctx, buffer.baseAddress?.assumingMemoryBound(to: CChar.self),
                                    Int32(buffer.count), SQLITE_TRANSIENT)
            }
        }, nil, nil, nil)
    }

    /// The box the functions read the key from.
    private static func lockBox(_ ctx: OpaquePointer?) -> DbKeyBox? {
        guard let ctx, let ptr = sqlite3_user_data(ctx) else { return nil }
        return Unmanaged<DbKeyBox>.fromOpaque(ptr).takeUnretainedValue()
    }

    /// A TEXT argument.
    private static func textValue(_ value: OpaquePointer?) -> String? {
        guard let value, let c = sqlite3_value_text(value) else { return nil }
        let n = Int(sqlite3_value_bytes(value))
        let bytes = UnsafeRawPointer(c).assumingMemoryBound(to: UInt8.self)
        return String(decoding: Data(bytes: bytes, count: n), as: UTF8.self)
    }

    /// A BLOB argument.
    private static func blobValue(_ value: OpaquePointer?) -> Data? {
        guard let value, sqlite3_value_type(value) != SQLITE_NULL else { return nil }
        let n = Int(sqlite3_value_bytes(value))
        guard let p = sqlite3_value_blob(value) else { return Data() }
        return Data(bytes: p, count: n)
    }

    /// Opens the database at `path` (a file, or ":memory:") and brings the
    /// schema up to date.
    public init(path: String) throws {
        db = try Db.open(path: path)
        try installLock()
        try db.migrate(Self.steps)
    }

    /// Wraps a database that is already open (a test with two stores on one
    /// file, an app that hands the same connection to several stores).
    public init(db: Db) throws {
        self.db = db
        try installLock()
        try db.migrate(Self.steps)
    }

    /// The lock's functions, on this connection: the sealed views and the
    /// triggers need them, and they need the key.
    private func installLock() throws {
        try db.transaction { w in
            Store.installLockFunctions(on: w.connection.ptr, box: keyBox)
        }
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

    /// The messages whose file is not on this device yet: the download
    /// queue's question, and it is a query.
    ///
    /// The web client answers it by walking every message it has in memory
    /// and decoding every media record (`chats.svelte.ts`'s
    /// `retryDownloads`); here the answer is one statement over a column that
    /// says exactly this.
    public func missingFiles(limit: Int = 50) throws -> [Message] {
        var out: [Message] = []
        try db.query("""
            SELECT \(Self.columns) FROM messages
            WHERE media IS NOT NULL AND have = 0
            ORDER BY ts LIMIT ?
            """, [.integer(Int64(limit))]) { out.append(Self.row($0)) }
        return out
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

    /// The starred messages of one chat, newest first, over the whole stored
    /// history (`listStarred`).
    ///
    /// A star is this device's own business: it is never sent and never
    /// synced, so the query reads this device's rows and nothing else. A
    /// deleted row is left out: there is nothing to star.
    public func listStarred(peer: String, limit: Int = 200) throws -> [Message] {
        var out: [Message] = []
        try db.query("""
            SELECT \(Self.columns) FROM messages
            WHERE peer = ? AND starred = 1 AND deleted = 0
            ORDER BY ts DESC, id DESC LIMIT ?
            """, [.text(peer), .integer(Int64(limit))]) { out.append(Self.row($0)) }
        return out
    }

    /// One row. nil when it is not here.
    public func message(peer: String, id: String) throws -> Message? {
        var out: Message?
        try db.query("SELECT \(Self.columns) FROM messages WHERE peer = ? AND id = ?",
                     [.text(peer), .text(id)]) { out = Self.row($0) }
        return out
    }

    /// Every row of one chat, oldest first — the whole chat, not a page.
    ///
    /// The chat window asks for pages (the tail, then what is older); a file
    /// that says what a chat holds needs all of it, and in the order the
    /// messages were written. One statement, ascending, with the id as the
    /// tiebreak so two messages of the same millisecond keep a stable order.
    public func allMessages(peer: String) throws -> [Message] {
        var out: [Message] = []
        try db.query("SELECT \(Self.columns) FROM messages WHERE peer = ? ORDER BY ts ASC, id ASC",
                     [.text(peer)]) { out.append(Self.row($0)) }
        return out
    }

    /// How many rows of one chat are kept.
    public func messageCount(peer: String) throws -> Int {
        Int(try db.scalar("SELECT count(*) FROM messages WHERE peer = ?", [.text(peer)])?.integerValue ?? 0)
    }

    /// The disappearing messages that are due, deleted from this device.
    ///
    /// The web's `takeExpired` (db.ts:750): the rows whose hour has come go,
    /// with their files, and it says which they were so the caller can let go
    /// of the bytes and fix the counters. Here it is one statement over the
    /// `exp` column and the index over it, so the sweep does not open a single
    /// row that is not due.
    @discardableResult
    public func takeExpired(now: Double, limit: Int = 500) throws -> [ExpiredMessage] {
        var out: [ExpiredMessage] = []
        try db.transaction { w in
            try w.query("""
                SELECT peer, id, out, status, media FROM messages
                WHERE exp IS NOT NULL AND exp <= ?
                ORDER BY exp LIMIT ?
                """, [.real(now), .integer(Int64(limit))]) { row in
                out.append(ExpiredMessage(peer: row.text(0) ?? "", id: row.text(1) ?? "",
                                          out: row.bool(2), unread: row.text(3) == "received",
                                          mediaId: ExpiredMessage.mediaId(row.text(4))))
            }
            for m in out {
                _ = try w.run("DELETE FROM messages WHERE peer = ? AND id = ?",
                              [.text(m.peer), .text(m.id)])
                // The file itself is on disk, not in the database: the caller
                // removes it (it knows the media folder).
            }
        }
        return out
    }

    /// The received view-once messages that nobody opened.
    ///
    /// The rows that carry a `once` record in the state "closed": they are the
    /// ones the sweep expires, and the ones the list of "what is still to be
    /// opened" is made of. The web client walks every message it holds in
    /// memory (`listOnceClosed`); here it is one statement over the column.
    public func onceClosed() throws -> [Message] {
        var out: [Message] = []
        try db.query("""
            SELECT \(Self.columns) FROM messages
            WHERE out = 0 AND once IS NOT NULL AND json_extract(once, '$.st') = 'closed'
            ORDER BY ts
            """) { out.append(Self.row($0)) }
        return out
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
    /// The ids of the messages of theirs that I have not looked at: what a
    /// `read` receipt is made of (the web client sends one receipt with all of
    /// them, `chats.svelte.ts`).
    public func unreadIds(peer: String) throws -> [String] {
        var out: [String] = []
        try db.query("SELECT id FROM messages WHERE peer = ? AND out = 0 AND status = 'received' ORDER BY ts",
                     [.text(peer)]) { out.append($0.text(0) ?? "") }
        return out
    }

    /// The unread rows of a chat with who wrote them: what a `read` receipt
    /// of a group is made of.
    ///
    /// In a group each receipt goes to whoever wrote the message (the web's
    /// `readAll`), so the author of every row is needed — and the rows of a
    /// group carry it in `sender` (the chat's own id is the peer).
    public func unreadRows(peer: String) throws -> [(id: String, sender: String?)] {
        var out: [(id: String, sender: String?)] = []
        try db.query("SELECT id, sender FROM messages WHERE peer = ? AND out = 0 AND status = 'received' ORDER BY ts",
                     [.text(peer)]) { out.append(($0.text(0) ?? "", $0.text(1))) }
        return out
    }

    @discardableResult
    public func markAllSeen(peer: String) throws -> Int {
        // The rows that flip are counted before the statement that flips
        // them: with the sealed view, the count of the statement itself is
        // the count of the view (none), not the count of the rows behind it.
        try db.transaction { w in
            let howMany = Int(try w.scalar("SELECT COUNT(*) FROM messages WHERE peer = ? AND out = 0 AND status = 'received'",
                                       [.text(peer)]).flatMap { $0.integerValue } ?? 0)
            _ = try w.run("UPDATE messages SET status = 'seen' WHERE peer = ? AND out = 0 AND status = 'received'",
                          [.text(peer)])
            return howMany
        }
    }

    /// The chat is READ, the whole of it: the rows that were not looked at
    /// become looked at AND the chat list's counter goes to zero, in one
    /// transaction. The ids that flipped come back, oldest first — they are the
    /// body of the `read` receipt.
    ///
    /// Why this is not just `markAllSeen` plus a saved contact: the web client
    /// does exactly those two as separate writes (`db.ts:722` marks the rows,
    /// `chats.svelte.ts:933` saves the contact with `unread: 0`), and two writes
    /// are two chances to disagree. Here the counter is a column of a row that
    /// is already being read, so it goes in the same statement — and a chat
    /// cannot end up with every message seen and a badge that still says
    /// otherwise, which is a badge that never clears.
    public func markRead(peer: String) throws -> [String] {
        let ids = try unreadIds(peer: peer)
        try db.transaction { w in
            _ = try w.run("UPDATE messages SET status = 'seen' WHERE peer = ? AND out = 0 AND status = 'received'",
                          [.text(peer)])
            _ = try w.run("UPDATE contacts SET unread = 0 WHERE pub = ?", [.text(peer)])
        }
        return ids
    }

    /// A chat's rows and its contact, keeping `seen`: the ids this app ever
    /// received stay, so what the server sends again does not come back as new
    /// (`db.ts:207`). The decrypted files go with the rows (they are files on
    /// disk, not rows, and their record lives inside the row that is going).
    @discardableResult
    public func deleteChat(peer: String) throws -> Int {
        try db.transaction { w in
            // The rows that go are counted first: with the sealed view, the
            // count of the DELETE is the count of the view (none), not the
            // count of the rows behind it.
            let gone = Int(try w.scalar("SELECT COUNT(*) FROM messages WHERE peer = ?",
                                    [.text(peer)]).flatMap { $0.integerValue } ?? 0)
            _ = try w.run("DELETE FROM messages WHERE peer = ?", [.text(peer)])
            _ = try w.run("DELETE FROM contacts WHERE pub = ?", [.text(peer)])
            return gone
        }
    }

    // ---------- the chat list ----------

    /// The list, in the order the app shows it: pinned first, then by what
    /// arrived last. A chat waiting for an answer (`request`) is not in it —
    /// `requestList` is the other list (`chats.svelte.ts:293`).
    public func chatList(limit: Int? = nil) throws -> [Contact] {
        try contacts(where: "status <> 'request' AND archived = 0", limit: limit)
    }

    /// The archived chats, newest first: out of the list, behind its
    /// "Archived" entry (the web's `archived`).
    public func archivedList(limit: Int? = nil) throws -> [Contact] {
        try contacts(where: "status <> 'request' AND archived = 1", limit: limit)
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
    ///
    /// A chat marked as unread with no unread messages of its own counts as
    /// one (the web's `c.marked && !c.unread ? 1 : 0`): the dot in the chat
    /// list and the badge are the same thing.
    /// (A group adds two things — its `mentions`, and a pending invite counting
    /// as one — and gets them when the group port lands.)
    public func unreadTotal() throws -> Int {
        let messages = Int(try db.scalar("""
            SELECT COALESCE(SUM(CASE WHEN status = 'blocked' THEN 0
                                     WHEN muted <> 0 THEN COALESCE(json_extract(grp, '$.mentions'), 0)
                                     ELSE unread + CASE WHEN json_extract(grp, '$.invite') IS NOT NULL
                                                        THEN 1 ELSE 0 END END), 0)
            FROM contacts
            """)?.integerValue ?? 0)
        // The chats marked as unread: the flag is inside the value, and the
        // value is sealed when the lock is on, so it is read here and not by
        // SQLite.
        var marked = 0
        try db.query("""
            SELECT k.k, k.v, k.sealed FROM contacts c
            JOIN kv k ON k.k = 'chat:' || c.pub
            WHERE c.status <> 'blocked' AND c.muted = 0 AND c.unread = 0
            """) { row in
            guard let key = row.text(0),
                  let json = kvJSON(key, row.text(1), row.blob(2)), case .object(let pairs) = json,
                  pairs.contains(where: { $0.key == "marked" && $0.value.boolValue == true })
            else { return }
            marked += 1
        }
        return messages + marked
    }

    public func contact(pub: String) throws -> Contact? {
        var out: Contact?
        try db.query("SELECT \(Self.contactColumns) FROM contacts WHERE pub = ?", [.text(pub)]) { out = Self.contact($0) }
        return out
    }

    // ---------- the state of a chat that is not a message ----------

    /// What a chat carries besides its messages: the pinned message, the
    /// "marked as unread" dot, the disappearing timer, the verified mark.
    ///
    /// It lives in the `kv` table under the chat's own key (`chat:<peer>`),
    /// which is where the planner writes it too (`Batch.swift`'s
    /// `chatState`): one row per chat, and a reader never sees half of a
    /// change.
    public func chatState(_ peer: String) -> [String: JSONValue] {
        var v: String?
        var sealed: Data?
        try? db.query("SELECT v, sealed FROM kv WHERE k = ?", [.text("chat:" + peer)]) { row in
            v = row.text(0)
            sealed = row.blob(1)
        }
        guard let json = kvJSON("chat:" + peer, v, sealed), case .object(let pairs) = json
        else { return [:] }
        var out: [String: JSONValue] = [:]
        for (key, value) in pairs { out[key] = value }
        return out
    }

    /// Writes into that row, keeping the fields it does not name.
    public func setChatState(_ peer: String, _ values: [(String, JSONValue)]) throws {
        try db.transaction { w in
            var pairs: [(key: String, value: JSONValue)] = []
            var stored: String?
            var sealed: Data?
            try w.query("SELECT v, sealed FROM kv WHERE k = ?", [.text("chat:" + peer)]) { row in
                stored = row.text(0)
                sealed = row.blob(1)
            }
            if let json = kvJSON("chat:" + peer, stored, sealed) {
                pairs = json.object ?? []
            }
            for (name, value) in values {
                pairs.removeAll { $0.key == name }
                pairs.append((name, value))
            }
            try w.run("INSERT INTO kv (k, v, sealed) VALUES (?, ?, NULL) ON CONFLICT (k) DO UPDATE SET v = excluded.v, sealed = NULL",
                      [.text("chat:" + peer), .text(JSONValue.stringify(.object(pairs)))])
        }
    }

    /// The message this chat has pinned, if any (the web's `pinMsg`).
    public func pinnedMessageId(peer: String) -> String? {
        chatState(peer)["pinMsg"]?.stringValue
    }

    /// When the pinned message was last changed (the web's `pinMsgAt`): a
    /// change older than the one the other side knows is ignored.
    public func pinnedMessageAt(peer: String) -> Double {
        chatState(peer)["pinMsgAt"]?.numberValue ?? 0
    }

    /// Whether this chat was marked as unread (the web's `marked`).
    public func isMarkedUnread(peer: String) -> Bool {
        chatState(peer)["marked"]?.boolValue == true
    }

    /// The chats marked as unread (the web's `marked`): one query for the
    /// whole list, and not one per chat.
    public func markedUnreadPeers() -> Set<String> {
        var out: Set<String> = []
        try? db.query("SELECT k, v, sealed FROM kv WHERE k LIKE 'chat:%'") { row in
            guard let key = row.text(0),
                  let json = kvJSON(key, row.text(1), row.blob(2)), case .object(let pairs) = json,
                  pairs.contains(where: { $0.key == "marked" && $0.value.boolValue == true })
            else { return }
            out.insert(String(key.dropFirst("chat:".count)))
        }
        return out
    }

    // ---------- deleting one message ----------

    /// One message of one chat, gone from this device (the web's
    /// `deleteMessage`). The file it names is the app's business: the row
    /// goes, the bytes on disk are the media store's.
    @discardableResult
    public func deleteMessage(peer: String, id: String) throws -> Int {
        try db.run("DELETE FROM messages WHERE peer = ? AND id = ?", [.text(peer), .text(id)])
    }

    // ---------- the search over a whole chat ----------

    /// The ids of the messages of one chat that hold the words, oldest first,
    /// over the WHOLE stored history and not just the loaded page (the web's
    /// `searchMessages`, db.ts:672).
    ///
    /// The newest hits are the useful ones, so the walk goes backwards (the
    /// index's order) and stops at `limit` hits; the list is then turned
    /// around, so the oldest is first.
    public func searchMessages(peer: String, query: String, limit: Int = 5000) throws -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        var hits: [String] = []
        var cursor: ChatCursor? = nil
        while hits.count < limit {
            let page: [Message]
            if let cursor {
                page = try listMessagesBefore(peer: peer, cursor: cursor, limit: 500)
            } else {
                page = try listMessages(peer: peer, limit: 500)
            }
            guard !page.isEmpty else { break }
            for row in page.reversed() {
                guard Self.isSearchHit(row, q) else { continue }
                hits.append(row.id)
                if hits.count >= limit { break }
            }
            if hits.count >= limit { break }
            guard let oldest = page.first else { break }
            cursor = ChatCursor(ts: oldest.ts, id: oldest.id)
        }
        return hits.reversed()
    }

    /// Does this message match a (lower-case) search? Its text or caption, or
    /// a file's name (the web's `searchHit`, db.ts:655).
    ///
    /// A deleted message and a view-once one are never found: not their text,
    /// not their file's name.
    public static func isSearchHit(_ m: Message, _ q: String) -> Bool {
        if m.deleted || m.once != nil { return false }
        if m.text.lowercased().contains(q) { return true }
        // Words with formatting between them ("**big** deal"): found in the
        // text as it is read.
        if m.text.contains(where: { "*_~`[\\|#>]".contains($0) }),
           plainText(m.text).lowercased().contains(q) { return true }
        if m.kind == .file, let fname = m.media?.fname, fname.lowercased().contains(q) { return true }
        return false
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
        + "reply, once, edited, deleted, starred, fwd, react_me, react_them, ttl, exp, card, loc, "
        + "mem, sys, reacts, mentions, rc, imported"

    static let contactColumns = "pub, name, alias, status, added, last_ts, last_text, last_out, unread, "
        + "pinned, muted, verified, archived, grp"

    /// Which column holds what, as the same constants the SELECT list uses: a
    /// reader that counts by hand and a column list that grow apart is the classic
    /// way a row starts reading itself wrong, and the compiler cannot see it.
    private enum Column {
        static let peer = 0, id = 1, out = 2, sender = 3, ts = 4, sts = 5, rcv = 6, status = 7
        static let type = 8, kind = 9, text = 10, media = 11, have = 12, reply = 13, once = 14
        static let edited = 15, deleted = 16, starred = 17, fwd = 18, reactMe = 19, reactThem = 20
        static let ttl = 21, exp = 22, card = 23, loc = 24
        static let mem = 25, sys = 26, reacts = 27, mentions = 28, rc = 29, imported = 30
    }

    static func row(_ r: Row) -> Message {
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
        // A group chat, my message: how far it got with each member.
        var mem: [String: MemberState]?
        if let text = r.text(Column.mem), let json = JSONValue.tryParse(text), let kv = json.object {
            var out: [String: MemberState] = [:]
            for pair in kv {
                if let state = MemberState.parse(pair.value) { out[pair.key] = state }
            }
            if !out.isEmpty { mem = out }
        }
        // A group chat: the other members' reactions.
        var reacts: [String: String]?
        if let text = r.text(Column.reacts), let json = JSONValue.tryParse(text), let kv = json.object {
            var out: [String: String] = [:]
            for pair in kv {
                if let emoji = pair.value.stringValue { out[pair.key] = emoji }
            }
            if !out.isEmpty { reacts = out }
        }
        // A group chat: a line about the group itself.
        let sys = r.text(Column.sys).flatMap { JSONValue.tryParse($0) }.flatMap { Groups.SysLine.parse($0) }
        // A group chat: who this message mentions.
        let mentions = r.text(Column.mentions).flatMap { JSONValue.tryParse($0) }?
            .arrayValue?.compactMap { $0.stringValue }
        // When the receipts of a message of mine came.
        let rc = r.text(Column.rc).flatMap { JSONValue.tryParse($0) }.flatMap { ReceiptTimes.parse($0) }
        return Message(
            peer: r.text(Column.peer) ?? "", id: r.text(Column.id) ?? "", out: r.bool(Column.out),
            sender: r.text(Column.sender),
            ts: r.double(Column.ts), sts: r.optDouble(Column.sts), rcv: r.optDouble(Column.rcv),
            status: MessageStatus(rawValue: r.text(Column.status) ?? "") ?? .received,
            type: r.text(Column.type), kind: r.text(Column.kind).flatMap { MessageKind(rawValue: $0) },
            text: r.text(Column.text) ?? "", media: media, reply: reply, once: once,
            edited: r.optDouble(Column.edited), deleted: r.bool(Column.deleted),
            starred: r.bool(Column.starred), fwd: r.bool(Column.fwd),
            reactMe: r.text(Column.reactMe), reactThem: r.text(Column.reactThem),
            ttl: r.optInt(Column.ttl).flatMap { $0 == 0 ? nil : Int($0) },
            exp: r.optDouble(Column.exp),
            card: cardOf(r.text(Column.card)),
            loc: locOf(r.text(Column.loc)),
            mem: mem, reacts: reacts, sys: sys, mentions: mentions, rc: rc,
            imported: r.text(Column.imported)
        )
    }

    static func contact(_ r: Row) -> Contact {
        Contact(pub: r.text(0) ?? "", name: r.text(1) ?? "", alias: r.text(2) ?? "",
                status: ContactStatus(rawValue: r.text(3) ?? "") ?? .request,
                added: r.double(4), lastTs: r.double(5), lastText: r.text(6) ?? "",
                lastOut: r.bool(7), unread: r.int(8), pinned: r.bool(9), muted: r.bool(10),
                verified: r.bool(11), archived: r.bool(12),
                group: GroupInfo.parse(r.text(13).flatMap { JSONValue.tryParse($0) }))
    }

    static func put(_ w: Runner, _ m: Message, body: String? = nil) throws {
        _ = try w.run(putMessage, params(m, body: body))
    }

    static let putMessage = """
        INSERT INTO messages (peer, id, out, sender, ts, sts, rcv, status, ptype, kind, text, media,
                              have, reply, once, edited, deleted, starred, fwd, react_me, react_them,
                              ttl, exp, card, loc, mem, sys, reacts, mentions, rc, imported, body)
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        """

    static let putContact = """
        INSERT INTO contacts (pub, name, alias, status, added, last_ts, last_text, last_out, unread,
                              pinned, muted, verified, archived, grp)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
            .optInteger(m.ttl), .optReal(m.exp),
            .optText(m.card.map { JSONValue.stringify($0.json()) }),
            .optText(m.loc.map { JSONValue.stringify($0.json()) }),
            .optText(m.mem.map(memJSON)),
            .optText(m.sys.map { JSONValue.stringify($0.json()) }),
            .optText(m.reacts.map(reactsJSON)),
            .optText(m.mentions.map { JSONValue.stringify(.array($0.map { .string($0) })) }),
            .optText(m.rc.map { JSONValue.stringify($0.json()) }),
            .optText(m.imported),
            .optText(body),
        ]
    }

    static func params(_ c: Contact) -> [SQLValue] {
        [.text(c.pub), .text(c.name), .text(c.alias), .text(c.status.rawValue), .real(c.added),
         .real(c.lastTs), .text(c.lastText), .integer(c.lastOut ? 1 : 0), .integer(Int64(c.unread)),
         .integer(c.pinned ? 1 : 0), .integer(c.muted ? 1 : 0), .integer(c.verified ? 1 : 0),
         .integer(c.archived ? 1 : 0),
         .optText(c.group.map { JSONValue.stringify($0.json()) })]
    }
}

// ---------- the keys' store (the web client's `kv`) ----------

extension Store: KeyStore {
    public func get(_ key: String) async -> JSONValue? {
        var v: String?
        var sealed: Data?
        try? db.query("SELECT v, sealed FROM kv WHERE k = ?", [.text(key)]) { row in
            v = row.text(0)
            sealed = row.blob(1)
        }
        return kvJSON(key, v, sealed)
    }

    public func set(_ key: String, _ value: JSONValue) async {
        // The key order of what was set is what comes back: the port's own
        // serializer is what writes it.
        // The value goes in in the clear, and the trigger seals it when the
        // lock is on.
        _ = try? db.run("INSERT INTO kv (k, v, sealed) VALUES (?, ?, NULL) ON CONFLICT(k) DO UPDATE SET v = excluded.v, sealed = NULL",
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
    /// What it decides is the planner's (`Batch.swift`), and the rules are the
    /// web client's: the same rows, the same previews, the same unread counts,
    /// the same receipts, the same windows. What is not the web client's is
    /// the storage: the web client loads every contact and every message of a
    /// chat into a Map and writes the Maps back; this one asks for the rows a
    /// batch needs and writes one statement per change.
    ///
    /// A frame the database refuses goes in again one by one, because the
    /// ninety-nine good messages next to a bad one are not its fault. Each
    /// item that still fails is `failed` on its own - no ack, so the server
    /// sends it again (`chats.svelte.ts:636`).
    public func store(_ items: [Incoming], ctx: BatchCtx) async -> BatchResult {
        if items.isEmpty { return BatchResult(taken: []) }
        if let answer = try? plan(items, ctx: ctx) { return answer }
        var taken: [Taken] = []
        var effects: [BatchEffect] = []
        for item in items {
            if let answer = try? plan([item], ctx: ctx) {
                taken.append(answer.taken.first ?? .failed)
                effects.append(contentsOf: answer.effects)
            } else {
                taken.append(.failed)
            }
        }
        return BatchResult(taken: taken, effects: effects)
    }

    /// The batch, with nothing but a clock: what the tests use.
    ///
    /// The full context is `store(_:ctx:)`: the app's version knows which chat
    /// is open and whether the app is in the background, and those two decide
    /// what a message is (`seen` against `received`) and whether the unread
    /// count moves.
    public func store(_ items: [Incoming], now: Double = Date().millisSinceEpoch) async -> [Taken] {
        let answer = await store(items, ctx: BatchCtx(me: "", now: now))
        return answer.taken
    }

    /// One transaction: the whole batch, or nothing.
    private func plan(_ items: [Incoming], ctx: BatchCtx) throws -> BatchResult {
        try db.transaction { w in
            let planner = BatchPlanner(w, ctx: ctx, unknown: unknownIds)
            let taken = try planner.run(items)
            return BatchResult(taken: taken, effects: planner.plannedEffects)
        }
    }
}

// MARK: - What the sweep of the disappearing messages says

/// A disappearing message that the sweep deleted, and what the caller has
/// to do about it (the web's `ExpiredRow`, db.ts:735).
public struct ExpiredMessage: Sendable, Equatable {
    /// The chat it was in.
    public var peer: String
    /// Its id.
    public var id: String
    /// Mine, or theirs.
    public var out: Bool
    /// It was still unread (it counted in the chat's badge).
    public var unread: Bool
    /// Its file: the id, if it had one here.
    public var mediaId: String?

    public init(peer: String, id: String, out: Bool, unread: Bool, mediaId: String?) {
        self.peer = peer; self.id = id; self.out = out; self.unread = unread; self.mediaId = mediaId
    }

    /// The file's id, read out of the media record of the row.
    static func mediaId(_ json: String?) -> String? {
        guard let json, let value = JSONValue.tryParse(json) else { return nil }
        return value["id"]?.stringValue
    }
}
// MARK: - The shared contact and the shared place

/// A shared contact, read back out of a row (the web's `cleanCard`).
private func cardOf(_ json: String?) -> Payload.CardInfo? {
    guard let json, let value = JSONValue.tryParse(json) else { return nil }
    return Payload.parseCard(pub: value["pub"], name: value["name"])
}

/// A shared place, read back out of a row (the web's `parseLoc`).
private func locOf(_ json: String?) -> Payload.LocInfo? {
    guard let json, let value = JSONValue.tryParse(json) else { return nil }
    return Payload.parseLoc(lat: value["lat"], lon: value["lon"], acc: value["acc"])
}

// MARK: - The group columns

/// How far a message of mine got with each member, as the row keeps it.
private func memJSON(_ mem: [String: MemberState]) -> String {
    var kv: [(key: String, value: JSONValue)] = []
    for (member, state) in mem { kv.append((member, state.json())) }
    return JSONValue.stringify(.object(kv))
}

/// The other members' reactions, as the row keeps them.
private func reactsJSON(_ reacts: [String: String]) -> String {
    var kv: [(key: String, value: JSONValue)] = []
    for (member, emoji) in reacts { kv.append((member, .string(emoji))) }
    return JSONValue.stringify(.object(kv))
}

// MARK: - The key of the lock

/// The database key, as the connection sees it.
///
/// One box per connection, and it is never logged and never written down: the
/// key lives in the memory of the process and nowhere else. The SQLite
/// functions the sealed views use read it from here, so the key is never in a
/// statement and never in the file.
final class DbKeyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var key: Data?
    private var sealing = false

    /// The key, and whether the rows are being sealed with it.
    func current() -> (key: Data?, sealing: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (key, sealing)
    }

    /// Sets it. No key means the lock is off: the rows are plain.
    func set(key: Data?, sealing: Bool) {
        lock.lock()
        defer { lock.unlock() }
        self.key = key
        self.sealing = sealing
    }
}

/// SQLite's destructor that means "copy this now": the bytes handed to
/// SQLite must outlive the call that gave them.
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)