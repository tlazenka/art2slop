//
//  FileManager+Utility.swift
//  art2slop
//
//  Created by Francis Lazenka on 6/6/20.
//  Copyright © 2020 Ware St. All rights reserved.
//

import Foundation
import Art2SlopSharing
import UniformTypeIdentifiers

extension FileManager {

    var documentDirectoryUrl: URL? {
        urls(for: .documentDirectory, in: .userDomainMask).first
    }

    func allVideos(at url: URL) -> [URL]? {
        regularFiles(at: url) { Self.isMovieFilename($0) }
    }

    /// Every top-level video and audio file, including the episodes.
    func allMediaFiles(at url: URL) -> [URL] {
        regularFiles(at: url) { TelevisionMediaFileName(filename: $0) != nil } ?? []
    }

    private func regularFiles(at url: URL, named isIncluded: (String) -> Bool) -> [URL]? {
        do {
            let directoryContents = try contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return directoryContents.filter { url in
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true else { return false }
                return isIncluded(url.lastPathComponent)
            }
        } catch {
            return nil
        }
    }

    /// The existing episode policy: an episode is a movie type, which includes
    /// MPEG-4 audio. TelevisionMediaFileName applies the same test to imports.
    /// SharedInbox payloads have no extension; their manifest supplies this name.
    static func isMovieFilename(_ filename: String) -> Bool {
        let ext = (filename as NSString).pathExtension
        return UTType(filenameExtension: ext)?.conforms(to: .movie) == true
    }

    func allVideoData(at url: URL) -> [TelevisionEpisode] {
        guard let allVideos = allVideos(at: url) else {
            return []
        }
        return allVideos.compactMap { TelevisionEpisode(at: $0) }
    }
}
