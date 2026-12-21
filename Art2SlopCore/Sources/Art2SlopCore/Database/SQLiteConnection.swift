import CArt2SlopSQLite
import Foundation

/// A SQLite value as bound to or read from a statement.
public enum SQLValue: Equatable, Sendable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    public var int64: Int64? {
        if case .integer(let value) = self { return value }
        return nil
    }

    public var double: Double? {
        switch self {
        case .real(let value): return value
        case .integer(let value): return Double(value)
        default: return nil
        }
    }

    public var string: String? {
        if case .text(let value) = self { return value }
        return nil
    }

    public var isNull: Bool { self == .null }
}

extension SQLValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
    public init(stringLiteral value: String) { self = .text(value) }
    public init(integerLiteral value: Int64) { self = .integer(value) }
}

/// Rows of one query, with their column names.
public struct SQLRows: Equatable, Sendable {
    public let columns: [String]
    public let rows: [[SQLValue]]

    public func values(_ column: String) -> [SQLValue] {
        guard let index = columns.firstIndex(of: column) else { return [] }
        return rows.map { $0[index] }
    }

    public func row(_ index: Int) -> SQLRow {
        SQLRow(columns: columns, values: rows[index])
    }

    public var records: [SQLRow] { rows.indices.map(row) }
}

public struct SQLRow: Sendable {
    public let columns: [String]
    public let values: [SQLValue]

    public subscript(_ column: String) -> SQLValue {
        guard let index = columns.firstIndex(of: column) else { return .null }
        return values[index]
    }
}

public struct SQLiteError: Error, CustomStringConvertible, Equatable, Sendable {
    public let code: Int32
    public let message: String
    public var description: String { message }
}

/// One connection. Not thread-safe: TelevisionStore owns it inside an actor.
final class SQLiteConnection {
    private let handle: OpaquePointer

    /// `path` nil opens a private in-memory database.
    init(path: String?) throws {
        var pointer: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX
        let result = sqlite3_open_v2(path ?? ":memory:", &pointer, flags, nil)
        guard result == SQLITE_OK, let pointer else {
            let message = pointer.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let pointer { sqlite3_close(pointer) }
            throw SQLiteError(code: result, message: message)
        }
        handle = pointer
        sqlite3_busy_timeout(handle, 5000)
        _ = try execute("PRAGMA foreign_keys = ON", parameters: [:])
        if path != nil {
            _ = try query("PRAGMA journal_mode = WAL", parameters: [:])
        }
    }

    deinit {
        sqlite3_close(handle)
    }

    var version: String { String(cString: sqlite3_libversion()) }

    /// Runs every statement in `sql`, binding each :name from `parameters`.
    /// Returns the rows changed by top-level INSERT, UPDATE, DELETE and REPLACE
    /// statements, excluding trigger work (the same count as Python's rowcount).
    @discardableResult
    func execute(_ sql: String, parameters: [String: SQLValue]) throws -> Int {
        var changes = 0
        try forEachStatement(sql) { statement, text in
            try bind(statement, parameters)
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                if result != SQLITE_ROW { throw failure(result) }
            }
            if SQLiteConnection.isDataModification(text) {
                changes += Int(sqlite3_changes(handle))
            }
        }
        return changes
    }

    /// Runs exactly one statement and returns its rows.
    func query(_ sql: String, parameters: [String: SQLValue]) throws -> SQLRows {
        var result: SQLRows?
        try forEachStatement(sql) { statement, _ in
            guard result == nil else {
                throw SQLiteError(code: SQLITE_MISUSE, message: "a query must be a single statement")
            }
            try bind(statement, parameters)
            let count = sqlite3_column_count(statement)
            let columns = (0..<count).map { String(cString: sqlite3_column_name(statement, $0)) }
            var rows: [[SQLValue]] = []
            while true {
                let step = sqlite3_step(statement)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else { throw failure(step) }
                rows.append((0..<count).map { column(statement, $0) })
            }
            result = SQLRows(columns: columns, rows: rows)
        }
        guard let result else {
            throw SQLiteError(code: SQLITE_MISUSE, message: "a query must contain a statement")
        }
        return result
    }

    var isInTransaction: Bool { sqlite3_get_autocommit(handle) == 0 }

    private func forEachStatement(_ sql: String, _ body: (OpaquePointer, String) throws -> Void) throws {
        let bytes = Array(sql.utf8CString)
        try bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            var cursor: UnsafePointer<CChar>? = base
            while let current = cursor, current.pointee != 0 {
                var statement: OpaquePointer?
                var tail: UnsafePointer<CChar>?
                let result = sqlite3_prepare_v2(handle, current, -1, &statement, &tail)
                guard result == SQLITE_OK else { throw failure(result) }
                cursor = tail
                guard let statement else { continue }
                defer { sqlite3_finalize(statement) }
                let text = sqlite3_sql(statement).map { String(cString: $0) } ?? ""
                try body(statement, text)
            }
        }
    }

    private func bind(_ statement: OpaquePointer, _ parameters: [String: SQLValue]) throws {
        let count = sqlite3_bind_parameter_count(statement)
        guard count > 0 else { return }
        // SQLITE_TRANSIENT: SQLite copies the bytes before the call returns.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for index in 1...count {
            guard let rawName = sqlite3_bind_parameter_name(statement, index) else {
                throw SQLiteError(code: SQLITE_MISUSE, message: "positional parameters are not supported")
            }
            let name = String(String(cString: rawName).dropFirst())
            guard let value = parameters[name] else {
                throw SQLiteError(code: SQLITE_MISUSE, message: "no value for parameter :\(name)")
            }
            let result: Int32
            switch value {
            case .null:
                result = sqlite3_bind_null(statement, index)
            case .integer(let number):
                result = sqlite3_bind_int64(statement, index, number)
            case .real(let number):
                result = sqlite3_bind_double(statement, index, number)
            case .text(let text):
                result = sqlite3_bind_text(statement, index, text, -1, transient)
            case .blob(let data):
                result = data.withUnsafeBytes { bytes in
                    sqlite3_bind_blob(statement, index, bytes.baseAddress, Int32(bytes.count), transient)
                }
            }
            guard result == SQLITE_OK else { throw failure(result) }
        }
    }

    private func column(_ statement: OpaquePointer, _ index: Int32) -> SQLValue {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(statement, index))
        case SQLITE_TEXT:
            guard let text = sqlite3_column_text(statement, index) else { return .text("") }
            return .text(String(cString: UnsafeRawPointer(text).assumingMemoryBound(to: CChar.self)))
        case SQLITE_BLOB:
            let count = Int(sqlite3_column_bytes(statement, index))
            guard count > 0, let bytes = sqlite3_column_blob(statement, index) else { return .blob(Data()) }
            return .blob(Data(bytes: bytes, count: count))
        default:
            return .null
        }
    }

    private func failure(_ code: Int32) -> SQLiteError {
        SQLiteError(code: code, message: String(cString: sqlite3_errmsg(handle)))
    }

    /// The statement's first keyword after leading whitespace and comments.
    static func isDataModification(_ sql: String) -> Bool {
        var rest = Substring(sql)
        while true {
            rest = rest.drop { $0.isWhitespace }
            if rest.hasPrefix("--") {
                rest = rest.drop { $0 != "\n" }
            } else if rest.hasPrefix("/*") {
                guard let end = rest.range(of: "*/") else { return false }
                rest = rest[end.upperBound...]
            } else {
                break
            }
        }
        let keyword = rest.prefix { $0.isLetter }.uppercased()
        return ["INSERT", "UPDATE", "DELETE", "REPLACE"].contains(keyword)
    }
}
