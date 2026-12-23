import SwiftUI

@MainActor
struct ButtonSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: ButtonSetupModel

    init(simulation: any FlicSimulation) {
        _model = State(initialValue: ButtonSetupModel(simulation: simulation))
    }

    var body: some View {
        NavigationStack {
            Form {
                Text("Try connecting a simulated Puck. No hardware is needed.")
                Button("Find mock Puck", action: model.findButton)
            }
            .navigationTitle("Set up Puck")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { !model.state.isInitial },
                set: { if !$0 { model.back() } }
            )) {
                setup
            }
        }
        // Swiping away the sheet abandons only an unconfirmed scan.
        .onDisappear { model.back() }
    }

    @ViewBuilder
    private var setup: some View {
        switch model.state {
        case .introduction:
            EmptyView()
        case let .choosing(witness, button):
            Form {
                Section {
                    device(button)
                    Button("Connect Puck") { model.connect(using: witness) }
                } header: {
                    Text("Confirm the Puck you want to connect.")
                }
            }
            .navigationTitle("Puck found")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        case let .connected(_, button):
            Form {
                device(button)
                Text("You can simulate a Puck click or disconnect it in Settings.")
            }
            .navigationTitle("Mock Puck connected")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        case let .failed(_, message):
            ContentUnavailableView {
                Label("Couldn’t connect Puck", systemImage: "exclamationmark.circle")
            } description: {
                Text(message)
            } actions: {
                Button("Start over", action: model.startOver)
            }
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
    }

    private func device(_ button: FlicButton) -> some View {
        LabeledContent("Mock Puck") {
            Text(verbatim: button.serialNumber).monospaced()
        }
    }
}
