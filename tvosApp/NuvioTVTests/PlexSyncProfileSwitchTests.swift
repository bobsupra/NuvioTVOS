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
        if let previousProfileID {
            ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousProfileIsPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        for profileID in [syncProfileID, otherProfileID] {
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        }
        super.tearDown()
    }

    func testASyncAbandonedByAProfileSwitchStopsShowingAsSyncing() async throws {
        var requestedPaths: [String] = []
        PlexSyncProfileSwitchMockURLProtocol.requestHandler = { request in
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

        XCTAssertEqual(requestedPaths, ["/library/sections"], "The sync should have run before giving up")
        XCTAssertEqual(manager.syncState(for: server.id), .idle)
    }
}
