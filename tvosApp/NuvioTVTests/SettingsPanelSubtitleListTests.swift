import SwiftUI
import XCTest
@testable import NuvioTV

/// The subtitle page of the player's settings panel has a column of languages and a column of
/// subtitles. Each built the whole subtitle list for itself, and each could order its languages.
@MainActor
final class SettingsPanelSubtitleListTests: XCTestCase {
    private var builds = 0
    private var orderings = 0

    private func option(_ id: String, _ language: String, isSelected: Bool = false) -> SubtitlePanelOption {
        SubtitlePanelOption(
            id: id, kind: .external(NuvioSubtitle(url: id, language: language, label: nil)),
            badge: "External", title: id, detail: nil, language: language, isSelected: isSelected
        )
    }

    /// One evaluation of the panel, which opens on its subtitle page.
    private func evaluate(_ options: [SubtitlePanelOption]) -> (languages: [String], subtitles: [String]) {
        let panel = PlayerSettingsPanel(
            viewModel: PlayerViewModel(), didReportPlaybackStarted: true, onClose: {},
            subtitleOptions: { _, _ in
                self.builds += 1
                return options
            },
            orderedLanguages: {
                self.orderings += 1
                return PlayerSettingsPanel.languageGroups(in: $0, preferredLanguages: ["French", "English"])
            }
        )
        var languages: [String] = []
        var subtitles: [String] = []
        collectLists(in: panel.body) { list in
            if let list = list as? [(name: String, count: Int)] {
                languages += list.map { "\($0.name) \($0.count)" }
            } else if let list = list as? [SubtitlePanelOption] {
                subtitles += list.map(\.id)
            }
        }
        return (languages, subtitles)
    }

    /// Hands over the data of every `ForEach` in a view value, without rendering it.
    private func collectLists(in value: Any, _ found: (Any) -> Void) {
        let mirror = Mirror(reflecting: value)
        let type = String(describing: mirror.subjectType)
        // Of the objects a view holds, only the box of an `AnyView` holds more views.
        guard mirror.displayStyle != .class || type.hasPrefix("AnyViewStorage<") else { return }
        if type.hasPrefix("ForEach<") {
            mirror.children.first { $0.label == "data" }.map { found($0.value) }
            return
        }
        for child in mirror.children { collectLists(in: child.value, found) }
    }

    func testOneEvaluationBuildsAndOrdersTheListOnce() {
        _ = evaluate([option("a", "Swedish"), option("b", "English"), option("c", "French")])
        XCTAssertEqual(builds, 1)
        XCTAssertEqual(orderings, 1)
    }

    func testBothColumnsListTheSameLanguagesAndSubtitles() {
        var options = [
            option("sv", "Swedish"), option("en-1", "English"), option("ar", "Arabic"),
            option("fr-1", "French"), option("en-2", "English"), option("fr-2", "French")
        ]
        let languages = ["French 2", "English 2", "Arabic 1", "Swedish 1"]

        // Nothing in use: the first language of the list.
        var page = evaluate(options)
        XCTAssertEqual(page.languages, languages)
        XCTAssertEqual(page.subtitles, ["fr-1", "fr-2"])

        // A subtitle in use: its language.
        options[4] = option("en-2", "English", isSelected: true)
        page = evaluate(options)
        XCTAssertEqual(page.languages, languages)
        XCTAssertEqual(page.subtitles, ["en-1", "en-2"])

        page = evaluate([])
        XCTAssertEqual(page.languages, [])
        XCTAssertEqual(page.subtitles, [])
    }
}
