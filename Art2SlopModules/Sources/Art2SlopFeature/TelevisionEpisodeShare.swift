import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// Export a file-backed copy. Sharing never moves or grants write access to the library file.
struct TelevisionEpisodeShare: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .mpeg4Movie) { movie in
            SentTransferredFile(movie.url)
        }
        .exportingCondition { movie in
            UTType(filenameExtension: movie.url.pathExtension)?.conforms(to: .mpeg4Movie) == true
        }
        .suggestedFileName { $0.url.lastPathComponent }
        FileRepresentation(exportedContentType: .quickTimeMovie) { movie in
            SentTransferredFile(movie.url)
        }
        .exportingCondition { movie in
            UTType(filenameExtension: movie.url.pathExtension)?.conforms(to: .quickTimeMovie) == true
        }
        .suggestedFileName { $0.url.lastPathComponent }
        FileRepresentation(exportedContentType: .movie) { movie in
            SentTransferredFile(movie.url)
        }
        .suggestedFileName { $0.url.lastPathComponent }
    }
}
