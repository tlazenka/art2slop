import Art2SlopSharing
//
//  TelevisionEpisode.swift
//  art2slop
//
//  Created by Francis Lazenka on 6/20/20.
//  Copyright © 2020 Ware St. All rights reserved.
//

import Foundation

struct TelevisionEpisode: Sendable {
    let seriesName: String
    let seasonNumber: Int
    let episodeNumber: Int
    let localUrl: URL
    var timeWatched: TimeInterval?

    var summary: String? {
        didSet {
            summaryWithoutMarkup = summary?.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression, range: nil)
        }
    }

    var summaryWithoutMarkup: String?

    var title: String?
    /// What AVFoundation found in the file, from the library.
    var probe = TelevisionMediaProbe()

    let fileNamePattern = TelevisionEpisodeFileName.pattern

    var titleShort: String {
        "S\(seasonNumber):E\(episodeNumber)"
    }

    var titleMedium: String {
        "\(seriesName) \(titleShort)"
    }
}

extension TelevisionEpisode {

    init?(at url: URL) {
        guard let name = TelevisionEpisodeFileName(filename: url.lastPathComponent) else { return nil }
        self.localUrl = url
        self.seriesName = name.seriesName
        self.episodeNumber = name.episodeNumber
        self.seasonNumber = name.seasonNumber
    }
}

extension TelevisionEpisode: Identifiable {
    var id: URL { localUrl }
}
