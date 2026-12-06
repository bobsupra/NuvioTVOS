import Compression
import Foundation

/// Unpacks a plain ZIP (stored and deflated entries, no ZIP64, no encryption) into a folder:
/// the CS3Bridge runtime Nuvio downloads. Paths that would leave the folder are refused.
enum CS3Zip {
    static func extract(_ data: Data, to folder: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let end = endOfCentralDirectory(in: data),
              let count = u16(data, end + 10),
              let directoryOffset = u32(data, end + 16), directoryOffset != 0xFFFF_FFFF else {
            throw CS3Error("The runtime is not a ZIP Nuvio can read.")
        }
        var offset = Int(directoryOffset)
        for _ in 0..<Int(count) {
            guard u32(data, offset) == 0x0201_4B50,
                  let flags = u16(data, offset + 8),
                  let method = u16(data, offset + 10),
                  let compressed = u32(data, offset + 20),
                  let size = u32(data, offset + 24),
                  let nameLength = u16(data, offset + 28),
                  let extraLength = u16(data, offset + 30),
                  let commentLength = u16(data, offset + 32),
                  let localOffset = u32(data, offset + 42),
                  let nameData = slice(data, offset + 46, Int(nameLength)) else {
                throw CS3Error("The runtime's ZIP directory is damaged.")
            }
            offset += 46 + Int(nameLength) + Int(extraLength) + Int(commentLength)
            let path = String(decoding: nameData, as: UTF8.self)
            let parts = path.split(separator: "/").map(String.init)
            guard !path.hasPrefix("/"), !parts.contains(".."), !parts.isEmpty else { continue }
            if path.hasPrefix("__MACOSX/") { continue }
            let destination = parts.reduce(folder) { $0.appendingPathComponent($1) }
            if path.hasSuffix("/") {
                try files.createDirectory(at: destination, withIntermediateDirectories: true)
                continue
            }
            guard flags & 1 == 0, method == 0 || method == 8,
                  size != 0xFFFF_FFFF, compressed != 0xFFFF_FFFF else {
                throw CS3Error("The runtime's ZIP has an entry Nuvio can't read: \(path)")
            }
            guard let content = entryData(data, localOffset: Int(localOffset), method: method,
                                          compressed: Int(compressed), size: Int(size)) else {
                throw CS3Error("The runtime's ZIP entry \(path) is damaged.")
            }
            try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: destination)
        }
    }

    private static func endOfCentralDirectory(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let lowest = max(0, data.count - 22 - 65_535)
        var offset = data.count - 22
        while offset >= lowest {
            if u32(data, offset) == 0x0605_4B50 { return offset }
            offset -= 1
        }
        return nil
    }

    private static func entryData(_ data: Data, localOffset: Int, method: UInt16, compressed: Int, size: Int) -> Data? {
        guard u32(data, localOffset) == 0x0403_4B50,
              let nameLength = u16(data, localOffset + 26),
              let extraLength = u16(data, localOffset + 28),
              let packed = slice(data, localOffset + 30 + Int(nameLength) + Int(extraLength), compressed) else {
            return nil
        }
        if method == 0 { return packed.count == size ? packed : nil }
        return inflate(packed, size: size)
    }

    /// Raw DEFLATE (what a ZIP holds; Apple's ZLIB is raw DEFLATE without a header).
    private static func inflate(_ input: Data, size: Int) -> Data? {
        if size == 0 { return Data() }
        guard !input.isEmpty else { return nil }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) -> Int in
            input.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let destination = out.bindMemory(to: UInt8.self).baseAddress,
                      let base = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(destination, size, base, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written == size ? output : nil
    }

    private static func slice(_ data: Data, _ offset: Int, _ length: Int) -> Data? {
        guard offset >= 0, length >= 0, offset <= data.count - length else { return nil }
        let start = data.startIndex + offset
        return data.subdata(in: start..<(start + length))
    }

    private static func u16(_ data: Data, _ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let start = data.startIndex + offset
        return UInt16(data[start]) | UInt16(data[start + 1]) << 8
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let start = data.startIndex + offset
        return UInt32(data[start]) | UInt32(data[start + 1]) << 8 | UInt32(data[start + 2]) << 16 | UInt32(data[start + 3]) << 24
    }
}
