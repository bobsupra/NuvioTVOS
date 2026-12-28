import Combine
import XCTest
@testable import NuvioTV

/// How many times the media servers' stores are loaded, counted on what the root observes of a real
/// profile model: every publication of the active profile, and the viewer's own pick.
@MainActor
final class MediaServerReloadRuleTests: XCTestCase {
    private let profiles = ["First", "Second"].map { Profile(id: UUID().uuidString, name: $0) }
    private let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("server-reload-\(UUID().uuidString)")
    private var profileContext: ProfileTestContextSnapshot!
    private var model: ProfileViewModel!
    private var observers: Set<AnyCancellable> = []
    private var publishedIDs: [String?] = []
    private var reloads = 0

    override func setUp() async throws {
        profileContext = ProfileTestContextSnapshot()
        profiles.map(\.id).forEach(ProfileManagerTestDefaults.seedIsolatedProfileScope)
        let manager = try ProfileManager(baseDir: tempDir.path)
        try JSONEncoder().encode(profiles.map(StoredProfile.init(from:)))
            .write(to: tempDir.appendingPathComponent("nuvio-profiles.json"))
        try manager.switchProfile(id: profiles[0].id)
        model = ProfileViewModel(profileManager: manager)

        // As ContentView observes them.
        let rule = MediaServerReloadRule()
        model.$activeProfile.receive(on: RunLoop.main).sink { [unowned self] profile in
            publishedIDs.append(profile?.id)
            if rule.needsReload(for: profile?.id) { reloads += 1 }
        }.store(in: &observers)
        model.profileChosen.sink { _ in rule.profileChosen() }.store(in: &observers)
        await deliverPublications()
    }

    override func tearDown() async throws {
        observers = []
        model = nil
        profileContext.restore()
        ProfileManagerTestDefaults.cleanIsolatedProfileScopes(profiles.map(\.id))
        try FileManager.default.removeItem(at: tempDir)
    }

    /// The main run loop delivers in order: what was published before this call has arrived after it.
    private func deliverPublications() async {
        let delivered = expectation(description: "publications delivered")
        RunLoop.main.perform { delivered.fulfill() }
        await fulfillment(of: [delivered], timeout: 5)
    }

    func testTheFirstProfileOfALaunchLoadsTheStores() {
        XCTAssertEqual(Set(publishedIDs), [profiles[0].id])
        XCTAssertEqual(reloads, 1)
    }

    func testTheSameProfilePublishedAgainReloadsNothing() async {
        model.updateProfileName(id: profiles[0].id, name: "Renamed")
        await deliverPublications()
        XCTAssertEqual(model.activeProfile?.name, "Renamed")

        var pulled = profiles
        pulled[0].name = "Renamed on the account"
        XCTAssertTrue(model.applyRemoteProfiles(pulled))
        await deliverPublications()
        XCTAssertEqual(model.activeProfile?.name, "Renamed on the account")

        XCTAssertGreaterThanOrEqual(publishedIDs.count, 3, "the rename and the pull each publish the profile")
        XCTAssertEqual(Set(publishedIDs), [profiles[0].id])
        XCTAssertEqual(reloads, 1, "the stores of a profile already loaded were loaded again")
    }

    func testAnotherProfileReloadsTheStoresOnce() async {
        model.requestSwitch(to: profiles[1])
        await deliverPublications()
        XCTAssertEqual(publishedIDs.last, profiles[1].id)
        XCTAssertEqual(reloads, 2)
    }

    /// Leaving for the profile screen publishes no profile, and coming back loads the stores.
    func testTheProfileLeftAndTakenAgainReloadsTheStoresOnce() async {
        model.activeProfile = nil
        await deliverPublications()
        XCTAssertEqual(reloads, 1)
        model.loadActiveProfile()
        await deliverPublications()
        XCTAssertEqual(reloads, 2)
    }

    /// At launch the last profile is active behind the profile screen while the account's settings,
    /// server lists included, are pulled: picking it is what shows the servers they brought.
    func testPickingTheActiveProfileReloadsTheStoresOnce() async {
        model.requestSwitch(to: profiles[0])
        await deliverPublications()
        XCTAssertEqual(Set(publishedIDs), [profiles[0].id])
        XCTAssertEqual(reloads, 2)
    }
}
