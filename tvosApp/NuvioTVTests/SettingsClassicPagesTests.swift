import XCTest
@testable import NuvioTV

/// With Desktop Settings Layout off, the classic list still reaches the pages that used to be
/// sheets opened from a category (`SettingsLeaf.classicPages`).
final class SettingsClassicPagesTests: XCTestCase {
    func testLayoutListsItsManagers() {
        XCTAssertEqual(SettingsLeaf.classicPages(for: .layout, essentialMode: false), [.homeCatalogs, .coll, .detailSections])
    }

    func testIntegrationsListsItsManagers() {
        XCTAssertEqual(
            SettingsLeaf.classicPages(for: .integrations, essentialMode: false),
            [.addons, .plugins, .aiostreams, .trackingAddons, .surprise, .aiSubtitles]
        )
    }

    func testEssentialModeLeavesPluginsOut() {
        let pages = SettingsLeaf.classicPages(for: .integrations, essentialMode: true)
        XCTAssertFalse(pages.contains(.plugins))
        XCTAssertTrue(pages.contains(.addons))
    }

    func testPlaybackListsPlayerButtonsAndInSightSections() {
        XCTAssertEqual(SettingsLeaf.classicPages(for: .playback, essentialMode: false), [.playerButtons, .insightSections])
    }

    func testAdvancedListsTheDiagnosticHistory() {
        XCTAssertEqual(SettingsLeaf.classicPages(for: .advanced, essentialMode: false), [.diagHistory])
    }

    func testTheOtherCategoriesListNoPages() {
        for category in [SettingsCategory.account, .appearance, .subtitles, .about, .whatsNew] {
            XCTAssertEqual(SettingsLeaf.classicPages(for: category, essentialMode: false), [], "\(category)")
        }
    }

    func testAPageKeepsOneCategory() {
        var seen: [SettingsLeaf: SettingsCategory] = [:]
        for category in SettingsCategory.allCases {
            for page in SettingsLeaf.classicPages(for: category, essentialMode: false) {
                XCTAssertNil(seen[page], "\(page) is listed twice")
                seen[page] = category
            }
        }
    }

    func testARouteLeadsFromTheCategoryToThePage() {
        let direct = SettingsLeaf.classicRoute(to: .homeCatalogs)
        XCTAssertEqual(direct?.category, .layout)
        XCTAssertEqual(direct?.pages, [.homeCatalogs])

        let nested = SettingsLeaf.classicRoute(to: .pluginsWeb)
        XCTAssertEqual(nested?.category, .integrations)
        XCTAssertEqual(nested?.pages, [.plugins, .pluginsWeb])
    }

    func testAPageTheClassicListDrawsInItsCategoryHasNoRoute() {
        XCTAssertNil(SettingsLeaf.classicRoute(to: .app))
        XCTAssertNil(SettingsLeaf.classicRoute(to: .pbAudio))
    }
}
