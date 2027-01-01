import Foundation

/// Configured Jellyfin servers for the active profile. Mirrors
/// `SMBServerStore`'s UserDefaults-JSON-blob pattern: small, profile-scoped,
/// notification-driven so Settings and Home can react without a shared timer.
@MainActor
final class JellyfinServerStore: ObservableObject {
    static let shared = JellyfinServerStore()

    static let changedNotification = Notification.Name("nuvio.tv.jellyfin.servers.changed")

    @Published private(set) var servers: [JellyfinServerConfig] = []

    private init() {
        reload()
    }

    /// Re-reads from the active profile's store. Call after a profile switch.
    func reload() {
        ProfileSettings.keepOwnServers(from: SettingsKey.jellyfinServers, under: SettingsKey.jellyfinServersHere)
        servers = Self.load()
    }

    /// Re-reads the list when a settings sync wrote another one under this store.
    func reloadIfChanged() {
        if Self.load() != servers { reload() }
    }

    func server(id: String) -> JellyfinServerConfig? {
        servers.first { $0.id == id }
    }

    /// Starts from the stored list, like every change here: a settings sync may have just written it.
    func upsert(_ server: JellyfinServerConfig) {
        var updated = Self.load()
        if let index = updated.firstIndex(where: { $0.id == server.id }) {
            updated[index] = server
        } else {
            updated.append(server)
        }
        persist(updated)
    }

    func remove(_ serverID: String) {
        var updated = Self.load()
        updated.removeAll { $0.id == serverID }
        persist(updated)
        JellyfinCredentialStore.remove(forServerID: serverID)
        JellyfinLibraryIndex.shared.removeAll(forServerID: serverID)
        // An interrupted sync leaves its checkpoint and listing pages behind.
        JellyfinSyncCheckpoints.remove(profileID: ProfileSettings.activeProfileID ?? "default", serverID: serverID)
    }

    private func persist(_ servers: [JellyfinServerConfig]) {
        self.servers = servers
        guard let data = try? JSONEncoder().encode(servers) else { return }
        ProfileSettings.current.set(data, forKey: SettingsKey.jellyfinServers)
        ProfileSettings.current.set(data, forKey: SettingsKey.jellyfinServersHere)
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    private static func load() -> [JellyfinServerConfig] {
        guard let data = ProfileSettings.current.data(forKey: SettingsKey.jellyfinServers),
              let servers = try? JSONDecoder().decode([JellyfinServerConfig].self, from: data) else { return [] }
        guard let dataHere = ProfileSettings.current.data(forKey: SettingsKey.jellyfinServersHere),
              let here = try? JSONDecoder().decode([JellyfinServerConfig].self, from: dataHere) else { return servers }
        return servers.map { server in server.keepingSyncState(of: here.first { $0.id == server.id }) }
    }
}
