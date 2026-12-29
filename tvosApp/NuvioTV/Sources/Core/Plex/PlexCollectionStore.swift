import Foundation

/// A personal Plex collection selected by the user for the Home Screen.
struct PlexHomeCollectionConfig: Codable, Identifiable, Equatable, Sendable {
    var id: String { Self.configID(serverID: serverID, ratingKey: ratingKey) }
    let serverID: String
    let ratingKey: String
    let libraryID: String
    var libraryName: String
    /// Title reported by Plex Media Server.
    var plexTitle: String
    /// Optional user-defined row title on Nuvio Home.
    var customTitle: String?
    var key: String?
    var thumb: String?
    var art: String?
    var smart: Bool
    var subtype: String?
    var isEnabledOnHome: Bool
    var lastKnownChangeMarker: String?
    var lastLibraryChangeMarker: String?
    var lastSyncDate: Date?
    var itemCount: Int?

    static func configID(serverID: String, ratingKey: String) -> String {
        "\(serverID):\(ratingKey)"
    }

    var homeSectionID: String {
        TVHomeSection.plexCollectionId(serverID: serverID, ratingKey: ratingKey)
    }

    var displayTitle: String {
        let trimmed = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? plexTitle : trimmed
    }

    init(
        serverID: String,
        ratingKey: String,
        libraryID: String,
        libraryName: String,
        plexTitle: String,
        customTitle: String? = nil,
        key: String? = nil,
        thumb: String? = nil,
        art: String? = nil,
        smart: Bool = false,
        subtype: String? = nil,
        isEnabledOnHome: Bool = true,
        lastKnownChangeMarker: String? = nil,
        lastLibraryChangeMarker: String? = nil,
        lastSyncDate: Date? = nil,
        itemCount: Int? = nil
    ) {
        self.serverID = serverID
        self.ratingKey = ratingKey
        self.libraryID = libraryID
        self.libraryName = libraryName
        self.plexTitle = plexTitle
        self.customTitle = customTitle
        self.key = key
        self.thumb = thumb
        self.art = art
        self.smart = smart
        self.subtype = subtype
        self.isEnabledOnHome = isEnabledOnHome
        self.lastKnownChangeMarker = lastKnownChangeMarker
        self.lastLibraryChangeMarker = lastLibraryChangeMarker
        self.lastSyncDate = lastSyncDate
        self.itemCount = itemCount
    }

    private enum CodingKeys: String, CodingKey {
        case serverID, ratingKey, libraryID, libraryName, plexTitle, customTitle
        case key, thumb, art, smart, subtype, isEnabledOnHome
        case lastKnownChangeMarker, lastLibraryChangeMarker, lastSyncDate, itemCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serverID = try c.decode(String.self, forKey: .serverID)
        ratingKey = try c.decode(String.self, forKey: .ratingKey)
        libraryID = try c.decode(String.self, forKey: .libraryID)
        libraryName = try c.decode(String.self, forKey: .libraryName)
        plexTitle = try c.decode(String.self, forKey: .plexTitle)
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        thumb = try c.decodeIfPresent(String.self, forKey: .thumb)
        art = try c.decodeIfPresent(String.self, forKey: .art)
        smart = try c.decodeIfPresent(Bool.self, forKey: .smart) ?? false
        subtype = try c.decodeIfPresent(String.self, forKey: .subtype)
        isEnabledOnHome = try c.decodeIfPresent(Bool.self, forKey: .isEnabledOnHome) ?? true
        lastKnownChangeMarker = try c.decodeIfPresent(String.self, forKey: .lastKnownChangeMarker)
        lastLibraryChangeMarker = try c.decodeIfPresent(String.self, forKey: .lastLibraryChangeMarker)
        lastSyncDate = try c.decodeIfPresent(Date.self, forKey: .lastSyncDate)
        itemCount = try c.decodeIfPresent(Int.self, forKey: .itemCount)
    }
}

/// Persists personal Plex collections pinned to Home (configuration, custom
/// titles, ordering) and their synced items per profile.
@MainActor
final class PlexCollectionStore: ObservableObject {
    static let shared = PlexCollectionStore()

    nonisolated static let changedNotification = Notification.Name("nuvio.tv.plex.collections.changed")

    @Published private(set) var collections: [PlexHomeCollectionConfig] = []
    @Published private(set) var itemsByCollectionID: [String: [PlexIndexedTitle]] = [:]

    private var externalChangeObserver: NSObjectProtocol?

    private init() {
        reload()
        externalChangeObserver = NotificationCenter.default.addObserver(
            forName: Self.changedNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard (note.object as? String) != "PlexCollectionStore.shared" else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.reloadCollectionsOnly()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.reloadCollectionsOnly()
                }
            }
        }
    }

    deinit {
        if let externalChangeObserver {
            NotificationCenter.default.removeObserver(externalChangeObserver)
        }
    }

    func reload() {
        Self.waitForPendingWrites()
        collections = Self.loadCollections()
        itemsByCollectionID = Self.loadItems()
    }

    /// Re-reads the list when a settings sync wrote another one under this store. The items come
    /// with it: a profile may have just been picked, and the ones held belong to the last one.
    func reloadIfChanged() {
        let latest = storedCollections()
        guard latest != collections else { return }
        Self.waitForPendingWrites()
        itemsByCollectionID = Self.loadItems()
        collections = latest
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    /// The stored list, where every change here starts: a settings sync may have just written it.
    /// The markers and the date say what this Apple TV has cached, so they stay its own.
    private func storedCollections() -> [PlexHomeCollectionConfig] {
        Self.loadCollections().map { stored in
            guard let held = config(forID: stored.id) else { return stored }
            var merged = stored
            merged.lastKnownChangeMarker = held.lastKnownChangeMarker
            merged.lastLibraryChangeMarker = held.lastLibraryChangeMarker
            merged.lastSyncDate = held.lastSyncDate
            return merged
        }
    }

    private func reloadCollectionsOnly() {
        let latest = storedCollections()
        let activeIDs = Set(latest.map(\.id))
        let staleItemIDs = Set(itemsByCollectionID.keys).subtracting(activeIDs)
        if !staleItemIDs.isEmpty {
            var updatedItems = itemsByCollectionID
            for id in staleItemIDs { updatedItems.removeValue(forKey: id) }
            persistItems(updatedItems)
        }
        if collections != latest {
            collections = latest
        }
    }

    // MARK: - Queries

    func contains(serverID: String, ratingKey: String) -> Bool {
        let id = PlexHomeCollectionConfig.configID(serverID: serverID, ratingKey: ratingKey)
        return collections.contains { $0.id == id }
    }

    func config(forID id: String) -> PlexHomeCollectionConfig? {
        collections.first { $0.id == id }
    }

    func config(forSectionID sectionID: String) -> PlexHomeCollectionConfig? {
        guard let id = Self.configID(fromSectionID: sectionID) else { return nil }
        return config(forID: id)
    }

    func isEnabledOnHome(sectionID: String) -> Bool {
        config(forSectionID: sectionID)?.isEnabledOnHome ?? false
    }

    func items(forID id: String) -> [PlexIndexedTitle] {
        itemsByCollectionID[id] ?? []
    }

    func allIndexedTitles() -> [PlexIndexedTitle] {
        collections.flatMap { itemsByCollectionID[$0.id] ?? [] }
    }

    nonisolated static func configID(fromSectionID sectionID: String) -> String? {
        guard sectionID.hasPrefix(TVHomeSection.plexCollectionIdPrefix) else { return nil }
        let suffix = String(sectionID.dropFirst(TVHomeSection.plexCollectionIdPrefix.count))
        return suffix.isEmpty ? nil : suffix
    }

    nonisolated static func addonDisplayName(serverName: String?) -> String {
        let trimmed = serverName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed.caseInsensitiveCompare("Plex") == .orderedSame {
            return "Plex"
        }
        return "Plex · \(trimmed)"
    }

    // MARK: - Mutations

    func add(_ collection: PlexCollection, serverID: String) {
        var updated = storedCollections()
        let id = PlexHomeCollectionConfig.configID(serverID: serverID, ratingKey: collection.ratingKey)
        let sectionID = TVHomeSection.plexCollectionId(serverID: serverID, ratingKey: collection.ratingKey)
        TVHomeCatalogOrder.clearDeletedFlag(forSectionID: sectionID)

        if let index = updated.firstIndex(where: { $0.id == id }) {
            updated[index].libraryName = collection.libraryName
            updated[index].plexTitle = collection.title
            updated[index].key = collection.key
            updated[index].thumb = collection.thumb
            updated[index].art = collection.art
            updated[index].smart = collection.smart
            updated[index].subtype = collection.subtype
            updated[index].isEnabledOnHome = true
            if updated[index].itemCount == nil {
                updated[index].itemCount = collection.childCount
            }
        } else {
            updated.append(PlexHomeCollectionConfig(
                serverID: serverID,
                ratingKey: collection.ratingKey,
                libraryID: collection.libraryID,
                libraryName: collection.libraryName,
                plexTitle: collection.title,
                key: collection.key,
                thumb: collection.thumb,
                art: collection.art,
                smart: collection.smart,
                subtype: collection.subtype,
                isEnabledOnHome: true,
                itemCount: collection.childCount
            ))
        }
        persistCollections(updated, notifyOrder: true)
    }

    func remove(serverID: String, ratingKey: String) {
        remove(id: PlexHomeCollectionConfig.configID(serverID: serverID, ratingKey: ratingKey))
    }

    func remove(id: String) {
        let updatedConfigs = storedCollections().filter { $0.id != id }
        var updatedItems = itemsByCollectionID
        let itemsChanged = updatedItems.removeValue(forKey: id) != nil
        guard updatedConfigs != collections || itemsChanged else { return }
        if itemsChanged {
            persistItems(updatedItems)
        }
        persistCollections(updatedConfigs, notifyOrder: true)
    }

    func removeBySectionID(_ sectionID: String) {
        guard let id = Self.configID(fromSectionID: sectionID) else { return }
        remove(id: id)
    }

    func removeAll(forServerID serverID: String) {
        let removedIDs = Set(collections.filter { $0.serverID == serverID }.map(\.id))
        let updatedConfigs = storedCollections().filter { $0.serverID != serverID }
        var updatedItems = itemsByCollectionID
        var itemsChanged = false
        for id in removedIDs {
            if updatedItems.removeValue(forKey: id) != nil { itemsChanged = true }
        }
        for key in Array(updatedItems.keys) where key.hasPrefix("\(serverID):") {
            updatedItems.removeValue(forKey: key)
            itemsChanged = true
        }
        guard updatedConfigs != collections || itemsChanged else { return }
        if itemsChanged {
            persistItems(updatedItems)
        }
        persistCollections(updatedConfigs, notifyOrder: true)
    }

    func clearItems(forServerID serverID: String) {
        var updatedConfigs = storedCollections()
        var configsChanged = false
        for index in updatedConfigs.indices where updatedConfigs[index].serverID == serverID {
            updatedConfigs[index].lastKnownChangeMarker = nil
            updatedConfigs[index].lastLibraryChangeMarker = nil
            updatedConfigs[index].lastSyncDate = nil
            configsChanged = true
        }
        var updatedItems = itemsByCollectionID
        var itemsChanged = false
        for key in Array(updatedItems.keys) where key.hasPrefix("\(serverID):") {
            updatedItems.removeValue(forKey: key)
            itemsChanged = true
        }
        if itemsChanged {
            persistItems(updatedItems)
        }
        if configsChanged {
            persistCollections(updatedConfigs, notifyOrder: false)
        }
    }

    func setCustomTitle(_ customTitle: String?, forID id: String) {
        var updated = storedCollections()
        guard let index = updated.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        guard updated[index].customTitle != normalized else { return }
        updated[index].customTitle = normalized
        persistCollections(updated, notifyOrder: true)
        NotificationCenter.default.post(name: TVHomeCatalogOrder.snapshotChangedNotification, object: nil)
    }

    func setCustomTitle(_ customTitle: String?, forSectionID sectionID: String) {
        guard let id = Self.configID(fromSectionID: sectionID) else { return }
        setCustomTitle(customTitle, forID: id)
    }

    func setEnabledOnHome(_ enabled: Bool, forID id: String) {
        var updated = storedCollections()
        guard let index = updated.firstIndex(where: { $0.id == id }) else { return }
        if enabled {
            TVHomeCatalogOrder.clearDeletedFlag(forSectionID: updated[index].homeSectionID)
        }
        guard updated[index].isEnabledOnHome != enabled else { return }
        updated[index].isEnabledOnHome = enabled
        persistCollections(updated, notifyOrder: true)
    }

    func setEnabledOnHome(_ enabled: Bool, forSectionID sectionID: String) {
        guard let id = Self.configID(fromSectionID: sectionID) else { return }
        setEnabledOnHome(enabled, forID: id)
    }

    func move(at index: Int, up: Bool) {
        let target = up ? index - 1 : index + 1
        guard collections.indices.contains(index), collections.indices.contains(target) else { return }
        // The indices are the caller's, from the list held here; the stored one may differ.
        var updated = storedCollections()
        guard let source = updated.firstIndex(where: { $0.id == collections[index].id }),
              let destination = updated.firstIndex(where: { $0.id == collections[target].id }) else { return }
        let sourceSectionID = updated[source].homeSectionID
        let targetSectionID = updated[destination].homeSectionID
        updated.swapAt(source, destination)
        syncOrderSwapInHomeCatalogOrder(sourceSectionID, targetSectionID)
        persistCollections(updated, notifyOrder: true)
    }

    func move(id: String, up: Bool) {
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
        move(at: index, up: up)
    }

    func updateMetadata(from remote: PlexCollection, serverID: String) {
        let id = PlexHomeCollectionConfig.configID(serverID: serverID, ratingKey: remote.ratingKey)
        var updated = storedCollections()
        guard let index = updated.firstIndex(where: { $0.id == id }) else { return }
        let old = updated[index]
        updated[index].libraryName = remote.libraryName
        updated[index].plexTitle = remote.title
        updated[index].key = remote.key
        updated[index].thumb = remote.thumb
        updated[index].art = remote.art
        updated[index].smart = remote.smart
        updated[index].subtype = remote.subtype
        if let count = remote.childCount {
            updated[index].itemCount = count
        }
        guard updated[index] != old else { return }
        let titleChanged = updated[index].displayTitle != old.displayTitle
        persistCollections(updated, notifyOrder: titleChanged)
    }

    func updateSyncedItems(
        _ items: [PlexIndexedTitle],
        forID id: String,
        changeMarker: String?,
        libraryChangeMarker: String?,
        remote: PlexCollection? = nil
    ) {
        var updatedConfigs = storedCollections()
        guard let index = updatedConfigs.firstIndex(where: { $0.id == id }) else { return }
        if let remote {
            updatedConfigs[index].libraryName = remote.libraryName
            updatedConfigs[index].plexTitle = remote.title
            updatedConfigs[index].key = remote.key
            updatedConfigs[index].thumb = remote.thumb
            updatedConfigs[index].art = remote.art
            updatedConfigs[index].smart = remote.smart
            updatedConfigs[index].subtype = remote.subtype
        }
        updatedConfigs[index].lastKnownChangeMarker = changeMarker
        updatedConfigs[index].lastLibraryChangeMarker = libraryChangeMarker
        updatedConfigs[index].lastSyncDate = Date()
        updatedConfigs[index].itemCount = items.count

        let itemsChanged = itemsByCollectionID[id] != items
        if itemsChanged {
            var updatedItems = itemsByCollectionID
            updatedItems[id] = items
            persistItems(updatedItems)
        }
        persistCollections(updatedConfigs, notifyOrder: false)
    }

    // MARK: - Home Sections

    func homeSections() -> [TVHomeSection] {
        let activeConfigs = collections.filter(\.isEnabledOnHome)
        guard !activeConfigs.isEmpty else { return [] }
        let serverIDs = Set(activeConfigs.map(\.serverID))
        let serverNamesByID = Dictionary(
            uniqueKeysWithValues: PlexServerStore.shared.servers.map { ($0.id, $0.displayName) }
        )
        let serverAccessByID = PlexLibraryIndex.shared.serverAccessSnapshot(for: serverIDs)
        let episodeTitleTemplate = L10n.resolvedFormatTemplate("jellyfin_episode_fallback_title", fallback: "Episode %d")
        let locale = AppLocaleManager.shared.locale
        return Self.buildHomeSections(
            configs: activeConfigs,
            itemsByCollectionID: itemsByCollectionID,
            serverNamesByID: serverNamesByID,
            serverAccessByID: serverAccessByID,
            episodeTitleTemplate: episodeTitleTemplate,
            locale: locale
        )
    }

    nonisolated static func buildHomeSections(
        configs: [PlexHomeCollectionConfig],
        itemsByCollectionID: [String: [PlexIndexedTitle]],
        serverNamesByID: [String: String],
        serverAccessByID: [String: PlexServerAccess],
        episodeTitleTemplate: String = "Episode %d",
        locale: Locale = .current
    ) -> [TVHomeSection] {
        configs.compactMap { config in
            guard config.isEnabledOnHome,
                  let titles = itemsByCollectionID[config.id],
                  !titles.isEmpty else { return nil }
            let metas = titles.compactMap {
                PlexLibraryIndex.meta(
                    for: $0,
                    serverAccessByID: serverAccessByID,
                    episodeTitleTemplate: episodeTitleTemplate,
                    locale: locale,
                    includeDetails: false
                )
            }
            guard !metas.isEmpty else { return nil }
            let addonName = addonDisplayName(serverName: serverNamesByID[config.serverID])
            return TVHomeSection(
                id: config.homeSectionID,
                title: config.displayTitle,
                items: metas,
                addonName: addonName
            )
        }
    }

    // MARK: - Ordering helper

    private func syncOrderSwapInHomeCatalogOrder(_ firstSectionID: String, _ secondSectionID: String) {
        var order = TVHomeCatalogOrder.savedOrder()
        guard let firstIndex = order.firstIndex(of: firstSectionID),
              let secondIndex = order.firstIndex(of: secondSectionID) else { return }
        order.swapAt(firstIndex, secondIndex)
        TVHomeCatalogOrder.save(order)
    }

    // MARK: - Persistence

    private func persistCollections(_ updated: [PlexHomeCollectionConfig], notifyOrder: Bool) {
        collections = updated
        Self.saveCollections(updated)
        NotificationCenter.default.post(name: Self.changedNotification, object: "PlexCollectionStore.shared")
        if notifyOrder {
            NotificationCenter.default.post(name: TVHomeCatalogOrder.changedNotification, object: nil)
        }
    }

    nonisolated static func loadCollections(in settings: UserDefaults = ProfileSettings.current) -> [PlexHomeCollectionConfig] {
        guard let data = settings.data(forKey: SettingsKey.plexHomeCollections),
              let decoded = try? JSONDecoder().decode([PlexHomeCollectionConfig].self, from: data) else {
            return []
        }
        return decoded
    }

    nonisolated static func saveCollections(_ updated: [PlexHomeCollectionConfig], in settings: UserDefaults = ProfileSettings.current) {
        if let data = try? JSONEncoder().encode(updated) {
            settings.set(data, forKey: SettingsKey.plexHomeCollections)
        }
    }

    nonisolated static func setEnabledOnHome(_ enabled: Bool, forSectionID sectionID: String, in settings: UserDefaults = ProfileSettings.current) {
        guard let id = configID(fromSectionID: sectionID) else { return }
        var updated = loadCollections(in: settings)
        guard let index = updated.firstIndex(where: { $0.id == id }) else { return }
        if enabled {
            TVHomeCatalogOrder.clearDeletedFlag(forSectionID: sectionID, in: settings)
        }
        updated[index].isEnabledOnHome = enabled
        saveCollections(updated, in: settings)
        NotificationCenter.default.post(name: changedNotification, object: nil)
        NotificationCenter.default.post(name: TVHomeCatalogOrder.changedNotification, object: nil)
    }

    nonisolated static func removeFromSettings(sectionID: String, in settings: UserDefaults = ProfileSettings.current) {
        guard let id = configID(fromSectionID: sectionID) else { return }
        let existing = loadCollections(in: settings)
        let updated = existing.filter { $0.id != id }
        guard updated.count != existing.count else { return }
        saveCollections(updated, in: settings)
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    nonisolated private static let storageDirectoryName = "plexCollectionItems"
    nonisolated private static let writeQueue = DispatchQueue(label: "nuvio.tv.plex.collectionStore.write", qos: .utility)

    private static var itemsStorageKey: String {
        "plexCollectionItems.v1|\(ProfileSettings.activeProfileID ?? "default")"
    }

    nonisolated static func waitForPendingWrites() {
        writeQueue.sync {}
    }

    private func persistItems(_ updated: [String: [PlexIndexedTitle]]) {
        itemsByCollectionID = updated
        let key = Self.itemsStorageKey
        Self.writeQueue.async {
            if updated.isEmpty {
                LargePayloadStore.remove(key: key, directory: Self.storageDirectoryName)
            } else if let data = try? JSONEncoder().encode(updated) {
                _ = LargePayloadStore.write(data, key: key, directory: Self.storageDirectoryName)
            }
        }
    }

    private static func loadItems() -> [String: [PlexIndexedTitle]] {
        let key = itemsStorageKey
        guard let data = LargePayloadStore.read(key: key, directory: storageDirectoryName),
              let decoded = try? JSONDecoder().decode([String: [PlexIndexedTitle]].self, from: data) else {
            return [:]
        }
        return decoded
    }
}
