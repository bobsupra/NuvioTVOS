import XCTest
@testable import NuvioTV

/// The quick subtitle menu and the player's settings panel list the preferred subtitle languages
/// first. Both ranked two languages again at every comparison of the sort, and a rank reads the
/// name against every preferred language.
@MainActor
final class SubtitleMenuLanguageOrderTests: XCTestCase {
    private final class RankCounter {
        private(set) var reads: [String] = []

        func matchRank(_ language: String, _ target: String) -> Int? {
            reads.append("\(language) against \(target)")
            return SubtitleLanguagePreferences.matchRank(language, target: target)
        }
    }

    private let preferred = ["French", "Portuguese (Brazil)", "English"]

    private func options(_ languages: [String]) -> [SubtitlePanelOption] {
        languages.map {
            SubtitlePanelOption(
                id: $0, kind: .external(NuvioSubtitle(url: $0, language: $0, label: nil)),
                badge: "External", title: $0, detail: nil, language: $0, isSelected: false
            )
        }
    }

    private func quickMenu(_ languages: [String], _ counter: RankCounter) -> [String] {
        PlayerControls.groupedSubtitleLanguages(
            from: options(languages), preferredLanguages: preferred, matchRank: counter.matchRank
        ).map(\.language)
    }

    private func settingsPanel(_ languages: [String], _ counter: RankCounter) -> [String] {
        PlayerSettingsPanel.languageGroups(
            in: options(languages), preferredLanguages: preferred, matchRank: counter.matchRank
        ).map(\.name)
    }

    func testEachLanguageIsRankedOncePerOrdering() {
        let languages = Array(SubtitleLanguagePreferences.supportedLanguages.prefix(30).reversed())
        for menu in [quickMenu, settingsPanel] {
            let counter = RankCounter()
            XCTAssertEqual(menu(languages, counter).count, 30)
            XCTAssertEqual(counter.reads.count, 90)
            XCTAssertEqual(Set(counter.reads).count, 90)
        }
    }

    func testPreferredLanguagesComeFirstThenTheOthersByName() {
        let languages = [
            "Swedish", "english", "Portuguese (Portugal)", "Arabic", "Portuguese", "Unknown", "English",
            "Élfico", "Brazilian Portuguese", "danish", "French (Canada)", "Zulu", "Czech", "French"
        ]
        let expected = [
            "French", "French (Canada)", "Brazilian Portuguese", "Portuguese", "english", "English",
            "Arabic", "Czech", "danish", "Élfico", "Portuguese (Portugal)", "Swedish", "Unknown", "Zulu"
        ]
        for menu in [quickMenu, settingsPanel] {
            XCTAssertEqual(menu(languages, RankCounter()), expected)
        }
    }
}
