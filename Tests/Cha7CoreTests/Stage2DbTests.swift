// The SQLite layer: the binding, the transactions and the migrations.
//
// There is no golden vector for a database, so these tests pin the things a
// wrong answer would make expensive: that a BLOB comes back byte for byte,
// that a failed batch leaves nothing behind, that a statement run twice is the
// same statement, and that a real 10 000-message import is fast.

import XCTest
@testable import Cha7Core

final class Stage2DbTests: XCTestCase {
    /// A file that did not exist, in the test's own folder, removed at the end.
    private var files: [URL] = []

    override func tearDown() {
        for url in files {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-wal"))
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-shm"))
        }
        files.removeAll()
    }

    private func freshFile() throws -> Db {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cha7-tests", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("db-\(UUID().uuidString).sqlite")
        files.append(url)
        return try Db.open(path: url.path)
    }

    // ---------- the values ----------

    /// Every kind of column, in and out, with its type kept.
    func testEveryKindOfColumnComesBackAsItWent() throws {
        let db = try Db.open(path: ":memory:")
        try db.exec("CREATE TABLE t (a TEXT, b INTEGER, c REAL, d BLOB, e TEXT)")
        try db.run("INSERT INTO t VALUES (?, ?, ?, ?, ?)",
                   [.text("hola ñ"), .integer(-42), .real(1.5), .blob(Data([0, 1, 2, 250, 255])), .null])

        let got = try db.rows("SELECT a, b, c, d, e FROM t")
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got[0][0], .text("hola ñ"))
        XCTAssertEqual(got[0][1], .integer(-42))
        XCTAssertEqual(got[0][2], .real(1.5))
        XCTAssertEqual(got[0][3], .blob(Data([0, 1, 2, 250, 255])))
        XCTAssertEqual(got[0][4], .null)

        // The row also says what its columns are called.
        try db.query("SELECT b AS the_number FROM t") { row in
            XCTAssertEqual(row.name(0), "the_number")
            XCTAssertEqual(row.int(0), -42)
            XCTAssertFalse(row.isNull(0))
        }
    }

    /// A NULL is not an empty string and an empty BLOB is not a NULL: the
    /// difference a message row depends on.
    func testNullIsEmptyNotTheSameThingAsEmpty() throws {
        let db = try Db.open(path: ":memory:")
        try db.exec("CREATE TABLE t (a TEXT, b BLOB)")
        try db.run("INSERT INTO t VALUES (?, ?)", [.text(""), .blob(Data())])
        try db.run("INSERT INTO t VALUES (?, ?)", [.null, .null])

        try db.query("SELECT a, b FROM t ORDER BY rowid") { row in
            if row.isNull(0) {
                XCTAssertNil(row.text(0))
                XCTAssertNil(row.blob(1))
            } else {
                XCTAssertEqual(row.text(0), "")
                XCTAssertEqual(row.blob(1), Data())     // empty, and NOT nil
                XCTAssertFalse(row.isNull(1))
            }
        }
    }

    /// A photo-sized blob survives the round trip whole, with its NUL bytes.
    func testAHundredKilobytesComeBackByteForByte() throws {
        let db = try Db.open(path: ":memory:")
        try db.exec("CREATE TABLE media (id TEXT PRIMARY KEY, data BLOB)")
        var bytes = Data(capacity: 100_000)
        for i in 0..<100_000 { bytes.append(UInt8(truncatingIfNeeded: i * 7 &+ (i / 251))) }
        try db.run("INSERT INTO media VALUES (?, ?)", [.text("blob1"), .blob(bytes)])

        var back: Data?
        try db.query("SELECT data FROM media") { back = $0.blob(0) }
        XCTAssertEqual(back?.count, 100_000)
        XCTAssertEqual(back, bytes)
    }

    // ---------- transactions ----------

    /// A batch that fails in the middle leaves the database as it was.
    func testABatchThatFailsHalfwayLeavesNothingBehind() throws {
        let db = try Db.open(path: ":memory:")
        try db.exec("CREATE TABLE m (id TEXT PRIMARY KEY, peer TEXT)")
        try db.run("INSERT INTO m VALUES ('one', 'a')")

        struct Broken: Error {}
        XCTAssertThrowsError(try db.transaction { w in
            try w.run("INSERT INTO m VALUES (?, ?)", [.text("two"), .text("a")])
            try w.run("INSERT INTO m VALUES (?, ?)", [.text("three"), .text("a")])
            throw Broken()
        })
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM m")?.integerValue, 1)

        // And the database works afterwards: the flag is off, so a new
        // transaction really begins.
        XCTAssertFalse(db.isInTransaction)
        try db.run("INSERT INTO m VALUES ('four', 'a')")
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM m")?.integerValue, 2)
    }

    /// A batch that finishes lands all of it, and reports what it changed.
    func testABatchThatFinishesLandsAllOfIt() throws {
        let db = try Db.open(path: ":memory:")
        try db.exec("CREATE TABLE m (id TEXT PRIMARY KEY, peer TEXT)")
        let written = try db.transaction { w in
            var n = 0
            for id in ["a", "b", "c"] { n += try w.run("INSERT INTO m VALUES (?, ?)", [.text(id), .text("peer")]) }
            XCTAssertEqual(w.lastInsertRowId, 3)
            return n
        }
        XCTAssertEqual(written, 3)
        XCTAssertEqual(try db.rows("SELECT id FROM m ORDER BY id").map { $0[0] },
                       [.text("a"), .text("b"), .text("c")])
    }

    /// A key that is already there is refused, and the message that says so is
    /// SQLite's own.
    func testADuplicateKeyIsRefusedByName() throws {
        let db = try Db.open(path: ":memory:")
        try db.exec("CREATE TABLE m (id TEXT PRIMARY KEY)")
        try db.run("INSERT INTO m VALUES ('x')")
        do {
            try db.run("INSERT INTO m VALUES ('x')")
            XCTFail("a duplicate PRIMARY KEY went through")
        } catch let error as SQLiteError {
            XCTAssertTrue(error.isConstraint, "\(error.code): \(error.message)")
            XCTAssertTrue(error.message.contains("UNIQUE"), error.message)
        }
    }

    // ---------- prepared statements ----------

    /// The same SQL run many times is prepared once and bound many times: the
    /// cache must not keep a stale binding.
    func testTheSameStatementRunTwiceKeepsItsOwnValues() throws {
        let db = try Db.open(path: ":memory:")
        try db.exec("CREATE TABLE m (id TEXT, ts REAL)")
        for i in 0..<500 {
            try db.run("INSERT INTO m VALUES (?, ?)", [.text("id\(i)"), .real(Double(i) / 2)])
        }
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM m")?.integerValue, 500)
        XCTAssertEqual(try db.scalar("SELECT ts FROM m WHERE id = ?", [.text("id377")])?.realValue, 188.5)

        // A SELECT with different parameters, in a loop, on the same statement.
        var seen: [String] = []
        for id in ["id1", "id9", "id499", "id0"] {
            let ts = try db.scalar("SELECT ts FROM m WHERE id = ?", [.text(id)])?.realValue
            seen.append("\(id)=\(ts ?? -1)")
        }
        XCTAssertEqual(seen, ["id1=0.5", "id9=4.5", "id499=249.5", "id0=0.0"])
    }

    // ---------- migrations ----------

    /// The schema moves one step at a time, each step only when it is behind,
    /// and the rows written before a step are still there after it.
    func testTheSchemaMovesUpOneStepAtATime() throws {
        let db = try Db.open(path: ":memory:")
        XCTAssertEqual(try db.userVersion, 0)

        let one = ["CREATE TABLE m (id TEXT PRIMARY KEY, ts REAL)"]
        let two = ["ALTER TABLE m ADD COLUMN at REAL NOT NULL DEFAULT 0"]
        try db.migrate([one, two])
        XCTAssertEqual(try db.userVersion, 2)

        try db.run("INSERT INTO m (id, ts) VALUES ('a', 10)")
        XCTAssertEqual(try db.rows("SELECT id, ts, at FROM m"), [[.text("a"), .real(10), .real(0)]])

        // Running the same steps again changes nothing (an app that starts
        // twice a day does not rebuild its database).
        try db.migrate([one, two])
        XCTAssertEqual(try db.userVersion, 2)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM m")?.integerValue, 1)

        // And a step added later runs alone.
        try db.migrate([one, two, ["ALTER TABLE m ADD COLUMN seq INTEGER"]])
        XCTAssertEqual(try db.userVersion, 3)
        XCTAssertEqual(try db.scalar("SELECT seq FROM m"), .null)   // a new column starts NULL
    }

    // ---------- the file ----------

    /// It is a real file: closed and reopened, the messages are where they
    /// were. (And WAL is on, which is what lets the UI read while a batch
    /// writes.)
    func testTheFileKeepsWhatItWasToldAndReopens() throws {
        let db = try freshFile()
        XCTAssertEqual(try db.scalar("PRAGMA journal_mode")?.textValue, "wal")
        try db.exec("CREATE TABLE m (id TEXT PRIMARY KEY, body BLOB)")
        try db.run("INSERT INTO m VALUES ('one', ?)", [.blob(Data([9, 8, 7]))])
        db.close()

        // Reopen the same path: the row is there.
        let url = files.last!
        let again = try Db.open(path: url.path)
        var body: Data?
        try again.query("SELECT body FROM m WHERE id = 'one'") { body = $0.blob(0) }
        XCTAssertEqual(body, Data([9, 8, 7]))
        again.close()
    }

    /// What an import looks like: 10 000 messages in one transaction, then the
    /// first screen of one chat read back in order.
    func testTenThousandMessagesLandAndComeBackInOrder() throws {
        let db = try freshFile()
        try db.exec("""
            CREATE TABLE m (peer TEXT NOT NULL, id TEXT NOT NULL, ts REAL NOT NULL,
                            body BLOB NOT NULL, PRIMARY KEY (peer, id))
            """)
        try db.exec("CREATE INDEX m_by_peer_ts ON m (peer, ts)")

        let started = Date()
        let count = try db.transaction { w in
            var n = 0
            for i in 0..<10_000 {
                n += try w.run("INSERT INTO m VALUES (?, ?, ?, ?)",
                               [.text(i % 2 == 0 ? "alice" : "bob"), .text("id\(i)"), .real(Double(i)),
                                .blob(Data(repeating: UInt8(truncatingIfNeeded: i), count: 120))])
            }
            return n
        }
        let seconds = Date().timeIntervalSince(started)
        XCTAssertEqual(count, 10_000)
        // Measured on an Apple silicon laptop: a tenth of a second. The ceiling
        // is here to catch a mistake (a transaction per row, or a full scan),
        // not to win a prize.
        XCTAssertLessThan(seconds, 2.0, "10 000 messages took \(seconds) s")

        // One chat, newest of the old 500, by the index.
        var ids: [Int] = []
        try db.query("SELECT id FROM m WHERE peer = 'alice' ORDER BY ts DESC LIMIT 500") { row in
            if let text = row.text(0), let n = Int(text.dropFirst(2)) { ids.append(n) }
        }
        XCTAssertEqual(ids.count, 500)
        XCTAssertEqual(ids.first, 9999 - 1)      // the newest alice is 9998
        XCTAssertEqual(ids[1], 9996)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM m WHERE peer = 'bob'")?.integerValue, 5_000)
    }
}
