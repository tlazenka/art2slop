import Foundation
import Testing
@testable import Art2SlopCore

@Suite struct JSONValueTests {
    @Test func canonicalTextMatchesPythonJSONDumps() throws {
        let value = try JSONValue.parse(#"{"b": 1, "a": [true, null, "x\n\u0001é"], "c": 0.5, "d": -3}"#)
        #expect(value.canonicalText == #"{"a":[true,null,"x\n\u0001é"],"b":1,"c":0.5,"d":-3}"#)
    }

    @Test func pointersReadAndWriteMembers() throws {
        let value = try JSONValue.parse(#"{"stop": {"afterItems": 3}}"#)
        #expect(value.value(at: "/stop/afterItems") == .number(3))
        let cleared = value.setting(nil, at: "/stop/afterItems")
        #expect(cleared.canonicalText == #"{"stop":{}}"#)
        let set = cleared.setting(.number(30), at: "/stop/afterMinutes")
        #expect(set.value(at: "/stop/afterMinutes")?.integerValue == 30)
    }

    @Test func documentsRoundTripThroughCodable() throws {
        let bundle = try SchemaBundle.module()
        let defaults = try bundle.json("defaults/playlist-rules.json")
        let rules = try defaults.decode(PlaylistRules.self)
        #expect(try JSONValue(encoding: rules) == defaults)
    }
}

@Suite struct SearchQueryTests {
    @Test func tokensBecomeQuotedPrefixTerms() {
        let query = SearchQuery("Rain  SOU")
        #expect(query.ftsExpression == #""rain"* "sou"*"#)
        #expect(query.likePrefix == "rain  sou%")
    }

    @Test func syntaxNeverReachesFTSOrLike() {
        let query = SearchQuery(#"100%_x\ "or"*"#)
        #expect(query.ftsExpression == #""100"* "x"* "or"*"#)
        #expect(query.likePrefix == #"100\%\_x\\ "or"*%"#)
        #expect(SearchQuery("  !! ").ftsExpression == nil)
    }
}

@Suite struct SleepStopPolicyTests {
    let utc = TimeZone(identifier: "UTC")!
    let start = Date(timeIntervalSince1970: 1_796_250_000) // 2026-12-02 22:20:00 UTC

    func defaultRules() throws -> PlaylistRules {
        try SchemaBundle.module().json("defaults/playlist-rules.json").decode(PlaylistRules.self)
    }

    @Test func defaultRulesStopAfterThreeVideos() throws {
        let rules = try defaultRules()
        let second = SleepSessionProgress(itemsStarted: 2, limitsStartedAt: start)
        let third = SleepSessionProgress(itemsStarted: 3, limitsStartedAt: start)
        #expect(SleepStopPolicy.shouldStartNextItem(rules: rules, progress: second, now: start, timeZone: utc, queueExhausted: false))
        #expect(!SleepStopPolicy.shouldStartNextItem(rules: rules, progress: third, now: start, timeZone: utc, queueExhausted: false))
        let extended = third.extended(at: start.addingTimeInterval(60))
        #expect(extended.itemsStarted == 1)
        #expect(SleepStopPolicy.shouldStartNextItem(rules: rules, progress: extended, now: start, timeZone: utc, queueExhausted: false))
    }

    @Test func repeatDecidesTheEndOfTheQueue() throws {
        var rules = try defaultRules()
        let progress = SleepSessionProgress(itemsStarted: 1, limitsStartedAt: start)
        #expect(SleepStopPolicy.shouldStartNextItem(rules: rules, progress: progress, now: start, timeZone: utc, queueExhausted: true))
        rules.`repeat` = .off
        #expect(!SleepStopPolicy.shouldStartNextItem(rules: rules, progress: progress, now: start, timeZone: utc, queueExhausted: true))
    }

    @Test func timersFadeStopOrFinishTheCurrentVideo() throws {
        var rules = try defaultRules()
        rules.stop.afterItems = nil
        rules.stop.afterMinutes = 30
        let progress = SleepSessionProgress(itemsStarted: 1, limitsStartedAt: start)
        let early = start.addingTimeInterval(29 * 60)
        let late = start.addingTimeInterval(30 * 60)
        #expect(SleepStopPolicy.timeLimitDecision(rules: rules, progress: progress, now: early, timeZone: utc) == .keepPlaying)
        #expect(SleepStopPolicy.timeLimitDecision(rules: rules, progress: progress, now: late, timeZone: utc) == .stopNow)
        rules.fade.enabled = true
        #expect(SleepStopPolicy.timeLimitDecision(rules: rules, progress: progress, now: late, timeZone: utc) == .fadeOut(seconds: 60))
        rules.stop.finishCurrentItem = true
        #expect(SleepStopPolicy.timeLimitDecision(rules: rules, progress: progress, now: late, timeZone: utc) == .finishCurrentItem)
        #expect(!SleepStopPolicy.shouldStartNextItem(rules: rules, progress: progress, now: late, timeZone: utc, queueExhausted: false))
    }

    @Test func clockLimitIsTheNextOccurrenceAfterTheLimitsStart() throws {
        var rules = try defaultRules()
        rules.stop.atLocalTime = TimeOfDay(hour: 23, minute: 30)
        let beforeClock = SleepSessionProgress(itemsStarted: 1, limitsStartedAt: start)
        #expect(SleepStopPolicy.nextDeadline(rules: rules, progress: beforeClock, timeZone: utc)
            == Date(timeIntervalSince1970: 1_796_254_200)) // 2026-12-02 23:30 UTC
        let afterClock = SleepSessionProgress(itemsStarted: 1, limitsStartedAt: Date(timeIntervalSince1970: 1_796_255_100))
        #expect(SleepStopPolicy.nextDeadline(rules: rules, progress: afterClock, timeZone: utc)
            == Date(timeIntervalSince1970: 1_796_340_600)) // 2026-12-03 23:30 UTC
    }
}

@Suite struct FormDescriptorTests {
    func registry() throws -> SchemaRegistry {
        try SchemaRegistry(bundle: try SchemaBundle.module())
    }

    @Test func sleepRulesFormComesFromXUI() throws {
        let form = try FormDescriptor(schemaID: PlaylistRules.schemaID, registry: try registry())
        #expect(form.title == "Sleep Rules")
        #expect(form.presentation == .sheet)
        #expect(form.sections.map(\.id) == ["order", "stop", "fade", "display"])
        let order = try #require(form.sections.first?.fields.first)
        #expect(order.control == .picker)
        #expect(order.options.map(\.value) == PlaylistRules.Order.Mode.allCases.map(\.rawValue))
        #expect(order.options.first?.label == "In order")
        let afterItems = try #require(form.sections[1].fields.first)
        #expect(afterItems.pointer == "/stop/afterItems")
        #expect(afterItems.control == .stepper)
        #expect(afterItems.isRequired == false)
        #expect(afterItems.emptyLabel == "No limit")
        #expect(afterItems.minimum == 1 && afterItems.maximum == 50)
        let fadeLength = try #require(form.sections[2].fields.last)
        let document = try SchemaBundle.module().json("defaults/playlist-rules.json")
        #expect(!fadeLength.isVisible(in: document))
        #expect(fadeLength.isVisible(in: document.setting(.bool(true), at: "/fade/enabled")))
    }

    @Test func bedtimePlaylistIsOptionalAndConditional() throws {
        let form = try FormDescriptor(schemaID: BedtimeSchedule.schemaID, registry: try registry())
        let playlist = try #require(form.sections.flatMap(\.fields).first { $0.pointer == "/playlistId" })
        #expect(playlist.control == .playlist)
        #expect(playlist.emptyLabel == "None")
        #expect(!playlist.isRequired)
        #expect(playlist.isVisible(in: .object(["action": .string("start_playlist")])))
        #expect(!playlist.isVisible(in: .object(["action": .string("remind_only")])))
    }
}

@Suite struct StoreTests {
    let device = AnalyticsDevice(
        timeZoneOffsetSeconds: 0, appID: "com.muttniks.art2slop", appVersion: "1.0", category: "mobile",
        operatingSystem: "iOS", operatingSystemVersion: "26.0", language: "en-us"
    )
    let now = Date(timeIntervalSince1970: 1_796_252_400)

    @Test func bootstrapWritesFirstOpenOnce() async throws {
        let store = try TelevisionStore()
        let first = try await store.bootstrap(at: now, device: device)
        let second = try await store.bootstrap(at: now.addingTimeInterval(60), device: device)
        #expect(first == second)
        let opens = try await store.rawQuery("SELECT count(*) AS opens FROM ga_event WHERE event_name = 'first_open'")
        #expect(opens.values("opens").first?.int64 == 1)
        try await store.record(.search(searchTerm: "rain"), at: now.addingTimeInterval(120), device: device)
        #expect(try await store.lastAction() == .search)
    }

    @Test func settingsAreValidatedBeforeTheyAreSaved() async throws {
        let store = try TelevisionStore()
        var preferences = try await store.settings(NotificationPreferences.self)
        preferences.maxPerDay = 1
        try await store.saveSettings(preferences, at: now)
        #expect(try await store.settings(NotificationPreferences.self) == preferences)
        var invalid = preferences
        invalid.maxPerDay = 9
        let rejected = invalid
        let instant = now
        await #expect(throws: TelevisionStoreError.self) {
            try await store.saveSettings(rejected, at: instant)
        }
        #expect(try await store.settings(NotificationPreferences.self).maxPerDay == 1)
    }

    @Test func typedWorkflowWritesItsDeclaredEvents() async throws {
        let store = try TelevisionStore()
        try await store.bootstrap(at: now, device: device)
        let playlistID = "11111111-1111-4111-8111-000000000001"
        let creation = try await store.createWorkflow(SleepSessionWorkflow.self, subjectID: playlistID, at: now)
        guard case .created(let witness) = creation else {
            Issue.record("expected a new sleep session, got \(creation)")
            return
        }
        #expect(witness.state == SleepSessionWorkflow.initialState.rawValue)
        let (instant, analyticsDevice) = (now, device)
        await #expect(throws: TelevisionStoreError.self) {
            _ = try await store.applyWorkflow(SleepSessionWorkflow.self, .start, instanceID: witness.instanceID,
                                              witness: witness, at: instant, device: analyticsDevice)
        }
        let start = AnalyticsEvent.sleepSessionStart(
            sleepSessionID: witness.instanceID, playlistID: playlistID, orderMode: "in_order", startTrigger: "manual")
        let outcome = try await store.applyWorkflow(SleepSessionWorkflow.self, .start, instanceID: witness.instanceID,
                                                    witness: witness, analytics: [start], at: now, device: device)
        #expect(outcome == .applied(WorkflowWitness(instanceID: witness.instanceID, incarnation: witness.incarnation,
                                                     revision: 1, state: SleepSessionWorkflow.State.starting.rawValue)))
        let stale = try await store.applyWorkflow(SleepSessionWorkflow.self, .cancel, instanceID: witness.instanceID,
                                                  witness: witness, at: now, device: device)
        guard case .stale = stale else {
            Issue.record("expected a stale witness, got \(stale)")
            return
        }
        let snapshot = try await store.workflow(SleepSessionWorkflow.self, instanceID: witness.instanceID)
        #expect(snapshot?.state == .starting)
        #expect(snapshot?.revision == 1)
    }

    @Test func selectionQueueFollowsTheRules() async throws {
        let store = try TelevisionStore()
        let ids = ["55555555-5555-4555-8555-000000000001", "55555555-5555-4555-8555-000000000002",
                   "55555555-5555-4555-8555-000000000003"]
        for (index, id) in ids.enumerated() {
            try await store.runInTransaction(.mediaUpsert, [
                "media_id": .text(id), "relative_path": .text("Video \(index).mp4"), "title": .text("Video \(index)"),
                "series_name": .null, "season_number": .null, "episode_number": .null, "episode_key": .null,
                "file_size_bytes": .integer(1_000), "content_modified_us": .integer(1), "now_us": .integer(unixMicroseconds(now)),
            ])
            try await store.runInTransaction(.mediaRecordProbe, [
                "media_id": .text(id), "probe_status": .text("playable"), "duration_ms": .integer(60_000),
                "has_video": .integer(1), "has_audio": .integer(1),
            ])
        }
        let rules = try await store.defaultDocument(PlaylistRules.self)
        let reversed = Array(ids.reversed())
        let queueID = try await store.replaceQueue(mediaIDs: reversed, rules: rules, at: now)
        let queue = try await store.playlistQueue(playlistID: queueID, mode: .inOrder, seed: 1)
        #expect(queue.map(\.mediaID) == reversed)
        let reused = try await store.replaceQueue(mediaIDs: ids, rules: rules, at: now)
        #expect(reused == queueID)
        #expect(try await store.playlistRules(playlistID: queueID) == rules)
        let shuffled = try await store.playlistQueue(playlistID: queueID, mode: .shuffle, seed: 987_654_321)
        #expect(Set(shuffled.map(\.mediaID)) == Set(ids))
    }
}

@Suite struct MediaContentTests {
    let now = Date(timeIntervalSince1970: 1_796_252_400)

    func record(_ path: String, probe: MediaRecord.Probe, size: Int64 = 1_000) -> MediaRecord {
        MediaRecord(relativePath: path, title: (path as NSString).deletingPathExtension, fileSizeBytes: size,
                    contentModified: now.addingTimeInterval(-86_400), probe: probe)
    }

    @Test func aScanMirrorsTheLibraryAndQueuesWhatCanBeTranscribed() async throws {
        let store = try TelevisionStore()
        let episode = MediaRecord(
            relativePath: "Show - S01E02.mp4", title: "Show - S01E02",
            episode: .init(seriesName: "Show", seasonNumber: 1, episodeNumber: 2, key: "show\n1\n2"),
            fileSizeBytes: 2_000, contentModified: now, probe: .playable(durationMilliseconds: 1_290_000, hasVideo: true, hasAudio: nil)
        )
        try await store.reconcileLibrary([
            record("Rain.m4a", probe: .playable(durationMilliseconds: 60_000, hasVideo: false, hasAudio: true)),
            record("Silent.mov", probe: .playable(durationMilliseconds: 30_000, hasVideo: true, hasAudio: false)),
            record("New.mov", probe: .pending),
            episode,
        ], at: now)
        let pending = try await store.pendingTranscriptions()
        #expect(pending.map(\.relativePath) == ["Rain.m4a", "Show - S01E02.mp4"])
        #expect(pending.allSatisfy { $0.instanceID == nil && $0.state == nil })
        #expect(try await store.transcriptionProgress() == TranscriptionProgress(waiting: 2, skipped: 1))

        // The next scan no longer finds the rain sounds: they are not queued.
        try await store.reconcileLibrary([episode], at: now.addingTimeInterval(60))
        #expect(try await store.pendingTranscriptions().map(\.relativePath) == ["Show - S01E02.mp4"])
    }

    @Test func aSavedTranscriptDropsBlankSegmentsAndLeavesTheQueue() async throws {
        let store = try TelevisionStore()
        try await store.reconcileLibrary([
            record("Rain.m4a", probe: .playable(durationMilliseconds: 60_000, hasVideo: false, hasAudio: true)),
        ], at: now)
        let mediaID = try #require(try await store.mediaID(at: "Rain.m4a"))
        let words = try await store.saveTranscript(mediaID: mediaID, locale: "en-US", engine: .speechAnalyzer, segments: [
            TranscriptSegment(startMilliseconds: 0, endMilliseconds: 2_000, text: " Rain on the roof. "),
            TranscriptSegment(startMilliseconds: 2_000, endMilliseconds: 2_500, text: "  "),
            TranscriptSegment(startMilliseconds: 2_500, endMilliseconds: 4_000, text: "Thunder far off."),
        ], at: now)
        #expect(words == 7)
        #expect(try await store.pendingTranscriptions().isEmpty)
        #expect(try await store.transcriptionProgress() == TranscriptionProgress(transcribed: 1))
        let segments = try await store.rawQuery(
            "SELECT text FROM transcript_segment WHERE media_id = '\(mediaID)' ORDER BY ordinal")
        #expect(segments.values("text").compactMap(\.string) == ["Rain on the roof.", "Thunder far off."])
    }

    @Test func detailsReplaceEarlierOnesAndKeepEachKeywordOnce() async throws {
        let store = try TelevisionStore()
        try await store.reconcileLibrary([
            record("Rain.m4a", probe: .playable(durationMilliseconds: 60_000, hasVideo: false, hasAudio: true)),
        ], at: now)
        let mediaID = try #require(try await store.mediaID(at: "Rain.m4a"))
        try await store.saveTranscript(mediaID: mediaID, locale: "en-US", engine: .speechAnalyzer, segments: [
            TranscriptSegment(startMilliseconds: 0, endMilliseconds: 2_000, text: "Rain on a tin roof."),
        ], at: now)
        #expect(try await store.transcriptSegments(mediaID: mediaID).map(\.text) == ["Rain on a tin roof."])

        try await store.saveDetails(mediaID: mediaID, model: .foundationModels, details: MediaDetails(
            title: "  A Tin Roof in the Rain ", abstract: "Rain falls on a tin roof.", funFact: " ",
            keywords: [
                MediaKeyword(keyword: "Roof", kind: .topic, weight: 1),
                MediaKeyword(keyword: "roof", kind: .topic, weight: 0.5),
                MediaKeyword(keyword: "Tin", kind: .topic, weight: 0),
            ]
        ), at: now)
        let stored = try #require(try await store.storedDetails().first)
        #expect(stored.title == "A Tin Roof in the Rain")
        #expect(stored.abstract == "Rain falls on a tin roof.")
        #expect(stored.funFact == nil, "A blank part is left out")
        #expect(stored.keywords == ["Roof", "Tin"])

        try await store.saveDetails(mediaID: mediaID, model: .extractive, details: MediaDetails(abstract: "Rain."), at: now)
        let replaced = try #require(try await store.storedDetails().first)
        #expect(replaced.title == nil && replaced.keywords.isEmpty && replaced.abstract == "Rain.")
    }

    @Test func aSearchFindsTheLineAndWhenItIsSaid() async throws {
        let store = try TelevisionStore()
        try await store.reconcileLibrary([
            record("Rain.m4a", probe: .playable(durationMilliseconds: 120_000, hasVideo: false, hasAudio: true)),
        ], at: now)
        let mediaID = try #require(try await store.mediaID(at: "Rain.m4a"))
        try await store.saveTranscript(mediaID: mediaID, locale: "en-US", engine: .speechAnalyzer, segments: [
            TranscriptSegment(startMilliseconds: 0, endMilliseconds: 2_000, text: "Rain on a tin roof."),
            TranscriptSegment(startMilliseconds: 61_000, endMilliseconds: 64_000, text: "Thunder rolls over the café."),
        ], at: now)

        let matches = try await store.transcriptMatches(SearchQuery("CAFE thun"))
        #expect(matches.map(\.line) == ["Thunder rolls over the café."])
        #expect(matches.first?.startMilliseconds == 61_000)
        #expect(matches.first?.title == "Rain")
        #expect(matches.first?.precedingLines == ["Rain on a tin roof."])
        #expect(matches.first?.followingLines == [])
        #expect(try await store.transcriptMatches(SearchQuery("tin thunder")).isEmpty, "Every term in one line")
        #expect(try await store.transcriptMatches(SearchQuery(" ?! ")).isEmpty)

        #expect(try await store.transcriptWords(completing: SearchQuery("rain THUN")) == ["thunder"])
        #expect(try await store.transcriptWords(completing: SearchQuery("CAF")) == ["cafe"], "As the index folds it")
        #expect(try await store.transcriptWords(completing: SearchQuery("thunder")).isEmpty, "Not the word as typed")
        #expect(try await store.transcriptWords(completing: SearchQuery("t")).isEmpty, "Two letters at least")
        #expect(try await store.transcriptWords(completing: SearchQuery("thun ")).isEmpty, "No word being typed")
    }

    @Test func captionsUseOnlyTheSelectedVideosCompletedTranscript() async throws {
        let store = try TelevisionStore()
        let playable = MediaRecord.Probe.playable(durationMilliseconds: 60_000, hasVideo: true, hasAudio: true)
        let movie = record("A.mp4", probe: playable)
        let other = record("B.mp4", probe: playable)
        try await store.reconcileLibrary([movie, other], at: now)
        let id = try #require(try await store.mediaID(at: movie.relativePath))
        #expect(try await store.captionPassage(at: movie.relativePath, milliseconds: 0) == nil)
        let segments = ["First", "One", "Two", "Echo", "Echo", "Five", "Last"].enumerated().map { index, text in
            let start = Int64(index + 1) * 1_000
            return TranscriptSegment(startMilliseconds: start, endMilliseconds: start + 500, text: text)
        }
        try await store.saveTranscript(mediaID: id, locale: "en-US", engine: .speechAnalyzer, segments: segments, at: now)
        let hit = try #require(try await store.captionPassage(at: movie.relativePath, milliseconds: 4_200))
        #expect(hit.line == "Echo")
        #expect(hit.precedingLines == ["One", "Two"])
        #expect(hit.followingLines == ["Echo", "Five"])
        #expect(try await store.captionPassage(at: movie.relativePath, milliseconds: 0)?.line == "First")
        #expect(try await store.captionPassage(at: movie.relativePath, milliseconds: 1_750)?.line == "First")
        #expect(try await store.captionPassage(at: movie.relativePath, milliseconds: 1_751)?.line == "One")
        #expect(try await store.captionPassage(at: movie.relativePath, milliseconds: 59_000)?.line == "Last")
        #expect(try await store.captionPassage(at: movie.relativePath, milliseconds: -1) == nil)
        #expect(try await store.captionPassage(at: other.relativePath, milliseconds: 4_200) == nil)
        try await store.reconcileLibrary([other], at: now.addingTimeInterval(1))
        #expect(try await store.captionPassage(at: movie.relativePath, milliseconds: 4_200) == nil)
    }

    @Test func transcriptContextFollowsTheWinningOrdinalWithinEachFile() async throws {
        let store = try TelevisionStore()
        let playable = MediaRecord.Probe.playable(durationMilliseconds: 60_000, hasVideo: true, hasAudio: true)
        try await store.reconcileLibrary([record("A.mp4", probe: playable), record("B.mp4", probe: playable)], at: now)
        func transcribe(_ path: String, _ lines: [String]) async throws {
            let id = try #require(try await store.mediaID(at: path))
            let segments = lines.enumerated().map { index, text in
                let start = Int64(index) * 1_000
                return TranscriptSegment(startMilliseconds: start, endMilliseconds: start + 900, text: text)
            }
            try await store.saveTranscript(mediaID: id, locale: "en-US", engine: .speechAnalyzer, segments: segments, at: now)
        }
        try await transcribe("A.mp4", ["Outside", "Ready?", "Set!", "Echo!", "Echo!", "Again.", "Outside"])
        try await transcribe("B.mp4", ["Echo!", "Other recording."])

        let matches = try await store.transcriptMatches(SearchQuery("echo"))
        #expect(matches.map(\.relativePath) == ["A.mp4", "B.mp4"])
        let a = try #require(matches.first)
        #expect(a.matchingLines == 2)
        #expect(a.startMilliseconds == 3_000)
        #expect(a.precedingLines == ["Ready?", "Set!"])
        #expect(a.followingLines == ["Echo!", "Again."])
        let b = try #require(matches.last)
        #expect(b.precedingLines.isEmpty)
        #expect(b.followingLines == ["Other recording."])
        #expect(try await store.transcriptMatches(SearchQuery("echo"), limit: 1) == [a])
    }

    @Test func itemsSharingTranscriptTopicsAreNeighbours() async throws {
        let store = try TelevisionStore()
        let playable = MediaRecord.Probe.playable(durationMilliseconds: 600_000, hasVideo: true, hasAudio: true)
        try await store.reconcileLibrary([
            MediaRecord(relativePath: "30 Rock - S01E01.mp4", title: "30 Rock - S01E01",
                        episode: .init(seriesName: "30 Rock", seasonNumber: 1, episodeNumber: 1, key: "30 rock\n1\n1"),
                        fileSizeBytes: 1_000, contentModified: now, probe: playable),
            record("Studio Sixty.mp4", probe: playable),
            record("Harbor Tour.mp4", probe: playable),
        ], at: now)
        func words(_ path: String, _ words: [String]) async throws {
            let mediaID = try #require(try await store.mediaID(at: path))
            try await store.saveDetails(mediaID: mediaID, model: .extractive, details: MediaDetails(
                keywords: words.map { MediaKeyword(keyword: $0, kind: .topic, weight: 1) }
            ), at: now)
        }
        try await words("30 Rock - S01E01.mp4", ["studio", "sketch", "liz"])
        try await words("Studio Sixty.mp4", ["Studio", "sketch", "writers"])
        try await words("Harbor Tour.mp4", ["harbor", "boats", "liz"])

        let neighbours = try await store.topicNeighbors(of: [TopicItem(kind: .series, name: "30 Rock")])

        #expect(neighbours.map(\.item) == [TopicItem(kind: .file, name: "Studio Sixty")])
        #expect(neighbours.first?.shared == 2)
        #expect(neighbours.first?.words == ["sketch", "studio"], "Equal weights: alphabetical")
        #expect(try await store.topicNeighbors(of: []).isEmpty)
    }

    @Test func theWordBeingTypedIsFoldedAsTheIndexFoldsIt() {
        #expect(SearchQuery("Rain Café").wordPrefix == "cafe")
        #expect(SearchQuery("rain caf\u{E9}s").wordPrefix == "cafes")
        #expect(SearchQuery("rain ").wordPrefix == nil)
        #expect(SearchQuery("?!").wordPrefix == nil)
    }
}
