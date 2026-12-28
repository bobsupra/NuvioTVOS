import Combine
import XCTest
@testable import NuvioTV

/// The NAS, Jellyfin and Plex server lists travel with the settings, while each store keeps its own
/// in memory: a list written by an account pull or by iCloud must reach the stores.
@MainActor
final class MediaServerSettingsSyncTests: XCTestCase {
    private let profileID = "server-sync-a-\(UUID().uuidString)"
    private let otherProfileID = "server-sync-b-\(UUID().uuidString)"
    private var profileContext: ProfileTestContextSnapshot!

    override func setUp() async throws {
        profileContext = ProfileTestContextSnapshot()
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        reloadStores()
        save("old")
    }

    override func tearDown() async throws {
        await deliverReload()
        profileContext.restore()
        for id in [profileID, otherProfileID] {
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(id)")
        }
        reloadStores()
    }

    func testServersFromAnAccountPullReachTheStores() async throws {
        try pullFromAccount(["new"])
        await deliverReload()
        XCTAssertEqual(heldIDs, Array(repeating: ["new"], count: 3))
        XCTAssertEqual(PlexServerStore.shared.accountName, "Synced")
    }

    func testServersFromICloudReachTheStores() throws {
        ICloudSettingsSyncManager.shared.applySettingsPayload(
            try payload(["new"]), to: ProfileSettings.store(for: profileID), profileID: profileID
        )
        XCTAssertEqual(heldIDs, Array(repeating: ["new"], count: 3))
        XCTAssertEqual(PlexServerStore.shared.accountName, "Synced")
    }

    /// The pull writes off the main thread, so a sync that ends can save its server before the reload.
    func testAServerSavedRightAfterAPullKeepsThePulledServers() throws {
        try pullFromAccount(["old", "new"])
        save("old")
        XCTAssertEqual(heldIDs, Array(repeating: ["old", "new"], count: 3))
        reloadStores()
        XCTAssertEqual(heldIDs, Array(repeating: ["old", "new"], count: 3), "the stored lists")
    }

    /// plex.tv can answer between the pull's write and the reload, as at launch.
    func testPlexServersMergedRightAfterAPullKeepThePulledServers() throws {
        try pullFromAccount(["old", "new"])
        PlexServerStore.shared.merge([
            PlexResource(name: "Renamed", clientIdentifier: "old", accessToken: nil, isOwned: true, connections: [])
        ])
        XCTAssertEqual(PlexServerStore.shared.servers.map(\.displayName), ["Renamed", "new"])
    }

    func testAServerRemovedRightAfterAPullKeepsThePulledServers() throws {
        addTeardownBlock { @MainActor [profileID] in
            // A removal writes the server's library index, even an empty one.
            for index in ["smbLibraryIndex", "jellyfinLibraryIndex"] {
                LargePayloadStore.remove(key: "\(index).\(profileID)", directory: index)
            }
            PlexLibraryIndex.waitForPendingWrites()
            LargePayloadStore.remove(key: "plexLibraryIndex.v2|\(profileID)|servers", directory: "plexLibraryIndex")
        }
        try pullFromAccount(["old", "new"])
        SMBServerStore.shared.remove("old")
        JellyfinServerStore.shared.remove("old")
        PlexServerStore.shared.remove("old")
        XCTAssertEqual(heldIDs, Array(repeating: ["new"], count: 3))
    }

    func testAPullThatChangesNoServerPublishesNothing() async throws {
        try pullFromAccount(["new"])
        await deliverReload()
        var publications = 0
        let observers = [
            SMBServerStore.shared.objectWillChange.sink { publications += 1 },
            JellyfinServerStore.shared.objectWillChange.sink { publications += 1 },
            PlexServerStore.shared.objectWillChange.sink { publications += 1 }
        ]
        try pullFromAccount(["new"])
        await deliverReload()
        XCTAssertEqual(publications, 0)
        withExtendedLifetime(observers) {}
    }

    func testServersPulledForAnotherProfileStayOutOfTheStores() async throws {
        try pullFromAccount(["new"], profileID: otherProfileID)
        await deliverReload()
        XCTAssertEqual(heldIDs, Array(repeating: ["old"], count: 3))
    }

    private func smb(_ id: String) -> SMBServerConfig { .init(id: id, displayName: id, host: "127.0.0.1") }
    private func jellyfin(_ id: String) -> JellyfinServerConfig { .init(id: id, displayName: id, baseURLString: "") }
    private func plex(_ id: String) -> PlexServerConfig { .init(id: id, displayName: id) }

    private func save(_ id: String) {
        SMBServerStore.shared.upsert(smb(id))
        JellyfinServerStore.shared.upsert(jellyfin(id))
        PlexServerStore.shared.upsert(plex(id))
    }

    private func payload(_ ids: [String]) throws -> [String: Any] {
        [SettingsKey.smbServers: try JSONEncoder().encode(ids.map(smb)),
         SettingsKey.jellyfinServers: try JSONEncoder().encode(ids.map(jellyfin)),
         SettingsKey.plexServers: try JSONEncoder().encode(ids.map(plex)),
         SettingsKey.plexAccountName: "Synced"]
    }

    private func pullFromAccount(_ ids: [String], profileID: String? = nil) throws {
        let remote = try payload(ids).mapValues { value -> [String: Any] in
            if let data = value as? Data { return ["type": "data", "value": data.base64EncodedString()] }
            return ["type": "string", "value": value]
        }
        NuvioAPIClient().importSettings(remote, localProfileId: profileID ?? self.profileID)
    }

    /// The main queue runs in order: what the pull sent to the main actor has run after this.
    private func deliverReload() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    private var heldIDs: [[String]] {
        [SMBServerStore.shared.servers.map(\.id), JellyfinServerStore.shared.servers.map(\.id),
         PlexServerStore.shared.servers.map(\.id)]
    }

    private func reloadStores() {
        SMBServerStore.shared.reload()
        JellyfinServerStore.shared.reload()
        PlexServerStore.shared.reload()
    }
}
