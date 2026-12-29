import Foundation

/// Release quality tier matching Android TV's `DebridStreamQuality`.
enum DebridStreamQuality: Int, Codable, Comparable, CaseIterable, Sendable {
    case unknown = 0
    case scr = 1
    case tc = 2
    case ts = 3
    case cam = 4
    case hdtv = 5
    case dvdrip = 6
    case hdRip = 7
    case hdrip = 8
    case webrip = 9
    case webDl = 10
    case bluray = 11
    case blurayRemux = 12

    static func < (lhs: DebridStreamQuality, rhs: DebridStreamQuality) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .blurayRemux: return "BluRay REMUX"
        case .bluray: return "BluRay"
        case .webDl: return "WEB-DL"
        case .webrip: return "WEBRip"
        case .hdrip: return "HDRip"
        case .hdRip: return "HC HD-Rip"
        case .dvdrip: return "DVDRip"
        case .hdtv: return "HDTV"
        case .cam: return "CAM"
        case .ts: return "TS"
        case .tc: return "TC"
        case .scr: return "SCR"
        case .unknown: return "Unknown"
        }
    }
}

/// Parsed quality / delivery tags from a stream card or last-watched fingerprint.
/// Used for ranking, resume matching, and lightweight source badges.
struct StreamQualityTags: Equatable, Codable, Sendable {
    var resolution: Int = 0
    var isDolbyVision: Bool = false
    var isHDR: Bool = false
    var isAtmos: Bool = false
    var isCached: Bool = false
    var isHEVC: Bool = false
    var isAVC: Bool = false
    var isAV1: Bool = false
    var isFEL: Bool = false
    var isMEL: Bool = false
    var quality: DebridStreamQuality = .unknown
    var bingeGroup: String? = nil
    var addonName: String? = nil
    var releaseFingerprint: String? = nil

    var hasVisualPreference: Bool { isDolbyVision || isHDR }
    var hasAudioPreference: Bool { isAtmos }

    /// Returns true if this stream is hardware-accelerated on the provided Apple TV capability profile.
    func isHardwareAccelerated(on capability: AppleTVCapability = .current) -> Bool {
        if isAV1 {
            return capability.supportsAV1HardwareDecode
        }
        if isHEVC {
            return capability.supportsHEVCHardwareDecode && (resolution == 0 || resolution <= capability.maxResolution)
        }
        if isAVC {
            return resolution == 0 || resolution <= capability.maxResolution
        }
        // Unknown codec defaults to hardware compatibility check based on resolution
        return resolution == 0 || resolution <= capability.maxResolution
    }

    /// Safely resolves the parent series/meta ID from an episode content ID without
    /// truncating namespaced identifiers like `tmdb:12345:1:2` or `kitsu:999:1`.
    static func seriesId(fromContentId contentId: String) -> String {
        let trimmed = contentId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        // 4+ parts (e.g. tmdb:12345:1:2): drop season & episode if numeric
        if parts.count >= 4,
           let season = Int(parts[parts.count - 2]), season < 300,
           Int(parts[parts.count - 1]) != nil {
            return parts.dropLast(2).joined(separator: ":")
        }
        // Exactly 3 parts:
        // Case A: tt1234567:1:2 (both parts are numeric) -> drop both, return tt1234567
        // Case B: kitsu:999:1 or anime:id:ep (only last part is numeric) -> drop last 1, return kitsu:999
        if parts.count == 3 {
            if let season = Int(parts[1]), season < 300, Int(parts[2]) != nil {
                return parts[0]
            }
            if Int(parts[2]) != nil {
                return parts.dropLast(1).joined(separator: ":")
            }
        }
        // 1 or 2 parts (e.g. tt1234567, tmdb:99999, kitsu:999): it's already a series or movie ID
        return trimmed
    }

    private final class BoxedStreamQualityTags: @unchecked Sendable {
        let tags: StreamQualityTags
        init(_ tags: StreamQualityTags) { self.tags = tags }
    }

    private static let streamTagsCache: NSCache<NSString, BoxedStreamQualityTags> = {
        let cache = NSCache<NSString, BoxedStreamQualityTags>()
        cache.countLimit = 1000
        return cache
    }()

    private struct ResolutionRule {
        let res: Int
        let regex: NSRegularExpression
    }

    private static let releaseGroupRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?:^|[\s._\-\[])-(?<group>[A-Za-z0-9]+)(?:\]|\.[a-zA-Z0-9]{2,4}|$)"#, options: .caseInsensitive),
        try! NSRegularExpression(pattern: #"\[(?<group>[A-Za-z0-9]{2,15})\]"#, options: .caseInsensitive),
        try! NSRegularExpression(pattern: #"\b(?<group>FLUX|NTb|PSA|MeGusta|ION10|GalaxyTV|QxR|SMURF|KOGi|YTS|EZTV|TGX|EVO|CMRG|ROVERS|DIMENSION|KiNGS|STRONT|EDITH|GLHF|CAKES|SUCCESS|DRACULA|SURF|BAMBOOZLE|TEPES|MiNX|TBS|monkee|CasStudio|T6D|SQUEAK|NOGRP)\b"#, options: .caseInsensitive)
    ]

    private static let resolutionRegexes: [ResolutionRule] = [
        ResolutionRule(res: 2160, regex: try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])(?:2160p?|4k|uhd)(?:[^a-z0-9]|$)"#, options: .caseInsensitive)),
        ResolutionRule(res: 1440, regex: try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])(?:1440p?|2k)(?:[^a-z0-9]|$)"#, options: .caseInsensitive)),
        ResolutionRule(res: 1080, regex: try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])(?:1080p?|fhd)(?:[^a-z0-9]|$)"#, options: .caseInsensitive)),
        ResolutionRule(res: 720, regex: try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])(?:720p?|hd)(?:[^a-z0-9]|$)"#, options: .caseInsensitive)),
        ResolutionRule(res: 576, regex: try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])(?:576p?)(?:[^a-z0-9]|$)"#, options: .caseInsensitive)),
        ResolutionRule(res: 480, regex: try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])(?:480p?|sd)(?:[^a-z0-9]|$)"#, options: .caseInsensitive)),
        ResolutionRule(res: 360, regex: try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])(?:360p?)(?:[^a-z0-9]|$)"#, options: .caseInsensitive))
    ]

    private static let dvWordRegex = try! NSRegularExpression(pattern: #"\bdv\b"#, options: .caseInsensitive)
    private static let hdrRegex = try! NSRegularExpression(pattern: #"(?<![a-z0-9])(?:hdr10\+?|hdr|hlg|pq10)(?![a-z0-9])"#, options: .caseInsensitive)
    private static let av1Regex = try! NSRegularExpression(pattern: #"(?<![a-z0-9])(?:av1|av01)(?![a-z0-9])"#, options: .caseInsensitive)
    private static let hevcRegex = try! NSRegularExpression(pattern: #"(?<![a-z0-9])(?:hevc|h\.?265|x265|dvhe|dvh1)(?![a-z0-9])"#, options: .caseInsensitive)
    private static let avcRegex = try! NSRegularExpression(pattern: #"(?<![a-z0-9])(?:avc1?|h\.?264|x264)(?![a-z0-9])"#, options: .caseInsensitive)
    private static let felRegex = try! NSRegularExpression(pattern: #"(?<![a-z0-9])(?:(?:p(?:rofile)?[\s._-]?7|dv|dovi)[\s._-]+fel|\[fel\]|\(fel\)|fel)(?![a-z0-9])"#, options: .caseInsensitive)
    private static let melRegex = try! NSRegularExpression(pattern: #"(?<![a-z0-9])(?:(?:p(?:rofile)?[\s._-]?7|dv|dovi)[\s._-]+mel|\[mel\]|\(mel\)|mel(?!\s+(?:gibson|brooks)))(?![a-z0-9])"#, options: .caseInsensitive)

    private static let camRegex = try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])cam(?:[^a-z0-9]|$)"#, options: .caseInsensitive)
    private static let tsRegex = try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])ts(?:[^a-z0-9]|$)"#, options: .caseInsensitive)
    private static let tcRegex = try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])tc(?:[^a-z0-9]|$)"#, options: .caseInsensitive)
    private static let scrRegex = try! NSRegularExpression(pattern: #"(?:^|[^a-z0-9])scr(?:[^a-z0-9]|$)"#, options: .caseInsensitive)

    /// Extracts known scene or P2P release group names from release text.
    static func extractReleaseGroup(from text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        let nsRange = NSRange(text.startIndex..., in: text)
        for regex in releaseGroupRegexes {
            if let match = regex.firstMatch(in: text, range: nsRange) {
                let range = match.range(withName: "group")
                if range.location != NSNotFound, let swiftRange = Range(range, in: text) {
                    let group = String(text[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let lower = group.lowercased()
                    // Filter out common format/codec false positives
                    if !["1080p", "720p", "2160p", "4k", "hdr", "mkv", "mp4", "x264", "x265", "hevc", "h264", "aac", "ddp5", "web", "dl", "sub", "dub", "iso", "img"].contains(lower) {
                        return group.uppercased()
                    }
                }
            }
        }
        return nil
    }

    /// Derives a stable release fingerprint when `behaviorHints.bingeGroup` is missing from the stream.
    static func syntheticBingeGroup(for stream: NuvioStream, existingTags: StreamQualityTags? = nil) -> String? {
        if let bg = stream.bingeGroup?.trimmingCharacters(in: .whitespacesAndNewlines), !bg.isEmpty {
            return bg
        }
        let text = [stream.filename, stream.description, stream.name].compactMap { $0 }.joined(separator: " ")
        guard !text.isEmpty else { return nil }
        let relGroup = extractReleaseGroup(from: text)
        let tags = existingTags ?? StreamQualityTags.parse(
            name: stream.name,
            description: stream.description,
            filename: stream.filename,
            url: stream.url,
            bingeGroup: nil,
            addonName: stream.addonName,
            isCachedHint: stream.isCached,
            releaseFingerprint: nil
        )
        let addon = stream.addonName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let relGroup {
            return "\(addon)|\(relGroup)|\(tags.resolution)|\(tags.quality.rawValue)".lowercased()
        }
        if !addon.isEmpty && tags.resolution >= 720 {
            return "\(addon)|\(tags.resolution)|\(tags.quality.rawValue)".lowercased()
        }
        return nil
    }

    static func parse(
        name: String? = nil,
        description: String? = nil,
        filename: String? = nil,
        url: String? = nil,
        bingeGroup: String? = nil,
        addonName: String? = nil,
        isCachedHint: Bool? = nil,
        releaseFingerprint: String? = nil
    ) -> StreamQualityTags {
        // Exclude stream URLs from resolution and quality parsing. URLs often contain random
        // hex hashes, timestamps, port numbers, or query parameters (e.g. /720/ or ?v=2k) that
        // lead to false-positive resolution classification. Only inspect release metadata.
        let metadataText = [name, description, filename]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()

        let fullText = [name, description, filename, url]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()

        var tags = StreamQualityTags()
        tags.resolution = resolution(in: metadataText)
        tags.quality = quality(in: metadataText)
        let dvNeedles = [
            "dolby vision", "dolbyvision", " dovi", "dovi ", "dvhe", "dvh1",
            " profile 5", "profile 5", " profile 7", "profile 7", " profile 8", "profile 8",
            " dv ", "dv.", ".dv.", "[dv]", "(dv)"
        ]
        let hasDV = textContainsAny(fullText, dvNeedles) || regexMatches(dvWordRegex, in: fullText)
        let hasFEL = regexMatches(felRegex, in: metadataText)
        let hasMEL = regexMatches(melRegex, in: metadataText)
        tags.isDolbyVision = hasDV || hasFEL || hasMEL
        if tags.isDolbyVision {
            if hasFEL && !hasMEL {
                tags.isFEL = true
            } else if hasMEL && !hasFEL {
                tags.isMEL = true
            }
        }
        // Match HDR markers as standalone release tokens. `HDRip` is a common
        // SDR release label (High Definition rip), not an HDR transfer.
        tags.isHDR = tags.isDolbyVision || textContainsHDRToken(fullText)
        tags.isAtmos = textContainsAny(fullText, [
            "atmos", "truehd atmos", "ddp atmos", "eac3 atmos", "dd+ atmos"
        ])
        let cachedNeedles = [
            "⚡", "[cached]", "(cached)", " cached", "cached ",
            "[rd+", "rd+", "[pm+", "pm+", "[tb+", "tb+", "torbox+",
            "instant", "debrid +"
        ]
        tags.isCached = (isCachedHint == true) || textContainsAny(fullText, cachedNeedles)
        tags.isAV1 = textContainsAV1Token(fullText)
        tags.isHEVC = textContainsHEVCToken(fullText)
        tags.isAVC = textContainsAVCToken(fullText)
        if let bingeGroup, !bingeGroup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            tags.bingeGroup = bingeGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let addonName, !addonName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            tags.addonName = addonName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let releaseFingerprint, !releaseFingerprint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            tags.releaseFingerprint = releaseFingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return tags
    }

    static func parse(stream: NuvioStream) -> StreamQualityTags {
        let streamId = stream.id
        let streamUrl = stream.url ?? ""
        let streamName = stream.name ?? ""
        let streamDesc = stream.description ?? ""
        let streamFile = stream.filename ?? ""
        let cachedFlag = stream.isCached == true ? "1" : "0"
        let notPlayableFlag = stream.isNotPlayable ? "notPlayable" : "playable"
        let cacheKey = "\(streamId)::\(streamUrl)::\(streamName)::\(streamDesc)::\(streamFile)::\(cachedFlag)::\(notPlayableFlag)" as NSString
        if let cached = streamTagsCache.object(forKey: cacheKey) {
            return cached.tags
        }

        var tags = parse(
            name: stream.name,
            description: stream.description,
            filename: stream.filename,
            url: stream.url,
            bingeGroup: stream.isNotPlayable ? nil : stream.bingeGroup,
            addonName: stream.addonName,
            isCachedHint: stream.isCached,
            releaseFingerprint: nil
        )
        if stream.isNotPlayable {
            tags.bingeGroup = nil
            tags.releaseFingerprint = nil
        } else {
            tags.releaseFingerprint = syntheticBingeGroup(for: stream, existingTags: tags)
        }
        streamTagsCache.setObject(BoxedStreamQualityTags(tags), forKey: cacheKey)
        return tags
    }

    /// Higher is a better match to the previously watched stream / quality prefs.
    func matchScore(against preferred: StreamQualityTags) -> Int {
        // Preferred quality tags must have valid resolution (>= 720p), or a valid bingeGroup/releaseFingerprint.
        guard preferred.resolution >= 720 || preferred.bingeGroup != nil || preferred.releaseFingerprint != nil else { return 0 }
        if resolution == 0 && bingeGroup == nil && releaseFingerprint == nil { return -300_000 }

        var score = 0
        if let preferredGroup = preferred.bingeGroup,
           let group = bingeGroup,
           preferredGroup.compare(group, options: .caseInsensitive) == .orderedSame {
            // Stremio defines bingeGroup specifically for matching the same
            // release across episodes. Only reward if the current stream is also valid (>= 720p or matches preferred resolution).
            if resolution >= 720 || resolution == preferred.resolution {
                score += 500_000
            }
        } else if let preferredFingerprint = preferred.releaseFingerprint,
                  let fingerprint = releaseFingerprint,
                  preferredFingerprint.compare(fingerprint, options: .caseInsensitive) == .orderedSame {
            // Synthetic release fingerprint match (same release group, resolution tier, and addon)
            if resolution >= 720 || resolution == preferred.resolution {
                score += 400_000
            }
        }

        if let preferredAddon = preferred.addonName,
           let addon = addonName,
           preferredAddon.compare(addon, options: .caseInsensitive) == .orderedSame {
            // Only reward addon continuity if the stream has a valid resolution (not an unknown/ticket entry).
            if resolution >= 720 {
                if preferred.resolution > 0 && resolution == preferred.resolution {
                    // Strong continuity boost for same addon AND exact same resolution tier
                    score += 250_000
                } else {
                    score += 50_000
                }
            }
        }
        if preferred.isDolbyVision, isDolbyVision { score += 80_000 }
        else if preferred.isHDR, isHDR { score += 50_000 }
        else if preferred.hasVisualPreference, hasVisualPreference { score += 20_000 }

        if preferred.isAtmos, isAtmos { score += 40_000 }

        if preferred.resolution > 0, resolution > 0 {
            let delta = abs(preferred.resolution - resolution)
            score += max(0, 30_000 - delta * 8)
        }

        if preferred.isCached, isCached { score += 15_000 }
        if resolution < 720 { score -= 150_000 }
        return score
    }

    /// Canonical token-based resolution parsing matching Android TV's `resolutionValue`.
    static func resolution(in text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let lower = text.lowercased()
        let nsRange = NSRange(lower.startIndex..., in: lower)
        for rule in resolutionRegexes {
            if rule.regex.firstMatch(in: lower, range: nsRange) != nil {
                return rule.res
            }
        }
        return 0
    }

    /// Canonical release quality classification matching Android TV's `streamQuality`.
    static func quality(in text: String) -> DebridStreamQuality {
        guard !text.isEmpty else { return .unknown }
        let lower = text.lowercased()

        if lower.contains("remux") { return .blurayRemux }
        if lower.contains("blu-ray") || lower.contains("bluray") || lower.contains("bdrip") || lower.contains("brrip") { return .bluray }
        if lower.contains("web-dl") || lower.contains("webdl") { return .webDl }
        if lower.contains("webrip") || lower.contains("web-rip") { return .webrip }
        if lower.contains("hdrip") { return .hdrip }
        if lower.contains("hd-rip") || lower.contains("hcrip") { return .hdRip }
        if lower.contains("dvdrip") { return .dvdrip }
        if lower.contains("hdtv") { return .hdtv }

        let nsRange = NSRange(lower.startIndex..., in: lower)
        if camRegex.firstMatch(in: lower, range: nsRange) != nil { return .cam }
        if tsRegex.firstMatch(in: lower, range: nsRange) != nil { return .ts }
        if tcRegex.firstMatch(in: lower, range: nsRange) != nil { return .tc }
        if scrRegex.firstMatch(in: lower, range: nsRange) != nil { return .scr }
        return .unknown
    }

    private static func textContainsAny(_ text: String, _ needles: [String]) -> Bool {
        needles.contains { text.contains($0) }
    }

    private static func regexMatches(_ regex: NSRegularExpression, in text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let nsRange = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: nsRange) != nil
    }

    private static func textContainsHDRToken(_ text: String) -> Bool {
        regexMatches(hdrRegex, in: text)
    }

    private static func textContainsAV1Token(_ text: String) -> Bool {
        regexMatches(av1Regex, in: text)
    }

    private static func textContainsHEVCToken(_ text: String) -> Bool {
        regexMatches(hevcRegex, in: text)
    }

    private static func textContainsAVCToken(_ text: String) -> Bool {
        regexMatches(avcRegex, in: text)
    }
}

/// Profile-scoped memory of the last stream quality for a title, so resume can
/// re-scrape a fresh link that still matches DV / HDR / Atmos / resolution.
/// Keys live in the active profile's `UserDefaults` suite via `ProfileSettings`.
enum LastStreamQualityStore {
    private static let prefix = "nuvio.tv.lastStreamQuality."
    private static let storageDirectoryName = "lastStreamQuality"
    static let maxEntries = 200
    private static let lock = NSLock()
    /// The records of one profile as its file holds them, guarded by `lock`.
    ///
    /// While a title's sources arrive, each add-on answer asks for the title's last quality,
    /// and each time the whole file was read and decoded on the main thread, or the profile's
    /// whole settings walked when it has no file. Kept under the profile's storage key, which
    /// every call works out again: what was read for one profile is never served to another.
    private static var cached: (key: String, records: [String: StreamQualityTags])?
    /// Called with the storage key each time the records are read from storage.
    static var onStorageReadForTesting: ((String) -> Void)?

    static func save(metaId: String, tags: StreamQualityTags, profileId: String? = nil) {
        // Never persist low-resolution (< 720p), unknown, or ticket streams as the title's preferred quality
        guard tags.resolution >= 720 else { return }
        let trimmedId = metaId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        var records = loadRecords(profileId: profileId)
        records[trimmedId] = tags
        persistRecords(records, profileId: profileId, keeping: trimmedId)

        // Clear legacy UserDefaults key if present: removing an absent key still tells
        // every observer of the profile's settings that they changed.
        defaults(for: profileId).setIfChanged(nil, forKey: prefix + trimmedId)
    }

    /// Saves the quality only. Every place that starts a source saves its group itself
    /// (`BingeGroupStore.save`), which also keeps the group of a source under 720p.
    static func save(metaId: String, stream: NuvioStream, profileId: String? = nil) {
        if SmartPlaybackSelector.isLowQualityOrTicketStream(stream) { return }
        var tags = StreamQualityTags.parse(stream: stream)
        if tags.resolution == 0 {
            tags.resolution = SmartPlaybackSelector.inferredResolution(for: stream)
        }
        guard tags.resolution >= 720 else { return }
        save(metaId: metaId, tags: tags, profileId: profileId)
    }

    static func save(
        metaId: String,
        name: String?,
        description: String?,
        filename: String?,
        url: String?,
        profileId: String? = nil
    ) {
        let tags = StreamQualityTags.parse(
            name: name,
            description: description,
            filename: filename,
            url: url
        )
        save(metaId: metaId, tags: tags, profileId: profileId)
    }

    static func load(metaId: String, profileId: String? = nil) -> StreamQualityTags? {
        let trimmedId = metaId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { return nil }

        lock.lock()
        defer { lock.unlock() }

        let records = loadRecords(profileId: profileId)
        let loadedTags: StreamQualityTags? = {
            if let tags = records[trimmedId] {
                return tags.resolution >= 720 ? tags : nil
            }
            let key = prefix + trimmedId
            let store = defaults(for: profileId)
            guard let data = store.data(forKey: key) else { return nil }
            guard let tags = try? JSONDecoder().decode(StreamQualityTags.self, from: data) else { return nil }
            store.removeObject(forKey: key)
            if tags.resolution >= 720 {
                var updated = records
                updated[trimmedId] = tags
                persistRecords(updated, profileId: profileId, keeping: trimmedId)
                return tags
            }
            return nil
        }()

        if var tags = loadedTags {
            if let binge = BingeGroupStore.load(seriesId: trimmedId, profileId: profileId) {
                if tags.bingeGroup == nil { tags.bingeGroup = binge.bingeGroup }
                if tags.addonName == nil { tags.addonName = binge.addonName }
                if tags.releaseFingerprint == nil { tags.releaseFingerprint = binge.releaseFingerprint }
            }
            return tags
        } else if let binge = BingeGroupStore.load(seriesId: trimmedId, profileId: profileId),
                  binge.resolution >= 720,
                  binge.bingeGroup != nil || binge.releaseFingerprint != nil {
            return StreamQualityTags(
                resolution: binge.resolution,
                isCached: binge.isCached,
                quality: binge.quality,
                bingeGroup: binge.bingeGroup,
                addonName: binge.addonName,
                releaseFingerprint: binge.releaseFingerprint
            )
        }
        return nil
    }

    /// Safe IDs for matching remembered stream preferences across IMDb, TMDB,
    /// and prefixed series aliases without bare numeric IDs that can collide
    /// between movies and series.
    static func preferredSeriesCandidateKeys(
        metaId: String,
        meta: NuvioMeta? = nil
    ) -> [String] {
        var keys: [String] = []
        func appendUnique(_ raw: String?) {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  !keys.contains(trimmed) else { return }
            keys.append(trimmed)
        }

        let trimmed = metaId.trimmingCharacters(in: .whitespacesAndNewlines)
        appendUnique(trimmed)
        if !trimmed.isEmpty {
            appendUnique(NuvioMeta.canonicalImdbID(from: trimmed))
            if trimmed.hasPrefix("series:") {
                appendUnique(String(trimmed.dropFirst(7)))
            }
        }
        if let meta {
            appendUnique(meta.id)
            if let imdb = meta.imdbId {
                appendUnique(NuvioMeta.canonicalImdbID(from: imdb))
            }
            appendUnique(NuvioMeta.canonicalImdbID(from: meta.id))
            if let tmdb = meta.tmdbId, tmdb > 0 {
                appendUnique("tmdb:\(tmdb)")
            }
        }
        return keys
    }

    /// Loads remembered quality and binge-group identifiers across safe ID
    /// aliases. `BingeGroupStore` also retains sub-720p selections and
    /// mid-playback source switches, so when it holds a binge group or release
    /// fingerprint its latest record wins over older `LastStreamQualityStore`
    /// identity fields.
    static func loadPreferred(
        metaId: String,
        fallbackContentId: String? = nil,
        meta: NuvioMeta? = nil,
        profileId: String? = nil
    ) -> StreamQualityTags? {
        var keys = preferredSeriesCandidateKeys(metaId: metaId, meta: meta)
        if let fallbackContentId {
            for key in preferredSeriesCandidateKeys(metaId: fallbackContentId) where !keys.contains(key) {
                keys.append(key)
            }
        }
        let quality = keys.lazy.compactMap { load(metaId: $0, profileId: profileId) }.first
        let binge = keys
            .compactMap { BingeGroupStore.load(seriesId: $0, profileId: profileId) }
            .max { $0.timestamp < $1.timestamp }

        if var tags = quality {
            if let binge, binge.bingeGroup != nil || binge.releaseFingerprint != nil {
                tags.bingeGroup = binge.bingeGroup
                tags.releaseFingerprint = binge.releaseFingerprint
                if let addon = binge.addonName {
                    tags.addonName = addon
                }
            }
            return tags
        }
        if let binge, binge.bingeGroup != nil || binge.releaseFingerprint != nil {
            return StreamQualityTags(
                resolution: binge.resolution,
                isCached: binge.isCached,
                quality: binge.quality,
                bingeGroup: binge.bingeGroup,
                addonName: binge.addonName,
                releaseFingerprint: binge.releaseFingerprint
            )
        }
        return nil
    }

    private static func storageKey(for profileId: String?) -> String {
        let id = profileId ?? WatchedStore.activeProfileId ?? ProfileSettings.activeProfileID ?? "default"
        return "lastStreamQuality.\(id)"
    }

    private static func loadRecords(profileId: String?) -> [String: StreamQualityTags] {
        let key = storageKey(for: profileId)
        if let cached, cached.key == key { return cached.records }
        onStorageReadForTesting?(key)
        if let data = LargePayloadStore.read(key: key, directory: storageDirectoryName),
           let decoded = try? JSONDecoder().decode([String: StreamQualityTags].self, from: data) {
            cached = (key, decoded)
            return decoded
        }

        // Migrate any legacy records from UserDefaults
        let store = defaults(for: profileId)
        var migrated: [String: StreamQualityTags] = [:]
        for (k, _) in store.dictionaryRepresentation() where k.hasPrefix(prefix) {
            let metaId = String(k.dropFirst(prefix.count))
            if let data = store.data(forKey: k),
               let tags = try? JSONDecoder().decode(StreamQualityTags.self, from: data),
               tags.resolution >= 720 {
                migrated[metaId] = tags
            }
            store.removeObject(forKey: k)
        }
        cached = (key, migrated)
        if !migrated.isEmpty {
            persistRecords(migrated, profileId: profileId)
        }
        return migrated
    }

    private static func persistRecords(_ records: [String: StreamQualityTags], profileId: String?, keeping savedId: String? = nil) {
        let key = storageKey(for: profileId)
        // Every writer comes through here with `lock` held: only a finished write is kept.
        cached = nil
        if records.isEmpty {
            LargePayloadStore.remove(key: key, directory: storageDirectoryName)
            return
        }
        var bounded = Dictionary(uniqueKeysWithValues: records.prefix(maxEntries).map { ($0.key, $0.value) })
        // A dictionary has no order, so its first entries are an arbitrary set: the title
        // just saved takes the place of one of them when it was left out.
        if let savedId, bounded[savedId] == nil, let saved = records[savedId], let dropped = bounded.keys.first {
            bounded[dropped] = nil
            bounded[savedId] = saved
        }
        guard let data = try? JSONEncoder().encode(bounded) else { return }
        if LargePayloadStore.write(data, key: key, directory: storageDirectoryName) {
            cached = (key, bounded)
        }
    }

    private static func defaults(for profileId: String?) -> UserDefaults {
        let id = profileId ?? WatchedStore.activeProfileId ?? ProfileSettings.activeProfileID
        if let id {
            return ProfileSettings.store(for: id)
        }
        return ProfileSettings.current
    }
}

/// Profile-scoped memory of the exact playable link used for the latest
/// in-progress movie or episode. Progress providers do not retain source URLs,
/// so this stays separate from their authoritative resume position.
enum LastPlaybackStreamStore {
    private static let prefix = "nuvio.tv.lastPlaybackStream."
    private static let storageDirectoryName = "lastPlaybackStream"
    static let maxEntries = 300
    private static let lock = NSLock()
    /// What the last `save` wrote and when, guarded by `lock`.
    ///
    /// The player repeats one save every five seconds for as long as a title plays, and only
    /// `savedAt` differs between them. Each repeat read and decoded the whole file, encoded it
    /// again and rewrote it atomically, on the main thread. A repeat of the same record inside
    /// `repeatSaveWindow` is skipped: `savedAt` only feeds a time-to-live measured in hours.
    private static var lastSave: (signature: String, at: Date)?
    private static let repeatSaveWindow: TimeInterval = 60
    /// Maximum time-to-live (2 hours) for cached remote/debrid stream URLs.
    /// Local files (SMB, localhost, private LAN) do not expire based on this TTL.
    public static let remoteStreamTTL: TimeInterval = 7200

    /// Returns the effective remote stream TTL for the profile.
    /// When Reuse Last Link is enabled, this reflects the user-configured cache duration
    /// (1 hour to 7 days, default 24 hours). When disabled, it stays at the default 2 hours (7200s).
    public static func effectiveRemoteStreamTTL(profileId: String? = nil) -> TimeInterval {
        let store = defaults(for: profileId)
        guard store.bool(forKey: SettingsKey.reuseLastLink) else {
            return remoteStreamTTL
        }
        let hours = store.object(forKey: SettingsKey.reuseLastLinkCacheHours) as? Int ?? 24
        guard hours > 0 else { return remoteStreamTTL }
        return TimeInterval(hours * 3600)
    }

    private struct Record: Codable {
        let url: String
        let httpHeaders: [String: String]?
        let season: Int?
        let episode: Int?
        let savedAt: Date?
        /// The source the link was played from (`NuvioStream.id`). A resolved debrid
        /// link matches no source in the list, so the player's Sources panel needs this
        /// to mark the one playing. Nil in records saved before it was stored.
        let sourceID: String?
    }

    public static func candidateKeys(for metaId: String, meta: NuvioMeta? = nil) -> [String] {
        var keys = [String]()
        let trimmed = metaId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            keys.append(trimmed)
            if let imdb = NuvioMeta.canonicalImdbID(from: trimmed), !keys.contains(imdb) {
                keys.append(imdb)
            }
            if trimmed.hasPrefix("movie:") {
                let stripped = String(trimmed.dropFirst(6))
                if !keys.contains(stripped) { keys.append(stripped) }
            } else if trimmed.hasPrefix("series:") {
                let stripped = String(trimmed.dropFirst(7))
                if !keys.contains(stripped) { keys.append(stripped) }
            } else if trimmed.hasPrefix("tmdb:") {
                let stripped = String(trimmed.dropFirst(5))
                if !keys.contains(stripped) { keys.append(stripped) }
            }
        }
        if let meta {
            let metaTrimmed = meta.id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !metaTrimmed.isEmpty && !keys.contains(metaTrimmed) {
                keys.append(metaTrimmed)
            }
            if let imdb = meta.imdbId.flatMap(NuvioMeta.canonicalImdbID(from:)), !keys.contains(imdb) {
                keys.append(imdb)
            }
            if let imdbFromId = NuvioMeta.canonicalImdbID(from: meta.id), !keys.contains(imdbFromId) {
                keys.append(imdbFromId)
            }
            if let tmdb = meta.tmdbId, tmdb > 0 {
                let tmdbKey = "tmdb:\(tmdb)"
                if !keys.contains(tmdbKey) { keys.append(tmdbKey) }
                let rawTmdb = String(tmdb)
                if !keys.contains(rawTmdb) { keys.append(rawTmdb) }
            }
        }
        return keys
    }

    private static func matchesEpisode(recordSeason: Int?, recordEpisode: Int?, requestedSeason: Int?, requestedEpisode: Int?) -> Bool {
        if (requestedSeason == nil || requestedSeason == 0) && (requestedEpisode == nil || requestedEpisode == 0) {
            return (recordSeason == nil || recordSeason == 0) && (recordEpisode == nil || recordEpisode == 0)
        }
        return recordSeason == requestedSeason && recordEpisode == requestedEpisode
    }

    private static func isRemoteExpiringURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString) else { return false }
        if url.scheme?.lowercased() == "smb" { return false }
        guard let host = url.host?.lowercased() else { return false }
        if host == "127.0.0.1" || host == "localhost" { return false }
        if host.hasPrefix("192.168.") || host.hasPrefix("10.") || host.hasPrefix("172.16.") || host.hasPrefix("172.17.") || host.hasPrefix("172.18.") || host.hasPrefix("172.19.") || host.hasPrefix("172.2") || host.hasPrefix("172.30.") || host.hasPrefix("172.31.") {
            return false
        }
        return true
    }

    static func save(
        metaId: String,
        url: String,
        httpHeaders: [String: String] = [:],
        sourceID: String? = nil,
        season: Int?,
        episode: Int?,
        meta: NuvioMeta? = nil,
        profileId: String? = nil,
        savedAt: Date = Date()
    ) {
        let cleanUrl = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMetaId = metaId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMetaId.isEmpty, !cleanUrl.isEmpty, URL(string: cleanUrl) != nil else { return }

        let record = Record(
            url: cleanUrl,
            httpHeaders: httpHeaders.isEmpty || NASFolder.has(cleanUrl) ? nil : httpHeaders,
            season: season,
            episode: episode,
            savedAt: savedAt,
            sourceID: (sourceID ?? "").isEmpty ? nil : sourceID
        )

        lock.lock()
        defer { lock.unlock() }

        let keys = candidateKeys(for: trimmedMetaId, meta: meta)
        let headerSignature = httpHeaders.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        // Every field of `Record` but `savedAt` belongs here: a save that changes any of them
        // (the source the link was played from, say) is not a repeat and must be written.
        let signature = [
            storageKey(for: profileId), keys.joined(separator: ","), cleanUrl,
            season.map(String.init) ?? "-", episode.map(String.init) ?? "-", headerSignature,
            record.sourceID ?? "-"
        ].joined(separator: "|")
        if let lastSave, lastSave.signature == signature {
            let elapsed = savedAt.timeIntervalSince(lastSave.at)
            if elapsed >= 0, elapsed < repeatSaveWindow { return }
        }

        var records = loadRecords(profileId: profileId)
        for key in keys {
            records[key] = record
        }
        persistRecords(records, profileId: profileId)
        // After `persistRecords`, which forgets the previous one.
        lastSave = (signature, savedAt)

        let store = defaults(for: profileId)
        for key in keys {
            let legacyKey = prefix + key
            if store.object(forKey: legacyKey) != nil {
                store.removeObject(forKey: legacyKey)
            }
        }
    }

    static func load(
        metaId: String,
        season: Int?,
        episode: Int?,
        meta: NuvioMeta? = nil,
        profileId: String? = nil,
        now: Date = Date(),
        customTTL: TimeInterval? = nil
    ) -> (url: String, httpHeaders: [String: String])? {
        let trimmedMetaId = metaId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMetaId.isEmpty else { return nil }

        let ttl = customTTL ?? effectiveRemoteStreamTTL(profileId: profileId)

        lock.lock()
        defer { lock.unlock() }

        var records = loadRecords(profileId: profileId)
        let keys = candidateKeys(for: trimmedMetaId, meta: meta)

        for key in keys {
            if let record = records[key],
               matchesEpisode(recordSeason: record.season, recordEpisode: record.episode, requestedSeason: season, requestedEpisode: episode) {
                if isRemoteExpiringURL(record.url) {
                    if let savedAt = record.savedAt {
                        if now.timeIntervalSince(savedAt) > ttl {
                            records.removeValue(forKey: key)
                            persistRecords(records, profileId: profileId)
                            return nil
                        }
                    } else {
                        records.removeValue(forKey: key)
                        persistRecords(records, profileId: profileId)
                        return nil
                    }
                }
                // A download is played from its file for as long as that is there.
                guard let url = DownloadFiles.current(record.url) else { return nil }
                return (url, record.httpHeaders ?? (NASFolder.has(url) ? NASFolder.saved?.headers() : nil) ?? [:])
            }
        }

        // Legacy fallback from UserDefaults
        let store = defaults(for: profileId)
        for key in keys {
            let legacyKey = prefix + key
            if let data = store.data(forKey: legacyKey),
               let record = try? JSONDecoder().decode(Record.self, from: data) {
                store.removeObject(forKey: legacyKey)
                if matchesEpisode(recordSeason: record.season, recordEpisode: record.episode, requestedSeason: season, requestedEpisode: episode) {
                    if isRemoteExpiringURL(record.url) {
                        if let savedAt = record.savedAt, now.timeIntervalSince(savedAt) <= ttl {
                            var updated = records
                            updated[key] = record
                            persistRecords(updated, profileId: profileId)
                            return (record.url, record.httpHeaders ?? [:])
                        }
                        return nil
                    }
                    var updated = records
                    updated[key] = record
                    persistRecords(updated, profileId: profileId)
                    return (record.url, record.httpHeaders ?? [:])
                }
            }
        }
        return nil
    }

    /// The source the saved link for this title or episode was played from, or nil
    /// when its record has none. Ask after `load` returned the link: it finds the
    /// same record, and it neither expires nor removes anything.
    static func sourceID(
        metaId: String,
        season: Int?,
        episode: Int?,
        meta: NuvioMeta? = nil,
        profileId: String? = nil
    ) -> String? {
        let trimmedMetaId = metaId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMetaId.isEmpty else { return nil }

        lock.lock()
        defer { lock.unlock() }

        let records = loadRecords(profileId: profileId)
        for key in candidateKeys(for: trimmedMetaId, meta: meta) {
            if let record = records[key],
               matchesEpisode(recordSeason: record.season, recordEpisode: record.episode, requestedSeason: season, requestedEpisode: episode) {
                return record.sourceID
            }
        }
        return nil
    }

    static func remove(
        metaId: String,
        season: Int? = nil,
        episode: Int? = nil,
        meta: NuvioMeta? = nil,
        profileId: String? = nil
    ) {
        let trimmedMetaId = metaId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMetaId.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        var records = loadRecords(profileId: profileId)
        let keys = candidateKeys(for: trimmedMetaId, meta: meta)
        var changed = false
        for key in keys {
            if let existing = records[key] {
                if (season == nil && episode == nil) || matchesEpisode(recordSeason: existing.season, recordEpisode: existing.episode, requestedSeason: season, requestedEpisode: episode) {
                    records.removeValue(forKey: key)
                    changed = true
                }
            }
        }
        if changed {
            persistRecords(records, profileId: profileId)
        }

        let store = defaults(for: profileId)
        for key in keys {
            let legacyKey = prefix + key
            if season == nil && episode == nil {
                store.removeObject(forKey: legacyKey)
                continue
            }
            if let data = store.data(forKey: legacyKey),
               let record = try? JSONDecoder().decode(Record.self, from: data) {
                if matchesEpisode(recordSeason: record.season, recordEpisode: record.episode, requestedSeason: season, requestedEpisode: episode) {
                    store.removeObject(forKey: legacyKey)
                }
            }
        }
    }

    private static func storageKey(for profileId: String?) -> String {
        let id = profileId ?? WatchedStore.activeProfileId ?? ProfileSettings.activeProfileID ?? "default"
        return "lastPlaybackStream.\(id)"
    }

    private static func loadRecords(profileId: String?) -> [String: Record] {
        let key = storageKey(for: profileId)
        if let data = LargePayloadStore.read(key: key, directory: storageDirectoryName),
           let decoded = try? JSONDecoder().decode([String: Record].self, from: data) {
            return decoded
        }

        let store = defaults(for: profileId)
        var migrated: [String: Record] = [:]
        for (k, _) in store.dictionaryRepresentation() where k.hasPrefix(prefix) {
            let metaId = String(k.dropFirst(prefix.count))
            if let data = store.data(forKey: k),
               let record = try? JSONDecoder().decode(Record.self, from: data) {
                migrated[metaId] = record
            }
            store.removeObject(forKey: k)
        }
        if !migrated.isEmpty {
            persistRecords(migrated, profileId: profileId)
        }
        return migrated
    }

    private static func persistRecords(_ records: [String: Record], profileId: String?) {
        // Every writer comes through here with `lock` held: the file no longer matches `lastSave`.
        lastSave = nil
        let key = storageKey(for: profileId)
        if records.isEmpty {
            LargePayloadStore.remove(key: key, directory: storageDirectoryName)
            return
        }
        // One save writes the same `savedAt` under every id of a title: the key settles the order.
        let bounded = Dictionary(
            uniqueKeysWithValues: records
                .sorted { ($0.value.savedAt ?? .distantPast, $0.key) > ($1.value.savedAt ?? .distantPast, $1.key) }
                .prefix(maxEntries)
                .map { ($0.key, $0.value) }
        )
        guard let data = try? JSONEncoder().encode(bounded) else { return }
        LargePayloadStore.write(data, key: key, directory: storageDirectoryName)
    }

    private static func defaults(for profileId: String?) -> UserDefaults {
        let id = profileId ?? WatchedStore.activeProfileId ?? ProfileSettings.activeProfileID
        if let id {
            return ProfileSettings.store(for: id)
        }
        return ProfileSettings.current
    }
}

/// Lightweight badges shown on stream rows (not full Badger packs).
enum StreamBadgeKind: String, CaseIterable, Identifiable {
    case dolbyVision = "DV"
    case dolbyVisionFEL = "DV FEL"
    case dolbyVisionMEL = "DV MEL"
    case hdr = "HDR"
    case atmos = "Atmos"
    case fourK = "4K"
    case fullHD = "1080p"
    case cached = "Cached"
    case hevc = "HEVC"
    case avc = "AVC"
    case av1 = "AV1"

    var id: String { rawValue }

    var tint: (bg: Double, fg: Double) {
        switch self {
        case .dolbyVision, .dolbyVisionFEL, .dolbyVisionMEL: return (0.45, 1)
        case .hdr: return (0.35, 1)
        case .atmos: return (0.28, 1)
        case .fourK: return (0.22, 1)
        case .fullHD: return (0.16, 1)
        case .cached: return (0.20, 1)
        case .hevc: return (0.26, 1)
        case .avc: return (0.18, 1)
        case .av1: return (0.30, 1)
        }
    }

    static func badges(for tags: StreamQualityTags) -> [StreamBadgeKind] {
        var list: [StreamBadgeKind] = []
        if tags.isDolbyVision {
            if tags.isFEL {
                list.append(.dolbyVisionFEL)
            } else if tags.isMEL {
                list.append(.dolbyVisionMEL)
            } else {
                list.append(.dolbyVision)
            }
        } else if tags.isHDR {
            list.append(.hdr)
        }
        if tags.isAtmos { list.append(.atmos) }
        if tags.resolution >= 2160 { list.append(.fourK) }
        else if tags.resolution >= 1080 { list.append(.fullHD) }
        if tags.isHEVC { list.append(.hevc) }
        else if tags.isAV1 { list.append(.av1) }
        else if tags.isAVC { list.append(.avc) }
        if tags.isCached { list.append(.cached) }
        return list
    }

    static func badges(for stream: NuvioStream) -> [StreamBadgeKind] {
        badges(for: StreamQualityTags.parse(stream: stream))
    }
}

// MARK: - Android TV stream badges

/// The image-backed badge pack format used by Android TV. Keeping the wire
/// shape here lets tvOS consume the same hosted JSON without making the stream
/// model carry presentation-only state.
struct StreamBadgeFilter: Codable, Equatable {
    var id: String = ""
    var groupId: String = ""
    var name: String = ""
    var pattern: String = ""
    var imageURL: String = ""
    var isEnabled: Bool = true
    var tagColor: String = ""
    var tagStyle: String = ""
    var textColor: String = ""
    var borderColor: String = ""
    init(
        id: String = "",
        groupId: String = "",
        name: String = "",
        pattern: String = "",
        imageURL: String = "",
        isEnabled: Bool = true,
        tagColor: String = "",
        tagStyle: String = "",
        textColor: String = "",
        borderColor: String = ""
    ) {
        self.id = id
        self.groupId = groupId
        self.name = name
        self.pattern = pattern
        self.imageURL = imageURL
        self.isEnabled = isEnabled
        self.tagColor = tagColor
        self.tagStyle = tagStyle
        self.textColor = textColor
        self.borderColor = borderColor
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        groupId = try container.decodeIfPresent(String.self, forKey: .groupId) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        pattern = try container.decodeIfPresent(String.self, forKey: .pattern) ?? ""
        imageURL = try container.decodeIfPresent(String.self, forKey: .imageURL)
            ?? (try container.decodeIfPresent(String.self, forKey: .imageUrl)) ?? ""
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        tagColor = try container.decodeIfPresent(String.self, forKey: .tagColor) ?? ""
        tagStyle = try container.decodeIfPresent(String.self, forKey: .tagStyle) ?? ""
        textColor = try container.decodeIfPresent(String.self, forKey: .textColor) ?? ""
        borderColor = try container.decodeIfPresent(String.self, forKey: .borderColor) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(groupId, forKey: .groupId)
        try container.encode(name, forKey: .name)
        try container.encode(pattern, forKey: .pattern)
        try container.encode(imageURL, forKey: .imageURL)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(tagColor, forKey: .tagColor)
        try container.encode(tagStyle, forKey: .tagStyle)
        try container.encode(textColor, forKey: .textColor)
        try container.encode(borderColor, forKey: .borderColor)
    }

    private enum CodingKeys: String, CodingKey {
        case id, groupId, name, pattern, imageURL, imageUrl, isEnabled, tagColor, tagStyle, textColor, borderColor
    }

    /// Canonical resolution tier (e.g. 2160 for 4K, 1080 for 1080p) if this filter represents a resolution badge.
    var resolutionTier: Int? {
        let key = " \(name) \(id) ".lowercased()
        func hasToken(_ pat: String) -> Bool {
            key.range(
                of: #"(?:^|[^a-z0-9])(?:"# + pat + #")(?:[^a-z0-9]|$)"#,
                options: .regularExpression
            ) != nil
        }
        if hasToken("4k|2160p?|uhd") { return 2160 }
        if hasToken("1440p?|2k|qhd") { return 1440 }
        if hasToken("1080p?|fhd") { return 1080 }
        if hasToken("720p?|hd720|hd") { return 720 }
        if hasToken("480p?|sd480|sd") { return 480 }
        return nil
    }

    func isResolutionFilter(in groups: [StreamBadgeGroup] = []) -> Bool {
        if resolutionTier != nil { return true }
        if let group = groups.first(where: { $0.id == groupId }),
           group.name.localizedCaseInsensitiveContains("resolution") {
            return true
        }
        return groupId.localizedCaseInsensitiveContains("res")
    }

    var isSDRFilter: Bool {
        let key = " \(name) \(id) ".lowercased()
        return key.range(
            of: #"(?:^|[^a-z0-9])sdr(?:[^a-z0-9]|$)"#,
            options: .regularExpression
        ) != nil
    }

    var isHDRFilter: Bool {
        let key = " \(name) \(id) ".lowercased()
        return key.range(
            of: #"(?:^|[^a-z0-9])(?:hdr(?:10\+?|10p)?|dv|dovi|dolby\s*vision)(?:[^a-z0-9]|$)"#,
            options: .regularExpression
        ) != nil
    }
}

struct StreamBadgeGroup: Codable, Equatable {
    var id: String = ""
    var name: String = ""
    var color: String = ""
    var isExpanded: Bool = true

    init(
        id: String = "",
        name: String = "",
        color: String = "",
        isExpanded: Bool = true
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.isExpanded = isExpanded
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        color = try container.decodeIfPresent(String.self, forKey: .color) ?? ""
        isExpanded = try container.decodeIfPresent(Bool.self, forKey: .isExpanded) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(color, forKey: .color)
        try container.encode(isExpanded, forKey: .isExpanded)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, color, isExpanded
    }
}

struct StreamBadgeImport: Codable, Equatable, Identifiable {
    var sourceUrl: String
    var filters: [StreamBadgeFilter]
    var groups: [StreamBadgeGroup] = []
    var isActive: Bool = true

    var id: String { sourceUrl }
    var enabledFilterCount: Int { filters.filter(\.isEnabled).count }
}

struct StreamBadgeRules: Codable, Equatable {
    static let importLimit = 5
    var imports: [StreamBadgeImport] = []
    /// The packs, groups and badges picked in Manage Badges. Kept per profile beside the
    /// rules (`StreamBadgeSettingsStore`) and never written into the rules' JSON, which the
    /// account syncs to Nuvio on other devices. nil: the active pack's badges, in its order.
    var mix: StreamBadgeMix? = nil

    private enum CodingKeys: String, CodingKey {
        case imports
    }

    var activeImport: StreamBadgeImport? {
        imports.first(where: { $0.isActive })
    }

    func normalized() -> StreamBadgeRules {
        var result: [StreamBadgeImport] = []
        for item in imports {
            let url = item.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            let filters = item.filters.filter {
                !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !$0.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            guard !url.isEmpty, !filters.isEmpty else { continue }
            let normalized = StreamBadgeImport(
                sourceUrl: url,
                filters: filters,
                groups: item.groups,
                isActive: item.isActive
            )
            if let index = result.firstIndex(where: { $0.sourceUrl.caseInsensitiveCompare(url) == .orderedSame }) {
                result[index] = normalized
            } else if result.count < Self.importLimit {
                result.append(normalized)
            }
        }
        return StreamBadgeRules(imports: result, mix: mix)
    }

    func upserting(_ item: StreamBadgeImport, activate: Bool = true) -> StreamBadgeRules {
        var next = normalized().imports
        var item = item
        item.sourceUrl = item.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        item.isActive = activate
        if let index = next.firstIndex(where: { $0.sourceUrl.caseInsensitiveCompare(item.sourceUrl) == .orderedSame }) {
            next[index] = item
        } else {
            next.append(item)
        }
        if activate {
            next = next.map { current in
                var current = current
                current.isActive = current.sourceUrl.caseInsensitiveCompare(item.sourceUrl) == .orderedSame
                return current
            }
        }
        return StreamBadgeRules(imports: next).normalized()
    }

    func settingActive(sourceUrl: String) -> StreamBadgeRules {
        let sourceUrl = sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard imports.contains(where: { $0.sourceUrl.caseInsensitiveCompare(sourceUrl) == .orderedSame }) else {
            return normalized()
        }
        return StreamBadgeRules(imports: imports.map { item in
            var item = item
            item.isActive = item.sourceUrl.caseInsensitiveCompare(sourceUrl) == .orderedSame
            return item
        }).normalized()
    }

    /// Disabling the selected pack leaves its rules installed but stops badges
    /// from rendering. Enabling a pack makes it the selected source, preserving
    /// the Android TV one-pack-at-a-time behaviour.
    func settingEnabled(sourceUrl: String, isEnabled: Bool) -> StreamBadgeRules {
        guard isEnabled else {
            return StreamBadgeRules(imports: imports.map { item in
                var item = item
                if item.sourceUrl.caseInsensitiveCompare(sourceUrl) == .orderedSame {
                    item.isActive = false
                }
                return item
            }).normalized()
        }
        return settingActive(sourceUrl: sourceUrl)
    }

    func removing(sourceUrl: String) -> StreamBadgeRules {
        StreamBadgeRules(
            imports: imports.filter { $0.sourceUrl.caseInsensitiveCompare(sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame }
        ).normalized()
    }
}

/// Manage Badges: badges from several packs at once. Which packs are on, the groups'
/// order (the badges' order on a card), groups and badges turned off, and how many
/// badges a card shows at most.
struct StreamBadgeMix: Codable, Equatable {
    /// The packs that are on (their URLs), in the order they were turned on.
    var packs: [String] = []
    /// Groups top first (`groupKey`). Groups not listed follow, pack by pack, in each
    /// pack's own order.
    var groupOrder: [String] = []
    var hiddenGroups: [String] = []
    /// A group's badges in their order (`badgeKey`), by group key. Badges not listed
    /// follow in the pack's order.
    var badgeOrder: [String: [String]] = [:]
    /// Badges turned off: `groupKey`, a line break, `badgeKey`.
    var hiddenBadges: [String] = []
    /// At most this many badges on a card, the last groups' first to go; 0: all.
    var perCard: Int = 0
    /// Packs that have been on: a pack on for the first time beside another comes with its
    /// groups off, so only the groups picked are matched.
    var seenPacks: [String] = []

    static let perCardChoices = [0, 3, 4, 5, 6, 8, 10]

    init(
        packs: [String] = [],
        groupOrder: [String] = [],
        hiddenGroups: [String] = [],
        badgeOrder: [String: [String]] = [:],
        hiddenBadges: [String] = [],
        perCard: Int = 0,
        seenPacks: [String]? = nil
    ) {
        self.packs = packs
        self.groupOrder = groupOrder
        self.hiddenGroups = hiddenGroups
        self.badgeOrder = badgeOrder
        self.hiddenBadges = hiddenBadges
        self.perCard = perCard
        self.seenPacks = seenPacks ?? packs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        packs = (try? container.decodeIfPresent([String].self, forKey: .packs)) ?? []
        groupOrder = (try? container.decodeIfPresent([String].self, forKey: .groupOrder)) ?? []
        hiddenGroups = (try? container.decodeIfPresent([String].self, forKey: .hiddenGroups)) ?? []
        badgeOrder = (try? container.decodeIfPresent([String: [String]].self, forKey: .badgeOrder)) ?? [:]
        hiddenBadges = (try? container.decodeIfPresent([String].self, forKey: .hiddenBadges)) ?? []
        perCard = max(0, (try? container.decodeIfPresent(Int.self, forKey: .perCard)) ?? 0)
        seenPacks = (try? container.decodeIfPresent([String].self, forKey: .seenPacks)) ?? packs
    }

    private enum CodingKeys: String, CodingKey {
        case packs, groupOrder, hiddenGroups, badgeOrder, hiddenBadges, perCard, seenPacks
    }

    static func groupKey(pack: String, groupId: String) -> String {
        "\(pack.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())#\(groupId)"
    }

    static func hiddenBadgeKey(group: String, badge: String) -> String {
        "\(group)\n\(badge)"
    }

    func isOn(pack url: String) -> Bool {
        packs.contains { $0.caseInsensitiveCompare(url) == .orderedSame }
    }

    /// The mix with `pack` on. On for the first time beside a pack that is on, it comes with
    /// its groups off: only the groups picked are matched, and a pack can have many.
    func turningOn(pack: StreamBadgeImport) -> StreamBadgeMix {
        let url = pack.sourceUrl
        guard !isOn(pack: url) else { return self }
        var next = self
        let firstTime = !seenPacks.contains { $0.caseInsensitiveCompare(url) == .orderedSame }
        if firstTime {
            if !packs.isEmpty {
                for group in StreamBadgeLayout.groups(of: pack, mix: self) where !next.hiddenGroups.contains(group.key) {
                    next.hiddenGroups.append(group.key)
                }
            }
            next.seenPacks.append(url)
        }
        next.packs.append(url)
        return next
    }

    /// The mix with all of `pack`'s groups on or off.
    func settingAllGroups(of pack: StreamBadgeImport, isOn: Bool) -> StreamBadgeMix {
        let keys = Set(StreamBadgeLayout.groups(of: pack, mix: self).map(\.key))
        var next = self
        next.hiddenGroups.removeAll { keys.contains($0) }
        if !isOn { next.hiddenGroups.append(contentsOf: StreamBadgeLayout.groups(of: pack, mix: self).map(\.key)) }
        return next
    }

    /// The mix with `url` and everything kept for its groups left out.
    func removingPack(_ url: String) -> StreamBadgeMix {
        let prefix = Self.groupKey(pack: url, groupId: "")
        var next = self
        next.packs.removeAll { $0.caseInsensitiveCompare(url) == .orderedSame }
        next.seenPacks.removeAll { $0.caseInsensitiveCompare(url) == .orderedSame }
        next.groupOrder.removeAll { $0.hasPrefix(prefix) }
        next.hiddenGroups.removeAll { $0.hasPrefix(prefix) }
        next.hiddenBadges.removeAll { $0.hasPrefix(prefix) }
        next.badgeOrder = next.badgeOrder.filter { !$0.key.hasPrefix(prefix) }
        return next
    }
}

/// The groups of the packs that are on, in the mix's order, each with its badges.
enum StreamBadgeLayout {
    struct Badge: Identifiable, Equatable {
        /// Unique in its group: the filter's id, else its name.
        let key: String
        let filter: StreamBadgeFilter
        let isOn: Bool
        var id: String { key }
    }

    struct Group: Identifiable, Equatable {
        /// `StreamBadgeMix.groupKey`.
        let key: String
        let packURL: String
        let groupId: String
        let name: String
        let badges: [Badge]
        let isOn: Bool
        var id: String { key }
        var onCount: Int { badges.filter(\.isOn).count }
    }

    static func groups(rules: StreamBadgeRules, mix: StreamBadgeMix) -> [Group] {
        var natural: [Group] = []
        for url in mix.packs {
            guard let pack = rules.imports.first(where: { $0.sourceUrl.caseInsensitiveCompare(url) == .orderedSame }) else { continue }
            natural += groups(of: pack, mix: mix)
        }
        var rank: [String: Int] = [:]
        for (index, key) in mix.groupOrder.enumerated() where rank[key] == nil {
            rank[key] = index
        }
        return natural.enumerated().sorted { lhs, rhs in
            switch (rank[lhs.element.key], rank[rhs.element.key]) {
            case let (left?, right?): return left < right
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none): return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// A pack's groups in the order their badges first appear, each with its badges.
    static func groups(of pack: StreamBadgeImport, mix: StreamBadgeMix) -> [Group] {
        var ids: [String] = []
        var filtersByGroup: [String: [StreamBadgeFilter]] = [:]
        for filter in pack.filters {
            if filtersByGroup[filter.groupId] == nil { ids.append(filter.groupId) }
            filtersByGroup[filter.groupId, default: []].append(filter)
        }
        let hiddenGroups = Set(mix.hiddenGroups)
        let hiddenBadges = Set(mix.hiddenBadges)
        return ids.map { groupId in
            let key = StreamBadgeMix.groupKey(pack: pack.sourceUrl, groupId: groupId)
            let named = pack.groups.first { $0.id == groupId }?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = !named.isEmpty ? named : (groupId.isEmpty ? "Other" : groupId)
            var used = Set<String>()
            var badges = (filtersByGroup[groupId] ?? []).map { filter -> Badge in
                let base = filter.id.isEmpty ? "name:\(filter.name)" : "id:\(filter.id)"
                var badgeKey = base
                var copy = 2
                while !used.insert(badgeKey).inserted {
                    badgeKey = "\(base)#\(copy)"
                    copy += 1
                }
                let isOn = filter.isEnabled
                    && !hiddenBadges.contains(StreamBadgeMix.hiddenBadgeKey(group: key, badge: badgeKey))
                return Badge(key: badgeKey, filter: filter, isOn: isOn)
            }
            if let order = mix.badgeOrder[key], !order.isEmpty {
                var rank: [String: Int] = [:]
                for (index, badgeKey) in order.enumerated() where rank[badgeKey] == nil {
                    rank[badgeKey] = index
                }
                badges = badges.enumerated().sorted { lhs, rhs in
                    switch (rank[lhs.element.key], rank[rhs.element.key]) {
                    case let (left?, right?): return left < right
                    case (.some, .none): return true
                    case (.none, .some): return false
                    case (.none, .none): return lhs.offset < rhs.offset
                    }
                }.map(\.element)
            }
            return Group(
                key: key,
                packURL: pack.sourceUrl,
                groupId: groupId,
                name: name,
                badges: badges,
                isOn: !hiddenGroups.contains(key)
            )
        }
    }

    /// The badges a card may show, in order: groups that are on, badges that are on.
    static func orderedFilters(rules: StreamBadgeRules, mix: StreamBadgeMix) -> [(filter: StreamBadgeFilter, pack: String)] {
        groups(rules: rules, mix: mix)
            .filter(\.isOn)
            .flatMap { group in
                group.badges.filter(\.isOn).map { (filter: $0.filter, pack: group.packURL) }
            }
    }

    /// One name for a badge whichever pack it comes from: `1080p` and `1080` alike.
    static func sameBadgeName(_ name: String) -> String {
        var text = name.lowercased().filter { $0.isLetter || $0.isNumber }
        if text.count > 1, text.hasSuffix("p"), text.dropLast().allSatisfy(\.isNumber) {
            text.removeLast()
        }
        return text
    }
}

private struct StreamBadgePayload: Decodable {
    let filters: [StreamBadgeFilter]
    let groups: [StreamBadgeGroup]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        filters = try container.decodeIfPresent([StreamBadgeFilter].self, forKey: .filters) ?? []
        groups = try container.decodeIfPresent([StreamBadgeGroup].self, forKey: .groups) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case filters
        case groups
    }
}

private enum StreamBadgeRulesParser {
    static func parse(sourceUrl: String, data: Data) throws -> StreamBadgeImport {
        let payload = try JSONDecoder().decode(StreamBadgePayload.self, from: data)
        let filters = payload.filters.filter {
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !$0.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !filters.isEmpty else {
            throw NSError(domain: "NuvioStreamBadges", code: 1, userInfo: [NSLocalizedDescriptionKey: "Badge import did not contain any usable filters."])
        }
        return StreamBadgeImport(
            sourceUrl: sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            filters: filters,
            groups: payload.groups
        )
    }
}

enum StreamBadgePlacement: String, Codable, CaseIterable {
    case top = "TOP"
    case bottom = "BOTTOM"
}

struct StreamBadgeSettingsSnapshot: Equatable {
    var rules: StreamBadgeRules
    var showFileSizeBadges: Bool
    var showAddonLogo: Bool
    var badgePlacement: StreamBadgePlacement
    /// Draw `NuvioStreamBadge`s instead of the active badge pack's images.
    var useNuvioBadges: Bool = false
}

/// Profile-scoped storage and URL importer for Android TV-compatible badges.
enum StreamBadgeSettingsStore {
    static let changedNotification = Notification.Name("NuvioStreamBadgeSettingsChanged")
    static let goldBadgePackURL = "https://raw.githubusercontent.com/djgenesis/badges/refs/heads/main/gold_badges_complete.json"

    private static let storageDirectoryName = "StreamBadges"
    private static var cachedSnapshot: StreamBadgeSettingsSnapshot?
    private static var cachedProfileScope: String?
    private static var cachedRulesValue: String?
    private static var cachedMixValue: String?

    private static func storageKey(for profileScope: String) -> String {
        "rules.\(profileScope)"
    }

    /// Manage Badges' choices, beside the rules; not synced.
    private static func mixStorageKey(for profileScope: String) -> String {
        "mix.\(profileScope)"
    }

    private static func readMixData(for profileScope: String) -> Data? {
        LargePayloadStore.read(key: mixStorageKey(for: profileScope), directory: storageDirectoryName)
    }

    private static func readRulesData(for profileScope: String) -> Data? {
        if let data = LargePayloadStore.read(key: storageKey(for: profileScope), directory: storageDirectoryName) {
            return data
        }
        // Legacy migration: read from UserDefaults once, move to file storage, and purge preferences key
        let defaults = ProfileSettings.store(for: profileScope)
        if let legacyString = defaults.string(forKey: SettingsKey.streamBadgeRules),
           let data = legacyString.data(using: .utf8) {
            if LargePayloadStore.write(data, key: storageKey(for: profileScope), directory: storageDirectoryName) {
                defaults.removeObject(forKey: SettingsKey.streamBadgeRules)
            }
            return data
        }
        return nil
    }

    static var snapshot: StreamBadgeSettingsSnapshot {
        let profileScope = ProfileSettings.activeProfileScope
        let defaults = ProfileSettings.current
        let storedData = readRulesData(for: profileScope)
        let storedPlacement = defaults.string(forKey: SettingsKey.streamBadgePlacement)
        let storedFileSize = defaults.object(forKey: SettingsKey.showFileSizeBadges) as? Bool ?? true
        let storedAddonLogo = defaults.object(forKey: SettingsKey.showAddonLogo) as? Bool ?? false
        let storedNuvioBadges = defaults.bool(forKey: SettingsKey.streamNuvioBadges)
        let placement = StreamBadgePlacement(rawValue: storedPlacement ?? StreamBadgePlacement.bottom.rawValue) ?? .bottom

        let storedRulesValue = storedData != nil ? String(data: storedData!, encoding: .utf8) : nil
        let storedMixData = readMixData(for: profileScope)
        let storedMixValue = storedMixData.flatMap { String(data: $0, encoding: .utf8) }

        if cachedProfileScope == profileScope,
           cachedRulesValue == storedRulesValue,
           cachedMixValue == storedMixValue,
           let cachedSnapshot,
           cachedSnapshot.showFileSizeBadges == storedFileSize,
           cachedSnapshot.showAddonLogo == storedAddonLogo,
           cachedSnapshot.badgePlacement == placement,
           cachedSnapshot.useNuvioBadges == storedNuvioBadges {
            return cachedSnapshot
        }

        var rules: StreamBadgeRules
        if let storedData,
           let decoded = try? JSONDecoder().decode(StreamBadgeRules.self, from: storedData) {
            rules = decoded.normalized()
        } else {
            rules = StreamBadgeRules()
        }
        if let storedMixData {
            rules.mix = try? JSONDecoder().decode(StreamBadgeMix.self, from: storedMixData)
        }
        let snapshot = StreamBadgeSettingsSnapshot(
            rules: rules,
            showFileSizeBadges: storedFileSize,
            showAddonLogo: storedAddonLogo,
            badgePlacement: placement,
            useNuvioBadges: storedNuvioBadges
        )
        cachedProfileScope = profileScope
        cachedRulesValue = storedRulesValue
        cachedMixValue = storedMixValue
        cachedSnapshot = snapshot
        return snapshot
    }

    static func rawRulesJSON(for profileScope: String = ProfileSettings.activeProfileScope) -> String? {
        guard let data = readRulesData(for: profileScope) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func saveRawRulesJSON(_ raw: String?, for profileScope: String = ProfileSettings.activeProfileScope) {
        let defaults = ProfileSettings.store(for: profileScope)
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let data = raw.data(using: .utf8) else {
            guard readRulesData(for: profileScope) != nil else { return }
            LargePayloadStore.remove(key: storageKey(for: profileScope), directory: storageDirectoryName)
            defaults.removeObject(forKey: SettingsKey.streamBadgeRules)
            postChanged()
            return
        }
        if let decoded = try? JSONDecoder().decode(StreamBadgeRules.self, from: data) {
            saveRules(decoded, for: profileScope)
        } else if data != readRulesData(for: profileScope) {
            LargePayloadStore.write(data, key: storageKey(for: profileScope), directory: storageDirectoryName)
            defaults.removeObject(forKey: SettingsKey.streamBadgeRules)
            postChanged()
        }
    }

    static func removeRules(for profileScope: String) {
        LargePayloadStore.remove(key: storageKey(for: profileScope), directory: storageDirectoryName)
        LargePayloadStore.remove(key: mixStorageKey(for: profileScope), directory: storageDirectoryName)
        ProfileSettings.store(for: profileScope).removeObject(forKey: SettingsKey.streamBadgeRules)
        postChanged()
    }

    static func saveRules(_ rules: StreamBadgeRules, for profileScope: String = ProfileSettings.activeProfileScope) {
        let rules = rules.normalized()
        // The badge images come down now, not the first time a stream list shows them. Asked for
        // even when the rules are already stored: the system may have cleared some since.
        StreamBadgeImageStore.shared.prefetch(rules)
        // Compared decoded: the same rules are not always encoded to the same text.
        let storedData = readRulesData(for: profileScope)
        let stored = storedData.flatMap { try? JSONDecoder().decode(StreamBadgeRules.self, from: $0) }
        guard rules.imports.isEmpty ? storedData != nil : stored?.imports != rules.imports else { return }
        let defaults = ProfileSettings.store(for: profileScope)
        if rules.imports.isEmpty {
            LargePayloadStore.remove(key: storageKey(for: profileScope), directory: storageDirectoryName)
            defaults.removeObject(forKey: SettingsKey.streamBadgeRules)
        } else if let data = try? JSONEncoder().encode(rules) {
            LargePayloadStore.write(data, key: storageKey(for: profileScope), directory: storageDirectoryName)
            defaults.removeObject(forKey: SettingsKey.streamBadgeRules)
        }
        postChanged()
    }

    /// The settings kept beside the rules that `snapshot` reads, to tell whether a pull changed one.
    static func displaySettings(for profileScope: String) -> [NSObject?] {
        let defaults = ProfileSettings.store(for: profileScope)
        return [
            SettingsKey.showFileSizeBadges, SettingsKey.showAddonLogo,
            SettingsKey.streamBadgePlacement, SettingsKey.streamNuvioBadges
        ].map { defaults.object(forKey: $0) as? NSObject }
    }

    static func setPlacement(_ placement: StreamBadgePlacement) {
        ProfileSettings.current.set(placement.rawValue, forKey: SettingsKey.streamBadgePlacement)
        postChanged()
    }

    static func setShowFileSizeBadges(_ enabled: Bool) {
        ProfileSettings.current.set(enabled, forKey: SettingsKey.showFileSizeBadges)
        postChanged()
    }

    static func setShowAddonLogo(_ enabled: Bool) {
        ProfileSettings.current.set(enabled, forKey: SettingsKey.showAddonLogo)
        postChanged()
    }

    static func setUseNuvioBadges(_ enabled: Bool) {
        ProfileSettings.current.set(enabled, forKey: SettingsKey.streamNuvioBadges)
        postChanged()
    }

    static func setActiveSource(_ sourceUrl: String) {
        saveRules(snapshot.rules.settingActive(sourceUrl: sourceUrl))
    }

    static func setSourceEnabled(_ sourceUrl: String, isEnabled: Bool) {
        saveRules(snapshot.rules.settingEnabled(sourceUrl: sourceUrl, isEnabled: isEnabled))
    }

    static func removeSource(_ sourceUrl: String) {
        saveRules(snapshot.rules.removing(sourceUrl: sourceUrl))
    }

    // MARK: Manage Badges

    /// The mix in use, or, until Manage Badges saves one, one made from the active pack.
    static var currentMix: StreamBadgeMix {
        let rules = snapshot.rules
        return rules.mix ?? seededMix(for: rules)
    }

    static func seededMix(for rules: StreamBadgeRules) -> StreamBadgeMix {
        StreamBadgeMix(packs: rules.imports.filter(\.isActive).map(\.sourceUrl))
    }

    /// Saves the mix. Nuvio on other devices reads one active pack, so the rules keep the
    /// first pack that is on as the active one.
    static func saveMix(_ mix: StreamBadgeMix) {
        let profileScope = ProfileSettings.activeProfileScope
        guard let data = try? JSONEncoder().encode(mix) else { return }
        LargePayloadStore.write(data, key: mixStorageKey(for: profileScope), directory: storageDirectoryName)
        let rules = snapshot.rules
        let first = mix.packs.first { url in
            rules.imports.contains { $0.sourceUrl.caseInsensitiveCompare(url) == .orderedSame }
        }
        let wanted = first.map { rules.settingActive(sourceUrl: $0) }
            ?? StreamBadgeRules(imports: rules.imports.map { item in
                var item = item
                item.isActive = false
                return item
            }).normalized()
        if wanted.imports != rules.imports {
            saveRules(wanted, for: profileScope)
        } else {
            postChanged()
        }
    }

    static func setPackOn(_ sourceUrl: String, isOn: Bool) {
        var mix = currentMix
        if isOn {
            guard let pack = pack(sourceUrl) else { return }
            mix = mix.turningOn(pack: pack)
        } else {
            mix.packs.removeAll { $0.caseInsensitiveCompare(sourceUrl) == .orderedSame }
        }
        saveMix(mix)
    }

    static func setAllGroups(ofPack sourceUrl: String, isOn: Bool) {
        guard let pack = pack(sourceUrl) else { return }
        saveMix(currentMix.settingAllGroups(of: pack, isOn: isOn))
    }

    private static func pack(_ sourceUrl: String) -> StreamBadgeImport? {
        snapshot.rules.imports.first { $0.sourceUrl.caseInsensitiveCompare(sourceUrl) == .orderedSame }
    }

    /// Imports a pack and turns it on beside the packs that are on already (its groups off,
    /// when another pack is on).
    static func importPack(from rawUrl: String) async throws {
        let mix = currentMix
        _ = try await importRules(from: rawUrl)
        guard let pack = pack(normalizedImportURL(rawUrl)) else { return }
        saveMix(mix.turningOn(pack: pack))
    }

    static func removePack(_ sourceUrl: String) {
        let mix = currentMix.removingPack(sourceUrl)
        removeSource(sourceUrl)
        saveMix(mix)
    }

    static func setGroupOn(_ groupKey: String, isOn: Bool) {
        var mix = currentMix
        mix.hiddenGroups.removeAll { $0 == groupKey }
        if !isOn { mix.hiddenGroups.append(groupKey) }
        saveMix(mix)
    }

    /// `groupKeys`: every group, top first.
    static func setGroupOrder(_ groupKeys: [String]) {
        var mix = currentMix
        mix.groupOrder = groupKeys
        saveMix(mix)
    }

    static func setBadgeOn(group groupKey: String, badge badgeKey: String, isOn: Bool) {
        var mix = currentMix
        let key = StreamBadgeMix.hiddenBadgeKey(group: groupKey, badge: badgeKey)
        mix.hiddenBadges.removeAll { $0 == key }
        if !isOn { mix.hiddenBadges.append(key) }
        saveMix(mix)
    }

    /// `badgeKeys`: every badge of the group, first first.
    static func setBadgeOrder(group groupKey: String, badges badgeKeys: [String]) {
        var mix = currentMix
        mix.badgeOrder[groupKey] = badgeKeys
        saveMix(mix)
    }

    /// The group on again, with all its badges on, in the pack's order.
    static func resetGroup(_ groupKey: String) {
        var mix = currentMix
        let prefix = StreamBadgeMix.hiddenBadgeKey(group: groupKey, badge: "")
        mix.hiddenGroups.removeAll { $0 == groupKey }
        mix.hiddenBadges.removeAll { $0.hasPrefix(prefix) }
        mix.badgeOrder[groupKey] = nil
        saveMix(mix)
    }

    static func setPerCard(_ count: Int) {
        var mix = currentMix
        mix.perCard = max(0, count)
        saveMix(mix)
    }

    /// The tvOS Simulator's remote-keyboard bridge can turn the colon in a pasted
    /// scheme into `>`. Treat that one input artifact as its intended `://` separator
    /// so a valid HTTPS pack URL still imports.
    static func normalizedImportURL(_ rawUrl: String) -> String {
        let trimmedUrl = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedUrl.hasPrefix("https>//") {
            return "https://" + trimmedUrl.dropFirst("https>//".count)
        } else if trimmedUrl.hasPrefix("http>//") {
            return "http://" + trimmedUrl.dropFirst("http>//".count)
        }
        return trimmedUrl
    }

    static func importRules(from rawUrl: String) async throws -> StreamBadgeRules {
        let normalizedUrl = normalizedImportURL(rawUrl)
        guard let url = URL(string: normalizedUrl),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw NSError(domain: "NuvioStreamBadges", code: 2, userInfo: [NSLocalizedDescriptionKey: "Badge URL must start with http:// or https://."])
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        if let response = response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
            throw NSError(domain: "NuvioStreamBadges", code: response.statusCode, userInfo: [NSLocalizedDescriptionKey: "Badge server returned HTTP \(response.statusCode)."])
        }
        let imported = try StreamBadgeRulesParser.parse(sourceUrl: normalizedUrl, data: data)
        let current = snapshot.rules
        if !current.imports.contains(where: { $0.sourceUrl.caseInsensitiveCompare(normalizedUrl) == .orderedSame }),
           current.imports.count >= StreamBadgeRules.importLimit {
            throw NSError(domain: "NuvioStreamBadges", code: 3, userInfo: [NSLocalizedDescriptionKey: "You can import up to \(StreamBadgeRules.importLimit) badge URLs."])
        }
        let rules = current.upserting(imported)
        saveRules(rules)
        return rules
    }

    static func postChanged() {
        cachedSnapshot = nil
        cachedProfileScope = nil
        cachedRulesValue = nil
        cachedMixValue = nil
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: changedNotification, object: nil)
        }
    }
}

enum StreamBadgeMatcher {
    private struct CachedRegex {
        let expression: NSRegularExpression
        let requiresIndividualCandidates: Bool
    }

    private static var regexCache: [String: CachedRegex] = [:]
    private static var invalidPatterns: Set<String> = []
    /// Above the rules of several packs together: when the cache filled, it was emptied and
    /// every card compiled its rules again, so the badges came late.
    private static let regexCacheLimit = 4096

    static func matchedBadges(for stream: NuvioStream, rules: StreamBadgeRules) -> [StreamBadgeFilter] {
        if let mix = rules.mix {
            return mixedBadges(for: stream, rules: rules, mix: mix)
        }
        // Store snapshots are normalized before they reach the picker. Avoid
        // normalizing the complete badge pack again for every stream card.
        guard let active = rules.activeImport else { return [] }
        let candidates = matchCandidates(for: stream)
        guard let combinedCandidate = candidates.last else { return [] }
        let combinedRange = NSRange(
            combinedCandidate.startIndex..<combinedCandidate.endIndex,
            in: combinedCandidate
        )
        var result: [StreamBadgeFilter] = []
        var seen = Set<String>()
        for filter in active.filters where filter.isEnabled {
            guard let cached = regularExpression(for: filter.pattern) else { continue }
            var matched = cached.expression.firstMatch(
                in: combinedCandidate,
                range: combinedRange
            ) != nil

            // Joining fields preserves ordinary word/spacing boundaries and
            // reduces the normal path from up to eight regex scans to one.
            // Explicit start/end anchors still need the original per-field
            // behavior when the combined candidate does not match.
            if !matched, cached.requiresIndividualCandidates, candidates.count > 1 {
                matched = candidates.dropLast().contains { candidate in
                    let range = NSRange(candidate.startIndex..<candidate.endIndex, in: candidate)
                    return cached.expression.firstMatch(in: candidate, range: range) != nil
                }
            }
            guard matched else { continue }
            let key = (filter.imageURL.isEmpty ? filter.name : filter.imageURL).lowercased()
            if seen.insert(key).inserted { result.append(filter) }
        }
        return sanitizeMatchedBadges(result, for: stream, groups: active.groups)
    }

    private final class MatchedBadges: @unchecked Sendable {
        let badges: [StreamBadgeFilter]
        init(_ badges: [StreamBadgeFilter]) { self.badges = badges }
    }

    private struct MixedFilters {
        let rules: StreamBadgeRules
        let filters: [(filter: StreamBadgeFilter, pack: String)]
        let groups: [StreamBadgeGroup]
        /// A stream's badges by its text, for these rules: opening the same list again
        /// matches nothing again.
        let matched: NSCache<NSString, MatchedBadges> = {
            let cache = NSCache<NSString, MatchedBadges>()
            cache.countLimit = 3000
            return cache
        }()
    }

    private static let mixedFiltersLock = NSLock()
    private static var mixedFiltersCache: MixedFilters?

    /// The mix's badges in order, worked out once per rules.
    private static func mixedFilters(rules: StreamBadgeRules, mix: StreamBadgeMix) -> MixedFilters {
        mixedFiltersLock.lock()
        defer { mixedFiltersLock.unlock() }
        if let cached = mixedFiltersCache, cached.rules == rules { return cached }
        let packs = rules.imports.filter { mix.isOn(pack: $0.sourceUrl) }
        let made = MixedFilters(
            rules: rules,
            filters: StreamBadgeLayout.orderedFilters(rules: rules, mix: mix),
            groups: packs.flatMap(\.groups)
        )
        mixedFiltersCache = made
        return made
    }

    /// Badges from every pack that is on: groups and badges in the mix's order, a badge two
    /// packs both have once (from the higher group), at most `perCard`.
    private static func mixedBadges(for stream: NuvioStream, rules: StreamBadgeRules, mix: StreamBadgeMix) -> [StreamBadgeFilter] {
        let mixed = mixedFilters(rules: rules, mix: mix)
        guard !mixed.filters.isEmpty else { return [] }
        let candidates = matchCandidates(for: stream)
        guard let combinedCandidate = candidates.last else { return [] }
        let cacheKey = candidates.joined(separator: "\u{1F}") as NSString
        if let known = mixed.matched.object(forKey: cacheKey) { return known.badges }
        let combinedRange = NSRange(combinedCandidate.startIndex..<combinedCandidate.endIndex, in: combinedCandidate)
        var result: [StreamBadgeFilter] = []
        var seen = Set<String>()
        var packOfName: [String: String] = [:]
        for (filter, pack) in mixed.filters {
            guard let cached = regularExpression(for: filter.pattern) else { continue }
            var matched = cached.expression.firstMatch(in: combinedCandidate, range: combinedRange) != nil
            if !matched, cached.requiresIndividualCandidates, candidates.count > 1 {
                matched = candidates.dropLast().contains { candidate in
                    let range = NSRange(candidate.startIndex..<candidate.endIndex, in: candidate)
                    return cached.expression.firstMatch(in: candidate, range: range) != nil
                }
            }
            guard matched else { continue }
            let key = (filter.imageURL.isEmpty ? filter.name : filter.imageURL).lowercased()
            let name = StreamBadgeLayout.sameBadgeName(filter.name)
            if !name.isEmpty, let owner = packOfName[name], owner.caseInsensitiveCompare(pack) != .orderedSame {
                continue
            }
            guard seen.insert(key).inserted else { continue }
            if !name.isEmpty, packOfName[name] == nil { packOfName[name] = pack }
            result.append(filter)
        }
        let sanitized = sanitizeMatchedBadges(result, for: stream, groups: mixed.groups)
        let badges = mix.perCard > 0 ? Array(sanitized.prefix(mix.perCard)) : sanitized
        mixed.matched.setObject(MatchedBadges(badges), forKey: cacheKey)
        return badges
    }

    private static func sanitizeMatchedBadges(
        _ badges: [StreamBadgeFilter],
        for stream: NuvioStream,
        groups: [StreamBadgeGroup]
    ) -> [StreamBadgeFilter] {
        guard !badges.isEmpty else { return [] }

        // 1. Resolution mutual exclusivity:
        // A single stream file has one canonical resolution. Never show multiple resolution badges.
        let canonicalResolution = StreamQualityTags.parse(stream: stream).resolution
        let resolutionBadges = badges.filter { $0.isResolutionFilter(in: groups) }

        var winningResolutionBadge: StreamBadgeFilter?
        if !resolutionBadges.isEmpty {
            if canonicalResolution > 0 {
                // If stream is known to be e.g. 1080p, pick the badge matching canonical resolution
                winningResolutionBadge = resolutionBadges.first(where: { $0.resolutionTier == canonicalResolution })
            } else {
                // Unknown canonical resolution: take at most one resolution badge (highest tier or first matched)
                winningResolutionBadge = resolutionBadges.sorted {
                    ($0.resolutionTier ?? 0) > ($1.resolutionTier ?? 0)
                }.first
            }
        }

        // 2. Dynamic range mutual exclusivity:
        // SDR and HDR/DV cannot coexist. If any HDR/DV badge matched, strip SDR badges.
        let hasHDR = badges.contains { $0.isHDRFilter }

        var sanitized: [StreamBadgeFilter] = []
        for badge in badges {
            if badge.isResolutionFilter(in: groups) {
                if let winner = winningResolutionBadge, badge.id == winner.id && badge.name == winner.name {
                    sanitized.append(badge)
                    winningResolutionBadge = nil // ensure only added once
                }
                continue
            }
            if hasHDR && badge.isSDRFilter {
                continue
            }
            sanitized.append(badge)
        }

        return sanitized
    }

    /// Cards are matched on several threads at once (`TvStreamCardPresentationBuilder`).
    private static let regexCacheLock = NSLock()

    private static func regularExpression(for pattern: String) -> CachedRegex? {
        regexCacheLock.lock()
        defer { regexCacheLock.unlock() }
        if let cached = regexCache[pattern] {
            return cached
        }
        if invalidPatterns.contains(pattern) {
            return nil
        }

        let searched = droppingLeadingAnyText(pattern)
        guard let regex = try? NSRegularExpression(pattern: searched) else {
            invalidPatterns.insert(pattern)
            return nil
        }

        let cached = CachedRegex(
            expression: regex,
            requiresIndividualCandidates: hasFieldBoundaryAnchor(searched)
        )

        if regexCache.count >= regexCacheLimit {
            regexCache.removeAll(keepingCapacity: true)
            invalidPatterns.removeAll(keepingCapacity: true)
        }
        regexCache[pattern] = cached
        return cached
    }

    /// `(?is)^.*X` finds X anywhere: with the `s` flag `.` takes line breaks too, so `^.*` adds
    /// nothing. It did cost: the search tried X after every character instead of skipping to
    /// X's first letters, and `^` made the rule run again on each field of the stream. Some
    /// packs start every rule so; the badges of a list of them came late.
    static func droppingLeadingAnyText(_ pattern: String) -> String {
        guard pattern.hasPrefix("(?"), let close = pattern.firstIndex(of: ")") else { return pattern }
        let flags = pattern[pattern.index(pattern.startIndex, offsetBy: 2)..<close]
        guard flags.contains("s"), flags.allSatisfy({ $0.isLetter }) else { return pattern }
        let rest = pattern[pattern.index(after: close)...]
        let body: Substring
        if rest.hasPrefix("^.*?") {
            body = rest.dropFirst(4)
        } else if rest.hasPrefix("^.*"), !rest.hasPrefix("^.*+") {
            body = rest.dropFirst(3)
        } else {
            return pattern
        }
        guard !body.isEmpty, !"*+?{".contains(body.first!) else { return pattern }
        return "(?\(flags))\(body)"
    }

    /// Detect anchors that change meaning when separately searchable stream
    /// fields are joined. Carets inside character classes and escaped literals
    /// are deliberately ignored.
    private static func hasFieldBoundaryAnchor(_ pattern: String) -> Bool {
        var isEscaped = false
        var isInsideCharacterClass = false

        for scalar in pattern.unicodeScalars {
            if isEscaped {
                if !isInsideCharacterClass,
                   scalar == "A" || scalar == "Z" || scalar == "z" || scalar == "G" {
                    return true
                }
                isEscaped = false
                continue
            }

            switch scalar {
            case "\\":
                isEscaped = true
            case "[":
                isInsideCharacterClass = true
            case "]":
                isInsideCharacterClass = false
            case "^" where !isInsideCharacterClass,
                 "$" where !isInsideCharacterClass:
                return true
            default:
                break
            }
        }
        return false
    }

    static func matchCandidates(for stream: NuvioStream) -> [String] {
        // Exclude stream.url, stream.infoHash, and stream.sources. Transport URLs, hashes,
        // and tracker hints contain random tokens, hex strings, or route parameters (e.g. /4k/)
        // that trigger false-positive matches for resolution or source badges. Match solely
        // against clean release metadata, identical to Android TV's badgeMatchCandidates,
        // plus AIOStreams' own reading of the release, which a formatter may not show.
        let values = [
            stream.filename,
            stream.name,
            stream.description,
            stream.addonName,
            stream.releaseInfo
        ].compactMap { value -> String? in
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard values.count > 1 else { return values }
        return values + [values.joined(separator: " ")]
    }
}

enum StreamBadgeSizing {
    static func fileSizeBytes(for stream: NuvioStream) -> Int64? {
        if let videoSize = stream.videoSize, videoSize > 0 { return videoSize }
        let text = [stream.name, stream.description, stream.filename]
            .compactMap { $0 }
            .joined(separator: " ")
        let pattern = #"(\d+(?:[.,]\d+)?)\s*(TB|GB|MB|KB)"#
        guard let match = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let token = String(text[match])
        let numberText = token.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted)
            .first(where: { Double($0) != nil }) ?? "0"
        let number = Double(numberText.replacingOccurrences(of: ",", with: ".")) ?? 0
        let upper = token.uppercased()
        // Add-ons and Plex write decimal units (1 GB = 10^9 bytes).
        let multiplier: Double = upper.contains("TB") ? 1_000_000_000_000 :
            upper.contains("GB") ? 1_000_000_000 :
            upper.contains("MB") ? 1_000_000 : 1_000
        let bytes = Int64(number * multiplier)
        return bytes > 0 ? bytes : nil
    }

    static func fileSizeLabel(for stream: NuvioStream) -> String? {
        guard let bytes = fileSizeBytes(for: stream) else { return nil }
        // Decimal units, so the badge matches the size the source shows.
        let gigabytes = Double(bytes) / 1_000_000_000
        if gigabytes >= 1 {
            return String(format: "%.1f GB", gigabytes)
        }
        return "\(Int((Double(bytes) / 1_000_000).rounded())) MB"
    }
}
