import Foundation

struct IPTVChannelPreferences: Codable, Equatable, Sendable {
    var hiddenChannelKeys: Set<String> = []
    var customNames: [String: String] = [:]

    static let empty = IPTVChannelPreferences()
}

/// Per-profile channel visibility (hide/unhide) and custom display names.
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
