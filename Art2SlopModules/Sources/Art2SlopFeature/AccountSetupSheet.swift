import SwiftUI
import Art2SlopWrapped

/// Render the machine's screen descriptions with the iOS username field.
/// Manual entry has the same workflow without an analytics explanation.
@MainActor
struct AccountSetupSheet: View {
    private typealias Machine = AccountSetupModel.Machine
    @Environment(\.dismiss) private var dismiss
    @State private var model: AccountSetupModel
    let prompt: TelevisionFeaturePrompt?

    init(prompt: TelevisionFeaturePrompt? = nil, onSaveUsername: @escaping (String) -> Void) {
        self.prompt = prompt
        _model = State(initialValue: AccountSetupModel(onSaveUsername: onSaveUsername))
    }

    var body: some View {
        NavigationStack(path: Binding(get: { model.navigationPath }, set: model.setNavigationPath)) {
            page(nil)
                .navigationDestination(for: Machine.NavigationEntry.self) { page($0) }
        }
    }

    @ViewBuilder
    private func page(_ entry: Machine.NavigationEntry?) -> some View {
        let screen = entry?.screen ?? .entry
        if let descriptor = Machine.screens.first(where: { $0.state == screen }) {
            let tip = screen == .entry ? prompt : nil
            Form {
                Section {
                    Label(tip?.message ?? descriptor.message, systemImage: descriptor.systemImage)
                    ForEach(descriptor.fields, id: \.name) { field in
                        if field.name == "username" {
                            TextField(field.label, text: $model.username)
                                .textContentType(field.contentType == "username" ? .username : nil)
                                .keyboardType(field.contentType == "username" ? .asciiCapable : .default)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.continue)
                                .onSubmit {
                                    if let action = descriptor.actions.first {
                                        model.perform(action, on: entry)
                                    }
                                }
                        }
                    }
                    if case let .review(_, name, _) = model.state, screen == .review {
                        LabeledContent("Username") {
                            Text(verbatim: name.value).textSelection(.enabled)
                        }
                    }
                } footer: {
                    if screen == .entry, let error = model.presentationErrorMessage {
                        Text(error).foregroundStyle(.red)
                    }
                    if let note = tip?.note { Text(note) }
                }
                if !descriptor.actions.isEmpty {
                    Section {
                        ForEach(descriptor.actions, id: \.name) { action in
                            Button(action.title) { model.perform(action, on: entry) }
                                .disabled(!model.isEnabled(action))
                        }
                    }
                }
                if let tip { FeaturePromptReason(prompt: tip) }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(tip?.title ?? descriptor.title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(descriptor.back == nil)
            .toolbar {
                if descriptor.kind == .success {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(tip == nil ? "Cancel" : "Not now", role: .cancel) { dismiss() }
                    }
                }
            }
        }
    }
}
