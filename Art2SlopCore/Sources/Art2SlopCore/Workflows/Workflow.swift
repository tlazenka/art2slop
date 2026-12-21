import Foundation

public enum WorkflowLifecycle: String, Sendable {
    case finite
    case cyclic
}

public enum WorkflowConcurrency: String, Sendable {
    case single
    case perSubject = "per_subject"
    case unbounded
}

public enum WorkflowSubject: String, Sendable {
    case media
    case playlist
    case bedtimeSchedule = "bedtime_schedule"
    case noSubject = "none"
}

public enum WorkflowTone: String, Sendable {
    case neutral
    case active
    case success
    case warning
    case failure
}

public enum WorkflowEventRole: String, Sendable {
    case primary
    case secondary
    case destructive
    /// From a system observation; never offered as a button.
    case automatic
}

/// The x-ui label of a state, for generated status rows.
public struct WorkflowStatePresentation: Equatable, Sendable {
    public let label: String
    public let systemImage: String?
    public let tone: WorkflowTone

    public init(label: String, systemImage: String?, tone: WorkflowTone) {
        self.label = label
        self.systemImage = systemImage
        self.tone = tone
    }
}

/// The x-ui label of a transition, for generated buttons.
public struct WorkflowEventPresentation: Equatable, Sendable {
    public let label: String
    public let role: WorkflowEventRole
    public let systemImage: String?

    public init(label: String, role: WorkflowEventRole, systemImage: String?) {
        self.label = label
        self.role = role
        self.systemImage = systemImage
    }
}

/// A state machine generated from workflows/<kind>.workflow.json. The same
/// definition seeds workflow_transition, so the database rejects every edge
/// this type does not declare.
public protocol WorkflowDefinition: Sendable {
    associatedtype State: RawRepresentable & CaseIterable & Hashable & Sendable where State.RawValue == String
    associatedtype Event: RawRepresentable & CaseIterable & Hashable & Sendable where Event.RawValue == String

    static var kind: String { get }
    static var version: Int { get }
    static var lifecycle: WorkflowLifecycle { get }
    static var concurrency: WorkflowConcurrency { get }
    static var subject: WorkflowSubject { get }
    static var initialState: State { get }
    static var terminalStates: Set<State> { get }

    static func destination(from state: State, on event: Event) -> State?
    static func emittedEvents(from state: State, on event: Event) -> [AnalyticsEventName]
    static func presentation(of state: State) -> WorkflowStatePresentation
    static func presentation(from state: State, on event: Event) -> WorkflowEventPresentation?
}

extension WorkflowDefinition {
    /// Events with a declared transition from `state`, in declaration order.
    public static func availableEvents(from state: State) -> [Event] {
        Event.allCases.filter { destination(from: state, on: $0) != nil }
    }

    public static func isTerminal(_ state: State) -> Bool {
        terminalStates.contains(state)
    }
}

/// The facts a caller observed and that a transition must still find current.
public struct WorkflowWitness: Equatable, Hashable, Codable, Sendable {
    public let instanceID: String
    public let incarnation: String
    public let revision: Int64
    public let state: String

    public init(instanceID: String, incarnation: String, revision: Int64, state: String) {
        self.instanceID = instanceID
        self.incarnation = incarnation
        self.revision = revision
        self.state = state
    }
}

/// One persisted instance, read from a single consistent row.
public struct WorkflowSnapshot<Definition: WorkflowDefinition>: Sendable {
    public let instanceID: String
    public let subjectID: String?
    public let incarnation: String
    public let state: Definition.State
    public let revision: Int64
    public let context: JSONValue
    public let createdMicroseconds: Int64
    public let updatedMicroseconds: Int64

    public var witness: WorkflowWitness {
        WorkflowWitness(instanceID: instanceID, incarnation: incarnation, revision: revision, state: state.rawValue)
    }

    public var isTerminal: Bool { Definition.isTerminal(state) }
}

public enum WorkflowCreation: Equatable, Sendable {
    case created(WorkflowWitness)
    /// The kind's concurrency scope is held by this instance.
    case busy(holder: String)
    case unknownKind
}

public enum WorkflowOutcome: Equatable, Sendable {
    /// The receipt committed; the witness is the successor activation.
    case applied(WorkflowWitness)
    /// The instance moved on since the caller's observation; nothing changed.
    case stale(current: WorkflowWitness)
    /// The event is not declared from the current state; nothing changed.
    case illegal
    /// This command already committed (a retry); nothing changed.
    case duplicate(revision: Int64)
    case missing
}
