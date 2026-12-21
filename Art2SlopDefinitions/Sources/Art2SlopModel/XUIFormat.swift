import Foundation

/// The formatting that generated x-ui rules call. Written by hand: the
/// generated rules in Generated/LibraryRules.generated.swift only choose the
/// unit and style.
public enum XUIFormat {
    public enum DurationUnit: String, Sendable {
        case seconds, minutes
    }

    public enum DurationStyle: String, Sendable {
        /// "1 hr, 5 min" in English.
        case abbreviated
        /// "1h 5m".
        case narrow
        /// "1 hour, 5 minutes".
        case wide
        /// "1:05" for minutes, "1:05:00" for seconds.
        case clock
    }

    /// `amount` seconds or minutes as a duration. Minutes show hours and
    /// minutes; seconds also show seconds.
    public static func duration(_ amount: Double, unit: DurationUnit, style: DurationStyle, locale: Locale) -> String {
        let seconds = unit == .minutes ? amount * 60 : amount
        let duration = Duration.seconds(seconds)
        let units: Set<Duration.UnitsFormatStyle.Unit> = unit == .minutes ? [.hours, .minutes] : [.hours, .minutes, .seconds]
        switch style {
        case .abbreviated:
            return duration.formatted(.units(allowed: units, width: .abbreviated).locale(locale))
        case .narrow:
            return duration.formatted(.units(allowed: units, width: .narrow).locale(locale))
        case .wide:
            return duration.formatted(.units(allowed: units, width: .wide).locale(locale))
        case .clock:
            let pattern: Duration.TimeFormatStyle.Pattern = unit == .minutes ? .hourMinute : .hourMinuteSecond
            return duration.formatted(.time(pattern: pattern).locale(locale))
        }
    }
}
