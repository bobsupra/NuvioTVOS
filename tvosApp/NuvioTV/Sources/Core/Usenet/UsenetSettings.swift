import Foundation
import Security

/// A Usenet provider saved in Settings. The password lives in Keychain
/// (`UsenetCredentialStore`), never in UserDefaults or exports; it reaches the
/// account only when the profile opts in (`UsenetSettingsSync`).
struct UsenetSavedServer: Codable, Identifiable, Equatable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var host: String
    var port: Int
    var useSSL: Bool
    var username: String
    var connections: Int
    var isEnabled: Bool = true
    /// 1 (first) to 5. Servers with the same priority share the articles; a lower priority
    /// only gets what the higher ones lack. nil in servers saved before there was this
    /// (`UsenetSettings.servers(store:)` fills it in).
    var priority: Int? = nil

    var displayName: String { name.isEmpty ? host : name }

    static let priorities = 1...5

    func config(password: String) -> UsenetServerConfig {
        UsenetServerConfig(
            host: host,
            port: port,
            useSSL: useSSL,
            username: username.isEmpty ? nil : username,
            password: password.isEmpty ? nil : password,
            maxConnections: connections,
            priority: priority.map { min(Self.priorities.upperBound, max(Self.priorities.lowerBound, $0)) }
        )
    }
}

enum UsenetSettings {
    static let serversKey = "nuvio.tv.settings.integrations.usenetServers"
    static let profileKey = "nuvio.tv.settings.integrations.usenetProfile"
    static let preferOwnServersKey = "nuvio.tv.settings.integrations.usenetPreferOwnServers"
    static let speedLimitKey = "nuvio.tv.settings.integrations.usenetSpeedLimit"
    /// Whether this profile keeps its Usenet settings, passwords included, in
    /// the Nuvio account. Absent until chosen on this device.
    static let syncToAccountKey = "nuvio.tv.settings.integrations.usenetSyncToAccount"
    /// Bumped when a password changes, which the server list alone doesn't show,
    /// so the account sync notices.
    static let credentialsRevisionKey = "nuvio.tv.settings.integrations.usenetCredentialsRevision"

    /// The keys whose changes the account sync watches.
    static let syncObservedKeys = [
        serversKey, profileKey, preferOwnServersKey, speedLimitKey, syncToAccountKey, credentialsRevisionKey,
    ]

    /// Nil: never chosen on this device, so the account's copy is left alone.
    static func syncChoice(store: UserDefaults = ProfileSettings.current) -> Bool? {
        store.object(forKey: syncToAccountKey) as? Bool
    }

    static func setSyncChoice(_ value: Bool, store: UserDefaults = ProfileSettings.current) {
        store.set(value, forKey: syncToAccountKey)
    }

    /// Speed cap choices in Mbit/s; 0 means no cap.
    static let speedLimitOptions = [0, 200, 100, 50, 25]

    static func speedLimitMbps(store: UserDefaults = ProfileSettings.current) -> Int {
        let value = store.integer(forKey: speedLimitKey)
        return speedLimitOptions.contains(value) ? value : 0
    }

    static func setSpeedLimitMbps(_ value: Int, store: UserDefaults = ProfileSettings.current) {
        store.set(speedLimitOptions.contains(value) ? value : 0, forKey: speedLimitKey)
    }

    /// Check Availability on Usenet: how many of the stream list's Usenet streams are checked
    /// by themselves when it opens (`UsenetAvailabilityChecker`). Off by default: each check
    /// downloads the stream's NZB, which counts against the indexer's API and download
    /// limits. Kept on this device only.
    static let autoCheckKey = "nuvio.tv.settings.integrations.usenetAutoCheck"
    /// 0: off, -1: all of them.
    static let autoCheckOptions = [0, 3, 5, 10, -1]

    static func autoCheckCount(store: UserDefaults = ProfileSettings.current) -> Int {
        let value = store.integer(forKey: autoCheckKey)
        return autoCheckOptions.contains(value) ? value : 0
    }

    static func setAutoCheckCount(_ value: Int, store: UserDefaults = ProfileSettings.current) {
        store.set(autoCheckOptions.contains(value) ? value : 0, forKey: autoCheckKey)
    }

    /// Played Releases First: Usenet streams that played on these servers lately go before
    /// the add-on's other streams in the list (`UsenetAvailabilityChecker.ordered`). Off by
    /// default; incomplete ones go last either way. Kept on this device only.
    static let playedFirstKey = "nuvio.tv.settings.integrations.usenetPlayedFirst"

    static func playedFirst(store: UserDefaults = ProfileSettings.current) -> Bool {
        store.bool(forKey: playedFirstKey)
    }

    static func setPlayedFirst(_ value: Bool, store: UserDefaults = ProfileSettings.current) {
        store.set(value, forKey: playedFirstKey)
    }

    /// Automatic Usenet Fallback: when an NZB fails during preparation or playback, try up to
    /// 5 following Usenet sources in displayed order (`UsenetFallbackSession`). Off by default.
    static let autoFallbackKey = "nuvio.tv.settings.integrations.usenetAutoFallback"

    static func autoFallback(store: UserDefaults = ProfileSettings.current) -> Bool {
        store.bool(forKey: autoFallbackKey)
    }

    static func setAutoFallback(_ value: Bool, store: UserDefaults = ProfileSettings.current) {
        store.set(value, forKey: autoFallbackKey)
    }

    static let pipelineKey = "nuvio.tv.settings.integrations.usenetPipeline"
    /// Read-ahead requests on one connection at once; 1 is off (the next one goes after the answer).
    static let pipelineOptions = [1, 2, 4]

    static func pipelineDepth(store: UserDefaults = ProfileSettings.current) -> Int {
        let value = store.integer(forKey: pipelineKey)
        return pipelineOptions.contains(value) ? value : 1
    }

    static func setPipelineDepth(_ value: Int, store: UserDefaults = ProfileSettings.current) {
        store.set(pipelineOptions.contains(value) ? value : 1, forKey: pipelineKey)
    }

    /// The saved servers in their saved order. One saved before servers had a priority gets the
    /// priority of its place in the list (the first 1, the second 2, …, 5 at most): until then
    /// each server only filled in what the ones before it lacked, and it still does.
    static func servers(store: UserDefaults = ProfileSettings.current) -> [UsenetSavedServer] {
        guard let data = store.data(forKey: serversKey),
              let servers = try? JSONDecoder().decode([UsenetSavedServer].self, from: data) else { return [] }
        return withPriorities(servers)
    }

    static func withPriorities(_ servers: [UsenetSavedServer]) -> [UsenetSavedServer] {
        servers.enumerated().map { index, server in
            var server = server
            if server.priority == nil {
                server.priority = min(UsenetSavedServer.priorities.upperBound, index + 1)
            }
            return server
        }
    }

    /// The priority a new server starts with: after every saved one (a backup), 1 for the first.
    static func newServerPriority(store: UserDefaults = ProfileSettings.current) -> Int {
        let highest = servers(store: store).compactMap(\.priority).max() ?? 0
        return min(UsenetSavedServer.priorities.upperBound, highest + 1)
    }

    /// Ordered by priority, the saved order within one priority.
    static func byPriority(_ servers: [UsenetSavedServer]) -> [UsenetSavedServer] {
        servers.enumerated()
            .sorted { ($0.element.priority ?? Int.max, $0.offset) < ($1.element.priority ?? Int.max, $1.offset) }
            .map(\.element)
    }

    static func setServers(_ servers: [UsenetSavedServer], store: UserDefaults = ProfileSettings.current) {
        store.set(try? JSONEncoder().encode(servers), forKey: serversKey)
        NotificationCenter.default.post(name: .usenetServersChanged, object: nil)
    }

    static func upsert(_ server: UsenetSavedServer, password: String?, store: UserDefaults = ProfileSettings.current) {
        var all = servers(store: store)
        if let index = all.firstIndex(where: { $0.id == server.id }) {
            all[index] = server
        } else {
            all.append(server)
        }
        if let password {
            UsenetCredentialStore.save(password, forServerID: server.id)
            store.set(store.integer(forKey: credentialsRevisionKey) &+ 1, forKey: credentialsRevisionKey)
        }
        setServers(all, store: store)
    }

    static func remove(_ id: String, store: UserDefaults = ProfileSettings.current) {
        setServers(servers(store: store).filter { $0.id != id }, store: store)
        UsenetCredentialStore.remove(forServerID: id)
    }

    /// The enabled servers from Settings, by priority (the saved order within one).
    static func configuredServers(store: UserDefaults = ProfileSettings.current) -> [UsenetServerConfig] {
        byPriority(servers(store: store)).filter(\.isEnabled).map {
            $0.config(password: UsenetCredentialStore.password(forServerID: $0.id))
        }
    }

    static func profile(store: UserDefaults = ProfileSettings.current) -> UsenetMemoryProfile {
        store.string(forKey: profileKey).flatMap(UsenetMemoryProfile.init(rawValue:)) ?? .balanced
    }

    static func setProfile(_ profile: UsenetMemoryProfile, store: UserDefaults = ProfileSettings.current) {
        store.set(profile.rawValue, forKey: profileKey)
    }

    /// Read Ahead on Disk: on by default; off keeps the read-ahead in memory only (the
    /// performance profile's size).
    static let diskReadAheadKey = "nuvio.tv.settings.integrations.usenetDiskReadAhead"
    static let diskReadAheadSizeKey = "nuvio.tv.settings.integrations.usenetDiskReadAheadSize"
    /// How much of the disk a stream may use, in MB: most of it for reading ahead, the rest
    /// for what was played. The choices, or any size in the range typed in.
    static let diskReadAheadSizeOptions = [512, 1024, 2048, 4096, 8192]
    static let diskReadAheadSizeRangeMB = 256...65_536
    static let defaultDiskReadAheadSizeMB = 1024

    static func diskReadAhead(store: UserDefaults = ProfileSettings.current) -> Bool {
        store.object(forKey: diskReadAheadKey) == nil ? true : store.bool(forKey: diskReadAheadKey)
    }

    static func setDiskReadAhead(_ value: Bool, store: UserDefaults = ProfileSettings.current) {
        store.set(value, forKey: diskReadAheadKey)
    }

    static func diskReadAheadSizeMB(store: UserDefaults = ProfileSettings.current) -> Int {
        let value = store.integer(forKey: diskReadAheadSizeKey)
        return diskReadAheadSizeRangeMB.contains(value) ? value : defaultDiskReadAheadSizeMB
    }

    static func setDiskReadAheadSizeMB(_ value: Int, store: UserDefaults = ProfileSettings.current) {
        store.set(diskReadAheadSizeRangeMB.contains(value) ? value : defaultDiskReadAheadSizeMB, forKey: diskReadAheadSizeKey)
    }

    /// A size typed in GB ("3", "2.5", "2,5") in MB, within the range; nil when it isn't a number.
    static func diskReadAheadSizeMB(typedGB text: String) -> Int? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "GB", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespaces)
        guard let gigabytes = Double(cleaned), gigabytes.isFinite, gigabytes > 0 else { return nil }
        let megabytes = Int((gigabytes * 1024).rounded())
        return min(max(megabytes, diskReadAheadSizeRangeMB.lowerBound), diskReadAheadSizeRangeMB.upperBound)
    }

    /// A size in MB as GB for the field ("2.5").
    static func diskReadAheadGBText(_ megabytes: Int) -> String {
        let gigabytes = Double(megabytes) / 1024
        let rounded = (gigabytes * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    /// The disk a stream may use, nil with Read Ahead on Disk off.
    static func diskReadAheadBytes(store: UserDefaults = ProfileSettings.current) -> Int64? {
        diskReadAhead(store: store) ? Int64(diskReadAheadSizeMB(store: store)) << 20 : nil
    }

    /// When on, your own servers are used even if the add-on sends its own.
    static func prefersOwnServers(store: UserDefaults = ProfileSettings.current) -> Bool {
        store.bool(forKey: preferOwnServersKey)
    }

    static func setPrefersOwnServers(_ value: Bool, store: UserDefaults = ProfileSettings.current) {
        store.set(value, forKey: preferOwnServersKey)
    }

    /// Servers for a stream: the add-on's (unless you prefer your own), then
    /// yours as the fallback for articles the first ones are missing.
    ///
    /// The add-on's servers without a priority come first, each in turn, as they always did.
    /// Those with one (`?priority=N` in their URL) join yours by priority, ahead of yours with
    /// the same one. `UsenetConnectionPool` lets neighbouring servers with the same priority
    /// share the articles.
    static func servers(for spec: UsenetStreamSpec, store: UserDefaults = ProfileSettings.current) -> [UsenetServerConfig] {
        let own = configuredServers(store: store)
        if prefersOwnServers(store: store), !own.isEmpty { return own }
        return merged(addon: spec.servers, own: own)
    }

    static func merged(addon: [UsenetServerConfig], own: [UsenetServerConfig]) -> [UsenetServerConfig] {
        let ownAdded = own.filter { server in
            !addon.contains { $0.host == server.host && $0.username == server.username }
        }
        let ranked = (addon.filter { $0.priority != nil } + ownAdded).enumerated()
            .sorted { ($0.element.priority ?? Int.max, $0.offset) < ($1.element.priority ?? Int.max, $1.offset) }
            .map(\.element)
        return addon.filter { $0.priority == nil } + ranked
    }
}

extension Notification.Name {
    static let usenetServersChanged = Notification.Name("nuvio.usenet.serversChanged")
}

/// Device-local Usenet passwords, one per server per profile (same pattern as
/// `SMBCredentialStore`).
enum UsenetCredentialStore {
    private static let service = "com.nuvio.tv.usenet"

    static func password(forServerID id: String, profileScope: String = ProfileSettings.activeProfileScope) -> String {
        var query = keychainQuery(id, profileScope)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    @discardableResult
    static func save(_ password: String, forServerID id: String, profileScope: String = ProfileSettings.activeProfileScope) -> Bool {
        guard !password.isEmpty else { return remove(forServerID: id, profileScope: profileScope) }
        let data = Data(password.utf8)
        var add = keychainQuery(id, profileScope)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecValueData as String] = data
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            return SecItemUpdate(keychainQuery(id, profileScope) as CFDictionary,
                                 [kSecValueData as String: data] as CFDictionary) == errSecSuccess
        }
        return status == errSecSuccess
    }

    @discardableResult
    static func remove(forServerID id: String, profileScope: String = ProfileSettings.activeProfileScope) -> Bool {
        let status = SecItemDelete(keychainQuery(id, profileScope) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func keychainQuery(_ id: String, _ profileScope: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "\(id).\(profileScope)",
        ]
    }
}
