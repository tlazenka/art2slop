import Foundation
@testable import Art2SlopCore

/// Runs the shared JSON fixtures with the Swift store. This mirrors run_fixture
/// in scripts/television_schema.py, so the Python reference store and this
/// package must agree on every operation result, error and checked row.
struct FixtureError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

enum Fixtures {
    static let installationID = "00000000-0000-4000-8000-0000000000a1"
    static let accountID = "00000000-0000-4000-8000-0000000000a2"
    static let defaultBootstrapMicroseconds: Int64 = 1_700_000_000_000_000

    /// The device of scripts/television_schema.py's DEFAULT_DEVICE.
    static let defaultDevice: [String: JSONValue] = [
        "tz": .number(0),
        "user_id": .null,
        "stream_id": .string("ios-offline"),
        "platform": .string("IOS"),
        "app_info_id": .string("com.muttniks.art2slop"),
        "app_info_version": .string("1.0"),
        "device_category": .string("mobile"),
        "os": .string("iOS"),
        "os_version": .string("26.0"),
        "language": .string("en-us"),
    ]

    static func root() throws -> URL {
        if let url = Bundle.module.url(forResource: "Fixtures", withExtension: nil) {
            return url
        }
        if let url = Bundle.module.resourceURL?.appendingPathComponent("Fixtures"),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        throw FixtureError("the Fixtures resource folder is missing from the test bundle")
    }

    /// queries/, invariants/ and sequences/ fixtures, as paths below Fixtures.
    static func sqlFixtureNames() -> [String] {
        guard let root = try? root() else { return [] }
        return ["queries", "invariants", "sequences"].flatMap { folder in
            jsonFiles(in: root.appendingPathComponent(folder)).map { "\(folder)/\($0)" }
        }
    }

    /// documents/<schema>/<case>.json, as paths below Fixtures.
    static func documentCaseNames() -> [String] {
        guard let root = try? root() else { return [] }
        let documents = root.appendingPathComponent("documents")
        let schemas = ((try? FileManager.default.contentsOfDirectory(atPath: documents.path)) ?? []).sorted()
        return schemas.flatMap { schema in
            jsonFiles(in: documents.appendingPathComponent(schema)).map { "documents/\(schema)/\($0)" }
        }
    }

    static func load(_ relativePath: String) throws -> JSONValue {
        try JSONValue.parse(try Data(contentsOf: try root().appendingPathComponent(relativePath)))
    }

    private static func jsonFiles(in directory: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.sorted()
    }

    /// {"$json": value} becomes canonical JSON text and {"$resource": path}
    /// the text of a TelevisionSchema file, anywhere in the fixture.
    static func resolved(_ value: JSONValue, bundle: SchemaBundle) throws -> JSONValue {
        switch value {
        case .object(let members):
            if members.count == 1, let embedded = members["$json"] {
                return .string(embedded.canonicalText)
            }
            if members.count == 1, let resource = members["$resource"]?.stringValue {
                return .string(try bundle.text(resource))
            }
            var resolvedMembers: [String: JSONValue] = [:]
            for (key, member) in members {
                resolvedMembers[key] = try resolved(member, bundle: bundle)
            }
            return .object(resolvedMembers)
        case .array(let items):
            return .array(try items.map { try resolved($0, bundle: bundle) })
        default:
            return value
        }
    }

    static func device(_ fields: [String: JSONValue]) throws -> AnalyticsDevice {
        func text(_ key: String) throws -> String {
            guard let value = fields[key]?.stringValue else { throw FixtureError("device.\(key) must be a string") }
            return value
        }
        guard let offset = fields["tz"]?.integerValue else { throw FixtureError("device.tz must be an integer") }
        return AnalyticsDevice(
            timeZoneOffsetSeconds: Int(offset),
            userID: fields["user_id"]?.stringValue,
            streamID: try text("stream_id"),
            platform: try text("platform"),
            appID: try text("app_info_id"),
            appVersion: try text("app_info_version"),
            category: try text("device_category"),
            operatingSystem: try text("os"),
            operatingSystemVersion: try text("os_version"),
            language: fields["language"]?.stringValue
        )
    }

    static func merged(_ base: [String: JSONValue], _ overrides: JSONValue?) -> [String: JSONValue] {
        guard case .object(let members)? = overrides else { return base }
        return base.merging(members) { _, new in new }
    }

    /// Python's sqlite3 bindings: None, bool (as 0/1), int, float and str.
    static func sqlValue(_ value: JSONValue) throws -> SQLValue {
        switch value {
        case .null: return .null
        case .bool(let flag): return .integer(flag ? 1 : 0)
        case .number(let number):
            if let integer = value.integerValue { return .integer(integer) }
            return .real(number)
        case .string(let text): return .text(text)
        case .array, .object: throw FixtureError("bind arrays and objects as {\"$json\": ...}")
        }
    }

    static func sqlParameters(_ value: JSONValue?) throws -> [String: SQLValue] {
        guard let value else { return [:] }
        guard case .object(let members) = value else { throw FixtureError("parameters must be an object") }
        var parameters: [String: SQLValue] = [:]
        for (key, member) in members {
            parameters[key] = try sqlValue(member)
        }
        return parameters
    }

    /// Python's equality between a fetched value and a JSON expectation (1 == 1.0, True == 1).
    static func matches(_ actual: SQLValue, _ expected: JSONValue) -> Bool {
        switch (actual, expected) {
        case (.null, .null): return true
        case (.integer(let value), .number(let number)): return Double(value) == number
        case (.real(let value), .number(let number)): return value == number
        case (.integer(let value), .bool(let flag)): return value == (flag ? 1 : 0)
        case (.real(let value), .bool(let flag)): return value == (flag ? 1 : 0)
        case (.text(let value), .string(let text)): return value == text
        default: return false
        }
    }

    static func describe(_ rows: [[SQLValue]]) -> String {
        let cells = rows.map { row in
            row.map { value -> String in
                switch value {
                case .null: return "null"
                case .integer(let number): return String(number)
                case .real(let number): return String(number)
                case .text(let text): return JSONValue.string(text).canonicalText
                case .blob(let data): return "<\(data.count) bytes>"
                }
            }
        }
        return "[" + cells.map { "[" + $0.joined(separator: ",") + "]" }.joined(separator: ",") + "]"
    }

    static func analyticsEvent(_ name: String, parameters: JSONValue?) throws -> AnalyticsEvent {
        guard let eventName = AnalyticsEventName(rawValue: name) else {
            throw FixtureError("\(name) is not in the analytics catalog")
        }
        let declared = Dictionary(uniqueKeysWithValues: eventName.parameters.map { ($0.key, $0.type) })
        var values: [String: AnalyticsValue] = [:]
        if case .object(let members)? = parameters {
            for (key, value) in members {
                values[key] = try analyticsValue(value, as: declared[key])
            }
        }
        return AnalyticsEvent(name: eventName, parameters: values)
    }

    /// Python converts by the declared type: str(), int() or float().
    private static func analyticsValue(_ value: JSONValue, as type: AnalyticsParamType?) throws -> AnalyticsValue {
        switch (type, value) {
        case (.string?, .string(let text)): return .string(text)
        case (.string?, _): return .string(value.canonicalText)
        case (.int?, .number(let number)): return .int(Int64(number.rounded(.towardZero)))
        case (.double?, .number(let number)): return .double(number)
        case (nil, .string(let text)): return .string(text)
        case (nil, .number(let number)):
            if let integer = value.integerValue { return .int(integer) }
            return .double(number)
        default:
            throw FixtureError("cannot convert \(value.canonicalText) to \(type?.rawValue ?? "a parameter value")")
        }
    }
}

extension TelevisionStore {
    func runFixture(_ fixture: JSONValue) throws {
        let deviceFields = Fixtures.merged(Fixtures.defaultDevice, fixture["device"])
        let device = try Fixtures.device(deviceFields)
        if fixture["bootstrap"] != .bool(false) {
            _ = try bootstrap(
                installationID: Fixtures.installationID, accountID: Fixtures.accountID,
                atMicroseconds: fixture["bootstrapAt"]?.integerValue ?? Fixtures.defaultBootstrapMicroseconds,
                device: device
            )
        }
        if case .array(let operations)? = fixture["operations"] {
            for (index, operation) in operations.enumerated() {
                let op = operation["op"]?.stringValue ?? "?"
                let location = "operation \(index) (\(op))"
                let expectedError = operation["expectError"]?.stringValue
                let result: JSONValue
                do {
                    result = try perform(operation, deviceFields: deviceFields, device: device)
                } catch {
                    let message = String(describing: error)
                    if let expectedError, message.contains(expectedError) { continue }
                    throw FixtureError("\(location): \(message)")
                }
                if let expectedError {
                    throw FixtureError("\(location): expected an error containing \(expectedError), got \(result.canonicalText)")
                }
                if op != "check", let expected = operation["expect"], result != expected {
                    throw FixtureError("\(location): expected \(expected.canonicalText), got \(result.canonicalText)")
                }
            }
        }
        if case .array(let checks)? = fixture["checks"] {
            for (index, check) in checks.enumerated() {
                try runCheck(check, location: "check \(index)")
            }
        }
    }

    private func perform(_ operation: JSONValue, deviceFields: [String: JSONValue], device: AnalyticsDevice) throws -> JSONValue {
        func field(_ key: String) throws -> JSONValue {
            guard let value = operation[key] else { throw FixtureError("the operation needs \(key)") }
            return value
        }
        func text(_ key: String) throws -> String {
            guard let value = try field(key).stringValue else { throw FixtureError("\(key) must be a string") }
            return value
        }
        func integer(_ key: String) throws -> Int64 {
            guard let value = try field(key).integerValue else { throw FixtureError("\(key) must be an integer") }
            return value
        }

        switch operation["op"]?.stringValue ?? "" {
        case "check":
            try runCheck(operation, location: "inline check")
            return .string("checked")
        case "sql":
            let sql = try text("sql")
            return .number(Double(try executeInTransaction(sql)))
        case "statement":
            let name = try text("name")
            guard let statement = NamedStatement(rawValue: name) else { throw FixtureError("no statement \(name)") }
            let parameters = try Fixtures.sqlParameters(operation["parameters"])
            return .number(Double(try runInTransaction(statement, parameters)))
        case "record":
            let event = try Fixtures.analyticsEvent(try text("event"), parameters: operation["params"])
            try record(
                event, atMicroseconds: try integer("at"),
                device: try Fixtures.device(Fixtures.merged(deviceFields, operation["device"])),
                engagementTimeMsec: operation["engagementTimeMsec"]?.integerValue
            )
            return .string("recorded")
        case "bootstrap":
            _ = try bootstrap(installationID: try text("installation"), accountID: try text("account"),
                              atMicroseconds: try integer("at"), device: device)
            return .string("bootstrapped")
        case "workflowCreate":
            let creation = try createWorkflow(
                kind: try text("kind"), instanceID: try text("instance"), subjectID: operation["subject"]?.stringValue,
                incarnation: try text("incarnation"), context: operation["context"] ?? .object([:]),
                atMicroseconds: try integer("at")
            )
            switch creation {
            case .created: return .string("created")
            case .busy: return .string("busy")
            case .unknownKind: return .string("unknown_kind")
            }
        case "workflowApply":
            let instanceID = try text("instance")
            var witness: WorkflowWitness?
            if let observed = operation["witness"] {
                guard let incarnation = observed["incarnation"]?.stringValue,
                      let revision = observed["revision"]?.integerValue,
                      let state = observed["state"]?.stringValue else {
                    throw FixtureError("a witness needs incarnation, revision and state")
                }
                witness = WorkflowWitness(instanceID: instanceID, incarnation: incarnation, revision: revision, state: state)
            }
            var analytics: [AnalyticsEvent] = []
            if case .array(let entries)? = operation["analytics"] {
                for entry in entries {
                    guard let name = entry["event"]?.stringValue else { throw FixtureError("an analytics entry needs event") }
                    analytics.append(try Fixtures.analyticsEvent(name, parameters: entry["params"]))
                }
            }
            let context = operation["context"].flatMap { $0 == .null ? nil : $0 }
            let outcome = try applyWorkflow(
                kind: nil, event: try text("event"), instanceID: instanceID, witness: witness,
                commandID: try text("command"), context: context, analytics: analytics,
                atMicroseconds: try integer("at"),
                device: try Fixtures.device(Fixtures.merged(deviceFields, operation["device"]))
            )
            switch outcome {
            case .applied: return .string("applied")
            case .stale: return .string("stale")
            case .illegal: return .string("illegal")
            case .duplicate: return .string("duplicate")
            case .missing: return .string("missing")
            }
        default:
            throw FixtureError("unknown fixture operation \(operation["op"]?.canonicalText ?? "nil")")
        }
    }

    private func runCheck(_ check: JSONValue, location: String) throws {
        let result: SQLRows
        if let name = check["query"]?.stringValue {
            guard let query = NamedQuery(rawValue: name) else { throw FixtureError("\(location): no query \(name)") }
            result = try fetch(query, try Fixtures.sqlParameters(check["parameters"]))
        } else if let sql = check["sql"]?.stringValue {
            result = try rawQuery(sql)
        } else {
            throw FixtureError("\(location): a check needs query or sql")
        }
        var columns = result.columns
        var rows = result.rows
        if case .array(let selection)? = check["select"] {
            let names = selection.compactMap { $0.stringValue }
            let indices = try names.map { name -> Int in
                guard let index = columns.firstIndex(of: name) else {
                    throw FixtureError("\(location): no column \(name) in \(columns)")
                }
                return index
            }
            columns = names
            rows = rows.map { row in indices.map { row[$0] } }
        }
        guard let expected = check["expect"] else { throw FixtureError("\(location): a check needs expect") }
        if case .array(let expectedColumns)? = expected["columns"] {
            let names = expectedColumns.compactMap { $0.stringValue }
            guard names == columns else { throw FixtureError("\(location): columns \(columns) != \(names)") }
        }
        guard case .array(let expectedRows)? = expected["rows"] else {
            throw FixtureError("\(location): expect needs rows")
        }
        let same = rows.count == expectedRows.count && zip(rows, expectedRows).allSatisfy { row, expectedRow in
            guard case .array(let cells) = expectedRow, cells.count == row.count else { return false }
            return zip(row, cells).allSatisfy { Fixtures.matches($0, $1) }
        }
        guard same else {
            let source = check["query"]?.stringValue ?? "sql"
            throw FixtureError("\(location) (\(source)): rows\n    \(Fixtures.describe(rows))\n  != \(JSONValue.array(expectedRows).canonicalText)")
        }
    }
}
