import Combine
import ConcurrencySupport
import Foundation

/// The setup wizard, Settings or a test completes discovery. No Bluetooth work or
/// delayed discovery callback can survive cancellation of a mock scan.
@MainActor
final class MockFlicClient: FlicSimulation {
    let button: FlicButton
    private let eventPublisher = PassthroughSubject<FlicEvent, Never>()

    private(set) var state: FlicButtonState = .initializing {
        didSet {
            if state != oldValue { eventPublisher.send(.stateChanged(state)) }
        }
    }

    private var stateBeforeScan: FlicButtonState?

    init(serialNumber: String = "MOCK-PUCK-001") {
        button = FlicButton(serialNumber: serialNumber)
    }

    func events() -> AsyncStream<FlicEvent> {
        eventPublisher.bufferedValues()
    }

    func startScan() {
        guard !state.isScanning else { return }
        stateBeforeScan = state
        state = .scanning
    }

    func cancelScan() {
        guard state.isScanning else { return }
        let previousState = stateBeforeScan ?? .initializing
        stateBeforeScan = nil
        state = previousState
    }

    func completeScan() {
        guard state.isScanning else { return }
        stateBeforeScan = nil
        state = .ready(button)
    }

    func simulateClick(queued: Bool = false, age: Int = 0) {
        guard case let .ready(button) = state else { return }
        eventPublisher.send(.clicked(FlicClick(button: button, queued: queued, age: age)))
    }

    func disconnect() {
        stateBeforeScan = nil
        state = .initializing
    }
}
