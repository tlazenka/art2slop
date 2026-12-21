import Testing
@testable import SchemaCodegen

@Suite struct CSVReaderTests {
    @Test func readsSpreadsheetExportsAndTracksPhysicalLines() throws {
        let text = "\u{FEFF}event,description\r\n\r\nplay,\"Café, \"\"live\"\"\r\non TV\"\r\nstop,done\n"
        let rows = try CSVReader.read(text)
        #expect(rows.map(\.line) == [1, 3, 5])
        #expect(rows.map(\.fields) == [
            ["event", "description"],
            ["play", "Café, \"live\"\non TV"],
            ["stop", "done"],
        ])
    }

    @Test func skipsBlankLinesButKeepsEmptyFieldsAndSpaces() throws {
        let rows = try CSVReader.read("\n\"\"\n,,\n a ,\" b \",")
        #expect(rows.map(\.fields) == [[""], ["", "", ""], [" a ", " b ", ""]])
        #expect(try CSVReader.read("\u{FEFF}\r\n\n").isEmpty)
    }

    @Test func reportsMalformedQuotesAtTheSourceLine() {
        #expect(throws: SchemaError("line 2: quote in unquoted field")) {
            try CSVReader.read("event\npl\"ay")
        }
        #expect(throws: SchemaError("line 3: unexpected text after closing quote")) {
            try CSVReader.read("event,description\nplay,\"a\nb\" more")
        }
        #expect(throws: SchemaError("line 2: unterminated quoted field")) {
            try CSVReader.read("event,description\r\nplay,\"a\r\nb")
        }
    }
}
