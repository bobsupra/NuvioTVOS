import Foundation

enum TorrentSettings {
    static let defaultCacheLimitGB: Double = 10.0
    static let defaultMaxPeers: Int = 80

    static func isEnabled(store: UserDefaults = ProfileSettings.current) -> Bool {
        let enabled = store.object(forKey: SettingsKey.p2pEnabled) as? Bool ?? false
        return enabled && hasConsent(store: store)
    }

    static func setEnabled(_ enabled: Bool, store: UserDefaults = ProfileSettings.current) {
        store.set(enabled, forKey: SettingsKey.p2pEnabled)
    }

    static func hasConsent(store: UserDefaults = ProfileSettings.current) -> Bool {
        store.bool(forKey: SettingsKey.p2pConsentAccepted)
    }

    static func setConsentAccepted(_ accepted: Bool, store: UserDefaults = ProfileSettings.current) {
        store.set(accepted, forKey: SettingsKey.p2pConsentAccepted)
    }

    static func hideStats(store: UserDefaults = ProfileSettings.current) -> Bool {
        store.bool(forKey: SettingsKey.p2pHideTorrentStats)
    }

    static func setHideStats(_ hide: Bool, store: UserDefaults = ProfileSettings.current) {
        store.set(hide, forKey: SettingsKey.p2pHideTorrentStats)
    }

    static func cacheLimitGB(store: UserDefaults = ProfileSettings.current) -> Double {
        let value = store.double(forKey: SettingsKey.p2pCacheLimitGB)
        guard value.isFinite, value > 0 else { return defaultCacheLimitGB }
        return min(40, max(2, value))
    }

    static func setCacheLimitGB(_ limit: Double, store: UserDefaults = ProfileSettings.current) {
        store.set(limit, forKey: SettingsKey.p2pCacheLimitGB)
    }

    static var torrentCacheDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = caches.appendingPathComponent("NuvioTorrents", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private static let sizeResourceKeys: Set<URLResourceKey> = [
        .isRegularFileKey,
        .isDirectoryKey,
        .totalFileAllocatedSizeKey,
        .fileAllocatedSizeKey,
        .fileSizeKey,
        .contentModificationDateKey,
    ]

    private static func regularFileBytes(from values: URLResourceValues) -> Int64 {
        guard values.isRegularFile == true else { return 0 }
        let raw = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0
        return Int64(max(0, raw))
    }

    static func itemDiskUsageAndModificationDate(
        at url: URL,
        fileManager: FileManager = .default
    ) -> (bytes: Int64, modifiedAt: Date) {
        let values = try? url.resourceValues(forKeys: sizeResourceKeys)
        var latestDate = values?.contentModificationDate ?? .distantPast
        if values?.isDirectory == true {
            guard let enumerator = fileManager.enumerator(
                at: url,
                includingPropertiesForKeys: Array(sizeResourceKeys)
            ) else {
                return (0, latestDate)
            }
            var total: Int64 = 0
            for case let child as URL in enumerator {
                guard let childValues = try? child.resourceValues(forKeys: sizeResourceKeys) else { continue }
                total += regularFileBytes(from: childValues)
                if let childDate = childValues.contentModificationDate, childDate > latestDate {
                    latestDate = childDate
                }
            }
            return (total, latestDate)
        }
        let bytes = values.map(regularFileBytes(from:)) ?? 0
        return (bytes, latestDate)
    }

    static func currentCacheSizeBytes(
        in directory: URL = torrentCacheDirectory,
        fileManager: FileManager = .default
    ) -> Int64 {
        guard let items = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(sizeResourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for item in items {
            total += itemDiskUsageAndModificationDate(at: item, fileManager: fileManager).bytes
        }
        return total
    }

    static func topLevelCacheItemNames(for filePaths: [String], in saveDirectory: URL) -> Set<String> {
        let baseComponents = saveDirectory.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        var names = Set<String>()
        for rawPath in filePaths {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("/") {
                let fileComponents = URL(fileURLWithPath: trimmed).standardizedFileURL
                    .resolvingSymlinksInPath().pathComponents
                if fileComponents.count > baseComponents.count,
                   Array(fileComponents.prefix(baseComponents.count)) == baseComponents {
                    names.insert(fileComponents[baseComponents.count])
                }
            } else {
                let components = (trimmed as NSString).pathComponents
                if let first = components.first(where: { !$0.isEmpty && $0 != "." && $0 != ".." && $0 != "/" }) {
                    names.insert(first)
                }
            }
        }
        return names
    }

    @discardableResult
    static func pruneCacheIfNeeded(
        in directory: URL = torrentCacheDirectory,
        maxBytes: Int64? = nil,
        headroomBytes: Int64 = 500 * 1024 * 1024,
        protectedItemNames: Set<String> = [],
        fileManager: FileManager = .default
    ) -> Int64 {
        let limitBytes = max(0, maxBytes ?? Int64(cacheLimitGB() * 1024 * 1024 * 1024))
        guard let items = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(sizeResourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        let measured: [(url: URL, name: String, bytes: Int64, modifiedAt: Date)] = items.map { item in
            let usage = itemDiskUsageAndModificationDate(at: item, fileManager: fileManager)
            return (item, item.lastPathComponent, usage.bytes, usage.modifiedAt)
        }
        let currentBytes = measured.reduce(Int64(0)) { $0 + $1.bytes }
        guard currentBytes > limitBytes else { return 0 }

        torrentLog.notice("Cache (\(currentBytes / 1_048_576)MB) exceeds limit (\(limitBytes / 1_048_576)MB), pruning oldest files")
        let protectedLowercased = Set(protectedItemNames.map { $0.lowercased() })
        let sorted = measured.sorted {
            if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt < $1.modifiedAt }
            return $0.name < $1.name
        }

        var prunedBytes: Int64 = 0
        let targetReclaim = currentBytes - limitBytes + max(0, headroomBytes)
        for entry in sorted {
            guard prunedBytes < targetReclaim else { break }
            if protectedLowercased.contains(entry.name.lowercased()) {
                continue
            }
            do {
                try fileManager.removeItem(at: entry.url)
                prunedBytes += entry.bytes
            } catch {
                torrentLog.warning("Failed to prune torrent cache item '\(entry.name)': \(error.localizedDescription)")
            }
        }
        return prunedBytes
    }

    static func clearTorrentCache() {
        let dir = torrentCacheDirectory
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for item in items {
            try? fm.removeItem(at: item)
        }
    }

    static func clearCache() {
        clearTorrentCache()
    }

    static func cacheSizeFormatted() -> String {
        let bytes = currentCacheSizeBytes()
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
