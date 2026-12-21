import Observation
import StateBlaster

@StateMachine(mode: .transitionAuthority)
enum ButtonSetupState {
    @MachineState(initial: true, transitions: ["choosing", "connected", "failed"])
    case introduction

    @MachineState(transitions: ["connected", "failed"], back: "introduction")
    case choosing(button: FlicButton)

    @MachineState(transitions: ["introduction"])
    case failed(message: String)

    @MachineState
    case connected(button: FlicButton)
}

/// Each sheet has its own machine. The mock is shared with Settings and
/// playback, and only the choosing step owns a pending scan.
@MainActor
@Observable
@StateMachineModel(ButtonSetupState.self)
final class ButtonSetupModel {
    typealias Machine = ButtonSetupStateMachine
    private(set) var state = Machine.initialState()
    private let simulation: any FlicSimulation

    init(simulation: any FlicSimulation) {
        self.simulation = simulation
    }

    func findButton() {
        guard case let .introduction(witness) = state else { return }
        switch simulation.state {
        case let .ready(button):
            guard let authority = machine.authorizeConnectedFromIntroduction(using: witness) else { return }
            machine.state = .connected(consume authority, button: button)
        case .scanning:
            guard let authority = machine.authorizeFailedFromIntroduction(using: witness) else { return }
            machine.state = .failed(consume authority, message: "Another scan is in progress. Finish it before trying again.")
        case .initializing, .error:
            guard let authority = machine.authorizeChoosing(using: witness) else { return }
            simulation.startScan()
            machine.state = .choosing(consume authority, button: simulation.button)
        }
    }

    /// The confirmation belongs to the scan that displayed this button.
    /// Check its witness before allowing the mock to change connection state.
    func connect(using witness: Machine.StateWitness<Machine.Choosing>) {
        guard let authority = machine.authorizeConnectedFromChoosing(using: witness),
              case let .choosing(_, candidate) = state else { return }
        if simulation.state.isScanning { simulation.completeScan() }
        guard simulation.state == .ready(candidate) else {
            guard let failure = machine.authorizeFailedFromChoosing(using: witness) else { return }
            simulation.cancelScan()
            machine.state = .failed(consume failure, message: "The scan ended before the button could connect.")
            return
        }
        machine.state = .connected(consume authority)
    }

    func back() {
        guard case let .choosing(witness, _) = state,
              let authority = machine.authorizeBack(using: witness) else { return }
        simulation.cancelScan()
        machine.state = .back(consume authority)
    }

    func startOver() {
        guard case let .failed(witness, _) = state,
              let authority = machine.authorizeIntroduction(using: witness) else { return }
        machine.state = .introduction(consume authority)
    }
}
