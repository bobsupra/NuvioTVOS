import XCTest
@testable import NuvioTV

/// Every account pull saves the badge rules it finds. Saving the rules already stored still
/// announced a change: an open source list built its cards again, and Nuvio Sync marked the
/// settings to be pushed back.
final class StreamBadgeRulesAnnouncementTests: XCTestCase {
    private var profileID = ""
    private var announced = 0
    private var observers: [NSObjectProtocol] = []

    override func setUp() async throws {
        profileID = "badge-announcement-\(UUID().uuidString)"
        await mainQueueDrained()
        // The announcements Nuvio Sync answers by marking the settings to be pushed.
        observers = [
            StreamBadgeSettingsStore.changedNotification,
            ProfileSettings.settingsChangedNotification,
            ContinueWatchingDismissStore.changedNotification
        ].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.announced += 1
            }
        }
    }

    override func tearDown() async throws {
        observers.forEach(NotificationCenter.default.removeObserver)
        StreamBadgeSettingsStore.removeRules(for: profileID)
        ProfileSettings.store(for: profileID)
            .removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        SettingsPullStub.features = [:]
        await mainQueueDrained()
    }

    func testOnlyAChangeOfTheRulesIsAnnounced() async {
        // The second text says the same as the first; the last one is not rules at all.
        let saves: [(raw: String?, announcements: Int)] = [
            (nil, 0), (rules("4K"), 1), (rules("4K") + "\n", 0), (rules("HDR"), 1),
            (nil, 1), (nil, 0), ("not rules", 1), ("not rules", 0)
        ]
        for (index, save) in saves.enumerated() {
            StreamBadgeSettingsStore.saveRawRulesJSON(save.raw, for: profileID)
            await assertAnnounced(save.announcements, "save \(index)")
            let stored = StreamBadgeSettingsStore.rawRulesJSON(for: profileID)
            XCTAssertEqual(stored == nil, save.raw == nil, "save \(index)")
            if index == 3 { XCTAssertTrue(stored?.contains("HDR") == true) }
        }
    }

    func testTheSamePullLeavesNoSettingToPush() async throws {
        let rules = ["type": "string", "value": rules("4K")]
        SettingsPullStub.features = ["stream_badge_settings": ["stream_badge_rules": rules]]
        try await pullSettings()
        await assertAnnounced(1, "first pull")
        let settings = ProfileSettingsSnapshot.capture(for: profileID)

        try await pullSettings()
        await assertAnnounced(0, "same pull")
        XCTAssertTrue(ProfileSettingsSnapshot.areEqual(settings, ProfileSettingsSnapshot.capture(for: profileID)))

        // Another Apple TV writes a badge setting in both features; the rules stay the same.
        let shown: [String: Any] = ["type": "boolean", "value": true]
        SettingsPullStub.features = [
            "tvos_settings": [SettingsKey.showAddonLogo: shown],
            "stream_badge_settings": ["stream_badge_rules": rules, "show_addon_logo": shown]
        ]
        try await pullSettings()
        await assertAnnounced(1, "changed setting")
    }

    /// The system may clear the badge images, and saving the rules is what asks for them again.
    func testAMissingImageIsAskedForWhenTheSameRulesAreSaved() async {
        let missing = rules("4K", image: "https://\(BadgeImageStub.host)/\(profileID).png")
        // Put where rules used to be kept: stored without a save, so nothing asked for the image yet.
        ProfileSettings.store(for: profileID).set(missing, forKey: SettingsKey.streamBadgeRules)
        let asked = expectation(description: "image asked for")
        BadgeImageStub.asked = asked
        URLProtocol.registerClass(BadgeImageStub.self)
        defer { URLProtocol.unregisterClass(BadgeImageStub.self) }

        StreamBadgeSettingsStore.saveRawRulesJSON(missing, for: profileID)
        await assertAnnounced(0, "same rules")
        await fulfillment(of: [asked], timeout: 30)
    }

    private func rules(_ name: String, image: String = "") -> String {
        #"{"imports":[{"sourceUrl":"https://badges.invalid/pack.json","groups":[],"isActive":true,"#
            + #""filters":[{"name":"\#(name)","pattern":"\#(name)","imageURL":"\#(image)"}]}]}"#
    }

    private func pullSettings() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SettingsPullStub.self]
        let applied = try await NuvioAPIClient(session: URLSession(configuration: configuration)).pullProfileSettings(
            session: AuthSession(accessToken: "token", refreshToken: "unused", userId: "account", email: nil, expiresAt: nil),
            remoteProfileId: 1,
            localProfileId: profileID
        )
        XCTAssertTrue(applied)
    }

    /// Announcements since the last call.
    private func assertAnnounced(_ count: Int, _ message: String, line: UInt = #line) async {
        await mainQueueDrained()
        XCTAssertEqual(announced, count, message, line: line)
        announced = 0
    }

    private func mainQueueDrained() async {
        await withCheckedContinuation { done in
            DispatchQueue.main.async { done.resume() }
        }
    }
}

private final class SettingsPullStub: URLProtocol {
    static var features: [String: Any] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = try! JSONSerialization.data(withJSONObject: [["settings_json": ["features": Self.features]]])
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Stands in for the server of a badge image, and has no image to give.
private final class BadgeImageStub: URLProtocol {
    static let host = "badge-images.invalid"
    static var asked: XCTestExpectation?

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.asked?.fulfill()
        client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
    }
}
