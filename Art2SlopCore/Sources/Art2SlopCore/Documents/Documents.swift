import Foundation

/// A Codable type generated from a document schema (see Documents.generated.swift).
public protocol SchemaDocument: Codable, Equatable, Sendable {
    static var schemaID: String { get }
}

/// Documents are validated against their JSON Schema before every write;
/// SQL keeps only the relational minimum (valid JSON, version 1).
extension TelevisionStore {
    public func schemaRegistry() throws -> SchemaRegistry {
        if let cachedRegistry { return cachedRegistry }
        let registry = try SchemaRegistry(bundle: schema)
        cachedRegistry = registry
        return registry
    }

    public func validate(_ document: JSONValue, schemaID: String) throws -> [ValidationIssue] {
        JSONSchemaValidator(registry: try schemaRegistry()).validate(document, schemaID: schemaID)
    }

    /// The form x-ui describes for a document schema.
    public func form(for schemaID: String) throws -> FormDescriptor {
        try FormDescriptor(schemaID: schemaID, registry: try schemaRegistry())
    }

    public func defaultDocument<Document: SchemaDocument>(_ type: Document.Type) throws -> Document {
        guard let resource = SchemaManifest.defaultDocuments[Document.schemaID] else {
            throw TelevisionStoreError.missingResource("defaults for \(Document.schemaID)")
        }
        return try decodeValidated(try schema.json(resource), as: Document.self)
    }

    /// The saved settings document, or the bundled default.
    public func settings<Document: SchemaDocument>(_ type: Document.Type) throws -> Document {
        let rows = try fetch(.settingsRead, ["schema_id": .text(Document.schemaID)])
        guard let text = rows.values("body_json").first?.string else { return try defaultDocument(Document.self) }
        return try decodeValidated(try JSONValue.parse(text), as: Document.self)
    }

    public func saveSettings<Document: SchemaDocument>(_ document: Document, at instant: Date = Date()) throws {
        let body = try validated(document)
        try runInTransaction(.settingsSave, [
            "schema_id": .text(Document.schemaID), "body_json": .text(body.canonicalText),
            "now_us": .integer(unixMicroseconds(instant)),
        ])
    }

    /// Creates or replaces a saved playlist.
    public func savePlaylist(
        id: String,
        name: String,
        mediaIDs: [String],
        rules: PlaylistRules,
        at instant: Date = Date()
    ) throws {
        let body = try validated(rules)
        try runInTransaction(.playlistSave, [
            "playlist_id": .text(id), "name": .text(name), "rules_json": .text(body.canonicalText),
            "now_us": .integer(unixMicroseconds(instant)),
            "media_ids_json": .text(JSONValue.array(mediaIDs.map(JSONValue.string)).canonicalText),
        ])
    }

    /// Replaces the selection queue ("select videos, then play") and returns its playlist ID.
    @discardableResult
    public func replaceQueue(
        mediaIDs: [String],
        rules: PlaylistRules,
        name: String = "Selection",
        at instant: Date = Date()
    ) throws -> String {
        let body = try validated(rules)
        return try inTransaction {
            try run(.queueReplace, [
                "playlist_id": .text(UUID().uuidString.lowercased()), "name": .text(name),
                "rules_json": .text(body.canonicalText), "now_us": .integer(unixMicroseconds(instant)),
                "media_ids_json": .text(JSONValue.array(mediaIDs.map(JSONValue.string)).canonicalText),
            ])
            guard let id = try fetch(.queuePlaylist).values("playlist_id").first?.string else {
                throw TelevisionStoreError.unexpectedResult("queue_replace left no queue")
            }
            return id
        }
    }

    public func playlistRules(playlistID: String) throws -> PlaylistRules? {
        let rows = try fetch(.playlistRead, ["playlist_id": .text(playlistID)])
        guard let text = rows.values("rules_json").first?.string else { return nil }
        return try decodeValidated(try JSONValue.parse(text), as: PlaylistRules.self)
    }

    private func validated<Document: SchemaDocument>(_ document: Document) throws -> JSONValue {
        let value = try JSONValue(encoding: document)
        let issues = try validate(value, schemaID: Document.schemaID)
        guard issues.isEmpty else {
            throw TelevisionStoreError.invalidDocument(schemaID: Document.schemaID, issues: issues.map(\.description))
        }
        return value
    }

    private func decodeValidated<Document: SchemaDocument>(_ value: JSONValue, as type: Document.Type) throws -> Document {
        let issues = try validate(value, schemaID: Document.schemaID)
        guard issues.isEmpty else {
            throw TelevisionStoreError.invalidDocument(schemaID: Document.schemaID, issues: issues.map(\.description))
        }
        return try value.decode(Document.self)
    }
}
