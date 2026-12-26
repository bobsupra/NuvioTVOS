import XCTest
@testable import NuvioTV

/// A subtitle add-on may name a subtitle with `label` (Stremio add-on protocol): the label is
/// what the subtitle list shows and what tells a forced subtitle from a full one.
final class SubtitleAddonLabelTests: XCTestCase {
    private let answer = Data("""
    {"subtitles":[
        {"id":"1","url":"https://subs.example/forced.srt","lang":"eng","label":"English [Forced]"},
        {"id":"2","url":"https://subs.example/full.srt","lang":"eng"}
    ]}
    """.utf8)

    func testStreamsRepositoryDecoderPrefersTheLabelOverTheId() throws {
        let decoded = try JSONDecoder().decode(StreamSubtitleResponse.self, from: answer)
        let subtitles = (decoded.subtitles ?? []).compactMap { $0.toNuvioSubtitle() }
        XCTAssertEqual(subtitles.map(\.label), ["English [Forced]", "2"])
    }

    func testCatalogRepositoryDecoderPrefersTheLabelOverTheId() throws {
        let decoded = try JSONDecoder().decode(StremioSubtitleResponse.self, from: answer)
        let subtitles = (decoded.subtitles ?? []).compactMap { $0.toNuvioSubtitle() }
        XCTAssertEqual(subtitles.map(\.label), ["English [Forced]", "2"])
    }

    @MainActor
    func testASubtitleLabelledForcedIsNotChosenAsTheFullTrack() throws {
        let decoded = try JSONDecoder().decode(StremioSubtitleResponse.self, from: answer)
        let subtitles = (decoded.subtitles ?? []).compactMap { $0.toNuvioSubtitle() }
        XCTAssertEqual(subtitles.map { PlayerViewModel.isForcedSubtitleLabel($0.label) }, [true, false])
        XCTAssertEqual(PlayerViewModel.betterRankedAddonSubtitle(
            selected: nil, available: subtitles, onTheirWay: [], preferredLanguages: ["English"]
        )?.url, "https://subs.example/full.srt")
    }
}
