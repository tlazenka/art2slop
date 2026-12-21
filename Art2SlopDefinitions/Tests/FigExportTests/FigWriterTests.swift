import FigExport
import Foundation
import Testing
import XUI

#if os(macOS) || os(Linux)
@Suite struct FigWriterTests {
    let document = XUIDocument(
        schema: "urn:test",
        rules: [.init(entity: "Episode", name: "code", template: "E{number}")],
        screens: [
            .init(id: "series", title: "Series", entity: "Series", presentation: .horizontalPager,
                  row: .init(artwork: "poster", title: .init(field: "name"))),
            .init(id: "episodes", title: "Épisodes", entity: "Episode", presentation: .list,
                  row: .init(title: .init(field: "name", fallback: .init(rule: "code")),
                             caption: .init(rule: "code"))),
        ]
    )

    @Test func editableLayersAndSourceAreInTheSameArchive() throws {
        let archive = try FigWriter.export(document: document, rows: [
            "series": [.init(title: "Series A"), .init(title: "Series B")],
            "episodes": [.init(title: "Pilot", caption: "E1")],
        ])
        let source = try extract("library.x-ui.json", from: archive)
        #expect(try JSONDecoder().decode(XUIDocument.self, from: source) == document)

        let canvas = try extract("canvas.fig", from: archive)
        #expect(canvas.starts(with: Data("fig-kiwi".utf8)))
        for content in ["NodeChange", "art2slop", "series · horizontalPager", "Artwork · poster", "Series B",
                        "episodes · list", "Épisodes", "Title · name → code", "Pilot", "Caption · code", "E1"] {
            #expect(canvas.range(of: Data((content + "\0").utf8)) != nil)
        }
    }

    @Test func emptyScreenAndLongRecords() throws {
        let long = String(repeating: "A", count: 70_000) // crosses a stored DEFLATE block boundary
        let archive = try FigWriter.export(document: document, rows: [
            "episodes": [.init(title: "", caption: long), .init(title: "Last item")],
        ])
        let canvas = try extract("canvas.fig", from: archive)
        #expect(canvas.range(of: Data("series · horizontalPager".utf8)) != nil)
        #expect(canvas.range(of: Data("Artwork · poster".utf8)) == nil)
        #expect(canvas.range(of: Data("Last item".utf8)) != nil)
    }

    /// Exercise the ZIP directory and checksums with an independent reader.
    private func extract(_ entry: String, from archive: Data) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".fig")
        try archive.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", url.path, entry]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return bytes
    }
}
#endif
