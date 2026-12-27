import XCTest
@testable import NuvioTV

/// The Plex collections of Home travel with the settings, while their store keeps the list in memory:
/// a list written by an account pull or by iCloud must reach it.
@MainActor
final class PlexCollectionSettingsSyncTests: XCTestCase {
    private let store = PlexCollectionStore.shared
    private let profileID = "plex-col-sync-a-\(UUID().uuidString)"
    private var profileContext: ProfileTestContextSnapshot!

    override func setUp() async throws {
        profileContext = ProfileTestContextSnapshot()
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        store.reload()
        store.add(plexCollection("old"), serverID: "srv")
    }

    override func tearDown() async throws {
        await deliverReload()
        PlexCollectionStore.waitForPendingWrites()
        profileContext.restore()
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        store.reload()
    }

    /// Home and Settings read the store again on its notification.
    func testCollectionsFromAnAccountPullReachTheStoreAndAreAnnounced() async throws {
        let announced = expectation(forNotification: PlexCollectionStore.changedNotification, object: nil)
        try pullFromAccount([config("new")])
        await fulfillment(of: [announced], timeout: 5)
        XCTAssertEqual(heldKeys, ["new"])
    }

    func testCollectionsFromICloudReachTheStoreAndAreAnnounced() throws {
        let announced = expectation(forNotification: PlexCollectionStore.changedNotification, object: nil)
        ICloudSettingsSyncManager.shared.applySettingsPayload(
            [SettingsKey.plexHomeCollections: try JSONEncoder().encode([config("new")])],
            to: ProfileSettings.store(for: profileID), profileID: profileID
        )
        wait(for: [announced], timeout: 0)
        XCTAssertEqual(heldKeys, ["new"])
    }

    /// The pull writes off the main thread, so a change can come before the reload.
    func testACollectionAddedRightAfterAPullKeepsThePulledCollections() throws {
        try pullFromAccount([config("new"), config("old")])
        store.add(plexCollection("added"), serverID: "srv")
        XCTAssertEqual(heldKeys, ["new", "old", "added"])
        XCTAssertEqual(PlexCollectionStore.loadCollections().map(\.ratingKey), ["new", "old", "added"])
    }

    private func config(_ key: String) -> PlexHomeCollectionConfig {
        .init(serverID: "srv", ratingKey: key, libraryID: "1", libraryName: "Movies", plexTitle: key)
    }

    private func plexCollection(_ key: String) -> PlexCollection {
        .init(ratingKey: key, key: nil, title: key, summary: nil, thumb: nil, art: nil, childCount: nil,
              addedAt: nil, updatedAt: nil, smart: false, subtype: nil, libraryID: "1", libraryName: "Movies")
    }

    private func pullFromAccount(_ configs: [PlexHomeCollectionConfig]) throws {
        let value = try JSONEncoder().encode(configs).base64EncodedString()
        NuvioAPIClient().importSettings(
            [SettingsKey.plexHomeCollections: ["type": "data", "value": value]],
            localProfileId: profileID
        )
    }

    /// The main queue runs in order: what the pull sent to the main actor has run after this.
    private func deliverReload() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    private var heldKeys: [String] { store.collections.map(\.ratingKey) }
}
