import Foundation

/// Parsed elementary audio frame ready for IEC 61937 / MAT 2.0 encapsulation or direct submission.
public struct ElementaryFrame: Sendable, Equatable {
    public let data: Data
    public let sampleRate: Int
    public let samplesPerFrame: Int
    public let coreByteSize: Int?
    public let notes: String?

    public init(
        data: Data,
        sampleRate: Int,
        samplesPerFrame: Int,
        coreByteSize: Int? = nil,
        notes: String? = nil
    ) {
        self.data = data
        self.sampleRate = sampleRate
        self.samplesPerFrame = samplesPerFrame
        self.coreByteSize = coreByteSize
        self.notes = notes
    }
}

public enum ElementaryFrameParserError: Error, LocalizedError, Sendable {
    case emptyInput
    case invalidSyncWord(String)
    case truncatedFrame(offset: Int, expected: Int, available: Int)
    case unsupportedHeader(String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Elementary bitstream data is empty."
        case .invalidSyncWord(let msg):
            return "Invalid elementary syncword: \(msg)"
        case .truncatedFrame(let offset, let expected, let available):
            return "Truncated frame at byte \(offset): expected \(expected) bytes, only \(available) available."
        case .unsupportedHeader(let msg):
            return "Unsupported elementary header: \(msg)"
        }
    }
}

/// Zero-dependency elementary bitstream frame splitters for AC-3, E-AC-3, DTS/DTS-HD, and Dolby TrueHD.
public enum ElementaryFrameParser {

    // MARK: - AC-3 (ATSC A/52)

    /// ATSC A/52 Table 5.18 frame size in 16-bit words indexed by [fscod][frmsizecod].
    private static let ac3FrameSizeWords: [[Int]] = [
        // 48 kHz (fscod = 0)
        [64, 64, 80, 80, 96, 96, 112, 112, 128, 128, 160, 160, 192, 192, 224, 224,
         256, 256, 320, 320, 384, 384, 448, 448, 512, 512, 640, 640, 768, 768,
         896, 896, 1024, 1024, 1152, 1152, 1280, 1280],
        // 44.1 kHz (fscod = 1)
        [69, 70, 87, 88, 104, 105, 121, 122, 139, 140, 174, 175, 208, 209, 243, 244,
         278, 279, 348, 349, 417, 418, 487, 488, 557, 558, 696, 697, 835, 836,
         975, 976, 1114, 1115, 1253, 1254, 1393, 1394],
        // 32 kHz (fscod = 2)
        [96, 96, 120, 120, 144, 144, 168, 168, 192, 192, 240, 240, 288, 288, 336, 336,
         384, 384, 480, 480, 576, 576, 672, 672, 768, 768, 960, 960, 1152, 1152,
         1344, 1344, 1536, 1536, 1728, 1728, 1920, 1920],
    ]

    private static let ac3SampleRates = [48_000, 44_100, 32_000]

    public static func splitAC3(_ data: Data) throws -> [ElementaryFrame] {
        guard !data.isEmpty else { throw ElementaryFrameParserError.emptyInput }
        let bytes = [UInt8](data)
        var frames: [ElementaryFrame] = []
        var offset = 0

        while offset + 7 <= bytes.count {
            guard bytes[offset] == 0x0B && bytes[offset + 1] == 0x77 else {
                throw ElementaryFrameParserError.invalidSyncWord(
                    String(format: "AC-3 expected 0x0B77 at %d, got 0x%02X%02X", offset, bytes[offset], bytes[offset + 1])
                )
            }
            let fscod = Int((bytes[offset + 4] >> 6) & 0x03)
            let frmsizecod = Int(bytes[offset + 4] & 0x3F)
            let bsid = Int((bytes[offset + 5] >> 3) & 0x1F)
            guard bsid <= 10 else {
                throw ElementaryFrameParserError.unsupportedHeader("bsid=\(bsid) is E-AC-3, not AC-3")
            }
            guard fscod < 3, frmsizecod < ac3FrameSizeWords[fscod].count else {
                throw ElementaryFrameParserError.unsupportedHeader("fscod=\(fscod) frmsizecod=\(frmsizecod)")
            }
            let frameBytes = ac3FrameSizeWords[fscod][frmsizecod] * 2
            guard offset + frameBytes <= bytes.count else { break }
            frames.append(ElementaryFrame(
                data: Data(bytes[offset..<(offset + frameBytes)]),
                sampleRate: ac3SampleRates[fscod],
                samplesPerFrame: 1536
            ))
            offset += frameBytes
        }
        guard !frames.isEmpty else {
            throw ElementaryFrameParserError.truncatedFrame(offset: 0, expected: 7, available: bytes.count)
        }
        return frames
    }

    // MARK: - E-AC-3 (ATSC A/52 Annex E, including dependent substreams & JOC)

    /// Splits an E-AC-3 elementary stream into syncframes (grouping dependent substreams with their
    /// independent substream 0 so each returned `ElementaryFrame` represents one complete E-AC-3 AU).
    public static func splitEAC3(_ data: Data) throws -> [ElementaryFrame] {
        guard !data.isEmpty else { throw ElementaryFrameParserError.emptyInput }
        let bytes = [UInt8](data)
        var rawSyncframes: [(bytes: ArraySlice<UInt8>, strmtyp: Int, sampleRate: Int, numBlocks: Int)] = []
        var offset = 0

        let blockCounts = [1, 2, 3, 6]

        while offset + 6 <= bytes.count {
            guard bytes[offset] == 0x0B && bytes[offset + 1] == 0x77 else {
                throw ElementaryFrameParserError.invalidSyncWord(
                    String(format: "E-AC-3 expected 0x0B77 at %d, got 0x%02X%02X", offset, bytes[offset], bytes[offset + 1])
                )
            }
            let bsid = Int((bytes[offset + 5] >> 3) & 0x1F)
            if bsid <= 10 {
                // Embedded AC-3 core frame inside E-AC-3 stream
                let fscod = Int((bytes[offset + 4] >> 6) & 0x03)
                let frmsizecod = Int(bytes[offset + 4] & 0x3F)
                guard fscod < 3, frmsizecod < ac3FrameSizeWords[fscod].count else {
                    throw ElementaryFrameParserError.unsupportedHeader("AC-3 core fscod=\(fscod) frmsizecod=\(frmsizecod)")
                }
                let frameBytes = ac3FrameSizeWords[fscod][frmsizecod] * 2
                guard offset + frameBytes <= bytes.count else { break }
                rawSyncframes.append((bytes[offset..<(offset + frameBytes)], 0, ac3SampleRates[fscod], 6))
                offset += frameBytes
            } else {
                let strmtyp = Int((bytes[offset + 2] >> 6) & 0x03)
                let frmsiz = (Int(bytes[offset + 2] & 0x07) << 8) | Int(bytes[offset + 3])
                let frameBytes = (frmsiz + 1) * 2
                let fscod = Int((bytes[offset + 4] >> 6) & 0x03)
                let sampleRate: Int
                let numBlocks: Int
                if fscod == 3 {
                    let fscod2 = Int((bytes[offset + 4] >> 4) & 0x03)
                    let halfRates = [24_000, 22_050, 16_000]
                    sampleRate = fscod2 < 3 ? halfRates[fscod2] : 48_000
                    numBlocks = 6
                } else {
                    sampleRate = ac3SampleRates[fscod]
                    let numblkscod = Int((bytes[offset + 4] >> 4) & 0x03)
                    numBlocks = blockCounts[numblkscod]
                }
                guard offset + frameBytes <= bytes.count else { break }
                rawSyncframes.append((bytes[offset..<(offset + frameBytes)], strmtyp, sampleRate, numBlocks))
                offset += frameBytes
            }
        }

        // Merge dependent substreams (strmtyp == 1) onto the immediately preceding independent frame.
        var frames: [ElementaryFrame] = []
        var pendingData = Data()
        var pendingRate = 48_000
        var pendingSamples = 1536

        for sf in rawSyncframes {
            if sf.strmtyp == 1 && !pendingData.isEmpty {
                pendingData.append(contentsOf: sf.bytes)
            } else {
                if !pendingData.isEmpty {
                    frames.append(ElementaryFrame(
                        data: pendingData,
                        sampleRate: pendingRate,
                        samplesPerFrame: pendingSamples
                    ))
                }
                pendingData = Data(sf.bytes)
                pendingRate = sf.sampleRate
                pendingSamples = sf.numBlocks * 256
            }
        }
        if !pendingData.isEmpty {
            frames.append(ElementaryFrame(
                data: pendingData,
                sampleRate: pendingRate,
                samplesPerFrame: pendingSamples
            ))
        }

        guard !frames.isEmpty else {
            throw ElementaryFrameParserError.truncatedFrame(offset: 0, expected: 6, available: bytes.count)
        }
        return frames
    }

    // MARK: - DTS Core & DTS-HD (ETSI TS 102 114)

    public static let dtsSampleRates: [Int] = [
        0, 8_000, 16_000, 32_000, 0, 0, 11_025, 22_050,
        44_100, 0, 0, 12_000, 24_000, 48_000, 0, 0,
    ]

    public static let dtsSyncCoreBE: UInt32 = 0x7FFE_8001
    public static let dtsSyncCoreLE: UInt32 = 0xFE7F_0180
    public static let dtsSyncCore14BE: UInt32 = 0x1FFF_E800
    public static let dtsSyncCore14LE: UInt32 = 0xFF1F_00E8
    public static let dtsSyncExSS: UInt32 = 0x6458_2025

    /// Splits a DTS or DTS-HD (Core + ExSS/XLL/DTS:X extension) elementary stream into access units.
    public static func splitDTS(_ data: Data) throws -> [ElementaryFrame] {
        guard data.count >= 10 else {
            throw ElementaryFrameParserError.truncatedFrame(offset: 0, expected: 10, available: data.count)
        }
        let bytes = [UInt8](data)
        var frames: [ElementaryFrame] = []
        var offset = 0

        while offset + 10 <= bytes.count {
            let sync = readBE32(bytes, offset)
            guard sync == dtsSyncCoreBE else {
                throw ElementaryFrameParserError.invalidSyncWord(
                    String(format: "DTS expected 0x7FFE8001 at %d, got 0x%08X", offset, sync)
                )
            }
            let nblks = (Int(readBE16(bytes, offset + 4)) >> 2) & 0x7F
            let blocks = nblks + 1
            let coreSize = ((Int(readBE24(bytes, offset + 5)) >> 4) & 0x3FFF) + 1
            let sfreqIdx = Int((bytes[offset + 8] >> 2) & 0x0F)
            let sampleRate = dtsSampleRates[sfreqIdx]
            guard sampleRate > 0 else {
                throw ElementaryFrameParserError.unsupportedHeader("Unknown DTS sfreq index \(sfreqIdx)")
            }
            guard offset + coreSize <= bytes.count else { break }

            var totalSize = coreSize
            // Check if an ExSS (DTS-HD MA / HR / DTS:X) extension substream immediately follows the core.
            let exssOffset = offset + coreSize
            if exssOffset + 10 <= bytes.count && readBE32(bytes, exssOffset) == dtsSyncExSS {
                let isBlownUpHeader = (bytes[exssOffset + 5] & 0x20) != 0
                let exssSize: Int
                if isBlownUpHeader {
                    // 20-bit nuExSSFrameDurationCode / frame size in 20-bit header variant (bytes 7..9)
                    let bits = (Int(bytes[exssOffset + 6] & 0x0F) << 16)
                        | (Int(bytes[exssOffset + 7]) << 8)
                        | Int(bytes[exssOffset + 8])
                    exssSize = ((bits >> 0) & 0xFFFFF) + 1
                } else {
                    // Standard 16-bit ExSS size: 1 bit bHeaderSizeType=0, 8-bit header size, 16-bit exss size
                    let raw = (Int(bytes[exssOffset + 6] & 0x0F) << 12)
                        | (Int(bytes[exssOffset + 7]) << 4)
                        | Int((bytes[exssOffset + 8] >> 4) & 0x0F)
                    exssSize = raw + 1
                }
                if exssSize > 0 && exssOffset + exssSize <= bytes.count {
                    totalSize += exssSize
                } else {
                    // Scan forward to next core syncword if ExSS header bit layout varies (e.g. multi-asset DTS:X)
                    var scan = exssOffset + 4
                    while scan + 4 <= bytes.count {
                        if readBE32(bytes, scan) == dtsSyncCoreBE {
                            totalSize = scan - offset
                            break
                        }
                        scan += 1
                    }
                    if scan + 4 > bytes.count {
                        totalSize = bytes.count - offset
                    }
                }
            }

            frames.append(ElementaryFrame(
                data: Data(bytes[offset..<(offset + totalSize)]),
                sampleRate: sampleRate,
                samplesPerFrame: blocks * 32,
                coreByteSize: coreSize,
                notes: totalSize > coreSize ? "core=\(coreSize)B + hd=\(totalSize - coreSize)B" : "core=\(coreSize)B"
            ))
            offset += totalSize
        }

        guard !frames.isEmpty else {
            throw ElementaryFrameParserError.truncatedFrame(offset: 0, expected: 10, available: bytes.count)
        }
        return frames
    }

    // MARK: - Dolby TrueHD / MLP

    /// Splits a raw TrueHD/MLP elementary stream into individual access units.
    /// Every TrueHD access unit starts with a 4-byte header whose lower 12 bits of bytes 0..1 encode
    /// the access unit length in 16-bit words (`auBytes = ((b0 & 0x0F) << 8 | b1) * 2`).
    public static func splitTrueHD(_ data: Data) throws -> [ElementaryFrame] {
        guard data.count >= 10 else {
            throw ElementaryFrameParserError.truncatedFrame(offset: 0, expected: 10, available: data.count)
        }
        let bytes = [UInt8](data)
        var frames: [ElementaryFrame] = []
        var offset = 0
        var currentSampleRate = 48_000
        var currentSamplesPerFrame = 40

        while offset + 4 <= bytes.count {
            let auWords = (Int(bytes[offset] & 0x0F) << 8) | Int(bytes[offset + 1])
            let auBytes = auWords * 2
            guard auBytes >= 4 else {
                throw ElementaryFrameParserError.unsupportedHeader("TrueHD AU word length \(auWords) at offset \(offset)")
            }
            guard offset + auBytes <= bytes.count else { break }

            // Check for major sync word (0xF8726FBA for TrueHD, 0xF8726FBB for MLP) at byte +4.
            var isMajorSync = false
            if auBytes >= 10,
               bytes[offset + 4] == 0xF8,
               bytes[offset + 5] == 0x72,
               bytes[offset + 6] == 0x6F,
               (bytes[offset + 7] == 0xBA || bytes[offset + 7] == 0xBB) {
                isMajorSync = true
                let rateBits: UInt8 = bytes[offset + 7] == 0xBA ? (bytes[offset + 8] >> 4) : (bytes[offset + 9] >> 4)
                let baseRate = (rateBits & 0x08) != 0 ? 44_100 : 48_000
                let mult = 1 << Int(rateBits & 0x03)
                currentSampleRate = baseRate * mult
                currentSamplesPerFrame = 40 * mult
            }

            frames.append(ElementaryFrame(
                data: Data(bytes[offset..<(offset + auBytes)]),
                sampleRate: currentSampleRate,
                samplesPerFrame: currentSamplesPerFrame,
                notes: isMajorSync ? "major-sync" : nil
            ))
            offset += auBytes
        }

        guard !frames.isEmpty else {
            throw ElementaryFrameParserError.truncatedFrame(offset: 0, expected: 10, available: bytes.count)
        }
        return frames
    }

    // MARK: - Helpers

    @inline(__always)
    static func readBE16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    @inline(__always)
    static func readBE24(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 16) | (UInt32(bytes[offset + 1]) << 8) | UInt32(bytes[offset + 2])
    }

    @inline(__always)
    static func readBE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }
}
