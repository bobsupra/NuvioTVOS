import SwiftUI
import XCTest
@testable import NuvioTV

/// Search in Settings: its list has every setting of `SettingsView.swift`, every page it can
/// open is wired, and a query finds a setting by its name or by what it does, in the app's
/// language or English, without caring about case, diacritics or one typo.
final class SettingsSearchIndexTests: XCTestCase {
    private static let regenerate = "run python3 scripts/generate_settings_search_index.py"

    private func bundledIndex() throws -> SettingsSearchIndex {
        try XCTUnwrap(SettingsSearchIndex.load(from: Bundle(for: SettingsSearchNavigator.self)),
                      "SettingsSearchIndex.json isn't in the app or doesn't decode: \(Self.regenerate)")
    }

    private func settingsSource() throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("NuvioTV/Sources/UI/Settings/SettingsView.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Title keys of the rows and groups the list is built from, read the way the script reads them.
    private func titleKeys(in source: String) throws -> Set<String> {
        let code = source.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        let string = #""(?:[^"\\\n]|\\.)*""#
        let rows = "SettingsToggleRow|SettingsOptionRow|SettingsChoiceRow|SettingsStepperRow|SettingsTextFieldRow|SettingsNativeTextFieldRow|SettingsActionRow|SettingsGroupPageRow|SettingsGroup"
            + "|SubtitleColorRow|TopShelfChipButton|CollectionsGlassButton|SMBRowButton|SettingsInfoRow|stepRow"
        let patterns = [
            #"(?<![A-Za-z0-9_.])(?:"# + rows + #")\(\s*title:\s*L10n\.string\(\s*"([^"]+)"\s*,\s*fallback:\s*"# + string + #"\s*\)\s*[,)]"#,
            #"(?<![A-Za-z0-9_.])SettingsFeatureSummaryCard\(\s*featureName:\s*L10n\.string\(\s*"([^"]+)"\s*,\s*fallback:\s*"# + string + #"\s*\)\s*[,)]"#,
        ]
        var keys = Set<String>()
        for pattern in patterns {
            let regex = try NSRegularExpression(pattern: pattern)
            let range = NSRange(code.startIndex..., in: code)
            for match in regex.matches(in: code, range: range) {
                if let key = Range(match.range(at: 1), in: code) { keys.insert(String(code[key])) }
            }
        }
        return keys
    }

    func testTheListHasEverySettingOfTheSource() throws {
        let index = try bundledIndex()
        let source = try settingsSource()
        let inSource = try titleKeys(in: source)
        let listed = Set(index.entries.compactMap(\.title)).union(index.excluded)
        XCTAssertGreaterThan(inSource.count, 300)
        XCTAssertEqual(inSource.subtracting(listed).sorted(), [], "settings missing from the search list: \(Self.regenerate)")
        // Titles read the script's other ways (a condition's usual branch, a section's group
        // per use) aren't in the plain pattern above, but must still be in the source.
        let gone = listed.subtracting(inSource).filter { !source.contains("\"\($0)\"") }
        XCTAssertEqual(gone.sorted(), [], "settings no longer in the source: \(Self.regenerate)")
    }

    func testAIOStreamsWindowSettingsAreListed() throws {
        // Grouped Settings draws AIOStreams' window as a page of its own.
        let aio = try bundledIndex().entries.filter { $0.leaf == "aiostreams" }
        let titles = Set(aio.map(\.titleText))
        for title in ["Start AIOStreams", "Start with Nuvio", "Use the AIOStreams Addon", "Update AIOStreams",
                      "Keep the configuration page address", "Save to Nuvio Account", "Node.js memory limit"] {
            XCTAssertTrue(titles.contains(title), "\(title) isn't in AIOStreams' page")
        }
        XCTAssertFalse(titles.contains("Done"), "a dialog's own button isn't a setting")
    }

    func testAServerEditorsSettingsAreListedOncePerSection() throws {
        let index = try bundledIndex()
        let connections = index.entries.filter { $0.title == "usenet_connections" }
        XCTAssertEqual(connections.count, 1)
        XCTAssertEqual(connections.first?.focus?.titleText, "Add Server")
        XCTAssertEqual(connections.first.map(index.path(of:)), ["Media", "Content & Discovery", "Usenet", "SERVERS", "Edit Server", "Connection"])
        let serverURL = index.entries.filter { $0.title == "jellyfin_server_url" }
        XCTAssertEqual(Set(serverURL.compactMap(\.focus?.groupText)), ["Jellyfin", "Emby"])
    }

    func testEveryEntryHasACategoryAndEveryPageOpens() throws {
        let index = try bundledIndex()
        let source = try settingsSource()
        for entry in index.entries {
            XCTAssertNotNil(entry.settingsCategory, "\(entry.titleText): unknown category \(entry.category)")
        }
        for page in SettingsSearchPage.allCases {
            XCTAssertNotNil(index.pageInfo(page), "\(page): no row opens it in the list")
            XCTAssertTrue(source.contains(".settingsSearchPage(.\(page.rawValue), isPresented:"),
                          "\(page): its presenter has no .settingsSearchPage")
        }
    }

    /// A switch nobody touched shows its default: Settings and the list must show the one
    /// Details plays with, or they say Off while trailers play behind every details page.
    func testBackgroundTrailersShowTheDefaultDetailsPlaysWith() throws {
        let entry = try XCTUnwrap(bundledIndex().entries.first { $0.valueKey == SettingsKey.backgroundTrailersEnabled })
        let details = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("NuvioTV/Sources/UI/Details/DetailsScreen.swift"), encoding: .utf8)
        let declaration = "@AppStorage(SettingsKey.backgroundTrailersEnabled) private var backgroundTrailersEnabled = "
        let played = try XCTUnwrap(
            details.range(of: declaration).flatMap { Bool(String(details[$0.upperBound...].prefix(while: \.isLetter))) },
            "Details no longer declares the setting's default this way"
        )
        XCTAssertEqual(entry.valueDefault, .bool(played),
                       "Settings shows another default than the one Details plays with; after fixing it, \(Self.regenerate)")
    }

    /// The Sources list moved the last-played source to the top before the switch existed:
    /// untouched, it is on in Settings and in the list, and it is kept with the profile.
    func testMoveLastPlayedSourceToTopIsOnUntilTurnedOff() throws {
        let entry = try XCTUnwrap(bundledIndex().entries.first { $0.valueKey == SettingsKey.promoteLastPlayedSource },
                                  "the switch isn't in the list: \(Self.regenerate)")
        XCTAssertEqual(entry.valueDefault, .bool(true))
        let details = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("NuvioTV/Sources/UI/Details/DetailsScreen.swift"), encoding: .utf8)
        XCTAssertTrue(details.contains("@AppStorage(SettingsKey.promoteLastPlayedSource) private var promoteLastPlayedSource = true"),
                      "the Sources list reads another default than the one Settings shows")
        XCTAssertTrue(details.contains("excludedRowFocusID: pinnedLastPlayedRowFocusID"),
                      "the Sources list leaves out a row that no card shows: with the switch off, the last-played source is gone")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.promoteLastPlayedSource))
    }

    func testTheRealListFindsASettingByItsEnglishName() throws {
        let results = SettingsSearchEngine.results(for: "ass ssa", in: try bundledIndex())
        XCTAssertEqual(results.first?.entry.titleText, "ASS/SSA Override")
        XCTAssertEqual(results.first?.entry.settingsCategory, .playback)
    }

    func testTheRealListFindsVoiceSearchByTheNameOfItsGuide() throws {
        let index = try bundledIndex()
        for query in ["voice control", "voice commands", "siri", "microphone", "hlasové povely"] {
            let found = SettingsSearchEngine.results(for: query, in: index).map(\.entry.titleText)
            XCTAssertTrue(found.contains("All Commands"), "expected All Commands for '\(query)'")
            XCTAssertTrue(found.contains("Voice Search"), "expected the Voice Search group for '\(query)'")
        }
    }

    func testTheRealListFindsLiveTVByIPTVAliases() throws {
        let index = try bundledIndex()
        for query in ["iptv", "m3u", "xtream", "stalker", "epg"] {
            let results = SettingsSearchEngine.results(for: query, in: index)
            XCTAssertEqual(results.first?.entry.titleText, "Live TV", "expected Live TV first for '\(query)'")
            XCTAssertEqual(results.first?.entry.settingsCategory, .appearance)
        }
        let iptvResults = SettingsSearchEngine.results(for: "iptv", in: index).map(\.entry.titleText)
        XCTAssertTrue(iptvResults.contains("Show Live TV on Home"))
        XCTAssertTrue(iptvResults.contains("Show Live TV Row on Home"))
    }

    func testThemeprintAndItsSwitchesAreFound() throws {
        let index = try bundledIndex()
        func found(_ query: String) -> [String] { SettingsSearchEngine.results(for: query, in: index).map(\.entry.titleText) }
        for query in ["themeprint", "theme print", "share openings", "share credits", "don't share", "github", "anonymous", "sdílení"] {
            XCTAssertTrue(found(query).prefix(4).contains("Themeprint"), "\(query): \(found(query).prefix(5))")
        }
        for query in ["credits by picture", "post-credits", "movie credits", "závěrečné titulky"] {
            XCTAssertTrue(found(query).prefix(4).contains("Credits and Scenes Between Them by Picture"), "\(query): \(found(query).prefix(5))")
        }
        XCTAssertTrue(found("25 minutes").prefix(3).contains("Look Right After the Start"), "\(found("25 minutes").prefix(5))")
        for query in ["mark by hand", "mark opening", "ručně"] {
            XCTAssertTrue(found(query).prefix(3).contains("Offer to Mark by Hand"), "\(query): \(found(query).prefix(5))")
        }
        XCTAssertTrue(found("shazam").prefix(3).contains("Openings and Endings by Sound"), "\(found("shazam").prefix(5))")
        XCTAssertTrue(found("recognize openings").prefix(3).contains("Openings and Endings by Sound"), "\(found("recognize openings").prefix(5))")
    }

    func testTheRealListFindsSettingsByCommonSynonymsAndMissingGroupNames() throws {
        let index = try bundledIndex()
        XCTAssertEqual(SettingsSearchEngine.results(for: "oled", in: index).first?.entry.titleText, "AMOLED Mode")
        XCTAssertEqual(SettingsSearchEngine.results(for: "fps", in: index).first?.entry.titleText, "Frame Rate Matching")
        XCTAssertEqual(SettingsSearchEngine.results(for: "speech", in: index).first?.entry.titleText, "Generated Subtitles (English)")
        XCTAssertEqual(SettingsSearchEngine.results(for: "xray", in: index).first?.entry.titleText, "InSight Sections")
        XCTAssertEqual(SettingsSearchEngine.results(for: "samba", in: index).first?.entry.titleText, "Add Server")
        let jellyfinFirst = SettingsSearchEngine.results(for: "jellyfin", in: index).first?.entry
        XCTAssertEqual(jellyfinFirst?.titleText, "Add Server")
        XCTAssertEqual(jellyfinFirst?.groupText, "Jellyfin")
        let embyFirst = SettingsSearchEngine.results(for: "emby", in: index).first?.entry
        XCTAssertEqual(embyFirst?.titleText, "Add Server")
        XCTAssertEqual(embyFirst?.groupText, "Emby")
        XCTAssertTrue(SettingsSearchEngine.results(for: "cs3", in: index).map(\.entry.titleText).contains("CloudStream Plugins"))
        XCTAssertTrue(SettingsSearchEngine.results(for: "nzb", in: index).map(\.entry.titleText).contains("Usenet"))
    }

    func testTheRealListFindsDownloadsByWhatTheyDo() throws {
        let index = try bundledIndex()
        for query in ["download movie", "download to nas", "save to nas", "webdav", "record tv", "record iptv", "dvr", "free space", "nahrávání"] {
            let found = SettingsSearchEngine.results(for: query, in: index).map(\.entry.titleText)
            XCTAssertTrue(found.contains("Downloads"), "expected Downloads for '\(query)'")
        }
        XCTAssertEqual(SettingsSearchEngine.results(for: "nas", in: index).first?.entry.titleText, "Add Server")
    }

    // MARK: Matching

    private func index(_ entries: [[String: Any]]) throws -> SettingsSearchIndex {
        let full = entries.map { entry -> [String: Any] in
            var entry = entry
            entry["kind"] = entry["kind"] ?? "toggle"
            entry["category"] = entry["category"] ?? "Playback"
            entry["pages"] = entry["pages"] ?? []
            return entry
        }
        let data = try JSONSerialization.data(withJSONObject: ["entries": full, "pages": [:], "excluded": []])
        return try JSONDecoder().decode(SettingsSearchIndex.self, from: data)
    }

    private func titles(_ query: String, _ index: SettingsSearchIndex) -> [String] {
        SettingsSearchEngine.results(for: query, in: index).map(\.entry.titleText)
    }

    func testCaseAndDiacriticsDontCount() throws {
        let list = try index([["titleText": "Přehrávač zvuku"], ["titleText": "Titulky"]])
        XCTAssertEqual(titles("PREHRAVAC", list), ["Přehrávač zvuku"])
        XCTAssertEqual(titles("zvuk", list), ["Přehrávač zvuku"])
    }

    func testADescriptionFindsASettingByWhatItDoes() throws {
        let list = try index([
            ["titleText": "Hide Description", "subtitleText": "Hide the file name and description details"],
            ["titleText": "Card Size"],
        ])
        XCTAssertEqual(titles("file name", list), ["Hide Description"])
    }

    func testOneTypoInALongerWordIsForgiven() throws {
        let list = try index([["titleText": "ASS/SSA Override"], ["titleText": "Player Engine"]])
        XCTAssertEqual(titles("overide", list), ["ASS/SSA Override"])
        XCTAssertEqual(titles("engnie", list), ["Player Engine"])
        XCTAssertEqual(titles("xyz", list), [])
    }

    func testEveryWordOfTheQueryMustMatch() throws {
        let list = try index([["titleText": "Hide Description"], ["titleText": "Hide File Size"]])
        XCTAssertEqual(titles("hide size", list), ["Hide File Size"])
        XCTAssertEqual(titles("hide zzz", list), [])
    }

    func testATitleMatchComesBeforeADescriptionMatch() throws {
        let list = try index([
            ["titleText": "Stream List", "subtitleText": "How the description of a stream looks"],
            ["titleText": "Hide Description"],
        ])
        XCTAssertEqual(titles("description", list), ["Hide Description", "Stream List"])
    }

    func testTheGroupAndPathAreSearchedToo() throws {
        let list = try index([
            ["titleText": "Enabled", "groupText": "Usenet", "category": "Integrations"],
            ["titleText": "Enabled", "groupText": "Plex", "category": "Integrations"],
        ])
        let results = SettingsSearchEngine.results(for: "usenet", in: list)
        XCTAssertEqual(results.map(\.entry.groupText), ["Usenet"])
        XCTAssertEqual(results.first?.path.last, "Usenet")
    }

    func testKeywordsFindSettingsAndRankBetweenTitleAndDescription() throws {
        let list = try index([
            ["titleText": "Stream Options", "subtitleText": "Configure IPTV buffer settings"],
            ["titleText": "Live TV", "subtitleText": "Show Live TV in navigation", "keywords": ["iptv", "xtream"]],
            ["titleText": "IPTV Guide"],
        ])
        XCTAssertEqual(titles("iptv", list), ["IPTV Guide", "Live TV", "Stream Options"])
        XCTAssertEqual(titles("xtreem", list), ["Live TV"])
    }

    func testASettingMatchedByKeywordRanksAheadOfItsGroup() throws {
        let list = try index([
            ["titleText": "Jellyfin", "kind": "group", "category": "Integrations"],
            ["titleText": "Add Server", "groupText": "Jellyfin", "kind": "action", "category": "Integrations", "keywords": ["jellyfin"]],
            ["titleText": "Server URL", "subtitleText": "URL of the Jellyfin server", "groupText": "Connection", "category": "Integrations"],
        ])
        XCTAssertEqual(titles("jellyfin", list), ["Add Server", "Jellyfin", "Server URL"])
    }

    // MARK: Going to a setting

    @MainActor
    func testAnEditorsSettingLandsOnTheRowThatAddsOneWithANote() throws {
        let list = try index([[
            "titleText": "Connections", "groupText": "Connection", "category": "Integrations", "kind": "stepper",
            "editor": ["titleText": "Edit Server"],
            "focus": ["titleText": "Add Server", "groupText": "Usenet"],
        ]])
        let entry = list.entries[0]
        XCTAssertEqual(entry.anchorTitle, "Add Server")
        XCTAssertEqual(entry.anchorGroup, "Usenet")
        XCTAssertEqual(list.path(of: entry), ["Integrations", "Usenet", "Edit Server", "Connection"])
        let navigator = SettingsSearchNavigator.shared
        navigator.go(to: entry)
        XCTAssertFalse(navigator.rowShown(title: "Connections", group: "Connection"))
        XCTAssertTrue(navigator.rowShown(title: "Add Server", group: "Usenet"))
        XCTAssertNotNil(navigator.notice)
        navigator.cancel()
    }

    func testAnInfoRowLandsOnItsGroup() throws {
        let list = try index([["titleText": "App Version", "groupText": "NuvioTV", "category": "About", "kind": "info"]])
        XCTAssertNil(list.entries[0].anchorTitle)
        XCTAssertEqual(SettingsSearchEngine.results(for: "version", in: list).first?.entry.titleText, "App Version")
    }

    @MainActor
    func testTheSearchedRowTakesTheFocusAndOthersDont() throws {
        let list = try index([["titleText": "Hide Description", "groupText": "Stream List"]])
        let navigator = SettingsSearchNavigator.shared
        navigator.go(to: list.entries[0])
        XCTAssertTrue(navigator.isNavigating)
        XCTAssertFalse(navigator.rowShown(title: "Hide Description", group: "Other Group"))
        XCTAssertFalse(navigator.rowShown(title: "Card Size", group: "Stream List"))
        XCTAssertTrue(navigator.rowShown(title: "Hide Description", group: "Stream List"))
        XCTAssertNil(navigator.target)
        XCTAssertTrue(navigator.returnsToResults)
        navigator.cancel()
        XCTAssertFalse(navigator.returnsToResults)
    }

    /// As tvOS's sidebar closes, the category list takes the focus just after the row got it. When the app
    /// is slow, checks can find the row focused before that.
    @MainActor
    func testUnderTheSidebarTheRowTakesTheFocusBackFromTheList() async throws {
        let requests = try await requestsOfARow(whoseChecksFind: [true, true, false, true])
        XCTAssertEqual(requests, 2, "the list took the focus, and the row did not ask for it again")
    }

    @MainActor
    func testUnderTheSidebarTheRowDoesNotWaitLongForTheList() async throws {
        let requests = try await requestsOfARow(whoseChecksFind: [true, true, true])
        XCTAssertEqual(requests, 1)
    }

    /// Counts how often a row asks for the focus when Settings is built again under tvOS's sidebar. A check
    /// that finds it gone is the list's doing.
    @MainActor
    private func requestsOfARow(whoseChecksFind answers: [Bool], line: UInt = #line) async throws -> Int {
        let list = try index([["titleText": "Hide Description", "groupText": "Stream List"]])
        let navigator = SettingsSearchNavigator.shared
        var checks = 0
        var requests = 0
        navigator.returnAfterRebuild(to: "settings_nuvio_rail")
        navigator.listWillTakeFocus = true
        navigator.go(to: list.entries[0], returnsToResults: false)
        defer { navigator.cancel() }
        let row = Color.clear
            .settingsSearchAnchor(title: "Hide Description", takeFocus: { requests += 1 }, hasFocus: {
                let hasFocus = checks >= answers.count || answers[checks]
                checks += 1
                if !hasFocus { navigator.listWillTakeFocus = false }
                return hasFocus
            })
            .environment(\.settingsSearchGroup, "Stream List")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = UIHostingController(rootView: row)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        for _ in 0..<500 where navigator.settingToReturnTo != nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(checks, answers.count, "the return ended too early or too late", line: line)
        return requests
    }

    @MainActor
    func testTheWaitForARowStartsWhenItsCategoryShows() async throws {
        let list = try index([["titleText": "Performance Profile", "groupText": "Usenet", "category": "Integrations", "kind": "choice"]])
        let navigator = SettingsSearchNavigator.shared
        navigator.go(to: list.entries[0])
        // Integrations is built lazily: a jump into it builds the whole of it, Usenet too.
        XCTAssertTrue(navigator.isGoing(into: .integrations))
        XCTAssertFalse(navigator.isGoing(into: .playback))
        // A big category can take longer than the row's wait to show: the wait hasn't started.
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertNotNil(navigator.target)
        navigator.categoryShown(.playback)
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertNotNil(navigator.target, "another category's rows don't start the wait")
        navigator.categoryShown(.integrations)
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertNil(navigator.target)
        XCTAssertNotNil(navigator.notice)
        // The row shows a moment later after all: it takes the focus and the note goes.
        XCTAssertTrue(navigator.isWaitingForRow)
        XCTAssertTrue(navigator.rowShown(title: "Performance Profile", group: "Usenet"))
        XCTAssertNil(navigator.notice)
        XCTAssertFalse(navigator.rowShown(title: "Performance Profile", group: "Usenet"))
        XCTAssertTrue(navigator.returnsToResults)
        navigator.cancel()
    }

    @MainActor
    func testWhatsNewOpenTargetsResolveAndHighlightWithoutReturningToSearchResults() throws {
        let index = try bundledIndex()
        let autoSync = try XCTUnwrap(WhatsNewSettings.searchEntry(title: "tvos_settings_subtitle_autosync", in: index))
        XCTAssertEqual(autoSync.settingsCategory, .playback)

        // Surprise Me is a page of its own on this branch, so the entry is found by its page.
        let aiProvider = try XCTUnwrap(WhatsNewSettings.searchEntry(title: "surprise_me_ai_provider", leaf: .surprise, in: index))
        XCTAssertEqual(aiProvider.settingsCategory, .integrations)
        XCTAssertEqual(aiProvider.settingsLeaf, .surprise)

        let navigator = SettingsSearchNavigator.shared
        navigator.go(to: aiProvider, returnsToResults: false)
        XCTAssertFalse(navigator.returnsToResults)
        XCTAssertTrue(navigator.isGoing(into: .integrations))
        navigator.cancel()
    }

    /// "Install Add-on via Browser" is the title of a row on What's New and of the row it opens.
    /// The one on What's New is on screen first, and must not take the focus meant for the other.
    @MainActor
    func testARowOnWhatsNewIsNotTheOneItOpens() async throws {
        let entry = try XCTUnwrap(WhatsNewSettings.searchEntry(
            title: "tvos_settings_addon_install_browser_title", leaf: .addons, in: bundledIndex()
        ))
        let host = UIHostingController(rootView: WhatsNewSettingsView(
            accentColor: .white, onOpenSetting: { _ in }, onOpenCategory: { _ in }, onDismiss: {}
        ))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(nanoseconds: 300_000_000)

        let navigator = SettingsSearchNavigator.shared
        navigator.go(to: entry, returnsToResults: false)
        defer { navigator.cancel() }
        // The rows on screen are asked right away and again after a quarter of a second.
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertNotNil(navigator.target, "a row on What's New took the focus")
        XCTAssertTrue(navigator.rowShown(title: entry.localizedTitle, group: nil), "the row on the Add-ons page takes it")
    }

    /// What's New finds the setting behind an Open button by its title and page. When no entry has
    /// both, the button opens a whole category instead.
    func testEverySettingWhatsNewOpensIsInTheIndex() throws {
        let index = try bundledIndex()
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("NuvioTV/Sources/UI/Settings/WhatsNewSettingsView.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let link = try NSRegularExpression(
            pattern: #"openSetting\(title: "([^"]+)"(?:, page: \.(\w+))?(?:, leaf: \.(\w+))?"#
        )
        let links = link.matches(in: source, range: NSRange(source.startIndex..., in: source))
        XCTAssertFalse(links.isEmpty, "no links found in \(file.path)")
        for match in links {
            func name(_ group: Int) -> String? {
                Range(match.range(at: group), in: source).map { String(source[$0]) }
            }
            let title = try XCTUnwrap(name(1))
            let page = try name(2).map { try XCTUnwrap(SettingsSearchPage(rawValue: $0), $0) }
            let leaf = try name(3).map { try XCTUnwrap(SettingsLeaf(rawValue: $0), $0) }
            XCTAssertNotNil(
                WhatsNewSettings.searchEntry(title: title, page: page, leaf: leaf, in: index),
                "\(title): no setting with this title on this page"
            )
        }
    }
}
