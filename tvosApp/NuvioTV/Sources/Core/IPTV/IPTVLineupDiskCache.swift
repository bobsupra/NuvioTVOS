import Foundation
import CryptoKit

/// Persistent per-profile disk cache for IPTV channel lineups and EPG guides.
///
/// Stored under the app's `Caches` directory with `isExcludedFromBackup = true`
/// and `completeUntilFirstUserAuthentication` file protection. Each file is
/// keyed by a SHA-256 hash of the profile ID and the source's UUID, and validated
/// against a SHA-256 fingerprint of the source's configuration so credential or
/// endpoint edits automatically invalidate stale snapshots.
final class IPTVLineupDiskCache: @unchecked Sendable {
    struct LineupSnapshot: Codable, Sendable {
        static let currentVersion = 1
        let version: Int
        let sourceID: UUID
        let sourceFingerprint: String
        let savedAt: Date
        let channels: [IPTVChannel]
        let stalkerChannels: [IPTVStalkerChannel]
        let addonChannels: [IPTVAddonChannel]
        let addonHasGuide: Bool
        let addonSupportsLimit: Bool
        let guideURLs: [URL]
        let guideNeedsSameOrigin: Bool
    }

    struct GuideSnapshot: Codable, Sendable {
        static let currentVersion = 1
        let version: Int
        let sourceID: UUID
        let sourceFingerprint: String
        let savedAt: Date
        let programmes: [IPTVProgramme]
    }

    struct LoadedLineup: Sendable {
        let snapshot: LineupSnapshot
        let isFresh: Bool
    }

    static let shared = IPTVLineupDiskCache()

    /// Within this window, opening Live TV uses the cached lineup immediately
    /// without hitting the network. Older snapshots are still rendered immediately
    /// and refreshed silently in the background (stale-while-revalidate).
    static let freshLifetime: TimeInterval = 6 * 3600
    /// Cached guide programmes remain usable while still overlapping the active window.
    static let guideLifetime: TimeInterval = 12 * 3600

    private let baseDirectory: URL
    private let fileManager = FileManager.default
    private let lock = NSLock()

    init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = caches.appendingPathComponent("IPTVLineupCache", isDirectory: true)
        }
    }

    static func fingerprint(for source: IPTVSource) -> String {
        let parts: [String] = [
            source.id.uuidString,
            source.kind.rawValue,
            source.playlistURL,
            source.username ?? "",
            source.password ?? "",
            source.mac ?? "",
            source.addonCatalogID ?? "",
            source.addonCatalogType ?? "",
            source.xtreamOutput.rawValue,
            source.customEPGURL ?? "",
            source.epgTimeOffsetHours.map { String($0) } ?? "",
            source.customUserAgent ?? "",
            source.epgNameMatchingEnabled ? "1" : "0"
        ]
        let joined = parts.map { "\($0.utf8.count):\($0)" }.joined()
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func saveLineup(
        profileID: String,
        source: IPTVSource,
        channels: [IPTVChannel],
        stalkerChannels: [IPTVStalkerChannel],
        addonChannels: [IPTVAddonChannel],
        addonHasGuide: Bool,
        addonSupportsLimit: Bool,
        guideURLs: [URL],
        guideNeedsSameOrigin: Bool,
        savedAt: Date = Date()
    ) {
        guard !profileID.isEmpty else { return }
        let snapshot = LineupSnapshot(
            version: LineupSnapshot.currentVersion,
            sourceID: source.id,
            sourceFingerprint: Self.fingerprint(for: source),
            savedAt: savedAt,
            channels: channels,
            stalkerChannels: stalkerChannels,
            addonChannels: addonChannels,
            addonHasGuide: addonHasGuide,
            addonSupportsLimit: addonSupportsLimit,
            guideURLs: guideURLs,
            guideNeedsSameOrigin: guideNeedsSameOrigin
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        write(data, to: lineupFileURL(profileID: profileID, sourceID: source.id))
    }

    func loadLineup(
        profileID: String,
        source: IPTVSource,
        now: Date = Date()
    ) -> LoadedLineup? {
        guard !profileID.isEmpty else { return nil }
        let url = lineupFileURL(profileID: profileID, sourceID: source.id)
        guard let data = read(from: url),
              let snapshot = try? JSONDecoder().decode(LineupSnapshot.self, from: data),
              snapshot.version == LineupSnapshot.currentVersion,
              snapshot.sourceID == source.id,
              snapshot.sourceFingerprint == Self.fingerprint(for: source) else {
            return nil
        }
        let age = now.timeIntervalSince(snapshot.savedAt)
        return LoadedLineup(snapshot: snapshot, isFresh: age >= -60 && age < Self.freshLifetime)
    }

    func saveGuide(
        profileID: String,
        source: IPTVSource,
        programmes: [IPTVProgramme],
        savedAt: Date = Date()
    ) {
        guard !profileID.isEmpty else { return }
        let cutoff = savedAt.addingTimeInterval(-IPTVGuideRefreshPolicy.lookBehind)
        let retained = programmes.filter { $0.end > cutoff }
        let snapshot = GuideSnapshot(
            version: GuideSnapshot.currentVersion,
            sourceID: source.id,
            sourceFingerprint: Self.fingerprint(for: source),
            savedAt: savedAt,
            programmes: retained
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        write(data, to: guideFileURL(profileID: profileID, sourceID: source.id))
    }

    func loadGuide(
        profileID: String,
        source: IPTVSource,
        now: Date = Date()
    ) -> [IPTVProgramme]? {
        guard !profileID.isEmpty else { return nil }
        let url = guideFileURL(profileID: profileID, sourceID: source.id)
        guard let data = read(from: url),
              let snapshot = try? JSONDecoder().decode(GuideSnapshot.self, from: data),
              snapshot.version == GuideSnapshot.currentVersion,
              snapshot.sourceID == source.id,
              snapshot.sourceFingerprint == Self.fingerprint(for: source) else {
            return nil
        }
        let age = now.timeIntervalSince(snapshot.savedAt)
        guard age >= -60, age < Self.guideLifetime else {
            return nil
        }
        let window = IPTVGuideRefreshPolicy.window(around: now)
        let filtered = snapshot.programmes.filter { $0.end > window.lowerBound && $0.start < window.upperBound }
        return filtered.isEmpty ? nil : filtered
    }

    func removeSource(profileID: String, sourceID: UUID) {
        guard !profileID.isEmpty else { return }
        lock.withLock {
            try? fileManager.removeItem(at: lineupFileURL(profileID: profileID, sourceID: sourceID))
            try? fileManager.removeItem(at: guideFileURL(profileID: profileID, sourceID: sourceID))
        }
    }

    func removeProfile(_ profileID: String) {
        guard !profileID.isEmpty else { return }
        lock.withLock {
            try? fileManager.removeItem(at: profileDirectory(for: profileID))
        }
    }

    func removeAll() {
        lock.withLock {
            try? fileManager.removeItem(at: baseDirectory)
        }
    }

    // MARK: - Private File Helpers

    private func profileDirectory(for profileID: String) -> URL {
        let digest = SHA256.hash(data: Data(profileID.utf8))
        let folder = digest.map { String(format: "%02x", $0) }.joined()
        return baseDirectory.appendingPathComponent(folder, isDirectory: true)
    }

    private func lineupFileURL(profileID: String, sourceID: UUID) -> URL {
        profileDirectory(for: profileID)
            .appendingPathComponent("lineup-\(sourceID.uuidString.lowercased()).json")
    }

    private func guideFileURL(profileID: String, sourceID: UUID) -> URL {
        profileDirectory(for: profileID)
            .appendingPathComponent("guide-\(sourceID.uuidString.lowercased()).json")
    }

    private func read(from url: URL) -> Data? {
        lock.withLock {
            try? Data(contentsOf: url)
        }
    }

    private func write(_ data: Data, to url: URL) {
        lock.withLock {
            let directory = url.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: directory.path) {
                try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                var resourceValues = URLResourceValues()
                resourceValues.isExcludedFromBackup = true
                var mutableDir = directory
                try? mutableDir.setResourceValues(resourceValues)
            }
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            var mutableURL = url
            try? mutableURL.setResourceValues(resourceValues)
        }
    }
}
