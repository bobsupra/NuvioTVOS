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
        let inSource = try titleKeys(in: settingsSource())
        let listed = Set(index.entries.compactMap(\.title)).union(index.excluded)
        XCTAssertGreaterThan(inSource.count, 300)
        XCTAssertEqual(inSource.subtracting(listed).sorted(), [], "settings missing from the search list: \(Self.regenerate)")
        XCTAssertEqual(listed.subtracting(inSource).sorted(), [], "settings no longer in the source: \(Self.regenerate)")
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

    func testTheRealListFindsASettingByItsEnglishName() throws {
        let results = SettingsSearchEngine.results(for: "ass ssa", in: try bundledIndex())
        XCTAssertEqual(results.first?.entry.titleText, "ASS/SSA Override")
        XCTAssertEqual(results.first?.entry.settingsCategory, .playback)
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

    // MARK: Going to a setting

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
}
