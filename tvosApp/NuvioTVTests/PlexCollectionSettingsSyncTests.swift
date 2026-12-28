import XCTest
@testable import NuvioTV

/// The Plex collections of Home travel with the settings, while their store keeps the list in memory:
/// a list written by an account pull or by iCloud must reach it.
@MainActor
final class PlexCollectionSettingsSyncTests: XCTestCase {
    private let store = PlexCollectionStore.shared
    private let profileID = "plex-col-sync-a-\(UUID().uuidString)"
    private let otherProfileID = "plex-col-sync-b-\(UUID().uuidString)"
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
        for id in [profileID, otherProfileID] {
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(id)")
            LargePayloadStore.remove(key: "plexCollectionItems.v1|\(id)", directory: "plexCollectionItems")
        }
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

    func testEveryOtherChangeRightAfterAPullKeepsThePulledCollections() throws {
        let changes: [(name: String, change: () -> Void, expected: [String])] = [
            ("remove", { self.store.remove(id: "srv:old") }, ["new"]),
            ("removeAll", { self.store.removeAll(forServerID: "srv") }, ["new"]),
            ("clearItems", { self.store.clearItems(forServerID: "srv") }, ["new", "old"]),
            ("setCustomTitle", { self.store.setCustomTitle("Mine", forID: "srv:old") }, ["new", "old"]),
            ("setEnabledOnHome", { self.store.setEnabledOnHome(false, forID: "srv:old") }, ["new", "old"]),
            ("move", { self.store.move(id: "srv:old", up: false) }, ["new", "next", "old"]),
            ("updateMetadata", {
                self.store.updateMetadata(from: self.plexCollection("old", title: "Renamed"), serverID: "srv")
            }, ["new", "old"]),
            ("updateSyncedItems", {
                self.store.updateSyncedItems([], forID: "srv:old", changeMarker: "1", libraryChangeMarker: "1")
            }, ["new", "old"])
        ]
        for (name, change, expected) in changes {
            let held = name == "move" ? [config("old"), config("next")] : [config("old")]
            PlexCollectionStore.saveCollections(held)
            store.reload()
            try pullFromAccount([config("new", serverID: "srv2")] + held)
            change()
            XCTAssertEqual(heldKeys, expected, name)
            XCTAssertEqual(PlexCollectionStore.loadCollections().map(\.ratingKey), expected, "\(name), stored")
        }
    }

    func testAPullThatChangesNoCollectionAnnouncesNothing() async throws {
        let announced = expectation(forNotification: PlexCollectionStore.changedNotification, object: nil)
        announced.isInverted = true
        try pullFromAccount(store.collections)
        await deliverReload()
        await fulfillment(of: [announced], timeout: 0)
    }

    func testCollectionsPulledForAnotherProfileStayOutOfTheStore() async throws {
        try pullFromAccount([config("new")], profileID: otherProfileID)
        await deliverReload()
        XCTAssertEqual(heldKeys, ["old"])
    }

    /// The markers say what is cached on this Apple TV: with another one's, the next Plex sync would
    /// take the old titles for current.
    func testAPullKeepsTheCachedTitlesAndTheirMarkers() async throws {
        store.updateSyncedItems([title], forID: "srv:old", changeMarker: "here", libraryChangeMarker: "here")
        var pulled = config("old")
        pulled.customTitle = "Mine"
        pulled.lastKnownChangeMarker = "there"
        pulled.lastLibraryChangeMarker = "there"
        try pullFromAccount([pulled])
        await deliverReload()
        let held = try XCTUnwrap(store.config(forID: "srv:old"))
        XCTAssertEqual(held.customTitle, "Mine")
        XCTAssertEqual([held.lastKnownChangeMarker, held.lastLibraryChangeMarker], ["here", "here"])
        XCTAssertEqual(store.items(forID: "srv:old"), [title])
    }

    /// The root reloads the store a moment after a pick: a reload sent before must not write the
    /// titles of one profile under the other.
    func testAPullDeliveredDuringAProfileSwitchKeepsTheOtherProfilesTitles() async throws {
        store.updateSyncedItems([title], forID: "srv:old", changeMarker: nil, libraryChangeMarker: nil)
        ProfileSettings.setActiveProfile(otherProfileID, isPrimary: false)
        store.reload()
        store.add(plexCollection("other"), serverID: "srv")
        store.updateSyncedItems([title], forID: "srv:other", changeMarker: nil, libraryChangeMarker: nil)
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        store.reload()

        try pullFromAccount([config("new")])
        ProfileSettings.setActiveProfile(otherProfileID, isPrimary: false)
        await deliverReload()
        store.reload()
        XCTAssertEqual(store.items(forID: "srv:other"), [title])
    }

    private let title = PlexIndexedTitle(
        contentId: "plex-srv-m1", serverID: "srv", libraryID: "1", libraryName: "Movies",
        ratingKey: "m1", type: "movie", name: "Film", overview: nil, year: nil,
        genres: nil, rating: nil, contentRating: nil, premiereDate: nil, durationMs: nil,
        imdbId: nil, tmdbId: nil, thumb: nil, art: nil, cast: nil, directors: nil, items: []
    )

    private func config(_ key: String, serverID: String = "srv") -> PlexHomeCollectionConfig {
        .init(serverID: serverID, ratingKey: key, libraryID: "1", libraryName: "Movies", plexTitle: key)
    }

    private func plexCollection(_ key: String, title: String? = nil) -> PlexCollection {
        .init(ratingKey: key, key: nil, title: title ?? key, summary: nil, thumb: nil, art: nil, childCount: nil,
              addedAt: nil, updatedAt: nil, smart: false, subtype: nil, libraryID: "1", libraryName: "Movies")
    }

    private func pullFromAccount(_ configs: [PlexHomeCollectionConfig], profileID: String? = nil) throws {
        let value = try JSONEncoder().encode(configs).base64EncodedString()
        NuvioAPIClient().importSettings(
            [SettingsKey.plexHomeCollections: ["type": "data", "value": value]],
            localProfileId: profileID ?? self.profileID
        )
    }

    /// The main queue runs in order: what the pull sent to the main actor has run after this.
    private func deliverReload() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    private var heldKeys: [String] { store.collections.map(\.ratingKey) }
}
