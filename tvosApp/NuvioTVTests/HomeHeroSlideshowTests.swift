import SwiftUI
import XCTest
@testable import NuvioTV

/// The real Home in a window, on a layout with the hero slideshow: whether the hero's countdown to
/// its next slide runs, by where the page has stopped.
@MainActor
final class HomeHeroSlideshowTests: XCTestCase {
    /// An add-on with three catalogs of 20 titles.
    private final class FixtureURLProtocol: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else { return }
            let name = url.deletingPathExtension().lastPathComponent
            let entries = name == "manifest"
                ? ["one", "two", "three"].map { #"{"type":"movie","id":"\#($0)"}"# }
                : (1...20).map { #"{"id":"\#(name)-\#($0)","type":"movie","name":"\#(name) \#($0)"}"# }
            let list = "[\(entries.joined(separator: ","))]"
            let body = name == "manifest"
                ? #"{"id":"com.rows","name":"Rows","types":["movie"],"catalogs":\#(list)}"# : #"{"metas":\#(list)}"#
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private final class FocusHost: UIHostingController<AnyView> {
        var preferredItem: UIFocusEnvironment?
        override var preferredFocusEnvironments: [UIFocusEnvironment] { preferredItem.map { [$0] } ?? super.preferredFocusEnvironments }
    }

    private let manifestURL = "https://home-hero.invalid/manifest.json"
    private var profileID = ""
    private var session: URLSession!
    private var window: UIWindow!

    override func setUp() async throws {
        try await super.setUp()
        profileID = "home-hero-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        let settings = ProfileSettings.current
        settings.set("[{\"url\":\"\(manifestURL)\",\"enabled\":true}]", forKey: SettingsKey.streamAddonManifestStates)
        settings.set(manifestURL, forKey: SettingsKey.streamAddonManifestURLs)
        settings.set(manifestURL, forKey: SettingsKey.streamAddonManifestURL)
        settings.set(true, forKey: SettingsKey.cinemetaDisabled)
        // With trailers on, a focused hero plays them instead of counting down.
        settings.set(false, forKey: SettingsKey.trailersEnabled)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureURLProtocol.self]
        session = URLSession(configuration: configuration)
        await StremioManifestDataCache.shared.clear()
        await StremioManifestDataCache.shared.setSessionForTesting(session)
        CinemetaCatalogRepository.setNetworkSessionForTesting(session)
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        await StremioManifestDataCache.shared.setSessionForTesting(nil)
        await StremioManifestDataCache.shared.clear()
        CinemetaCatalogRepository.setNetworkSessionForTesting(nil)
        session.invalidateAndCancel()
        let settings = ProfileSettings.current
        TVHomeCatalogOrder.clearOrder()
        HomeCatalogPayloadStore.removeAll(in: settings, profileID: profileID)
        ProfileSettings.clearActiveProfile()
        settings.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        try await super.tearDown()
    }

    private func showHome(layout: String, progress: TVHeroSliderProgressModel) async throws {
        ProfileSettings.current.set(layout, forKey: SettingsKey.homeLayout)
        let identity = TVHomeContentIdentity(profileId: profileID, catalogRevision: 0)
        let store = TVHomeStore()
        await store.loadMainCatalog(
            for: TVHomeMainCatalogLoadKey(identity: identity, catalogInputSignature: "", tmdbSettingsKey: "", isGridLayout: true),
            forceReload: true, automaticallyRetry: false
        )
        window?.isHidden = true
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        window = UIWindow(windowScene: try XCTUnwrap(scene))
        window.rootViewController = FocusHost(rootView: AnyView(TVHomeView(
            store: store, repository: MockCatalogRepository(), isActive: true,
            isFullScreenOverlayPresented: false, isDetailsOrPlayerOverlayPresented: false,
            isVisibleCardMenuPresented: false, detailsDidDisappearGeneration: 0,
            contentIdentity: identity, collectionsRevision: 0,
            onNavigateToDetails: { _, _ in }, onPlayTitle: { _, _ in },
            onOpenCollectionFolder: { _, _ in }, onResumePlayback: { _ in },
            heroSliderProgress: progress
        )
        // A window made by a test is not in the app's scene phase.
        .environment(\.scenePhase, .active)
        .defaultAppStorage(ProfileSettings.current)))
        window.makeKeyAndVisible()
    }

    /// The posters built so far, in reading order.
    private func cards() -> [(item: UIFocusItem, frame: CGRect)] {
        func items(in container: UIFocusItemContainer) -> [(item: UIFocusItem, frame: CGRect)] {
            container.focusItems(in: CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000)).flatMap {
                [($0, container.coordinateSpace.convert($0.frame, to: window))] + ($0.focusItemContainer.map(items) ?? [])
            }
        }
        return (window.rootViewController?.view.focusItemContainer.map(items) ?? [])
            .filter { $0.item.canBecomeFocused && $0.frame.width < 300 && $0.frame.height > 300 }
            .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
    }

    /// Home's page: the scroll view that is taller than the screen.
    private func page() -> UIScrollView? {
        func scrollViews(in view: UIView) -> [UIScrollView] {
            ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        return scrollViews(in: window).first { $0.contentSize.height > 1500 }
    }

    private func waitUntil(_ what: @autoclosure () -> String, _ condition: () -> Bool) async throws {
        for _ in 0..<3000 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        if !condition() { XCTFail(what()); throw CancellationError() }
    }

    private func moveFocus(to card: UIFocusItem) async throws {
        let host = try XCTUnwrap(window.rootViewController as? FocusHost)
        host.preferredItem = card
        // Asked again until it holds: as it starts, Home puts focus back on the hero.
        try await waitUntil("no focus on the card") {
            if UIFocusSystem.focusSystem(for: window)?.focusedItem === card { return true }
            host.setNeedsFocusUpdate()
            return false
        }
    }

    /// Scrolls the page to `offset`, where a scroll of Home stops, and waits until it rests there.
    private func stopPage(at offset: CGFloat) async throws {
        let page = try XCTUnwrap(page())
        var still = 0, checks = 0
        try await waitUntil("the page does not rest at \(offset), but at \(page.contentOffset.y)") {
            // Asked again now and then: a scroll of Home still on its way can end this one.
            if checks % 100 == 0, still == 0 { page.setContentOffset(CGPoint(x: 0, y: offset), animated: true) }
            checks += 1
            still = abs(page.contentOffset.y - offset) < 1 ? still + 1 : 0
            return still >= 25
        }
    }

    /// Back from a lower row stops the page with the first row under the hero
    /// (`TVGridHeroScrollTarget`), where Poster Grid's slideshow no longer changed.
    func testPosterGridsSlideshowRunsAboveAFocusedCard() async throws {
        try await assertTheSlideshowRunsOnlyInView(layout: "Grid View")
    }

    func testDesktopsSlideshowRunsAboveAFocusedCard() async throws {
        try await assertTheSlideshowRunsOnlyInView(layout: "Desktop")
    }

    private func assertTheSlideshowRunsOnlyInView(layout: String) async throws {
        let progress = TVHeroSliderProgressModel()
        try await showHome(layout: layout, progress: progress)
        try await waitUntil("no cards") { self.cards().count > 5 }
        try await moveFocus(to: cards()[0].item)

        try await stopPage(at: 326)
        try await waitUntil("the countdown waits in view") { progress.countdownProgress > 0 }

        // Down from the hero on Poster Grid: the row at the top of the screen, nothing of the hero.
        try await stopPage(at: 884)
        try await waitUntil("the countdown goes on out of view") { progress.countdownProgress == 0 }
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertEqual(progress.countdownProgress, 0, "out of view")
        }

        try await stopPage(at: 326)
        try await waitUntil("the countdown waits back in view") { progress.countdownProgress > 0 }
    }
}
