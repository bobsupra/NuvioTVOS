import Combine
import XCTest
@testable import NuvioTV

/// A catalog row that Home loads on demand answers after the launch placeholders are gone.
/// `TVHomeStore` still removed the row from that published list, and a published list
/// announces a change even when nothing is removed: the store announced one change for
/// nothing, then the real one, and the root view and Home ran for both.
final class HomeDeferredRowPublicationTests: XCTestCase {
    /// An add-on with six catalogs. Each answers with one title, except "none".
    private final class FixtureURLProtocol: URLProtocol, @unchecked Sendable {
        static let sixCatalogs = ["one", "two", "three", "four", "five", "none"].map { #"{"type":"movie","id":"\#($0)"}"# }
        nonisolated(unsafe) static var catalogs = sixCatalogs

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else { return }
            let name = url.deletingPathExtension().lastPathComponent
            let body: String
            if name == "manifest" {
                body = #"{"id":"com.rows","name":"Rows","types":["movie"],"catalogs":[\#(Self.catalogs.joined(separator: ","))]}"#
            } else if name == "none" {
                body = #"{"metas":[]}"#
            } else {
                body = #"{"metas":[{"id":"\#(name)-1","type":"movie","name":"\#(name)"}]}"#
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private let manifestURL = "https://home-rows.invalid/manifest.json"
    private var profileID = ""
    private var session: URLSession!

    override func setUp() async throws {
        try await super.setUp()
        profileID = "home-deferred-row-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        let settings = ProfileSettings.current
        settings.set("[{\"url\":\"\(manifestURL)\",\"enabled\":true}]", forKey: SettingsKey.streamAddonManifestStates)
        settings.set(manifestURL, forKey: SettingsKey.streamAddonManifestURLs)
        settings.set(manifestURL, forKey: SettingsKey.streamAddonManifestURL)
        settings.set(true, forKey: SettingsKey.cinemetaDisabled)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureURLProtocol.self]
        session = URLSession(configuration: configuration)
        await StremioManifestDataCache.shared.clear()
        await StremioManifestDataCache.shared.setSessionForTesting(session)
        CinemetaCatalogRepository.setNetworkSessionForTesting(session)
    }

    override func tearDown() async throws {
        await StremioManifestDataCache.shared.setSessionForTesting(nil)
        await StremioManifestDataCache.shared.clear()
        CinemetaCatalogRepository.setNetworkSessionForTesting(nil)
        session.invalidateAndCancel()
        FixtureURLProtocol.catalogs = FixtureURLProtocol.sixCatalogs
        let settings = ProfileSettings.current
        // Discovery records the add-on's rows for the profile.
        TVHomeCatalogOrder.clearOrder()
        HomeCatalogPayloadStore.removeAll(in: settings, profileID: profileID)
        ProfileSettings.clearActiveProfile()
        settings.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        try await super.tearDown()
    }

    private func row(_ catalog: String) -> String { "addon_com.rows_movie_\(catalog)" }

    private func isLoaded(_ catalog: String, in rows: [TVHomeSection]) -> Bool {
        rows.contains { $0.id == row(catalog) && !$0.items.isEmpty }
    }

    /// Home once launch is over, in a row layout: the first four rows are loaded, the launch
    /// placeholders are gone, and the other rows wait to be asked for.
    @MainActor
    private func loadedHome() async -> TVHomeStore {
        let store = TVHomeStore()
        let key = TVHomeMainCatalogLoadKey(
            identity: TVHomeContentIdentity(profileId: profileID, catalogRevision: 0),
            catalogInputSignature: "", tmdbSettingsKey: "", isGridLayout: false
        )
        await store.loadMainCatalog(for: key, forceReload: true, automaticallyRetry: false)
        _ = await changesAnnounced(by: store) { rows in
            ["one", "two", "three", "four"].allSatisfy { self.isLoaded($0, in: rows) }
        }
        XCTAssertTrue(store.mainLoadingPlaceholders.isEmpty)
        return store
    }

    /// How many changes `store` announces, after asking for `catalog`, until its rows satisfy
    /// `done`. The change that brings those rows is counted.
    @MainActor
    private func changesAnnounced(
        by store: TVHomeStore,
        afterAskingFor catalog: String? = nil,
        until done: @escaping ([TVHomeSection]) -> Bool
    ) async -> Int {
        var announced = 0
        var announcedWhenDone: Int?
        let reached = expectation(description: "Home rows")
        let counting = store.objectWillChange.sink { announced += 1 }
        let watching = store.$sections.sink { rows in
            guard announcedWhenDone == nil, done(rows) else { return }
            announcedWhenDone = announced
            reached.fulfill()
        }
        if let catalog { store.prioritizeDeferredCatalogRow(sectionID: row(catalog)) }
        await fulfillment(of: [reached], timeout: 60)
        counting.cancel()
        watching.cancel()
        return announcedWhenDone ?? 0
    }

    @MainActor
    func testARowLoadedOnDemandReachesHomeInOneChange() async {
        let store = await loadedHome()
        let changes = await changesAnnounced(by: store, afterAskingFor: "five") { rows in
            self.isLoaded("five", in: rows)
        }
        XCTAssertEqual(changes, 1)
    }

    @MainActor
    func testARowThatAnswersWithoutATitleLeavesHomeInOneChange() async {
        let store = await loadedHome()
        let empty = row("none")
        let changes = await changesAnnounced(by: store, afterAskingFor: "none") { rows in
            !rows.contains { $0.id == empty }
        }
        XCTAssertEqual(changes, 1)
    }

    /// One malformed catalog entry, or an option that is not text, failed the whole manifest:
    /// Home had no row of the add-on, and the stored manifest was discarded.
    func testHomeHasTheOtherRowsOfAnAddonWithAMalformedCatalog() async throws {
        FixtureURLProtocol.catalogs = [
            #"{"type":"movie","id":"one"}"#,
            #"{"type":"movie","id":"two","extra":[{"name":"genre","options":[2025,2026]}]}"#,
            #"{"type":"movie"}"#,
            #"{"id":"no-type"}"#,
            "null",
            #"{"type":"movie","id":"three"}"#,
        ]

        var rows: [TVHomeSection] = []
        for try await update in CinemetaCatalogRepository().homeCatalogsForViewport() {
            if case .addonRows(let sections) = update { rows = sections }
        }

        XCTAssertEqual(rows.map(\.id), ["one", "two", "three"].map(row))
        let url = try XCTUnwrap(URL(string: manifestURL))
        let stored = await StremioManifestDataCache.shared.cachedDataEntry(for: url)
        XCTAssertNotNil(stored)
    }
}
