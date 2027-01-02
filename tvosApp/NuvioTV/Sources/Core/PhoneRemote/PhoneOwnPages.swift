import Foundation

/// Home of a profile that isn't on at the television: the catalogs of its own add-ons and its collections, in its order.
/// It is loaded only when the phone looks at it, and kept as long as the phone plays under that profile.
@MainActor
final class PhoneHome {
    private(set) var sections: [TVHomeSection] = []
    private var work: Task<Void, Never>?
    private var made = Date.distantPast

    var isLoading: Bool { work != nil }

    func load(for profile: String, anew: Bool = false, changed: @escaping @MainActor () -> Void) {
        guard anew || work == nil && Date().timeIntervalSince(made) > (sections.isEmpty ? 60 : 1800) else { return }
        work?.cancel()
        made = Date()
        let repository = CinemetaCatalogRepository(), collections = TVHomeStore.loadCollectionSections(ofProfile: profile)
        if sections.isEmpty { show([], collections) }
        work = Task {
            do {
                for try await catalogs in repository.homeCatalogsProgressively() {
                    let rows = await TVHomeView.makeHomeCatalogSections(from: catalogs, repository: repository)
                    guard !Task.isCancelled else { return }
                    guard !rows.isEmpty else { continue }
                    show(rows, collections)
                    changed()
                }
            } catch {
                // What has come so far stays; the next look asks again.
                made = Date().addingTimeInterval(-1740)
            }
            guard !Task.isCancelled else { return }
            work = nil
            changed()
        }
    }

    func leave() {
        work?.cancel()
        work = nil
    }

    private func show(_ rows: [TVHomeSection], _ collections: [TVHomeSection]) {
        sections = TVHomeStore.composeMainHomePublication(
            catalogSections: rows, collectionSections: collections, aiInput: nil, deferredAddonRowOrder: [], deferredAddonRowsByID: [:], deferredReadyRowsByID: [:],
            mainLoadingPlaceholders: [], currentSections: sections, needsSnapshotRows: false
        ).visibleSections
    }
}

/// A row of Home in full, or a folder with its tabs. The television opens a page of its own for it, and so does a phone
/// that plays for itself.
@MainActor
final class PhoneShelf {
    private struct Lane {
        let name: String
        var items: [NuvioMeta] = []
        var next = 0
        var hasMore = true
        var isBusy = false
        var hasFailed = false
        let ask: @Sendable (_ cursor: Int) async throws -> (items: [NuvioMeta], next: Int, hasMore: Bool)
    }

    let mark: String
    private let title: String
    private var lanes: [Lane]
    /// The first tab, with what all the sources have.
    private let hasAll: Bool
    private var all: [NuvioMeta] = []
    private var tab = 0
    private var names: [String] = []
    private var asking: Task<Void, Never>?
    private let changed: @MainActor () -> Void
    private static let most = 1200, part = 100

    init(_ mark: String, row section: TVHomeSection, changed: @escaping @MainActor () -> Void) {
        self.mark = mark
        self.changed = changed
        title = section.title
        hasAll = false
        let repository = CinemetaCatalogRepository()
        var lane = Lane(name: section.title) { cursor in
            guard let type = section.contentType, let catalog = section.catalogId else { return ([], cursor, false) }
            let page = try await repository.browseCatalog(
                addonId: section.addonId, manifestURL: section.manifestURL, contentType: type, catalogId: catalog, skip: cursor, genre: section.catalogGenre)
            return (page.items, page.nextSkip ?? cursor + page.items.count, page.hasMore)
        }
        lane.items = TVHomeCardIdentity.uniqueTitles(section.items + section.pendingItems)
        lane.next = section.nextSkip ?? section.items.count
        lane.hasMore = section.contentType != nil && section.catalogId != nil && (section.hasMore || !section.pendingItems.isEmpty)
        lanes = [lane]
        guard !section.pendingItems.isEmpty, TmdbDetailsService.useHomeEnrichment else { return }
        // Those that Home hasn't shown yet are still in the language of the add-on.
        asking = Task { [weak self] in
            let told = await TmdbDetailsService.localizedMetadata(for: Array(section.pendingItems.prefix(50)))
            guard let self, !Task.isCancelled else { return }
            let byID = Dictionary(told.map { ($0.id, $0) }) { first, _ in first }
            self.lanes[0].items = self.lanes[0].items.map { byID[$0.id] ?? $0 }
            changed()
        }
    }

    init(_ mark: String, folder: TVCollectionFolderItem, changed: @escaping @MainActor () -> Void) {
        self.mark = mark
        self.changed = changed
        title = folder.title
        let repository = CinemetaCatalogRepository(), resolver = CollectionSourceResolver(repository: repository), sources = folder.sources
        hasAll = folder.showAllTab && sources.count > 1
        lanes = sources.map { source in
            Lane(name: CollectionSourceResolver.label(for: source), isBusy: true) { cursor in
                let page = try await resolver.browse(source, cursor: cursor)
                let part = CollectionHomeModel.calculatePagination(page: page, source: source, requestedCursor: cursor)
                return (part.displayItems, part.nextCursor, part.hasMore && part.nextCursor > cursor)
            }
        }
        asking = Task { [weak self] in
            if sources.count > 1 {
                let catalogs = await repository.availableAddonCatalogs()
                self?.names = sources.map { CollectionSourceResolver.label(for: $0, installedCatalogs: catalogs) }
            }
            let batch = await CollectionSourceResolver.loadBatch(
                sources: sources, laneForSource: { await resolver.resolvedConcurrencyLane(for: $1, index: $0) }, fetch: { try await resolver.browse($1) },
                onPage: { index, page in
                    let part = CollectionHomeModel.calculatePagination(page: page, source: sources[index], requestedCursor: 0)
                    self?.take((part.displayItems, part.nextCursor, part.hasMore), into: index)
                })
            guard let self, !Task.isCancelled else { return }
            for index in self.lanes.indices where self.lanes[index].isBusy {
                self.lanes[index].isBusy = false
                self.lanes[index].hasFailed = batch.errorMessages[index] != nil
                self.lanes[index].hasMore = self.lanes[index].hasFailed
            }
            // In the order of the sources, whichever answered first.
            self.all = TVHomeCardIdentity.uniqueTitles(self.lanes.flatMap(\.items))
            self.changed()
        }
    }

    func leave() { asking?.cancel() }

    func open(tab: Int) { if (0..<(lanes.count + (hasAll ? 1 : 0))).contains(tab) { self.tab = tab } }

    /// Those of the tab that is open.
    private var open: [Int] { hasAll ? tab == 0 ? Array(lanes.indices) : [tab - 1] : lanes.indices.contains(tab) ? [tab] : [] }

    func more() {
        for index in open where lanes[index].hasMore && !lanes[index].isBusy && lanes[index].items.count < Self.most {
            lanes[index].isBusy = true
            let ask = lanes[index].ask, cursor = lanes[index].next
            Task { [weak self] in
                do { let part = try await ask(cursor); self?.take(part, into: index) } catch { self?.lanes[index].hasFailed = true }
                self?.lanes[index].isBusy = false
                self?.changed()
            }
        }
    }

    private func take(_ part: (items: [NuvioMeta], next: Int, hasMore: Bool), into index: Int) {
        var seen = Set(lanes[index].items.map(\.homeTitleIdentity)), known = Set(all.map(\.homeTitleIdentity))
        let new = part.items.filter { seen.insert($0.homeTitleIdentity).inserted }
        lanes[index].items += new
        lanes[index].next = part.next
        lanes[index].hasMore = part.hasMore && !new.isEmpty
        lanes[index].isBusy = false
        lanes[index].hasFailed = false
        if hasAll { all += new.filter { known.insert($0.homeTitleIdentity).inserted } }
        changed()
    }

    func tell(_ line: (NuvioMeta) -> [String: Any], _ say: PhoneMenu.Say) {
        let open = open, items = (hasAll && tab == 0 ? all : open.first.map { lanes[$0].items } ?? []).prefix(Self.most)
        var told: [String: Any] = [
            "i": mark, "t": String(title.prefix(80)), "tab": tab, "of": items.count, "busy": open.contains { lanes[$0].isBusy },
            "more": items.count < Self.most && open.contains { lanes[$0].hasMore }, "bad": open.contains { lanes[$0].hasFailed },
            "none": L10n.string("collection_folder_empty", fallback: "No titles found in this folder"), "again": L10n.string("action_retry", fallback: "Retry"),
        ]
        if lanes.count > 1 {
            told["s"] = L10n.format("collection_catalog_count_other", fallback: "%d catalogs", lanes.count)
            let names = lanes.indices.map { self.names.indices.contains($0) ? self.names[$0] : lanes[$0].name }
            told["tabs"] = ((hasAll ? [L10n.string("action_all", fallback: "All")] : []) + names).map { String($0.prefix(60)) }
        }
        say("whole", told)
        for start in stride(from: 0, to: items.count, by: Self.part) {
            say("whole:\(start)", ["i": mark, "tab": tab, "l": items[start..<min(start + Self.part, items.count)].map(line)] as [String: Any])
        }
    }
}

/// The calendar of a profile that isn't on at the television.
@MainActor
final class PhoneCalendar {
    private(set) var state = CalendarViewModel.State.idle
    private(set) var isRefreshing = false
    private var work: Task<Void, Never>?

    func loadIfNeeded(for profile: String, changed: @escaping @MainActor () -> Void) {
        switch state {
        case .loaded(let result, let loadedAt):
            guard Date().timeIntervalSince(loadedAt) > (result.isIncomplete ? CalendarViewModel.incompleteMaxAge : 3 * 3600), work == nil else { return }
        // Only "Try again" does.
        case .failed: return
        case .loading: return
        case .notConfigured where !CalendarLibrarySource.isTmdbConfigured: return
        default: break
        }
        load(for: profile, changed: changed)
    }

    func load(for profile: String, refreshAll: Bool = false, changed: @escaping @MainActor () -> Void) {
        work?.cancel()
        work = nil
        guard CalendarLibrarySource.isTmdbConfigured else { return state = .notConfigured }
        var previous: CalendarResult?
        if case .loaded(let result, _) = state { previous = result } else { state = .loading }
        isRefreshing = previous != nil
        let sources = CalendarLibrarySource.calendarItems(
            manualFollows: Array(CalendarManualFollowStore.items(profileID: profile).values), watchedItems: WatchedStore.items(profileId: profile),
            continueWatchingItems: ContinueWatchingStore.items(ofProfile: profile))
        let service = CalendarLibrarySource.makeService(metas: sources.metas), period = CalendarBuilder.period(today: CalendarDay(date: Date())), shown = previous
        work = Task {
            do {
                let result = try await service.load(
                    items: sources.items, first: period.first, last: period.last, manualFollowItemIDs: sources.manualFollowItemIDs,
                    automaticFollowItemIDs: sources.automaticFollowItemIDs, previous: shown, refreshAll: refreshAll)
                guard !Task.isCancelled else { return }
                let loadedAt = Date()
                state = .loaded(result, loadedAt: loadedAt)
                isRefreshing = false
                changed()
                // The exact times come once it is shown, as on the television.
                if let entries = await CalendarViewModel.airTimes(for: result), !Task.isCancelled { state = .loaded(result.replacingEntries(entries), loadedAt: loadedAt) }
            } catch {
                guard !Task.isCancelled else { return }
                if shown == nil { state = CalendarViewModel.state(after: error) }
            }
            guard !Task.isCancelled else { return }
            isRefreshing = false
            work = nil
            changed()
        }
    }

    func leave() { work?.cancel() }
}
