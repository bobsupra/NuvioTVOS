import Foundation
import Security

/// One Plex Media Server added to the active profile. Servers come from the
/// signed-in account (plex.tv resources), never from a typed URL, so the base
/// URL here is just the last address that answered and is re-resolved on every
/// connect. Tokens live in `PlexCredentialStore`.
struct PlexServerConfig: Codable, Identifiable, Equatable {
    /// The server's machine identifier.
    let id: String
    var displayName: String
    /// Last reachable base URL, used when plex.tv can't be reached.
    var baseURLString: String
    var isOwned: Bool
    var selectedLibraryIDs: [String]
    var lastSyncDate: Date?
    var lastSyncTitleCount: Int?
    var syncAutomatically: Bool
    /// When watch state was last read from the server (Unix seconds).
    var watchStateReadAt: Int64?
    /// Each synced library's change marker at its last sync.
    var libraryChangeMarkers: [String: String]?
    /// When a sync last started, whether or not it finished. Automatic syncs
    /// count from here too, so a sync that fails waits the usual interval
    /// instead of running again on the next stream list.
    var lastSyncAttemptDate: Date?
    /// Libraries too large to sync (past what was left of the global
    /// `PlexClient.syncItemLimit`) by id, with the item count the server reported, or 0 when it
    /// didn't say. A stream list asks the server about its title instead.
    var oversizedLibraries: [String: Int]?
    /// User explicitly disconnected/disabled this server; prevents auto-connect and sync.
    var isDisabled: Bool = false
    /// User explicitly modified library selections; prevents auto-picking all video libraries.
    var hasCustomizedLibraries: Bool = false

    private enum CodingKeys: String, CodingKey {
        case id, displayName, baseURLString, isOwned, selectedLibraryIDs
        case lastSyncDate, lastSyncTitleCount, syncAutomatically
        case watchStateReadAt, libraryChangeMarkers, lastSyncAttemptDate, oversizedLibraries
        case isDisabled, hasCustomizedLibraries
    }

    init(
        id: String,
        displayName: String,
        baseURLString: String = "",
        isOwned: Bool = true,
        selectedLibraryIDs: [String] = [],
        lastSyncDate: Date? = nil,
        lastSyncTitleCount: Int? = nil,
        syncAutomatically: Bool = true,
        isDisabled: Bool = false,
        hasCustomizedLibraries: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.baseURLString = baseURLString
        self.isOwned = isOwned
        self.selectedLibraryIDs = selectedLibraryIDs
        self.lastSyncDate = lastSyncDate
        self.lastSyncTitleCount = lastSyncTitleCount
        self.syncAutomatically = syncAutomatically
        self.isDisabled = isDisabled
        self.hasCustomizedLibraries = hasCustomizedLibraries
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        baseURLString = try container.decode(String.self, forKey: .baseURLString)
        isOwned = try container.decode(Bool.self, forKey: .isOwned)
        selectedLibraryIDs = try container.decode([String].self, forKey: .selectedLibraryIDs)
        lastSyncDate = try container.decodeIfPresent(Date.self, forKey: .lastSyncDate)
        lastSyncTitleCount = try container.decodeIfPresent(Int.self, forKey: .lastSyncTitleCount)
        syncAutomatically = try container.decode(Bool.self, forKey: .syncAutomatically)
        watchStateReadAt = try container.decodeIfPresent(Int64.self, forKey: .watchStateReadAt)
        libraryChangeMarkers = try container.decodeIfPresent([String: String].self, forKey: .libraryChangeMarkers)
        lastSyncAttemptDate = try container.decodeIfPresent(Date.self, forKey: .lastSyncAttemptDate)
        oversizedLibraries = try container.decodeIfPresent([String: Int].self, forKey: .oversizedLibraries)
        isDisabled = try container.decodeIfPresent(Bool.self, forKey: .isDisabled) ?? false
        hasCustomizedLibraries = try container.decodeIfPresent(Bool.self, forKey: .hasCustomizedLibraries) ?? false
    }

    var baseURL: URL? {
        baseURLString.isEmpty ? nil : URL(string: baseURLString)
    }

    /// This server with the address and the sync state of `here`, this Apple TV's own copy. Without
    /// one, it has not synced here. With no library picked, the date stays: it says they were unpicked.
    func keepingSyncState(of here: PlexServerConfig?) -> PlexServerConfig {
        var kept = self
        kept.baseURLString = here?.baseURLString ?? baseURLString
        kept.lastSyncDate = here?.lastSyncDate ?? (selectedLibraryIDs.isEmpty ? lastSyncDate : nil)
        kept.lastSyncTitleCount = here?.lastSyncTitleCount
        kept.watchStateReadAt = here?.watchStateReadAt
        kept.libraryChangeMarkers = here?.libraryChangeMarkers
        kept.lastSyncAttemptDate = here?.lastSyncAttemptDate
        kept.oversizedLibraries = here?.oversizedLibraries
        return kept
    }
}

/// The Plex account and its servers for the active profile, stored the same way
/// as `JellyfinServerStore`: a profile-scoped JSON blob plus a notification.
@MainActor
final class PlexServerStore: ObservableObject {
    static let shared = PlexServerStore()

    static let changedNotification = Notification.Name("nuvio.tv.plex.servers.changed")

    @Published private(set) var servers: [PlexServerConfig] = []
    @Published private(set) var removedServerIDs: Set<String> = []
    @Published private(set) var accountName: String?

    private init() {
        reload()
    }

    var isSignedIn: Bool {
        !PlexCredentialStore.accountToken().isEmpty
    }

    func reload() {
        ProfileSettings.keepOwnServers(from: SettingsKey.plexServers, under: SettingsKey.plexServersHere)
        servers = Self.loadServers()
        removedServerIDs = Self.loadRemovedServerIDs()
        accountName = ProfileSettings.current.string(forKey: SettingsKey.plexAccountName)
    }

    /// Re-reads the account and its servers when a settings sync wrote others under this store.
    func reloadIfChanged() {
        if Self.loadServers() != servers
            || ProfileSettings.current.string(forKey: SettingsKey.plexAccountName) != accountName { reload() }
    }

    func server(id: String) -> PlexServerConfig? {
        servers.first { $0.id == id }
    }

    /// A fresh sign-in: `token` is the account owner's, and also the one in use
    /// until a Plex Home user is chosen.
    func signedIn(name: String, token: String) {
        PlexCredentialStore.saveOwnerToken(token)
        setAccount(name: name, token: token)
    }

    /// The token and name in use: the owner's, or a Plex Home user's.
    func setAccount(name: String, token: String) {
        PlexCredentialStore.saveAccountToken(token)
        ProfileSettings.current.set(name, forKey: SettingsKey.plexAccountName)
        accountName = name
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    /// Adds servers the account can reach and refreshes names and tokens of
    /// ones already added, keeping each server's library choices. Starts from the
    /// stored list, like every change here: a settings sync may have just written it.
    /// Servers the user explicitly deleted are skipped so they aren't resurrected.
    func merge(_ resources: [PlexResource]) {
        var updated = Self.loadServers()
        for resource in resources {
            if removedServerIDs.contains(resource.clientIdentifier) { continue }
            if let token = resource.accessToken, !token.isEmpty {
                PlexCredentialStore.save(token, forServerID: resource.clientIdentifier)
            }
            if let index = updated.firstIndex(where: { $0.id == resource.clientIdentifier }) {
                updated[index].displayName = resource.name
                updated[index].isOwned = resource.isOwned
            } else {
                updated.append(PlexServerConfig(
                    id: resource.clientIdentifier,
                    displayName: resource.name,
                    isOwned: resource.isOwned
                ))
            }
        }
        persist(updated)
    }

    func upsert(_ server: PlexServerConfig) {
        if removedServerIDs.remove(server.id) != nil {
            persistRemovedServerIDs(removedServerIDs)
        }
        var updated = Self.loadServers()
        if let index = updated.firstIndex(where: { $0.id == server.id }) {
            updated[index] = server
        } else {
            updated.append(server)
        }
        persist(updated)
    }

    func remove(_ serverID: String) {
        removedServerIDs.insert(serverID)
        persistRemovedServerIDs(removedServerIDs)
        persist(Self.loadServers().filter { $0.id != serverID })
        PlexCredentialStore.remove(forServerID: serverID)
        PlexLibraryIndex.shared.removeAll(forServerID: serverID)
        PlexCollectionStore.shared.removeAll(forServerID: serverID)
    }

    /// Forgets the account, every server, and every synced title.
    func signOut() {
        for server in servers {
            PlexCredentialStore.remove(forServerID: server.id)
            PlexLibraryIndex.shared.removeAll(forServerID: server.id)
            PlexCollectionStore.shared.removeAll(forServerID: server.id)
        }
        PlexCredentialStore.removeAccountToken()
        PlexCredentialStore.removeOwnerToken()
        ProfileSettings.current.removeObject(forKey: SettingsKey.plexAccountName)
        ProfileSettings.current.removeObject(forKey: SettingsKey.plexRemovedServerIDs)
        removedServerIDs = []
        accountName = nil
        persist([])
    }

    private func persist(_ servers: [PlexServerConfig]) {
        self.servers = servers
        if let data = try? JSONEncoder().encode(servers) {
            ProfileSettings.current.set(data, forKey: SettingsKey.plexServers)
            ProfileSettings.current.set(data, forKey: SettingsKey.plexServersHere)
        }
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    private func persistRemovedServerIDs(_ ids: Set<String>) {
        if ids.isEmpty {
            ProfileSettings.current.removeObject(forKey: SettingsKey.plexRemovedServerIDs)
        } else if let data = try? JSONEncoder().encode(Array(ids).sorted()) {
            ProfileSettings.current.set(data, forKey: SettingsKey.plexRemovedServerIDs)
        }
    }

    nonisolated static func loadServers(in settings: UserDefaults = ProfileSettings.current) -> [PlexServerConfig] {
        guard let data = settings.data(forKey: SettingsKey.plexServers),
              let servers = try? JSONDecoder().decode([PlexServerConfig].self, from: data) else { return [] }
        guard let dataHere = settings.data(forKey: SettingsKey.plexServersHere),
              let here = try? JSONDecoder().decode([PlexServerConfig].self, from: dataHere) else { return servers }
        return servers.map { server in server.keepingSyncState(of: here.first { $0.id == server.id }) }
    }

    nonisolated static func loadRemovedServerIDs(in settings: UserDefaults = ProfileSettings.current) -> Set<String> {
        guard let data = settings.data(forKey: SettingsKey.plexRemovedServerIDs),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }
}

/// Device-local Plex tokens per profile, kept in Keychain like Jellyfin's and
/// never included in profile copies, sync payloads, or bug reports.
enum PlexCredentialStore {
    private static let service = "com.nuvio.tv.plex"
    private static let accountKey = "account"
    private static let lock = NSLock()
    private static var cachedValues: [String: String] = [:]
    private static var missingAccounts: Set<String> = []

    static func accountToken(profileScope: String = ProfileSettings.activeProfileScope) -> String {
        read(account: "\(accountKey).\(profileScope)") ?? ""
    }

    static func saveAccountToken(_ token: String, profileScope: String = ProfileSettings.activeProfileScope) {
        write(token, account: "\(accountKey).\(profileScope)")
    }

    static func removeAccountToken(profileScope: String = ProfileSettings.activeProfileScope) {
        delete(account: "\(accountKey).\(profileScope)")
    }

    /// The token from sign-in itself, needed to switch between Plex Home
    /// users. Falls back to the account token for sign-ins made before Plex
    /// Home support.
    static func ownerToken(profileScope: String = ProfileSettings.activeProfileScope) -> String {
        if let token = read(account: "owner.\(profileScope)"), !token.isEmpty { return token }
        return accountToken(profileScope: profileScope)
    }

    static func saveOwnerToken(_ token: String, profileScope: String = ProfileSettings.activeProfileScope) {
        write(token, account: "owner.\(profileScope)")
    }

    static func removeOwnerToken(profileScope: String = ProfileSettings.activeProfileScope) {
        delete(account: "owner.\(profileScope)")
    }

    /// The server's own token, falling back to the account token (the same
    /// value for servers the account owns).
    static func token(forServerID serverID: String, profileScope: String = ProfileSettings.activeProfileScope) -> String {
        if let token = read(account: "server.\(serverID).\(profileScope)"), !token.isEmpty {
            return token
        }
        return accountToken(profileScope: profileScope)
    }

    static func save(_ token: String, forServerID serverID: String, profileScope: String = ProfileSettings.activeProfileScope) {
        write(token, account: "server.\(serverID).\(profileScope)")
    }

    static func remove(forServerID serverID: String, profileScope: String = ProfileSettings.activeProfileScope) {
        delete(account: "server.\(serverID).\(profileScope)")
    }

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private static func read(account: String) -> String? {
        if let cached = lock.withLock({ () -> String?? in
            if let value = cachedValues[account] { return .some(value) }
            if missingAccounts.contains(account) { return .some(nil) }
            return nil
        }) {
            return cached
        }
        var request = query(account)
        request[kSecReturnData as String] = kCFBooleanTrue
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound {
            lock.withLock {
                cachedValues.removeValue(forKey: account)
                missingAccounts.insert(account)
            }
            return nil
        }
        guard status == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        lock.withLock {
            cachedValues[account] = value
            missingAccounts.remove(account)
        }
        return value
    }

    private static func write(_ value: String, account: String) {
        guard !value.isEmpty else {
            delete(account: account)
            return
        }
        let data = Data(value.utf8)
        var add = query(account)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecValueData as String] = data
        let status = SecItemAdd(add as CFDictionary, nil)
        let succeeded: Bool
        if status == errSecDuplicateItem {
            succeeded = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess
        } else {
            succeeded = status == errSecSuccess
        }
        if succeeded {
            lock.withLock {
                cachedValues[account] = value
                missingAccounts.remove(account)
            }
        }
    }

    private static func delete(account: String) {
        let status = SecItemDelete(query(account) as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            lock.withLock {
                cachedValues.removeValue(forKey: account)
                missingAccounts.insert(account)
            }
        }
    }
}
