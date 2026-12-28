import SwiftUI
import XCTest
@testable import NuvioTV

/// Plays a torrent source from a hosted Details screen, with the add-on and Real-Debrid stubbed.
@MainActor
final class DebridFailureMessageTests: XCTestCase {
    private let profileID = "debrid-failure-\(UUID().uuidString)"
    private var previousProfile: (id: String?, isPrimary: Bool) = (nil, false)
    private var store: UserDefaults { ProfileSettings.store(for: profileID) }

    override func setUp() {
        super.setUp()
        previousProfile = (ProfileSettings.activeProfileID, ProfileSettings.isPrimaryProfileStore(ProfileSettings.current))
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        store.set(false, forKey: SettingsKey.backgroundStreamPreFetch)
        store.set(DebridProviderKind.realDebrid.rawValue, forKey: SettingsKey.debridProvider)
        store.set("key", forKey: SettingsKey.realDebridAccessToken)
        URLProtocol.registerClass(DebridStub.self)
    }

    override func tearDown() {
        URLProtocol.unregisterClass(DebridStub.self)
        DebridStub.answers = [:]
        ProfileSettings.clearActiveProfile()
        if let id = previousProfile.id { ProfileSettings.setActiveProfile(id, isPrimary: previousProfile.isPrimary) }
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        let account = "\(profileID):\(SettingsKey.realDebridAccessToken)"
        _ = SystemProviderCredentialKeychain.shared.delete(service: ProviderCredentialStore.service, account: account)
        super.tearDown()
    }

    func testThePickerSaysTheDebridServiceIsRateLimited() async throws {
        // The second refusal comes while the picker that showed the first one is still closing.
        let outcomes = try await playTorrent(times: 2)
        XCTAssertEqual(outcomes, Array(repeating: "Your debrid service asks for a pause. Try again in a few minutes.", count: 2))
    }

    func testThePickerNamesTheMissingKey() async throws {
        store.removeObject(forKey: SettingsKey.realDebridAccessToken)
        store.set(true, forKey: SettingsKey.p2pEnabled)
        store.set(true, forKey: SettingsKey.p2pConsentAccepted)
        let outcomes = try await playTorrent(hash: String(repeating: "0", count: 40)) // The torrent engine refuses it at once.
        XCTAssertEqual(outcomes, ["Add a Debrid API key in Settings."])
    }

    func testASourceThatResolvesPlays() async throws {
        DebridStub.answers["addMagnet"] = #"{"id":"T"}"#
        DebridStub.answers["T"] = #"{"status":"downloaded","files":[{"id":1,"path":"/Movie.mkv"}],"links":["l"]}"#
        DebridStub.answers["link"] = #"{"download":"https://debrid.example/Movie.mkv"}"#
        let outcomes = try await playTorrent()
        XCTAssertEqual(outcomes, ["https://debrid.example/Movie.mkv"])
    }

    func testOnlyAChosenServiceWithoutAKeyIsMissingOne() {
        store.removeObject(forKey: SettingsKey.realDebridAccessToken) // Before any read: a read moves the key to the Keychain.
        XCTAssertEqual(DebridResolver(store: store).missingKeyMessage, "Add a Debrid API key in Settings.")
        store.set(false, forKey: SettingsKey.debridEnabled)
        XCTAssertNil(DebridResolver(store: store).missingKeyMessage)
        store.set(true, forKey: SettingsKey.debridEnabled)
        store.set("key", forKey: SettingsKey.realDebridAccessToken)
        XCTAssertNil(DebridResolver(store: store).missingKeyMessage)
    }

    func testTheStubLeavesTheRequestsOfOtherTestsAlone() throws {
        let other = try XCTUnwrap(URL(string: "https://addon.example/manifest.json"))
        XCTAssertFalse(DebridStub.canInit(with: URLRequest(url: other)))
    }

    /// Returns the link played or the message shown, each time.
    private func playTorrent(hash: String = String(repeating: "a", count: 40), times: UInt = 1) async throws -> [String?] {
        let addon = URL(string: "https://\(profileID.lowercased()).debrid.test/manifest.json")!
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences([.init(url: addon.absoluteString, enabled: true)], in: store)
        let manifest = Data(#"{"id":"test.debrid","types":["movie"],"resources":["stream"]}"#.utf8)
        await StreamsRepository.storeManifest(try JSONDecoder().decode(StreamAddonManifest.self, from: manifest), for: addon)
        DebridStub.answers["streams"] = #"{"streams":[{"name":"Torrent","infoHash":"\#(hash)"}]}"#
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        window.rootViewController = host
        window.makeKeyAndVisible()
        var outcomes: [String?] = []
        for request in 1...times {
            var outcome: String?
            host.rootView = AnyView(DetailsScreen(
                id: "tt0000062", type: "movie", repository: MockCatalogRepository(), initialPlaybackRequestID: request,
                initialPlaybackPicksSource: true,
                onPlayClick: { url, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _ in outcome = url }, onBack: {}
            ).defaultAppStorage(store))
            for _ in 0..<100 where outcome == nil {
                try await Task.sleep(for: .milliseconds(100))
                let alert = host.presentedViewController?.presentedViewController as? UIAlertController
                guard let alert, !alert.isBeingPresented, !alert.isBeingDismissed else { continue }
                outcome = alert.message
                if request < times { alert.dismiss(animated: false) }
            }
            outcomes.append(outcome)
        }
        // UIKit throws when the window goes while an alert still holds focus.
        if host.presentedViewController != nil {
            await withCheckedContinuation { done in host.dismiss(animated: false) { done.resume() } }
        }
        previousKeyWindow?.makeKey()
        window.isHidden = true
        return outcomes
    }
}

private final class DebridStub: URLProtocol {
    /// Bodies by the last part of the path ("streams" for the add-on); anything else is rate limited.
    static var answers: [String: String] = [:]
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "api.real-debrid.com" || request.url?.host?.hasSuffix(".debrid.test") == true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let body = Self.answers[url.host?.hasSuffix(".debrid.test") == true ? "streams" : url.lastPathComponent]
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 429 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
