import Foundation

enum IPTVSportsLeague: String, CaseIterable, Identifiable, Codable, Sendable {
    case all
    case nfl
    case nba
    case nhl
    case mlb
    case mls
    case premierLeague
    case championsLeague
    case laLiga
    case serieA
    case bundesliga
    case ufc
    case f1

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .all: return L10n.string("action_all", fallback: "All Leagues")
        case .nfl: return "NFL"
        case .nba: return "NBA"
        case .nhl: return "NHL"
        case .mlb: return "MLB"
        case .mls: return "MLS"
        case .premierLeague: return "Premier League"
        case .championsLeague: return "UCL"
        case .laLiga: return "LaLiga"
        case .serieA: return "Serie A"
        case .bundesliga: return "Bundesliga"
        case .ufc: return "UFC"
        case .f1: return "F1"
        }
    }

    var espnPath: String? {
        switch self {
        case .all: return nil
        case .nfl: return "football/nfl"
        case .nba: return "basketball/nba"
        case .nhl: return "hockey/nhl"
        case .mlb: return "baseball/mlb"
        case .mls: return "soccer/usa.1"
        case .premierLeague: return "soccer/eng.1"
        case .championsLeague: return "soccer/uefa.champions"
        case .laLiga: return "soccer/esp.1"
        case .serieA: return "soccer/ita.1"
        case .bundesliga: return "soccer/ger.1"
        case .ufc: return "mma/ufc"
        case .f1: return "racing/f1"
        }
    }

    static var fetchableLeagues: [IPTVSportsLeague] {
        allCases.filter { $0 != .all }
    }
}

struct IPTVSportsPreferences: Codable, Equatable, Sendable {
    var rankedLeagues: [IPTVSportsLeague]
    var disabledLeagues: Set<IPTVSportsLeague>

    static let defaults = IPTVSportsPreferences()

    init(
        rankedLeagues: [IPTVSportsLeague] = IPTVSportsLeague.fetchableLeagues,
        disabledLeagues: Set<IPTVSportsLeague> = []
    ) {
        self.rankedLeagues = Self.normalizeOrder(rankedLeagues)
        self.disabledLeagues = disabledLeagues.subtracting([.all])
    }

    var normalizedOrder: [IPTVSportsLeague] {
        Self.normalizeOrder(rankedLeagues)
    }

    var enabledRankedLeagues: [IPTVSportsLeague] {
        normalizedOrder.filter { !disabledLeagues.contains($0) }
    }

    var filterBarLeagues: [IPTVSportsLeague] {
        let enabled = enabledRankedLeagues
        if enabled.isEmpty { return [] }
        if enabled.count == 1 { return enabled }
        return [.all] + enabled
    }

    var settingsDisplayOrder: [IPTVSportsLeague] {
        let normalized = normalizedOrder
        let enabled = normalized.filter { !disabledLeagues.contains($0) }
        let disabled = normalized.filter { disabledLeagues.contains($0) }
        return enabled + disabled
    }

    func priorityRank(for league: IPTVSportsLeague) -> Int {
        normalizedOrder.firstIndex(of: league) ?? Int.max
    }

    func isEnabled(_ league: IPTVSportsLeague) -> Bool {
        league == .all || !disabledLeagues.contains(league)
    }

    fileprivate static func normalizeOrder(_ input: [IPTVSportsLeague]) -> [IPTVSportsLeague] {
        var result: [IPTVSportsLeague] = []
        var seen = Set<IPTVSportsLeague>()
        for league in input where league != .all {
            if seen.insert(league).inserted {
                result.append(league)
            }
        }
        for league in IPTVSportsLeague.fetchableLeagues {
            if seen.insert(league).inserted {
                result.append(league)
            }
        }
        return result
    }
}

/// Per-profile Sports Hub preferences: disables unwanted leagues and ranks
/// watched leagues from most to least watched.
enum IPTVSportsPreferencesStore {
    private static let keyPrefix = "iptv.sportsPreferences.v1."

    static func load(defaults: UserDefaults, profileID: String) -> IPTVSportsPreferences {
        guard !profileID.isEmpty,
              let data = defaults.data(forKey: key(for: profileID)),
              let decoded = try? JSONDecoder().decode(IPTVSportsPreferences.self, from: data) else {
            return .defaults
        }
        return IPTVSportsPreferences(
            rankedLeagues: decoded.rankedLeagues,
            disabledLeagues: decoded.disabledLeagues
        )
    }

    static func save(
        _ preferences: IPTVSportsPreferences,
        defaults: UserDefaults,
        profileID: String
    ) {
        guard !profileID.isEmpty else { return }
        let normalized = IPTVSportsPreferences(
            rankedLeagues: preferences.rankedLeagues,
            disabledLeagues: preferences.disabledLeagues
        )
        if normalized == .defaults {
            defaults.removeObject(forKey: key(for: profileID))
            return
        }
        guard let data = try? JSONEncoder().encode(normalized) else { return }
        defaults.set(data, forKey: key(for: profileID))
    }

    static func removeAll(defaults: UserDefaults, profileID: String) {
        guard !profileID.isEmpty else { return }
        defaults.removeObject(forKey: key(for: profileID))
    }

    static func toggling(
        _ league: IPTVSportsLeague,
        in preferences: IPTVSportsPreferences
    ) -> IPTVSportsPreferences {
        guard league != .all else { return preferences }
        let normalized = preferences.normalizedOrder
        var disabled = preferences.disabledLeagues.subtracting([.all])
        if disabled.contains(league) {
            disabled.remove(league)
            let existingEnabled = normalized.filter { !disabled.contains($0) && $0 != league }
            let remainingDisabled = normalized.filter { disabled.contains($0) }
            return IPTVSportsPreferences(
                rankedLeagues: existingEnabled + [league] + remainingDisabled,
                disabledLeagues: disabled
            )
        } else {
            disabled.insert(league)
            let enabledWithout = normalized.filter { !disabled.contains($0) }
            let disabledWith = normalized.filter { disabled.contains($0) }
            return IPTVSportsPreferences(
                rankedLeagues: enabledWithout + disabledWith,
                disabledLeagues: disabled
            )
        }
    }

    static func moving(
        _ league: IPTVSportsLeague,
        delta: Int,
        in preferences: IPTVSportsPreferences
    ) -> IPTVSportsPreferences {
        let normalized = preferences.normalizedOrder
        let disabled = preferences.disabledLeagues.subtracting([.all])
        var enabled = normalized.filter { !disabled.contains($0) }
        guard delta != 0,
              let currentIndex = enabled.firstIndex(of: league) else {
            return IPTVSportsPreferences(rankedLeagues: normalized, disabledLeagues: disabled)
        }
        let targetIndex = currentIndex + delta
        guard enabled.indices.contains(targetIndex) else {
            return IPTVSportsPreferences(rankedLeagues: normalized, disabledLeagues: disabled)
        }
        let item = enabled.remove(at: currentIndex)
        enabled.insert(item, at: targetIndex)
        let remainingDisabled = normalized.filter { disabled.contains($0) }
        return IPTVSportsPreferences(
            rankedLeagues: enabled + remainingDisabled,
            disabledLeagues: disabled
        )
    }

    private static func key(for profileID: String) -> String {
        "\(keyPrefix)\(profileID)"
    }
}

struct IPTVSportsEvent: Identifiable, Equatable, Sendable {
    enum State: String, Equatable, Sendable {
        case live
        case upcoming
        case final
    }

    let id: String
    let league: IPTVSportsLeague
    let name: String
    let shortName: String
    let homeTeam: String
    let awayTeam: String
    let homeAbbrev: String
    let awayAbbrev: String
    let homeScore: String?
    let awayScore: String?
    let homeLogoURL: URL?
    let awayLogoURL: URL?
    let statusText: String
    let state: State
    let startDate: Date
    let broadcasts: [String]
}

struct IPTVSportsMatchedEvent: Identifiable, Equatable, Sendable {
    let event: IPTVSportsEvent
    let matchedChannels: [IPTVBaseChannel]
    var id: String { event.id }
}

enum IPTVSportsChannelMatcher {
    private static let isoDateFormatterWithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoDateFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseESPNScoreboard(data: Data, league: IPTVSportsLeague) -> [IPTVSportsEvent] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawEvents = root["events"] as? [[String: Any]] else {
            return []
        }

        var events: [IPTVSportsEvent] = []
        events.reserveCapacity(rawEvents.count)

        for rawEvent in rawEvents {
            guard let id = rawEvent["id"] as? String ?? (rawEvent["uid"] as? String),
                  let name = rawEvent["name"] as? String else { continue }
            let shortName = (rawEvent["shortName"] as? String) ?? name

            let dateString = rawEvent["date"] as? String ?? ""
            let startDate = isoDateFormatterWithFractional.date(from: dateString)
                ?? isoDateFormatter.date(from: dateString)
                ?? Date()

            let competitions = rawEvent["competitions"] as? [[String: Any]] ?? []
            let comp = competitions.first ?? [:]

            let statusDict = (comp["status"] as? [String: Any]) ?? (rawEvent["status"] as? [String: Any]) ?? [:]
            let statusType = statusDict["type"] as? [String: Any] ?? [:]
            let stateRaw = (statusType["state"] as? String ?? "pre").lowercased()
            let state: IPTVSportsEvent.State
            switch stateRaw {
            case "in": state = .live
            case "post": state = .final
            default: state = .upcoming
            }
            let statusText = (statusType["shortDetail"] as? String)
                ?? (statusType["description"] as? String)
                ?? ""

            let competitors = comp["competitors"] as? [[String: Any]] ?? []
            var homeComp: [String: Any]?
            var awayComp: [String: Any]?
            for c in competitors {
                if (c["homeAway"] as? String) == "home" {
                    homeComp = c
                } else if (c["homeAway"] as? String) == "away" {
                    awayComp = c
                }
            }
            if homeComp == nil, competitors.indices.contains(0) { homeComp = competitors[0] }
            if awayComp == nil, competitors.indices.contains(1) { awayComp = competitors[1] }

            func teamFields(_ entry: [String: Any]?, fallbackName: String, fallbackAbbrev: String) -> (String, String, String?, URL?) {
                guard let entry else { return (fallbackName, fallbackAbbrev, nil, nil) }
                let team = entry["team"] as? [String: Any] ?? [:]
                let display = (team["displayName"] as? String)
                    ?? (team["shortDisplayName"] as? String)
                    ?? (team["name"] as? String)
                    ?? fallbackName
                let abbrev = (team["abbreviation"] as? String) ?? fallbackAbbrev
                let score = entry["score"] as? String
                let logoStr = (team["logo"] as? String) ?? (team["logos"] as? [[String: Any]])?.first?["href"] as? String
                let logoURL = logoStr.flatMap(URL.init(string:))
                return (display, abbrev, score, logoURL)
            }

            let home = teamFields(homeComp, fallbackName: name, fallbackAbbrev: String(shortName.prefix(4)).uppercased())
            let away = teamFields(awayComp, fallbackName: "", fallbackAbbrev: "")

            var broadcasts: [String] = []
            var seenBroadcasts = Set<String>()
            func appendBroadcast(_ raw: String?) {
                guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !trimmed.isEmpty,
                      seenBroadcasts.insert(trimmed.lowercased()).inserted else { return }
                broadcasts.append(trimmed)
            }
            if let geoBroadcasts = comp["geoBroadcasts"] as? [[String: Any]] {
                for b in geoBroadcasts {
                    if let media = b["media"] as? [String: Any] {
                        appendBroadcast(media["shortName"] as? String)
                    }
                    if let market = b["type"] as? [String: Any], broadcasts.isEmpty {
                        appendBroadcast(market["shortName"] as? String)
                    }
                }
            }
            if let rawBroadcasts = comp["broadcasts"] as? [[String: Any]] {
                for b in rawBroadcasts {
                    if let names = b["names"] as? [String] {
                        for n in names { appendBroadcast(n) }
                    }
                    appendBroadcast(b["market"] as? String)
                }
            }

            events.append(IPTVSportsEvent(
                id: "\(league.rawValue):\(id)",
                league: league,
                name: name,
                shortName: shortName,
                homeTeam: home.0,
                awayTeam: away.0,
                homeAbbrev: home.1,
                awayAbbrev: away.1,
                homeScore: state == .upcoming ? nil : home.2,
                awayScore: state == .upcoming ? nil : away.2,
                homeLogoURL: home.3,
                awayLogoURL: away.3,
                statusText: statusText,
                state: state,
                startDate: startDate,
                broadcasts: broadcasts
            ))
        }
        return events
    }

    static func match(
        events: [IPTVSportsEvent],
        channels: [IPTVBaseChannel],
        guideByChannel: [String: [IPTVProgramme]],
        now: Date = Date()
    ) -> [IPTVSportsMatchedEvent] {
        guard !events.isEmpty else { return [] }

        struct IndexedChannelEntry {
            let channel: IPTVBaseChannel
            let normalizedName: String
            let lowerName: String
            let currentProgrammeLower: String
        }

        let playableEntries: [IndexedChannelEntry] = channels.compactMap { channel in
            guard channel.streamURL != nil else { return nil }
            let currentTitle: String
            if let progs = channel.guideLookupKeys().lazy.compactMap({ guideByChannel[$0] }).first(where: { !$0.isEmpty }),
               let current = IPTVChannelGuideLookup.currentProgramme(in: progs, at: now) {
                currentTitle = current.title.lowercased()
            } else {
                currentTitle = ""
            }
            return IndexedChannelEntry(
                channel: channel,
                normalizedName: IPTVChannelNameNormalizer.canonicalKey(for: channel.name),
                lowerName: channel.name.lowercased(),
                currentProgrammeLower: currentTitle
            )
        }

        return events.map { event in
            let homeTokens = teamSearchTokens(event.homeTeam)
            let awayTokens = teamSearchTokens(event.awayTeam)
            let normalizedBroadcasts = event.broadcasts.map { IPTVChannelNameNormalizer.canonicalKey(for: $0) }.filter { $0.count >= 2 }

            var scored: [(score: Int, channel: IPTVBaseChannel)] = []
            for entry in playableEntries {
                var score = 0
                let matchesHomeEPG = !homeTokens.isEmpty && homeTokens.contains { entry.currentProgrammeLower.contains($0) }
                let matchesAwayEPG = !awayTokens.isEmpty && awayTokens.contains { entry.currentProgrammeLower.contains($0) }
                if matchesHomeEPG && matchesAwayEPG {
                    score += 100
                } else if matchesHomeEPG || matchesAwayEPG {
                    score += 35
                }

                let matchesHomeChannel = !homeTokens.isEmpty && homeTokens.contains { entry.lowerName.contains($0) }
                let matchesAwayChannel = !awayTokens.isEmpty && awayTokens.contains { entry.lowerName.contains($0) }
                if matchesHomeChannel && matchesAwayChannel {
                    score += 85
                } else if (matchesHomeChannel || matchesAwayChannel), event.league == .ufc || event.league == .f1 {
                    score += 55
                }

                for networkKey in normalizedBroadcasts where !entry.normalizedName.isEmpty {
                    if entry.normalizedName == networkKey
                        || entry.normalizedName.hasPrefix(networkKey)
                        || entry.normalizedName.contains(networkKey) {
                        score += 60
                        break
                    }
                }

                if score >= 55 {
                    scored.append((score, entry.channel))
                }
            }

            let ordered = scored
                .sorted { lhs, rhs in
                    if lhs.score != rhs.score { return lhs.score > rhs.score }
                    return lhs.channel.name < rhs.channel.name
                }
                .prefix(8)
                .map(\.channel)

            return IPTVSportsMatchedEvent(event: event, matchedChannels: ordered)
        }
    }

    static func sortMatchedEvents(
        _ events: [IPTVSportsMatchedEvent],
        preferences: IPTVSportsPreferences
    ) -> [IPTVSportsMatchedEvent] {
        events
            .filter { preferences.isEnabled($0.event.league) }
            .sorted { lhs, rhs in
                let lhsStateRank = stateOrderRank(lhs.event.state)
                let rhsStateRank = stateOrderRank(rhs.event.state)
                if lhsStateRank != rhsStateRank { return lhsStateRank < rhsStateRank }

                let lhsLeagueRank = preferences.priorityRank(for: lhs.event.league)
                let rhsLeagueRank = preferences.priorityRank(for: rhs.event.league)
                if lhsLeagueRank != rhsLeagueRank { return lhsLeagueRank < rhsLeagueRank }

                let lhsHasChannel = !lhs.matchedChannels.isEmpty
                let rhsHasChannel = !rhs.matchedChannels.isEmpty
                if lhsHasChannel != rhsHasChannel { return lhsHasChannel }

                if lhs.event.startDate != rhs.event.startDate {
                    return lhs.event.startDate < rhs.event.startDate
                }
                return lhs.event.id < rhs.event.id
            }
    }

    private static func stateOrderRank(_ state: IPTVSportsEvent.State) -> Int {
        switch state {
        case .live: return 0
        case .upcoming: return 1
        case .final: return 2
        }
    }

    private static func teamSearchTokens(_ teamName: String) -> [String] {
        let lower = teamName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty else { return [] }
        var tokens = [lower]
        let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if let nickname = words.last, nickname.count >= 4 {
            tokens.append(nickname)
        }
        return Array(Set(tokens))
    }
}

actor IPTVSportsHubService {
    static let shared = IPTVSportsHubService()

    private struct CachedLeagueEvents {
        let fetchedAt: Date
        let events: [IPTVSportsEvent]
    }

    private let session: URLSession
    private var cachedEventsByLeague: [IPTVSportsLeague: CachedLeagueEvents] = [:]
    private static let cacheLifetime: TimeInterval = 2 * 60

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchEvents(
        for requestedLeagues: [IPTVSportsLeague] = IPTVSportsLeague.fetchableLeagues,
        forceRefresh: Bool = false
    ) async -> [IPTVSportsEvent] {
        var requestedOrder: [IPTVSportsLeague] = []
        var seen = Set<IPTVSportsLeague>()
        for league in requestedLeagues where league != .all {
            if seen.insert(league).inserted {
                requestedOrder.append(league)
            }
        }
        guard !requestedOrder.isEmpty else { return [] }

        let now = Date()
        let leaguesToFetch = requestedOrder.filter { league in
            guard !forceRefresh, let cached = cachedEventsByLeague[league] else {
                return true
            }
            return now.timeIntervalSince(cached.fetchedAt) >= Self.cacheLifetime
        }

        if !leaguesToFetch.isEmpty {
            await withTaskGroup(of: (IPTVSportsLeague, [IPTVSportsEvent]?).self) { group in
                let maxConcurrent = 4
                var nextIdx = 0

                func enqueue(_ league: IPTVSportsLeague) {
                    group.addTask { [session] in
                        guard let path = league.espnPath,
                              let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/\(path)/scoreboard") else {
                            return (league, nil)
                        }
                        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                        request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
                        guard let (data, response) = try? await session.data(for: request),
                              let http = response as? HTTPURLResponse,
                              (200..<300).contains(http.statusCode) else {
                            return (league, nil)
                        }
                        return (league, IPTVSportsChannelMatcher.parseESPNScoreboard(data: data, league: league))
                    }
                }

                while nextIdx < min(leaguesToFetch.count, maxConcurrent) {
                    enqueue(leaguesToFetch[nextIdx])
                    nextIdx += 1
                }

                while let (league, maybeEvents) = await group.next() {
                    if let events = maybeEvents {
                        if !events.isEmpty || cachedEventsByLeague[league] == nil {
                            cachedEventsByLeague[league] = CachedLeagueEvents(fetchedAt: Date(), events: events)
                        }
                    }
                    if nextIdx < leaguesToFetch.count {
                        enqueue(leaguesToFetch[nextIdx])
                        nextIdx += 1
                    }
                }
            }
        }

        let rankByLeague = Dictionary(uniqueKeysWithValues: requestedOrder.enumerated().map { ($1, $0) })
        let collected = requestedOrder.flatMap { cachedEventsByLeague[$0]?.events ?? [] }

        return collected.sorted { lhs, rhs in
            if lhs.state != rhs.state {
                if lhs.state == .live { return true }
                if rhs.state == .live { return false }
                if lhs.state == .upcoming { return true }
                return false
            }
            let lhsRank = rankByLeague[lhs.league] ?? Int.max
            let rhsRank = rankByLeague[rhs.league] ?? Int.max
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            return lhs.startDate < rhs.startDate
        }
    }
}
