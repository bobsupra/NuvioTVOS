import XCTest
@testable import NuvioTV

/// Every profile activation purges the settings earlier builds kept in preferences.
/// Removing one that is absent still told every observer of the store
/// (`UserDefaults.didChangeNotification`, `@AppStorage`) that settings changed.
final class LegacySettingsPurgeTests: XCTestCase {
    private var suiteName = ""
    private var store: UserDefaults!
    private var notices = 0
    private var observer: NSObjectProtocol?

    override func setUp() {
        super.setUp()
        suiteName = "LegacySettingsPurgeTests.\(UUID().uuidString)"
        store = UserDefaults(suiteName: suiteName)
        notices = 0
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: store,
            queue: nil
        ) { [weak self] _ in
            self?.notices += 1
        }
    }

    override func tearDown() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        store.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testAStoreWithoutLegacySettingsTellsNobody() {
        store.set("dark", forKey: SettingsKey.theme)
        let beforePurge = notices
        XCTAssertGreaterThan(beforePurge, 0)

        LargePayloadStore.purgeLegacyOversizedPreferences(in: store)
        XCTAssertEqual(notices, beforePurge, "nothing to remove tells nobody")
        XCTAssertEqual(store.string(forKey: SettingsKey.theme), "dark")
    }

    func testALegacySettingIsRemoved() {
        store.set(Data("legacy".utf8), forKey: "nuvio.watched.v1")
        let beforePurge = notices

        LargePayloadStore.purgeLegacyOversizedPreferences(in: store)
        XCTAssertNil(store.object(forKey: "nuvio.watched.v1"))
        XCTAssertGreaterThan(notices, beforePurge)
    }
}
