import Foundation
import Security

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
    case superLig
    case saudiProLeague
    case ufc
    case boxing
    case f1
    case pdcDarts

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
        case .superLig: return "Süper Lig"
        case .saudiProLeague: return "Saudi Pro League"
        case .ufc: return "UFC"
        case .boxing: return "Boxing"
        case .f1: return "F1"
        case .pdcDarts: return "PDC Darts"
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
        case .superLig: return "soccer/tur.1"
        case .saudiProLeague: return "soccer/ksa.1"
        case .ufc: return "mma/ufc"
        case .boxing: return nil
        case .f1: return "racing/f1"
        case .pdcDarts: return nil
        }
    }

    var isSoccer: Bool {
        switch self {
        case .mls, .premierLeague, .championsLeague, .laLiga,
             .serieA, .bundesliga, .superLig, .saudiProLeague:
            return true
        default:
            return false
        }
    }

    var isCombat: Bool {
        self == .ufc || self == .boxing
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

protocol IPTVPDCDartsAPIKeyStorage: Sendable {
    func read(profileID: String) -> String?
    func write(_ apiKey: String, profileID: String)
    func remove(profileID: String)
}

struct IPTVPDCDartsKeychainStorage: IPTVPDCDartsAPIKeyStorage {
    private static let service = "com.nuvio.tv.iptv.pdcDartsAPIKey"

    func read(profileID: String) -> String? {
        guard !profileID.isEmpty else { return nil }
        var query = baseQuery(profileID: profileID)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func write(_ apiKey: String, profileID: String) {
        guard !profileID.isEmpty else { return }
        guard let data = apiKey.data(using: .utf8) else { return }
        let query = baseQuery(profileID: profileID)
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = data
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
    }

    func remove(profileID: String) {
        guard !profileID.isEmpty else { return }
        SecItemDelete(baseQuery(profileID: profileID) as CFDictionary)
    }

    private func baseQuery(profileID: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: profileID]
    }
}

/// Optional per-profile TheSportsDB v2 API key stored in Keychain for PDC Darts live scores.
enum IPTVPDCDartsAPIKeyStore {
    static var defaultStorage: any IPTVPDCDartsAPIKeyStorage = IPTVPDCDartsKeychainStorage()

    static func load(profileID: String, storage: (any IPTVPDCDartsAPIKeyStorage)? = nil) -> String? {
        guard !profileID.isEmpty else { return nil }
        let resolved = storage ?? defaultStorage
        guard let raw = resolved.read(profileID: profileID) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func save(_ apiKey: String, profileID: String, storage: (any IPTVPDCDartsAPIKeyStorage)? = nil) {
        guard !profileID.isEmpty else { return }
        let resolved = storage ?? defaultStorage
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            resolved.remove(profileID: profileID)
        } else {
            resolved.write(trimmed, profileID: profileID)
        }
    }

    static func remove(profileID: String, storage: (any IPTVPDCDartsAPIKeyStorage)? = nil) {
        guard !profileID.isEmpty else { return }
        (storage ?? defaultStorage).remove(profileID: profileID)
    }
}

enum IPTVPDCDartsAPIKeyValidationResult: Equatable, Sendable {
    case valid
    case invalidKey
    case networkError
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
    let artworkURL: URL?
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
        artworkURL: URL? = nil,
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
        self.artworkURL = artworkURL
        self.statusText = statusText
        self.state = state
        self.startDate = startDate
        self.broadcasts = broadcasts
    }

    func updating(
        artworkURL: URL? = nil,
        statusText: String? = nil,
        homeScore: String? = nil,
        awayScore: String? = nil,
        state: State? = nil,
        homeLogoURL: URL? = nil,
        awayLogoURL: URL? = nil
    ) -> IPTVSportsEvent {
        IPTVSportsEvent(
            id: id,
            league: league,
            name: name,
            shortName: shortName,
            homeTeam: homeTeam,
            awayTeam: awayTeam,
            homeAbbrev: homeAbbrev,
            awayAbbrev: awayAbbrev,
            homeScore: homeScore ?? self.homeScore,
            awayScore: awayScore ?? self.awayScore,
            homeLogoURL: homeLogoURL ?? self.homeLogoURL,
            awayLogoURL: awayLogoURL ?? self.awayLogoURL,
            homeColorHex: homeColorHex,
            homeAlternateColorHex: homeAlternateColorHex,
            awayColorHex: awayColorHex,
            awayAlternateColorHex: awayAlternateColorHex,
            artworkURL: artworkURL ?? self.artworkURL,
            statusText: statusText ?? self.statusText,
            state: state ?? self.state,
            startDate: startDate,
            broadcasts: broadcasts
        )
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

struct IPTVSportsFormationPlayer: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let shortName: String
    let jersey: String
    let positionAbbrev: String
    let positionName: String
    let isStarter: Bool
    let formationPlace: Int?
    let subbedIn: Bool
    let subbedOut: Bool
    let subClock: String?
    let goalCount: Int
    let assistCount: Int
    let yellowCards: Int
    let redCards: Int
    let statHighlights: [String]
    /// Normalized pitch coordinates in team's attacking half:
    /// `pitchX` in [0, 1] runs from own goal line (0) to halfway line (1).
    /// `pitchY` in [0, 1] runs from the team's left touchline (0) to right touchline (1).
    let pitchX: Double
    let pitchY: Double
}

struct IPTVSportsTeamFormation: Equatable, Sendable {
    let teamName: String
    let teamAbbrev: String
    let formation: String
    let starters: [IPTVSportsFormationPlayer]
    let substitutes: [IPTVSportsFormationPlayer]
}

struct IPTVSportsGameSummary: Equatable, Sendable {
    let stats: [IPTVSportsStatRow]
    let plays: [IPTVSportsPlayItem]
    let awayFormation: IPTVSportsTeamFormation?
    let homeFormation: IPTVSportsTeamFormation?
    let liveAwayScore: String?
    let liveHomeScore: String?
    let liveStatusText: String?

    init(
        stats: [IPTVSportsStatRow],
        plays: [IPTVSportsPlayItem],
        awayFormation: IPTVSportsTeamFormation? = nil,
        homeFormation: IPTVSportsTeamFormation? = nil,
        liveAwayScore: String?,
        liveHomeScore: String?,
        liveStatusText: String?
    ) {
        self.stats = stats
        self.plays = plays
        self.awayFormation = awayFormation
        self.homeFormation = homeFormation
        self.liveAwayScore = liveAwayScore
        self.liveHomeScore = liveHomeScore
        self.liveStatusText = liveStatusText
    }

    static let empty = IPTVSportsGameSummary(
        stats: [],
        plays: [],
        awayFormation: nil,
        homeFormation: nil,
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
        case .superLig:
            return (RGBColor(red: 0.56, green: 0.12, blue: 0.16), RGBColor(red: 0.20, green: 0.12, blue: 0.18))
        case .saudiProLeague:
            return (RGBColor(red: 0.09, green: 0.40, blue: 0.24), RGBColor(red: 0.10, green: 0.20, blue: 0.24))
        case .ufc:
            return (RGBColor(red: 0.46, green: 0.12, blue: 0.14), RGBColor(red: 0.18, green: 0.14, blue: 0.18))
        case .boxing:
            return (RGBColor(red: 0.52, green: 0.12, blue: 0.20), RGBColor(red: 0.16, green: 0.16, blue: 0.32))
        case .f1:
            return (RGBColor(red: 0.50, green: 0.14, blue: 0.16), RGBColor(red: 0.18, green: 0.16, blue: 0.24))
        case .pdcDarts:
            return (RGBColor(red: 0.10, green: 0.40, blue: 0.22), RGBColor(red: 0.48, green: 0.12, blue: 0.16))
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
            let comp: [String: Any]
            if league == .ufc, competitions.count > 1 {
                let lowerEventName = name.lowercased()
                let titleMatched = competitions.last { candidate in
                    let candidateCompetitors = candidate["competitors"] as? [[String: Any]] ?? []
                    let surnames = candidateCompetitors.compactMap { entry -> String? in
                        let athlete = entry["athlete"] as? [String: Any]
                        let full = ((athlete?["displayName"] as? String) ?? (athlete?["fullName"] as? String) ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        guard let last = wordTokens(full).last, last.count >= 3 else { return nil }
                        return last
                    }
                    return surnames.count >= 2 && surnames.allSatisfy { lowerEventName.contains($0) }
                }
                comp = titleMatched ?? competitions.last ?? [:]
            } else {
                comp = competitions.first ?? [:]
            }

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
            var statusText = (statusType["shortDetail"] as? String)
                ?? (statusType["description"] as? String)
                ?? ""
            if league == .ufc {
                let weightClass = ((comp["type"] as? [String: Any])?["abbreviation"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let lowerStatus = statusText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !weightClass.isEmpty && (lowerStatus.isEmpty || lowerStatus == "scheduled") {
                    statusText = weightClass
                }
            }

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
                if let team = entry["team"] as? [String: Any], !team.isEmpty {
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
                if let athlete = entry["athlete"] as? [String: Any] {
                    let display = (athlete["displayName"] as? String)
                        ?? (athlete["fullName"] as? String)
                        ?? (athlete["shortName"] as? String)
                        ?? fallbackName
                    let shortName = (athlete["shortName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let abbrev = fighterAbbrev(display, fallbackShort: shortName)
                    let athleteID = ((entry["id"] as? String) ?? (athlete["id"] as? String) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let headshotStr = ((athlete["headshot"] as? [String: Any])?["href"] as? String)
                        ?? (!athleteID.isEmpty ? "https://a.espncdn.com/i/headshots/mma/players/full/\(athleteID).png" : nil)
                    let logoURL = headshotStr.flatMap(URL.init(string:))
                    let score: String? = (entry["winner"] as? Bool) == true && state == .final ? "W" : nil
                    return (display, abbrev, score, logoURL, nil, nil)
                }
                return (fallbackName, fallbackAbbrev, nil, nil, nil, nil)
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
            func collectBroadcasts(from competition: [String: Any]) {
                if let geoBroadcasts = competition["geoBroadcasts"] as? [[String: Any]] {
                    for b in geoBroadcasts {
                        if let media = b["media"] as? [String: Any] {
                            appendBroadcast(media["shortName"] as? String)
                        }
                        if let market = b["type"] as? [String: Any], broadcasts.isEmpty {
                            appendBroadcast(market["shortName"] as? String)
                        }
                    }
                }
                if let rawBroadcasts = competition["broadcasts"] as? [[String: Any]] {
                    for b in rawBroadcasts {
                        if let names = b["names"] as? [String] {
                            for n in names { appendBroadcast(n) }
                        }
                        appendBroadcast(b["market"] as? String)
                    }
                }
            }
            collectBroadcasts(from: comp)
            if broadcasts.isEmpty {
                for extraComp in competitions {
                    collectBroadcasts(from: extraComp)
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
            let homeTokenSequences = event.league == .pdcDarts
                ? dartsSearchTokenSequences(for: event.homeTeam, isSingleSide: event.awayTeam.isEmpty)
                : teamSearchTokenSequences(event.homeTeam)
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
                        score += (event.league == .ufc || event.league == .boxing || event.league == .f1 || event.league == .pdcDarts || awayTokenSequences.isEmpty) ? 70 : 35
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
                } else if (matchesHomeChannel || matchesAwayChannel),
                          event.league == .ufc || event.league == .boxing || event.league == .f1 || event.league == .pdcDarts {
                    score += 55
                    guideMatched = true
                }

                let hasNonSportsQualifier = !Set(entry.canonicalTokens).isDisjoint(with: nonSportsChannelQualifiers)
                if event.league == .pdcDarts,
                   !guideMatched,
                   !entry.isEventStream,
                   !hasNonSportsQualifier,
                   !hasConflictingSportTag(
                       league: event.league,
                       channelTokens: entry.canonicalTokens,
                       metadataTokens: entry.metadataTokens
                   ),
                   !Set(entry.rawWordTokens).isDisjoint(with: dartsTags) {
                    score += 60
                    guideMatched = true
                }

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
    private static let soccerTags: Set<String> = [
        "soccer", "epl", "mls", "laliga", "bundesliga", "seriea",
        "ucl", "fifa", "uefa", "superlig", "turkish", "saudi", "spl", "roshn"
    ]
    private static let combatTags: Set<String> = ["ufc", "mma", "boxing", "bellator", "pfl"]
    private static let motorsportTags: Set<String> = ["f1", "formula1", "motorsport", "nascar", "motogp", "indycar", "racing"]
    private static let dartsTags: Set<String> = ["darts", "pdc"]
    private static let otherDisjointSportTags: Set<String> = [
        "cricket", "rugby", "tennis", "golf", "snooker",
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
        if !league.isSoccer && !combined.isDisjoint(with: soccerTags) {
            return true
        }
        if league != .ufc && league != .boxing && !combined.isDisjoint(with: combatTags) {
            return true
        }
        if league != .f1 && !combined.isDisjoint(with: motorsportTags) {
            return true
        }
        if league != .pdcDarts && !combined.isDisjoint(with: dartsTags) {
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

    private static func dartsSearchTokenSequences(for name: String, isSingleSide: Bool) -> [[String]] {
        guard isSingleSide else {
            return teamSearchTokenSequences(name)
        }
        var sequences: [[String]] = []
        var seen = Set<[String]>()
        func appendSequence(_ seq: [String]) {
            guard !seq.isEmpty, seen.insert(seq).inserted else { return }
            sequences.append(seq)
        }

        let words = wordTokens(name)
        appendSequence(words)

        // Strip trailing "round N" / "day N" / "night N" / "session" segments for cleaner EPG matching.
        var core = words
        while core.count > 2 {
            if let last = core.last, last.allSatisfy(\.isNumber) {
                core.removeLast()
                if let prev = core.last, ["round", "day", "night", "session"].contains(prev) {
                    core.removeLast()
                    continue
                }
            }
            break
        }
        appendSequence(core)

        let coreSet = Set(core)
        if coreSet.contains("world") && coreSet.contains("darts") && coreSet.contains("championship") {
            appendSequence(["world", "darts", "championship"])
        }
        if coreSet.contains("premier") && coreSet.contains("league") {
            appendSequence(["premier", "league", "darts"])
        }
        if coreSet.contains("world") && coreSet.contains("matchplay") {
            appendSequence(["world", "matchplay"])
        }
        if coreSet.contains("world") && coreSet.contains("grand") && coreSet.contains("prix") {
            appendSequence(["world", "grand", "prix"])
        }
        if coreSet.contains("grand") && coreSet.contains("slam") {
            appendSequence(["grand", "slam", "of", "darts"])
        }
        appendSequence(["pdc", "darts"])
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
            case .premierLeague, .championsLeague, .laLiga, .serieA, .bundesliga, .mls, .superLig, .saudiProLeague:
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
            case .mlb, .ufc, .boxing, .f1, .pdcDarts, .all:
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

        // 4. Soccer Formations & Lineups
        let formations = league.isSoccer
            ? parseESPNSoccerFormations(
                rosters: root["rosters"] as? [[String: Any]],
                awayAbbrev: awayAbbrev,
                homeAbbrev: homeAbbrev
            )
            : (away: nil, home: nil)

        return IPTVSportsGameSummary(
            stats: statRows,
            plays: orderedPlays,
            awayFormation: formations.away,
            homeFormation: formations.home,
            liveAwayScore: liveAwayScore,
            liveHomeScore: liveHomeScore,
            liveStatusText: liveStatusText
        )
    }

    static func parseESPNSoccerFormations(
        rosters: [[String: Any]]?,
        awayAbbrev: String,
        homeAbbrev: String
    ) -> (away: IPTVSportsTeamFormation?, home: IPTVSportsTeamFormation?) {
        guard let rosters, !rosters.isEmpty else {
            return (nil, nil)
        }

        var awayDict: [String: Any]?
        var homeDict: [String: Any]?
        for rosterDict in rosters {
            let side = (rosterDict["homeAway"] as? String)?.lowercased()
            let abbrev = ((rosterDict["team"] as? [String: Any])?["abbreviation"] as? String ?? "").lowercased()
            if awayDict == nil && (side == "away" || (!awayAbbrev.isEmpty && abbrev == awayAbbrev.lowercased())) {
                awayDict = rosterDict
            } else if homeDict == nil && (side == "home" || (!homeAbbrev.isEmpty && abbrev == homeAbbrev.lowercased())) {
                homeDict = rosterDict
            }
        }
        if awayDict == nil, rosters.indices.contains(0) {
            let candidate = rosters[0]
            let side = (candidate["homeAway"] as? String)?.lowercased()
            if side != "home" { awayDict = candidate }
        }
        if homeDict == nil, rosters.indices.contains(1) {
            let candidate = rosters[1]
            let side = (candidate["homeAway"] as? String)?.lowercased()
            if side != "away" { homeDict = candidate }
        }

        return (
            parseSingleSoccerRoster(awayDict, fallbackAbbrev: awayAbbrev),
            parseSingleSoccerRoster(homeDict, fallbackAbbrev: homeAbbrev)
        )
    }

    private struct RawFormationPlayer {
        let index: Int
        let id: String
        let displayName: String
        let shortName: String
        let jersey: String
        let positionAbbrev: String
        let positionName: String
        let isStarter: Bool
        let formationPlace: Int?
        let subbedIn: Bool
        let subbedOut: Bool
        let subClock: String?
        let goalCount: Int
        let assistCount: Int
        let yellowCards: Int
        let redCards: Int
        let statHighlights: [String]
    }

    private static func parseSingleSoccerRoster(
        _ rosterDict: [String: Any]?,
        fallbackAbbrev: String
    ) -> IPTVSportsTeamFormation? {
        guard let rosterDict,
              let entries = rosterDict["roster"] as? [[String: Any]],
              !entries.isEmpty else {
            return nil
        }

        let teamDict = rosterDict["team"] as? [String: Any]
        let teamName = ((teamDict?["displayName"] as? String) ?? (teamDict?["name"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let teamAbbrevRaw = (teamDict?["abbreviation"] as? String ?? fallbackAbbrev)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let declaredFormation = (rosterDict["formation"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        func parseIntValue(_ raw: Any?) -> Int? {
            if let num = raw as? NSNumber {
                if CFBooleanGetTypeID() == CFGetTypeID(num) { return nil }
                return num.intValue
            }
            if let str = raw as? String {
                return Int(str.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return nil
        }

        var rawStarters: [RawFormationPlayer] = []
        var substitutes: [IPTVSportsFormationPlayer] = []

        for (index, item) in entries.enumerated() {
            let athlete = item["athlete"] as? [String: Any] ?? [:]
            let displayName = ((athlete["displayName"] as? String) ?? (athlete["fullName"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let shortNameRaw = (athlete["shortName"] as? String ?? displayName)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !displayName.isEmpty || !shortNameRaw.isEmpty else { continue }

            let resolvedDisplayName = displayName.isEmpty ? shortNameRaw : displayName
            let resolvedShortName = shortNameRaw.isEmpty ? displayName : shortNameRaw

            let athleteID = (athlete["id"] as? String)
                ?? (athlete["id"] as? NSNumber)?.stringValue
                ?? "\(resolvedShortName)-\(index)"

            let jersey: String
            if let jStr = item["jersey"] as? String {
                jersey = jStr.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let jNum = item["jersey"] as? NSNumber {
                jersey = jNum.stringValue
            } else {
                jersey = ""
            }

            let posDict = item["position"] as? [String: Any] ?? [:]
            let posAbbrev = (posDict["abbreviation"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let posName = ((posDict["displayName"] as? String) ?? (posDict["name"] as? String) ?? posAbbrev)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let isStarter = (item["starter"] as? Bool) ?? false
            let placeParsed = parseIntValue(item["formationPlace"])
            let formationPlace = (placeParsed ?? 0) > 0 ? placeParsed : nil
            let subbedIn = (item["subbedIn"] as? Bool) ?? false
            let subbedOut = (item["subbedOut"] as? Bool) ?? false

            var statsByName: [String: Int] = [:]
            if let statItems = item["stats"] as? [[String: Any]] {
                for stat in statItems {
                    guard let name = stat["name"] as? String else { continue }
                    if let val = stat["value"] as? NSNumber {
                        statsByName[name] = Int(val.doubleValue.rounded())
                    } else if let displayVal = stat["displayValue"] as? String,
                              let parsed = Int(displayVal.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        statsByName[name] = parsed
                    }
                }
            }

            var playGoalCount = 0
            var playAssistCount = 0
            var playYellowCount = 0
            var playRedCount = 0
            var subClock: String?

            if let playerPlays = item["plays"] as? [[String: Any]] {
                for play in playerPlays {
                    let clockText = ((play["clock"] as? [String: Any])?["displayValue"] as? String ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if (play["didScore"] as? Bool) == true && (play["ownGoal"] as? Bool) != true {
                        playGoalCount += 1
                    }
                    if (play["didAssist"] as? Bool) == true {
                        playAssistCount += 1
                    }
                    if (play["yellowCard"] as? Bool) == true {
                        playYellowCount += 1
                    }
                    if (play["redCard"] as? Bool) == true {
                        playRedCount += 1
                    }
                    if (play["substitution"] as? Bool) == true, subClock == nil, !clockText.isEmpty {
                        subClock = clockText
                    }
                }
            }

            let goals = max(statsByName["totalGoals"] ?? 0, playGoalCount)
            let assists = max(statsByName["goalAssists"] ?? 0, playAssistCount)
            let yellows = max(statsByName["yellowCards"] ?? 0, playYellowCount)
            let reds = max(statsByName["redCards"] ?? 0, playRedCount)

            var highlights: [String] = []
            if goals > 0 { highlights.append(goals == 1 ? "1 goal" : "\(goals) goals") }
            if assists > 0 { highlights.append(assists == 1 ? "1 assist" : "\(assists) assists") }
            if let saves = statsByName["saves"], saves > 0 {
                highlights.append(saves == 1 ? "1 save" : "\(saves) saves")
            }
            if let shots = statsByName["totalShots"], shots > 0 {
                let onTarget = statsByName["shotsOnTarget"] ?? 0
                if onTarget > 0 {
                    highlights.append("\(shots) shots (\(onTarget) on target)")
                } else {
                    highlights.append(shots == 1 ? "1 shot" : "\(shots) shots")
                }
            }
            if subbedIn, let subClock {
                highlights.append("Sub in \(subClock)")
            } else if subbedOut, let subClock {
                highlights.append("Sub out \(subClock)")
            }

            let rawPlayer = RawFormationPlayer(
                index: index,
                id: athleteID,
                displayName: resolvedDisplayName,
                shortName: resolvedShortName,
                jersey: jersey,
                positionAbbrev: posAbbrev,
                positionName: posName,
                isStarter: isStarter,
                formationPlace: formationPlace,
                subbedIn: subbedIn,
                subbedOut: subbedOut,
                subClock: subClock,
                goalCount: goals,
                assistCount: assists,
                yellowCards: yellows,
                redCards: reds,
                statHighlights: highlights
            )

            if isStarter {
                rawStarters.append(rawPlayer)
            } else {
                substitutes.append(IPTVSportsFormationPlayer(
                    id: rawPlayer.id,
                    displayName: rawPlayer.displayName,
                    shortName: rawPlayer.shortName,
                    jersey: rawPlayer.jersey,
                    positionAbbrev: rawPlayer.positionAbbrev,
                    positionName: rawPlayer.positionName,
                    isStarter: false,
                    formationPlace: nil,
                    subbedIn: rawPlayer.subbedIn,
                    subbedOut: rawPlayer.subbedOut,
                    subClock: rawPlayer.subClock,
                    goalCount: rawPlayer.goalCount,
                    assistCount: rawPlayer.assistCount,
                    yellowCards: rawPlayer.yellowCards,
                    redCards: rawPlayer.redCards,
                    statHighlights: rawPlayer.statHighlights,
                    pitchX: 0,
                    pitchY: 0
                ))
            }
        }

        guard !rawStarters.isEmpty else { return nil }

        let layoutResult = layoutSoccerStarters(rawStarters, declaredFormation: declaredFormation)
        let sortedSubs = substitutes.sorted { lhs, rhs in
            if lhs.subbedIn != rhs.subbedIn {
                return lhs.subbedIn
            }
            let leftNum = Int(lhs.jersey) ?? Int.max
            let rightNum = Int(rhs.jersey) ?? Int.max
            if leftNum != rightNum { return leftNum < rightNum }
            return lhs.displayName < rhs.displayName
        }

        return IPTVSportsTeamFormation(
            teamName: teamName,
            teamAbbrev: teamAbbrevRaw,
            formation: layoutResult.formationLabel,
            starters: layoutResult.players,
            substitutes: sortedSubs
        )
    }

    private static func soccerPositionDepthRank(_ posAbbrev: String) -> Int {
        let pos = posAbbrev.uppercased()
        if pos == "G" || pos == "GK" { return 0 }
        if ["LB", "RB", "CD", "CD-L", "CD-R", "CB", "LCB", "RCB", "SW", "D", "D-L", "D-R", "LWB", "RWB"].contains(pos) {
            return 10
        }
        if pos.hasPrefix("DM") || pos.hasPrefix("CDM") {
            return 20
        }
        if ["CM", "CM-L", "CM-R", "LCM", "RCM", "LM", "RM", "M", "M-L", "M-R"].contains(pos) {
            return 30
        }
        if pos.hasPrefix("AM") || pos.hasPrefix("CAM") {
            return 40
        }
        if ["F", "CF", "CF-L", "CF-R", "ST", "LF", "RF", "LW", "RW", "LCF", "RCF", "FW"].contains(pos) {
            return 50
        }
        return 35
    }

    private static func soccerPositionLateralRank(_ posAbbrev: String) -> Double {
        let pos = posAbbrev.uppercased()
        if ["LB", "LWB", "LM", "LW", "LF", "AM-L", "AML", "WL"].contains(pos) {
            return -2.0
        }
        if pos.hasSuffix("-L") || pos.hasPrefix("LC") || pos.hasPrefix("LD") {
            return -0.8
        }
        if ["RB", "RWB", "RM", "RW", "RF", "AM-R", "AMR", "WR"].contains(pos) {
            return 2.0
        }
        if pos.hasSuffix("-R") || pos.hasPrefix("RC") || pos.hasPrefix("RD") {
            return 0.8
        }
        return 0.0
    }

    private static func layoutSoccerStarters(
        _ rawStarters: [RawFormationPlayer],
        declaredFormation: String
    ) -> (players: [IPTVSportsFormationPlayer], formationLabel: String) {
        let keepers = rawStarters.filter {
            let p = $0.positionAbbrev.uppercased()
            return p == "G" || p == "GK" || ($0.formationPlace == 1 && soccerPositionDepthRank(p) == 0)
        }
        let goalkeeper = keepers.first ?? rawStarters.min {
            ($0.formationPlace ?? Int.max, $0.index) < ($1.formationPlace ?? Int.max, $1.index)
        }

        let outfield = rawStarters.filter { $0.id != goalkeeper?.id }
            .sorted { lhs, rhs in
                let dL = soccerPositionDepthRank(lhs.positionAbbrev)
                let dR = soccerPositionDepthRank(rhs.positionAbbrev)
                if dL != dR { return dL < dR }
                let latL = soccerPositionLateralRank(lhs.positionAbbrev)
                let latR = soccerPositionLateralRank(rhs.positionAbbrev)
                if latL != latR { return latL < latR }
                let fpL = lhs.formationPlace ?? Int.max
                let fpR = rhs.formationPlace ?? Int.max
                if fpL != fpR { return fpL < fpR }
                return lhs.index < rhs.index
            }

        let parsedCounts = declaredFormation
            .split(separator: "-")
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            .filter { $0 > 0 }

        var lines: [[RawFormationPlayer]] = []
        if !parsedCounts.isEmpty && parsedCounts.reduce(0, +) == outfield.count {
            var cursor = 0
            for count in parsedCounts {
                let end = cursor + count
                lines.append(Array(outfield[cursor..<end]))
                cursor = end
            }
        } else {
            // Infer tactical lines from position depths
            var grouped: [Int: [RawFormationPlayer]] = [:]
            for player in outfield {
                let depth = soccerPositionDepthRank(player.positionAbbrev)
                grouped[depth, default: []].append(player)
            }
            for depth in grouped.keys.sorted() {
                if let group = grouped[depth], !group.isEmpty {
                    lines.append(group)
                }
            }
        }

        let formationLabel = !declaredFormation.isEmpty
            ? declaredFormation
            : lines.map { String($0.count) }.joined(separator: "-")

        var laidOut: [IPTVSportsFormationPlayer] = []
        if let gk = goalkeeper {
            let gkX = lines.count >= 4 ? 0.095 : 0.105
            laidOut.append(IPTVSportsFormationPlayer(
                id: gk.id,
                displayName: gk.displayName,
                shortName: gk.shortName,
                jersey: gk.jersey,
                positionAbbrev: gk.positionAbbrev.isEmpty ? "G" : gk.positionAbbrev,
                positionName: gk.positionName.isEmpty ? "Goalkeeper" : gk.positionName,
                isStarter: true,
                formationPlace: gk.formationPlace,
                subbedIn: gk.subbedIn,
                subbedOut: gk.subbedOut,
                subClock: gk.subClock,
                goalCount: gk.goalCount,
                assistCount: gk.assistCount,
                yellowCards: gk.yellowCards,
                redCards: gk.redCards,
                statHighlights: gk.statHighlights,
                pitchX: gkX,
                pitchY: 0.5
            ))
        }

        let lineCount = lines.count
        let minOutfieldX = lineCount >= 4 ? 0.285 : 0.32
        let maxOutfieldX = 0.87

        for (lineIdx, rawLine) in lines.enumerated() {
            let sortedLine = rawLine.sorted { lhs, rhs in
                let latL = soccerPositionLateralRank(lhs.positionAbbrev)
                let latR = soccerPositionLateralRank(rhs.positionAbbrev)
                if latL != latR { return latL < latR }
                let fpL = lhs.formationPlace ?? Int.max
                let fpR = rhs.formationPlace ?? Int.max
                if fpL != fpR { return fpL < fpR }
                return lhs.index < rhs.index
            }

            let lineX: Double
            if lineCount <= 1 {
                lineX = 0.58
            } else {
                let t = Double(lineIdx) / Double(lineCount - 1)
                lineX = minOutfieldX + t * (maxOutfieldX - minOutfieldX)
            }

            let count = sortedLine.count
            for (slotIdx, player) in sortedLine.enumerated() {
                let y: Double
                if count <= 1 {
                    y = 0.5
                } else {
                    let span = min(0.76, 0.19 * Double(count))
                    let startY = 0.5 - span * 0.5
                    let step = span / Double(count - 1)
                    y = startY + Double(slotIdx) * step
                }

                laidOut.append(IPTVSportsFormationPlayer(
                    id: player.id,
                    displayName: player.displayName,
                    shortName: player.shortName,
                    jersey: player.jersey,
                    positionAbbrev: player.positionAbbrev,
                    positionName: player.positionName,
                    isStarter: true,
                    formationPlace: player.formationPlace,
                    subbedIn: player.subbedIn,
                    subbedOut: player.subbedOut,
                    subClock: player.subClock,
                    goalCount: player.goalCount,
                    assistCount: player.assistCount,
                    yellowCards: player.yellowCards,
                    redCards: player.redCards,
                    statHighlights: player.statHighlights,
                    pitchX: lineX,
                    pitchY: y
                ))
            }
        }

        return (laidOut, formationLabel)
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

    private static let boxingTimestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    private static let boxingDateOnlyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func fighterAbbrev(_ fullName: String, fallbackShort: String? = nil) -> String {
        if let short = fallbackShort?.trimmingCharacters(in: .whitespacesAndNewlines), !short.isEmpty {
            return String(short.prefix(4)).uppercased()
        }
        let words = fullName.split(whereSeparator: { $0.isWhitespace })
        if let last = words.last, !last.isEmpty {
            return String(last.prefix(4)).uppercased()
        }
        return "BOX"
    }

    private static func splitMatchupTitle(_ rawTitle: String) -> (away: String, home: String)? {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for separator in [" vs. ", " vs ", " VS ", " v "] {
            if let range = trimmed.range(of: separator) {
                let left = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    return (left, right)
                }
            }
        }
        return nil
    }

    static func extractTheSportsDBArtworkURL(from rawEvent: [String: Any]) -> URL? {
        // Landscape promo artwork works best in 16:10 hub cards and detail banners.
        for key in ["strThumb", "strFanart", "strBanner", "strSquare", "strPoster"] {
            if let rawString = rawEvent[key] as? String {
                let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty,
                   let url = URL(string: trimmed),
                   let scheme = url.scheme?.lowercased(),
                   scheme == "http" || scheme == "https" {
                    return url
                }
            }
        }
        return nil
    }

    static func parseTheSportsDBBoxing(data: Data) -> [IPTVSportsEvent] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawEvents = root["events"] as? [[String: Any]] else {
            return []
        }

        var events: [IPTVSportsEvent] = []
        events.reserveCapacity(rawEvents.count)

        for raw in rawEvents {
            guard let id = raw["idEvent"] as? String,
                  let name = raw["strEvent"] as? String else { continue }
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { continue }

            let timestampStr = (raw["strTimestamp"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let datePart = (raw["dateEvent"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let timePart = (raw["strTime"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            let startDate: Date = {
                if let timestampStr, !timestampStr.isEmpty {
                    if let parsed = parseESPNDate(timestampStr) ?? boxingTimestampFormatter.date(from: timestampStr) {
                        return parsed
                    }
                }
                if !datePart.isEmpty && !timePart.isEmpty {
                    let combined = "\(datePart)T\(timePart)"
                    if let parsed = boxingTimestampFormatter.date(from: combined) {
                        return parsed
                    }
                }
                if !datePart.isEmpty, let dateOnly = boxingDateOnlyFormatter.date(from: datePart) {
                    return dateOnly.addingTimeInterval(21 * 3600)
                }
                return Date()
            }()

            let statusRaw = ((raw["strStatus"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let statusLower = statusRaw.lowercased()
            let state: IPTVSportsEvent.State
            if ["ft", "aot", "finished", "final", "post"].contains(statusLower) {
                state = .final
            } else if ["live", "in play", "in progress"].contains(statusLower) {
                state = .live
            } else {
                state = .upcoming
            }

            let matchup = splitMatchupTitle(trimmedName)
            let awayName = matchup?.away ?? ""
            let homeName = matchup?.home ?? trimmedName
            let awayAbbrev = awayName.isEmpty ? "" : fighterAbbrev(awayName)
            let homeAbbrev = fighterAbbrev(homeName)

            let artworkURL = extractTheSportsDBArtworkURL(from: raw)

            events.append(IPTVSportsEvent(
                id: "boxing:tsdb:\(id)",
                league: .boxing,
                name: trimmedName,
                shortName: trimmedName,
                homeTeam: homeName,
                awayTeam: awayName,
                homeAbbrev: homeAbbrev,
                awayAbbrev: awayAbbrev,
                homeScore: nil,
                awayScore: nil,
                homeLogoURL: nil,
                awayLogoURL: nil,
                artworkURL: artworkURL,
                statusText: statusRaw,
                state: state,
                startDate: startDate,
                broadcasts: []
            ))
        }
        return events
    }

    private static let dartsSessionHeaderRegex = try? NSRegularExpression(
        pattern: #"^(.*?)\((\d{1,2}):?(\d{2})\s*(GMT|UTC|BST)\)"#,
        options: [.caseInsensitive]
    )

    private static let dartsLeadingNumberRegex = try? NSRegularExpression(
        pattern: #"^\d+\s+"#
    )

    private static let dartsCompletedMatchRegex = try? NSRegularExpression(
        pattern: #"^(.+?)\s+(\d+)\s*[-–:]\s*(\d+)\s+(.+?)(?:\s*\(([^)]+)\))?$"#
    )

    static func parseTheSportsDBPDCDarts(data: Data) -> [IPTVSportsEvent] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawEvents = root["events"] as? [[String: Any]] else {
            return []
        }
        return parseTheSportsDBPDCDartsRawEvents(rawEvents)
    }

    static func parseTheSportsDBPDCDartsPayloads(_ payloads: [Data]) -> [IPTVSportsEvent] {
        var bestByID: [String: [String: Any]] = [:]
        var orderedIDs: [String] = []

        func richnessScore(for raw: [String: Any]) -> Int {
            var score = 0
            let result = (raw["strResult"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !result.isEmpty { score += 4 }
            if extractTheSportsDBArtworkURL(from: raw) != nil { score += 2 }
            let status = (raw["strStatus"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !status.isEmpty { score += 1 }
            let desc = (raw["strDescriptionEN"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !desc.isEmpty { score += 1 }
            return score
        }

        for data in payloads {
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawEvents = root["events"] as? [[String: Any]] else { continue }
            for raw in rawEvents {
                guard isPDCDartsRawEvent(raw),
                      let id = (raw["idEvent"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !id.isEmpty else { continue }
                if let existing = bestByID[id] {
                    if richnessScore(for: raw) > richnessScore(for: existing) {
                        bestByID[id] = raw
                    }
                } else {
                    bestByID[id] = raw
                    orderedIDs.append(id)
                }
            }
        }

        let mergedRaw = orderedIDs.compactMap { bestByID[$0] }
        return parseTheSportsDBPDCDartsRawEvents(mergedRaw)
    }

    private static func isPDCDartsRawEvent(_ raw: [String: Any]) -> Bool {
        let leagueID = (raw["idLeague"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if leagueID == "4554" { return true }
        let leagueName = (raw["strLeague"] as? String)?.lowercased() ?? ""
        return leagueID.isEmpty && leagueName.contains("pdc")
    }

    private static func parseTheSportsDBPDCDartsRawEvents(_ rawEvents: [[String: Any]]) -> [IPTVSportsEvent] {
        var events: [IPTVSportsEvent] = []
        events.reserveCapacity(rawEvents.count)

        for raw in rawEvents {
            guard isPDCDartsRawEvent(raw),
                  let id = (raw["idEvent"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty,
                  let name = raw["strEvent"] as? String else { continue }
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { continue }

            let timestampStr = (raw["strTimestamp"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let datePart = (raw["dateEvent"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let timePart = (raw["strTime"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let dateOnly = datePart.isEmpty ? nil : boxingDateOnlyFormatter.date(from: datePart)
            let hasExplicitTime = !timePart.isEmpty && timePart != "00:00:00"

            let startDate: Date = {
                if hasExplicitTime {
                    if let timestampStr, !timestampStr.isEmpty,
                       let parsed = parseESPNDate(timestampStr) ?? boxingTimestampFormatter.date(from: timestampStr) {
                        return parsed
                    }
                    if !datePart.isEmpty,
                       let parsed = boxingTimestampFormatter.date(from: "\(datePart)T\(timePart)") {
                        return parsed
                    }
                }
                if let dateOnly {
                    return dateOnly.addingTimeInterval(12.5 * 3600)
                }
                if let timestampStr, !timestampStr.isEmpty,
                   let parsed = parseESPNDate(timestampStr) ?? boxingTimestampFormatter.date(from: timestampStr) {
                    return parsed
                }
                return Date()
            }()

            let statusRaw = ((raw["strStatus"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let statusLower = statusRaw.lowercased()
            let parentState: IPTVSportsEvent.State
            if ["ft", "aot", "finished", "final", "post"].contains(statusLower) {
                parentState = .final
            } else if ["live", "in play", "in progress"].contains(statusLower) {
                parentState = .live
            } else {
                parentState = .upcoming
            }

            let venue = ((raw["strVenue"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let artworkURL = extractTheSportsDBArtworkURL(from: raw)
            let leagueBadgeURL: URL? = {
                guard let rawBadge = (raw["strLeagueBadge"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawBadge.isEmpty,
                      let url = URL(string: rawBadge),
                      let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https" else {
                    return nil
                }
                return url
            }()

            let rawResult = (raw["strResult"] as? String) ?? ""
            let sessionMatches = parsePDCDartsSessionMatches(
                from: rawResult,
                parentID: id,
                parentName: trimmedName,
                parentDateOnly: dateOnly,
                fallbackStartDate: startDate,
                parentState: parentState,
                artworkURL: artworkURL
            )

            if !sessionMatches.isEmpty {
                events.append(contentsOf: sessionMatches)
            } else {
                let fallbackStatus = !statusRaw.isEmpty ? statusRaw : venue
                events.append(IPTVSportsEvent(
                    id: "pdcDarts:tsdb:\(id)",
                    league: .pdcDarts,
                    name: trimmedName,
                    shortName: trimmedName,
                    homeTeam: trimmedName,
                    awayTeam: "",
                    homeAbbrev: "PDC",
                    awayAbbrev: "",
                    homeScore: nil,
                    awayScore: nil,
                    homeLogoURL: leagueBadgeURL,
                    awayLogoURL: nil,
                    artworkURL: artworkURL,
                    statusText: fallbackStatus,
                    state: parentState,
                    startDate: startDate,
                    broadcasts: []
                ))
            }
        }
        return events
    }

    private static func parsePDCDartsSessionMatches(
        from rawResult: String,
        parentID: String,
        parentName: String,
        parentDateOnly: Date?,
        fallbackStartDate: Date,
        parentState: IPTVSportsEvent.State,
        artworkURL: URL?
    ) -> [IPTVSportsEvent] {
        let lines = rawResult
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return [] }

        var matches: [IPTVSportsEvent] = []
        var currentSessionLabel = ""
        var currentSessionStart = fallbackStartDate
        var matchIndex = 0

        for line in lines {
            if let regex = dartsSessionHeaderRegex,
               let headerMatch = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let labelRange = Range(headerMatch.range(at: 1), in: line),
               let hourRange = Range(headerMatch.range(at: 2), in: line),
               let minuteRange = Range(headerMatch.range(at: 3), in: line),
               let tzRange = Range(headerMatch.range(at: 4), in: line),
               let hour = Int(line[hourRange]),
               let minute = Int(line[minuteRange]),
               (0..<24).contains(hour),
               (0..<60).contains(minute) {
                currentSessionLabel = String(line[labelRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if let parentDateOnly {
                    let tz = line[tzRange].uppercased()
                    let offsetHours = tz == "BST" ? -1 : 0
                    currentSessionStart = parentDateOnly.addingTimeInterval(Double((hour + offsetHours) * 3600 + minute * 60))
                }
                continue
            }

            let cleanedLine: String
            if let regex = dartsLeadingNumberRegex {
                cleanedLine = regex.stringByReplacingMatches(
                    in: line,
                    range: NSRange(line.startIndex..., in: line),
                    withTemplate: ""
                ).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                cleanedLine = line
            }

            if let regex = dartsCompletedMatchRegex,
               let resultMatch = regex.firstMatch(in: cleanedLine, range: NSRange(cleanedLine.startIndex..., in: cleanedLine)),
               let leftRange = Range(resultMatch.range(at: 1), in: cleanedLine),
               let leftScoreRange = Range(resultMatch.range(at: 2), in: cleanedLine),
               let rightScoreRange = Range(resultMatch.range(at: 3), in: cleanedLine),
               let rightRange = Range(resultMatch.range(at: 4), in: cleanedLine) {
                let playerA = String(cleanedLine[leftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                let scoreA = String(cleanedLine[leftScoreRange])
                let scoreB = String(cleanedLine[rightScoreRange])
                let playerB = String(cleanedLine[rightRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                let breakdown: String? = {
                    guard resultMatch.range(at: 5).location != NSNotFound,
                          let range = Range(resultMatch.range(at: 5), in: cleanedLine) else { return nil }
                    let trimmed = String(cleanedLine[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                }()
                guard !playerA.isEmpty, !playerB.isEmpty else { continue }
                matchIndex += 1
                let matchName = "\(playerA) vs \(playerB)"
                matches.append(IPTVSportsEvent(
                    id: "pdcDarts:tsdb:\(parentID):m\(matchIndex)",
                    league: .pdcDarts,
                    name: matchName,
                    shortName: matchName,
                    homeTeam: playerB,
                    awayTeam: playerA,
                    homeAbbrev: fighterAbbrev(playerB),
                    awayAbbrev: fighterAbbrev(playerA),
                    homeScore: scoreB,
                    awayScore: scoreA,
                    homeLogoURL: nil,
                    awayLogoURL: nil,
                    artworkURL: artworkURL,
                    statusText: breakdown ?? "Final",
                    state: .final,
                    startDate: currentSessionStart,
                    broadcasts: []
                ))
                continue
            }

            if let matchup = splitMatchupTitle(cleanedLine) {
                matchIndex += 1
                let matchName = "\(matchup.away) vs \(matchup.home)"
                let status = currentSessionLabel.isEmpty ? parentName : currentSessionLabel
                matches.append(IPTVSportsEvent(
                    id: "pdcDarts:tsdb:\(parentID):m\(matchIndex)",
                    league: .pdcDarts,
                    name: matchName,
                    shortName: matchName,
                    homeTeam: matchup.home,
                    awayTeam: matchup.away,
                    homeAbbrev: fighterAbbrev(matchup.home),
                    awayAbbrev: fighterAbbrev(matchup.away),
                    homeScore: nil,
                    awayScore: nil,
                    homeLogoURL: nil,
                    awayLogoURL: nil,
                    artworkURL: artworkURL,
                    statusText: status,
                    state: parentState,
                    startDate: currentSessionStart,
                    broadcasts: []
                ))
            }
        }
        return matches
    }

    static func parseTheSportsDBV2PDCDartsLivescores(data: Data) -> [IPTVSportsEvent] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawItems = (root["livescore"] as? [[String: Any]]) ?? (root["events"] as? [[String: Any]]) else {
            return []
        }

        func stringifiedScore(_ raw: Any?) -> String? {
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

        func validHTTPURL(_ raw: Any?) -> URL? {
            guard let str = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !str.isEmpty,
                  let url = URL(string: str),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                return nil
            }
            return url
        }

        var events: [IPTVSportsEvent] = []
        events.reserveCapacity(rawItems.count)

        for raw in rawItems {
            guard isPDCDartsRawEvent(raw) else { continue }
            let rawID = (raw["idEvent"] as? String)
                ?? (raw["idEvent"] as? NSNumber)?.stringValue
                ?? (raw["idLiveScore"] as? String)
                ?? (raw["idLiveScore"] as? NSNumber)?.stringValue
                ?? ""
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { continue }

            let rawEventName = ((raw["strEvent"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawHomeTeam = ((raw["strHomeTeam"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawAwayTeam = ((raw["strAwayTeam"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            let homeTeam: String
            let awayTeam: String
            if !rawHomeTeam.isEmpty || !rawAwayTeam.isEmpty {
                homeTeam = rawHomeTeam.isEmpty ? rawEventName : rawHomeTeam
                awayTeam = rawAwayTeam
            } else if let matchup = splitMatchupTitle(rawEventName) {
                awayTeam = matchup.away
                homeTeam = matchup.home
            } else {
                homeTeam = rawEventName
                awayTeam = ""
            }
            guard !homeTeam.isEmpty || !awayTeam.isEmpty else { continue }

            let displayName = !rawEventName.isEmpty
                ? rawEventName
                : (awayTeam.isEmpty ? homeTeam : "\(awayTeam) vs \(homeTeam)")

            let datePart = ((raw["dateEvent"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let timePart = (((raw["strEventTime"] as? String) ?? (raw["strTime"] as? String)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let timestampStr = ((raw["strTimestamp"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let startDate: Date = {
                if !timestampStr.isEmpty,
                   let parsed = parseESPNDate(timestampStr) ?? boxingTimestampFormatter.date(from: timestampStr) {
                    return parsed
                }
                if !datePart.isEmpty && !timePart.isEmpty && timePart != "00:00:00",
                   let parsed = boxingTimestampFormatter.date(from: "\(datePart)T\(timePart)") {
                    return parsed
                }
                if !datePart.isEmpty, let dateOnly = boxingDateOnlyFormatter.date(from: datePart) {
                    return dateOnly.addingTimeInterval(12.5 * 3600)
                }
                return Date()
            }()

            let statusRaw = ((raw["strStatus"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let progressRaw = ((raw["strProgress"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let statusLower = statusRaw.lowercased()
            let state: IPTVSportsEvent.State
            if ["ft", "aot", "finished", "final", "post", "completed", "ended"].contains(statusLower) {
                state = .final
            } else if ["ns", "not started", "scheduled", "pre"].contains(statusLower) {
                state = .upcoming
            } else {
                state = .live
            }

            let statusText: String = {
                if !progressRaw.isEmpty { return progressRaw }
                if !statusRaw.isEmpty { return statusRaw }
                return state == .live ? "LIVE" : ""
            }()

            events.append(IPTVSportsEvent(
                id: "pdcDarts:tsdbv2:\(id)",
                league: .pdcDarts,
                name: displayName,
                shortName: displayName,
                homeTeam: homeTeam,
                awayTeam: awayTeam,
                homeAbbrev: awayTeam.isEmpty ? "PDC" : fighterAbbrev(homeTeam),
                awayAbbrev: awayTeam.isEmpty ? "" : fighterAbbrev(awayTeam),
                homeScore: stringifiedScore(raw["intHomeScore"]),
                awayScore: stringifiedScore(raw["intAwayScore"]),
                homeLogoURL: validHTTPURL(raw["strHomeTeamBadge"]) ?? validHTTPURL(raw["strLeagueBadge"]),
                awayLogoURL: validHTTPURL(raw["strAwayTeamBadge"]),
                artworkURL: extractTheSportsDBArtworkURL(from: raw),
                statusText: statusText,
                state: state,
                startDate: startDate,
                broadcasts: []
            ))
        }
        return events
    }

    static func mergePDCDartsEvents(
        schedule: [IPTVSportsEvent],
        live: [IPTVSportsEvent]
    ) -> [IPTVSportsEvent] {
        guard !live.isEmpty else { return schedule }

        func matchupKey(for event: IPTVSportsEvent) -> String? {
            guard !event.awayTeam.isEmpty, !event.homeTeam.isEmpty else { return nil }
            let a = wordTokens(event.awayTeam).joined(separator: " ")
            let b = wordTokens(event.homeTeam).joined(separator: " ")
            guard !a.isEmpty, !b.isEmpty else { return nil }
            return [a, b].sorted().joined(separator: "|")
        }

        var merged = schedule
        var indexByID: [String: Int] = [:]
        var indexByMatchup: [String: Int] = [:]
        for (idx, event) in merged.enumerated() {
            indexByID[event.id] = idx
            if let key = matchupKey(for: event) {
                indexByMatchup[key] = idx
            }
        }

        var unmatchedLive: [IPTVSportsEvent] = []
        for liveEvent in live {
            let matchIndex = indexByID[liveEvent.id]
                ?? matchupKey(for: liveEvent).flatMap { indexByMatchup[$0] }
            if let matchIndex {
                let existing = merged[matchIndex]
                merged[matchIndex] = liveEvent.updating(
                    artworkURL: liveEvent.artworkURL ?? existing.artworkURL,
                    statusText: liveEvent.statusText.isEmpty ? existing.statusText : liveEvent.statusText,
                    homeScore: liveEvent.homeScore ?? existing.homeScore,
                    awayScore: liveEvent.awayScore ?? existing.awayScore,
                    state: liveEvent.state,
                    homeLogoURL: liveEvent.homeLogoURL ?? existing.homeLogoURL,
                    awayLogoURL: liveEvent.awayLogoURL ?? existing.awayLogoURL
                )
            } else {
                unmatchedLive.append(liveEvent)
            }
        }

        return unmatchedLive + merged
    }

    static func parseOpenBoxingScheduled(data: Data) -> [IPTVSportsEvent] {
        guard let rawBouts = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }

        func extractBoxer(_ boxerDict: [String: Any]?) -> (full: String, short: String?)? {
            guard let boxerDict else { return nil }
            if let nameDict = boxerDict["name"] as? [String: Any] {
                let first = (nameDict["first"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let last = (nameDict["last"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let short = (nameDict["short"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let full = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
                return full.isEmpty ? nil : (full, short)
            }
            if let full = (boxerDict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !full.isEmpty {
                return (full, nil)
            }
            return nil
        }

        var events: [IPTVSportsEvent] = []
        events.reserveCapacity(rawBouts.count)

        for bout in rawBouts {
            guard let boutID = (bout["boutId"] as? NSNumber)?.intValue,
                  let boxers = bout["boxers"] as? [String: Any],
                  let boxerA = extractBoxer(boxers["boxerA"] as? [String: Any]),
                  let boxerB = extractBoxer(boxers["boxerB"] as? [String: Any]) else {
                continue
            }

            let dateStr = (bout["date"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let startDate = boxingDateOnlyFormatter.date(from: dateStr)?.addingTimeInterval(21 * 3600) ?? Date()

            let statusRaw = (bout["status"] as? String ?? "SCHEDULED").trimmingCharacters(in: .whitespacesAndNewlines)
            let state: IPTVSportsEvent.State
            switch statusRaw.uppercased() {
            case "LIVE", "IN_PROGRESS": state = .live
            case "COMPLETED", "FINISHED", "FINAL": state = .final
            default: state = .upcoming
            }

            let weightClass = ((bout["weight"] as? [String: Any])?["class"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let titleOrg = ((bout["titles"] as? [[String: Any]])?.first?["org"] as? [String: Any])?["name"] as? [String: Any]
            let orgShort = ((titleOrg?["short"] as? String) ?? (titleOrg?["abbreviation"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let statusText = [orgShort, weightClass].filter { !$0.isEmpty }.joined(separator: " · ")

            let name = "\(boxerA.full) vs \(boxerB.full)"
            events.append(IPTVSportsEvent(
                id: "boxing:ob:\(boutID)",
                league: .boxing,
                name: name,
                shortName: name,
                homeTeam: boxerB.full,
                awayTeam: boxerA.full,
                homeAbbrev: fighterAbbrev(boxerB.full, fallbackShort: boxerB.short),
                awayAbbrev: fighterAbbrev(boxerA.full, fallbackShort: boxerA.short),
                homeScore: nil,
                awayScore: nil,
                homeLogoURL: nil,
                awayLogoURL: nil,
                statusText: statusText,
                state: state,
                startDate: startDate,
                broadcasts: []
            ))
        }
        return events
    }

    static func mergeBoxingEvents(
        tsdb: [IPTVSportsEvent],
        openBoxing: [IPTVSportsEvent]
    ) -> [IPTVSportsEvent] {
        func matchupSignature(_ event: IPTVSportsEvent) -> String {
            let day = boxingDateOnlyFormatter.string(from: event.startDate)
            let awayKey = wordTokens(event.awayTeam).last ?? ""
            let homeKey = wordTokens(event.homeTeam).last ?? ""
            let sortedPair = [awayKey, homeKey].sorted().joined(separator: "|")
            return "\(day)#\(sortedPair)"
        }

        var merged: [IPTVSportsEvent] = []
        merged.reserveCapacity(tsdb.count + openBoxing.count)

        var obBySignature: [String: IPTVSportsEvent] = [:]
        for event in openBoxing {
            let sig = matchupSignature(event)
            if obBySignature[sig] == nil {
                obBySignature[sig] = event
            }
        }

        var seenSignatures = Set<String>()
        for event in tsdb {
            let sig = matchupSignature(event)
            seenSignatures.insert(sig)
            let normalizedStatus = event.statusText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if (normalizedStatus.isEmpty || normalizedStatus == "ns" || normalizedStatus == "not started"),
               let openBout = obBySignature[sig],
               !openBout.statusText.isEmpty {
                merged.append(event.updating(statusText: openBout.statusText))
            } else {
                merged.append(event)
            }
        }
        for event in openBoxing {
            if seenSignatures.insert(matchupSignature(event)).inserted {
                merged.append(event)
            }
        }
        return merged
    }

    static func enrichUFCEvents(
        _ events: [IPTVSportsEvent],
        tsdbData: Data?,
        newsData: Data?
    ) -> [IPTVSportsEvent] {
        guard !events.isEmpty else { return events }

        struct TSDBArtworkCandidate {
            let titleTokens: Set<String>
            let dayString: String
            let artworkURL: URL
        }

        struct NewsArtworkCandidate {
            let headlineTokens: Set<String>
            let imageURL: URL
        }

        var tsdbCandidates: [TSDBArtworkCandidate] = []
        if let tsdbData,
           let root = try? JSONSerialization.jsonObject(with: tsdbData) as? [String: Any],
           let rawEvents = root["events"] as? [[String: Any]] {
            for raw in rawEvents {
                guard let name = raw["strEvent"] as? String,
                      let artURL = extractTheSportsDBArtworkURL(from: raw) else { continue }
                let tokens = Set(wordTokens(name))
                let day = (raw["dateEvent"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                tsdbCandidates.append(TSDBArtworkCandidate(titleTokens: tokens, dayString: day, artworkURL: artURL))
            }
        }

        var newsCandidates: [NewsArtworkCandidate] = []
        if let newsData,
           let root = try? JSONSerialization.jsonObject(with: newsData) as? [String: Any],
           let articles = root["articles"] as? [[String: Any]] {
            for article in articles {
                guard let images = article["images"] as? [[String: Any]] else { continue }
                let imageURL = images.compactMap { img -> URL? in
                    guard let raw = img["url"] as? String else { return nil }
                    return URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))
                }.first
                guard let imageURL else { continue }
                let headline = (article["headline"] as? String ?? "") + " " + (article["description"] as? String ?? "")
                let tokens = Set(wordTokens(headline))
                if !tokens.isEmpty {
                    newsCandidates.append(NewsArtworkCandidate(headlineTokens: tokens, imageURL: imageURL))
                }
            }
        }

        return events.map { event in
            guard event.artworkURL == nil else { return event }
            let awaySurname = wordTokens(event.awayTeam).last
            let homeSurname = wordTokens(event.homeTeam).last
            let eventDay = boxingDateOnlyFormatter.string(from: event.startDate)
            let fighterSurnames = [awaySurname, homeSurname].compactMap { $0 }.filter { $0.count >= 3 }
            let eventTitleTokens = Set(wordTokens(event.name))
            let ufcNumbers = Set(eventTitleTokens.filter { $0.allSatisfy(\.isNumber) && $0.count >= 2 })

            // 1. Check TSDB official promotional poster / thumb / fanart
            if !tsdbCandidates.isEmpty {
                if let match = tsdbCandidates.first(where: { candidate in
                    let fighterMatch = !fighterSurnames.isEmpty && fighterSurnames.allSatisfy { candidate.titleTokens.contains($0) }
                    let ppvNumberMatch = !ufcNumbers.isEmpty && candidate.titleTokens.contains("ufc") && !candidate.titleTokens.isDisjoint(with: ufcNumbers)
                    let sameDay = candidate.dayString == eventDay
                    return fighterMatch || ppvNumberMatch || (sameDay && !candidate.titleTokens.intersection(eventTitleTokens).subtracting(["ufc", "fight", "night", "vs"]).isEmpty)
                }) {
                    return event.updating(artworkURL: match.artworkURL)
                }
            }

            // 2. Fallback to ESPN UFC News 16:9 promo/preview photo mentioning both main event fighters or numbered PPV
            if !newsCandidates.isEmpty {
                if let match = newsCandidates.first(where: { candidate in
                    let fighterMatch = fighterSurnames.count >= 2 && fighterSurnames.allSatisfy { candidate.headlineTokens.contains($0) }
                    let ppvMatch = !ufcNumbers.isEmpty && candidate.headlineTokens.contains("ufc") && !candidate.headlineTokens.isDisjoint(with: ufcNumbers)
                    return fighterMatch || ppvMatch
                }) {
                    return event.updating(artworkURL: match.imageURL)
                }
            }

            return event
        }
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
        pdcDartsAPIKey: String? = nil,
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
                        if league == .boxing {
                            return (.boxing, await Self.fetchBoxingEvents(using: session))
                        }
                        if league == .ufc {
                            return (.ufc, await Self.fetchUFCEvents(using: session))
                        }
                        if league == .pdcDarts {
                            return (.pdcDarts, await Self.fetchPDCDartsEvents(using: session, apiKey: pdcDartsAPIKey))
                        }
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

    private static func fetchBoxingEvents(using session: URLSession) async -> [IPTVSportsEvent]? {
        async let tsdbData: Data? = {
            guard let url = URL(string: "https://www.thesportsdb.com/api/v1/json/123/eventsnextleague.php?id=4445") else {
                return nil
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return nil
            }
            return data
        }()

        async let openBoxingData: Data? = {
            guard let url = URL(string: "https://openboxing.org/api/bouts/scheduled/index.json") else {
                return nil
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return nil
            }
            return data
        }()

        let (resolvedTSDB, resolvedOpenBoxing) = await (tsdbData, openBoxingData)
        guard resolvedTSDB != nil || resolvedOpenBoxing != nil else { return nil }

        let tsdbEvents = resolvedTSDB.map(IPTVSportsChannelMatcher.parseTheSportsDBBoxing(data:)) ?? []
        let obEvents = resolvedOpenBoxing.map(IPTVSportsChannelMatcher.parseOpenBoxingScheduled(data:)) ?? []
        return IPTVSportsChannelMatcher.mergeBoxingEvents(tsdb: tsdbEvents, openBoxing: obEvents)
    }

    private static func fetchUFCEvents(using session: URLSession) async -> [IPTVSportsEvent]? {
        async let scoreboardData: Data? = {
            guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/mma/ufc/scoreboard") else {
                return nil
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return nil
            }
            return data
        }()

        async let newsData: Data? = {
            guard let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/mma/ufc/news?limit=25") else {
                return nil
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return nil
            }
            return data
        }()

        async let tsdbData: Data? = {
            guard let url = URL(string: "https://www.thesportsdb.com/api/v1/json/123/eventsnextleague.php?id=4443") else {
                return nil
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return nil
            }
            return data
        }()

        guard let resolvedScoreboard = await scoreboardData else { return nil }
        let baseEvents = IPTVSportsChannelMatcher.parseESPNScoreboard(data: resolvedScoreboard, league: .ufc)
        let (resolvedNews, resolvedTSDB) = await (newsData, tsdbData)
        return IPTVSportsChannelMatcher.enrichUFCEvents(
            baseEvents,
            tsdbData: resolvedTSDB,
            newsData: resolvedNews
        )
    }

    private static let dartsDayQueryFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    func invalidateCache(for league: IPTVSportsLeague) {
        cachedEventsByLeague.removeValue(forKey: league)
    }

    func validateTheSportsDBV2APIKey(_ apiKey: String) async -> IPTVPDCDartsAPIKeyValidationResult {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: "https://www.thesportsdb.com/api/v2/json/livescore/darts") else {
            return .invalidKey
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
        request.setValue(trimmed, forHTTPHeaderField: "X-API-KEY")
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            return .networkError
        }
        if (200..<300).contains(http.statusCode) {
            return .valid
        }
        if http.statusCode == 400 || http.statusCode == 401 || http.statusCode == 403 {
            return .invalidKey
        }
        return .networkError
    }

    private static func fetchPDCDartsEvents(using session: URLSession, apiKey: String? = nil) async -> [IPTVSportsEvent]? {
        var urls: [URL] = []
        if let nextURL = URL(string: "https://www.thesportsdb.com/api/v1/json/123/eventsnextleague.php?id=4554") {
            urls.append(nextURL)
        }
        let today = Date()
        for dayOffset in 0..<7 {
            let date = today.addingTimeInterval(Double(dayOffset) * 86_400)
            let dayString = dartsDayQueryFormatter.string(from: date)
            if let dayURL = URL(string: "https://www.thesportsdb.com/api/v1/json/123/eventsday.php?d=\(dayString)&s=Darts") {
                urls.append(dayURL)
            }
        }
        guard !urls.isEmpty else { return nil }

        let trimmedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        async let liveData: Data? = {
            guard let trimmedKey, !trimmedKey.isEmpty,
                  let liveURL = URL(string: "https://www.thesportsdb.com/api/v2/json/livescore/darts") else {
                return nil
            }
            var request = URLRequest(url: liveURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
            request.setValue(trimmedKey, forHTTPHeaderField: "X-API-KEY")
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return nil
            }
            return data
        }()

        var payloads: [Data] = []
        await withTaskGroup(of: Data?.self) { group in
            let maxConcurrent = 3
            var nextIdx = 0

            func enqueue(_ url: URL) {
                group.addTask {
                    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                    request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
                    guard let (data, response) = try? await session.data(for: request),
                          let http = response as? HTTPURLResponse,
                          (200..<300).contains(http.statusCode) else {
                        return nil
                    }
                    return data
                }
            }

            while nextIdx < min(urls.count, maxConcurrent) {
                enqueue(urls[nextIdx])
                nextIdx += 1
            }

            while let maybeData = await group.next() {
                if let maybeData {
                    payloads.append(maybeData)
                }
                if nextIdx < urls.count {
                    enqueue(urls[nextIdx])
                    nextIdx += 1
                }
            }
        }

        let resolvedLive = await liveData
        guard !payloads.isEmpty || resolvedLive != nil else { return nil }
        let scheduleEvents = IPTVSportsChannelMatcher.parseTheSportsDBPDCDartsPayloads(payloads)
        let liveEvents = resolvedLive.map(IPTVSportsChannelMatcher.parseTheSportsDBV2PDCDartsLivescores(data:)) ?? []
        return IPTVSportsChannelMatcher.mergePDCDartsEvents(schedule: scheduleEvents, live: liveEvents)
    }
}
