import Foundation

enum IPTVChannelFilter {
    private static let sportsEventTokens: Set<String> = [
        "nfl", "mlb", "nhl", "nba", "wnba", "nascar", "ufc", "pga", "lpga",
        "fifa", "uefa", "f1", "formula1",
        "wimbledon", "olympics", "olympic", "ncaa",
        "mls", "xfl", "boxing", "mma", "hockey", "pwhl", "tennis", "golf", "rugby", "cricket",
        "darts", "pdc"
    ]
    private static let excludedSportsListingTokens: Set<String> = [
        "studio", "news", "highlights", "highlight", "recap", "replay", "rerun",
        "classic", "review", "analysis", "preview", "talk", "documentary", "network"
    ]

    /// Classifies scheduled programme titles only; this does not independently verify a live feed.
    static func isSportsEventTitle(_ title: String) -> Bool {
        let tokens = title.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !tokens.isEmpty,
              excludedSportsListingTokens.isDisjoint(with: tokens) else { return false }

        let titleWords = tokens.joined(separator: " ")
        let studioTitles = ["nfl live", "mlb tonight", "nascar race hub"]
        guard !studioTitles.contains(where: { titleWords.contains($0) }) else { return false }

        if !sportsEventTokens.isDisjoint(with: tokens) { return true }

        if titleWords.contains("premier league") || titleWords.contains("champions league")
            || titleWords.contains("formula 1") {
            return true
        }

        // Generic team matchups are recognizable when a known team name is paired with a matchup marker.
        let matchupMarkers: Set<String> = ["vs", "v", "at"]
        let hasKnownTeam = !Set(["seahawks", "mariners", "kraken", "sounders"]).isDisjoint(with: tokens)
            || titleWords.contains("seattle storm")
        return hasKnownTeam
            && !matchupMarkers.isDisjoint(with: tokens)
    }

    static func matches(name: String, group: String?, query: String, selectedGroup: String?, currentProgrammeTitle: String? = nil) -> Bool {
        if let selectedGroup, group != selectedGroup { return false }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || name.localizedStandardContains(term) || (currentProgrammeTitle?.localizedStandardContains(term) ?? false)
    }

    static func groups(in channels: [IPTVChannel]) -> [String] {
        Set(channels.compactMap(\.group)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

struct IPTVCategoryPreferences: Codable {
    var order: [String] = []
    var hiddenGroupIDs: Set<String> = []
    var customNames: [String: String] = [:]

    static let empty = IPTVCategoryPreferences()
}

enum IPTVCategoryScope: String, CaseIterable, Sendable {
    case live
    case vodMovies
    case vodSeries
}

/// Category labels and visibility are local settings, namespaced by the
/// profile's defaults store and the source's stable UUID.
enum IPTVCategoryPreferencesStore {
    private static let keyPrefix = "iptv.categoryPreferences.v1."

    static func load(
        defaults: UserDefaults,
        sourceID: UUID,
        scope: IPTVCategoryScope = .live
    ) -> IPTVCategoryPreferences {
        guard let data = defaults.data(forKey: key(for: sourceID, scope: scope)),
              let preferences = try? JSONDecoder().decode(IPTVCategoryPreferences.self, from: data) else {
            return .empty
        }
        return preferences
    }

    static func orderedGroups(
        _ groupIDs: [String],
        preferences: IPTVCategoryPreferences,
        includingHidden: Bool = false
    ) -> [String] {
        let available = Set(groupIDs.filter { $0 != "Alle" })
        var ordered: [String] = []
        ordered.reserveCapacity(available.count)
        var seen = Set<String>()
        seen.reserveCapacity(available.count)
        for groupID in preferences.order where available.contains(groupID) && seen.insert(groupID).inserted {
            ordered.append(groupID)
        }
        var remaining: [String] = []
        for groupID in groupIDs where groupID != "Alle" && seen.insert(groupID).inserted {
            remaining.append(groupID)
        }
        remaining.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        ordered.append(contentsOf: remaining)
        return includingHidden ? ordered : ordered.filter { !preferences.hiddenGroupIDs.contains($0) }
    }

    static func move(
        groupID: String,
        by offset: Int,
        among groupIDs: [String],
        visibleGroupIDs: [String]? = nil,
        defaults: UserDefaults,
        sourceID: UUID,
        scope: IPTVCategoryScope = .live
    ) {
        var preferences = load(defaults: defaults, sourceID: sourceID, scope: scope)
        let available = Set(groupIDs.filter { $0 != "Alle" })
        var ordered: [String] = []
        var seen = Set<String>()
        for existingID in preferences.order where seen.insert(existingID).inserted {
            ordered.append(existingID)
        }
        for group in orderedGroups(groupIDs, preferences: preferences, includingHidden: true) where seen.insert(group).inserted {
            ordered.append(group)
        }

        let displayed = Set(visibleGroupIDs ?? groupIDs)
        let movementOrder = ordered.filter { available.contains($0) && displayed.contains($0) }
        guard let index = movementOrder.firstIndex(of: groupID) else { return }
        let destination = index + offset
        guard movementOrder.indices.contains(destination),
              let sourceIndex = ordered.firstIndex(of: groupID),
              let destinationIndex = ordered.firstIndex(of: movementOrder[destination]) else { return }
        ordered.swapAt(sourceIndex, destinationIndex)
        preferences.order = ordered
        save(preferences, defaults: defaults, sourceID: sourceID, scope: scope)
    }

    static func setHidden(
        _ hidden: Bool,
        for groupID: String,
        defaults: UserDefaults,
        sourceID: UUID,
        scope: IPTVCategoryScope = .live
    ) {
        var preferences = load(defaults: defaults, sourceID: sourceID, scope: scope)
        if hidden {
            preferences.hiddenGroupIDs.insert(groupID)
        } else {
            preferences.hiddenGroupIDs.remove(groupID)
        }
        save(preferences, defaults: defaults, sourceID: sourceID, scope: scope)
    }

    @discardableResult
    static func rename(
        _ name: String,
        for groupID: String,
        defaults: UserDefaults,
        sourceID: UUID,
        scope: IPTVCategoryScope = .live
    ) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        var preferences = load(defaults: defaults, sourceID: sourceID, scope: scope)
        if name == groupID {
            preferences.customNames.removeValue(forKey: groupID)
        } else {
            preferences.customNames[groupID] = name
        }
        save(preferences, defaults: defaults, sourceID: sourceID, scope: scope)
        return true
    }

    static func setAllHidden(
        _ hidden: Bool,
        groupIDs: [String],
        defaults: UserDefaults,
        sourceID: UUID,
        scope: IPTVCategoryScope = .live
    ) {
        var preferences = load(defaults: defaults, sourceID: sourceID, scope: scope)
        if hidden {
            for groupID in groupIDs where groupID != "Alle" {
                preferences.hiddenGroupIDs.insert(groupID)
            }
        } else {
            preferences.hiddenGroupIDs.removeAll()
        }
        save(preferences, defaults: defaults, sourceID: sourceID, scope: scope)
    }

    static func remove(sourceID: UUID, defaults: UserDefaults) {
        for scope in IPTVCategoryScope.allCases {
            defaults.removeObject(forKey: key(for: sourceID, scope: scope))
        }
    }

    static func removeAll(defaults: UserDefaults) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(keyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    private static func save(
        _ preferences: IPTVCategoryPreferences,
        defaults: UserDefaults,
        sourceID: UUID,
        scope: IPTVCategoryScope
    ) {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: key(for: sourceID, scope: scope))
    }

    private static func key(for sourceID: UUID, scope: IPTVCategoryScope) -> String {
        switch scope {
        case .live:
            return keyPrefix + sourceID.uuidString
        case .vodMovies:
            return keyPrefix + "vod.movie." + sourceID.uuidString
        case .vodSeries:
            return keyPrefix + "vod.series." + sourceID.uuidString
        }
    }
}

/// Fast schedule lookup helpers for programmes sorted ascending by `start`.
enum IPTVChannelGuideLookup {
    static func currentProgramme(in programmes: [IPTVProgramme], at now: Date) -> IPTVProgramme? {
        guard !programmes.isEmpty else { return nil }
        let upperBound = firstIndexAfter(now, in: programmes)
        guard upperBound > 0 else { return nil }
        for programme in programmes[..<upperBound] where programme.end > now {
            return programme
        }
        return nil
    }

    static func upcomingProgrammes(
        in programmes: [IPTVProgramme],
        at now: Date,
        limit: Int = 2
    ) -> ArraySlice<IPTVProgramme> {
        guard !programmes.isEmpty, limit > 0 else { return [] }
        let lowerBound = firstIndexAtOrAfter(now, in: programmes)
        guard lowerBound < programmes.count else { return [] }
        let upperBound = min(programmes.count, lowerBound + limit)
        return programmes[lowerBound..<upperBound]
    }

    private static func firstIndexAfter(_ date: Date, in programmes: [IPTVProgramme]) -> Int {
        var low = 0
        var high = programmes.count
        while low < high {
            let mid = low + (high - low) / 2
            if programmes[mid].start <= date {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    private static func firstIndexAtOrAfter(_ date: Date, in programmes: [IPTVProgramme]) -> Int {
        var low = 0
        var high = programmes.count
        while low < high {
            let mid = low + (high - low) / 2
            if programmes[mid].start < date {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}

enum IPTVInlinePreviewBackend: Equatable {
    case avPlayer
    case aether
}

enum IPTVInlinePreviewPolicy {
    /// Uses AetherEngine consistently for all live IPTV inline previews (HLS, MPEG-TS, Xtream,
    /// Stalker, and M3U) so previews share the same single-connection discipline and redirected
    /// HLS playlist renewal as fullscreen playback instead of trapping H.264 HLS on bare AVPlayer.
    static func backend(
        for url: URL,
        sourceKind: IPTVSource.Kind?,
        xtreamOutput: IPTVXtreamOutput?
    ) -> IPTVInlinePreviewBackend {
        _ = url
        _ = sourceKind
        _ = xtreamOutput
        return .aether
    }
}

enum IPTVSelectedSourceStore {
    private static let key = "iptv_selected_source_id"

    static func load(defaults: UserDefaults) -> UUID? {
        guard let raw = defaults.string(forKey: key) else { return nil }
        return UUID(uuidString: raw)
    }

    static func save(_ sourceID: UUID?, defaults: UserDefaults) {
        if let sourceID {
            defaults.set(sourceID.uuidString, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
