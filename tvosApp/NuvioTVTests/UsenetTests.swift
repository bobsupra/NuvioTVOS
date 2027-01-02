import Foundation
import Network
import XCTest
@testable import NuvioTV

// MARK: - Helpers

private enum UsenetFixture {
    /// Minimal yEnc encoder, enough to round-trip through `UsenetYEnc.decode`.
    static func yEncLines(_ payload: Data, name: String, part: Int? = nil, total: Int? = nil,
                          begin: Int? = nil, fileSize: Int? = nil, lineLength: Int = 128) -> [Data] {
        var lines: [Data] = []
        var head = "=ybegin"
        if let part { head += " part=\(part)" }
        if let total { head += " total=\(total)" }
        head += " line=\(lineLength) size=\(fileSize ?? payload.count) name=\(name)"
        lines.append(Data(head.utf8))
        if let begin {
            lines.append(Data("=ypart begin=\(begin) end=\(begin + payload.count - 1)".utf8))
        }
        var line = [UInt8]()
        for byte in payload {
            let encoded = byte &+ 42
            if [0x00, 0x0A, 0x0D, 0x3D].contains(encoded) {
                line.append(0x3D)
                line.append(encoded &+ 64)
            } else {
                line.append(encoded)
            }
            if line.count >= lineLength {
                lines.append(Data(line))
                line.removeAll()
            }
        }
        if !line.isEmpty { lines.append(Data(line)) }
        let crc = String(format: "%08x", UsenetCRC32.checksum(of: payload))
        let tail = part != nil ? "=yend size=\(payload.count) part=\(part!) pcrc32=\(crc)" : "=yend size=\(payload.count) crc32=\(crc)"
        lines.append(Data(tail.utf8))
        return lines
    }

    static func nzb(_ files: [(subject: String, segments: [(id: String, bytes: Int, number: Int)])]) -> Data {
        var xml = #"<?xml version="1.0" encoding="UTF-8"?><nzb xmlns="http://www.newzbin.com/DTD/2003/nzb">"#
        xml += #"<head><meta type="title">Test Release</meta><meta type="password">secret</meta></head>"#
        for file in files {
            let subject = file.subject
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
            xml += #"<file poster="a@b" date="0" subject="\#(subject)"><groups><group>alt.binaries.test</group></groups><segments>"#
            for segment in file.segments {
                let id = segment.id
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                xml += #"<segment bytes="\#(segment.bytes)" number="\#(segment.number)">\#(id)</segment>"#
            }
            xml += "</segments></file>"
        }
        xml += "</nzb>"
        return Data(xml.utf8)
    }

    static func segments(_ sizes: [Int]) -> [UsenetSegment] {
        sizes.enumerated().map { UsenetSegment(messageID: "p\($0.offset)@test", bytes: $0.element, number: $0.offset + 1) }
    }
}

// MARK: - yEnc / CRC / NNTP framing

final class UsenetCoreTests: XCTestCase {
    func testCRC32KnownValue() {
        XCTAssertEqual(UsenetCRC32.checksum(of: Data("123456789".utf8)), 0xCBF4_3926)
    }

    func testCRC32MatchesTheBitwiseOneInPieces() {
        // The checksum bit by bit, as the yEnc spec defines it.
        func reference(_ bytes: [UInt8]) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in bytes {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
            }
            return crc ^ 0xFFFF_FFFF
        }
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<750_000).map { _ in UInt8.random(in: 0...255, using: &generator) }
        let expected = reference(bytes)
        XCTAssertEqual(UsenetCRC32.checksum(of: Data(bytes)), expected)

        // Fed in pieces, as Data and as a sequence.
        var pieces = UsenetCRC32()
        pieces.update(Data(bytes[..<1]))
        pieces.update(bytes[1..<300_001])
        pieces.update(Data(bytes[300_001...]))
        XCTAssertEqual(pieces.checksum, expected)

        XCTAssertEqual(UsenetCRC32.checksum(of: Data()), 0)
        XCTAssertEqual(UsenetCRC32().checksum, 0)
    }

    func testYEncRoundTripSinglePart() throws {
        let payload = Data((0..<1000).map { UInt8($0 % 256) })
        let segment = try UsenetYEnc.decode(bodyLines: UsenetFixture.yEncLines(payload, name: "movie.mkv"))
        XCTAssertEqual(segment.data, payload)
        XCTAssertEqual(segment.header.name, "movie.mkv")
        XCTAssertEqual(segment.header.size, 1000)
        XCTAssertEqual(segment.crcMatches, true)
        XCTAssertEqual(segment.fileOffset, 0)
    }

    func testYEncMultipartOffsetAndPartCRC() throws {
        let payload = Data((0..<500).map { UInt8(($0 * 7) % 256) })
        let lines = UsenetFixture.yEncLines(payload, name: "movie name.mkv", part: 3, total: 10, begin: 1001, fileSize: 5000)
        let segment = try UsenetYEnc.decode(bodyLines: lines)
        XCTAssertEqual(segment.data, payload)
        XCTAssertEqual(segment.fileOffset, 1000)
        XCTAssertEqual(segment.header.part, 3)
        XCTAssertEqual(segment.header.size, 5000)
        XCTAssertEqual(segment.header.name, "movie name.mkv")
        XCTAssertEqual(segment.crcMatches, true)
    }

    func testYEncDetectsCorruption() throws {
        var lines = UsenetFixture.yEncLines(Data(repeating: 0x41, count: 300), name: "a.mkv", part: 1, total: 1, begin: 1)
        var corrupted = [UInt8](lines[2])
        corrupted[0] = corrupted[0] &+ 1
        lines[2] = Data(corrupted)
        XCTAssertEqual(try UsenetYEnc.decode(bodyLines: lines).crcMatches, false)
    }

    func testYEncRequiresBegin() {
        XCTAssertThrowsError(try UsenetYEnc.decode(bodyLines: [Data("garbage".utf8)])) { error in
            XCTAssertEqual(error as? UsenetYEncError, .missingBeginHeader)
        }
    }

    func testRawBodyDecodesLikeLines() throws {
        let payload = Data((0..<5000).map { UInt8(($0 * 31 + 7) % 256) })
        let lines = UsenetFixture.yEncLines(payload, name: "movie.mkv", part: 2, total: 9, begin: 7001, fileSize: 90_000)
        // On the wire: lines starting with "." get a second dot, joined by CRLF.
        var wire = Data()
        for (index, line) in lines.enumerated() {
            if index > 0 { wire.append(contentsOf: [0x0D, 0x0A]) }
            if line.first == 0x2E { wire.append(0x2E) }
            wire.append(line)
        }
        let fromLines = try UsenetYEnc.decode(bodyLines: lines)
        let fromWire = try UsenetYEnc.decode(body: wire)
        XCTAssertEqual(fromWire.data, payload)
        XCTAssertEqual(fromWire.data, fromLines.data)
        XCTAssertEqual(fromWire.fileOffset, 7000)
        XCTAssertEqual(fromWire.crcMatches, true)
        XCTAssertEqual(fromWire.header, fromLines.header)
    }

    func testRawBodyUnstuffsLeadingDots() throws {
        // Bytes 4, 46, 47 encode to ".XY"; the server sends that line as "..XY".
        let payload = Data([4, 46, 47])
        let crc = String(format: "%08x", UsenetCRC32.checksum(of: payload))
        let wire = Data("=ybegin line=128 size=3 name=a.bin\r\n..XY\r\n=yend size=3 crc32=\(crc)".utf8)
        let segment = try UsenetYEnc.decode(body: wire)
        XCTAssertEqual(segment.data, payload)
        XCTAssertEqual(segment.crcMatches, true)
        XCTAssertThrowsError(try UsenetYEnc.decode(body: Data()))
    }

    func testBodyTerminator() {
        let full = Data("line1\r\nline2\r\n.\r\n222 next".utf8)
        let end = UsenetNNTP.bodyTerminator(in: full, from: 0)
        XCTAssertEqual(end?.bodyEnd, 12)
        XCTAssertEqual(end?.restStart, 17)
        XCTAssertEqual(UsenetNNTP.bodyTerminator(in: Data(".\r\n".utf8), from: 0)?.restStart, 3)
        XCTAssertNil(UsenetNNTP.bodyTerminator(in: Data("a\r\n..b\r\n".utf8), from: 0))
        XCTAssertNil(UsenetNNTP.bodyTerminator(in: Data("a\r\n.".utf8), from: 0))
        // Found again when the search resumes a few bytes back.
        XCTAssertEqual(UsenetNNTP.bodyTerminator(in: full, from: 10)?.bodyEnd, 12)
        var framer = UsenetLineFramer()
        _ = framer.append(Data("partial".utf8))
        XCTAssertEqual(framer.takePending(), Data("partial".utf8))
        XCTAssertEqual(framer.pendingCount, 0)
    }

    func testStatusParsing() {
        let status = UsenetNNTPStatus(string: "281 Authentication accepted")
        XCTAssertEqual(status?.code, 281)
        XCTAssertEqual(status?.text, "Authentication accepted")
        XCTAssertTrue(status?.isSuccess == true)
        XCTAssertTrue(UsenetNNTPStatus(string: "381 more")?.isContinue == true)
        XCTAssertTrue(UsenetNNTPStatus(string: "430 No such article")?.isError == true)
        XCTAssertNil(UsenetNNTPStatus(string: "ok"))
    }

    func testDotUnstuffingAndTerminator() {
        XCTAssertEqual(UsenetNNTP.processBodyLine(Data(".".utf8)), .terminator)
        XCTAssertEqual(UsenetNNTP.processBodyLine(Data("..abc".utf8)), .content(Data(".abc".utf8)))
        XCTAssertEqual(UsenetNNTP.processBodyLine(Data("abc".utf8)), .content(Data("abc".utf8)))
        XCTAssertEqual(UsenetNNTP.command("BODY <a@b>"), Data("BODY <a@b>\r\n".utf8))
    }

    func testLineFramerKeepsPartialLines() {
        var framer = UsenetLineFramer()
        XCTAssertEqual(framer.append(Data("222 0 <a@b>\r\nfir".utf8)), [Data("222 0 <a@b>".utf8)])
        XCTAssertEqual(framer.pendingCount, 3)
        XCTAssertEqual(framer.append(Data("st\r\n.\r\n".utf8)), [Data("first".utf8), Data(".".utf8)])
        XCTAssertEqual(framer.pendingCount, 0)
    }

    func testTakenDownArticlesCountAsMissing() {
        // 451: an article taken down (DMCA), which some providers answer on BODY only.
        for code in [420, 423, 430, 451] {
            XCTAssertTrue(UsenetNNTPConnection.missingArticleCodes.contains(code), "\(code)")
        }
        // Connection and login problems are not missing articles.
        for code in [205, 400, 480, 481, 500, 502, 503] {
            XCTAssertFalse(UsenetNNTPConnection.missingArticleCodes.contains(code), "\(code)")
        }
        XCTAssertFalse(UsenetNNTPError.articleUnavailable(code: 451).isTransient)
    }

    func testTransientErrors() {
        XCTAssertTrue(UsenetNNTPError.timeout.isTransient)
        XCTAssertTrue(UsenetNNTPError.connectionClosed.isTransient)
        XCTAssertFalse(UsenetNNTPError.articleUnavailable(code: 430).isTransient)
        XCTAssertFalse(UsenetNNTPError.authenticationFailed(481).isTransient)
    }
}

// MARK: - NZB parsing and file choice

final class UsenetNZBTests: XCTestCase {
    private func sampleNZB() throws -> UsenetNZB {
        try UsenetNZB.parse(UsenetFixture.nzb([
            (#"[1/4] - "Show.S01E01.1080p.mkv" yEnc (1/3)"#, [("<a3@x>", 300, 3), ("a1@x", 300, 1), ("a2@x", 300, 2), ("dup@x", 300, 2)]),
            (#"[2/4] - "Show.S01E01.1080p.par2" yEnc (1/1)"#, [("p@x", 10, 1)]),
            (#"[3/4] - "Show.S01E01.sample.mkv" yEnc (1/1)"#, [("s@x", 50, 1)]),
            (#"[4/4] - "Show.S01E01.nfo" yEnc (1/1)"#, [("n@x", 5, 1)]),
        ]))
    }

    func testParseOrdersAndDedupesSegments() throws {
        let nzb = try sampleNZB()
        XCTAssertEqual(nzb.title, "Test Release")
        XCTAssertEqual(nzb.password, "secret")
        XCTAssertEqual(nzb.files.count, 4)
        let main = nzb.files[0]
        XCTAssertEqual(main.name, "Show.S01E01.1080p.mkv")
        XCTAssertEqual(main.segments.map(\.number), [1, 2, 3])
        XCTAssertEqual(main.segments.map(\.messageID), ["a1@x", "a2@x", "a3@x"])
        XCTAssertEqual(main.encodedBytes, 900)
    }

    private func entries(_ nzb: UsenetNZB) -> [UsenetPlayableEntry] {
        let names = nzb.files.map(\.name)
        let roles = names.map(UsenetReleaseResolver.role(ofName:))
        return UsenetReleaseResolver.plainAndSplitEntries(files: nzb.files, names: names, roles: roles)
            .sorted { $0.order < $1.order }
    }

    func testPicksLargestVideoByDefault() throws {
        let chosen = UsenetReleaseResolver.choose(entries(try sampleNZB()), mustInclude: nil, fileIdx: nil)
        XCTAssertEqual(chosen?.name, "Show.S01E01.1080p.mkv")
    }

    func testDiscImagesPlayLikeVideos() throws {
        let nzb = try UsenetNZB.parse(UsenetFixture.nzb([
            (#"[1/3] - "Movie.2019.COMPLETE.BLURAY.iso" yEnc (1/2)"#, [("i1@x", 900, 1), ("i2@x", 900, 2)]),
            (#"[2/3] - "Movie.2019.sample.m2ts" yEnc (1/1)"#, [("s@x", 50, 1)]),
            (#"[3/3] - "Movie.2019.nfo" yEnc (1/1)"#, [("n@x", 5, 1)]),
        ]))
        XCTAssertEqual(UsenetReleaseResolver.choose(entries(nzb), mustInclude: nil, fileIdx: nil)?.name, "Movie.2019.COMPLETE.BLURAY.iso")
        XCTAssertTrue(UsenetReleaseResolver.isPlayableName("Movie.ISO"))
        XCTAssertFalse(UsenetReleaseResolver.isVideoName("Movie.iso"))
    }

    func testADiscIsNeverPlayedForAnotherEpisode() {
        let disc = [UsenetPlayableEntry(name: "Show.S01.DISC1.BLURAY.iso", source: .plain(0), size: 900, order: 0)]
        XCTAssertNil(UsenetReleaseResolver.choose(disc, mustInclude: "S01E02", fileIdx: nil))
        let named = [UsenetPlayableEntry(name: "Show.S01E02.BLURAY.iso", source: .plain(0), size: 900, order: 0)]
        XCTAssertEqual(UsenetReleaseResolver.choose(named, mustInclude: "S01E02", fileIdx: nil)?.name, "Show.S01E02.BLURAY.iso")
        // Without an episode to find, a lone disc plays.
        XCTAssertEqual(UsenetReleaseResolver.choose(disc, mustInclude: nil, fileIdx: nil)?.name, "Show.S01.DISC1.BLURAY.iso")
    }

    func testTrailerInSeriesTitleDoesNotExcludeEpisode() {
        let candidates = [
            UsenetPlayableEntry(name: "Trailer.Park.Boys.S01E01.1080p.mkv", source: .plain(0), size: 200, order: 0),
            UsenetPlayableEntry(name: "Other.S01E01.mkv", source: .plain(1), size: 100, order: 1),
            UsenetPlayableEntry(name: "Trailer.Park.Boys.S01E01.sample.mkv", source: .plain(2), size: 400, order: 2),
            UsenetPlayableEntry(name: "Show.S01E01.trailer.mkv", source: .plain(3), size: 500, order: 3),
        ]
        XCTAssertEqual(
            UsenetReleaseResolver.choose(candidates, mustInclude: nil, fileIdx: nil)?.name,
            candidates[0].name
        )
        // Explicit addon selections continue to take precedence.
        XCTAssertEqual(UsenetReleaseResolver.choose(candidates, mustInclude: nil, fileIdx: 2)?.name, candidates[2].name)
    }

    func testFileMustIncludeRegexWins() throws {
        let chosen = UsenetReleaseResolver.choose(entries(try sampleNZB()), mustInclude: "(?:sample)|(?:trailer)", fileIdx: nil)
        XCTAssertEqual(chosen?.name, "Show.S01E01.sample.mkv")
    }

    func testFileIdxAmongVideos() throws {
        let list = entries(try sampleNZB())
        XCTAssertEqual(UsenetReleaseResolver.choose(list, mustInclude: nil, fileIdx: 1)?.name, "Show.S01E01.sample.mkv")
        XCTAssertEqual(UsenetReleaseResolver.choose(list, mustInclude: nil, fileIdx: 9)?.name, "Show.S01E01.1080p.mkv")
    }

    func testPackWithoutTheEpisodeIsNotPlayed() throws {
        let pack = entries(try UsenetNZB.parse(UsenetFixture.nzb([
            (#""Show.S01E01.mkv" yEnc (1/1)"#, [("e1@x", 500, 1)]),
            (#""Show.S01E02.mkv" yEnc (1/1)"#, [("e2@x", 520, 1)]),
            (#""Show.S01E03.mkv" yEnc (1/1)"#, [("e3@x", 510, 1)]),
        ])))
        XCTAssertEqual(UsenetReleaseResolver.choose(pack, mustInclude: "S01E02", fileIdx: nil)?.name, "Show.S01E02.mkv")
        XCTAssertNil(UsenetReleaseResolver.choose(pack, mustInclude: "S01E09", fileIdx: nil))
        // One episode plus its sample is a single release: still played.
        XCTAssertEqual(UsenetReleaseResolver.choose(entries(try sampleNZB()), mustInclude: "S01E09", fileIdx: nil)?.name,
                       "Show.S01E01.1080p.mkv")
        // A single file is played even when the pattern doesn't fit it.
        let single = [UsenetPlayableEntry(name: "Movie.mp4", source: .plain(0), size: 10, order: 0)]
        XCTAssertEqual(UsenetReleaseResolver.choose(single, mustInclude: "\\.mkv$", fileIdx: nil)?.name, "Movie.mp4")
    }

    /// AIOStreams passes a pack's episode only as `behaviorHints.filename`: that file plays,
    /// not the pack's largest episode.
    func testNamedFilePicksTheEpisodeInAPack() throws {
        let hinted = "[RH] Asobi ni Iku yo! - 01 [Dual Audio] [BDRip] [1080p].mkv"
        var pack: [UsenetPlayableEntry] = []
        for number in 1...12 {
            let name = String(format: "Asobi/[RH] Asobi ni Iku yo! - %02d [Dual Audio] [BDRip] [1080p].mkv", number)
            pack.append(UsenetPlayableEntry(name: name, source: .plain(number - 1), size: 1000 + number, order: number - 1))
        }
        let choose = UsenetReleaseResolver.choose
        XCTAssertEqual(choose(pack, nil, nil, hinted)?.name, "Asobi/" + hinted)
        XCTAssertEqual(choose(pack, nil, nil, hinted.uppercased())?.name, "Asobi/" + hinted)
        // The name wins over an index, the add-on's own pattern over the name.
        XCTAssertEqual(choose(pack, nil, 4, hinted)?.name, "Asobi/" + hinted)
        XCTAssertEqual(choose(pack, "- 03 ", nil, hinted)?.name, pack[2].name)
        // A name that isn't there (an obfuscated upload, a release title) changes nothing.
        XCTAssertEqual(choose(pack, nil, nil, "a8f7c2.mkv")?.name, pack[11].name)
        XCTAssertEqual(choose(pack, nil, 4, "Asobi.S01.1080p.BluRay")?.name, pack[4].name)
        XCTAssertEqual(choose(pack, nil, nil, nil)?.name, pack[11].name)
    }

    func testNamedFileIsAVideoNameWithoutFolders() throws {
        let name = UsenetReleaseResolver.videoName
        XCTAssertEqual(name("Season 1/Show - 01.mkv"), "Show - 01.mkv")
        XCTAssertEqual(name(#"Season 1\Show - 01.mkv"#), "Show - 01.mkv")
        XCTAssertNil(name("Show.S01.1080p.BluRay.x264-GRP"))
        XCTAssertNil(name("  "))
        XCTAssertNil(name(nil))
        // As a pattern: the video and the subtitles named like it, not the next episode.
        let pattern = try XCTUnwrap(UsenetReleaseResolver.pattern(forFilename: "[RH] Show - 01 [1080p].mkv"))
        let regex = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        func fits(_ file: String) -> Bool { regex.firstMatch(in: file, range: NSRange(file.startIndex..., in: file)) != nil }
        XCTAssertTrue(fits("[RH] Show - 01 [1080p].mkv"))
        XCTAssertTrue(fits("[RH] Show - 01 [1080p].en.ass"))
        XCTAssertFalse(fits("[RH] Show - 02 [1080p].mkv"))
    }

    func testUsenetStreamCarriesTheNamedFile() throws {
        func spec(_ json: String) throws -> UsenetStreamSpec? {
            try JSONDecoder().decode(StreamAddonStreamDTO.self, from: Data(json.utf8)).usenetSpec
        }
        let named = try XCTUnwrap(spec(#"""
        {"nzbUrl": "https://indexer.example.com/get/1.nzb",
         "behaviorHints": {"filename": "[kiki] Girls Band Cry - S01E08.mkv"}}
        """#))
        XCTAssertEqual(named.filename, "[kiki] Girls Band Cry - S01E08.mkv")
        XCTAssertNil(named.fileMustInclude)
        XCTAssertEqual(named.filePattern, NSRegularExpression.escapedPattern(for: "[kiki] Girls Band Cry - S01E08"))
        // It survives the trip through the stream's URL.
        XCTAssertEqual(UsenetStreamSpec(url: named.url), named)
        // The add-on's own pattern still narrows first.
        let explicit = try XCTUnwrap(spec(#"""
        {"nzbUrl": "https://indexer.example.com/get/1.nzb", "fileMustInclude": "S01E08",
         "behaviorHints": {"filename": "[kiki] Girls Band Cry - S01E08.mkv"}}
        """#))
        XCTAssertEqual(explicit.filePattern, "(?:S01E08)")
        // A release title names no file.
        XCTAssertNil(try XCTUnwrap(spec(#"""
        {"nzbUrl": "https://indexer.example.com/get/1.nzb", "behaviorHints": {"filename": "Girls.Band.Cry.S01.1080p"}}
        """#)).filename)
    }

    func testJavaScriptStylePatterns() {
        let normalized = UsenetReleaseResolver.normalizedPattern
        XCTAssertEqual(normalized("/E05|- 05/i"), "E05|- 05")
        XCTAssertEqual(normalized(" /.mkv$|.mp4$/i "), ".mkv$|.mp4$")
        XCTAssertEqual(normalized("/S01E05/"), "S01E05")
        XCTAssertEqual(normalized("S01E05"), "S01E05")
        XCTAssertEqual(normalized("/path/to"), "/path/to")
        XCTAssertEqual(normalized("//"), "//")
    }

    func testRolesFromNames() {
        let role = UsenetReleaseResolver.role(ofName:)
        XCTAssertEqual(role("Show.S01E01.mkv"), .video)
        XCTAssertEqual(role("Movie.part01.rar"), .rar)
        XCTAssertEqual(role("Movie.r07"), .rar)
        XCTAssertEqual(role("Movie.vol03+04.par2"), .par2)
        XCTAssertEqual(role("Movie.nfo"), .sidecar)
        XCTAssertEqual(role("Movie.7z"), .sevenZip)
        XCTAssertEqual(role("Movie.mkv.001"), .split)
        XCTAssertEqual(role("Movie.2019.COMPLETE.BLURAY.iso"), .image)
        XCTAssertEqual(role("Movie.DVD.img"), .image)
        XCTAssertEqual(role("Movie.iso.001"), .split)
        XCTAssertEqual(role("a8f3e1c9b2d47e6f"), .unknown)
        XCTAssertEqual(role("Show.S01E01.1080p"), .unknown)
    }

    func testRarVolumesGroupIntoOrderedSets() {
        let names = ["Movie.part02.rar", "Movie.part01.rar", "Movie.par2", "Other.rar", "Other.r01", "Other.r00"]
        let roles = names.map(UsenetReleaseResolver.role(ofName:))
        let sets = UsenetReleaseResolver.rarSets(names: names, roles: roles, obfuscated: [])
        XCTAssertEqual(sets, [[1, 0], [3, 5, 4]])
        XCTAssertEqual(UsenetReleaseResolver.rarVolumeKey("Movie.part10.rar")?.number, 10)
        XCTAssertEqual(UsenetReleaseResolver.rarVolumeKey("Other.r00")?.number, 1)
        XCTAssertEqual(UsenetReleaseResolver.rarVolumeKey("Other.rar")?.number, 0)
    }

    func testSplitPartsBecomeOneEntry() throws {
        let nzb = try UsenetNZB.parse(UsenetFixture.nzb([
            (#""Movie.mkv.002" yEnc (1/1)"#, [("b@x", 400, 1)]),
            (#""Movie.mkv.001" yEnc (1/1)"#, [("a@x", 500, 1)]),
        ]))
        let list = entries(nzb)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?.name, "Movie.mkv")
        XCTAssertEqual(list.first?.source, .split([1, 0]))
        XCTAssertEqual(list.first?.size, 900)
    }

    func testGzipNZB() throws {
        let gz = Data(base64Encoded: "H4sIAAAAAAAC/z1OSw7CIBS8CmFhdMMD3SmlLuoNvIA0T0ULaKHF9vQ+o3E1n8xkRtcv37ER++RiqLgSktdGh9ky8kOq+DXnxxaglCICltm6INrooTk2sJZyAxTlRp9dhywN9oZtrvjiOcS883F0KPx9/Eo2HULLlgrUigoJLx5DTn/G7JSR9pSUnIXBW+xJcHPaWw2/jPkz6sFnk4AOmDc90bFHxgAAAA==")!
        XCTAssertTrue(UsenetGzip.isGzip(gz))
        let nzb = try UsenetNZB.parse(gz)
        XCTAssertEqual(nzb.files.first?.name, "movie.mkv")
        XCTAssertEqual(nzb.files.first?.segments.first?.messageID, "a@b")
    }

    func testGarbageIsUnreadable() {
        XCTAssertThrowsError(try UsenetNZB.parse(Data("<html><body>login</body".utf8)))
    }
}

// MARK: - RAR, PAR2, sniffing

private enum FormatFixture {
    static func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
    static func le32(_ v: Int) -> [UInt8] {
        let low: [UInt8] = le16(v & 0xFFFF)
        return low + le16((v >> 16) & 0xFFFF)
    }
    static func le64(_ v: Int) -> [UInt8] {
        let low: [UInt8] = le32(v & 0xFFFF_FFFF)
        return low + le32(v >> 32)
    }

    static func vint(_ value: Int) -> [UInt8] {
        var v = value
        var out: [UInt8] = []
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v > 0 { byte |= 0x80 }
            out.append(byte)
        } while v > 0
        return out
    }

    /// A RAR 4 volume holding `dataBytes` bytes of one entry.
    static func rar4(name: String, packed: Int, unpacked: Int, method: UInt8 = 0x30, fileFlags: Int = 0,
                     firstVolume: Bool, dataBytes: Int) -> (data: Data, dataOffset: Int) {
        let nameBytes = Array(name.utf8)
        var b: [UInt8] = UsenetRar.rar4Signature
        // Main header: CRC, type, flags, size, 6 reserved bytes.
        b.append(contentsOf: [0, 0, 0x73])
        b.append(contentsOf: le16(0x0001 | (firstVolume ? 0x0100 : 0)))
        b.append(contentsOf: le16(13))
        b.append(contentsOf: [UInt8](repeating: 0, count: 6))
        // File header.
        b.append(contentsOf: [0, 0, 0x74])
        b.append(contentsOf: le16(0x8000 | fileFlags))
        b.append(contentsOf: le16(32 + nameBytes.count))
        b.append(contentsOf: le32(packed))
        b.append(contentsOf: le32(unpacked))
        b.append(2)                          // host OS
        b.append(contentsOf: le32(0))        // CRC
        b.append(contentsOf: le32(0))        // time
        b.append(29)                         // version
        b.append(method)
        b.append(contentsOf: le16(nameBytes.count))
        b.append(contentsOf: le32(0x20))     // attributes
        b.append(contentsOf: nameBytes)
        let offset = b.count
        b.append(contentsOf: [UInt8](repeating: 0xAB, count: dataBytes))
        return (Data(b), offset)
    }

    /// A RAR 5 volume (number `volume`) holding `dataBytes` bytes of one entry.
    static func rar5(name: String, unpacked: Int, volume: Int, continuesFromPrevious: Bool, continuesInNext: Bool,
                     method: Int = 0, encrypted: Bool = false, dataBytes: Int) -> (data: Data, dataOffset: Int) {
        var b: [UInt8] = UsenetRar.rar5Signature

        var main: [UInt8] = vint(1)
        main.append(contentsOf: vint(0))
        main.append(contentsOf: vint(0x0001 | (volume > 0 ? 0x0002 : 0)))
        if volume > 0 { main.append(contentsOf: vint(volume)) }
        b.append(contentsOf: [0, 0, 0, 0])
        b.append(contentsOf: vint(main.count))
        b.append(contentsOf: main)

        var flags = 0x0002
        if continuesFromPrevious { flags |= 0x0008 }
        if continuesInNext { flags |= 0x0010 }
        var extra: [UInt8] = []
        if encrypted {
            extra.append(contentsOf: vint(1))
            extra.append(contentsOf: vint(0x01))
            flags |= 0x0001
        }
        let nameBytes = Array(name.utf8)
        var file: [UInt8] = vint(2)
        file.append(contentsOf: vint(flags))
        if !extra.isEmpty { file.append(contentsOf: vint(extra.count)) }
        file.append(contentsOf: vint(dataBytes))
        file.append(contentsOf: vint(0))           // file flags
        file.append(contentsOf: vint(unpacked))
        file.append(contentsOf: vint(0))           // attributes
        file.append(contentsOf: vint(method << 7)) // compression
        file.append(contentsOf: vint(0))           // host OS
        file.append(contentsOf: vint(nameBytes.count))
        file.append(contentsOf: nameBytes)
        file.append(contentsOf: extra)
        b.append(contentsOf: [0, 0, 0, 0])
        b.append(contentsOf: vint(file.count))
        b.append(contentsOf: file)
        let offset = b.count
        b.append(contentsOf: [UInt8](repeating: 0xCD, count: dataBytes))
        return (Data(b), offset)
    }

    /// One RAR 4 file block (header + stored data) to append after a volume's headers.
    static func rar4FileBlock(name: String, packed: Int, unpacked: Int, fileFlags: Int = 0) -> [UInt8] {
        let nameBytes = Array(name.utf8)
        var b: [UInt8] = [0, 0, 0x74]
        b.append(contentsOf: le16(0x8000 | fileFlags))
        b.append(contentsOf: le16(32 + nameBytes.count))
        b.append(contentsOf: le32(packed))
        b.append(contentsOf: le32(unpacked))
        b.append(2)
        b.append(contentsOf: le32(0))
        b.append(contentsOf: le32(0))
        b.append(29)
        b.append(0x30)
        b.append(contentsOf: le16(nameBytes.count))
        b.append(contentsOf: le32(0x20))
        b.append(contentsOf: nameBytes)
        b.append(contentsOf: [UInt8](repeating: 0xEE, count: packed))
        return b
    }

    static func par2FileDescription(name: String, head: Data) -> Data {
        var body: [UInt8] = [UInt8](repeating: 1, count: 16)    // file ID
        body.append(contentsOf: [UInt8](repeating: 2, count: 16)) // full MD5
        body.append(contentsOf: [UInt8](UsenetPar2.hash16k(head)))
        body.append(contentsOf: le64(head.count))
        var nameBytes = Array(name.utf8)
        while nameBytes.count % 4 != 0 { nameBytes.append(0) }
        body.append(contentsOf: nameBytes)
        var packet: [UInt8] = UsenetPar2.magic
        packet.append(contentsOf: le64(64 + body.count))
        packet.append(contentsOf: [UInt8](repeating: 0, count: 32)) // packet MD5 + set ID
        packet.append(contentsOf: UsenetPar2.fileDescriptionType)
        packet.append(contentsOf: body)
        return Data(packet)
    }
}

final class UsenetFormatTests: XCTestCase {
    func testRar4StoredVolumesMapToExtents() throws {
        let first = FormatFixture.rar4(name: "Movie.mkv", packed: 100, unpacked: 180, fileFlags: 0x02, firstVolume: true, dataBytes: 100)
        let second = FormatFixture.rar4(name: "Movie.mkv", packed: 80, unpacked: 180, fileFlags: 0x01, firstVolume: false, dataBytes: 80)
        let v1 = try XCTUnwrap(UsenetRar.parseVolume(first.data))
        let v2 = try XCTUnwrap(UsenetRar.parseVolume(second.data))
        XCTAssertEqual(v1.format, .rar4)
        XCTAssertEqual(v1.isFirstVolume, true)
        XCTAssertEqual(v1.entries.first?.name, "Movie.mkv")
        XCTAssertEqual(v1.entries.first?.dataOffset, Int64(first.dataOffset))
        XCTAssertEqual(v1.entries.first?.isStored, true)
        XCTAssertEqual(v2.entries.first?.continuesFromPrevious, true)

        let extents = try UsenetReleaseResolver.rarExtents([v1, v2], innerName: "Movie.mkv")
        XCTAssertEqual(extents, [
            UsenetExtent(volume: 0, offset: Int64(first.dataOffset), length: 100),
            UsenetExtent(volume: 1, offset: Int64(second.dataOffset), length: 80),
        ])
    }

    func testRar4CompressedEncryptedAndIncomplete() throws {
        let compressed = try XCTUnwrap(UsenetRar.parseVolume(
            FormatFixture.rar4(name: "Movie.mkv", packed: 50, unpacked: 90, method: 0x33, firstVolume: true, dataBytes: 50).data))
        XCTAssertThrowsError(try UsenetReleaseResolver.rarExtents([compressed], innerName: "Movie.mkv")) {
            XCTAssertEqual($0 as? UsenetError, .archiveCompressed("Movie.mkv"))
        }
        let locked = try XCTUnwrap(UsenetRar.parseVolume(
            FormatFixture.rar4(name: "Movie.mkv", packed: 50, unpacked: 50, fileFlags: 0x04, firstVolume: true, dataBytes: 50).data))
        XCTAssertThrowsError(try UsenetReleaseResolver.rarExtents([locked], innerName: "Movie.mkv")) {
            XCTAssertEqual($0 as? UsenetError, .archiveEncrypted)
        }
        let partial = try XCTUnwrap(UsenetRar.parseVolume(
            FormatFixture.rar4(name: "Movie.mkv", packed: 100, unpacked: 180, fileFlags: 0x02, firstVolume: true, dataBytes: 100).data))
        XCTAssertThrowsError(try UsenetReleaseResolver.rarExtents([partial], innerName: "Movie.mkv")) {
            XCTAssertEqual($0 as? UsenetError, .releaseIncomplete)
        }
    }

    func testRar5VolumesNumbersAndExtents() throws {
        let first = FormatFixture.rar5(name: "Show/E01.mkv", unpacked: 300, volume: 0, continuesFromPrevious: false, continuesInNext: true, dataBytes: 200)
        let second = FormatFixture.rar5(name: "Show/E01.mkv", unpacked: 300, volume: 1, continuesFromPrevious: true, continuesInNext: false, dataBytes: 100)
        let v1 = try XCTUnwrap(UsenetRar.parseVolume(first.data))
        let v2 = try XCTUnwrap(UsenetRar.parseVolume(second.data))
        XCTAssertEqual(v1.format, .rar5)
        XCTAssertEqual(v1.volumeNumber, 0)
        XCTAssertEqual(v2.volumeNumber, 1)
        XCTAssertEqual(v1.entries.first?.packedSize, 200)
        XCTAssertEqual(v1.entries.first?.unpackedSize, 300)
        XCTAssertEqual(v1.entries.first?.dataOffset, Int64(first.dataOffset))

        // Obfuscated volumes arrive in any order; RAR 5 numbers put them right.
        let ordered = UsenetReleaseResolver.orderObfuscated([(index: 7, head: "b", volume: v2), (index: 3, head: "a", volume: v1)])
        XCTAssertEqual(ordered.map { $0.index }, [3, 7])

        let extents = try UsenetReleaseResolver.rarExtents([v1, v2], innerName: "Show/E01.mkv")
        XCTAssertEqual(extents.map(\.length), [200, 100])
        XCTAssertEqual(extents.map(\.offset), [Int64(first.dataOffset), Int64(second.dataOffset)])
    }

    func testMultiFileRarHeadersAcrossTheBuffer() throws {
        // Volume: E01 (100 bytes) then E02's header and data.
        var bytes = [UInt8](FormatFixture.rar4(name: "E01.mkv", packed: 100, unpacked: 100, firstVolume: true, dataBytes: 100).data)
        let secondHeaderAt = bytes.count
        bytes += FormatFixture.rar4FileBlock(name: "E02.mkv", packed: 60, unpacked: 60)

        let whole = try XCTUnwrap(UsenetRar.parseVolume(Data(bytes)))
        XCTAssertEqual(whole.entries.map(\.name), ["E01.mkv", "E02.mkv"])

        // Only the first article's worth: stops at E01's data, points at E02's header.
        var partial = try XCTUnwrap(UsenetRar.parseVolume(Data(bytes.prefix(secondHeaderAt - 40))))
        XCTAssertEqual(partial.entries.map(\.name), ["E01.mkv"])
        XCTAssertEqual(partial.pendingHeaderOffset, Int64(secondHeaderAt))
        UsenetRar.continueVolume(&partial, bytes: Data(bytes[secondHeaderAt...]), at: Int64(secondHeaderAt))
        XCTAssertEqual(partial.entries.map(\.name), ["E01.mkv", "E02.mkv"])
        XCTAssertEqual(partial.entries.last?.dataOffset, whole.entries.last?.dataOffset)
    }

    func testRarExtentsForAFileStartingInALaterVolume() throws {
        // Volume 0: E01 whole, then E02's first 30 bytes; volume 1: the other 50.
        var first = [UInt8](FormatFixture.rar4(name: "E01.mkv", packed: 100, unpacked: 100, firstVolume: true, dataBytes: 100).data)
        first += FormatFixture.rar4FileBlock(name: "E02.mkv", packed: 30, unpacked: 80, fileFlags: 0x02)
        let second = FormatFixture.rar4(name: "E02.mkv", packed: 50, unpacked: 80, fileFlags: 0x01, firstVolume: false, dataBytes: 50)
        // Volume 2: E03 on its own.
        let third = FormatFixture.rar4(name: "E03.mkv", packed: 70, unpacked: 70, firstVolume: false, dataBytes: 70)
        let volumes = try [Data(first), second.data, third.data].map { try XCTUnwrap(UsenetRar.parseVolume($0)) }

        let e02 = try UsenetReleaseResolver.rarExtents(volumes, innerName: "E02.mkv")
        XCTAssertEqual(e02.map(\.volume), [0, 1])
        XCTAssertEqual(e02.map(\.length), [30, 50])
        XCTAssertEqual(e02.last?.offset, Int64(second.dataOffset))

        let e03 = try UsenetReleaseResolver.rarExtents(volumes, innerName: "E03.mkv")
        XCTAssertEqual(e03, [UsenetExtent(volume: 2, offset: Int64(third.dataOffset), length: 70)])
        XCTAssertThrowsError(try UsenetReleaseResolver.rarExtents(volumes, innerName: "E09.mkv"))
    }

    func testMultiFileSetHeuristic() {
        XCTAssertFalse(UsenetReleaseResolver.isMultiFileSet(listedBytes: 900, encodedSetBytes: 1000))
        XCTAssertTrue(UsenetReleaseResolver.isMultiFileSet(listedBytes: 300, encodedSetBytes: 1000))
        XCTAssertFalse(UsenetReleaseResolver.isMultiFileSet(listedBytes: 0, encodedSetBytes: 0))
    }

    func testRar5CompressedAndEncrypted() throws {
        let compressed = try XCTUnwrap(UsenetRar.parseVolume(FormatFixture.rar5(
            name: "a.mkv", unpacked: 10, volume: 0, continuesFromPrevious: false, continuesInNext: false, method: 3, dataBytes: 10).data))
        XCTAssertEqual(compressed.entries.first?.isStored, false)
        let locked = try XCTUnwrap(UsenetRar.parseVolume(FormatFixture.rar5(
            name: "a.mkv", unpacked: 10, volume: 0, continuesFromPrevious: false, continuesInNext: false, encrypted: true, dataBytes: 10).data))
        XCTAssertEqual(locked.entries.first?.isEncrypted, true)
        XCTAssertEqual(locked.entries.first?.name, "a.mkv")
    }

    func testPar2RestoresNames() {
        let head = Data((0..<40_000).map { UInt8($0 % 251) })
        var data = Data("junk before the first packet".utf8)
        data.append(FormatFixture.par2FileDescription(name: "Movie.2024.1080p.mkv", head: head))
        data.append(FormatFixture.par2FileDescription(name: "Movie.2024.1080p.nfo", head: Data("nfo".utf8)))
        let descriptions = UsenetPar2.fileDescriptions(in: data)
        XCTAssertEqual(descriptions.count, 2)
        XCTAssertEqual(descriptions.first?.name, "Movie.2024.1080p.mkv")
        XCTAssertEqual(descriptions.first?.length, 40_000)
        // Only the first 16 KiB count.
        XCTAssertEqual(descriptions.first?.hash16k, UsenetPar2.hash16k(head.prefix(20_000)))
        XCTAssertTrue(UsenetPar2.isPar2(FormatFixture.par2FileDescription(name: "x", head: head)))
    }

    func testSniffing() {
        XCTAssertEqual(UsenetSniff.kind(of: Data([0x1A, 0x45, 0xDF, 0xA3, 0x01])), .video("mkv"))
        var mp4 = Data([0, 0, 0, 0x20])
        mp4.append(Data("ftypisom".utf8))
        XCTAssertEqual(UsenetSniff.kind(of: mp4), .video("mp4"))
        XCTAssertEqual(UsenetSniff.kind(of: Data(UsenetRar.rar5Signature) + Data([1, 2, 3])), .rar)
        XCTAssertEqual(UsenetSniff.kind(of: Data(UsenetRar.rar4Signature) + Data([1, 2, 3])), .rar)
        XCTAssertEqual(UsenetSniff.kind(of: Data(UsenetPar2.magic) + Data([0, 0])), .par2)
        XCTAssertEqual(UsenetSniff.kind(of: Data([0x50, 0x4B, 0x03, 0x04, 0])), .zip)
        var ts = Data(count: 600)
        ts[0] = 0x47; ts[188] = 0x47; ts[376] = 0x47
        XCTAssertEqual(UsenetSniff.kind(of: ts), .video("ts"))
        XCTAssertEqual(UsenetSniff.kind(of: Data("hello world".utf8)), .unknown)
        // A disc image: its volume recognition sequence starts at sector 16.
        for identifier in ["NSR03", "BEA01", "CD001"] {
            var image = Data(count: 40_000)
            image.replaceSubrange((16 * 2048 + 1)..<(16 * 2048 + 6), with: Data(identifier.utf8))
            XCTAssertEqual(UsenetSniff.kind(of: image), .discImage, identifier)
        }
        var bluRay = Data(count: 40_000)
        bluRay.replaceSubrange((17 * 2048 + 1)..<(17 * 2048 + 6), with: Data("NSR03".utf8))
        XCTAssertEqual(UsenetSniff.kind(of: bluRay), .discImage)
        XCTAssertEqual(UsenetSniff.kind(of: Data(count: 40_000)), .unknown)
        XCTAssertEqual(UsenetSniff.kind(of: Data(count: 2048)), .unknown)
    }
}

// MARK: - Sources, health check, stats

final class UsenetSourceTests: XCTestCase {
    func testLocateAcrossExtents() {
        let extents = [UsenetExtent(volume: 0, offset: 10, length: 100), UsenetExtent(volume: 1, offset: 5, length: 50)]
        let starts: [Int64] = [0, 100]
        XCTAssertEqual(UsenetStreamSource.locate(0, extents: extents, starts: starts)?.volumeOffset, 10)
        XCTAssertEqual(UsenetStreamSource.locate(99, extents: extents, starts: starts)?.volumeOffset, 109)
        XCTAssertEqual(UsenetStreamSource.locate(100, extents: extents, starts: starts)?.extent, 1)
        XCTAssertEqual(UsenetStreamSource.locate(100, extents: extents, starts: starts)?.volumeOffset, 5)
        XCTAssertEqual(UsenetStreamSource.locate(149, extents: extents, starts: starts)?.volumeOffset, 54)
        XCTAssertNil(UsenetStreamSource.locate(150, extents: extents, starts: starts))
        XCTAssertNil(UsenetStreamSource.locate(-1, extents: extents, starts: starts))
    }

    private func source(segmentCounts: [Int]) throws -> UsenetStreamSource {
        let head = try UsenetYEnc.decode(bodyLines: UsenetFixture.yEncLines(Data(count: 10), name: "a.mkv"))
        let volumes = segmentCounts.enumerated().map { volume, count in
            UsenetFile(subject: "v\(volume)", name: "v\(volume)", segments: (0..<count).map {
                UsenetSegment(messageID: "v\(volume)-\($0)@x", bytes: 100, number: $0 + 1)
            })
        }
        return UsenetStreamSource(
            name: "a.mkv", kind: .rar, volumes: volumes,
            extents: volumes.indices.map { UsenetExtent(volume: $0, offset: 0, length: 10) },
            firstArticles: volumes.map { _ in head }
        )
    }

    func testHealthSamplesSkipFirstArticlesAndIncludeTail() throws {
        let small = UsenetHealthCheck.samples(for: try source(segmentCounts: [5, 5]))
        XCTAssertEqual(small.count, 8)
        XCTAssertFalse(small.contains("v0-0@x"))
        XCTAssertFalse(small.contains("v1-0@x"))
        XCTAssertEqual(small.last, "v1-4@x")

        let large = UsenetHealthCheck.samples(for: try source(segmentCounts: [30]))
        XCTAssertEqual(large.count, UsenetHealthCheck.sampleCount)
        XCTAssertEqual(large.first, "v0-1@x")
        XCTAssertEqual(large.last, "v0-29@x")
        XCTAssertEqual(Set(large).count, large.count)
        XCTAssertEqual(try source(segmentCounts: [5, 5]).totalSize, 20)
    }

    func testTwoSamplesFromInsideTheReleaseAreDownloaded() throws {
        let samples = UsenetHealthCheck.samples(for: try source(segmentCounts: [30]))
        let downloads = UsenetHealthCheck.downloads(in: samples)
        XCTAssertEqual(downloads.count, UsenetHealthCheck.bodyProbes)
        XCTAssertEqual(downloads, [samples[3], samples[7]])
        XCTAssertFalse(downloads.contains(samples.first!))
        XCTAssertFalse(downloads.contains(samples.last!), "the end is only asked about")
        XCTAssertTrue(UsenetHealthCheck.downloads(in: ["a", "b"]).isEmpty)
    }

    func testHealthVerdict() {
        XCTAssertTrue(UsenetHealthCheck.isPlayable(.init(checked: 12, missing: 0, tailMissing: false)))
        XCTAssertTrue(UsenetHealthCheck.isPlayable(.init(checked: 12, missing: 1, tailMissing: false)))
        XCTAssertFalse(UsenetHealthCheck.isPlayable(.init(checked: 12, missing: 2, tailMissing: false)))
        XCTAssertFalse(UsenetHealthCheck.isPlayable(.init(checked: 12, missing: 1, tailMissing: true)))
    }

    func testFailoverFromUsenetTriesUsenetFirst() {
        let usenetURL = UsenetStreamSpec(nzbURL: URL(string: "https://i.example/a.nzb")!).url.absoluteString
        let otherUsenetURL = UsenetStreamSpec(nzbURL: URL(string: "https://i.example/b.nzb")!).url.absoluteString
        let ranked = [
            NuvioStream(url: "https://debrid.example/1.mkv", name: "Debrid 2160p", description: nil, addonName: "A"),
            NuvioStream(url: usenetURL, name: "Usenet 1080p", description: nil, addonName: "U"),
            NuvioStream(url: nil, name: "P2P 1080p", description: nil, addonName: "T", infoHash: String(repeating: "a", count: 40), fileIdx: 0),
            NuvioStream(url: otherUsenetURL, name: "Usenet 720p", description: nil, addonName: "U"),
        ]
        XCTAssertEqual(UsenetEngineManager.usenetFirst(ranked).map(\.name),
                       ["Usenet 1080p", "Usenet 720p", "Debrid 2160p", "P2P 1080p"])
        let noUsenet = [ranked[0], ranked[2]]
        XCTAssertEqual(UsenetEngineManager.usenetFirst(noUsenet).map(\.name), noUsenet.map(\.name))

        XCTAssertTrue(UsenetEngineManager.includesUsenet(["http://127.0.0.1:52001/usenet/token/video.mkv"]))
        XCTAssertTrue(UsenetEngineManager.includesUsenet([usenetURL]))
        XCTAssertFalse(UsenetEngineManager.includesUsenet(["https://debrid.example/1.mkv", "http://127.0.0.1:52002/torrent/x"]))
    }

    func testAnUploadIsKnownByItsFilesFirstArticlesWhicheverIndexerListsIt() {
        func file(_ name: String, _ ids: [String]) -> UsenetFile {
            UsenetFile(subject: "\"\(name)\" yEnc (1/\(ids.count))", name: name,
                       segments: ids.enumerated().map { UsenetSegment(messageID: $1, bytes: 700_000, number: $0 + 1) })
        }
        let geek = UsenetNZB(title: "Geek", password: nil, files: [
            file("x.part01.rar", ["a1@x", "a2@x"]), file("x.part02.rar", ["b1@x", "b2@x"]), file("x.par2", ["p1@x"]),
        ])
        // Another indexer: no PAR2, an NFO, its own title.
        let dog = UsenetNZB(title: "Dog", password: nil, files: [
            file("x.nfo", ["n1@x"]), file("x.part01.rar", ["a1@x", "a2@x"]), file("x.part02.rar", ["b1@x", "b2@x"]),
        ])
        let repost = UsenetNZB(title: nil, password: nil, files: [file("x.part01.rar", ["r1@y"]), file("x.part02.rar", ["r2@y"])])
        XCTAssertEqual(UsenetEngineManager.uploadIDs(of: geek), ["a1@x", "b1@x"])
        XCTAssertEqual(UsenetEngineManager.uploadIDs(of: dog), UsenetEngineManager.uploadIDs(of: geek))
        XCTAssertTrue(UsenetEngineManager.uploadIDs(of: repost).isDisjoint(with: UsenetEngineManager.uploadIDs(of: geek)))
    }

    @MainActor
    func testGettingAStreamReadyAheadNeedsServers() async {
        let spec = UsenetStreamSpec(nzbURL: URL(string: "https://i.example/ready-ahead.nzb")!)
        do {
            try await UsenetEngineManager.shared.prepare(spec)
            XCTFail("no servers: nothing to get ready")
        } catch {
            XCTAssertEqual(error as? UsenetError, .noServers)
        }
    }

    func testGettingReadyAheadIsOnOnlyWhereAskedFor() async {
        XCTAssertFalse(UsenetPreparation.isAhead)
        let inside = await UsenetPreparation.$isAhead.withValue(true) { () async -> Bool in
            await Task.yield()
            return UsenetPreparation.isAhead
        }
        XCTAssertTrue(inside)
        XCTAssertFalse(UsenetPreparation.isAhead)
    }

    func testReleaseProblemsAllowFallback() {
        XCTAssertTrue(UsenetEngineManager.isReleaseProblem(UsenetError.releaseIncomplete))
        XCTAssertTrue(UsenetEngineManager.isReleaseProblem(UsenetError.archiveCompressed("a.mkv")))
        XCTAssertTrue(UsenetEngineManager.isReleaseProblem(URLError(.timedOut)))
        XCTAssertFalse(UsenetEngineManager.isReleaseProblem(UsenetError.noServers))
        XCTAssertFalse(UsenetEngineManager.isReleaseProblem(UsenetError.serverRejected("no")))
        XCTAssertFalse(UsenetEngineManager.isReleaseProblem(CancellationError()))
    }

    func testDamageNeedsARunOrManyHoles() {
        XCTAssertFalse(UsenetStreamSession.isDamaged(consecutiveMissing: 2, recent: [true, true]))
        XCTAssertTrue(UsenetStreamSession.isDamaged(consecutiveMissing: 3, recent: [true, true, true]))
        let scattered = (0..<50).map { $0 % 6 == 0 }   // 9 holes, never two in a row
        XCTAssertTrue(UsenetStreamSession.isDamaged(consecutiveMissing: 0, recent: scattered))
        let sparse = (0..<50).map { $0 % 10 == 0 }     // 5 holes
        XCTAssertFalse(UsenetStreamSession.isDamaged(consecutiveMissing: 0, recent: sparse))
    }

    func testFailedPlaybackURLsExcludeTheirAddonStream() {
        let spec = UsenetStreamSpec(nzbURL: URL(string: "https://i.example/get?id=\(UUID().uuidString)")!)
        let source = spec.url.absoluteString
        let playback = "http://127.0.0.1:50123/usenet/\(UUID().uuidString)/video.mkv"
        XCTAssertFalse(UsenetEngineManager.isExcluded(sourceURL: source, excludedPlaybackURLs: [playback]))
        UsenetEngineManager.remember(source: source, playback: playback)
        XCTAssertTrue(UsenetEngineManager.isExcluded(sourceURL: source, excludedPlaybackURLs: [playback]))
        XCTAssertTrue(UsenetEngineManager.isExcluded(sourceURL: source, excludedPlaybackURLs: [source]))
        XCTAssertFalse(UsenetEngineManager.isExcluded(sourceURL: "https://cdn.example/a.mkv", excludedPlaybackURLs: [playback]))
        XCTAssertNil(UsenetEngineManager.canonicalSource("https://cdn.example/a.mkv"))
    }

    func testTokenBucketPacesToTheCap() {
        let start = ContinuousClock.Instant.now
        var bucket = UsenetTokenBucket(megabitsPerSecond: 8, now: start) // 1 MB/s, 1 MiB burst
        XCTAssertEqual(bucket.take(1_048_576, now: start), .zero)
        XCTAssertEqual(bucket.take(1_000_000, now: start), .seconds(1))
        // Requests made together queue up behind each other.
        XCTAssertEqual(bucket.take(1_000_000, now: start), .seconds(2))
        // Time refills the bucket.
        var later = UsenetTokenBucket(megabitsPerSecond: 8, now: start)
        _ = later.take(1_048_576, now: start)
        XCTAssertEqual(later.take(500_000, now: start + .seconds(1)), .zero)
        XCTAssertEqual(later.take(1_000_000, now: start + .seconds(1)), .seconds(0.5))
    }

    func testTokenBucketRefundsCancelledReadAhead() {
        let start = ContinuousClock.Instant.now
        var bucket = UsenetTokenBucket(megabitsPerSecond: 8, now: start) // 1 MB/s, 1 MiB burst
        _ = bucket.take(1_048_576, now: start)
        XCTAssertEqual(bucket.take(1_000_000, now: start), .seconds(1))
        // The read-ahead was cancelled by a seek: the next request doesn't queue behind it.
        bucket.refund(1_000_000)
        XCTAssertEqual(bucket.take(1_000_000, now: start), .seconds(1))
        // A refund never fills the bucket beyond its burst.
        bucket.refund(10_000_000)
        XCTAssertEqual(bucket.tokens, bucket.capacity)
    }

    func testWaitQueuePutsPlaybackFirst() {
        var queue = UsenetWaitQueue<Int>()
        XCTAssertTrue(queue.isEmpty)
        queue.append(1, urgent: false)
        queue.append(2, urgent: true)
        queue.append(3, urgent: false)
        queue.append(4, urgent: true)
        XCTAssertEqual(queue.popFirst(), 2)
        XCTAssertEqual(queue.popFirst(), 4)
        XCTAssertEqual(queue.popFirst(), 1)
        queue.append(5, urgent: true)
        XCTAssertEqual(queue.removeAll(), [5, 3])
        XCTAssertTrue(queue.isEmpty)
        XCTAssertNil(queue.popFirst())
    }

    func testReadAheadNextToThePlayheadIsNotPaced() {
        XCTAssertEqual(UsenetStreamSession.priority(of: 11, playhead: 10), .next)
        XCTAssertEqual(UsenetStreamSession.priority(of: 10 + UsenetStreamSession.nextArticles, playhead: 10), .next)
        XCTAssertEqual(UsenetStreamSession.priority(of: 11 + UsenetStreamSession.nextArticles, playhead: 10), .readAhead)
        XCTAssertEqual(UsenetStreamSession.priority(of: 10, playhead: 10), .readAhead)
        XCTAssertEqual(UsenetStreamSession.priority(of: 5, playhead: 10), .readAhead)
    }

    func testNextWindowCoversSecondsOfVideo() {
        let part: Int64 = 716_800
        // Unknown bitrate: the fixed few articles.
        XCTAssertEqual(UsenetStreamSession.nextWindow(bytesPerSecond: nil, partSize: part, limit: 54), 4)
        // A 60 GB, two-hour 4K remux: about 8.3 MB a second, 4 s ≈ 47 articles.
        let remux = 59.55e9 / 7200
        XCTAssertEqual(UsenetStreamSession.nextWindow(bytesPerSecond: remux, partSize: part, limit: 54), 47)
        // Never past the read-ahead, never under the fixed few.
        XCTAssertEqual(UsenetStreamSession.nextWindow(bytesPerSecond: remux, partSize: part, limit: 20), 20)
        XCTAssertEqual(UsenetStreamSession.nextWindow(bytesPerSecond: 2e9 / 3600, partSize: part, limit: 54), 4)
        XCTAssertEqual(UsenetStreamSession.priority(of: 57, playhead: 10, next: 47), .next)
        XCTAssertEqual(UsenetStreamSession.priority(of: 58, playhead: 10, next: 47), .readAhead)
    }

    func testDiskReadAheadReachesMostOfItsBudget() {
        let part: Int64 = 716_800
        // 1 GB: 80 % reads ahead, about 1200 articles (about 3 minutes of a 35 Mbit/s remux).
        XCTAssertEqual(UsenetStreamSession.diskAheadSegments(partSize: part, budgetBytes: 1 << 30, memory: 107), 1198)
        // 2 GB: twice that.
        XCTAssertEqual(UsenetStreamSession.diskAheadSegments(partSize: part, budgetBytes: 2 << 30, memory: 107), 2396)
        // Never under the memory read-ahead.
        XCTAssertEqual(UsenetStreamSession.diskAheadSegments(partSize: part, budgetBytes: 50 << 20, memory: 107), 107)
    }

    /// Reading on at an even pace with the read-ahead full, as a player and a download do.
    func testTheReadAheadStaysInMemoryUntilItsTurn() {
        let ahead = 55, room = 91   // Balanced, articles of 700 KB
        var memory: [Int] = [], asked: [Int: Int] = [:]
        for playhead in 0..<400 {
            for index in playhead...(playhead + ahead) where !memory.contains(index) {
                asked[index, default: 0] += 1
                memory.append(index)
                while memory.count > room,
                      let first = UsenetStreamSession.leastNeeded(memory, playhead: playhead, isKept: { $0 == index }) {
                    memory.removeAll { $0 == first }
                }
            }
            memory.removeAll { $0 == playhead }
            memory.append(playhead)
        }
        XCTAssertEqual(asked.values.max(), 1, "an article was downloaded again")
        XCTAssertEqual(UsenetStreamSession.leastNeeded([9, 3, 4], playhead: 4, isKept: { $0 == 3 }), 9, "nothing behind is left")
        XCTAssertNil(UsenetStreamSession.leastNeeded([3], playhead: 4, isKept: { _ in true }))
    }

    func testDiskEvictionsDropTheFarthestBehindFirst() {
        let onDisk = Dictionary(uniqueKeysWithValues: (0..<10).map { ($0, 100) })
        // 1000 bytes, budget 700: down to 630, keeping the read-ahead (4...6) and the pinned 0.
        XCTAssertEqual(
            UsenetStreamSession.diskEvictions(onDisk: onDisk, budgetBytes: 700, keep: 4...6, pinned: [0]),
            [1, 2, 3, 9]
        )
        XCTAssertEqual(
            UsenetStreamSession.diskEvictions(onDisk: onDisk, budgetBytes: 1000, keep: 4...6, pinned: []),
            []
        )
        // Nothing behind: the farthest past the read-ahead go.
        XCTAssertEqual(
            UsenetStreamSession.diskEvictions(onDisk: onDisk, budgetBytes: 800, keep: 0...5, pinned: []),
            [9, 8, 7]
        )
    }

    func testDiskStoreKeepsArticlesUntilTheStreamStops() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("usenet-disk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try XCTUnwrap(UsenetDiskStore.make(root: root))
        let written = await first.write(3, Data("article three".utf8))
        XCTAssertTrue(written)
        let read = await first.read(3)
        XCTAssertEqual(read, Data("article three".utf8))
        await first.remove([3])
        let removed = await first.read(3)
        XCTAssertNil(removed)

        // A new stream clears what an earlier one left.
        _ = await first.write(4, Data("left behind".utf8))
        let second = try XCTUnwrap(UsenetDiskStore.make(root: root))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.directory.path))
        await second.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.directory.path))
        let afterStop = await second.write(5, Data("too late".utf8))
        XCTAssertFalse(afterStop, "nothing is written once the stream stopped")
    }

    func testDiskReadAheadFollowsTheFreeSpace() throws {
        let gib: Int64 = 1 << 30
        // Unknown free space: the chosen size.
        XCTAssertEqual(UsenetDiskReadAhead.budgetBytes(size: 2 * gib, holding: 0, freeSpace: -1), 2 * gib)
        // 2.6 GB reported free: 1.6 GB of it, keeping 1 GB free.
        XCTAssertEqual(UsenetDiskReadAhead.budgetBytes(size: 8 * gib, holding: 0, freeSpace: 2 * gib + gib / 2 + gib / 10),
                       gib + gib / 2 + gib / 10)
        // What it already holds counts: the budget doesn't shrink as it writes.
        XCTAssertEqual(UsenetDiskReadAhead.budgetBytes(size: 8 * gib, holding: gib, freeSpace: gib + gib / 2 + gib / 10),
                       gib + gib / 2 + gib / 10)
        // Plenty of room: the chosen size; none: nothing.
        XCTAssertEqual(UsenetDiskReadAhead.budgetBytes(size: 2 * gib, holding: 0, freeSpace: 100 * gib), 2 * gib)
        XCTAssertEqual(UsenetDiskReadAhead.budgetBytes(size: 2 * gib, holding: 0, freeSpace: gib / 2), 0)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("usenet-disk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(UsenetDiskReadAhead.make(sizeBytes: nil, root: root))
        XCTAssertEqual(try XCTUnwrap(UsenetDiskReadAhead.make(sizeBytes: 2 * gib, root: root)).sizeBytes, 2 * gib)
        XCTAssertEqual(try XCTUnwrap(UsenetDiskReadAhead.make(sizeBytes: 500 * gib, root: root)).sizeBytes,
                       UsenetDiskReadAhead.maxBytes)
    }

    func testDiskReadAheadSetting() {
        let store = UserDefaults(suiteName: "usenet-disk-\(UUID().uuidString)")!
        // On with 1 GB unless changed.
        XCTAssertTrue(UsenetSettings.diskReadAhead(store: store))
        XCTAssertEqual(UsenetSettings.diskReadAheadSizeMB(store: store), 1024)
        XCTAssertEqual(UsenetSettings.diskReadAheadBytes(store: store), 1 << 30)
        UsenetSettings.setDiskReadAheadSizeMB(4096, store: store)
        XCTAssertEqual(UsenetSettings.diskReadAheadBytes(store: store), 4 << 30)
        // Any size in the range, typed in GB.
        UsenetSettings.setDiskReadAheadSizeMB(3000, store: store)
        XCTAssertEqual(UsenetSettings.diskReadAheadSizeMB(store: store), 3000)
        UsenetSettings.setDiskReadAheadSizeMB(100_000, store: store)
        XCTAssertEqual(UsenetSettings.diskReadAheadSizeMB(store: store), 1024)
        XCTAssertEqual(UsenetSettings.diskReadAheadSizeMB(typedGB: "3"), 3072)
        XCTAssertEqual(UsenetSettings.diskReadAheadSizeMB(typedGB: "2,5 GB"), 2560)
        XCTAssertEqual(UsenetSettings.diskReadAheadSizeMB(typedGB: "0.1"), 256)
        XCTAssertEqual(UsenetSettings.diskReadAheadSizeMB(typedGB: "500"), 65_536)
        XCTAssertNil(UsenetSettings.diskReadAheadSizeMB(typedGB: "lots"))
        XCTAssertEqual(UsenetSettings.diskReadAheadGBText(2560), "2.5")
        XCTAssertEqual(UsenetSettings.diskReadAheadGBText(3072), "3")
        UsenetSettings.setDiskReadAhead(false, store: store)
        XCTAssertNil(UsenetSettings.diskReadAheadBytes(store: store))
    }

    func testUsenetStreamURLsAreNotTakenForTheLocalCache() {
        XCTAssertTrue(UsenetStreamServer.isStreamURL(URL(string: "http://127.0.0.1:52011/usenet/abc/video.mkv")))
        XCTAssertTrue(UsenetStreamServer.isStreamURL(URL(string: "http://localhost:80/usenet/x/video.mp4")))
        // The hybrid cache's own proxy and remote hosts are something else.
        XCTAssertFalse(UsenetStreamServer.isStreamURL(URL(string: "http://127.0.0.1:52011/stream/abc")))
        XCTAssertFalse(UsenetStreamServer.isStreamURL(URL(string: "https://example.com/usenet/abc/video.mkv")))
        XCTAssertFalse(UsenetStreamServer.isStreamURL(nil))
    }

    func testSpeedLimitSetting() {
        let store = UserDefaults(suiteName: "usenet-speed-\(UUID().uuidString)")!
        XCTAssertEqual(UsenetSettings.speedLimitMbps(store: store), 0)
        UsenetSettings.setSpeedLimitMbps(50, store: store)
        XCTAssertEqual(UsenetSettings.speedLimitMbps(store: store), 50)
        UsenetSettings.setSpeedLimitMbps(37, store: store)
        XCTAssertEqual(UsenetSettings.speedLimitMbps(store: store), 0)
        var stats = UsenetStreamStats()
        stats.speedLimitMbps = 50
        XCTAssertTrue(stats.connectionLine.contains("max 50 Mbit/s"))
    }

    func testStatsShowWhatTheServerAccepted() {
        var stats = UsenetStreamStats()
        stats.busyConnections = 49
        stats.totalConnections = 50
        stats.configuredConnections = 50
        XCTAssertTrue(stats.connectionLine.contains("49/50 conn ·"))
        stats.configuredConnections = 60
        XCTAssertTrue(stats.connectionLine.contains("49/50 conn (60 set)"))
    }

    func testStatsSummary() {
        var stats = UsenetStreamStats()
        stats.server = "news.example.com"
        stats.serverCount = 2
        stats.busyConnections = 3
        stats.totalConnections = 10
        stats.missingArticles = 2
        stats.cacheHitRate = 0.9
        let summary = stats.summary
        XCTAssertTrue(summary.contains("news.example.com +1"))
        XCTAssertTrue(summary.contains("3/10 conn"))
        XCTAssertTrue(summary.contains("hit 90%"))
        XCTAssertTrue(summary.contains("missing 2"))
        XCTAssertFalse(summary.contains("backup"))
    }

    func testNZBCacheRoundTrip() throws {
        let url = URL(string: "https://indexer.example/get/\(UUID().uuidString).nzb")!
        XCTAssertNil(UsenetNZBCache.cached(url))
        UsenetNZBCache.store(Data("nzb".utf8), for: url)
        XCTAssertEqual(UsenetNZBCache.cached(url), Data("nzb".utf8))
        UsenetNZBCache.remove(url)
        XCTAssertNil(UsenetNZBCache.cached(url))
    }
}

// MARK: - Byte layout

final class UsenetLayoutTests: XCTestCase {
    func testRegularLayoutIsArithmetic() {
        let layout = UsenetFileLayout(totalSize: 1000, firstPart: 0..<400, segments: UsenetFixture.segments([410, 410, 210]))
        XCTAssertTrue(layout.isRegular)
        XCTAssertEqual(layout.range(of: 1), 400..<800)
        XCTAssertEqual(layout.range(of: 2), 800..<1000)
        XCTAssertNil(layout.range(of: 3))
        XCTAssertEqual(layout.index(for: 0).index, 0)
        XCTAssertEqual(layout.index(for: 799).index, 1)
        XCTAssertEqual(layout.index(for: 999).index, 2)
        XCTAssertTrue(layout.index(for: 999).certain)
    }

    func testIrregularLayoutEstimatesThenLearns() {
        var layout = UsenetFileLayout(totalSize: 1000, firstPart: 0..<300, segments: UsenetFixture.segments([310, 310, 420]))
        XCTAssertFalse(layout.isRegular)
        XCTAssertEqual(layout.index(for: 50).index, 0)
        XCTAssertTrue(layout.index(for: 50).certain)
        XCTAssertNil(layout.range(of: 1))

        let guess = layout.index(for: 700)
        XCTAssertFalse(guess.certain)
        XCTAssertEqual(guess.index, 2)

        layout.learn(1, range: 300..<600)
        layout.learn(2, range: 600..<1000)
        XCTAssertEqual(layout.index(for: 650).index, 2)
        XCTAssertTrue(layout.index(for: 650).certain)
        XCTAssertEqual(layout.index(for: 450).index, 1)
    }

    func testIrregularGuessRespectsKnownNeighbours() {
        var layout = UsenetFileLayout(totalSize: 1000, firstPart: 0..<100, segments: UsenetFixture.segments([100, 100, 100, 100, 100]))
        layout.learn(3, range: 500..<700)
        // Offset 450 must lie before article 3, whatever the encoded sizes suggest.
        XCTAssertLessThanOrEqual(layout.index(for: 450).index, 2)
        // Offset 800 must lie after it.
        XCTAssertGreaterThanOrEqual(layout.index(for: 800).index, 4)
    }

    func testMemoryProfiles() {
        XCTAssertEqual(UsenetMemoryProfile.lowMemory.cacheBytes, 32 * 1024 * 1024)
        XCTAssertEqual(UsenetMemoryProfile.balanced.cacheBytes, 64 * 1024 * 1024)
        XCTAssertEqual(UsenetMemoryProfile.highThroughput.cacheBytes, 128 * 1024 * 1024)
        for profile in UsenetMemoryProfile.allCases {
            XCTAssertLessThan(profile.readAheadBytes, profile.cacheBytes)
        }
    }
}

// MARK: - Server URLs, stream specs, HTTP ranges

final class UsenetServerTests: XCTestCase {
    func testServerURLParsing() throws {
        let server = try XCTUnwrap(UsenetServerConfig(url: "nntps://user%40mail:p%40ss@news.example.com:443/8"))
        XCTAssertEqual(server.host, "news.example.com")
        XCTAssertEqual(server.port, 443)
        XCTAssertTrue(server.useSSL)
        XCTAssertEqual(server.username, "user@mail")
        XCTAssertEqual(server.password, "p@ss")
        XCTAssertEqual(server.maxConnections, 8)
    }

    func testServerURLDefaults() throws {
        let plain = try XCTUnwrap(UsenetServerConfig(url: "nntp://news.example.com"))
        XCTAssertEqual(plain.port, 119)
        XCTAssertFalse(plain.useSSL)
        XCTAssertEqual(plain.maxConnections, UsenetServerConfig.defaultConnections)
        XCTAssertEqual(UsenetServerConfig(url: "snews://news.example.com")?.port, 563)
        XCTAssertNil(UsenetServerConfig(url: "https://news.example.com"))
        XCTAssertEqual(UsenetServerConfig(url: "nntps://h.example/500")?.maxConnections, 100)
    }

    func testServerURLRoundTrip() throws {
        let server = UsenetServerConfig(host: "news.example.com", port: 563, useSSL: true,
                                        username: "a:b@c", password: "p/ss w?rd", maxConnections: 12)
        XCTAssertEqual(UsenetServerConfig(url: server.urlString), server)
    }

    func testStreamSpecRoundTrip() throws {
        let spec = UsenetStreamSpec(
            nzbURL: URL(string: "https://indexer.example/api?t=get&id=abc&apikey=x%2By")!,
            servers: [UsenetServerConfig(host: "a.example", port: 563, useSSL: true, username: "u", password: "p", maxConnections: 4)],
            fileMustInclude: "(?:S01E02)|(?:1x02)",
            fileIdx: 2
        )
        XCTAssertTrue(UsenetStreamSpec.isUsenetURL(spec.url.absoluteString))
        XCTAssertEqual(UsenetStreamSpec(url: spec.url), spec)
        XCTAssertNil(UsenetStreamSpec(url: URL(string: "https://example.com/video.mkv")!))
        XCTAssertFalse(UsenetStreamSpec.isUsenetURL("https://example.com"))
    }

    func testRangeParsing() {
        func parse(_ header: String?) -> ClosedRange<Int64>?? {
            UsenetStreamServer.parseRange(header, fileLength: 1000)
        }
        func range(_ header: String) -> ClosedRange<Int64>? {
            parse(header) ?? nil
        }
        // No header: a valid whole-file request.
        let whole = parse(nil)
        XCTAssertTrue(whole != nil)
        XCTAssertTrue((whole ?? nil) == nil)
        XCTAssertEqual(range("bytes=0-"), 0...999)
        XCTAssertEqual(range("bytes=100-199"), 100...199)
        XCTAssertEqual(range(" bytes=900-5000"), 900...999)
        XCTAssertEqual(range("bytes=-100"), 900...999)
        // Unsatisfiable or malformed: the outer optional is nil (→ 416).
        XCTAssertTrue(parse("bytes=1000-") == nil)
        XCTAssertTrue(parse("bytes=abc") == nil)
    }

    func testSafeNameAndMime() {
        XCTAssertEqual(UsenetStreamServer.safeName("Show S01E01 [1080p].MKV"), "video.mkv")
        XCTAssertEqual(UsenetStreamServer.safeName("noext"), "video.bin")
    }

    func testAddonServersComeFirstThenOwn() {
        let store = UserDefaults(suiteName: "usenet-tests-\(UUID().uuidString)")!
        let own = UsenetSavedServer(name: "Mine", host: "mine.example", port: 563, useSSL: true, username: "me", connections: 6)
        store.set(try? JSONEncoder().encode([own]), forKey: UsenetSettings.serversKey)
        let addon = UsenetServerConfig(host: "addon.example", port: 563, useSSL: true, username: "x", password: "y", maxConnections: 3)
        let spec = UsenetStreamSpec(nzbURL: URL(string: "https://i.example/a.nzb")!, servers: [addon])

        XCTAssertEqual(UsenetSettings.servers(for: spec, store: store).map(\.host), ["addon.example", "mine.example"])
        store.set(true, forKey: UsenetSettings.preferOwnServersKey)
        XCTAssertEqual(UsenetSettings.servers(for: spec, store: store).map(\.host), ["mine.example"])
    }
}

// MARK: - Connection limit

/// A tiny NNTP server on 127.0.0.1 that lets in the first `allowed`
/// connections and turns every later one away, the way a provider answers at
/// the plan's connection limit: some at the greeting, some at the login.
private final class FakeNNTPServer: @unchecked Sendable {
    enum Refusal { case greeting, login }
    /// How BODY is answered: always, only a connection's first (then "400 idle timeout" and
    /// closed, like a provider dropping an idle connection), or never (every connection fails).
    enum Bodies { case always, firstPerConnection, never }

    private let allowed: Int
    private let refusal: Refusal
    private let bodies: Bodies
    private let bodyLine: String
    private var served: [ObjectIdentifier: Int] = [:]
    private let queue = DispatchQueue(label: "nuvio.tests.fake-nntp")
    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var accepted = 0
    private var turnedAway = 0

    init(allowed: Int, refusal: Refusal, bodies: Bodies = .always, bodyLine: String = "fake article line") {
        self.allowed = allowed
        self.refusal = refusal
        self.bodies = bodies
        self.bodyLine = bodyLine
    }

    /// Bodies this connection asked for before, counting this one.
    private func countBody(on connection: NWConnection) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let key = ObjectIdentifier(connection)
        served[key, default: 0] += 1
        return served[key, default: 0]
    }

    var counts: (accepted: Int, turnedAway: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (accepted, turnedAway)
    }

    func start() async throws -> Int {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        let gate = OnceGate<Bool>()
        let ready = await withCheckedContinuation { continuation in
            gate.arm(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: gate.resume(true)
                case .failed, .cancelled: gate.resume(false)
                default: break
                }
            }
            listener.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 5) { gate.resume(false) }
        }
        guard ready, let port = listener.port?.rawValue else { throw UsenetNNTPError.notConnected }
        return Int(port)
    }

    func stop() {
        listener?.cancel()
        lock.lock()
        let open = connections
        connections = []
        lock.unlock()
        open.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        lock.lock()
        connections.append(connection)
        let admitted = accepted < allowed
        if admitted { accepted += 1 } else { turnedAway += 1 }
        lock.unlock()

        connection.start(queue: queue)
        if !admitted, refusal == .greeting {
            send("502 Too many connections\r\n", on: connection, thenClose: true)
            return
        }
        send("200 Fake news server ready\r\n", on: connection)
        receive(on: connection, admitted: admitted, buffer: Data())
    }

    private func receive(on connection: NWConnection, admitted: Bool, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            while let end = buffer.range(of: Data("\r\n".utf8)) {
                let line = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
                buffer = Data(buffer[end.upperBound...])
                self.answer(line, on: connection, admitted: admitted)
            }
            if error == nil, !isComplete { self.receive(on: connection, admitted: admitted, buffer: buffer) }
        }
    }

    private func answer(_ line: String, on connection: NWConnection, admitted: Bool) {
        if line.hasPrefix("AUTHINFO USER") {
            send("381 Password required\r\n", on: connection)
        } else if line.hasPrefix("AUTHINFO PASS") {
            if admitted {
                send("281 Welcome\r\n", on: connection)
            } else {
                send("481 Too many connections\r\n", on: connection, thenClose: true)
            }
        } else if line.hasPrefix("BODY") {
            let count = countBody(on: connection)
            if bodies == .never || (bodies == .firstPerConnection && count > 1) {
                send("400 Idle timeout, closing connection\r\n", on: connection, thenClose: true)
                return
            }
            // Slow enough that the pool wants more connections than it gets.
            queue.asyncAfter(deadline: .now() + 0.05) {
                self.send("222 0 body follows\r\n\(self.bodyLine)\r\n.\r\n", on: connection)
            }
        } else if line.hasPrefix("STAT") {
            send("430 No such article\r\n", on: connection)
        } else {
            send("500 What?\r\n", on: connection)
        }
    }

    private func send(_ text: String, on connection: NWConnection, thenClose: Bool = false) {
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in
            if thenClose { connection.cancel() }
        })
    }
}

final class UsenetPoolTests: XCTestCase {
    private enum Fetched: Equatable {
        case body
        case missing
        case rejected
        case failed(String)
    }

    private actor Results {
        private(set) var all: [Fetched] = []
        func add(_ result: Fetched) { all.append(result) }
    }

    /// Starts `count` fetches at once and collects how each ended. Waits with
    /// an expectation, so a fetch stuck waiting for a connection fails the
    /// test instead of hanging it.
    private func fetchAll(_ count: Int, from pool: UsenetConnectionPool) async -> [Fetched] {
        let results = Results()
        let done = expectation(description: "\(count) fetches")
        done.expectedFulfillmentCount = count
        for index in 0..<count {
            Task {
                let result: Fetched
                do {
                    switch try await pool.fetch(messageID: "part\(index)@test", priority: .playback) {
                    case .body: result = .body
                    case .missing: result = .missing
                    }
                } catch UsenetError.serverRejected {
                    result = .rejected
                } catch {
                    result = .failed(String(describing: error))
                }
                await results.add(result)
                done.fulfill()
            }
        }
        await fulfillment(of: [done], timeout: 30)
        return await results.all
    }

    private func pool(port: Int, login: Bool, connections: Int) -> UsenetConnectionPool {
        UsenetConnectionPool(servers: [UsenetServerConfig(
            host: "127.0.0.1", port: port, useSSL: false,
            username: login ? "user" : nil, password: login ? "secret" : nil,
            maxConnections: connections
        )])
    }

    func testRefusalWhileOthersAreOpenMeansThePlanLimit() {
        XCTAssertEqual(UsenetConnectionPool.limitAfterRefusal(UsenetNNTPError.badGreeting(502), open: 3, limit: 6), 3)
        XCTAssertEqual(UsenetConnectionPool.limitAfterRefusal(UsenetNNTPError.authenticationFailed(481), open: 2, limit: 6), 2)
        XCTAssertEqual(UsenetConnectionPool.limitAfterRefusal(UsenetNNTPError.badGreeting(502), open: 9, limit: 4), 4)
        // Nothing left to wait for: a real failure (a wrong password, say).
        XCTAssertNil(UsenetConnectionPool.limitAfterRefusal(UsenetNNTPError.authenticationFailed(481), open: 0, limit: 6))
        // A network problem is not a refusal.
        XCTAssertNil(UsenetConnectionPool.limitAfterRefusal(UsenetNNTPError.timeout, open: 3, limit: 6))
        XCTAssertNil(UsenetConnectionPool.limitAfterRefusal(UsenetNNTPError.connectionClosed, open: 3, limit: 6))
    }

    func testPoolKeepsToTheConnectionsTheServerLetsIn() async throws {
        for refusal in [FakeNNTPServer.Refusal.greeting, .login] {
            let server = FakeNNTPServer(allowed: 2, refusal: refusal)
            let port = try await server.start()
            let pool = pool(port: port, login: refusal == .login, connections: 6)

            let results = await fetchAll(12, from: pool)
            let stats = await pool.stats()
            await pool.shutdown()
            server.stop()

            XCTAssertEqual(results, Array(repeating: .body, count: 12), "\(refusal): no article may be lost to a refused connection")
            XCTAssertEqual(stats.totalConnections, 2, "\(refusal)")
            XCTAssertEqual(pool.primaryConnections, 2, "\(refusal): the read-ahead keeps to what the server let in")
            XCTAssertEqual(stats.configuredConnections, 6, "\(refusal)")
            XCTAssertEqual(server.counts.accepted, 2, "\(refusal)")
            XCTAssertEqual(server.counts.turnedAway, 4, "\(refusal): no new connection after the limit was found")
        }
    }

    func testPreviewConnectionComesOutOfThePoolsOwnCount() async throws {
        let server = FakeNNTPServer(allowed: 3, refusal: .greeting)
        let port = try await server.start()
        let pool = pool(port: port, login: false, connections: 3)

        let reserved = try await pool.reservePreviewConnection()
        let preview = try XCTUnwrap(reserved)
        let body = try await preview.fetchBody(messageID: "preview@test")
        let results = await fetchAll(6, from: pool)
        let stats = await pool.stats()
        await preview.close()
        await pool.shutdown()
        server.stop()

        XCTAssertFalse(body.isEmpty)
        XCTAssertEqual(results, Array(repeating: .body, count: 6))
        XCTAssertEqual(stats.totalConnections, 2, "the pool keeps to one fewer while previews hold one")
        XCTAssertEqual(pool.primaryConnections, 2)
        XCTAssertEqual(server.counts.turnedAway, 0, "previews never push the stream past the configured count")
    }

    func testLentConnectionsAreClosedAndComeBack() async throws {
        let server = FakeNNTPServer(allowed: 100, refusal: .greeting)
        let port = try await server.start()
        let pool = pool(port: port, login: false, connections: 6), other = self.pool(port: port, login: false, connections: 2)
        let account = UsenetAccount(UsenetServerConfig(host: "127.0.0.1", port: port, useSSL: false, username: nil, password: nil, maxConnections: 6))
        let stranger = UsenetAccount(UsenetServerConfig(host: "b.example", port: 563, useSSL: true, username: nil, password: nil, maxConnections: 6))

        let before = await fetchAll(12, from: pool)
        let nothing = await pool.lend(2, of: stranger), given = await pool.lend(2, of: account)
        let lent = await pool.stats()
        let beside = await fetchAll(4, from: other), meanwhile = await fetchAll(12, from: pool)
        let still = await pool.stats()
        await pool.takeBack(2, of: account)
        let after = await pool.stats(), most = await pool.lend(20, of: account)
        await pool.shutdown()
        await other.shutdown()
        server.stop()

        XCTAssertEqual(before + beside + meanwhile, Array(repeating: .body, count: 28))
        XCTAssertEqual([nothing, given], [0, 2])
        XCTAssertLessThanOrEqual(lent.openConnections, 4, "the other stream can open its own at once")
        XCTAssertEqual([lent.totalConnections, still.totalConnections, after.totalConnections], [4, 4, 6])
        XCTAssertLessThanOrEqual(still.openConnections, 4)
        XCTAssertEqual(most, 5, "the last one stays with the playback")
    }

    func testAnotherStreamGetsAThirdOfThePlan() {
        XCTAssertEqual([1, 2, 3, 6, 10, 20, 50].map(UsenetEngineManager.share), [1, 1, 1, 2, 3, 7, 8])
    }

    func testTheReadAheadCountsOnlyTheFirstServersConnections() {
        let pool = UsenetConnectionPool(servers: [
            UsenetServerConfig(host: "a.example", port: 563, useSSL: true, username: nil, password: nil, maxConnections: 20),
            UsenetServerConfig(host: "b.example", port: 563, useSSL: true, username: nil, password: nil, maxConnections: 10),
        ])
        XCTAssertEqual(pool.totalConnections, 30)
        XCTAssertEqual(pool.primaryConnections, 20, "the backup server only fills in missing articles")
    }

    func testSingleConnectionPlanKeepsItsConnectionForPlayback() async throws {
        let server = FakeNNTPServer(allowed: 1, refusal: .greeting)
        let port = try await server.start()
        let pool = pool(port: port, login: false, connections: 1)
        let reserved = try await pool.reservePreviewConnection()
        await pool.shutdown()
        server.stop()
        XCTAssertNil(reserved)
    }

    func testEveryConnectionRefusedIsAnErrorNotAMissingArticle() async throws {
        for refusal in [FakeNNTPServer.Refusal.greeting, .login] {
            let server = FakeNNTPServer(allowed: 0, refusal: refusal)
            let port = try await server.start()
            let pool = pool(port: port, login: refusal == .login, connections: 2)

            let results = await fetchAll(4, from: pool)
            await pool.shutdown()
            server.stop()

            XCTAssertEqual(results, Array(repeating: .rejected, count: 4), "\(refusal)")
        }
    }

    func testConnectionsDroppedWhileIdleAreReplacedNotCountedMissing() async throws {
        // A provider that closes every connection after one article: what a pause or a full
        // buffer leaves behind. The second round finds only dead idle connections.
        let server = FakeNNTPServer(allowed: 100, refusal: .greeting, bodies: .firstPerConnection)
        let port = try await server.start()
        let pool = pool(port: port, login: false, connections: 4)

        let first = await fetchAll(4, from: pool)
        let second = await fetchAll(4, from: pool)
        let stats = await pool.stats()
        await pool.shutdown()
        server.stop()

        XCTAssertEqual(first, Array(repeating: .body, count: 4))
        XCTAssertEqual(second, Array(repeating: .body, count: 4), "a dropped connection is no missing article")
        XCTAssertGreaterThan(stats.reconnects, 0, "the idle connections that went with it were replaced")
    }

    func testADamagedCopyIsAskedForOnTheNextServer() async throws {
        let first = FakeNNTPServer(allowed: 4, refusal: .greeting, bodyLine: "damaged copy")
        let second = FakeNNTPServer(allowed: 4, refusal: .greeting, bodyLine: "intact copy")
        let firstPort = try await first.start()
        let secondPort = try await second.start()
        let pool = UsenetConnectionPool(servers: [firstPort, secondPort].map {
            UsenetServerConfig(host: "127.0.0.1", port: $0, useSSL: false, username: nil, password: nil, maxConnections: 2)
        })
        let isIntact: @Sendable (Data) async -> Bool = { String(decoding: $0, as: UTF8.self).contains("intact") }

        let outcome = try await pool.fetch(messageID: "a@test", priority: .playback, isIntact: isIntact)
        let stats = await pool.stats()
        await pool.shutdown()
        first.stop()
        second.stop()

        guard case .body(let body) = outcome else { return XCTFail("expected a body") }
        XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("intact copy"))
        XCTAssertEqual(stats.damagedCopies, 1)
        XCTAssertEqual(stats.fallbackArticles, 1)
    }

    func testWithNoIntactCopyTheDamagedOneComesBack() async throws {
        let server = FakeNNTPServer(allowed: 4, refusal: .greeting, bodyLine: "damaged copy")
        let port = try await server.start()
        let pool = pool(port: port, login: false, connections: 2)

        let outcome = try await pool.fetch(messageID: "a@test", priority: .playback, isIntact: { _ in false })
        let stats = await pool.stats()
        await pool.shutdown()
        server.stop()

        // Not a missing article: the caller plays it and counts it as damage itself.
        guard case .body(let body) = outcome else { return XCTFail("expected the damaged copy") }
        XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("damaged copy"))
        XCTAssertEqual(stats.damagedCopies, 1)
    }

    func testAKeptCopyIsOnlyReusedForTheSameBody() throws {
        let checked = UsenetCheckedCopy()
        let body = Data("=ybegin line=128 size=3 name=a\r\nabc\r\n=yend size=3\r\n".utf8)
        let segment = try UsenetYEnc.decode(body: body)
        checked.keep(segment, of: body)
        XCTAssertNotNil(checked.decoded(of: body))
        XCTAssertNil(checked.decoded(of: Data("other".utf8)))
    }

    func testConnectionsThatKeepFailingAreAnErrorNotAMissingArticle() async throws {
        let server = FakeNNTPServer(allowed: 100, refusal: .greeting, bodies: .never)
        let port = try await server.start()
        let pool = pool(port: port, login: false, connections: 2)

        let results = await fetchAll(3, from: pool)
        await pool.shutdown()
        server.stop()

        // Only a server saying the article is gone makes a hole that counts as damage.
        XCTAssertEqual(results, Array(repeating: .rejected, count: 3))
    }

    func testConnectionsOpenedAheadServeTheFirstFetches() async throws {
        let server = FakeNNTPServer(allowed: 10, refusal: .login)
        let port = try await server.start()
        let pool = pool(port: port, login: true, connections: 3)

        let opened = await pool.connectAhead(count: 4)
        let idle = await pool.idleConnections
        let acceptedAhead = server.counts.accepted
        let results = await fetchAll(6, from: pool)
        let stats = await pool.stats()
        await pool.shutdown()
        server.stop()

        XCTAssertEqual(opened, 3, "never more than the server's connections")
        XCTAssertEqual(idle, 3, "logged in and waiting")
        XCTAssertEqual(acceptedAhead, 3)
        XCTAssertEqual(results, Array(repeating: .body, count: 6))
        XCTAssertEqual(server.counts.accepted, 3, "the fetches use the connections opened ahead, no new ones")
        XCTAssertEqual(stats.openConnections, 3)
    }

    func testIdleConnectionsAreKeptAliveAndDeadOnesClosed() async throws {
        let server = FakeNNTPServer(allowed: 10, refusal: .greeting)
        let port = try await server.start()
        let pool = pool(port: port, login: false, connections: 2)

        await pool.connectAhead(count: 2)
        let droppedWhileUp = await pool.keepIdleAlive(after: .zero)
        let idleWhileUp = await pool.idleConnections
        server.stop()
        try await Task.sleep(for: .milliseconds(200))
        let droppedWhenDown = await pool.keepIdleAlive(after: .zero)
        let stats = await pool.stats()
        await pool.shutdown()

        XCTAssertEqual(droppedWhileUp, 0)
        XCTAssertEqual(idleWhileUp, 2, "a connection the server answered waits idle again")
        XCTAssertEqual(server.counts.accepted, 2, "keeping connections alive opens no new ones")
        XCTAssertEqual(droppedWhenDown, 2, "a connection the server closed is closed too")
        XCTAssertEqual(stats.openConnections, 0, "and its slot is free for a new one")
    }

    func testIdleConnectionsPastTheLimitAreNotUsedAgain() {
        let config = UsenetServerConfig(host: "127.0.0.1", port: 119, useSSL: false,
                                        username: nil, password: nil, maxConnections: 2)
        let now = ContinuousClock.now
        let fresh = UsenetConnectionPool.IdleConnection(
            connection: UsenetNNTPConnection(config: config), since: now - .seconds(10))
        let stale = UsenetConnectionPool.IdleConnection(
            connection: UsenetNNTPConnection(config: config), since: now - .seconds(61))
        let split = UsenetConnectionPool.splitStale([stale, fresh], now: now)
        XCTAssertEqual(split.fresh.count, 1)
        XCTAssertEqual(split.stale.count, 1)
        XCTAssertTrue(split.fresh.first?.connection === fresh.connection)
        XCTAssertEqual(UsenetConnectionPool.maxIdle, .seconds(60))
    }
}

// MARK: - Looking inside the archive (availability check)

final class UsenetArchiveLookTests: XCTestCase {
    private func head(_ data: Data) -> UsenetYEncSegment {
        UsenetYEncSegment(data: data, header: UsenetYEncHeader(), declaredPartSize: nil, declaredCRC: nil,
                          computedCRC: 0, crcMatches: nil, fileOffset: 0)
    }

    private func finding(_ data: Data, password: String? = nil, setBytes: Int = 5_200) -> UsenetArchiveFinding? {
        UsenetReleaseResolver.rarFinding(head: head(data), password: password, mustInclude: nil,
                                         setBytes: setBytes, anyVolume: false, label: "x.part01.rar").finding
    }

    func testAStoredVideoWouldPlay() {
        let rar4 = FormatFixture.rar4(name: "Movie.2024.mkv", packed: 5_000, unpacked: 5_000, firstVolume: true, dataBytes: 500)
        XCTAssertEqual(finding(rar4.data), .stored)
        let rar5 = FormatFixture.rar5(name: "Movie.2024.mkv", unpacked: 5_000, volume: 0, continuesFromPrevious: false,
                                      continuesInNext: true, dataBytes: 500)
        XCTAssertEqual(finding(rar5.data), .stored)
        XCTAssertFalse(UsenetArchiveFinding.stored.blocksPlayback)
    }

    func testACompressedVideoWontPlay() {
        let rar4 = FormatFixture.rar4(name: "Movie.mkv", packed: 3_000, unpacked: 5_000, method: 0x33, firstVolume: true, dataBytes: 500)
        XCTAssertEqual(finding(rar4.data), .compressed)
        let rar5 = FormatFixture.rar5(name: "Movie.mkv", unpacked: 5_000, volume: 0, continuesFromPrevious: false,
                                      continuesInNext: true, method: 3, dataBytes: 500)
        XCTAssertEqual(finding(rar5.data), .compressed)
        XCTAssertTrue(UsenetArchiveFinding.compressed.blocksPlayback)
    }

    func testAnEncryptedVideoWithoutAPasswordWontPlay() {
        let rar4 = FormatFixture.rar4(name: "Movie.mkv", packed: 5_000, unpacked: 5_000, fileFlags: 0x04, firstVolume: true, dataBytes: 500)
        XCTAssertEqual(finding(rar4.data), .needsPassword)
        let rar5 = FormatFixture.rar5(name: "Movie.mkv", unpacked: 5_000, volume: 0, continuesFromPrevious: false,
                                      continuesInNext: true, encrypted: true, dataBytes: 500)
        XCTAssertEqual(finding(rar5.data), .needsPassword)
    }

    func testRarVolumesInsideAreLeftToPlayback() {
        let nested = FormatFixture.rar4(name: "Movie.part01.rar", packed: 5_000, unpacked: 5_000, firstVolume: true, dataBytes: 500)
        XCTAssertEqual(finding(nested.data), .nested)
        XCTAssertFalse(UsenetArchiveFinding.nested.blocksPlayback)
    }

    func testAnArchiveWithoutAVideoWontPlay() {
        let text = FormatFixture.rar4(name: "readme.txt", packed: 5_000, unpacked: 5_000, firstVolume: true, dataBytes: 500)
        XCTAssertEqual(finding(text.data, setBytes: 5_100), .noVideo)
        // A first file far smaller than the set: more files follow, one of them may be the video.
        XCTAssertNil(finding(text.data, setBytes: 500_000))
    }

    func testUnreadableHeadersAreDamaged() {
        XCTAssertEqual(finding(Data(repeating: 0x41, count: 2_000)), .damaged)
    }

    func testTheFindingDecidesTheVerdict() {
        var report = UsenetAvailabilityReport(checked: 12, missing: 0, tailMissing: false, nzbGaps: 0, missingVolumes: 0)
        report.archive = .stored
        XCTAssertEqual(report.verdict, .available)
        report.archive = .nested
        XCTAssertEqual(report.verdict, .available)
        for blocking: UsenetArchiveFinding in [.compressed, .needsPassword, .wrongPassword, .noVideo, .unsupported, .damaged] {
            report.archive = blocking
            XCTAssertEqual(report.verdict, .incomplete, blocking.rawValue)
        }
    }

    func testAReportSavedBeforeTheArchiveLookStillLoads() throws {
        let saved = Data(#"{"checked":12,"missing":0,"tailMissing":false,"nzbGaps":0,"missingVolumes":0,"downloaded":2,"played":false}"#.utf8)
        let report = try JSONDecoder().decode(UsenetAvailabilityReport.self, from: saved)
        XCTAssertNil(report.archive)
        var looked = report
        looked.archive = .compressed
        let data = try JSONEncoder().encode(looked)
        XCTAssertEqual(try JSONDecoder().decode(UsenetAvailabilityReport.self, from: data), looked)
    }
}
