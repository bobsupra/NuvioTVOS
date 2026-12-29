import Foundation
import Testing
import AetherLibavcodec
import AetherLibavutil

/// Proves the TrueHD parser times the first unit after a seek by its own position
/// (build.sh `patch_ffmpeg_mlp_parser_resync`, AetherEngine issue 1406).
///
/// A Matroska block holds many TrueHD units of 40 samples, and the parser can only start at a
/// major sync. Stock FFmpeg gives that sync the block's timestamp, although the units dropped
/// before it belong there, so sound plays early until the next seek.
struct MLPParserResyncTests {

    /// Three plain units, a major sync unit and one more plain unit: 48 kHz stereo silence from
    /// FFmpeg's own TrueHD encoder.
    private static let plainUnit: [UInt8] = [0xf0, 0x05, 0x02, 0x30, 0x60, 0x02, 0x40, 0x00, 0xe9, 0x1d]
    private static let syncUnit: [UInt8] = [
        0xe0, 0x28, 0x02, 0x58, 0xf8, 0x72, 0x6f, 0xba, 0x00, 0x50, 0xa0, 0x01, 0xb7, 0x52, 0x00, 0x00,
        0x00, 0x00, 0x8c, 0x7f, 0x10, 0x14, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x34, 0x28,
        0x20, 0x17, 0xf1, 0xea, 0x02, 0x80, 0x01, 0x10, 0x00, 0x00, 0x00, 0x01, 0x08, 0x40, 0x00, 0x00,
        0x00, 0x03, 0xf8, 0x82, 0x04, 0x80, 0x01, 0x03, 0x20, 0x00, 0x40, 0x80, 0x00, 0x24, 0x40, 0x31,
        0xd4, 0x74, 0x02, 0x00, 0x00, 0x06, 0x3a, 0x8e, 0x80, 0x40, 0x00, 0x00, 0x80, 0x00, 0x72, 0x80,
    ]

    /// The timestamps of the units the parser returns for one block at `pts`.
    private static func parse(_ block: [UInt8], pts: Int64) throws -> [Int64] {
        let parser = try #require(av_parser_init(AV_CODEC_ID_TRUEHD))
        defer { av_parser_close(parser) }
        var context = avcodec_alloc_context3(avcodec_find_decoder(AV_CODEC_ID_TRUEHD))
        defer { avcodec_free_context(&context) }
        let ctx = try #require(context)
        ctx.pointee.pkt_timebase = AVRational(num: 1, den: 48_000)

        var times: [Int64] = []
        var padded = block + [UInt8](repeating: 0, count: Int(AV_INPUT_BUFFER_PADDING_SIZE))
        padded.withUnsafeMutableBufferPointer { buffer in
            var at = 0, first = true, idle = 0
            while at < block.count {
                var out: UnsafeMutablePointer<UInt8>?
                var outSize: Int32 = 0
                let used = av_parser_parse2(parser, ctx, &out, &outSize, buffer.baseAddress! + at,
                                            Int32(block.count - at), first ? pts : Int64.min,
                                            first ? pts : Int64.min, 0)
                first = false
                // One step without progress is normal: that is the parser finding the sync.
                idle = used > 0 || outSize > 0 ? 0 : idle + 1
                guard idle < 2 else { break }
                if outSize > 0, parser.pointee.pts != Int64.min { times.append(parser.pointee.pts) }
                at += Int(used)
            }
        }
        return times
    }

    @Test("a block that starts with a major sync keeps its timestamp")
    func syncFirst() throws {
        #expect(try Self.parse(Self.syncUnit + Self.plainUnit, pts: 48_000).first == 48_000)
    }

    @Test("units dropped before the major sync move its timestamp")
    func droppedUnitsCount() throws {
        let block = Self.plainUnit + Self.plainUnit + Self.plainUnit + Self.syncUnit + Self.plainUnit
        // Stock FFmpeg answers 48000, three units of 40 samples early.
        #expect(try Self.parse(block, pts: 48_000).first == 48_000 + 3 * 40)
    }

    @Test("a sync lost inside a block does not send the time back to the block's start")
    func lossInsideABlock() throws {
        var broken = Self.plainUnit
        broken[0] = 0xe0  // the parity nibble
        let block = Self.syncUnit + Self.plainUnit + Self.plainUnit + broken + Self.plainUnit
            + Self.syncUnit + Self.plainUnit
        let times = try Self.parse(block, pts: 48_000)
        // Three units are out, the broken one starts at +120. The rest behind it cannot be counted
        // unit by unit, so the second sync (at +200) may come out a little early, never before +120.
        #expect(times.count == 2)
        #expect(times.first == 48_000)
        #expect((48_000 + 120 ... 48_000 + 200).contains(times.last ?? 0))
    }
}
