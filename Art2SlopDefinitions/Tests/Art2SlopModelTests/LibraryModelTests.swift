#if canImport(SwiftData)
import Foundation
import SwiftData
import Testing
import Art2SlopModel

@Suite struct LibraryModelTests {
    /// An in-memory store; the container is returned so it outlives the test's work.
    func makeContext() throws -> (ModelContainer, ModelContext) {
        let schema = Schema(LibraryModels.all)
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        return (container, ModelContext(container))
    }

    @Test func aSeriesValueListsItsEpisodesInSeasonAndEpisodeOrder() throws {
        let (container, context) = try makeContext()
        defer { _ = container }
        let series = LibrarySeries(key: "a", seriesName: "A")
        context.insert(series)
        for (season, number) in [(2, 1), (1, 2), (1, 1)] {
            let episode = LibraryEpisode(
                identity: "a\n\(season)\n\(number)", seriesName: "A", seasonNumber: season, episodeNumber: number,
                localUrl: URL(fileURLWithPath: "/Documents/A - S0\(season)E0\(number).mp4")
            )
            context.insert(episode)
            episode.series = series
        }
        try context.save()

        #expect(series.episodes.count == 3, "Setting an episode's series adds it to the inverse")
        let value = series.value
        #expect(value.episodes.map { [$0.seasonNumber, $0.episodeNumber] } == [[1, 1], [1, 2], [2, 1]])
        #expect(value.currentEpisode == nil)
    }

    @Test func detailsAreCopiedAndDeletedWithTheirEpisode() throws {
        let (container, context) = try makeContext()
        defer { _ = container }
        let episode = LibraryEpisode(
            identity: "a\n1\n1", seriesName: "A", seasonNumber: 1, episodeNumber: 1,
            localUrl: URL(fileURLWithPath: "/Documents/A - S01E01.mp4"), timeWatched: 30
        )
        let details = LibraryEpisodeDetails(EpisodeDetails(title: "Pilot", summary: "Jess moves in."))
        context.insert(episode)
        context.insert(details)
        episode.details = details
        try context.save()
        #expect(episode.value.details == EpisodeDetails(title: "Pilot", summary: "Jess moves in."))
        #expect(episode.value.timeWatched == 30)

        context.delete(episode)
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<LibraryEpisodeDetails>()) == 0)
    }

    @Test func aModelCopiesAValueAndUpdatesAllButItsKey() {
        let file = MediaFile(filename: "Rain.m4a", kind: .audio, addedAt: Date(timeIntervalSince1970: 0), timeWatched: 5)
        let model = LibraryMediaFile(file)
        #expect(model.kind == "audio")
        #expect(model.value == file)

        var changed = file
        changed.filename = "Other.m4a"
        changed.timeWatched = 9
        model.update(from: changed)
        #expect(model.filename == "Rain.m4a")
        #expect(model.timeWatched == 9)
    }

    @Test func anUnknownStoredKindReadsAsTheFirstCase() {
        let model = LibraryMediaFile(filename: "x", kind: "hologram", addedAt: Date(timeIntervalSince1970: 0))
        #expect(model.value.kind == .video)
    }
}
#endif
