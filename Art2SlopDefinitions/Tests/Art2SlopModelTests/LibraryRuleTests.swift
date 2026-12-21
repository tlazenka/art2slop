import Foundation
import Testing
import Art2SlopModel

/// The rules generated from Definitions/library.x-ui.json.
@Suite struct LibraryRuleTests {
    static let english = Locale(identifier: "en_US")

    static func episode(title: String? = nil, duration: Double? = nil) -> Episode {
        Episode(
            identity: "a\n1\n2", seriesName: "A", seasonNumber: 1, episodeNumber: 2,
            localUrl: URL(fileURLWithPath: "/Documents/A - S01E02.mp4"),
            duration: duration,
            details: title == nil ? nil : EpisodeDetails(title: title)
        )
    }

    @Test func theLengthIsTheProbedDurationOnAClock() {
        #expect(Self.episode(duration: 1312).lengthText(locale: Self.english) == "0:21:52")
        #expect(Self.episode().lengthText(locale: Self.english) == nil, "Unprobed files have no length")
    }

    @Test func theCodeNamesSeasonAndEpisode() {
        #expect(Self.episode().code == "S1:E2")
        #expect(Self.episode(title: "Moving In").code == "S1:E2", "A written title does not change the code")
    }

    @Test func abbreviatedStyleNamesHoursAndMinutes() {
        #expect(XUIFormat.duration(30, unit: .minutes, style: .abbreviated, locale: Self.english) == "30 min")
        let long = XUIFormat.duration(65, unit: .minutes, style: .abbreviated, locale: Self.english)
        #expect(long.contains("1 hr") && long.contains("5 min"), "\(long)")
    }

    @Test func clockStyleShowsSecondsForSecondsAndNotForMinutes() {
        #expect(XUIFormat.duration(754, unit: .seconds, style: .clock, locale: Self.english) == "0:12:34")
        #expect(XUIFormat.duration(65, unit: .minutes, style: .clock, locale: Self.english) == "1:05")
    }
}
