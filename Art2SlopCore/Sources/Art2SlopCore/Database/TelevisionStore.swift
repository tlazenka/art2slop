import Foundation

public enum TelevisionStoreError: Error, Equatable, CustomStringConvertible, Sendable {
    case missingResource(String)
    case bindings(name: String, expected: [String], given: [String])
    case noInstallation
    case analytics(String)
    case workflow(String)
    case invalidDocument(schemaID: String, issues: [String])
    case unexpectedResult(String)

    public var description: String {
        switch self {
        case .missingResource(let resource):
            return "TelevisionSchema resource \(resource) is missing from the bundle"
        case let .bindings(name, expected, given):
            return "\(name): bindings \(given) must be exactly \(expected)"
        case .noInstallation:
            return "the installation row is missing; call bootstrap first"
        case .analytics(let message), .workflow(let message), .unexpectedResult(let message):
            return message
        case let .invalidDocument(schemaID, issues):
            return "document does not match \(schemaID): " + issues.joined(separator: "; ")
        }
    }
}

/// The TelevisionSchema resource folder: SQL, JSON Schemas, workflows, defaults.
public struct SchemaBundle: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// The folder this module copies into its resource bundle.
    public static func module() throws -> SchemaBundle {
        if let root = Bundle.module.url(forResource: "TelevisionSchema", withExtension: nil) {
            return SchemaBundle(root: root)
        }
        if let resources = Bundle.module.resourceURL?.appendingPathComponent("TelevisionSchema"),
           FileManager.default.fileExists(atPath: resources.path) {
            return SchemaBundle(root: resources)
        }
        throw TelevisionStoreError.missingResource("TelevisionSchema")
    }

    public func text(_ resource: String) throws -> String {
        do {
            return try String(contentsOf: root.appendingPathComponent(resource), encoding: .utf8)
        } catch {
            throw TelevisionStoreError.missingResource(resource)
        }
    }

    public func json(_ resource: String) throws -> JSONValue {
        try JSONValue.parse(try text(resource))
    }
}

public struct SchemaMigration: Equatable, Sendable {
    public let version: Int
    public let name: String
    public let resource: String

    public init(version: Int, name: String, resource: String) {
        self.version = version
        self.name = name
        self.resource = resource
    }
}

/// The single owner of art2slop's SQLite database. Opening applies
/// the numbered migrations once and re-applies the generated reference data.
/// Every write goes through a named statement; every read through a named
/// query, with exactly the bindings its SQL declares.
public actor TelevisionStore {
    private let connection: SQLiteConnection
    public nonisolated let schema: SchemaBundle
    private var texts: [String: String] = [:]
    var cachedRegistry: SchemaRegistry?

    /// `path` nil opens a private in-memory database (tests, previews).
    public init(path: String? = nil, schema: SchemaBundle? = nil, now: Date = Date()) throws {
        let bundle = try schema ?? SchemaBundle.module()
        let connection = try SQLiteConnection(path: path)
        try TelevisionStore.migrate(connection, bundle: bundle, now: now)
        self.connection = connection
        self.schema = bundle
    }

    public var sqliteVersion: String { connection.version }

    // MARK: Named SQL

    @discardableResult
    public func run(_ statement: NamedStatement, _ parameters: [String: SQLValue] = [:]) throws -> Int {
        try TelevisionStore.requireBindings(statement.rawValue, expected: statement.parameterNames, given: parameters)
        return try connection.execute(try text(statement.resource), parameters: parameters)
    }

    public func fetch(_ query: NamedQuery, _ parameters: [String: SQLValue] = [:]) throws -> SQLRows {
        try TelevisionStore.requireBindings(query.rawValue, expected: query.parameterNames, given: parameters)
        return try connection.query(try text(query.resource), parameters: parameters)
    }

    /// A statement inside one IMMEDIATE transaction.
    @discardableResult
    public func runInTransaction(_ statement: NamedStatement, _ parameters: [String: SQLValue] = [:]) throws -> Int {
        try inTransaction { try run(statement, parameters) }
    }

    // MARK: Internal helpers

    func text(_ resource: String) throws -> String {
        if let cached = texts[resource] { return cached }
        let loaded = try schema.text(resource)
        texts[resource] = loaded
        return loaded
    }

    /// Runs `body` in one IMMEDIATE transaction. A call made while a
    /// transaction is open joins it, so composite operations stay atomic.
    func inTransaction<Value>(_ body: () throws -> Value) throws -> Value {
        if connection.isInTransaction { return try body() }
        return try TelevisionStore.transaction(connection, body)
    }

    /// Diagnostics and fixtures: arbitrary SQL in one transaction.
    @discardableResult
    func executeInTransaction(_ sql: String) throws -> Int {
        try inTransaction { try connection.execute(sql, parameters: [:]) }
    }

    /// Diagnostics and fixtures: one arbitrary read.
    func rawQuery(_ sql: String) throws -> SQLRows {
        try connection.query(sql, parameters: [:])
    }

    private static func requireBindings(_ name: String, expected: Set<String>, given: [String: SQLValue]) throws {
        guard Set(given.keys) == expected else {
            throw TelevisionStoreError.bindings(name: name, expected: expected.sorted(), given: given.keys.sorted())
        }
    }

    private static func transaction<Value>(_ connection: SQLiteConnection, _ body: () throws -> Value) throws -> Value {
        try connection.execute("BEGIN IMMEDIATE", parameters: [:])
        do {
            let value = try body()
            try connection.execute("COMMIT", parameters: [:])
            return value
        } catch {
            _ = try? connection.execute("ROLLBACK", parameters: [:])
            throw error
        }
    }

    private static func migrate(_ connection: SQLiteConnection, bundle: SchemaBundle, now: Date) throws {
        try connection.execute(try bundle.text(NamedStatement.migrationBootstrap.resource), parameters: [:])
        let applied = try connection.query(try bundle.text(NamedQuery.migrationApplied.resource), parameters: [:])
        let versions = Set(applied.values("version").compactMap { $0.int64 })
        for migration in SchemaManifest.migrations where !versions.contains(Int64(migration.version)) {
            try transaction(connection) {
                try connection.execute(try bundle.text(migration.resource), parameters: [:])
                try connection.execute(try bundle.text(NamedStatement.migrationRecord.resource), parameters: [
                    "version": .integer(Int64(migration.version)),
                    "name": .text(migration.name),
                    "applied_us": .integer(unixMicroseconds(now)),
                ])
            }
        }
        _ = try transaction(connection) {
            try connection.execute(try bundle.text(SchemaManifest.referenceData), parameters: [:])
        }
    }
}

/// Unix microseconds, the database's time representation.
public func unixMicroseconds(_ instant: Date) -> Int64 {
    Int64((instant.timeIntervalSince1970 * 1_000_000).rounded(.towardZero))
}

public func dateFromUnixMicroseconds(_ value: Int64) -> Date {
    Date(timeIntervalSince1970: Double(value) / 1_000_000)
}
