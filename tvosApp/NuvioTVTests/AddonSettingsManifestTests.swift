import SwiftUI
import XCTest
@testable import NuvioTV

/// Settings reads an add-on's manifest with its own types. One option that was a number failed
/// the whole manifest: the add-on kept the name of its host, without artwork or Home rows.
@MainActor
final class AddonSettingsManifestTests: XCTestCase {
    private final class ManifestURLProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var catalogs = ""

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else { return }
            let body = #"{"id":"com.rows","name":"Rows","version":"1.2.0","logo":"/logo.png","catalogs":[\#(Self.catalogs)]}"#
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private let manifestURL = "https://settings-rows.invalid/manifest.json"
    private var profileID = ""
    private var session: URLSession!

    override func setUp() async throws {
        try await super.setUp()
        profileID = "addon-settings-manifest-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        let settings = ProfileSettings.current
        settings.set("[{\"url\":\"\(manifestURL)\",\"enabled\":true}]", forKey: SettingsKey.streamAddonManifestStates)
        settings.set(manifestURL, forKey: SettingsKey.streamAddonManifestURLs)
        settings.set(manifestURL, forKey: SettingsKey.streamAddonManifestURL)
        settings.set(true, forKey: SettingsKey.cinemetaDisabled)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ManifestURLProtocol.self]
        session = URLSession(configuration: configuration)
        await StremioManifestDataCache.shared.clear()
        await StremioManifestDataCache.shared.setSessionForTesting(session)
    }

    override func tearDown() async throws {
        await StremioManifestDataCache.shared.setSessionForTesting(nil)
        await StremioManifestDataCache.shared.clear()
        session.invalidateAndCancel()
        let settings = ProfileSettings.current
        TVHomeCatalogOrder.clearOrder()
        HomeCatalogPayloadStore.removeAll(in: settings, profileID: profileID)
        ProfileSettings.clearActiveProfile()
        settings.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        try await super.tearDown()
    }

    func testAnAddonWithAnOptionThatIsNotTextShowsItsManifest() async throws {
        ManifestURLProtocol.catalogs = [
            #"{"type":"movie","id":"one"}"#,
            #"{"type":"movie","id":"two","extra":[{"name":"genre","isRequired":true,"options":[2026,"Drama"]}]}"#,
            "null",
            #"{"type":"movie","id":"three"}"#,
        ].joined(separator: ",")

        // The add-on's row is drawn from the last value the section reports.
        var shown: SyncedAddon?
        let read = expectation(description: "Settings applied the manifest")
        read.assertForOverFulfill = false
        let section = AddonsSettingsSection(accentColor: .white, onSyncedAddonsChange: { addons in
            shown = addons.first
            if shown?.manifestID != nil { read.fulfill() }
        })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: section.defaultAppStorage(ProfileSettings.current))
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        await fulfillment(of: [read], timeout: 30)

        XCTAssertEqual(shown?.name, "Rows")
        XCTAssertEqual(shown?.logoURL?.absoluteString, "https://settings-rows.invalid/logo.png")
        XCTAssertEqual(
            TVHomeCatalogOrder.snapshotRows().map(\.id),
            ["addon_com.rows_movie_one", "addon_com.rows_movie_two", "addon_com.rows_movie_three"]
        )
    }

    func testAValidManifestKeepsEveryCatalogExtraAndOption() async throws {
        ManifestURLProtocol.catalogs = [
            #"{"type":"movie","id":"top","name":"Top","showInHome":true,"extra":[{"name":"genre","isRequired":true,"options":["Drama","","Drama"]},{"name":"skip"},{"name":"search","isRequired":false,"options":null}]}"#,
            #"{"type":"series","id":"new","extraRequired":["genre"]}"#,
            #"{"name":"No type or id"}"#,
        ].joined(separator: ",")

        let fetched = await StremioManifest.fetch(from: try XCTUnwrap(URL(string: manifestURL)))
        let manifest = try XCTUnwrap(fetched)

        XCTAssertEqual([manifest.id, manifest.name, manifest.version, manifest.logo], ["com.rows", "Rows", "1.2.0", "/logo.png"])
        let catalogs = try XCTUnwrap(manifest.catalogs)
        XCTAssertEqual(catalogs.map(\.type), ["movie", "series", nil])
        XCTAssertEqual(catalogs.map(\.id), ["top", "new", nil])
        XCTAssertEqual(catalogs.map(\.name), ["Top", nil, "No type or id"])
        XCTAssertEqual(catalogs.map(\.showInHome), [true, nil, nil])
        XCTAssertEqual(catalogs.map(\.extraRequired), [nil, ["genre"], nil])
        XCTAssertEqual(catalogs[0].extra?.map(\.name), ["genre", "skip", "search"])
        XCTAssertEqual(catalogs[0].extra?.map(\.isRequired), [true, nil, false])
        XCTAssertEqual(catalogs[0].extra?.map(\.options), [["Drama", "", "Drama"], nil, nil])
    }
}
