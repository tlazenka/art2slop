/// Reads the dictionary in file order. A quoted field may span several
/// physical lines, so each row carries its starting line for diagnostics.
enum CSVReader {
    struct Row {
        let line: Int
        let fields: [String]
    }

    static func read(_ text: String) throws -> [Row] {
        var input = text.unicodeScalars[...]
        var line = 1
        var rows: [Row] = []

        func take(_ scalar: Unicode.Scalar) -> Bool {
            guard input.first == scalar else { return false }
            input.removeFirst()
            return true
        }

        func newline() -> Bool {
            if take("\r") {
                _ = take("\n")
            } else if !take("\n") {
                return false
            }
            line += 1
            return true
        }

        _ = take("\u{FEFF}")
        while !input.isEmpty {
            if newline() { continue }
            let start = line
            var fields: [String] = []
            repeat {
                var field = ""
                if take("\"") {
                    let opening = line
                    while true {
                        if take("\"") {
                            guard take("\"") else { break }
                            field.append("\"")
                        } else if newline() {
                            field.append("\n")
                        } else if let scalar = input.popFirst() {
                            field.unicodeScalars.append(scalar)
                        } else {
                            throw SchemaError("line \(opening): unterminated quoted field")
                        }
                    }
                } else {
                    while let scalar = input.first, scalar != ",", scalar != "\r", scalar != "\n" {
                        guard scalar != "\"" else { throw SchemaError("line \(line): quote in unquoted field") }
                        field.unicodeScalars.append(input.removeFirst())
                    }
                }
                fields.append(field)
            } while take(",")
            guard input.isEmpty || newline() else {
                throw SchemaError("line \(line): unexpected text after closing quote")
            }
            rows.append(Row(line: start, fields: fields))
        }
        return rows
    }
}
