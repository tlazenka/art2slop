import Foundation
import Art2SlopCore
import XCTest
@testable import Art2SlopFeature

final class TelevisionMetadataPersistenceTests: XCTestCase {
    /// Details come only from transcripts, through Art2SlopCore's
    /// store, which the library copies: an episode without any stays a plain
    /// local episode, and nothing is looked up to fill it in.
    @MainActor
    func testDetailsAreTheOnesWrittenFromTranscriptsAndKeepLocalOrder() async throws {
        let fixture = try ProgressPersistenceFixture()
        defer { fixture.close() }
        let known = TelevisionEpisode(
            seriesName: "New Girl", seasonNumber: 1, episodeNumber: 1,
            localUrl: URL(fileURLWithPath: "/metadata-fixtures/New Girl - S01E01.mp4"),
            timeWatched: 42.25
        )
        let other = TelevisionEpisode(
            seriesName: "Unknown Show", seasonNumber: 2, episodeNumber: 3,
            localUrl: URL(fileURLWithPath: "/metadata-fixtures/Unknown Show - S02E03.mov"),
            timeWatched: 17.5
        )
        for episode in [known, other] {
            try fixture.insert(episode, position: episode.timeWatched ?? 0)
            try await fixture.store.selectEpisode(episode)
        }
        let local = [other, known]

        let (_, before) = try await fixture.dataManager.getTelevisionEpisodeDetails(from: local)
        XCTAssertEqual(before.map(\.title), [nil, nil], "No details until a transcript is written")

        let written = [
            StoredMediaDetails(mediaID: "11111111-1111-4111-8111-000000000001", relativePath: "New Girl - S01E01.mp4",
                               title: "Moving In", abstract: "Jess moves in with three guys."),
            StoredMediaDetails(mediaID: "11111111-1111-4111-8111-000000000002", relativePath: "Unknown Show - S02E03.mov"),
        ]
        let changed = try await fixture.dataManager.applyDerivedDetails(written)
        XCTAssertTrue(changed)

        let (series, enriched) = try await fixture.dataManager.getTelevisionEpisodeDetails(from: local)
        XCTAssertEqual(enriched.map(\.id), local.map(\.id))
        XCTAssertEqual(enriched.map(\.timeWatched), [17.5, 42.25])
        XCTAssertNil(enriched[0].title, "An episode without details stays a local episode")
        XCTAssertEqual(enriched[1].title, "Moving In")
        XCTAssertEqual(enriched[1].summaryWithoutMarkup, "Jess moves in with three guys.")
        let knownSeries = try XCTUnwrap(series.first { $0.seriesName == known.seriesName })
        XCTAssertEqual(knownSeries.currentEpisode?.id, known.id)
        XCTAssertEqual(knownSeries.currentEpisode?.title, "Moving In")
        XCTAssertNil(knownSeries.artworkUrl, "Artwork comes only from probes of the user's own files")
        XCTAssertNil(local[1].title, "Details come back in a new value snapshot")

        let unchanged = try await fixture.dataManager.applyDerivedDetails(written)
        XCTAssertFalse(unchanged, "The same details again change nothing")

        let stale = try await fixture.dataManager.applyDerivedDetails([
            StoredMediaDetails(mediaID: "11111111-1111-4111-8111-000000000001", relativePath: "New Girl - S01E01.mp4"),
        ])
        XCTAssertTrue(stale)
        let (_, after) = try await fixture.dataManager.getTelevisionEpisodeDetails(from: local)
        XCTAssertNil(after[1].title, "Details that went stale in the core are dropped")
    }
}
