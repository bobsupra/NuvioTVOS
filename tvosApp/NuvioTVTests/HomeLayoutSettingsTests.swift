import XCTest
import SwiftUI
import UIKit
import Combine
@testable import NuvioTV

final class HomeLayoutSettingsTests: XCTestCase {
    override func tearDown() {
        ProfileSettings.clearActiveProfile()
        super.tearDown()
    }
    private func title(_ id: String, type: String = "movie", landscapePosterUrl: String? = nil) throws -> NuvioMeta {
        var payload: [String: Any] = ["id": id, "type": type, "name": id]
        if let landscapePosterUrl {
            payload["landscapePosterUrl"] = landscapePosterUrl
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(NuvioMeta.self, from: data)
    }

    func testWatchedBadgeUsesCheckmarkForFirstWatchAndCountsForRepeats() {
        L10n.reload(languageTag: "en")

        let firstWatch = WatchedCheckmarkPresentation(watchCount: 1)
        XCTAssertEqual(firstWatch.content, .checkmark)
        XCTAssertEqual(firstWatch.accessibilityLabel, "Watched")

        let secondWatch = WatchedCheckmarkPresentation(watchCount: 2)
        XCTAssertEqual(secondWatch.content, .count(2))
        XCTAssertEqual(secondWatch.accessibilityLabel, "Watched 2 times")

        let thirdWatch = WatchedCheckmarkPresentation(watchCount: 3)
        XCTAssertEqual(thirdWatch.content, .count(3))
        XCTAssertEqual(thirdWatch.accessibilityLabel, "Watched 3 times")

        let doubleDigitCount = WatchedCheckmarkPresentation(watchCount: 12)
        XCTAssertEqual(doubleDigitCount.content, .count(12))
        XCTAssertEqual(doubleDigitCount.accessibilityLabel, "Watched 12 times")
    }

    @MainActor
    func testWatchedBadgeDecisionCacheCanReplaceCheckmarkCountWithoutBooleanChange() {
        let cache = CatalogWatchedMetadataCache.shared
        let key = "badge-count-test-\(UUID().uuidString)"

        cache.setDecision(1, for: key)
        XCTAssertEqual(cache.cachedDecision(for: key), 1)

        cache.setDecision(2, for: key)
        XCTAssertEqual(cache.cachedDecision(for: key), 2)
    }

    func testIDOnlyMovieBadgePreservesKnownRepeatCountWithoutMetadata() throws {
        let movie = try title("raw-movie-id")
        let source = TraktWatchProgressSource.nuvioSync.rawValue
        let snapshot = WatchedSnapshot(
            items: [
                WatchedStoreItem(
                    meta: movie,
                    watchedAt: Date(timeIntervalSince1970: 1),
                    sources: [source],
                    watchCountsBySource: [source: 2]
                )
            ],
            source: .nuvioSync
        )

        let count = CatalogWatchedBadgeCountResolver.movieWatchCount(
            snapshot: snapshot,
            metaId: movie.id,
            type: movie.type,
            resolvedMeta: nil
        )

        XCTAssertEqual(count, 2)
    }

    func testIDOnlyMovieBadgeSelectsActiveCountAfterCombiningResolvedAliases() {
        let rawMovie = NuvioMeta(id: "raw-movie-id", name: "Raw Movie", type: "movie")
        let resolvedMovie = NuvioMeta(
            id: "canonical-movie-id",
            name: "Canonical Movie",
            imdbId: "tt1234567",
            type: "movie"
        )
        let trakt = TraktWatchProgressSource.trakt.rawValue
        let nuvio = TraktWatchProgressSource.nuvioSync.rawValue
        let snapshot = WatchedSnapshot(
            items: [
                WatchedStoreItem(
                    meta: rawMovie,
                    watchedAt: Date(timeIntervalSince1970: 1),
                    sources: [trakt],
                    watchCountsBySource: [trakt: 5]
                ),
                WatchedStoreItem(
                    meta: resolvedMovie,
                    watchedAt: Date(timeIntervalSince1970: 2),
                    sources: [nuvio],
                    watchCountsBySource: [nuvio: 2]
                )
            ],
            source: .nuvioSync,
            additionalVisibleSources: [.trakt]
        )

        let count = CatalogWatchedBadgeCountResolver.movieWatchCount(
            snapshot: snapshot,
            metaId: rawMovie.id,
            type: rawMovie.type,
            resolvedMeta: resolvedMovie
        )

        XCTAssertEqual(count, 2)
    }

    private func activateHomeVisibilityProfile() -> (id: String, suite: UserDefaults) {
        let id = "home-visibility-\(UUID().uuidString)"
        let suiteName = "nuvio.tv.profile.settings.\(id)"
        let suite = UserDefaults(suiteName: suiteName)!
        ProfileSettings.setActiveProfile(id, isPrimary: false)
        CollectionsStore.setActiveProfile(id)
        HomeCatalogPayloadStore.removeAll(in: suite, profileID: id)
        TVHomeCatalogOrder.invalidateSnapshotCache()
        return (id, suite)
    }

    private func clearHomeVisibilityProfile(_ profile: (id: String, suite: UserDefaults)) {
        TVHomeCatalogOrder.clearOrder()
        HomeCatalogPayloadStore.removeAll(in: profile.suite, profileID: profile.id)
        LargePayloadStore.remove(
            key: "nuvio.tv.collections.json.\(profile.id)",
            directory: "CollectionsStore"
        )
        LargePayloadStore.remove(
            key: "nuvio.tv.collections.lastPulledIds.\(profile.id)",
            directory: "CollectionsStore"
        )
        TVHomeCatalogOrder.invalidateSnapshotCache()
        CollectionsStore.setActiveProfile(nil)
        ProfileSettings.clearActiveProfile()
        profile.suite.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profile.id)")
    }

    /// Home's collection rows take each folder's TV App card style from this Apple TV, by
    /// collection id and folder id, in the active profile's settings.
    func testCollectionRowsTakeEachFoldersTVAppCardStyle() throws {
        let profile = activateHomeVisibilityProfile()
        defer { clearHomeVisibilityProfile(profile) }
        let collectionID = "card-style-collection"
        let payload: [[String: Any]] = [[
            "id": collectionID,
            "title": "Spotlight",
            "folders": [
                ["id": "a", "title": "A", "tileShape": "LANDSCAPE", "sources": [[String: Any]]()],
                ["id": "b", "title": "B", "tileShape": "LANDSCAPE", "sources": [[String: Any]]()]
            ]
        ]]
        CollectionsStore.applyRemote(try JSONSerialization.data(withJSONObject: payload))
        CollectionTVAppCardStyles.setStyles(["a": .featured], collectionID: collectionID, profileID: profile.id)

        let section = try XCTUnwrap(TVHomeStore.loadCollectionSections().first {
            $0.id == "\(TVHomeSection.collectionIdPrefix)\(collectionID)"
        })
        XCTAssertEqual(section.collectionFolders.map(\.tvAppCardStyle), [.featured, nil])
        XCTAssertEqual(section.collectionFolders.map(\.tileShape), [.landscape, .landscape])
    }

    private func applyFolderSource(
        parentID: String,
        addonIdentifier: String,
        contentType: String,
        catalogID: String
    ) throws {
        let payload: [[String: Any]] = [[
            "id": parentID,
            "title": "Parent",
            "folders": [[
                "id": "folder",
                "title": "Folder",
                "sources": [[
                    "provider": "addon",
                    "addonId": addonIdentifier,
                    "type": contentType,
                    "catalogId": catalogID
                ]]
            ]]
        ]]
        CollectionsStore.applyRemote(try JSONSerialization.data(withJSONObject: payload))
    }

    private func snapshotRow(
        addonID: String = "example.addon",
        type: String = "movie",
        catalogID: String = "popular",
        manifestURL: String? = "https://example.com/manifest.json",
        manifestShowInHome: Bool? = nil
    ) -> TVHomeCatalogOrder.SnapshotRow {
        TVHomeCatalogOrder.SnapshotRow(
            id: "addon_\(addonID)_\(type)_\(catalogID)",
            title: "Popular",
            addonName: "Example Addon",
            addonId: addonID,
            contentType: type,
            catalogId: catalogID,
            manifestURL: manifestURL,
            manifestShowInHome: manifestShowInHome,
            settingsKey: TVHomeCatalogOrder.catalogSettingsKey(
                addonId: addonID,
                contentType: type,
                catalogId: catalogID
            )
        )
    }

    func testHomeTitleIdentitySurvivesWindowShiftInsertionAndReorder() throws {
        let a = try title("a")
        let b = try title("b")
        let c = try title("c")
        var section = TVHomeSection(id: "provider", title: "Catalog", items: [a, b, b, c])
        XCTAssertEqual(section.items.map(\.id), ["a", "b", "c"])
        let original = TVHomeCardIdentity.materializedTitles(rowID: section.id, items: section.items, indices: [0, 1])
        let shifted = TVHomeCardIdentity.materializedTitles(rowID: section.id, items: section.items, indices: [1, 2])
        XCTAssertEqual(original[1].id, shifted[0].id)
        XCTAssertEqual(shifted[0].id, TVHomeCardIdentity.key(rowID: section.id, item: b))
        section.items = [c, b, a, b]
        let reordered = TVHomeCardIdentity.materializedTitles(rowID: section.id, items: section.items, indices: [1, 2])
        XCTAssertEqual(reordered[0].id, original[1].id)
        section.items.insert(try title("inserted"), at: 0)
        XCTAssertEqual(TVHomeCardIdentity.key(rowID: section.id, item: section.items[2]), original[1].id)
    }

    func testHomeIdentityDistinguishesTypeAndProviderWithoutPayloadCollisions() throws {
        let movie = try title("shared")
        let series = try title("shared", type: "series")
        let section = TVHomeSection(id: "p", title: "Mixed", items: [movie, series, movie])
        XCTAssertEqual(section.items.count, 2)
        XCTAssertNotEqual(TVHomeCardIdentity.key(rowID: "p", item: movie), TVHomeCardIdentity.key(rowID: "p", item: series))
        XCTAssertNotEqual(TVHomeCardIdentity.key(rowID: "p", item: movie), TVHomeCardIdentity.key(rowID: "q", item: movie))
        XCTAssertNotEqual(TVHomeCardIdentity.titleID(try title("bc", type: "a")), TVHomeCardIdentity.titleID(try title("c", type: "ab")))
    }

    func testRestoreKeepsSurvivorAndUsesNearestSlotForRemovedTitle() {
        let row = TVHomeFocusRow(id: "row", keys: ["row\u{1}a", "row\u{1}c"])
        XCTAssertEqual(TVHomeFocusRestoration.target(saved: row.keys[1], rows: [row], preferredIndex: 0), row.keys[1])
        XCTAssertEqual(TVHomeFocusRestoration.target(saved: "row\u{1}removed", rows: [row], preferredIndex: 1), row.keys[1])
        XCTAssertEqual(TVHomeFocusRestoration.target(saved: "row\u{1}removed", rows: [row], preferredIndex: 99), row.keys[1])
        XCTAssertEqual(TVHomeFocusRestoration.target(saved: "gone\u{1}a", rows: [row], preferredIndex: 0), row.keys[0])
        XCTAssertNil(TVHomeFocusRestoration.target(saved: row.keys[0], rows: [], preferredIndex: 0))
    }

    func testRestoreRestoresLoadedTitleFromPlaceholderKey() {
        let rowID = "top-picks-movies"
        let placeholderKey = TVHomeCardIdentity.placeholderKey(rowID: rowID, index: 1)
        let loadedRow = TVHomeFocusRow(id: rowID, keys: [
            "\(rowID)\u{1}title:movie:m1",
            "\(rowID)\u{1}title:movie:m2",
            "\(rowID)\u{1}title:movie:m3"
        ])
        XCTAssertEqual(
            TVHomeFocusRestoration.target(saved: placeholderKey, rows: [loadedRow], preferredIndex: 1),
            "\(rowID)\u{1}title:movie:m2"
        )
    }

    func testRestoreSupportsRowIDsContainingSeparators() {
        let row = TVHomeFocusRow(id: "row\u{1}nested", keys: ["row\u{1}nested\u{1}b"])
        let other = TVHomeFocusRow(id: "row", keys: ["row\u{1}a"])
        XCTAssertEqual(TVHomeFocusRestoration.target(saved: "row\u{1}nested\u{1}removed", rows: [other, row], preferredIndex: 0), row.keys[0])
    }

    func testRestoreLeftPredecessorUsesHorizontalShelfOrder() {
        let keys = ["card-0", "card-1", "card-2"]
        XCTAssertEqual(
            TVHomeRestoreLeftNeighbor.predecessor(of: "card-2", in: keys, layout: .horizontal),
            "card-1"
        )
    }

    func testRestoreLeftPredecessorStopsAtFirstCard() {
        let keys = ["card-0", "card-1", "card-2"]
        XCTAssertNil(
            TVHomeRestoreLeftNeighbor.predecessor(of: "card-0", in: keys, layout: .horizontal)
        )
    }

    func testGridRestoreLeftPredecessorStopsAtSevenColumnBoundary() {
        let keys = (0...15).map { "card-\($0)" }
        XCTAssertNil(
            TVHomeRestoreLeftNeighbor.predecessor(of: "card-7", in: keys, layout: .grid(columns: 7))
        )
        XCTAssertEqual(
            TVHomeRestoreLeftNeighbor.predecessor(of: "card-8", in: keys, layout: .grid(columns: 7)),
            "card-7"
        )
    }

    func testHorizontalGridRestoreUsesFixedRowCount() {
        let keys = (0...8).map { "card-\($0)" }
        XCTAssertNil(
            TVHomeRestoreLeftNeighbor.predecessor(of: "card-2", in: keys, layout: .horizontalGrid(rows: 3))
        )
        XCTAssertEqual(
            TVHomeRestoreLeftNeighbor.predecessor(of: "card-3", in: keys, layout: .horizontalGrid(rows: 3)),
            "card-0"
        )
    }

    func testGridAndHorizontalShelvesHandleTheSameColumnBoundaryDifferently() {
        let keys = (0...15).map { "card-\($0)" }
        XCTAssertEqual(
            TVHomeRestoreLeftNeighbor.predecessor(of: "card-7", in: keys, layout: .horizontal),
            "card-6"
        )
        XCTAssertNil(
            TVHomeRestoreLeftNeighbor.predecessor(of: "card-7", in: keys, layout: .grid(columns: 7))
        )
    }

    func testOverlayReturnCompletesOnlyForTheCardTheRestoreTargets() {
        let rowID = "popular-movies"
        let target = "\(rowID)\u{1}title:movie:m5"
        let neighbour = "\(rowID)\u{1}title:movie:m4"

        // The restored card may complete the return through either marker.
        XCTAssertTrue(TVHomeOverlayFocusRestore.isTarget(target, restoringCardID: target, lockedCardID: target))
        XCTAssertTrue(TVHomeOverlayFocusRestore.isTarget(target, restoringCardID: target, lockedCardID: nil))
        XCTAssertTrue(TVHomeOverlayFocusRestore.isTarget(target, restoringCardID: nil, lockedCardID: target))

        // A neighbouring card that wins native focus mid-transition must not
        // be accepted while the lock is held, or the return lands on it and the
        // retries that would re-assert the target are cancelled.
        XCTAssertFalse(TVHomeOverlayFocusRestore.isTarget(neighbour, restoringCardID: target, lockedCardID: target))
        XCTAssertFalse(TVHomeOverlayFocusRestore.isTarget(target, restoringCardID: nil, lockedCardID: nil))
        XCTAssertFalse(TVHomeOverlayFocusRestore.isTarget(neighbour, restoringCardID: nil, lockedCardID: nil))
    }

    func testOverlayReturnRequiresNativeFocusAcknowledgementToComplete() {
        let target = "popular-movies\u{1}title:movie:m5"
        let neighbour = "popular-movies\u{1}title:movie:m4"

        XCTAssertFalse(TVHomeOverlayFocusRestore.canComplete(
            target,
            restoringCardID: target,
            lockedCardID: target
        ))
        XCTAssertFalse(TVHomeOverlayFocusRestore.canComplete(
            target,
            restoringCardID: target,
            lockedCardID: target,
            acknowledgedNativeCardID: neighbour
        ))
        XCTAssertFalse(TVHomeOverlayFocusRestore.canComplete(
            neighbour,
            restoringCardID: target,
            lockedCardID: target,
            acknowledgedNativeCardID: neighbour
        ))
        XCTAssertTrue(TVHomeOverlayFocusRestore.canComplete(
            target,
            restoringCardID: target,
            lockedCardID: target,
            acknowledgedNativeCardID: target
        ))
        XCTAssertFalse(TVHomeOverlayFocusRestore.canComplete(
            target,
            restoringCardID: nil,
            lockedCardID: nil,
            acknowledgedNativeCardID: target
        ))
    }

    func testVisibleOverlayDismissalRestoreSkipsTabSwitchesWithNoVisibleOverlay() {
        // Initial state: no visible overlay was presented while Home was active.
        XCTAssertFalse(TVHomeOverlayFocusRestore.shouldRestoreVisibleOverlayDismissal(
            visiblePresentationID: 0,
            restoredPresentationID: nil,
            hasCapturedRestoreCard: false
        ))

        // Tab switch neutralized the prior visible presentation ID.
        XCTAssertFalse(TVHomeOverlayFocusRestore.shouldRestoreVisibleOverlayDismissal(
            visiblePresentationID: 2,
            restoredPresentationID: 2,
            hasCapturedRestoreCard: false
        ))

        // Real visible overlay presented while Home was active.
        XCTAssertTrue(TVHomeOverlayFocusRestore.shouldRestoreVisibleOverlayDismissal(
            visiblePresentationID: 2,
            restoredPresentationID: 1,
            hasCapturedRestoreCard: false
        ))
        XCTAssertTrue(TVHomeOverlayFocusRestore.shouldRestoreVisibleOverlayDismissal(
            visiblePresentationID: 0,
            restoredPresentationID: nil,
            hasCapturedRestoreCard: true
        ))
    }

    func testTwoStepBackToggleReturnsToRowBeginningThenMovesToContinueWatchingWithoutAffectingHorizontalScroll() {
        let cwSectionID = TVHomeSection.continueWatchingId
        let cwFirstCardKey = "\(cwSectionID)\u{1}title:movie:cw0"
        let cwTargetCardKey = "\(cwSectionID)\u{1}title:movie:cw3"

        let catalogSectionID = "popular-movies"
        let catalogFirstCardKey = "\(catalogSectionID)\u{1}title:movie:m0"
        let catalogFocusedCardKey = "\(catalogSectionID)\u{1}title:movie:m5"

        // First press: user is at index 5 of popular-movies (not at the beginning).
        // Must return to the beginning of the current row (catalogFirstCardKey).
        let step1 = TVHomeBackNavigation.determineAction(
            focusedCardID: catalogFocusedCardKey,
            currentSectionID: catalogSectionID,
            currentRowFirstCardKey: catalogFirstCardKey,
            currentRowScrollIndex: 5,
            isGridHeroFocused: false,
            hasGridHero: false,
            continueWatchingOrTopSectionID: cwSectionID,
            continueWatchingOrTopTargetCardKey: cwTargetCardKey
        )
        XCTAssertEqual(
            step1,
            .returnToRowBeginning(sectionID: catalogSectionID, cardKey: catalogFirstCardKey)
        )

        // Second press: user is now at the beginning of popular-movies (index 0).
        // Must move to Continue Watching without resetting its horizontal scroll (targeting cwTargetCardKey at index 3).
        let step2 = TVHomeBackNavigation.determineAction(
            focusedCardID: catalogFirstCardKey,
            currentSectionID: catalogSectionID,
            currentRowFirstCardKey: catalogFirstCardKey,
            currentRowScrollIndex: 0,
            isGridHeroFocused: false,
            hasGridHero: false,
            continueWatchingOrTopSectionID: cwSectionID,
            continueWatchingOrTopTargetCardKey: cwTargetCardKey
        )
        XCTAssertEqual(
            step2,
            .moveToContinueWatchingOrTop(sectionID: cwSectionID, cardKey: cwTargetCardKey)
        )

        // Once at Continue Watching at index 3 (scrolled):
        // Press 3 returns to the beginning of Continue Watching (index 0).
        let step3 = TVHomeBackNavigation.determineAction(
            focusedCardID: cwTargetCardKey,
            currentSectionID: cwSectionID,
            currentRowFirstCardKey: cwFirstCardKey,
            currentRowScrollIndex: 3,
            isGridHeroFocused: false,
            hasGridHero: false,
            continueWatchingOrTopSectionID: cwSectionID,
            continueWatchingOrTopTargetCardKey: cwTargetCardKey
        )
        XCTAssertEqual(
            step3,
            .returnToRowBeginning(sectionID: cwSectionID, cardKey: cwFirstCardKey)
        )

        // Press 4: user is at the beginning of Continue Watching (index 0).
        // Must exit to sidebar.
        let step4 = TVHomeBackNavigation.determineAction(
            focusedCardID: cwFirstCardKey,
            currentSectionID: cwSectionID,
            currentRowFirstCardKey: cwFirstCardKey,
            currentRowScrollIndex: 0,
            isGridHeroFocused: false,
            hasGridHero: false,
            continueWatchingOrTopSectionID: cwSectionID,
            continueWatchingOrTopTargetCardKey: cwFirstCardKey
        )
        XCTAssertEqual(step4, .exitToSidebar)
    }

    func testTwoStepBackToggleWhenAlreadyAtBeginningOfCatalogRowMovesDirectlyToContinueWatching() {
        let cwSectionID = TVHomeSection.continueWatchingId
        let cwTargetCardKey = "\(cwSectionID)\u{1}title:movie:cw2"

        let catalogSectionID = "trending"
        let catalogFirstCardKey = "\(catalogSectionID)\u{1}title:movie:t0"

        // User is already at index 0 of trending. Press immediately moves to Continue Watching.
        let action = TVHomeBackNavigation.determineAction(
            focusedCardID: catalogFirstCardKey,
            currentSectionID: catalogSectionID,
            currentRowFirstCardKey: catalogFirstCardKey,
            currentRowScrollIndex: 0,
            isGridHeroFocused: false,
            hasGridHero: false,
            continueWatchingOrTopSectionID: cwSectionID,
            continueWatchingOrTopTargetCardKey: cwTargetCardKey
        )
        XCTAssertEqual(
            action,
            .moveToContinueWatchingOrTop(sectionID: cwSectionID, cardKey: cwTargetCardKey)
        )
    }

    func testBackToggleWithGridHeroMovesToHeroThenExitsToSidebar() {
        let topSectionID = "trending"
        let topFirstCardKey = "\(topSectionID)\u{1}title:movie:t0"

        // User is at beginning of top section, with Grid Hero active.
        let step1 = TVHomeBackNavigation.determineAction(
            focusedCardID: topFirstCardKey,
            currentSectionID: topSectionID,
            currentRowFirstCardKey: topFirstCardKey,
            currentRowScrollIndex: 0,
            isGridHeroFocused: false,
            hasGridHero: true,
            continueWatchingOrTopSectionID: topSectionID,
            continueWatchingOrTopTargetCardKey: topFirstCardKey
        )
        XCTAssertEqual(step1, .focusGridHero)

        // User is on Grid Hero. Next Back exits to sidebar.
        let step2 = TVHomeBackNavigation.determineAction(
            focusedCardID: nil,
            currentSectionID: nil,
            currentRowFirstCardKey: nil,
            currentRowScrollIndex: 0,
            isGridHeroFocused: true,
            hasGridHero: true,
            continueWatchingOrTopSectionID: topSectionID,
            continueWatchingOrTopTargetCardKey: topFirstCardKey
        )
        XCTAssertEqual(step2, .exitToSidebar)
    }

    func testBackToggleWhenScrolledFarHorizontallyReturnsToFirstCardInRow() {
        let cwSectionID = TVHomeSection.continueWatchingId
        let cwTargetCardKey = "\(cwSectionID)\u{1}title:movie:cw0"

        let catalogSectionID = "popular-movies"
        let catalogFirstCardKey = "\(catalogSectionID)\u{1}title:movie:m0"
        let farScrolledCardKey = "\(catalogSectionID)\u{1}title:movie:m18"

        // User is scrolled far horizontally (e.g. index 18) in the catalog row.
        // First back press MUST return to the first card in the row (index 0).
        let step1 = TVHomeBackNavigation.determineAction(
            focusedCardID: farScrolledCardKey,
            currentSectionID: catalogSectionID,
            currentRowFirstCardKey: catalogFirstCardKey,
            currentRowScrollIndex: 18,
            isGridHeroFocused: false,
            hasGridHero: false,
            continueWatchingOrTopSectionID: cwSectionID,
            continueWatchingOrTopTargetCardKey: cwTargetCardKey
        )
        XCTAssertEqual(
            step1,
            .returnToRowBeginning(sectionID: catalogSectionID, cardKey: catalogFirstCardKey)
        )

        // Focus restoration targets catalogFirstCardKey via focus restriction,
        // which forces row materialization and scrollIndex alignment to 0.
        // Second press: user is now at index 0 of the row. Back moves to Continue Watching.
        let step2 = TVHomeBackNavigation.determineAction(
            focusedCardID: catalogFirstCardKey,
            currentSectionID: catalogSectionID,
            currentRowFirstCardKey: catalogFirstCardKey,
            currentRowScrollIndex: 0,
            isGridHeroFocused: false,
            hasGridHero: false,
            continueWatchingOrTopSectionID: cwSectionID,
            continueWatchingOrTopTargetCardKey: cwTargetCardKey
        )
        XCTAssertEqual(
            step2,
            .moveToContinueWatchingOrTop(sectionID: cwSectionID, cardKey: cwTargetCardKey)
        )
    }

    func testFolderDuplicatesCollapseBeforeLayoutAndRetainIdentityAfterReordering() throws {
        let decoded = try JSONDecoder().decode(NuvioCollectionFolder.self, from: Data(#"{"id":"folder","title":"Folder"}"#.utf8))
        let first = TVCollectionFolderItem(collectionId: "one", folder: decoded, sources: [])
        let second = TVCollectionFolderItem(collectionId: "two", folder: decoded, sources: [])
        var section = TVHomeSection(id: "folders", title: "Folders", items: [], collectionFolders: [first, first, second])
        XCTAssertEqual(section.collectionFolders.count, 2)
        let key = TVHomeCardIdentity.folderKey(rowID: section.id, folder: second)
        section.collectionFolders = [second, first, second]
        XCTAssertEqual(section.collectionFolders.count, 2)
        XCTAssertEqual(TVHomeCardIdentity.folderKey(rowID: section.id, folder: section.collectionFolders[0]), key)
    }

    func testContinueWatchingVisibleSetting() {
        XCTAssertEqual(SettingsKey.continueWatchingVisible, "nuvio.tv.settings.layout.continueWatchingVisible")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.continueWatchingVisible))

        let defaults = UserDefaults(suiteName: "ContinueWatchingVisibleTestsDefaults")!
        defaults.removePersistentDomain(forName: "ContinueWatchingVisibleTestsDefaults")

        // Default should be true (on)
        let isVisibleDefault = defaults.object(forKey: SettingsKey.continueWatchingVisible) as? Bool ?? true
        XCTAssertTrue(isVisibleDefault)

        // Can be toggled to false
        defaults.set(false, forKey: SettingsKey.continueWatchingVisible)
        XCTAssertFalse(defaults.bool(forKey: SettingsKey.continueWatchingVisible))

        // Can be toggled back to true
        defaults.set(true, forKey: SettingsKey.continueWatchingVisible)
        XCTAssertTrue(defaults.bool(forKey: SettingsKey.continueWatchingVisible))
    }

    func testFullscreenHeroBackdropSettingsKeyDefined() {
        XCTAssertEqual(SettingsKey.fullscreenHeroBackdrop, "nuvio.tv.settings.layout.fullscreenHeroBackdrop")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.fullscreenHeroBackdrop))
    }

    func testFullscreenHeroBackdropDefaultIsTrue() {
        let defaults = UserDefaults(suiteName: "HomeLayoutSettingsTestsDefaults")!
        defaults.removePersistentDomain(forName: "HomeLayoutSettingsTestsDefaults")

        // Default should be on (true)
        let isFullscreenDefault = defaults.object(forKey: SettingsKey.fullscreenHeroBackdrop) as? Bool ?? true
        XCTAssertTrue(isFullscreenDefault)

        // Can be toggled to false
        defaults.set(false, forKey: SettingsKey.fullscreenHeroBackdrop)
        XCTAssertFalse(defaults.bool(forKey: SettingsKey.fullscreenHeroBackdrop))

        // Can be toggled back to true
        defaults.set(true, forKey: SettingsKey.fullscreenHeroBackdrop)
        XCTAssertTrue(defaults.bool(forKey: SettingsKey.fullscreenHeroBackdrop))
    }

    func testLocalizationStringsExist() {
        let title = L10n.string("layout_fullscreen_hero_backdrop", fallback: "Fullscreen Hero Backdrop")
        let subtitle = L10n.string("layout_fullscreen_hero_backdrop_sub", fallback: "Expand the hero backdrop to fill the entire screen.")
        XCTAssertFalse(title.isEmpty)
        XCTAssertFalse(subtitle.isEmpty)

        L10n.reload(languageTag: "en")
        XCTAssertEqual(L10n.string("layout_fullscreen_hero_backdrop", fallback: "Fullscreen Hero Backdrop"), "Fullscreen Hero Backdrop")
        XCTAssertEqual(L10n.string("layout_fullscreen_hero_backdrop_sub", fallback: "Expand the hero backdrop to fill the entire screen."), "Expand the hero backdrop to fill the entire screen.")
    }

    func testCatalogAddonNamesSetting() {
        XCTAssertEqual(SettingsKey.catalogAddonNames, "nuvio.tv.settings.layout.catalogAddonNames")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.catalogAddonNames))

        let defaults = UserDefaults(suiteName: "CatalogAddonNamesTestsDefaults")!
        defaults.removePersistentDomain(forName: "CatalogAddonNamesTestsDefaults")

        // Default should be true
        let isAddonNamesDefault = defaults.object(forKey: SettingsKey.catalogAddonNames) as? Bool ?? true
        XCTAssertTrue(isAddonNamesDefault)

        defaults.set(false, forKey: SettingsKey.catalogAddonNames)
        XCTAssertFalse(defaults.bool(forKey: SettingsKey.catalogAddonNames))
    }

    func testLandscapePostersSetting() {
        XCTAssertEqual(SettingsKey.landscapePosters, "nuvio.tv.settings.layout.landscapePosters")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.landscapePosters))

        let defaults = UserDefaults(suiteName: "LandscapePostersTestsDefaults")!
        defaults.removePersistentDomain(forName: "LandscapePostersTestsDefaults")

        // Default should be false
        let isLandscapeDefault = defaults.object(forKey: SettingsKey.landscapePosters) as? Bool ?? false
        XCTAssertFalse(isLandscapeDefault)

        defaults.set(true, forKey: SettingsKey.landscapePosters)
        XCTAssertTrue(defaults.bool(forKey: SettingsKey.landscapePosters))

        defaults.set(false, forKey: SettingsKey.landscapePosters)
        XCTAssertFalse(defaults.bool(forKey: SettingsKey.landscapePosters))
    }

    func testContinueWatchingLandscapeSetting() {
        XCTAssertEqual(SettingsKey.continueWatchingLandscape, "nuvio.tv.settings.layout.continueWatchingLandscape")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.continueWatchingLandscape))

        let defaults = UserDefaults(suiteName: "ContinueWatchingLandscapeTestsDefaults")!
        defaults.removePersistentDomain(forName: "ContinueWatchingLandscapeTestsDefaults")

        // Default should be false
        let isCWLandscapeDefault = defaults.object(forKey: SettingsKey.continueWatchingLandscape) as? Bool ?? false
        XCTAssertFalse(isCWLandscapeDefault)

        defaults.set(true, forKey: SettingsKey.continueWatchingLandscape)
        XCTAssertTrue(defaults.bool(forKey: SettingsKey.continueWatchingLandscape))

        defaults.set(false, forKey: SettingsKey.continueWatchingLandscape)
        XCTAssertFalse(defaults.bool(forKey: SettingsKey.continueWatchingLandscape))
    }

    func testTVCatalogRowEquatableChecksShowAddonName() {
        let rowWithAddonName = TVCatalogRow(
            id: "catalog-1",
            title: "Popular Movies",
            addonName: "Cinemeta",
            showAddonName: true,
            horizontalEdgeInset: 40,
            items: [],
            initialFocusCardKey: nil,
            landscapeFocusedId: nil,
            onInitialFocusRequested: {},
            onFocus: { _ in },
            onBlur: { _ in },
            onApproachEnd: { _ in },
            onSelect: { _ in }
        )

        let rowWithoutAddonName = TVCatalogRow(
            id: "catalog-1",
            title: "Popular Movies",
            addonName: "Cinemeta",
            showAddonName: false,
            horizontalEdgeInset: 40,
            items: [],
            initialFocusCardKey: nil,
            landscapeFocusedId: nil,
            onInitialFocusRequested: {},
            onFocus: { _ in },
            onBlur: { _ in },
            onApproachEnd: { _ in },
            onSelect: { _ in }
        )

        let rowIdentical = TVCatalogRow(
            id: "catalog-1",
            title: "Popular Movies",
            addonName: "Cinemeta",
            showAddonName: true,
            horizontalEdgeInset: 40,
            items: [],
            initialFocusCardKey: nil,
            landscapeFocusedId: nil,
            onInitialFocusRequested: {},
            onFocus: { _ in },
            onBlur: { _ in },
            onApproachEnd: { _ in },
            onSelect: { _ in }
        )

        // Equatable must be false when showAddonName differs so SwiftUI invalidates and re-renders the row
        XCTAssertNotEqual(rowWithAddonName, rowWithoutAddonName)
        // Equatable must be true when all properties match
        XCTAssertEqual(rowWithAddonName, rowIdentical)
    }

    func testTVCatalogRowEquatableChecksExplicitTileShape() {
        let rowPortrait = TVCatalogRow(
            id: "catalog-1",
            title: "Popular Movies",
            addonName: "Cinemeta",
            showAddonName: true,
            horizontalEdgeInset: 40,
            items: [],
            initialFocusCardKey: nil,
            landscapeFocusedId: nil,
            explicitTileShape: .poster,
            onInitialFocusRequested: {},
            onFocus: { _ in },
            onBlur: { _ in },
            onApproachEnd: { _ in },
            onSelect: { _ in }
        )

        let rowLandscape = TVCatalogRow(
            id: "catalog-1",
            title: "Popular Movies",
            addonName: "Cinemeta",
            showAddonName: true,
            horizontalEdgeInset: 40,
            items: [],
            initialFocusCardKey: nil,
            landscapeFocusedId: nil,
            explicitTileShape: .landscape,
            onInitialFocusRequested: {},
            onFocus: { _ in },
            onBlur: { _ in },
            onApproachEnd: { _ in },
            onSelect: { _ in }
        )

        XCTAssertNotEqual(rowPortrait, rowLandscape)
    }

    func testPosterCardEquatableChecksCardIndex() throws {
        let meta = try title("item1")
        let cardAt0 = PosterCard(meta: meta, cardIndex: 0) {}
        let cardAt1 = PosterCard(meta: meta, cardIndex: 1) {}
        let cardAt0Again = PosterCard(meta: meta, cardIndex: 0) {}

        XCTAssertNotEqual(cardAt0, cardAt1)
        XCTAssertEqual(cardAt0, cardAt0Again)
    }

    func testPosterCardEquatableChecksLandscapePosterURL() throws {
        let withoutLandscape = PosterCard(meta: try title("item1")) {}
        let withLandscape = PosterCard(meta: try title("item1", landscapePosterUrl: "https://example.com/landscape.jpg")) {}
        let withChangedLandscape = PosterCard(meta: try title("item1", landscapePosterUrl: "https://example.com/changed-landscape.jpg")) {}
        let withoutLandscapeAgain = PosterCard(meta: try title("item1")) {}

        XCTAssertEqual(withoutLandscape, withoutLandscapeAgain)
        XCTAssertNotEqual(withoutLandscape, withLandscape)
        XCTAssertNotEqual(withLandscape, withChangedLandscape)
        XCTAssertNotEqual(withLandscape, withoutLandscapeAgain)
    }

    func testPosterCardEquatableChecksCustomPosterScreen() throws {
        let meta = try title("item1")
        let homeCard = PosterCard(meta: meta, customPosterScreen: .home) {}
        let searchCard = PosterCard(meta: meta, customPosterScreen: .search) {}

        XCTAssertNotEqual(homeCard, searchCard)
    }

    func testTVCatalogRowEquatableChecksLandscapePosterURL() throws {
        func row(item: NuvioMeta) -> TVCatalogRow {
            TVCatalogRow(
                id: "catalog-1",
                title: "Popular Movies",
                horizontalEdgeInset: 40,
                items: [item],
                initialFocusCardKey: nil,
                landscapeFocusedId: nil,
                onInitialFocusRequested: {},
                onFocus: { _ in },
                onBlur: { _ in },
                onApproachEnd: { _ in },
                onSelect: { _ in }
            )
        }

        let withoutLandscape = row(item: try title("item1"))
        let withLandscape = row(item: try title("item1", landscapePosterUrl: "https://example.com/landscape.jpg"))
        let withChangedLandscape = row(item: try title("item1", landscapePosterUrl: "https://example.com/changed-landscape.jpg"))
        let withoutLandscapeAgain = row(item: try title("item1"))

        XCTAssertEqual(withoutLandscape, withoutLandscapeAgain)
        XCTAssertNotEqual(withoutLandscape, withLandscape)
        XCTAssertNotEqual(withLandscape, withChangedLandscape)
        XCTAssertNotEqual(withLandscape, withoutLandscapeAgain)
    }

    func testTVCatalogRowEquatableChecksCustomPosterScreen() {
        func row(screen: CustomPosterScreen) -> TVCatalogRow {
            TVCatalogRow(
                id: "catalog-1",
                customPosterScreen: screen,
                title: "Popular Movies",
                horizontalEdgeInset: 40,
                items: [],
                initialFocusCardKey: nil,
                landscapeFocusedId: nil,
                onInitialFocusRequested: {},
                onFocus: { _ in },
                onBlur: { _ in },
                onApproachEnd: { _ in },
                onSelect: { _ in }
            )
        }

        XCTAssertNotEqual(row(screen: .home), row(screen: .search))
    }

    /// Home hands a row back the position it reported (`onScrollIndexChange`) as
    /// `initialScrollIndex`; that alone must not rebuild the row on each move along it.
    func testHomeRowsEquatableIgnoreInitialScrollIndex() throws {
        let first = try title("item1")
        let second = try title("item2")
        func catalogRow(items: [NuvioMeta], scrollIndex: Int) -> TVCatalogRow {
            TVCatalogRow(
                id: "catalog-1",
                title: "Popular Movies",
                horizontalEdgeInset: 40,
                items: items,
                initialScrollIndex: scrollIndex,
                initialFocusCardKey: nil,
                landscapeFocusedId: nil,
                onInitialFocusRequested: {},
                onFocus: { _ in },
                onBlur: { _ in },
                onApproachEnd: { _ in },
                onSelect: { _ in }
            )
        }
        XCTAssertEqual(catalogRow(items: [first, second], scrollIndex: 0), catalogRow(items: [first, second], scrollIndex: 1))
        XCTAssertNotEqual(catalogRow(items: [first, second], scrollIndex: 1), catalogRow(items: [first], scrollIndex: 1))
        XCTAssertNotEqual(catalogRow(items: [first], scrollIndex: 0), catalogRow(items: [second], scrollIndex: 0))

        func loadingRow(title: String, scrollIndex: Int) -> TVLoadingCatalogRow {
            TVLoadingCatalogRow(id: "catalog-1", title: title, initialScrollIndex: scrollIndex)
        }
        XCTAssertEqual(loadingRow(title: "Popular Movies", scrollIndex: 0), loadingRow(title: "Popular Movies", scrollIndex: 3))
        XCTAssertNotEqual(loadingRow(title: "Popular Movies", scrollIndex: 3), loadingRow(title: "Top Movies", scrollIndex: 3))

        let decoded = try JSONDecoder().decode(NuvioCollectionFolder.self, from: Data(#"{"id":"folder","title":"Folder"}"#.utf8))
        let folder = TVCollectionFolderItem(collectionId: "one", folder: decoded, sources: [])
        func folderRow(folders: [TVCollectionFolderItem], scrollIndex: Int) -> TVCollectionFolderRow {
            TVCollectionFolderRow(
                id: "collection-1",
                title: "Collection",
                horizontalEdgeInset: 40,
                folders: folders,
                initialScrollIndex: scrollIndex,
                onScrollIndexChange: { _ in },
                initialFocusCardKey: nil,
                onInitialFocusRequested: {},
                onFocus: { _ in },
                onSelect: { _ in }
            )
        }
        XCTAssertEqual(folderRow(folders: [folder], scrollIndex: 0), folderRow(folders: [folder], scrollIndex: 2))
        XCTAssertNotEqual(folderRow(folders: [folder], scrollIndex: 2), folderRow(folders: [], scrollIndex: 2))
    }

    func testTVCollectionFolderCardEquatableChecksCardIndex() throws {
        let decoded = try JSONDecoder().decode(NuvioCollectionFolder.self, from: Data(#"{"id":"folder","title":"Folder"}"#.utf8))
        let folder = TVCollectionFolderItem(collectionId: "one", folder: decoded, sources: [])
        let cardAt0 = TVCollectionFolderCard(folder: folder, cardIndex: 0) {}
        let cardAt1 = TVCollectionFolderCard(folder: folder, cardIndex: 1) {}
        let cardAt0Again = TVCollectionFolderCard(folder: folder, cardIndex: 0) {}

        XCTAssertNotEqual(cardAt0, cardAt1)
        XCTAssertEqual(cardAt0, cardAt0Again)
    }

    func testPosterCardEquatableInvalidatesCapturedFocusCallbackContext() throws {
        let meta = try title("item1")
        let cardKey = "catalog-1\u{1}item1"
        let neighborKey = "catalog-1\u{1}item2"

        func card(
            key: String = cardKey,
            restriction: String?,
            suppressFocusAnimations: Bool = false
        ) -> PosterCard {
            PosterCard(
                meta: meta,
                externalFocusValue: key,
                smoothFocusAnimations: false,
                allowsFocus: restriction == nil || restriction == key,
                focusCallbackContext: TVCardFocusCallbackContext(
                    restrictFocusToCardKey: restriction,
                    suppressFocusAnimations: suppressFocusAnimations
                )
            ) {}
        }

        let lockedTarget = card(restriction: cardKey)
        let unlockedTarget = card(restriction: nil)
        XCTAssertTrue(lockedTarget.allowsFocus)
        XCTAssertTrue(unlockedTarget.allowsFocus)
        XCTAssertNotEqual(lockedTarget, unlockedTarget)

        let targetAfterLockRetarget = card(restriction: neighborKey)
        XCTAssertFalse(targetAfterLockRetarget.allowsFocus)
        XCTAssertNotEqual(lockedTarget, targetAfterLockRetarget)

        let neighborBeforeRetarget = card(key: neighborKey, restriction: cardKey)
        let neighborAfterRetarget = card(key: neighborKey, restriction: neighborKey)
        XCTAssertFalse(neighborBeforeRetarget.allowsFocus)
        XCTAssertTrue(neighborAfterRetarget.allowsFocus)
        XCTAssertNotEqual(neighborBeforeRetarget, neighborAfterRetarget)

        let suppressed = card(restriction: cardKey, suppressFocusAnimations: true)
        let unsuppressed = card(restriction: cardKey, suppressFocusAnimations: false)
        XCTAssertFalse(suppressed.smoothFocusAnimations)
        XCTAssertFalse(unsuppressed.smoothFocusAnimations)
        XCTAssertTrue(suppressed.allowsFocus)
        XCTAssertTrue(unsuppressed.allowsFocus)
        XCTAssertNotEqual(suppressed, unsuppressed)
    }

    func testTVCollectionFolderCardEquatableInvalidatesCapturedFocusCallbackContext() throws {
        let decoded = try JSONDecoder().decode(NuvioCollectionFolder.self, from: Data(#"{"id":"folder","title":"Folder"}"#.utf8))
        let folder = TVCollectionFolderItem(collectionId: "one", folder: decoded, sources: [])
        let cardKey = "folder-row\u{1}folder"
        let neighborKey = "folder-row\u{1}neighbor"

        func card(
            key: String = cardKey,
            restriction: String?,
            suppressFocusAnimations: Bool = false
        ) -> TVCollectionFolderCard {
            TVCollectionFolderCard(
                folder: folder,
                externalFocusValue: key,
                smoothFocusAnimations: false,
                allowsFocus: restriction == nil || restriction == key,
                focusCallbackContext: TVCardFocusCallbackContext(
                    restrictFocusToCardKey: restriction,
                    suppressFocusAnimations: suppressFocusAnimations
                )
            ) {}
        }

        let lockedTarget = card(restriction: cardKey)
        let unlockedTarget = card(restriction: nil)
        XCTAssertTrue(lockedTarget.allowsFocus)
        XCTAssertTrue(unlockedTarget.allowsFocus)
        XCTAssertNotEqual(lockedTarget, unlockedTarget)

        let targetAfterLockRetarget = card(restriction: neighborKey)
        XCTAssertFalse(targetAfterLockRetarget.allowsFocus)
        XCTAssertNotEqual(lockedTarget, targetAfterLockRetarget)

        let neighborBeforeRetarget = card(key: neighborKey, restriction: cardKey)
        let neighborAfterRetarget = card(key: neighborKey, restriction: neighborKey)
        XCTAssertFalse(neighborBeforeRetarget.allowsFocus)
        XCTAssertTrue(neighborAfterRetarget.allowsFocus)
        XCTAssertNotEqual(neighborBeforeRetarget, neighborAfterRetarget)

        let suppressed = card(restriction: cardKey, suppressFocusAnimations: true)
        let unsuppressed = card(restriction: cardKey, suppressFocusAnimations: false)
        XCTAssertFalse(suppressed.smoothFocusAnimations)
        XCTAssertFalse(unsuppressed.smoothFocusAnimations)
        XCTAssertTrue(suppressed.allowsFocus)
        XCTAssertTrue(unsuppressed.allowsFocus)
        XCTAssertNotEqual(suppressed, unsuppressed)
    }

    func testTVCollectionFolderRowEquatableChecksExternalRestrictionPresence() throws {
        let decoded = try JSONDecoder().decode(NuvioCollectionFolder.self, from: Data(#"{"id":"folder","title":"Folder"}"#.utf8))
        let folder = TVCollectionFolderItem(collectionId: "one", folder: decoded, sources: [])

        func row(restriction: String?) -> TVCollectionFolderRow {
            TVCollectionFolderRow(
                id: "folder-row",
                title: "Folders",
                horizontalEdgeInset: 40,
                folders: [folder],
                initialScrollIndex: 0,
                onScrollIndexChange: { _ in },
                initialFocusCardKey: nil,
                restrictFocusToCardKey: restriction,
                onInitialFocusRequested: {},
                onFocus: { _ in },
                onSelect: { _ in }
            )
        }

        XCTAssertNotEqual(row(restriction: "another-row\u{1}one"), row(restriction: nil))
        XCTAssertEqual(row(restriction: "another-row\u{1}one"), row(restriction: "another-row\u{1}two"))
    }

    func testClearCatalogOrder() {
        let order = ["addon_1", "addon_2"]
        let orderData = try! JSONEncoder().encode(order)
        _ = HomeCatalogPayloadStore.write(orderData, forKey: SettingsKey.homeCatalogOrder)
        let deletedData = try! JSONEncoder().encode(["deleted_key"])
        _ = HomeCatalogPayloadStore.write(deletedData, forKey: SettingsKey.homeCatalogDeleted)

        TVHomeCatalogOrder.clearOrder()

        XCTAssertNil(HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogOrder))
        XCTAssertNil(HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogSyncedOrder))
        XCTAssertNil(HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogDeleted))
        XCTAssertNil(ProfileSettings.current.data(forKey: SettingsKey.homeCatalogTitles))
    }

    @MainActor
    func testClearCachePreservesGeneralSettings() async {
        // Set user preferences
        ProfileSettings.current.set("Charcoal", forKey: SettingsKey.bodyColor)
        ProfileSettings.current.set("RealDebrid", forKey: SettingsKey.debridProvider)
        ProfileSettings.current.set(true, forKey: SettingsKey.fastNavigation)

        // Set catalog order
        let order = ["test_key"]
        let orderData = try! JSONEncoder().encode(order)
        _ = HomeCatalogPayloadStore.write(orderData, forKey: SettingsKey.homeCatalogOrder)

        // Execute clearCache
        await AppCacheManager.clearCache()

        // Verify catalog order is wiped
        XCTAssertNil(HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogOrder))

        // Verify user preferences are preserved
        XCTAssertEqual(ProfileSettings.current.string(forKey: SettingsKey.bodyColor), "Charcoal")
        XCTAssertEqual(ProfileSettings.current.string(forKey: SettingsKey.debridProvider), "RealDebrid")
        XCTAssertTrue(ProfileSettings.current.bool(forKey: SettingsKey.fastNavigation))
    }

    @MainActor
    func testClearCacheEmptiesTheAnimeAnswersAndTheBadgeImages() async throws {
        let caches = try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        let name = "ClearCacheTests-\(UUID().uuidString)"
        let answers = [
            AniListDiskCache().directory,
            TenraiClient.cacheDirectory,
            TenraiClient.cacheDirectory.appendingPathComponent("Official", isDirectory: true),
            KitsuClient.cacheDirectory
        ].map { folder in
            AniListDiskCache(directory: folder).write(Data("answer".utf8), key: name)
            return folder.appendingPathComponent(name)
        }
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).png")
        defer { try? FileManager.default.removeItem(at: source) }
        let pixel = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { $0.fill(CGRect(x: 0, y: 0, width: 4, height: 4)) }
        try XCTUnwrap(pixel.pngData()).write(to: source)
        let badge = await StreamBadgeImageStore.shared.image(for: source)
        XCTAssertNotNil(badge)
        let files = answers + [caches.appendingPathComponent("StreamBadgeImages/\(StreamBadgeImageStore.fileName(for: source))")]
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        for file in files {
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), file.path)
        }

        await AppCacheManager.clearCache()

        for file in files {
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), file.path)
        }
        XCTAssertNil(StreamBadgeImageStore.shared.cachedImage(for: source))
    }

    func testCacheLocalizationStrings() {
        L10n.reload(languageTag: "en")
        XCTAssertEqual(L10n.string("settings_cache_title", fallback: "Cache"), "Cache")
        XCTAssertEqual(L10n.string("settings_clear_cache", fallback: "Clear Cache"), "Clear Cache")
        XCTAssertEqual(L10n.string("action_clearing", fallback: "Clearing…"), "Clearing…")
        XCTAssertEqual(L10n.string("action_cleared", fallback: "Cleared"), "Cleared")
        XCTAssertEqual(L10n.string("action_clear", fallback: "Clear"), "Clear")
    }

    @MainActor
    func testAppCacheManagerPostsNotification() async {
        let expectation = expectation(description: "didClearCacheNotification posted")
        let observer = NotificationCenter.default.addObserver(
            forName: AppCacheManager.didClearCacheNotification,
            object: nil,
            queue: .main
        ) { _ in
            expectation.fulfill()
        }

        await AppCacheManager.clearCache()

        await fulfillment(of: [expectation], timeout: 2.0)
        NotificationCenter.default.removeObserver(observer)
    }

    func testCinemetaEnabledBehavior() {
        let testDefaults = UserDefaults(suiteName: "CinemetaEnabledBehaviorTests")!
        testDefaults.removePersistentDomain(forName: "CinemetaEnabledBehaviorTests")

        // 1. Fresh install / no preferences configured: Cinemeta defaults to true
        XCTAssertTrue(CinemetaCatalogRepository.isCinemetaEnabled(in: testDefaults))

        // 2. Explicitly disabled via SettingsKey.cinemetaDisabled
        CinemetaCatalogRepository.setCinemetaDisabled(true, in: testDefaults)
        XCTAssertFalse(CinemetaCatalogRepository.isCinemetaEnabled(in: testDefaults))
        CinemetaCatalogRepository.setCinemetaDisabled(false, in: testDefaults)
        XCTAssertTrue(CinemetaCatalogRepository.isCinemetaEnabled(in: testDefaults))

        // 3. User has configured/synced addons (e.g., XPerience), but Cinemeta is NOT in preferences:
        let otherAddon = StreamAddonPreference(url: "https://xperience.example/manifest.json", enabled: true)
        let otherAddonData = try! JSONEncoder().encode([otherAddon])
        testDefaults.set(String(data: otherAddonData, encoding: .utf8)!, forKey: SettingsKey.streamAddonManifestStates)
        // Now preferences has XPerience, but not Cinemeta -> Cinemeta must be false
        XCTAssertFalse(CinemetaCatalogRepository.isCinemetaEnabled(in: testDefaults))

        // 4. Cinemeta is explicitly in preferences with enabled = false
        let cinemetaDisabledPref = StreamAddonPreference(url: "https://v3-cinemeta.strem.io/manifest.json", enabled: false)
        let disabledData = try! JSONEncoder().encode([otherAddon, cinemetaDisabledPref])
        testDefaults.set(String(data: disabledData, encoding: .utf8)!, forKey: SettingsKey.streamAddonManifestStates)
        XCTAssertFalse(CinemetaCatalogRepository.isCinemetaEnabled(in: testDefaults))

        // 5. Cinemeta is explicitly in preferences with enabled = true
        let cinemetaEnabledPref = StreamAddonPreference(url: "https://v3-cinemeta.strem.io/manifest.json", enabled: true)
        let enabledData = try! JSONEncoder().encode([otherAddon, cinemetaEnabledPref])
        testDefaults.set(String(data: enabledData, encoding: .utf8)!, forKey: SettingsKey.streamAddonManifestStates)
        XCTAssertTrue(CinemetaCatalogRepository.isCinemetaEnabled(in: testDefaults))
    }

    func testCinemetaMetadataEnabledBehavior() {
        let testDefaults = UserDefaults(suiteName: "CinemetaMetadataEnabledBehaviorTests")!
        testDefaults.removePersistentDomain(forName: "CinemetaMetadataEnabledBehaviorTests")

        // 1. Fresh install / no preferences configured: Cinemeta metadata defaults to true
        XCTAssertTrue(CinemetaCatalogRepository.isCinemetaMetadataEnabled(in: testDefaults))

        // 2. Explicitly disabled via SettingsKey.cinemetaDisabled
        CinemetaCatalogRepository.setCinemetaDisabled(true, in: testDefaults)
        XCTAssertFalse(CinemetaCatalogRepository.isCinemetaMetadataEnabled(in: testDefaults))
        CinemetaCatalogRepository.setCinemetaDisabled(false, in: testDefaults)
        XCTAssertTrue(CinemetaCatalogRepository.isCinemetaMetadataEnabled(in: testDefaults))

        // 3. User has configured/synced addons (e.g., Torrentio), but Cinemeta is NOT in preferences:
        let otherAddon = StreamAddonPreference(url: "https://torrentio.strem.fun/manifest.json", enabled: true)
        let otherAddonData = try! JSONEncoder().encode([otherAddon])
        testDefaults.set(String(data: otherAddonData, encoding: .utf8)!, forKey: SettingsKey.streamAddonManifestStates)
        // Home catalogs Cinemeta is false, BUT metadata resolution remains TRUE
        XCTAssertFalse(CinemetaCatalogRepository.isCinemetaEnabled(in: testDefaults))
        XCTAssertTrue(CinemetaCatalogRepository.isCinemetaMetadataEnabled(in: testDefaults))

        // 4. Cinemeta is explicitly in preferences with enabled = false
        let cinemetaDisabledPref = StreamAddonPreference(url: "https://v3-cinemeta.strem.io/manifest.json", enabled: false)
        let disabledData = try! JSONEncoder().encode([otherAddon, cinemetaDisabledPref])
        testDefaults.set(String(data: disabledData, encoding: .utf8)!, forKey: SettingsKey.streamAddonManifestStates)
        XCTAssertFalse(CinemetaCatalogRepository.isCinemetaMetadataEnabled(in: testDefaults))

        // 5. Cinemeta is explicitly in preferences with enabled = true
        let cinemetaEnabledPref = StreamAddonPreference(url: "https://v3-cinemeta.strem.io/manifest.json", enabled: true)
        let enabledData = try! JSONEncoder().encode([otherAddon, cinemetaEnabledPref])
        testDefaults.set(String(data: enabledData, encoding: .utf8)!, forKey: SettingsKey.streamAddonManifestStates)
        XCTAssertTrue(CinemetaCatalogRepository.isCinemetaMetadataEnabled(in: testDefaults))
    }

    func testMoreLikeThisPreCachingAndMetadataLookup() {
        let relatedMovie = RelatedTitle(
            id: "tt0110912",
            type: "movie",
            name: "Pulp Fiction",
            posterURL: "https://example.com/pulp.jpg",
            year: "1994",
            rating: 8.9,
            overview: "A burger-loving hit man..."
        )
        let asMeta = relatedMovie.asMeta
        XCTAssertEqual(asMeta.id, "tt0110912")
        XCTAssertEqual(asMeta.name, "Pulp Fiction")
        XCTAssertEqual(asMeta.imdbId, "tt0110912")

        let repo = CinemetaCatalogRepository()
        CinemetaCatalogRepository.cacheCatalogMetadata(asMeta)

        let cached = repo.cachedMetadata(for: "tt0110912")
        XCTAssertNotNil(cached)
        XCTAssertEqual(cached?.name, "Pulp Fiction")
        XCTAssertEqual(cached?.releaseInfo, "1994")
    }

    func testTVHomeCatalogOrderSectionKeyMatching() {
        let cinemetaSection = TVHomeSection(
            id: "movie_top",
            title: "Popular Movies",
            items: [],
            contentType: "movie",
            catalogId: "top",
            addonId: "com.linvo.cinemeta",
            addonName: "Cinemeta"
        )
        let xperienceSection = TVHomeSection(
            id: "addon_xperience_series_top",
            title: "XPerience Series",
            items: [],
            contentType: "series",
            catalogId: "top",
            addonId: "xperience",
            addonName: "XPerience"
        )

        // Account synced order: XPerience first, then Cinemeta
        let syncedOrder = ["xperience_series_top", "com.linvo.cinemeta_movie_top"]
        let data = try! JSONEncoder().encode(syncedOrder)
        _ = HomeCatalogPayloadStore.write(data, forKey: SettingsKey.homeCatalogSyncedOrder)
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogOrder)

        let ordered = TVHomeCatalogOrder.apply(to: [cinemetaSection, xperienceSection])
        XCTAssertEqual(ordered.count, 2)
        XCTAssertEqual(ordered[0].id, "addon_xperience_series_top")
        XCTAssertEqual(ordered[1].id, "movie_top")

        // Clean up
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogSyncedOrder)
    }

    func testDisabledAddonSourcesRemainInUserDefaults() {
        let store = ProfileSettings.current
        let previousIDs = store.data(forKey: SettingsKey.homeCatalogDisabledAddonIDs)
        let previousNames = store.data(forKey: SettingsKey.homeCatalogDisabledAddonNames)
        defer {
            if let previousIDs {
                store.set(previousIDs, forKey: SettingsKey.homeCatalogDisabledAddonIDs)
            } else {
                store.removeObject(forKey: SettingsKey.homeCatalogDisabledAddonIDs)
            }
            if let previousNames {
                store.set(previousNames, forKey: SettingsKey.homeCatalogDisabledAddonNames)
            } else {
                store.removeObject(forKey: SettingsKey.homeCatalogDisabledAddonNames)
            }
        }

        TVHomeCatalogOrder.setDisabledAddonSources(ids: ["test.addon"], names: ["Test Addon"])

        XCTAssertEqual(TVHomeCatalogOrder.disabledAddonIDs(), ["test.addon"])
        XCTAssertEqual(TVHomeCatalogOrder.disabledAddonNames(), ["testaddon"])
        XCTAssertNotNil(store.data(forKey: SettingsKey.homeCatalogDisabledAddonIDs))
        XCTAssertNotNil(store.data(forKey: SettingsKey.homeCatalogDisabledAddonNames))
    }

    func testMergeHomeCatalogItemsPreservesRemoteCatalogs() {
        let remoteItems: [[String: Any]] = [
            [
                "addon_id": "xperience",
                "type": "movie",
                "catalog_id": "featured",
                "enabled": true,
                "order": 0,
                "custom_title": "XPerience Featured",
                "is_collection": false,
                "collection_id": ""
            ],
            [
                "addon_id": "com.linvo.cinemeta",
                "type": "movie",
                "catalog_id": "top",
                "enabled": true,
                "order": 1,
                "custom_title": "Cinemeta Top Movies",
                "is_collection": false,
                "collection_id": ""
            ]
        ]

        // Local tvOS snapshot only has the Cinemeta catalog (e.g. XPerience was still loading or not yet mounted)
        let localItems: [[String: Any]] = [
            [
                "addon_id": "com.linvo.cinemeta",
                "type": "movie",
                "catalog_id": "top",
                "enabled": false,
                "order": 0,
                "custom_title": "",
                "is_collection": false,
                "collection_id": ""
            ]
        ]

        let merged = NuvioSyncManager.mergeHomeCatalogItems(local: localItems, remote: remoteItems)

        // Must NOT drop the XPerience item!
        XCTAssertEqual(merged.count, 2)

        // Local update must apply to Cinemeta (enabled = false, preserved custom_title)
        let cinemetaMerged = merged.first(where: { ($0["addon_id"] as? String) == "com.linvo.cinemeta" })
        XCTAssertNotNil(cinemetaMerged)
        XCTAssertEqual(cinemetaMerged?["enabled"] as? Bool, false)
        XCTAssertEqual(cinemetaMerged?["custom_title"] as? String, "Cinemeta Top Movies")

        // Remote XPerience item must be preserved
        let xperienceMerged = merged.first(where: { ($0["addon_id"] as? String) == "xperience" })
        XCTAssertNotNil(xperienceMerged)
        XCTAssertEqual(xperienceMerged?["enabled"] as? Bool, true)
        XCTAssertEqual(xperienceMerged?["custom_title"] as? String, "XPerience Featured")
    }

    func testRowEnabledChecksCinemetaDisabled() {
        let savedPrefs = ProfileSettings.current.string(forKey: SettingsKey.streamAddonManifestStates)
        let savedURLs = ProfileSettings.current.string(forKey: SettingsKey.streamAddonManifestURLs)
        let savedSingleURL = ProfileSettings.current.string(forKey: SettingsKey.streamAddonManifestURL)
        let savedDisabledCatalogs = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogDisabled)
        let savedDisabledAddons = ProfileSettings.current.data(forKey: SettingsKey.homeCatalogDisabledAddonIDs)
        let savedDisabledNames = ProfileSettings.current.data(forKey: SettingsKey.homeCatalogDisabledAddonNames)
        defer {
            ProfileSettings.current.set(savedPrefs, forKey: SettingsKey.streamAddonManifestStates)
            ProfileSettings.current.set(savedURLs, forKey: SettingsKey.streamAddonManifestURLs)
            ProfileSettings.current.set(savedSingleURL, forKey: SettingsKey.streamAddonManifestURL)
            if let savedDisabledCatalogs {
                _ = HomeCatalogPayloadStore.write(savedDisabledCatalogs, forKey: SettingsKey.homeCatalogDisabled)
            } else {
                HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogDisabled)
            }
            ProfileSettings.current.set(savedDisabledAddons, forKey: SettingsKey.homeCatalogDisabledAddonIDs)
            ProfileSettings.current.set(savedDisabledNames, forKey: SettingsKey.homeCatalogDisabledAddonNames)
            CinemetaCatalogRepository.setCinemetaDisabled(false)
        }
        ProfileSettings.current.removeObject(forKey: SettingsKey.streamAddonManifestStates)
        ProfileSettings.current.removeObject(forKey: SettingsKey.streamAddonManifestURLs)
        ProfileSettings.current.removeObject(forKey: SettingsKey.streamAddonManifestURL)
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogDisabled)
        ProfileSettings.current.removeObject(forKey: SettingsKey.homeCatalogDisabledAddonIDs)
        ProfileSettings.current.removeObject(forKey: SettingsKey.homeCatalogDisabledAddonNames)

        let row = TVHomeCatalogOrder.SnapshotRow(
            id: "movie_top",
            title: "Popular - Movies",
            addonName: "Cinemeta",
            addonId: "com.linvo.cinemeta",
            contentType: "movie",
            catalogId: "top",
            settingsKey: "com.linvo.cinemeta_movie_top"
        )

        CinemetaCatalogRepository.setCinemetaDisabled(false)
        XCTAssertTrue(TVHomeCatalogOrder.isRowEnabled(row))

        CinemetaCatalogRepository.setCinemetaDisabled(true)
        XCTAssertFalse(TVHomeCatalogOrder.isRowEnabled(row))
    }

    func testWriteSnapshotPreservesActiveRowsWhenMissingFromLiveSections() {
        let row1 = TVHomeCatalogOrder.SnapshotRow(
            id: "addon_org.stremio.movieleaks_movie_movieleaks",
            title: "Movie Leaks: New - Movies",
            addonName: "MovieLeaks",
            addonId: "org.stremio.movieleaks",
            contentType: "movie",
            catalogId: "movieleaks",
            settingsKey: "org.stremio.movieleaks_movie_movieleaks"
        )
        let row2 = TVHomeCatalogOrder.SnapshotRow(
            id: "addon_com.aio.metadata_series_trakt_up_next",
            title: "Trakt Up Next - Series",
            addonName: "AIOMetadata",
            addonId: "com.aio.metadata",
            contentType: "series",
            catalogId: "trakt_up_next",
            settingsKey: "com.aio.metadata_series_trakt_up_next"
        )
        let row3 = TVHomeCatalogOrder.SnapshotRow(
            id: "movie_top",
            title: "Popular - Movies",
            addonName: "Cinemeta",
            addonId: "com.linvo.cinemeta",
            contentType: "movie",
            catalogId: "top",
            settingsKey: "com.linvo.cinemeta_movie_top"
        )

        // Seed initial snapshot with 3 active rows in specific order
        TVHomeCatalogOrder.writeSnapshotRows([row1, row2, row3])
        XCTAssertEqual(TVHomeCatalogOrder.snapshotRows().count, 3)

        // Now simulate a Home load where only row3 (Cinemeta) loaded, while row1 & row2 returned empty/failed
        let liveSection = TVHomeSection(
            id: "movie_top",
            title: "Popular - Movies",
            items: [],
            contentType: "movie",
            catalogId: "top",
            addonId: "com.linvo.cinemeta",
            addonName: "Cinemeta"
        )

        TVHomeCatalogOrder.writeSnapshot([liveSection])

        // All 3 rows must be preserved in their exact order
        let resultRows = TVHomeCatalogOrder.snapshotRows()
        XCTAssertEqual(resultRows.count, 3)
        XCTAssertEqual(resultRows[0].id, "addon_org.stremio.movieleaks_movie_movieleaks")
        XCTAssertEqual(resultRows[1].id, "addon_com.aio.metadata_series_trakt_up_next")
        XCTAssertEqual(resultRows[2].id, "movie_top")

        // Clean up
        TVHomeCatalogOrder.clearOrder()
    }

    func testWriteSnapshotKeepsFirstLiveRowWhenSectionIDsRepeat() {
        let profileID = "snapshot-dedup-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        defer { TVHomeCatalogOrder.clearOrder() }

        let previous = TVHomeCatalogOrder.SnapshotRow(
            id: "duplicate",
            title: "Previous row",
            addonName: "Previous source",
            addonId: "previous-source"
        )
        let retained = TVHomeCatalogOrder.SnapshotRow(id: "retained", title: "Retained row")
        TVHomeCatalogOrder.writeSnapshotRows([previous, retained])

        let firstLiveSection = TVHomeSection(
            id: "duplicate",
            title: "First live row",
            items: [],
            addonId: "current-source",
            addonName: "Current source"
        )
        let duplicateLiveSection = TVHomeSection(
            id: "duplicate",
            title: "Second live row",
            items: [],
            addonId: "later-source",
            addonName: "Later source"
        )

        TVHomeCatalogOrder.writeSnapshot([firstLiveSection, duplicateLiveSection])

        let rows = TVHomeCatalogOrder.snapshotRows()
        XCTAssertEqual(rows.map(\.id), ["duplicate", "retained"])
        XCTAssertEqual(rows.first?.title, "First live row")
        XCTAssertEqual(rows.first?.addonId, "current-source")
    }

    func testWriteSnapshotRowsKeepsFirstRowForDuplicateIDs() {
        let profileID = "snapshot-write-dedup-\(UUID().uuidString)"
        let settings = UserDefaults(suiteName: "HomeCatalogSnapshotTests-\(profileID)")!
        settings.set(profileID, forKey: "nuvio.tv.profile.settings.profileID")

        let first = TVHomeCatalogOrder.SnapshotRow(id: "duplicate", title: "First row")
        let duplicate = TVHomeCatalogOrder.SnapshotRow(id: "duplicate", title: "Second row")
        let next = TVHomeCatalogOrder.SnapshotRow(id: "next", title: "Next row")
        TVHomeCatalogOrder.writeSnapshotRows([first, duplicate, next], in: settings)

        let rows = TVHomeCatalogOrder.snapshotRows(in: settings)
        XCTAssertEqual(rows.map(\.id), ["duplicate", "next"])
        XCTAssertEqual(rows.first?.title, "First row")
    }

    func testSnapshotRowsKeepsFirstRowWhenReadingLegacyDuplicateIDs() {
        let profileID = "snapshot-legacy-dedup-\(UUID().uuidString)"
        let settings = UserDefaults(suiteName: "HomeCatalogSnapshotTests-\(profileID)")!
        settings.set(profileID, forKey: "nuvio.tv.profile.settings.profileID")
        let legacyJSON = #"""
        [
            {"id":"duplicate","title":"First legacy row"},
            {"id":"duplicate","title":"Second legacy row"},
            {"id":"next","title":"Next legacy row"}
        ]
        """#
        settings.set(Data(legacyJSON.utf8), forKey: SettingsKey.homeCatalogTitles)

        let rows = TVHomeCatalogOrder.snapshotRows(in: settings)

        XCTAssertEqual(rows.map(\.id), ["duplicate", "next"])
        XCTAssertEqual(rows.first?.title, "First legacy row")
        XCTAssertEqual(TVHomeCatalogOrder.snapshotRows(in: settings), rows)
    }

    func testManifestDrivenCatalogRegistrationReplacesSnapshotWithoutNetworkCall() {
        let manifestCatalog1 = TVHomeCatalogOrder.SnapshotRow(
            id: "addon_org.stremio.movieleaks_movie_movieleaks",
            title: "Movie Leaks: New - Movies",
            addonName: "MovieLeaks",
            addonId: "org.stremio.movieleaks",
            contentType: "movie",
            catalogId: "movieleaks",
            settingsKey: "org.stremio.movieleaks_movie_movieleaks"
        )
        let manifestCatalog2 = TVHomeCatalogOrder.SnapshotRow(
            id: "addon_org.stremio.movieleaks_movie_movieleaks-top-monthly",
            title: "Movie Leaks: Top Monthly - Movies",
            addonName: "MovieLeaks",
            addonId: "org.stremio.movieleaks",
            contentType: "movie",
            catalogId: "movieleaks-top-monthly",
            settingsKey: "org.stremio.movieleaks_movie_movieleaks-top-monthly"
        )

        // The user installs MovieLeaks: Settings replaces snapshot rows for that addon immediately
        TVHomeCatalogOrder.replaceSnapshotRows(
            forAddonID: "org.stremio.movieleaks",
            addonName: "MovieLeaks",
            with: [manifestCatalog1, manifestCatalog2]
        )

        let rows = TVHomeCatalogOrder.snapshotRows()
        XCTAssertTrue(rows.contains(where: { $0.id == manifestCatalog1.id }))
        XCTAssertTrue(rows.contains(where: { $0.id == manifestCatalog2.id }))

        // Clean up
        TVHomeCatalogOrder.clearOrder()
    }

    func testBatchReplaceSnapshotRowsAtomicallyAppliesMultipleAddonUpdates() {
        let addon1Catalog = TVHomeCatalogOrder.SnapshotRow(
            id: "addon_org.stremio.addon1_movie_top",
            title: "Addon1 Top Movies",
            addonName: "Addon1",
            addonId: "org.stremio.addon1",
            contentType: "movie",
            catalogId: "top",
            settingsKey: "org.stremio.addon1_movie_top"
        )
        let addon2Catalog = TVHomeCatalogOrder.SnapshotRow(
            id: "addon_org.stremio.addon2_series_popular",
            title: "Addon2 Popular Series",
            addonName: "Addon2",
            addonId: "org.stremio.addon2",
            contentType: "series",
            catalogId: "popular",
            settingsKey: "org.stremio.addon2_series_popular"
        )

        TVHomeCatalogOrder.batchReplaceSnapshotRows([
            (addonID: "org.stremio.addon1", addonName: "Addon1", additions: [addon1Catalog]),
            (addonID: "org.stremio.addon2", addonName: "Addon2", additions: [addon2Catalog])
        ])

        let rows = TVHomeCatalogOrder.snapshotRows()
        XCTAssertTrue(rows.contains(where: { $0.id == addon1Catalog.id }))
        XCTAssertTrue(rows.contains(where: { $0.id == addon2Catalog.id }))

        // Clean up
        TVHomeCatalogOrder.clearOrder()
    }

    func testHomeCatalogSyncItemDecodesCustomTitle() {
        let dict: [String: Any] = [
            "addon_id": "com.aio.metadata",
            "type": "series",
            "catalog_id": "top_20",
            "custom_title": "Top 20 TV Shows of the Week",
            "enabled": true,
            "order": 1
        ]
        guard let item = HomeCatalogSyncItem(dictionary: dict) else {
            XCTFail("Failed to initialize HomeCatalogSyncItem")
            return
        }
        XCTAssertEqual(item.addonId, "com.aio.metadata")
        XCTAssertEqual(item.type, "series")
        XCTAssertEqual(item.catalogId, "top_20")
        XCTAssertEqual(item.customTitle, "Top 20 TV Shows of the Week")
        XCTAssertTrue(item.enabled)
    }

    func testTVHomeCatalogOrderCustomTitlesPersistenceAndSync() {
        let profileId = "test_custom_titles_profile"
        // Clean up any leftover data from previous runs
        let store = ProfileSettings.store(for: profileId)
        HomeCatalogPayloadStore.removeAll(in: store, profileID: profileId)
        store.removeObject(forKey: SettingsKey.homeCatalogShowType)

        let itemDict: [String: Any] = [
            "addon_id": "com.aio.metadata",
            "type": "series",
            "catalog_id": "top_20",
            "custom_title": "Top 20 TV Shows of the Week",
            "enabled": true,
            "order": 0
        ]
        let payload = HomeCatalogSyncPayload(dictionary: [
            "items": [itemDict],
            "show_catalog_type": false
        ])

        let didChange = NuvioSyncManager.applyHomeCatalogSettings(payload, localProfileId: profileId)
        XCTAssertTrue(didChange)

        guard let data = HomeCatalogPayloadStore.data(
            forKey: SettingsKey.homeCatalogCustomTitles,
            in: store,
            profileID: profileId
        ),
              let titles = try? JSONDecoder().decode([String: String].self, from: data) else {
            XCTFail("Custom titles not saved to store")
            return
        }
        XCTAssertEqual(titles["com.aio.metadata_series_top_20"], "Top 20 TV Shows of the Week")

        // Clean up
        HomeCatalogPayloadStore.removeAll(in: store, profileID: profileId)
        store.removeObject(forKey: SettingsKey.homeCatalogShowType)
    }

    func testHomeCatalogPayloadStoreMigratesLegacyDataAndIsolatesProfiles() throws {
        let firstProfileID = "test-home-payload-first-\(UUID().uuidString)"
        let secondProfileID = "test-home-payload-second-\(UUID().uuidString)"
        let firstStore = ProfileSettings.store(for: firstProfileID)
        let secondStore = ProfileSettings.store(for: secondProfileID)
        let defaultProfileStore = ProfileSettings.store(for: "default")
        let previousStandardOrder = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogOrder, in: .standard)
        let previousDefaultProfileOrder = HomeCatalogPayloadStore.data(
            forKey: SettingsKey.homeCatalogOrder,
            in: defaultProfileStore,
            profileID: "default"
        )
        defer {
            HomeCatalogPayloadStore.removeAll(in: firstStore, profileID: firstProfileID)
            HomeCatalogPayloadStore.removeAll(in: secondStore, profileID: secondProfileID)
            firstStore.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(firstProfileID)")
            secondStore.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(secondProfileID)")
            if let previousStandardOrder {
                _ = HomeCatalogPayloadStore.write(previousStandardOrder, forKey: SettingsKey.homeCatalogOrder, in: .standard)
            } else {
                HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogOrder, in: .standard)
            }
            if let previousDefaultProfileOrder {
                _ = HomeCatalogPayloadStore.write(
                    previousDefaultProfileOrder,
                    forKey: SettingsKey.homeCatalogOrder,
                    in: defaultProfileStore,
                    profileID: "default"
                )
            } else {
                HomeCatalogPayloadStore.remove(
                    forKey: SettingsKey.homeCatalogOrder,
                    in: defaultProfileStore,
                    profileID: "default"
                )
            }
        }

        let legacyOrder = try JSONEncoder().encode(["legacy_catalog"])
        firstStore.set(legacyOrder, forKey: SettingsKey.homeCatalogOrder)
        HomeCatalogPayloadStore.migrateLegacyPreferences(in: firstStore, profileID: firstProfileID)

        XCTAssertNil(firstStore.data(forKey: SettingsKey.homeCatalogOrder))
        XCTAssertEqual(
            HomeCatalogPayloadStore.data(
                forKey: SettingsKey.homeCatalogOrder,
                in: firstStore,
                profileID: firstProfileID
            ),
            legacyOrder
        )

        // A downgraded app can leave a newer defaults copy beside an older file.
        let downgradedOrder = try JSONEncoder().encode(["downgraded_catalog"])
        firstStore.set(downgradedOrder, forKey: SettingsKey.homeCatalogOrder)
        XCTAssertEqual(
            HomeCatalogPayloadStore.data(
                forKey: SettingsKey.homeCatalogOrder,
                in: firstStore,
                profileID: firstProfileID
            ),
            downgradedOrder
        )
        XCTAssertNil(firstStore.data(forKey: SettingsKey.homeCatalogOrder))

        let standardOrder = try JSONEncoder().encode(["global_catalog"])
        let defaultProfileOrder = try JSONEncoder().encode(["default_profile_catalog"])
        XCTAssertTrue(HomeCatalogPayloadStore.write(
            standardOrder,
            forKey: SettingsKey.homeCatalogOrder,
            in: .standard
        ))
        XCTAssertTrue(HomeCatalogPayloadStore.write(
            defaultProfileOrder,
            forKey: SettingsKey.homeCatalogOrder,
            in: defaultProfileStore,
            profileID: "default"
        ))
        XCTAssertEqual(
            HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogOrder, in: .standard),
            standardOrder
        )
        XCTAssertEqual(
            HomeCatalogPayloadStore.data(
                forKey: SettingsKey.homeCatalogOrder,
                in: defaultProfileStore,
                profileID: "default"
            ),
            defaultProfileOrder
        )

        let secondOrder = try JSONEncoder().encode(["second_profile_catalog"])
        XCTAssertTrue(HomeCatalogPayloadStore.write(
            secondOrder,
            forKey: SettingsKey.homeCatalogOrder,
            in: secondStore,
            profileID: secondProfileID
        ))
        XCTAssertEqual(
            HomeCatalogPayloadStore.data(
                forKey: SettingsKey.homeCatalogOrder,
                in: secondStore,
                profileID: secondProfileID
            ),
            secondOrder
        )
        XCTAssertEqual(
            HomeCatalogPayloadStore.data(
                forKey: SettingsKey.homeCatalogOrder,
                in: firstStore,
                profileID: firstProfileID
            ),
            downgradedOrder
        )
    }

    func testApplyHomeCatalogSettingsStoresOversizedPayloadOutsideUserDefaults() throws {
        let profileID = "test-home-payload-large-\(UUID().uuidString)"
        let store = ProfileSettings.store(for: profileID)
        defer {
            HomeCatalogPayloadStore.removeAll(in: store, profileID: profileID)
            store.removeObject(forKey: SettingsKey.homeCatalogShowType)
            store.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        }

        let items: [[String: Any]] = (0..<8_000).map { index in
            [
                "addon_id": "test.addon.\(index)",
                "type": "movie",
                "catalog_id": "catalog_\(index)",
                "custom_title": "Catalog \(index) " + String(repeating: "T", count: 180),
                "enabled": true,
                "order": index
            ]
        }
        let payload = HomeCatalogSyncPayload(dictionary: [
            "items": items,
            "show_catalog_type": false
        ])

        XCTAssertTrue(NuvioSyncManager.applyHomeCatalogSettings(payload, localProfileId: profileID))
        XCTAssertFalse(NuvioSyncManager.applyHomeCatalogSettings(payload, localProfileId: profileID))
        XCTAssertNil(store.data(forKey: SettingsKey.homeCatalogSyncedOrder))
        XCTAssertNil(store.data(forKey: SettingsKey.homeCatalogDisabled))
        XCTAssertNil(store.data(forKey: SettingsKey.homeCollectionDisabled))
        XCTAssertNil(store.data(forKey: SettingsKey.homeCatalogCustomTitles))

        let customTitlesData = try XCTUnwrap(HomeCatalogPayloadStore.data(
            forKey: SettingsKey.homeCatalogCustomTitles,
            in: store,
            profileID: profileID
        ))
        XCTAssertGreaterThan(customTitlesData.count, 1024 * 1024)
        let customTitles = try JSONDecoder().decode([String: String].self, from: customTitlesData)
        XCTAssertEqual(customTitles.count, items.count)
        XCTAssertEqual(
            customTitles["test.addon.7999_movie_catalog_7999"],
            "Catalog 7999 " + String(repeating: "T", count: 180)
        )
    }

    func testHomeVerticalScrollAnimationCadenceMatchesFluidTiming() {
        // Vertical scrolling uses critically damped spring (damping 1.0) to eliminate bounce-back,
        // while horizontal strip scrolling uses 0.86 with momentum preservation.
        XCTAssertEqual(
            TVHomeLayout.verticalScrollAnimation,
            Animation.interactiveSpring(response: 0.34, dampingFraction: 0.96, blendDuration: 0.24)
        )
        XCTAssertEqual(
            TVHomeLayout.fastVerticalScrollAnimation,
            Animation.interactiveSpring(response: 0.28, dampingFraction: 0.96, blendDuration: 0.22)
        )
        XCTAssertEqual(
            TVHomeLayout.scrollAnimation,
            Animation.interactiveSpring(response: 0.24, dampingFraction: 0.86, blendDuration: 0.18)
        )
    }

    func testPosterShapeAndRowTileShapeResolution() {
        let landscapeMeta = NuvioMeta(
            id: "sport:1",
            name: "Sky Sports Premier League",
            description: nil,
            posterUrl: "https://example.com/sky.jpg",
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: "channel",
            year: 2026,
            genres: ["Sport"],
            posterShape: "landscape"
        )
        XCTAssertEqual(landscapeMeta.tileShape, CollectionTileShape.landscape)

        let row = TVCatalogRow(
            id: "row:sports",
            title: "Live Now - Sport",
            horizontalEdgeInset: 40,
            items: [landscapeMeta],
            initialFocusCardKey: nil,
            landscapeFocusedId: nil,
            onInitialFocusRequested: {},
            onFocus: { _ in },
            onBlur: { _ in },
            onApproachEnd: { _ in },
            onSelect: { _ in }
        )
        XCTAssertEqual(row.rowTileShape, CollectionTileShape.landscape)

        // Sizing tests for landscape vs portrait
        XCTAssertEqual(TVCollectionFolderCardLayout.cardWidth(shape: .landscape, layoutMode: "Modern"), 560)
        XCTAssertEqual(TVCollectionFolderCardLayout.cardWidth(shape: .landscape, layoutMode: "Compact"), 454)
        XCTAssertEqual(TVCollectionFolderCardLayout.cardWidth(shape: .poster, layoutMode: "Modern"), 210)
        XCTAssertEqual(TVCollectionFolderCardLayout.cardWidth(shape: .poster, layoutMode: "Compact"), 170)
        XCTAssertEqual(TVCollectionFolderCardLayout.cardWidth(shape: .square, layoutMode: "Modern"), 315)
    }

    func testLargePayloadStorePurgesLegacyOversizedPreferences() {
        let suite = UserDefaults(suiteName: "nuvio.test.purge.\(UUID().uuidString)")!
        defer { suite.removePersistentDomain(forName: suite.description) }

        suite.set("legacy-data".data(using: .utf8), forKey: "nuvio.tv.settings.layout.homeCatalogTitles")
        suite.set("legacy-data".data(using: .utf8), forKey: "nuvio.tv.settings.integrations.jellyfinLibraryIndex")
        suite.set("legacy-data".data(using: .utf8), forKey: "nuvio.tv.settings.integrations.smbLibraryIndex")
        suite.set("legacy-data".data(using: .utf8), forKey: "nuvio.tv.bingeGroup.tt12345")
        suite.set("legacy-data".data(using: .utf8), forKey: "nuvio.tv.lastStreamQuality.tt12345")
        suite.set("legacy-data".data(using: .utf8), forKey: "nuvio.tv.lastPlaybackStream.tt12345")
        suite.set("safe-value", forKey: SettingsKey.theme)

        LargePayloadStore.purgeLegacyOversizedPreferences(in: suite)

        XCTAssertNil(suite.data(forKey: "nuvio.tv.settings.layout.homeCatalogTitles"))
        XCTAssertNil(suite.data(forKey: "nuvio.tv.settings.integrations.jellyfinLibraryIndex"))
        XCTAssertNil(suite.data(forKey: "nuvio.tv.settings.integrations.smbLibraryIndex"))
        XCTAssertNil(suite.data(forKey: "nuvio.tv.bingeGroup.tt12345"))
        XCTAssertNil(suite.data(forKey: "nuvio.tv.lastStreamQuality.tt12345"))
        XCTAssertNil(suite.data(forKey: "nuvio.tv.lastPlaybackStream.tt12345"))
        XCTAssertEqual(suite.string(forKey: SettingsKey.theme), "safe-value")
    }

    func testTVHomeCatalogOrderSnapshotStorageViaLargePayloadStore() {
        let testProfileID = "test-profile-\(UUID().uuidString)"
        let suite = ProfileSettings.store(for: testProfileID)

        let rows = [
            TVHomeCatalogOrder.SnapshotRow(
                id: "addon_test_row",
                title: "Test Row",
                addonName: "Torrentio",
                addonId: "torrentio",
                contentType: "movie",
                catalogId: "top",
                settingsKey: "torrentio_movie_top",
                posterShape: "poster"
            )
        ]

        TVHomeCatalogOrder.writeSnapshotRows(rows, in: suite)

        // UserDefaults should NOT hold the snapshot data directly
        XCTAssertNil(suite.data(forKey: SettingsKey.homeCatalogTitles))

        // snapshotRows should read back from LargePayloadStore correctly
        let loaded = TVHomeCatalogOrder.snapshotRows(in: suite)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.id, "addon_test_row")
        XCTAssertEqual(loaded.first?.title, "Test Row")
        XCTAssertEqual(loaded.first?.addonName, "Torrentio")
    }

    func testBingeGroupStoreAndStreamQualityStoresViaLargePayloadStore() {
        let testProfileID = "test-profile-\(UUID().uuidString)"

        BingeGroupStore.save(
            seriesId: "tt99999",
            bingeGroup: "release-group-x",
            addonName: "Torrentio",
            releaseFingerprint: "fingerprint-123",
            resolution: 1080,
            quality: .bluray,
            isCached: true,
            profileId: testProfileID
        )

        let loadedBinge = BingeGroupStore.load(seriesId: "tt99999", profileId: testProfileID)
        XCTAssertNotNil(loadedBinge)
        XCTAssertEqual(loadedBinge?.bingeGroup, "release-group-x")
        XCTAssertEqual(loadedBinge?.addonName, "Torrentio")
        XCTAssertEqual(loadedBinge?.resolution, 1080)

        // StreamQualityTags store
        let tags = StreamQualityTags(
            resolution: 2160,
            isDolbyVision: true,
            isHDR: true,
            isAtmos: true,
            isCached: true,
            quality: .webDl,
            bingeGroup: "release-group-x"
        )
        LastStreamQualityStore.save(metaId: "tt99999", tags: tags, profileId: testProfileID)

        let loadedTags = LastStreamQualityStore.load(metaId: "tt99999", profileId: testProfileID)
        XCTAssertNotNil(loadedTags)
        XCTAssertEqual(loadedTags?.resolution, 2160)
        XCTAssertTrue(loadedTags?.isDolbyVision ?? false)
        XCTAssertTrue(loadedTags?.isAtmos ?? false)

        // LastPlaybackStream store
        LastPlaybackStreamStore.save(
            metaId: "tt99999",
            url: "https://example.com/stream.mkv",
            httpHeaders: ["User-Agent": "Nuvio"],
            season: 1,
            episode: 2,
            profileId: testProfileID
        )

        let loadedPlayback = LastPlaybackStreamStore.load(
            metaId: "tt99999",
            season: 1,
            episode: 2,
            profileId: testProfileID
        )
        XCTAssertNotNil(loadedPlayback)
        XCTAssertEqual(loadedPlayback?.url, "https://example.com/stream.mkv")
        XCTAssertEqual(loadedPlayback?.httpHeaders["User-Agent"], "Nuvio")
    }

    func testProfileSettingsStoreIsReadOnlyAndDoesNotMutateOversizedSuite() {
        let profileId = "test-readonly-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: "nuvio.tv.profile.settings.\(profileId)")!
        defer {
            ProfileSettings.clearActiveProfile()
            HomeCatalogPayloadStore.removeAll(in: suite, profileID: profileId)
            suite.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileId)")
        }

        // Simulate legacy unpurged data in the suite before activation
        let dummyData = Data(repeating: 0x41, count: 100_000)
        suite.set(dummyData, forKey: "nuvio.tv.settings.layout.homeCatalogTitles")
        let legacyOrder = try! JSONEncoder().encode(["profile_catalog"])
        suite.set(legacyOrder, forKey: SettingsKey.homeCatalogOrder)

        // Calling store(for:) MUST be completely read-only and not set the profileScopeKey
        let retrievedStore = ProfileSettings.store(for: profileId)
        XCTAssertNil(retrievedStore.string(forKey: "nuvio.tv.profile.settings.profileID"))

        // Activating the profile purges the legacy blob and marks the suite safely
        ProfileSettings.setActiveProfile(profileId, isPrimary: false)
        XCTAssertNil(retrievedStore.data(forKey: "nuvio.tv.settings.layout.homeCatalogTitles"))
        XCTAssertNil(retrievedStore.data(forKey: SettingsKey.homeCatalogOrder))
        XCTAssertEqual(
            HomeCatalogPayloadStore.data(
                forKey: SettingsKey.homeCatalogOrder,
                in: retrievedStore,
                profileID: profileId
            ),
            legacyOrder
        )
        XCTAssertEqual(retrievedStore.string(forKey: "nuvio.tv.profile.settings.profileID"), profileId)
    }

    func testLargePayloadStoreMultiMegabyteCapacityWithoutTouchingUserDefaults() {
        let testKey = "heavy-payload-\(UUID().uuidString)"
        let directory = "stressTestSnapshots"
        defer { LargePayloadStore.removeDirectory(directory) }

        // Create a 5MB payload (which would crash UserDefaults cfprefsd)
        let largeData = Data(repeating: 0x42, count: 5 * 1024 * 1024)
        let writeSuccess = LargePayloadStore.write(largeData, key: testKey, directory: directory)
        XCTAssertTrue(writeSuccess)

        let readData = LargePayloadStore.read(key: testKey, directory: directory)
        XCTAssertEqual(readData?.count, 5 * 1024 * 1024)
        XCTAssertEqual(readData, largeData)

        // Ensure standard UserDefaults has zero bytes of this test data
        XCTAssertNil(UserDefaults.standard.data(forKey: testKey))
    }

    func testBingeGroupStoreAndStreamQualityStoresLRULimits() {
        let profileId = "test-lru-\(UUID().uuidString)"

        // Save 220 items (max is 200)
        for i in 1...220 {
            BingeGroupStore.save(
                seriesId: "series_\(i)",
                bingeGroup: "group_\(i)",
                addonName: "Torrentio",
                releaseFingerprint: "fp_\(i)",
                resolution: 1080,
                quality: .webDl,
                isCached: true,
                profileId: profileId
            )
        }

        // The most recently saved item (series_220) must exist
        let latest = BingeGroupStore.load(seriesId: "series_220", profileId: profileId)
        XCTAssertNotNil(latest)
        XCTAssertEqual(latest?.bingeGroup, "group_220")

        // Oldest items (e.g. series_1 to series_20) should have been evicted by the 200-cap LRU
        let evicted = BingeGroupStore.load(seriesId: "series_1", profileId: profileId)
        XCTAssertNil(evicted)
    }

    func testCatalogInCollectionFolderIsHiddenUnlessExplicitlyEnabled() throws {
        let manifestURL = try XCTUnwrap(URL(string: "https://example.com/manifest.json"))
        let source = CatalogHomeVisibilityResolver.Source(
            addonIdentifier: "sports.addon",
            contentType: "sports",
            catalogID: "live_streams",
            collectionID: "sports_collection"
        )
        let key = "sports.addon_sports_live_streams"
        XCTAssertFalse(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "sports.addon",
            contentType: "sports",
            catalogID: "live_streams",
            collectionSources: [source],
            manifestURL: manifestURL,
            explicitHomeKeys: []
        ))
        XCTAssertTrue(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "sports.addon",
            contentType: "sports",
            catalogID: "live_streams",
            collectionSources: [source],
            manifestURL: manifestURL,
            explicitHomeKeys: [key]
        ))
        XCTAssertTrue(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "sports.addon",
            contentType: "sports",
            catalogID: "live_streams",
            collectionSources: [source],
            manifestURL: manifestURL,
            explicitHomeKeys: [],
            manifestShowInHome: true
        ))
        XCTAssertFalse(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "sports.addon",
            contentType: "sports",
            catalogID: "live_streams",
            collectionSources: [source],
            manifestURL: manifestURL,
            explicitHomeKeys: [key],
            manifestShowInHome: false
        ))
        XCTAssertFalse(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "sports.addon",
            contentType: "sports",
            catalogID: "live_streams",
            collectionSources: [source],
            manifestURL: manifestURL,
            explicitHomeKeys: [key],
            manifestShowInHome: true,
            disabledHomeKeys: [key]
        ))

        XCTAssertTrue(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "other.addon",
            contentType: "sports",
            catalogID: "live_streams",
            collectionSources: [source],
            manifestURL: manifestURL,
            explicitHomeKeys: []
        ))
        XCTAssertTrue(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "sports.addon",
            contentType: "series",
            catalogID: "live_streams",
            collectionSources: [source],
            manifestURL: manifestURL,
            explicitHomeKeys: []
        ))
        XCTAssertTrue(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "sports.addon",
            contentType: "sports",
            catalogID: "other_catalog",
            collectionSources: [source],
            manifestURL: manifestURL,
            explicitHomeKeys: []
        ))

        let cinemeta = CatalogHomeVisibilityResolver.Source(
            addonIdentifier: "cinemeta",
            contentType: "movie",
            catalogID: "top"
        )
        XCTAssertFalse(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "com.linvo.cinemeta",
            contentType: "movie",
            catalogID: "top",
            collectionSources: [cinemeta],
            manifestURL: URL(string: "https://v3-cinemeta.strem.io/manifest.json"),
            explicitHomeKeys: []
        ))
        XCTAssertTrue(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "com.linvo.cinemeta",
            contentType: "series",
            catalogID: "top",
            collectionSources: [cinemeta],
            manifestURL: URL(string: "https://v3-cinemeta.strem.io/manifest.json"),
            explicitHomeKeys: []
        ))

        let urlSource = CatalogHomeVisibilityResolver.Source(
            addonIdentifier: "https://example.com/Path/manifest.json?token=AbC",
            contentType: "movie",
            catalogID: "popular"
        )
        let lowerPathURL = URL(string: "https://example.com/path/manifest.json?token=AbC")
        XCTAssertTrue(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "example.addon",
            contentType: "movie",
            catalogID: "popular",
            collectionSources: [urlSource],
            manifestURL: lowerPathURL,
            explicitHomeKeys: []
        ))
        XCTAssertFalse(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "example.addon",
            contentType: "movie",
            catalogID: "popular",
            collectionSources: [urlSource],
            manifestURL: URL(string: "https://example.com/Path/manifest.json?token=AbC"),
            explicitHomeKeys: []
        ))
    }

    func testCollectionSourcesIncludeFoldersUnderHiddenParents() throws {
        let profile = activateHomeVisibilityProfile()
        defer { clearHomeVisibilityProfile(profile) }

        try applyFolderSource(
            parentID: "hidden-parent",
            addonIdentifier: "example.addon",
            contentType: "movie",
            catalogID: "popular"
        )
        let disabledParents = try JSONEncoder().encode(["hidden-parent"])
        XCTAssertTrue(HomeCatalogPayloadStore.write(disabledParents, forKey: SettingsKey.homeCollectionDisabled))

        let sources = CatalogHomeVisibilityResolver.collectionSources()
        XCTAssertEqual(sources.count, 1)
        XCTAssertEqual(sources.first?.collectionID, "hidden-parent")
        XCTAssertFalse(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "example.addon",
            contentType: "movie",
            catalogID: "popular",
            collectionSources: sources,
            manifestURL: URL(string: "https://example.com/manifest.json"),
            explicitHomeKeys: []
        ))
    }

    func testLocalExplicitCatalogIntentAndSyncDoNotInheritAccountOrReorderState() throws {
        let profile = activateHomeVisibilityProfile()
        defer { clearHomeVisibilityProfile(profile) }

        try applyFolderSource(
            parentID: "folder-parent",
            addonIdentifier: "example.addon",
            contentType: "movie",
            catalogID: "popular"
        )
        let row = snapshotRow()
        let key = try XCTUnwrap(row.settingsKey)
        let unrelatedAccountKey = "other.addon_series_trending"
        TVHomeCatalogOrder.writeSnapshotRows([row])
        TVHomeCatalogOrder.save([row.id])

        XCTAssertTrue(TVHomeCatalogOrder.explicitHomeCatalogKeys().isEmpty)
        XCTAssertFalse(TVHomeCatalogOrder.isRowEnabled(row))
        // Folder-backed catalogs remain implicit, but configured collections
        // must sync their own visibility even before Home records their rows.
        let implicitItems = TVHomeCatalogOrder.syncItems()
        XCTAssertFalse(implicitItems.contains { ($0["is_collection"] as? Bool) == false })
        let collectionItem = try XCTUnwrap(implicitItems.first {
            ($0["is_collection"] as? Bool) == true
                && ($0["collection_id"] as? String) == "folder-parent"
        })
        XCTAssertEqual(implicitItems.count, 1)
        XCTAssertEqual(collectionItem["enabled"] as? Bool, true)

        let accountOrder = try JSONEncoder().encode([key, unrelatedAccountKey])
        XCTAssertTrue(HomeCatalogPayloadStore.write(accountOrder, forKey: SettingsKey.homeCatalogSyncedOrder))
        XCTAssertEqual(TVHomeCatalogOrder.explicitHomeCatalogKeys(), [key, unrelatedAccountKey])
        XCTAssertTrue(TVHomeCatalogOrder.isRowEnabled(row))
        XCTAssertEqual(TVHomeCatalogOrder.syncItems().first?["enabled"] as? Bool, true)

        TVHomeCatalogOrder.setRowEnabled(row, isEnabled: true)
        let localData = try XCTUnwrap(HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogExplicitEnabled))
        let localKeys = try JSONDecoder().decode([String].self, from: localData)
        XCTAssertEqual(Set(localKeys), [key])

        XCTAssertTrue(HomeCatalogPayloadStore.write(try JSONEncoder().encode([String]()), forKey: SettingsKey.homeCatalogSyncedOrder))
        XCTAssertEqual(TVHomeCatalogOrder.explicitHomeCatalogKeys(), [key])
        XCTAssertTrue(TVHomeCatalogOrder.isRowEnabled(row))
        XCTAssertEqual(TVHomeCatalogOrder.syncItems().first?["enabled"] as? Bool, true)

        TVHomeCatalogOrder.setRowEnabled(row, isEnabled: false)
        XCTAssertFalse(TVHomeCatalogOrder.explicitHomeCatalogKeys().contains(key))
        XCTAssertTrue(TVHomeCatalogOrder.disabledCatalogKeys().contains(key))
        XCTAssertFalse(TVHomeCatalogOrder.isRowEnabled(row))
        XCTAssertEqual(TVHomeCatalogOrder.syncItems().first?["enabled"] as? Bool, false)

        TVHomeCatalogOrder.setRowEnabled(row, isEnabled: true)
        let disabledWins = try JSONEncoder().encode([key])
        XCTAssertTrue(HomeCatalogPayloadStore.write(disabledWins, forKey: SettingsKey.homeCatalogDisabled))
        XCTAssertFalse(TVHomeCatalogOrder.isRowEnabled(row))

        TVHomeCatalogOrder.clearOrder()
        XCTAssertTrue(TVHomeCatalogOrder.explicitHomeCatalogKeys().isEmpty)
    }

    func testHomeCatalogOrderSurvivesFileCachePurgeAndExplicitClearRemovesBackup() throws {
        let profile = activateHomeVisibilityProfile()
        defer { clearHomeVisibilityProfile(profile) }

        let customOrder = ["example.addon_series_trending", "example.addon_movie_popular"]
        let disabledData = try JSONEncoder().encode(["example.addon_movie_hidden"])
        let deletedData = try JSONEncoder().encode(["example.addon_movie_deleted"])
        let explicitData = try JSONEncoder().encode(["example.addon_series_trending"])

        TVHomeCatalogOrder.save(customOrder)
        XCTAssertTrue(HomeCatalogPayloadStore.write(disabledData, forKey: SettingsKey.homeCatalogDisabled, in: profile.suite, profileID: profile.id))
        XCTAssertTrue(HomeCatalogPayloadStore.write(deletedData, forKey: SettingsKey.homeCatalogDeleted, in: profile.suite, profileID: profile.id))
        XCTAssertTrue(HomeCatalogPayloadStore.write(explicitData, forKey: SettingsKey.homeCatalogExplicitEnabled, in: profile.suite, profileID: profile.id))

        XCTAssertNotNil(profile.suite.data(forKey: HomeCatalogPayloadStore.durableBackupKey))
        XCTAssertNil(profile.suite.data(forKey: SettingsKey.homeCatalogOrder))

        let snapshotFileKey = "homeCatalogSnapshot_profile:\(profile.id)"
        LargePayloadStore.remove(key: snapshotFileKey, directory: "homeCatalogSettings")
        XCTAssertNil(LargePayloadStore.read(key: snapshotFileKey, directory: "homeCatalogSettings"))
        HomeCatalogPayloadStore.resetInMemoryCacheForTesting()

        XCTAssertEqual(TVHomeCatalogOrder.savedOrder(), customOrder)
        XCTAssertEqual(HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogDisabled, in: profile.suite, profileID: profile.id), disabledData)
        XCTAssertEqual(HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogDeleted, in: profile.suite, profileID: profile.id), deletedData)
        XCTAssertEqual(HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogExplicitEnabled, in: profile.suite, profileID: profile.id), explicitData)
        XCTAssertNotNil(LargePayloadStore.read(key: snapshotFileKey, directory: "homeCatalogSettings"))

        // Explicit removal must update the durable backup so removed order does not resurrect.
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogOrder, in: profile.suite, profileID: profile.id)
        LargePayloadStore.remove(key: snapshotFileKey, directory: "homeCatalogSettings")
        HomeCatalogPayloadStore.resetInMemoryCacheForTesting()
        XCTAssertEqual(TVHomeCatalogOrder.savedOrder(), [])

        TVHomeCatalogOrder.save(customOrder)
        TVHomeCatalogOrder.clearOrder()
        LargePayloadStore.remove(key: snapshotFileKey, directory: "homeCatalogSettings")
        HomeCatalogPayloadStore.resetInMemoryCacheForTesting()
        XCTAssertEqual(TVHomeCatalogOrder.savedOrder(), [])
        XCTAssertNil(HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogDeleted, in: profile.suite, profileID: profile.id))
        XCTAssertNil(HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogExplicitEnabled, in: profile.suite, profileID: profile.id))
        // `clearOrder()` preserves hidden catalog state until explicitly removed.
        XCTAssertEqual(HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogDisabled, in: profile.suite, profileID: profile.id), disabledData)

        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogDisabled, in: profile.suite, profileID: profile.id)
        XCTAssertNil(profile.suite.data(forKey: HomeCatalogPayloadStore.durableBackupKey))
    }

    func testHomeCatalogDurableBackupRespectsByteCapAndPrioritizesCustomOrder() throws {
        let profile = activateHomeVisibilityProfile()
        defer { clearHomeVisibilityProfile(profile) }

        let customOrder = ["example.addon_series_two", "example.addon_movie_one"]
        let oversizedSyncedOrder = (0..<1_500).map { "synced.addon_\($0)_movie_catalog_\($0)" }
        let oversizedSyncedData = try JSONEncoder().encode(oversizedSyncedOrder)
        XCTAssertGreaterThan(oversizedSyncedData.count, 30 * 1024)

        var oversizedTitles: [String: String] = [:]
        for index in 0..<6_000 {
            oversizedTitles["titles.addon.\(index)_movie_cat_\(index)"] = String(repeating: "T", count: 180)
        }
        let oversizedTitlesData = try JSONEncoder().encode(oversizedTitles)
        XCTAssertGreaterThan(oversizedTitlesData.count, 1024 * 1024)

        TVHomeCatalogOrder.save(customOrder)
        XCTAssertTrue(HomeCatalogPayloadStore.write(oversizedSyncedData, forKey: SettingsKey.homeCatalogSyncedOrder, in: profile.suite, profileID: profile.id))
        XCTAssertTrue(HomeCatalogPayloadStore.write(oversizedTitlesData, forKey: SettingsKey.homeCatalogCustomTitles, in: profile.suite, profileID: profile.id))

        let backupData = try XCTUnwrap(profile.suite.data(forKey: HomeCatalogPayloadStore.durableBackupKey))
        XCTAssertLessThanOrEqual(backupData.count, HomeCatalogPayloadStore.maxDurableBackupBytes)

        let snapshotFileKey = "homeCatalogSnapshot_profile:\(profile.id)"
        LargePayloadStore.remove(key: snapshotFileKey, directory: "homeCatalogSettings")
        HomeCatalogPayloadStore.resetInMemoryCacheForTesting()

        XCTAssertEqual(TVHomeCatalogOrder.savedOrder(), customOrder)
        XCTAssertNil(HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogSyncedOrder, in: profile.suite, profileID: profile.id))
        XCTAssertNil(HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogCustomTitles, in: profile.suite, profileID: profile.id))
    }

    func testSyncItemsFollowsCustomOrderEvenWhenSnapshotRowsDiffer() throws {
        let profile = activateHomeVisibilityProfile()
        defer { clearHomeVisibilityProfile(profile) }

        let rowA = TVHomeCatalogOrder.SnapshotRow(
            id: "addon_example.addon_movie_a",
            title: "Catalog A",
            addonName: "Example",
            addonId: "example.addon",
            contentType: "movie",
            catalogId: "a",
            settingsKey: "example.addon_movie_a"
        )
        let rowB = TVHomeCatalogOrder.SnapshotRow(
            id: "addon_example.addon_movie_b",
            title: "Catalog B",
            addonName: "Example",
            addonId: "example.addon",
            contentType: "movie",
            catalogId: "b",
            settingsKey: "example.addon_movie_b"
        )

        TVHomeCatalogOrder.setFollowAddonOrderEnabled(false, in: profile.suite)
        TVHomeCatalogOrder.writeSnapshotRows([rowA, rowB], in: profile.suite)
        TVHomeCatalogOrder.save([rowB.id, rowA.id])

        let items = TVHomeCatalogOrder.syncItems()
        let catalogIDs = items.compactMap { $0["catalog_id"] as? String }
        XCTAssertEqual(catalogIDs, ["b", "a"])
    }

    func testHiddenCollectionSyncsWithoutHomeSnapshotAndKeepsPendingLocalChoice() throws {
        let profile = activateHomeVisibilityProfile()
        defer { clearHomeVisibilityProfile(profile) }

        try applyFolderSource(
            parentID: "hidden-parent",
            addonIdentifier: "example.addon",
            contentType: "movie",
            catalogID: "popular"
        )
        TVHomeCatalogOrder.setCollectionEnabled("hidden-parent", isEnabled: false)
        XCTAssertTrue(TVHomeCatalogOrder.snapshotRows().isEmpty)

        let items = TVHomeCatalogOrder.syncItems()
        let item = try XCTUnwrap(items.first {
            ($0["is_collection"] as? Bool) == true
                && ($0["collection_id"] as? String) == "hidden-parent"
        })
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(item["enabled"] as? Bool, false)

        // A stale remote enabled value must not override the explicit choice.
        XCTAssertTrue(HomeCatalogPayloadStore.write(
            try JSONEncoder().encode([String]()),
            forKey: SettingsKey.homeCollectionDisabled
        ))
        TVHomeCatalogOrder.acknowledgeCollectionVisibility([], in: profile.suite)
        TVHomeCatalogOrder.acknowledgeCollectionVisibility(
            [(id: "hidden-parent", enabled: true)], in: profile.suite
        )
        XCTAssertEqual(TVHomeCatalogOrder.pendingCollectionVisibility()["hidden-parent"], false)
        XCTAssertTrue(TVHomeCatalogOrder.disabledCollectionIds().contains("hidden-parent"))

        // A matching item only acknowledges the edit when every duplicate agrees.
        TVHomeCatalogOrder.acknowledgeCollectionVisibility(
            [(id: "hidden-parent", enabled: false), (id: "hidden-parent", enabled: true)],
            in: profile.suite
        )
        XCTAssertEqual(TVHomeCatalogOrder.pendingCollectionVisibility()["hidden-parent"], false)
        XCTAssertTrue(HomeCatalogPayloadStore.write(
            try JSONEncoder().encode(["hidden-parent"]),
            forKey: SettingsKey.homeCollectionDisabled
        ))
        TVHomeCatalogOrder.acknowledgeCollectionVisibility(
            [(id: "hidden-parent", enabled: false)], in: profile.suite
        )
        XCTAssertNil(TVHomeCatalogOrder.pendingCollectionVisibility()["hidden-parent"])
        XCTAssertTrue(TVHomeCatalogOrder.disabledCollectionIds().contains("hidden-parent"))
    }

    func testManifestSnapshotMetadataRoundTripsAndLegacyRowsRemainReadable() throws {
        let profile = activateHomeVisibilityProfile()
        defer { clearHomeVisibilityProfile(profile) }

        let row = snapshotRow(manifestShowInHome: false)
        TVHomeCatalogOrder.writeSnapshotRows([row])
        let storageKey = "homeCatalogTitles_\(profile.id)"
        let deadline = Date().addingTimeInterval(3)
        while LargePayloadStore.read(key: storageKey, directory: "catalogSnapshots") == nil,
              Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertNotNil(LargePayloadStore.read(key: storageKey, directory: "catalogSnapshots"))
        TVHomeCatalogOrder.invalidateSnapshotCache()

        let roundTripped = try XCTUnwrap(TVHomeCatalogOrder.snapshotRows().first)
        XCTAssertEqual(roundTripped.manifestURL, row.manifestURL)
        XCTAssertEqual(roundTripped.manifestShowInHome, false)

        let legacyProfileID = "\(profile.id)-legacy"
        let legacySuite = UserDefaults(suiteName: "nuvio.tv.profile.settings.\(legacyProfileID)")!
        legacySuite.set(legacyProfileID, forKey: "nuvio.tv.profile.settings.profileID")
        let legacyPayload = try JSONSerialization.data(withJSONObject: [[
            "id": "legacy-row",
            "title": "Legacy",
            "addonId": "example.addon",
            "type": "movie",
            "catalogId": "popular",
            "key": "example.addon_movie_popular"
        ]])
        legacySuite.set(legacyPayload, forKey: SettingsKey.homeCatalogTitles)
        TVHomeCatalogOrder.invalidateSnapshotCache()
        let legacyRow = try XCTUnwrap(TVHomeCatalogOrder.snapshotRows(in: legacySuite).first)
        XCTAssertNil(legacyRow.manifestURL)
        XCTAssertNil(legacyRow.manifestShowInHome)
        LargePayloadStore.remove(key: "homeCatalogTitles_\(legacyProfileID)", directory: "catalogSnapshots")
        legacySuite.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(legacyProfileID)")
    }

    func testHomeCatalogSignatureTracksFolderSourcesAndExplicitIntentOnly() throws {
        let profile = activateHomeVisibilityProfile()
        defer { clearHomeVisibilityProfile(profile) }

        let repository = CinemetaCatalogRepository()
        let baseSignature = repository.homeCatalogInputSignature
        let row = snapshotRow()
        TVHomeCatalogOrder.save([row.id])
        TVHomeCatalogOrder.writeSnapshotRows([row])
        XCTAssertEqual(repository.homeCatalogInputSignature, baseSignature)

        try applyFolderSource(
            parentID: "folder-parent",
            addonIdentifier: "example.addon",
            contentType: "movie",
            catalogID: "popular"
        )
        let sourceSignature = repository.homeCatalogInputSignature
        XCTAssertNotEqual(sourceSignature, baseSignature)

        XCTAssertTrue(HomeCatalogPayloadStore.write(
            try JSONEncoder().encode(["folder-parent"]),
            forKey: SettingsKey.homeCollectionDisabled
        ))
        XCTAssertEqual(repository.homeCatalogInputSignature, sourceSignature)

        let key = try XCTUnwrap(row.settingsKey)
        XCTAssertTrue(HomeCatalogPayloadStore.write(
            try JSONEncoder().encode([key]),
            forKey: SettingsKey.homeCatalogExplicitEnabled
        ))
        let explicitSignature = repository.homeCatalogInputSignature
        XCTAssertNotEqual(explicitSignature, sourceSignature)

        TVHomeCatalogOrder.clearOrder()
        XCTAssertEqual(repository.homeCatalogInputSignature, sourceSignature)

        CollectionsStore.applyRemote(Data("[]".utf8))
        XCTAssertNotEqual(repository.homeCatalogInputSignature, sourceSignature)
    }

    func testAllFolderBackedHomeSourcesYieldSuccessfulEmptyCatalogPublication() async throws {
        let profile = activateHomeVisibilityProfile()
        defer { clearHomeVisibilityProfile(profile) }

        try applyFolderSource(
            parentID: "folder-parent",
            addonIdentifier: "example.addon",
            contentType: "movie",
            catalogID: "popular"
        )
        CinemetaCatalogRepository.setCinemetaDisabled(true)
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences([])

        let context = TVHomeCatalogOrder.homeVisibilityContext()
        XCTAssertFalse(CatalogHomeVisibilityResolver.shouldInclude(
            addonID: "example.addon",
            contentType: "movie",
            catalogID: "popular",
            collectionSources: context.collectionSources,
            manifestURL: URL(string: "https://example.com/manifest.json"),
            explicitHomeKeys: context.explicitHomeKeys,
            disabledHomeKeys: context.disabledCatalogKeys
        ))

        let repository = CinemetaCatalogRepository()
        var publishedCounts: [Int] = []
        for try await catalogs in repository.homeCatalogsProgressively() {
            publishedCounts.append(catalogs.count)
        }
        XCTAssertEqual(publishedCounts, [0])
        XCTAssertFalse(repository.homeCatalogLoadWasPartial)
        XCTAssertNil(repository.homeCatalogFailureSignature)
    }

    func testDeleteCatalogRowPersistentlyRemovesFromSnapshotsAndOrder() throws {
        let profile = activateHomeVisibilityProfile()
        defer { clearHomeVisibilityProfile(profile) }

        let row1 = TVHomeCatalogOrder.SnapshotRow(
            id: "addon_test.addon_movie_popular",
            title: "Popular Movies",
            addonName: "Test Addon",
            addonId: "test.addon",
            contentType: "movie",
            catalogId: "popular",
            manifestURL: "https://example.com/manifest.json",
            manifestShowInHome: true,
            settingsKey: "test.addon_movie_popular"
        )
        let row2 = TVHomeCatalogOrder.SnapshotRow(
            id: "addon_test.addon_series_popular",
            title: "Popular Series",
            addonName: "Test Addon",
            addonId: "test.addon",
            contentType: "series",
            catalogId: "popular",
            manifestURL: "https://example.com/manifest.json",
            manifestShowInHome: true,
            settingsKey: "test.addon_series_popular"
        )

        TVHomeCatalogOrder.writeSnapshotRows([row1, row2])
        TVHomeCatalogOrder.save([row1.id, row2.id])
        TVHomeCatalogOrder.setRowEnabled(row1, isEnabled: true)

        XCTAssertEqual(TVHomeCatalogOrder.snapshotRows().count, 2)
        XCTAssertEqual(TVHomeCatalogOrder.savedOrder(), [TVHomeCatalogOrder.sectionOrderKey(row1.id), TVHomeCatalogOrder.sectionOrderKey(row2.id)])

        // Delete row1
        TVHomeCatalogOrder.deleteRow(row1)

        // Verify deleted key is persisted
        XCTAssertTrue(TVHomeCatalogOrder.deletedCatalogKeys().contains("test.addon_movie_popular"))
        XCTAssertTrue(TVHomeCatalogOrder.deletedCatalogKeys().contains("addon_test.addon_movie_popular"))

        // Verify snapshot no longer contains row1
        let snapshotsAfterDelete: [TVHomeCatalogOrder.SnapshotRow] = TVHomeCatalogOrder.snapshotRows()
        XCTAssertEqual(snapshotsAfterDelete.map { $0.id }, [row2.id])

        // Verify order no longer contains row1
        let orderAfterDelete = TVHomeCatalogOrder.savedOrder()
        XCTAssertEqual(orderAfterDelete, [TVHomeCatalogOrder.sectionOrderKey(row2.id)])

        // Verify row1 is marked disabled
        XCTAssertTrue(TVHomeCatalogOrder.disabledCatalogKeys().contains("test.addon_movie_popular"))

        // Attempting to re-add row1 via replaceSnapshotRows should ignore deleted row
        TVHomeCatalogOrder.replaceSnapshotRows(
            forAddonID: "test.addon",
            addonName: "Test Addon",
            with: [row1, row2]
        )
        let snapshotAfterReplace: [TVHomeCatalogOrder.SnapshotRow] = TVHomeCatalogOrder.snapshotRows()
        XCTAssertEqual(snapshotAfterReplace.map { $0.id }, [row2.id])

        // Attempting to merge snapshot containing row1 should ignore deleted row
        let merged: [TVHomeCatalogOrder.SnapshotRow] = TVHomeCatalogOrder.mergedSnapshotRows(
            current: [row1],
            previous: [row2]
        )
        XCTAssertEqual(merged.map { $0.id }, [row2.id])
    }

    func testDeleteCollectionRowPersistentlyRemovesCollection() throws {
        let profile = activateHomeVisibilityProfile()
        defer { clearHomeVisibilityProfile(profile) }

        let collectionRow = TVHomeCatalogOrder.SnapshotRow(
            id: "collection_custom_folder_1",
            title: "My Folder",
            settingsKey: "collection_custom_folder_1"
        )

        TVHomeCatalogOrder.writeSnapshotRows([collectionRow])
        TVHomeCatalogOrder.save([collectionRow.id])

        XCTAssertEqual(TVHomeCatalogOrder.snapshotRows().count, 1)

        TVHomeCatalogOrder.deleteRow(collectionRow)

        XCTAssertTrue(TVHomeCatalogOrder.deletedCatalogKeys().contains("collection_custom_folder_1"))
        XCTAssertTrue(TVHomeCatalogOrder.disabledCollectionIds().contains("custom_folder_1"))
        XCTAssertTrue(TVHomeCatalogOrder.snapshotRows().isEmpty)
        XCTAssertTrue(TVHomeCatalogOrder.savedOrder().isEmpty)
    }

    func testCatalogAutoRefreshIntervalSetting() {
        XCTAssertEqual(SettingsKey.catalogAutoRefreshInterval, "nuvio.tv.settings.layout.catalogAutoRefreshInterval")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.catalogAutoRefreshInterval))

        let defaults = UserDefaults(suiteName: "CatalogAutoRefreshIntervalTestsDefaults")!
        defaults.removePersistentDomain(forName: "CatalogAutoRefreshIntervalTestsDefaults")

        // Default should be 1800 (30 minutes)
        let defaultInterval = defaults.object(forKey: SettingsKey.catalogAutoRefreshInterval) as? Double ?? 1800
        XCTAssertEqual(defaultInterval, 1800)

        // Can be set to 900 (15 min) or 0 (Always) or -1 (Disabled)
        defaults.set(900.0, forKey: SettingsKey.catalogAutoRefreshInterval)
        XCTAssertEqual(defaults.double(forKey: SettingsKey.catalogAutoRefreshInterval), 900.0)

        defaults.set(0.0, forKey: SettingsKey.catalogAutoRefreshInterval)
        XCTAssertEqual(defaults.double(forKey: SettingsKey.catalogAutoRefreshInterval), 0.0)

        defaults.set(-1.0, forKey: SettingsKey.catalogAutoRefreshInterval)
        XCTAssertEqual(defaults.double(forKey: SettingsKey.catalogAutoRefreshInterval), -1.0)
    }

    func testForceRefreshNotificationDefined() {
        XCTAssertEqual(TVHomeCatalogOrder.forceRefreshNotification.rawValue, "nuvio.tv.homeCatalog.forceRefresh")
    }

    func testTVHomeGridLayoutRowsAndPreviewItemCount() {
        XCTAssertEqual(TVHomeGridLayout.columns, 7)
        XCTAssertEqual(TVHomeGridLayout.defaultItemsPerRow, 7)
        XCTAssertEqual(TVHomeGridLayout.defaultRows, 3)
        XCTAssertEqual(TVHomeGridLayout.rows, 3)
        XCTAssertEqual(TVHomeGridLayout.minRows, 1)
        XCTAssertEqual(TVHomeGridLayout.maxRows, 10)
        XCTAssertEqual(TVHomeGridLayout.minItemsPerRow, 4)
        XCTAssertEqual(TVHomeGridLayout.maxItemsPerRow, 20)
        XCTAssertEqual(TVHomeGridLayout.seeAllItemsPerRow, 21)

        // Default 3 rows: 7 * 3 - 1 = 20 preview items + 1 See All card = 21 total items
        XCTAssertEqual(TVHomeGridLayout.previewItemCount, 20)
        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: 3), 20)

        // 1 row: 7 * 1 - 1 = 6 preview items + 1 See All card = 7 total items
        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: 1), 6)

        // 2 rows: 7 * 2 - 1 = 13 preview items + 1 See All card = 14 total items
        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: 2), 13)

        // 4 rows: 7 * 4 - 1 = 27 preview items
        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: 4), 27)

        // 5 rows: 7 * 5 - 1 = 34 preview items
        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: 5), 34)

        // 10 rows: 7 * 10 - 1 = 69 preview items
        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: 10), 69)

        // Boundary checks (clamped to minRows...maxRows)
        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: 0), 6)
        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: -5), 6)
        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: 15), 69)

        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: 1, itemsPerRow: 12), 11)
        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: 3, itemsPerRow: 12), 35)
        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: 1, itemsPerRow: 1), 3)
        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: 1, itemsPerRow: 30), 19)
        XCTAssertEqual(TVHomeGridLayout.gridColumns(itemsPerRow: 12).count, 12)
        XCTAssertEqual(TVHomeGridLayout.previewItemCount(rows: 1, itemsPerRow: TVHomeGridLayout.seeAllItemsPerRow), Int.max)
        XCTAssertEqual(TVHomeGridLayout.horizontalGridRows(rowCount: 2).count, 2)
    }

    func testCardSizeScalingAndGridColumnsFitting() {
        XCTAssertEqual(AppCardStyle.defaultCardSizeRaw, "Standard")
        XCTAssertEqual(AppCardStyle.cardSizeScale(for: nil), 1.00)
        XCTAssertEqual(AppCardStyle.cardSizeScale(for: "Compact"), 0.85)
        XCTAssertEqual(AppCardStyle.cardSizeScale(for: "Large"), 1.18)

        XCTAssertEqual(AppCardStyle.scaled(210, by: 1.00), 210)
        XCTAssertEqual(AppCardStyle.scaled(210, by: 0.85), 179)
        XCTAssertEqual(AppCardStyle.scaled(210, by: 1.18), 248)

        XCTAssertEqual(AppCardStyle.columnsFitting(standardCount: 5, baseWidth: 210, gap: 28, scale: 1.00), 5)
        XCTAssertEqual(AppCardStyle.columnsFitting(standardCount: 5, baseWidth: 210, gap: 28, scale: 1.18), 4)
        XCTAssertEqual(AppCardStyle.columnsFitting(standardCount: 5, baseWidth: 210, gap: 28, scale: 0.85), 5)

        let compactStrip = TVCollectionFolderCardLayout.stripHeight(layoutMode: "Modern", scale: 0.85, showsLabels: false)
        let standardStrip = TVCollectionFolderCardLayout.stripHeight(layoutMode: "Modern", scale: 1.00, showsLabels: false)
        let largeStrip = TVCollectionFolderCardLayout.stripHeight(layoutMode: "Modern", scale: 1.18, showsLabels: false)
        XCTAssertLessThan(compactStrip, standardStrip)
        XCTAssertGreaterThan(largeStrip, standardStrip)
        XCTAssertEqual(TVHomeGridLayout.effectiveItemsPerRow(7, scale: 1.18), 6)
        XCTAssertEqual(
            TVHomeGridLayout.gridContentWidth(itemsPerRow: 7, scale: 1.18),
            6 * 248 + 5 * TVHomeGridLayout.itemSpacing
        )
        XCTAssertLessThanOrEqual(
            TVHomeGridLayout.gridContentWidth(itemsPerRow: 7, scale: 1.18),
            TVHomeGridLayout.gridContentWidth(itemsPerRow: 7, scale: 1.00)
        )
    }

    func testGridRowsSettingKeyAndDefaults() {
        XCTAssertEqual(SettingsKey.gridRows, "nuvio.tv.settings.layout.gridRows")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.gridRows))

        let defaults = UserDefaults(suiteName: "GridRowsSettingsTestsDefaults")!
        defaults.removePersistentDomain(forName: "GridRowsSettingsTestsDefaults")

        let defaultRows = defaults.object(forKey: SettingsKey.gridRows) as? Int ?? TVHomeGridLayout.defaultRows
        XCTAssertEqual(defaultRows, 3)

        defaults.set(1, forKey: SettingsKey.gridRows)
        XCTAssertEqual(defaults.integer(forKey: SettingsKey.gridRows), 1)

        defaults.set(5, forKey: SettingsKey.gridRows)
        XCTAssertEqual(defaults.integer(forKey: SettingsKey.gridRows), 5)
    }

    func testGridItemsPerRowSettingKeyAndDefaults() {
        XCTAssertEqual(SettingsKey.gridItemsPerRow, "nuvio.tv.settings.layout.gridItemsPerRow")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.gridItemsPerRow))

        let defaults = UserDefaults(suiteName: "GridItemsPerRowSettingsTestsDefaults")!
        defaults.removePersistentDomain(forName: "GridItemsPerRowSettingsTestsDefaults")

        let defaultItemsPerRow = defaults.object(forKey: SettingsKey.gridItemsPerRow) as? Int
            ?? TVHomeGridLayout.defaultItemsPerRow
        XCTAssertEqual(defaultItemsPerRow, 7)

        defaults.set(12, forKey: SettingsKey.gridItemsPerRow)
        XCTAssertEqual(defaults.integer(forKey: SettingsKey.gridItemsPerRow), 12)

        defaults.set(TVHomeGridLayout.seeAllItemsPerRow, forKey: SettingsKey.gridItemsPerRow)
        XCTAssertTrue(TVHomeGridLayout.showsAllItems(itemsPerRow: defaults.integer(forKey: SettingsKey.gridItemsPerRow)))
    }

    // MARK: - Details Sections Order and Toggles (Issue #104)

    func testDetailsSectionOrderDefaultValues() {
        let suiteName = "DetailsSectionDefaultsTest_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        XCTAssertEqual(TVDetailsSectionOrder.defaultOrder, [.episodes, .cast, .related, .network, .production, .comments])
        XCTAssertEqual(TVDetailsSectionOrder.currentOrder(in: defaults), TVDetailsSectionOrder.defaultOrder)
        XCTAssertTrue(TVDetailsSectionOrder.disabledSections(in: defaults).isEmpty)
        XCTAssertEqual(TVDetailsSectionOrder.activeSections(in: defaults), TVDetailsSectionOrder.defaultOrder)
        XCTAssertEqual(TVDetailsSectionOrder.activeSectionCount(in: defaults), 6)

        for section in TVDetailsSection.allCases {
            XCTAssertTrue(TVDetailsSectionOrder.isSectionEnabled(section, in: defaults))
        }

        defaults.removePersistentDomain(forName: suiteName)
    }

    func testDetailsSectionOrderSaveAndReorder() {
        let suiteName = "DetailsSectionReorderTest_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        let newOrder: [TVDetailsSection] = [.cast, .episodes, .comments, .related, .network, .production]

        let expectation = expectation(forNotification: TVDetailsSectionOrder.changedNotification, object: nil)
        TVDetailsSectionOrder.saveOrder(newOrder, in: defaults)
        wait(for: [expectation], timeout: 1.0)

        XCTAssertEqual(TVDetailsSectionOrder.currentOrder(in: defaults), newOrder)
        XCTAssertEqual(TVDetailsSectionOrder.activeSections(in: defaults), newOrder)

        defaults.removePersistentDomain(forName: suiteName)
    }

    func testDetailsSectionOrderDisableAndEnable() {
        let suiteName = "DetailsSectionDisableTest_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        TVDetailsSectionOrder.setSectionEnabled(.cast, isEnabled: false, in: defaults)
        TVDetailsSectionOrder.setSectionEnabled(.comments, isEnabled: false, in: defaults)

        let disabled = TVDetailsSectionOrder.disabledSections(in: defaults)
        XCTAssertEqual(disabled, [.cast, .comments])
        XCTAssertFalse(TVDetailsSectionOrder.isSectionEnabled(.cast, in: defaults))
        XCTAssertFalse(TVDetailsSectionOrder.isSectionEnabled(.comments, in: defaults))
        XCTAssertTrue(TVDetailsSectionOrder.isSectionEnabled(.episodes, in: defaults))
        XCTAssertTrue(TVDetailsSectionOrder.isSectionEnabled(.related, in: defaults))

        let active = TVDetailsSectionOrder.activeSections(in: defaults)
        XCTAssertEqual(active, [.episodes, .related, .network, .production])
        XCTAssertEqual(TVDetailsSectionOrder.activeSectionCount(in: defaults), 4)

        // Re-enable cast
        TVDetailsSectionOrder.setSectionEnabled(.cast, isEnabled: true, in: defaults)
        XCTAssertTrue(TVDetailsSectionOrder.isSectionEnabled(.cast, in: defaults))
        XCTAssertEqual(TVDetailsSectionOrder.activeSectionCount(in: defaults), 5)
        XCTAssertEqual(TVDetailsSectionOrder.activeSections(in: defaults), [.episodes, .cast, .related, .network, .production])

        defaults.removePersistentDomain(forName: suiteName)
    }

    func testDetailsSectionCaseInsensitiveAndAliasDecoding() {
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "episodes"), .episodes)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "EPISODES"), .episodes)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "cast"), .cast)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "CAST"), .cast)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "more_like_this"), .related)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "MORE_LIKE_THIS"), .related)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "morelikethis"), .related)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "related"), .related)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "networks"), .network)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "NETWORKS"), .network)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "network"), .network)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "production"), .production)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "companies"), .production)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "COMPANIES"), .production)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "comments"), .comments)
        XCTAssertEqual(TVDetailsSection(caseInsensitive: "COMMENTS"), .comments)
        XCTAssertNil(TVDetailsSection(caseInsensitive: "unknown_section"))

        let suiteName = "DetailsSectionAliasTest_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        // Simulate Android app JSON payload format
        let androidPayload = ["MORE_LIKE_THIS", "CAST", "EPISODES"]
        let data = try! JSONEncoder().encode(androidPayload)
        defaults.set(data, forKey: SettingsKey.detailsSectionOrder)

        let loaded = TVDetailsSectionOrder.currentOrder(in: defaults)
        // Should decode the android keys in order, then append remaining defaults (network, production, comments)
        XCTAssertEqual(loaded, [.related, .cast, .episodes, .network, .production, .comments])

        defaults.removePersistentDomain(forName: suiteName)
    }

    func testDetailsSectionResetToDefaults() {
        let suiteName = "DetailsSectionResetTest_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        TVDetailsSectionOrder.saveOrder([.comments, .cast], in: defaults)
        TVDetailsSectionOrder.setSectionEnabled(.cast, isEnabled: false, in: defaults)
        XCTAssertNotEqual(TVDetailsSectionOrder.currentOrder(in: defaults), TVDetailsSectionOrder.defaultOrder)
        XCTAssertFalse(TVDetailsSectionOrder.disabledSections(in: defaults).isEmpty)

        TVDetailsSectionOrder.resetToDefaults(in: defaults)
        XCTAssertEqual(TVDetailsSectionOrder.currentOrder(in: defaults), TVDetailsSectionOrder.defaultOrder)
        XCTAssertTrue(TVDetailsSectionOrder.disabledSections(in: defaults).isEmpty)

        defaults.removePersistentDomain(forName: suiteName)
    }

    func testSettingsKeysIncludeDetailsSectionKeys() {
        XCTAssertEqual(SettingsKey.detailsSectionOrder, "nuvio.tv.settings.layout.detailsSectionOrder")
        XCTAssertEqual(SettingsKey.detailsSectionDisabled, "nuvio.tv.settings.layout.detailsSectionDisabled")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.detailsSectionOrder))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.detailsSectionDisabled))
    }

    func testDetailsParentalGuideSettingDefaultsOffAndPersists() {
        XCTAssertEqual(SettingsKey.detailsShowParentalGuide, "nuvio.tv.settings.layout.detailsShowParentalGuide")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.detailsShowParentalGuide))

        let suiteName = "DetailsParentalGuideSettingTest_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        XCTAssertFalse(DetailsParentalGuideSettings.isEnabled(in: defaults))

        defaults.set(true, forKey: SettingsKey.detailsShowParentalGuide)
        XCTAssertTrue(DetailsParentalGuideSettings.isEnabled(in: defaults))

        defaults.set(false, forKey: SettingsKey.detailsShowParentalGuide)
        XCTAssertFalse(DetailsParentalGuideSettings.isEnabled(in: defaults))

        defaults.removePersistentDomain(forName: suiteName)
    }

    func testPlayerParentalGuideSettingDefaultsOnAndPersists() {
        XCTAssertEqual(SettingsKey.playerShowParentalGuide, "nuvio.tv.settings.playback.showParentalGuide")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.playerShowParentalGuide))

        let suiteName = "PlayerParentalGuideSettingTest_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        XCTAssertTrue(PlayerParentalGuideSettings.isEnabled(in: defaults))

        defaults.set(false, forKey: SettingsKey.playerShowParentalGuide)
        XCTAssertFalse(PlayerParentalGuideSettings.isEnabled(in: defaults))

        defaults.set(true, forKey: SettingsKey.playerShowParentalGuide)
        XCTAssertTrue(PlayerParentalGuideSettings.isEnabled(in: defaults))

        defaults.removePersistentDomain(forName: suiteName)
    }

    func testFocusedPosterExpandingToBackdropPrefersBackgroundOverLandscapePoster() {
        let meta = NuvioMeta(
            id: "tt0903747",
            name: "Breaking Bad",
            posterUrl: "https://example.com/poster.jpg",
            backgroundUrl: "https://example.com/clean-backdrop.jpg",
            logoUrl: "https://example.com/logo.png",
            type: "series",
            landscapePosterUrl: "https://example.com/landscape-poster-with-logo.jpg"
        )

        // When expanding a focused poster to a backdrop card (isEffectivelyAlwaysLandscape == false),
        // the backdrop card must display the clean backdrop (backgroundUrl) rather than the landscape poster.
        let resolvedCardArtwork = PosterCard.resolvedLandscapeArtworkURL(
            meta: meta,
            isEffectivelyAlwaysLandscape: false
        )
        XCTAssertEqual(resolvedCardArtwork, "https://example.com/clean-backdrop.jpg")

        // The Home hero backdrop must also resolve to the clean backdrop.
        let heroBackdrop = TVHomeView.preferredBackdropURL(for: meta)
        XCTAssertEqual(heroBackdrop, "https://example.com/clean-backdrop.jpg")

        // Over the clean backdrop, the logo overlay is displayed.
        let showOverlay = PosterCard.shouldShowLandscapeOverlay(
            meta: meta,
            isEffectivelyAlwaysLandscape: false,
            showsPosterTitle: true
        )
        XCTAssertTrue(showOverlay)
    }

    func testFocusedPosterExpandingToBackdropFallsBackToLandscapePosterWhenBackgroundMissing() {
        let meta = NuvioMeta(
            id: "tt0903747",
            name: "Breaking Bad",
            posterUrl: "https://example.com/poster.jpg",
            backgroundUrl: nil,
            logoUrl: "https://example.com/logo.png",
            type: "series",
            landscapePosterUrl: "https://example.com/landscape-poster-with-logo.jpg"
        )

        let resolvedCardArtwork = PosterCard.resolvedLandscapeArtworkURL(
            meta: meta,
            isEffectivelyAlwaysLandscape: false
        )
        XCTAssertEqual(resolvedCardArtwork, "https://example.com/landscape-poster-with-logo.jpg")

        let heroBackdrop = TVHomeView.preferredBackdropURL(for: meta)
        XCTAssertEqual(heroBackdrop, "https://example.com/landscape-poster-with-logo.jpg")
    }

    func testLandscapePosterRowUsesLandscapePosterAndSuppressesDuplicateLogoOverlay() {
        let meta = NuvioMeta(
            id: "tt0903747",
            name: "Breaking Bad",
            posterUrl: "https://example.com/poster.jpg",
            backgroundUrl: "https://example.com/clean-backdrop.jpg",
            logoUrl: "https://example.com/logo.png",
            type: "series",
            landscapePosterUrl: "https://example.com/landscape-poster-with-logo.jpg"
        )

        // In a landscape poster row (isEffectivelyAlwaysLandscape == true),
        // the card displays the landscape poster.
        let resolvedCardArtwork = PosterCard.resolvedLandscapeArtworkURL(
            meta: meta,
            isEffectivelyAlwaysLandscape: true
        )
        XCTAssertEqual(resolvedCardArtwork, "https://example.com/landscape-poster-with-logo.jpg")

        // Because the landscape poster already has the logo/title baked in,
        // the card's logo overlay should be suppressed to avoid duplicate logos.
        let showOverlay = PosterCard.shouldShowLandscapeOverlay(
            meta: meta,
            isEffectivelyAlwaysLandscape: true,
            showsPosterTitle: true
        )
        XCTAssertFalse(showOverlay)

        // The screen's hero backdrop still uses the clean background fanart.
        let heroBackdrop = TVHomeView.preferredBackdropURL(for: meta)
        XCTAssertEqual(heroBackdrop, "https://example.com/clean-backdrop.jpg")
    }

    func testCalendarTodayBackdropDefersPortraitPosterFlashUntilEnrichmentFinishes() {
        let unenrichedTodayMeta = NuvioMeta(
            id: "tt1234567",
            name: "Airing Today Show",
            posterUrl: "https://example.com/portrait-poster.jpg",
            backgroundUrl: nil,
            type: "series"
        )
        let fallbackHero = NuvioMeta(
            id: "tt9999999",
            name: "Fallback Hero",
            posterUrl: "https://example.com/hero-poster.jpg",
            backgroundUrl: "https://example.com/hero-backdrop.jpg",
            type: "series"
        )

        // While enrichment is in flight for a Today card with only a portrait poster,
        // hold the current backdrop (nil) instead of flashing a zoomed portrait poster.
        XCTAssertTrue(
            TVHomeView.shouldDeferPosterBackdropFallback(
                for: unenrichedTodayMeta,
                in: TVHomeSection.calendarTodayId
            )
        )
        XCTAssertFalse(
            TVHomeView.shouldDeferPosterBackdropFallback(
                for: unenrichedTodayMeta,
                in: TVHomeSection.upcomingId
            )
        )
        XCTAssertNil(
            TVHomeView.resolvedHomeBackdropURL(
                focusedMeta: unenrichedTodayMeta,
                fallbackHero: fallbackHero,
                deferringPosterFallbackForMetaID: unenrichedTodayMeta.id
            )
        )

        // Once the Today card already carries a dedicated backdrop (from CalendarEntry,
        // Continue Watching, or completed enrichment), show it immediately.
        let enrichedTodayMeta = NuvioMeta(
            id: "tt1234567",
            name: "Airing Today Show",
            posterUrl: "https://example.com/portrait-poster.jpg",
            backgroundUrl: "https://example.com/show-backdrop.jpg",
            type: "series"
        )
        XCTAssertFalse(
            TVHomeView.shouldDeferPosterBackdropFallback(
                for: enrichedTodayMeta,
                in: TVHomeSection.calendarTodayId
            )
        )
        XCTAssertEqual(
            TVHomeView.resolvedHomeBackdropURL(
                focusedMeta: enrichedTodayMeta,
                fallbackHero: fallbackHero,
                deferringPosterFallbackForMetaID: enrichedTodayMeta.id
            ),
            "https://example.com/show-backdrop.jpg"
        )

        // If enrichment finishes without finding any backdrop, fall back to the poster
        // just like Continue Watching / Upcoming.
        XCTAssertEqual(
            TVHomeView.resolvedHomeBackdropURL(
                focusedMeta: unenrichedTodayMeta,
                fallbackHero: fallbackHero,
                deferringPosterFallbackForMetaID: nil
            ),
            "https://example.com/portrait-poster.jpg"
        )
    }

    func testTVTabOrderHasHomeFirstAndProfileNotSelectableTab() {
        let cases = TVTab.allCases
        XCTAssertEqual(cases.first, .home, "Home must be the first tab")
        XCTAssertFalse(cases.contains(.profile), "Profile must not be a selectable tab in TVTab.allCases")
    }

    func testTVTabDiscoverAppearsAfterSearchOnlyWhenSidebarSelected() {
        let defaults = ProfileSettings.current
        let original = defaults.object(forKey: SettingsKey.discoverLocation)
        defer {
            if let original {
                defaults.set(original, forKey: SettingsKey.discoverLocation)
            } else {
                defaults.removeObject(forKey: SettingsKey.discoverLocation)
            }
        }

        defaults.set("Search", forKey: SettingsKey.discoverLocation)
        XCTAssertFalse(TVTab.isDiscoverTabEnabled)
        XCTAssertFalse(TVTab.allCases.contains(.discover))

        defaults.set("Off", forKey: SettingsKey.discoverLocation)
        XCTAssertFalse(TVTab.isDiscoverTabEnabled)
        XCTAssertFalse(TVTab.allCases.contains(.discover))

        defaults.set("Sidebar", forKey: SettingsKey.discoverLocation)
        XCTAssertTrue(TVTab.isDiscoverTabEnabled)
        let cases = TVTab.allCases
        let searchIndex = cases.firstIndex(of: .search)
        let discoverIndex = cases.firstIndex(of: .discover)
        let libraryIndex = cases.firstIndex(of: .library)
        XCTAssertNotNil(discoverIndex)
        if let searchIndex, let discoverIndex, let libraryIndex {
            XCTAssertEqual(discoverIndex, searchIndex + 1)
            XCTAssertLessThan(discoverIndex, libraryIndex)
        }
        XCTAssertEqual(TVTab.discover.rawValue, "Discover")
        XCTAssertEqual(TVTab.discover.symbol, "safari")
    }

    func testStartupGraceRemainingNanosecondsAndDuration() {
        XCTAssertEqual(TVHomePrefetchPlanner.startupGraceDuration, 1.5, accuracy: 0.0001)
        XCTAssertEqual(
            TVHomePrefetchPlanner.remainingStartupGraceNanoseconds(until: 100.0, now: 98.5),
            1_500_000_000
        )
        XCTAssertEqual(
            TVHomePrefetchPlanner.remainingStartupGraceNanoseconds(until: 100.0, now: 99.25),
            750_000_000
        )
        XCTAssertEqual(
            TVHomePrefetchPlanner.remainingStartupGraceNanoseconds(until: 100.0, now: 100.0),
            0
        )
        XCTAssertEqual(
            TVHomePrefetchPlanner.remainingStartupGraceNanoseconds(until: 0.0, now: 50.0),
            0
        )
    }

    func testShouldWarmRemoteMetadataSkipsSyntheticAndAnimeIDs() {
        XCTAssertFalse(TVHomePrefetchPlanner.shouldWarmRemoteMetadata(
            for: NuvioMeta(id: "jellyfin-srv-123", name: "Local Movie", type: "movie")
        ))
        XCTAssertFalse(TVHomePrefetchPlanner.shouldWarmRemoteMetadata(
            for: NuvioMeta(id: "plex-srv-456", name: "Plex Show", type: "series")
        ))
        XCTAssertFalse(TVHomePrefetchPlanner.shouldWarmRemoteMetadata(
            for: NuvioMeta(id: "anilist:151807", name: "Solo Leveling", type: "series")
        ))
        XCTAssertTrue(TVHomePrefetchPlanner.shouldWarmRemoteMetadata(
            for: NuvioMeta(id: "tt0903747", name: "Breaking Bad", type: "series")
        ))
        XCTAssertTrue(TVHomePrefetchPlanner.shouldWarmRemoteMetadata(
            for: NuvioMeta(id: "tmdb:1396", name: "Breaking Bad", type: "series")
        ))
    }

    func testAdjacentItemsReturnsNextThenPreviousInBounds() {
        let metas = (0..<5).map { idx in
            NuvioMeta(id: "m\(idx)", name: "Movie \(idx)", type: "movie")
        }
        XCTAssertEqual(TVHomePrefetchPlanner.adjacentItems(in: metas, around: 2).map(\.id), ["m3", "m1"])
        XCTAssertEqual(TVHomePrefetchPlanner.adjacentItems(in: metas, around: 0).map(\.id), ["m1"])
        XCTAssertEqual(TVHomePrefetchPlanner.adjacentItems(in: metas, around: 4).map(\.id), ["m3"])
        XCTAssertEqual(TVHomePrefetchPlanner.adjacentItems(in: [metas[0]], around: 0), [])
    }

    func testRowTwoFromFocusBuildsItsCardsInStagesUnderTheHero() {
        func stages(_ rowDistance: Int, showsHero: Bool) -> Bool {
            TVHomePrefetchPlanner.stagesRowCardBuild(rowDistance: rowDistance, showsHero: showsHero, isFastRun: false)
        }
        // Under the hero only the focused row and the top of the next one show: the row two
        // away, where a catalog loaded on demand arrives, is off screen like the rows after it.
        XCTAssertFalse(stages(0, showsHero: true))
        XCTAssertFalse(stages(1, showsHero: true))
        XCTAssertTrue(stages(2, showsHero: true))
        XCTAssertTrue(stages(3, showsHero: true))
        // Hero Section off: the rows take the whole screen, and the row two away is on it.
        XCTAssertFalse(stages(1, showsHero: false))
        XCTAssertFalse(stages(2, showsHero: false))
        XCTAssertTrue(stages(3, showsHero: false))
    }

    func testEveryRowButTheFocusedOneBuildsInStagesInAFastRun() {
        for showsHero in [true, false] {
            XCTAssertFalse(TVHomePrefetchPlanner.stagesRowCardBuild(rowDistance: 0, showsHero: showsHero, isFastRun: true))
            XCTAssertTrue(TVHomePrefetchPlanner.stagesRowCardBuild(rowDistance: 1, showsHero: showsHero, isFastRun: true))
            XCTAssertTrue(TVHomePrefetchPlanner.stagesRowCardBuild(rowDistance: 2, showsHero: showsHero, isFastRun: true))
        }
    }

    func testRowRatingsPrefetchMetasIncludesFocusedRowAndNextItemRowSkippingPlaceholders() {
        func makeMetas(_ prefix: String, count: Int) -> [NuvioMeta] {
            (0..<count).map { NuvioMeta(id: "\(prefix)\($0)", name: "\(prefix) \($0)", type: "movie") }
        }
        let row0Items = makeMetas("r0-", count: 16)
        let overlapMeta = row0Items[2]
        let row1Placeholder = TVHomeSection(
            id: "skeleton",
            title: "Loading",
            items: [NuvioMeta(id: "ph-1", name: "Loading", type: "movie")],
            isLoadingPlaceholder: true
        )
        let row2Empty = TVHomeSection(id: "empty", title: "Empty", items: [])
        let row3Items = [overlapMeta] + makeMetas("r3-", count: 10)
        let row4Items = makeMetas("r4-", count: 4)
        let sections = [
            TVHomeSection(id: "row0", title: "Row 0", items: row0Items),
            row1Placeholder,
            row2Empty,
            TVHomeSection(id: "row3", title: "Row 3", items: row3Items),
            TVHomeSection(id: "row4", title: "Row 4", items: row4Items)
        ]

        let batch = TVHomePrefetchPlanner.rowRatingsPrefetchMetas(
            sections: sections,
            focusedSectionID: "row0",
            focusedMetaID: "r0-2"
        )
        // Focused slice: r0-2..<r0-14 (12 items) + leading r0-0, r0-1 (2 items)
        // Next real item row is row3 (skipping skeleton & empty): first 8 unique items (overlap r0-2 deduped)
        let expectedIDs = (2..<14).map { "r0-\($0)" }
            + ["r0-0", "r0-1"]
            + (0..<7).map { "r3-\($0)" }
        XCTAssertEqual(batch.map(\.id), expectedIDs)
        XCTAssertFalse(batch.contains { $0.id.hasPrefix("ph-") })
        XCTAssertFalse(batch.contains { $0.id.hasPrefix("r4-") })
    }

    func testPosterLookaheadRequestsBuildsHorizontalVerticalAndPixelSizes() {
        func posterMeta(_ id: String) -> NuvioMeta {
            NuvioMeta(
                id: id,
                name: id,
                posterUrl: "https://example.com/\(id)/poster.jpg",
                backgroundUrl: "https://example.com/\(id)/backdrop.jpg",
                type: "movie"
            )
        }
        let row0 = TVHomeSection(id: "row0", title: "Row 0", items: (0..<12).map { posterMeta("a\($0)") })
        let skeleton = TVHomeSection(
            id: "sk",
            title: "Skeleton",
            items: [posterMeta("s0")],
            isLoadingPlaceholder: true
        )
        let row1 = TVHomeSection(
            id: "row1",
            title: "Row 1 Landscape",
            items: (0..<8).map { posterMeta("b\($0)") },
            posterShape: "landscape"
        )
        let row2 = TVHomeSection(id: "row2", title: "Row 2", items: (0..<6).map { posterMeta("c\($0)") })
        let row3 = TVHomeSection(id: "row3", title: "Row 3", items: (0..<4).map { posterMeta("d\($0)") })
        let sections = [row0, skeleton, row1, row2, row3]
        let tileShapes: [String: CollectionTileShape] = [
            "row0": .poster,
            "row1": .landscape,
            "row2": .poster,
            "row3": .poster
        ]

        let requests = TVHomePrefetchPlanner.posterLookaheadRequests(
            sections: sections,
            focusedSectionID: "row0",
            focusedMetaID: "a3",
            tileShapesBySectionID: tileShapes,
            homeLayout: "Modern",
            displayScale: 2.0
        )

        // Horizontal: 5 ahead (a4..a8) + 2 behind (a1..a2) = 7 portrait @ 630px
        // Vertical 1 (row1): 4 landscape @ 1120px (b0..b3) using backdrop.jpg
        // Vertical 2 (row2): 3 portrait @ 630px (c0..c2) using poster.jpg
        let expectedURLs = (4...8).map { "https://example.com/a\($0)/poster.jpg" }
            + (1...2).map { "https://example.com/a\($0)/poster.jpg" }
            + (0..<4).map { "https://example.com/b\($0)/backdrop.jpg" }
            + (0..<3).map { "https://example.com/c\($0)/poster.jpg" }
        XCTAssertEqual(requests.map(\.url.absoluteString), expectedURLs)
        XCTAssertEqual(Array(requests.prefix(7)).map(\.maxPixelSize), Array(repeating: 630, count: 7))
        XCTAssertEqual(Array(requests[7..<11]).map(\.maxPixelSize), Array(repeating: 1120, count: 4))
        XCTAssertEqual(Array(requests.suffix(3)).map(\.maxPixelSize), Array(repeating: 630, count: 3))
    }

    func testComposeMainHomePublicationAndAdaptiveBatchingOffMainActor() async throws {
        let savedLocal = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogOrder)
        let savedSynced = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogSyncedOrder)
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogOrder)
        HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogSyncedOrder)
        defer {
            if let savedLocal {
                _ = HomeCatalogPayloadStore.write(savedLocal, forKey: SettingsKey.homeCatalogOrder)
            } else {
                HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogOrder)
            }
            if let savedSynced {
                _ = HomeCatalogPayloadStore.write(savedSynced, forKey: SettingsKey.homeCatalogSyncedOrder)
            } else {
                HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogSyncedOrder)
            }
        }

        XCTAssertEqual(
            TVHomeStore.adaptiveBatchDelayNanoseconds(catalogSectionCount: 4, pendingDeferredReadyCount: 2),
            120_000_000
        )
        XCTAssertEqual(
            TVHomeStore.adaptiveBatchDelayNanoseconds(catalogSectionCount: 6, pendingDeferredReadyCount: 2),
            180_000_000
        )

        let pinned = TVHomeSection(
            id: "\(TVHomeSection.collectionIdPrefix)pinned",
            title: "Pinned",
            items: [try title("pin-1")],
            isPinnedCollection: true
        )
        let descriptor = TVHomeSection(id: "addon-deferred", title: "Deferred", items: [])
        let ready = TVHomeSection(id: "addon-deferred", title: "Deferred", items: [try title("def-1")])
        let catalog = TVHomeSection(id: "catalog-1", title: "Popular", items: [try title("cat-1")])

        let first = await Task.detached {
            TVHomeStore.composeMainHomePublication(
                catalogSections: [catalog],
                collectionSections: [pinned],
                aiInput: nil,
                deferredAddonRowOrder: ["addon-deferred"],
                deferredAddonRowsByID: ["addon-deferred": descriptor],
                deferredReadyRowsByID: ["addon-deferred": ready],
                mainLoadingPlaceholders: [TVHomeSection(id: "catalog-1", title: "Popular", items: [], isLoadingPlaceholder: true)],
                currentSections: [],
                needsSnapshotRows: true
            )
        }.value

        XCTAssertFalse(first.isEmptyResult)
        XCTAssertFalse(first.unchanged)
        XCTAssertEqual(first.visibleSections.map(\.id), ["\(TVHomeSection.collectionIdPrefix)pinned", "catalog-1", "addon-deferred"])
        XCTAssertEqual(first.hero?.id, "pin-1")
        XCTAssertEqual(first.snapshotRows?.count, 3)

        let second = await Task.detached {
            TVHomeStore.composeMainHomePublication(
                catalogSections: [catalog],
                collectionSections: [pinned],
                aiInput: nil,
                deferredAddonRowOrder: ["addon-deferred"],
                deferredAddonRowsByID: ["addon-deferred": descriptor],
                deferredReadyRowsByID: ["addon-deferred": ready],
                mainLoadingPlaceholders: [],
                currentSections: first.visibleSections,
                needsSnapshotRows: true
            )
        }.value

        XCTAssertTrue(second.unchanged)
        XCTAssertNil(second.snapshotRows)
    }

    func testOffMainJellyfinAndPlexMetaBuildersAndPlexMergeWorkOffMainActor() async throws {
        let jfURL = URL(string: "http://127.0.0.1:8096")!
        let plexURL = URL(string: "http://127.0.0.1:32400")!
        let jfTitle = JellyfinIndexedTitle(
            contentId: "jellyfin-s1-show1",
            serverID: "s1",
            libraryID: "lib1",
            libraryName: "Shows",
            itemId: "show1",
            type: "series",
            name: "Test Show",
            overview: "Overview",
            year: 2024,
            genres: ["Drama"],
            communityRating: 8.2,
            officialRating: "TV-MA",
            premiereDate: "2024-01-01",
            runTimeTicks: 3_600_000_000,
            imdbId: "tt1234567",
            tmdbId: 42,
            primaryImageTag: "ptag",
            backdropImageTag: "btag",
            cast: nil,
            directors: nil,
            items: [
                JellyfinIndexedItem(itemId: "ep2", container: "mkv", size: 100, season: 1, episode: 2, episodeName: nil),
                JellyfinIndexedItem(itemId: "ep1", container: "mkv", size: 100, season: 1, episode: 1, episodeName: "Pilot")
            ]
        )
        let plexTitle = PlexIndexedTitle(
            contentId: "plex-p1-101",
            serverID: "p1",
            libraryID: "libP",
            libraryName: "Movies",
            ratingKey: "101",
            type: "movie",
            name: "Plex Movie",
            overview: "Desc",
            year: 2023,
            genres: ["Sci-Fi"],
            rating: 7.9,
            contentRating: "PG-13",
            premiereDate: "2023-05-05",
            durationMs: 7_200_000,
            imdbId: "tt7654321",
            tmdbId: 99,
            thumb: "/library/metadata/101/thumb",
            art: "/library/metadata/101/art",
            cast: nil,
            directors: nil,
            items: [
                PlexIndexedItem(ratingKey: "101", partKey: "/library/parts/1/1/file.mkv", container: "mkv", size: 200, durationMs: 7_200_000)
            ]
        )
        let inProgress = PlexLibraryIndex.InProgress(
            title: plexTitle,
            item: plexTitle.items[0],
            state: PlexWatchState(viewOffsetMs: 1_200_000, viewCount: 0, lastViewedAt: 1_700_000_000)
        )
        let mergeInput = PlexContinueWatchingMerge.MergeInput(
            inProgress: [inProgress],
            serverAccessByID: ["p1": PlexServerAccess(baseURL: plexURL, token: "ptoken")],
            episodeTitleTemplate: "Episode %d",
            locale: Locale(identifier: "en_US_POSIX")
        )

        let result = await Task.detached { () -> (jf: NuvioMeta?, plex: NuvioMeta?, merged: [ContinueWatchingItem]) in
            let jfMeta = JellyfinLibraryIndex.meta(
                for: jfTitle,
                requestedContentId: jfTitle.contentId,
                serverAccessByID: ["s1": JellyfinServerAccess(baseURL: jfURL, accessToken: "jtoken")],
                episodeTitleTemplate: "Episode %d",
                locale: Locale(identifier: "en_US_POSIX")
            )
            let plexMeta = PlexLibraryIndex.meta(
                for: plexTitle,
                serverAccessByID: ["p1": PlexServerAccess(baseURL: plexURL, token: "ptoken")],
                episodeTitleTemplate: "Episode %d",
                locale: Locale(identifier: "en_US_POSIX")
            )
            let prepared = PlexContinueWatchingMerge.prepareMerge(
                into: [],
                input: mergeInput,
                displayable: { _ in true }
            )
            return (jfMeta, plexMeta, prepared.merged)
        }.value

        XCTAssertEqual(result.jf?.videos?.map(\.episode), [1, 2])
        XCTAssertEqual(result.jf?.videos?.last?.title, "Episode 2")
        XCTAssertTrue(result.jf?.posterUrl?.contains("ptag") == true)
        XCTAssertEqual(result.plex?.runtime, "2h 0m")
        XCTAssertEqual(result.merged.map(\.meta.id), ["plex-p1-101"])
    }

    func testFollowAddonCatalogOrderAppliesManifestOrderAndRestoresSavedCustomOrder() {
        let store = ProfileSettings.current
        let savedFollow = store.object(forKey: SettingsKey.followAddonCatalogOrder)
        let savedStates = store.object(forKey: SettingsKey.streamAddonManifestStates)
        let savedSingle = store.object(forKey: SettingsKey.streamAddonManifestURL)
        let savedMulti = store.object(forKey: SettingsKey.streamAddonManifestURLs)
        let savedLocalOrder = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogOrder)
        let savedSyncedOrder = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogSyncedOrder)
        let savedManifestOrder = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogAddonManifestOrder)
        defer {
            if let savedFollow { store.set(savedFollow, forKey: SettingsKey.followAddonCatalogOrder) }
            else { store.removeObject(forKey: SettingsKey.followAddonCatalogOrder) }
            if let savedStates { store.set(savedStates, forKey: SettingsKey.streamAddonManifestStates) }
            else { store.removeObject(forKey: SettingsKey.streamAddonManifestStates) }
            if let savedSingle { store.set(savedSingle, forKey: SettingsKey.streamAddonManifestURL) }
            else { store.removeObject(forKey: SettingsKey.streamAddonManifestURL) }
            if let savedMulti { store.set(savedMulti, forKey: SettingsKey.streamAddonManifestURLs) }
            else { store.removeObject(forKey: SettingsKey.streamAddonManifestURLs) }
            if let savedLocalOrder { _ = HomeCatalogPayloadStore.write(savedLocalOrder, forKey: SettingsKey.homeCatalogOrder) }
            else { HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogOrder) }
            if let savedSyncedOrder { _ = HomeCatalogPayloadStore.write(savedSyncedOrder, forKey: SettingsKey.homeCatalogSyncedOrder) }
            else { HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogSyncedOrder) }
            if let savedManifestOrder { _ = HomeCatalogPayloadStore.write(savedManifestOrder, forKey: SettingsKey.homeCatalogAddonManifestOrder) }
            else { HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogAddonManifestOrder) }
        }

        let aioURL = URL(string: "https://aio.example.com/manifest.json")!
        let secondURL = URL(string: "https://second.example.com/manifest.json")!
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences([
            StreamAddonPreference(url: aioURL.absoluteString, enabled: true, name: "AIOMetadata"),
            StreamAddonPreference(url: secondURL.absoluteString, enabled: true, name: "SecondAddon")
        ], in: store)
        TVHomeCatalogOrder.recordManifestCatalogOrders([
            (manifestURL: aioURL, catalogKeys: ["aio_movie_first", "aio_series_second"]),
            (manifestURL: secondURL, catalogKeys: ["second_movie_alpha", "second_series_beta"])
        ], in: store)

        let pinned = TVHomeSection(id: "collection_pinned", title: "Pinned", items: [], isPinnedCollection: true)
        let unpinned = TVHomeSection(id: "collection_unpinned", title: "Unpinned", items: [], isPinnedCollection: false)
        let aio1 = TVHomeSection(id: "addon_aio_movie_first", title: "AIO First", items: [], contentType: "movie", catalogId: "first", addonId: "aio", manifestURL: aioURL.absoluteString)
        let aio2 = TVHomeSection(id: "addon_aio_series_second", title: "AIO Second", items: [], contentType: "series", catalogId: "second", addonId: "aio", manifestURL: aioURL.absoluteString)
        let sec1 = TVHomeSection(id: "addon_second_movie_alpha", title: "Second Alpha", items: [], contentType: "movie", catalogId: "alpha", addonId: "second", manifestURL: secondURL.absoluteString)
        let sec2 = TVHomeSection(id: "addon_second_series_beta", title: "Second Beta", items: [], contentType: "series", catalogId: "beta", addonId: "second", manifestURL: secondURL.absoluteString)

        let customKeys = [
            "collection_pinned",
            "second_series_beta",
            "aio_series_second",
            "collection_unpinned",
            "second_movie_alpha",
            "aio_movie_first"
        ]
        TVHomeCatalogOrder.save(customKeys)
        TVHomeCatalogOrder.setFollowAddonOrderEnabled(false, in: store)

        let inputSections = [sec2, aio2, unpinned, sec1, pinned, aio1]
        XCTAssertEqual(
            TVHomeCatalogOrder.applyKeepingPinnedCollectionsFirst(to: inputSections).map(\.id),
            [
                "collection_pinned",
                "addon_second_series_beta",
                "addon_aio_series_second",
                "collection_unpinned",
                "addon_second_movie_alpha",
                "addon_aio_movie_first"
            ]
        )

        let repo = CinemetaCatalogRepository()
        let customSignature = repo.homeCatalogInputSignature

        // Turn Addon Order ON: manifest order applies while custom order stays saved.
        TVHomeCatalogOrder.setFollowAddonOrderEnabled(true, in: store)
        XCTAssertNotEqual(repo.homeCatalogInputSignature, customSignature)
        XCTAssertEqual(TVHomeCatalogOrder.savedOrder(), customKeys)
        XCTAssertEqual(
            TVHomeCatalogOrder.applyKeepingPinnedCollectionsFirst(to: inputSections).map(\.id),
            [
                "collection_pinned",
                "addon_aio_movie_first",
                "addon_aio_series_second",
                "addon_second_movie_alpha",
                "addon_second_series_beta",
                "collection_unpinned"
            ]
        )

        let snapshotRows = inputSections.map {
            TVHomeCatalogOrder.SnapshotRow(
                id: $0.id,
                title: $0.title,
                addonName: $0.addonName,
                addonId: $0.addonId,
                contentType: $0.contentType,
                catalogId: $0.catalogId,
                manifestURL: $0.manifestURL,
                settingsKey: $0.catalogSettingsKey
            )
        }
        XCTAssertEqual(
            TVHomeCatalogOrder.applyAddonOrder(toSnapshotRows: snapshotRows, pinnedCollectionIDs: ["pinned"], in: store).map(\.id),
            [
                "collection_pinned",
                "addon_aio_movie_first",
                "addon_aio_series_second",
                "addon_second_movie_alpha",
                "addon_second_series_beta",
                "collection_unpinned"
            ]
        )

        // An unpinned collection placed between two add-ons stays at the add-on boundary.
        let boundaryKeys = [
            "collection_pinned",
            "aio_series_second",
            "aio_movie_first",
            "collection_unpinned",
            "second_series_beta",
            "second_movie_alpha"
        ]
        TVHomeCatalogOrder.save(boundaryKeys)
        XCTAssertEqual(
            TVHomeCatalogOrder.applyKeepingPinnedCollectionsFirst(to: inputSections).map(\.id),
            [
                "collection_pinned",
                "addon_aio_movie_first",
                "addon_aio_series_second",
                "collection_unpinned",
                "addon_second_movie_alpha",
                "addon_second_series_beta"
            ]
        )

        // Restore original customKeys and reorder add-ons in Settings → Add-ons.
        TVHomeCatalogOrder.save(customKeys)
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences([
            StreamAddonPreference(url: secondURL.absoluteString, enabled: true, name: "SecondAddon"),
            StreamAddonPreference(url: aioURL.absoluteString, enabled: true, name: "AIOMetadata")
        ], in: store)
        XCTAssertEqual(
            TVHomeCatalogOrder.applyKeepingPinnedCollectionsFirst(to: inputSections).map(\.id),
            [
                "collection_pinned",
                "addon_second_movie_alpha",
                "addon_second_series_beta",
                "addon_aio_movie_first",
                "addon_aio_series_second",
                "collection_unpinned"
            ]
        )

        // Turning Addon Order OFF restores the saved Custom Order.
        TVHomeCatalogOrder.setFollowAddonOrderEnabled(false, in: store)
        XCTAssertEqual(TVHomeCatalogOrder.savedOrder(), customKeys)
        XCTAssertEqual(
            TVHomeCatalogOrder.applyKeepingPinnedCollectionsFirst(to: inputSections).map(\.id),
            [
                "collection_pinned",
                "addon_second_series_beta",
                "addon_aio_series_second",
                "collection_unpinned",
                "addon_second_movie_alpha",
                "addon_aio_movie_first"
            ]
        )
    }

    func testSyncItemsPreservesCustomOrderWhileFollowAddonOrderIsEnabled() {
        let store = ProfileSettings.current
        let savedFollow = store.object(forKey: SettingsKey.followAddonCatalogOrder)
        let savedLocalOrder = HomeCatalogPayloadStore.data(forKey: SettingsKey.homeCatalogOrder)
        let savedSnapshot = TVHomeCatalogOrder.snapshotRows(in: store)
        defer {
            if let savedFollow { store.set(savedFollow, forKey: SettingsKey.followAddonCatalogOrder) }
            else { store.removeObject(forKey: SettingsKey.followAddonCatalogOrder) }
            if let savedLocalOrder { _ = HomeCatalogPayloadStore.write(savedLocalOrder, forKey: SettingsKey.homeCatalogOrder) }
            else { HomeCatalogPayloadStore.remove(forKey: SettingsKey.homeCatalogOrder) }
            TVHomeCatalogOrder.writeSnapshotRows(savedSnapshot, in: store)
            TVHomeCatalogOrder.waitForSnapshotPersistenceForTesting()
        }

        let rowA = TVHomeCatalogOrder.SnapshotRow(
            id: "addon_aio_movie_first",
            title: "First",
            addonName: "AIO",
            addonId: "aio",
            contentType: "movie",
            catalogId: "first",
            settingsKey: "aio_movie_first"
        )
        let rowB = TVHomeCatalogOrder.SnapshotRow(
            id: "addon_aio_movie_second",
            title: "Second",
            addonName: "AIO",
            addonId: "aio",
            contentType: "movie",
            catalogId: "second",
            settingsKey: "aio_movie_second"
        )
        TVHomeCatalogOrder.save(["aio_movie_second", "aio_movie_first"])
        TVHomeCatalogOrder.writeSnapshotRows([rowA, rowB], in: store)
        TVHomeCatalogOrder.waitForSnapshotPersistenceForTesting()
        TVHomeCatalogOrder.setFollowAddonOrderEnabled(true, in: store)

        let syncedCatalogIDs = TVHomeCatalogOrder.syncItems()
            .filter { ($0["is_collection"] as? Bool) == false }
            .compactMap { $0["catalog_id"] as? String }
        XCTAssertEqual(syncedCatalogIDs, ["second", "first"])
    }
}

private final class ParentalGuideDetailsRepository: MockCatalogRepository {
    override func getMetadata(id: String, type: String) async throws -> NuvioMeta {
        NuvioMeta(
            id: id,
            name: id,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: ContentWarningsRepository.normalizedIMDbID(id),
            tmdbId: nil,
            type: type
        )
    }

    override func getStreams(id: String, type: String) async throws -> [NuvioStream] {
        []
    }
}

@MainActor
final class DetailsParentalGuideTests: XCTestCase {
    private var cancellables = Set<AnyCancellable>()

    override func tearDown() {
        cancellables.removeAll()
        ProfileSettings.clearActiveProfile()
        super.tearDown()
    }

    func testContentWarningsDecodeDominantSeverityAndSortOrder() throws {
        let json = """
        {
          "parentsGuide": [
            {
              "category": "SEXUAL_CONTENT",
              "severityBreakdowns": [
                { "severityLevel": "none", "voteCount": 14 },
                { "severityLevel": "mild", "voteCount": 9 }
              ]
            },
            {
              "category": "PROFANITY",
              "severityBreakdowns": [
                { "severityLevel": "none", "voteCount": 2 },
                { "severityLevel": "mild", "voteCount": 5 },
                { "severityLevel": "moderate", "voteCount": 11 }
              ]
            },
            {
              "category": "VIOLENCE",
              "severityBreakdowns": [
                { "severityLevel": "none", "voteCount": 1 },
                { "severityLevel": "moderate", "voteCount": 8 },
                { "severityLevel": "severe", "voteCount": 19 }
              ]
            },
            {
              "category": "ALCOHOL_DRUGS",
              "severityBreakdowns": [
                { "severityLevel": "none", "voteCount": 3 },
                { "severityLevel": "mild", "voteCount": 6 }
              ]
            }
          ]
        }
        """

        let warnings = try ContentWarningsRepository.decodeWarnings(from: Data(json.utf8))
        XCTAssertEqual(warnings, [
            PlayerContentWarning(category: .violence, severity: "severe"),
            PlayerContentWarning(category: .profanity, severity: "moderate"),
            PlayerContentWarning(category: .alcohol, severity: "mild")
        ])
        XCTAssertEqual(warnings[0].severityLevel, .severe)
        XCTAssertEqual(warnings[1].severityLevel, .moderate)
        XCTAssertEqual(warnings[2].severityLevel, .mild)
    }

    func testContentWarningsIDExtractionHandlesPrefixedAndTMDBIDs() {
        let meta = NuvioMeta(
            id: "series:tt15398776:1:2",
            name: "Example",
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "TT15398776",
            tmdbId: 872585,
            type: "movie"
        )
        XCTAssertEqual(ContentWarningsRepository.directIMDbIDs(for: meta), ["tt15398776"])
        XCTAssertEqual(ContentWarningsRepository.tmdbIDs(for: meta), [872585])

        let tmdbOnly = NuvioMeta(
            id: "tmdb:12345",
            name: "TMDB Title",
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: "movie"
        )
        XCTAssertTrue(ContentWarningsRepository.directIMDbIDs(for: tmdbOnly).isEmpty)
        XCTAssertEqual(ContentWarningsRepository.tmdbIDs(for: tmdbOnly), [12345])
    }

    func testParentalGuideSkippedWhenSettingDisabled() async {
        let repo = ParentalGuideDetailsRepository()
        var loaderCallCount = 0
        let vm = DetailsViewModel(
            repository: repo,
            streamDiscoveryMode: .repository,
            deferredPreparationDelay: {},
            enrichmentStarter: { _, _ in },
            isParentalGuideEnabled: { false },
            parentalGuideLoader: { _ in
                loaderCallCount += 1
                return [PlayerContentWarning(category: .violence, severity: "moderate")]
            }
        )

        await vm.loadDetails(id: "tt0468569", type: "movie").value
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(loaderCallCount, 0)
        XCTAssertTrue(vm.uiState.parentalGuide.isEmpty)
    }

    func testParentalGuideLoadsWhenEnabledAndRespondsToSettingToggle() async {
        let repo = ParentalGuideDetailsRepository()
        var settingEnabled = false
        var loaderCallCount = 0
        let expected = [
            PlayerContentWarning(category: .violence, severity: "moderate"),
            PlayerContentWarning(category: .profanity, severity: "mild")
        ]
        let loaded = expectation(description: "parental guide loaded")

        let vm = DetailsViewModel(
            repository: repo,
            streamDiscoveryMode: .repository,
            deferredPreparationDelay: {},
            enrichmentStarter: { _, _ in },
            isParentalGuideEnabled: { settingEnabled },
            parentalGuideLoader: { _ in
                loaderCallCount += 1
                return expected
            }
        )

        var didFulfillLoaded = false
        vm.$uiState
            .sink { state in
                if !didFulfillLoaded && state.parentalGuide == expected {
                    didFulfillLoaded = true
                    loaded.fulfill()
                }
            }
            .store(in: &cancellables)

        await vm.loadDetails(id: "tt0468569", type: "movie").value
        XCTAssertEqual(loaderCallCount, 0)
        XCTAssertTrue(vm.uiState.parentalGuide.isEmpty)

        // Turning the option ON fetches and displays the parental guide.
        settingEnabled = true
        vm.refreshParentalGuideVisibility()
        await fulfillment(of: [loaded], timeout: 2.0)
        XCTAssertEqual(loaderCallCount, 1)
        XCTAssertEqual(vm.uiState.parentalGuide, expected)

        // Turning the option OFF clears the parental guide immediately.
        settingEnabled = false
        vm.refreshParentalGuideVisibility()
        XCTAssertTrue(vm.uiState.parentalGuide.isEmpty)
    }

    func testStaleParentalGuideResponseIsIgnoredAfterTitleSwitch() async {
        let repo = ParentalGuideDetailsRepository()
        let firstEntered = expectation(description: "first parental guide started")
        let secondLoaded = expectation(description: "second parental guide loaded")
        let firstGate = AsyncStream<Void>.makeStream()
        let firstWarnings = [PlayerContentWarning(category: .nudity, severity: "severe")]
        let secondWarnings = [PlayerContentWarning(category: .profanity, severity: "mild")]

        let vm = DetailsViewModel(
            repository: repo,
            streamDiscoveryMode: .repository,
            deferredPreparationDelay: {},
            enrichmentStarter: { _, _ in },
            isParentalGuideEnabled: { true },
            parentalGuideLoader: { meta in
                if meta.id == "tt1111111" {
                    firstEntered.fulfill()
                    for await _ in firstGate.stream { break }
                    return firstWarnings
                }
                return secondWarnings
            }
        )

        var didFulfillSecond = false
        vm.$uiState
            .sink { state in
                if !didFulfillSecond && state.meta?.id == "tt2222222" && state.parentalGuide == secondWarnings {
                    didFulfillSecond = true
                    secondLoaded.fulfill()
                }
            }
            .store(in: &cancellables)

        await vm.loadDetails(id: "tt1111111", type: "movie").value
        await fulfillment(of: [firstEntered], timeout: 2.0)

        await vm.loadDetails(id: "tt2222222", type: "movie").value
        await fulfillment(of: [secondLoaded], timeout: 2.0)

        firstGate.continuation.yield(())
        firstGate.continuation.finish()
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(vm.uiState.meta?.id, "tt2222222")
        XCTAssertEqual(vm.uiState.parentalGuide, secondWarnings)
    }
}

/// Settings → Layout → Home Layout → TV App.
final class TVAppHomeLayoutTests: XCTestCase {
    /// TV App's rows move as the Apple TV app's do: focus crosses the cards on screen and
    /// tvOS scrolls the row once focus reaches its edge. The other layouts keep the focused
    /// card under the row's title, which the row does by moving itself.
    func testOnlyTVAppLetsTheSystemScrollItsRows() {
        XCTAssertTrue(TVAppHome.usesSystemRowScroll(TVAppHome.layout))
        for layout in ["Modern", "Grid View", "Compact"] {
            XCTAssertFalse(TVAppHome.usesSystemRowScroll(layout), layout)
        }
    }

    /// A row tvOS scrolls ends with its last card at the row's own margin. A row that moves
    /// itself leaves room for the last card to come under the title, and room to build cards.
    func testASystemScrolledRowEndsAtItsMargin() {
        XCTAssertEqual(
            TVAppHome.rowTrailingRoom(systemScroll: true, titleLeading: 80, stripWidth: 2080, cardWidth: 400, buildRoom: 500),
            80
        )
        XCTAssertEqual(
            TVAppHome.rowTrailingRoom(systemScroll: false, titleLeading: 80, stripWidth: 2080, cardWidth: 400, buildRoom: 500),
            2100
        )
        // A card wider than the strip still leaves the title's margin after it.
        XCTAssertEqual(
            TVAppHome.rowTrailingRoom(systemScroll: false, titleLeading: 80, stripWidth: 400, cardWidth: 400, buildRoom: 0),
            80
        )
    }

    func testTVAppIsAGridLayoutWithOneRowPerCatalog() {
        XCTAssertTrue(TVHomeLayout.isGrid(TVAppHome.layout))
        XCTAssertTrue(TVHomeLayout.showsOneRowPerCatalog(TVAppHome.layout))
        XCTAssertEqual(TVHomeLayout.effectiveGridRows(3, layout: TVAppHome.layout), 1)
        XCTAssertEqual(
            TVHomeLayout.effectiveGridItemsPerRow(7, layout: TVAppHome.layout),
            TVHomeGridLayout.seeAllItemsPerRow
        )

        // The other layouts are as they were.
        XCTAssertFalse(TVHomeLayout.showsOneRowPerCatalog("Grid View"))
        XCTAssertEqual(TVHomeLayout.effectiveGridRows(3, layout: "Grid View"), 3)
        XCTAssertFalse(TVHomeLayout.isGrid("Modern"))
        XCTAssertFalse(TVHomeLayout.isGrid("Compact"))
    }

    func testTVAppCardsHaveTheAppleTVAppSizesAndSpacing() {
        let layout = TVAppHome.layout
        XCTAssertEqual(TVCollectionFolderCardLayout.cardWidth(shape: .poster, layoutMode: layout), 260)
        XCTAssertEqual(TVCollectionFolderCardLayout.cardHeight(layoutMode: layout, shape: .poster), 390)
        // The Apple TV app's large landscape card, as in its MLS and Recently Watched rows.
        XCTAssertEqual(TVCollectionFolderCardLayout.cardWidth(shape: .landscape, layoutMode: layout), 410)
        XCTAssertEqual(TVCollectionFolderCardLayout.cardHeight(layoutMode: layout, shape: .landscape), 278)
        // Continue Watching, Upcoming and Today use its smaller Continue Watching card.
        XCTAssertEqual(
            TVCollectionFolderCardLayout.cardWidth(shape: .landscape, layoutMode: layout, continueRow: true),
            320
        )
        XCTAssertEqual(
            TVCollectionFolderCardLayout.cardHeight(layoutMode: layout, shape: .landscape, continueRow: true),
            226
        )
        XCTAssertTrue(TVAppHome.usesContinueCardSize(TVHomeSection.continueWatchingId))
        XCTAssertTrue(TVAppHome.usesContinueCardSize(TVHomeSection.upcomingId))
        XCTAssertTrue(TVAppHome.usesContinueCardSize(TVHomeSection.calendarTodayId))
        XCTAssertFalse(TVAppHome.usesContinueCardSize("addon:catalog"))
        // A poster stays a poster in a Continue Watching row.
        XCTAssertEqual(
            TVCollectionFolderCardLayout.cardHeight(layoutMode: layout, shape: .poster, continueRow: true),
            390
        )
        XCTAssertEqual(TVCollectionFolderCardLayout.rowSpacing(layoutMode: layout), 40)
        // The card size setting scales them as in the other layouts.
        XCTAssertEqual(TVCollectionFolderCardLayout.cardWidth(shape: .poster, layoutMode: layout, scale: 1.18), 307)
        // A landscape row is shorter than a poster row.
        XCTAssertLessThan(
            TVCollectionFolderCardLayout.stripHeight(layoutMode: layout, showsLabels: false, shape: .landscape),
            TVCollectionFolderCardLayout.stripHeight(layoutMode: layout, showsLabels: false, shape: .poster)
        )
    }

    func testOtherLayoutsGiveEveryShapeThePosterHeight() {
        XCTAssertEqual(TVCollectionFolderCardLayout.cardHeight(layoutMode: "Modern", shape: .landscape), 315)
        XCTAssertEqual(TVCollectionFolderCardLayout.cardHeight(layoutMode: "Compact", shape: .landscape), 255)
        XCTAssertEqual(TVCollectionFolderCardLayout.rowSpacing(layoutMode: "Grid View"), 28)
    }

    func testPageAppearanceChoosesTheLightOrDarkPage() {
        XCTAssertFalse(TVAppHome.pageIsDark("Light", systemIsDark: true))
        XCTAssertTrue(TVAppHome.pageIsDark("Dark", systemIsDark: false))
        XCTAssertTrue(TVAppHome.pageIsDark("System", systemIsDark: true))
        XCTAssertFalse(TVAppHome.pageIsDark("System", systemIsDark: false))
        // An unknown stored value keeps the light page, the layout's first look.
        XCTAssertFalse(TVAppHome.pageIsDark("", systemIsDark: true))
        XCTAssertEqual(TVAppHome.PageAppearance.allCases.map(\.rawValue), ["Light", "Dark", "System"])
    }

    /// The System page appearance reads tvOS's setting from the window scene. Info.plist's
    /// UIUserInterfaceStyle Dark, or a dark override on the root view controller (what
    /// `.preferredColorScheme(.dark)` sets), makes tvOS report Dark there whatever its
    /// setting, so Nuvio stays dark through the window's override (`DarkWindowPin`).
    @MainActor
    func testNuvioStaysDarkThroughTheWindowSoTheSceneKeepsTheTVOSAppearance() throws {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "UIUserInterfaceStyle") as? String, "Automatic")
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = try XCTUnwrap(scene.windows.first { $0.rootViewController != nil })
        let deadline = Date().addingTimeInterval(5)
        while window.overrideUserInterfaceStyle != .dark, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
        XCTAssertEqual(window.traitCollection.userInterfaceStyle, .dark)
        XCTAssertEqual(window.rootViewController?.overrideUserInterfaceStyle, .unspecified)
        TVSystemAppearance.shared.refresh()
        XCTAssertEqual(TVSystemAppearance.shared.isDark, scene.traitCollection.userInterfaceStyle == .dark)
    }

    func testRowTitlesAreDarkOnTheLightPageAndWhiteOverTheArt() {
        XCTAssertEqual(TVAppHome.rowTitleColor(lightPage: true, onArt: false), TVAppHome.text)
        XCTAssertEqual(TVAppHome.rowTitleColor(lightPage: true, onArt: true), .white)
        XCTAssertEqual(TVAppHome.rowTitleColor(lightPage: false, onArt: false), .white)
    }

    func testTVAppPrefetchesGridTitlesAtTheSizeTheGridCardDecodes() throws {
        func meta(_ id: String, posterShape: String?) -> NuvioMeta {
            NuvioMeta(
                id: id,
                name: id,
                description: nil,
                posterUrl: "https://example.com/\(id).jpg",
                backgroundUrl: nil,
                logoUrl: nil,
                imdbId: nil,
                tmdbId: nil,
                type: "movie",
                year: 2026,
                genres: [],
                posterShape: posterShape
            )
        }
        let square = meta("square", posterShape: "square")
        let poster = meta("poster", posterShape: nil)

        for option in CardSizeOption.allCases {
            // TVHomeCatalogGridSection draws TV App's posters at the grid size times 260/210,
            // and PosterGridCard decodes at the longer side of that frame.
            let gridScale = option.scale
                * (TVAppHome.cardSize(.poster).width / TVHomeGridLayout.posterWidth)
            let gridDecodeSize = Int(ceil(max(
                TVHomeGridLayout.scaledWidth(gridScale),
                TVHomeGridLayout.scaledHeight(gridScale)
            ) * 2))

            for (title, tileShape) in [
                (square, CollectionTileShape.poster),
                (poster, .poster),
                (poster, .square),
            ] {
                let request = try XCTUnwrap(PosterCard.preferredArtworkRequest(
                    meta: title,
                    tileShape: tileShape,
                    homeLayout: TVAppHome.layout,
                    cardSizeScale: option.scale,
                    displayScale: 2
                ))
                XCTAssertEqual(
                    request.maxPixelSize,
                    gridDecodeSize,
                    "\(title.id) in a \(tileShape) row at \(option.rawValue)"
                )
            }
        }

        // Default rows still draw a square title as a square.
        let defaultSquare = try XCTUnwrap(PosterCard.preferredArtworkRequest(
            meta: square,
            tileShape: .poster,
            homeLayout: "Modern",
            displayScale: 2
        ))
        XCTAssertEqual(defaultSquare.maxPixelSize, 630)

        // TV App's Continue Watching cards are 320 wide.
        let backdropTitle = NuvioMeta(
            id: "backdrop",
            name: "backdrop",
            description: nil,
            posterUrl: "https://example.com/backdrop-poster.jpg",
            backgroundUrl: "https://example.com/backdrop.jpg",
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: "movie",
            year: 2026,
            genres: [],
            posterShape: nil
        )
        let continueCard = try XCTUnwrap(PosterCard.preferredArtworkRequest(
            meta: backdropTitle,
            tileShape: .landscape,
            homeLayout: TVAppHome.layout,
            isContinueOrUpcomingCard: true,
            displayScale: 2
        ))
        XCTAssertEqual(continueCard.maxPixelSize, 640)
    }

    /// The lookahead sizes TV App's Upcoming and Today cards like Continue Watching's, 320 wide,
    /// and a large landscape card at 410.
    func testTVAppLookaheadSizesUpcomingAndTodayLikeContinueWatching() {
        func backdropMeta(_ id: String) -> NuvioMeta {
            NuvioMeta(
                id: id,
                name: id,
                posterUrl: "https://example.com/\(id)/poster.jpg",
                backgroundUrl: "https://example.com/\(id)/backdrop.jpg",
                type: "movie"
            )
        }
        func landscapeRow(_ id: String, _ itemID: String) -> TVHomeSection {
            TVHomeSection(id: id, title: id, items: [backdropMeta(itemID)], posterShape: "landscape")
        }
        func pixelSize(of itemID: String, below rows: [TVHomeSection]) -> Int? {
            let focusedRow = TVHomeSection(id: "row0", title: "Row 0", items: [backdropMeta("a0")])
            let sections = [focusedRow] + rows
            var shapes: [String: CollectionTileShape] = ["row0": .poster]
            for row in rows { shapes[row.id] = .landscape }
            return TVHomePrefetchPlanner.posterLookaheadRequests(
                sections: sections,
                focusedSectionID: "row0",
                focusedMetaID: "a0",
                tileShapesBySectionID: shapes,
                homeLayout: TVAppHome.layout,
                displayScale: 2
            )
            .first { $0.url.absoluteString == "https://example.com/\(itemID)/backdrop.jpg" }?
            .maxPixelSize
        }

        let continueRows = [
            landscapeRow(TVHomeSection.upcomingId, "u0"),
            landscapeRow(TVHomeSection.calendarTodayId, "t0"),
        ]
        XCTAssertEqual(pixelSize(of: "u0", below: continueRows), 640)
        XCTAssertEqual(pixelSize(of: "t0", below: continueRows), 640)
        XCTAssertEqual(pixelSize(of: "l0", below: [landscapeRow("addon:landscape", "l0")]), 820)
    }
}

/// A collection folder's TV App card, chosen in its folder editor and kept on this Apple TV.
final class TVAppFolderCardStyleTests: XCTestCase {
    private func folder(
        _ shape: CollectionTileShape,
        style: TVAppHome.FolderCardStyle? = nil,
        id: String = "f1"
    ) -> TVCollectionFolderItem {
        TVCollectionFolderItem(
            collectionId: "c1",
            folder: NuvioCollectionFolder(id: id, title: "Folder", tileShape: shape),
            sources: [],
            tvAppCardStyle: style
        )
    }

    func testStylesHaveTheAppleTVAppSizes() {
        XCTAssertEqual(TVAppHome.FolderCardStyle.poster.size, CGSize(width: 260, height: 390))
        XCTAssertEqual(TVAppHome.FolderCardStyle.landscape.size, CGSize(width: 410, height: 278))
        XCTAssertEqual(TVAppHome.FolderCardStyle.smallLandscape.size, CGSize(width: 320, height: 226))
        XCTAssertEqual(TVAppHome.FolderCardStyle.featured.size, CGSize(width: 560, height: 700))
    }

    func testTVAppDrawsAFolderAtItsStyleOrElseItsTileShape() {
        let layout = TVAppHome.layout
        XCTAssertEqual(TVCollectionFolderCardLayout.cardWidth(folder: folder(.landscape), layoutMode: layout), 410)
        XCTAssertEqual(TVCollectionFolderCardLayout.cardHeight(folder: folder(.landscape), layoutMode: layout), 278)
        let featured = folder(.landscape, style: .featured)
        XCTAssertEqual(TVCollectionFolderCardLayout.cardWidth(folder: featured, layoutMode: layout), 560)
        XCTAssertEqual(TVCollectionFolderCardLayout.cardHeight(folder: featured, layoutMode: layout), 700)
        // The card size setting scales a styled card like every TV App card.
        XCTAssertEqual(
            TVCollectionFolderCardLayout.cardWidth(folder: folder(.poster, style: .smallLandscape), layoutMode: layout, scale: 1.1),
            352
        )
    }

    func testTheOtherLayoutsLeaveOutTheStyle() {
        let styled = folder(.poster, style: .featured)
        XCTAssertEqual(
            TVCollectionFolderCardLayout.cardWidth(folder: styled, layoutMode: "Modern"),
            TVCollectionFolderCardLayout.cardWidth(shape: .poster, layoutMode: "Modern")
        )
        XCTAssertEqual(
            TVCollectionFolderCardLayout.cardHeight(folder: styled, layoutMode: "Modern"),
            TVCollectionFolderCardLayout.cardHeight(layoutMode: "Modern")
        )
    }

    func testAFolderRowIsAsTallAsItsTallestCard() {
        let layout = TVAppHome.layout
        let row = [folder(.landscape, id: "a"), folder(.landscape, style: .featured, id: "b")]
        // The featured card, and the room it needs when focused: 34 pt above, 46 pt below.
        XCTAssertEqual(
            TVCollectionFolderCardLayout.stripHeight(layoutMode: layout, showsLabels: false, folders: row),
            700 + 34 + 46
        )
        // Without styles the tallest tile shape sets the height, as before.
        XCTAssertEqual(
            TVCollectionFolderCardLayout.stripHeight(
                layoutMode: layout, showsLabels: false, folders: [folder(.landscape), folder(.square, id: "s")]
            ),
            TVCollectionFolderCardLayout.stripHeight(layoutMode: layout, showsLabels: false, shape: .square)
        )
        // The other layouts draw every folder card as tall as a poster.
        XCTAssertEqual(
            TVCollectionFolderCardLayout.stripHeight(layoutMode: "Modern", showsLabels: true, folders: row),
            TVCollectionFolderCardLayout.stripHeight(layoutMode: "Modern", showsLabels: true)
        )
    }

    func testAFolderRowLeavesRoomForItsFocusedTallestCard() {
        let layout = TVAppHome.layout
        // A focused card grows by focusScale about its centre and casts its shadow downwards.
        let styles: [TVAppHome.FolderCardStyle?] = [nil] + TVAppHome.FolderCardStyle.allCases.map { $0 }
        for size in CardSizeOption.allCases {
            for style in styles {
                for shape in CollectionTileShape.allCases {
                    let height = TVCollectionFolderCardLayout.cardHeight(
                        folder: folder(shape, style: style), layoutMode: layout, scale: size.scale
                    )
                    let padding = TVCollectionFolderCardLayout.folderStripPadding(
                        layoutMode: layout, tallestCardHeight: height
                    )
                    let growth = height * (TVAppHome.focusScale - 1) / 2
                    let context = "\(size.rawValue) \(style?.rawValue ?? "tile shape") \(shape.rawValue)"
                    // The art itself always fits; the soft shadow edge may lose under half a point,
                    // as the padding is in whole points.
                    XCTAssertGreaterThanOrEqual(padding.top, growth, context)
                    XCTAssertGreaterThanOrEqual(
                        padding.top + 0.5, growth + TVAppHome.focusShadowRadius - TVAppHome.focusShadowY, context
                    )
                    XCTAssertGreaterThanOrEqual(
                        padding.bottom + 0.5, growth + TVAppHome.focusShadowRadius + TVAppHome.focusShadowY, context
                    )
                    if style == nil {
                        // Rows without a style keep the room they had.
                        XCTAssertEqual(padding.top, TVHomeLayout.stripVerticalPadding, context)
                        XCTAssertEqual(padding.bottom, TVCollectionFolderCardLayout.stripBottomPadding(layoutMode: layout), context)
                    }
                }
            }
        }
        // The other layouts keep their padding.
        let modern = TVCollectionFolderCardLayout.folderStripPadding(layoutMode: "Modern", tallestCardHeight: 700)
        XCTAssertEqual(modern.top, TVHomeLayout.stripVerticalPadding)
        XCTAssertEqual(modern.bottom, TVCollectionFolderCardLayout.stripBottomPadding(layoutMode: "Modern"))
    }

    func testTheStyleKeyStaysOutOfSyncedSettings() {
        // Account sync and iCloud settings sync carry only SettingsKey.all.
        XCTAssertFalse(SettingsKey.all.contains(CollectionTVAppCardStyles.storageKey))
    }

    func testScrollingPassesEachCardsOwnWidth() {
        let row = [folder(.poster, style: .featured, id: "a"), folder(.poster, id: "b"), folder(.poster, id: "c")]
        XCTAssertEqual(
            TVCollectionFolderCardLayout.scrollOffset(to: 2, folders: row, layoutMode: TVAppHome.layout),
            560 + 40 + 260 + 40
        )
    }

    func testStylesAreKeptPerCollectionAndRemovedWhenEmpty() throws {
        // One fixed suite, so runs on the shared simulator leave at most one test plist.
        let suite = "TVAppFolderCardStyleTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        CollectionTVAppCardStyles.setStyles(["f1": .featured, "f2": .smallLandscape], collectionID: "c1", in: defaults)
        CollectionTVAppCardStyles.setStyles(["f1": .poster], collectionID: "c2", in: defaults)
        XCTAssertEqual(
            CollectionTVAppCardStyles.styles(collectionID: "c1", in: defaults),
            ["f1": .featured, "f2": .smallLandscape]
        )
        XCTAssertEqual(CollectionTVAppCardStyles.styles(collectionID: "c2", in: defaults), ["f1": .poster])

        CollectionTVAppCardStyles.setStyles([:], collectionID: "c1", in: defaults)
        XCTAssertEqual(CollectionTVAppCardStyles.styles(collectionID: "c1", in: defaults), [:])
        XCTAssertEqual(CollectionTVAppCardStyles.styles(collectionID: "c2", in: defaults), ["f1": .poster])
        CollectionTVAppCardStyles.setStyles([:], collectionID: "c2", in: defaults)
        XCTAssertNil(defaults.object(forKey: CollectionTVAppCardStyles.storageKey))
    }

    @MainActor
    func testAStyleChangeRedrawsTheCollectionRow() {
        func section(_ style: TVAppHome.FolderCardStyle?) -> TVHomeSection {
            TVHomeSection(
                id: "\(TVHomeSection.collectionIdPrefix)c1",
                title: "Spotlight",
                items: [],
                collectionFolders: [folder(.landscape, style: style)]
            )
        }
        XCTAssertNotEqual(
            TVHomeView.collectionSectionsSignature([section(nil)]),
            TVHomeView.collectionSectionsSignature([section(.featured)])
        )
        XCTAssertNotEqual(folder(.landscape), folder(.landscape, style: .featured))
    }
}



/// Where focus goes on Home when Details or the player closes.
final class TVHomeOverlayReturnTests: XCTestCase {
    private let lastCard = "collection_moods\u{1}folder:cozy"

    func testTheHeroSavesNoCardEvenWithACardUsedEarlier() {
        XCTAssertNil(TVHomeOverlayReturn.savedCardID(
            openedFromGridHero: true,
            restoreCardID: nil,
            focusedCardID: nil,
            lastFocusedCardID: lastCard
        ))
        // A card the rows still report as focused is no target either.
        XCTAssertNil(TVHomeOverlayReturn.savedCardID(
            openedFromGridHero: true,
            restoreCardID: nil,
            focusedCardID: lastCard,
            lastFocusedCardID: lastCard
        ))
    }

    func testTheHeroGetsFocusBackWhateverCardIsSaved() {
        XCTAssertEqual(TVHomeOverlayReturn.target(
            openedFromGridHero: true,
            overlayRestoreCardID: nil,
            pendingCardID: nil,
            lastFocusedCardID: lastCard
        ), .gridHero)
        XCTAssertEqual(TVHomeOverlayReturn.target(
            openedFromGridHero: true,
            overlayRestoreCardID: lastCard,
            pendingCardID: lastCard,
            lastFocusedCardID: lastCard
        ), .gridHero)
    }

    func testACardSavesItselfFirstThenTheFocusedCardThenTheLastCard() {
        XCTAssertEqual(TVHomeOverlayReturn.savedCardID(
            openedFromGridHero: false,
            restoreCardID: "row\u{1}opened",
            focusedCardID: "row\u{1}focused",
            lastFocusedCardID: lastCard
        ), "row\u{1}opened")
        XCTAssertEqual(TVHomeOverlayReturn.savedCardID(
            openedFromGridHero: false,
            restoreCardID: nil,
            focusedCardID: "row\u{1}focused",
            lastFocusedCardID: lastCard
        ), "row\u{1}focused")
        XCTAssertEqual(TVHomeOverlayReturn.savedCardID(
            openedFromGridHero: false,
            restoreCardID: nil,
            focusedCardID: nil,
            lastFocusedCardID: lastCard
        ), lastCard)
    }

    func testACardReturnsToTheCardSavedForIt() {
        XCTAssertEqual(TVHomeOverlayReturn.target(
            openedFromGridHero: false,
            overlayRestoreCardID: nil,
            pendingCardID: "row\u{1}opened",
            lastFocusedCardID: lastCard
        ), .card("row\u{1}opened"))
        // A restore already running for this return wins over the saved card.
        XCTAssertEqual(TVHomeOverlayReturn.target(
            openedFromGridHero: false,
            overlayRestoreCardID: "row\u{1}restoring",
            pendingCardID: "row\u{1}opened",
            lastFocusedCardID: lastCard
        ), .card("row\u{1}restoring"))
        XCTAssertEqual(TVHomeOverlayReturn.target(
            openedFromGridHero: false,
            overlayRestoreCardID: nil,
            pendingCardID: nil,
            lastFocusedCardID: nil
        ), .none)
    }

    func testTheHeroSavesNoCardEvenWhenACardIsPassed() {
        XCTAssertNil(TVHomeOverlayReturn.savedCardID(
            openedFromGridHero: true,
            restoreCardID: "row\u{1}opened",
            focusedCardID: nil,
            lastFocusedCardID: nil
        ))
    }

    /// After the hero's return, the flag and the saved cards are cleared, so a late Details
    /// unmount finds only the card focus moved to since. TVHomeView stops that restore as a
    /// duplicate of the hero's return.
    func testWithOnlyTheLastCardTheReturnGoesToThatCard() {
        XCTAssertEqual(TVHomeOverlayReturn.target(
            openedFromGridHero: false,
            overlayRestoreCardID: nil,
            pendingCardID: nil,
            lastFocusedCardID: lastCard
        ), .card(lastCard))
    }

    func testHasGridHeroIncludesTVAppAndGridViewOnly() {
        XCTAssertTrue(TVHomeOverlayReturn.hasGridHero(
            homeLayout: "Grid View", heroEnabled: true, hasHeroItems: true
        ))
        XCTAssertTrue(TVHomeOverlayReturn.hasGridHero(
            homeLayout: "TV App", heroEnabled: true, hasHeroItems: true
        ))
        XCTAssertFalse(TVHomeOverlayReturn.hasGridHero(
            homeLayout: "TV App", heroEnabled: false, hasHeroItems: true
        ))
        XCTAssertFalse(TVHomeOverlayReturn.hasGridHero(
            homeLayout: "TV App", heroEnabled: true, hasHeroItems: false
        ))
        XCTAssertFalse(TVHomeOverlayReturn.hasGridHero(
            homeLayout: "Modern", heroEnabled: true, hasHeroItems: true
        ))
    }

    func testShouldResetToHeroOnLayoutSwitchTargetsTVAppOnly() {
        XCTAssertTrue(TVHomeLayout.shouldResetToHeroOnLayoutSwitch(
            from: "Modern", to: TVAppHome.layout, heroEnabled: true, hasHeroItems: true
        ))
        XCTAssertTrue(TVHomeLayout.shouldResetToHeroOnLayoutSwitch(
            from: "Grid View", to: TVAppHome.layout, heroEnabled: true, hasHeroItems: true
        ))
        XCTAssertFalse(TVHomeLayout.shouldResetToHeroOnLayoutSwitch(
            from: TVAppHome.layout, to: TVAppHome.layout, heroEnabled: true, hasHeroItems: true
        ))
        XCTAssertFalse(TVHomeLayout.shouldResetToHeroOnLayoutSwitch(
            from: nil, to: TVAppHome.layout, heroEnabled: true, hasHeroItems: true
        ))
        XCTAssertFalse(TVHomeLayout.shouldResetToHeroOnLayoutSwitch(
            from: "Modern", to: TVAppHome.layout, heroEnabled: false, hasHeroItems: true
        ))
        XCTAssertFalse(TVHomeLayout.shouldResetToHeroOnLayoutSwitch(
            from: "Modern", to: TVAppHome.layout, heroEnabled: true, hasHeroItems: false
        ))
        XCTAssertFalse(TVHomeLayout.shouldResetToHeroOnLayoutSwitch(
            from: "Modern", to: "Grid View", heroEnabled: true, hasHeroItems: true
        ))
    }

    func testTabReturnFocusesHeroOrRestoresCardCorrectly() {
        XCTAssertEqual(TVHomeTabReturn.action(
            useTopNavigation: false,
            isGridLayout: true,
            heroEnabled: true,
            hasHeroItems: true,
            lastFocusedCardID: nil
        ), .focusHero)
        XCTAssertEqual(TVHomeTabReturn.action(
            useTopNavigation: false,
            isGridLayout: true,
            heroEnabled: true,
            hasHeroItems: true,
            lastFocusedCardID: lastCard
        ), .restoreCard(lastCard))
        XCTAssertEqual(TVHomeTabReturn.action(
            useTopNavigation: false,
            isGridLayout: true,
            heroEnabled: false,
            hasHeroItems: true,
            lastFocusedCardID: nil
        ), .none)
        XCTAssertEqual(TVHomeTabReturn.action(
            useTopNavigation: true,
            isGridLayout: true,
            heroEnabled: true,
            hasHeroItems: true,
            lastFocusedCardID: nil
        ), .keepTopBarAtHero)
        XCTAssertEqual(TVHomeTabReturn.action(
            useTopNavigation: true,
            isGridLayout: true,
            heroEnabled: true,
            hasHeroItems: true,
            lastFocusedCardID: lastCard
        ), .none)
    }

    func testUsesSystemVerticalScrollAppliesToTVAppOnly() {
        XCTAssertTrue(TVAppHome.usesSystemVerticalScroll(TVAppHome.layout))
        XCTAssertFalse(TVAppHome.usesSystemVerticalScroll("Grid View"))
        XCTAssertFalse(TVAppHome.usesSystemVerticalScroll("Modern"))
        XCTAssertFalse(TVAppHome.usesSystemVerticalScroll("Compact"))
    }
}

/// Regression tests for collection/Home initial focus handoff across loading placeholders (#901).
final class TVHomeInitialFocusResolutionTests: XCTestCase {
    private let row0 = "folder_row_0"
    private let row1 = "folder_row_1"

    func testResolvedVanishedPlaceholderTargetReturnsNilWhileRowIsStillPlaceholder() {
        let placeholderRows = [
            TVHomeFocusRow(id: row0, keys: (0..<12).map { TVHomeCardIdentity.placeholderKey(rowID: row0, index: $0) }),
            TVHomeFocusRow(id: row1, keys: (0..<12).map { TVHomeCardIdentity.placeholderKey(rowID: row1, index: $0) })
        ]
        let saved = TVHomeCardIdentity.placeholderKey(rowID: row0, index: 0)
        XCTAssertNil(
            TVHomeInitialFocusResolution.resolvedVanishedPlaceholderTarget(from: saved, rows: placeholderRows)
        )
    }

    func testResolvedVanishedPlaceholderTargetAdvancesToLoadedCardRespectingScrollIndex() {
        let loadedRow0Card0 = "\(row0)\u{1}title:5:movieA"
        let loadedRow0Card1 = "\(row0)\u{1}title:5:movieB"
        let rows = [
            TVHomeFocusRow(id: row0, keys: [loadedRow0Card0, loadedRow0Card1]),
            TVHomeFocusRow(id: row1, keys: (0..<12).map { TVHomeCardIdentity.placeholderKey(rowID: row1, index: $0) })
        ]
        let placeholder = TVHomeCardIdentity.placeholderKey(rowID: row0, index: 0)

        XCTAssertEqual(
            TVHomeInitialFocusResolution.resolvedVanishedPlaceholderTarget(from: placeholder, rows: rows),
            loadedRow0Card0
        )
        XCTAssertEqual(
            TVHomeInitialFocusResolution.resolvedVanishedPlaceholderTarget(
                from: placeholder,
                rows: rows,
                preferredIndexForRow: { $0 == row0 ? 1 : 0 }
            ),
            loadedRow0Card1
        )
    }

    func testDecideFocusChangeAcceptsRealCardReplacingVanishedPlaceholderInsteadOfLockingPending() {
        let loadedRow0Card0 = "\(row0)\u{1}title:5:movieA"
        let loadedRow1Card0 = "\(row1)\u{1}title:6:seriesA"
        let rows = [
            TVHomeFocusRow(id: row0, keys: [loadedRow0Card0]),
            TVHomeFocusRow(id: row1, keys: (0..<12).map { TVHomeCardIdentity.placeholderKey(rowID: row1, index: $0) })
        ]
        let placeholder = TVHomeCardIdentity.placeholderKey(rowID: row0, index: 0)

        // When prepareInitialFocusViewport captured the vanished placeholder as pending,
        // native focus landing on Row 0's newly loaded first card must clear pending.
        XCTAssertEqual(
            TVHomeInitialFocusResolution.decideFocusChange(
                newValue: loadedRow0Card0,
                pendingInitialFocusCardKey: placeholder,
                didPrepareInitialFocusViewport: false,
                lastFocusedCardID: placeholder,
                rows: rows
            ),
            .accept(clearingPending: true)
        )

        // Even before prepareInitialFocusViewport runs, native focus advancing from the
        // vanished placeholder to Row 0's real card must NOT defer onto the dead placeholder.
        XCTAssertEqual(
            TVHomeInitialFocusResolution.decideFocusChange(
                newValue: loadedRow0Card0,
                pendingInitialFocusCardKey: nil,
                didPrepareInitialFocusViewport: false,
                lastFocusedCardID: placeholder,
                rows: rows
            ),
            .accept(clearingPending: false)
        )

        // With pending cleared, pressing Down to Row 1 is accepted immediately.
        XCTAssertEqual(
            TVHomeInitialFocusResolution.decideFocusChange(
                newValue: loadedRow1Card0,
                pendingInitialFocusCardKey: nil,
                didPrepareInitialFocusViewport: true,
                lastFocusedCardID: loadedRow0Card0,
                rows: [
                    TVHomeFocusRow(id: row0, keys: [loadedRow0Card0]),
                    TVHomeFocusRow(id: row1, keys: [loadedRow1Card0])
                ]
            ),
            .accept(clearingPending: false)
        )
    }

    func testDecideFocusChangeStillDefersAndIgnoresRealPendingRestoreTargets() {
        let row1Card = "\(row1)\u{1}title:6:seriesA"
        let row0Card = "\(row0)\u{1}title:5:movieA"
        let rows = [
            TVHomeFocusRow(id: row0, keys: [row0Card]),
            TVHomeFocusRow(id: row1, keys: [row1Card])
        ]

        // Real saved target on Row 1 before viewport prep is still deferred until Row 1 focuses.
        XCTAssertEqual(
            TVHomeInitialFocusResolution.decideFocusChange(
                newValue: row0Card,
                pendingInitialFocusCardKey: nil,
                didPrepareInitialFocusViewport: false,
                lastFocusedCardID: row1Card,
                rows: rows
            ),
            .deferPending(row1Card)
        )
        XCTAssertEqual(
            TVHomeInitialFocusResolution.decideFocusChange(
                newValue: row0Card,
                pendingInitialFocusCardKey: row1Card,
                didPrepareInitialFocusViewport: false,
                lastFocusedCardID: row1Card,
                rows: rows
            ),
            .ignorePending
        )
        XCTAssertEqual(
            TVHomeInitialFocusResolution.decideFocusChange(
                newValue: row1Card,
                pendingInitialFocusCardKey: row1Card,
                didPrepareInitialFocusViewport: true,
                lastFocusedCardID: row1Card,
                rows: rows
            ),
            .accept(clearingPending: true)
        )
    }
}

final class TVGridHeroUpwardEntryTests: XCTestCase {
    private func section(id: String, hasItems: Bool) -> TVHomeSection {
        TVHomeSection(
            id: id,
            title: id,
            items: hasItems ? [NuvioMeta(id: "\(id)-item", name: id, type: "movie")] : []
        )
    }

    func testAllowsUpwardEntryOnlyFromFirstContentRow() {
        let sections = [
            section(id: "empty-top", hasItems: false),
            section(id: "row-1", hasItems: true),
            section(id: "row-2", hasItems: true),
            section(id: "row-3", hasItems: true)
        ]

        XCTAssertTrue(TVGridHeroUpwardEntry.allowsUpwardEntry(focusedSectionID: "row-1", in: sections))
        XCTAssertNil(TVGridHeroUpwardEntry.previousRowIndex(from: "row-1", in: sections))

        XCTAssertFalse(TVGridHeroUpwardEntry.allowsUpwardEntry(focusedSectionID: "row-2", in: sections))
        XCTAssertEqual(TVGridHeroUpwardEntry.previousRowIndex(from: "row-2", in: sections), 1)

        XCTAssertFalse(TVGridHeroUpwardEntry.allowsUpwardEntry(focusedSectionID: "row-3", in: sections))
        XCTAssertEqual(TVGridHeroUpwardEntry.previousRowIndex(from: "row-3", in: sections), 2)
    }

    func testSkipsEmptyRowsWhenFindingPreviousContentRow() {
        let sections = [
            section(id: "row-0", hasItems: true),
            section(id: "row-empty", hasItems: false),
            section(id: "row-2", hasItems: true)
        ]

        XCTAssertFalse(TVGridHeroUpwardEntry.allowsUpwardEntry(focusedSectionID: "row-2", in: sections))
        XCTAssertEqual(TVGridHeroUpwardEntry.previousRowIndex(from: "row-2", in: sections), 0)
    }

    func testAllowsUpwardEntryWhenFocusedSectionIsNilOrMissing() {
        let sections = [
            section(id: "row-0", hasItems: true),
            section(id: "row-1", hasItems: true)
        ]

        XCTAssertTrue(TVGridHeroUpwardEntry.allowsUpwardEntry(focusedSectionID: nil, in: sections))
        XCTAssertTrue(TVGridHeroUpwardEntry.allowsUpwardEntry(focusedSectionID: "missing", in: sections))
    }

    func testUsesCatalogRowInGridRespectsShapesOnlyInTVApp() {
        // Card rows always use TVCatalogRow in both Grid View and TV App.
        for layout in ["Grid View", TVAppHome.layout] {
            XCTAssertTrue(TVHomeLayout.usesCatalogRowInGrid(sectionID: TVHomeSection.continueWatchingId, effectiveTileShape: .poster, homeLayout: layout))
            XCTAssertTrue(TVHomeLayout.usesCatalogRowInGrid(sectionID: TVHomeSection.upcomingId, effectiveTileShape: .poster, homeLayout: layout))
            XCTAssertTrue(TVHomeLayout.usesCatalogRowInGrid(sectionID: TVHomeSection.calendarTodayId, effectiveTileShape: .poster, homeLayout: layout))
        }

        // TV App renders all catalog rows with TVCatalogRow for row-owned focus and exact metrics.
        XCTAssertTrue(TVHomeLayout.usesCatalogRowInGrid(sectionID: "addon_catalog", effectiveTileShape: .landscape, homeLayout: TVAppHome.layout))
        XCTAssertTrue(TVHomeLayout.usesCatalogRowInGrid(sectionID: "addon_catalog", effectiveTileShape: .square, homeLayout: TVAppHome.layout))
        XCTAssertTrue(TVHomeLayout.usesCatalogRowInGrid(sectionID: TVHomeSection.iptvLiveHomeId, effectiveTileShape: .poster, homeLayout: TVAppHome.layout))
        XCTAssertTrue(TVHomeLayout.usesCatalogRowInGrid(sectionID: "addon_catalog", effectiveTileShape: .poster, homeLayout: TVAppHome.layout))

        // Grid View remains unchanged.
        XCTAssertFalse(TVHomeLayout.usesCatalogRowInGrid(sectionID: "addon_catalog", effectiveTileShape: .landscape, homeLayout: "Grid View"))
        XCTAssertFalse(TVHomeLayout.usesCatalogRowInGrid(sectionID: "addon_catalog", effectiveTileShape: .square, homeLayout: "Grid View"))
        XCTAssertFalse(TVHomeLayout.usesCatalogRowInGrid(sectionID: TVHomeSection.iptvLiveHomeId, effectiveTileShape: .landscape, homeLayout: "Grid View"))
    }

    func testReusesInFlightUpwardTaskOnlyForSameRowAndCard() {
        XCTAssertTrue(
            TVGridHeroUpwardEntry.shouldReuseInFlightTask(
                inFlightSectionID: "row-4",
                inFlightCardID: "row-4\u{1}a",
                currentSectionID: "row-4",
                currentCardID: "row-4\u{1}a"
            )
        )
        XCTAssertFalse(
            TVGridHeroUpwardEntry.shouldReuseInFlightTask(
                inFlightSectionID: "row-4",
                inFlightCardID: "row-4\u{1}a",
                currentSectionID: "row-3",
                currentCardID: "row-3\u{1}a"
            )
        )
        XCTAssertFalse(
            TVGridHeroUpwardEntry.shouldReuseInFlightTask(
                inFlightSectionID: nil,
                inFlightCardID: nil,
                currentSectionID: "row-4",
                currentCardID: "row-4\u{1}a"
            )
        )
    }

    func testUpwardScrollOffsetYStepsUpAndClampsToTopInset() {
        XCTAssertEqual(
            TVGridHeroUpwardEntry.upwardScrollOffsetY(
                currentOffsetY: 2000,
                minOffsetY: 0,
                viewportHeight: 1080
            ),
            2000 - (1080 * 0.44),
            accuracy: 0.01
        )
        XCTAssertEqual(
            TVGridHeroUpwardEntry.upwardScrollOffsetY(
                currentOffsetY: 200,
                minOffsetY: -80,
                viewportHeight: 1080
            ),
            -80,
            accuracy: 0.01
        )
        XCTAssertEqual(
            TVGridHeroUpwardEntry.upwardScrollOffsetY(
                currentOffsetY: 1000,
                minOffsetY: 0,
                viewportHeight: 600
            ),
            640,
            accuracy: 0.01
        )
    }

    func testShouldProgrammaticallyScrollRowForRestrictedFocus() {
        // System-scrolled TV App rows only slide back to index 0 from a later card.
        XCTAssertFalse(TVAppHome.shouldProgrammaticallyScrollRowForRestrictedFocus(systemScroll: true, targetIndex: 4, fromIndex: 4))
        XCTAssertFalse(TVAppHome.shouldProgrammaticallyScrollRowForRestrictedFocus(systemScroll: true, targetIndex: 3, fromIndex: 0))
        XCTAssertFalse(TVAppHome.shouldProgrammaticallyScrollRowForRestrictedFocus(systemScroll: true, targetIndex: 0, fromIndex: 0))
        XCTAssertTrue(TVAppHome.shouldProgrammaticallyScrollRowForRestrictedFocus(systemScroll: true, targetIndex: 0, fromIndex: 5))

        // Non-system-scrolled rows always reposition.
        XCTAssertTrue(TVAppHome.shouldProgrammaticallyScrollRowForRestrictedFocus(systemScroll: false, targetIndex: 4, fromIndex: 4))
        XCTAssertTrue(TVAppHome.shouldProgrammaticallyScrollRowForRestrictedFocus(systemScroll: false, targetIndex: 0, fromIndex: 0))
    }

    func testShouldScrollVerticallyOnOverlayRestore() {
        // Non-TV App layouts always scroll.
        XCTAssertTrue(
            TVAppHome.shouldScrollVerticallyOnOverlayRestore(
                usesSystemVerticalScroll: false,
                rowMinY: 200,
                rowHeight: 400,
                viewportMinY: 0,
                viewportHeight: 1080
            )
        )

        // Visible row (including within ±16pt margin) stays put in TV App.
        XCTAssertFalse(
            TVAppHome.shouldScrollVerticallyOnOverlayRestore(
                usesSystemVerticalScroll: true,
                rowMinY: 200,
                rowHeight: 400,
                viewportMinY: 0,
                viewportHeight: 1080
            )
        )
        XCTAssertFalse(
            TVAppHome.shouldScrollVerticallyOnOverlayRestore(
                usesSystemVerticalScroll: true,
                rowMinY: -12,
                rowHeight: 1104,
                viewportMinY: 0,
                viewportHeight: 1080
            )
        )

        // Off-screen row above or below scrolls back into view.
        XCTAssertTrue(
            TVAppHome.shouldScrollVerticallyOnOverlayRestore(
                usesSystemVerticalScroll: true,
                rowMinY: -20,
                rowHeight: 400,
                viewportMinY: 0,
                viewportHeight: 1080
            )
        )
        XCTAssertTrue(
            TVAppHome.shouldScrollVerticallyOnOverlayRestore(
                usesSystemVerticalScroll: true,
                rowMinY: 700,
                rowHeight: 400,
                viewportMinY: 0,
                viewportHeight: 1080
            )
        )

        // Missing geometry leaves the mounted native scroll view offset untouched.
        XCTAssertFalse(
            TVAppHome.shouldScrollVerticallyOnOverlayRestore(
                usesSystemVerticalScroll: true,
                rowMinY: nil,
                rowHeight: 400,
                viewportMinY: 0,
                viewportHeight: 1080
            )
        )
    }

    func testTVAppRowMaterializationWindow() {
        // At rowBuildReach == 0 or -1, keep at least 2 rows above and 3 below.
        for reach in [-1, 0] {
            XCTAssertTrue(TVAppHome.isRowMaterialized(index: 3, focusedRowIndex: 5, settledRowIndex: 5, rowBuildReach: reach, isStagingRowsAfterJump: false, wasBuiltDuringRun: false, systemScrollRowIndex: nil))
            XCTAssertFalse(TVAppHome.isRowMaterialized(index: 2, focusedRowIndex: 5, settledRowIndex: 5, rowBuildReach: reach, isStagingRowsAfterJump: false, wasBuiltDuringRun: false, systemScrollRowIndex: nil))
            XCTAssertTrue(TVAppHome.isRowMaterialized(index: 8, focusedRowIndex: 5, settledRowIndex: 5, rowBuildReach: reach, isStagingRowsAfterJump: false, wasBuiltDuringRun: false, systemScrollRowIndex: nil))
            XCTAssertFalse(TVAppHome.isRowMaterialized(index: 9, focusedRowIndex: 5, settledRowIndex: 5, rowBuildReach: reach, isStagingRowsAfterJump: false, wasBuiltDuringRun: false, systemScrollRowIndex: nil))
        }

        // At rowBuildReach == 3, keep 18 rows above and 18 below.
        XCTAssertTrue(TVAppHome.isRowMaterialized(index: 2, focusedRowIndex: 20, settledRowIndex: 20, rowBuildReach: 3, isStagingRowsAfterJump: false, wasBuiltDuringRun: false, systemScrollRowIndex: nil))
        XCTAssertFalse(TVAppHome.isRowMaterialized(index: 1, focusedRowIndex: 20, settledRowIndex: 20, rowBuildReach: 3, isStagingRowsAfterJump: false, wasBuiltDuringRun: false, systemScrollRowIndex: nil))
        XCTAssertTrue(TVAppHome.isRowMaterialized(index: 38, focusedRowIndex: 20, settledRowIndex: 20, rowBuildReach: 3, isStagingRowsAfterJump: false, wasBuiltDuringRun: false, systemScrollRowIndex: nil))
        XCTAssertFalse(TVAppHome.isRowMaterialized(index: 39, focusedRowIndex: 20, settledRowIndex: 20, rowBuildReach: 3, isStagingRowsAfterJump: false, wasBuiltDuringRun: false, systemScrollRowIndex: nil))

        // wasBuiltDuringRun keeps rows within ±20 materialized.
        XCTAssertTrue(TVAppHome.isRowMaterialized(index: 25, focusedRowIndex: 5, settledRowIndex: 5, rowBuildReach: 0, isStagingRowsAfterJump: false, wasBuiltDuringRun: true, systemScrollRowIndex: nil))
        XCTAssertFalse(TVAppHome.isRowMaterialized(index: 26, focusedRowIndex: 5, settledRowIndex: 5, rowBuildReach: 0, isStagingRowsAfterJump: false, wasBuiltDuringRun: true, systemScrollRowIndex: nil))

        // systemScrollRowIndex keeps rows within ±3 materialized.
        XCTAssertTrue(TVAppHome.isRowMaterialized(index: 23, focusedRowIndex: 5, settledRowIndex: 5, rowBuildReach: 0, isStagingRowsAfterJump: false, wasBuiltDuringRun: false, systemScrollRowIndex: 20))
        XCTAssertFalse(TVAppHome.isRowMaterialized(index: 24, focusedRowIndex: 5, settledRowIndex: 5, rowBuildReach: 0, isStagingRowsAfterJump: false, wasBuiltDuringRun: false, systemScrollRowIndex: 20))
    }

    func testTVAppRowVisibilityWindowKeepsFocusAndViewportRowsActive() {
        let sectionIDs = (0..<14).map { "row_\($0)" }
        var rowTops: [String: CGFloat] = [:]
        var rowHeights: [String: CGFloat] = [:]
        for index in sectionIDs.indices {
            rowTops[sectionIDs[index]] = CGFloat(index) * 450
            rowHeights[sectionIDs[index]] = 420
        }

        // At row 7 with viewport centered around row 7: ±2 + viewport rows stay active, far ends hidden.
        let midActive = TVAppRowVisibilityRegistry.activeRowIndices(
            focusedRowIndex: 7,
            previousRowIndex: 6,
            sectionIDs: sectionIDs,
            rowTops: rowTops,
            rowHeights: rowHeights,
            viewportOffsetY: 3000,
            viewportHeight: 1080
        )
        for index in [4, 5, 6, 7, 8, 9] {
            XCTAssertTrue(midActive.contains(index), "Expected row \(index) to be active")
        }
        for index in [0, 1, 2, 12, 13] {
            XCTAssertFalse(midActive.contains(index), "Expected far off-screen row \(index) to be hidden")
        }

        // Fast upward scroll: focus at 0/1 while viewport lags at y=2000 keeps both focus & viewport rows active.
        let upwardActive = TVAppRowVisibilityRegistry.activeRowIndices(
            focusedRowIndex: 0,
            previousRowIndex: 1,
            sectionIDs: sectionIDs,
            rowTops: rowTops,
            rowHeights: rowHeights,
            viewportOffsetY: 2000,
            viewportHeight: 1080
        )
        for index in [0, 1, 2, 3, 4, 5, 6] {
            XCTAssertTrue(upwardActive.contains(index), "Expected row \(index) active during lagging upward scroll")
        }
        for index in [10, 11, 12, 13] {
            XCTAssertFalse(upwardActive.contains(index), "Expected bottom row \(index) hidden during upward scroll")
        }

        // Rows without recorded geometry default to active.
        var sparseTops = rowTops
        sparseTops.removeValue(forKey: "row_13")
        let sparseActive = TVAppRowVisibilityRegistry.activeRowIndices(
            focusedRowIndex: 0,
            previousRowIndex: nil,
            sectionIDs: sectionIDs,
            rowTops: sparseTops,
            rowHeights: rowHeights,
            viewportOffsetY: 0,
            viewportHeight: 1080
        )
        XCTAssertTrue(sparseActive.contains(13))
    }

    func testStagedCardBuildStartsAtZeroForSystemScrollAndClearsWhenInactive() {
        // System-scrolled rows start at contentOffset.x == 0, so staging begins at index 0.
        XCTAssertFalse(
            TVCatalogRow.isCardBuildDeferred(
                index: 0,
                isStagingActive: true,
                stagedCardCount: 0,
                effectiveScrollIndex: 2,
                systemScroll: true
            )
        )
        XCTAssertFalse(
            TVCatalogRow.isCardBuildDeferred(
                index: 1,
                isStagingActive: true,
                stagedCardCount: 0,
                effectiveScrollIndex: 2,
                systemScroll: true
            )
        )
        XCTAssertTrue(
            TVCatalogRow.isCardBuildDeferred(
                index: 2,
                isStagingActive: true,
                stagedCardCount: 0,
                effectiveScrollIndex: 2,
                systemScroll: true
            )
        )

        // Non-system-scrolled rows still anchor staging at max(0, effectiveScrollIndex - 1).
        XCTAssertTrue(
            TVCatalogRow.isCardBuildDeferred(
                index: 0,
                isStagingActive: true,
                stagedCardCount: 0,
                effectiveScrollIndex: 2,
                systemScroll: false
            )
        )
        XCTAssertFalse(
            TVCatalogRow.isCardBuildDeferred(
                index: 1,
                isStagingActive: true,
                stagedCardCount: 0,
                effectiveScrollIndex: 2,
                systemScroll: false
            )
        )
        XCTAssertFalse(
            TVCatalogRow.isCardBuildDeferred(
                index: 2,
                isStagingActive: true,
                stagedCardCount: 0,
                effectiveScrollIndex: 2,
                systemScroll: false
            )
        )

        // Once staging is inactive, leading cards are never deferred.
        XCTAssertFalse(
            TVCatalogRow.isCardBuildDeferred(
                index: 0,
                isStagingActive: false,
                stagedCardCount: 0,
                effectiveScrollIndex: 2,
                systemScroll: true
            )
        )
        XCTAssertFalse(
            TVCatalogRow.isCardBuildDeferred(
                index: 0,
                isStagingActive: false,
                stagedCardCount: 0,
                effectiveScrollIndex: 2,
                systemScroll: false
            )
        )
    }

    func testTVAppNativeCardStyleAndCustomGlassPolicy() {
        XCTAssertTrue(TVAppHome.usesNativeCardButtonStyle(tvAppPage: true))
        XCTAssertFalse(TVAppHome.usesNativeCardButtonStyle(tvAppPage: false))

        XCTAssertFalse(TVAppHome.usesCustomCardGlass(tvAppPage: true, liquidGlassCards: true))
        XCTAssertFalse(TVAppHome.usesCustomCardGlass(tvAppPage: true, liquidGlassCards: false))
        XCTAssertTrue(TVAppHome.usesCustomCardGlass(tvAppPage: false, liquidGlassCards: true))
        XCTAssertFalse(TVAppHome.usesCustomCardGlass(tvAppPage: false, liquidGlassCards: false))
    }
}

final class TVTransientFolderNavigationTests: XCTestCase {
    private func destination(folderID: String, depth: Int = 0) -> CollectionHomeDestination {
        let folderJSON = #"{"id":"\#(folderID)","title":"\#(folderID)"}"#.data(using: .utf8)!
        let folder = try! JSONDecoder().decode(NuvioCollectionFolder.self, from: folderJSON)
        return CollectionHomeDestination(
            id: CollectionHomeID(
                profileID: "p1",
                collectionID: "browse:\(depth):\(folderID)",
                folderID: folderID
            ),
            collectionTitle: "Collections",
            folder: TVCollectionFolderItem(
                collectionId: "browse:\(depth):\(folderID)",
                folder: folder,
                sources: [],
                viewMode: .followLayout,
                showAllTab: false
            )
        )
    }

    func testPopTargetReturnsPreviousFolderOrHomeAndIgnoresInactiveTab() {
        let a = destination(folderID: "a", depth: 0)
        let b = destination(folderID: "b", depth: 1)

        XCTAssertEqual(
            TVTransientFolderNavigation.popTarget(selectedTab: .collection(a.id), stack: [a]),
            TVTransientFolderNavigation.PopTransition(nextTab: .home, poppingID: a.id)
        )
        XCTAssertEqual(
            TVTransientFolderNavigation.popTarget(selectedTab: .collection(b.id), stack: [a, b]),
            TVTransientFolderNavigation.PopTransition(nextTab: .collection(a.id), poppingID: b.id)
        )
        // Duplicate Back press during deferred cleanup must not pop again.
        XCTAssertNil(
            TVTransientFolderNavigation.popTarget(selectedTab: .home, stack: [a])
        )
        XCTAssertNil(
            TVTransientFolderNavigation.popTarget(selectedTab: .search, stack: [a])
        )
    }

    func testPrunedStackClearsWhenLeavingTransientStackAndDropsPoppedNestedEntry() {
        let a = destination(folderID: "a", depth: 0)
        let b = destination(folderID: "b", depth: 1)
        let c = destination(folderID: "c", depth: 2)

        XCTAssertEqual(
            TVTransientFolderNavigation.prunedStack([a, b], keepingSelectedTab: .home, removing: a.id),
            []
        )
        XCTAssertEqual(
            TVTransientFolderNavigation.prunedStack([a, b], keepingSelectedTab: .search, removing: nil),
            []
        )
        XCTAssertEqual(
            TVTransientFolderNavigation.prunedStack([a, b], keepingSelectedTab: .collection(a.id), removing: b.id),
            [a]
        )
        XCTAssertEqual(
            TVTransientFolderNavigation.prunedStack([a, b, c], keepingSelectedTab: .collection(a.id), removing: b.id),
            [a]
        )
    }

    func testStackBeforePushClearsStaleUnselectedEntriesAndKeepsActiveStack() {
        let a = destination(folderID: "a", depth: 0)
        let b = destination(folderID: "b", depth: 1)

        XCTAssertEqual(
            TVTransientFolderNavigation.stackBeforePush([a], selectedTab: .home),
            []
        )
        XCTAssertEqual(
            TVTransientFolderNavigation.stackBeforePush([a], selectedTab: .collection(a.id)),
            [a]
        )
        XCTAssertEqual(
            TVTransientFolderNavigation.stackBeforePush([a, b], selectedTab: .collection(b.id)),
            [a, b]
        )
    }

    @MainActor
    func testTopBarContentVisibilityRepairRestoresAlphaAndHiddenSelectedView() throws {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)

        let homeVC = UIViewController()
        homeVC.tabBarItem = UITabBarItem(title: "Home", image: nil, tag: 0)
        homeVC.view.backgroundColor = .red
        let searchVC = UIViewController()
        searchVC.tabBarItem = UITabBarItem(title: "Search", image: nil, tag: 1)
        let tabVC = UITabBarController()
        tabVC.viewControllers = [homeVC, searchVC]
        tabVC.selectedIndex = 0
        window.rootViewController = tabVC
        window.makeKeyAndVisible()
        tabVC.view.setNeedsLayout()
        tabVC.view.layoutIfNeeded()
        defer { window.isHidden = true }

        let wrapper = try XCTUnwrap(homeVC.view.superview)
        homeVC.view.alpha = 0
        homeVC.view.isHidden = true
        wrapper.alpha = 0

        XCTAssertTrue(TVTopBarContentVisibilityRepair.repairIfNeeded(tabBarController: tabVC))
        XCTAssertFalse(homeVC.view.isHidden)
        XCTAssertEqual(homeVC.view.alpha, 1, accuracy: 0.001)
        XCTAssertEqual(homeVC.view.layer.opacity, 1, accuracy: 0.001)
        XCTAssertEqual(wrapper.alpha, 1, accuracy: 0.001)
        XCTAssertEqual(wrapper.layer.opacity, 1, accuracy: 0.001)

        // Second pass on an already healthy controller is a no-op.
        XCTAssertFalse(TVTopBarContentVisibilityRepair.repairIfNeeded(tabBarController: tabVC))
    }

    @MainActor
    func testTwoPhaseTransientTabPopKeepsHomeVisibleInStandardTabView() async throws {
        enum TestTab: Hashable {
            case home, search, settings
            case transient(String)
        }

        @MainActor
        final class TestState: ObservableObject {
            @Published var selectedTab: TestTab = .home
            @Published var transientStack: [String] = []
        }

        struct TestRoot: View {
            @ObservedObject var state: TestState

            var body: some View {
                AnyView(
                    TabView(selection: $state.selectedTab) {
                        Color.red
                            .tabItem { Label("Home", systemImage: "house") }
                            .tag(TestTab.home)
                        Color.blue
                            .tabItem { Label("Search", systemImage: "magnifyingglass") }
                            .tag(TestTab.search)
                        Color.green
                            .tabItem { Label("Settings", systemImage: "gear") }
                            .tag(TestTab.settings)
                        ForEach(state.transientStack, id: \.self) { id in
                            Color.orange
                                .tabItem { Label(id, systemImage: "rectangle.stack") }
                                .tag(TestTab.transient(id))
                        }
                    }
                )
            }
        }

        func findTabBarController(in root: UIViewController) -> UITabBarController? {
            if let tab = root as? UITabBarController { return tab }
            for child in root.children {
                if let found = findTabBarController(in: child) { return found }
            }
            return nil
        }

        let state = TestState()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let host = UIHostingController(rootView: TestRoot(state: state))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        defer { window.isHidden = true }

        try await Task.sleep(nanoseconds: 250_000_000)
        let tabVC = try XCTUnwrap(findTabBarController(in: host))

        state.transientStack.append("t1")
        state.selectedTab = .transient("t1")
        try await Task.sleep(nanoseconds: 350_000_000)

        // Phase 1: select Home first while the transient tab is still mounted.
        state.selectedTab = .home
        try await Task.sleep(nanoseconds: 350_000_000)
        // Phase 2: remove the now-inactive transient tab.
        state.transientStack.removeAll()
        try await Task.sleep(nanoseconds: 200_000_000)

        let homeVC = try XCTUnwrap(tabVC.viewControllers?.first)
        XCTAssertEqual(tabVC.selectedIndex, 0)
        XCTAssertNotNil(homeVC.view.window)
        XCTAssertFalse(homeVC.view.isHidden)
        XCTAssertEqual(homeVC.view.alpha, 1.0, accuracy: 0.001)
    }
}
