import Foundation

/// Byte ranges of the playing file. `totalSize` is the file's length when the source told it.
protocol SubtitleIndexByteSource: Sendable {
    func read(offset: Int64, length: Int) async throws -> (data: Data, totalSize: Int64?)
}

enum SubtitleIndexError: Error, Equatable {
    case notMatroska
    case noIndex
    case noSubtitleTracks
    /// The file's track list couldn't be found (no SeekHead entry, not in the head).
    case tracksNotFound
    case rangeUnsupported
    case budgetExceeded
}

/// A subtitle track of a Matroska file and when its frames show, from the file's Cues index.
struct MatroskaSubtitleTrack: Equatable, Sendable {
    let number: UInt64
    let codecID: String
    let language: String?
    let name: String?
    let isDefault: Bool
    let isForced: Bool
    let isHearingImpaired: Bool
    let isCommentary: Bool
    /// Start and (when the index has it) length of each indexed frame, in seconds.
    var events: [(start: Double, duration: Double?)]

    static func == (lhs: MatroskaSubtitleTrack, rhs: MatroskaSubtitleTrack) -> Bool {
        lhs.number == rhs.number && lhs.codecID == rhs.codecID && lhs.language == rhs.language
            && lhs.name == rhs.name && lhs.isDefault == rhs.isDefault && lhs.isForced == rhs.isForced
            && lhs.isHearingImpaired == rhs.isHearingImpaired && lhs.isCommentary == rhs.isCommentary
            && lhs.events.count == rhs.events.count
            && zip(lhs.events, rhs.events).allSatisfy { $0.start == $1.start && $0.duration == $1.duration }
    }

    var isText: Bool { codecID.hasPrefix("S_TEXT/") }
    var isASS: Bool { codecID == "S_TEXT/ASS" || codecID == "S_TEXT/SSA" }
    var isPGS: Bool { codecID == "S_HDMV/PGS" }

    /// What the debug HUD calls this track ("ASS eng", "PGS cze Full").
    var summary: String {
        let kind = isASS ? "ASS" : (isPGS ? "PGS" : codecID.replacingOccurrences(of: "S_TEXT/", with: ""))
        return [kind, language, name].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
    }
}

/// Reads a Matroska file's subtitle tracks and their timing from its Cues, with a few range
/// requests: the header, the SeekHead, Info, Tracks and Cues. A remux indexes every subtitle
/// frame, so the whole subtitle timeline is known without playing the file (a 1.4 GB episode
/// took about 90 kB). Measured on TorBox files for the anime subtitle retiming.
struct MatroskaSubtitleIndex: Sendable {
    var tracks: [MatroskaSubtitleTrack]
    /// What reading the index took (for the diagnostics).
    var requests = 0
    var bytes: Int64 = 0

    static let headBytes = 256 * 1024
    static let maxInfoBytes = 512 * 1024
    static let maxTracksBytes = 4 * 1024 * 1024
    static let maxCuesBytes = 8 * 1024 * 1024
    static let tailScanBytes = 4 * 1024 * 1024
    static let maxTotalBytes: Int64 = 24 * 1024 * 1024
    static let maxRequests = 16

    // Element IDs (with their length marker, as written in the file).
    static let ebmlID: UInt32 = 0x1A45DFA3
    static let segmentID: UInt32 = 0x18538067
    static let seekHeadID: UInt32 = 0x114D9B74
    static let seekID: UInt32 = 0x4DBB
    static let seekElementID: UInt32 = 0x53AB
    static let seekPositionID: UInt32 = 0x53AC
    static let infoID: UInt32 = 0x1549A966
    static let timestampScaleID: UInt32 = 0x2AD7B1
    static let tracksID: UInt32 = 0x1654AE6B
    static let trackEntryID: UInt32 = 0xAE
    static let trackNumberID: UInt32 = 0xD7
    static let trackTypeID: UInt32 = 0x83
    static let codecIDID: UInt32 = 0x86
    static let languageID: UInt32 = 0x22B59C
    static let languageBCP47ID: UInt32 = 0x22B59D
    static let nameID: UInt32 = 0x536E
    static let flagDefaultID: UInt32 = 0x88
    static let flagForcedID: UInt32 = 0x55AA
    static let flagHearingImpairedID: UInt32 = 0x55AB
    static let flagCommentaryID: UInt32 = 0x55AF
    static let cuesID: UInt32 = 0x1C53BB6B
    static let cuePointID: UInt32 = 0xBB
    static let cueTimeID: UInt32 = 0xB3
    static let cueTrackPositionsID: UInt32 = 0xB7
    static let cueTrackID: UInt32 = 0xF7
    static let cueDurationID: UInt32 = 0xB2
    static let clusterID: UInt32 = 0x1F43B675

    static let subtitleTrackType: UInt64 = 0x11

    /// Reads the index of the file behind `source`.
    static func load(from source: SubtitleIndexByteSource) async throws -> MatroskaSubtitleIndex {
        var reader = BudgetedReader(source: source)
        let head = try await reader.read(offset: 0, length: headBytes)
        guard let ebml = EBML.element(in: head.data, at: 0), ebml.id == ebmlID,
              let segment = EBML.element(in: head.data, at: ebml.end), segment.id == segmentID else {
            throw SubtitleIndexError.notMatroska
        }
        let segmentStart = Int64(segment.dataStart)
        let totalSize = head.totalSize

        // Top-level elements already in the head, and the SeekHead's pointers to the rest.
        var positions: [UInt32: Int64] = [:]
        var position = segment.dataStart
        while let element = EBML.element(in: head.data, at: position), element.id != clusterID {
            positions[element.id] = positions[element.id] ?? Int64(element.start)
            guard element.end > position else { break }
            position = element.end
        }
        var seekHeads: [Int64] = positions[seekHeadID].map { [$0] } ?? []
        var visitedSeekHeads = Set<Int64>()
        while let next = seekHeads.first, visitedSeekHeads.count < 4 {
            seekHeads.removeFirst()
            guard visitedSeekHeads.insert(next).inserted,
                  let body = try await reader.element(at: next, expecting: seekHeadID, maxBytes: 1024 * 1024, head: head.data) else { continue }
            for entry in EBML.children(of: body, id: seekID) {
                guard let idBytes = EBML.child(of: entry, id: seekElementID),
                      let target = EBML.child(of: entry, id: seekPositionID) else { continue }
                let id = UInt32(truncatingIfNeeded: EBML.uint(idBytes))
                let absolute = segmentStart + Int64(EBML.uint(target))
                if id == seekHeadID {
                    seekHeads.append(absolute)
                } else if positions[id] == nil {
                    positions[id] = absolute
                }
            }
        }

        var timestampScale: Double = 1_000_000
        if let infoPosition = positions[infoID],
           let info = try await reader.element(at: infoPosition, expecting: infoID, maxBytes: maxInfoBytes, head: head.data),
           let scale = EBML.child(of: info, id: timestampScaleID) {
            let value = EBML.uint(scale)
            if value > 0 { timestampScale = Double(value) }
        }

        guard let tracksPosition = positions[tracksID],
              let tracksBody = try await reader.element(at: tracksPosition, expecting: tracksID, maxBytes: maxTracksBytes, head: head.data) else {
            throw SubtitleIndexError.tracksNotFound
        }
        var tracks = parseTracks(tracksBody)
        guard !tracks.isEmpty else { throw SubtitleIndexError.noSubtitleTracks }

        var foundCues: Data?
        if let cuesPosition = positions[cuesID] {
            foundCues = try await reader.element(at: cuesPosition, expecting: cuesID, maxBytes: maxCuesBytes, head: head.data)
        }
        if foundCues == nil, let totalSize {
            foundCues = try await reader.cuesNearEnd(totalSize: totalSize)
        }
        guard let cuesBody = foundCues else { throw SubtitleIndexError.noIndex }

        let secondsPerTick = timestampScale / 1_000_000_000
        var eventsByTrack: [UInt64: [(start: Double, duration: Double?)]] = [:]
        let wanted = Set(tracks.map(\.number))
        for point in EBML.children(of: cuesBody, id: cuePointID) {
            guard let time = EBML.child(of: point, id: cueTimeID) else { continue }
            let start = Double(EBML.uint(time)) * secondsPerTick
            for positionsElement in EBML.children(of: point, id: cueTrackPositionsID) {
                guard let trackBytes = EBML.child(of: positionsElement, id: cueTrackID) else { continue }
                let track = EBML.uint(trackBytes)
                guard wanted.contains(track) else { continue }
                let duration = EBML.child(of: positionsElement, id: cueDurationID)
                    .map { Double(EBML.uint($0)) * secondsPerTick }
                eventsByTrack[track, default: []].append((start, duration))
            }
        }
        for index in tracks.indices {
            tracks[index].events = (eventsByTrack[tracks[index].number] ?? []).sorted { $0.start < $1.start }
        }
        guard tracks.contains(where: { !$0.events.isEmpty }) else { throw SubtitleIndexError.noIndex }
        return MatroskaSubtitleIndex(tracks: tracks, requests: reader.requests, bytes: reader.bytes)
    }

    static func parseTracks(_ body: Data) -> [MatroskaSubtitleTrack] {
        EBML.children(of: body, id: trackEntryID).compactMap { entry in
            guard let type = EBML.child(of: entry, id: trackTypeID), EBML.uint(type) == subtitleTrackType,
                  let number = EBML.child(of: entry, id: trackNumberID),
                  let codec = EBML.child(of: entry, id: codecIDID) else { return nil }
            func flag(_ id: UInt32, default value: Bool) -> Bool {
                EBML.child(of: entry, id: id).map { EBML.uint($0) != 0 } ?? value
            }
            let language = (EBML.child(of: entry, id: languageBCP47ID) ?? EBML.child(of: entry, id: languageID))
                .map(EBML.string) ?? "eng"
            return MatroskaSubtitleTrack(
                number: EBML.uint(number),
                codecID: EBML.string(codec),
                language: language,
                name: EBML.child(of: entry, id: nameID).map(EBML.string),
                isDefault: flag(flagDefaultID, default: true),
                isForced: flag(flagForcedID, default: false),
                isHearingImpaired: flag(flagHearingImpairedID, default: false),
                isCommentary: flag(flagCommentaryID, default: false),
                events: [])
        }
    }

    /// The range reads of one index load, within the request and byte budget.
    struct BudgetedReader {
        let source: SubtitleIndexByteSource
        private(set) var requests = 0
        private(set) var bytes: Int64 = 0

        init(source: SubtitleIndexByteSource) { self.source = source }

        mutating func read(offset: Int64, length: Int) async throws -> (data: Data, totalSize: Int64?) {
            guard requests < MatroskaSubtitleIndex.maxRequests,
                  bytes + Int64(length) <= MatroskaSubtitleIndex.maxTotalBytes else {
                throw SubtitleIndexError.budgetExceeded
            }
            requests += 1
            let result = try await source.read(offset: offset, length: length)
            bytes += Int64(result.data.count)
            // The parser indexes from zero.
            let data = result.data.startIndex == 0 ? result.data : Data(result.data)
            return (data, result.totalSize)
        }

        /// The body of the element at `position` with `id`, from the head when it is all there.
        mutating func element(at position: Int64, expecting id: UInt32, maxBytes: Int, head: Data) async throws -> Data? {
            if position < Int64(head.count),
               let element = EBML.element(in: head, at: Int(position)), element.id == id,
               element.end <= head.count {
                return head.subdata(in: element.dataStart..<element.end)
            }
            let header = try await read(offset: position, length: 16)
            guard let element = EBML.header(in: header.data, at: 0), element.id == id,
                  let size = element.size, size <= UInt64(maxBytes) else { return nil }
            let body = try await read(offset: position + Int64(element.dataStart), length: Int(size))
            return body.data.count == Int(size) ? body.data : nil
        }

        /// Cues written after the clusters without a SeekHead entry: found by their ID near the end.
        mutating func cuesNearEnd(totalSize: Int64) async throws -> Data? {
            let length = Int(min(Int64(MatroskaSubtitleIndex.tailScanBytes), totalSize))
            let start = totalSize - Int64(length)
            let tail = try await read(offset: start, length: length).data
            let pattern: [UInt8] = [0x1C, 0x53, 0xBB, 0x6B]
            let bytes = [UInt8](tail)
            var index = bytes.count - pattern.count
            while index >= 0 {
                if bytes[index] == pattern[0], bytes[index + 1] == pattern[1],
                   bytes[index + 2] == pattern[2], bytes[index + 3] == pattern[3],
                   let element = EBML.element(in: tail, at: index), element.end <= tail.count,
                   EBML.element(in: tail, at: element.dataStart)?.id == MatroskaSubtitleIndex.cuePointID {
                    return tail.subdata(in: element.dataStart..<element.end)
                }
                index -= 1
            }
            return nil
        }
    }
}

/// Just enough EBML to walk Matroska's top-level elements and the index.
enum EBML {
    struct Element {
        let id: UInt32
        let start: Int
        let dataStart: Int
        /// Nil for an unknown size (a live Segment or Cluster).
        let size: UInt64?
        /// Where the element ends; the end of the buffer for an unknown size.
        let end: Int
    }

    /// The ID and size at `offset`, without needing the body in `data`.
    static func header(in data: Data, at offset: Int) -> Element? {
        guard let id = vint(in: data, at: offset, keepMarker: true), id.length <= 4,
              let size = vint(in: data, at: offset + id.length, keepMarker: false) else { return nil }
        let dataStart = offset + id.length + size.length
        let unknown = size.value == (UInt64(1) << (7 * UInt64(size.length))) - 1
        // A size past what an Int holds is garbage: it ends at the buffer's end like an unknown one.
        let length = Int(clamping: size.value)
        let end = unknown || length > Int.max - dataStart ? data.count : dataStart + length
        return Element(id: UInt32(truncatingIfNeeded: id.value), start: offset, dataStart: dataStart,
                       size: unknown ? nil : size.value, end: end)
    }

    /// An element whose header is in `data` (its body may run past the end).
    static func element(in data: Data, at offset: Int) -> Element? {
        guard offset >= 0, offset < data.count, let found = EBML.header(in: data, at: offset),
              found.dataStart <= data.count else { return nil }
        return found
    }

    static func vint(in data: Data, at offset: Int, keepMarker: Bool) -> (value: UInt64, length: Int)? {
        guard offset >= 0, offset < data.count else { return nil }
        let base = data.startIndex
        let first = data[base + offset]
        guard first != 0 else { return nil }
        let length = first.leadingZeroBitCount + 1
        guard length <= 8, offset + length <= data.count else { return nil }
        var value = UInt64(keepMarker ? first : first & (0xFF >> length))
        for index in 1..<length {
            value = value << 8 | UInt64(data[base + offset + index])
        }
        return (value, length)
    }

    /// The bodies of the children of `parent` with `id`.
    static func children(of parent: Data, id: UInt32) -> [Data] {
        var result: [Data] = []
        var offset = 0
        while let item = EBML.element(in: parent, at: offset), item.size != nil {
            let end = min(item.end, parent.count)
            if item.id == id { result.append(parent.subdata(in: item.dataStart..<end)) }
            guard item.end > offset else { break }
            offset = item.end
        }
        return result
    }

    static func child(of parent: Data, id: UInt32) -> Data? {
        var offset = 0
        while let item = EBML.element(in: parent, at: offset), item.size != nil {
            if item.id == id { return parent.subdata(in: item.dataStart..<min(item.end, parent.count)) }
            guard item.end > offset else { break }
            offset = item.end
        }
        return nil
    }

    static func uint(_ data: Data) -> UInt64 {
        data.prefix(8).reduce(0) { $0 << 8 | UInt64($1) }
    }

    static func string(_ data: Data) -> String {
        let trimmed = data.prefix { $0 != 0 }
        return String(decoding: trimmed, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}

/// Reads subtitle tracks and their exact sample timestamps from an MP4 / MOV / QuickTime file's
/// `moov` box using HTTP range requests. Only parses `mvhd` and text `trak` boxes (`tx3g` / `wvtt`);
/// fragmented MP4 (`mvex`) is skipped because its timing lives across `moof`/`trun` fragments.
enum MP4SubtitleIndex {
    static let maxMoovBytes: Int64 = 24 * 1024 * 1024
    static let directTailBytes: Int64 = 4 * 1024 * 1024
    static let maxTopLevelBoxes = 64
    static let minEvents = 8
    static let minSpan: Double = 30

    private static let ftyp: UInt32 = 0x66747970
    private static let moov: UInt32 = 0x6D6F6F76
    private static let mvex: UInt32 = 0x6D766578
    private static let mvhd: UInt32 = 0x6D766864
    private static let trak: UInt32 = 0x7472616B
    private static let tkhd: UInt32 = 0x746B6864
    private static let mdia: UInt32 = 0x6D646961
    private static let mdhd: UInt32 = 0x6D646864
    private static let hdlr: UInt32 = 0x68646C72
    private static let minf: UInt32 = 0x6D696E66
    private static let stbl: UInt32 = 0x7374626C
    private static let stsd: UInt32 = 0x73747364
    private static let stts: UInt32 = 0x73747473
    private static let stsz: UInt32 = 0x7374737A
    private static let stz2: UInt32 = 0x73747A32
    private static let udta: UInt32 = 0x75647461
    private static let nameBox: UInt32 = 0x6E616D65

    private static let tx3g: UInt32 = 0x74783367
    private static let wvtt: UInt32 = 0x77767474

    private static let textHandlers: Set<UInt32> = [
        0x74657874, // text
        0x7362746C, // sbtl
        0x73756274, // subt
        0x636C6370, // clcp
        0x73756270, // subp
    ]

    private static let plausibleTopLevel: Set<UInt32> = [
        0x66747970, // ftyp
        0x6D6F6F76, // moov
        0x6D646174, // mdat
        0x66726565, // free
        0x736B6970, // skip
        0x77696465, // wide
        0x706E6F74, // pnot
        0x75756964, // uuid
        0x7064696E, // pdin
        0x6D6F6F66, // moof
        0x73696478, // sidx
        0x73747970, // styp
    ]

    private struct BoxHeader {
        let type: UInt32
        let size: UInt64
        let headerSize: Int
    }

    static func isLikelyMP4(head: Data) -> Bool {
        guard head.count >= 8, let first = readHeader(in: head, at: 0, limit: head.count, extendsToEnd: UInt64(head.count)) else {
            return false
        }
        return plausibleTopLevel.contains(first.type)
    }

    /// Loads subtitle tracks from the MP4/MOV behind `source`. Reuses `prefetchedHead` when provided
    /// so container sniffing only makes one initial range request.
    static func load(
        from source: SubtitleIndexByteSource,
        prefetchedHead: (data: Data, totalSize: Int64?)? = nil
    ) async throws -> MatroskaSubtitleIndex {
        var reader = MatroskaSubtitleIndex.BudgetedReader(source: source)
        let head: (data: Data, totalSize: Int64?)
        if let prefetchedHead {
            let normalized = prefetchedHead.data.startIndex == 0 ? prefetchedHead.data : Data(prefetchedHead.data)
            head = (normalized, prefetchedHead.totalSize)
        } else {
            head = try await reader.read(offset: 0, length: MatroskaSubtitleIndex.headBytes)
        }
        let totalSize = head.totalSize
        guard let location = try await findMoov(head: head.data, totalSize: totalSize, reader: &reader) else {
            throw SubtitleIndexError.noIndex
        }
        guard location.size > 0, location.size <= maxMoovBytes else {
            throw SubtitleIndexError.budgetExceeded
        }
        let moovSize = Int(location.size)
        let moovData: Data
        if let prefetched = location.prefetched, prefetched.count >= moovSize {
            moovData = prefetched.subdata(in: 0..<moovSize)
        } else if location.position >= 0, location.position + location.size <= Int64(head.data.count) {
            let start = Int(location.position)
            moovData = head.data.subdata(in: start..<(start + moovSize))
        } else if let prefetched = location.prefetched, !prefetched.isEmpty {
            let remaining = moovSize - prefetched.count
            let tail = try await reader.read(offset: location.position + Int64(prefetched.count), length: remaining).data
            guard prefetched.count + tail.count == moovSize else { throw SubtitleIndexError.noIndex }
            var merged = Data(capacity: moovSize)
            merged.append(prefetched)
            merged.append(tail)
            moovData = merged
        } else {
            let read = try await reader.read(offset: location.position, length: moovSize).data
            guard read.count == moovSize else { throw SubtitleIndexError.noIndex }
            moovData = read
        }

        let tracks = try parseMoov(moovData)
        guard !tracks.isEmpty else { throw SubtitleIndexError.noSubtitleTracks }
        guard tracks.contains(where: { !$0.events.isEmpty }) else { throw SubtitleIndexError.noIndex }
        let extraReq = prefetchedHead == nil ? 0 : 1
        let extraBytes = prefetchedHead.map { Int64($0.data.count) } ?? 0
        return MatroskaSubtitleIndex(
            tracks: tracks,
            requests: reader.requests + extraReq,
            bytes: reader.bytes + extraBytes)
    }

    private struct MoovLocation {
        let position: Int64
        let size: Int64
        let prefetched: Data?
    }

    private static func findMoov(
        head: Data,
        totalSize: Int64?,
        reader: inout MatroskaSubtitleIndex.BudgetedReader
    ) async throws -> MoovLocation? {
        var position: Int64 = 0
        var cachedTail: Data?
        var cachedTailStart: Int64 = 0
        var firstBox = true

        for _ in 0..<maxTopLevelBoxes {
            if let totalSize, position >= totalSize { return nil }
            let boxData: Data
            let boxOffset: Int
            let extendsSize: UInt64
            if position + 16 <= Int64(head.count) {
                boxData = head
                boxOffset = Int(position)
                extendsSize = totalSize.map { UInt64(max(0, $0 - position)) } ?? UInt64(head.count - boxOffset)
            } else if let tail = cachedTail,
                      position >= cachedTailStart,
                      position + 16 <= cachedTailStart + Int64(tail.count) {
                boxData = tail
                boxOffset = Int(position - cachedTailStart)
                extendsSize = totalSize.map { UInt64(max(0, $0 - position)) } ?? UInt64(tail.count - boxOffset)
            } else {
                let remaining = totalSize.map { $0 - position }
                let length: Int
                if let remaining, remaining > 0, remaining <= directTailBytes {
                    length = Int(remaining)
                } else {
                    length = 16
                }
                let fetched = try await reader.read(offset: position, length: length).data
                guard fetched.count >= 8 else { return nil }
                if fetched.count > 16 {
                    cachedTail = fetched
                    cachedTailStart = position
                }
                boxData = fetched
                boxOffset = 0
                extendsSize = remaining.map { UInt64(max(0, $0)) } ?? UInt64(fetched.count)
            }

            guard let header = readHeader(in: boxData, at: boxOffset, limit: boxData.count, extendsToEnd: extendsSize) else {
                return nil
            }
            if firstBox {
                guard plausibleTopLevel.contains(header.type) else { throw SubtitleIndexError.notMatroska }
                firstBox = false
            }
            guard header.size > 0, header.size <= UInt64(Int64.max) else { return nil }
            let size = Int64(header.size)
            if header.type == moov {
                let prefetched: Data?
                if let tail = cachedTail, position >= cachedTailStart, position < cachedTailStart + Int64(tail.count) {
                    let off = Int(position - cachedTailStart)
                    let end = min(tail.count, off + Int(min(size, Int64(tail.count))))
                    prefetched = off < end ? tail.subdata(in: off..<end) : nil
                } else {
                    prefetched = nil
                }
                return MoovLocation(position: position, size: size, prefetched: prefetched)
            }
            guard position <= Int64.max - size else { return nil }
            position += size
        }
        return nil
    }

    static func parseMoov(_ data: Data) throws -> [MatroskaSubtitleTrack] {
        guard let root = readHeader(in: data, at: 0, limit: data.count, extendsToEnd: UInt64(data.count)),
              root.type == moov, root.size == UInt64(data.count) else {
            throw SubtitleIndexError.noIndex
        }
        let rootEnd = data.count
        var movieTimescale: UInt64 = 1000
        var tracks: [MatroskaSubtitleTrack] = []
        var position = root.headerSize
        while position < rootEnd {
            guard let child = readHeader(in: data, at: position, limit: rootEnd, extendsToEnd: UInt64(rootEnd - position)),
                  let childEnd = boxEnd(start: position, header: child, limit: rootEnd) else { break }
            if child.type == mvex {
                // Fragmented MP4 requires moof/trun parsing.
                throw SubtitleIndexError.noIndex
            }
            if child.type == mvhd {
                let payload = position + child.headerSize
                if payload + 4 <= childEnd {
                    let version = data[data.startIndex + payload]
                    let scaleOffset = version == 1 ? payload + 20 : payload + 12
                    if scaleOffset + 4 <= childEnd {
                        let scale = readUInt32(data, scaleOffset)
                        if scale > 0 { movieTimescale = UInt64(scale) }
                    }
                }
            } else if child.type == trak {
                if let track = parseTrak(data, start: position + child.headerSize, end: childEnd, movieTimescale: movieTimescale) {
                    tracks.append(track)
                }
            }
            position = childEnd
        }
        return tracks
    }

    private static func parseTrak(_ data: Data, start: Int, end: Int, movieTimescale: UInt64) -> MatroskaSubtitleTrack? {
        guard let mdiaRange = findChild(in: data, start: start, end: end, type: mdia),
              let hdlrRange = findChild(in: data, start: mdiaRange.dataStart, end: mdiaRange.end, type: hdlr) else {
            return nil
        }
        let handlerOffset = hdlrRange.dataStart + 8
        guard handlerOffset + 4 <= hdlrRange.end,
              textHandlers.contains(readUInt32(data, handlerOffset)) else {
            return nil
        }

        // Track ID from tkhd.
        var trackID: UInt64 = 0
        if let tkhdRange = findChild(in: data, start: start, end: end, type: tkhd),
           tkhdRange.dataStart + 4 <= tkhdRange.end {
            let version = data[data.startIndex + tkhdRange.dataStart]
            let idOffset = version == 1 ? tkhdRange.dataStart + 20 : tkhdRange.dataStart + 12
            if idOffset + 4 <= tkhdRange.end {
                trackID = UInt64(readUInt32(data, idOffset))
            }
        }

        // Optional track name from udta/name.
        var trackName: String?
        if let udtaRange = findChild(in: data, start: start, end: end, type: udta),
           let nameRange = findChild(in: data, start: udtaRange.dataStart, end: udtaRange.end, type: nameBox) {
            let raw = data.subdata(in: nameRange.dataStart..<nameRange.end)
            let decoded = String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if !decoded.isEmpty { trackName = decoded }
        }

        // Timescale, duration & packed ISO-639-2 language from mdhd.
        var timescale: Double = Double(movieTimescale)
        var mediaDuration: Double?
        var language = "eng"
        if let mdhdRange = findChild(in: data, start: mdiaRange.dataStart, end: mdiaRange.end, type: mdhd),
           mdhdRange.dataStart + 4 <= mdhdRange.end {
            let version = data[data.startIndex + mdhdRange.dataStart]
            let scaleOffset = version == 1 ? mdhdRange.dataStart + 20 : mdhdRange.dataStart + 12
            let durationOffset = scaleOffset + 4
            let langOffset = version == 1 ? durationOffset + 8 : durationOffset + 4
            if scaleOffset + 4 <= mdhdRange.end {
                let rawScale = readUInt32(data, scaleOffset)
                if rawScale > 0 { timescale = Double(rawScale) }
            }
            if version == 1, durationOffset + 8 <= mdhdRange.end {
                let rawDur = readUInt64(data, durationOffset)
                if rawDur > 0, timescale > 0 { mediaDuration = Double(rawDur) / timescale }
            } else if version == 0, durationOffset + 4 <= mdhdRange.end {
                let rawDur = readUInt32(data, durationOffset)
                if rawDur > 0, timescale > 0 { mediaDuration = Double(rawDur) / timescale }
            }
            if langOffset + 2 <= mdhdRange.end {
                let packed = readUInt16(data, langOffset)
                let c1 = ((packed >> 10) & 0x1F) + 0x60
                let c2 = ((packed >> 5) & 0x1F) + 0x60
                let c3 = (packed & 0x1F) + 0x60
                if (0x61...0x7A).contains(c1), (0x61...0x7A).contains(c2), (0x61...0x7A).contains(c3) {
                    language = String([Character(UnicodeScalar(Int(c1))!),
                                       Character(UnicodeScalar(Int(c2))!),
                                       Character(UnicodeScalar(Int(c3))!)])
                }
            }
        }

        guard let minfRange = findChild(in: data, start: mdiaRange.dataStart, end: mdiaRange.end, type: minf),
              let stblRange = findChild(in: data, start: minfRange.dataStart, end: minfRange.end, type: stbl),
              let stsdRange = findChild(in: data, start: stblRange.dataStart, end: stblRange.end, type: stsd),
              let sttsRange = findChild(in: data, start: stblRange.dataStart, end: stblRange.end, type: stts) else {
            return nil
        }

        // First sample entry format from stsd (tx3g or wvtt).
        guard stsdRange.dataStart + 16 <= stsdRange.end,
              readUInt32(data, stsdRange.dataStart + 4) >= 1 else {
            return nil
        }
        let sampleFormat = readUInt32(data, stsdRange.dataStart + 12)
        guard sampleFormat == tx3g || sampleFormat == wvtt else { return nil }
        let codecID = sampleFormat == wvtt ? "S_TEXT/WEBVTT" : "S_TEXT/UTF8"
        let minNonEmptySize: UInt32 = sampleFormat == tx3g ? 3 : 9

        // Sample sizes from stsz or stz2.
        let sizes = parseSampleSizes(in: data, stblStart: stblRange.dataStart, stblEnd: stblRange.end)

        // Timestamps from stts.
        guard sttsRange.dataStart + 8 <= sttsRange.end else { return nil }
        let entryCount = Int(readUInt32(data, sttsRange.dataStart + 4))
        var cursor = sttsRange.dataStart + 8
        var timestamps: [Double] = []
        var currentTick: UInt64 = 0
        for _ in 0..<entryCount {
            guard cursor + 8 <= sttsRange.end else { break }
            let count = Int(readUInt32(data, cursor))
            let delta = UInt64(readUInt32(data, cursor + 4))
            cursor += 8
            guard count >= 0, timestamps.count + count <= 100_000 else { break }
            for _ in 0..<count {
                timestamps.append(Double(currentTick) / timescale)
                currentTick &+= delta
            }
        }
        guard !timestamps.isEmpty else { return nil }

        var events: [(start: Double, duration: Double?)] = []
        events.reserveCapacity(timestamps.count)
        for index in timestamps.indices {
            if let sizes, index < sizes.count, sizes[index] < minNonEmptySize { continue }
            let start = timestamps[index]
            let next = index + 1 < timestamps.count ? timestamps[index + 1] : (mediaDuration ?? (start + 4.0))
            let duration = next > start ? min(max(next - start, 0.2), 20.0) : 4.0
            events.append((start: start, duration: duration))
        }
        events.sort { $0.start < $1.start }
        var deduped: [(start: Double, duration: Double?)] = []
        for event in events where deduped.isEmpty || event.start - deduped[deduped.count - 1].start > 0.001 {
            deduped.append(event)
        }
        guard deduped.count >= minEvents,
              let first = deduped.first, let last = deduped.last,
              last.start - first.start >= minSpan else {
            return nil
        }

        return MatroskaSubtitleTrack(
            number: trackID,
            codecID: codecID,
            language: language,
            name: trackName,
            isDefault: false,
            isForced: false,
            isHearingImpaired: false,
            isCommentary: false,
            events: deduped)
    }

    private static func parseSampleSizes(in data: Data, stblStart: Int, stblEnd: Int) -> [UInt32]? {
        if let stszRange = findChild(in: data, start: stblStart, end: stblEnd, type: stsz),
           stszRange.dataStart + 12 <= stszRange.end {
            let uniformSize = readUInt32(data, stszRange.dataStart + 4)
            let sampleCount = Int(readUInt32(data, stszRange.dataStart + 8))
            guard sampleCount >= 0, sampleCount <= 100_000 else { return nil }
            if uniformSize != 0 {
                return Array(repeating: uniformSize, count: sampleCount)
            }
            var sizes: [UInt32] = []
            sizes.reserveCapacity(sampleCount)
            var cursor = stszRange.dataStart + 12
            for _ in 0..<sampleCount {
                guard cursor + 4 <= stszRange.end else { break }
                sizes.append(readUInt32(data, cursor))
                cursor += 4
            }
            return sizes
        }
        if let stz2Range = findChild(in: data, start: stblStart, end: stblEnd, type: stz2),
           stz2Range.dataStart + 12 <= stz2Range.end {
            let fieldSize = Int(data[data.startIndex + stz2Range.dataStart + 7])
            let sampleCount = Int(readUInt32(data, stz2Range.dataStart + 8))
            guard sampleCount >= 0, sampleCount <= 100_000 else { return nil }
            let start = stz2Range.dataStart + 12
            var sizes: [UInt32] = []
            sizes.reserveCapacity(sampleCount)
            switch fieldSize {
            case 4:
                for i in 0..<sampleCount {
                    let byteIndex = start + i / 2
                    guard byteIndex < stz2Range.end else { break }
                    let byte = data[data.startIndex + byteIndex]
                    sizes.append(UInt32(i % 2 == 0 ? (byte >> 4) & 0x0F : byte & 0x0F))
                }
            case 8:
                for i in 0..<sampleCount {
                    guard start + i < stz2Range.end else { break }
                    sizes.append(UInt32(data[data.startIndex + start + i]))
                }
            case 16:
                for i in 0..<sampleCount {
                    guard start + i * 2 + 2 <= stz2Range.end else { break }
                    sizes.append(UInt32(readUInt16(data, start + i * 2)))
                }
            default:
                return nil
            }
            return sizes
        }
        return nil
    }

    private static func findChild(in data: Data, start: Int, end: Int, type: UInt32) -> (dataStart: Int, end: Int)? {
        var position = start
        while position < end {
            guard let header = readHeader(in: data, at: position, limit: end, extendsToEnd: UInt64(end - position)),
                  let childEnd = boxEnd(start: position, header: header, limit: end) else {
                return nil
            }
            if header.type == type {
                return (position + header.headerSize, childEnd)
            }
            position = childEnd
        }
        return nil
    }

    private static func readHeader(in data: Data, at offset: Int, limit: Int, extendsToEnd: UInt64) -> BoxHeader? {
        guard offset >= 0, limit <= data.count, offset + 8 <= limit else { return nil }
        let size32 = UInt64(readUInt32(data, offset))
        let type = readUInt32(data, offset + 4)
        var headerSize = 8
        let size: UInt64
        if size32 == 0 {
            size = extendsToEnd
        } else if size32 == 1 {
            guard offset + 16 <= limit else { return nil }
            headerSize = 16
            size = readUInt64(data, offset + 8)
        } else {
            size = size32
        }
        guard size >= UInt64(headerSize) else { return nil }
        return BoxHeader(type: type, size: size, headerSize: headerSize)
    }

    private static func boxEnd(start: Int, header: BoxHeader, limit: Int) -> Int? {
        guard header.size <= UInt64(limit - start) else { return nil }
        return start + Int(header.size)
    }

    private static func readUInt16(_ data: Data, _ offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return UInt16(data[base]) << 8 | UInt16(data[base + 1])
    }

    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base]) << 24 | UInt32(data[base + 1]) << 16 | UInt32(data[base + 2]) << 8 | UInt32(data[base + 3])
    }

    private static func readUInt64(_ data: Data, _ offset: Int) -> UInt64 {
        let base = data.startIndex + offset
        var value: UInt64 = 0
        for i in 0..<8 {
            value = (value << 8) | UInt64(data[base + i])
        }
        return value
    }
}

/// Sniffs the first head probe once and dispatches to Matroska Cues or MP4/MOV `moov`.
enum SubtitleContainerIndex {
    static func load(from source: SubtitleIndexByteSource) async throws -> MatroskaSubtitleIndex {
        let head = try await source.read(offset: 0, length: MatroskaSubtitleIndex.headBytes)
        let normalized = head.data.startIndex == 0 ? head.data : Data(head.data)
        if let ebml = EBML.element(in: normalized, at: 0), ebml.id == MatroskaSubtitleIndex.ebmlID {
            return try await MatroskaSubtitleIndex.load(from: PrefetchedHeadSource(head: (normalized, head.totalSize), inner: source))
        }
        if MP4SubtitleIndex.isLikelyMP4(head: normalized) {
            return try await MP4SubtitleIndex.load(from: source, prefetchedHead: (normalized, head.totalSize))
        }
        throw SubtitleIndexError.notMatroska
    }

    private struct PrefetchedHeadSource: SubtitleIndexByteSource {
        let head: (data: Data, totalSize: Int64?)
        let inner: SubtitleIndexByteSource

        func read(offset: Int64, length: Int) async throws -> (data: Data, totalSize: Int64?) {
            if offset == 0, length <= head.data.count {
                return (head.data.subdata(in: 0..<min(length, head.data.count)), head.totalSize)
            }
            if offset == 0, let totalSize = head.totalSize, Int64(head.data.count) >= totalSize {
                return (head.data, head.totalSize)
            }
            return try await inner.read(offset: offset, length: length)
        }
    }
}
