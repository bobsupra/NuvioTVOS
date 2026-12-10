import Foundation

/// The mark in a poster's corner on a CloudStream extension's titles (`cs3:` ids): its logo,
/// or without one the first letter of its name (`CollectionOriginBadge`), so Search tells
/// which extension a result comes from.
@MainActor
enum CS3Badges {
    /// By the provider key in the id (`CS3IDs.prefix`).
    private static var known: [String: CollectionOriginPresentation] = [:]

    static func badge(for metaID: String) -> CollectionOriginPresentation? {
        guard metaID.hasPrefix("cs3:") else { return nil }
        let parts = metaID.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        let key = String(parts[1])
        if let badge = known[key] { return badge }
        // Read as it is: loading the store here would publish during a view update.
        for scraper in PluginStore.shared.state.scrapers where scraper.cs3 != nil {
            let scraperKey = PluginAddonRegistry.key(for: scraper.id)
            guard known[scraperKey] == nil else { continue }
            known[scraperKey] = presentation(for: scraper)
        }
        return known[key]
    }

    private static func presentation(for scraper: PluginScraperRecord) -> CollectionOriginPresentation {
        let logo = scraper.logo?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CollectionOriginPresentation(
            reference: CollectionOriginReference(collectionID: "cs3", folderID: scraper.id),
            title: scraper.name,
            imageURLs: logo.flatMap { $0.isEmpty ? nil : [$0] } ?? [],
            emoji: nil
        )
    }
}
