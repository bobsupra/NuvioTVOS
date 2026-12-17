import Foundation

/// IEC 61937 burst data types matching IEC 61937-2 and FFmpeg's `libavformat/spdif.h`.
public enum IEC61937DataType: UInt16, Sendable {
    case ac3 = 0x0001
    case dts1 = 0x000B      // 512 samples
    case dts2 = 0x000C      // 1024 samples
    case dts3 = 0x000D      // 2048 samples
    case dtsHD = 0x0011     // DTS Type IV (DTS-HD HR / MA / DTS:X)
    case eac3 = 0x0015      // Dolby Digital Plus / E-AC-3 JOC Atmos
    case trueHD = 0x0016    // Dolby MAT 2.0 / TrueHD / TrueHD Atmos
}

/// A single IEC 61937 burst ready for submission to an HDMI transport backend.
public struct IEC61937Burst: Sendable, Equatable {
    /// Complete burst bytes (preamble + byte-ordered payload + zero padding to exact repetition period).
    public let data: Data
    /// IEC 61937 Pc word (data_type + data_type_dependent bits).
    public let dataTypeWord: UInt16
    /// IEC 61937 Pd word (length code in bits or bytes depending on codec).
    public let lengthCode: UInt16
    /// Unpadded payload byte size (excluding 8-byte preamble).
    public let payloadBytes: Int
    /// Total burst period in bytes (data.count).
    public let periodBytes: Int
    /// Target IEC 60958 frame rate (48_000, 192_000, or 768_000 Hz).
    public let carrierSampleRate: Double
    /// True if DTS-HD bitrate exceeded the burst window and fell back to DTS core.
    public let fellBackToDTSCore: Bool

    public var occupancyPercent: Double {
        guard periodBytes > 8 else { return 0 }
        return (Double(payloadBytes + 8) / Double(periodBytes)) * 100.0
    }
}

public enum IEC61937Error: Error, LocalizedError, Sendable {
    case invalidFrame(String)
    case payloadExceedsPeriod(payloadBytes: Int, periodBytes: Int)
    case unsupportedDTSRate(rate: Int, period: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidFrame(let msg): return "Invalid frame for IEC 61937: \(msg)"
        case .payloadExceedsPeriod(let p, let period):
            return "Payload (\(p) bytes + 8B header) exceeds IEC 61937 burst period (\(period) bytes)."
        case .unsupportedDTSRate(let rate, let period):
            return "Unsupported DTS-HD carrier rate \(rate) Hz (computed repetition period \(period) IEC60958 frames)."
        }
    }
}

/// Spec-compliant IEC 61937 + Dolby MAT 2.0 packetizer matching FFmpeg `libavformat/spdifenc.c`.
///
/// Output byte order defaults to little-endian 16-bit words (`bigEndian == false`), matching
/// `ffmpeg -f spdif` default output and CoreAudio little-endian 16-bit HDMI stream buffers.
public final class IEC61937Packetizer: @unchecked Sendable {
    public static let syncWord1: UInt16 = 0xF872
    public static let syncWord2: UInt16 = 0x4E1F
    public static let burstHeaderSize = 8

    // Dolby MAT 2.0 constants from FFmpeg `libavformat/spdifenc.c`
    public static let matPacketOffset = 61_440
    public static let matFrameSize = 61_424
    public static let trueHDNominalAUSpacing = 2_560

    static let matStartCode: [UInt8] = [
        0x07, 0x9E, 0x00, 0x03, 0x84, 0x01, 0x01, 0x01,
        0x80, 0x00, 0x56, 0xA5, 0x3B, 0xF4, 0x81, 0x83,
        0x49, 0x80, 0x77, 0xE0,
    ]
    static let matMiddleCode: [UInt8] = [
        0xC3, 0xC1, 0x42, 0x49, 0x3B, 0xFA, 0x82, 0x83,
        0x49, 0x80, 0x77, 0xE0,
    ]
    static let matEndCode: [UInt8] = [
        0xC3, 0xC2, 0xC0, 0xC4, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x97, 0x11,
    ]
    static let matCodes: [(pos: Int, bytes: [UInt8])] = [
        (0, matStartCode),
        (30_708, matMiddleCode),
        (matFrameSize - matEndCode.count, matEndCode),
    ]

    static let dtsHDStartCode: [UInt8] = [
        0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFE, 0xFE,
    ]

    public let bigEndian: Bool

    // E-AC-3 accumulation state (6 audio blocks per 24,576-byte IEC 61937 burst)
    private var eac3Accumulated = Data()
    private var eac3FrameCount = 0

    // DTS-HD core-fallback hold counter
    private var dtsHDSkipFrames = 0

    // TrueHD MAT 2.0 state (matches FFmpeg `spdif_header_truehd`)
    private var matBuffer = [UInt8](repeating: 0, count: matFrameSize)
    private var matFilled = 0
    private var trueHDSamplesPerFrame = 0
    private var trueHDPrevSize = 0
    private var trueHDPrevTime: UInt16 = 0
    private var trueHDOutputTiming: UInt16 = 0
    private var trueHDOutputTimingValid = false
    private var trueHDOIDelta: Int16 = 0

    public init(bigEndian: Bool = false) {
        self.bigEndian = bigEndian
    }

    public func reset() {
        eac3Accumulated.removeAll(keepingCapacity: true)
        eac3FrameCount = 0
        dtsHDSkipFrames = 0
        matBuffer = [UInt8](repeating: 0, count: Self.matFrameSize)
        matFilled = 0
        trueHDSamplesPerFrame = 0
        trueHDPrevSize = 0
        trueHDPrevTime = 0
        trueHDOutputTiming = 0
        trueHDOutputTimingValid = false
        trueHDOIDelta = 0
    }

    // MARK: - AC-3 (IEC 61937-3)

    public func packetizeAC3(_ frame: Data) throws -> IEC61937Burst {
        guard frame.count >= 6 else {
            throw IEC61937Error.invalidFrame("AC-3 frame too short (\(frame.count) bytes)")
        }
        let bitstreamMode = UInt16(frame[frame.startIndex + 5] & 0x07)
        let pc = IEC61937DataType.ac3.rawValue | (bitstreamMode << 8)
        let alignedSize = (frame.count + 1) & ~1
        let pd = UInt16(truncatingIfNeeded: alignedSize << 3) // bits
        return try buildBurst(
            payload: frame,
            dataTypeWord: pc,
            lengthCode: pd,
            periodBytes: 1536 * 4, // 6144 bytes @ 48 kHz 2ch 16-bit
            carrierSampleRate: 48_000,
            usePreamble: true,
            extraByteSwap: false,
            fellBackToDTSCore: false
        )
    }

    // MARK: - E-AC-3 / E-AC-3 Atmos JOC (IEC 61937-3)

    /// Feeds one E-AC-3 access unit; returns a 24,576-byte burst once 6 audio blocks have accumulated.
    public func packetizeEAC3(_ frame: Data) throws -> IEC61937Burst? {
        guard frame.count >= 6 else {
            throw IEC61937Error.invalidFrame("E-AC-3 frame too short (\(frame.count) bytes)")
        }
        let eac3Repeat = [6, 3, 2, 1]
        var repeatCount = 1
        let b4 = frame[frame.startIndex + 4]
        let b5 = frame[frame.startIndex + 5]
        let bsid = b5 >> 3
        if bsid > 10 && (b4 & 0xC0) != 0xC0 {
            let numblkscod = Int((b4 & 0x30) >> 4)
            repeatCount = eac3Repeat[numblkscod]
        }

        eac3Accumulated.append(frame)
        eac3FrameCount += 1
        guard eac3FrameCount >= repeatCount else {
            return nil
        }

        let payload = eac3Accumulated
        eac3Accumulated.removeAll(keepingCapacity: true)
        eac3FrameCount = 0

        let pc = IEC61937DataType.eac3.rawValue
        let pd = UInt16(truncatingIfNeeded: payload.count) // bytes (IEC 61937-3 E-AC-3 uses byte length)
        return try buildBurst(
            payload: payload,
            dataTypeWord: pc,
            lengthCode: pd,
            periodBytes: 24_576, // 6144 IEC60958 frames @ 192 kHz 2ch 16-bit
            carrierSampleRate: 192_000,
            usePreamble: true,
            extraByteSwap: false,
            fellBackToDTSCore: false
        )
    }

    // MARK: - DTS Core (Type I/II/III) & DTS-HD MA / DTS:X (Type IV, IEC 61937-5)

    /// Encapsulates DTS core (`dtsHDRate == 0`) or DTS-HD Type IV (`dtsHDRate == 192_000` or `768_000`).
    ///
    /// Matches FFmpeg `spdif_header_dts` / `spdif_header_dts4`:
    /// - When `dtsHDRate == 0`: strips extension beyond core and emits Type I/II/III at 48 kHz.
    /// - When `dtsHDRate > 0`: wraps in 10-byte `dtshd_start_code` + 2-byte BE size + payload,
    ///   with subtype `0..5` and `(length_code & 0xF) == 0x8`. If bitrate exceeds burst period,
    ///   falls back cleanly to DTS core (recording `fellBackToDTSCore = true`).
    public func packetizeDTS(
        _ frame: Data,
        dtsHDRate: Int = 0,
        fallbackSeconds: Int = 0
    ) throws -> IEC61937Burst {
        guard frame.count >= 9 else {
            throw IEC61937Error.invalidFrame("DTS frame too short (\(frame.count) bytes)")
        }
        let bytes = [UInt8](frame)
        let sync = ElementaryFrameParser.readBE32(bytes, 0)
        var blocks: Int
        var sampleRate = 0
        var coreSize = 0
        var extraBswap = false

        switch sync {
        case ElementaryFrameParser.dtsSyncCoreBE:
            blocks = (Int(ElementaryFrameParser.readBE16(bytes, 4)) >> 2) & 0x7F
            coreSize = ((Int(ElementaryFrameParser.readBE24(bytes, 5)) >> 4) & 0x3FFF) + 1
            sampleRate = ElementaryFrameParser.dtsSampleRates[Int((bytes[8] >> 2) & 0x0F)]
        case ElementaryFrameParser.dtsSyncCoreLE:
            let le16 = UInt16(bytes[4]) | (UInt16(bytes[5]) << 8)
            blocks = (Int(le16) >> 2) & 0x7F
            extraBswap = true
        case ElementaryFrameParser.dtsSyncCore14BE:
            blocks = (Int(bytes[5] & 0x07) << 4) | Int((bytes[6] & 0x3F) >> 2)
        case ElementaryFrameParser.dtsSyncCore14LE:
            blocks = (Int(bytes[4] & 0x07) << 4) | Int((bytes[7] & 0x3F) >> 2)
            extraBswap = true
        default:
            throw IEC61937Error.invalidFrame(String(format: "Bad DTS syncword 0x%08X", sync))
        }
        blocks += 1

        if dtsHDRate > 0 {
            return try packetizeDTS4(
                frame: frame,
                coreSize: coreSize,
                sampleRate: sampleRate,
                blocks: blocks,
                dtsHDRate: dtsHDRate,
                fallbackSeconds: fallbackSeconds
            )
        }

        let dataType: IEC61937DataType
        switch blocks {
        case 512 >> 5: dataType = .dts1
        case 1024 >> 5: dataType = .dts2
        case 2048 >> 5: dataType = .dts3
        default:
            throw IEC61937Error.invalidFrame("Unsupported DTS block count \(blocks * 32) samples")
        }

        let payload: Data
        let lengthCode: UInt16
        if coreSize > 0 && coreSize < frame.count {
            payload = frame.prefix(coreSize)
            lengthCode = UInt16(truncatingIfNeeded: coreSize << 3)
        } else {
            payload = frame
            lengthCode = UInt16(truncatingIfNeeded: ((frame.count + 1) & ~1) << 3)
        }

        let periodBytes = blocks << 7
        let usePreamble = payload.count != periodBytes

        return try buildBurst(
            payload: payload,
            dataTypeWord: dataType.rawValue,
            lengthCode: lengthCode,
            periodBytes: periodBytes,
            carrierSampleRate: Double(sampleRate > 0 ? sampleRate : 48_000),
            usePreamble: usePreamble,
            extraByteSwap: extraBswap,
            fellBackToDTSCore: false
        )
    }

    private func packetizeDTS4(
        frame: Data,
        coreSize: Int,
        sampleRate: Int,
        blocks: Int,
        dtsHDRate: Int,
        fallbackSeconds: Int
    ) throws -> IEC61937Burst {
        guard coreSize > 0, sampleRate > 0 else {
            throw IEC61937Error.invalidFrame("DTS-HD Type IV requires big-endian core header with valid core_size and sample_rate")
        }

        let period = dtsHDRate * (blocks << 5) / sampleRate
        let subtype: UInt16
        switch period {
        case 512: subtype = 0x0
        case 1024: subtype = 0x1
        case 2048: subtype = 0x2
        case 4096: subtype = 0x3
        case 8192: subtype = 0x4
        case 16384: subtype = 0x5
        default:
            throw IEC61937Error.unsupportedDTSRate(rate: dtsHDRate, period: period)
        }

        let periodBytes = period * 4
        let pc = IEC61937DataType.dtsHD.rawValue | (subtype << 8)
        var pktSize = frame.count
        var fellBack = false

        if Self.dtsHDStartCode.count + 2 + pktSize > periodBytes - Self.burstHeaderSize {
            if fallbackSeconds > 0 {
                dtsHDSkipFrames = sampleRate * fallbackSeconds / (blocks << 5)
            } else {
                dtsHDSkipFrames = 1
            }
        }
        if dtsHDSkipFrames > 0 && coreSize <= frame.count {
            pktSize = coreSize
            fellBack = true
            dtsHDSkipFrames -= 1
        }

        let outBytes = Self.dtsHDStartCode.count + 2 + pktSize
        // Align so (length_code & 0xF) == 0x8 (FFALIGN(outBytes + 0x8, 0x10) - 0x8)
        let aligned = ((outBytes + 0x8 + 0xF) & ~0xF) - 0x8
        let pd = UInt16(truncatingIfNeeded: aligned)

        var hdPayload = Data(capacity: outBytes)
        hdPayload.append(contentsOf: Self.dtsHDStartCode)
        hdPayload.append(UInt8((pktSize >> 8) & 0xFF))
        hdPayload.append(UInt8(pktSize & 0xFF))
        hdPayload.append(frame.prefix(pktSize))

        return try buildBurst(
            payload: hdPayload,
            dataTypeWord: pc,
            lengthCode: pd,
            periodBytes: periodBytes,
            carrierSampleRate: Double(dtsHDRate),
            usePreamble: true,
            extraByteSwap: false,
            fellBackToDTSCore: fellBack
        )
    }

    // MARK: - Dolby TrueHD / TrueHD Atmos -> Dolby MAT 2.0 (IEC 61937-9)

    /// Feeds one Dolby TrueHD access unit; returns zero, one, or more completed 61,440-byte
    /// Dolby MAT 2.0 IEC 61937 bursts (768 kHz 2ch 16-bit = 24.576 Mbps).
    public func packetizeTrueHD(_ frame: Data) throws -> [IEC61937Burst] {
        guard frame.count >= 10 else {
            throw IEC61937Error.invalidFrame("TrueHD AU too short (\(frame.count) bytes)")
        }
        let bytes = [UInt8](frame)
        let au = try parseTrueHDAU(bytes)

        if au.samplesPerFrame > 0 {
            trueHDSamplesPerFrame = au.samplesPerFrame
        }
        guard trueHDSamplesPerFrame > 0 else {
            throw IEC61937Error.invalidFrame("TrueHD stream has not yet seen a major sync frame")
        }

        let inputTiming = au.inputTiming
        var paddingRemaining = 0
        let maxPaddingPerPacket = Self.matFrameSize * 2
        var outputDiscontinuity = false

        trueHDOutputTiming = trueHDOutputTiming &+ UInt16(trueHDSamplesPerFrame)
        if au.hasOutputTiming {
            if trueHDOutputTimingValid && au.outputTiming != trueHDOutputTiming {
                let bytesPerSample = Self.trueHDNominalAUSpacing / trueHDSamplesPerFrame
                let outputTimingMinusSPF = au.outputTiming &- UInt16(trueHDSamplesPerFrame)
                let currentOIDelta = Int16(bitPattern: outputTimingMinusSPF &- inputTiming)
                var prevPadding = 0
                if trueHDPrevSize > 0 {
                    prevPadding = max(0, Self.trueHDNominalAUSpacing - trueHDPrevSize)
                }
                let discontinuityPadding = Int(currentOIDelta - trueHDOIDelta) * bytesPerSample
                let candidate = prevPadding + discontinuityPadding
                if candidate >= 0 && candidate <= maxPaddingPerPacket {
                    paddingRemaining = candidate
                    outputDiscontinuity = true
                }
            }
            trueHDOutputTiming = au.outputTiming
            trueHDOutputTimingValid = true
        }

        if trueHDPrevSize > 0 && !outputDiscontinuity {
            let deltaSamples = Int(inputTiming &- trueHDPrevTime)
            let deltaBytes = deltaSamples * Self.trueHDNominalAUSpacing / trueHDSamplesPerFrame
            paddingRemaining = deltaBytes - trueHDPrevSize
            if paddingRemaining < 0 || paddingRemaining > maxPaddingPerPacket {
                paddingRemaining = 0
            }
        }

        if trueHDOutputTimingValid {
            let outputTimingMinusSPF = trueHDOutputTiming &- UInt16(trueHDSamplesPerFrame)
            trueHDOIDelta = Int16(bitPattern: outputTimingMinusSPF &- inputTiming)
        }

        var nextCodeIdx = 0
        while nextCodeIdx < Self.matCodes.count && matFilled > Self.matCodes[nextCodeIdx].pos {
            nextCodeIdx += 1
        }
        guard nextCodeIdx < Self.matCodes.count else {
            throw IEC61937Error.invalidFrame("MAT buffer fill state out of range (\(matFilled))")
        }

        var totalFrameSize = bytes.count
        var dataOffset = 0
        var dataRemaining = bytes.count
        var completedBursts: [IEC61937Burst] = []

        while paddingRemaining > 0 || dataRemaining > 0 || Self.matCodes[nextCodeIdx].pos == matFilled {
            if Self.matCodes[nextCodeIdx].pos == matFilled {
                let code = Self.matCodes[nextCodeIdx].bytes
                var codeLenRemaining = code.count
                matBuffer.replaceSubrange(matFilled..<(matFilled + code.count), with: code)
                matFilled += code.count
                nextCodeIdx += 1

                if nextCodeIdx == Self.matCodes.count {
                    nextCodeIdx = 0
                    let burst = try buildBurst(
                        payload: Data(matBuffer),
                        dataTypeWord: IEC61937DataType.trueHD.rawValue,
                        lengthCode: UInt16(Self.matFrameSize),
                        periodBytes: Self.matPacketOffset,
                        carrierSampleRate: 768_000,
                        usePreamble: true,
                        extraByteSwap: false,
                        fellBackToDTSCore: false
                    )
                    completedBursts.append(burst)
                    matFilled = 0
                    codeLenRemaining += Self.matPacketOffset - Self.matFrameSize
                }

                if paddingRemaining > 0 {
                    let countedAsPadding = min(paddingRemaining, codeLenRemaining)
                    paddingRemaining -= countedAsPadding
                    codeLenRemaining -= countedAsPadding
                }
                if codeLenRemaining > 0 {
                    totalFrameSize += codeLenRemaining
                }
            }

            if paddingRemaining > 0 {
                let space = Self.matCodes[nextCodeIdx].pos - matFilled
                let toInsert = min(space, paddingRemaining)
                if toInsert > 0 {
                    for i in matFilled..<(matFilled + toInsert) {
                        matBuffer[i] = 0
                    }
                    matFilled += toInsert
                    paddingRemaining -= toInsert
                }
                if paddingRemaining > 0 {
                    continue
                }
            }

            if dataRemaining > 0 {
                let space = Self.matCodes[nextCodeIdx].pos - matFilled
                let toInsert = min(space, dataRemaining)
                if toInsert > 0 {
                    matBuffer.replaceSubrange(
                        matFilled..<(matFilled + toInsert),
                        with: bytes[dataOffset..<(dataOffset + toInsert)]
                    )
                    matFilled += toInsert
                    dataOffset += toInsert
                    dataRemaining -= toInsert
                }
            }
        }

        trueHDPrevSize = totalFrameSize
        trueHDPrevTime = inputTiming
        return completedBursts
    }

    // MARK: - TrueHD AU Parser (matching FFmpeg `truehd_parse_access_unit`)

    private struct TrueHDAUInfo {
        var inputTiming: UInt16 = 0
        var outputTiming: UInt16 = 0
        var hasOutputTiming = false
        var samplesPerFrame = 0
    }

    private func parseTrueHDAU(_ auBytes: [UInt8]) throws -> TrueHDAUInfo {
        var info = TrueHDAUInfo()
        guard auBytes.count >= 4 else {
            throw IEC61937Error.invalidFrame("TrueHD AU < 4 bytes")
        }
        info.inputTiming = ElementaryFrameParser.readBE16(auBytes, 2)
        let dataStart = 4
        let size = auBytes.count - 4
        guard size >= 6,
              auBytes[dataStart] == 0xF8,
              auBytes[dataStart + 1] == 0x72,
              auBytes[dataStart + 2] == 0x6F else {
            return info
        }

        let rateBits: UInt8
        if auBytes[dataStart + 3] == 0xBA {
            rateBits = auBytes[dataStart + 4] >> 4
        } else if auBytes[dataStart + 3] == 0xBB {
            rateBits = auBytes[dataStart + 5] >> 4
        } else {
            throw IEC61937Error.invalidFrame("Unknown TrueHD/MLP major sync format byte")
        }
        info.samplesPerFrame = 40 << Int(rateBits & 3)

        guard size >= 27 else { return info }
        var majorSyncSize = 28
        if auBytes[dataStart + 3] == 0xBA && (auBytes[dataStart + 25] & 1) != 0 {
            let extSize = Int(auBytes[dataStart + 26] >> 4)
            majorSyncSize += 2 + extSize * 2
        }
        guard majorSyncSize <= size else { return info }

        let numSubstreams = Int(auBytes[dataStart + 16] >> 4)
        guard numSubstreams > 0 else { return info }

        var reader = BitReader(bytes: auBytes, byteOffset: dataStart + majorSyncSize)
        for _ in 0..<numSubstreams {
            guard reader.bitsLeft >= 16 else { return info }
            let extraWord = reader.readBits(1)
            reader.skipBits(15)
            if extraWord != 0 {
                guard reader.bitsLeft >= 16 else { return info }
                reader.skipBits(16)
            }
        }

        guard reader.bitsLeft >= 1, reader.readBits(1) != 0 else { return info }
        guard reader.bitsLeft >= 1, reader.readBits(1) != 0 else { return info }
        guard reader.bitsLeft >= 13 + 1 + 16 else { return info }
        let syncWord = reader.readBits(13)
        guard syncWord == (0x31EA >> 1) else { return info }
        reader.skipBits(1)
        info.outputTiming = UInt16(reader.readBits(16))
        info.hasOutputTiming = true
        return info
    }

    // MARK: - Core Burst Builder

    private func buildBurst(
        payload: Data,
        dataTypeWord: UInt16,
        lengthCode: UInt16,
        periodBytes: Int,
        carrierSampleRate: Double,
        usePreamble: Bool,
        extraByteSwap: Bool,
        fellBackToDTSCore: Bool
    ) throws -> IEC61937Burst {
        let headerLen = usePreamble ? Self.burstHeaderSize : 0
        let padding = (periodBytes - headerLen - payload.count) & ~1
        guard padding >= 0 else {
            throw IEC61937Error.payloadExceedsPeriod(payloadBytes: payload.count, periodBytes: periodBytes)
        }

        var out = Data(count: periodBytes)
        out.withUnsafeMutableBytes { rawOut in
            let dst = rawOut.bindMemory(to: UInt8.self)
            var cursor = 0

            func put16(_ val: UInt16) {
                if bigEndian {
                    dst[cursor] = UInt8((val >> 8) & 0xFF)
                    dst[cursor + 1] = UInt8(val & 0xFF)
                } else {
                    dst[cursor] = UInt8(val & 0xFF)
                    dst[cursor + 1] = UInt8((val >> 8) & 0xFF)
                }
                cursor += 2
            }

            if usePreamble {
                put16(Self.syncWord1)
                put16(Self.syncWord2)
                put16(dataTypeWord)
                put16(lengthCode)
            }

            let evenBytes = payload.count & ~1
            let copyVerbatim = extraByteSwap != bigEndian
            payload.withUnsafeBytes { rawSrc in
                let src = rawSrc.bindMemory(to: UInt8.self)
                if copyVerbatim {
                    for i in 0..<evenBytes {
                        dst[cursor + i] = src[i]
                    }
                } else {
                    var i = 0
                    while i < evenBytes {
                        dst[cursor + i] = src[i + 1]
                        dst[cursor + i + 1] = src[i]
                        i += 2
                    }
                }
                cursor += evenBytes
                if (payload.count & 1) != 0 {
                    put16(UInt16(src[payload.count - 1]) << 8)
                }
            }
            // Remaining bytes in `out` are already zero-initialized.
        }

        return IEC61937Burst(
            data: out,
            dataTypeWord: dataTypeWord,
            lengthCode: lengthCode,
            payloadBytes: payload.count,
            periodBytes: periodBytes,
            carrierSampleRate: carrierSampleRate,
            fellBackToDTSCore: fellBackToDTSCore
        )
    }
}

private struct BitReader {
    let bytes: [UInt8]
    var bitPosition: Int

    init(bytes: [UInt8], byteOffset: Int) {
        self.bytes = bytes
        self.bitPosition = byteOffset * 8
    }

    var bitsLeft: Int {
        max(0, bytes.count * 8 - bitPosition)
    }

    mutating func skipBits(_ count: Int) {
        bitPosition += count
    }

    mutating func readBits(_ count: Int) -> UInt32 {
        var value: UInt32 = 0
        for _ in 0..<count {
            let byteIdx = bitPosition >> 3
            let bitIdx = 7 - (bitPosition & 7)
            let bit = UInt32((bytes[byteIdx] >> bitIdx) & 1)
            value = (value << 1) | bit
            bitPosition += 1
        }
        return value
    }
}
