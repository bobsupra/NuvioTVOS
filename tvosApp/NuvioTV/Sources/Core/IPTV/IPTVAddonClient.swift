import Foundation
import CryptoKit

/// A Live TV channel imported from an installed Stremio-protocol add-on.
/// Stream URLs are resolved lazily on preview or playback via `IPTVAddonClient`.
struct IPTVAddonChannel: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let metaID: String
    let metaType: String
    let name: String
    let logoURL: URL?
    let group: String?
    let guideID: String?
}

struct IPTVAddonPlayback: Equatable, Sendable {
    let url: URL
    let headers: [String: String]
}

struct IPTVAddonLoadedLineup: Sendable {
    let channels: [IPTVAddonChannel]
    let hasGuide: Bool
    var supportsLimit: Bool = false
}

/// One Live TV channel catalog offered by an installed add-on.
struct IPTVAddonCatalogChoice: Identifiable, Equatable, Sendable {
    let id: String
    let manifestURL: URL
    let addonName: String
    let addonLogoURL: URL?
    let catalogID: String
    let catalogType: String
    let listName: String
    let hasGuide: Bool

    var suggestedSourceName: String {
        let trimmedList = listName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAddon = addonName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedList.isEmpty { return trimmedAddon.isEmpty ? catalogID : trimmedAddon }
        if trimmedAddon.isEmpty { return trimmedList }
        let genericListNames: Set<String> = ["tv", "live", "live tv", "channels", "channel", "iptv"]
        if genericListNames.contains(trimmedList.lowercased()) {
            return trimmedAddon
        }
        return trimmedList
    }

    func matches(_ source: IPTVSource) -> Bool {
        guard source.kind == .addon,
              let sourceURL = URL(string: source.playlistURL),
              let sourceKey = IPTVAddonProtocol.canonicalManifestKey(for: sourceURL),
              let choiceKey = IPTVAddonProtocol.canonicalManifestKey(for: manifestURL),
              sourceKey == choiceKey,
              let sourceCatalogID = source.addonCatalogID,
              sourceCatalogID == catalogID,
              let sourceCatalogType = source.addonCatalogType else {
            return false
        }
        return sourceCatalogType.caseInsensitiveCompare(catalogType) == .orderedSame
    }
}

enum IPTVAddonError: Error, Equatable, Sendable {
    case invalidManifestURL
    case invalidCatalog
    case catalogNotFound
    case invalidResponse
    case httpStatus(Int)
    case rateLimited
    case tooLarge
    case noPlayableStream
}

struct IPTVAddonManifest: Equatable, Sendable {
    struct Catalog: Equatable, Sendable {
        let id: String
        let type: String
        let name: String
        let genreOptions: [String]
        let requiredExtras: Set<String>
        let extraNames: Set<String>
    }

    let id: String
    let name: String
    let logoURL: URL?
    let isEPGProvider: Bool
    let catalogs: [Catalog]
}

struct IPTVAddonCatalogMeta: Equatable, Sendable {
    let id: String
    let type: String
    let name: String
    let logoURL: URL?
    let primaryGenre: String?
}

enum IPTVAddonProtocol {
    static let channelURLScheme = "nuvio-addon"
    static let supportedCatalogTypes: Set<String> = ["tv", "channel", "channels", "live"]
    private static let excludedCatalogTokens = [
        "highlight", "replay", "recap", "catchup", "catch-up", "vod", "movie", "series"
    ]
    private static let trailingTypeSuffixRegex = try! NSRegularExpression(
        pattern: #"\s*\((?:tv|channel|channels|live)\)\s*$"#,
        options: [.caseInsensitive]
    )
    private static let nonStreamRegex = try! NSRegularExpression(
        pattern: #"support us|donat|buy me a coffee|patreon|ko-fi"#,
        options: [.caseInsensitive]
    )
    private static let private172Regex = try! NSRegularExpression(
        pattern: #"^172\.(?:1[6-9]|2\d|3[01])\."#
    )

    static func splitBaseAndQuery(from manifestURL: URL) -> (base: String, query: String)? {
        guard let scheme = manifestURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = manifestURL.host, !host.isEmpty else {
            return nil
        }
        let raw = manifestURL.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryPart: String
        var basePath: String
        if let queryStart = raw.firstIndex(of: "?") {
            basePath = String(raw[..<queryStart])
            queryPart = String(raw[queryStart...])
        } else {
            basePath = raw
            queryPart = ""
        }
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        let manifestSuffix = "/manifest.json"
        if basePath.lowercased().hasSuffix(manifestSuffix) {
            basePath = String(basePath.dropLast(manifestSuffix.count))
        }
        guard !basePath.isEmpty else { return nil }
        return (basePath, queryPart)
    }

    static func canonicalManifestKey(for manifestURL: URL) -> String? {
        guard let split = splitBaseAndQuery(from: manifestURL),
              var components = URLComponents(string: split.base) else {
            return nil
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        guard let normalizedBase = components.string else { return nil }
        return normalizedBase + split.query
    }

    static func manifestURL(from url: URL) -> URL? {
        guard let split = splitBaseAndQuery(from: url) else { return nil }
        return URL(string: "\(split.base)/manifest.json\(split.query)")
    }

    static func catalogURL(
        manifestURL: URL,
        type: String,
        catalogID: String,
        extra: [(String, String)] = []
    ) -> URL? {
        guard let split = splitBaseAndQuery(from: manifestURL) else { return nil }
        let encodedType = AddonTransportUrls.encodePathSegment(type)
        let encodedID = AddonTransportUrls.encodePathSegment(catalogID)
        let extraSegment: String
        if extra.isEmpty {
            extraSegment = ""
        } else {
            let pairs = extra.map { key, value in
                "\(AddonTransportUrls.encodePathSegment(key))=\(AddonTransportUrls.encodePathSegment(value))"
            }
            extraSegment = "/" + pairs.joined(separator: "&")
        }
        return URL(string: "\(split.base)/catalog/\(encodedType)/\(encodedID)\(extraSegment).json\(split.query)")
    }

    static func streamURL(manifestURL: URL, type: String, metaID: String) -> URL? {
        guard let split = splitBaseAndQuery(from: manifestURL) else { return nil }
        let encodedType = AddonTransportUrls.encodePathSegment(type)
        let encodedID = AddonTransportUrls.encodePathSegment(metaID)
        return URL(string: "\(split.base)/stream/\(encodedType)/\(encodedID).json\(split.query)")
    }

    static func channelURL(for channelID: String) -> URL? {
        URL(string: "\(channelURLScheme)://channel/\(channelID)")
    }

    static func isLocalHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower == "::1" || lower.hasPrefix("127.") ||
            lower.hasPrefix("10.") || lower.hasPrefix("192.168.") || lower.hasSuffix(".local") {
            return true
        }
        let range = NSRange(lower.startIndex..., in: lower)
        return private172Regex.firstMatch(in: lower, range: range) != nil
    }

    static func cleanCatalogName(_ raw: String) -> String {
        let range = NSRange(raw.startIndex..., in: raw)
        let withoutSuffix = trailingTypeSuffixRegex.stringByReplacingMatches(
            in: raw,
            range: range,
            withTemplate: ""
        )
        let trimmed = withoutSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let firstAlnum = trimmed.firstIndex(where: { char in
            char.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) })
        }) else {
            return trimmed
        }
        return String(trimmed[firstAlnum...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isLiveChannelCatalog(_ catalog: IPTVAddonManifest.Catalog) -> Bool {
        guard supportedCatalogTypes.contains(catalog.type.lowercased()) else { return false }
        let unsupportedRequired = catalog.requiredExtras.contains { extra in
            extra != "genre" && extra != "skip"
        }
        guard !unsupportedRequired else { return false }
        let haystack = "\(catalog.id) \(catalog.name)".lowercased()
        return !excludedCatalogTokens.contains { haystack.contains($0) }
    }

    static func hasNativeGuide(manifest: IPTVAddonManifest, catalog: IPTVAddonManifest.Catalog) -> Bool {
        manifest.isEPGProvider && catalog.extraNames.contains("date")
    }

    static func channelIdentity(sourceID: String, metaType: String, metaID: String) -> String {
        let parts = [sourceID, "addon", metaType.lowercased(), metaID]
        let identity = parts.map { "\($0.utf8.count):\($0)" }.joined()
        let digest = SHA256.hash(data: Data(identity.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func parseManifest(_ data: Data) throws -> IPTVAddonManifest {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw IPTVAddonError.invalidResponse
        }
        let id = trimmedString(root["id"]) ?? ""
        let name = trimmedString(root["name"]) ?? id
        let logoURL = trimmedString(root["logo"]).flatMap(webURL)
        let behaviorHints = root["behaviorHints"] as? [String: Any]
        let isEPGProvider = (behaviorHints?["epgProvider"] as? Bool) == true

        let rawCatalogs = root["catalogs"] as? [[String: Any]] ?? []
        var catalogs: [IPTVAddonManifest.Catalog] = []
        catalogs.reserveCapacity(rawCatalogs.count)

        for entry in rawCatalogs {
            guard let catalogID = trimmedString(entry["id"]),
                  let catalogType = trimmedString(entry["type"]) else { continue }
            let catalogName = trimmedString(entry["name"]) ?? catalogID

            var extraNames = Set<String>()
            var requiredExtras = Set<String>()
            var genreOptions: [String] = []

            if let extraArray = entry["extra"] as? [[String: Any]] {
                for extra in extraArray {
                    guard let extraName = trimmedString(extra["name"])?.lowercased() else { continue }
                    extraNames.insert(extraName)
                    if (extra["isRequired"] as? Bool) == true {
                        requiredExtras.insert(extraName)
                    }
                    if extraName == "genre", genreOptions.isEmpty,
                       let options = extra["options"] as? [Any] {
                        genreOptions = deduplicatedStrings(options)
                    }
                }
            }

            if let extraSupported = entry["extraSupported"] as? [Any] {
                for item in extraSupported {
                    if let name = trimmedString(item)?.lowercased() {
                        extraNames.insert(name)
                    }
                }
            }

            if let extraRequired = entry["extraRequired"] as? [Any] {
                for item in extraRequired {
                    if let name = trimmedString(item)?.lowercased() {
                        requiredExtras.insert(name)
                        extraNames.insert(name)
                    }
                }
            }

            if genreOptions.isEmpty, extraNames.contains("genre"),
               let legacyGenres = entry["genres"] as? [Any] {
                genreOptions = deduplicatedStrings(legacyGenres)
            }

            catalogs.append(IPTVAddonManifest.Catalog(
                id: catalogID,
                type: catalogType,
                name: catalogName,
                genreOptions: genreOptions,
                requiredExtras: requiredExtras,
                extraNames: extraNames
            ))
        }

        return IPTVAddonManifest(
            id: id,
            name: name,
            logoURL: logoURL,
            isEPGProvider: isEPGProvider,
            catalogs: catalogs
        )
    }

    static func choices(from manifest: IPTVAddonManifest, manifestURL: URL) -> [IPTVAddonCatalogChoice] {
        let addonDisplayName = manifest.name.isEmpty
            ? (manifestURL.host ?? manifest.id)
            : manifest.name
        let canonicalBase = canonicalManifestKey(for: manifestURL) ?? manifestURL.absoluteString
        var seen = Set<String>()
        var result: [IPTVAddonCatalogChoice] = []

        for catalog in manifest.catalogs where isLiveChannelCatalog(catalog) {
            let choiceID = "\(canonicalBase)|\(catalog.type.lowercased())|\(catalog.id)"
            guard seen.insert(choiceID).inserted else { continue }
            let cleaned = cleanCatalogName(catalog.name)
            let listName = cleaned.isEmpty ? catalog.id : cleaned
            result.append(IPTVAddonCatalogChoice(
                id: choiceID,
                manifestURL: manifestURL,
                addonName: addonDisplayName,
                addonLogoURL: manifest.logoURL,
                catalogID: catalog.id,
                catalogType: catalog.type,
                listName: listName,
                hasGuide: hasNativeGuide(manifest: manifest, catalog: catalog)
            ))
        }
        return result
    }

    struct CatalogPageResult: Sendable {
        let rawMetaCount: Int
        let metas: [IPTVAddonCatalogMeta]
    }

    static func parseCatalogMetas(_ data: Data) throws -> [IPTVAddonCatalogMeta] {
        try parseCatalogPage(data).metas
    }

    static func parseCatalogPage(_ data: Data) throws -> CatalogPageResult {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw IPTVAddonError.invalidResponse
        }
        let rawMetas = (root["metas"] as? [[String: Any]])
            ?? (root["metasDetailed"] as? [[String: Any]])
            ?? []
        var metas: [IPTVAddonCatalogMeta] = []
        metas.reserveCapacity(rawMetas.count)

        for entry in rawMetas {
            guard let id = trimmedString(entry["id"]),
                  let name = trimmedString(entry["name"]) else { continue }
            let type = trimmedString(entry["type"]) ?? ""
            let logo = (trimmedString(entry["logo"]) ?? trimmedString(entry["poster"])).flatMap(webURL)
            let primaryGenre = (entry["genres"] as? [Any])?.compactMap(trimmedString).first
            metas.append(IPTVAddonCatalogMeta(
                id: id,
                type: type,
                name: name,
                logoURL: logo,
                primaryGenre: primaryGenre
            ))
        }
        return CatalogPageResult(rawMetaCount: rawMetas.count, metas: metas)
    }

    static func parseStreams(_ data: Data) throws -> [IPTVAddonPlayback] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw IPTVAddonError.invalidResponse
        }
        let rawStreams = root["streams"] as? [[String: Any]] ?? []
        var result: [IPTVAddonPlayback] = []
        var seenURLs = Set<String>()

        for entry in rawStreams {
            let hints = entry["behaviorHints"] as? [String: Any]
            if (hints?["notPlayable"] as? Bool) == true || (hints?["action"] as? Bool) == true {
                continue
            }
            guard let rawURL = trimmedString(entry["url"]),
                  let url = webURL(rawURL) else { continue }

            let info = [entry["name"], entry["title"], entry["description"]]
                .compactMap(trimmedString)
                .joined(separator: " ")
            if !info.isEmpty {
                let range = NSRange(info.startIndex..., in: info)
                if nonStreamRegex.firstMatch(in: info, range: range) != nil {
                    continue
                }
            }

            guard seenURLs.insert(url.absoluteString).inserted else { continue }

            var headers: [String: String] = [:]
            if let proxyHeaders = hints?["proxyHeaders"] as? [String: Any],
               let requestHeaders = proxyHeaders["request"] as? [String: Any] {
                for (key, value) in requestHeaders {
                    if let stringValue = trimmedString(value) {
                        headers[key] = stringValue
                    }
                }
            }
            result.append(IPTVAddonPlayback(url: url, headers: headers))
        }
        return result
    }

    struct GuidePageResult: Sendable {
        let rawMetaCount: Int
        let metaIDs: [String]
        let programmes: [IPTVProgramme]
    }

    static func parseGuidePage(
        _ data: Data,
        channelIDs: Set<String>,
        window: Range<Date>
    ) throws -> GuidePageResult {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw IPTVAddonError.invalidResponse
        }
        let rawMetas = (root["metasDetailed"] as? [[String: Any]])
            ?? (root["metas"] as? [[String: Any]])
            ?? []
        var metaIDs: [String] = []
        metaIDs.reserveCapacity(rawMetas.count)
        var programmes: [IPTVProgramme] = []

        for entry in rawMetas {
            guard let id = trimmedString(entry["id"]) else { continue }
            metaIDs.append(id)
            if !channelIDs.isEmpty && !channelIDs.contains(id) { continue }
            guard let videos = entry["videos"] as? [[String: Any]] else { continue }
            for video in videos {
                guard let start = parseTimestamp(video["startTime"]),
                      let end = parseTimestamp(video["endTime"]),
                      start < end,
                      start < window.upperBound,
                      end > window.lowerBound else { continue }
                guard let title = trimmedString(video["title"]) ?? trimmedString(video["name"]) else { continue }
                programmes.append(IPTVProgramme(
                    channelID: id,
                    title: title,
                    start: start,
                    end: end
                ))
            }
        }
        return GuidePageResult(rawMetaCount: rawMetas.count, metaIDs: metaIDs, programmes: programmes)
    }

    static func parseTimestamp(_ value: Any?) -> Date? {
        if let number = value as? NSNumber {
            // Avoid treating JSON booleans as 0/1 timestamps.
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            let raw = number.doubleValue
            guard raw.isFinite, raw > 0 else { return nil }
            let seconds = raw >= 100_000_000_000 ? raw / 1_000.0 : raw
            return Date(timeIntervalSince1970: seconds)
        }
        guard let text = trimmedString(value) else { return nil }
        if let numeric = Double(text), numeric.isFinite, numeric > 0 {
            let seconds = numeric >= 100_000_000_000 ? numeric / 1_000.0 : numeric
            return Date(timeIntervalSince1970: seconds)
        }
        if let date = ISO8601DateFormatter.withFractionalSeconds.date(from: text) {
            return date
        }
        if let date = ISO8601DateFormatter.standard.date(from: text) {
            return date
        }
        return DateFormatter.utcLocalDateTime(from: text)
    }

    static func webURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    private static func trimmedString(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func deduplicatedStrings(_ items: [Any]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in items {
            guard let text = trimmedString(item), seen.insert(text).inserted else { continue }
            result.append(text)
        }
        return result
    }
}

private extension ISO8601DateFormatter {
    // ISO8601DateFormatter is not Sendable; create lightweight thread-local instances.
    static var withFractionalSeconds: ISO8601DateFormatter {
        let key = "nuvio.iptv.addon.iso8601.fractional"
        if let existing = Thread.current.threadDictionary[key] as? ISO8601DateFormatter {
            return existing
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        Thread.current.threadDictionary[key] = formatter
        return formatter
    }

    static var standard: ISO8601DateFormatter {
        let key = "nuvio.iptv.addon.iso8601.standard"
        if let existing = Thread.current.threadDictionary[key] as? ISO8601DateFormatter {
            return existing
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        Thread.current.threadDictionary[key] = formatter
        return formatter
    }
}

private extension DateFormatter {
    static func utcLocalDateTime(from text: String) -> Date? {
        let formats = ["yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss"]
        for format in formats {
            let key = "nuvio.iptv.addon.dt.\(format)"
            let formatter: DateFormatter
            if let existing = Thread.current.threadDictionary[key] as? DateFormatter {
                formatter = existing
            } else {
                formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = format
                formatter.isLenient = false
                Thread.current.threadDictionary[key] = formatter
            }
            if let date = formatter.date(from: text) {
                return date
            }
        }
        return nil
    }

    static func utcDayString(from date: Date) -> String {
        let key = "nuvio.iptv.addon.utcday"
        let formatter: DateFormatter
        if let existing = Thread.current.threadDictionary[key] as? DateFormatter {
            formatter = existing
        } else {
            formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyy-MM-dd"
            Thread.current.threadDictionary[key] = formatter
        }
        return formatter.string(from: date)
    }
}

/// Per-host background request pacer. Keeps catalog/guide fetches under internet add-on
/// rate limits (e.g. Pengu Play's 15 req/min) while leaving headroom for foreground stream
/// resolution, which never waits. Local-network add-ons are not paced.
actor IPTVAddonHostPacer {
    static let shared = IPTVAddonHostPacer()

    private let maxBackgroundPerMinute: Int
    private let windowSeconds: TimeInterval
    private var recentByHost: [String: [Date]] = [:]
    private var holdUntilByHost: [String: Date] = [:]

    init(maxBackgroundPerMinute: Int = 12, windowSeconds: TimeInterval = 60) {
        self.maxBackgroundPerMinute = max(1, maxBackgroundPerMinute)
        self.windowSeconds = max(1, windowSeconds)
    }

    func noteForegroundRequest(host: String, now: Date = Date()) {
        let key = host.lowercased()
        guard !IPTVAddonProtocol.isLocalHost(key) else { return }
        var queue = recentByHost[key] ?? []
        queue.removeAll { now.timeIntervalSince($0) >= windowSeconds }
        queue.append(now)
        recentByHost[key] = queue
    }

    func recordRateLimit(host: String, retryAfterSeconds: TimeInterval, now: Date = Date()) {
        let key = host.lowercased()
        let clamped = min(max(retryAfterSeconds, 5), 60)
        let until = now.addingTimeInterval(clamped)
        if let existing = holdUntilByHost[key], existing > until {
            return
        }
        holdUntilByHost[key] = until
    }

    /// Reserves a background request slot when available (returning `0`), or returns
    /// how long the caller should wait before retrying.
    func reserveBackgroundSlotOrDelay(host: String, now: Date = Date()) -> TimeInterval {
        let key = host.lowercased()
        if IPTVAddonProtocol.isLocalHost(key) { return 0 }
        if let holdUntil = holdUntilByHost[key] {
            let remaining = holdUntil.timeIntervalSince(now)
            if remaining > 0 { return remaining }
            holdUntilByHost.removeValue(forKey: key)
        }
        var queue = recentByHost[key] ?? []
        queue.removeAll { now.timeIntervalSince($0) >= windowSeconds }
        if queue.count < maxBackgroundPerMinute {
            queue.append(now)
            recentByHost[key] = queue
            return 0
        }
        recentByHost[key] = queue
        guard let oldest = queue.first else { return 0 }
        return max(0.05, windowSeconds - now.timeIntervalSince(oldest) + 0.05)
    }

    func paceBackground(host: String) async throws {
        while true {
            try Task.checkCancellation()
            let delay = reserveBackgroundSlotOrDelay(host: host)
            if delay <= 0 { return }
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }
}

/// Discovers Live TV channel catalogs exposed by installed Stremio add-ons.
enum IPTVAddonDiscovery {
    private static let maxConcurrentFetches = 4
    private static let maxManifestBytes = 4 * 1024 * 1024
    private static let manifestTimeout: TimeInterval = 15

    static func discoverChannelLists(
        manifestURLs: [URL],
        session: URLSession = .shared
    ) async -> [IPTVAddonCatalogChoice] {
        guard !manifestURLs.isEmpty else { return [] }

        var indexedResults: [Int: [IPTVAddonCatalogChoice]] = [:]
        var nextIndex = 0

        await withTaskGroup(of: (Int, [IPTVAddonCatalogChoice]).self) { group in
            func enqueue(_ index: Int) {
                let rawURL = manifestURLs[index]
                group.addTask {
                    guard !Task.isCancelled,
                          let manifestURL = IPTVAddonProtocol.manifestURL(from: rawURL) else {
                        return (index, [])
                    }
                    var request = URLRequest(
                        url: manifestURL,
                        cachePolicy: .reloadIgnoringLocalCacheData,
                        timeoutInterval: Self.manifestTimeout
                    )
                    request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
                    do {
                        let response = try await IPTVBoundedDataDownloader.download(
                            request,
                            in: session,
                            maximumBytes: Self.maxManifestBytes
                        )
                        let manifest = try IPTVAddonProtocol.parseManifest(response.data)
                        return (index, IPTVAddonProtocol.choices(from: manifest, manifestURL: manifestURL))
                    } catch {
                        return (index, [])
                    }
                }
            }

            while nextIndex < min(manifestURLs.count, maxConcurrentFetches) {
                enqueue(nextIndex)
                nextIndex += 1
            }

            while let (index, choices) = await group.next() {
                indexedResults[index] = choices
                if nextIndex < manifestURLs.count {
                    enqueue(nextIndex)
                    nextIndex += 1
                }
            }
        }

        var seenIDs = Set<String>()
        var ordered: [IPTVAddonCatalogChoice] = []
        for index in manifestURLs.indices {
            guard let choices = indexedResults[index] else { continue }
            for choice in choices where seenIDs.insert(choice.id).inserted {
                ordered.append(choice)
            }
        }
        return ordered
    }
}

/// Fetches a Stremio add-on's Live TV catalog, resolves channel stream URLs on demand,
/// and loads native Stremio EPG listings when the add-on advertises `epgProvider`.
actor IPTVAddonClient {
    private static let maximumChannels = min(30_000, IPTVImportLimits.maximumChannels)
    private static let maximumPages = 150
    private static let catalogPageLimit = 2_000
    private static let guidePageLimit = 1_000
    private static let maximumGuideDays = 9
    private static let maximumConcurrentGroups = 4
    private static let maxResponseBytes = 64 * 1024 * 1024
    private static let linkCacheTTL: TimeInterval = 3 * 60
    private static let maxCachedLinkEntries = 300
    private static let guideUpdateInterval: TimeInterval = 1.5

    private let manifestURL: URL
    private let catalogID: String
    private let catalogType: String
    private let sourceID: String
    private let sourceName: String
    private let session: URLSession
    private let pacer: IPTVAddonHostPacer?
    private let retryDelaySeconds: TimeInterval

    private var cachedSupportsLimit = false
    private var cachedHasGuide = false
    private var linkCache: [String: (fetchedAt: Date, links: [IPTVAddonPlayback])] = [:]

    init(
        manifestURL: URL,
        catalogID: String,
        catalogType: String,
        sourceID: String,
        sourceName: String,
        session: URLSession = .shared,
        pacer: IPTVAddonHostPacer? = .shared,
        retryDelaySeconds: TimeInterval = 3.0,
        initialHasGuide: Bool = false,
        initialSupportsLimit: Bool = false
    ) throws {
        guard IPTVAddonProtocol.manifestURL(from: manifestURL) != nil else {
            throw IPTVAddonError.invalidManifestURL
        }
        let trimmedCatalogID = catalogID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCatalogType = catalogType.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSourceID = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCatalogID.isEmpty, !trimmedCatalogType.isEmpty, !trimmedSourceID.isEmpty else {
            throw IPTVAddonError.invalidCatalog
        }
        self.manifestURL = manifestURL
        self.catalogID = trimmedCatalogID
        self.catalogType = trimmedCatalogType
        self.sourceID = trimmedSourceID
        self.sourceName = sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
        self.pacer = pacer
        self.retryDelaySeconds = max(0, retryDelaySeconds)
        self.cachedHasGuide = initialHasGuide
        self.cachedSupportsLimit = initialSupportsLimit
    }

    func loadLineup() async throws -> IPTVAddonLoadedLineup {
        guard let manifestEndpoint = IPTVAddonProtocol.manifestURL(from: manifestURL) else {
            throw IPTVAddonError.invalidManifestURL
        }
        let manifestData = try await fetch(url: manifestEndpoint, background: true)
        let manifest = try IPTVAddonProtocol.parseManifest(manifestData)
        guard let catalog = manifest.catalogs.first(where: {
            $0.id == catalogID && $0.type.caseInsensitiveCompare(catalogType) == .orderedSame
        }) else {
            throw IPTVAddonError.catalogNotFound
        }

        let supportsLimit = catalog.extraNames.contains("limit")
        let hasGuide = IPTVAddonProtocol.hasNativeGuide(manifest: manifest, catalog: catalog)
        cachedSupportsLimit = supportsLimit
        cachedHasGuide = hasGuide

        let pageLimit = supportsLimit ? Self.catalogPageLimit : nil
        let genres = catalog.genreOptions
        let targets: [String?] = genres.isEmpty ? [nil] : genres.map { Optional($0) }

        var groupResults: [(genre: String?, metas: [IPTVAddonCatalogMeta])] = Array(
            repeating: (nil, []),
            count: targets.count
        )
        var failureCount = 0
        var firstError: Error?

        try await withThrowingTaskGroup(of: (Int, String?, Result<[IPTVAddonCatalogMeta], Error>).self) { group in
            var nextIndex = 0

            func enqueue(_ index: Int) {
                let genre = targets[index]
                group.addTask {
                    do {
                        let metas = try await self.readCatalogPages(
                            genre: genre,
                            date: nil,
                            limit: pageLimit
                        )
                        return (index, genre, .success(metas))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        return (index, genre, .failure(error))
                    }
                }
            }

            while nextIndex < min(targets.count, Self.maximumConcurrentGroups) {
                enqueue(nextIndex)
                nextIndex += 1
            }

            while let (index, genre, result) = try await group.next() {
                try Task.checkCancellation()
                switch result {
                case .success(let metas):
                    groupResults[index] = (genre, metas)
                case .failure(let error):
                    failureCount += 1
                    if firstError == nil { firstError = error }
                    groupResults[index] = (genre, [])
                }
                if nextIndex < targets.count {
                    enqueue(nextIndex)
                    nextIndex += 1
                }
            }
        }

        // Some EPG-backed catalogs (such as Pengu Play's "Channels - TV") only return
        // entries when queried with a UTC `date` parameter.
        if groupResults.allSatisfy({ $0.metas.isEmpty }) && catalog.extraNames.contains("date") {
            let today = DateFormatter.utcDayString(from: Date())
            do {
                let byDay = try await readCatalogPages(genre: nil, date: today, limit: pageLimit)
                if !byDay.isEmpty {
                    groupResults = [(nil, byDay)]
                    failureCount = 0
                    firstError = nil
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failureCount += 1
                if firstError == nil { firstError = error }
            }
        }

        if groupResults.allSatisfy({ $0.metas.isEmpty }), let firstError, failureCount > 0 {
            throw firstError
        }

        var channels: [IPTVAddonChannel] = []
        var seenChannelIDs = Set<String>()
        let fallbackGroup = sourceName.isEmpty ? nil : sourceName

        outer: for (genre, metas) in groupResults {
            for meta in metas {
                if channels.count >= Self.maximumChannels { break outer }
                let resolvedType = meta.type.isEmpty ? catalogType : meta.type
                let id = IPTVAddonProtocol.channelIdentity(
                    sourceID: sourceID,
                    metaType: resolvedType,
                    metaID: meta.id
                )
                guard seenChannelIDs.insert(id).inserted else { continue }
                let resolvedGroup = genre ?? meta.primaryGenre ?? fallbackGroup
                channels.append(IPTVAddonChannel(
                    id: id,
                    metaID: meta.id,
                    metaType: resolvedType,
                    name: meta.name,
                    logoURL: meta.logoURL,
                    group: resolvedGroup,
                    guideID: hasGuide ? meta.id : nil
                ))
            }
        }

        return IPTVAddonLoadedLineup(channels: channels, hasGuide: hasGuide, supportsLimit: supportsLimit)
    }

    func resolve(_ channel: IPTVAddonChannel, attempt: Int = 0) async throws -> IPTVAddonPlayback {
        let now = Date()
        let cacheKey = "\(channel.metaType.lowercased())|\(channel.metaID)"
        if let cached = linkCache[cacheKey],
           now.timeIntervalSince(cached.fetchedAt) < Self.linkCacheTTL,
           attempt < cached.links.count,
           !cached.links.isEmpty {
            return cached.links[max(0, attempt) % cached.links.count]
        }

        guard let endpoint = IPTVAddonProtocol.streamURL(
            manifestURL: manifestURL,
            type: channel.metaType,
            metaID: channel.metaID
        ) else {
            throw IPTVAddonError.invalidManifestURL
        }
        let data = try await fetch(url: endpoint, background: false)
        let links = try IPTVAddonProtocol.parseStreams(data)
        guard !links.isEmpty else {
            throw IPTVAddonError.noPlayableStream
        }

        if linkCache.count >= Self.maxCachedLinkEntries {
            linkCache.removeAll(keepingCapacity: true)
        }
        linkCache[cacheKey] = (now, links)
        return links[max(0, attempt) % links.count]
    }

    func forgetCachedLinks(for channel: IPTVAddonChannel) {
        let cacheKey = "\(channel.metaType.lowercased())|\(channel.metaID)"
        linkCache.removeValue(forKey: cacheKey)
    }

    func loadGuide(
        channelIDs: Set<String>,
        window: Range<Date>,
        onUpdate: @escaping @MainActor @Sendable ([IPTVProgramme]) async -> Void
    ) async throws -> IPTVGuideBatch {
        guard cachedHasGuide else {
            return IPTVGuideBatch(programmes: [], failedFeedCount: 0)
        }

        let limit = cachedSupportsLimit ? Self.guidePageLimit : nil
        let now = Date()
        let daySeconds: TimeInterval = 24 * 60 * 60
        let startTimestamp = max(window.lowerBound.timeIntervalSince1970, now.timeIntervalSince1970 - daySeconds)
        var currentDay = Date(timeIntervalSince1970: floor(startTimestamp / daySeconds) * daySeconds)

        var published: [GuideProgrammeKey: IPTVProgramme] = [:]
        var answeredDays = 0
        var failedDays = 0
        var emptyFutureDays = 0
        var daysChecked = 0
        var lastPublishedAt: Date?
        var hasUnpublishedChanges = false

        while currentDay < window.upperBound && daysChecked < Self.maximumGuideDays {
            try Task.checkCancellation()
            let dateString = DateFormatter.utcDayString(from: currentDay)
            let beforeCount = published.count
            var skip = 0
            var gotDay = false
            var seenDayMetaIDs = Set<String>()

            for page in 0..<Self.maximumPages {
                try Task.checkCancellation()
                var extra: [(String, String)] = [("date", dateString)]
                if skip > 0 || limit != nil {
                    extra.append(("skip", String(skip)))
                }
                if let limit {
                    extra.append(("limit", String(limit)))
                }
                guard let url = IPTVAddonProtocol.catalogURL(
                    manifestURL: manifestURL,
                    type: catalogType,
                    catalogID: catalogID,
                    extra: extra
                ) else {
                    throw IPTVAddonError.invalidManifestURL
                }

                let data: Data
                do {
                    data = try await fetch(url: url, background: true)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if page == 0 { failedDays += 1 }
                    break
                }

                gotDay = true
                let parsed: IPTVAddonProtocol.GuidePageResult
                do {
                    parsed = try IPTVAddonProtocol.parseGuidePage(
                        data,
                        channelIDs: channelIDs,
                        window: window
                    )
                } catch {
                    if page == 0 { failedDays += 1 }
                    break
                }

                if parsed.rawMetaCount == 0 { break }
                var newIDs = 0
                for metaID in parsed.metaIDs {
                    if seenDayMetaIDs.insert(metaID).inserted {
                        newIDs += 1
                    }
                }
                for programme in parsed.programmes {
                    let key = GuideProgrammeKey(channelID: programme.channelID, start: programme.start)
                    if published[key] != nil || published.count < IPTVXMLTV.maximumProgrammes {
                        published[key] = programme
                        hasUnpublishedChanges = true
                    }
                }
                if newIDs == 0 || published.count >= IPTVXMLTV.maximumProgrammes { break }
                skip += parsed.rawMetaCount
            }

            if gotDay { answeredDays += 1 }
            let added = published.count - beforeCount
            let nowStep = Date()
            if hasUnpublishedChanges && lastPublishedAt.map({ nowStep.timeIntervalSince($0) >= Self.guideUpdateInterval }) != false {
                let sorted = published.values.sorted(by: Self.programmeOrder)
                await onUpdate(sorted)
                lastPublishedAt = nowStep
                hasUnpublishedChanges = false
            }

            if currentDay > now && added == 0 {
                emptyFutureDays += 1
                if emptyFutureDays >= 2 { break }
            } else {
                emptyFutureDays = 0
            }

            currentDay = currentDay.addingTimeInterval(daySeconds)
            daysChecked += 1
        }

        try Task.checkCancellation()
        guard answeredDays > 0 else {
            throw IPTVGuideLoadError.invalidResponse
        }
        let sorted = published.values.sorted(by: Self.programmeOrder)
        return IPTVGuideBatch(programmes: sorted, failedFeedCount: failedDays)
    }

    // MARK: - Private Networking

    private func readCatalogPages(
        genre: String?,
        date: String?,
        limit: Int?
    ) async throws -> [IPTVAddonCatalogMeta] {
        var collected: [IPTVAddonCatalogMeta] = []
        var seenIDs = Set<String>()
        var skip = 0

        for page in 0..<Self.maximumPages {
            try Task.checkCancellation()
            var extra: [(String, String)] = []
            if let genre { extra.append(("genre", genre)) }
            if let date { extra.append(("date", date)) }
            if skip > 0 || limit != nil { extra.append(("skip", String(skip))) }
            if let limit { extra.append(("limit", String(limit))) }

            guard let url = IPTVAddonProtocol.catalogURL(
                manifestURL: manifestURL,
                type: catalogType,
                catalogID: catalogID,
                extra: extra
            ) else {
                throw IPTVAddonError.invalidManifestURL
            }

            let data: Data
            do {
                data = try await fetch(url: url, background: true)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if page == 0 { throw error }
                // Some add-ons don't support `skip` pagination and return an error on page 2+.
                break
            }

            let parsed = try IPTVAddonProtocol.parseCatalogPage(data)
            if parsed.rawMetaCount == 0 { break }

            var added = 0
            for meta in parsed.metas {
                guard seenIDs.insert(meta.id).inserted else { continue }
                added += 1
                collected.append(meta)
                if collected.count >= Self.maximumChannels { break }
            }

            if added == 0 || collected.count >= Self.maximumChannels { break }
            skip += parsed.rawMetaCount
        }
        return collected
    }

    private func fetch(url: URL, background: Bool) async throws -> Data {
        let host = url.host?.lowercased() ?? url.absoluteString
        var rateLimitRetries = 0
        var retriedTransient = false

        while true {
            try Task.checkCancellation()
            if let pacer {
                if background {
                    try await pacer.paceBackground(host: host)
                } else {
                    await pacer.noteForegroundRequest(host: host)
                }
            }

            var request = URLRequest(
                url: url,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: background ? 45 : 30
            )
            request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")

            do {
                let response = try await IPTVBoundedDataDownloader.download(
                    request,
                    in: session,
                    maximumBytes: Self.maxResponseBytes
                )
                return response.data
            } catch is CancellationError {
                throw CancellationError()
            } catch IPTVBoundedDownloadError.httpStatus(429) {
                if let pacer {
                    await pacer.recordRateLimit(host: host, retryAfterSeconds: 20)
                }
                if !background || rateLimitRetries >= 3 {
                    throw IPTVAddonError.rateLimited
                }
                rateLimitRetries += 1
                if pacer == nil && retryDelaySeconds > 0 {
                    try await Task.sleep(nanoseconds: UInt64(retryDelaySeconds * 1_000_000_000))
                }
            } catch IPTVBoundedDownloadError.httpStatus(let code) {
                if !background || retriedTransient || (400..<500).contains(code) {
                    throw IPTVAddonError.httpStatus(code)
                }
                retriedTransient = true
                if retryDelaySeconds > 0 {
                    try await Task.sleep(nanoseconds: UInt64(retryDelaySeconds * 1_000_000_000))
                }
            } catch IPTVBoundedDownloadError.tooLarge {
                throw IPTVAddonError.tooLarge
            } catch IPTVBoundedDownloadError.invalidResponse {
                if !background || retriedTransient {
                    throw IPTVAddonError.invalidResponse
                }
                retriedTransient = true
                if retryDelaySeconds > 0 {
                    try await Task.sleep(nanoseconds: UInt64(retryDelaySeconds * 1_000_000_000))
                }
            } catch {
                if !background || retriedTransient {
                    throw error
                }
                retriedTransient = true
                if retryDelaySeconds > 0 {
                    try await Task.sleep(nanoseconds: UInt64(retryDelaySeconds * 1_000_000_000))
                }
            }
        }
    }

    private struct GuideProgrammeKey: Hashable {
        let channelID: String
        let start: Date
    }

    private static func programmeOrder(_ lhs: IPTVProgramme, _ rhs: IPTVProgramme) -> Bool {
        if lhs.channelID != rhs.channelID { return lhs.channelID < rhs.channelID }
        if lhs.start != rhs.start { return lhs.start < rhs.start }
        return lhs.title < rhs.title
    }
}
