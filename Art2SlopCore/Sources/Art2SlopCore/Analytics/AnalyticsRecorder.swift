import Foundation

/// A GA4 event_params value: the populated string_value, int_value or double_value.
public enum AnalyticsValue: Equatable, Sendable {
    case string(String)
    case int(Int64)
    case double(Double)
}

public enum AnalyticsParamType: String, Sendable {
    case string
    case int
    case double
}

public struct AnalyticsParameterSpec: Equatable, Sendable {
    public let key: String
    public let type: AnalyticsParamType
    public let required: Bool

    public init(key: String, type: AnalyticsParamType, required: Bool) {
        self.key = key
        self.type = type
        self.required = required
    }
}

public enum AnalyticsEventOrigin: String, Sendable {
    case automatic
    case recommended
    case enhancedMeasurement = "enhanced_measurement"
    case custom
}

/// A catalog event with its declared parameters. Build one with the generated
/// constructors, such as `AnalyticsEvent.search(searchTerm:)`.
public struct AnalyticsEvent: Equatable, Sendable {
    public let name: AnalyticsEventName
    public let parameters: [String: AnalyticsValue]

    public init(name: AnalyticsEventName, parameters: [String: AnalyticsValue]) {
        self.name = name
        self.parameters = parameters
    }
}

/// GA4's device, app_info and stream fields, supplied by the app.
public struct AnalyticsDevice: Equatable, Sendable {
    public var timeZoneOffsetSeconds: Int
    public var userID: String?
    public var streamID: String
    public var platform: String
    public var appID: String
    public var appVersion: String
    public var category: String
    public var operatingSystem: String
    public var operatingSystemVersion: String
    public var language: String?

    public init(
        timeZoneOffsetSeconds: Int,
        userID: String? = nil,
        streamID: String = "ios-offline",
        platform: String = "IOS",
        appID: String,
        appVersion: String,
        category: String,
        operatingSystem: String,
        operatingSystemVersion: String,
        language: String?
    ) {
        self.timeZoneOffsetSeconds = timeZoneOffsetSeconds
        self.userID = userID
        self.streamID = streamID
        self.platform = platform
        self.appID = appID
        self.appVersion = appVersion
        self.category = category
        self.operatingSystem = operatingSystem
        self.operatingSystemVersion = operatingSystemVersion
        self.language = language
    }
}

public struct Installation: Equatable, Sendable {
    public let installationID: String
    public let accountID: String
    public let firstOpenMicroseconds: Int64
}

/// The GA4-shaped recorder. Session rules live in queries/analytics_prepare.sql;
/// this code only orders the writes, exactly as scripts/television_schema.py does.
extension TelevisionStore {
    /// Creates the offline account and installation on first open and writes
    /// first_open once. Safe to call on every launch.
    @discardableResult
    public func bootstrap(
        installationID: UUID = UUID(),
        accountID: UUID = UUID(),
        at instant: Date = Date(),
        device: AnalyticsDevice
    ) throws -> Installation {
        try bootstrap(installationID: installationID.uuidString.lowercased(), accountID: accountID.uuidString.lowercased(),
                      atMicroseconds: unixMicroseconds(instant), device: device)
    }

    func bootstrap(installationID: String, accountID: String, atMicroseconds: Int64, device: AnalyticsDevice) throws -> Installation {
        _ = try inTransaction {
            try run(.installationBootstrap, [
                "installation_id": .text(installationID), "account_id": .text(accountID), "now_us": .integer(atMicroseconds),
            ])
        }
        let rows = try fetch(.installation)
        guard !rows.rows.isEmpty else { throw TelevisionStoreError.noInstallation }
        let row = rows.row(0)
        guard let installation = row["installation_id"].string, let account = row["account_id"].string,
              let firstOpen = row["first_open_us"].int64 else {
            throw TelevisionStoreError.noInstallation
        }
        if row["has_first_open"].int64 != 1 {
            try record(AnalyticsEvent(name: .firstOpen, parameters: [:]), atMicroseconds: atMicroseconds, device: device)
        }
        return Installation(installationID: installation, accountID: account, firstOpenMicroseconds: firstOpen)
    }

    public func record(
        _ event: AnalyticsEvent,
        at instant: Date = Date(),
        device: AnalyticsDevice,
        engagementTimeMsec: Int64? = nil
    ) throws {
        try record(event, atMicroseconds: unixMicroseconds(instant), device: device, engagementTimeMsec: engagementTimeMsec)
    }

    func record(_ event: AnalyticsEvent, atMicroseconds: Int64, device: AnalyticsDevice, engagementTimeMsec: Int64? = nil) throws {
        try inTransaction {
            try recordInTransaction(event, atMicroseconds: atMicroseconds, device: device, engagementTimeMsec: engagementTimeMsec)
        }
    }

    func recordInTransaction(
        _ event: AnalyticsEvent,
        atMicroseconds: Int64,
        device: AnalyticsDevice,
        engagementTimeMsec: Int64?
    ) throws {
        let declared = Dictionary(uniqueKeysWithValues: event.name.parameters.map { ($0.key, $0) })
        for key in event.parameters.keys.sorted() where declared[key] == nil {
            throw TelevisionStoreError.analytics("\(event.name.rawValue): undeclared parameter \(key)")
        }
        for spec in event.name.parameters where spec.required && event.parameters[spec.key] == nil {
            throw TelevisionStoreError.analytics("\(event.name.rawValue): missing required parameter \(spec.key)")
        }
        var values: [(String, AnalyticsValue)] = []
        for key in event.parameters.keys.sorted() {
            guard let spec = declared[key], let value = event.parameters[key] else { continue }
            let coerced = try Self.coerce(value, to: spec.type, key: key, event: event.name)
            values.append((key, coerced))
        }
        let prepared = try fetch(.analyticsPrepare, ["event_timestamp": .integer(atMicroseconds)])
        guard !prepared.rows.isEmpty else { throw TelevisionStoreError.unexpectedResult("analytics_prepare returned nothing") }
        let decision = prepared.row(0)
        guard let timestamp = decision["event_timestamp"].int64,
              let sessionID = decision["ga_session_id"].int64,
              let sessionNumber = decision["ga_session_number"].int64 else {
            throw TelevisionStoreError.unexpectedResult("analytics_prepare returned an incomplete decision")
        }
        if decision["starts_session"].int64 == 1, event.name != .sessionStart {
            try append(.sessionStart, timestamp: timestamp, values: [], sessionID: sessionID,
                       sessionNumber: sessionNumber, device: device, engagementTimeMsec: nil)
        }
        try append(event.name, timestamp: timestamp, values: values, sessionID: sessionID,
                   sessionNumber: sessionNumber, device: device, engagementTimeMsec: engagementTimeMsec)
    }

    private func append(
        _ name: AnalyticsEventName,
        timestamp: Int64,
        values: [(String, AnalyticsValue)],
        sessionID: Int64,
        sessionNumber: Int64,
        device: AnalyticsDevice,
        engagementTimeMsec: Int64?
    ) throws {
        let eventID = UUID().uuidString.lowercased()
        let changes = try run(.analyticsAppendEvent, [
            "event_id": .text(eventID),
            "event_name": .text(name.rawValue),
            "event_timestamp": .integer(timestamp),
            "user_id": device.userID.map(SQLValue.text) ?? .null,
            "stream_id": .text(device.streamID),
            "platform": .text(device.platform),
            "app_info_id": .text(device.appID),
            "app_info_version": .text(device.appVersion),
            "device_category": .text(device.category),
            "device_operating_system": .text(device.operatingSystem),
            "device_operating_system_version": .text(device.operatingSystemVersion),
            "device_language": device.language.map(SQLValue.text) ?? .null,
            "device_time_zone_offset_seconds": .integer(Int64(device.timeZoneOffsetSeconds)),
        ])
        guard changes == 1 else { throw TelevisionStoreError.noInstallation }
        var all = values
        all.append(("ga_session_id", .int(sessionID)))
        all.append(("ga_session_number", .int(sessionNumber)))
        if let engagementTimeMsec {
            all.append(("engagement_time_msec", .int(engagementTimeMsec)))
        }
        for (key, value) in all {
            var parameters: [String: SQLValue] = [
                "event_id": .text(eventID), "key": .text(key),
                "string_value": .null, "int_value": .null, "double_value": .null,
            ]
            switch value {
            case .string(let text): parameters["string_value"] = .text(Self.truncated(text))
            case .int(let number): parameters["int_value"] = .integer(number)
            case .double(let number): parameters["double_value"] = .real(number)
            }
            try run(.analyticsAppendParam, parameters)
        }
        try run(.analyticsSnapshotUserProperties, ["event_id": .text(eventID)])
    }

    /// GA4 keeps at most 100 characters; SQLite's length() counts Unicode scalars.
    static func truncated(_ text: String) -> String {
        guard text.unicodeScalars.count > 100 else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.prefix(100)))
    }

    private static func coerce(
        _ value: AnalyticsValue,
        to type: AnalyticsParamType,
        key: String,
        event: AnalyticsEventName
    ) throws -> AnalyticsValue {
        switch (value, type) {
        case (.string, .string), (.int, .int), (.double, .double):
            return value
        case (.int(let number), .double):
            return .double(Double(number))
        default:
            throw TelevisionStoreError.analytics("\(event.rawValue): parameter \(key) must be \(type.rawValue)")
        }
    }
}
