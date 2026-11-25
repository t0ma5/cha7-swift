// SQLite, the thin way.
//
// The web client keeps everything in IndexedDB (`web/src/lib/db.ts`); the
// native client keeps it in SQLite, because that is what a Mac app does: one
// file, one writer, real transactions, and `libsqlite3` is already in the
// system (Apple ships it with macOS and iOS, so this costs nothing to install).
//
// This file is the whole binding: no GRDB, no Codable. A row is read by asking
// for the column you want, which is also how you keep a 2 MB photo out of the
// way until the screen actually wants it.

import CSQLite
import Foundation

/// What SQLite answered when it did not say OK.
public struct SQLiteError: Error, Sendable, Equatable {
    /// The result code (`SQLITE_CONSTRAINT`, and in extended mode its detail).
    public var code: Int32
    /// The library's own words, plus the statement that produced them.
    public var message: String

    public init(code: Int32, message: String) {
        self.code = code
        self.message = message
    }
}

extension SQLiteError {
    /// The family of the code, with the detail SQLite's extended codes add
    /// (`SQLITE_CONSTRAINT_UNIQUE` is 2067, and 2067 & 0xff is 19).
    public var baseCode: Int32 { code & 0xff }

    /// A key that is already there, a NOT NULL that was not given, a foreign
    /// key that points nowhere: the refusals that come from the data, not from
    /// the database.
    public var isConstraint: Bool { baseCode == SQLITE_CONSTRAINT }
}

/// A value that goes into a column, or comes out of one.
public enum SQLValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    /// The shapes that may be NULL: a column a message row leaves empty.
    public static func optText(_ v: String?) -> SQLValue { v.map { .text($0) } ?? .null }
    public static func optInteger(_ v: Int?) -> SQLValue { v.map { .integer(Int64($0)) } ?? .null }
    public static func optReal(_ v: Double?) -> SQLValue { v.map { .real($0) } ?? .null }
    public static func optBlob(_ v: Data?) -> SQLValue { v.map { .blob($0) } ?? .null }

    public var integerValue: Int64? { if case .integer(let v) = self { v } else { nil } }
    public var realValue: Double? { if case .real(let v) = self { v } else { nil } }
    public var textValue: String? { if case .text(let v) = self { v } else { nil } }
    public var blobValue: Data? { if case .blob(let v) = self { v } else { nil } }
}

extension SQLValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .null }
}
extension SQLValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int64) { self = .integer(value) }
}
extension SQLValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .real(value) }
}
extension SQLValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .text(value) }
}

/// One row, read straight off the statement that produced it.
///
/// The columns are valid until the statement steps again, so a Row is only
/// useful inside the closure it was handed to; take out what you want.
public struct Row {
    private let stmt: OpaquePointer

    init(_ stmt: OpaquePointer) { self.stmt = stmt }

    public var columnCount: Int { Int(sqlite3_column_count(stmt)) }

    /// The name of a column, as the SELECT wrote it.
    public func name(_ index: Int) -> String {
        String(cString: sqlite3_column_name(stmt, Int32(index)))
    }

    public func isNull(_ index: Int) -> Bool {
        sqlite3_column_type(stmt, Int32(index)) == SQLITE_NULL
    }

    public func int(_ index: Int) -> Int { Int(sqlite3_column_int64(stmt, Int32(index))) }
    public func int64(_ index: Int) -> Int64 { sqlite3_column_int64(stmt, Int32(index)) }
    public func double(_ index: Int) -> Double { sqlite3_column_double(stmt, Int32(index)) }

    /// A 0/1 column. SQLite has no boolean: the columns store integers and the
    /// app reads them back as this.
    public func bool(_ index: Int) -> Bool { int(index) != 0 }

    /// nil when the column is NULL — the difference a row's optional field lives on.
    public func optDouble(_ index: Int) -> Double? { isNull(index) ? nil : double(index) }
    public func optInt(_ index: Int) -> Int? { isNull(index) ? nil : int(index) }

    /// nil when the column is NULL. (A TEXT column that is not NULL is never
    /// nil: the empty string is the empty string.)
    public func text(_ index: Int) -> String? {
        if isNull(index) { return nil }
        // The length first: asking for the bytes after the pointer can move the
        // conversion SQLite was holding.
        let n = Int(sqlite3_column_bytes(stmt, Int32(index)))
        guard let p = sqlite3_column_text(stmt, Int32(index)) else { return "" }
        let bytes = UnsafeRawPointer(p).assumingMemoryBound(to: UInt8.self)
        return String(decoding: Data(bytes: bytes, count: n), as: UTF8.self)
    }

    /// nil when the column is NULL. A BLOB of zero bytes is not nil.
    public func blob(_ index: Int) -> Data? {
        if isNull(index) { return nil }
        let n = Int(sqlite3_column_bytes(stmt, Int32(index)))
        guard let p = sqlite3_column_blob(stmt, Int32(index)) else { return Data() }
        return Data(bytes: p, count: n)
    }

    /// The column as a value, whatever it is.
    public func value(_ index: Int) -> SQLValue {
        switch sqlite3_column_type(stmt, Int32(index)) {
        case SQLITE_INTEGER: return .integer(sqlite3_column_int64(stmt, Int32(index)))
        case SQLITE_FLOAT: return .real(sqlite3_column_double(stmt, Int32(index)))
        case SQLITE_BLOB: return .blob(blob(index) ?? Data())
        case SQLITE_NULL: return .null
        default: return .text(text(index) ?? "")
        }
    }

    /// The whole row, for keeping it past the step.
    public func snapshot() -> [SQLValue] { (0..<columnCount).map(value) }
}

/// The open connection, and the statements prepared on it.
///
/// The lock is not for the actor's sake (only its actor touches this) but for
/// the statement cache: SQLITE_FULLMUTEX keeps two threads from corrupting a
/// cursor, and this keeps them from corrupting the cache.
final class SqliteConnection: @unchecked Sendable {
    let ptr: OpaquePointer
    private let lock = NSLock()
    private var prepared: [String: OpaquePointer] = [:]

    /// Whether this connection is sitting inside a BEGIN of its own.
    private(set) var inTransaction = false

    init(_ ptr: OpaquePointer) { self.ptr = ptr }

    /// Reads or clears the flag, under the lock.
    var insideTransaction: Bool {
        lock.lock()
        defer { lock.unlock() }
        return inTransaction
    }

    func setTransaction(_ on: Bool) {
        lock.lock()
        inTransaction = on
        lock.unlock()
    }

    /// Prepares, or finds the prepared statement this SQL already has. The
    /// same statement runs once per received message, and preparing is the
    /// part that costs.
    func statement(_ sql: String) throws -> OpaquePointer {
        lock.lock()
        if let stmt = prepared[sql] {
            lock.unlock()
            return stmt
        }
        lock.unlock()
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(ptr, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw SQLiteError(code: rc, message: failure(rc, sql))
        }
        lock.lock()
        // A second thread may have prepared it in the meantime; keep one.
        if let first = prepared[sql] {
            lock.unlock()
            sqlite3_finalize(stmt)
            return first
        }
        prepared[sql] = stmt
        lock.unlock()
        return stmt
    }

    func release(_ stmt: OpaquePointer) {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
    }

    /// The error's words, with the statement that produced them.
    func failure(_ rc: Int32, _ sql: String) -> String {
        "\(String(cString: sqlite3_errmsg(ptr))) — in \(sql)"
    }

    /// Frees what the connection holds. close_v2, not close: it tolerates
    /// finding a statement still alive (an actor dropped mid-call).
    func close() {
        lock.lock()
        let all = prepared.values
        prepared.removeAll()
        lock.unlock()
        for s in all { sqlite3_finalize(s) }
        sqlite3_close_v2(ptr)
    }

    deinit { close() }
}

/// Runs statements on one connection.
///
/// Not actor-isolated on purpose: this is how the body of a transaction
/// writes without handing the database back to anybody, so nothing can slip
/// into the middle of a batch. A Runner is only for the duration of the call
/// that handed it out.
public struct Runner {
    let connection: SqliteConnection

    init(_ connection: SqliteConnection) { self.connection = connection }

    /// SQL that answers nothing: the schema, a PRAGMA. Several statements are
    /// fine here (this one goes through the library's own loop).
    public func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(connection.ptr, sql, nil, nil, &err)
        guard rc == SQLITE_OK else {
            let message = err.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(connection.ptr))
            if err != nil { sqlite3_free(err) }
            throw SQLiteError(code: rc, message: "\(message) — while running \(sql)")
        }
    }

    /// Runs one statement with `?` placeholders. Returns how many rows it
    /// changed.
    @discardableResult
    public func run(_ sql: String, _ params: [SQLValue] = []) throws -> Int {
        let stmt = try connection.statement(sql)
        defer { connection.release(stmt) }
        try bind(params, to: stmt, sql: sql)
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE else { throw SQLiteError(code: rc, message: connection.failure(rc, sql)) }
        return Int(sqlite3_changes(connection.ptr))
    }

    /// Reads, one row at a time, without building anything in between: the way
    /// to walk 10 000 messages without holding 10 000 rows.
    public func query(_ sql: String, _ params: [SQLValue] = [], _ each: (Row) throws -> Void) throws {
        let stmt = try connection.statement(sql)
        defer { connection.release(stmt) }
        try bind(params, to: stmt, sql: sql)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                try each(Row(stmt))
                continue
            }
            if rc == SQLITE_DONE { return }
            throw SQLiteError(code: rc, message: connection.failure(rc, sql))
        }
    }

    /// Reads one value from one row (nil: no rows).
    public func scalar(_ sql: String, _ params: [SQLValue] = []) throws -> SQLValue? {
        var found: SQLValue?
        try query(sql, params) { row in
            if found == nil { found = row.value(0) }
        }
        return found
    }

    /// Reads a whole result as values (the shape a test wants to compare).
    public func rows(_ sql: String, _ params: [SQLValue] = []) throws -> [[SQLValue]] {
        var out: [[SQLValue]] = []
        try query(sql, params) { out.append($0.snapshot()) }
        return out
    }

    /// What the last statement changed, and the rowid it inserted.
    public var changes: Int { Int(sqlite3_changes(connection.ptr)) }
    public var lastInsertRowId: Int64 { sqlite3_last_insert_rowid(connection.ptr) }

    /// Whether a row with this key is already there (a `SELECT 1 … LIMIT 1`).
    public func exists(_ sql: String, _ params: [SQLValue] = []) throws -> Bool {
        try scalar(sql, params) != nil
    }

    private func bind(_ params: [SQLValue], to stmt: OpaquePointer, sql: String) throws {
        for (i, p) in params.enumerated() {
            let n = Int32(i + 1)
            let rc: Int32
            switch p {
            case .null:
                rc = sqlite3_bind_null(stmt, n)
            case .integer(let v):
                rc = sqlite3_bind_int64(stmt, n, v)
            case .real(let v):
                rc = sqlite3_bind_double(stmt, n, v)
            case .text(let v):
                rc = v.withCString { sqlite3_bind_text(stmt, n, $0, -1, SQLITE_TRANSIENT) }
            case .blob(let v):
                rc = v.withUnsafeBytes { buffer in
                    // A zero-length blob has no address of its own, and a nil
                    // here would bind NULL instead of an empty BLOB.
                    if let base = buffer.baseAddress {
                        return sqlite3_bind_blob(stmt, n, base, Int32(buffer.count), SQLITE_TRANSIENT)
                    }
                    return emptyByte.withUnsafeBytes {
                        sqlite3_bind_blob(stmt, n, $0.baseAddress, 0, SQLITE_TRANSIENT)
                    }
                }
            }
            if rc != SQLITE_OK { throw SQLiteError(code: rc, message: connection.failure(rc, sql)) }
        }
    }

}

/// Something to point at when a BLOB has zero bytes.
private let emptyByte: [UInt8] = [0]

/// One open database.
///
/// A class with one lock, not an actor: a prepared SELECT takes microseconds,
/// and a hop through an executor costs about as much. Every call takes the
/// lock for its whole body, which is also the rule a batch needs — nothing
/// gets a statement into the middle of a transaction. SQLite itself is opened
/// FULLMUTEX, so a stray call is never a corrupt cursor.
///
/// Which means a long call holds up whoever else is writing: the app keeps the
/// big ones (an import, a batch) off the main thread.
public final class Db: @unchecked Sendable {
    private let connection: SqliteConnection
    /// Recursive, because a body may call back in (a nested transaction is
    /// then part of the one already open).
    private let lock = NSRecursiveLock()

    /// The file this database is at, or ":memory:".
    public let path: String

    private init(_ connection: SqliteConnection, path: String) throws {
        self.connection = connection
        self.path = path
        try applyPragmas(connection)
    }

    /// Opens (creating if it is not there) a database at `path` — a file, or
    /// ":memory:" for one that lives and dies with this object.
    public static func open(path: String) throws -> Db {
        var raw: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &raw, flags, nil)
        guard rc == SQLITE_OK, let raw else {
            let message = raw.map { String(cString: sqlite3_errmsg($0)) } ?? "could not open \(path)"
            if let raw { sqlite3_close_v2(raw) }
            throw SQLiteError(code: rc, message: message)
        }
        return try Db(SqliteConnection(raw), path: path)
    }

    /// Closes it. Closing twice, or never, is not an error (the connection's
    /// deinit is there), but a closed database refuses every later call.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        connection.close()
    }

    /// The library's version, as the system has it ("3.51.0").
    public static var libraryVersion: String { String(cString: sqlite3_libversion()) }

    /// Whether this connection is inside a transaction (so a batch's writes
    /// are already wrapped, and the caller should not begin another).
    public var isInTransaction: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connection.insideTransaction
    }

    // ---------- running statements ----------

    public func exec(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try Runner(connection).exec(sql)
    }

    @discardableResult
    public func run(_ sql: String, _ params: [SQLValue] = []) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        return try Runner(connection).run(sql, params)
    }

    public func query(_ sql: String, _ params: [SQLValue] = [], _ each: (Row) throws -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        try Runner(connection).query(sql, params, each)
    }

    public func scalar(_ sql: String, _ params: [SQLValue] = []) throws -> SQLValue? {
        lock.lock()
        defer { lock.unlock() }
        return try Runner(connection).scalar(sql, params)
    }

    public func rows(_ sql: String, _ params: [SQLValue] = []) throws -> [[SQLValue]] {
        lock.lock()
        defer { lock.unlock() }
        return try Runner(connection).rows(sql, params)
    }

    // ---------- transactions ----------

    /// Runs `body` as one transaction: all of it lands, or none of it does.
    ///
    /// IMMEDIATE, so a second cha7 that opens the same file is turned away
    /// before it writes anything. The body gets a Runner rather than the Db,
    /// and the lock is held over all of it, so nothing slips into the middle
    /// of the batch.
    public func transaction<T>(_ body: (Runner) throws -> T) throws -> T {
        try run(body: body)
    }

    /// The same, for a body that only reads: a deferred transaction, which
    /// gives a consistent look at the file without taking the write lock.
    public func reading<T>(_ body: (Runner) throws -> T) throws -> T {
        try run(begin: "BEGIN", body: body)
    }

    private func run<T>(begin: String = "BEGIN IMMEDIATE", body: (Runner) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        let runner = Runner(connection)
        // Already inside one: this body belongs to that transaction, and the
        // caller's COMMIT is what lands it.
        guard !connection.insideTransaction else { return try body(runner) }
        try runner.exec(begin)
        connection.setTransaction(true)
        do {
            let out = try body(runner)
            do {
                try runner.exec("COMMIT")
            } catch {
                try? runner.exec("ROLLBACK")
                connection.setTransaction(false)
                throw error
            }
            connection.setTransaction(false)
            return out
        } catch {
            try? runner.exec("ROLLBACK")
            connection.setTransaction(false)
            throw error
        }
    }

    // ---------- migrations ----------

    /// The `user_version` SQLite keeps in the file's header.
    public var userVersion: Int {
        get throws {
            lock.lock()
            defer { lock.unlock() }
            return Int((try Runner(connection).scalar("PRAGMA user_version"))?.integerValue ?? 0)
        }
    }

    /// Brings the schema up to date. Each step is the SQL that moves version
    /// n-1 to n, and each one runs in its own transaction with the version
    /// written down next to it.
    public func migrate(_ steps: [[String]]) throws {
        for (i, step) in steps.enumerated() {
            let wanted = i + 1
            lock.lock()
            let at = Int((try Runner(connection).scalar("PRAGMA user_version"))?.integerValue ?? 0)
            lock.unlock()
            guard at < wanted else { continue }
            try transaction { w in
                for sql in step { try w.exec(sql) }
                // A PRAGMA takes no parameter, and this number is ours.
                try w.exec("PRAGMA user_version = \(wanted)")
            }
        }
    }
}

/// The settings a chat app's database wants. WAL is what lets the UI read
/// while a batch is being written; NORMAL is the safe half of that.
private func applyPragmas(_ connection: SqliteConnection) throws {
    let runner = Runner(connection)
    try runner.exec("PRAGMA journal_mode = WAL")
    try runner.exec("PRAGMA synchronous = NORMAL")
    try runner.exec("PRAGMA foreign_keys = ON")
    try runner.exec("PRAGMA busy_timeout = 5000")
    try runner.exec("PRAGMA temp_store = MEMORY")
}

/// SQLite's destructor that means "copy this now": imported as a function
/// pointer, and this is the only place it is needed.
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
