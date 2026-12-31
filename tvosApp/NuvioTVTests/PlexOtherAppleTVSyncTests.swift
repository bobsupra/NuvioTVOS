import XCTest
@testable import NuvioTV

/// Two Apple TVs on one profile: the account carries each Plex server between them with what the
/// other one has synced, which must not pass for what this one has.
@MainActor
final class PlexOtherAppleTVSyncTests: XCTestCase {
    private let profileID = "plex-other-tv-\(UUID().uuidString)"
    private let serverID = "plex-other-tv-server-\(UUID().uuidString)"
    private var profileContext: ProfileTestContextSnapshot!

    override func setUp() async throws {
        profileContext = ProfileTestContextSnapshot()
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        PlexServerStore.shared.reload()
        PlexStub.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexStub.self]
        let client = PlexClient(
            baseURL: URL(string: "http://192.168.1.10:32400")!, token: "token",
            session: URLSession(configuration: configuration)
        )
        let server = PlexServerConfig(id: serverID, displayName: "Plex", selectedLibraryIDs: ["1"])
        PlexServerStore.shared.upsert(server)
        PlexSessionManager.shared.setClientForTesting(client, forServerID: serverID)
        PlexSessionManager.shared.setConnectionStateForTesting(
            .connected(libraries: [PlexLibrary(id: "1", name: "Movies", type: "movie")]), forServerID: serverID
        )
        try await sync()
        XCTAssertEqual(indexed, ["Old"])
    }

    override func tearDown() async throws {
        await deliverReload()
        PlexSessionManager.shared.disconnect(PlexServerConfig(id: serverID, displayName: "Plex"))
        PlexLibraryIndex.shared.removeAll(forServerID: serverID)
        PlexLibraryIndex.waitForPendingWrites()
        // The removal writes both, even empty.
        for key in ["plexLibraryIndex.v2|\(profileID)|servers", "plexWatchStates.\(profileID)"] {
            LargePayloadStore.remove(key: key, directory: "plexLibraryIndex")
        }
        profileContext.restore()
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        PlexServerStore.shared.reload()
    }

    func testAFilmTheOtherAppleTVSyncedFirstIsIndexedHereToo() async throws {
        PlexStub.addFilm("New")
        try await pullFromAccount { $0.libraryChangeMarkers = ["1": "2-2"] }
        try await sync()
        XCTAssertEqual(indexed, ["New", "Old"])
    }

    /// Nothing saves the server here between the pull and the next launch.
    func testAFilmTheOtherAppleTVSyncedFirstIsIndexedAfterARelaunch() async throws {
        PlexStub.addFilm("New")
        try await pullFromAccount { $0.libraryChangeMarkers = ["1": "2-2"] }
        PlexServerStore.shared.reload()
        try await sync()
        XCTAssertEqual(indexed, ["New", "Old"])
    }

    func testALibraryTooLargeForTheOtherAppleTVStaysIndexedHere() async throws {
        try await pullFromAccount {
            $0.libraryChangeMarkers = nil
            $0.oversizedLibraries = ["1": 30_000]
        }
        try await sync()
        XCTAssertEqual(indexed, ["Old"])
    }

    func testWatchStateIsAskedSinceThisAppleTVsLastRead() async throws {
        let readHere = try XCTUnwrap(PlexServerStore.shared.server(id: serverID)?.watchStateReadAt)
        try await pullFromAccount { $0.watchStateReadAt = readHere + 3_600 }
        await PlexSessionManager.shared.refreshWatchStates(forServerID: serverID)
        // The app asks for one more minute, in case the clocks differ.
        XCTAssertEqual(PlexStub.watchStateReads, [String(readHere - 60)])
    }

    private var indexed: [String] {
        PlexLibraryIndex.shared.titles(forServerID: serverID).map(\.name).sorted()
    }

    /// The other Apple TV saved its server list in the account, and this one pulls it.
    private func pullFromAccount(_ change: (inout PlexServerConfig) -> Void) async throws {
        var server = try XCTUnwrap(PlexServerStore.shared.server(id: serverID))
        XCTAssertEqual(server.libraryChangeMarkers, ["1": "1-1"])
        change(&server)
        let data = try JSONEncoder().encode([server])
        NuvioAPIClient().importSettings(
            [SettingsKey.plexServers: ["type": "data", "value": data.base64EncodedString()]], localProfileId: profileID
        )
        await deliverReload()
    }

    /// The main queue runs in order: what the pull sent to the main actor has run after this.
    private func deliverReload() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    /// As the automatic sync does: the server as the store holds it, not forced.
    private func sync() async throws {
        let manager = PlexSessionManager.shared
        manager.sync(try XCTUnwrap(PlexServerStore.shared.server(id: serverID)))
        for _ in 0..<3_000 {
            guard case .syncing = manager.syncState(for: serverID) else { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard case .done = manager.syncState(for: serverID) else {
            return XCTFail("The sync ended as \(manager.syncState(for: serverID))")
        }
    }
}

/// A Plex server with one library of films, whose change marker follows the number of films.
private final class PlexStub: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var films: [String] = []
    nonisolated(unsafe) private static var reads: [String] = []

    static var watchStateReads: [String] { lock.withLock { reads } }
    static func reset() { lock.withLock { (films, reads) = (["Old"], []) } }
    static func addFilm(_ title: String) { lock.withLock { films.append(title) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let container = Self.lock.withLock { () -> [String: Any] in
            switch url.path {
            case "/library/sections":
                return ["Directory": [["key": "1", "title": "Movies", "type": "movie",
                                       "contentChangedAt": Self.films.count, "updatedAt": Self.films.count]]]
            case "/library/sections/1/all":
                if let since = query.first(where: { $0.name == "lastViewedAt>" })?.value {
                    Self.reads.append(since)
                    return [:]
                }
                return ["Metadata": Self.films.enumerated().map(Self.film), "totalSize": Self.films.count]
            default:
                return [:]
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: ["MediaContainer": container]))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func film(_ index: Int, _ title: String) -> [String: Any] {
        let part: [String: Any] = ["key": "/library/parts/\(index)/1/file.mkv", "size": 1, "container": "mkv",
                                   "file": "/films/\(title).1080p.mkv"]
        let media: [String: Any] = ["container": "mkv", "videoResolution": "1080", "videoCodec": "hevc", "Part": [part]]
        return ["ratingKey": "\(index + 1)", "type": "movie", "title": title, "year": 2000 + index, "Media": [media]]
    }
}
