import Art2SlopModel
import XUI

/// art2slop's library x-ui: business rules on the value types, and
/// the screens that show them. Edit this file and save while
/// `make watch-art2slop` runs: the watcher exports it to
/// Definitions/library.x-ui.json, then regenerates the rules, the SwiftUI
/// screens and their Xcode previews.
public enum LibraryXUI {
    /// Season and episode, such as "S1:E2", for an episode without a title
    /// written from its transcript.
    public static let code = Rule<Episode>.template("code", "S{seasonNumber}:E{episodeNumber}")

    /// The file's own length, such as "0:22:13", which AVFoundation measured
    /// on the device.
    public static let length = Rule<Episode>.duration(
        "lengthText", of: \.duration, unit: .seconds, style: .clock
    )

    public static let definition = XUIDefinition(schema: "urn:tvblaster:library:1", rules: [code, length]) {
        // The user's series, one frame from an episode per page. Change
        // .horizontalPager to .list and save to see the same screen as a List.
        Screen(
            "library", title: "Library", of: Series.self, presentation: .horizontalPager,
            destination: .push("episodes", items: \.episodes, title: \.seriesName)
        ) {
            Artwork(\.artworkUrl)
            Title(\.seriesName)
        }

        // A series' episodes, titled from their transcripts where Apple
        // Intelligence wrote a title. Choosing one plays it in the app.
        Screen("episodes", title: "Episodes", of: Episode.self, presentation: .list) {
            Artwork(\.artworkUrl)
            Title(\.details?.title, fallback: .rule(code))
            Subtitle(length)
        }
    }
}
