import Foundation
import Observation
import SchemaCodegen
import XUI

/// The editable draft and the last clean on-disk version. Invalid intermediate
/// input (for example an unfinished placeholder) keeps the last good preview.
@Observable public final class StudioSession {
    public private(set) var project: StudioProject
    public var draft: XUIDocument {
        didSet { render() }
    }
    public private(set) var preview: XUIPreview
    public private(set) var validationError: String?
    public private(set) var watchError: String?
    public private(set) var status = "Watching library.x-ui.json"

    public var isEdited: Bool { draft != project.document }

    public init(root: URL) throws {
        let project = try StudioProject(root: root)
        self.project = project
        draft = project.document
        preview = try project.preview(project.document)
    }

    private func render() {
        do {
            preview = try project.preview(draft)
            validationError = nil
        } catch {
            validationError = String(describing: error)
        }
    }

    public func save(replaceCustomDSL: Bool = false) throws {
        try project.save(draft, replaceCustomDSL: replaceCustomDSL)
        // Run the same file check immediately, before accepting another edit.
        poll()
        if watchError == nil { status = "Saved library.x-ui.json and library.fig" }
    }

    public func poll() {
        do {
            if let next = try project.reloadIfChanged() {
                guard !isEdited || draft == next.document else {
                    watchError = "Files changed on disk. Your draft is still here. Reload to discard it."
                    return
                }
                let waitingForExport = next.document == project.document && next.swiftChanged(since: project)
                project = next
                draft = next.document
                status = waitingForExport ? "Swift changed. Run make watch-art2slop to export it." : "Reloaded from disk"
            }
            watchError = nil
        } catch {
            watchError = String(describing: error)
        }
    }
}
