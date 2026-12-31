import XCTest
@testable import NuvioTV

/// What a profile watched goes to its own anime lists, even when another profile is opened while
/// the title is still being looked up.
@MainActor
final class AnimeListProfileSwitchTests: XCTestCase {
    private let a = "anime-a-\(UUID().uuidString)", b = "anime-b-\(UUID().uuidString)"
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("anime-\(UUID().uuidString)")
    private let film = NuvioMeta(id: "tt99999901", name: "Film", type: "movie")
    private var restore: () -> Void = {}

    override func setUp() {
        super.setUp()
        let profile = ProfileSettings.activeProfileID, isPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let (client, aniList, mal, kitsu) = (AniListClient.shared, AniListAccount.storage, MALKeychain.storage, KitsuKeychain.storage)
        restore = {
            (AniListClient.shared, AniListAccount.storage, MALKeychain.storage, KitsuKeychain.storage) = (client, aniList, mal, kitsu)
            if let profile { ProfileSettings.setActiveProfile(profile, isPrimary: isPrimary) } else { ProfileSettings.clearActiveProfile() }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ListServicesStub.self]
        AniListClient.shared = AniListClient(session: URLSession(configuration: configuration), cache: AniListDiskCache(directory: folder))
        URLProtocol.registerClass(ListServicesStub.self)
        ListServicesStub.start()
        AniListAccount.storage = AniListMemoryTokenStorage()
        MALKeychain.storage = MALMemoryLoginStorage()
        KitsuKeychain.storage = KitsuMemoryLoginStorage()
        AniListAccount.clearStates()
        for id in [b, a] {
            ProfileSettings.setActiveProfile(id, isPrimary: false)
            for key in [SettingsKey.aniListEnabled, SettingsKey.malEnabled, SettingsKey.kitsuEnabled] { ProfileSettings.current.set(true, forKey: key) }
        }
    }

    override func tearDown() {
        restore()
        AniListAccount.clearStates()
        URLProtocol.unregisterClass(ListServicesStub.self)
        for id in [a, b] { UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(id)") }
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func logIn(aniList: Bool = false, mal: Bool = false) {
        for (id, name) in [(a, "A"), (b, "B")] {
            if aniList { AniListAccount.storage.save(.init(token: name, viewerID: 1, viewerName: name, savedAt: Date()), for: id) }
            if mal { MALKeychain.save(.init(accessToken: name, refreshToken: name, expiresAt: .distantFuture, userName: name, clientID: "c"), for: id) }
        }
    }

    /// Opens B while the first request, the title's lookup, waits for its answer.
    private func switchDuringTheFirstRequest() {
        ListServicesStub.duringFirstRequest = { [b] in
            DispatchQueue.main.sync { ProfileSettings.setActiveProfile(b, isPrimary: false) }
        }
    }

    private func wait(line: UInt = #line, until isDone: () -> Bool) async throws {
        for _ in 0..<500 where !isDone() { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(isDone(), "Asked only: \(ListServicesStub.asked)", line: line)
    }

    func testAniListWriteKeepsTheProfileThatWatched() async throws {
        logIn(aniList: true)
        switchDuringTheFirstRequest()
        AniListScrobbler.recordPlayback(meta: film, video: nil, season: nil, episode: nil)
        try await wait { !ListServicesStub.writes.isEmpty }
        XCTAssertEqual(ListServicesStub.writes, ["A POST graphql.anilist.co"])
        XCTAssertEqual(ProfileSettings.activeProfileID, b)
    }

    func testMALWriteKeepsTheProfileThatWatched() async throws {
        logIn(mal: true)
        switchDuringTheFirstRequest()
        AniListScrobbler.recordPlayback(meta: film, video: nil, season: nil, episode: nil)
        try await wait { !ListServicesStub.writes.isEmpty }
        XCTAssertEqual(ListServicesStub.writes, ["A PATCH api.myanimelist.net"])
        XCTAssertEqual(ProfileSettings.activeProfileID, b)
    }

    /// The first request here renews A's login, which must not become B's either.
    func testKitsuWriteAndRenewedLoginKeepTheProfileThatWatched() async throws {
        logIn(mal: true)
        for (id, name) in [(a, "A"), (b, "B")] {
            KitsuKeychain.save(.init(accessToken: name, refreshToken: name, expiresAt: Date().addingTimeInterval(3600), userID: name, userName: name), for: id)
        }
        switchDuringTheFirstRequest()
        AniListScrobbler.recordPlayback(meta: NuvioMeta(id: "kitsu:99999903", name: "Film", type: "movie"), video: nil, season: nil, episode: nil)
        try await wait { !ListServicesStub.writes.isEmpty }
        XCTAssertEqual(ListServicesStub.writes, ["A2 PATCH kitsu.app"])
        XCTAssertEqual(KitsuKeychain.login(for: a)?.accessToken, "A2")
        XCTAssertEqual(KitsuKeychain.login(for: b)?.accessToken, "B")
    }

    func testWithoutASwitchTheActiveProfileIsWritten() async throws {
        logIn(aniList: true, mal: true)
        AniListScrobbler.recordPlayback(meta: film, video: nil, season: nil, episode: nil)
        try await wait { ListServicesStub.writes.count == 2 }
        XCTAssertEqual(ListServicesStub.writes, ["A POST graphql.anilist.co", "A PATCH api.myanimelist.net"])
    }

    /// A is at episode 2 and B at 10: B marking episode 4 must not take its own list back to 4.
    func testAniListProgressOfOneProfileIsNotUsedForTheNext() async throws {
        logIn(aniList: true, mal: true)
        let video = { NuvioVideo(id: "anilist:99999904:\($0)", title: "Episode", season: 1, episode: $0) }
        let show = NuvioMeta(id: "anilist:99999904", name: "Show", type: "series")
        AniListScrobbler.markEpisode(meta: show, video: video(3), watched: true)
        // MyAnimeList comes after AniList is done.
        try await wait { ListServicesStub.writes.contains("A PATCH api.myanimelist.net") }
        ProfileSettings.setActiveProfile(b, isPrimary: false)
        AniListScrobbler.markEpisode(meta: show, video: video(4), watched: true)
        try await wait { ListServicesStub.writes.contains("B PATCH api.myanimelist.net") }
        XCTAssertEqual(ListServicesStub.writes.filter { $0.hasSuffix("anilist.co") }, ["A POST graphql.anilist.co"])
    }

    func testAniListAnswerAfterASwitchIsKeptForTheProfileThatAsked() async {
        logIn(aniList: true)
        switchDuringTheFirstRequest()
        await AniListAccount.refreshStates(ids: [99999904])
        XCTAssertFalse(AniListAccount.hasAsked(99999904))
        ProfileSettings.setActiveProfile(a, isPrimary: false)
        XCTAssertEqual(AniListAccount.entry(for: 99999904)?.progress, 2)
    }
}

private final class KitsuMemoryLoginStorage: KitsuLoginStorage {
    private var values: [String: KitsuAccount.Login] = [:]
    func login(for profileScope: String) -> KitsuAccount.Login? { values[profileScope] }
    func save(_ login: KitsuAccount.Login, for profileScope: String) { values[profileScope] = login }
    func remove(for profileScope: String) { values[profileScope] = nil }
}

/// arm, AniList, MyAnimeList and Kitsu; notes the login ("A", "B") each request carries.
private final class ListServicesStub: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [(text: String, isWrite: Bool)] = []
    nonisolated(unsafe) static var duringFirstRequest: (() -> Void)?

    static var asked: [String] { lock.withLock { log.map(\.text) } }
    static var writes: [String] { lock.withLock { log.filter(\.isWrite).map(\.text) } }
    static func start() {
        lock.withLock { log = [] }
        duringFirstRequest = nil
    }

    override class func canInit(with request: URLRequest) -> Bool {
        ["arm.haglund.dev", "graphql.anilist.co", "api.myanimelist.net", "kitsu.app", "raw.githubusercontent.com", "github.com"]
            .contains(request.url?.host ?? "")
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let host = url.host else { return }
        // The offline tables AniList's integration downloads: not served.
        let isTable = host.contains("github")
        let token = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "") ?? "-"
        let query = body()
        if !isTable {
            let isWrite = request.httpMethod == "PATCH" || query.contains("SaveMediaListEntry")
            Self.lock.withLock { Self.log.append(("\(token) \(request.httpMethod ?? "") \(host)", isWrite)) }
            let hold = Self.duringFirstRequest
            Self.duringFirstRequest = nil
            hold?()
        }
        let response = HTTPURLResponse(url: url, statusCode: isTable ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer(host: host, path: url.path, query: query, token: token).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func answer(host: String, path: String, query: String, token: String) -> String {
        switch host {
        case "arm.haglund.dev": return #"[{"anilist":99999901}]"#
        case "api.myanimelist.net": return #"{"num_episodes":1}"#
        case "kitsu.app":
            if path.hasSuffix("token") { return #"{"access_token":"A2","refresh_token":"A2","expires_in":9999999}"# }
            return #"{"data":[{"id":"7","type":"libraryEntries","attributes":{"status":"current","progress":0}}]}"#
        default:
            if query.contains("idMal") { return #"{"data":{"Media":{"idMal":99999902}}}"# }
            if query.contains("SaveMediaListEntry") {
                return #"{"data":{"SaveMediaListEntry":{"id":1,"mediaId":99999904,"status":"CURRENT","progress":3}}}"#
            }
            if query.contains("mediaList("), query.contains("99999904") {
                return #"{"data":{"Page":{"mediaList":[{"id":1,"mediaId":99999904,"status":"CURRENT","progress":\#(token == "A" ? 2 : 10)}]}}}"#
            }
            return #"{"data":{"Page":{"mediaList":[],"media":[{"id":99999901,"format":"MOVIE","episodes":1}]}}}"#
        }
    }

    private func body() -> String {
        guard let stream = request.httpBodyStream else { return String(decoding: request.httpBody ?? Data(), as: UTF8.self) }
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        return String(decoding: data, as: UTF8.self)
    }
}
