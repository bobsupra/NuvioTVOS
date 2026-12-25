import XCTest
import CoreGraphics
@testable import NuvioTV

@MainActor
final class IPTVMultiviewTests: XCTestCase {
    private func makeChannel(
        id: String,
        name: String? = nil,
        group: String = "News",
        hasURL: Bool = true
    ) -> IPTVBaseChannel {
        IPTVBaseChannel(
            id: id,
            sourceID: UUID(),
            sourceName: "TestSource",
            rawChannelID: id,
            name: name ?? "Channel \(id.uppercased())",
            logoURL: nil,
            group: group,
            category: group,
            guideID: nil,
            brandColorIndex: 0,
            logoText: String(id.prefix(3)).uppercased(),
            streamURL: hasURL ? URL(string: "https://example.test/\(id).m3u8") : nil
        )
    }

    func testLayoutPlannerComputes16x9GridAndFocusFrames() {
        let canvas = CGRect(x: 90, y: 120, width: 1740, height: 472)
        let gap: CGFloat = 42

        // 1 stream with edit placeholder: main tile + 0.48x placeholder beside it
        let singleEdit = IPTVMultiviewLayoutPlanner.plan(count: 1, mainIndex: 0, placeholder: true, in: canvas, gap: gap)
        XCTAssertEqual(singleEdit.tiles.count, 1)
        XCTAssertEqual(singleEdit.placeholders.count, 1)
        XCTAssertEqual(singleEdit.tiles[0].width / singleEdit.tiles[0].height, 16.0 / 9.0, accuracy: 0.02)
        XCTAssertEqual(singleEdit.placeholders[0].width / singleEdit.placeholders[0].height, 16.0 / 9.0, accuracy: 0.02)
        XCTAssertFalse(singleEdit.tiles[0].intersects(singleEdit.placeholders[0]))

        // 2-stream grid side by side
        let twoGrid = IPTVMultiviewLayoutPlanner.plan(count: 2, mainIndex: nil, placeholder: false, in: canvas, gap: gap)
        XCTAssertEqual(twoGrid.tiles.count, 2)
        XCTAssertTrue(twoGrid.placeholders.isEmpty)
        XCTAssertEqual(twoGrid.tiles[0].minY, twoGrid.tiles[1].minY, accuracy: 0.5)
        XCTAssertFalse(twoGrid.tiles[0].intersects(twoGrid.tiles[1]))

        // 3-stream grid: 2 top + 1 centered bottom
        let threeGrid = IPTVMultiviewLayoutPlanner.plan(count: 3, mainIndex: nil, placeholder: false, in: canvas, gap: gap)
        XCTAssertEqual(threeGrid.tiles.count, 3)
        XCTAssertEqual(threeGrid.tiles[2].midX, canvas.midX, accuracy: 0.5)
        XCTAssertGreaterThan(threeGrid.tiles[2].minY, threeGrid.tiles[0].maxY)

        // 4-stream 2x2 grid
        let fourGrid = IPTVMultiviewLayoutPlanner.plan(count: 4, mainIndex: nil, placeholder: false, in: canvas, gap: gap)
        XCTAssertEqual(fourGrid.tiles.count, 4)
        for i in 0..<4 {
            for j in (i + 1)..<4 {
                XCTAssertFalse(fourGrid.tiles[i].intersects(fourGrid.tiles[j]))
            }
        }

        // Focus layout with 3 channels + placeholder on right column
        let focusThree = IPTVMultiviewLayoutPlanner.plan(count: 3, mainIndex: 0, placeholder: true, in: canvas, gap: gap)
        XCTAssertEqual(focusThree.tiles.count, 3)
        XCTAssertEqual(focusThree.placeholders.count, 1)
        XCTAssertGreaterThan(focusThree.tiles[0].width, focusThree.tiles[1].width)
        XCTAssertEqual(focusThree.tiles[0].minY, focusThree.tiles[1].minY, accuracy: 0.5)
    }

    func testControllerStreamLifecycleFocusAudioAndLayoutTransitions() async {
        let controller = IPTVMultiviewController(testingMode: true)
        let resolver: IPTVMultiviewController.StreamResolver = { ch, _ in
            (ch.streamURL!, [:])
        }

        let chA = makeChannel(id: "a")
        let chB = makeChannel(id: "b")
        let chC = makeChannel(id: "c")
        let chD = makeChannel(id: "d")
        let chE = makeChannel(id: "e")

        await controller.addChannel(chA, resolve: resolver)
        XCTAssertEqual(controller.streams.count, 1)
        XCTAssertEqual(controller.focusedSlotIndex, 0)
        XCTAssertFalse(controller.isSlotMuted(0))

        await controller.addChannel(chB, resolve: resolver)
        XCTAssertEqual(controller.streams.count, 2)
        // Newly added channel receives focus and audio
        XCTAssertEqual(controller.focusedSlotIndex, 1)
        XCTAssertTrue(controller.isSlotMuted(0))
        XCTAssertFalse(controller.isSlotMuted(1))

        let mainID = controller.streams[0].id
        controller.setFocusedLayout(on: mainID)
        XCTAssertTrue(controller.isFocusLayout)

        await controller.addChannel(chC, resolve: resolver)
        await controller.addChannel(chD, resolve: resolver)
        XCTAssertEqual(controller.streams.count, 4)
        XCTAssertFalse(controller.canAddStream)

        // Adding a 5th channel at capacity replaces the currently focused stream
        controller.setFocus(to: 2)
        await controller.addChannel(chE, resolve: resolver)
        XCTAssertEqual(controller.streams.count, 4)
        XCTAssertEqual(controller.streams[2].channel.id, "e")

        // Play/Pause toggles state on focused slot
        controller.togglePlayPauseOnFocused()
        XCTAssertEqual(controller.focusedStream?.playbackState, .paused)
        controller.togglePlayPauseOnFocused()
        XCTAssertEqual(controller.focusedStream?.playbackState, .playing)

        // Removing the Focus layout's main tile resets back to Grid
        controller.removeStream(at: 0)
        XCTAssertEqual(controller.streams.count, 3)
        XCTAssertFalse(controller.isFocusLayout)

        // Removing down to 1 tile keeps audio unmuted on remaining slot
        controller.removeStream(at: 2)
        controller.removeStream(at: 1)
        XCTAssertEqual(controller.streams.count, 1)
        XCTAssertEqual(controller.focusedSlotIndex, 0)
        XCTAssertFalse(controller.isSlotMuted(0))

        controller.stopAll()
        XCTAssertTrue(controller.streams.isEmpty)
    }

    func testAddMoreRankerPrioritizesSameGroupAndFavorites() {
        let playingSports = makeChannel(id: "s1", group: "Sports")
        let otherSports = makeChannel(id: "s2", group: "Sports")
        let favSports = makeChannel(id: "s3", group: "Sports")
        let favNews = makeChannel(id: "n1", group: "News")
        let recentMovie = makeChannel(id: "m1", group: "Movies")
        let noURL = makeChannel(id: "dead", group: "Sports", hasURL: false)

        let shelves = IPTVMultiviewAddMoreRanker.shelves(
            playing: [playingSports],
            allChannels: [playingSports, otherSports, favNews, recentMovie, favSports, noURL],
            favoriteIDs: ["s3", "n1"],
            recentIDs: ["m1", "s1"]
        )

        XCTAssertEqual(shelves.first?.id, "add")
        let addIDs = shelves[0].channels.map(\.id)
        XCTAssertFalse(addIDs.contains("s1"))
        XCTAssertFalse(addIDs.contains("dead"))
        // Favorite in matching group ("s3") leads, followed by other same-group ("s2"), then favNews ("n1"), then recent ("m1")
        XCTAssertEqual(addIDs, ["s3", "s2", "n1", "m1"])

        let favShelf = shelves.first(where: { $0.id == "favorites" })
        XCTAssertEqual(favShelf?.channels.map(\.id), ["n1", "s3"])

        let recentShelf = shelves.first(where: { $0.id == "recent" })
        XCTAssertEqual(recentShelf?.channels.map(\.id), ["m1"])
    }

    func testLivePreviewReturnChannelIDEligibility() {
        XCTAssertEqual(
            PlayerViewModel.livePreviewReturnChannelID(
                preservingPictureInPicture: true,
                isLiveStream: true,
                isPictureInPictureActive: false,
                isPictureInPictureStarting: false,
                isApplicationActive: true,
                metaID: "iptv:ch-42",
                activeFullscreenChannelID: "ch-42"
            ),
            "ch-42"
        )

        XCTAssertNil(
            PlayerViewModel.livePreviewReturnChannelID(
                preservingPictureInPicture: true,
                isLiveStream: true,
                isPictureInPictureActive: true,
                isPictureInPictureStarting: false,
                isApplicationActive: true,
                metaID: "iptv:ch-42",
                activeFullscreenChannelID: "ch-42"
            )
        )

        XCTAssertNil(
            PlayerViewModel.livePreviewReturnChannelID(
                preservingPictureInPicture: true,
                isLiveStream: true,
                isPictureInPictureActive: false,
                isPictureInPictureStarting: true,
                isApplicationActive: true,
                metaID: "iptv:ch-42",
                activeFullscreenChannelID: "ch-42"
            )
        )

        XCTAssertNil(
            PlayerViewModel.livePreviewReturnChannelID(
                preservingPictureInPicture: true,
                isLiveStream: false,
                isPictureInPictureActive: false,
                isPictureInPictureStarting: false,
                isApplicationActive: true,
                metaID: "iptv:ch-42",
                activeFullscreenChannelID: "ch-42"
            )
        )

        XCTAssertNil(
            PlayerViewModel.livePreviewReturnChannelID(
                preservingPictureInPicture: true,
                isLiveStream: true,
                isPictureInPictureActive: false,
                isPictureInPictureStarting: false,
                isApplicationActive: true,
                metaID: "iptv:ch-42",
                activeFullscreenChannelID: "other"
            )
        )
    }
}

final class IPTVPanelFocusPolicyTests: XCTestCase {
    func testChannelListTargetMovesFocusForLiveTVChannelsRecentAndFavorites() {
        let visible = ["c1", "c2", "c3"]

        XCTAssertEqual(
            IPTVLiveFocusPolicy.channelListTarget(
                for: .liveTV,
                visibleChannelIDs: visible,
                selectedChannelID: "c2",
                lastFocusedFavoriteID: "c3"
            ),
            .channel("c2")
        )
        XCTAssertEqual(
            IPTVLiveFocusPolicy.channelListTarget(
                for: .channels,
                visibleChannelIDs: visible,
                selectedChannelID: nil,
                lastFocusedFavoriteID: "c3"
            ),
            .channel("c1")
        )
        XCTAssertEqual(
            IPTVLiveFocusPolicy.channelListTarget(
                for: .recent,
                visibleChannelIDs: visible,
                selectedChannelID: "missing",
                lastFocusedFavoriteID: nil
            ),
            .channel("c1")
        )
        XCTAssertEqual(
            IPTVLiveFocusPolicy.channelListTarget(
                for: .favorites,
                visibleChannelIDs: visible,
                selectedChannelID: "c2",
                lastFocusedFavoriteID: "c3"
            ),
            .channel("c3")
        )
        XCTAssertEqual(
            IPTVLiveFocusPolicy.channelListTarget(
                for: .recent,
                visibleChannelIDs: [],
                selectedChannelID: "c2",
                lastFocusedFavoriteID: nil
            ),
            .preview
        )
    }

    func testCategoryListTargetSelectsGroupShowHiddenOrPreviewFallback() {
        XCTAssertEqual(
            IPTVLiveFocusPolicy.categoryListTarget(
                categoryChooserGroups: ["News", "Sports"],
                selectedCategory: "Sports",
                allCategoriesID: "Alle",
                hasHiddenCategoryGroups: false
            ),
            .category("Sports")
        )
        XCTAssertEqual(
            IPTVLiveFocusPolicy.categoryListTarget(
                categoryChooserGroups: ["News", "Sports"],
                selectedCategory: "Alle",
                allCategoriesID: "Alle",
                hasHiddenCategoryGroups: false
            ),
            .category("News")
        )
        XCTAssertEqual(
            IPTVLiveFocusPolicy.categoryListTarget(
                categoryChooserGroups: [],
                selectedCategory: "Alle",
                allCategoriesID: "Alle",
                hasHiddenCategoryGroups: true
            ),
            .showHiddenToggle
        )
        XCTAssertEqual(
            IPTVLiveFocusPolicy.categoryListTarget(
                categoryChooserGroups: [],
                selectedCategory: "Alle",
                allCategoriesID: "Alle",
                hasHiddenCategoryGroups: false
            ),
            .preview
        )
    }

    func testSidebarOmitsMultiviewSectionSincePlayerHostsMultiviewButton() {
        XCTAssertFalse(IPTVLiveView.IPTVNavTab.allCases.map(\.rawValue).contains("multiview"))
    }

    func testSidebarHidesMoviesAndSeriesUntilVODContentIsAvailable() {
        let none = IPTVLiveFocusPolicy.visibleSidebarTabs(hasVODMovies: false, hasVODSeries: false)
        XCTAssertFalse(none.contains(.movies))
        XCTAssertFalse(none.contains(.series))
        XCTAssertFalse(none.contains(.sourceLoad))
        XCTAssertTrue(none.contains(.liveTV))
        XCTAssertTrue(none.contains(.sportsNow))

        let withLoadStatus = IPTVLiveFocusPolicy.visibleSidebarTabs(
            hasVODMovies: false,
            hasVODSeries: false,
            hasSourceLoadStatus: true
        )
        XCTAssertTrue(withLoadStatus.contains(.sourceLoad))

        let moviesOnly = IPTVLiveFocusPolicy.visibleSidebarTabs(hasVODMovies: true, hasVODSeries: false)
        XCTAssertTrue(moviesOnly.contains(.movies))
        XCTAssertFalse(moviesOnly.contains(.series))

        let seriesOnly = IPTVLiveFocusPolicy.visibleSidebarTabs(hasVODMovies: false, hasVODSeries: true)
        XCTAssertFalse(seriesOnly.contains(.movies))
        XCTAssertTrue(seriesOnly.contains(.series))

        let both = IPTVLiveFocusPolicy.visibleSidebarTabs(hasVODMovies: true, hasVODSeries: true)
        XCTAssertTrue(both.contains(.movies))
        XCTAssertTrue(both.contains(.series))
    }

    func testInlinePreviewPolicyDisablesPreviewOnSportsHubGuideAndVOD() {
        XCTAssertFalse(IPTVLiveFocusPolicy.showsInlinePreview(for: .sportsNow))
        XCTAssertFalse(IPTVLiveFocusPolicy.showsInlinePreview(for: .sourceLoad))
        XCTAssertFalse(IPTVLiveFocusPolicy.showsInlinePreview(for: .guide))
        XCTAssertFalse(IPTVLiveFocusPolicy.showsInlinePreview(for: .movies))
        XCTAssertFalse(IPTVLiveFocusPolicy.showsInlinePreview(for: .series))
        XCTAssertFalse(IPTVLiveFocusPolicy.showsInlinePreview(for: .settings))
        XCTAssertTrue(IPTVLiveFocusPolicy.showsInlinePreview(for: .liveTV))
        XCTAssertTrue(IPTVLiveFocusPolicy.showsInlinePreview(for: .channels))
        XCTAssertTrue(IPTVLiveFocusPolicy.showsInlinePreview(for: .favorites))
        XCTAssertTrue(IPTVLiveFocusPolicy.showsInlinePreview(for: .categories))
        XCTAssertTrue(IPTVLiveFocusPolicy.showsInlinePreview(for: .recent))
        XCTAssertTrue(IPTVLiveFocusPolicy.showsInlinePreview(for: .search))
    }

    func testSidebarSettingsSelectionPreservesActiveTab() {
        XCTAssertEqual(
            IPTVLiveFocusPolicy.activeTabAfterSidebarSelection(current: .sportsNow, selected: .settings),
            .sportsNow
        )
        XCTAssertEqual(
            IPTVLiveFocusPolicy.activeTabAfterSidebarSelection(current: .guide, selected: .settings),
            .guide
        )
        XCTAssertEqual(
            IPTVLiveFocusPolicy.activeTabAfterSidebarSelection(current: .movies, selected: .settings),
            .movies
        )
        XCTAssertEqual(
            IPTVLiveFocusPolicy.activeTabAfterSidebarSelection(current: .series, selected: .settings),
            .series
        )
        XCTAssertEqual(
            IPTVLiveFocusPolicy.activeTabAfterSidebarSelection(current: .favorites, selected: .settings),
            .favorites
        )
        XCTAssertEqual(
            IPTVLiveFocusPolicy.activeTabAfterSidebarSelection(current: .sportsNow, selected: .guide),
            .guide
        )
    }

    func testSidebarReturnPolicyLocksFocusToEnteredTabWhenLeavingContent() {
        // When focus is outside the sidebar (focusedTab == nil), only the active tab stays focusable
        // so pressing Left or Back from content lands directly on that section's tab.
        for active in [IPTVLiveView.IPTVNavTab.sportsNow, .guide, .movies, .series, .channels, .favorites] {
            for candidate in IPTVLiveView.IPTVNavTab.allCases {
                let expected = (candidate == active)
                XCTAssertEqual(
                    IPTVLiveFocusPolicy.isSidebarTabFocusable(candidate, activeTab: active, focusedTab: nil),
                    expected
                )
            }
        }

        // Once focus is inside the sidebar (focusedTab != nil), all sidebar tabs are focusable for up/down travel.
        for candidate in IPTVLiveView.IPTVNavTab.allCases {
            XCTAssertTrue(
                IPTVLiveFocusPolicy.isSidebarTabFocusable(candidate, activeTab: .sportsNow, focusedTab: .sportsNow)
            )
        }
    }

    @MainActor
    func testVODLibraryIndexAvailabilityAndFirstSourceSelection() {
        let index = IPTVVODLibraryIndex()
        let profile = "vod-test-profile"
        let emptySource = IPTVSource(id: UUID(), name: "LiveOnly", playlistURL: "https://example.test/live", kind: .xtream)
        let moviesSource = IPTVSource(id: UUID(), name: "MoviesPortal", playlistURL: "https://example.test/movies", kind: .xtream)
        let seriesSource = IPTVSource(id: UUID(), name: "SeriesPortal", playlistURL: "https://example.test/series", kind: .xtream)

        let movieItem = IPTVVODItem(
            id: IPTVVODItem.makeContentID(sourceID: moviesSource.id, kind: .movie, providerID: "1"),
            sourceID: moviesSource.id,
            sourceName: moviesSource.name,
            sourceKind: .xtream,
            kind: .movie,
            providerID: "1",
            name: "Example Movie",
            normalizedTitle: "example movie",
            year: 2026,
            tmdbID: nil,
            posterURL: nil,
            backdropURL: nil,
            category: "Action",
            rating: nil,
            plot: nil,
            containerExtension: "mp4",
            streamURL: URL(string: "https://example.test/movie.mp4"),
            stalkerCommand: nil
        )
        let seriesItem = IPTVVODItem(
            id: IPTVVODItem.makeContentID(sourceID: seriesSource.id, kind: .series, providerID: "2"),
            sourceID: seriesSource.id,
            sourceName: seriesSource.name,
            sourceKind: .xtream,
            kind: .series,
            providerID: "2",
            name: "Example Show",
            normalizedTitle: "example show",
            year: 2026,
            tmdbID: nil,
            posterURL: nil,
            backdropURL: nil,
            category: "Drama",
            rating: nil,
            plot: nil,
            containerExtension: nil,
            streamURL: nil,
            stalkerCommand: nil
        )

        index.store(items: [], kind: .movie, for: emptySource, profileID: profile)
        index.store(items: [], kind: .series, for: emptySource, profileID: profile)

        let emptyAvailability = index.availability(for: [emptySource.id], profileID: profile)
        XCTAssertFalse(emptyAvailability.hasMovies)
        XCTAssertFalse(emptyAvailability.hasSeries)

        index.store(items: [movieItem], kind: .movie, for: moviesSource, profileID: profile)
        index.store(items: [seriesItem], kind: .series, for: seriesSource, profileID: profile)

        let onlyMovies = index.availability(for: [emptySource.id, moviesSource.id], profileID: profile)
        XCTAssertTrue(onlyMovies.hasMovies)
        XCTAssertFalse(onlyMovies.hasSeries)

        let mixed = index.availability(for: [emptySource.id, moviesSource.id, seriesSource.id], profileID: profile)
        XCTAssertTrue(mixed.hasMovies)
        XCTAssertTrue(mixed.hasSeries)
        XCTAssertEqual(index.firstSourceID(with: .movie, among: [emptySource.id, moviesSource.id, seriesSource.id], profileID: profile), moviesSource.id)
        XCTAssertEqual(index.firstSourceID(with: .series, among: [emptySource.id, moviesSource.id, seriesSource.id], profileID: profile), seriesSource.id)
        XCTAssertFalse(index.availability(for: [moviesSource.id], profileID: "other-profile").hasMovies)

        let seriesMeta = IPTVVODLibraryIndex.meta(for: seriesItem, details: nil)
        XCTAssertTrue(SearchResultEnrichment.isPortalVODCard(seriesMeta))
        XCTAssertFalse(SearchResultEnrichment.hasIncompleteLeadingResults([seriesMeta]))
    }

    func testPreparedLineupCategoryGroupsScopedByPortalSource() {
        let sourceA = IPTVSource(id: UUID(), name: "Portal A", playlistURL: "https://a.example.test/live", kind: .xtream)
        let sourceB = IPTVSource(id: UUID(), name: "Portal B", playlistURL: "https://b.example.test/live", kind: .xtream)
        let chA1 = IPTVChannel(id: "1", sourceID: sourceA.id.uuidString, name: "ESPN", streamURL: URL(string: "https://a.example.test/1")!, guideID: nil, logoURL: nil, group: "Sports")
        let chA2 = IPTVChannel(id: "2", sourceID: sourceA.id.uuidString, name: "CNN", streamURL: URL(string: "https://a.example.test/2")!, guideID: nil, logoURL: nil, group: "News")
        let chB1 = IPTVChannel(id: "3", sourceID: sourceB.id.uuidString, name: "Nickelodeon", streamURL: URL(string: "https://b.example.test/3")!, guideID: nil, logoURL: nil, group: "Kids")
        let chB2 = IPTVChannel(id: "4", sourceID: sourceB.id.uuidString, name: "CNN", streamURL: URL(string: "https://b.example.test/4")!, guideID: nil, logoURL: nil, group: "Other")

        let lineup = IPTVPreparedLineup.build(
            sources: [
                IPTVPreparedSourceInput(source: sourceA, channels: [chA1, chA2], stalkerChannels: [], addonChannels: []),
                IPTVPreparedSourceInput(source: sourceB, channels: [chB1, chB2], stalkerChannels: [], addonChannels: [])
            ],
            liveBadge: "Live",
            miscCategory: "Misc",
            groupDuplicates: true
        )

        XCTAssertEqual(lineup.baseCategoryGroups, ["Kids", "News", "Other", "Sports"])
        XCTAssertEqual(lineup.baseCategoryGroupsBySourceID[sourceA.id], ["News", "Sports"])
        XCTAssertEqual(lineup.baseCategoryGroupsBySourceID[sourceB.id], ["Kids", "News"])
    }

    func testVODCategoryPreferencesScopesRemainIsolatedAndCleanUp() throws {
        let suite = "iptv-vod-cat-prefs-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let sourceID = UUID()
        IPTVCategoryPreferencesStore.setHidden(true, for: "Sports", defaults: defaults, sourceID: sourceID, scope: .live)
        IPTVCategoryPreferencesStore.setHidden(true, for: "4K Movies", defaults: defaults, sourceID: sourceID, scope: .vodMovies)
        IPTVCategoryPreferencesStore.rename("Anime Series", for: "Animation", defaults: defaults, sourceID: sourceID, scope: .vodSeries)

        XCTAssertEqual(IPTVCategoryPreferencesStore.load(defaults: defaults, sourceID: sourceID, scope: .live).hiddenGroupIDs, ["Sports"])
        XCTAssertEqual(IPTVCategoryPreferencesStore.load(defaults: defaults, sourceID: sourceID, scope: .vodMovies).hiddenGroupIDs, ["4K Movies"])
        XCTAssertEqual(IPTVCategoryPreferencesStore.load(defaults: defaults, sourceID: sourceID, scope: .vodSeries).customNames["Animation"], "Anime Series")
        XCTAssertTrue(IPTVCategoryPreferencesStore.load(defaults: defaults, sourceID: sourceID, scope: .vodMovies).customNames.isEmpty)

        IPTVCategoryPreferencesStore.remove(sourceID: sourceID, defaults: defaults)
        XCTAssertTrue(IPTVCategoryPreferencesStore.load(defaults: defaults, sourceID: sourceID, scope: .live).hiddenGroupIDs.isEmpty)
        XCTAssertTrue(IPTVCategoryPreferencesStore.load(defaults: defaults, sourceID: sourceID, scope: .vodMovies).hiddenGroupIDs.isEmpty)
        XCTAssertTrue(IPTVCategoryPreferencesStore.load(defaults: defaults, sourceID: sourceID, scope: .vodSeries).customNames.isEmpty)
    }
}
