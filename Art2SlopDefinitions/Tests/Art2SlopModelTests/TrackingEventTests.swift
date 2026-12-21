import Testing
import Art2SlopModel

@Suite struct TrackingEventTests {
    @Test func generatedNamesMatchTheExistingLog() {
        let existingNames: Set<String> = [
            "app_launch", "play_pause", "feature_prompt_shown", "play_episode", "play_media",
            "episode_finished", "media_finished", "playback_time", "search", "select_content",
        ]
        #expect(existingNames.isSubset(of: TrackingEvent.Name.allCases.map(\.rawValue)))
        #expect(TrackingEvent.appLaunch.parameters.isEmpty)
        #expect(TrackingEvent.followShow(seriesName: "Harbor").name.rawValue == "follow_show")
        #expect(TrackingEvent.unfollowShow(seriesName: "Harbor").name.rawValue == "unfollow_show")
        #expect(TrackingEvent.followShow(seriesName: "Harbor").parameters == [.seriesName: .string("Harbor")])
        #expect(TrackingEvent.playPause.parameters(utcOffset: -3600) == [.utcOffset: .int(-3600)])
        let shown = TrackingEvent.featurePromptShown(promptID: "bluetooth_button")
        #expect(shown.parameters == [.promptID: .string("bluetooth_button")])
        #expect(TrackingEvent.Key.promptID.rawValue == "prompt_id")
    }

    @Test func recordsPlaybackAndSelectionUsingTheDictionaryValues() {
        let play = TrackingEvent.playEpisode(seriesName: "A", season: 1, episode: 2, origin: .autoplay)
        #expect(play.parameters == [
            .seriesName: .string("A"), .season: .int(1), .episode: .int(2), .origin: .string("autoplay"),
        ])
        let selection = TrackingEvent.selectContent(
            source: .upNext, contentType: .media, itemID: "Ocean", suggestionReason: .usual, position: 1, ranking: .upNext3
        )
        #expect(selection.parameters == [
            .source: .string("up_next"), .contentType: .string("media"), .itemID: .string("Ocean"),
            .suggestionReason: .string("usual"), .position: .int(1), .ranking: .string("up_next_3"),
        ])
    }

    @Test func limitsTextByCharacterAndDistinguishesZeroFromMissing() {
        let text = String(repeating: "🎧", count: 100)
        let search = TrackingEvent.search(searchTerm: text + "!", tokenCount: 0, queryTruncated: 1, resultCount: 0)
        #expect(search.parameters == [
            .searchTerm: .string(text), .source: .string("search_field"), .tokenCount: .int(0),
            .queryTruncated: .int(1), .resultCount: .int(0),
        ])
        #expect(search.parameters[.transcriptResultCount] == nil)
    }
}
