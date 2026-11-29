import Combine
import XCTest
@testable import NuvioTV

/// `StoredFlag` publishes when its own setting changes, and not for writes to other keys
/// (which made `@AppStorage` redraw the app's root).
@MainActor
final class StoredFlagTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        suite = "StoredFlagTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testReadsTheStoredValueOrTheDefault() {
        XCTAssertFalse(StoredFlag("flag", defaults: defaults).value)
        XCTAssertTrue(StoredFlag("flag", default: true, defaults: defaults).value)
        defaults.set(true, forKey: "flag")
        XCTAssertTrue(StoredFlag("flag", defaults: defaults).value)
    }

    func testPublishesOnlyWhenItsOwnSettingChanges() {
        let flag = StoredFlag("flag", defaults: defaults)
        var published = 0
        let subscription = flag.objectWillChange.sink { published += 1 }
        defer { subscription.cancel() }

        defaults.set("x", forKey: "other")
        flag.refresh()
        XCTAssertEqual(published, 0, "another key's write doesn't redraw")

        defaults.set(true, forKey: "flag")
        flag.refresh()
        XCTAssertEqual(published, 1)
        XCTAssertTrue(flag.value)

        flag.refresh()
        XCTAssertEqual(published, 1, "same value, no redraw")
    }
}
