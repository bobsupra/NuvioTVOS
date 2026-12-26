import Foundation

/// The plugin that searches Usenet indexers for streams, so that the Usenet settings can add it
/// without typing its address. It stays an ordinary plugin: updated and removed on the Plugins page.
enum UsenetDirectPlugin {
    static let manifestURL = "https://raw.githubusercontent.com/david325345/nuvio-plugins/main/manifest.json"
    static let scraperID = "usenet-direct"

    /// The installed one, from whichever repository; one that is on goes first.
    static func installed(in scrapers: [PluginScraperRecord]) -> PluginScraperRecord? {
        let all = scrapers.filter { $0.scraperID == scraperID }
        return all.first { $0.enabled && $0.manifestEnabled } ?? all.first
    }

    /// Whether Nuvio asks it for streams.
    static func isOn(_ scraper: PluginScraperRecord, pluginsEnabled: Bool) -> Bool {
        pluginsEnabled && scraper.enabled && scraper.manifestEnabled
    }

    /// Adds the repository at `address`, unless the plugin is there already, and turns it and plugins on.
    /// A repository without the plugin is left out again.
    @MainActor
    static func install(from address: String = manifestURL) async throws -> PluginScraperRecord {
        let store = PluginStore.shared
        store.ensureLoaded()
        if installed(in: store.state.scrapers) == nil {
            let before = Set(store.repositories.map(\.manifestURL))
            let added = try await store.addRepository(address).manifestURL
            if installed(in: store.state.scrapers) == nil {
                if !before.contains(added) { store.removeRepository(added) }
                throw PluginStoreError.download("Usenet Direct isn't in the repository at this address.")
            }
        }
        guard let scraper = installed(in: store.state.scrapers) else { throw PluginStoreError.noSupportedScrapers }
        if !scraper.enabled { store.setScraperEnabled(scraper.id, enabled: true) }
        if !store.state.pluginsEnabled { store.setPluginsEnabled(true) }
        return installed(in: store.state.scrapers) ?? scraper
    }
}
