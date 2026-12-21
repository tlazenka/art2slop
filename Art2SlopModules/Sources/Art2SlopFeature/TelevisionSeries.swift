//
//  TelevisionSeries.swift
//  art2slop
//
//  Created by Francis Lazenka on 6/20/20.
//  Copyright © 2020 Ware St. All rights reserved.
//

import Foundation

struct TelevisionSeries: Sendable {
    let seriesName: String
    let currentEpisode: TelevisionEpisode?

    /// Its earliest episode's frame, saved on this device.
    var artworkUrl: URL?
}
