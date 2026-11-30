import XCTest
@testable import NuvioTV

/// Badge rules written `(?is)^.*X` search for X anywhere; the leading `^.*` is dropped so the
/// search can skip ahead, and the badges a pack matches stay the same.
final class StreamBadgeMatchSpeedTests: XCTestCase {
    func testALeadingMatchAnythingIsDroppedOnlyWhereItAddsNothing() {
        XCTAssertEqual(StreamBadgeMatcher.droppingLeadingAnyText(#"(?is)^.*(?:\bremux\b)"#), #"(?is)(?:\bremux\b)"#)
        XCTAssertEqual(StreamBadgeMatcher.droppingLeadingAnyText(#"(?si)^.*?\bdv\b"#), #"(?si)\bdv\b"#)
        for kept in [
            #"(?i)^.*remux"#,           // without `s`, `.` stops at a line break
            #"^.*remux"#,
            #"(?is)^(?!.*remux).*web"#, // a lookahead from the start
            #"(?is)^.*+remux"#,         // possessive: never matches
            #"(?i-s)^.*remux"#,
            #"(?is)^.*"#,
            #"(?is)^.**"#,
        ] {
            XCTAssertEqual(StreamBadgeMatcher.droppingLeadingAnyText(kept), kept)
        }
    }

    /// Rules written as cyrusir/nuvio-badges writes them match as before.
    func testAPackOfAnchoredRulesMatchesTheSameBadges() {
        func filter(_ id: String, _ group: String, _ pattern: String) -> StreamBadgeFilter {
            StreamBadgeFilter(id: id, groupId: group, name: id, pattern: pattern, imageURL: "https://example.com/\(id).png")
        }
        let rules = StreamBadgeRules(imports: [
            StreamBadgeImport(
                sourceUrl: "https://example.com/badges.json",
                filters: [
                    filter("REMUX", "src", #"(?is)^.*(?:\bremux\b)"#),
                    filter("BLURAY", "src", #"(?is)^(?!.*(?:\bremux\b)).*(?:\bblu-?ray\b)"#),
                    filter("ATMOS", "aud", #"(?is)^.*(?:\batmos\b)"#),
                    filter("DTS", "aud", #"(?is)^.*(?:\bdts\b)"#),
                ],
                groups: [StreamBadgeGroup(id: "src", name: "Source"), StreamBadgeGroup(id: "aud", name: "Audio")],
                isActive: true
            ),
        ])
        let remux = NuvioStream(
            url: "https://cdn.example/a.mkv",
            name: "2160p",
            description: "60 GB\nShow.S01E02.2160p.BluRay.REMUX.HEVC.Atmos",
            addonName: "Torrentio",
            filename: "Show.S01E02.2160p.BluRay.REMUX.HEVC.Atmos.mkv"
        )
        let bluray = NuvioStream(
            url: "https://cdn.example/b.mkv",
            name: "1080p",
            description: "12 GB\nShow.S01E02.1080p.BluRay.x264.DTS",
            addonName: "Torrentio"
        )
        XCTAssertEqual(StreamBadgeMatcher.matchedBadges(for: remux, rules: rules).map(\.id), ["REMUX", "ATMOS"])
        XCTAssertEqual(StreamBadgeMatcher.matchedBadges(for: bluray, rules: rules).map(\.id), ["BLURAY", "DTS"])
    }

    /// More rules than the old cache held (512) still all match, card after card.
    func testRulesBeyondTheOldCacheLimitAllMatch() {
        let filters = (0..<700).map { index in
            StreamBadgeFilter(id: "t\(index)", groupId: "g", name: "T\(index)", pattern: #"(?i)\btag\#(index)\b"#, imageURL: "https://example.com/t\(index).png")
        }
        let rules = StreamBadgeRules(imports: [
            StreamBadgeImport(sourceUrl: "https://example.com/many.json", filters: filters, groups: [StreamBadgeGroup(id: "g", name: "Tags")], isActive: true),
        ])
        for _ in 0..<3 {
            let stream = NuvioStream(url: "https://cdn.example/c.mkv", name: "1080p", description: "tag3 tag350 tag699", addonName: "Torrentio")
            XCTAssertEqual(StreamBadgeMatcher.matchedBadges(for: stream, rules: rules).map(\.id), ["t3", "t350", "t699"])
        }
    }
}
