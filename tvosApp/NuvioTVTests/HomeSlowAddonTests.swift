import SwiftUI
import XCTest
@testable import NuvioTV

/// Home whose only add-on does not answer for its catalogs in time. In Default and Compact each
/// row that failed left the page, which ended up empty with no error, no Retry and nothing that
/// could take focus. The error comes then, and never costs a row that can still load.
final class HomeSlowAddonTests: XCTestCase {
    /// A catalog in `held` is answered once released, any other has one title, or fails with
    /// `failure` when there is one.
    private final class FixtureURLProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var catalogsByHost: [String: [String]] = [:]
        nonisolated(unsafe) static var held: Set<String> = []
        nonisolated(unsafe) static var failure: URLError.Code?
        private static let lock = NSLock()
        nonisolated(unsafe) private static var waiting: [String: FixtureURLProtocol] = [:]
        nonisolated(unsafe) private static var asked: [String] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        /// A manifest is held, asked and released under its host.
        override func startLoading() {
            let host = request.url!.host!, file = request.url!.deletingPathExtension().lastPathComponent
            let name = file == "manifest" ? host : file
            let isHeld = Self.lock.withLock {
                Self.asked.append(name)
                if Self.held.contains(name) { Self.waiting[name] = self }
                return Self.held.contains(name)
            }
            if !isHeld { finish(name, failure: name == host ? nil : Self.failure) }
        }

        static func release(_ name: String, failure: URLError.Code? = nil) {
            lock.withLock { waiting.removeValue(forKey: name) }?.finish(name, failure: failure)
        }
        static func isWaiting(_ name: String) -> Bool { lock.withLock { waiting[name] != nil } }
        static func timesAsked(_ name: String) -> Int { lock.withLock { asked.filter { $0 == name }.count } }
        static func clear() {
            held = []
            failure = nil
            lock.withLock { waiting = [:]; asked = [] }
        }

        private func finish(_ name: String, failure: URLError.Code?) {
            if let failure {
                client?.urlProtocol(self, didFailWithError: URLError(failure))
                return
            }
            var body = #"{"metas":[{"id":"\#(name)-1","type":"movie","name":"\#(name)"}]}"#
            if let catalogs = Self.catalogsByHost[name] {
                let list = catalogs.map { #"{"type":"movie","id":"\#($0)"}"# }.joined(separator: ",")
                body = #"{"id":"\#(name)","name":"Slow","types":["movie"],"catalogs":[\#(list)]}"#
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private var profileID = ""
    private var session: URLSession!

    override func setUp() async throws {
        try await super.setUp()
        profileID = "home-slow-addon-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        ProfileSettings.current.set(true, forKey: SettingsKey.cinemetaDisabled)
        FixtureURLProtocol.clear()
        install(["slow.invalid": ["one", "two"]])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureURLProtocol.self]
        session = URLSession(configuration: configuration)
        await StremioManifestDataCache.shared.setSessionForTesting(session)
        CinemetaCatalogRepository.setNetworkSessionForTesting(session)
    }

    override func tearDown() async throws {
        await StremioManifestDataCache.shared.setSessionForTesting(nil)
        CinemetaCatalogRepository.setNetworkSessionForTesting(nil)
        session.invalidateAndCancel()
        let settings = ProfileSettings.current
        TVHomeCatalogOrder.clearOrder()
        HomeCatalogPayloadStore.removeAll(in: settings, profileID: profileID)
        ProfileSettings.clearActiveProfile()
        settings.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        try await super.tearDown()
    }

    private func install(_ addons: KeyValuePairs<String, [String]>) {
        FixtureURLProtocol.catalogsByHost = Dictionary(uniqueKeysWithValues: addons.map { ($0.key, $0.value) })
        let urls = addons.map { "https://\($0.key)/manifest.json" }
        let settings = ProfileSettings.current
        settings.set("[" + urls.map { #"{"url":"\#($0)","enabled":true}"# }.joined(separator: ",") + "]",
                     forKey: SettingsKey.streamAddonManifestStates)
        settings.set(urls.joined(separator: "\n"), forKey: SettingsKey.streamAddonManifestURLs)
        settings.set(urls[0], forKey: SettingsKey.streamAddonManifestURL)
    }

    @MainActor
    private func load(_ store: TVHomeStore, grid: Bool = false) -> Task<Void, Never> {
        let key = TVHomeMainCatalogLoadKey(
            identity: TVHomeContentIdentity(profileId: profileID, catalogRevision: 0),
            catalogInputSignature: "", tmdbSettingsKey: "", isGridLayout: grid
        )
        return Task { await store.loadMainCatalog(for: key, forceReload: true, automaticallyRetry: true) }
    }

    @MainActor
    private func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0..<600 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done(), what)
    }

    @MainActor private func error(_ store: TVHomeStore, grid: Bool = false) -> String? {
        store.emptyHomeError(rows: store.sections, isGridLayout: grid)
    }
    private func titles(_ store: TVHomeStore) -> [String] { store.sections.flatMap(\.items).map(\.name) }

    /// Default and Compact: the error comes with the last row that fails, not over one on its way.
    @MainActor
    func testTheErrorComesOnceTheLastRowFailed() async throws {
        FixtureURLProtocol.held = ["one", "two"]
        let store = TVHomeStore()
        await load(store).value
        try await wait("the first row is not asked for") { FixtureURLProtocol.isWaiting("one") }
        FixtureURLProtocol.release("one", failure: .timedOut)
        try await wait("the second row is not asked for") { FixtureURLProtocol.isWaiting("two") }
        try await wait("the first row stays") { store.sections.count == 1 }
        XCTAssertNil(error(store))
        FixtureURLProtocol.release("two", failure: .timedOut)
        try await wait("no error") { self.error(store) != nil }

        FixtureURLProtocol.held = []
        let retry = load(store)
        try await wait("Retry brings no row") { self.titles(store) == ["one", "two"] }
        XCTAssertNil(error(store))
        await retry.value
    }

    /// TV App, Desktop and Poster Grid show nothing before the first titles: the error comes after
    /// the first row that used up its time. Retry keeps what is on its way, and a row replaces it.
    @MainActor
    func testTheGridShowsTheErrorUntilARowComes() async throws {
        FixtureURLProtocol.held = ["one", "two"]
        let store = TVHomeStore()
        let first = load(store, grid: true)
        try await wait("the first row is not asked for") { FixtureURLProtocol.isWaiting("one") }
        FixtureURLProtocol.release("one", failure: .timedOut)
        try await wait("no error") { self.error(store, grid: true) != nil }
        let retry = load(store, grid: true)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(FixtureURLProtocol.timesAsked("two"), 1)
        XCTAssertTrue(FixtureURLProtocol.isWaiting("two"), "Retry dropped the row on its way")
        FixtureURLProtocol.release("two")
        try await wait("no row") { self.titles(store) == ["two"] }
        XCTAssertNil(error(store, grid: true))
        store.reset()
        await first.value
        await retry.value
    }

    @MainActor
    func testASlowAddonBesideOneThatAnsweredIsNoError() async throws {
        install(["slow.invalid": ["one"], "fast.invalid": ["two"]])
        FixtureURLProtocol.held = ["one"]
        for grid in [false, true] {
            let store = TVHomeStore()
            let running = load(store, grid: grid)
            try await wait("no row, grid: \(grid)") { self.titles(store) == ["two"] && FixtureURLProtocol.isWaiting("one") }
            FixtureURLProtocol.release("one", failure: .timedOut)
            try await Task.sleep(for: .seconds(3))
            XCTAssertNil(error(store, grid: grid), "grid: \(grid)")
            store.reset()
            await running.value
        }
    }

    /// The rows failed at once, and another add-on's list of catalogs is still on its way.
    @MainActor
    func testTheErrorWaitsForAnAddonStillBeingRead() async throws {
        install(["slow.invalid": ["one"], "late.invalid": ["two"]])
        FixtureURLProtocol.failure = .badServerResponse
        FixtureURLProtocol.held = ["late.invalid"]
        let store = TVHomeStore()
        let running = load(store)
        try await wait("the row stays") { FixtureURLProtocol.timesAsked("one") == 1 && store.sections.isEmpty }
        XCTAssertNil(error(store))
        FixtureURLProtocol.release("late.invalid")
        await running.value
        try await wait("no error") { self.error(store) != nil }
    }

    /// The network comes back a second after Home asked for its first rows, as after a wake-up. The
    /// rows further down are still there, to be loaded when the viewer reaches them, whether
    /// Cinemeta's rows come with the second attempt or the add-on is alone.
    @MainActor
    func testRowsFurtherDownSurviveAShortCut() async throws {
        for cinemeta in [true, false] {
            FixtureURLProtocol.clear()
            install(["slow.invalid": (1...30).map { "row\($0)" }, "v3-cinemeta.strem.io": []])
            ProfileSettings.current.set(!cinemeta, forKey: SettingsKey.cinemetaDisabled)
            FixtureURLProtocol.failure = .notConnectedToInternet
            let store = TVHomeStore()
            let running = load(store)
            try await wait("the first rows are not asked for") { FixtureURLProtocol.timesAsked("row4") > 0 }
            try await Task.sleep(for: .seconds(1))
            FixtureURLProtocol.failure = nil
            await running.value
            if cinemeta { try await wait("Cinemeta's rows did not come") { self.titles(store).contains("top") } }
            XCTAssertNil(error(store))
            let last = try XCTUnwrap(store.sections.first { $0.catalogId == "row30" }, "The row left Home, Cinemeta: \(cinemeta)")
            store.prioritizeDeferredCatalogRow(sectionID: last.id)
            try await wait("the row does not load, Cinemeta: \(cinemeta)") { self.titles(store).contains("row30") }
        }
    }

    /// The page: with no card left, something still has focus. In TV App, while the load goes on.
    @MainActor
    func testRetryHasFocusOnTheEmptyHome() async throws {
        for (layout, grid) in [("Modern", false), ("TV App", true)] {
            FixtureURLProtocol.clear()
            FixtureURLProtocol.held = grid ? ["one", "two"] : []
            FixtureURLProtocol.failure = .timedOut
            ProfileSettings.current.set(layout, forKey: SettingsKey.homeLayout)
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            let window = UIWindow(windowScene: try XCTUnwrap(scene))
            let store = TVHomeStore()
            window.rootViewController = UIHostingController(rootView: TVHomeView(
                store: store, repository: MockCatalogRepository(), isActive: true,
                isFullScreenOverlayPresented: false, isDetailsOrPlayerOverlayPresented: false,
                isVisibleCardMenuPresented: false, detailsDidDisappearGeneration: 0,
                contentIdentity: TVHomeContentIdentity(profileId: profileID, catalogRevision: 0),
                collectionsRevision: 0, sessionNeedsReauthentication: false,
                onNavigateToDetails: { _, _ in }, onPlayTitle: { _, _ in },
                onOpenCollectionFolder: { _, _ in }, onResumePlayback: { _ in }
            ).defaultAppStorage(ProfileSettings.current))
            window.makeKeyAndVisible()
            defer { window.isHidden = true }

            if grid {
                try await wait("the first row is not asked for") { FixtureURLProtocol.isWaiting("one") }
                FixtureURLProtocol.release("one", failure: .timedOut)
            }
            try await wait("no error, \(layout)") { self.error(store, grid: grid) != nil }
            XCTAssertEqual(store.isMainCatalogLoadRunning, grid)
            XCTAssertTrue(store.sections.allSatisfy { grid && $0.isLoadingPlaceholder })
            try await wait("no focus, \(layout)") { UIFocusSystem.focusSystem(for: window)?.focusedItem != nil }
            store.reset()
        }
    }
}
