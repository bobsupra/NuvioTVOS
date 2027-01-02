import Foundation

/// Live TV for the phone's page: the groups and channels in the order Nuvio's own page has them, out of what that one keeps
/// on the disk. No provider is asked for anything but the channel somebody plays, and nothing stays once the page is left.
@MainActor
final class PhoneLive {
    struct Stock: Sendable {
        var lineup = IPTVPreparedLineup.empty
        var sources: [IPTVSource] = []
        /// What is on now and what comes in the next hours, by the channel.
        var guide: [String: [IPTVProgramme]] = [:]
        var channels: [IPTVBaseChannel] = [], groups: [String] = []
        var favorites: [IPTVBaseChannel] = [], recent: [IPTVBaseChannel] = []
        var hasSource = false

        func programmes(of channel: IPTVBaseChannel) -> [IPTVProgramme] {
            channel.guideLookupKeys().lazy.compactMap { guide[$0] }.first { !$0.isEmpty } ?? []
        }
    }

    struct Address: Sendable {
        let url: URL
        let headers: [String: String]
    }

    static let all = "all", favorites = "favorites", recent = "recent"
    /// So many in one message: it holds at most 64 KB.
    static let part = 80

    let profile: String
    private var stock: Stock?
    private var reading: Task<Void, Never>?
    private var shown: (group: String, query: String, list: [IPTVBaseChannel]) = ("", "", [])

    init(profile: String) { self.profile = profile }

    func leave() { reading?.cancel() }

    // MARK: The page

    func tell(_ say: @escaping PhoneMenu.Say) {
        reading?.cancel()
        let profile = profile, words = (live: L10n.string("iptv_live_badge", fallback: "Live"), other: L10n.string("iptv_category_misc", fallback: "Other"))
        reading = Task {
            let read = await Task.detached(priority: .userInitiated) { Self.read(profile, live: words.live, other: words.other, now: .now) }.value
            guard !Task.isCancelled else { return }
            stock = read
            shown = ("", "", [])
            say("tv", head(read))
        }
    }

    private func head(_ stock: Stock) -> [String: Any] {
        let sign = { (name: String) in PhoneStreams.shared.symbol(name) }
        var told: [String: Any] = ["t": TVTab.liveTV.title, "f": L10n.string("iptv_search_placeholder", fallback: "Search for channel or program")]
        guard !stock.channels.isEmpty else {
            let isMissing = stock.hasSource
            told["no"] = [
                sign("tv"),
                isMissing ? L10n.string("iptv_no_channels", fallback: "No channels available") : L10n.string("iptv_no_source_configured", fallback: "No IPTV source configured"),
                isMissing ? "Open Live TV on the Apple TV once, so that it loads them." : "Add one in Live TV on the Apple TV.",
            ]
            return told
        }
        var groups: [[Any]] = [[Self.all, L10n.string("iptv_all_channels", fallback: "All channels"), stock.channels.count, sign("tv")]]
        if !stock.favorites.isEmpty { groups.append([Self.favorites, L10n.string("iptv_nav_favorites", fallback: "Favorites"), stock.favorites.count, sign("heart")]) }
        if !stock.recent.isEmpty { groups.append([Self.recent, L10n.string("iptv_nav_recent", fallback: "Recently watched"), stock.recent.count, sign("clock")]) }
        let counts = Dictionary(grouping: stock.channels, by: \.group).mapValues(\.count)
        // No more than one message holds.
        groups += stock.groups.prefix(500).compactMap { name in counts[name].map { [PhonePlayer.mark(name), String(name.prefix(60)), $0] } }
        told["g"] = groups
        told["none"] = L10n.string("iptv_no_matches", fallback: "No matching channels.")
        return told
    }

    /// A part of the channels of a group, or of those that were searched for.
    func channels(_ group: String, _ query: String, from: Int, say: PhoneMenu.Say) {
        guard let stock else { return }
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if shown.group != group || shown.query != words || from == 0 { shown = (group, words, Self.list(group, words, in: stock, now: .now)) }
        let start = min(max(from, 0), shown.list.count), now = Date.now, favorites = Set(stock.favorites.map(\.id))
        say("tvs", [
            "g": group, "q": query, "from": start, "of": shown.list.count,
            "l": shown.list.dropFirst(start).prefix(Self.part).map { channel in
                var line: [String: Any] = ["i": PhonePlayer.mark(channel.id), "n": String(channel.name.prefix(80)), "b": String(channel.logoText.prefix(4))]
                if channel.logoURL == nil { line["c"] = IPTVBaseChannel.brandColors[channel.brandColorIndex % IPTVBaseChannel.brandColors.count].phoneHex }
                if let logo = channel.logoURL { line["p"] = PhoneStreams.shared.logo(logo) }
                if favorites.contains(channel.id) { line["fav"] = true }
                if !channel.backups.isEmpty { line["more"] = channel.backups.count }
                if channel.streamURL == nil { line["off"] = true }
                let programmes = stock.programmes(of: channel).filter { $0.end > now }.prefix(3)
                if !programmes.isEmpty { line["g"] = programmes.map { [Int($0.start.timeIntervalSince1970), Int($0.end.timeIntervalSince1970), String($0.title.prefix(70))] as [Any] } }
                return line
            },
        ] as [String: Any])
    }

    /// As Nuvio's page filters them.
    nonisolated static func list(_ group: String, _ query: String, in stock: Stock, now: Date) -> [IPTVBaseChannel] {
        let all = switch group {
        case Self.favorites: stock.favorites
        case Self.recent: stock.recent
        case Self.all: stock.channels
        default: stock.channels.filter { PhonePlayer.mark($0.group) == group }
        }
        guard !query.isEmpty else { return all }
        return all.filter {
            IPTVChannelFilter.matches(
                name: $0.name, group: $0.group, query: query, selectedGroup: nil,
                currentProgrammeTitle: IPTVChannelGuideLookup.currentProgramme(in: stock.programmes(of: $0), at: now)?.title)
        }
    }

    // MARK: What there is to play

    func channel(_ mark: String) -> IPTVBaseChannel? { stock?.lineup.baseChannels.first { PhonePlayer.mark($0.id) == mark } }

    /// The one before or after it in the list it was picked from.
    func channel(beside channel: IPTVBaseChannel, by step: Int) -> IPTVBaseChannel? {
        guard let stock else { return nil }
        let list = (shown.list.contains { $0.id == channel.id } ? shown.list : stock.channels).filter { $0.streamURL != nil }
        guard list.count > 1, let place = list.firstIndex(where: { $0.id == channel.id }) else { return nil }
        return list[(place + step + list.count) % list.count]
    }

    func programmes(of channel: IPTVBaseChannel) -> [IPTVProgramme] { stock?.programmes(of: channel) ?? [] }

    func watched(_ channel: IPTVBaseChannel) {
        guard let key = stock?.lineup.favoriteKeys[channel.id] else { return }
        IPTVRecentChannelStore(defaults: ProfileSettings.store(for: profile)).save(key)
    }

    func favor(_ mark: String, _ isOn: Bool) {
        guard let channel = channel(mark), let key = stock?.lineup.favoriteKeys[channel.id] else { return }
        let store = IPTVFavoritesStore(defaults: ProfileSettings.store(for: profile))
        var all = store.load()
        guard all.contains(key) != isOn else { return }
        if isOn { all.insert(key) } else { all.remove(key) }
        store.save(all)
        if isOn { store.saveOrder(store.loadOrder() + [key]) }
        if isOn { stock?.favorites.append(channel) } else { stock?.favorites.removeAll { $0.id == channel.id } }
        // Its page may be open on the television.
        NotificationCenter.default.post(name: IPTVHomeLiveSnapshotStore.favoritesNotification, object: profile)
    }

    /// - Parameter backup: 0 for the channel itself, then its other sources.
    func address(of channel: IPTVBaseChannel, backup: Int) async throws -> Address? {
        let other = channel.backups.indices.contains(backup - 1) ? channel.backups[backup - 1] : nil
        guard backup == 0 || other != nil, let url = other.map(\.streamURL) ?? channel.streamURL,
              let source = stock?.sources.first(where: { $0.id == other?.sourceID ?? channel.sourceID }) else { return nil }
        return try await Self.address(url, id: other?.rawChannelID ?? channel.rawChannelID, of: source, profile: profile)
    }

    private nonisolated static func address(_ url: URL, id: String, of source: IPTVSource, profile: String) async throws -> Address? {
        var found = url, headers: [String: String] = [:]
        let scheme = url.scheme?.lowercased()
        if scheme == "stalker" || scheme == IPTVAddonProtocol.channelURLScheme {
            // These give the address of the channel only when it is asked for.
            guard let portal = URL(string: source.playlistURL), let kept = IPTVLineupDiskCache.shared.loadLineup(profileID: profile, source: source)?.snapshot else { return nil }
            if scheme == "stalker" {
                guard let mac = source.mac, let channel = kept.stalkerChannels.first(where: { $0.id == id }) else { return nil }
                let playback = try await IPTVStalkerClient(portal: portal, mac: mac, customUserAgent: source.customUserAgent).resolve(channel)
                (found, headers) = (playback.url, playback.headers)
            } else {
                guard let catalog = source.addonCatalogID, let type = source.addonCatalogType, let channel = kept.addonChannels.first(where: { $0.id == id }) else { return nil }
                let client = try IPTVAddonClient(
                    manifestURL: portal, catalogID: catalog, catalogType: type, sourceID: source.id.uuidString, sourceName: source.name,
                    initialHasGuide: kept.addonHasGuide, initialSupportsLimit: kept.addonSupportsLimit)
                let playback = try await client.resolve(channel)
                (found, headers) = (playback.url, playback.headers)
            }
        }
        if let agent = source.customUserAgent?.trimmingCharacters(in: .whitespacesAndNewlines), !agent.isEmpty, !headers.keys.contains(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) {
            headers["User-Agent"] = agent
        }
        return Address(url: source.transportPreference.resolvedStreamURL(from: found), headers: headers)
    }

    // MARK: What the disk holds

    nonisolated static func read(_ profile: String, live: String, other: String, now: Date) -> Stock {
        var stock = Stock()
        let settings = ProfileSettings.store(for: profile)
        stock.sources = ((try? IPTVSourceStore().load(profileID: profile)) ?? []).filter(\.isEnabled)
        stock.hasSource = !stock.sources.isEmpty
        let preferences = IPTVChannelPreferencesStore.load(defaults: settings, profileID: profile)
        stock.lineup = IPTVPreparedLineup.build(
            sources: stock.sources.compactMap { source in
                guard let kept = IPTVLineupDiskCache.shared.loadLineup(profileID: profile, source: source)?.snapshot else { return nil }
                return IPTVPreparedSourceInput(source: source, channels: kept.channels, stalkerChannels: kept.stalkerChannels, addonChannels: kept.addonChannels)
            },
            liveBadge: live, miscCategory: other,
            groupDuplicates: settings.object(forKey: "iptv.groupDuplicateChannels") as? Bool ?? true, channelPreferences: preferences)
        // A guide may hold the whole week of thousands of channels.
        let end = now.addingTimeInterval(8 * 3600)
        for source in stock.sources {
            for programme in IPTVLineupDiskCache.shared.loadGuide(profileID: profile, source: source, now: now) ?? [] where programme.end > now && programme.start < end {
                stock.guide[programme.channelID, default: []].append(programme)
            }
        }
        stock.guide = stock.guide.mapValues { $0.sorted { $0.start < $1.start } }
        arrange(&stock, preferences, settings)
        return stock
    }

    private nonisolated static func arrange(_ stock: inout Stock, _ preferences: IPTVChannelPreferences, _ settings: UserDefaults) {
        let lineup = stock.lineup
        let scope = stock.sources.count == 1 ? stock.sources[0].id : UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let groups = IPTVCategoryPreferencesStore.load(defaults: settings, sourceID: scope)
        stock.groups = IPTVCategoryPreferencesStore.orderedGroups(lineup.baseCategoryGroups, preferences: groups)
        stock.channels = IPTVChannelPreferencesStore.sortedChannels(
            lineup.baseChannels.filter { !preferences.hiddenChannelKeys.contains($0.id) && !groups.hiddenGroupIDs.contains($0.group) }, order: preferences.sortOrder)
        // Those two show hidden ones too.
        let byKey = Dictionary(lineup.baseChannels.compactMap { channel in lineup.favoriteKeys[channel.id].map { ($0, channel) } }) { first, _ in first }
        let store = IPTVFavoritesStore(defaults: settings)
        stock.favorites = store.reconciledOrder(store.loadOrder(), playlistOrder: lineup.orderedFavoriteKeys, favorites: store.load()).compactMap { byKey[$0] }
        stock.recent = IPTVRecentChannelStore(defaults: settings).loadAll().compactMap { byKey[$0] }.filter { $0.streamURL != nil }
    }
}
