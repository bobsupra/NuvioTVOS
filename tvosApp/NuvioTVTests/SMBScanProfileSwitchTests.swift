import AetherEngineSMB
import Foundation
import XCTest
@testable import NuvioTV

/// Nothing stops a running scan when the profile changes.
/// Its server and its titles belong to the profile it started under.
@MainActor
final class SMBScanProfileSwitchTests: XCTestCase {
    private let storageDirectory = "smbLibraryIndex"
    private let scanProfileID = "smb-scan-a-\(UUID().uuidString)"
    private let otherProfileID = "smb-scan-b-\(UUID().uuidString)"
    // No share picked: the scan lists and searches nothing, so it reaches its
    // writes without a server or the network.
    private let server = SMBServerConfig(displayName: "NAS", host: "127.0.0.1")
    private var previousProfileID: String?
    private var previousProfileIsPrimary = false

    override func setUp() async throws {
        try await super.setUp()
        previousProfileID = ProfileSettings.activeProfileID
        previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        activate(scanProfileID)
        SMBSessionManager.shared.setBrowserForTesting(
            SMBBrowser(host: server.host, auth: .anonymous), forServerID: server.id
        )
    }

    override func tearDown() async throws {
        await SMBSessionManager.shared.disconnect(server)
        if let previousProfileID {
            ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        SMBServerStore.shared.reload()
        SMBLibraryIndex.shared.reload()
        for profileID in [scanProfileID, otherProfileID] {
            LargePayloadStore.remove(key: "smbLibraryIndex.\(profileID)", directory: storageDirectory)
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        }
        try await super.tearDown()
    }

    /// A profile switch as the app does it: both stores follow the profile.
    private func activate(_ profileID: String) {
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        SMBServerStore.shared.reload()
        SMBLibraryIndex.shared.reload()
    }

    private func waitForScanToEnd() async throws {
        for _ in 0..<1_500 {
            guard case .scanning = SMBSessionManager.shared.scanState(for: server.id) else { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func storedIndex(forProfile profileID: String) -> Data? {
        LargePayloadStore.read(key: "smbLibraryIndex.\(profileID)", directory: storageDirectory)
    }

    private func storedServers(forProfile profileID: String) -> Data? {
        ProfileSettings.store(for: profileID).data(forKey: SettingsKey.smbServers)
    }

    func testAScanThatEndsUnderAnotherProfileWritesNothingThere() async throws {
        let manager = SMBSessionManager.shared
        manager.scan(server)
        XCTAssertEqual(manager.scanState(for: server.id), .scanning(found: 0, currentPath: ""))
        // The scan's task hasn't run yet: all of it sees the other profile.
        activate(otherProfileID)

        try await waitForScanToEnd()

        XCTAssertEqual(SMBServerStore.shared.servers, [], "The other profile has no SMB server")
        XCTAssertNil(storedServers(forProfile: otherProfileID))
        XCTAssertNil(storedIndex(forProfile: otherProfileID))
        // Left as scanning, the server would never be scanned again once back
        // on its own profile.
        XCTAssertEqual(manager.scanState(for: server.id), .idle)
    }

    func testAScanThatEndsUnderItsOwnProfileSavesItsResult() async throws {
        let manager = SMBSessionManager.shared
        manager.scan(server)

        try await waitForScanToEnd()

        XCTAssertEqual(
            manager.scanState(for: server.id),
            .done(SMBScanReport(matchedTitles: 0, matchedEpisodes: 0, unmatched: [], skipped: 0))
        )
        let saved = try XCTUnwrap(SMBServerStore.shared.server(id: server.id))
        XCTAssertNotNil(saved.lastScanDate)
        XCTAssertEqual(saved.lastScanTitleCount, 0)
        XCTAssertNotNil(storedServers(forProfile: scanProfileID))
        let index = try JSONDecoder().decode(
            [String: [SMBIndexedTitle]].self, from: try XCTUnwrap(storedIndex(forProfile: scanProfileID))
        )
        XCTAssertEqual(index, [server.id: []])
    }
}
