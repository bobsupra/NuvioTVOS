import XCTest
@testable import NuvioTV

/// Search in grouped Settings: the list places each setting on the page that draws it, a result
/// opens that page with the pages above it, and a result's path is the one the pages show.
final class SettingsSearchGroupedPagesTests: XCTestCase {
    private func bundledIndex() throws -> SettingsSearchIndex {
        try XCTUnwrap(SettingsSearchIndex.load(from: Bundle(for: SettingsSearchNavigator.self)))
    }

    func testEverySettingIsOnAPageThatOpens() throws {
        for entry in try bundledIndex().entries {
            let leaf = try XCTUnwrap(entry.settingsLeaf, "\(entry.titleText): placed on no page")
            XCTAssertNotNil(SettingsPageGroup.route(to: leaf), "\(entry.titleText): \(leaf) is in no group")
        }
        XCTAssertEqual(SettingsLeaf.firstPage(showing: .subtitles), .pbSubStyle)
    }

    /// A page draws a row only under a section it lists, by exactly that name. Under any other name
    /// search finds the row and no page shows it.
    func testEverySettingIsInASectionItsPageDraws() throws {
        for entry in try bundledIndex().entries {
            let leaf = try XCTUnwrap(entry.settingsLeaf, "\(entry.titleText): placed on no page")
            let drawn = leaf.sections + leaf.sections(essentialMode: true)
            XCTAssertTrue(
                drawn.contains(entry.section),
                "\(entry.titleText): \(leaf) draws no section \"\(entry.section ?? "without a name")\""
            )
        }
    }

    /// A page draws a section's heading and card only when a row in it has a `.settingsLeaf` tag of
    /// its own. With a tag on the group alone, the group's rows show without either.
    func testEverySectionHasARowThatBringsItsHeading() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("NuvioTV/Sources/UI/Settings")
        let tag = try NSRegularExpression(
            pattern: #"\.settingsLeaf\(\s*\.(\w+),\s*section:\s*("[^"]*"|[\w.]+)\s*\)"#
        )
        var tagged: [String: Set<String>] = [:]
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in tag.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                guard let page = Range(match.range(at: 1), in: source),
                      let section = Range(match.range(at: 2), in: source) else { continue }
                tagged[String(source[page]), default: []].insert(String(source[section]))
            }
        }
        XCTAssertFalse(tagged.isEmpty, "no tags found in \(folder.path)")
        var pages = SettingsPageGroup.allCases.flatMap(\.pages)
        while let leaf = pages.popLast() {
            pages += leaf.subpages
            let names = tagged["\(leaf)"] ?? []
            // A view that names its section with a constant covers the ones it is drawn in.
            guard names.allSatisfy({ $0.hasPrefix("\"") }) else { continue }
            let drawn = Set(leaf.sections + leaf.sections(essentialMode: true))
            for case let section? in drawn where leaf.children(in: section).isEmpty {
                XCTAssertTrue(names.contains("\"\(section)\""), "\(leaf): no row brings the heading \"\(section)\"")
            }
        }
    }

    func testAPageOpensWithThePagesAboveIt() {
        XCTAssertEqual(SettingsPageGroup.route(to: .home)?.group, .look)
        XCTAssertEqual(SettingsPageGroup.route(to: .home)?.pages, [.lay, .home])
        XCTAssertEqual(SettingsPageGroup.route(to: .pbSubStyle)?.group, .media)
        XCTAssertEqual(SettingsPageGroup.route(to: .pbSubStyle)?.pages, [.pb, .pbSubs, .pbSubStyle])
        XCTAssertEqual(SettingsPageGroup.route(to: .acc)?.pages, [.acc])
        // Pages listed under a section heading of the page above them.
        XCTAssertEqual(SettingsPageGroup.route(to: .addons)?.group, .media)
        XCTAssertEqual(SettingsPageGroup.route(to: .addons)?.pages, [.cd, .addons])
        XCTAssertEqual(SettingsPageGroup.route(to: .traktManage)?.pages, [.trk, .trakt, .traktManage])
    }

    func testASettingIsOnThePageThatDrawsItsView() throws {
        let entries = try bundledIndex().entries
        func entry(_ title: String, in group: String? = nil) throws -> SettingsSearchEntry {
            try XCTUnwrap(entries.first { $0.titleText == title && (group == nil || $0.groupText == group) }, title)
        }
        // A former sheet that its page draws whole: the page, not the sheet.
        let catalogOrder = try entry("Catalog Order", in: "Home Catalogs")
        XCTAssertEqual(catalogOrder.settingsLeaf, .homeCatalogs)
        XCTAssertEqual(catalogOrder.pages, [])
        // A view drawn on one page only, with SettingsPageOnly.
        XCTAssertEqual(try entry("Sync Now", in: "Watch Stats").settingsLeaf, .traktManage)
        // A sheet opened from Poster Card Style in Appearance.
        let depth = try entry("Enable depth effect")
        XCTAssertEqual(depth.settingsLeaf, .poster)
        XCTAssertEqual(depth.section, "POSTER CARD STYLE")
        XCTAssertEqual(depth.pages, [.cardDepth])
        // A page row that opens a sheet is a result, and the sheet's settings open from its place.
        XCTAssertEqual(try entry("TMDB Enrichment").settingsLeaf, .int)
        let tmdbSetting = try XCTUnwrap(entries.first { $0.pages == [.tmdb] }, "no TMDB setting")
        XCTAssertEqual(tmdbSetting.settingsLeaf, .int)
        // A row a view draws only as a sheet isn't listed: it's on no page.
        XCTAssertNil(entries.first { $0.titleText == "Done" })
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
