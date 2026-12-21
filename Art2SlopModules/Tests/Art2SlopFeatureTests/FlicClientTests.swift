import Combine
import ConcurrencySupport
import XCTest
@testable import Art2SlopFeature

final class FlicClientTests: XCTestCase {
    @MainActor
    func testCancelledScanCannotDiscoverOrReplayAndEarlyEventsAreBuffered() async {
        let client = MockFlicClient()
        let events = client.events()
        let button = client.button
        let expected: [FlicEvent] = [
            .stateChanged(.scanning),
            .stateChanged(.initializing),
            .stateChanged(.scanning),
            .stateChanged(.ready(button)),
            .clicked(FlicClick(button: button, queued: true, age: 12))
        ]
        let delivered = expectation(description: "Buffered scan and click events delivered")
        var received: [FlicEvent] = []

        // All events occur before the consumer task gets its first turn.
        // Stream registration must already be active and must retain clicks.
        client.simulateClick()
        client.startScan()
        client.startScan()
        client.cancelScan()
        client.completeScan()
        client.simulateClick()
        XCTAssertEqual(client.state, .initializing)
        client.startScan()
        client.completeScan()
        client.simulateClick(queued: true, age: 12)

        let consumption = Task {
            for await event in events {
                received.append(event)
                if received.count == expected.count {
                    delivered.fulfill()
                    return
                }
            }
        }
        defer { consumption.cancel() }
        await fulfillment(of: [delivered], timeout: 5)
        XCTAssertEqual(received, expected)
    }

    @MainActor
    func testCancellingRescanRestoresReadyButtonAndDisconnectDisablesClicks() async {
        let client = MockFlicClient()
        client.startScan()
        client.completeScan()
        let events = client.events()
        let delivered = expectation(description: "Rescan and disconnect sequence delivered")
        var received: [FlicEvent] = []
        let consumption = Task {
            var disconnected = false
            for await event in events {
                received.append(event)
                if event == .stateChanged(.initializing) { disconnected = true }
                // A later valid scan marks the end of the burst. Any accidental
                // click after disconnect must appear before this marker.
                if disconnected, event == .stateChanged(.scanning) {
                    delivered.fulfill()
                    return
                }
            }
        }
        defer { consumption.cancel() }

        client.startScan()
        client.cancelScan()
        XCTAssertEqual(client.state, .ready(client.button))
        client.simulateClick()
        client.disconnect()
        client.completeScan()
        client.simulateClick()
        XCTAssertEqual(client.state, .initializing)
        client.startScan()

        await fulfillment(of: [delivered], timeout: 5)
        XCTAssertEqual(received, [
            .stateChanged(.scanning),
            .stateChanged(.ready(client.button)),
            .clicked(FlicClick(button: client.button, queued: false, age: 0)),
            .stateChanged(.initializing),
            .stateChanged(.scanning)
        ])
    }

    @MainActor
    func testManagerUsesOneSubscriptionAndRoutesEachBufferedClickExactlyOnce() async {
        let client = StubFlicClient()
        let button = FlicButton(serialNumber: "test-button")
        client.state = .ready(button)
        let clicks = expectation(description: "Both clicks request replay")
        clicks.expectedFulfillmentCount = 2
        var replayRequests = 0
        let manager = FlicManager(client: client) {
            replayRequests += 1
            clicks.fulfill()
        }

        XCTAssertFalse(manager.isSimulated)
        XCTAssertEqual(manager.flicButtonState, .ready(button))
        manager.startScan()
        manager.startScan()
        manager.cancelScan()
        XCTAssertEqual(client.scanRequests, 2)
        XCTAssertEqual(client.cancelRequests, 1)
        XCTAssertEqual(client.subscriptions, 1)

        client.send(state: .error("Example failure"))
        client.send(click: FlicClick(button: button, queued: false, age: 0))
        client.send(click: FlicClick(button: button, queued: true, age: 60))

        await fulfillment(of: [clicks], timeout: 5)
        XCTAssertEqual(manager.flicButtonState, .error("Example failure"))
        XCTAssertEqual(replayRequests, 2)
        XCTAssertEqual(client.subscriptions, 1, "Scanning must never install another replay consumer")
    }

    @MainActor
    func testSimulationControlsUseTheSameAsyncClientEvents() async {
        let client = MockFlicClient()
        let clicked = expectation(description: "Simulated click consumed")
        var replayRequests = 0
        let manager = FlicManager(client: client, simulation: client) {
            replayRequests += 1
            clicked.fulfill()
        }
        XCTAssertTrue(manager.isSimulated)
        manager.simulateClick()
        manager.startScan()
        manager.completeMockScan()
        manager.simulateClick()

        await fulfillment(of: [clicked], timeout: 5)
        XCTAssertEqual(manager.flicButtonState, .ready(client.button))
        XCTAssertEqual(replayRequests, 1)

        let disconnected = expectation(description: "Disconnect consumed")
        let observation = manager.$flicButtonState.dropFirst().sink { state in
            if state == .initializing { disconnected.fulfill() }
        }
        defer { observation.cancel() }
        manager.disconnectMockButton()
        manager.simulateClick()
        await fulfillment(of: [disconnected], timeout: 5)
        XCTAssertEqual(manager.flicButtonState, .initializing)
        XCTAssertEqual(replayRequests, 1)
    }

    @MainActor
    func testReleasingManagerCancelsTheSubscriptionAndRejectsBufferedClicks() async {
        let client = StubFlicClient()
        let cancelled = expectation(description: "Client event subscription cancelled")
        client.onCancellation = { cancelled.fulfill() }
        var replayRequests = 0
        var manager: FlicManager? = FlicManager(client: client) {
            replayRequests += 1
        }
        weak var weakManager = manager

        // Release the owner before its task can consume an already queued click.
        client.send(click: FlicClick(button: FlicButton(serialNumber: "obsolete"), queued: false, age: 0))
        manager = nil
        XCTAssertNil(weakManager)
        await fulfillment(of: [cancelled], timeout: 5)

        client.send(click: FlicClick(button: FlicButton(serialNumber: "late"), queued: false, age: 0))
        XCTAssertEqual(replayRequests, 0)
    }
}

@MainActor
private final class StubFlicClient: FlicClient {
    var state: FlicButtonState = .initializing
    private let publisher = PassthroughSubject<FlicEvent, Never>()
    private(set) var subscriptions = 0
    var scanRequests = 0
    var cancelRequests = 0
    var onCancellation: (() -> Void)?

    func events() -> AsyncStream<FlicEvent> {
        subscriptions += 1
        let onCancellation = onCancellation
        return publisher
            .handleEvents(receiveCancel: { onCancellation?() })
            .bufferedValues()
    }

    func startScan() { scanRequests += 1 }
    func cancelScan() { cancelRequests += 1 }

    func send(state: FlicButtonState) {
        self.state = state
        publisher.send(.stateChanged(state))
    }

    func send(click: FlicClick) {
        publisher.send(.clicked(click))
    }
}
