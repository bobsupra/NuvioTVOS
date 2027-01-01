import Combine
import SwiftUI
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
        nonisolated(unsafe) static var titlesPerRow = 1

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
                let titles = (1...Self.titlesPerRow).map { #"{"id":"\#(name)-\#($0)","type":"movie","name":"\#(name)"}"# }
                body = #"{"metas":[\#(titles.joined(separator: ","))]}"#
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
        FixtureURLProtocol.titlesPerRow = 1
        let settings = ProfileSettings.current
        await AIHomeCatalogStore.shared.clear()
        await MainActor.run { AIHomeCatalogStore.shared.configuration = { .current() } }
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
    private func loadedHome(_ store: TVHomeStore = TVHomeStore()) async -> TVHomeStore {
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

    private struct FocusableView {
        let frame: CGRect
        let isInScrollView: Bool
    }

    @MainActor
    private func homeView(
        _ store: TVHomeStore, isSignedOut: Bool = false, isActive: Bool = true, isCovered: Bool = false
    ) -> some View {
        TVHomeView(
            store: store, repository: MockCatalogRepository(), isActive: isActive,
            isFullScreenOverlayPresented: isCovered, isDetailsOrPlayerOverlayPresented: false,
            isVisibleCardMenuPresented: false, detailsDidDisappearGeneration: 0,
            contentIdentity: TVHomeContentIdentity(profileId: profileID, catalogRevision: 0),
            collectionsRevision: 0, sessionNeedsReauthentication: isSignedOut,
            onNavigateToDetails: { _, _ in }, onPlayTitle: { _, _ in },
            onOpenCollectionFolder: { _, _ in }, onResumePlayback: { _ in }
        ).defaultAppStorage(ProfileSettings.current)
    }

    /// Home with an expired session: what can take focus, once the banner can (after a card or
    /// the hero had it). The banner's last button is told apart by its size.
    @MainActor
    private func signedOutHome(layout: String) async throws -> (dismiss: FocusableView, views: [CGRect]) {
        ProfileSettings.current.set(layout, forKey: SettingsKey.homeLayout)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = UIWindow(windowScene: try XCTUnwrap(scene))
        let store = await loadedHome()
        window.rootViewController = UIHostingController(rootView: homeView(store, isSignedOut: true))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        func views(in container: UIFocusItemContainer, isInScrollView: Bool) -> [FocusableView] {
            let isInScrollView = isInScrollView || container is UIScrollView
            return container.focusItems(in: CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000)).flatMap {
                [FocusableView(frame: container.coordinateSpace.convert($0.frame, to: window), isInScrollView: isInScrollView)]
                    + ($0.focusItemContainer.map { views(in: $0, isInScrollView: isInScrollView) } ?? [])
            }
        }
        for _ in 0..<600 {
            try await Task.sleep(for: .milliseconds(100))
            guard UIFocusSystem.focusSystem(for: window)?.focusedItem != nil,
                  let container = window.rootViewController?.view.focusItemContainer else { continue }
            let views = views(in: container, isInScrollView: false)
            if let dismiss = views.first(where: { $0.frame.size == CGSize(width: 44, height: 44) }) {
                return (dismiss, views.map(\.frame))
            }
        }
        return try XCTUnwrap(nil, "The banner cannot take focus")
    }

    private final class FocusHost: UIHostingController<AnyView> {
        var preferredItem: UIFocusEnvironment?
        override var preferredFocusEnvironments: [UIFocusEnvironment] { preferredItem.map { [$0] } ?? super.preferredFocusEnvironments }
    }

    /// Home without its hero, so that its first rows are on screen, in a grid layout.
    @MainActor
    private func gridHome(layout: String, onGridCardRedraw: @escaping (String) -> Void) async throws -> UIWindow {
        ProfileSettings.current.set(layout, forKey: SettingsKey.homeLayout)
        ProfileSettings.current.set(false, forKey: SettingsKey.heroEnabled)
        FixtureURLProtocol.titlesPerRow = 20
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = UIWindow(windowScene: try XCTUnwrap(scene))
        let store = await loadedHome()
        window.rootViewController = FocusHost(rootView: AnyView(TVHomeView(
            store: store, repository: MockCatalogRepository(), isActive: true,
            isFullScreenOverlayPresented: false, isDetailsOrPlayerOverlayPresented: false,
            isVisibleCardMenuPresented: false, detailsDidDisappearGeneration: 0,
            contentIdentity: TVHomeContentIdentity(profileId: profileID, catalogRevision: 0),
            collectionsRevision: 0,
            onNavigateToDetails: { _, _ in }, onPlayTitle: { _, _ in },
            onOpenCollectionFolder: { _, _ in }, onResumePlayback: { _ in },
            onGridCardRedraw: onGridCardRedraw
        )
        .environment(\.cardAppearance, CardAppearance())
        .defaultAppStorage(ProfileSettings.current)))
        window.makeKeyAndVisible()
        return window
    }

    /// The posters on screen, in reading order.
    @MainActor
    private func cards(in window: UIWindow) -> [(item: UIFocusItem, frame: CGRect)] {
        func items(in container: UIFocusItemContainer) -> [(item: UIFocusItem, frame: CGRect)] {
            container.focusItems(in: CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000)).flatMap {
                [($0, container.coordinateSpace.convert($0.frame, to: window))] + ($0.focusItemContainer.map(items) ?? [])
            }
        }
        return (window.rootViewController?.view.focusItemContainer.map(items) ?? [])
            .filter { $0.item.canBecomeFocused && $0.frame.width < 300 && $0.frame.height > 300 }
            .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
    }

    @MainActor
    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        if !condition() { XCTFail(what); throw CancellationError() }
    }

    @MainActor
    private func moveFocus(in window: UIWindow, to card: UIFocusItem) async throws {
        let host = try XCTUnwrap(window.rootViewController as? FocusHost)
        host.preferredItem = card
        // Asked again until it holds: as it starts, Home puts focus back on its first card.
        try await waitUntil("no focus on the card") {
            if UIFocusSystem.focusSystem(for: window)?.focusedItem === card { return true }
            host.setNeedsFocusUpdate()
            return false
        }
    }

    /// Home redraws on every move in these layouts, and every card on screen was built again
    /// with it, long-press menu included.
    @MainActor
    func testAMoveRedrawsOnlyTheCardsWhoseFocusChanged() async throws {
        for layout in ["Desktop", "Grid View"] {
            var redrawn: [String] = []
            let window = try await gridHome(layout: layout) { redrawn.append($0) }
            defer { window.isHidden = true }
            try await waitUntil("\(layout): no cards") { self.cards(in: window).count > 10 }
            let cards = cards(in: window)
            let first = cards[0], right = cards[1]
            let below = try XCTUnwrap(cards.first { $0.frame.minY > first.frame.maxY })
            // The rows under the focused one are still being built after the first moves.
            for card in [first, right, below] {
                try await moveFocus(in: window, to: card.item)
                try await Task.sleep(for: .milliseconds(700))
            }
            var built = Set(redrawn), moved: Set<String> = []
            for (move, card) in [("Up", first), ("Right", right), ("Left", first), ("Down", below)] {
                redrawn = []
                try await moveFocus(in: window, to: card.item)
                // Until Home has settled on the card.
                try await Task.sleep(for: .milliseconds(700))
                // A row can still be built late, for the first time.
                let again = built.intersection(redrawn)
                XCTAssertLessThanOrEqual(again.count, 2, "\(layout), \(move): \(again)")
                moved.formUnion(again)
                built.formUnion(redrawn)
            }
            XCTAssertEqual(moved.count, 3, "\(layout): \(moved)")
        }
    }

    /// A card's menu is built with the card, which a move elsewhere no longer builds again.
    @MainActor
    func testTheMenuOfACardShowsAChangeMadeElsewhere() async throws {
        let previousProfiles = (watched: WatchedStore.activeProfileId, library: LibraryStore.activeProfileId)
        WatchedStore.setActiveProfile(profileID)
        LibraryStore.setActiveProfile(profileID)
        let title = NuvioMeta(id: "one-3", name: "one", type: "movie")
        defer {
            WatchedStore.eraseProfile(profileID)
            LibraryStore.eraseProfile(profileID)
            WatchedStore.setActiveProfile(previousProfiles.watched)
            LibraryStore.setActiveProfile(previousProfiles.library)
        }
        var redraws = 0
        let window = try await gridHome(layout: "Desktop") { _ in redraws += 1 }
        defer { window.isHidden = true }
        try await waitUntil("no cards") { self.cards(in: window).count > 10 }
        let card = cards(in: window)[2]
        try await moveFocus(in: window, to: card.item)
        try await Task.sleep(for: .milliseconds(700))

        func shows(_ entry: String) -> Bool { menuEntries(in: window, at: card.frame).contains(entry) }
        let watched = L10n.string("details_mark_as_unwatched", fallback: "Mark as unwatched")
        let inLibrary = L10n.string("action_remove", fallback: "Remove")
        XCTAssertFalse(shows(watched) || shows(inLibrary))
        LibraryStore.toggle(meta: title)
        try await waitUntil("not shown in the library") { shows(inLibrary) }
        WatchedStore.toggle(meta: title)
        try await waitUntil("not shown as watched") { shows(watched) }
        LibraryStore.toggle(meta: title)
        try await waitUntil("still shown in the library") { !shows(inLibrary) }

        // Trakt and Simkl, MDBList and WeTrakr tell of their own libraries.
        for change in [TraktLibraryService.mutationNotification, MdbListLibraryService.mutationNotification, WeTrakrLibraryService.mutationNotification] {
            // Each row waits on its own: the last one to be built again is not counted for this change.
            try await Task.sleep(for: .milliseconds(500))
            redraws = 0
            NotificationCenter.default.post(name: change, object: nil)
            try await waitUntil("\(change.rawValue): the menus are not built again") { redraws > 0 }
        }
    }

    /// What a long press on `card` would show.
    @MainActor
    private func menuEntries(in window: UIWindow, at card: CGRect) -> [String] {
        func interaction(in view: UIView) -> UIContextMenuInteraction? {
            view.interactions.lazy.compactMap { $0 as? UIContextMenuInteraction }.first
                ?? view.subviews.lazy.compactMap(interaction).first
        }
        func titles(_ menu: UIMenu) -> [String] { menu.children.flatMap { ($0 as? UIMenu).map(titles) ?? [$0.title] } }
        typealias Provider = @convention(block) ([UIMenuElement]) -> UIMenu?
        guard let interaction = interaction(in: window),
              let configuration = interaction.delegate?.contextMenuInteraction(
                  interaction, configurationForMenuAtLocation: CGPoint(x: card.midX, y: card.midY)
              ),
              configuration.responds(to: NSSelectorFromString("actionProvider")),
              let provider = configuration.value(forKey: "actionProvider") else { return [] }
        return unsafeBitCast(provider as AnyObject, to: Provider.self)([]).map(titles) ?? []
    }

    /// A row that takes focus scrolls to the top of the rows: a banner among them left the screen.
    @MainActor
    func testTheSignInBannerIsOnScreenOutsideTheRows() async throws {
        let dismiss = try await signedOutHome(layout: "Modern").dismiss
        XCTAssertTrue(UIScreen.main.bounds.contains(dismiss.frame), "\(dismiss.frame)")
        XCTAssertFalse(dismiss.isInScrollView)
    }

    /// The hero scrolls to the top when it takes focus: a banner above it left the screen.
    @MainActor
    func testTheSignInBannerIsBetweenTheHeroAndTheRowsInTheGridLayouts() async throws {
        for layout in ["Grid View", "TV App"] {
            let home = try await signedOutHome(layout: layout)
            let dismiss = home.dismiss.frame
            let heroButton = try XCTUnwrap(home.views.first { $0.size == CGSize(width: 64, height: 64) }, layout)
            let cards = home.views.filter { $0.width < 300 && $0.height > 300 }
            XCTAssertLessThan(dismiss.maxX, UIScreen.main.bounds.maxX, layout)
            XCTAssertGreaterThan(dismiss.minY, heroButton.maxY, layout)
            XCTAssertLessThan(dismiss.maxY, try XCTUnwrap(cards.map(\.minY).min(), layout), layout)
        }
    }

    /// Sign In sits on a white capsule without focus too: white text on it could not be read.
    @MainActor
    func testTheSignInLabelIsDarkOnItsWhiteCapsuleWithoutFocus() throws {
        let banner = TVReauthBannerView(onSignIn: {}).fixedSize().background(Color.black)
        let image = try XCTUnwrap(ImageRenderer(content: banner).cgImage)
        // The end of the label: inside the padding of the banner (24) and of the capsule (22).
        let label = CGRect(x: image.width - 24 - 22 - 60, y: image.height / 2 - 12, width: 60, height: 24)
        var pixels = [UInt8](repeating: 0, count: 60 * 24)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: 60, height: 24, bitsPerComponent: 8, bytesPerRow: 60,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(try XCTUnwrap(image.cropping(to: label)), in: CGRect(x: 0, y: 0, width: 60, height: 24))
        XCTAssertGreaterThan(try XCTUnwrap(pixels.max()), 220, "the capsule")
        XCTAssertLessThan(try XCTUnwrap(pixels.min()), 60, "the label")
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

    private let forYouRow = AIHomeCatalogKind.movies.sectionID
    private let forYouRows = AIHomeCatalogCache(
        rows: [.init(kind: .movies, items: [NuvioMeta(id: "tmdb:1", name: "Arrival", type: "movie", year: 2016)])],
        builtAt: Date(), historyCount: 0, provider: SurpriseMeAIProvider.deepSeek.rawValue
    )

    @MainActor
    private func turnOnForYouMovies() {
        ProfileSettings.current.set(true, forKey: SettingsKey.aiCatalogMovies)
        AIHomeCatalogStore.shared.configuration = { .init(provider: .deepSeek, apiKey: "test-key", model: "") }
    }

    /// The rows Home published during its load and a reload, each time it did.
    @MainActor
    private func rowsPublishedByTheLoad() async -> [[String]] {
        let store = TVHomeStore()
        var published: [[String]] = []
        let watching = store.$sections.dropFirst().sink { published.append($0.map(\.id)) }
        _ = await loadedHome(store)
        _ = await loadedHome(store)
        watching.cancel()
        return published
    }

    /// The account's row order does not know the For You rows: they were last until every add-on
    /// had answered, then came first and pushed the page down.
    @MainActor
    func testCachedForYouRowsAreOnTopFromTheFirstRowsOn() async {
        turnOnForYouMovies()
        AIHomeCatalogs.saveCache(forYouRows)
        let account = ["com.rows_movie_one", "com.rows_movie_two"]
        _ = HomeCatalogPayloadStore.write(try! JSONEncoder().encode(account), forKey: SettingsKey.homeCatalogSyncedOrder)
        TVHomeCatalogOrder.writeSnapshotRows([.init(id: row("one"), title: "one"), .init(id: row("two"), title: "two")])

        let published = await rowsPublishedByTheLoad()
        XCTAssertTrue(published.first?.contains(row("one")) == true, "Rows on their way have their place")
        XCTAssertEqual(published.map { $0.indices(of: forYouRow) }, published.map { _ in RangeSet(0..<1) })
    }

    /// Home kept a place for a For You row it had shown before, then took it away once loaded.
    @MainActor
    func testARowTheAINoLongerBuildsHasNoPlaceOnHome() async {
        TVHomeCatalogOrder.writeSnapshotRows([.init(id: forYouRow, title: "For You"), .init(id: row("one"), title: "one")])
        let published = await rowsPublishedByTheLoad()
        XCTAssertFalse(published.isEmpty)
        XCTAssertFalse(published.contains { $0.contains(forYouRow) })
    }

    /// A For You row built while the viewer is on a card waits for the next return to Home.
    @MainActor
    func testANewForYouRowDoesNotMoveTheFocusedCard() async throws {
        turnOnForYouMovies()
        ProfileSettings.current.set(false, forKey: SettingsKey.heroEnabled)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        for layout in ["Modern", "Compact", "Grid View", "Desktop", "TV App"] {
            ProfileSettings.current.set(layout, forKey: SettingsKey.homeLayout)
            AIHomeCatalogStore.shared.clear()
            let window = UIWindow(windowScene: try XCTUnwrap(scene))
            let store = await loadedHome()
            let host = UIHostingController(rootView: homeView(store))
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }

            func focusedCard() -> CGRect? {
                guard let item = UIFocusSystem.focusSystem(for: window)?.focusedItem,
                      let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else { return nil }
                return space.convert(item.frame, to: window)
            }
            // At rest once it has not moved for a second.
            var card: CGRect?
            var still = 0
            for _ in 0..<600 where still < 10 {
                try await Task.sleep(for: .milliseconds(100))
                let now = focusedCard()
                still = now != nil && now == card ? still + 1 : 0
                card = now
            }
            XCTAssertEqual(still, 10, "\(layout): no card has focus")

            AIHomeCatalogStore.shared.finishBuild(forYouRows)
            for _ in 0..<15 {
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertEqual(focusedCard(), card, layout)
            }
            XCTAssertFalse(store.sections.contains { $0.id == forYouRow }, layout)

            // Another tab for one layout, Details or the player for the others.
            host.rootView = homeView(store, isActive: layout != "Compact", isCovered: layout != "Compact")
            for _ in 0..<50 where store.sections.first?.id != forYouRow { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertEqual(store.sections.first?.id, forYouRow, layout)
        }
    }
}
