import Foundation

/// One filename contract for the legacy library, direct imports, and the share extension.
package struct TelevisionEpisodeFileName: Sendable {
    package static let pattern = #"^(?<series>.*?)\-.*?S(?<season>\d+).*?E(?<episode>\d+)"#

    package let seriesName: String
    package let seasonNumber: Int
    package let episodeNumber: Int

    package init?(filename: String) {
        guard let regex = try? NSRegularExpression(pattern: Self.pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: filename, range: NSRange(filename.startIndex..<filename.endIndex, in: filename))
        else { return nil }

        func component(_ name: String) -> String? {
            guard let range = Range(match.range(withName: name), in: filename) else { return nil }
            return String(filename[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let series = component("series"),
              let season = component("season"), let seasonNumber = Int(season),
              let episode = component("episode"), let episodeNumber = Int(episode)
        else { return nil }

        // Preserve the existing parser and persisted episode identity exactly.
        // New intake separately rejects the legacy edge case of an empty series.
        seriesName = series.capitalized
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
    }
}
