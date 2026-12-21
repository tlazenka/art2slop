import Foundation
import Testing
import Art2SlopModel

@Suite struct LibraryValueTests {
    @Test func decodingFillsDefaultsAndLeavesOptionalsEmpty() throws {
        let json = #"{"identity": "new girl\n1\n2", "seriesName": "New Girl", "seasonNumber": 1, "episodeNumber": 2, "localUrl": "file:///Documents/New%20Girl%20-%20S01E02.mp4"}"#
        let episode = try LibraryJSON.decoder().decode(Episode.self, from: Data(json.utf8))
        #expect(episode.timeWatched == 0)
        #expect(episode.probeStatus == .pending, "Unprobed until AVFoundation opens the file")
        #expect(episode.duration == nil && episode.artworkUrl == nil)
        #expect(episode.details == nil)
        #expect(episode.id == "new girl\n1\n2")
        let series = try LibraryJSON.decoder().decode(Series.self, from: Data(#"{"key": "new girl", "seriesName": "New Girl"}"#.utf8))
        #expect(series.episodes.isEmpty)
        #expect(series.currentEpisode == nil)
    }

    @Test func aRequiredPropertyMustBePresent() {
        #expect(throws: DecodingError.self) {
            try LibraryJSON.decoder().decode(Series.self, from: Data(#"{"key": "new girl"}"#.utf8))
        }
    }

    @Test func aSeriesRoundTripsWithItsEpisodes() throws {
        let episode = Episode(
            identity: "a\n1\n1", seriesName: "A", seasonNumber: 1, episodeNumber: 1,
            localUrl: URL(fileURLWithPath: "/Documents/A - S01E01.mp4"), timeWatched: 12.5,
            details: EpisodeDetails(title: "Pilot", summary: "Jess moves in.")
        )
        let series = Series(key: "a", seriesName: "A", episodes: [episode], currentEpisode: episode)
        let data = try LibraryJSON.encoder().encode(series)
        #expect(try LibraryJSON.decoder().decode(Series.self, from: data) == series)
    }

    @Test func aMediaFileHasTheSchemasKindsAndAnISODate() throws {
        let json = #"{"filename": "Rain.m4a", "kind": "audio", "addedAt": "2026-12-20T10:00:00Z"}"#
        let file = try LibraryJSON.decoder().decode(MediaFile.self, from: Data(json.utf8))
        #expect(file.kind == .audio)
        #expect(file.addedAt == Date(timeIntervalSince1970: 1_797_760_800))
        #expect(file.id == "Rain.m4a")
        #expect(MediaFile.Kind.allCases.map(\.rawValue) == ["video", "audio"])
        #expect(throws: DecodingError.self) {
            try LibraryJSON.decoder().decode(MediaFile.self, from: Data(#"{"filename": "x", "kind": "hologram", "addedAt": "2026-12-20T10:00:00Z"}"#.utf8))
        }
    }
}
