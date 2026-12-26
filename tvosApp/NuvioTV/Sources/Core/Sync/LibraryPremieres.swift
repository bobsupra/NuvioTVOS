import SwiftUI
import Combine

/// Home-only suggestions. Never write a synthetic S1E1 to the progress ledger.
enum LibraryPremieres {
    static let window: TimeInterval = 7 * 86400

    static func card(for meta: NuvioMeta, now: Date) -> ContinueWatchingItem? {
        guard let pilot = meta.videos?.first(where: { $0.season == 1 && $0.episode == 1 }),
              let date = EpisodeReleasePolicy.releaseDate(for: pilot.released),
              abs(date.timeIntervalSince(now)) <= window else { return nil }
        let today = EpisodeReleasePolicy.isAiringToday(pilot.released, now: now)
        let status: ContinueWatchingItem.PremiereStatus = date <= now ? .aired : (today ? .today : .upcoming)
        return ContinueWatchingItem(
            meta: meta, streamUrl: "", position: 0, duration: 0,
            lastWatchedAt: Date(timeIntervalSince1970: 0), season: 1, episode: 1,
            released: pilot.released, isUpNext: true, premiereStatus: status
        )
    }

    static func candidates(_ library: [LibraryStoreItem], excluding keys: Set<String>, year: Int) -> [NuvioMeta] {
        var seen = keys
        var result: [NuvioMeta] = []
        for entry in library.sorted(by: { $0.addedAt > $1.addedAt }) {
            let meta = entry.meta
            guard entry.effectiveStatus == .planToWatch || entry.effectiveStatus == .watching,
                  NuvioMeta.isSeriesType(meta.type), !meta.id.isEmpty,
                  !meta.id.hasPrefix("plex-"), !meta.id.hasPrefix("jellyfin-"),
                  (meta.year ?? Int(meta.releaseInfo?.prefix(4) ?? "") ?? year) >= year - 1 else { continue }
            let ids = WatchedStore.contentIdentityKeys(for: meta)
            guard seen.isDisjoint(with: ids) else { continue }
            seen.formUnion(ids)
            result.append(meta)
            if result.count == 50 { break }
        }
        return result
    }

    static func merging(_ cards: [ContinueWatchingItem], into items: [ContinueWatchingItem],
                        showUnaired: Bool) -> [ContinueWatchingItem] {
        var merged = items
        for card in cards where showUnaired || card.hasAired {
            guard !merged.contains(where: { WatchedStore.sameContent($0.meta, card.meta) }) else { continue }
            merged.append(card)
        }
        return merged
    }

    static func load(profile: String?, source: TraktLibrarySourceMode, binding: String?) async -> [ContinueWatchingItem] {
        let library = source == .local
            ? LibraryStore.items(forProfileId: profile)
            : RemoteLibraryStore.load(source: source, profileId: profile, accountBindingId: binding) ?? []
        guard !library.isEmpty else { return [] }
        var excluded = Set<String>()
        for item in WatchedStore.items(profileId: profile) where item.meta.isSeries {
            excluded.formUnion(WatchedStore.contentIdentityKeys(for: item.meta))
        }
        for record in WatchProgressLedger.records(profileId: profile) where record.contentType == "series" {
            excluded.formUnion(WatchedStore.contentIdentityKeys(metaId: record.contentId, imdbId: nil, tmdbId: nil))
        }
        let now = Date()
        let targets = candidates(library, excluding: excluded, year: Calendar.current.component(.year, from: now))
        // Library snapshots can be poster-only. Bound concurrent guide lookups.
        return await withTaskGroup(of: ContinueWatchingItem?.self) { group in
            var cards: [ContinueWatchingItem] = []
            for (index, meta) in targets.enumerated() {
                if index >= 4, let result = await group.next(), let result { cards.append(result) }
                guard !Task.isCancelled else { break }
                group.addTask {
                    if let pilot = meta.videos?.first(where: { $0.season == 1 && $0.episode == 1 }),
                       EpisodeReleasePolicy.releaseDate(for: pilot.released) != nil {
                        return card(for: meta, now: now)
                    }
                    guard let full = try? await CinemetaCatalogRepository().getMetadata(id: meta.id, type: meta.type)
                    else { return nil }
                    return card(for: meta.mergingSearchMetadata(from: full).withVideos(full.videos), now: now)
                }
            }
            for await result in group { if let result { cards.append(result) } }
            return cards.sorted { $0.id < $1.id }
        }
    }
}

struct LibraryPremiereFeed: ViewModifier {
    let profile: String?
    let enabled: Bool
    let update: ([ContinueWatchingItem]) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var revision = 0
    @State private var owner: LibraryWatchedDisplayOwner?

    private static let changes = Publishers.MergeMany([
        LibraryStore.changedNotification, WatchProgressLedger.changedNotification,
        WatchedStore.changedNotification, TraktSettingsStore.libraryChangedNotification,
        TraktLibraryService.mutationNotification, MdbListLibraryService.mutationNotification,
        WeTrakrLibraryService.mutationNotification, TraktAuthStore.changedNotification,
        SimklAuthStore.changedNotification, MdbListAuthStore.changedNotification,
        WeTrakrAuthStore.changedNotification
    ].map { NotificationCenter.default.publisher(for: $0) })

    func body(content: Content) -> some View {
        content
            .onReceive(Self.changes.debounce(for: .milliseconds(400), scheduler: RunLoop.main)) { _ in
                if enabled { revision &+= 1 }
            }
            .task(id: "\(profile ?? "none"):\(enabled):\(phase == .active):\(revision)") {
                guard enabled else { update([]); return }
                guard phase == .active else { return }
                while !Task.isCancelled {
                    let current = LibraryWatchedContext.currentScope().displayOwner
                    if current != owner {
                        owner = current
                        update([])
                    }
                    guard current.profileId == profile else { return }
                    let cards = await LibraryPremieres.load(
                        profile: profile, source: current.source, binding: current.accountBindingId
                    )
                    guard !Task.isCancelled, current.isCurrent else { return }
                    update(cards)
                    let nextRelease = cards.filter { !$0.hasAired }
                        .compactMap { EpisodeReleasePolicy.releaseDate(for: $0.released) }.min()
                    let delay = min(900, max(1, (nextRelease?.timeIntervalSinceNow ?? 900) + 1))
                    try? await Task.sleep(for: .seconds(delay))
                }
            }
    }
}
