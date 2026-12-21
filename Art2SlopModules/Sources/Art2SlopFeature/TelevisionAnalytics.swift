import Foundation
import LocalAnalytics
import Art2SlopModel

extension Notification.Name {
    static let televisionEventStored = Notification.Name("art2slop.televisionEventStored")
}

extension LocalAnalytics {
    /// Every art2slop event records the device's UTC offset at that
    /// moment as `utc_offset` (seconds), so Wrapped's SQL can place it in the
    /// local day and hour it happened, across travel and daylight-saving time.
    func logTelevisionEvent(
        _ event: TrackingEvent,
        at date: Date = Date(),
        timeZone: TimeZone = .current
    ) throws {
        var parameters: [String: AnalyticsParameter] = [:]
        for (key, value) in event.parameters(utcOffset: timeZone.secondsFromGMT(for: date)) {
            switch value {
            case let .string(text): parameters[key.rawValue] = .string(text)
            case let .int(number): parameters[key.rawValue] = .int(number)
            case let .double(number): parameters[key.rawValue] = .double(number)
            }
        }
        try logEvent(event.name.rawValue, parameters: parameters, occurredAt: date)
        // Search and playback write independently. Notify only after the
        // SQLite insert and let the sync drain read the authoritative rows.
        NotificationCenter.default.post(name: .televisionEventStored, object: self)
    }
}
