import SwiftUI
import Art2SlopWrapped

/// The SQL tip and the manual Settings entry share the same setup flow.
@MainActor
struct ButtonSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: ButtonSetupModel
    let prompt: TelevisionFeaturePrompt?

    init(simulation: any FlicSimulation, prompt: TelevisionFeaturePrompt? = nil) {
        _model = State(initialValue: ButtonSetupModel(simulation: simulation))
        self.prompt = prompt
    }

    var body: some View {
        VStack(spacing: 0) {
            if let prompt, model.state.isInitial {
                FeaturePromptSheet(prompt: prompt, findButton: model.findButton)
            } else {
                setup
            }
        }
        // Swiping away the sheet abandons only an unconfirmed scan.
        .onDisappear { model.back() }
    }

    private var setup: some View {
        VStack(spacing: 0) {
            HStack {
                if case .choosing = model.state {
                    Button(action: model.back) {
                        Label("Back", systemImage: "chevron.left")
                    }
                }
                Spacer()
                if !model.state.isTerminal {
                    Button("Cancel") { dismiss() }
                }
            }
            .padding(.top, 20)
            ScrollView {
                VStack(spacing: 16) {
                    switch model.state {
                    case .introduction:
                        heading("Set up a Bluetooth button", symbol: "dot.radiowaves.left.and.right")
                        Text("Try connecting a simulated Flic button. You don’t need Bluetooth hardware.")
                    case let .choosing(_, button):
                        heading("Button found", symbol: "dot.radiowaves.left.and.right")
                        Text("Confirm the button you want to connect.")
                        device(button)
                    case let .connected(_, button):
                        heading("Mock button connected", symbol: "checkmark.circle.fill")
                        device(button)
                        Text("After an item finishes, simulate a single click in the player to request replay.")
                    case let .failed(_, message):
                        heading("Couldn’t connect", symbol: "exclamationmark.circle")
                        Text(message)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            }
            .id(model.state.kind)
            Group {
                switch model.state {
                case .introduction:
                    primaryButton("Find mock button", action: model.findButton)
                case let .choosing(witness, _):
                    primaryButton("Connect") { model.connect(using: witness) }
                case .connected:
                    primaryButton("Done") { dismiss() }
                case .failed:
                    primaryButton("Start over", action: model.startOver)
                }
            }
            .padding(.bottom, 8)
        }
        .padding(.horizontal, 24)
    }

    private func heading(_ title: String, symbol: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 44))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
        }
    }

    private func device(_ button: FlicButton) -> some View {
        VStack(spacing: 4) {
            Text("Flic button · Mock").font(.headline)
            Text(button.serialNumber).font(.body.monospaced()).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
    }
}
