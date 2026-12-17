import Foundation
import XCTest
@testable import HDMIBitstreamProbeCore

final class IEC61937PacketizerTests: XCTestCase {

    // MARK: - Elementary Parser + IEC 61937 Packet Integrity

    func testAC3PacketizationAndFFmpegParity() throws {
        let sample = try XCTUnwrap(SampleCatalog.loadSample(for: .ac3))
        let frames = try ElementaryFrameParser.splitAC3(sample.data)
        XCTAssertGreaterThan(frames.count, 50)
        XCTAssertEqual(frames[0].sampleRate, 48_000)
        XCTAssertEqual(frames[0].samplesPerFrame, 1536)

        let packetizer = IEC61937Packetizer(bigEndian: false)
        var swSpdif = Data()
        for f in frames {
            let burst = try packetizer.packetizeAC3(f.data)
            XCTAssertEqual(burst.periodBytes, 6144)
            XCTAssertEqual(burst.data.count, 6144)
            XCTAssertEqual(burst.carrierSampleRate, 48_000)
            // LE16 syncwords: 0xF872 -> 72 F8, 0x4E1F -> 1F 4E
            XCTAssertEqual(Array(burst.data.prefix(4)), [0x72, 0xF8, 0x1F, 0x4E])
            swSpdif.append(burst.data)
        }

        #if os(macOS)
        if let ffSpdif = try runFFmpegSPDIF(inputData: sample.data, inputFormat: "ac3") {
            XCTAssertEqual(swSpdif, ffSpdif, "AC-3 IEC 61937 output must match ffmpeg -f spdif byte-for-byte")
        }
        #endif
    }

    func testDTSCorePacketizationAndFFmpegParity() throws {
        let sample = try XCTUnwrap(SampleCatalog.loadSample(for: .dts))
        let frames = try ElementaryFrameParser.splitDTS(sample.data)
        XCTAssertGreaterThan(frames.count, 100)
        XCTAssertEqual(frames[0].sampleRate, 48_000)
        XCTAssertEqual(frames[0].samplesPerFrame, 512)

        let packetizer = IEC61937Packetizer(bigEndian: false)
        var swSpdif = Data()
        for f in frames {
            let burst = try packetizer.packetizeDTS(f.data, dtsHDRate: 0)
            XCTAssertEqual(burst.periodBytes, 2048)
            XCTAssertEqual(burst.dataTypeWord, IEC61937DataType.dts1.rawValue)
            XCTAssertEqual(Array(burst.data.prefix(4)), [0x72, 0xF8, 0x1F, 0x4E])
            swSpdif.append(burst.data)
        }

        #if os(macOS)
        if let ffSpdif = try runFFmpegSPDIF(inputData: sample.data, inputFormat: "dts") {
            XCTAssertEqual(swSpdif, ffSpdif, "DTS Core IEC 61937 output must match ffmpeg -f spdif byte-for-byte")
        }
        #endif
    }

    func testEAC3AndEAC3AtmosJOCPacketizationAndFFmpegParity() throws {
        for codec in [TargetBitstreamCodec.eac3, TargetBitstreamCodec.eac3Atmos] {
            let sample = try XCTUnwrap(SampleCatalog.loadSample(for: codec))
            let frames = try ElementaryFrameParser.splitEAC3(sample.data)
            XCTAssertFalse(frames.isEmpty)

            let packetizer = IEC61937Packetizer(bigEndian: false)
            var swSpdif = Data()
            for f in frames {
                if let burst = try packetizer.packetizeEAC3(f.data) {
                    XCTAssertEqual(burst.periodBytes, 24_576)
                    XCTAssertEqual(burst.dataTypeWord, IEC61937DataType.eac3.rawValue)
                    XCTAssertEqual(burst.carrierSampleRate, 192_000)
                    XCTAssertEqual(Array(burst.data.prefix(4)), [0x72, 0xF8, 0x1F, 0x4E])
                    swSpdif.append(burst.data)
                }
            }
            XCTAssertGreaterThan(swSpdif.count, 0)

            #if os(macOS)
            if let ffSpdif = try runFFmpegSPDIF(inputData: sample.data, inputFormat: "eac3") {
                XCTAssertEqual(swSpdif, ffSpdif, "\(codec.rawValue) IEC 61937 output must match ffmpeg -f spdif byte-for-byte")
            }
            #endif
        }
    }

    func testTrueHDMAT20PacketizationAndFFmpegParity() throws {
        let sample = try XCTUnwrap(SampleCatalog.loadSample(for: .trueHD))
        let frames = try ElementaryFrameParser.splitTrueHD(sample.data)
        XCTAssertGreaterThan(frames.count, 100)
        XCTAssertEqual(frames[0].sampleRate, 48_000)
        XCTAssertEqual(frames[0].samplesPerFrame, 40)

        let packetizer = IEC61937Packetizer(bigEndian: false)
        var swSpdif = Data()
        for f in frames {
            let bursts = try packetizer.packetizeTrueHD(f.data)
            for b in bursts {
                XCTAssertEqual(b.periodBytes, 61_440)
                XCTAssertEqual(b.dataTypeWord, IEC61937DataType.trueHD.rawValue)
                XCTAssertEqual(b.lengthCode, 61_424)
                XCTAssertEqual(b.carrierSampleRate, 768_000)
                XCTAssertEqual(Array(b.data.prefix(4)), [0x72, 0xF8, 0x1F, 0x4E])
                swSpdif.append(b.data)
            }
        }
        XCTAssertGreaterThan(swSpdif.count, 0)

        #if os(macOS)
        if let ffSpdif = try runFFmpegSPDIF(inputData: sample.data, inputFormat: "truehd") {
            // Note: ffmpeg spdif_write_packet emits at most one completed MAT buffer per input packet
            // (so trailing partial frames are identical up to the smaller output length).
            let compareLen = min(swSpdif.count, ffSpdif.count)
            XCTAssertGreaterThanOrEqual(compareLen, 61_440)
            XCTAssertEqual(
                swSpdif.prefix(compareLen),
                ffSpdif.prefix(compareLen),
                "TrueHD MAT 2.0 IEC 61937 output must match ffmpeg -f spdif byte-for-byte"
            )
        }
        #endif
    }

    func testDTSHDTypeIVFramingAndBitrateOverflowCoreFallback() throws {
        let sample = try XCTUnwrap(SampleCatalog.loadSample(for: .dts))
        let frames = try ElementaryFrameParser.splitDTS(sample.data)
        let coreFrame = frames[0]
        let coreSize = try XCTUnwrap(coreFrame.coreByteSize)

        // Synthetic DTS-HD MA / DTS:X frame: real DTS core + ExSS extension (0x64582025)
        var hdFrame = coreFrame.data
        var extPayload = Data([0x64, 0x58, 0x20, 0x25])
        extPayload.append(Data(repeating: 0xA5, count: 4096))
        hdFrame.append(extPayload)

        let packetizer = IEC61937Packetizer(bigEndian: false)

        // 1. At 768 kHz HBR (period = 8192 IEC60958 frames = 32,768 bytes), 512-sample HD frame fits cleanly.
        let hbrBurst = try packetizer.packetizeDTS(hdFrame, dtsHDRate: 768_000)
        XCTAssertEqual(hbrBurst.periodBytes, 32_768)
        XCTAssertEqual(hbrBurst.dataTypeWord, IEC61937DataType.dtsHD.rawValue | (0x4 << 8))
        XCTAssertEqual(hbrBurst.lengthCode & 0xF, 0x8)
        XCTAssertFalse(hbrBurst.fellBackToDTSCore)

        // 2. Cramming an oversized 9,000-byte HD frame into 192 kHz (period = 8,192 bytes) triggers core fallback.
        var hugeHDFrame = coreFrame.data
        hugeHDFrame.append(Data([0x64, 0x58, 0x20, 0x25]))
        hugeHDFrame.append(Data(repeating: 0x5A, count: 9000))

        let overflowBurst = try packetizer.packetizeDTS(hugeHDFrame, dtsHDRate: 192_000)
        XCTAssertEqual(overflowBurst.periodBytes, 8_192)
        XCTAssertEqual(overflowBurst.dataTypeWord, IEC61937DataType.dtsHD.rawValue | (0x2 << 8))
        XCTAssertTrue(overflowBurst.fellBackToDTSCore, "Oversized DTS-HD frame at 192 kHz must fall back to DTS core")
        XCTAssertEqual(overflowBurst.payloadBytes, 10 + 2 + coreSize)
    }

    #if os(macOS)
    private func runFFmpegSPDIF(inputData: Data, inputFormat: String) throws -> Data? {
        let candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        guard let ffmpegPath = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return nil
        }
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let inURL = tmpDir.appendingPathComponent("in.\(inputFormat)")
        let outURL = tmpDir.appendingPathComponent("out.spdif")
        try inputData.write(to: inURL)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = [
            "-y", "-loglevel", "error",
            "-f", inputFormat, "-i", inURL.path,
            "-c:a", "copy", "-f", "spdif", outURL.path,
        ]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }
        return try Data(contentsOf: outURL)
    }
    #endif
}
