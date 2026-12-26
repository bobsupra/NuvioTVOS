import XCTest
@testable import NuvioTV

/// The quick audio menu and the player's settings panel list the tracks in the preferred audio
/// language first. Both ranked two tracks again at every comparison of the sort, and a rank reads
/// the track's language, language name and name against the preferred language.
@MainActor
final class AudioMenuTrackOrderTests: XCTestCase {
    private final class RankCounter {
        private(set) var ranked: [String] = []

        func matchRank(_ track: AudioTrack, _ language: String) -> Int? {
            ranked.append(track.id)
            return SubtitleLanguagePreferences.trackMatchRank(
                [track.language, track.languageName, track.name], target: language
            )
        }
    }

    private typealias Menu = ([AudioTrack], String?, (AudioTrack, String) -> Int?) -> [AudioTrack]

    private let menus: [(name: String, order: Menu)] = [
        ("quick menu", { PlayerControls.orderedAudioTracks($0, preferredLanguage: $1, matchRank: $2) }),
        ("settings panel", { PlayerSettingsPanel.orderedAudioTracks($0, preferredLanguage: $1, matchRank: $2) })
    ]

    func testEachTrackIsRankedOncePerOrdering() {
        let languages = SubtitleLanguagePreferences.supportedLanguages
        for count in [10, 20] {
            let tracks = languages.prefix(count).reversed().map {
                AudioTrack(id: $0, name: $0, language: "", isSelected: false, languageName: $0)
            }
            for menu in menus {
                let counter = RankCounter()
                XCTAssertEqual(menu.order(tracks, "French", counter.matchRank).count, count, menu.name)
                XCTAssertEqual(counter.ranked.count, count, "\(menu.name), \(count) tracks")
                XCTAssertEqual(Set(counter.ranked).count, count, menu.name)
            }
        }
    }

    func testPreferredLanguageComesFirstThenTheOthersByNameInStreamOrder() {
        let tracks = [
            track("en-1", "eng", "English", "TrueHD Atmos"), track("pt-pt", "pt-PT", "Portuguese (Portugal)"),
            track("cs", "cze", "czech"), track("pt-1", "por", "Portuguese"), track("unnamed", "", "", "Director"),
            track("en-2", "eng", "english", "Commentary"), track("br-1", "pt-BR", "Portuguese (Brazil)", "5.1"),
            track("el", "", "Élfico"), track("pt-2", "por", "Portuguese", "Stereo"), track("en-3", "eng", "English", "AAC"),
            track("br-2", "pt-BR", "Portuguese (Brazil)", "2.0"), track("blank", "", "", "")
        ]
        let byName = ["blank", "cs", "unnamed", "el", "en-1", "en-2", "en-3"]
        for menu in menus {
            let preferred = menu.order(tracks, "Portuguese (Brazil)", RankCounter().matchRank).map(\.id)
            XCTAssertEqual(preferred, ["br-1", "br-2", "pt-1", "pt-2"] + byName + ["pt-pt"], menu.name)

            let none = menu.order(tracks, nil, RankCounter().matchRank).map(\.id)
            XCTAssertEqual(none, byName + ["pt-1", "pt-2", "br-1", "br-2", "pt-pt"], menu.name)
        }
    }

    private func track(_ id: String, _ language: String, _ languageName: String, _ name: String = "Track") -> AudioTrack {
        AudioTrack(id: id, name: name, language: language, isSelected: false, languageName: languageName)
    }
}
