import XCTest
@testable import NuvioTV

final class IPTVXMLTVTests: XCTestCase {
    func testMatchesChannelsAndConvertsOffsets() throws {
        let xml = """
        <tv><programme channel="news" start="20261110120000 +0200" stop="20261110130000 +0200"><title>News &amp; Weather</title></programme><programme channel="other" start="20261110120000 +0200" stop="20261110130000 +0200"><title>Other</title></programme></tv>
        """
        let iso = ISO8601DateFormatter()
        let start = try XCTUnwrap(iso.date(from: "2026-11-10T09:00:00Z"))
        let end = try XCTUnwrap(iso.date(from: "2026-11-10T11:00:00Z"))
        let programmes = try IPTVXMLTV.parse(Data(xml.utf8), channelIDs: ["news"], window: start..<end)
        XCTAssertEqual(programmes.count, 1)
        XCTAssertEqual(programmes[0].title, "News & Weather")
        XCTAssertEqual(programmes[0].start, iso.date(from: "2026-11-10T10:00:00Z"))
    }

    func testRejectsMalformedXMLAndIgnoresInvalidProgrammes() throws {
        let window = Date(timeIntervalSince1970: 0)..<Date(timeIntervalSince1970: 2_000_000_000)
        XCTAssertThrowsError(try IPTVXMLTV.parse(Data("<tv>".utf8), channelIDs: ["a"], window: window))
        let xml = #"<tv><programme channel="a" start="bad" stop="bad"><title>Bad</title></programme></tv>"#
        XCTAssertTrue(try IPTVXMLTV.parse(Data(xml.utf8), channelIDs: ["a"], window: window).isEmpty)
    }

    func testReadsOffsetsGluedToTheTimeAndTimesWithoutSeconds() throws {
        let stamps = [
            "20270115110000 +0100", "20270115110000+0100", "202701151100 +0100", "202701151100+0100",
            "20270115053000-0430", "20270115100000", "202701151000",
            "20270115100000 UTC", "20270115100000 GMT", "20270115100000 Z",
        ]
        let start = Date(timeIntervalSince1970: 1_800_007_200)
        let programmes = try IPTVXMLTV.parse(
            guide(starts: stamps, stop: "20270115110000 +0000"),
            channelIDs: ["a"],
            window: start..<start.addingTimeInterval(3_600)
        )
        XCTAssertEqual(programmes.map(\.title).sorted(), stamps.sorted())
        XCTAssertEqual(Set(programmes.map(\.start)), [start])
    }

    func testIgnoresTimestampsWithAFieldOutOfRange() throws {
        let stamps = [
            "20271315100000+0000", "20270132100000+0000", "20270229100000+0000", "20270115240000+0000",
            "20270115106000+0000", "20270115100060+0000", "20270115100000+2400", "20270115100000-0060",
            "202713151000", "202701152400 +0000", "20280229100000+0000",
        ]
        let window = Date(timeIntervalSince1970: 0)..<Date(timeIntervalSince1970: 2_000_000_000)
        let programmes = try IPTVXMLTV.parse(
            guide(starts: stamps, stop: "20300101000000 +0000"),
            channelIDs: ["a"],
            window: window
        )
        XCTAssertEqual(programmes.map(\.title), ["20280229100000+0000"])
    }

    func testMeasuresReadingAGuideOf28800Programmes() throws {
        // 300 channels with a programme every 15 minutes for a day: 57,600 timestamps.
        func stamp(_ slot: Int) -> String {
            String(format: "202701%02d%02d%02d00 +0000", 15 + slot / 96, slot % 96 / 4, slot % 4 * 15)
        }
        var xml = "<tv>"
        for channel in 0..<300 {
            for slot in 0..<96 {
                xml += #"<programme channel="c\#(channel)" start="\#(stamp(slot))" stop="\#(stamp(slot + 1))"><title>Programme \#(slot)</title></programme>"#
            }
        }
        let data = Data((xml + "</tv>").utf8)
        let ids = Set((0..<300).map { "c\($0)" })
        let start = Date(timeIntervalSince1970: 1_799_971_200)
        measure {
            let programmes = try? IPTVXMLTV.parse(data, channelIDs: ids, window: start..<start.addingTimeInterval(86_400))
            XCTAssertEqual(programmes?.count, 28_800)
        }
    }

    private func guide(starts: [String], stop: String) -> Data {
        let programmes = starts.map {
            #"<programme channel="a" start="\#($0)" stop="\#(stop)"><title>\#($0)</title></programme>"#
        }
        return Data(("<tv>" + programmes.joined() + "</tv>").utf8)
    }

    func testParsesFileBackedXMLAboveFormerByteLimit() throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nuvio-iptv-large-guide-\(UUID().uuidString).xml")
        XCTAssertTrue(FileManager.default.createFile(atPath: fileURL.path, contents: nil))
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let file = try FileHandle(forWritingTo: fileURL)
        defer { try? file.close() }

        let prefix = Data(#"<tv><programme channel="large" start="20261110120000 +0000" stop="20261110130000 +0000"><title>Large guide</title>"#.utf8)
        let descriptionStart = Data("<desc>".utf8)
        let descriptionEnd = Data("</desc>".utf8)
        let suffix = Data("</programme></tv>".utf8)
        let filler = Data(repeating: 0x78, count: 64 * 1024)
        let byteCount = prefix.count + suffix.count + (descriptionStart.count + filler.count + descriptionEnd.count) * 256
        try file.write(contentsOf: prefix)
        for _ in 0..<256 {
            try file.write(contentsOf: descriptionStart)
            try file.write(contentsOf: filler)
            try file.write(contentsOf: descriptionEnd)
        }
        try file.write(contentsOf: suffix)

        XCTAssertGreaterThan(byteCount, 16 * 1024 * 1024)
        let window = Date(timeIntervalSince1970: 1_794_312_000)..<Date(timeIntervalSince1970: 1_794_319_200)
        let programmes = try IPTVXMLTV.parse(
            contentsOf: fileURL,
            byteCount: byteCount,
            channelIDs: ["large"],
            window: window
        )
        XCTAssertEqual(programmes.map(\.title), ["Large guide"])
    }

    func testEPGShareStationAliasIsOptInAndCountrySpecific() throws {
        let start = Date(timeIntervalSince1970: 1_794_312_000)
        let window = start..<start.addingTimeInterval(7_200)
        let xml = """
        <tv><programme channel="NRK1.Norway.(NO,nb-NO).no" start="20261110120000 +0000" stop="20261110130000 +0000"><title>NRK</title></programme><programme channel="NRK.Super.Norway.(NO,nb-NO).no" start="20261110130000 +0000" stop="20261110140000 +0000"><title>NRK Super</title></programme><programme channel="NRK1.Sweden.(SE,sv-SE).se" start="20261110120000 +0000" stop="20261110130000 +0000"><title>NRK Sweden</title></programme><programme channel="NRK1.Sweden.(SE,sv-SE).no" start="20261110120000 +0000" stop="20261110130000 +0000"><title>Wrong country suffix</title></programme></tv>
        """
        let ids: Set<String> = ["NRK1.no", "NRKSuper.no", "NRK1.se"]
        XCTAssertTrue(try IPTVXMLTV.parse(Data(xml.utf8), channelIDs: ids, window: window).isEmpty)
        let aliased = try IPTVXMLTV.parse(Data(xml.utf8), channelIDs: ids, window: window, allowEPGShareAliases: true)
        XCTAssertEqual(aliased.map(\.title), ["NRK", "NRK Sweden", "NRK Super"])
        XCTAssertEqual(aliased.map(\.channelID), ["NRK1.no", "NRK1.se", "NRKSuper.no"])
        let ambiguousIDs: Set<String> = ["NRK1.no", "nrk1.NO"]
        XCTAssertTrue(try IPTVXMLTV.parse(Data(xml.utf8), channelIDs: ambiguousIDs, window: window, allowEPGShareAliases: true).isEmpty)
    }
}
