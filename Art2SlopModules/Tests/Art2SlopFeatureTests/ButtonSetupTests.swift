import XCTest
@testable import Art2SlopFeature

final class ButtonSetupTests: XCTestCase {
    @MainActor
    func testConnectsTheButtonShownForConfirmation() async {
        let client = MockFlicClient(serialNumber: "LIVING-ROOM")
        let model = ButtonSetupModel(simulation: client)
        XCTAssertEqual(model.state.kind, .introduction)

        model.findButton()
        guard case let .choosing(witness, candidate) = model.state else {
            return XCTFail("Expected a button to confirm")
        }
        XCTAssertEqual(candidate, client.button)
        XCTAssertEqual(client.state, .scanning)

        model.connect(using: witness)
        guard case let .connected(_, button) = model.state else {
            return XCTFail("Expected a successful connection")
        }
        XCTAssertEqual(button, candidate)
        XCTAssertEqual(client.state, .ready(button))
    }

    @MainActor
    func testBackCancelsDiscoveryAndAnOldConfirmationCannotCompleteTheNextScan() async {
        let client = MockFlicClient()
        let model = ButtonSetupModel(simulation: client)
        model.findButton()
        guard case let .choosing(first, _) = model.state else { return XCTFail("Expected first scan") }
        model.back()
        XCTAssertEqual(model.state.kind, .introduction)
        XCTAssertEqual(client.state, .initializing)

        model.findButton()
        guard case let .choosing(second, _) = model.state else { return XCTFail("Expected second scan") }
        model.connect(using: first)
        XCTAssertEqual(client.state, .scanning)
        XCTAssertEqual(model.state.kind, .choosing)
        model.connect(using: second)
        XCTAssertEqual(client.state, .ready(client.button))
        XCTAssertEqual(model.state.kind, .connected)
    }

    @MainActor
    func testInterruptedDiscoveryCanStartOver() async {
        let client = MockFlicClient()
        let model = ButtonSetupModel(simulation: client)
        model.findButton()
        guard case let .choosing(first, _) = model.state else { return XCTFail("Expected a scan") }
        client.cancelScan()
        model.connect(using: first)
        XCTAssertEqual(model.state.kind, .failed)
        XCTAssertEqual(client.state, .initializing)

        model.startOver()
        XCTAssertEqual(model.state.kind, .introduction)
        model.findButton()
        guard case let .choosing(retry, _) = model.state else { return XCTFail("Expected another scan") }
        model.connect(using: retry)
        XCTAssertEqual(model.state.kind, .connected)
        XCTAssertEqual(client.state, .ready(client.button))
    }

    @MainActor
    func testAnAlreadyConnectedButtonSkipsDiscovery() async {
        let client = MockFlicClient()
        client.startScan()
        client.completeScan()
        let model = ButtonSetupModel(simulation: client)
        model.findButton()
        XCTAssertEqual(model.state.kind, .connected)
        XCTAssertEqual(client.state, .ready(client.button))
    }

    @MainActor
    func testSetupLeavesAnotherScanAlone() async {
        let client = MockFlicClient()
        client.startScan()
        let model = ButtonSetupModel(simulation: client)
        model.findButton()
        XCTAssertEqual(model.state.kind, .failed)
        model.back()
        XCTAssertEqual(client.state, .scanning)
    }
}
