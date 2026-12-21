import Foundation
import CSQLite

/// A local, Firebase-shaped analytics contract. No Firebase SDK, upload,
/// advertising identifier, or automatic telemetry is involved.
public enum AnalyticsParameter: Sendable, Equatable {
    case string(String)
    case int(Int)
    case double(Double)

    fileprivate var jsonValue: Any {
        switch self {
        case .string(let value): return value
        case .int(let value): return value
        case .double(let value): return value
        }
    }
}

public enum LocalAnalyticsError: Error, Equatable {
    case invalidName(String)
    case tooManyParameters
    case invalidValue(String)
    case tooManyUserProperties
    case signedOut
    case database(String)
}

public struct AnalyticsEventCount: Sendable, Equatable {
    public let event: String
    public let count: Int
}

public struct AnalyticsWrapped: Sendable, Equatable {
    public let totalEvents: Int
    public let activeDays: Int
    public let sessions: Int
    public let favoriteEvent: AnalyticsEventCount?
    public let firstEventAt: Date?
    public let lastEventAt: Date?
    public let eventCounts: [AnalyticsEventCount]
}

public struct AnalyticsAffinity: Sendable, Equatable {
    public let from: String
    public let to: String
    public let occurrences: Int
    public let confidence: Double
    public let lift: Double
}

/// Actor-owned SQLite event mart. The analytics table deliberately keeps its
/// original schema, which the field, suggestion and legacy Wrapped queries read.
public actor LocalAnalytics {
    private final class Handle: @unchecked Sendable {
        let raw: OpaquePointer
        let sessionID = UUID().uuidString
        init(_ raw: OpaquePointer) { self.raw = raw }
        deinit { sqlite3_close(raw) }
    }

    private enum Bind {
        case text(String)
        case real(Double)
    }

    private var handle: Handle?
    private var userID: String?
    private var collectionEnabled = true
    private var defaultParameters: [String: AnalyticsParameter] = [:]
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(path: String) throws {
        var raw: OpaquePointer?
        guard sqlite3_open(path, &raw) == SQLITE_OK, let raw else {
            let reason = raw.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let raw { sqlite3_close(raw) }
            throw LocalAnalyticsError.database(reason)
        }
        handle = Handle(raw)
        sqlite3_busy_timeout(raw, 5000)
        let schema = """
        CREATE TABLE IF NOT EXISTS analytics (
            id INTEGER PRIMARY KEY,
            occurred_at REAL NOT NULL,
            event TEXT NOT NULL,
            properties TEXT NOT NULL CHECK(json_valid(properties))
        );
        CREATE INDEX IF NOT EXISTS analytics_event_time ON analytics(event, occurred_at, id);
        CREATE TABLE IF NOT EXISTS analytics_user_properties (
            name TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS analytics_settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        """
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(raw, schema, nil, nil, &error) == SQLITE_OK else {
            let reason = error.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(raw))
            sqlite3_free(error)
            throw LocalAnalyticsError.database(reason)
        }
        // A table written by an earlier version has the four original columns.
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(raw, "PRAGMA table_info(analytics)", -1, &statement, nil) == SQLITE_OK else {
            throw LocalAnalyticsError.database(String(cString: sqlite3_errmsg(raw)))
        }
        var columns = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 1) {
                columns.insert(String(cString: UnsafeRawPointer(text).assumingMemoryBound(to: CChar.self)))
            }
        }
        sqlite3_finalize(statement)
        for column in ["user_id", "session_id"] where !columns.contains(column) {
            guard sqlite3_exec(raw, "ALTER TABLE analytics ADD COLUMN \(column) TEXT", nil, nil, &error) == SQLITE_OK else {
                let reason = error.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(raw))
                sqlite3_free(error)
                throw LocalAnalyticsError.database(reason)
            }
        }
    }

    /// Wipe the local log and retire this actor. Late work holding the old
    /// actor cannot read or write a new user's log at the same path.
    public func eraseForSignOut() throws {
        guard handle != nil else { return }
        try execute("PRAGMA secure_delete = ON")
        try execute("BEGIN IMMEDIATE")
        do {
            // INTEGER PRIMARY KEY starts at 1 again when this table is empty.
            try execute("DELETE FROM analytics")
            try execute("DELETE FROM analytics_user_properties")
            try execute("DELETE FROM analytics_settings")
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        handle = nil
        userID = nil
        defaultParameters = [:]
        collectionEnabled = false
    }

    /// Like Firebase Analytics.logEvent(_:parameters:), but writes only locally.
    /// Names are case-sensitive, ASCII alphanumeric/underscore, 1...40 chars,
    /// start with a letter, and cannot use Firebase/Google/GA reserved prefixes.
    public func logEvent(
        _ name: String,
        parameters: [String: AnalyticsParameter] = [:],
        occurredAt: Date = Date()
    ) throws {
        guard let handle else { throw LocalAnalyticsError.signedOut }
        try Self.validateName(name)
        let effective = defaultParameters.merging(parameters) { _, specific in specific }
        guard effective.count <= 25 else { throw LocalAnalyticsError.tooManyParameters }
        var object: [String: Any] = [:]
        for (key, parameter) in effective {
            try Self.validateName(key)
            switch parameter {
            case .string(let value):
                guard value.count <= 100 else { throw LocalAnalyticsError.invalidValue(key) }
            case .double(let value):
                guard value.isFinite else { throw LocalAnalyticsError.invalidValue(key) }
            case .int: break
            }
            object[key] = parameter.jsonValue
        }
        guard occurredAt.timeIntervalSince1970.isFinite,
              JSONSerialization.isValidJSONObject(object),
              let json = String(data: try JSONSerialization.data(withJSONObject: object), encoding: .utf8)
        else { throw LocalAnalyticsError.invalidValue("occurredAt") }
        guard collectionEnabled else { return }
        try execute(
            "INSERT INTO analytics(occurred_at,event,properties,user_id,session_id) VALUES(?,?,?,?,?)",
            [.real(occurredAt.timeIntervalSince1970), .text(name), .text(json),
             .text(userID ?? ""), .text(handle.sessionID)]
        )
    }

    /// Replaces default event parameters. Explicit event parameters win.
    public func setDefaultEventParameters(_ values: [String: AnalyticsParameter]) throws {
        guard handle != nil else { throw LocalAnalyticsError.signedOut }
        guard values.count <= 25 else { throw LocalAnalyticsError.tooManyParameters }
        for (name, parameter) in values {
            try Self.validateName(name)
            switch parameter {
            case .string(let value):
                guard value.count <= 100 else { throw LocalAnalyticsError.invalidValue(name) }
            case .double(let value):
                guard value.isFinite else { throw LocalAnalyticsError.invalidValue(name) }
            case .int: break
            }
        }
        defaultParameters = values
    }

    public func setUserID(_ id: String?) throws {
        guard handle != nil else { throw LocalAnalyticsError.signedOut }
        if let id, id.count > 256 { throw LocalAnalyticsError.invalidValue("userID") }
        userID = id
    }

    public func setUserProperty(_ value: String?, forName name: String) throws {
        try Self.validateName(name)
        guard name.count <= 24 else { throw LocalAnalyticsError.invalidName(name) }
        if let value {
            guard value.count <= 36 else { throw LocalAnalyticsError.invalidValue(name) }
            let count = try query("SELECT COUNT(*) FROM analytics_user_properties") { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
            if count >= 25 {
                let existing = try query("SELECT name FROM analytics_user_properties WHERE name = ?", [.text(name)]) {
                    Self.columnText($0, 0) ?? ""
                }
                guard !existing.isEmpty else { throw LocalAnalyticsError.tooManyUserProperties }
            }
            try execute("INSERT OR REPLACE INTO analytics_user_properties(name,value) VALUES(?,?)",
                        [.text(name), .text(value)])
        } else {
            try execute("DELETE FROM analytics_user_properties WHERE name = ?", [.text(name)])
        }
    }

    public func setAnalyticsCollectionEnabled(_ enabled: Bool) {
        guard handle != nil else { return }
        collectionEnabled = enabled
    }

    /// Snapshot-style personal summary for any app using this event store.
    /// Sessions are activity clusters separated by gaps greater than 30 min.
    public func wrapped() throws -> AnalyticsWrapped {
        let counts = try query("""
            SELECT event, COUNT(*) AS uses FROM analytics
            GROUP BY event ORDER BY uses DESC, event
            """) { row in AnalyticsEventCount(event: Self.columnText(row, 0) ?? "",
                                               count: Int(sqlite3_column_int64(row, 1))) }
        let summary = try query("""
            WITH ordered AS (
                SELECT id, occurred_at,
                       LAG(occurred_at) OVER (ORDER BY occurred_at,id) AS previous
                FROM analytics
            )
            SELECT COUNT(*),
                   COUNT(DISTINCT date(occurred_at,'unixepoch')),
                   COALESCE(SUM(CASE WHEN previous IS NULL OR occurred_at-previous > 1800
                                     THEN 1 ELSE 0 END),0),
                   MIN(occurred_at), MAX(occurred_at)
            FROM ordered
            """) { row in (
                Int(sqlite3_column_int64(row, 0)),
                Int(sqlite3_column_int64(row, 1)),
                Int(sqlite3_column_int64(row, 2)),
                sqlite3_column_type(row, 3) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, 3)),
                sqlite3_column_type(row, 4) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, 4))
            ) }.first
        return AnalyticsWrapped(
            totalEvents: summary?.0 ?? 0, activeDays: summary?.1 ?? 0,
            sessions: summary?.2 ?? 0, favoriteEvent: counts.first,
            firstEventAt: summary?.3 ?? nil, lastEventAt: summary?.4 ?? nil,
            eventCounts: counts
        )
    }

    /// Ordered, consecutive *different* parameter values for a given event.
    /// Lift compares P(next | current) with the baseline frequency of next.
    /// A sequence never crosses a process session or a 30-minute idle gap.
    public func affinities(
        event: String,
        parameter: String,
        minimumOccurrences: Int = 1
    ) throws -> [AnalyticsAffinity] {
        try Self.validateName(event)
        try Self.validateName(parameter)
        let values = try query("""
            SELECT occurred_at, session_id, json_extract(properties, ?)
            FROM analytics WHERE event = ?
              AND json_type(properties, ?) = 'text'
            ORDER BY occurred_at, id
            """, [.text("$." + parameter), .text(event), .text("$." + parameter)]) { row in (
                sqlite3_column_double(row, 0),
                Self.columnText(row, 1) ?? "",
                Self.columnText(row, 2) ?? ""
            ) }
        var frequencies: [String: Int] = [:]
        var pairs: [String: [String: Int]] = [:]
        for (_, _, value) in values { frequencies[value, default: 0] += 1 }
        guard values.count > 1 else { return [] }
        for i in 1..<values.count {
            let previous = values[i - 1], current = values[i]
            guard previous.1 == current.1,
                  current.0 >= previous.0, current.0 - previous.0 <= 1800,
                  previous.2 != current.2 else { continue }
            pairs[previous.2, default: [:]][current.2, default: 0] += 1
        }
        let total = Double(values.count)
        return pairs.flatMap { from, destinations in
            destinations.compactMap { to, uses -> AnalyticsAffinity? in
                guard uses >= minimumOccurrences,
                      let sourceCount = frequencies[from], let targetCount = frequencies[to],
                      sourceCount > 0, targetCount > 0, total > 0 else { return nil }
                let confidence = Double(uses) / Double(sourceCount)
                return AnalyticsAffinity(from: from, to: to, occurrences: uses,
                                         confidence: confidence,
                                         lift: confidence / (Double(targetCount) / total))
            }
        }.sorted { a, b in
            if a.occurrences != b.occurrences { return a.occurrences > b.occurrences }
            if a.lift != b.lift { return a.lift > b.lift }
            if a.from != b.from { return a.from < b.from }
            return a.to < b.to
        }
    }

    private static func validateName(_ name: String) throws {
        let bytes = Array(name.utf8)
        guard (1...40).contains(bytes.count),
              let first = bytes.first, Self.letter(first),
              bytes.allSatisfy({ letter($0) || (48...57).contains($0) || $0 == 95 }),
              !["firebase_", "google_", "ga_"].contains(where: { name.hasPrefix($0) })
        else { throw LocalAnalyticsError.invalidName(name) }
    }

    private static func letter(_ value: UInt8) -> Bool {
        (65...90).contains(value) || (97...122).contains(value)
    }

    private static func columnText(_ row: OpaquePointer, _ column: Int32) -> String? {
        guard let p = sqlite3_column_text(row, column) else { return nil }
        return String(cString: UnsafeRawPointer(p).assumingMemoryBound(to: CChar.self))
    }

    private func execute(_ sql: String, _ bindings: [Bind] = []) throws {
        _ = try query(sql, bindings) { _ in 0 }
    }

    private func query<T>(_ sql: String, _ bindings: [Bind] = [],
                          transform: (OpaquePointer) throws -> T) throws -> [T] {
        guard let handle else { throw LocalAnalyticsError.signedOut }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle.raw, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw LocalAnalyticsError.database(String(cString: sqlite3_errmsg(handle.raw)))
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in bindings.enumerated() {
            let n = Int32(index + 1)
            let result: Int32
            switch value {
            case .text(let text):
                result = text.withCString { sqlite3_bind_text(statement, n, $0, -1, Self.transient) }
            case .real(let value): result = sqlite3_bind_double(statement, n, value)
            }
            guard result == SQLITE_OK else {
                throw LocalAnalyticsError.database(String(cString: sqlite3_errmsg(handle.raw)))
            }
        }
        var items: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: items.append(try transform(statement))
            case SQLITE_DONE: return items
            default: throw LocalAnalyticsError.database(String(cString: sqlite3_errmsg(handle.raw)))
            }
        }
    }
}

/// A value read back from the event mart, as SQLite typed it.
public enum AnalyticsValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)

    /// An integer, or a real with no fractional part.
    public var int: Int? {
        switch self {
        case .integer(let value): return Int(exactly: value)
        case .real(let value): return value.isFinite ? Int(exactly: value) : nil
        case .null, .text: return nil
        }
    }

    public var double: Double? {
        switch self {
        case .integer(let value): return Double(value)
        case .real(let value): return value
        case .null, .text: return nil
        }
    }

    public var string: String? {
        if case .text(let value) = self { return value }
        return nil
    }
}

/// One result row of `LocalAnalytics.read(_:parameters:)`, by column name.
public struct AnalyticsRow: Sendable, Equatable {
    public let columns: [String]
    public let values: [AnalyticsValue]

    public init(columns: [String], values: [AnalyticsValue]) {
        self.columns = columns
        self.values = values
    }

    /// `.null` for a column the statement did not return.
    public subscript(column: String) -> AnalyticsValue {
        guard let index = columns.firstIndex(of: column), values.indices.contains(index) else { return .null }
        return values[index]
    }
}

extension LocalAnalytics {
    /// Runs one read-only SQL statement over the event mart, such as an app's
    /// own Wrapped report, and returns its rows. Parameters are named in the
    /// SQL (`:start`) and supplied without the prefix (`"start"`). A statement
    /// that can write, a second statement, a positional `?` parameter, or a
    /// parameter missing from `parameters` is refused. The SQL bounds its own
    /// result size, as the app's report queries do with LIMIT.
    public func read(_ sql: String, parameters: [String: AnalyticsValue] = [:]) throws -> [AnalyticsRow] {
        guard let handle else { throw LocalAnalyticsError.signedOut }
        try Task.checkCancellation()
        var statement: OpaquePointer?
        let (code, remainder): (Int32, String) = sql.withCString { text in
            var tail: UnsafePointer<CChar>?
            let code = sqlite3_prepare_v2(handle.raw, text, -1, &statement, &tail)
            return (code, tail.map { String(cString: $0) } ?? "")
        }
        guard code == SQLITE_OK else {
            sqlite3_finalize(statement)
            throw LocalAnalyticsError.database(String(cString: sqlite3_errmsg(handle.raw)))
        }
        guard let statement else { throw LocalAnalyticsError.invalidValue("sql") }
        defer { sqlite3_finalize(statement) }
        guard remainder.allSatisfy({ $0.isWhitespace || $0 == ";" }),
              sqlite3_stmt_readonly(statement) != 0 else {
            throw LocalAnalyticsError.invalidValue("sql")
        }
        let parameterCount = sqlite3_bind_parameter_count(statement)
        if parameterCount > 0 {
            for index in 1...parameterCount {
                guard let rawName = sqlite3_bind_parameter_name(statement, index) else {
                    throw LocalAnalyticsError.invalidValue("?")
                }
                let name = String(String(cString: rawName).dropFirst())
                guard let value = parameters[name] else { throw LocalAnalyticsError.invalidValue(name) }
                let result: Int32
                switch value {
                case .null: result = sqlite3_bind_null(statement, index)
                case .integer(let number): result = sqlite3_bind_int64(statement, index, number)
                case .real(let number): result = sqlite3_bind_double(statement, index, number)
                case .text(let text):
                    result = text.withCString { sqlite3_bind_text(statement, index, $0, -1, Self.transient) }
                }
                guard result == SQLITE_OK else {
                    throw LocalAnalyticsError.database(String(cString: sqlite3_errmsg(handle.raw)))
                }
            }
        }
        let columnCount = sqlite3_column_count(statement)
        let columns = (0..<columnCount).map { index in
            sqlite3_column_name(statement, index).map { String(cString: $0) } ?? ""
        }
        var rows: [AnalyticsRow] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                let values = (0..<columnCount).map { index -> AnalyticsValue in
                    switch sqlite3_column_type(statement, index) {
                    case SQLITE_INTEGER: return .integer(sqlite3_column_int64(statement, index))
                    case SQLITE_FLOAT: return .real(sqlite3_column_double(statement, index))
                    case SQLITE_TEXT: return .text(Self.columnText(statement, index) ?? "")
                    default: return .null
                    }
                }
                rows.append(AnalyticsRow(columns: columns, values: values))
            case SQLITE_DONE:
                return rows
            default:
                throw LocalAnalyticsError.database(String(cString: sqlite3_errmsg(handle.raw)))
            }
        }
    }
}

/// Bounded, aggregate-only values for on-device suggestions. No raw event rows
/// or filesystem paths need to cross the database actor boundary.
public struct AnalyticsParameterUsage: Sendable, Equatable {
    public let value: String
    public let count: Int
    public let lastOccurredAt: Date
}

extension LocalAnalytics {
    /// Counts nonblank string values for one event/parameter since an inclusive
    /// cutoff. Stable order: frequency, recency, then binary value order.
    /// Like wrapped(), this queries the local store, not a remote user profile.
    /// `limit` caps returned distinct values (not the number of scanned events).
    public func parameterUsage(
        event: String,
        parameter: String,
        since: Date,
        limit: Int = 50
    ) throws -> [AnalyticsParameterUsage] {
        try Self.validateName(event)
        try Self.validateName(parameter)
        guard since.timeIntervalSince1970.isFinite else {
            throw LocalAnalyticsError.invalidValue("since")
        }
        let boundedLimit = min(max(limit, 0), 200)
        guard boundedLimit > 0 else { return [] }
        try Task.checkCancellation()
        let rows = try query("""
            WITH values_in_window AS (
                SELECT json_extract(properties, ?) AS value, occurred_at
                FROM analytics
                WHERE event = ? AND occurred_at >= ?
                  AND json_type(properties, ?) = 'text'
            )
            SELECT value, COUNT(*) AS uses, MAX(occurred_at) AS last_used
            FROM values_in_window
            WHERE length(trim(value)) > 0
            GROUP BY value
            ORDER BY uses DESC, last_used DESC, value COLLATE BINARY ASC
            LIMIT \(boundedLimit)
            """, [.text("$." + parameter), .text(event), .real(since.timeIntervalSince1970),
                  .text("$." + parameter)]) { row in
            AnalyticsParameterUsage(value: Self.columnText(row, 0) ?? "",
                                    count: Int(sqlite3_column_int64(row, 1)),
                                    lastOccurredAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 2)))
        }
        try Task.checkCancellation()
        return rows
    }
}
