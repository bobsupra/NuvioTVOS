import XCTest
@testable import NuvioTV

/// Every Nuvio Sync push binds the profile to its account first. Writing the account that
/// is already bound still told every observer of the profile's settings
/// (`UserDefaults.didChangeNotification`, `@AppStorage`) that settings changed.
final class SyncAccountBindingWriteTests: XCTestCase {
    private var profileID = ""
    private var store: UserDefaults!
    private var notices = 0
    private var observer: NSObjectProtocol?

    override func setUp() {
        super.setUp()
        profileID = "sync-binding-write-\(UUID().uuidString)"
        store = ProfileSettings.store(for: profileID)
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
        store.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        super.tearDown()
    }

    func testTheSameAccountIsNotWrittenAgain() {
        WatchedStore.setNuvioSyncAccountBinding("account:1", profileId: profileID)
        let afterFirst = notices
        XCTAssertGreaterThan(afterFirst, 0)

        WatchedStore.setNuvioSyncAccountBinding("account:1", profileId: profileID)
        XCTAssertEqual(notices, afterFirst, "an unchanged account tells nobody")
        XCTAssertEqual(WatchedStore.nuvioSyncAccountBinding(profileId: profileID), "account:1")
    }

    func testADifferentAccountAndASignOutAreWritten() {
        WatchedStore.setNuvioSyncAccountBinding("account:1", profileId: profileID)
        let beforeChange = notices
        WatchedStore.setNuvioSyncAccountBinding("account:2", profileId: profileID)
        XCTAssertGreaterThan(notices, beforeChange)
        XCTAssertEqual(WatchedStore.nuvioSyncAccountBinding(profileId: profileID), "account:2")

        let beforeSignOut = notices
        WatchedStore.setNuvioSyncAccountBinding(nil, profileId: profileID)
        XCTAssertGreaterThan(notices, beforeSignOut)
        XCTAssertNil(WatchedStore.nuvioSyncAccountBinding(profileId: profileID))
    }
}
