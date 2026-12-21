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
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Image(systemName: descriptor.systemImage)
                        .font(.largeTitle)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text(tip?.title ?? descriptor.title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(tip?.message ?? descriptor.message)
                    ForEach(descriptor.fields, id: \.name) { field in
                        if field.name == "username" {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(field.label).font(.subheadline.bold())
                                TextField(field.label, text: $model.username)
                                    .textFieldStyle(.roundedBorder)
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
                                if let error = model.presentationErrorMessage {
                                    Text(error).font(.footnote).foregroundStyle(.red)
                                }
                            }
                        }
                    }
                    if case let .review(_, name, _) = model.state, screen == .review {
                        Text(name.value).font(.headline).textSelection(.enabled)
                    }
                    if let tip {
                        if let note = tip.note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                        FeaturePromptReason(prompt: tip)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.bottom)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationBarBackButtonHidden(descriptor.back == nil)
            .toolbar {
                if descriptor.kind == .success {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(tip == nil ? "Cancel" : "Not now") { dismiss() }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                ForEach(descriptor.actions, id: \.name) { action in
                    Button { model.perform(action, on: entry) } label: {
                        Text(action.title).frame(maxWidth: .infinity)
                    }
                    .disabled(!model.isEnabled(action))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
                }
            }
        }
    }
}
