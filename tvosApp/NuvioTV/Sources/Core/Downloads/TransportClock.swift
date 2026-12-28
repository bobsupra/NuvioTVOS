import Foundation

/// Moves the times in a channel's packets (MPEG-TS). After a dropped line a channel goes on at a
/// later time, or from zero when the provider started it again, and a player then leaves out all
/// until the times fit. What came after is moved to the moment the line dropped.
struct TransportClock {
    static let packet = 188
    /// Times have 33 bits and count 90 000 a second.
    private static let wrap: UInt64 = 1 << 33

    private let shift: UInt64
    /// How many bytes of `before` are whole packets.
    let whole: Int

    /// nil when one of them has no clock: `before` is the end of what there is, `after` the
    /// beginning of what follows.
    init?(before: Data, after: Data) {
        var last: [Int: UInt64] = [:], first: (channel: Int, time: UInt64)?
        whole = before.withUnsafeBytes { bytes in
            Self.walk(bytes) { if let time = Self.clock(bytes, $0) { last[Self.channel(bytes, $0)] = time } }
        }
        _ = after.withUnsafeBytes { bytes in
            Self.walk(bytes) { if first == nil, let time = Self.clock(bytes, $0) { first = (Self.channel(bytes, $0), time) } }
        }
        guard let first, let end = last[first.channel] ?? last.values.first else { return nil }
        // The next one would have come within a tenth of a second.
        shift = (end + 9_000 + Self.wrap - first.time) % Self.wrap
    }

    /// Gives back how many bytes are done. The rest is the beginning of the next packet.
    func move(_ data: inout Data) -> Int {
        data.withUnsafeMutableBytes { bytes in
            Self.walk(UnsafeRawBufferPointer(bytes)) { packet in
                if let time = Self.clock(UnsafeRawBufferPointer(bytes), packet) {
                    let new = (time + shift) % Self.wrap
                    for (index, bits) in [25, 17, 9, 1].enumerated() { bytes[packet + 6 + index] = UInt8(truncatingIfNeeded: new >> UInt64(bits)) }
                    bytes[packet + 10] = UInt8(new & 1) << 7 | bytes[packet + 10] & 0x7F
                }
                let times = Self.times(UnsafeRawBufferPointer(bytes), packet)
                if let shown = times.shown { moveTime(bytes, shown) }
                if let decoded = times.decoded { moveTime(bytes, decoded) }
            }
        }
    }

    private func moveTime(_ bytes: UnsafeMutableRawBufferPointer, _ at: Int) {
        let time = UInt64(bytes[at] >> 1 & 7) << 30 | UInt64(bytes[at + 1]) << 22 | UInt64(bytes[at + 2] >> 1) << 15
            | UInt64(bytes[at + 3]) << 7 | UInt64(bytes[at + 4] >> 1)
        let new = (time + shift) % Self.wrap
        bytes[at] = bytes[at] & 0xF1 | UInt8(new >> 30) << 1
        bytes[at + 1] = UInt8(truncatingIfNeeded: new >> 22)
        bytes[at + 2] = UInt8(truncatingIfNeeded: new >> 15) << 1 | bytes[at + 2] & 1
        bytes[at + 3] = UInt8(truncatingIfNeeded: new >> 7)
        bytes[at + 4] = UInt8(truncatingIfNeeded: new) << 1 | bytes[at + 4] & 1
    }

    private static func walk(_ bytes: UnsafeRawBufferPointer, _ visit: (Int) -> Void) -> Int {
        var at = 0
        while at + packet <= bytes.count {
            guard bytes[at] == 0x47, at + packet == bytes.count || bytes[at + packet] == 0x47 else {
                at += 1
                continue
            }
            visit(at)
            at += packet
        }
        return at
    }

    private static func channel(_ bytes: UnsafeRawBufferPointer, _ packet: Int) -> Int {
        Int(bytes[packet + 1] & 0x1F) << 8 | Int(bytes[packet + 2])
    }

    /// The programme's clock, which only some packets carry.
    private static func clock(_ bytes: UnsafeRawBufferPointer, _ packet: Int) -> UInt64? {
        guard bytes[packet + 3] & 0x20 != 0, bytes[packet + 4] >= 7, bytes[packet + 5] & 0x10 != 0 else { return nil }
        return UInt64(bytes[packet + 6]) << 25 | UInt64(bytes[packet + 7]) << 17 | UInt64(bytes[packet + 8]) << 9
            | UInt64(bytes[packet + 9]) << 1 | UInt64(bytes[packet + 10] >> 7)
    }

    /// Where a packet that begins a picture or a piece of sound says when to show and to decode it.
    private static func times(_ bytes: UnsafeRawBufferPointer, _ packet: Int) -> (shown: Int?, decoded: Int?) {
        guard bytes[packet + 1] & 0x40 != 0, bytes[packet + 3] & 0xC0 == 0, bytes[packet + 3] & 0x10 != 0 else { return (nil, nil) }
        let start = packet + 4 + (bytes[packet + 3] & 0x20 != 0 ? 1 + Int(bytes[packet + 4]) : 0), end = packet + Self.packet
        guard start + 14 <= end, bytes[start] == 0, bytes[start + 1] == 0, bytes[start + 2] == 1,
              // These kinds have no times.
              ![0xBC, 0xBE, 0xBF, 0xF0, 0xF1, 0xF2, 0xF8, 0xFF].contains(bytes[start + 3]),
              bytes[start + 6] & 0xC0 == 0x80, bytes[start + 7] & 0x80 != 0 else { return (nil, nil) }
        return (start + 9, bytes[start + 7] & 0x40 != 0 && start + 19 <= end ? start + 14 : nil)
    }
}
