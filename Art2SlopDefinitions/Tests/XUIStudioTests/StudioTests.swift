import Foundation
import SchemaCodegen
import Testing
import XUI
import XUIStudio

@Suite struct StudioTests {
    private func withProject(_ test: (StudioSession, URL) throws -> Void) throws {
        let manager = FileManager.default
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        for path in ["Definitions", Codegen.libraryDSLPath] {
            let target = root.appendingPathComponent(path)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: package.appendingPathComponent(path), to: target)
        }
        try test(StudioSession(root: root), root)
    }

    @Test func saveUpdatesTheSourcePreviewAndFigureTogether() throws {
        try withProject { session, root in
            let generator = Codegen(root: root)
            let index = try #require(session.draft.screens.firstIndex { $0.id == "library" })
            session.draft.rules.append(.init(entity: "Series", name: "studioLabel", template: "Watch {seriesName}"))
            session.draft.screens[index].title = "My shows"
            session.draft.screens[index].presentation = .list
            session.draft.screens[index].row.artwork = nil
            session.draft.screens[index].row.caption = XUIText(rule: "studioLabel")
            #expect(session.isEdited)
            #expect(session.preview.rows["library"]?.first?.caption == "Watch New Girl")
            try session.save()
            #expect(!session.isEdited)
            #expect(try generator.xui() == session.draft)
            let source = try String(contentsOf: root.appendingPathComponent(Codegen.libraryDSLPath), encoding: .utf8)
            #expect(source.contains("Watch {seriesName}"))
            #expect(source.contains("My shows"))
            for output in try generator.xuiOutputs() {
                let file = try String(contentsOf: root.appendingPathComponent(output.path), encoding: .utf8)
                #expect(file == output.contents)
            }
            let fig = try Data(contentsOf: root.appendingPathComponent(StudioProject.figPath))
            #expect(fig.starts(with: [0x50, 0x4b, 0x03, 0x04]))
            #expect(try fig == session.project.figure(session.draft))
        }
    }

    @Test func unfinishedRuleKeepsThePreviousPreviewAndFiles() throws {
        try withProject { session, root in
            try session.save()
            let original = session.preview
            let url = root.appendingPathComponent(StudioProject.figPath)
            let fig = try Data(contentsOf: url)
            session.draft.rules.append(.init(entity: "Series", name: "broken", template: "{seriesName"))
            #expect(session.validationError != nil)
            #expect(session.preview == original)
            #expect(throws: SchemaError.self) { try session.save() }
            #expect(try session.project.reloadIfChanged() == nil)
            #expect(try Data(contentsOf: url) == fig)
        }
    }

    @Test func atomicSaveReloadsACleanSessionAndProtectsADirtyDraft() throws {
        try withProject { session, root in
            let other = try StudioSession(root: root)
            other.draft.screens[0].title = "First edit"
            other.draft.screens[0].row.title = XUIText(field: "key")
            try other.save()
            session.poll()
            #expect(session.draft == other.draft)
            #expect(session.preview.rows["library"]?.first?.title == "new girl")
            #expect(!session.isEdited)
            session.draft.screens[0].title = "Unsaved edit"
            other.draft.screens[0].title = "External edit"
            try other.save()
            session.poll()
            #expect(session.watchError != nil)
            #expect(session.draft.screens[0].title == "Unsaved edit")
            #expect(throws: StudioProject.SaveError.externalEdit) { try session.save() }
            #expect(try Codegen(root: root).xui() == other.draft)
        }
    }

    @Test func editedSwiftSourceRequiresExplicitReplacement() throws {
        try withProject { session, root in
            let url = root.appendingPathComponent(Codegen.libraryDSLPath)
            var source = try Data(contentsOf: url)
            source.append(Data("\n// Local addition\n".utf8))
            try source.write(to: url, options: .atomic)
            session.poll()
            session.draft.screens[0].title = "Renamed"
            #expect(throws: StudioProject.SaveError.customDSL) { try session.save() }
            #expect(try Data(contentsOf: url) == source)
            try session.save(replaceCustomDSL: true)
            #expect(try String(contentsOf: url, encoding: .utf8).contains("Renamed"))
        }
    }

    @Test func inspectorOffersTypedPathsAndOnlyValidPushTargets() throws {
        try withProject { session, _ in
            let screens = session.draft.screens
            let library = try #require(screens.first { $0.id == "library" })
            let fields = StudioFields(schema: session.project.schema, screen: library, screens: screens)
            #expect(fields.strings.contains("currentEpisode/details/title"))
            #expect(!fields.requiredStrings.contains("currentEpisode/details/title"))
            #expect(fields.numbers.contains("currentEpisode/duration"))
            #expect(fields.artwork.contains("artworkUrl"))
            #expect(fields.placeholders.contains("seriesName"))
            #expect(!fields.placeholders.contains("currentEpisode/episodeNumber"))
            #expect(fields.destinations.contains(.init(screen: "episodes", items: "episodes")))
        }
    }
}
