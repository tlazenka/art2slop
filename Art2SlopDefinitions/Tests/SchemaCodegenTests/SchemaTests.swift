import Testing
@testable import SchemaCodegen

@Suite struct SchemaTests {
    static let shelves = """
    {
      "$id": "urn:test:shelves:1",
      "x-swift": { "name": "Shelves", "modelPrefix": "Stored" },
      "$defs": {
        "Shelf": {
          "type": "object",
          "required": ["name"],
          "properties": {
            "name": { "type": "string", "x-unique": true },
            "books": {
              "type": "array",
              "items": { "$ref": "#/$defs/Book" },
              "default": [],
              "x-relationship": { "inverse": "shelf", "orderBy": ["title"] }
            }
          }
        },
        "Book": {
          "type": "object",
          "required": ["title"],
          "properties": {
            "title": { "type": "string" },
            "pages": { "type": "integer", "default": 0 },
            "format": { "type": "string", "enum": ["paperback", "e-book"] },
            "subtitle": { "type": ["string", "null"] }
          }
        }
      }
    }
    """

    @Test func readsEntitiesAndPropertiesInDocumentOrder() throws {
        let schema = try SchemaDocument.parse(Self.shelves)
        #expect(schema.entities.map(\.name) == ["Shelf", "Book"])
        let book = try #require(schema.entity(named: "Book"))
        #expect(book.properties.map(\.name) == ["title", "pages", "format", "subtitle"])
        #expect(book.properties.map(\.isOptional) == [false, false, true, true])
        #expect(book.key == nil)
        #expect(schema.entity(named: "Shelf")?.key?.name == "name")
        #expect(Naming.caseName("e-book") == "eBook")
        #expect(Naming.caseName("default") == "`default`")
    }

    @Test func writesValuesWithDefaultsAndModelsWithInverses() throws {
        let schema = try SchemaDocument.parse(Self.shelves)
        let values = ValueEmitter(schema: schema, schemaPath: "shelves.json").file()
        #expect(values.contains("public struct Shelf: Codable, Hashable, Sendable, Identifiable {"))
        #expect(values.contains("public struct Book: Codable, Hashable, Sendable {"))
        #expect(values.contains("    public var books: [Book]\n"))
        #expect(values.contains("        case eBook = \"e-book\"\n"))
        #expect(values.contains("self.pages = try container.decodeIfPresent(Int.self, forKey: .pages) ?? 0"))
        #expect(values.contains("public init(title: String, pages: Int = 0, format: Format? = nil, subtitle: String? = nil)"))

        let models = ModelEmitter(schema: schema, schemaPath: "shelves.json").file()
        #expect(models.contains("        [StoredShelf.self, StoredBook.self]\n"))
        #expect(models.contains("    @Relationship(deleteRule: .nullify, inverse: \\StoredBook.shelf)\n    public var books: [StoredBook] = []\n"))
        #expect(models.contains("    /// The StoredShelf whose books include this one.\n    public var shelf: StoredShelf? = nil\n"))
        #expect(models.contains("            books: books.sorted { $0.title < $1.title }.map(\\.value)\n"))
        #expect(models.contains("            format: format.flatMap(Book.Format.init(rawValue:)),\n"))
        #expect(models.contains("    public init(title: String, pages: Int = 0, format: String? = nil, subtitle: String? = nil) {"))
    }

    /// One entity with the given property, and a Target entity to refer to.
    static func schema(property: String, required: [String] = [], target: String = #""title": {"type": "string"}"#) -> String {
        let requiredNames = required.map { "\"\($0)\"" }.joined(separator: ", ")
        return """
        {
          "$id": "urn:test:1",
          "x-swift": { "name": "Test", "modelPrefix": "Stored" },
          "$defs": {
            "Item": {
              "type": "object",
              "required": [\(requiredNames)],
              "properties": { \(property) }
            },
            "Target": { "type": "object", "properties": { \(target) } }
          }
        }
        """
    }

    @Test(arguments: [
        (SchemaTests.schema(property: ##""other": {"$ref": "#/$defs/Missing", "x-relationship": {"inverse": "item"}}"##), "not an entity"),
        (SchemaTests.schema(property: ##""target": {"$ref": "#/$defs/Target"}"##), "needs an x-relationship"),
        (SchemaTests.schema(property: ##""target": {"$ref": "#/$defs/Target", "x-relationship": {"inverse": "title"}}"##), "already has a property named title"),
        (SchemaTests.schema(property: #""name": {"type": "string", "x-unique": true}"#), "x-unique needs a required"),
        (SchemaTests.schema(property: #""name": {"type": "string", "unknownKeyword": 1}"#), "unknownKeyword is not supported"),
        (SchemaTests.schema(property: #""size": {"type": "integer", "format": "int64"}"#), "integer with format int64 is not supported"),
        (SchemaTests.schema(property: ##""targets": {"type": "array", "items": {"$ref": "#/$defs/Target"}, "x-relationship": {"inverse": "item", "orderBy": ["subtitle"]}}"##,
                target: #""subtitle": {"type": "string"}"#), "orderBy subtitle must be a non-optional"),
        (SchemaTests.schema(property: #""value": {"type": "string"}"#), "property name must be"),
        (SchemaTests.schema(property: #""count": {"type": "integer", "default": 1.5}"#), "default is not supported"),
    ])
    func rejectsWhatItCannotGenerate(_ text: String, _ message: String) {
        do {
            _ = try SchemaDocument.parse(text)
            Issue.record("Expected an error containing \"\(message)\"")
        } catch let error as SchemaError {
            #expect(error.message.contains(message), "\(error.message)")
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}
