import Testing
@testable import SchemaCodegen

@Suite struct JSONValueTests {
    @Test func keepsMemberOrderAndNumberText() throws {
        let value = try JSONValue.parse(#"{"b": 1.50, "a": [true, null, "x"], "c": -2e3, "d": {}}"#)
        #expect(value.members?.map(\.key) == ["b", "a", "c", "d"])
        #expect(value["b"] == .number("1.50"))
        #expect(value["a"] == .array([.bool(true), .null, .string("x")]))
        #expect(value["c"]?.number == "-2e3")
        #expect(value["d"] == .object([]))
    }

    @Test func decodesEscapesIncludingSurrogatePairs() throws {
        let value = try JSONValue.parse(#""tab\tquote\" slash\/ \u00e9 \ud83d\ude00""#)
        #expect(value == .string("tab\tquote\" slash/ é 😀"))
    }

    @Test func reportsADuplicateMemberAtItsLine() {
        do {
            _ = try JSONValue.parse("{\n  \"a\": 1,\n  \"a\": 2\n}")
            Issue.record("A duplicate member was accepted")
        } catch let error as JSONParseError {
            #expect(error.line == 3)
            #expect(error.column == 3)
            #expect(error.message.contains("duplicate"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test(arguments: ["", "{", "[1,]", "01", "\"\\x\"", "tru", "{\"a\" 1}", "1 2", "\"\u{01}\"", "\"\\ud800\"", "-"])
    func rejectsMalformedDocuments(_ text: String) {
        #expect(throws: JSONParseError.self) {
            try JSONValue.parse(text)
        }
    }
}
