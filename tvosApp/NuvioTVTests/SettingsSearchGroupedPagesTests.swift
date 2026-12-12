import XCTest
@testable import NuvioTV

/// Search in grouped Settings: the list places each setting on the page that draws it, a result
/// opens that page with the pages above it, and a result's path is the one the pages show.
final class SettingsSearchGroupedPagesTests: XCTestCase {
    private func bundledIndex() throws -> SettingsSearchIndex {
        try XCTUnwrap(SettingsSearchIndex.load(from: Bundle(for: SettingsSearchNavigator.self)))
    }

    func testEverySettingOutsideTheSubtitleEditorIsOnAPageThatOpens() throws {
        for entry in try bundledIndex().entries {
            if entry.settingsCategory == .subtitles {
                // The subtitle editor draws whole on its own page, so its rows carry no tag.
                XCTAssertNil(entry.settingsLeaf, entry.titleText)
                continue
            }
            let leaf = try XCTUnwrap(entry.settingsLeaf, "\(entry.titleText): placed on no page")
            XCTAssertNotNil(SettingsPageGroup.route(to: leaf), "\(entry.titleText): \(leaf) is in no group")
        }
        XCTAssertEqual(SettingsLeaf.firstPage(showing: .subtitles), .pbSubStyle)
    }

    func testAPageOpensWithThePagesAboveIt() {
        XCTAssertEqual(SettingsPageGroup.route(to: .home)?.group, .look)
        XCTAssertEqual(SettingsPageGroup.route(to: .home)?.pages, [.lay, .home])
        XCTAssertEqual(SettingsPageGroup.route(to: .pbSubStyle)?.group, .media)
        XCTAssertEqual(SettingsPageGroup.route(to: .pbSubStyle)?.pages, [.pb, .pbSubs, .pbSubStyle])
        XCTAssertEqual(SettingsPageGroup.route(to: .acc)?.pages, [.acc])
    }

    func testAPlacedSettingsPathIsTheOneThePagesShow() throws {
        let index = try bundledIndex()
        let hero = try XCTUnwrap(index.entries.first { $0.titleText == "Hero Section" })
        XCTAssertEqual(hero.settingsLeaf, .home)
        // The section heading repeats the page's title, so it's left out.
        XCTAssertEqual(
            index.path(of: hero),
            [SettingsPageGroup.look.title, SettingsLeaf.lay.title, SettingsLeaf.home.title]
        )
    }

    @MainActor
    func testOnlyOneCopyOfAViewOpensAPage() throws {
        let json = #"""
        {"entries": [{"kind": "toggle", "titleText": "Sync", "category": "Integrations",
                      "pages": ["trakt"], "leaf": "trk", "section": "Accounts"}],
         "pages": {}, "excluded": []}
        """#
        let list = try JSONDecoder().decode(SettingsSearchIndex.self, from: Data(json.utf8))
        XCTAssertEqual(list.entries[0].settingsLeaf, .trk)
        XCTAssertEqual(list.entries[0].section, "Accounts")
        let navigator = SettingsSearchNavigator.shared
        navigator.go(to: list.entries[0])
        // A page draws its views once for each section: the first one presents, the others don't.
        XCTAssertTrue(navigator.pageOpened(.trakt))
        XCTAssertFalse(navigator.pageOpened(.trakt))
        navigator.cancel()
    }
}
