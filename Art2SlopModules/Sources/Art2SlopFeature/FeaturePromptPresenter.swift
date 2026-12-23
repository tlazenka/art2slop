import SwiftUI
import Art2SlopWrapped

/// The library and its player sheet observe the same pending prompt. Only
/// the frontmost one presents it, without changing the playback binding.
@MainActor
struct FeaturePromptPresenter: ViewModifier {
    @ObservedObject var appManager: AppManager
    let inPlayer: Bool
    var isBlocked = false
    let onSaveUsername: (String) -> Void

    private var canPresent: Bool {
        !isBlocked && appManager.isPlaybackPresented == inPlayer
    }

    private var presentedPrompt: Binding<TelevisionFeaturePrompt?> {
        Binding(
            get: { canPresent ? appManager.featurePrompt : nil },
            set: { value in
                if value == nil, canPresent { appManager.dismissFeaturePrompt() }
            }
        )
    }

    func body(content: Content) -> some View {
        content.sheet(item: presentedPrompt) { prompt in
            Group {
                if prompt.id == "account_username" {
                    AccountSetupSheet(prompt: prompt, onSaveUsername: onSaveUsername)
                } else {
                    FeaturePromptSheet(prompt: prompt)
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .onAppear { appManager.featurePromptAppeared(prompt) }
        }
    }
}

@MainActor
struct FeaturePromptSheet: View {
    @Environment(\.dismiss) private var dismiss
    let prompt: TelevisionFeaturePrompt

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(prompt.message)
                } footer: {
                    if let note = prompt.note { Text(note) }
                }
                FeaturePromptReason(prompt: prompt)
            }
            .navigationTitle(prompt.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Got it") { dismiss() }
                }
            }
        }
    }
}

struct FeaturePromptReason: View {
    let prompt: TelevisionFeaturePrompt

    var body: some View {
        Section("Why you’re seeing this") {
            Text(prompt.reason)
            Text(prompt.activity).foregroundStyle(.secondary)
            DisclosureGroup("Trigger SQL") {
                Text("Matched rule · \(prompt.id)").foregroundStyle(.secondary)
                ScrollView(.horizontal) {
                    Text(verbatim: prompt.triggerSQL)
                        .font(.system(.caption, design: .monospaced))
                        .fixedSize()
                        .textSelection(.enabled)
                }
            }
        }
    }
}
