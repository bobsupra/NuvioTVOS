import XCTest
@testable import NuvioTV

/// Saving a title's last-played quality removed its legacy key from the profile's settings
/// without testing that it was there, and removing an absent key still tells every observer
/// (`UserDefaults.didChangeNotification`, `@AppStorage`) that settings changed.
final class LastStreamQualityStoreTests: XCTestCase {
    private var profileID = ""
    private var store: UserDefaults!
    private var notices = 0
    private var observer: NSObjectProtocol?

    override func setUp() {
        super.setUp()
        profileID = "last-quality-\(UUID().uuidString)"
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
        LargePayloadStore.remove(key: "lastStreamQuality.\(profileID)", directory: "lastStreamQuality")
        store.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        super.tearDown()
    }

    func testSavingAQualityWithNoLegacyValueTellsNobody() {
        LastStreamQualityStore.save(metaId: "tt0000001", tags: StreamQualityTags(resolution: 1080), profileId: profileID)

        XCTAssertEqual(notices, 0, "no legacy value to remove: the profile's settings did not change")
        XCTAssertEqual(LastStreamQualityStore.load(metaId: "tt0000001", profileId: profileID)?.resolution, 1080)
    }

    func testSavingAQualityRemovesItsLegacyValue() throws {
        // The store's file exists, so the first read's migration does not take the legacy value.
        LastStreamQualityStore.save(metaId: "tt0000001", tags: StreamQualityTags(resolution: 1080), profileId: profileID)
        let legacyKey = "nuvio.tv.lastStreamQuality.tt0000002"
        store.set(try JSONEncoder().encode(StreamQualityTags(resolution: 720)), forKey: legacyKey)

        LastStreamQualityStore.save(metaId: "tt0000002", tags: StreamQualityTags(resolution: 2160), profileId: profileID)

        XCTAssertNil(store.object(forKey: legacyKey))
        XCTAssertEqual(LastStreamQualityStore.load(metaId: "tt0000002", profileId: profileID)?.resolution, 2160)
    }
}
