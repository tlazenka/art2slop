import SchemaCodegen
import SwiftUI
import Art2SlopScreens
import XUI
import XUIStudio

struct StudioInspector: View {
    @Binding var document: XUIDocument
    let screen: XUIScreen
    let fields: StudioFields
    @Binding var selection: Selection
    let samples: [XUIPreviewRow]

    private var edit: Binding<XUIScreen> {
        Binding(get: { document.screens.first { $0.id == screen.id } ?? screen }, set: { value in
            if let index = document.screens.firstIndex(where: { $0.id == value.id }) {
                document.screens[index] = value
            }
        })
    }

    private var rules: [XUIRule] { document.rules.filter { $0.entity == screen.entity } }

    var body: some View {
        Form {
            Section {
                LabeledContent("Entity", value: screen.entity)
                TextField("Title", text: edit.title)
                Picker("Layout", selection: edit.presentation) {
                    Text("List").tag(XUIScreen.Presentation.list)
                    Text("Pager").tag(XUIScreen.Presentation.horizontalPager)
                }
                .pickerStyle(.segmented)
            } header: {
                Label("Screen", systemImage: "rectangle.portrait")
            }
            switch selection {
            case .screen:
                navigation
                Section("Row") {
                    ForEach(XUIRowLayer.allCases, id: \.self) { layer in
                        let text = screen.row[layer]
                        let name = layer == .artwork ? screen.row.artwork : (text?.field ?? text?.rule)
                        Button { selection = .layer(layer) } label: {
                            LabeledContent(layer.rawValue.capitalized, value: name ?? "Hidden")
                        }
                        .buttonStyle(.plain)
                    }
                }
            case .layer(.artwork):
                Section("Artwork") {
                    Picker("Image URL", selection: edit.row.artwork) {
                        Text("Hidden").tag(String?.none)
                        ForEach(fields.artwork, id: \.self) { field in
                            Text(field).tag(Optional(field))
                        }
                    }
                }
            case .layer(let layer):
                labelEditor(layer)
            case .rule(let index):
                if document.rules.indices.contains(index), document.rules[index].entity == screen.entity {
                    ruleEditor(index)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var navigation: some View {
        if !fields.destinations.isEmpty {
            Section("When selected") {
                Picker("Action", selection: Binding(get: {
                    fields.destinations.firstIndex {
                        $0.screen == screen.destination?.screen && $0.items == screen.destination?.items
                    } ?? -1
                }, set: { index in
                    edit.wrappedValue.destination = index == -1 ? nil : fields.destinations[index]
                })) {
                    Text("App action").tag(-1)
                    ForEach(fields.destinations.indices, id: \.self) { index in
                        let target = fields.destinations[index]
                        Text("Open \(target.screen) · \(target.items)").tag(index)
                    }
                }
                if screen.destination != nil {
                    Picker("Title", selection: Binding(get: { screen.destination?.title }, set: {
                        edit.wrappedValue.destination?.title = $0
                    })) {
                        Text("Screen title").tag(String?.none)
                        ForEach(fields.requiredStrings, id: \.self) { field in Text(field).tag(Optional(field)) }
                    }
                }
            }
        }
    }

    private func source(_ name: String) -> XUISource? {
        if name.isEmpty { return nil }
        return fields.strings.contains(name) ? .init(field: name) : .init(rule: name)
    }

    private func sourceMenu(_ title: String, value: Binding<String>, empty: String?) -> some View {
        Picker(title, selection: value) {
            if let empty { Text(empty).tag("") }
            Section("Fields") {
                ForEach(fields.strings, id: \.self) { field in Text(field).tag(field) }
            }
            if !rules.isEmpty {
                Section("Rules") {
                    ForEach(rules, id: \.name) { rule in Text(rule.name).tag(rule.name) }
                }
            }
        }
    }

    private func labelEditor(_ layer: XUIRowLayer) -> some View {
        let text = screen.row[layer]
        let name = text?.field ?? text?.rule ?? ""
        return Section(layer.rawValue.capitalized) {
            sourceMenu("Show", value: Binding(get: { name }, set: { value in
                edit.wrappedValue.row[layer] = source(value).map {
                    XUIText(field: $0.field, rule: $0.rule,
                            fallback: allowsFallback(value) ? text?.fallback : nil)
                }
            }), empty: layer == .title ? nil : "Hidden")
            if let text, allowsFallback(name) {
                sourceMenu("If missing", value: Binding(get: {
                    text.fallback?.field ?? text.fallback?.rule ?? ""
                }, set: { value in
                    edit.wrappedValue.row[layer]?.fallback = source(value)
                }), empty: "Leave blank")
            }
            if let text {
                ForEach(rules.filter { $0.name == text.rule || $0.name == text.fallback?.rule }, id: \.name) { binding in
                    let rule = binding.name
                    if let index = document.rules.firstIndex(where: { $0.entity == screen.entity && $0.name == rule }) {
                        Button("Edit \(rule)") { selection = .rule(index) }
                    }
                }
            }
        }
    }

    private func allowsFallback(_ name: String) -> Bool {
        if let rule = rules.first(where: { $0.name == name }) { return rule.duration != nil }
        return !fields.requiredStrings.contains(name)
    }

    @ViewBuilder private func ruleEditor(_ index: Int) -> some View {
        let rule = document.rules[index]
        Section(rule.name) {
            if let duration = Binding($document.rules[index].duration) {
                Picker("Value", selection: duration.field) {
                    ForEach(fields.numbers, id: \.self) { field in Text(field).tag(field) }
                }
                Picker("Unit", selection: duration.unit) {
                    Text("Seconds").tag(XUIDuration.Unit.seconds)
                    Text("Minutes").tag(XUIDuration.Unit.minutes)
                }
                Picker("Format", selection: duration.style) {
                    Text("Clock").tag(XUIDuration.Style.clock)
                    Text("Abbreviated").tag(XUIDuration.Style.abbreviated)
                    Text("Narrow").tag(XUIDuration.Style.narrow)
                    Text("Wide").tag(XUIDuration.Style.wide)
                }
            } else if let template = Binding($document.rules[index].template) {
                TextField("Template", text: template, axis: .vertical)
                    .labelsHidden().font(.body.monospaced()).lineLimit(2...8)
                Menu("Append field") {
                    ForEach(fields.placeholders, id: \.self) { field in
                        Button(field) { template.wrappedValue += "{\(field)}" }
                    }
                }
            }
        }
        Section("Sample results") {
            ForEach(samples) { item in
                LabeledContent("Row \(item.id + 1)", value: item.rules[rule.name] ?? "Missing")
            }
        }
        if !(rule.entity == "Episode" && ["lengthText", "code"].contains(rule.name)) {
            Button("Delete Rule", role: .destructive) {
                selection = .screen
                document.rules.remove(at: index)
            }
            .disabled(isBound(rule))
            .help("Remove this rule from row bindings before deleting it.")
        }
    }

    private func isBound(_ rule: XUIRule) -> Bool {
        document.screens.contains { item in
            item.entity == rule.entity && XUIRowLayer.allCases.contains { layer in
                let text = item.row[layer]
                return text?.rule == rule.name || text?.fallback?.rule == rule.name
            }
        }
    }
}

struct AddRuleSheet: View {
    let entity: String
    let fields: StudioFields
    let add: (XUIRule) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var duration = false
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New \(entity) rule").font(.title2.bold())
            TextField("Property name", text: $name, prompt: Text("episodeLabel"))
            Picker("Type", selection: $duration) {
                Text("Template").tag(false)
                if !fields.numbers.isEmpty { Text("Duration").tag(true) }
            }
            .pickerStyle(.segmented)
            if let errorText { Text(errorText).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Rule") {
                    do {
                        var rule = XUIRule(entity: entity, name: name)
                        if duration, let field = fields.numbers.first {
                            rule.duration = .init(field: field, unit: .seconds, style: .clock)
                        } else {
                            rule.template = fields.placeholders.first.map { "{\($0)}" } ?? ""
                        }
                        try add(rule)
                        dismiss()
                    } catch { errorText = String(describing: error) }
                }
                .disabled(name.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 320)
        .padding(24)
    }
}
