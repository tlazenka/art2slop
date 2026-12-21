import SwiftUI
import Art2SlopWrapped

/// The library and its player sheet observe the same pending prompt. Only
/// the frontmost one presents it, without changing the playback binding.
@MainActor
struct FeaturePromptPresenter: ViewModifier {
    @ObservedObject var appManager: AppManager
    let simulation: (any FlicSimulation)?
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
                if prompt.id == "bluetooth_button", let simulation {
                    ButtonSetupSheet(simulation: simulation, prompt: prompt)
                } else if prompt.id == "account_username" {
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
    var findButton: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: "playpause.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(prompt.title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(prompt.message)
                if let note = prompt.note {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
                FeaturePromptReason(prompt: prompt)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 8)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let findButton {
                    Button(action: findButton) {
                        Text("Find mock button").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Not now") { dismiss() }
                } else {
                    Button { dismiss() } label: {
                        Text("Got it").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large)
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
        }
    }
}

struct FeaturePromptReason: View {
    let prompt: TelevisionFeaturePrompt

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Why you’re seeing this").font(.subheadline.bold())
            Text(prompt.reason)
            Text(prompt.activity).foregroundStyle(.secondary)
            Divider()
            DisclosureGroup("Trigger SQL") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Matched rule · \(prompt.id)")
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal) {
                        Text(verbatim: prompt.triggerSQL)
                            .font(.system(.caption, design: .monospaced))
                            .fixedSize()
                            .textSelection(.enabled)
                            .padding(12)
                    }
                    .background(.background, in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(.top, 6)
            }
        }
        .font(.footnote)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
