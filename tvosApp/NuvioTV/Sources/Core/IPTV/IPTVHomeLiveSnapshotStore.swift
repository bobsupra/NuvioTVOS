import Foundation

struct IPTVHomeLiveChannelItem: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let sourceID: UUID
    let sourceName: String
    let rawChannelID: String
    let name: String
    let logoURL: String?
    let group: String
    let streamURL: String?
    let currentProgrammeTitle: String?
    let programmeProgress: Double?
    let isFavorite: Bool
    /// Nil in snapshots stored before this field existed.
    let guideKeys: [String]?
}

/// Lightweight per-profile snapshot of favorite and recently watched Live TV
/// channels so the optional "Live TV" Home row appears immediately on launch
/// without loading full playlists on the Home screen.
final class IPTVHomeLiveSnapshotStore: @unchecked Sendable {
    static let shared = IPTVHomeLiveSnapshotStore()
    static let changedNotification = Notification.Name("IPTVHomeLiveSnapshotDidChange")
    /// The page may be open already.
    static let pendingNotification = Notification.Name("IPTVHomeLiveChannelIsWanted")
    /// Changed by the phone, for the profile that is the object.
    static let favoritesNotification = Notification.Name("IPTVFavoritesChangedElsewhere")
    static let maxItems = 24
    static let homeMetaIDPrefix = "iptv_home:"

    private static let storageKey = "iptv.homeLiveSnapshot.v1"
    private let lock = NSLock()
    private var _pendingAutoTuneChannelID: String?

    private init() {}

    func setPendingAutoTuneChannelID(_ channelID: String?) {
        lock.withLock {
            _pendingAutoTuneChannelID = channelID
        }
        if channelID != nil { NotificationCenter.default.post(name: Self.pendingNotification, object: nil) }
    }

    func consumePendingAutoTuneChannelID() -> String? {
        lock.withLock {
            let value = _pendingAutoTuneChannelID
            _pendingAutoTuneChannelID = nil
            return value
        }
    }

    func update(profileID: String, items: [IPTVHomeLiveChannelItem]) {
        guard !profileID.isEmpty else { return }
        let capped = Array(items.prefix(Self.maxItems))
        let defaults = ProfileSettings.store(for: profileID)
        let existing = loadStoredItems(defaults: defaults)
        if existing == capped { return }
        if capped.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
        } else if let data = try? JSONEncoder().encode(capped) {
            defaults.set(data, forKey: Self.storageKey)
        }
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    func items(for profileID: String) -> [IPTVHomeLiveChannelItem] {
        guard !profileID.isEmpty else { return [] }
        let defaults = ProfileSettings.store(for: profileID)
        let stored = loadStoredItems(defaults: defaults)
        if !stored.isEmpty {
            return stored
        }
        return fallbackHydrateFromDiskCache(profileID: profileID, defaults: defaults)
    }

    func item(for profileID: String, channelID: String) -> IPTVHomeLiveChannelItem? {
        items(for: profileID).first(where: { $0.id == channelID })
    }

    func homeSection(for profileID: String) -> TVHomeSection? {
        let items = self.items(for: profileID)
        guard !items.isEmpty else { return nil }
        let metas: [NuvioMeta] = items.map { item in
            let subtitle: String?
            if let prog = item.currentProgrammeTitle, !prog.isEmpty {
                if let progress = item.programmeProgress, progress > 0, progress <= 1 {
                    let pct = Int((progress * 100).rounded())
                    subtitle = "\(prog) · \(pct)%"
                } else {
                    subtitle = prog
                }
            } else {
                subtitle = item.group.isEmpty ? L10n.string("iptv_live_badge", fallback: "Live") : item.group
            }
            return NuvioMeta(
                id: "\(Self.homeMetaIDPrefix)\(item.id)",
                name: item.name,
                description: subtitle,
                posterUrl: item.logoURL,
                backgroundUrl: nil,
                logoUrl: item.logoURL,
                imdbId: nil,
                tmdbId: nil,
                type: "channel",
                year: nil,
                genres: item.group.isEmpty ? nil : [item.group],
                rating: nil,
                releaseInfo: subtitle,
                runtime: nil,
                cast: nil,
                director: nil,
                writer: nil,
                certification: nil,
                country: item.sourceName.isEmpty ? nil : item.sourceName,
                released: nil,
                posterShape: "landscape",
                landscapePosterUrl: item.logoURL
            )
        }
        return TVHomeSection(
            id: TVHomeSection.iptvLiveHomeId,
            title: L10n.string("iptv_home_row_title", fallback: "Live TV"),
            items: metas,
            posterShape: "landscape"
        )
    }

    func removeProfile(_ profileID: String, defaults: UserDefaults? = nil) {
        guard !profileID.isEmpty else { return }
        let store = defaults ?? ProfileSettings.store(for: profileID)
        store.removeObject(forKey: Self.storageKey)
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    private func loadStoredItems(defaults: UserDefaults) -> [IPTVHomeLiveChannelItem] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([IPTVHomeLiveChannelItem].self, from: data) else {
            return []
        }
        return decoded
    }

    private func fallbackHydrateFromDiskCache(
        profileID: String,
        defaults: UserDefaults
    ) -> [IPTVHomeLiveChannelItem] {
        guard let sources = try? IPTVSourceStore().load(profileID: profileID) else { return [] }
        let enabled = sources.filter(\.isEnabled)
        guard !enabled.isEmpty else { return [] }

        var inputs: [IPTVPreparedSourceInput] = []
        var guideByChannel: [String: [IPTVProgramme]] = [:]
        let now = Date()

        for source in enabled {
            guard let loaded = IPTVLineupDiskCache.shared.loadLineup(profileID: profileID, source: source, now: now) else {
                continue
            }
            inputs.append(IPTVPreparedSourceInput(
                source: source,
                channels: loaded.snapshot.channels,
                stalkerChannels: loaded.snapshot.stalkerChannels,
                addonChannels: loaded.snapshot.addonChannels
            ))
            if let cachedGuide = IPTVLineupDiskCache.shared.loadGuide(profileID: profileID, source: source, now: now) {
                for prog in cachedGuide {
                    guideByChannel[prog.channelID, default: []].append(prog)
                }
            }
        }
        guard !inputs.isEmpty else { return [] }

        let channelPrefs = IPTVChannelPreferencesStore.load(defaults: defaults, profileID: profileID)
        let lineup = IPTVPreparedLineup.build(
            sources: inputs,
            liveBadge: "Live",
            miscCategory: "Other",
            groupDuplicates: true,
            channelPreferences: channelPrefs
        )
        let favorites = IPTVFavoritesStore(defaults: defaults).load()
        let recents = IPTVRecentChannelStore(defaults: defaults).loadAll()

        return Self.buildSnapshotItems(
            lineup: lineup,
            favorites: favorites,
            recentKeys: recents,
            guideByChannel: guideByChannel,
            now: now
        )
    }

    static func buildSnapshotItems(
        lineup: IPTVPreparedLineup,
        favorites: Set<String>,
        recentKeys: [String],
        guideByChannel: [String: [IPTVProgramme]],
        now: Date = Date()
    ) -> [IPTVHomeLiveChannelItem] {
        var result: [IPTVHomeLiveChannelItem] = []
        var seen = Set<String>()

        func makeItem(_ channel: IPTVBaseChannel, isFavorite: Bool) -> IPTVHomeLiveChannelItem {
            let programmes = channel.guideLookupKeys().lazy.compactMap { guideByChannel[$0] }.first(where: { !$0.isEmpty }) ?? []
            let current = programmes.isEmpty ? nil : IPTVChannelGuideLookup.currentProgramme(in: programmes, at: now)
            let progress: Double?
            if let current {
                let total = current.end.timeIntervalSince(current.start)
                progress = total > 0 ? min(max(now.timeIntervalSince(current.start) / total, 0), 1) : nil
            } else {
                progress = nil
            }
            // Home only reads this channel's own source guide, so backup keys of other sources never match.
            let sourcePrefix = IPTVPreparedLineup.guidePrefix(for: channel.sourceID)
            return IPTVHomeLiveChannelItem(
                id: channel.id,
                sourceID: channel.sourceID,
                sourceName: channel.sourceName,
                rawChannelID: channel.rawChannelID,
                name: channel.name,
                logoURL: channel.logoURL?.absoluteString,
                group: channel.group,
                streamURL: channel.streamURL?.absoluteString,
                currentProgrammeTitle: current?.title,
                programmeProgress: progress,
                isFavorite: isFavorite,
                guideKeys: channel.guideLookupKeys().filter { $0.hasPrefix(sourcePrefix) }
            )
        }

        // 1. Favorites
        for channel in lineup.baseChannels {
            guard result.count < Self.maxItems else { break }
            let favKey = lineup.favoriteKeys[channel.id] ?? channel.id
            if favorites.contains(favKey) && seen.insert(channel.id).inserted {
                result.append(makeItem(channel, isFavorite: true))
            }
        }

        // 2. Recently watched
        let channelsByFavKey: [String: IPTVBaseChannel] = Dictionary(
            lineup.baseChannels.compactMap { ch in
                lineup.favoriteKeys[ch.id].map { ($0, ch) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        for key in recentKeys {
            guard result.count < Self.maxItems else { break }
            if let ch = channelsByFavKey[key], seen.insert(ch.id).inserted {
                result.append(makeItem(ch, isFavorite: favorites.contains(key)))
            }
        }

        // 3. Fallback top channels if no favorites or recents exist yet
        if result.isEmpty {
            for channel in lineup.baseChannels.prefix(Self.maxItems) {
                if seen.insert(channel.id).inserted {
                    result.append(makeItem(channel, isFavorite: false))
                }
            }
        }

        return result
    }

    /// The item's own programmes out of its source's cached guide, which holds
    /// every channel of that source: the player expects a single channel.
    static func programmes(for item: IPTVHomeLiveChannelItem, in guide: [IPTVProgramme]) -> [IPTVProgramme] {
        for key in item.guideKeys ?? [] {
            let matching = guide.filter { $0.channelID == key }
            if !matching.isEmpty {
                return matching
            }
        }
        return []
    }
}
