import Foundation
import SwiftUI

/// Resolution tier shown in hero and details metadata strips.
/// Ordered by priority so `max` always selects the highest available tier.
enum CatalogQualityResolution: Int, Codable, Comparable, Sendable {
    case hd = 1
    case fourK = 2

    static func < (lhs: CatalogQualityResolution, rhs: CatalogQualityResolution) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var heroLabel: String {
        switch self {
        case .fourK: return "4K"
        case .hd: return "HD"
        }
    }
}

/// Source tier shown in hero and details metadata strips.
/// Ordered by priority so Blu-ray always wins over Digital.
enum CatalogQualitySource: Int, Codable, Comparable, Sendable {
    case digital = 1
    case bluRay = 2

    static func < (lhs: CatalogQualitySource, rhs: CatalogQualitySource) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var heroLabel: String {
        switch self {
        case .bluRay: return "BLU-RAY"
        case .digital: return "DIGITAL"
        }
    }
}

/// Release-date availability inferred from TMDB movie `release_dates` (no stream loaded).
struct CatalogReleaseAvailability: Equatable, Sendable {
    var hasReleasedPhysical: Bool = false
    var hasReleasedDigital: Bool = false

    var hasAny: Bool { hasReleasedPhysical || hasReleasedDigital }
}

/// Aggregated highest-tier quality summary for a catalog title.
struct CatalogQualitySummary: Codable, Equatable, Sendable {
    var resolution: CatalogQualityResolution?
    var source: CatalogQualitySource?
    /// `true` when `source` came from loaded streams or local library files;
    /// `false` when inferred from release-date metadata with no stream loaded.
    var isSourceVerified: Bool
    var hasHDR: Bool
    var updatedAt: Date

    init(
        resolution: CatalogQualityResolution? = nil,
        source: CatalogQualitySource? = nil,
        isSourceVerified: Bool = false,
        hasHDR: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.resolution = resolution
        self.source = source
        self.isSourceVerified = source == nil ? false : isSourceVerified
        self.hasHDR = hasHDR
        self.updatedAt = updatedAt
    }

    var isEmpty: Bool {
        resolution == nil && source == nil && !hasHDR
    }

    /// Compact metadata strip tokens for hero and details views (e.g., `["4K", "BLU-RAY", "HDR"]`).
    /// Unverified BD/Digital sources are intentionally hidden to avoid false positives.
    var heroTokens: [String] {
        var result: [String] = []
        if let resolution {
            result.append(resolution.heroLabel)
        }
        if isSourceVerified, let source {
            result.append(source.heroLabel)
        }
        if hasHDR {
            result.append("HDR")
        }
        return result
    }

    var hasDisplayableContent: Bool {
        !heroTokens.isEmpty
    }

    /// Merges two summaries, keeping the highest tier without duplicates.
    /// Verified sources always take precedence over unverified metadata fallbacks.
    func merging(_ other: CatalogQualitySummary) -> CatalogQualitySummary {
        let mergedResolution: CatalogQualityResolution?
        switch (resolution, other.resolution) {
        case let (lhs?, rhs?):
            mergedResolution = max(lhs, rhs)
        case let (lhs?, nil):
            mergedResolution = lhs
        case let (nil, rhs?):
            mergedResolution = rhs
        case (nil, nil):
            mergedResolution = nil
        }

        let mergedSource: CatalogQualitySource?
        let mergedVerified: Bool
        switch (source, other.source) {
        case let (lhs?, rhs?):
            if isSourceVerified != other.isSourceVerified {
                if isSourceVerified {
                    mergedSource = lhs
                    mergedVerified = true
                } else {
                    mergedSource = rhs
                    mergedVerified = true
                }
            } else {
                mergedSource = max(lhs, rhs)
                mergedVerified = isSourceVerified
            }
        case let (lhs?, nil):
            mergedSource = lhs
            mergedVerified = isSourceVerified
        case let (nil, rhs?):
            mergedSource = rhs
            mergedVerified = other.isSourceVerified
        case (nil, nil):
            mergedSource = nil
            mergedVerified = false
        }

        return CatalogQualitySummary(
            resolution: mergedResolution,
            source: mergedSource,
            isSourceVerified: mergedVerified,
            hasHDR: hasHDR || other.hasHDR,
            updatedAt: max(updatedAt, other.updatedAt)
        )
    }

    /// Compares quality content only, ignoring `updatedAt` timestamps so unchanged
    /// re-scrapes do not trigger redundant disk writes or UI refreshes.
    func hasSameContent(as other: CatalogQualitySummary) -> Bool {
        resolution == other.resolution
            && source == other.source
            && isSourceVerified == other.isSourceVerified
            && hasHDR == other.hasHDR
    }
}

/// Pure, thread-safe parser converting streams, local files, or catalog metadata into
/// deduplicated `CatalogQualitySummary` values.
enum CatalogQualityParser {
    private static let explicitFourKRegex = try! NSRegularExpression(
        pattern: #"(?<![a-z0-9])(?:2160p|4k|uhd)(?![a-z0-9])"#,
        options: .caseInsensitive
    )
    private static let explicitHDRegex = try! NSRegularExpression(
        pattern: #"(?<![a-z0-9])(?:1440p|1080p|720p|fhd)(?![a-z0-9])|[\[(]\s*hd\s*[\])]"#,
        options: .caseInsensitive
    )
    private static let dayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func resolution(fromStreamResolution resolution: Int) -> CatalogQualityResolution? {
        if resolution >= 2160 { return .fourK }
        if resolution >= 720 { return .hd }
        return nil
    }

    static func resolution(fromPlexString raw: String?) -> CatalogQualityResolution? {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else { return nil }
        switch normalized {
        case "4k", "2160", "2160p", "uhd":
            return .fourK
        case "1440", "1440p", "2k", "1080", "1080p", "fhd", "720", "720p", "hd":
            return .hd
        default:
            if let digits = Int(normalized.replacingOccurrences(of: "p", with: "")) {
                return resolution(fromStreamResolution: digits)
            }
            return nil
        }
    }

    static func source(from quality: DebridStreamQuality) -> CatalogQualitySource? {
        switch quality {
        case .blurayRemux, .bluray:
            return .bluRay
        case .webDl, .webrip:
            return .digital
        default:
            return nil
        }
    }

    static func summary(
        from tags: StreamQualityTags,
        isSourceVerified: Bool = true,
        now: Date = Date()
    ) -> CatalogQualitySummary? {
        switch tags.quality {
        case .cam, .ts, .tc, .scr:
            return nil
        default:
            break
        }
        let resolvedRes = resolution(fromStreamResolution: tags.resolution)
        let resolvedSource = source(from: tags.quality)
        let hdr = tags.isHDR || tags.isDolbyVision
        guard resolvedRes != nil || resolvedSource != nil || hdr else { return nil }
        return CatalogQualitySummary(
            resolution: resolvedRes,
            source: resolvedSource,
            isSourceVerified: resolvedSource != nil && isSourceVerified,
            hasHDR: hdr,
            updatedAt: now
        )
    }

    static func summary(from streams: [NuvioStream], now: Date = Date()) -> CatalogQualitySummary? {
        var combined: CatalogQualitySummary?
        for stream in streams {
            guard !stream.isNotPlayable else { continue }
            let tags = StreamQualityTags.parse(stream: stream)
            guard !shouldIgnoreStream(stream, tags: tags) else { continue }
            guard let candidate = summary(from: tags, isSourceVerified: true, now: now) else { continue }
            combined = combined.map { $0.merging(candidate) } ?? candidate
        }
        return combined
    }

    static func summary(fromPlexDetails details: PlexFileDetails?, now: Date = Date()) -> CatalogQualitySummary? {
        guard let details else { return nil }
        var combined: CatalogQualitySummary?
        if let res = resolution(fromPlexString: details.videoResolution) {
            combined = CatalogQualitySummary(resolution: res, updatedAt: now)
        }
        if let fileName = details.fileName, !fileName.isEmpty {
            let tags = StreamQualityTags.parse(filename: fileName)
            if let fileSummary = summary(from: tags, isSourceVerified: true, now: now) {
                combined = combined.map { $0.merging(fileSummary) } ?? fileSummary
            }
        }
        return combined
    }

    /// Infers `4K` / `HD` from explicit tags in `meta.name` only (never loose synopsis text).
    /// Any BD/Digital source inferred from `releaseAvailability` stays marked unverified so
    /// poster pills and hero strips hide it instead of showing false positives.
    static func metadataFallback(
        for meta: NuvioMeta,
        releaseAvailability: CatalogReleaseAvailability? = nil,
        now: Date = Date()
    ) -> CatalogQualitySummary? {
        guard !meta.isLiveOrChannelContent else { return nil }
        let inferredResolution = explicitResolution(in: meta.name)
        let inferredSource: CatalogQualitySource?
        if releaseAvailability?.hasReleasedPhysical == true {
            inferredSource = .bluRay
        } else if releaseAvailability?.hasReleasedDigital == true {
            inferredSource = .digital
        } else {
            inferredSource = nil
        }
        guard inferredResolution != nil || inferredSource != nil else { return nil }
        return CatalogQualitySummary(
            resolution: inferredResolution,
            source: inferredSource,
            isSourceVerified: false,
            hasHDR: false,
            updatedAt: now
        )
    }

    static func parseReleaseDatePrefix(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return nil }
        let prefix = String(trimmed.prefix(10))
        return dayDateFormatter.date(from: prefix)
    }

    private static func explicitResolution(in text: String) -> CatalogQualityResolution? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        if explicitFourKRegex.firstMatch(in: trimmed, range: range) != nil {
            return .fourK
        }
        if explicitHDRegex.firstMatch(in: trimmed, range: range) != nil {
            return .hd
        }
        return nil
    }

    private static func shouldIgnoreStream(_ stream: NuvioStream, tags: StreamQualityTags) -> Bool {
        switch tags.quality {
        case .cam, .ts, .tc, .scr:
            return true
        default:
            break
        }
        guard tags.resolution == 0 else { return false }
        let text = [stream.name, stream.description, stream.filename]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()
        return text.contains("🎫")
            || text.contains("[ticket]")
            || text.contains("download ticket")
            || text.contains("n/a")
    }
}

/// Bounded, profile-scoped cache of verified stream quality summaries plus an O(1) local
/// library index (Plex, SMB, Downloads) and opportunistic TMDB release-date availability.
@MainActor
final class CatalogQualityBadgeStore: ObservableObject {
    static let shared = CatalogQualityBadgeStore()

    private static let storageDirectoryName = "catalogQualityBadges"
    private static let maxPersistedEntries = 500
    private static let maxReleaseAvailabilityEntries = 500

    @Published private(set) var revision: Int = 0

    private let persistToDisk: Bool
    private var recordsByProfile: [String: [String: CatalogQualitySummary]] = [:]
    private var localSummariesByKey: [String: CatalogQualitySummary] = [:]
    private var isLocalIndexDirty = true
    private var releaseAvailabilityByTmdbID: [Int: CatalogReleaseAvailability] = [:]
    private var releaseAvailabilityOrder: [Int] = []
    private var observers: [NSObjectProtocol] = []

    init(persistToDisk: Bool = true, observeNotifications: Bool = true) {
        self.persistToDisk = persistToDisk
        guard observeNotifications else { return }
        let center = NotificationCenter.default
        let localNames: [Notification.Name] = [
            PlexLibraryIndex.changedNotification,
            SMBLibraryIndex.changedNotification,
            DownloadManager.changed,
            ProfileSettings.activeProfileChangedNotification
        ]
        for name in localNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.invalidateLocalIndex()
                }
            }
            observers.append(token)
        }
    }

    deinit {
        let center = NotificationCenter.default
        for token in observers {
            center.removeObserver(token)
        }
    }

    func summary(for meta: NuvioMeta, profileID: String? = nil) -> CatalogQualitySummary? {
        let resolvedProfile = Self.normalizedProfileID(profileID)
        let keys = Self.identityKeys(for: meta)
        let records = loadedRecords(for: resolvedProfile)
        ensureLocalIndex()

        var verified: CatalogQualitySummary?
        for key in keys {
            if let recorded = records[key] {
                verified = verified.map { $0.merging(recorded) } ?? recorded
            }
            if let local = localSummariesByKey[key] {
                verified = verified.map { $0.merging(local) } ?? local
            }
        }
        if let verified, verified.hasDisplayableContent {
            return verified
        }
        let availability = meta.tmdbId.flatMap { releaseAvailabilityByTmdbID[$0] }
        return CatalogQualityParser.metadataFallback(for: meta, releaseAvailability: availability)
    }

    func recordStreams(
        _ groups: [AddonStreamGroup],
        videoId: String,
        tmdbIDHint: Int? = nil,
        profileID: String? = nil,
        now: Date = Date()
    ) {
        let allStreams = groups.flatMap(\.streams)
        guard !allStreams.isEmpty,
              let parsed = CatalogQualityParser.summary(from: allStreams, now: now) else { return }
        recordSummary(parsed, forVideoId: videoId, tmdbIDHint: tmdbIDHint, profileID: profileID)
    }

    func recordSummary(
        _ summary: CatalogQualitySummary,
        forVideoId videoId: String,
        tmdbIDHint: Int? = nil,
        profileID: String? = nil
    ) {
        guard summary.hasDisplayableContent else { return }
        let resolvedProfile = Self.normalizedProfileID(profileID)
        let keys = Self.identityKeys(forContentId: videoId, tmdbIDHint: tmdbIDHint)
        guard !keys.isEmpty else { return }

        var records = loadedRecords(for: resolvedProfile)
        var didChange = false
        for key in keys {
            let merged = records[key].map { $0.merging(summary) } ?? summary
            if let existing = records[key], existing.hasSameContent(as: merged) {
                continue
            }
            records[key] = merged
            didChange = true
        }
        guard didChange else { return }

        if records.count > Self.maxPersistedEntries {
            let trimmed = records
                .sorted { $0.value.updatedAt > $1.value.updatedAt }
                .prefix(Self.maxPersistedEntries)
            records = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }
        recordsByProfile[resolvedProfile] = records
        if persistToDisk {
            persistRecords(records, for: resolvedProfile)
        }
        revision &+= 1
    }

    func recordReleaseAvailability(_ availability: CatalogReleaseAvailability, forTmdbId tmdbId: Int) {
        guard tmdbId > 0, availability.hasAny else { return }
        let merged = CatalogReleaseAvailability(
            hasReleasedPhysical: (releaseAvailabilityByTmdbID[tmdbId]?.hasReleasedPhysical ?? false)
                || availability.hasReleasedPhysical,
            hasReleasedDigital: (releaseAvailabilityByTmdbID[tmdbId]?.hasReleasedDigital ?? false)
                || availability.hasReleasedDigital
        )
        guard releaseAvailabilityByTmdbID[tmdbId] != merged else { return }
        releaseAvailabilityByTmdbID[tmdbId] = merged
        releaseAvailabilityOrder.removeAll { $0 == tmdbId }
        releaseAvailabilityOrder.append(tmdbId)
        if releaseAvailabilityOrder.count > Self.maxReleaseAvailabilityEntries {
            let evicted = releaseAvailabilityOrder.removeFirst()
            releaseAvailabilityByTmdbID.removeValue(forKey: evicted)
        }
        revision &+= 1
    }

    func releaseAvailability(forTmdbId tmdbId: Int) -> CatalogReleaseAvailability? {
        releaseAvailabilityByTmdbID[tmdbId]
    }

    func invalidateLocalIndex() {
        isLocalIndexDirty = true
        revision &+= 1
    }

    func reset(profileID: String? = nil) {
        let resolvedProfile = Self.normalizedProfileID(profileID)
        recordsByProfile[resolvedProfile] = [:]
        if persistToDisk {
            LargePayloadStore.remove(key: Self.storageKey(for: resolvedProfile), directory: Self.storageDirectoryName)
        }
        revision &+= 1
    }

    // MARK: - Keys

    static func identityKeys(for meta: NuvioMeta) -> [String] {
        var keys: [String] = []
        let baseId = StreamsRepository.baseContentId(from: meta.id)
        appendKey(normalizedKey(baseId), to: &keys)
        if let imdb = meta.imdbId.flatMap(NuvioMeta.canonicalImdbID(from:)) ?? NuvioMeta.canonicalImdbID(from: baseId) {
            appendKey(imdb.lowercased(), to: &keys)
        }
        if let tmdbId = meta.tmdbId, tmdbId > 0 {
            appendKey("tmdb:\(tmdbId)", to: &keys)
        }
        return keys
    }

    static func identityKeys(forContentId videoId: String, tmdbIDHint: Int? = nil) -> [String] {
        var keys: [String] = []
        let baseId = StreamsRepository.baseContentId(from: videoId)
        appendKey(normalizedKey(baseId), to: &keys)
        if let imdb = NuvioMeta.canonicalImdbID(from: baseId) {
            appendKey(imdb.lowercased(), to: &keys)
        }
        if let tmdbIDHint, tmdbIDHint > 0 {
            appendKey("tmdb:\(tmdbIDHint)", to: &keys)
        }
        return keys
    }

    private static func normalizedKey(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func appendKey(_ key: String?, to keys: inout [String]) {
        guard let key, !keys.contains(key) else { return }
        keys.append(key)
    }

    // MARK: - Local index

    private func ensureLocalIndex() {
        guard isLocalIndexDirty else { return }
        isLocalIndexDirty = false
        var index: [String: CatalogQualitySummary] = [:]

        func merge(_ summary: CatalogQualitySummary, keys: [String]) {
            guard summary.hasDisplayableContent else { return }
            for key in keys {
                index[key] = index[key].map { $0.merging(summary) } ?? summary
            }
        }

        for titles in PlexLibraryIndex.shared.titlesByServerID.values {
            for title in titles {
                var titleSummary: CatalogQualitySummary?
                for item in title.items {
                    for file in item.files {
                        if let fileSummary = CatalogQualityParser.summary(fromPlexDetails: file.details) {
                            titleSummary = titleSummary.map { $0.merging(fileSummary) } ?? fileSummary
                        }
                    }
                }
                guard let titleSummary else { continue }
                var keys: [String] = []
                Self.appendKey(Self.normalizedKey(title.contentId), to: &keys)
                if let imdb = title.imdbId.flatMap(NuvioMeta.canonicalImdbID(from:)) {
                    Self.appendKey(imdb.lowercased(), to: &keys)
                }
                if let tmdbId = title.tmdbId, tmdbId > 0 {
                    Self.appendKey("tmdb:\(tmdbId)", to: &keys)
                }
                merge(titleSummary, keys: keys)
            }
        }

        for titles in SMBLibraryIndex.shared.titlesByServerID.values {
            for title in titles {
                var titleSummary: CatalogQualitySummary?
                for file in title.files {
                    let tags = StreamQualityTags.parse(filename: file.filename)
                    if let fileSummary = CatalogQualityParser.summary(from: tags, isSourceVerified: true) {
                        titleSummary = titleSummary.map { $0.merging(fileSummary) } ?? fileSummary
                    }
                }
                guard let titleSummary else { continue }
                let keys = Self.identityKeys(forContentId: title.contentId)
                merge(titleSummary, keys: keys)
            }
        }

        for item in DownloadManager.shared.items where item.state != .failed && item.state != .removed {
            let tags = StreamQualityTags.parse(name: item.source, filename: item.filename)
            if let itemSummary = CatalogQualityParser.summary(from: tags, isSourceVerified: true) {
                merge(itemSummary, keys: Self.identityKeys(for: item.meta))
            }
        }

        localSummariesByKey = index
    }

    // MARK: - Persistence

    private static func normalizedProfileID(_ profileID: String?) -> String {
        let raw = profileID ?? ProfileSettings.activeProfileID ?? "default"
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "default" : trimmed
    }

    private static func storageKey(for profileID: String) -> String {
        let sanitized = profileID.map { ch -> Character in
            ch.isLetter || ch.isNumber || ch == "-" || ch == "_" ? ch : "_"
        }
        return "quality_badges_\(String(sanitized))"
    }

    private func loadedRecords(for profileID: String) -> [String: CatalogQualitySummary] {
        if let cached = recordsByProfile[profileID] {
            return cached
        }
        guard persistToDisk,
              let data = LargePayloadStore.read(
                key: Self.storageKey(for: profileID),
                directory: Self.storageDirectoryName
              ),
              let decoded = try? JSONDecoder().decode([String: CatalogQualitySummary].self, from: data) else {
            recordsByProfile[profileID] = [:]
            return [:]
        }
        recordsByProfile[profileID] = decoded
        return decoded
    }

    private func persistRecords(_ records: [String: CatalogQualitySummary], for profileID: String) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        LargePayloadStore.write(
            data,
            key: Self.storageKey(for: profileID),
            directory: Self.storageDirectoryName
        )
    }
}

// MARK: - SwiftUI Views

/// Compact hero metadata badge strip (e.g., `4K · BLU-RAY · HDR`).
/// Renders nothing and avoids store observation when the setting is off.
struct CatalogQualityHeroBadgeView: View {
    let meta: NuvioMeta
    var fontSize: CGFloat = 17
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 4
    var cornerRadius: CGFloat = 7
    var textOpacity: Double = 0.88
    var borderOpacity: Double = 0.45

    @Environment(\.cardAppearance) private var cardAppearance

    var body: some View {
        if cardAppearance.catalogQualityBadges {
            CatalogQualityHeroBadgeContent(
                meta: meta,
                fontSize: fontSize,
                horizontalPadding: horizontalPadding,
                verticalPadding: verticalPadding,
                cornerRadius: cornerRadius,
                textOpacity: textOpacity,
                borderOpacity: borderOpacity
            )
        }
    }
}

private struct CatalogQualityHeroBadgeContent: View {
    let meta: NuvioMeta
    let fontSize: CGFloat
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let cornerRadius: CGFloat
    let textOpacity: Double
    let borderOpacity: Double

    @ObservedObject private var store = CatalogQualityBadgeStore.shared

    var body: some View {
        let tokens = store.summary(for: meta)?.heroTokens ?? []
        if !tokens.isEmpty {
            Text(tokens.joined(separator: " · "))
                .font(.appFont(size: fontSize, weight: .semibold))
                .foregroundColor(.white.opacity(textOpacity))
                .lineLimit(1)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.white.opacity(borderOpacity), lineWidth: 1.5)
                )
                .accessibilityLabel(tokens.joined(separator: ", "))
        }
    }
}

/// Wraps a hero metadata row's trailing quality badge so the row collapses completely
/// when neither static metadata nor quality tokens are present.
struct CatalogQualityHeroRow<Content: View>: View {
    let meta: NuvioMeta
    let hasStaticContent: Bool
    var spacing: CGFloat = 14
    var minHeight: CGFloat? = nil
    var fontSize: CGFloat = 17
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 4
    var cornerRadius: CGFloat = 7
    var textOpacity: Double = 0.88
    var borderOpacity: Double = 0.45
    @ViewBuilder let content: () -> Content

    @ObservedObject private var store = CatalogQualityBadgeStore.shared

    var body: some View {
        let tokens = store.summary(for: meta)?.heroTokens ?? []
        if hasStaticContent || !tokens.isEmpty {
            HStack(spacing: spacing) {
                content()
                if !tokens.isEmpty {
                    Text(tokens.joined(separator: " · "))
                        .font(.appFont(size: fontSize, weight: .semibold))
                        .foregroundColor(.white.opacity(textOpacity))
                        .lineLimit(1)
                        .padding(.horizontal, horizontalPadding)
                        .padding(.vertical, verticalPadding)
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .stroke(Color.white.opacity(borderOpacity), lineWidth: 1.5)
                        )
                        .accessibilityLabel(tokens.joined(separator: ", "))
                }
            }
            .frame(minHeight: minHeight, alignment: .leading)
        }
    }
}
