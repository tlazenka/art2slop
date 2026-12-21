import Foundation

/// Persisted workflows. The algorithm matches scripts/television_schema.py:
/// in one IMMEDIATE transaction, a repeated command is reported as a
/// duplicate, a changed activation as stale and an undeclared event as
/// illegal, all without writing; otherwise the receipt and the transition's
/// declared GA4 events commit together.
extension TelevisionStore {
    public func createWorkflow<Definition: WorkflowDefinition>(
        _ definition: Definition.Type,
        instanceID: UUID = UUID(),
        subjectID: String?,
        context: JSONValue = .object([:]),
        at instant: Date = Date()
    ) throws -> WorkflowCreation {
        try createWorkflow(
            kind: Definition.kind, instanceID: instanceID.uuidString.lowercased(), subjectID: subjectID,
            incarnation: UUID().uuidString.lowercased(), context: context, atMicroseconds: unixMicroseconds(instant)
        )
    }

    public func workflow<Definition: WorkflowDefinition>(
        _ definition: Definition.Type,
        instanceID: String
    ) throws -> WorkflowSnapshot<Definition>? {
        let rows = try fetch(.workflowRead, ["instance_id": .text(instanceID)])
        guard !rows.rows.isEmpty else { return nil }
        return try Self.snapshot(Definition.self, rows.row(0))
    }

    /// The instance holding `definition`'s concurrency scope for `subjectID`.
    public func activeWorkflow<Definition: WorkflowDefinition>(
        _ definition: Definition.Type,
        subjectID: String?
    ) throws -> WorkflowSnapshot<Definition>? {
        let rows = try fetch(.workflowActive, [
            "kind": .text(Definition.kind), "subject_id": subjectID.map(SQLValue.text) ?? .null,
        ])
        guard !rows.rows.isEmpty else { return nil }
        return try Self.snapshot(Definition.self, rows.row(0))
    }

    /// Applies `event` if `witness` (or, when nil, the current row) is still
    /// the instance's activation. `analytics` must be exactly the events the
    /// transition declares, in order; they are written in the same transaction.
    public func applyWorkflow<Definition: WorkflowDefinition>(
        _ definition: Definition.Type,
        _ event: Definition.Event,
        instanceID: String,
        witness: WorkflowWitness? = nil,
        commandID: UUID = UUID(),
        context: JSONValue? = nil,
        analytics: [AnalyticsEvent] = [],
        at instant: Date = Date(),
        device: AnalyticsDevice
    ) throws -> WorkflowOutcome {
        try applyWorkflow(
            kind: Definition.kind, event: event.rawValue, instanceID: instanceID, witness: witness,
            commandID: commandID.uuidString.lowercased(), context: context, analytics: analytics,
            atMicroseconds: unixMicroseconds(instant), device: device
        )
    }

    // MARK: Untyped core, shared with the fixtures

    func createWorkflow(
        kind: String,
        instanceID: String,
        subjectID: String?,
        incarnation: String,
        context: JSONValue,
        atMicroseconds: Int64
    ) throws -> WorkflowCreation {
        try inTransaction {
            let changes = try run(.workflowCreate, [
                "instance_id": .text(instanceID), "kind": .text(kind),
                "subject_id": subjectID.map(SQLValue.text) ?? .null, "incarnation": .text(incarnation),
                "context_json": .text(context.canonicalText), "now_us": .integer(atMicroseconds),
            ])
            if changes == 1 {
                return .created(WorkflowWitness(instanceID: instanceID, incarnation: incarnation, revision: 0,
                                                state: try initialState(kind: kind)))
            }
            let active = try fetch(.workflowActive, [
                "kind": .text(kind), "subject_id": subjectID.map(SQLValue.text) ?? .null,
            ])
            guard let holder = active.values("instance_id").first?.string else { return .unknownKind }
            return .busy(holder: holder)
        }
    }

    /// `kind` nil accepts the instance's own kind (the fixtures name only the instance).
    func applyWorkflow(
        kind expectedKind: String?,
        event: String,
        instanceID: String,
        witness: WorkflowWitness?,
        commandID: String,
        context: JSONValue?,
        analytics: [AnalyticsEvent],
        atMicroseconds: Int64,
        device: AnalyticsDevice
    ) throws -> WorkflowOutcome {
        try inTransaction {
            let receipt = try fetch(.workflowReceiptForCommand, ["command_id": .text(commandID)])
            if let revision = receipt.values("revision").first?.int64 {
                return .duplicate(revision: revision)
            }
            let rows = try fetch(.workflowRead, ["instance_id": .text(instanceID)])
            guard !rows.rows.isEmpty else { return .missing }
            let row = rows.row(0)
            guard let kind = row["kind"].string,
                  let incarnation = row["incarnation"].string,
                  let state = row["state"].string,
                  let revision = row["revision"].int64 else {
                throw TelevisionStoreError.unexpectedResult("workflow \(instanceID) has an incomplete row")
            }
            if let expectedKind, expectedKind != kind {
                throw TelevisionStoreError.workflow("workflow \(instanceID) is a \(kind), not a \(expectedKind)")
            }
            let current = WorkflowWitness(instanceID: instanceID, incarnation: incarnation, revision: revision, state: state)
            if let witness, witness != current {
                return .stale(current: current)
            }
            let edge = try fetch(.workflowEdge, ["kind": .text(kind), "source": .text(state), "event": .text(event)])
            guard let destination = edge.values("destination").first?.string else { return .illegal }
            let declared = try fetch(.workflowTransitionEvents, [
                "kind": .text(kind), "source": .text(state), "event": .text(event),
            ]).values("event_name").compactMap { $0.string }
            let supplied = analytics.map { $0.name.rawValue }
            guard declared == supplied else {
                throw TelevisionStoreError.workflow(
                    "\(kind) \(state) --\(event)-> must write \(declared), not \(supplied)")
            }
            let changes = try run(.workflowApply, [
                "instance_id": .text(instanceID), "incarnation": .text(incarnation),
                "expected_revision": .integer(revision), "expected_state": .text(state), "event": .text(event),
                "command_id": .text(commandID), "occurred_us": .integer(atMicroseconds),
                "context_json": context.map { SQLValue.text($0.canonicalText) } ?? .null,
            ])
            guard changes == 1 else {
                throw TelevisionStoreError.unexpectedResult("workflow_apply wrote no receipt for a current witness")
            }
            for entry in analytics {
                try recordInTransaction(entry, atMicroseconds: atMicroseconds, device: device, engagementTimeMsec: nil)
            }
            return .applied(WorkflowWitness(instanceID: instanceID, incarnation: incarnation,
                                            revision: revision + 1, state: destination))
        }
    }

    private func initialState(kind: String) throws -> String {
        let rows = try rawQuery("SELECT initial_state FROM workflow_definition WHERE kind = '\(kind.replacingOccurrences(of: "'", with: "''"))'")
        guard let state = rows.values("initial_state").first?.string else {
            throw TelevisionStoreError.workflow("unknown workflow kind \(kind)")
        }
        return state
    }

    private static func snapshot<Definition: WorkflowDefinition>(
        _ definition: Definition.Type,
        _ row: SQLRow
    ) throws -> WorkflowSnapshot<Definition> {
        guard row["kind"].string == Definition.kind,
              let instanceID = row["instance_id"].string,
              let incarnation = row["incarnation"].string,
              let rawState = row["state"].string,
              let state = Definition.State(rawValue: rawState),
              let revision = row["revision"].int64,
              let contextText = row["context_json"].string,
              let created = row["created_us"].int64,
              let updated = row["updated_us"].int64 else {
            throw TelevisionStoreError.unexpectedResult("workflow row does not match \(Definition.kind)")
        }
        return WorkflowSnapshot(
            instanceID: instanceID, subjectID: row["subject_id"].string, incarnation: incarnation, state: state,
            revision: revision, context: try JSONValue.parse(contextText),
            createdMicroseconds: created, updatedMicroseconds: updated
        )
    }
}
