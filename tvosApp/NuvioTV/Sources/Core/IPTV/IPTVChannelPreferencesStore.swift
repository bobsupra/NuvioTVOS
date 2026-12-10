import Foundation

enum IPTVChannelSortOrder: String, Codable, CaseIterable, Sendable {
    case `default`
    case nameAscending
    case nameDescending

    var shortLabel: String {
        switch self {
        case .default: return L10n.string("iptv_sort_default", fallback: "Default")
        case .nameAscending: return L10n.string("iptv_sort_az", fallback: "A–Z")
        case .nameDescending: return L10n.string("iptv_sort_za", fallback: "Z–A")
        }
    }

    var next: IPTVChannelSortOrder {
        switch self {
        case .default: return .nameAscending
        case .nameAscending: return .nameDescending
        case .nameDescending: return .default
        }
    }
}

struct IPTVChannelPreferences: Codable, Equatable, Sendable {
    var hiddenChannelKeys: Set<String> = []
    var customNames: [String: String] = [:]
    var sortOrder: IPTVChannelSortOrder = .default

    static let empty = IPTVChannelPreferences()

    enum CodingKeys: String, CodingKey {
        case hiddenChannelKeys
        case customNames
        case sortOrder
    }

    init(
        hiddenChannelKeys: Set<String> = [],
        customNames: [String: String] = [:],
        sortOrder: IPTVChannelSortOrder = .default
    ) {
        self.hiddenChannelKeys = hiddenChannelKeys
        self.customNames = customNames
        self.sortOrder = sortOrder
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.hiddenChannelKeys = try container.decodeIfPresent(Set<String>.self, forKey: .hiddenChannelKeys) ?? []
        self.customNames = try container.decodeIfPresent([String: String].self, forKey: .customNames) ?? [:]
        self.sortOrder = try container.decodeIfPresent(IPTVChannelSortOrder.self, forKey: .sortOrder) ?? .default
    }
}

/// Per-profile channel visibility (hide/unhide), sort order, and custom display names.
/// Stored in the profile's `UserDefaults` and keyed by the stable composite
/// channel key (`channel.id`).
enum IPTVChannelPreferencesStore {
    private static let keyPrefix = "iptv.channelPreferences.v1."

    static func load(defaults: UserDefaults, profileID: String) -> IPTVChannelPreferences {
        guard !profileID.isEmpty,
              let data = defaults.data(forKey: key(for: profileID)),
              let decoded = try? JSONDecoder().decode(IPTVChannelPreferences.self, from: data) else {
            return .empty
        }
        return decoded
    }

    @discardableResult
    static func setSortOrder(
        _ sortOrder: IPTVChannelSortOrder,
        defaults: UserDefaults,
        profileID: String
    ) -> IPTVChannelPreferences {
        var prefs = load(defaults: defaults, profileID: profileID)
        prefs.sortOrder = sortOrder
        save(prefs, defaults: defaults, profileID: profileID)
        return prefs
    }

    static func sortedChannels(
        _ channels: [IPTVBaseChannel],
        order: IPTVChannelSortOrder
    ) -> [IPTVBaseChannel] {
        switch order {
        case .default:
            return channels
        case .nameAscending, .nameDescending:
            return channels.sorted { lhs, rhs in
                let comparison = lhs.name.localizedStandardCompare(rhs.name)
                if comparison != .orderedSame {
                    return order == .nameAscending
                        ? (comparison == .orderedAscending)
                        : (comparison == .orderedDescending)
                }
                return lhs.id < rhs.id
            }
        }
    }

    @discardableResult
    static func setHidden(
        _ hidden: Bool,
        channelKey: String,
        defaults: UserDefaults,
        profileID: String
    ) -> IPTVChannelPreferences {
        var prefs = load(defaults: defaults, profileID: profileID)
        if hidden {
            prefs.hiddenChannelKeys.insert(channelKey)
        } else {
            prefs.hiddenChannelKeys.remove(channelKey)
        }
        save(prefs, defaults: defaults, profileID: profileID)
        return prefs
    }

    @discardableResult
    static func unhideAll(defaults: UserDefaults, profileID: String) -> IPTVChannelPreferences {
        var prefs = load(defaults: defaults, profileID: profileID)
        prefs.hiddenChannelKeys.removeAll()
        save(prefs, defaults: defaults, profileID: profileID)
        return prefs
    }

    @discardableResult
    static func rename(
        channelKey: String,
        to newName: String?,
        defaults: UserDefaults,
        profileID: String
    ) -> IPTVChannelPreferences {
        var prefs = load(defaults: defaults, profileID: profileID)
        let trimmed = newName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            prefs.customNames.removeValue(forKey: channelKey)
        } else {
            prefs.customNames[channelKey] = trimmed
        }
        save(prefs, defaults: defaults, profileID: profileID)
        return prefs
    }

    static func displayName(
        for channelKey: String,
        defaultName: String,
        preferences: IPTVChannelPreferences
    ) -> String {
        guard let custom = preferences.customNames[channelKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !custom.isEmpty else {
            return defaultName
        }
        return custom
    }

    static func save(
        _ preferences: IPTVChannelPreferences,
        defaults: UserDefaults,
        profileID: String
    ) {
        guard !profileID.isEmpty else { return }
        if preferences == .empty {
            defaults.removeObject(forKey: key(for: profileID))
            return
        }
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: key(for: profileID))
    }

    static func removeAll(defaults: UserDefaults, profileID: String) {
        guard !profileID.isEmpty else { return }
        defaults.removeObject(forKey: key(for: profileID))
    }

    private static func key(for profileID: String) -> String {
        "\(keyPrefix)\(profileID)"
    }
}
