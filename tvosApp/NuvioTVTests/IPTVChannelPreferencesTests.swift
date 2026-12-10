import XCTest
@testable import NuvioTV

final class IPTVChannelPreferencesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "IPTVChannelPreferencesTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testHideRenameAndUnhideAllAreScopedToProfile() {
        let p1 = "profile-1"
        let p2 = "profile-2"

        IPTVChannelPreferencesStore.setHidden(true, channelKey: "ch-a", defaults: defaults, profileID: p1)
        IPTVChannelPreferencesStore.rename(channelKey: "ch-b", to: "My Custom Sports", defaults: defaults, profileID: p1)

        let loaded1 = IPTVChannelPreferencesStore.load(defaults: defaults, profileID: p1)
        XCTAssertTrue(loaded1.hiddenChannelKeys.contains("ch-a"))
        XCTAssertEqual(
            IPTVChannelPreferencesStore.displayName(for: "ch-b", defaultName: "Original", preferences: loaded1),
            "My Custom Sports"
        )
        XCTAssertEqual(
            IPTVChannelPreferencesStore.displayName(for: "ch-c", defaultName: "Original", preferences: loaded1),
            "Original"
        )

        let loaded2 = IPTVChannelPreferencesStore.load(defaults: defaults, profileID: p2)
        XCTAssertEqual(loaded2, .empty)

        IPTVChannelPreferencesStore.unhideAll(defaults: defaults, profileID: p1)
        let afterUnhide = IPTVChannelPreferencesStore.load(defaults: defaults, profileID: p1)
        XCTAssertTrue(afterUnhide.hiddenChannelKeys.isEmpty)
        XCTAssertEqual(afterUnhide.customNames["ch-b"], "My Custom Sports")

        IPTVChannelPreferencesStore.removeAll(defaults: defaults, profileID: p1)
        XCTAssertEqual(IPTVChannelPreferencesStore.load(defaults: defaults, profileID: p1), .empty)
    }

    func testChannelSortOrderPersistenceSortingAndLegacyDecode() throws {
        let profile = "sort-profile"
        let sourceID = UUID()
        let chC = IPTVBaseChannel(
            id: "1", sourceID: sourceID, sourceName: "S", rawChannelID: "1",
            name: "CNN", logoURL: nil, group: "News", category: "News",
            guideID: nil, brandColorIndex: 0, logoText: "CNN", streamURL: nil
        )
        let chA = IPTVBaseChannel(
            id: "2", sourceID: sourceID, sourceName: "S", rawChannelID: "2",
            name: "ABC", logoURL: nil, group: "General", category: "General",
            guideID: nil, brandColorIndex: 1, logoText: "ABC", streamURL: nil
        )
        let chZ = IPTVBaseChannel(
            id: "3", sourceID: sourceID, sourceName: "S", rawChannelID: "3",
            name: "ZDF", logoURL: nil, group: "News", category: "News",
            guideID: nil, brandColorIndex: 2, logoText: "ZDF", streamURL: nil
        )
        let input = [chC, chA, chZ]

        XCTAssertEqual(
            IPTVChannelPreferencesStore.sortedChannels(input, order: .default).map(\.name),
            ["CNN", "ABC", "ZDF"]
        )
        XCTAssertEqual(
            IPTVChannelPreferencesStore.sortedChannels(input, order: .nameAscending).map(\.name),
            ["ABC", "CNN", "ZDF"]
        )
        XCTAssertEqual(
            IPTVChannelPreferencesStore.sortedChannels(input, order: .nameDescending).map(\.name),
            ["ZDF", "CNN", "ABC"]
        )

        IPTVChannelPreferencesStore.setSortOrder(.nameDescending, defaults: defaults, profileID: profile)
        let reloaded = IPTVChannelPreferencesStore.load(defaults: defaults, profileID: profile)
        XCTAssertEqual(reloaded.sortOrder, .nameDescending)
        XCTAssertEqual(IPTVChannelSortOrder.default.next, .nameAscending)
        XCTAssertEqual(IPTVChannelSortOrder.nameAscending.next, .nameDescending)
        XCTAssertEqual(IPTVChannelSortOrder.nameDescending.next, .default)

        // Legacy saved preferences JSON without `sortOrder` must still decode with `.default`.
        let legacyJSON = Data(#"{"hiddenChannelKeys":["1"],"customNames":{"2":"ABC HD"}}"#.utf8)
        let legacyDecoded = try JSONDecoder().decode(IPTVChannelPreferences.self, from: legacyJSON)
        XCTAssertEqual(legacyDecoded.hiddenChannelKeys, ["1"])
        XCTAssertEqual(legacyDecoded.customNames, ["2": "ABC HD"])
        XCTAssertEqual(legacyDecoded.sortOrder, .default)
    }
}
