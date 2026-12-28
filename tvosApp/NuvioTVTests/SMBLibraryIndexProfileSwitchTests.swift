import Foundation
import XCTest
@testable import NuvioTV

/// The SMB index is stored per profile. Home's "Local titles" row and the
/// Library's Servers tab read it, so it must follow the active profile and
/// never carry one profile's titles into another.
@MainActor
final class SMBLibraryIndexProfileSwitchTests: XCTestCase {
    private let storageDirectory = "smbLibraryIndex"
    private let profileA = "smb-switch-a-\(UUID().uuidString)"
    private let profileB = "smb-switch-b-\(UUID().uuidString)"
    private let serverA = "smb-server-a-\(UUID().uuidString)"
    private let serverB = "smb-server-b-\(UUID().uuidString)"
    private var previousProfileID: String?
    private var previousProfileIsPrimary = false

    override func setUp() {
        super.setUp()
        previousProfileID = ProfileSettings.activeProfileID
        previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
    }

    override func tearDown() {
        if let previousProfileID {
            ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        SMBLibraryIndex.shared.reload()
        for profileID in [profileA, profileB] {
            LargePayloadStore.remove(key: "smbLibraryIndex.\(profileID)", directory: storageDirectory)
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        }
        super.tearDown()
    }

    private func title(_ contentId: String, serverID: String) -> SMBIndexedTitle {
        SMBIndexedTitle(
            contentId: contentId,
            type: "movie",
            year: 2020,
            files: [
                SMBIndexedFile(
                    serverID: serverID, share: "Media", path: "\(contentId).mkv",
                    filename: "\(contentId).mkv", size: 1, season: nil, episode: nil
                )
            ]
        )
    }

    /// What the index saved for a profile, read back from disk.
    private func storedServerIDs(forProfile profileID: String) throws -> [String] {
        let data = try XCTUnwrap(
            LargePayloadStore.read(key: "smbLibraryIndex.\(profileID)", directory: storageDirectory)
        )
        return try JSONDecoder().decode([String: [SMBIndexedTitle]].self, from: data).keys.sorted()
    }

    func testTitlesFollowTheActiveProfile() {
        let index = SMBLibraryIndex.shared
        ProfileSettings.setActiveProfile(profileA, isPrimary: false)
        index.replace(titles: [title("smb-title-a", serverID: serverA)], forServerID: serverA)
        XCTAssertEqual(index.titles().map(\.contentId), ["smb-title-a"])

        ProfileSettings.setActiveProfile(profileB, isPrimary: false)
        XCTAssertEqual(index.titles().map(\.contentId), [], "Profile B has no SMB title of its own")
        XCTAssertEqual(index.files(forContentId: "smb-title-a", season: nil, episode: nil), [])
    }

    func testAWriteAfterASwitchLeavesOutThePreviousProfilesTitles() throws {
        let index = SMBLibraryIndex.shared
        ProfileSettings.setActiveProfile(profileA, isPrimary: false)
        index.replace(titles: [title("smb-title-a", serverID: serverA)], forServerID: serverA)

        ProfileSettings.setActiveProfile(profileB, isPrimary: false)
        index.replace(titles: [title("smb-title-b", serverID: serverB)], forServerID: serverB)

        XCTAssertEqual(try storedServerIDs(forProfile: profileB), [serverB])
        XCTAssertEqual(try storedServerIDs(forProfile: profileA), [serverA])

        // Back on profile A: its own titles again, without a new scan.
        ProfileSettings.setActiveProfile(profileA, isPrimary: false)
        XCTAssertEqual(index.titles().map(\.contentId), ["smb-title-a"])
    }
}
