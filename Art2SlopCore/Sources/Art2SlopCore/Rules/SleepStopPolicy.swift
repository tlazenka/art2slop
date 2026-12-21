import Foundation

/// Where a sleep session stands with respect to its limits. Both values
/// restart when the listener interacts and the rules extend on interaction.
public struct SleepSessionProgress: Equatable, Sendable, Codable {
    /// Videos started since the limits last restarted, counting the current one.
    public var itemsStarted: Int
    /// The session start, or the last interaction that restarted the limits.
    public var limitsStartedAt: Date

    public init(itemsStarted: Int, limitsStartedAt: Date) {
        self.itemsStarted = itemsStarted
        self.limitsStartedAt = limitsStartedAt
    }

    /// The listener is awake: the current video becomes the first of a new count.
    public func extended(at instant: Date) -> SleepSessionProgress {
        SleepSessionProgress(itemsStarted: min(itemsStarted, 1), limitsStartedAt: instant)
    }
}

public enum SleepStopDecision: Equatable, Sendable {
    case keepPlaying
    /// Apply sleep_timer and ramp the volume down over this many seconds.
    case fadeOut(seconds: Int)
    /// Apply sleep_timer and stop without a fade.
    case stopNow
    /// A time limit was reached; let the current video end, then stop.
    case finishCurrentItem
}

/// The playlist-rules semantics. The schema describes each member; these
/// functions are its only interpretation, shared by the playback adapter and
/// the tests.
public enum SleepStopPolicy {
    /// At an item boundary (the sleep_session advancing state): may another video start?
    /// false means applying rules_exhausted.
    public static func shouldStartNextItem(
        rules: PlaylistRules,
        progress: SleepSessionProgress,
        now: Date,
        timeZone: TimeZone,
        queueExhausted: Bool
    ) -> Bool {
        if queueExhausted && rules.`repeat` == .off { return false }
        if let limit = rules.stop.afterItems, progress.itemsStarted >= limit { return false }
        if let deadline = nextDeadline(rules: rules, progress: progress, timeZone: timeZone), now >= deadline {
            return false
        }
        return true
    }

    /// While a video plays: has a time or clock limit been reached?
    public static func timeLimitDecision(
        rules: PlaylistRules,
        progress: SleepSessionProgress,
        now: Date,
        timeZone: TimeZone
    ) -> SleepStopDecision {
        guard let deadline = nextDeadline(rules: rules, progress: progress, timeZone: timeZone), now >= deadline else {
            return .keepPlaying
        }
        if rules.stop.finishCurrentItem { return .finishCurrentItem }
        return rules.fade.enabled ? .fadeOut(seconds: rules.fade.durationSeconds) : .stopNow
    }

    /// The earliest time or clock limit, for scheduling a timer; nil without one.
    /// The clock limit is its next occurrence after the limits started, so an
    /// interaction after 23:30 moves a "Stop at 23:30" limit to the next day.
    public static func nextDeadline(rules: PlaylistRules, progress: SleepSessionProgress, timeZone: TimeZone) -> Date? {
        var deadlines: [Date] = []
        if let minutes = rules.stop.afterMinutes {
            deadlines.append(progress.limitsStartedAt.addingTimeInterval(TimeInterval(minutes * 60)))
        }
        if let clock = rules.stop.atLocalTime {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            var components = DateComponents()
            components.hour = clock.hour
            components.minute = clock.minute
            components.second = 0
            if let next = calendar.nextDate(
                after: progress.limitsStartedAt, matching: components, matchingPolicy: .nextTime
            ) {
                deadlines.append(next)
            }
        }
        return deadlines.min()
    }
}
