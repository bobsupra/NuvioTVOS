import Foundation

/// The series somebody chose in their hold menu. Without a choice the phones hear of every one in the
/// calendar: what is being watched, what was watched, and what was added there by hand.
@MainActor
enum EpisodeNoticeChoices {
    struct Choices: Codable, Equatable {
        /// Left out: the ids each of them is known by.
        var quiet: [Set<String>] = []
        /// In the calendar only because the menu put them there, by the calendar's key. They leave it again with the menu.
        var added: Set<String> = []
    }

    /// The menu has it only while a phone wants to hear of new episodes.
    static func isOffered(for meta: NuvioMeta) -> Bool { meta.isSeries && PhoneNotices.shared.wants(.episodes) }

    static func isOn(for meta: NuvioMeta) -> Bool {
        let item = CalendarLibrarySource.item(for: meta), ids = CalendarManualFollowStore.aliases(for: item)
        return !read(ProfileSettings.activeProfileID).quiet.contains { !$0.isDisjoint(with: ids) } && isInCalendar(item)
    }

    static func set(_ isOn: Bool, for meta: NuvioMeta) async {
        let context = CalendarManualFollowStore.captureProfileContext()
        guard let profile = context.profileID else { return }
        var item = CalendarLibrarySource.item(for: meta)
        let ids = await ids(of: item)
        guard context.isCurrent else { return }
        var choices = read(profile)
        choices.quiet.removeAll { !$0.isDisjoint(with: ids) }
        guard isOn else {
            choices.quiet.append(ids)
            let own = CalendarManualFollowStore.items(profileID: profile).filter { choices.added.contains($0.key) && CalendarManualFollowStore.sameTitle($0.value, item) }
            choices.added.subtract(own.keys)
            write(choices, profile)
            CalendarManualFollowStore.remove(Set(own.keys), profileID: profile)
            return
        }
        write(choices, profile)
        guard !isInCalendar(item) else { return }
        item.imdbId = item.imdbId ?? ids.first { $0.hasPrefix("tt") }
        let wanted = CalendarSuggestionItem(
            key: item.sourceIdentityKey, kind: .series, type: item.type, tmdbId: item.tmdbId, imdbId: item.imdbId,
            title: meta.name, posterURL: item.posterURL.flatMap(URL.init(string:)), year: item.year
        )
        let found = await CalendarManualFollowStore.resolvingTMDBIDs(for: [wanted], profileContext: context)
        let added = CalendarManualFollowStore.add(found, profileID: profile)
        guard context.isCurrent else { return }
        guard !added.isEmpty else {
            return DownloadManager.shared.show(L10n.format("episode_notices_not_found", fallback: "The calendar doesn't know %@", meta.name))
        }
        choices = read(profile)
        choices.added.formUnion(added.keys)
        write(choices, profile)
        DownloadManager.shared.show(L10n.format("episode_notices_added", fallback: "Added to the calendar: %@", meta.name))
    }

    private static func isInCalendar(_ item: CalendarItem) -> Bool {
        let calendar = CalendarViewModel.shared, same = { CalendarManualFollowStore.sameTitle($0, item) }
        if CalendarManualFollowStore.items().values.contains(where: same) { return true }
        if let result = calendar.currentResult(from: calendar.state), result.automaticFollowItems.values.contains(where: same) { return true }
        // What the calendar hasn't loaded yet.
        return CalendarLibrarySource.cachedContinueWatchingItems().contains { $0.meta.isSeries && same(CalendarLibrarySource.item(for: $0.meta)) }
            || WatchedStore.visibleItems().contains { $0.meta.isSeries && same(CalendarLibrarySource.item(for: $0.meta)) }
    }

    // MARK: For the watch

    /// Without those of the series left out.
    static func wanted(_ entries: [CalendarEntry], in calendar: CalendarResult, profile: String) async -> [CalendarEntry] {
        let quiet = read(profile).quiet
        guard !quiet.isEmpty else { return entries }
        var wanted: [CalendarEntry] = []
        for entry in entries {
            var ids = await ids(of: CalendarItem(id: entry.itemId, kind: .series, tmdbId: entry.isFromAniList ? nil : entry.tmdbId))
            // The calendar found out more about it than the entry says.
            let key = "series:\(entry.tmdbId)"
            if let item = calendar.manualFollowItems[key] ?? calendar.automaticFollowItems[key] { ids.formUnion(CalendarManualFollowStore.aliases(for: item)) }
            if quiet.allSatisfy({ $0.isDisjoint(with: ids) }) { wanted.append(entry) }
        }
        return wanted
    }

    /// Of an anime known by AniList's, MyAnimeList's or Kitsu's id also the IMDb one, which all its seasons share.
    private static func ids(of item: CalendarItem) async -> Set<String> {
        let ids = CalendarManualFollowStore.aliases(for: item)
        guard !ids.contains(where: { $0.hasPrefix("tt") }), let imdb = await CalendarLibrarySource.offlineIMDbID(of: item) else { return ids }
        return ids.union([imdb])
    }

    // MARK: Kept

    nonisolated private static let storeKey = "nuvio.tv.phoneRemote.episodeChoices."

    static func read(_ profile: String?) -> Choices {
        guard let profile else { return Choices() }
        return UserDefaults.standard.data(forKey: storeKey + profile).flatMap { try? JSONDecoder().decode(Choices.self, from: $0) } ?? Choices()
    }

    static func write(_ choices: Choices, _ profile: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(choices), forKey: storeKey + profile)
    }

    /// The profile is gone.
    nonisolated static func clear(profileID: String) { UserDefaults.standard.removeObject(forKey: storeKey + profileID) }
}
