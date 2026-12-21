import AppKit
import SchemaCodegen
import SwiftUI
import Art2SlopScreens
import XUI
import XUIStudio

enum Selection: Equatable {
    case screen
    case layer(XUIRowLayer)
    case rule(Int)
}

extension XUIRowLayer {
    var symbol: String {
        switch self {
        case .artwork: "photo"
        case .title: "textformat.size.larger"
        case .subtitle: "textformat"
        case .caption: "textformat.size.smaller"
        }
    }
}

extension XUIRow {
    subscript(_ layer: XUIRowLayer) -> XUIText? {
        get {
            switch layer {
            case .artwork: nil
            case .title: title
            case .subtitle: subtitle
            case .caption: caption
            }
        }
        set {
            switch layer {
            case .artwork: break
            case .title: if let newValue { title = newValue }
            case .subtitle: subtitle = newValue
            case .caption: caption = newValue
            }
        }
    }
}

struct StudioEditor: View {
    let session: StudioSession
    let window: StudioWindow
    @State private var screenID: String?
    @State private var selection: Selection = .screen
    @State private var addingRule = false
    @State private var playing = false
    @Environment(\.undoManager) private var undoManager

    private var current: XUIScreen {
        session.draft.screens.first { $0.id == screenID } ?? session.draft.screens[0]
    }

    private var draft: Binding<XUIDocument> {
        Binding(get: { session.draft }, set: { change($0) })
    }

    private func change(_ value: XUIDocument) {
        let before = session.draft
        guard before != value else { return }
        undoManager?.registerUndo(withTarget: session) { _ in change(before) }
        session.draft = value
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar.frame(width: 212)
                Divider()
                StudioCanvas(screen: current, document: session.draft, preview: session.preview,
                             selection: $selection, playing: playing, bindRule: bindRule)
                    .id(current.id)
                Divider()
                StudioInspector(document: draft, screen: current, fields: fields,
                                selection: $selection, samples: session.preview.rows[current.id] ?? [])
                    .frame(width: 298)
            }
            Divider()
            statusBar
        }
        .navigationTitle("art2slop Studio")
        .navigationSubtitle(session.isEdited ? "library.x-ui.json — Edited" : "library.x-ui.json")
        .toolbar {
            Button("Open", systemImage: "folder") { window.chooseFolder() }
            Picker("Mode", selection: $playing) {
                Label("Design", systemImage: "cursorarrow").tag(false)
                Label("Preview", systemImage: "play.fill").tag(true)
            }
            .pickerStyle(.segmented)
            .help("Switch between editing layers and trying navigation")
            Button("Export .fig", systemImage: "square.and.arrow.up") { window.exportCopy() }
                .disabled(session.validationError != nil)
            Button("Save", systemImage: "square.and.arrow.down") { window.save() }
                .disabled(session.validationError != nil || session.watchError != nil)
                .help("Save the Swift DSL, x-ui, SwiftUI previews and library.fig")
        }
        .sheet(isPresented: $addingRule) {
            AddRuleSheet(entity: current.entity, fields: fields) { rule in
                var value = session.draft
                value.rules.append(rule)
                _ = try session.project.preview(value)
                change(value)
                selection = .rule(value.rules.count - 1)
            }
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { break }
                let previous = session.draft
                session.poll()
                if previous != session.draft {
                    undoManager?.removeAllActions(withTarget: session)
                    selection = .screen
                }
            }
        }
        .onDisappear { undoManager?.removeAllActions(withTarget: session) }
    }

    private var fields: StudioFields {
        StudioFields(schema: session.project.schema, screen: current, screens: session.draft.screens)
    }

    private var sidebar: some View {
        List {
            Section("Screens") {
                ForEach(session.draft.screens, id: \.id) { item in
                    let symbol = item.presentation == .list ? "list.bullet" : "rectangle.split.3x1"
                    entry(item.title.isEmpty ? item.id : item.title, symbol, current.id == item.id) {
                        screenID = item.id
                        selection = .screen
                    }
                }
            }
            Section("Row layers") {
                ForEach(XUIRowLayer.allCases, id: \.self) { layer in
                    let active = layer == .artwork ? current.row.artwork != nil : current.row[layer] != nil
                    entry(layer.rawValue.capitalized, layer.symbol, selection == .layer(layer), active: active) {
                        selection = .layer(layer)
                        playing = false
                    }
                    .dropDestination(for: String.self) { names, _ in bindRule(names, layer) }
                }
            }
            Section("\(current.entity) rules") {
                ForEach(session.draft.rules.indices, id: \.self) { index in
                    let rule = session.draft.rules[index]
                    if rule.entity == current.entity {
                        entry(rule.name, rule.duration == nil ? "text.quote" : "clock", selection == .rule(index)) {
                            selection = .rule(index)
                        }
                        .draggable(rule.name)
                        .help("Drag onto a text layer to bind this rule")
                    }
                }
                Button("New Rule…", systemImage: "plus") { addingRule = true }
                    .disabled(session.validationError != nil)
                    .padding(.leading, 8)
            }
        }
        .listStyle(.sidebar)
    }

    private func bindRule(_ names: [String], _ layer: XUIRowLayer) -> Bool {
        guard layer != .artwork, let name = names.first,
              session.draft.rules.contains(where: { $0.entity == current.entity && $0.name == name }),
              let index = session.draft.screens.firstIndex(where: { $0.id == current.id }) else { return false }
        var value = session.draft
        value.screens[index].row[layer] = XUIText(rule: name)
        change(value)
        playing = false
        selection = .layer(layer)
        return true
    }

    private func entry(_ title: String, _ symbol: String, _ selected: Bool, active: Bool = true,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: symbol).lineLimit(1)
                Spacer()
                if !active { Image(systemName: "eye.slash").foregroundStyle(.secondary) }
            }
            .padding(7)
            .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var statusBar: some View {
        HStack {
            if let message = session.watchError ?? session.validationError {
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else {
                Label(session.isEdited ? "Unsaved changes" : session.status,
                      systemImage: session.isEdited ? "pencil.circle" : "checkmark.circle")
            }
            Spacer()
            Button("Reload") { window.reload() }
            Button("Show in Finder") {
                let root = session.project.root
                let fig = root.appendingPathComponent(StudioProject.figPath)
                NSWorkspace.shared.activateFileViewerSelecting([
                    FileManager.default.fileExists(atPath: fig.path) ? fig : root.appendingPathComponent(Codegen.xuiPath)
                ])
            }
        }
        .font(.callout)
        .buttonStyle(.link)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
