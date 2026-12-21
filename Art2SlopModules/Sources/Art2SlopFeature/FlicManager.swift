import Combine

/// One task consumes the client's event stream for the manager's lifetime.
/// Scanning issues a command; it never installs another replay subscription.
@MainActor
final class FlicManager: ObservableObject {
    @Published private(set) var flicButtonState: FlicButtonState

    private let client: any FlicClient
    let simulation: (any FlicSimulation)?
    private let onReplayRequest: @MainActor () -> Void
    private var eventTask: Task<Void, Never>?

    var isSimulated: Bool { simulation != nil }

    init(
        client: any FlicClient,
        simulation: (any FlicSimulation)? = nil,
        onReplayRequest: @escaping @MainActor () -> Void
    ) {
        self.client = client
        self.simulation = simulation
        self.onReplayRequest = onReplayRequest
        flicButtonState = client.state
        let events = client.events()
        eventTask = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled, let self else { return }
                switch event {
                case let .stateChanged(state):
                    self.flicButtonState = state
                case .clicked:
                    // Preserve the original single-click routing, including
                    // queued clicks. Double-click/hold have no app mapping.
                    self.onReplayRequest()
                }
            }
        }
    }

    deinit { eventTask?.cancel() }

    func startScan() { client.startScan() }
    func cancelScan() { client.cancelScan() }
    func completeMockScan() { simulation?.completeScan() }
    func simulateClick() { simulation?.simulateClick(queued: false, age: 0) }
    func disconnectMockButton() { simulation?.disconnect() }
}
