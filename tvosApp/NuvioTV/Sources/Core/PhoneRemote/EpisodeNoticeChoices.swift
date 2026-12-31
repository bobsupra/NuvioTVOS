import Foundation

/// The series whose new episodes the phones hear about: every one in the calendar, which are those being
/// watched, those watched and those added there by hand, without the ones somebody left out. They can be
/// left out in their hold menu, in Settings and in the remote on the phone.
@MainActor
enum EpisodeNoticeChoices {
    struct Series: Identifiable, Equatable {
        let id: String
        let item: CalendarItem
        /// Its next episode, as far as the calendar goes.
        let next: CalendarDay?
        var isOn: Bool

        var name: String { item.name ?? item.id }
    }

    /// There is something to choose only while a phone wants to hear of new episodes.
    static var isOffered: Bool { PhoneNotices.shared.wants(.episodes) }

    static func isOn(for meta: NuvioMeta) -> Bool {
        let item = CalendarLibrarySource.item(for: meta)
        return !isQuiet(CalendarManualFollowStore.aliases(for: item), in: read(ProfileSettings.activeProfileID)) && isInCalendar(item)
    }

    static func set(_ isOn: Bool, for meta: NuvioMeta) async {
        let context = CalendarManualFollowStore.captureProfileContext(), item = CalendarLibrarySource.item(for: meta)
        await set(isOn, for: [item])
        guard isOn, context.isCurrent, let profile = context.profileID, !isInCalendar(item) else { return }
        var imdb = item.imdbId ?? NuvioMeta.canonicalImdbID(from: item.id)
        if imdb == nil { imdb = await CalendarLibrarySource.offlineIMDbID(of: item) }
        let wanted = CalendarSuggestionItem(
            key: item.sourceIdentityKey, kind: .series, type: item.type, tmdbId: item.tmdbId, imdbId: imdb,
            title: meta.name, posterURL: item.posterURL.flatMap(URL.init(string:)), year: item.year
        )
        let found = await CalendarManualFollowStore.resolvingTMDBIDs(for: [wanted], profileContext: context)
        guard context.isCurrent else { return }
        let isAdded = !CalendarManualFollowStore.add(found, profileID: profile).isEmpty
        DownloadManager.shared.show(isAdded
            ? L10n.format("episode_notices_added", fallback: "Added to the calendar: %@", meta.name)
            : L10n.format("episode_notices_not_found", fallback: "The calendar doesn't know %@", meta.name))
    }

    static func set(_ isOn: Bool, for items: [CalendarItem]) async {
        guard let profile = ProfileSettings.activeProfileID else { return }
        var all: [Set<String>] = []
        for item in items { all.append(await ids(of: item)) }
        let changed = all.reduce(into: Set<String>()) { $0.formUnion($1) }
        write(read(profile).filter { $0.isDisjoint(with: changed) } + (isOn ? [] : all), profile)
    }

    /// Those with an episode ahead first, by its day, then the others by name.
    static func all() -> [Series] {
        let calendar = CalendarViewModel.shared, result = calendar.currentResult(from: calendar.state), quiet = read(ProfileSettings.activeProfileID)
        let today = CalendarDay(date: Date())
        var next: [String: CalendarDay] = [:]
        for entry in result?.days.flatMap(\.entries) ?? [] where entry.kind == .series && entry.date >= today {
            let key = "series:\(entry.tmdbId)"
            next[key] = min(next[key] ?? entry.date, entry.date)
        }
        var seen = Set<String>(), all: [Series] = []
        func add(_ item: CalendarItem, _ next: CalendarDay? = nil) {
            guard item.kind == .series, !seen.contains(item.id.lowercased()) else { return }
            let ids = CalendarManualFollowStore.aliases(for: item)
            defer { seen.formUnion(ids) }
            guard seen.isDisjoint(with: ids) else { return }
            all.append(Series(id: item.sourceIdentityKey, item: item, next: next, isOn: !isQuiet(ids, in: quiet)))
        }
        for (key, item) in (result?.manualFollowItems ?? [:]).merging(result?.automaticFollowItems ?? [:], uniquingKeysWith: { first, _ in first }) { add(item, next[key]) }
        for item in outsideResult() { add(item) }
        return all.sorted { one, other in
            switch (one.next, other.next) {
            case let (day?, later?) where day != later: day < later
            case (_?, nil): true
            case (nil, _?): false
            default: one.name.localizedStandardCompare(other.name) == .orderedAscending
            }
        }
    }

    /// What the calendar follows but may not have loaded yet.
    private static func outsideResult() -> [CalendarItem] {
        Array(CalendarManualFollowStore.items().values)
            + (CalendarLibrarySource.cachedContinueWatchingItems().map(\.meta) + WatchedStore.visibleItems().map(\.meta))
            .filter(\.isSeries).map(CalendarLibrarySource.item(for:))
    }

    private static func isInCalendar(_ item: CalendarItem) -> Bool {
        let calendar = CalendarViewModel.shared, same = { CalendarManualFollowStore.sameTitle($0, item) }
        if let result = calendar.currentResult(from: calendar.state), result.automaticFollowItems.values.contains(where: same) { return true }
        return outsideResult().contains(where: same)
    }

    // MARK: For the watch

    /// Without those of the series left out.
    static func wanted(_ entries: [CalendarEntry], in calendar: CalendarResult, profile: String) async -> [CalendarEntry] {
        let quiet = read(profile)
        guard !quiet.isEmpty else { return entries }
        var wanted: [CalendarEntry] = []
        for entry in entries {
            var ids = await ids(of: CalendarItem(id: entry.itemId, kind: .series, tmdbId: entry.isFromAniList ? nil : entry.tmdbId))
            // The calendar found out more about it than the entry says.
            let key = "series:\(entry.tmdbId)"
            if let item = calendar.manualFollowItems[key] ?? calendar.automaticFollowItems[key] { ids.formUnion(CalendarManualFollowStore.aliases(for: item)) }
            if !isQuiet(ids, in: quiet) { wanted.append(entry) }
        }
        return wanted
    }

    private static func isQuiet(_ ids: Set<String>, in quiet: [Set<String>]) -> Bool { quiet.contains { !$0.isDisjoint(with: ids) } }

    /// Of an anime known by AniList's, MyAnimeList's or Kitsu's id also the IMDb one, which all its seasons share.
    private static func ids(of item: CalendarItem) async -> Set<String> {
        let ids = CalendarManualFollowStore.aliases(for: item)
        guard !ids.contains(where: { $0.hasPrefix("tt") }), let imdb = await CalendarLibrarySource.offlineIMDbID(of: item) else { return ids }
        return ids.union([imdb])
    }

    // MARK: Kept: the series left out, each by the ids it is known by

    nonisolated private static let storeKey = "nuvio.tv.phoneRemote.quietSeries."
    /// The list may be open on the television and on a phone at once.
    nonisolated static let changed = Notification.Name("nuvio.tv.phoneRemote.quietSeries.changed")

    static func read(_ profile: String?) -> [Set<String>] {
        guard let profile else { return [] }
        return UserDefaults.standard.data(forKey: storeKey + profile).flatMap { try? JSONDecoder().decode([Set<String>].self, from: $0) } ?? []
    }

    static func write(_ quiet: [Set<String>], _ profile: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(quiet), forKey: storeKey + profile)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// The profile is gone.
    nonisolated static func clear(profileID: String) { UserDefaults.standard.removeObject(forKey: storeKey + profileID) }
}
