import AppKit
import SchemaCodegen
import SwiftUI
import XUI
import XUIStudio

@main
struct Art2SlopStudioApp: App {
    @NSApplicationDelegateAdaptor(StudioWindow.self) private var window

    var body: some Scene {
        Window("art2slop Studio", id: "studio") {
            Group {
                if let session = window.session {
                    StudioEditor(session: session, window: window)
                        .id(ObjectIdentifier(session))
                } else {
                    ContentUnavailableView {
                        Label("Open an art2slop project", systemImage: "folder")
                    } description: {
                        Text(window.problem ?? "Choose the Art2SlopDefinitions folder in your checkout.")
                    } actions: {
                        Button("Choose Folder…") { window.chooseFolder() }
                    }
                }
            }
            .frame(minWidth: 980, minHeight: 650)
        }
        .defaultSize(width: 1190, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Definitions Folder…") { window.chooseFolder() }
                    .keyboardShortcut("o")
            }
            CommandGroup(after: .saveItem) {
                Button("Save") { window.save() }.keyboardShortcut("s")
                Button("Reload from Disk") { window.reload() }.keyboardShortcut("r")
                Divider()
                Button("Export Copy of .fig…") { window.exportCopy() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
            }
        }
    }
}

@MainActor
final class StudioWindow: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var session: StudioSession?
    @Published var problem: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Running the scheme edits this checkout. A relocated build can choose
        // another checkout without baking a machine-specific path into the project.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Art2SlopDefinitions")
        open(root)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        canLeave() ? .terminateNow : .terminateCancel
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the Art2SlopDefinitions folder."
        if panel.runModal() == .OK, let url = panel.url, canLeave() { open(url) }
    }

    func reload() {
        if let session, canLeave() { open(session.project.root) }
    }

    private func open(_ root: URL) {
        do {
            session = try StudioSession(root: root)
            problem = nil
        } catch {
            if session == nil { problem = String(describing: error) }
            else { show(error) }
        }
    }

    private func canLeave() -> Bool {
        guard session?.isEdited == true else { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes to the library?"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard Changes")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    @discardableResult
    func save() -> Bool {
        guard let session else { return false }
        do {
            do {
                try session.save()
            } catch StudioProject.SaveError.customDSL {
                let alert = NSAlert()
                alert.messageText = "Replace the custom Swift definition?"
                alert.informativeText = "Library.xui.swift differs from the exported x-ui. Saving will rewrite it and may remove hand-written code or comments. To keep your Swift changes, cancel and run make export-art2slop-xui first."
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Replace and Save")
                guard alert.runModal() == .alertSecondButtonReturn else { return false }
                try session.save(replaceCustomDSL: true)
            }
            return true
        } catch StudioProject.SaveError.externalEdit {
            session.poll()
            return false
        } catch {
            show(error)
            return false
        }
    }

    func exportCopy() {
        guard let session else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "library.fig"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try session.project.figure(session.draft).write(to: url, options: .atomic) }
        catch { show(error) }
    }

    private func show(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Couldn’t update the library"
        alert.informativeText = String(describing: error)
        alert.runModal()
    }
}
