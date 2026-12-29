import XCTest
@testable import NuvioTV

final class RemoteLibraryStoreTests: XCTestCase {
    private var testProfileA = ""
    private var testProfileB = ""
    private var previousSettingsProfileID: String?
    private var previousSettingsProfileIsPrimary = false
    private var previousLibraryProfileID: String?

    override func setUp() {
        super.setUp()
        previousSettingsProfileID = ProfileSettings.activeProfileID
        previousSettingsProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        previousLibraryProfileID = LibraryStore.activeProfileId

        testProfileA = "remote-store-a-\(UUID().uuidString)"
        testProfileB = "remote-store-b-\(UUID().uuidString)"

        RemoteLibraryStore.clearAll(for: testProfileA)
        RemoteLibraryStore.clearAll(for: testProfileB)
    }

    override func tearDown() {
        RemoteLibraryStore.clearAll(for: testProfileA)
        RemoteLibraryStore.clearAll(for: testProfileB)
        LibraryStore.eraseProfile(testProfileA)
        LibraryStore.eraseProfile(testProfileB)

        LibraryStore.setActiveProfile(previousLibraryProfileID)
        if let previousSettingsProfileID {
            ProfileSettings.setActiveProfile(previousSettingsProfileID, isPrimary: previousSettingsProfileIsPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }

        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(testProfileA)")
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(testProfileB)")
        super.tearDown()
    }

    private func makeItem(id: String, name: String, type: String, status: LibraryListStatus? = nil) -> LibraryStoreItem {
        LibraryStoreItem(meta: NuvioMeta(id: id, name: name, type: type), addedAt: Date(), status: status)
    }

    func testSaveAndLoadRoundTrip() {
        let items = [
            makeItem(id: "tt0001", name: "Movie 1", type: "movie"),
            makeItem(id: "tt0002", name: "Show 1", type: "series")
        ]

        RemoteLibraryStore.save(items: items, source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")
        let loaded = RemoteLibraryStore.load(source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")

        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.count, 2)
        XCTAssertEqual(loaded?.map { $0.meta.id }, ["tt0001", "tt0002"])
        XCTAssertEqual(loaded?.map { $0.meta.name }, ["Movie 1", "Show 1"])
    }

    func testStoreIsolationAcrossProfilesAndAccounts() {
        let itemA = [makeItem(id: "ttA", name: "Item A", type: "movie")]
        let itemB = [makeItem(id: "ttB", name: "Item B", type: "movie")]
        let itemC = [makeItem(id: "ttC", name: "Item C", type: "movie")]
        let itemD = [makeItem(id: "ttD", name: "Item D", type: "movie")]

        // Profile A, Account 1
        RemoteLibraryStore.save(items: itemA, source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")
        // Profile B, Account 1
        RemoteLibraryStore.save(items: itemB, source: .trakt, profileId: testProfileB, accountBindingId: "acc-1")
        // Profile A, Account 2
        RemoteLibraryStore.save(items: itemC, source: .trakt, profileId: testProfileA, accountBindingId: "acc-2")
        // Profile A, Account 1 under Simkl
        RemoteLibraryStore.save(items: itemD, source: .simkl, profileId: testProfileA, accountBindingId: "acc-1")

        XCTAssertEqual(RemoteLibraryStore.load(source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")?.map { $0.meta.id }, ["ttA"])
        XCTAssertEqual(RemoteLibraryStore.load(source: .trakt, profileId: testProfileB, accountBindingId: "acc-1")?.map { $0.meta.id }, ["ttB"])
        XCTAssertEqual(RemoteLibraryStore.load(source: .trakt, profileId: testProfileA, accountBindingId: "acc-2")?.map { $0.meta.id }, ["ttC"])
        XCTAssertEqual(RemoteLibraryStore.load(source: .simkl, profileId: testProfileA, accountBindingId: "acc-1")?.map { $0.meta.id }, ["ttD"])
    }

    func testApplyMutationAddsAndRemoves() {
        let item1 = makeItem(id: "tt1", name: "One", type: "movie")
        let item2 = makeItem(id: "tt2", name: "Two", type: "series")
        RemoteLibraryStore.save(items: [item1, item2], source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")

        // Add item3
        let meta3 = NuvioMeta(id: "tt3", name: "Three", type: "movie")
        RemoteLibraryStore.applyMutation(
            meta: meta3,
            isInWatchlist: true,
            source: .trakt,
            profileId: testProfileA,
            accountBindingId: "acc-1"
        )

        var loaded = RemoteLibraryStore.load(source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")
        XCTAssertEqual(loaded?.map { $0.meta.id }, ["tt3", "tt1", "tt2"])

        // Remove item1
        RemoteLibraryStore.applyMutation(
            meta: item1.meta,
            isInWatchlist: false,
            source: .trakt,
            profileId: testProfileA,
            accountBindingId: "acc-1"
        )

        loaded = RemoteLibraryStore.load(source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")
        XCTAssertEqual(loaded?.map { $0.meta.id }, ["tt3", "tt2"])
    }

    func testClearSpecificAccountBinding() {
        let item1 = [makeItem(id: "tt1", name: "One", type: "movie")]
        let item2 = [makeItem(id: "tt2", name: "Two", type: "movie")]

        RemoteLibraryStore.save(items: item1, source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")
        RemoteLibraryStore.save(items: item2, source: .trakt, profileId: testProfileA, accountBindingId: "acc-2")

        RemoteLibraryStore.clear(source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")

        let loadedAcc1 = RemoteLibraryStore.load(source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")
        XCTAssertTrue(loadedAcc1 == nil || loadedAcc1!.isEmpty)
        XCTAssertEqual(RemoteLibraryStore.load(source: .trakt, profileId: testProfileA, accountBindingId: "acc-2")?.map { $0.meta.id }, ["tt2"])
    }

    func testClearSourceForProfile() {
        let itemTrakt1 = [makeItem(id: "tt1", name: "One", type: "movie")]
        let itemTrakt2 = [makeItem(id: "tt2", name: "Two", type: "movie")]
        let itemSimkl = [makeItem(id: "tt3", name: "Three", type: "movie")]

        RemoteLibraryStore.save(items: itemTrakt1, source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")
        RemoteLibraryStore.save(items: itemTrakt2, source: .trakt, profileId: testProfileA, accountBindingId: "acc-2")
        RemoteLibraryStore.save(items: itemSimkl, source: .simkl, profileId: testProfileA, accountBindingId: "acc-1")

        RemoteLibraryStore.clear(source: .trakt, profileId: testProfileA)

        let loadedTrakt1 = RemoteLibraryStore.load(source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")
        let loadedTrakt2 = RemoteLibraryStore.load(source: .trakt, profileId: testProfileA, accountBindingId: "acc-2")
        XCTAssertTrue(loadedTrakt1 == nil || loadedTrakt1!.isEmpty)
        XCTAssertTrue(loadedTrakt2 == nil || loadedTrakt2!.isEmpty)
        XCTAssertEqual(RemoteLibraryStore.load(source: .simkl, profileId: testProfileA, accountBindingId: "acc-1")?.map { $0.meta.id }, ["tt3"])
    }

    func testClearAllForProfile() {
        let itemTrakt = [makeItem(id: "tt1", name: "One", type: "movie")]
        let itemSimkl = [makeItem(id: "tt2", name: "Two", type: "movie")]
        let itemProfileB = [makeItem(id: "tt3", name: "Three", type: "movie")]

        RemoteLibraryStore.save(items: itemTrakt, source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")
        RemoteLibraryStore.save(items: itemSimkl, source: .simkl, profileId: testProfileA, accountBindingId: "acc-1")
        RemoteLibraryStore.save(items: itemProfileB, source: .trakt, profileId: testProfileB, accountBindingId: "acc-1")

        RemoteLibraryStore.clearAll(for: testProfileA)

        let loadedTrakt = RemoteLibraryStore.load(source: .trakt, profileId: testProfileA, accountBindingId: "acc-1")
        let loadedSimkl = RemoteLibraryStore.load(source: .simkl, profileId: testProfileA, accountBindingId: "acc-1")
        XCTAssertTrue(loadedTrakt == nil || loadedTrakt!.isEmpty)
        XCTAssertTrue(loadedSimkl == nil || loadedSimkl!.isEmpty)
        XCTAssertEqual(RemoteLibraryStore.load(source: .trakt, profileId: testProfileB, accountBindingId: "acc-1")?.map { $0.meta.id }, ["tt3"])
    }

    @MainActor
    func testLibraryViewModelLoadsCachedRemoteStoreAsynchronously() async throws {
        ProfileSettings.setActiveProfile(testProfileA, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileA)
        ProfileSettings.current.set(TraktLibrarySourceMode.trakt.rawValue,
                                    forKey: SettingsKey.traktLibrarySourceMode)
        ProfileSettings.current.set("client-1", forKey: SettingsKey.traktClientID)
        TraktAuthStore.saveToken(
            TraktTokenResponse(
                accessToken: "token-1",
                tokenType: "Bearer",
                expiresIn: 3600,
                refreshToken: "refresh-1",
                createdAt: Int(Date().timeIntervalSince1970)
            ),
            clientID: "client-1",
            store: ProfileSettings.current
        )

        let accountBinding = try XCTUnwrap(RemoteLibraryStore.accountBindingID(for: .trakt, profileId: testProfileA, in: ProfileSettings.current))
        XCTAssertFalse(accountBinding.isEmpty)

        let initialCached = [
            makeItem(id: "tt100", name: "Cached Movie", type: "movie"),
            makeItem(id: "tt200", name: "Cached Show", type: "series")
        ]
        RemoteLibraryStore.save(items: initialCached, source: .trakt, profileId: testProfileA, accountBindingId: accountBinding)

        let viewModel = LibraryViewModel()
        viewModel.loadLibrary()

        XCTAssertTrue(viewModel.items.isEmpty)
        XCTAssertTrue(viewModel.isLoading)
        await viewModel.loadLibraryAndWait()
        XCTAssertEqual(viewModel.items.map { $0.id }, ["tt100", "tt200"])
        XCTAssertFalse(viewModel.isLoading)
    }

    @MainActor
    func testLibraryViewModelFallsBackToLocalStoreWhenConfiguredProviderIsUnauthenticated() async throws {
        ProfileSettings.setActiveProfile(testProfileA, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileA)
        TraktAuthStore.clearAuth(store: ProfileSettings.current)
        ProfileSettings.current.set(TraktLibrarySourceMode.trakt.rawValue,
                                    forKey: SettingsKey.traktLibrarySourceMode)
        XCTAssertFalse(SelectedLibraryService.isSelectedAndAuthenticated)

        let localItem = makeItem(id: "tt-local-fallback", name: "Local title", type: "movie")
        let remoteItem = makeItem(id: "tt-remote-fallback", name: "Remote title", type: "movie")
        LibraryStore.replaceAll([localItem])
        RemoteLibraryStore.save(
            items: [remoteItem],
            source: .trakt,
            profileId: testProfileA,
            accountBindingId: "cached-account"
        )

        let viewModel = LibraryViewModel()
        viewModel.loadLibrary(forceReload: true)
        XCTAssertTrue(viewModel.isLoading)
        await viewModel.loadLibraryAndWait()

        XCTAssertEqual(viewModel.displayedWatchedContext?.source, .local)
        XCTAssertEqual(viewModel.items.map(\.id), [localItem.meta.id])
    }

    @MainActor
    func testStatusesAreReadAgainAfterAProfileSwitch() async {
        ProfileSettings.setActiveProfile(testProfileA, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileA)
        TraktSettingsStore.librarySourceMode = .local
        let viewModel = LibraryViewModel()
        await viewModel.loadLibraryAndWait()

        ProfileSettings.setActiveProfile(testProfileB, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileB)
        TraktSettingsStore.librarySourceMode = .local
        let watching = makeItem(id: "tt-watching", name: "Watching", type: "series", status: .watching)
        let planned = makeItem(id: "tt-planned", name: "Planned", type: "series")
        LibraryStore.replaceAll([watching, planned])
        // The switch also starts loads of its own, which can replace the one awaited here.
        for _ in 0..<10 where viewModel.items.isEmpty {
            await viewModel.loadLibraryAndWait()
        }

        XCTAssertEqual(Set(viewModel.items.map(\.id)), ["tt-watching", "tt-planned"])
        XCTAssertEqual(viewModel.status(for: watching.stremioMeta), .watching)
        viewModel.statusFilter = .watching
        XCTAssertEqual(viewModel.sortedAndGroupedItems["All"]?.map(\.id), ["tt-watching"])
    }

    @MainActor
    func testStatusChangedByASyncIsPublishedOnce() async {
        ProfileSettings.setActiveProfile(testProfileA, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileA)
        TraktSettingsStore.librarySourceMode = .local
        let saved = makeItem(id: "tt-synced", name: "Synced", type: "series")
        LibraryStore.replaceAll([saved])
        let viewModel = LibraryViewModel()
        await viewModel.loadLibraryAndWait()
        viewModel.statusFilter = .watching
        XCTAssertEqual(viewModel.sortedAndGroupedItems["All"]?.map(\.id), [])

        var publications = 0
        let subscription = viewModel.$statusMap.dropFirst().sink { _ in publications += 1 }
        let synced = LibraryStoreItem(meta: saved.meta, addedAt: saved.addedAt, status: .watching, statusUpdatedAt: Date())
        let context = LibraryStore.capturePullContext(profileId: testProfileA)
        XCTAssertTrue(LibraryStore.reconcileRemote([synced], context: context))
        for _ in 0..<10 where viewModel.status(for: saved.stremioMeta) != .watching {
            await viewModel.loadLibraryAndWait()
        }
        XCTAssertEqual(viewModel.status(for: saved.stremioMeta), .watching)
        XCTAssertEqual(viewModel.sortedAndGroupedItems["All"]?.map(\.id), ["tt-synced"])

        await viewModel.loadLibraryAndWait(forceReload: true)
        XCTAssertEqual(publications, 1)
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    func testLibraryViewModelClearsCardsWhenProfileChanges() async throws {
        ProfileSettings.setActiveProfile(testProfileA, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileA)
        TraktSettingsStore.librarySourceMode = .local
        let firstProfileItem = makeItem(id: "tt-first-profile", name: "First", type: "movie")
        LibraryStore.replaceAll([firstProfileItem])

        let viewModel = LibraryViewModel()
        await viewModel.loadLibraryAndWait()
        XCTAssertEqual(viewModel.items.map(\.id), [firstProfileItem.meta.id])

        ProfileSettings.setActiveProfile(testProfileB, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileB)
        TraktSettingsStore.librarySourceMode = .local
        let secondProfileItem = makeItem(id: "tt-second-profile", name: "Second", type: "movie")
        LibraryStore.replaceAll([secondProfileItem])

        let secondProfileLoaded = expectation(description: "new profile snapshot replaces prior cards")
        var didLoadSecondProfile = false
        let subscription = viewModel.$items.sink { items in
            guard !didLoadSecondProfile, items.map(\.id) == [secondProfileItem.meta.id] else { return }
            didLoadSecondProfile = true
            secondProfileLoaded.fulfill()
        }
        viewModel.loadLibrary(forceReload: true)
        XCTAssertTrue(viewModel.items.isEmpty)
        await fulfillment(of: [secondProfileLoaded], timeout: 2)

        XCTAssertEqual(viewModel.items.map(\.id), [secondProfileItem.meta.id])
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    func testUnchangedLibraryIsPublishedOnceOverTwoLoads() async {
        ProfileSettings.setActiveProfile(testProfileA, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileA)
        TraktSettingsStore.librarySourceMode = .local
        let saved = makeItem(id: "tt-unchanged", name: "Unchanged", type: "movie")
        LibraryStore.replaceAll([saved])

        let viewModel = LibraryViewModel()
        var publications = 0
        let subscription = viewModel.$items.dropFirst().sink { _ in publications += 1 }
        await viewModel.loadLibraryAndWait()
        XCTAssertEqual(viewModel.items.map(\.id), [saved.meta.id])
        await viewModel.loadLibraryAndWait(forceReload: true)

        XCTAssertEqual(viewModel.items.map(\.id), [saved.meta.id])
        XCTAssertEqual(publications, 1)
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    func testTitleAddedBetweenTwoLoadsIsPublished() async {
        ProfileSettings.setActiveProfile(testProfileA, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileA)
        TraktSettingsStore.librarySourceMode = .local
        let saved = makeItem(id: "tt-saved", name: "Saved", type: "movie")
        LibraryStore.replaceAll([saved])

        let viewModel = LibraryViewModel()
        await viewModel.loadLibraryAndWait()
        var published: [Set<String>] = []
        let subscription = viewModel.$items.dropFirst().sink { published.append(Set($0.map(\.id))) }
        LibraryStore.add(NuvioMeta(id: "tt-added", name: "Added", type: "movie"))
        // Adding a title also starts a load of its own, which can replace the one awaited here.
        for _ in 0..<10 where published.isEmpty {
            await viewModel.loadLibraryAndWait()
        }

        XCTAssertEqual(published, [["tt-saved", "tt-added"]])
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    func testSecondLoadOfAnUnchangedLibraryPublishesNothing() async {
        ProfileSettings.setActiveProfile(testProfileA, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileA)
        TraktSettingsStore.librarySourceMode = .local
        let saved = makeItem(id: "tt-unchanged", name: "Unchanged", type: "movie")
        LibraryStore.replaceAll([saved])

        let viewModel = LibraryViewModel()
        await viewModel.loadLibraryAndWait()
        XCTAssertEqual(viewModel.items.map(\.id), [saved.meta.id])
        var publications = 0
        let subscription = viewModel.objectWillChange.sink { _ in publications += 1 }
        await viewModel.loadLibraryAndWait(forceReload: true)

        XCTAssertEqual(viewModel.items.map(\.id), [saved.meta.id])
        XCTAssertEqual(publications, 0)
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    func testLoadForAnotherProfilePublishesItsWatchedContext() {
        ProfileSettings.setActiveProfile(testProfileA, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileA)
        let viewModel = LibraryViewModel()
        XCTAssertEqual(viewModel.displayedWatchedContext?.profileId, testProfileA)

        ProfileSettings.setActiveProfile(testProfileB, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileB)
        // No await: the model's own reaction to the switch would clear the context first.
        viewModel.loadLibrary()

        XCTAssertEqual(viewModel.displayedWatchedContext?.profileId, testProfileB)
    }

    @MainActor
    func testRemoteRefreshPublishesOnlyWhatChanged() throws {
        ProfileSettings.setActiveProfile(testProfileA, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileA)
        ProfileSettings.current.set(TraktLibrarySourceMode.trakt.rawValue,
                                    forKey: SettingsKey.traktLibrarySourceMode)
        ProfileSettings.current.set("client-1", forKey: SettingsKey.traktClientID)
        TraktAuthStore.saveToken(
            TraktTokenResponse(
                accessToken: "token-1",
                tokenType: "Bearer",
                expiresIn: 3600,
                refreshToken: "refresh-1",
                createdAt: Int(Date().timeIntervalSince1970)
            ),
            clientID: "client-1",
            store: ProfileSettings.current
        )
        let first = makeItem(id: "tt-first", name: "First", type: "movie")
        let second = makeItem(id: "tt-second", name: "Second", type: "movie")
        let added = makeItem(id: "tt-added", name: "Added", type: "movie")

        let viewModel = LibraryViewModel()
        let context = try XCTUnwrap(viewModel.displayedWatchedContext)
        XCTAssertEqual(context.source, .trakt)
        func refresh(_ items: [LibraryStoreItem]) -> Bool {
            viewModel.applyFetchedLibraryItems(items.map(\.stremioMeta), source: .trakt, watchedContext: context)
        }
        XCTAssertTrue(refresh([first, second]))
        viewModel.statusFilter = .planToWatch
        XCTAssertEqual(viewModel.sortedAndGroupedItems["All"]?.map(\.id), ["tt-first", "tt-second"])

        var publications = 0
        var titlePublications = 0
        let subscriptions = [
            viewModel.objectWillChange.sink { _ in publications += 1 },
            viewModel.$items.dropFirst().sink { _ in titlePublications += 1 }
        ]
        XCTAssertTrue(refresh([first, second]))
        XCTAssertEqual(titlePublications, 0)
        XCTAssertEqual(publications, 0)

        // The list shown is kept in memory: a status alone must still have it computed again.
        LibraryStore.setStatus(.watching, for: first.meta)
        XCTAssertTrue(refresh([first, second]))
        XCTAssertEqual(viewModel.sortedAndGroupedItems["All"]?.map(\.id), ["tt-second"])
        XCTAssertEqual(titlePublications, 0)

        XCTAssertTrue(refresh([first, second, added]))
        XCTAssertEqual(viewModel.sortedAndGroupedItems["All"]?.map(\.id), ["tt-second", "tt-added"])
        XCTAssertEqual(titlePublications, 1)
        withExtendedLifetime(subscriptions) {}
    }

    @MainActor
    func testLibraryMetadataBatchRejectsStaleProfileContext() {
        ProfileSettings.setActiveProfile(testProfileA, isPrimary: false)
        CinemetaCatalogRepository.clearMetadataCache()
        let staleContext = CinemetaCatalogRepository.metadataCacheContext
        ProfileSettings.setActiveProfile(testProfileB, isPrimary: false)

        let staleMeta = NuvioMeta(id: "tt-library-stale-cache", name: "Old Profile", type: "movie")
        CinemetaCatalogRepository.cacheCatalogMetadata([staleMeta], context: staleContext)

        XCTAssertNil(CinemetaCatalogRepository().cachedMetadata(for: staleMeta.id))
        CinemetaCatalogRepository.clearMetadataCache()
    }

    @MainActor
    func testLibraryViewModelMutationUpdatesRemoteStore() async throws {
        ProfileSettings.setActiveProfile(testProfileA, isPrimary: false)
        LibraryStore.setActiveProfile(testProfileA)
        ProfileSettings.current.set(TraktLibrarySourceMode.trakt.rawValue,
                                    forKey: SettingsKey.traktLibrarySourceMode)
        ProfileSettings.current.set("client-1", forKey: SettingsKey.traktClientID)
        TraktAuthStore.saveToken(
            TraktTokenResponse(
                accessToken: "token-1",
                tokenType: "Bearer",
                expiresIn: 3600,
                refreshToken: "refresh-1",
                createdAt: Int(Date().timeIntervalSince1970)
            ),
            clientID: "client-1",
            store: ProfileSettings.current
        )

        let accountBinding = try XCTUnwrap(RemoteLibraryStore.accountBindingID(for: .trakt, profileId: testProfileA, in: ProfileSettings.current))
        let context = try XCTUnwrap(TraktLibraryMutationContext())

        let item = NuvioMeta(id: "tt999", name: "Mutation Movie", type: "movie")
        let viewModel = LibraryViewModel()
        viewModel.loadLibrary(forceReload: true)

        // Apply mutation
        viewModel.applyTraktMutation(TraktLibraryMutation(meta: item, isInWatchlist: true, context: context))
        await viewModel.loadLibraryAndWait()

        // Check viewModel.items
        XCTAssertEqual(viewModel.items.map { $0.id }, ["tt999"])

        // Check RemoteLibraryStore on disk
        let diskItems = RemoteLibraryStore.load(source: .trakt, profileId: testProfileA, accountBindingId: accountBinding)
        XCTAssertEqual(diskItems?.map { $0.meta.id }, ["tt999"])

        // Remove via mutation
        viewModel.loadLibrary(forceReload: true)
        viewModel.applyTraktMutation(TraktLibraryMutation(meta: item, isInWatchlist: false, context: context))
        await viewModel.loadLibraryAndWait()
        XCTAssertTrue(viewModel.items.isEmpty)
        let diskItemsAfterRemove = RemoteLibraryStore.load(source: .trakt, profileId: testProfileA, accountBindingId: accountBinding)
        XCTAssertTrue(diskItemsAfterRemove == nil || diskItemsAfterRemove!.isEmpty)
    }
}
