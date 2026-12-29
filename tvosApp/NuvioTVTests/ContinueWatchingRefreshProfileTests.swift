import XCTest
@testable import NuvioTV

/// The Continue Watching refresh waits for add-on metadata before it saves the
/// row. A profile switch during that wait must not put the first profile's
/// titles in the second profile's row, and a change made to the row during it
/// must stay.
@MainActor
final class ContinueWatchingRefreshProfileTests: XCTestCase {
    /// Holds every metadata answer until the test releases it.
    private final class HeldMetadataURLProtocol: URLProtocol, @unchecked Sendable {
        private static let lock = NSLock()
        private static var held: [HeldMetadataURLProtocol] = []
        static var onMetadataRequest: (() -> Void)?

        static func release(with body: Data) {
            let waiting = lock.withLock { () -> [HeldMetadataURLProtocol] in
                defer { held = [] }
                return held
            }
            waiting.forEach { $0.answer(status: 200, body: body) }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard request.url?.path.contains("/meta/") == true else {
                answer(status: 404, body: Data())
                return
            }
            Self.lock.withLock { Self.held.append(self) }
            Self.onMetadataRequest?()
        }

        override func stopLoading() {}

        private func answer(status: Int, body: Data) {
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                 headerFields: ["Content-Type": "application/json"]) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private let profileA = "cw-refresh-a-\(UUID().uuidString)"
    private let profileB = "cw-refresh-b-\(UUID().uuidString)"
    private let showID = "tt99590001"
    private var session: URLSession!
    private var previousProfile: String?
    private var previousLedgerProfile: String?
    private var previousDismissalProfile: String?
    private var previousSettingsProfile: String?
    private var previousSettingsProfileIsPrimary = false

    override func setUp() async throws {
        try await super.setUp()
        previousProfile = ContinueWatchingStore.activeProfileId
        previousLedgerProfile = WatchProgressLedger.activeProfileId
        previousDismissalProfile = ContinueWatchingDismissStore.activeProfileId
        previousSettingsProfile = ProfileSettings.activeProfileID
        previousSettingsProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        ContinueWatchingBuilder.cancelScheduledRebuild()
        ProfileSettings.setActiveProfile(profileA, isPrimary: false)
        ContinueWatchingStore.setActiveProfile(profileA)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeldMetadataURLProtocol.self]
        session = URLSession(configuration: configuration)
        await StremioManifestDataCache.shared.clear()
        await StremioManifestDataCache.shared.setSessionForTesting(session)
        CinemetaCatalogRepository.setNetworkSessionForTesting(session)
    }

    override func tearDown() async throws {
        HeldMetadataURLProtocol.onMetadataRequest = nil
        await StremioManifestDataCache.shared.setSessionForTesting(nil)
        await StremioManifestDataCache.shared.clear()
        CinemetaCatalogRepository.setNetworkSessionForTesting(nil)
        session.invalidateAndCancel()
        ContinueWatchingBuilder.cancelScheduledRebuild()
        ContinueWatchingStore.eraseProfile(profileA)
        ContinueWatchingStore.eraseProfile(profileB)
        ContinueWatchingStore.setActiveProfile(previousProfile)
        WatchProgressLedger.setActiveProfile(previousLedgerProfile)
        ContinueWatchingDismissStore.setActiveProfile(previousDismissalProfile)
        if let previousSettingsProfile {
            ProfileSettings.setActiveProfile(previousSettingsProfile, isPrimary: previousSettingsProfileIsPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileA)")
        try await super.tearDown()
    }

    /// Runs profile A's refresh up to its metadata request, calls `whileWaiting`, then lets it end.
    private func refreshProfileA(whileWaiting: () -> Void) async {
        ContinueWatchingStore.replaceAll([ContinueWatchingItem(
            meta: NuvioMeta(id: showID, name: "Show of profile A", type: "series"),
            streamUrl: "", position: 100, duration: 1_800, lastWatchedAt: Date(), season: 1, episode: 1
        )])
        let requested = expectation(description: "metadata requested")
        requested.assertForOverFulfill = false
        HeldMetadataURLProtocol.onMetadataRequest = { requested.fulfill() }
        let refresh = Task { await ContinueWatchingStore.refreshMissingEpisodeDetails() }
        await fulfillment(of: [requested], timeout: 5)
        whileWaiting()
        HeldMetadataURLProtocol.release(with: Data("""
        {"meta":{"id":"\(showID)","type":"series","name":"Show of profile A","videos":[
        {"id":"\(showID):1:1","season":1,"episode":1,"title":"Pilot","overview":"The first episode."},
        {"id":"\(showID):1:2","season":1,"episode":2,"title":"Second","overview":"The second episode."}]}}
        """.utf8))
        await refresh.value
    }

    func testARefreshThatEndsInAnotherProfileIsDiscarded() async {
        await refreshProfileA { ContinueWatchingStore.setActiveProfile(profileB) }
        XCTAssertEqual(ContinueWatchingStore.activeProfileId, profileB)
        XCTAssertEqual(ContinueWatchingStore.items().map(\.meta.id), [])
    }

    func testARefreshThatEndsInItsOwnProfileUpdatesTheRow() async {
        await refreshProfileA {}
        XCTAssertEqual(ContinueWatchingStore.items().map(\.meta.id), [showID])
        XCTAssertEqual(ContinueWatchingStore.items().first?.episodeOverview, "The first episode.")
    }

    func testACardRemovedDuringTheRefreshStaysRemoved() async {
        await refreshProfileA { ContinueWatchingStore.remove(metaId: showID) }
        XCTAssertEqual(ContinueWatchingStore.items().map(\.meta.id), [])
    }

    func testACardAddedDuringTheRefreshStays() async {
        await refreshProfileA { save(id: "tt99590002", position: 300, episode: 1) }
        XCTAssertEqual(Set(ContinueWatchingStore.items().map(\.meta.id)), [showID, "tt99590002"])
        XCTAssertEqual(ContinueWatchingStore.item(for: showID)?.episodeOverview, "The first episode.")
    }

    func testAPositionSavedDuringTheRefreshIsKept() async {
        await refreshProfileA { save(id: showID, position: 900, episode: 1) }
        XCTAssertEqual(ContinueWatchingStore.items().map(\.position), [900])
        XCTAssertEqual(ContinueWatchingStore.items().first?.episodeOverview, "The first episode.")
    }

    func testACardThatMovedToAnotherEpisodeGetsThatEpisodesDetails() async {
        await refreshProfileA { save(id: showID, position: 60, episode: 2) }
        XCTAssertEqual(ContinueWatchingStore.items().map(\.episode), [2])
        XCTAssertEqual(ContinueWatchingStore.items().first?.episodeOverview, "The second episode.")
    }

    func testDetailsFoundDuringTheRefreshAreKept() async {
        await refreshProfileA {
            ContinueWatchingStore.enrichArtwork(with: NuvioMeta(
                id: showID, name: "Show of profile A", type: "series",
                videos: [NuvioVideo(id: "\(showID):1:1", title: "Pilot", season: 1, episode: 1,
                                    overview: "Found meanwhile.")]
            ))
        }
        XCTAssertEqual(ContinueWatchingStore.items().first?.episodeOverview, "Found meanwhile.")
        XCTAssertEqual(ContinueWatchingStore.items().first?.meta.videos?.map(\.episode), [1])
    }

    private func save(id: String, position: Double, episode: Int) {
        ContinueWatchingStore.save(
            meta: NuvioMeta(id: id, name: "Show \(id)", type: "series"),
            streamUrl: "", position: position, duration: 1_800, season: 1, episode: episode
        )
    }
}
