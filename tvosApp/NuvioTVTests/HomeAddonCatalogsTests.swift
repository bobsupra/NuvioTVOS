import XCTest
@testable import NuvioTV

/// Home without the add-on catalogs: with Show Add-on Catalogs off, Home keeps its own rows
/// and the media server rows, and leaves out every row an add-on's catalog fills.
final class HomeAddonCatalogsTests: XCTestCase {
    private let continueWatching = TVHomeSection(id: TVHomeSection.continueWatchingId, title: "Continue Watching", items: [])
    private let jellyfinMovies = TVHomeSection(id: "\(TVHomeSection.jellyfinLibraryIdPrefix)movies", title: "Movies", items: [])
    private let plexShows = TVHomeSection(id: "\(TVHomeSection.plexLibraryIdPrefix)shows", title: "TV Shows", items: [])
    private let popular = TVHomeSection(
        id: "com.linvo.cinemeta_movie_top", title: "Popular", items: [],
        contentType: "movie", catalogId: "top", addonId: "com.linvo.cinemeta", addonName: "Cinemeta"
    )
    private let loadingCatalog = TVHomeSection(
        id: "com.linvo.cinemeta_series_top", title: "Popular", items: [],
        contentType: "series", catalogId: "top", addonId: "com.linvo.cinemeta", isLoadingPlaceholder: true
    )
    private let plexCollection = TVHomeSection(id: "\(TVHomeSection.plexCollectionIdPrefix)server_42", title: "Favourites", items: [])
    private let collection = TVHomeSection(id: "\(TVHomeSection.collectionIdPrefix)spotlight", title: "Spotlight", items: [])

    private var pinned: [TVHomeSection] { [continueWatching, jellyfinMovies, plexShows] }
    private var store: [TVHomeSection] { [collection, popular, plexCollection, loadingCatalog] }

    func testHomeHasEveryRowWhileAddonCatalogsShow() {
        let rows = TVHomeSection.homeRows(pinned: pinned, store: store, showsAddonCatalogs: true)
        XCTAssertEqual(rows.map(\.id), (pinned + store).map(\.id))
    }

    func testHomeLeavesOutTheAddonCatalogRowsWhenTheyAreOff() {
        let rows = TVHomeSection.homeRows(pinned: pinned, store: store, showsAddonCatalogs: false)
        XCTAssertEqual(rows.map(\.id), [
            continueWatching.id, jellyfinMovies.id, plexShows.id, collection.id, plexCollection.id,
        ])
    }

    func testOnlyRowsAnAddonCatalogFillsAreAddonCatalogRows() {
        XCTAssertTrue(popular.isAddonCatalogRow)
        XCTAssertTrue(loadingCatalog.isAddonCatalogRow)
        XCTAssertFalse(collection.isAddonCatalogRow)
        XCTAssertFalse(plexCollection.isAddonCatalogRow)
    }

    func testTheHeroIsTheStoresTitleWhileAddonCatalogsShow() {
        let featured = NuvioMeta(id: "tt1", name: "Featured", type: "movie")
        let owned = NuvioMeta(id: "tt2", name: "Owned", type: "movie")
        let library = TVHomeSection(id: "\(TVHomeSection.jellyfinLibraryIdPrefix)movies", title: "Movies", items: [owned])
        let hero = TVHomeSection.homeHero(storeHero: featured, rows: [library], showsAddonCatalogs: true)
        XCTAssertEqual(hero?.id, "tt1")
    }

    func testTheHeroComesFromTheRowsLeftWhenAddonCatalogsAreOff() {
        let featured = NuvioMeta(id: "tt1", name: "Featured", type: "movie")
        let owned = NuvioMeta(id: "tt2", name: "Owned", type: "movie")
        let library = TVHomeSection(id: "\(TVHomeSection.jellyfinLibraryIdPrefix)movies", title: "Movies", items: [owned])
        let hero = TVHomeSection.homeHero(storeHero: featured, rows: [continueWatching, library], showsAddonCatalogs: false)
        XCTAssertEqual(hero?.id, "tt2")
        XCTAssertNil(TVHomeSection.homeHero(storeHero: featured, rows: [continueWatching], showsAddonCatalogs: false))
    }

    func testTheSwitchIsAProfileSettingThatIsOnByDefault() throws {
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.homeAddonCatalogsVisible))
        let index = try XCTUnwrap(SettingsSearchIndex.load(from: Bundle(for: SettingsSearchNavigator.self)))
        let entry = try XCTUnwrap(index.entries.first { $0.title == "home_addon_catalogs_visible" })
        XCTAssertEqual(entry.kind, .toggle)
        XCTAssertEqual(entry.group, "tvos_settings_home_catalogs")
        XCTAssertEqual(entry.valueKey, SettingsKey.homeAddonCatalogsVisible)
    }

    func testJellyfinAndEmbyEachHaveShowOnHome() throws {
        let index = try XCTUnwrap(SettingsSearchIndex.load(from: Bundle(for: SettingsSearchNavigator.self)))
        let entries = index.entries.filter { $0.title == "jellyfin_show_on_home" }
        XCTAssertEqual(Set(entries.compactMap(\.group)), ["jellyfin_group_title", "emby_group_title"])
        XCTAssertEqual(Set(entries.compactMap(\.valueKey)), [SettingsKey.jellyfinLocalRowEnabled])
    }

    func testResetToDefaultTurnsAddonCatalogsBackOn() {
        let id = "home-addon-catalogs-\(UUID().uuidString)"
        let suiteName = "nuvio.tv.profile.settings.\(id)"
        let suite = UserDefaults(suiteName: suiteName)!
        ProfileSettings.setActiveProfile(id, isPrimary: false)
        CollectionsStore.setActiveProfile(id)
        TVHomeCatalogOrder.invalidateSnapshotCache()
        defer {
            HomeCatalogPayloadStore.removeAll(in: suite, profileID: id)
            TVHomeCatalogOrder.invalidateSnapshotCache()
            CollectionsStore.setActiveProfile(nil)
            ProfileSettings.clearActiveProfile()
            suite.removePersistentDomain(forName: suiteName)
        }
        ProfileSettings.current.set(false, forKey: SettingsKey.homeAddonCatalogsVisible)
        XCTAssertEqual(suite.object(forKey: SettingsKey.homeAddonCatalogsVisible) as? Bool, false)

        TVHomeCatalogOrder.resetToDefaults()

        // No stored value: the switch shows its default, on.
        XCTAssertNil(ProfileSettings.current.object(forKey: SettingsKey.homeAddonCatalogsVisible))
    }
}
