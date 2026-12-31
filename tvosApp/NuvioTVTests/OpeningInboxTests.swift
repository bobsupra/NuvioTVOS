import XCTest
@testable import NuvioTV

/// Sharing openings without an account.
final class OpeningInboxTests: XCTestCase {
    private let site = URL(string: "https://inbox.test")!
    private let profile = "opening-inbox-tests"
    private var savedInboxKeychain: ProviderCredentialKeychain!
    private var savedGitHubKeychain: ProviderCredentialKeychain!

    override func setUp() {
        savedInboxKeychain = OpeningInbox.keychain
        savedGitHubKeychain = OpeningGitHub.keychain
        OpeningInbox.keychain = InMemoryProviderCredentialKeychain()
        OpeningGitHub.keychain = InMemoryProviderCredentialKeychain()
        forget()
    }

    override func tearDown() {
        forget()
        OpeningInbox.keychain = savedInboxKeychain
        OpeningGitHub.keychain = savedGitHubKeychain
    }

    private func forget() {
        OpeningInbox.stop(for: profile)
        OpeningGitHub.signOut(profile)
    }

    private actor Server {
        private(set) var requests: [URLRequest] = []
        let status: Int?
        init(_ status: Int?) { self.status = status }

        func answer(_ request: URLRequest) throws -> (Data, Int) {
            requests.append(request)
            guard let status else { throw URLError(.notConnectedToInternet) }
            return (Data("{}".utf8), status)
        }
    }

    private func send(_ data: Data, answer: Int?) async -> (OpeningShare.Answer, [URLRequest]) {
        let server = Server(answer)
        let told = await OpeningInbox(site: site, fetch: { try await server.answer($0) }).send(data, from: "one")
        return (told, await server.requests)
    }

    func testAFindingGoesOutAsItIs() async throws {
        let (answer, requests) = await send(Data(#"{"format":1}"#.utf8), answer: 202)
        XCTAssertEqual(answer, .accepted)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://inbox.test/v1/contributions")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.httpBody, Data(#"{"format":1}"#.utf8))
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Nuvio-Sender"), "one")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testOnlyWhatIsNoFindingIsThrownAway() async {
        for (status, expected) in [(400, .refused), (413, .refused), (429, .notNow), (503, .notNow), (404, .notNow), (nil, .notNow)] as [(Int?, OpeningShare.Answer)] {
            let (answer, _) = await send(Data("{}".utf8), answer: status)
            XCTAssertEqual(answer, expected, "\(status ?? 0)")
        }
        let (tooLong, requests) = await send(Data(repeating: 65, count: OpeningInbox.maxCharacters + 1), answer: 202)
        XCTAssertEqual(tooLong, .refused)
        XCTAssertTrue(requests.isEmpty)
    }

    func testTheNumberStaysUntilSharingIsTurnedOff() throws {
        XCTAssertNil(OpeningInbox.sender(of: profile))
        OpeningInbox.start(for: profile)
        let first = try XCTUnwrap(OpeningInbox.sender(of: profile))
        XCTAssertNotNil(first.range(of: "^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$", options: .regularExpression))
        OpeningInbox.start(for: profile)
        XCTAssertEqual(OpeningInbox.sender(of: profile), first)
        OpeningInbox.stop(for: profile)
        OpeningInbox.start(for: profile)
        XCTAssertNotEqual(OpeningInbox.sender(of: profile), first)
    }

    /// Until the viewer has seen what is sent, nothing is.
    func testItIsAskedOnce() throws {
        let settings = try XCTUnwrap(UserDefaults(suiteName: profile))
        settings.removePersistentDomain(forName: profile)
        defer { settings.removePersistentDomain(forName: profile) }
        let asks = { OpeningShare.shouldAsk(profile: self.profile, settings: settings, site: $0) }
        XCTAssertFalse(OpeningShare.isEnabled(in: settings))
        XCTAssertTrue(asks(site))
        XCTAssertFalse(asks(nil), "nowhere to send it")
        settings.set(false, forKey: SettingsKey.openingBySound)
        XCTAssertTrue(asks(site), "movies' credits are found all the same")
        settings.set(false, forKey: SettingsKey.creditsByPicture)
        XCTAssertFalse(asks(site))
        settings.set(true, forKey: SettingsKey.openingBySound)
        settings.set(true, forKey: SettingsKey.askedToShareOpenings)
        XCTAssertFalse(asks(site))
        XCTAssertFalse(SettingsKey.all.contains(SettingsKey.askedToShareOpenings), "each Apple TV asks on its own")
        XCTAssertFalse(SettingsKey.all.contains(SettingsKey.askedToShareOpeningsOnUpdate), "each Apple TV asks on its own")

        settings.removeObject(forKey: SettingsKey.askedToShareOpenings)
        settings.removeObject(forKey: SettingsKey.askedToShareOpeningsOnUpdate)
        XCTAssertTrue(OpeningShare.shouldAskOnUpdate(profile: profile, settings: settings, site: site))
        settings.set(true, forKey: SettingsKey.askedToShareOpeningsOnUpdate)
        XCTAssertFalse(OpeningShare.shouldAskOnUpdate(profile: profile, settings: settings, site: site))
        XCTAssertTrue(asks(site), "dismissing the update prompt leaves the post-episode prompt armed")
    }

    /// The Keychain keeps a login of an app that was deleted.
    func testALoginLeftFromBeforeIsAskedAboutAndNotUsedWithoutAnAccount() throws {
        let settings = ProfileSettings.store(for: profile)
        defer { [SettingsKey.shareOpenings, SettingsKey.askedToShareOpenings].forEach(settings.removeObject) }
        settings.removeObject(forKey: SettingsKey.askedToShareOpenings)
        settings.set(false, forKey: SettingsKey.shareOpenings)
        OpeningGitHub.Store.keychain.write(.init(userName: "viewer", token: "none", refreshToken: nil, expiresAt: nil), profile)
        XCTAssertEqual(OpeningShare.way(of: profile), .gitHub(userName: "viewer"))
        XCTAssertFalse(OpeningShare.isSharing(profile, settings: settings))
        XCTAssertTrue(OpeningShare.shouldAsk(profile: profile, settings: settings, site: site))
        OpeningShare.start(for: profile, anonymously: true)
        XCTAssertNotNil(OpeningInbox.sender(of: profile))
        XCTAssertNil(OpeningGitHub.login(for: profile))
        XCTAssertEqual(OpeningShare.way(of: profile, site: site), .anonymous)
        XCTAssertTrue(OpeningShare.isEnabled(in: settings))
        XCTAssertFalse(OpeningShare.shouldAsk(profile: profile, settings: settings, site: site))
        OpeningShare.stop(for: profile)
        XCTAssertNil(OpeningInbox.sender(of: profile))
        XCTAssertFalse(OpeningShare.isEnabled(in: settings))
    }

    /// On unless turned off, but not before the window about it was closed.
    func testSharingIsOnOnceTheWindowWasSeen() {
        let settings = ProfileSettings.store(for: profile), keys = [SettingsKey.shareOpenings, SettingsKey.askedToShareOpenings]
        keys.forEach(settings.removeObject)
        defer {
            OpeningShare.stop(for: profile)
            keys.forEach(settings.removeObject)
        }
        XCTAssertTrue(OpeningShare.isUndecided(settings))
        XCTAssertFalse(OpeningShare.isSharing(profile, settings: settings, site: site), "nobody saw it yet")
        OpeningShare.windowClosed(for: profile, site: nil)
        XCTAssertFalse(OpeningShare.isSharing(profile, settings: settings, site: site), "nowhere to send it")
        OpeningShare.windowClosed(for: profile, site: site)
        XCTAssertTrue(OpeningShare.isSharing(profile, settings: settings, site: site))
        XCTAssertEqual(OpeningShare.way(of: profile, site: site), .anonymous)
        XCTAssertFalse(OpeningShare.shouldAsk(profile: profile, settings: settings, site: site))

        OpeningShare.stop(for: profile)
        OpeningShare.windowClosed(for: profile, site: site)
        XCTAssertFalse(OpeningShare.isSharing(profile, settings: settings, site: site), "turned off stays off")
        settings.removeObject(forKey: SettingsKey.askedToShareOpenings)
        OpeningShare.windowClosed(for: profile, site: site)
        XCTAssertFalse(OpeningShare.isSharing(profile, settings: settings, site: site), "turned off on another Apple TV")

        settings.removeObject(forKey: SettingsKey.shareOpenings)
        XCTAssertFalse(OpeningShare.isUndecided(settings), "who closed the older window without an answer was told that nothing is sent")
    }

    // MARK: Two kinds of times

    private func intro(_ start: Double, _ provider: String) -> SkipInterval {
        SkipInterval(startTime: start, endTime: start + 90, type: "intro", provider: provider)
    }

    func testAnAccountIsBelievedMoreAndTheSoundMoreThanBoth() {
        let order = ["introdb", OpeningSound.anonymousProvider, OpeningSound.sharedProvider, OpeningSound.provider, "chapters"].enumerated().map {
            intro(Double(100 + 200 * $0.offset), $0.element)
        }
        for (less, more) in zip(order, order.dropFirst()) {
            XCTAssertEqual(OpeningSound.merged(sound: [more], others: [less]), [more])
            XCTAssertEqual(OpeningSound.merged(sound: [less], others: [more]), [more])
        }
        // The button is there at once, and the song is still looked for.
        XCTAssertTrue(OpeningSound.isDoubtful(intro(100, OpeningSound.anonymousProvider)))
        XCTAssertFalse(OpeningSound.isDoubtful(intro(100, OpeningSound.sharedProvider)))
        XCTAssertFalse(OpeningSound.isSure(intro(100, OpeningSound.sharedProvider)))
        XCTAssertTrue(OpeningSound.isSure(intro(100, OpeningSound.keptProvider)))
        XCTAssertNil(OpeningContribution.times(intro(100, OpeningSound.anonymousProvider), duration: 1440), "it isn't passed on as an own finding")
    }

    func testBothKindsAreReadFromTheirOwnFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let of = { (start: Double) in
            SharedOpenings(files: [.init(season: 1, episode: 2, size: 1000, duration: 1440, opening: .init(start: start, end: start + 90))])
        }
        let files = ["/data/shared/tt1.json": try JSONEncoder().encode(of(60)), "/data/anonymous/tt1.json": try JSONEncoder().encode(of(300))]
        let database = OpeningDatabase(site: site, folder: folder, fetch: { files[$0.path] })
        for _ in 0..<2 {
            let accounts = await database.shared("tt1"), anonymous = await database.shared("tt1", by: .anonymous)
            XCTAssertEqual(accounts, of(60))
            XCTAssertEqual(anonymous, of(300))
        }
    }

    func testOpeningsOfAccountsGoFirst() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let song = { (episode: Int) in
            HeardEpisode(episode: episode, pieces: [.init(start: 58, duration: 100, signature: Data([1]))], opening: HeardOpening(start: 60, end: 150))
        }
        let of = { (season: Int, episode: Int) in SharedOpenings(openings: [.init(season: season, sound: song(episode))]) }
        let files = ["/data/shared/tt1.json": try JSONEncoder().encode(of(1, 1)), "/data/anonymous/tt1.json": try JSONEncoder().encode(SharedOpenings(openings: of(1, 7).openings + of(2, 8).openings))]
        let database = OpeningDatabase(site: site, folder: folder, fetch: { files[$0.path] })
        let first = await database.sounds("tt1", season: 1), second = await database.sounds("tt1", season: 2), third = await database.sounds("tt1", season: 3)
        XCTAssertEqual(first.map(\.episode), [1])
        XCTAssertEqual(second.map(\.episode), [8])
        XCTAssertTrue(third.isEmpty)
    }

    /// Without an account nothing is said again, and an account's time can't be called wrong.
    func testNeitherKindCorrectsTheOther() {
        func known(opening: Double?, ending: Double? = nil) -> SharedOpenings {
            SharedOpenings(files: [.init(
                season: 1, episode: 2, size: 1000, duration: 1440, opening: opening.map { .init(start: $0, end: $0 + 90) }, ending: ending.map { .init(start: $0, end: $0 + 90) }
            )])
        }
        var one = OpeningContribution(app: "3.7", show: "tt1", season: 1, episode: 2, ids: [:], title: "A", size: 1000, duration: 1440)
        one.opening = .init(start: 60, end: 150, source: "sound")
        XCTAssertNil(one.adding(to: nil, others: known(opening: 60)))
        XCTAssertNil(one.adding(to: known(opening: 60), others: nil))
        XCTAssertNotNil(one.adding(to: known(opening: 200), others: known(opening: 300)))
        one.opening = nil
        one.wrong = ["opening"]
        XCTAssertNil(one.adding(to: nil, others: known(opening: 60)))
        XCTAssertEqual(one.adding(to: known(opening: 60), others: nil)?.wrong, ["opening"])
        XCTAssertEqual(one.adding(to: known(opening: 60), others: known(opening: 60))?.wrong, ["opening"])
    }
}
