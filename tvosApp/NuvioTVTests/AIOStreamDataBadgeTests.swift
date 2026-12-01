import XCTest
@testable import NuvioTV

/// The built-in AIOStreams sends its own reading of each release (`streamData`,
/// PROVIDE_STREAM_DATA): Nuvio keeps it as words, doesn't show it, and the badge
/// pack's rules match it.
final class AIOStreamDataBadgeTests: XCTestCase {
    private func stream(_ json: String) throws -> NuvioStream {
        let raw = try JSONDecoder().decode(StreamAddonStreamDTO.self, from: Data(json.utf8))
        return try XCTUnwrap(raw.toNuvioStream(addonName: "AIOStreams"))
    }

    /// A custom formatter's card: no source, audio or language words in the text.
    private let aioStream = #"""
    {"name": "1080p ⭐", "url": "https://cdn.example/a.mkv",
     "description": "NimeToDex · S1E5\n[SubsPlease] Title - 05 (1080p) [ABCD1234].mkv\n1.4 GB",
     "behaviorHints": {"filename": "[SubsPlease] Title - 05 (1080p) [ABCD1234].mkv"},
     "streamData": {"type": "usenet", "addon": "NimeToDex NZB", "parsedFile": {
       "releaseGroup": "SubsPlease", "resolution": "1080p", "quality": "WEB-DL", "encode": "AVC",
       "network": "Crunchyroll", "visualTags": [], "audioTags": ["AAC"], "audioChannels": ["2.0"],
       "languages": ["Japanese", "English"], "subtitles": ["Czech"], "dubbed": false, "uncensored": true,
       "year": "2024", "seasons": [1], "episodes": [5], "audioTracks": [{"language": "jpn"}]}}}
    """#

    private func filter(_ name: String, _ pattern: String) -> StreamBadgeFilter {
        StreamBadgeFilter(id: name, groupId: "g", name: name, pattern: pattern, imageURL: "https://example.com/\(name).png")
    }

    private var rules: StreamBadgeRules {
        StreamBadgeRules(imports: [
            StreamBadgeImport(sourceUrl: "https://example.com/badges.json", filters: [
                filter("AAC", #"(?i)\baac\b"#),
                filter("Crunchyroll", #"(?i)\b(cr|crunchyroll)\b"#),
                filter("WEB-DL", #"(?i)\bweb-?dl\b"#),
                filter("JP", #"(?i)\b(jp|jpn|ja|japanese)\b"#),
                filter("CZ", #"(?i)\b(cz|czech|dabing|cesky|cesk[ey]|titulky)\b"#),
                filter("Uncensored", #"(?i)\buncensored\b"#),
                filter("DUB", #"(?i)\bDUB(bed)?\b"#),
            ])
        ])
    }

    func testAIOStreamsReadingOfTheReleaseIsKeptAsWordsAndNotShown() throws {
        let stream = try stream(aioStream)
        XCTAssertEqual(stream.releaseInfo, "SubsPlease 1080p WEB-DL AVC Crunchyroll AAC 2.0 Japanese English Czech Uncensored")
        XCTAssertEqual(stream.description, "NimeToDex · S1E5\n[SubsPlease] Title - 05 (1080p) [ABCD1234].mkv\n1.4 GB")
        XCTAssertEqual(stream.name, "1080p ⭐")
    }

    func testBadgeRulesMatchTheReleaseInfo() throws {
        let matched = StreamBadgeMatcher.matchedBadges(for: try stream(aioStream), rules: rules).map(\.name)
        XCTAssertEqual(Set(matched), ["AAC", "Crunchyroll", "WEB-DL", "JP", "CZ", "Uncensored"])

        let withoutStreamData = try stream(#"""
        {"name": "1080p ⭐", "url": "https://cdn.example/a.mkv",
         "description": "NimeToDex · S1E5\n[SubsPlease] Title - 05 (1080p) [ABCD1234].mkv\n1.4 GB",
         "behaviorHints": {"filename": "[SubsPlease] Title - 05 (1080p) [ABCD1234].mkv"}}
        """#)
        XCTAssertNil(withoutStreamData.releaseInfo)
        XCTAssertTrue(StreamBadgeMatcher.matchedBadges(for: withoutStreamData, rules: rules).isEmpty,
                      "the card's own text names none of them")
    }

    func testOddStreamDataIsReadFieldByFieldAndNeverFailsTheStream() throws {
        XCTAssertNil(try stream(#"{"name": "1080p", "url": "https://cdn.example/a.mkv", "streamData": "x"}"#).releaseInfo)
        XCTAssertNil(try stream(#"{"name": "1080p", "url": "https://cdn.example/a.mkv", "streamData": {"parsedFile": {}}}"#).releaseInfo)
        let odd = try stream(#"""
        {"name": "1080p", "url": "https://cdn.example/a.mkv",
         "streamData": {"parsedFile": {"languages": "Japanese", "audioTags": [null, "FLAC"], "resolution": 1080, "dubbed": true}}}
        """#)
        XCTAssertEqual(odd.releaseInfo, "FLAC Dubbed")
    }

    func testCopiesOfAStreamKeepItsReleaseInfo() throws {
        let stream = try stream(aioStream)
        let info = try XCTUnwrap(stream.releaseInfo)
        XCTAssertEqual(stream.withAddonLogoURL("https://example.com/logo.png").releaseInfo, info)
        XCTAssertEqual(stream.withDebridCacheStatusUnavailable(true).releaseInfo, info)
        let subtitle = NuvioSubtitle(url: "https://example.com/cs.srt", language: "Czech", label: nil)
        XCTAssertEqual(stream.mergingExternalSubtitles([subtitle]).releaseInfo, info)
    }
}
