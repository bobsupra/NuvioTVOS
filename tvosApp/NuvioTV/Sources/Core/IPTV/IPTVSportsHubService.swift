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

    private let session: URLSession
    private var cachedEvents: [IPTVSportsEvent] = []
    private var lastFetchedAt: Date?
    private static let cacheLifetime: TimeInterval = 2 * 60

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchEvents(forceRefresh: Bool = false) async -> [IPTVSportsEvent] {
        let now = Date()
        if !forceRefresh,
           let lastFetchedAt,
           now.timeIntervalSince(lastFetchedAt) < Self.cacheLifetime,
           !cachedEvents.isEmpty {
            return cachedEvents
        }

        let leagues = IPTVSportsLeague.fetchableLeagues
        var collected: [IPTVSportsEvent] = []

        await withTaskGroup(of: [IPTVSportsEvent].self) { group in
            let maxConcurrent = 4
            var nextIdx = 0

            func enqueue(_ league: IPTVSportsLeague) {
                group.addTask { [session] in
                    guard let path = league.espnPath,
                          let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/\(path)/scoreboard") else {
                        return []
                    }
                    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                    request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
                    guard let (data, response) = try? await session.data(for: request),
                          let http = response as? HTTPURLResponse,
                          (200..<300).contains(http.statusCode) else {
                        return []
                    }
                    return IPTVSportsChannelMatcher.parseESPNScoreboard(data: data, league: league)
                }
            }

            while nextIdx < min(leagues.count, maxConcurrent) {
                enqueue(leagues[nextIdx])
                nextIdx += 1
            }

            while let leagueEvents = await group.next() {
                collected.append(contentsOf: leagueEvents)
                if nextIdx < leagues.count {
                    enqueue(leagues[nextIdx])
                    nextIdx += 1
                }
            }
        }

        let sorted = collected.sorted { lhs, rhs in
            if lhs.state != rhs.state {
                if lhs.state == .live { return true }
                if rhs.state == .live { return false }
                if lhs.state == .upcoming { return true }
                return false
            }
            return lhs.startDate < rhs.startDate
        }

        if !sorted.isEmpty {
            cachedEvents = sorted
            lastFetchedAt = Date()
        }
        return sorted.isEmpty ? cachedEvents : sorted
    }
}
