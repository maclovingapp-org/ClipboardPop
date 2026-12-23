import Foundation
import SQLite3

public struct SQLiteError: Error, CustomStringConvertible, Sendable {
    public let code: Int32
    public let message: String
    public var description: String { "SQLite error \(code): \(message)" }

    /// Database file is damaged or not a database.
    public var isCorruption: Bool { code == SQLITE_CORRUPT || code == SQLITE_NOTADB }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A minimal synchronous SQLite connection. Not thread-safe by itself: it is owned and
/// serialised by `HistoryRepository` (an actor).
final class SQLiteDatabase {
    private var handle: OpaquePointer?

    init(path: String) throws(SQLiteError) {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close_v2(handle)
            handle = nil
            throw SQLiteError(code: rc, message: message)
        }
        sqlite3_busy_timeout(handle, 2000)
        sqlite3_extended_result_codes(handle, 0)
    }

    deinit {
        close()
    }

    func close() {
        if let handle {
            sqlite3_close_v2(handle)
            self.handle = nil
        }
    }

    private func error(_ rc: Int32) -> SQLiteError {
        SQLiteError(code: rc, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "closed")
    }

    func execute(_ sql: String) throws(SQLiteError) {
        var errmsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errmsg)
        if rc != SQLITE_OK {
            let message = errmsg.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(errmsg)
            throw SQLiteError(code: rc, message: message)
        }
    }

    func prepare(_ sql: String) throws(SQLiteError) -> Statement {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw error(rc) }
        return Statement(stmt: stmt, db: self)
    }

    /// Runs `body` in an IMMEDIATE transaction; rolls back on any thrown error.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    var changes: Int { Int(sqlite3_changes(handle)) }

    func scalarInt(_ sql: String) throws(SQLiteError) -> Int {
        let stmt = try prepare(sql)
        guard try stmt.step() else { return 0 }
        return stmt.int(0)
    }

    final class Statement {
        private let stmt: OpaquePointer
        private unowned let db: SQLiteDatabase

        init(stmt: OpaquePointer, db: SQLiteDatabase) {
            self.stmt = stmt
            self.db = db
        }

        deinit {
            sqlite3_finalize(stmt)
        }

        @discardableResult
        func bind(_ index: Int32, _ value: String?) -> Statement {
            if let value { sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, index) }
            return self
        }

        @discardableResult
        func bind(_ index: Int32, _ value: Data?) -> Statement {
            if let value {
                _ = value.withUnsafeBytes { buffer in
                    sqlite3_bind_blob64(stmt, index, buffer.baseAddress ?? UnsafeRawPointer(bitPattern: 1), sqlite3_uint64(buffer.count), SQLITE_TRANSIENT)
                }
            } else {
                sqlite3_bind_null(stmt, index)
            }
            return self
        }

        @discardableResult
        func bind(_ index: Int32, _ value: Int) -> Statement {
            sqlite3_bind_int64(stmt, index, sqlite3_int64(value))
            return self
        }

        @discardableResult
        func bind(_ index: Int32, _ value: Double?) -> Statement {
            if let value { sqlite3_bind_double(stmt, index, value) } else { sqlite3_bind_null(stmt, index) }
            return self
        }

        /// Returns true when a row is available.
        func step() throws(SQLiteError) -> Bool {
            let rc = sqlite3_step(stmt)
            switch rc {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw db.error(rc)
            }
        }

        func run() throws(SQLiteError) {
            while try step() {}
        }

        func reset() {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }

        func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(stmt, column)) }
        func double(_ column: Int32) -> Double { sqlite3_column_double(stmt, column) }
        func isNull(_ column: Int32) -> Bool { sqlite3_column_type(stmt, column) == SQLITE_NULL }

        func string(_ column: Int32) -> String? {
            guard let text = sqlite3_column_text(stmt, column) else { return nil }
            return String(cString: text)
        }

        func data(_ column: Int32) -> Data? {
            let count = Int(sqlite3_column_bytes(stmt, column))
            guard let bytes = sqlite3_column_blob(stmt, column) else { return count == 0 && !isNull(column) ? Data() : nil }
            return Data(bytes: bytes, count: count)
        }
    }
}
