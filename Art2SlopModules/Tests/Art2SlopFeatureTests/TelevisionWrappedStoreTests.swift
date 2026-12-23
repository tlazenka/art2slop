import Foundation
import LocalAnalytics
import SwiftData
import Art2SlopWrapped
import Art2SlopModel
import XCTest
@testable import Art2SlopFeature

/// SQLite (the analytics log) in, SwiftData (what the Wrapped screen
/// observes) out. Both stores are in memory; time is fixed in Los Angeles.
final class TelevisionWrappedStoreTests: XCTestCase {
    @MainActor
    func testRefreshWritesTheSQLResultsToSwiftDataAndUpdatesThemInPlace() async throws {
        let fixture = try WrappedStoreFixture()
        try await fixture.log(.playEpisode(seriesName: "The Office", season: 1, episode: 1, origin: .manual),
                              at: "2026-01-02 22:00:00")
        try await fixture.log(.playbackTime(seconds: 1_200, mediaKind: .video, seriesName: "The Office", season: 1,
                                            episode: 1), at: "2026-01-02 22:20:00")
        try await fixture.log(.playMedia(mediaKind: .audio, mediaTitle: "Rain Sounds", origin: .manual),
                              at: "2025-12-30 23:00:00")

        await fixture.store.refresh()

        let periods = try fixture.periods()
        XCTAssertEqual(periods.map(\.title), ["2026", "2025", "All time"])
        XCTAssertEqual(periods[0].plays, 1)
        XCTAssertEqual(periods[0].watchedSeconds, 1_200)
        XCTAssertEqual(periods[0].lateNights, 1)
        XCTAssertEqual(periods[0].usualBedtimeMinute, 22 * 60)
        XCTAssertEqual(periods[1].filePlays, 1)
        XCTAssertEqual(periods[2].plays, 2)
        XCTAssertEqual(try fixture.rankings(in: "2026", .series).map(\.title), ["The Office"])
        let title = try XCTUnwrap(fixture.rankings(in: "2026", .title).first)
        XCTAssertEqual(title.title, "The Office")
        XCTAssertEqual(title.subtitle, "S01E01")
        XCTAssertEqual(title.kind, "video")
        XCTAssertEqual(title.seconds, 1_200)
        XCTAssertNil(fixture.store.failure)

        let identity = periods[0].persistentModelID
        try await fixture.log(.playEpisode(seriesName: "The Office", season: 1, episode: 2, origin: .manual),
                              at: "2026-01-03 21:30:00")
        await fixture.store.refresh()

        let year = try XCTUnwrap(fixture.periods().first)
        XCTAssertEqual(year.persistentModelID, identity, "A period's record is updated in place")
        XCTAssertEqual(year.plays, 2)
        XCTAssertEqual(year.longestStreakDays, 2)
        XCTAssertEqual(try fixture.rankings(in: "2026", .title).count, 2)
        XCTAssertEqual(try fixture.periods().count, 3)
    }

    @MainActor
    func testAnEmptyLogLeavesNoPeriodsAndApplyingNothingClearsTheSnapshot() async throws {
        let fixture = try WrappedStoreFixture()
        await fixture.store.refresh()
        XCTAssertTrue(try fixture.periods().isEmpty)

        try await fixture.log(.search(searchTerm: "office", tokenCount: 0), at: "2026-03-01 20:00:00")
        await fixture.store.refresh()
        XCTAssertEqual(try fixture.periods().map(\.searchCount), [1, 1])
        XCTAssertEqual(try fixture.rankings(in: "all", .search).map(\.title), ["office"])

        try fixture.store.apply([], refreshedAt: Date())
        XCTAssertTrue(try fixture.periods().isEmpty)
        XCTAssertTrue(try fixture.context.fetch(FetchDescriptor<WrappedRankingRecord>()).isEmpty)
    }

    @MainActor
    func testPlaybackLogsPlayTimeWithItsItemAndLocalOffsetThenRefreshesWrapped() async throws {
        let fixture = try WrappedStoreFixture()
        let clock = TestPlayTimeClock()
        let transport = TestPlaybackPlayer()
        let defaults = PlaybackTestDefaults()
        defer { defaults.close() }
        let library = TestEpisodePlaybackLibrary()
        let manager = AppManager(
            dataManager: DataManager(fileManager: .default, container: makeTestLibraryContainer()),
            userDefaults: defaults.userDefaults,
            transport: transport,
            progressStore: TestPlaybackProgressStore(),
            audioSession: CompletionTestAudioSession(),
            episodeLibrary: library,
            analytics: fixture.analytics,
            wrapped: fixture.store,
            playTimeClock: { clock.now }
        )
        defer {
            manager.stopPlayback()
            transport.finishPendingWork()
            library.finishPendingWork()
        }
        let file = playbackTestMediaFile(1)

        manager.startPlayback(file)
        await waitUntil { manager.playback.mediaState == .ready && manager.playback.timeControlStatus == .playing }
        clock.advance(by: .seconds(125))
        manager.stopPlayback()

        var rows: [AnalyticsRow] = []
        for _ in 0..<200 {
            await manager.flushAnalytics()
            rows = try await fixture.analytics.read("SELECT event, properties FROM analytics ORDER BY id")
            if rows.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(rows.compactMap { $0["event"].string }, ["play_media", "playback_time"])
        let start = try XCTUnwrap(rows.first?["properties"].string)
        let started = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(start.utf8)) as? [String: Any])
        XCTAssertEqual(started["origin"] as? String, "manual", "Chosen by hand, not autoplayed")
        XCTAssertGreaterThanOrEqual(manager.analyticsRevision, 2, "Each write lets the home screen read the log again")
        let properties = try XCTUnwrap(rows.last?["properties"].string)
        let time = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(properties.utf8)) as? [String: Any])
        XCTAssertEqual(time["seconds"] as? Int, 125)
        XCTAssertEqual(time["media_kind"] as? String, "video")
        XCTAssertEqual(time["media_title"] as? String, "Playback Clip 1")
        XCTAssertNotNil(time["utc_offset"] as? Int, "Every art2slop event records its UTC offset")

        // The write that logged play time also scheduled a refresh.
        await manager.flushAnalytics()
        await fixture.store.flushScheduledRefresh()
        let periods = try fixture.periods()
        XCTAssertFalse(periods.isEmpty, "Logging scheduled a Wrapped refresh")
        XCTAssertEqual(periods.last?.watchedSeconds, 125)
        XCTAssertEqual(periods.last?.filePlays, 1)
    }

    @MainActor
    func testFollowPromptWorksOfflineAndIsSuppressedOnceUsernameIsSet() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        try await analytics.logTelevisionEvent(.appLaunch)
        let defaults = PlaybackTestDefaults()
        defer { defaults.close() }
        let manager = AppManager(
            dataManager: DataManager(fileManager: .default, container: makeTestLibraryContainer()),
            userDefaults: defaults.userDefaults, transport: TestPlaybackPlayer(),
            progressStore: TestPlaybackProgressStore(), audioSession: CompletionTestAudioSession(),
            episodeLibrary: TestEpisodePlaybackLibrary(), analytics: analytics
        )
        manager.recordLaunch()
        manager.setFollowing(true, for: "First")
        manager.setFollowing(true, for: "First")
        manager.setFollowing(false, for: "First")
        manager.setFollowing(false, for: "First")
        await manager.flushAnalytics()
        XCTAssertNil(manager.featurePrompt)
        let events = try await analytics.read("SELECT event FROM analytics WHERE event IN ('follow_show', 'unfollow_show') ORDER BY id")
        XCTAssertEqual(events.compactMap { $0["event"].string }, ["follow_show", "unfollow_show"])
        manager.setFollowing(true, for: "Second")
        await manager.flushAnalytics()
        let prompt = try XCTUnwrap(manager.featurePrompt)
        XCTAssertEqual(prompt.id, "account_username")
        XCTAssertEqual(prompt.activity, "On this device · 2 launches · 2 show follows")
        XCTAssertEqual(manager.cloud.user.follows, ["Second"])
        manager.featurePromptAppeared(prompt)
        manager.cloud.saveUsername("local.viewer")
        manager.dismissFeaturePrompt()
        manager.setFollowing(true, for: "Third")
        await manager.flushAnalytics()
        XCTAssertNil(manager.featurePrompt)
        XCTAssertFalse(manager.cloud.isEnabled)
        XCTAssertEqual(manager.cloud.user.username, "local.viewer")
    }

    @MainActor
    func testRequestingSignOutAgainAfterCancelKeepsHistoryProfileAndPendingTip() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        try await analytics.logTelevisionEvent(.appLaunch)
        let defaults = PlaybackTestDefaults()
        defer { defaults.close() }
        let manager = signOutTestManager(defaults, analytics: analytics)
        manager.setFollowing(true, for: "Harbor")
        manager.setFollowing(true, for: "Orchard")
        let file = playbackTestMediaFile(1)
        manager.playHistory = [.file(file)]
        manager.recordLaunch()
        await manager.flushAnalytics()
        let pending = try XCTUnwrap(manager.featurePrompt)
        XCTAssertEqual(pending.id, "account_username")
        let profile = manager.cloud.user
        let queries = try TelevisionWrappedQueries()

        for tap in 1...2 {
            let request = await manager.requestSignOutPrompt()
            let prompt = try XCTUnwrap(request)
            XCTAssertEqual(prompt.id, "sign_out")
            let packaged = try await queries.signOutPrompt(from: analytics)
            XCTAssertEqual(prompt.triggerSQL, packaged?.triggerSQL)
            XCTAssertEqual(manager.featurePrompt, pending)
            XCTAssertEqual(manager.cloud.user, profile)
            XCTAssertEqual(manager.playHistory.map(\.id), [file.id])
            if tap == 1 {
                // The first sheet appeared and was cancelled without confirming.
                manager.signOutPromptAppeared(prompt)
            }
        }

        let rows = try await analytics.read("SELECT event FROM analytics ORDER BY id")
        XCTAssertEqual(rows.compactMap { $0["event"].string }, [
            "app_launch", "follow_show", "follow_show", "app_launch",
            "sign_out_requested", "feature_prompt_shown", "sign_out_requested",
        ])
    }

    @MainActor
    func testSignOutRequestWithoutAnalyticsLeavesConfirmationToSettings() async {
        let defaults = PlaybackTestDefaults()
        defer { defaults.close() }
        let manager = signOutTestManager(defaults, analytics: nil)
        manager.cloud.saveUsername("local.viewer")
        manager.setFollowing(true, for: "Harbor")
        let profile = manager.cloud.user
        let request = await manager.requestSignOutPrompt()
        XCTAssertNil(request)
        XCTAssertNil(manager.featurePrompt)
        XCTAssertEqual(manager.cloud.user, profile)
    }

    @MainActor
    private func signOutTestManager(_ defaults: PlaybackTestDefaults, analytics: LocalAnalytics?) -> AppManager {
        AppManager(
            dataManager: DataManager(fileManager: .default, container: makeTestLibraryContainer()),
            userDefaults: defaults.userDefaults, transport: TestPlaybackPlayer(),
            progressStore: TestPlaybackProgressStore(), audioSession: CompletionTestAudioSession(),
            episodeLibrary: TestEpisodePlaybackLibrary(), analytics: analytics
        )
    }

    @MainActor
    func testPlaybackTapsStayLoggedAndOnlyFollowsPromptForAUsernameDuringPlayback() async throws {
        let analytics = try LocalAnalytics(path: ":memory:")
        try await analytics.logTelevisionEvent(.appLaunch)
        let defaults = PlaybackTestDefaults()
        let transport = TestPlaybackPlayer()
        let manager = AppManager(
            dataManager: DataManager(fileManager: .default, container: makeTestLibraryContainer()),
            userDefaults: defaults.userDefaults,
            transport: transport,
            progressStore: TestPlaybackProgressStore(),
            audioSession: CompletionTestAudioSession(),
            episodeLibrary: TestEpisodePlaybackLibrary(),
            analytics: analytics
        )
        defer {
            manager.stopPlayback()
            transport.finishPendingWork()
            defaults.close()
        }

        manager.recordLaunch()
        manager.startPlayback(playbackTestMediaFile(1))
        await waitUntil { manager.playback.mediaState == .ready && !manager.playback.isPaused }
        let session = manager.playback.sessionID
        manager.playback.pause()
        manager.playback.play()
        for _ in 0..<3 { manager.playback.togglePlayback() }
        var events: [AnalyticsRow] = []
        for _ in 0..<200 {
            await manager.flushAnalytics()
            events = try await analytics.read("SELECT event FROM analytics ORDER BY id")
            if events.filter({ $0["event"].string == "play_pause" }).count >= 3 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(events.filter { $0["event"].string == "play_pause" }.count, 3)
        XCTAssertFalse(events.contains { $0["event"].string == "feature_prompt_shown" })
        XCTAssertNil(manager.featurePrompt)

        manager.setFollowing(true, for: "Harbor")
        manager.setFollowing(true, for: "Orchard")
        await manager.flushAnalytics()
        let prompt = try XCTUnwrap(manager.featurePrompt)
        XCTAssertEqual(prompt.activity, "On this device · 2 launches · 2 show follows")
        manager.dismissFeaturePrompt()
        XCTAssertEqual(manager.featurePrompt, prompt, "Disconnecting before presentation keeps the tip pending")
        manager.featurePromptAppeared(prompt)
        manager.featurePromptAppeared(prompt)
        manager.dismissFeaturePrompt()
        await manager.flushAnalytics()
        let shown = try await analytics.read("""
            SELECT json_extract(properties, '$.prompt_id') AS id FROM analytics WHERE event = 'feature_prompt_shown'
            """)
        XCTAssertEqual(shown.map { $0["id"].string }, ["account_username"])
        XCTAssertNil(manager.featurePrompt)
        XCTAssertTrue(manager.isPlaybackPresented)
        XCTAssertEqual(manager.playback.sessionID, session)
    }

    @MainActor
    func testAChoiceFromUpNextIsRecordedWithWhyAndWhere() async throws {
        let fixture = try WrappedStoreFixture()
        let defaults = PlaybackTestDefaults()
        defer { defaults.close() }
        let manager = AppManager(
            dataManager: DataManager(fileManager: .default, container: makeTestLibraryContainer()),
            userDefaults: defaults.userDefaults,
            transport: TestPlaybackPlayer(),
            progressStore: TestPlaybackProgressStore(),
            audioSession: CompletionTestAudioSession(),
            episodeLibrary: TestEpisodePlaybackLibrary(),
            analytics: fixture.analytics,
            wrapped: fixture.store
        )
        let suggestion = TelevisionWatchSuggestion(reason: .after, media: .file(playbackTestMediaFile(1)),
                                                   because: "Rain Sounds", becauseIsAudio: true, confidence: 0.6)

        manager.recordSuggestionChoice(suggestion, position: 1)
        await manager.flushAnalytics()

        let rows = try await fixture.analytics.read("SELECT event, properties FROM analytics ORDER BY id")
        XCTAssertEqual(rows.compactMap { $0["event"].string }, ["select_content"])
        let properties = try XCTUnwrap(rows.first?["properties"].string)
        let choice = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(properties.utf8)) as? [String: Any])
        XCTAssertEqual(choice["source"] as? String, "up_next")
        XCTAssertEqual(choice["suggestion_reason"] as? String, "after")
        XCTAssertEqual(choice["position"] as? Int, 1)
        XCTAssertEqual(choice["ranking"] as? String, "up_next_3")
        XCTAssertEqual(choice["content_type"] as? String, "media")
        XCTAssertEqual(choice["item_id"] as? String, "Playback Clip 1")
        XCTAssertNil(choice["series_name"])
    }

    func testAStoreThatCannotBeOpenedIsReplacedRatherThanMigrated() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TelevisionWrappedStoreTests-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("TelevisionWrapped.store")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not a SwiftData store".utf8).write(to: url)

        let container = try TelevisionWrappedStore.makeContainer(at: url)
        container.mainContext.insert(WrappedPeriodRecord(key: "all"))
        try container.mainContext.save()
        XCTAssertEqual(try container.mainContext.fetch(FetchDescriptor<WrappedPeriodRecord>()).map(\.key), ["all"])
    }

    func testFormatsUseLocalDatesAndCountPlaysWhenNoTimeWasMeasured() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let date = try XCTUnwrap(WrappedFormat.localDate("2026-03-10", calendar: calendar))
        let parts = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour], [2026, 3, 10, 0])
        XCTAssertNil(WrappedFormat.localDate("March 10", calendar: calendar))
        XCTAssertNil(WrappedFormat.dateRange(nil, "2026-03-10", calendar: calendar))
        XCTAssertEqual(WrappedFormat.amount(seconds: 0, plays: 1), "1 play")
        XCTAssertEqual(WrappedFormat.amount(seconds: 0, plays: 3), "3 plays")
        XCTAssertEqual(WrappedFormat.days(1), "1 day")
    }
}

@MainActor
private final class WrappedStoreFixture {
    let analytics: LocalAnalytics
    let store: TelevisionWrappedStore
    let calendar: Calendar
    var context: ModelContext { store.container.mainContext }

    init() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = Self.date("2026-03-12 12:00:00", calendar: calendar)
        let analytics = try LocalAnalytics(path: ":memory:")
        self.calendar = calendar
        self.analytics = analytics
        self.store = TelevisionWrappedStore(
            container: try TelevisionWrappedStore.makeContainer(at: nil),
            analytics: analytics,
            queries: try TelevisionWrappedQueries(),
            refreshDelay: .milliseconds(10),
            now: { now },
            calendar: { calendar }
        )
    }

    /// Logs as the app does, at a Los Angeles wall-clock time.
    func log(_ event: TrackingEvent, at local: String) async throws {
        let date = Self.date(local, calendar: calendar)
        try await analytics.logTelevisionEvent(event, at: date, timeZone: calendar.timeZone)
    }

    func periods() throws -> [WrappedPeriodRecord] {
        try context.fetch(FetchDescriptor<WrappedPeriodRecord>(sortBy: [SortDescriptor(\.sortIndex)]))
    }

    func rankings(in periodKey: String, _ category: WrappedCategory) throws -> [WrappedRankingRecord] {
        let raw = category.rawValue
        return try context.fetch(FetchDescriptor<WrappedRankingRecord>(
            predicate: #Predicate { $0.periodKey == periodKey && $0.category == raw },
            sortBy: [SortDescriptor(\.rank)]
        ))
    }

    static func date(_ local: String, calendar: Calendar) -> Date {
        let parts = local.split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
        return calendar.date(from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4], second: parts[5]
        ))!
    }
}
