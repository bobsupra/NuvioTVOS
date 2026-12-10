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
    let homeColorHex: String?
    let homeAlternateColorHex: String?
    let awayColorHex: String?
    let awayAlternateColorHex: String?
    let statusText: String
    let state: State
    let startDate: Date
    let broadcasts: [String]

    init(
        id: String,
        league: IPTVSportsLeague,
        name: String,
        shortName: String,
        homeTeam: String,
        awayTeam: String,
        homeAbbrev: String,
        awayAbbrev: String,
        homeScore: String?,
        awayScore: String?,
        homeLogoURL: URL?,
        awayLogoURL: URL?,
        homeColorHex: String? = nil,
        homeAlternateColorHex: String? = nil,
        awayColorHex: String? = nil,
        awayAlternateColorHex: String? = nil,
        statusText: String,
        state: State,
        startDate: Date,
        broadcasts: [String]
    ) {
        self.id = id
        self.league = league
        self.name = name
        self.shortName = shortName
        self.homeTeam = homeTeam
        self.awayTeam = awayTeam
        self.homeAbbrev = homeAbbrev
        self.awayAbbrev = awayAbbrev
        self.homeScore = homeScore
        self.awayScore = awayScore
        self.homeLogoURL = homeLogoURL
        self.awayLogoURL = awayLogoURL
        self.homeColorHex = homeColorHex
        self.homeAlternateColorHex = homeAlternateColorHex
        self.awayColorHex = awayColorHex
        self.awayAlternateColorHex = awayAlternateColorHex
        self.statusText = statusText
        self.state = state
        self.startDate = startDate
        self.broadcasts = broadcasts
    }

    var espnEventID: String {
        let prefix = "\(league.rawValue):"
        return id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : id
    }
}

struct IPTVSportsStatRow: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let awayValue: String
    let homeValue: String
}

struct IPTVSportsPlayItem: Identifiable, Equatable, Sendable {
    let id: String
    let clock: String
    let period: String
    let text: String
    let awayScore: String?
    let homeScore: String?
    let isScoringPlay: Bool
    let teamAbbrev: String?
}

struct IPTVSportsGameSummary: Equatable, Sendable {
    let stats: [IPTVSportsStatRow]
    let plays: [IPTVSportsPlayItem]
    let liveAwayScore: String?
    let liveHomeScore: String?
    let liveStatusText: String?

    static let empty = IPTVSportsGameSummary(
        stats: [],
        plays: [],
        liveAwayScore: nil,
        liveHomeScore: nil,
        liveStatusText: nil
    )
}

enum IPTVSportsTeamColorResolver {
    struct RGBColor: Equatable, Sendable {
        let red: Double
        let green: Double
        let blue: Double
    }

    static func parseHex(_ raw: String?) -> RGBColor? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard hex.count == 6,
              hex.allSatisfy({ $0.isHexDigit }),
              let value = UInt64(hex, radix: 16) else {
            return nil
        }
        return RGBColor(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }

    static func relativeLuminance(_ color: RGBColor) -> Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(color.red)
            + 0.7152 * linearize(color.green)
            + 0.0722 * linearize(color.blue)
    }

    static func rgbToHSB(_ color: RGBColor) -> (h: Double, s: Double, b: Double) {
        let maxC = max(color.red, color.green, color.blue)
        let minC = min(color.red, color.green, color.blue)
        let delta = maxC - minC

        let brightness = maxC
        let saturation = maxC == 0 ? 0 : delta / maxC

        var hue = 0.0
        if delta > 0 {
            if maxC == color.red {
                hue = ((color.green - color.blue) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == color.green {
                hue = ((color.blue - color.red) / delta) + 2
            } else {
                hue = ((color.red - color.green) / delta) + 4
            }
            hue /= 6.0
            if hue < 0 { hue += 1.0 }
        }
        return (hue, saturation, brightness)
    }

    static func hsbToRGB(h: Double, s: Double, b: Double) -> RGBColor {
        guard s > 0 else {
            return RGBColor(red: b, green: b, blue: b)
        }
        let sector = (h * 6.0).truncatingRemainder(dividingBy: 6.0)
        let index = Int(floor(sector))
        let frac = sector - Double(index)
        let p = b * (1.0 - s)
        let q = b * (1.0 - s * frac)
        let t = b * (1.0 - s * (1.0 - frac))

        switch index {
        case 0: return RGBColor(red: b, green: t, blue: p)
        case 1: return RGBColor(red: q, green: b, blue: p)
        case 2: return RGBColor(red: p, green: b, blue: t)
        case 3: return RGBColor(red: p, green: q, blue: b)
        case 4: return RGBColor(red: t, green: p, blue: b)
        default: return RGBColor(red: b, green: p, blue: q)
        }
    }

    static func isUsablePanelColor(_ color: RGBColor) -> Bool {
        let luminance = relativeLuminance(color)
        return luminance <= 0.58 && luminance >= 0.012
    }

    static func resolveTeamPanelColor(primaryHex: String?, alternateHex: String?) -> RGBColor? {
        let primary = parseHex(primaryHex)
        let alternate = parseHex(alternateHex)

        if let primary {
            let primaryLuminance = relativeLuminance(primary)
            if primaryLuminance < 0.018,
               let alternate,
               isUsablePanelColor(alternate) {
                let altHSB = rgbToHSB(alternate)
                if altHSB.s >= 0.50 && relativeLuminance(alternate) <= 0.52 {
                    return alternate
                }
            }
            if isUsablePanelColor(primary) {
                return primary
            }
            if let alternate, isUsablePanelColor(alternate) {
                return alternate
            }
            if primaryLuminance < 0.58 {
                return primary
            }
            return nil
        }

        if let alternate, isUsablePanelColor(alternate) {
            return alternate
        }
        return nil
    }

    static func toneMapForBroadcastCard(_ color: RGBColor) -> RGBColor {
        var (h, s, b) = rgbToHSB(color)
        if b > 0.68 {
            b = min(b * 0.70, 0.66)
        }
        if b < 0.24 {
            b = 0.24
        }
        s = min(s, 0.92)
        return hsbToRGB(h: h, s: s, b: b)
    }

    static func resolveSplitColors(
        awayPrimaryHex: String?,
        awayAlternateHex: String?,
        homePrimaryHex: String?,
        homeAlternateHex: String?,
        league: IPTVSportsLeague
    ) -> (away: RGBColor, home: RGBColor) {
        let fallbacks = leagueFallbackPair(for: league)
        let awayBase = resolveTeamPanelColor(primaryHex: awayPrimaryHex, alternateHex: awayAlternateHex) ?? fallbacks.away
        let homeBase = resolveTeamPanelColor(primaryHex: homePrimaryHex, alternateHex: homeAlternateHex) ?? fallbacks.home

        let awayMapped = toneMapForBroadcastCard(awayBase)
        var homeMapped = toneMapForBroadcastCard(homeBase)

        if colorDistance(awayMapped, homeMapped) < 0.14 {
            if let homeAlt = parseHex(homeAlternateHex), isUsablePanelColor(homeAlt) {
                let candidate = toneMapForBroadcastCard(homeAlt)
                if colorDistance(awayMapped, candidate) > colorDistance(awayMapped, homeMapped) {
                    homeMapped = candidate
                    return (awayMapped, homeMapped)
                }
            }
            if let awayAlt = parseHex(awayAlternateHex), isUsablePanelColor(awayAlt) {
                let candidate = toneMapForBroadcastCard(awayAlt)
                if colorDistance(candidate, homeMapped) > colorDistance(awayMapped, homeMapped) {
                    return (candidate, homeMapped)
                }
            }
            let (h, s, b) = rgbToHSB(homeMapped)
            homeMapped = hsbToRGB(h: h, s: s, b: max(0.14, b * 0.80))
        }

        return (awayMapped, homeMapped)
    }

    private static func colorDistance(_ lhs: RGBColor, _ rhs: RGBColor) -> Double {
        let dr = lhs.red - rhs.red
        let dg = lhs.green - rhs.green
        let db = lhs.blue - rhs.blue
        return sqrt(dr * dr + dg * dg + db * db)
    }

    private static func leagueFallbackPair(for league: IPTVSportsLeague) -> (away: RGBColor, home: RGBColor) {
        switch league {
        case .nfl:
            return (RGBColor(red: 0.08, green: 0.34, blue: 0.36), RGBColor(red: 0.42, green: 0.16, blue: 0.12))
        case .nba:
            return (RGBColor(red: 0.44, green: 0.18, blue: 0.14), RGBColor(red: 0.14, green: 0.20, blue: 0.42))
        case .nhl:
            return (RGBColor(red: 0.12, green: 0.30, blue: 0.46), RGBColor(red: 0.18, green: 0.18, blue: 0.28))
        case .mlb:
            return (RGBColor(red: 0.40, green: 0.13, blue: 0.20), RGBColor(red: 0.12, green: 0.22, blue: 0.38))
        case .premierLeague:
            return (RGBColor(red: 0.34, green: 0.14, blue: 0.48), RGBColor(red: 0.16, green: 0.22, blue: 0.38))
        case .championsLeague:
            return (RGBColor(red: 0.12, green: 0.24, blue: 0.50), RGBColor(red: 0.14, green: 0.14, blue: 0.30))
        case .laLiga:
            return (RGBColor(red: 0.48, green: 0.20, blue: 0.14), RGBColor(red: 0.22, green: 0.14, blue: 0.24))
        case .serieA:
            return (RGBColor(red: 0.12, green: 0.34, blue: 0.54), RGBColor(red: 0.14, green: 0.18, blue: 0.34))
        case .bundesliga:
            return (RGBColor(red: 0.48, green: 0.12, blue: 0.18), RGBColor(red: 0.20, green: 0.16, blue: 0.22))
        case .mls:
            return (RGBColor(red: 0.10, green: 0.36, blue: 0.36), RGBColor(red: 0.14, green: 0.20, blue: 0.34))
        case .ufc:
            return (RGBColor(red: 0.46, green: 0.12, blue: 0.14), RGBColor(red: 0.18, green: 0.14, blue: 0.18))
        case .f1:
            return (RGBColor(red: 0.50, green: 0.14, blue: 0.16), RGBColor(red: 0.18, green: 0.16, blue: 0.24))
        case .all:
            return (RGBColor(red: 0.18, green: 0.24, blue: 0.42), RGBColor(red: 0.14, green: 0.16, blue: 0.28))
        }
    }
}

enum IPTVSportsCardFormatting {
    static func liveStatusText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "LIVE" }
        let normalizedSeparators = trimmed
            .replacingOccurrences(of: " - ", with: " · ")
            .replacingOccurrences(of: " – ", with: " · ")
        let collapsed = normalizedSeparators
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
            .joined(separator: " ")
        return collapsed.uppercased()
    }

    static func footerText(
        league: IPTVSportsLeague,
        broadcast: String?,
        matchedChannelName: String?,
        extraChannelCount: Int
    ) -> String {
        if let matchedChannelName {
            let trimmedChannel = matchedChannelName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedChannel.isEmpty {
                let channelLabel = extraChannelCount > 0
                    ? "\(trimmedChannel) +\(extraChannelCount)"
                    : trimmedChannel
                return "\(league.displayName) · \(channelLabel)"
            }
        }
        if let broadcast {
            let trimmedBroadcast = broadcast.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedBroadcast.isEmpty {
                let formattedBroadcast = trimmedBroadcast.count <= 5
                    ? trimmedBroadcast.uppercased()
                    : trimmedBroadcast
                return "\(league.displayName) · \(formattedBroadcast)"
            }
        }
        return league.displayName
    }
}

enum IPTVSportsMatchConfidence: Int, Comparable, Equatable, Sendable {
    case none = 0
    case guide = 1
    case epg = 2
    case confident = 3

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var badgeTitle: String {
        switch self {
        case .confident: return "Confident Match"
        case .epg: return "EPG Match"
        case .guide: return "Guide Match"
        case .none: return ""
        }
    }
}

struct IPTVSportsChannelMatch: Identifiable, Equatable, Sendable {
    let channel: IPTVBaseChannel
    let confidence: IPTVSportsMatchConfidence
    let score: Int
    let matchedBroadcast: String?
    let matchedProgrammeTitle: String?

    var id: String { channel.id }
}

struct IPTVSportsMatchedEvent: Identifiable, Equatable, Sendable {
    let event: IPTVSportsEvent
    let channelMatches: [IPTVSportsChannelMatch]
    var id: String { event.id }

    var matchedChannels: [IPTVBaseChannel] {
        channelMatches.map(\.channel)
    }

    var bestConfidence: IPTVSportsMatchConfidence {
        channelMatches.map(\.confidence).max() ?? .none
    }

    var hasConfidentMatch: Bool {
        bestConfidence == .confident
    }

    init(event: IPTVSportsEvent, channelMatches: [IPTVSportsChannelMatch]) {
        self.event = event
        self.channelMatches = channelMatches
    }

    init(event: IPTVSportsEvent, matchedChannels: [IPTVBaseChannel]) {
        self.event = event
        self.channelMatches = matchedChannels.map {
            IPTVSportsChannelMatch(
                channel: $0,
                confidence: .guide,
                score: 60,
                matchedBroadcast: nil,
                matchedProgrammeTitle: nil
            )
        }
    }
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

    private static let isoDateFormatterWithoutSeconds: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
        return f
    }()

    static func parseESPNDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return isoDateFormatterWithFractional.date(from: trimmed)
            ?? isoDateFormatter.date(from: trimmed)
            ?? isoDateFormatterWithoutSeconds.date(from: trimmed)
    }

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

            let competitions = rawEvent["competitions"] as? [[String: Any]] ?? []
            let comp = competitions.first ?? [:]

            let dateString = (rawEvent["date"] as? String)
                ?? (comp["date"] as? String)
                ?? ""
            let startDate = parseESPNDate(dateString) ?? Date()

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

            func teamFields(_ entry: [String: Any]?, fallbackName: String, fallbackAbbrev: String) -> (name: String, abbrev: String, score: String?, logoURL: URL?, colorHex: String?, alternateColorHex: String?) {
                guard let entry else { return (fallbackName, fallbackAbbrev, nil, nil, nil, nil) }
                let team = entry["team"] as? [String: Any] ?? [:]
                let display = (team["displayName"] as? String)
                    ?? (team["shortDisplayName"] as? String)
                    ?? (team["name"] as? String)
                    ?? fallbackName
                let abbrev = (team["abbreviation"] as? String) ?? fallbackAbbrev
                let score = entry["score"] as? String
                let logoStr = (team["logo"] as? String) ?? (team["logos"] as? [[String: Any]])?.first?["href"] as? String
                let logoURL = logoStr.flatMap(URL.init(string:))
                let rawColor = (team["color"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let colorHex = (rawColor?.isEmpty == false) ? rawColor : nil
                let rawAltColor = (team["alternateColor"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let alternateColorHex = (rawAltColor?.isEmpty == false) ? rawAltColor : nil
                return (display, abbrev, score, logoURL, colorHex, alternateColorHex)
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
                homeTeam: home.name,
                awayTeam: away.name,
                homeAbbrev: home.abbrev,
                awayAbbrev: away.abbrev,
                homeScore: state == .upcoming ? nil : home.score,
                awayScore: state == .upcoming ? nil : away.score,
                homeLogoURL: home.logoURL,
                awayLogoURL: away.logoURL,
                homeColorHex: home.colorHex,
                homeAlternateColorHex: home.alternateColorHex,
                awayColorHex: away.colorHex,
                awayAlternateColorHex: away.alternateColorHex,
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
            let canonicalTokens: [String]
            let rawWordTokens: [String]
            let isEventStream: Bool
            let metadataTokens: Set<String>
            let programmes: [IPTVProgramme]
        }

        let playableEntries: [IndexedChannelEntry] = channels.compactMap { channel in
            guard channel.streamURL != nil else { return nil }
            let programmes = channel.guideLookupKeys()
                .lazy
                .compactMap { guideByChannel[$0] }
                .first(where: { !$0.isEmpty }) ?? []
            let rawTokens = wordTokens(channel.name)
            let hasVersusToken = rawTokens.count >= 3 && rawTokens[1 ..< rawTokens.count - 1].contains(where: { $0 == "vs" || $0 == "v" })
            let lowerName = channel.name.lowercased()
            let isEvent = hasVersusToken || lowerName.contains(" @ ") || lowerName.contains(" vs. ")
            let metaTokens = Set(
                wordTokens(channel.group)
                    + wordTokens(channel.category)
                    + wordTokens(channel.sourceName)
            )
            return IndexedChannelEntry(
                channel: channel,
                canonicalTokens: IPTVChannelNameNormalizer.canonicalTokens(for: channel.name),
                rawWordTokens: rawTokens,
                isEventStream: isEvent,
                metadataTokens: metaTokens,
                programmes: programmes
            )
        }

        return events.map { event in
            let homeTokenSequences = teamSearchTokenSequences(event.homeTeam)
            let awayTokenSequences = teamSearchTokenSequences(event.awayTeam)
            let broadcastTokens = expandedBroadcastTokenSequences(for: event.broadcasts)
            // For upcoming events, probe the channel's EPG five minutes after scheduled tipoff/kickoff.
            let epgProbeDate = event.state == .upcoming ? event.startDate.addingTimeInterval(300) : now

            var scored: [IPTVSportsChannelMatch] = []
            for entry in playableEntries {
                var score = 0
                var epgMatched = false
                var matchedProgrammeTitle: String?

                if !entry.programmes.isEmpty,
                   let programme = IPTVChannelGuideLookup.currentProgramme(in: entry.programmes, at: epgProbeDate) {
                    let programmeTokens = wordTokens(programme.title)
                    let matchesHomeEPG = matchesTeamTokens(homeTokenSequences, in: programmeTokens)
                    let matchesAwayEPG = matchesTeamTokens(awayTokenSequences, in: programmeTokens)
                    if matchesHomeEPG && matchesAwayEPG {
                        score += 100
                        epgMatched = true
                        matchedProgrammeTitle = programme.title
                    } else if matchesHomeEPG || matchesAwayEPG {
                        score += (event.league == .ufc || event.league == .f1 || awayTokenSequences.isEmpty) ? 70 : 35
                        epgMatched = true
                        matchedProgrammeTitle = programme.title
                    }
                }

                var guideMatched = false
                var matchedBroadcast: String?

                let matchesHomeChannel = matchesTeamTokens(homeTokenSequences, in: entry.rawWordTokens)
                let matchesAwayChannel = matchesTeamTokens(awayTokenSequences, in: entry.rawWordTokens)
                if matchesHomeChannel && matchesAwayChannel {
                    score += 85
                    guideMatched = true
                } else if (matchesHomeChannel || matchesAwayChannel), event.league == .ufc || event.league == .f1 {
                    score += 55
                    guideMatched = true
                }

                let hasNonSportsQualifier = !Set(entry.canonicalTokens).isDisjoint(with: nonSportsChannelQualifiers)
                if !entry.canonicalTokens.isEmpty,
                   !entry.isEventStream,
                   !hasNonSportsQualifier,
                   !hasConflictingSportTag(
                       league: event.league,
                       channelTokens: entry.canonicalTokens,
                       metadataTokens: entry.metadataTokens
                   ) {
                    for candidate in broadcastTokens {
                        let result = matchesBroadcast(candidateTokens: candidate.tokens, in: entry.canonicalTokens)
                        if result.matched {
                            score += result.exact ? 65 : 60
                            guideMatched = true
                            matchedBroadcast = candidate.raw
                            break
                        }
                    }
                }

                let confidence: IPTVSportsMatchConfidence
                if guideMatched && epgMatched {
                    confidence = .confident
                    score += 25
                } else if epgMatched {
                    confidence = .epg
                } else if guideMatched {
                    confidence = .guide
                } else {
                    confidence = .none
                }

                if score >= 55 && confidence != .none {
                    scored.append(IPTVSportsChannelMatch(
                        channel: entry.channel,
                        confidence: confidence,
                        score: score,
                        matchedBroadcast: matchedBroadcast,
                        matchedProgrammeTitle: matchedProgrammeTitle
                    ))
                }
            }

            let ordered = Array(
                scored
                    .sorted { lhs, rhs in
                        if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
                        if lhs.score != rhs.score { return lhs.score > rhs.score }
                        return lhs.channel.name < rhs.channel.name
                    }
                    .prefix(8)
            )

            return IPTVSportsMatchedEvent(event: event, channelMatches: ordered)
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

                if lhs.hasConfidentMatch != rhs.hasConfidentMatch { return lhs.hasConfidentMatch }

                let lhsHasChannel = !lhs.matchedChannels.isEmpty
                let rhsHasChannel = !rhs.matchedChannels.isEmpty
                if lhsHasChannel != rhsHasChannel { return lhsHasChannel }

                if lhs.event.startDate != rhs.event.startDate {
                    return lhs.event.startDate < rhs.event.startDate
                }
                return lhs.event.id < rhs.event.id
            }
    }

    private static let broadcastAliasMap: [String: [String]] = [
        "fs1": ["fox sports 1", "fs1", "fs 1"],
        "foxsports1": ["fox sports 1", "fs1", "fs 1"],
        "fs2": ["fox sports 2", "fs2", "fs 2"],
        "foxsports2": ["fox sports 2", "fs2", "fs 2"],
        "espn2": ["espn 2", "espn2"],
        "espnu": ["espn u", "espnu"],
        "espnplus": ["espn plus", "espn+"],
        "cbssn": ["cbs sports network", "cbssn"],
        "nbatv": ["nba tv", "nbatv"],
        "nflnet": ["nfl network", "nflnet"],
        "nflnetwork": ["nfl network", "nflnet"],
        "mlbnet": ["mlb network", "mlbnet"],
        "mlbnetwork": ["mlb network", "mlbnet"],
        "nhlnet": ["nhl network", "nhlnet"],
        "nhlnetwork": ["nhl network", "nhlnet"],
        "nbcsn": ["nbc sports", "nbcsn"],
        "tntsports": ["tnt sports", "tnt"]
    ]

    private static let nonSportsChannelQualifiers: Set<String> = [
        "news", "business", "weather", "movies", "movie", "cinema",
        "kids", "junior", "music", "comedy", "drama", "reality",
        "crime", "shopping", "cooking", "soul", "lifestyle"
    ]

    private static let gluedQualitySuffixes: [String] = ["hd", "fhd", "uhd", "4k", "sd"]

    private static let majorBroadcastFollowRejections: Set<String> = [
        "sports", "sport", "deportes", "soccer", "plus", "network", "net",
        "fs1", "fs2", "news", "business", "weather"
    ]

    private static let espnFollowRejections: Set<String> = [
        "2", "3", "4", "u", "news", "plus", "deportes", "classic", "sec", "acc"
    ]

    private static let basketballTags: Set<String> = ["basketball", "nba", "wnba", "ncaab", "euroleague", "fiba"]
    private static let americanFootballTags: Set<String> = ["nfl", "ncaaf", "cfb", "cfl"]
    private static let hockeyTags: Set<String> = ["hockey", "nhl", "khl", "ahl"]
    private static let baseballTags: Set<String> = ["baseball", "mlb", "npb"]
    private static let soccerTags: Set<String> = ["soccer", "epl", "mls", "laliga", "bundesliga", "seriea", "ucl", "fifa", "uefa"]
    private static let combatTags: Set<String> = ["ufc", "mma", "boxing", "bellator", "pfl"]
    private static let motorsportTags: Set<String> = ["f1", "formula1", "motorsport", "nascar", "motogp", "indycar", "racing"]
    private static let otherDisjointSportTags: Set<String> = [
        "cricket", "rugby", "tennis", "golf", "snooker", "darts",
        "cycling", "volleyball", "handball", "badminton", "esports"
    ]

    private static func hasConflictingSportTag(
        league: IPTVSportsLeague,
        channelTokens: [String],
        metadataTokens: Set<String>
    ) -> Bool {
        guard league != .all else { return false }
        let combined = Set(channelTokens).union(metadataTokens)
        guard !combined.isEmpty else { return false }

        if !combined.isDisjoint(with: otherDisjointSportTags) {
            return true
        }
        if league != .nba && !combined.isDisjoint(with: basketballTags) {
            return true
        }
        if league != .nfl && !combined.isDisjoint(with: americanFootballTags) {
            return true
        }
        if league != .nhl && !combined.isDisjoint(with: hockeyTags) {
            return true
        }
        if league != .mlb && !combined.isDisjoint(with: baseballTags) {
            return true
        }
        let isSoccerLeague = [.mls, .premierLeague, .championsLeague, .laLiga, .serieA, .bundesliga].contains(league)
        if !isSoccerLeague && !combined.isDisjoint(with: soccerTags) {
            return true
        }
        if league != .ufc && !combined.isDisjoint(with: combatTags) {
            return true
        }
        if league != .f1 && !combined.isDisjoint(with: motorsportTags) {
            return true
        }
        return false
    }

    private static func expandedBroadcastTokenSequences(for broadcasts: [String]) -> [(raw: String, tokens: [String])] {
        var result: [(raw: String, tokens: [String])] = []
        var seenSequences = Set<[String]>()
        for raw in broadcasts {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let primaryTokens = IPTVChannelNameNormalizer.canonicalTokens(for: trimmed)
            let primaryKey = primaryTokens.joined()

            var candidates: [[String]] = []
            if primaryKey.count >= 2 {
                candidates.append(primaryTokens)
            }
            if let aliases = broadcastAliasMap[primaryKey] {
                for alias in aliases {
                    let aliasTokens = IPTVChannelNameNormalizer.canonicalTokens(for: alias)
                    if aliasTokens.joined().count >= 2 {
                        candidates.append(aliasTokens)
                    }
                }
            }
            for tokens in candidates where seenSequences.insert(tokens).inserted {
                result.append((raw: trimmed, tokens: tokens))
            }
        }
        return result
    }

    private static func matchesBroadcast(
        candidateTokens: [String],
        in channelTokens: [String]
    ) -> (matched: Bool, exact: Bool) {
        guard !candidateTokens.isEmpty, !channelTokens.isEmpty else {
            return (false, false)
        }
        if channelTokens == candidateTokens {
            return (true, true)
        }
        if candidateTokens.count == 1, channelTokens.count == 1 {
            let candidate = candidateTokens[0]
            let channel = channelTokens[0]
            if gluedQualitySuffixes.contains(where: { channel == candidate + $0 }) {
                return (true, true)
            }
            return (false, false)
        }

        let candidateCount = candidateTokens.count
        guard channelTokens.count >= candidateCount else {
            return (false, false)
        }

        for startIndex in 0...(channelTokens.count - candidateCount) {
            let slice = channelTokens[startIndex..<(startIndex + candidateCount)]
            guard slice.elementsEqual(candidateTokens) else { continue }

            if candidateCount == 1 {
                let token = candidateTokens[0]
                let nextToken = (startIndex + 1 < channelTokens.count) ? channelTokens[startIndex + 1] : nil
                if let nextToken {
                    if ["fox", "cbs", "nbc", "abc"].contains(token),
                       majorBroadcastFollowRejections.contains(nextToken) {
                        continue
                    }
                    if token == "espn", espnFollowRejections.contains(nextToken) {
                        continue
                    }
                }
            }
            return (true, false)
        }
        return (false, false)
    }

    private static func stateOrderRank(_ state: IPTVSportsEvent.State) -> Int {
        switch state {
        case .live: return 0
        case .upcoming: return 1
        case .final: return 2
        }
    }

    private static func wordTokens(_ text: String) -> [String] {
        text
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { String($0).lowercased() }
    }

    private static func teamSearchTokenSequences(_ teamName: String) -> [[String]] {
        let words = wordTokens(teamName)
        guard !words.isEmpty else { return [] }
        var sequences: [[String]] = [words]
        if words.count > 1, let nickname = words.last, nickname.count >= 4 {
            sequences.append([nickname])
        }
        return sequences
    }

    private static func matchesTeamTokens(_ sequences: [[String]], in textTokens: [String]) -> Bool {
        guard !sequences.isEmpty, !textTokens.isEmpty else { return false }
        for sequence in sequences {
            let count = sequence.count
            guard count > 0, textTokens.count >= count else { continue }
            for startIndex in 0...(textTokens.count - count) {
                if textTokens[startIndex..<(startIndex + count)].elementsEqual(sequence) {
                    return true
                }
            }
        }
        return false
    }

    static func parseESPNSummary(
        data: Data,
        league: IPTVSportsLeague,
        awayAbbrev: String,
        homeAbbrev: String
    ) -> IPTVSportsGameSummary {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .empty
        }

        func stringifiedValue(_ raw: Any?) -> String? {
            if let str = raw as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if let num = raw as? NSNumber {
                if CFBooleanGetTypeID() == CFGetTypeID(num) { return nil }
                return num.stringValue
            }
            return nil
        }

        // 1. Header refresh
        var liveAwayScore: String?
        var liveHomeScore: String?
        var liveStatusText: String?

        if let header = root["header"] as? [String: Any],
           let competitions = header["competitions"] as? [[String: Any]],
           let comp = competitions.first {
            let statusType = (comp["status"] as? [String: Any])?["type"] as? [String: Any] ?? [:]
            if let detail = (statusType["shortDetail"] as? String) ?? (statusType["description"] as? String) {
                let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    liveStatusText = trimmed
                }
            }
            let stateRaw = (statusType["state"] as? String ?? "pre").lowercased()
            if stateRaw != "pre", let competitors = comp["competitors"] as? [[String: Any]] {
                for competitor in competitors {
                    let side = (competitor["homeAway"] as? String)?.lowercased()
                    let abbrev = ((competitor["team"] as? [String: Any])?["abbreviation"] as? String ?? "").lowercased()
                    let score = stringifiedValue(competitor["score"])
                    if side == "away" || (!awayAbbrev.isEmpty && abbrev == awayAbbrev.lowercased()) {
                        if liveAwayScore == nil { liveAwayScore = score }
                    } else if side == "home" || (!homeAbbrev.isEmpty && abbrev == homeAbbrev.lowercased()) {
                        if liveHomeScore == nil { liveHomeScore = score }
                    }
                }
            }
        }

        // 2. Team Stats
        struct StatEntry {
            let name: String
            let label: String
            let value: String
        }

        func extractTeamStats(_ teamDict: [String: Any]?) -> (byName: [String: StatEntry], order: [String]) {
            guard let rawStats = teamDict?["statistics"] as? [[String: Any]] else {
                return ([:], [])
            }
            var byName: [String: StatEntry] = [:]
            var order: [String] = []
            for item in rawStats {
                let name = (item["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let label = (item["label"] as? String ?? name).trimmingCharacters(in: .whitespacesAndNewlines)
                let value = stringifiedValue(item["displayValue"]) ?? ""
                guard !name.isEmpty, !value.isEmpty, byName[name] == nil else { continue }
                byName[name] = StatEntry(name: name, label: label.isEmpty ? name : label, value: value)
                order.append(name)
            }
            return (byName, order)
        }

        var statRows: [IPTVSportsStatRow] = []
        if let boxscore = root["boxscore"] as? [String: Any],
           let teams = boxscore["teams"] as? [[String: Any]],
           !teams.isEmpty {
            var awayDict: [String: Any]?
            var homeDict: [String: Any]?
            for team in teams {
                let side = (team["homeAway"] as? String)?.lowercased()
                let abbrev = ((team["team"] as? [String: Any])?["abbreviation"] as? String ?? "").lowercased()
                if awayDict == nil && (side == "away" || (!awayAbbrev.isEmpty && abbrev == awayAbbrev.lowercased())) {
                    awayDict = team
                } else if homeDict == nil && (side == "home" || (!homeAbbrev.isEmpty && abbrev == homeAbbrev.lowercased())) {
                    homeDict = team
                }
            }
            if awayDict == nil, teams.indices.contains(0) {
                awayDict = teams[0]
            }
            if homeDict == nil, teams.indices.contains(1) {
                homeDict = teams[1]
            }

            let awayStats = extractTeamStats(awayDict)
            let homeStats = extractTeamStats(homeDict)

            enum ValueTransform {
                case none
                case slashRatio
                case percentSuffix
            }

            struct CuratedStatSpec {
                let key: String
                let title: String
                let transform: ValueTransform
            }

            let curatedSpecs: [CuratedStatSpec]
            switch league {
            case .nfl:
                curatedSpecs = [
                    CuratedStatSpec(key: "totalYards", title: "Total yards", transform: .none),
                    CuratedStatSpec(key: "netPassingYards", title: "Passing yards", transform: .none),
                    CuratedStatSpec(key: "rushingYards", title: "Rushing yards", transform: .none),
                    CuratedStatSpec(key: "firstDowns", title: "First downs", transform: .none),
                    CuratedStatSpec(key: "thirdDownEff", title: "Third downs", transform: .slashRatio),
                    CuratedStatSpec(key: "turnovers", title: "Turnovers", transform: .none),
                    CuratedStatSpec(key: "fourthDownEff", title: "Fourth downs", transform: .slashRatio),
                    CuratedStatSpec(key: "completionAttempts", title: "Completions", transform: .none),
                    CuratedStatSpec(key: "redZoneAttempts", title: "Red zone", transform: .slashRatio),
                    CuratedStatSpec(key: "sacksYardsLost", title: "Sacks", transform: .none),
                    CuratedStatSpec(key: "totalPenaltiesYards", title: "Penalties", transform: .none),
                    CuratedStatSpec(key: "possessionTime", title: "Time of possession", transform: .none)
                ]
            case .nba:
                curatedSpecs = [
                    CuratedStatSpec(key: "fieldGoalsMade-fieldGoalsAttempted", title: "Field goals", transform: .slashRatio),
                    CuratedStatSpec(key: "fieldGoalPct", title: "Field goal %", transform: .none),
                    CuratedStatSpec(key: "threePointFieldGoalsMade-threePointFieldGoalsAttempted", title: "3-pointers", transform: .slashRatio),
                    CuratedStatSpec(key: "threePointFieldGoalPct", title: "3-point %", transform: .none),
                    CuratedStatSpec(key: "freeThrowsMade-freeThrowsAttempted", title: "Free throws", transform: .slashRatio),
                    CuratedStatSpec(key: "totalRebounds", title: "Rebounds", transform: .none),
                    CuratedStatSpec(key: "assists", title: "Assists", transform: .none),
                    CuratedStatSpec(key: "steals", title: "Steals", transform: .none),
                    CuratedStatSpec(key: "blocks", title: "Blocks", transform: .none),
                    CuratedStatSpec(key: "turnovers", title: "Turnovers", transform: .none)
                ]
            case .premierLeague, .championsLeague, .laLiga, .serieA, .bundesliga, .mls:
                curatedSpecs = [
                    CuratedStatSpec(key: "possessionPct", title: "Possession", transform: .percentSuffix),
                    CuratedStatSpec(key: "totalShots", title: "Shots", transform: .none),
                    CuratedStatSpec(key: "shotsOnTarget", title: "Shots on target", transform: .none),
                    CuratedStatSpec(key: "wonCorners", title: "Corner kicks", transform: .none),
                    CuratedStatSpec(key: "saves", title: "Saves", transform: .none),
                    CuratedStatSpec(key: "foulsCommitted", title: "Fouls", transform: .none),
                    CuratedStatSpec(key: "offsides", title: "Offsides", transform: .none),
                    CuratedStatSpec(key: "yellowCards", title: "Yellow cards", transform: .none),
                    CuratedStatSpec(key: "redCards", title: "Red cards", transform: .none)
                ]
            case .nhl:
                curatedSpecs = [
                    CuratedStatSpec(key: "shotsTotal", title: "Shots on goal", transform: .none),
                    CuratedStatSpec(key: "hits", title: "Hits", transform: .none),
                    CuratedStatSpec(key: "blockedShots", title: "Blocked shots", transform: .none),
                    CuratedStatSpec(key: "takeaways", title: "Takeaways", transform: .none),
                    CuratedStatSpec(key: "giveaways", title: "Giveaways", transform: .none),
                    CuratedStatSpec(key: "powerPlayGoals", title: "Power play goals", transform: .none),
                    CuratedStatSpec(key: "faceoffPercent", title: "Faceoff %", transform: .none),
                    CuratedStatSpec(key: "penaltyMinutes", title: "Penalty minutes", transform: .none)
                ]
            case .mlb, .ufc, .f1, .all:
                curatedSpecs = []
            }

            func formatStatValue(_ raw: String, transform: ValueTransform) -> String {
                switch transform {
                case .none:
                    return raw
                case .slashRatio:
                    return raw.replacingOccurrences(of: "-", with: "/")
                case .percentSuffix:
                    return raw.hasSuffix("%") ? raw : "\(raw)%"
                }
            }

            var seenKeys = Set<String>()
            for spec in curatedSpecs {
                guard let awayEntry = awayStats.byName[spec.key],
                      let homeEntry = homeStats.byName[spec.key] else { continue }
                seenKeys.insert(spec.key)
                statRows.append(IPTVSportsStatRow(
                    id: spec.key,
                    label: spec.title,
                    awayValue: formatStatValue(awayEntry.value, transform: spec.transform),
                    homeValue: formatStatValue(homeEntry.value, transform: spec.transform)
                ))
            }

            for key in awayStats.order where !seenKeys.contains(key) {
                guard statRows.count < 20,
                      let awayEntry = awayStats.byName[key],
                      let homeEntry = homeStats.byName[key] else { continue }
                seenKeys.insert(key)
                statRows.append(IPTVSportsStatRow(
                    id: key,
                    label: awayEntry.label,
                    awayValue: awayEntry.value,
                    homeValue: homeEntry.value
                ))
            }

            if statRows.count > 20 {
                statRows = Array(statRows.prefix(20))
            }
        }

        // 3. Play-by-play
        func normalizedPlayText(_ raw: String?) -> String {
            guard let raw else { return "" }
            return raw
                .replacingOccurrences(of: "\n", with: " ")
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func formatQuarterPeriod(_ periodNumber: Int) -> String {
            switch periodNumber {
            case 1...4: return "Q\(periodNumber)"
            case 5...: return periodNumber == 5 ? "OT" : "OT\(periodNumber - 4)"
            default: return ""
            }
        }

        var collectedPlays: [IPTVSportsPlayItem] = []

        if let drives = root["drives"] as? [String: Any] {
            var drivePlayDicts: [[String: Any]] = []
            if let previous = drives["previous"] as? [[String: Any]] {
                for drive in previous {
                    if let plays = drive["plays"] as? [[String: Any]] {
                        drivePlayDicts.append(contentsOf: plays)
                    }
                }
            }
            if let current = drives["current"] as? [String: Any],
               let plays = current["plays"] as? [[String: Any]] {
                drivePlayDicts.append(contentsOf: plays)
            }

            for (idx, play) in drivePlayDicts.enumerated() {
                let text = normalizedPlayText(play["text"] as? String)
                guard !text.isEmpty else { continue }
                let id = stringifiedValue(play["id"]) ?? "drive-\(idx)"
                let clock = ((play["clock"] as? [String: Any])?["displayValue"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let periodNumber = ((play["period"] as? [String: Any])?["number"] as? NSNumber)?.intValue ?? 0
                let period = formatQuarterPeriod(periodNumber)
                let awayScore = stringifiedValue(play["awayScore"])
                let homeScore = stringifiedValue(play["homeScore"])
                let isScoring = (play["scoringPlay"] as? Bool) ?? false
                let teamAbbrev = ((play["start"] as? [String: Any])?["team"] as? [String: Any])?["abbreviation"] as? String
                    ?? (play["team"] as? [String: Any])?["abbreviation"] as? String
                collectedPlays.append(IPTVSportsPlayItem(
                    id: id,
                    clock: clock,
                    period: period,
                    text: text,
                    awayScore: awayScore,
                    homeScore: homeScore,
                    isScoringPlay: isScoring,
                    teamAbbrev: teamAbbrev
                ))
            }
        }

        if collectedPlays.isEmpty, let rawPlays = root["plays"] as? [[String: Any]] {
            for (idx, play) in rawPlays.enumerated() {
                let text = normalizedPlayText(play["text"] as? String)
                guard !text.isEmpty else { continue }
                let id = stringifiedValue(play["id"]) ?? "play-\(idx)"
                let clock = ((play["clock"] as? [String: Any])?["displayValue"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let periodDict = play["period"] as? [String: Any]
                let periodDisplay = (periodDict?["displayValue"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let periodNum = (periodDict?["number"] as? NSNumber)?.intValue
                let period = (periodDisplay?.isEmpty == false)
                    ? (periodDisplay ?? "")
                    : (periodNum.map { "P\($0)" } ?? "")
                let awayScore = stringifiedValue(play["awayScore"])
                let homeScore = stringifiedValue(play["homeScore"])
                let isScoring = (play["scoringPlay"] as? Bool) ?? false
                let teamAbbrev = (play["team"] as? [String: Any])?["abbreviation"] as? String
                collectedPlays.append(IPTVSportsPlayItem(
                    id: id,
                    clock: clock,
                    period: period,
                    text: text,
                    awayScore: awayScore,
                    homeScore: homeScore,
                    isScoringPlay: isScoring,
                    teamAbbrev: teamAbbrev
                ))
            }
        }

        if collectedPlays.isEmpty {
            let keyEvents = (root["keyEvents"] as? [[String: Any]])
                ?? (root["commentary"] as? [[String: Any]])
                ?? []
            for (idx, event) in keyEvents.enumerated() {
                let text = normalizedPlayText((event["text"] as? String) ?? (event["shortText"] as? String))
                guard !text.isEmpty else { continue }
                let id = stringifiedValue(event["id"]) ?? "key-\(idx)"
                let clock = ((event["clock"] as? [String: Any])?["displayValue"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let typeText = ((event["type"] as? [String: Any])?["text"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let isGoal = typeText.lowercased().contains("goal")
                let isScoring = ((event["scoringPlay"] as? Bool) ?? false) || isGoal
                let teamAbbrev = (event["team"] as? [String: Any])?["abbreviation"] as? String
                collectedPlays.append(IPTVSportsPlayItem(
                    id: id,
                    clock: clock,
                    period: typeText,
                    text: text,
                    awayScore: nil,
                    homeScore: nil,
                    isScoringPlay: isScoring,
                    teamAbbrev: teamAbbrev
                ))
            }
        }

        let orderedPlays = Array(collectedPlays.reversed().prefix(80))

        return IPTVSportsGameSummary(
            stats: statRows,
            plays: orderedPlays,
            liveAwayScore: liveAwayScore,
            liveHomeScore: liveHomeScore,
            liveStatusText: liveStatusText
        )
    }

    static func searchChannels(
        query: String,
        in channels: [IPTVBaseChannel],
        guideByChannel: [String: [IPTVProgramme]],
        now: Date = Date(),
        limit: Int = 40
    ) -> [IPTVBaseChannel] {
        guard limit > 0 else { return [] }
        let playable = channels.filter { $0.streamURL != nil }
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmedQuery.isEmpty else {
            return Array(playable.prefix(limit))
        }

        let tokens = trimmedQuery
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard !tokens.isEmpty else {
            return Array(playable.prefix(limit))
        }

        var scored: [(rank: Int, index: Int, channel: IPTVBaseChannel)] = []
        for (index, channel) in playable.enumerated() {
            let nameLower = channel.name.lowercased()
            let groupLower = channel.group.lowercased()
            let categoryLower = channel.category.lowercased()
            let sourceLower = channel.sourceName.lowercased()
            let currentProgrammeLower = channel.guideLookupKeys()
                .lazy
                .compactMap { guideByChannel[$0] }
                .first(where: { !$0.isEmpty })
                .flatMap { IPTVChannelGuideLookup.currentProgramme(in: $0, at: now)?.title.lowercased() } ?? ""

            let matchesAllTokens = tokens.allSatisfy { token in
                nameLower.contains(token)
                    || groupLower.contains(token)
                    || categoryLower.contains(token)
                    || sourceLower.contains(token)
                    || currentProgrammeLower.contains(token)
            }
            guard matchesAllTokens else { continue }

            let rank: Int
            if nameLower == trimmedQuery {
                rank = 0
            } else if nameLower.hasPrefix(trimmedQuery) {
                rank = 1
            } else if tokens.allSatisfy({ nameLower.contains($0) }) {
                rank = 2
            } else {
                rank = 3
            }
            scored.append((rank: rank, index: index, channel: channel))
        }

        scored.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.index < rhs.index
        }
        return Array(scored.prefix(limit).map(\.channel))
    }
}

actor IPTVSportsHubService {
    static let shared = IPTVSportsHubService()

    private struct CachedLeagueEvents {
        let fetchedAt: Date
        let events: [IPTVSportsEvent]
    }

    private struct CachedGameSummary {
        let fetchedAt: Date
        let summary: IPTVSportsGameSummary
    }

    private let session: URLSession
    private var cachedEventsByLeague: [IPTVSportsLeague: CachedLeagueEvents] = [:]
    private var cachedSummaryByEventID: [String: CachedGameSummary] = [:]
    private static let cacheLifetime: TimeInterval = 2 * 60
    private static let summaryCacheLifetime: TimeInterval = 30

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

    func fetchGameSummary(
        for event: IPTVSportsEvent,
        forceRefresh: Bool = false
    ) async -> IPTVSportsGameSummary? {
        let now = Date()
        if !forceRefresh,
           let cached = cachedSummaryByEventID[event.id],
           now.timeIntervalSince(cached.fetchedAt) < Self.summaryCacheLifetime {
            return cached.summary
        }

        guard let path = event.league.espnPath,
              var components = URLComponents(string: "https://site.api.espn.com/apis/site/v2/sports/\(path)/summary") else {
            return nil
        }
        components.queryItems = [URLQueryItem(name: "event", value: event.espnEventID)]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            return cachedSummaryByEventID[event.id]?.summary
        }

        let summary = IPTVSportsChannelMatcher.parseESPNSummary(
            data: data,
            league: event.league,
            awayAbbrev: event.awayAbbrev,
            homeAbbrev: event.homeAbbrev
        )
        cachedSummaryByEventID[event.id] = CachedGameSummary(fetchedAt: Date(), summary: summary)
        return summary
    }
}
