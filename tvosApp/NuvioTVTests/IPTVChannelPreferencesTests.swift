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
}
