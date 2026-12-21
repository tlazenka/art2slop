import Foundation

/// The subset of the Figma Kiwi wire format used for editable x-ui frames.
/// See https://openpencil.dev/reference/file-format. Field numbers and enum
/// values follow fig.kiwi, so a decoder can use the embedded or full schema.
struct KiwiCanvas {
    enum Kind: Int, CaseIterable {
        case document = 1, canvas = 2, frame = 4, rectangle = 10, text = 13
    }
    enum Scroll: UInt8 { case horizontal = 1, vertical = 2 }

    private var records = Data()
    private var count = 0

    @discardableResult
    mutating func add(
        _ kind: Kind, _ name: String, parent: Int? = nil,
        x: Int = 0, y: Int = 0, width: Int = 0, height: Int = 0,
        fill: Int? = nil, radius: Int = 0, scroll: Scroll? = nil,
        text: String? = nil, size: Int = 16, bold: Bool = false
    ) -> Int {
        // A single session. Sequential local ids also give every sibling
        // a unique, lexicographically ordered fractional position.
        let id = count
        count += 1
        records.append(contentsOf: [1, 0])
        records.uint(id)
        records.append(contentsOf: [2, 0]) // CREATED
        if let parent {
            records.append(contentsOf: [3, 0])
            records.uint(parent)
            records.string(String(format: "%010d!", id))
        }
        records.append(contentsOf: [4, UInt8(kind.rawValue), 5])
        records.string(name)
        records.append(contentsOf: [6, 1, 8]) // visible, opacity
        records.floats(1)
        if width > 0 {
            records.append(11)
            records.floats(Float(width), Float(height))
        }
        records.append(12)
        records.floats(1, 0, Float(x), 0, 1, Float(y))
        if radius > 0 {
            records.append(20)
            records.floats(Float(radius))
        }
        if let fill {
            records.append(contentsOf: [38, 1, 1, 0, 2]) // one SOLID paint
            records.floats(Float(fill >> 16) / 255, Float((fill >> 8) & 255) / 255, Float(fill & 255) / 255, 1)
            records.append(3)
            records.floats(1)
            records.append(contentsOf: [4, 1, 0])
        }
        if let text {
            let style = bold ? "Bold" : "Regular"
            records.append(21)
            records.floats(Float(size))
            records.append(41)
            records.string("Inter")
            records.string(style)
            records.string("Inter-" + style)
            records.append(contentsOf: [42, 1])
            records.string(text)
            records.append(0)
        }
        if let scroll {
            records.append(contentsOf: [115, 0]) // frameMaskDisabled = false
            records.uint(159)
            records.append(scroll.rawValue)
        }
        records.append(0)
        return id
    }

    func encode() throws -> Data {
        var message = Data([1, 1, 2, 0, 4]) // NODE_CHANGES, session 0, nodeChanges array
        message.uint(count)
        message.append(records)
        message.append(0)

        var canvas = Data("fig-kiwi".utf8)
        canvas.littleEndian(UInt32(101))
        try canvas.appendChunk(Self.schema)
        try canvas.appendChunk(message)
        return canvas
    }

    /// Kiwi embeds its type table in every file. Struct fields use declaration
    /// order, messages use explicit tags, and zero terminates each message.
    private static let schema: Data = {
        enum KindCode: UInt8 { case enumeration, structure, message }
        typealias Field = (name: String, type: String, tag: Int)
        let definitions: [(String, KindCode, [Field])] = [
            ("MessageType", .enumeration, [("NODE_CHANGES", "", 1)]),
            ("NodePhase", .enumeration, [("CREATED", "", 0)]),
            ("NodeType", .enumeration, Kind.allCases.map { (String(describing: $0).uppercased(), "", $0.rawValue) }),
            ("PaintType", .enumeration, [("SOLID", "", 0)]),
            ("ScrollDirection", .enumeration, [("HORIZONTAL", "", 1), ("VERTICAL", "", 2)]),
            ("GUID", .structure, [("sessionID", "uint", 1), ("localID", "uint", 2)]),
            ("ParentIndex", .structure, [("guid", "GUID", 1), ("position", "string", 2)]),
            ("Vector", .structure, [("x", "float", 1), ("y", "float", 2)]),
            ("Matrix", .structure, [
                ("m00", "float", 1), ("m01", "float", 2), ("m02", "float", 3),
                ("m10", "float", 4), ("m11", "float", 5), ("m12", "float", 6),
            ]),
            ("Color", .structure, [("r", "float", 1), ("g", "float", 2), ("b", "float", 3), ("a", "float", 4)]),
            ("Paint", .message, [
                ("type", "PaintType", 1), ("color", "Color", 2), ("opacity", "float", 3), ("visible", "bool", 4),
            ]),
            ("FontName", .structure, [("family", "string", 1), ("style", "string", 2), ("postscript", "string", 3)]),
            ("TextData", .message, [("characters", "string", 1)]),
            ("NodeChange", .message, [
                ("guid", "GUID", 1), ("phase", "NodePhase", 2), ("parentIndex", "ParentIndex", 3),
                ("type", "NodeType", 4), ("name", "string", 5), ("visible", "bool", 6), ("opacity", "float", 8),
                ("size", "Vector", 11), ("transform", "Matrix", 12), ("cornerRadius", "float", 20),
                ("fontSize", "float", 21), ("fillPaints", "Paint[]", 38),
                ("fontName", "FontName", 41), ("textData", "TextData", 42),
                ("frameMaskDisabled", "bool", 115), ("scrollDirection", "ScrollDirection", 159),
            ]),
            ("Message", .message, [("type", "MessageType", 1), ("sessionID", "uint", 2), ("nodeChanges", "NodeChange[]", 4)]),
        ]
        // Zigzag encoding maps primitive types to odd numbers, references
        // to even numbers. The type of an enum member is ignored.
        var types = ["": 0, "bool": 1, "uint": 7, "float": 9, "string": 11]
        for (i, definition) in definitions.enumerated() { types[definition.0] = 2 * i }
        var result = Data()
        result.uint(definitions.count)
        for (name, kind, fields) in definitions {
            result.string(name)
            result.append(kind.rawValue)
            result.uint(fields.count)
            for (label, type, tag) in fields {
                result.string(label)
                let array = type.hasSuffix("[]")
                result.uint(types[array ? String(type.dropLast(2)) : type]!)
                result.append(array ? 1 : 0)
                result.uint(tag)
            }
        }
        return result
    }()
}

private extension Data {
    mutating func uint(_ value: Int) {
        var number = value
        while number >= 128 {
            append(UInt8(number & 127) | 128)
            number >>= 7
        }
        append(UInt8(number))
    }

    mutating func string(_ text: String) {
        append(contentsOf: text.replacingOccurrences(of: "\0", with: "�").utf8)
        append(0)
    }

    /// Kiwi rotates the exponent into the low byte and shortens zero to one byte.
    mutating func floats(_ values: Float...) {
        for value in values {
            if value == 0 { append(0) }
            else { littleEndian((value.bitPattern << 9) | (value.bitPattern >> 23)) }
        }
    }
}
