import Foundation
import Testing
@testable import Art2SlopCore

/// The generated Swift and the generated reference data come from the same JSON;
/// these tests read both back at runtime so a stale generation cannot ship.
@Suite struct GeneratedDriftTests {
    private func definitionRows<D: WorkflowDefinition>(_ definition: D.Type) -> (states: Set<String>, terminal: Set<String>, edges: Set<String>) {
        var edges: Set<String> = []
        for state in D.State.allCases {
            for event in D.Event.allCases {
                guard let destination = D.destination(from: state, on: event) else { continue }
                let emitted = D.emittedEvents(from: state, on: event).map(\.rawValue).joined(separator: ",")
                edges.insert("\(state.rawValue) --\(event.rawValue)-> \(destination.rawValue) [\(emitted)]")
                #expect(D.presentation(from: state, on: event) != nil, "\(D.kind) \(state.rawValue) \(event.rawValue) has no x-ui")
            }
        }
        return (
            Set(D.State.allCases.map(\.rawValue)),
            Set(D.terminalStates.map(\.rawValue)),
            edges
        )
    }

    private func databaseRows(_ store: TelevisionStore, kind: String) async throws -> (states: Set<String>, terminal: Set<String>, edges: Set<String>) {
        let quoted = "'\(kind)'"
        let states = try await store.rawQuery("SELECT state, is_terminal FROM workflow_state WHERE kind = \(quoted)")
        let transitions = try await store.rawQuery(
            "SELECT source, event, destination FROM workflow_transition WHERE kind = \(quoted)")
        let emitted = try await store.rawQuery(
            "SELECT source, event, event_name FROM workflow_transition_event WHERE kind = \(quoted) ORDER BY source, event, ordinal")
        var emittedByEdge: [String: [String]] = [:]
        for row in emitted.records {
            emittedByEdge["\(row["source"].string ?? "") \(row["event"].string ?? "")", default: []]
                .append(row["event_name"].string ?? "")
        }
        let edges = Set(transitions.records.map { row -> String in
            let source = row["source"].string ?? ""
            let event = row["event"].string ?? ""
            let names = emittedByEdge["\(source) \(event)", default: []].joined(separator: ",")
            return "\(source) --\(event)-> \(row["destination"].string ?? "") [\(names)]"
        })
        return (
            Set(states.records.compactMap { $0["state"].string }),
            Set(states.records.filter { $0["is_terminal"].int64 == 1 }.compactMap { $0["state"].string }),
            edges
        )
    }

    private func compare<D: WorkflowDefinition>(_ definition: D.Type, in store: TelevisionStore) async throws {
        let generated = definitionRows(D.self)
        let stored = try await databaseRows(store, kind: D.kind)
        #expect(generated.states == stored.states, "\(D.kind) states")
        #expect(generated.terminal == stored.terminal, "\(D.kind) terminal states")
        #expect(generated.edges == stored.edges, "\(D.kind) transitions")
        let definitionRow = try await store.rawQuery(
            "SELECT version, lifecycle, concurrency, subject, initial_state FROM workflow_definition WHERE kind = '\(D.kind)'")
        let row = try #require(definitionRow.records.first)
        #expect(row["version"].int64 == Int64(D.version))
        #expect(row["lifecycle"].string == D.lifecycle.rawValue)
        #expect(row["concurrency"].string == D.concurrency.rawValue)
        #expect(row["subject"].string == D.subject.rawValue)
        #expect(row["initial_state"].string == D.initialState.rawValue)
    }

    @Test func workflowsMatchTheReferenceData() async throws {
        let store = try TelevisionStore()
        try await compare(SleepSessionWorkflow.self, in: store)
        try await compare(TranscriptionWorkflow.self, in: store)
        try await compare(BedtimeAlarmWorkflow.self, in: store)
        try await compare(HealthSyncWorkflow.self, in: store)
        let kinds = try await store.rawQuery("SELECT kind FROM workflow_definition ORDER BY kind")
        #expect(kinds.values("kind").compactMap(\.string) == WorkflowCatalog.kinds.sorted())
    }

    @Test func analyticsCatalogMatchesTheReferenceData() async throws {
        let store = try TelevisionStore()
        let events = try await store.rawQuery(
            "SELECT event_name, origin, is_action FROM ga_event_catalog WHERE deprecated = 0 ORDER BY event_name")
        #expect(events.values("event_name").compactMap(\.string) == AnalyticsEventName.allCases.map(\.rawValue).sorted())
        for row in events.records {
            let name = try #require(row["event_name"].string.flatMap(AnalyticsEventName.init(rawValue:)))
            #expect(row["origin"].string == name.origin.rawValue, "\(name.rawValue) origin")
            #expect(row["is_action"].int64 == (name.isAction ? 1 : 0), "\(name.rawValue) is_action")
        }
        let parameters = try await store.rawQuery(
            "SELECT event_name, key, value_type, required FROM ga_event_catalog_param ORDER BY event_name, key")
        var stored: [String: Set<String>] = [:]
        for row in parameters.records {
            let required = row["required"].int64 == 1 ? "required" : "optional"
            stored[row["event_name"].string ?? "", default: []]
                .insert("\(row["key"].string ?? "") \(row["value_type"].string ?? "") \(required)")
        }
        for name in AnalyticsEventName.allCases {
            let generated = Set((name.parameters + AnalyticsEventName.automaticParameters).map {
                "\($0.key) \($0.type.rawValue) \($0.required ? "required" : "optional")"
            })
            #expect(stored[name.rawValue] ?? [] == generated, "\(name.rawValue) parameters")
        }
    }

    @Test func manifestNamesEveryBundledSQLFile() throws {
        let bundle = try SchemaBundle.module()
        for statement in NamedStatement.allCases {
            let text = try bundle.text(statement.resource)
            #expect(Self.placeholders(in: text) == statement.parameterNames, "\(statement.rawValue)")
        }
        for query in NamedQuery.allCases {
            let text = try bundle.text(query.resource)
            #expect(Self.placeholders(in: text) == query.parameterNames, "\(query.rawValue)")
        }
        for migration in SchemaManifest.migrations {
            let text = try bundle.text(migration.resource)
            #expect(!text.isEmpty, "\(migration.name)")
        }
    }

    /// :name placeholders outside comments and string literals, as parameter_names
    /// in scripts/television_schema.py finds them.
    static func placeholders(in sql: String) -> Set<String> {
        var names: Set<String> = []
        let characters = Array(sql.unicodeScalars)
        var index = 0
        func isIdentifier(_ scalar: Unicode.Scalar) -> Bool {
            scalar == "_" || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
        }
        while index < characters.count {
            let scalar = characters[index]
            if scalar == "-", index + 1 < characters.count, characters[index + 1] == "-" {
                while index < characters.count, characters[index] != "\n" { index += 1 }
            } else if scalar == "/", index + 1 < characters.count, characters[index + 1] == "*" {
                index += 2
                while index + 1 < characters.count, !(characters[index] == "*" && characters[index + 1] == "/") { index += 1 }
                index += 2
            } else if scalar == "'" || scalar == "\"" {
                index += 1
                while index < characters.count, characters[index] != scalar { index += 1 }
                index += 1
            } else if scalar == ":", index + 1 < characters.count, isIdentifier(characters[index + 1]),
                      !("0"..."9").contains(characters[index + 1]),
                      index == 0 || !(characters[index - 1] == ":" || isIdentifier(characters[index - 1])) {
                var end = index + 1
                while end < characters.count, isIdentifier(characters[end]) { end += 1 }
                var name = ""
                name.unicodeScalars.append(contentsOf: characters[(index + 1)..<end])
                names.insert(name)
                index = end
            } else {
                index += 1
            }
        }
        return names
    }
}
