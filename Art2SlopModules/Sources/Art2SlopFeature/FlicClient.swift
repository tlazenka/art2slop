import Foundation

/// App-owned values keep vendor SDK types outside the application boundary.
struct FlicButton: Equatable, Sendable {
    let serialNumber: String
}

enum FlicButtonState: Equatable, Sendable, CustomStringConvertible {
    case initializing
    case scanning
    case ready(FlicButton)
    case error(String)

    var description: String {
        switch self {
        case .initializing: return "Scan not started"
        case .scanning: return "Scanning"
        case let .ready(button): return "Ready: \(button.serialNumber)"
        case let .error(message): return "Error: \(message)"
        }
    }

    var isScanning: Bool {
        if case .scanning = self { return true }
        return false
    }

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

struct FlicClick: Equatable, Sendable {
    let button: FlicButton
    let queued: Bool
    let age: Int
}

enum FlicEvent: Equatable, Sendable {
    case stateChanged(FlicButtonState)
    case clicked(FlicClick)
}

/// Each call creates one independently cancellable subscription. Register the
/// stream synchronously so an SDK event cannot fall between construction and
/// the consumer task's first suspension. Click events must not be coalesced.
@MainActor
protocol FlicClient: AnyObject {
    var state: FlicButtonState { get }
    func events() -> AsyncStream<FlicEvent>

    /// Starting an already active scan must not create another scan.
    func startScan()
    func cancelScan()
}

/// Optional controls for a simulator. Real device adapters need only FlicClient.
@MainActor
protocol FlicSimulation: FlicClient {
    var button: FlicButton { get }
    func completeScan()
    func simulateClick(queued: Bool, age: Int)
    func disconnect()
}
