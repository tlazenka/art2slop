import Foundation

/// A .fig is a ZIP with a canvas.fig entry. Store the small entries directly,
/// so exporting from the editor needs neither a helper process nor a package.
enum FigArchive {
    static func zip(_ entries: [(String, Data)]) throws -> Data {
        var file = Data()
        var directory = Data()
        for (path, bytes) in entries {
            let name = Data(path.utf8)
            guard let offset = UInt32(exactly: file.count), let size = UInt32(exactly: bytes.count) else {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            var header = Data()
            header.littleEndian(UInt16(20)) // ZIP 2.0
            header.littleEndian(UInt32(0)) // no flags, stored
            header.littleEndian(UInt32(0x00210000)) // 1980-01-01, deterministic
            header.littleEndian(crc32(bytes))
            header.littleEndian(size)
            header.littleEndian(size)
            header.littleEndian(UInt16(name.count))
            header.littleEndian(UInt16(0))

            file.littleEndian(UInt32(0x04034b50))
            file.append(header)
            file.append(name)
            file.append(bytes)

            directory.littleEndian(UInt32(0x02014b50))
            directory.littleEndian(UInt16(20))
            directory.append(header)
            directory.append(Data(count: 10)) // no comment or attributes
            directory.littleEndian(offset)
            directory.append(name)
        }
        guard let offset = UInt32(exactly: file.count) else { throw CocoaError(.fileWriteOutOfSpace) }
        file.append(directory)
        file.littleEndian(UInt32(0x06054b50))
        file.littleEndian(UInt32(0))
        file.littleEndian(UInt16(entries.count))
        file.littleEndian(UInt16(entries.count))
        file.littleEndian(UInt32(directory.count))
        file.littleEndian(offset)
        file.littleEndian(UInt16(0))
        return file
    }

    private static func crc32(_ bytes: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xedb88320)
            }
        }
        return ~crc
    }
}

extension Data {
    mutating func littleEndian<T: FixedWidthInteger>(_ number: T) {
        Swift.withUnsafeBytes(of: number.littleEndian) { append(contentsOf: $0) }
    }

    /// Each Kiwi chunk is a raw DEFLATE stream. RFC 1951 stored blocks
    /// have a 16-bit length followed by its one's complement.
    mutating func appendChunk(_ payload: Data) throws {
        let limit = Int(UInt16.max)
        let count = payload.count + 5 * ((payload.count + limit - 1) / limit)
        guard let length = UInt32(exactly: count) else { throw CocoaError(.fileWriteOutOfSpace) }
        littleEndian(length)
        for start in stride(from: 0, to: payload.count, by: limit) {
            let end = Swift.min(start + limit, payload.count)
            append(end == payload.count ? 1 : 0)
            littleEndian(UInt16(end - start))
            littleEndian(~UInt16(end - start))
            append(payload[start..<end])
        }
    }
}
