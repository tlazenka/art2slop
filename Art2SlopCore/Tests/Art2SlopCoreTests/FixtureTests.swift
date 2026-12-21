import Foundation
import Testing
@testable import Art2SlopCore

/// The fixtures that scripts/television_schema.py runs against its reference
/// store, run here against the Swift store and the platform's SQLite.
@Suite struct FixtureTests {
    @Test func fixturesAreBundled() {
        #expect(Fixtures.sqlFixtureNames().count >= 14)
        #expect(Fixtures.documentCaseNames().count >= 25)
    }

    @Test(arguments: Fixtures.sqlFixtureNames())
    func sqlFixture(_ name: String) async throws {
        let bundle = try SchemaBundle.module()
        let fixture = try Fixtures.resolved(try Fixtures.load(name), bundle: bundle)
        let store = try TelevisionStore(path: nil, schema: bundle, now: Date(timeIntervalSince1970: 0))
        try await store.runFixture(fixture)
    }

    @Test(arguments: Fixtures.documentCaseNames())
    func documentCase(_ name: String) throws {
        let fixture = try Fixtures.load(name)
        let parts = name.split(separator: "/")
        try #require(parts.count == 3)
        let schemaID = "urn:televisionblaster:\(parts[1]):1"
        let document = try #require(fixture["document"])
        let validator = JSONSchemaValidator(registry: try SchemaRegistry(bundle: try SchemaBundle.module()))
        let issues = validator.validate(document, schemaID: schemaID)
        if fixture["valid"] == .bool(true) {
            #expect(issues.isEmpty, "\(name): \(issues)")
        } else {
            #expect(!issues.isEmpty, "\(name) validated")
        }
    }

    @Test func bundledDefaultsValidateAndDecode() async throws {
        let store = try TelevisionStore()
        let rules = try await store.defaultDocument(PlaylistRules.self)
        #expect(rules.stop.afterItems == 3)
        #expect(rules.`repeat` == .playlist)
        let preferences = try await store.defaultDocument(NotificationPreferences.self)
        #expect(preferences.categories.count == NotificationPreferences.Category.allCases.count)
    }
}
