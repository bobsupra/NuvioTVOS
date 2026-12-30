import Foundation
import XCTest
@testable import NuvioTV

private final class PlexSyncProfileSwitchMockURLProtocol: URLProtocol {
    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

/// A sync gives up when the profile changes while it runs. Automatic syncs
/// skip a server that is syncing and the Sync button is disabled for it, so
/// the abandoned sync must not leave the server in that state.
@MainActor
final class PlexSyncProfileSwitchTests: XCTestCase {
    private var session: URLSession!
    private let baseURL = URL(string: "http://192.168.1.10:32400")!
    private let server = PlexServerConfig(
        id: "plex-switch-\(UUID().uuidString)", displayName: "Plex", selectedLibraryIDs: ["1"]
    )
    private let syncProfileID = "plex-switch-a-\(UUID().uuidString)"
    private let otherProfileID = "plex-switch-b-\(UUID().uuidString)"
    private var requestedPaths: [String] = []
    private var previousProfileID: String?
    private var previousProfileIsPrimary = false

    override func setUp() {
        super.setUp()
        previousProfileID = ProfileSettings.activeProfileID
        previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        ProfileSettings.setActiveProfile(syncProfileID, isPrimary: false)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PlexSyncProfileSwitchMockURLProtocol.self]
        session = URLSession(configuration: config)
    }

    override func tearDown() {
        PlexSyncProfileSwitchMockURLProtocol.requestHandler = nil
        session = nil
        PlexSessionManager.shared.disconnect(server)
        PlexCollectionStore.waitForPendingWrites()
        if let previousProfileID {
            ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        for profileID in [syncProfileID, otherProfileID] {
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        }
        PlexServerStore.shared.reload()
        PlexCollectionStore.shared.reload()
        super.tearDown()
    }

    func testASyncAbandonedByAProfileSwitchStopsShowingAsSyncing() async throws {
        PlexSyncProfileSwitchMockURLProtocol.requestHandler = { [unowned self] request in
            requestedPaths.append(request.url!.path)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"MediaContainer":{}}"#.utf8))
        }
        let manager = PlexSessionManager.shared
        manager.setClientForTesting(
            PlexClient(baseURL: baseURL, token: "token", session: session), forServerID: server.id
        )
        manager.setConnectionStateForTesting(
            .connected(libraries: [PlexLibrary(id: "1", name: "Movies", type: "movie")]), forServerID: server.id
        )

        manager.sync(server)
        XCTAssertEqual(manager.syncState(for: server.id), .syncing(found: 0, library: ""))
        // The sync's task hasn't run yet: all of it sees the other profile.
        ProfileSettings.setActiveProfile(otherProfileID, isPrimary: false)

        for _ in 0..<100 {
            guard case .syncing = manager.syncState(for: server.id) else { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertEqual(requestedPaths, [], "A sync abandoned before starting should exit without contacting Plex")
        XCTAssertEqual(manager.syncState(for: server.id), .idle)
    }

    func testAnInFlightSyncAbandonedByAProfileSwitchStopsShowingAsSyncing() async throws {
        PlexSyncProfileSwitchMockURLProtocol.requestHandler = { [unowned self] request in
            requestedPaths.append(request.url!.path)
            ProfileSettings.setActiveProfile(otherProfileID, isPrimary: false)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"MediaContainer":{}}"#.utf8))
        }
        let manager = PlexSessionManager.shared
        manager.setClientForTesting(
            PlexClient(baseURL: baseURL, token: "token", session: session), forServerID: server.id
        )
        manager.setConnectionStateForTesting(
            .connected(libraries: [PlexLibrary(id: "1", name: "Movies", type: "movie")]), forServerID: server.id
        )

        manager.sync(server)
        XCTAssertEqual(manager.syncState(for: server.id), .syncing(found: 0, library: ""))

        for _ in 0..<100 {
            guard case .syncing = manager.syncState(for: server.id) else { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertEqual(requestedPaths, ["/library/sections"], "The sync should have run before giving up")
        XCTAssertEqual(manager.syncState(for: server.id), .idle)
    }

    func testACollectionSyncAbandonedByAProfileSwitchRunsAgainInTheOtherProfile() async throws {
        try await abandonCollectionSync()

        try await assertDueCollectionSyncRunsOnce()
    }

    func testACollectionSyncAbandonedByAProfileSwitchRunsAgainBackInItsProfile() async throws {
        try await abandonCollectionSync()

        useServer(inProfile: syncProfileID)
        try await assertDueCollectionSyncRunsOnce()
    }

    /// Starts a collection sync in one profile and lets it end in the other.
    private func abandonCollectionSync() async throws {
        PlexSyncProfileSwitchMockURLProtocol.requestHandler = { [unowned self] request in
            requestedPaths.append(request.url!.path)
            // No collection list: a sync that keeps its profile asks for it, then ends.
            let status = request.url!.path == "/library/sections" ? 200 : 404
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"MediaContainer":{}}"#.utf8))
        }
        let manager = PlexSessionManager.shared
        useServer(inProfile: syncProfileID)

        let abandoned = Task { await manager.syncCollections(forServerID: server.id) }
        for _ in 0..<1000 where manager.isSyncingCollections[server.id] != true { await Task.yield() }
        useServer(inProfile: otherProfileID)
        await abandoned.value

        XCTAssertEqual(manager.isSyncingCollections[server.id], false)
    }

    /// The first due check syncs, so the abandoned sync left neither its flag
    /// nor a date. That sync ends in its own profile and leaves a date, so the
    /// second check doesn't.
    private func assertDueCollectionSyncRunsOnce() async throws {
        let manager = PlexSessionManager.shared
        XCTAssertEqual(requestedPaths, ["/library/sections"], "The abandoned sync should have given up")
        for _ in 0..<2 {
            manager.syncDueCollections(runsInTests: true)
            await Task.yield()
            for _ in 0..<100 where manager.isSyncingCollections[server.id] == true {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTAssertEqual(requestedPaths.filter { $0 == "/library/sections" }.count, 2)
        }
    }

    private func useServer(inProfile profileID: String) {
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        PlexServerStore.shared.reload()
        PlexCollectionStore.shared.reload()
        PlexServerStore.shared.upsert(server)
        PlexCollectionStore.shared.add(
            PlexCollection(
                ratingKey: "c1", key: nil, title: "Collection", summary: nil, thumb: nil, art: nil,
                childCount: 1, addedAt: 1, updatedAt: 1, smart: false, subtype: "movie",
                libraryID: "1", libraryName: "Movies"
            ),
            serverID: server.id
        )
        PlexSessionManager.shared.setClientForTesting(
            PlexClient(baseURL: baseURL, token: "token", session: session), forServerID: server.id
        )
        PlexSessionManager.shared.setConnectionStateForTesting(.connected(libraries: []), forServerID: server.id)
    }
}
