import Foundation

// Xtream endpoint structure informed by OpenIPTV's XtreamAPIService at
// ec9c1a5e94555179a5d57926057e1287d9cc090f. See ThirdParty/OpenIPTV-LICENSE.txt.
enum IPTVXtreamOutput: String, Codable, CaseIterable, Sendable { case mpegTS = "ts", hls = "m3u8" }

/// Per-provider live stream transport preference (Automatic / HLS / MPEG-TS).
enum IPTVTransportPreference: String, Codable, CaseIterable, Equatable, Sendable {
    case automatic = "auto"
    case hls = "hls"
    case mpegTS = "ts"

    var xtreamOutput: IPTVXtreamOutput {
        switch self {
        case .hls: return .hls
        case .automatic, .mpegTS: return .mpegTS
        }
    }

    /// Rewrites compatible IPTV stream URLs (`.ts` / `.m3u8` path extensions or `output=`
    /// query parameters) to honor an explicit per-provider transport preference while
    /// preserving percent-encoded path credentials untouched.
    func resolvedStreamURL(from url: URL) -> URL {
        guard self != .automatic,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }

        if var queryItems = components.queryItems,
           let index = queryItems.firstIndex(where: { $0.name.lowercased() == "output" }),
           let current = queryItems[index].value?.lowercased() {
            switch self {
            case .hls where current == "ts" || current == "mpegts":
                queryItems[index].value = "m3u8"
                components.queryItems = queryItems
                return components.url ?? url
            case .mpegTS where current == "m3u8" || current == "hls":
                queryItems[index].value = "ts"
                components.queryItems = queryItems
                return components.url ?? url
            default:
                break
            }
        }

        let encodedPath = components.percentEncodedPath
        let lowerPath = encodedPath.lowercased()
        switch self {
        case .hls where lowerPath.hasSuffix(".ts"):
            components.percentEncodedPath = String(encodedPath.dropLast(3)) + ".m3u8"
            return components.url ?? url
        case .mpegTS where lowerPath.hasSuffix(".m3u8"):
            components.percentEncodedPath = String(encodedPath.dropLast(5)) + ".ts"
            return components.url ?? url
        default:
            return url
        }
    }
}

struct IPTVXtreamCredentials: Equatable {
    let server: URL
    let username: String
    let password: String
    var output: IPTVXtreamOutput = .mpegTS
    var userAgent: String? = nil
}

enum IPTVXtreamError: Error, Equatable {
    case invalidConfiguration
    case invalidResponse
    case httpStatus(Int)
    case blockedRedirect(status: Int, detail: String)
    case authenticationFailed
    case tooLarge
}

/// A bounded, in-memory summary of one lineup attempt. It stores only step
/// labels and fixed classifications/status codes; never request or response data.
final class IPTVXtreamLoadDiagnostic: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [String] = []
    private var redirects: [String] = []
    private var blockedRedirect: String?
    private var omittedRedirectCount = 0

    func record(step: String, result: String) {
        lock.lock()
        if steps.count < 6 { steps.append("\(step): \(result)") }
        lock.unlock()
    }

    func recordRedirect(step: String, status: Int, followed: Bool, detail: String? = nil) {
        lock.lock()
        let base = "\(step): HTTP \(status), \(followed ? "followed" : "blocked")"
        let result: String
        if !followed, let detail, !detail.isEmpty {
            result = "\(base) -> \(detail)"
        } else {
            result = base
        }
        if followed {
            if redirects.count < 3 { redirects.append(result) }
            else { omittedRedirectCount += 1 }
        } else {
            blockedRedirect = result
        }
        lock.unlock()
    }

    var summary: String {
        lock.lock()
        defer { lock.unlock() }
        let stepsText = steps.isEmpty ? "No request completed." : steps.joined(separator: "\n")
        var redirectLines = redirects
        if omittedRedirectCount > 0 { redirectLines.append("\(omittedRedirectCount) followed redirect(s) omitted") }
        if let blockedRedirect { redirectLines.append(blockedRedirect) }
        let redirectsText = redirectLines.isEmpty ? "Redirects: none." : "Redirects:\n" + redirectLines.joined(separator: "\n")
        return stepsText + "\n" + redirectsText
    }
}

struct IPTVXtreamClient {
    private let session: URLSession
    private static let maxBytes = 64 * 1024 * 1024

    init(session: URLSession = IPTVAuthenticatedSession.shared) { self.session = session }

    func loadChannels(credentials: IPTVXtreamCredentials, sourceID: String, diagnostic: IPTVXtreamLoadDiagnostic? = nil) async throws -> [IPTVChannel] {
        guard !sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            diagnostic?.record(step: "Configuration", result: "invalid source identifier")
            throw IPTVXtreamError.invalidConfiguration
        }
        let authData = try await request(credentials: credentials, action: nil, step: "Login", diagnostic: diagnostic)
        let auth: Authentication
        do {
            auth = try JSONDecoder().decode(Authentication.self, from: authData)
        } catch {
            diagnostic?.record(step: "Login", result: "invalid authentication response")
            throw error
        }
        guard auth.userInfo.auth.value == "1" else {
            diagnostic?.record(step: "Login", result: "provider rejected authentication")
            throw IPTVXtreamError.authenticationFailed
        }
        diagnostic?.record(step: "Login", result: "authentication accepted")
        // Categories enrich the channel list; an unavailable category endpoint
        // should not hide otherwise playable channels.
        var categoryNames: [String: String] = [:]
        do {
            let categories = try await request(credentials: credentials, action: "get_live_categories", step: "Live categories", diagnostic: diagnostic)
            let decoded: [Lossy<Category>]
            do {
                decoded = try JSONDecoder().decode(BoundedArray<Lossy<Category>>.self, from: categories).values
            } catch {
                diagnostic?.record(step: "Live categories", result: "invalid response data (optional step)")
                throw error
            }
            for category in decoded.compactMap(\.value) {
                if let id = category.id.value, let name = category.name, !name.isEmpty { categoryNames[id] = name }
            }
        } catch {
            try Task.checkCancellation()
        }
        let data = try await request(credentials: credentials, action: "get_live_streams", step: "Live streams", diagnostic: diagnostic)
        let entries: [Lossy<LiveStream>]
        do {
            entries = try JSONDecoder().decode(BoundedArray<Lossy<LiveStream>>.self, from: data).values
        } catch {
            diagnostic?.record(step: "Live streams", result: "invalid response data")
            throw error
        }
        try Task.checkCancellation()
        let source = sourceID
        var streams: [IPTVPlaylistParser.Stream] = []
        streams.reserveCapacity(entries.count)
        for (index, lossy) in entries.enumerated() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            guard let entry = lossy.value,
                  let id = entry.streamID.value, !id.isEmpty,
                  let name = entry.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let url = Self.liveURL(credentials: credentials, streamID: id) else { continue }
            var stream = IPTVPlaylistParser.Stream(title: name, url: url.absoluteString,
                                                    tvgLogo: entry.icon, tvgID: entry.guideID,
                                                    tvgName: nil, groupTitle: entry.categoryID.flatMap { $0.value }.flatMap { categoryNames[$0] })
            stream.providerID = id
            if entry.tvArchive?.value == "1" {
                let days = entry.tvArchiveDuration?.value.flatMap(Int.init) ?? IPTVCatchupURLBuilder.defaultDays
                stream.catchupInfo = IPTVCatchupInfo(
                    mode: .xtream,
                    days: max(1, days),
                    sourceTemplate: nil,
                    xtreamStreamID: id
                )
            }
            streams.append(stream)
        }
        let playlist = IPTVPlaylistParser.Playlist(tvgURL: nil, imageURL: nil, xTvgURL: nil, tvgLogo: nil, streams: streams)
        do {
            return try IPTVChannelImporter.channels(from: [playlist], sourceID: source, baseURL: nil)
        } catch IPTVChannelImportError.tooLarge {
            throw IPTVXtreamError.tooLarge
        }
    }

    private func request(credentials: IPTVXtreamCredentials, action: String?, extra: [URLQueryItem] = [], step: String = "Xtream request", diagnostic: IPTVXtreamLoadDiagnostic? = nil) async throws -> Data {
        guard let url = Self.apiURL(credentials: credentials, action: action, extra: extra) else {
            diagnostic?.record(step: step, result: "invalid configuration")
            throw IPTVXtreamError.invalidConfiguration
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let resolvedUA = credentials.userAgent?.trimmingCharacters(in: .whitespacesAndNewlines)
        request.setValue((resolvedUA?.isEmpty == false ? resolvedUA : nil) ?? "NuvioTV", forHTTPHeaderField: "User-Agent")
        final class BlockedRedirectBox: @unchecked Sendable {
            private let lock = NSLock()
            private var latest: (status: Int, detail: String)?
            func record(status: Int, detail: String) {
                lock.withLock { latest = (status, detail) }
            }
            func value() -> (status: Int, detail: String)? {
                lock.withLock { latest }
            }
        }
        let blockedRedirect = BlockedRedirectBox()
        let redirectObserver: @Sendable (Int, Bool, String?) -> Void = { status, followed, detail in
            diagnostic?.recordRedirect(step: step, status: status, followed: followed, detail: detail)
            if !followed {
                blockedRedirect.record(status: status, detail: detail ?? "unverified origin")
            }
        }
        do {
            let result = try await IPTVBoundedDataDownloader.download(
                request,
                in: session,
                maximumBytes: Self.maxBytes,
                redirectObserver: redirectObserver
            )
            diagnostic?.record(step: step, result: "HTTP \(result.httpResponse.statusCode)")
            return result.data
        } catch IPTVBoundedDownloadError.invalidResponse {
            diagnostic?.record(step: step, result: "invalid HTTP response")
            throw IPTVXtreamError.invalidResponse
        } catch IPTVBoundedDownloadError.httpStatus(let status) {
            diagnostic?.record(step: step, result: "HTTP \(status)")
            if let blocked = blockedRedirect.value(), blocked.status == status {
                throw IPTVXtreamError.blockedRedirect(status: status, detail: blocked.detail)
            }
            throw IPTVXtreamError.httpStatus(status)
        } catch IPTVBoundedDownloadError.tooLarge {
            diagnostic?.record(step: step, result: "response exceeded size limit")
            throw IPTVXtreamError.tooLarge
        } catch let error as URLError {
            diagnostic?.record(step: step, result: "network error \(error.code.rawValue)")
            throw error
        }
    }

    static func apiURL(credentials: IPTVXtreamCredentials, action: String?, extra: [URLQueryItem] = []) -> URL? {
        guard valid(credentials), var components = URLComponents(url: credentials.server, resolvingAgainstBaseURL: false) else { return nil }
        let prefix = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = "/" + ([prefix, "player_api.php"].filter { !$0.isEmpty }.joined(separator: "/"))
        components.queryItems = [URLQueryItem(name: "username", value: credentials.username), URLQueryItem(name: "password", value: credentials.password)]
        if let action { components.queryItems?.append(URLQueryItem(name: "action", value: action)) }
        if !extra.isEmpty { components.queryItems?.append(contentsOf: extra) }
        return components.url
    }

    /// Xtream XMLTV uses the same account as the API; keep the URL private and
    /// use the authenticated session's same-origin redirect policy.
    static func guideURL(credentials: IPTVXtreamCredentials) -> URL? {
        guard valid(credentials), var components = URLComponents(url: credentials.server, resolvingAgainstBaseURL: false) else { return nil }
        let prefix = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = "/" + ([prefix, "xmltv.php"].filter { !$0.isEmpty }.joined(separator: "/"))
        components.queryItems = [URLQueryItem(name: "username", value: credentials.username), URLQueryItem(name: "password", value: credentials.password)]
        return components.url
    }

    static func liveURL(credentials: IPTVXtreamCredentials, streamID: String) -> URL? {
        mediaURL(credentials: credentials, section: "live", itemID: streamID, containerExtension: credentials.output.rawValue)
    }

    static func vodURL(credentials: IPTVXtreamCredentials, streamID: String, containerExtension: String? = nil) -> URL? {
        mediaURL(credentials: credentials, section: "movie", itemID: streamID, containerExtension: normalizedContainerExtension(containerExtension))
    }

    static func seriesEpisodeURL(credentials: IPTVXtreamCredentials, episodeID: String, containerExtension: String? = nil) -> URL? {
        mediaURL(credentials: credentials, section: "series", itemID: episodeID, containerExtension: normalizedContainerExtension(containerExtension))
    }

    private static func mediaURL(
        credentials: IPTVXtreamCredentials,
        section: String,
        itemID: String,
        containerExtension: String
    ) -> URL? {
        guard valid(credentials), !itemID.isEmpty,
              itemID.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              !containerExtension.isEmpty,
              containerExtension.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 122) }),
              var components = URLComponents(url: credentials.server, resolvingAgainstBaseURL: false) else { return nil }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        guard let user = credentials.username.addingPercentEncoding(withAllowedCharacters: allowed),
              let password = credentials.password.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        let prefix = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.percentEncodedPath = "/" + ([prefix, section, user, password, "\(itemID).\(containerExtension)"].filter { !$0.isEmpty }.joined(separator: "/"))
        return components.url
    }

    private static func normalizedContainerExtension(_ raw: String?) -> String {
        let cleaned = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        guard !cleaned.isEmpty,
              cleaned.count <= 8,
              cleaned.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 122) }) else {
            return "mp4"
        }
        return cleaned
    }

    func loadVODMovies(
        credentials: IPTVXtreamCredentials,
        sourceID: UUID,
        sourceName: String
    ) async throws -> [IPTVVODItem] {
        var categoryNames: [String: String] = [:]
        do {
            let categories = try await request(credentials: credentials, action: "get_vod_categories")
            let decoded = try JSONDecoder().decode(BoundedArray<Lossy<Category>>.self, from: categories).values
            for category in decoded.compactMap(\.value) {
                if let id = category.id.value, let name = category.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    categoryNames[id] = name
                }
            }
        } catch {
            try Task.checkCancellation()
        }

        let data = try await request(credentials: credentials, action: "get_vod_streams")
        let entries = try JSONDecoder().decode(BoundedArray<Lossy<VODStream>>.self, from: data).values
        try Task.checkCancellation()

        var items: [IPTVVODItem] = []
        items.reserveCapacity(entries.count)
        var seen = Set<String>()
        for (index, lossy) in entries.enumerated() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            guard let entry = lossy.value,
                  let id = entry.streamID.value, !id.isEmpty,
                  let rawName = entry.name?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty,
                  let url = Self.vodURL(credentials: credentials, streamID: id, containerExtension: entry.containerExtension) else { continue }
            let contentID = IPTVVODItem.makeContentID(sourceID: sourceID, kind: .movie, providerID: id)
            guard seen.insert(contentID).inserted else { continue }
            let parsed = IPTVVODTitleMatcher.parseTitleAndYear(rawName, explicitYear: entry.year?.value)
            let rating = Self.parseRating(entry.rating?.value, fiveBased: entry.rating5Based?.value)
            items.append(IPTVVODItem(
                id: contentID,
                sourceID: sourceID,
                sourceName: sourceName,
                sourceKind: .xtream,
                kind: .movie,
                providerID: id,
                name: rawName,
                normalizedTitle: parsed.normalizedTitle,
                year: parsed.year,
                tmdbID: Self.parsePositiveInt(entry.tmdb?.value ?? entry.tmdbID?.value),
                posterURL: Self.webURL(entry.icon),
                backdropURL: nil,
                category: entry.categoryID?.value.flatMap { categoryNames[$0] },
                rating: rating,
                plot: nil,
                containerExtension: Self.normalizedContainerExtension(entry.containerExtension),
                streamURL: url,
                stalkerCommand: nil
            ))
        }
        return items
    }

    func loadSeries(
        credentials: IPTVXtreamCredentials,
        sourceID: UUID,
        sourceName: String
    ) async throws -> [IPTVVODItem] {
        var categoryNames: [String: String] = [:]
        do {
            let categories = try await request(credentials: credentials, action: "get_series_categories")
            let decoded = try JSONDecoder().decode(BoundedArray<Lossy<Category>>.self, from: categories).values
            for category in decoded.compactMap(\.value) {
                if let id = category.id.value, let name = category.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    categoryNames[id] = name
                }
            }
        } catch {
            try Task.checkCancellation()
        }

        let data = try await request(credentials: credentials, action: "get_series")
        let entries = try JSONDecoder().decode(BoundedArray<Lossy<SeriesEntry>>.self, from: data).values
        try Task.checkCancellation()

        var items: [IPTVVODItem] = []
        items.reserveCapacity(entries.count)
        var seen = Set<String>()
        for (index, lossy) in entries.enumerated() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            guard let entry = lossy.value,
                  let id = entry.seriesID.value, !id.isEmpty,
                  let rawName = entry.name?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty else { continue }
            let contentID = IPTVVODItem.makeContentID(sourceID: sourceID, kind: .series, providerID: id)
            guard seen.insert(contentID).inserted else { continue }
            let explicitYear = entry.year?.value ?? entry.releaseDate
            let parsed = IPTVVODTitleMatcher.parseTitleAndYear(rawName, explicitYear: explicitYear)
            let rating = Self.parseRating(entry.rating?.value, fiveBased: entry.rating5Based?.value)
            items.append(IPTVVODItem(
                id: contentID,
                sourceID: sourceID,
                sourceName: sourceName,
                sourceKind: .xtream,
                kind: .series,
                providerID: id,
                name: rawName,
                normalizedTitle: parsed.normalizedTitle,
                year: parsed.year,
                tmdbID: Self.parsePositiveInt(entry.tmdb?.value ?? entry.tmdbID?.value),
                posterURL: Self.webURL(entry.cover),
                backdropURL: entry.backdropPath?.firstURL.flatMap(Self.webURL),
                category: entry.categoryID?.value.flatMap { categoryNames[$0] },
                rating: rating,
                plot: entry.plot?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil,
                containerExtension: nil,
                streamURL: nil,
                stalkerCommand: nil
            ))
        }
        return items
    }

    func loadSeriesInfo(
        credentials: IPTVXtreamCredentials,
        series: IPTVVODItem
    ) async throws -> IPTVVODSeriesDetails {
        let data = try await request(
            credentials: credentials,
            action: "get_series_info",
            extra: [URLQueryItem(name: "series_id", value: series.providerID)]
        )
        try Task.checkCancellation()
        return try Self.parseSeriesInfo(data: data, credentials: credentials, series: series)
    }

    static func parseSeriesInfo(
        data: Data,
        credentials: IPTVXtreamCredentials,
        series: IPTVVODItem
    ) throws -> IPTVVODSeriesDetails {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw IPTVXtreamError.invalidResponse
        }
        let info = root["info"] as? [String: Any]
        let plot = (info?["plot"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil ?? series.plot
        let backdropURL: URL? = {
            if let list = info?["backdrop_path"] as? [String], let first = list.first, let url = webURL(first) {
                return url
            }
            if let single = info?["backdrop_path"] as? String, let url = webURL(single) {
                return url
            }
            return series.backdropURL
        }()
        let cast = Self.splitCSV(info?["cast"] as? String)
        let director = Self.splitCSV(info?["director"] as? String)
        let genres = Self.splitCSV(info?["genre"] as? String)

        var episodesBySeason: [Int: [IPTVVODEpisode]] = [:]
        func ingestEpisodeRows(_ rows: [[String: Any]], fallbackSeason: Int) {
            for (index, row) in rows.enumerated() {
                let episodeID = Self.flexibleString(row["id"])
                guard let episodeID, !episodeID.isEmpty else { continue }
                let season = Self.flexibleInt(row["season"]) ?? fallbackSeason
                let episodeNumber = Self.flexibleInt(row["episode_num"]) ?? (index + 1)
                let ext = normalizedContainerExtension(row["container_extension"] as? String)
                guard let url = seriesEpisodeURL(credentials: credentials, episodeID: episodeID, containerExtension: ext) else {
                    continue
                }
                let epInfo = row["info"] as? [String: Any]
                let rawTitle = (row["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
                    ?? "Episode \(episodeNumber)"
                let epPlot = (epInfo?["plot"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
                let epThumb = webURL(epInfo?["movie_image"] as? String)
                let epDuration = (epInfo?["duration"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
                let episode = IPTVVODEpisode(
                    id: "\(series.id):\(season):\(episodeNumber)",
                    providerID: episodeID,
                    season: max(1, season),
                    episode: max(1, episodeNumber),
                    title: rawTitle,
                    plot: epPlot,
                    posterURL: epThumb,
                    duration: epDuration,
                    streamURL: url,
                    stalkerCommand: nil,
                    stalkerEpisodeNumber: nil
                )
                episodesBySeason[episode.season, default: []].append(episode)
            }
        }

        if let episodeDict = root["episodes"] as? [String: Any] {
            for (seasonKey, rawValue) in episodeDict {
                guard let rows = rawValue as? [[String: Any]] else { continue }
                ingestEpisodeRows(rows, fallbackSeason: Int(seasonKey) ?? 1)
            }
        } else if let episodeLists = root["episodes"] as? [Any] {
            for (offset, rawList) in episodeLists.enumerated() {
                guard let rows = rawList as? [[String: Any]] else { continue }
                ingestEpisodeRows(rows, fallbackSeason: offset + 1)
            }
        }

        for season in episodesBySeason.keys {
            episodesBySeason[season]?.sort {
                if $0.episode != $1.episode { return $0.episode < $1.episode }
                return $0.providerID < $1.providerID
            }
        }
        let seasons = episodesBySeason.keys.sorted()
        return IPTVVODSeriesDetails(
            item: series,
            plot: plot,
            backdropURL: backdropURL,
            cast: cast,
            director: director,
            genres: genres,
            seasons: seasons,
            episodesBySeason: episodesBySeason
        )
    }

    private static func webURL(_ value: String?) -> URL? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    private static func parsePositiveInt(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let digits = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(digits), value > 0 else { return nil }
        return value
    }

    private static func parseRating(_ tenScale: String?, fiveBased: String?) -> Double? {
        if let tenScale, let value = Double(tenScale.trimmingCharacters(in: .whitespacesAndNewlines)), value > 0 {
            return min(value, 10.0)
        }
        if let fiveBased, let value = Double(fiveBased.trimmingCharacters(in: .whitespacesAndNewlines)), value > 0 {
            return min(value * 2.0, 10.0)
        }
        return nil
    }

    private static func splitCSV(_ value: String?) -> [String] {
        guard let value else { return [] }
        return value.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func flexibleString(_ value: Any?) -> String? {
        if let string = value as? String { return string.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil }
        if let number = value as? Int { return String(number) }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func flexibleInt(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    static func valid(_ credentials: IPTVXtreamCredentials) -> Bool {
        guard let c = URLComponents(url: credentials.server, resolvingAgainstBaseURL: false),
              let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil else { return false }
        return !credentials.username.isEmpty && !credentials.password.isEmpty
    }

    private struct Authentication: Decodable {
        let userInfo: UserInfo
        enum CodingKeys: String, CodingKey { case userInfo = "user_info" }
        struct UserInfo: Decodable { let auth: FlexibleValue }
    }

    private struct FlexibleValue: Decodable {
        let value: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let text = try? c.decode(String.self) { value = text }
            else if let number = try? c.decode(Int.self) { value = String(number) }
            else if let double = try? c.decode(Double.self) { value = String(double) }
            else { value = nil }
        }
    }

    private struct FlexibleBackdrop: Decodable {
        let firstURL: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let list = try? c.decode([String].self) {
                firstURL = list.first
            } else if let single = try? c.decode(String.self) {
                firstURL = single
            } else {
                firstURL = nil
            }
        }
    }

    private struct VODStream: Decodable {
        let streamID: FlexibleValue
        let name: String?
        let icon: String?
        let categoryID: FlexibleValue?
        let containerExtension: String?
        let rating: FlexibleValue?
        let rating5Based: FlexibleValue?
        let tmdb: FlexibleValue?
        let tmdbID: FlexibleValue?
        let year: FlexibleValue?

        enum CodingKeys: String, CodingKey {
            case streamID = "stream_id"
            case name
            case icon = "stream_icon"
            case categoryID = "category_id"
            case containerExtension = "container_extension"
            case rating
            case rating5Based = "rating_5based"
            case tmdb
            case tmdbID = "tmdb_id"
            case year
        }
    }

    private struct SeriesEntry: Decodable {
        let seriesID: FlexibleValue
        let name: String?
        let cover: String?
        let backdropPath: FlexibleBackdrop?
        let categoryID: FlexibleValue?
        let plot: String?
        let rating: FlexibleValue?
        let rating5Based: FlexibleValue?
        let releaseDate: String?
        let year: FlexibleValue?
        let tmdb: FlexibleValue?
        let tmdbID: FlexibleValue?

        enum CodingKeys: String, CodingKey {
            case seriesID = "series_id"
            case name
            case cover
            case backdropPath = "backdrop_path"
            case categoryID = "category_id"
            case plot
            case rating
            case rating5Based = "rating_5based"
            case releaseDate
            case year
            case tmdb
            case tmdbID = "tmdb_id"
        }
    }

    private struct LiveStream: Decodable {
        let streamID: FlexibleValue
        let name: String?
        let icon: String?
        let guideID: String?
        let categoryID: FlexibleValue?
        let tvArchive: FlexibleValue?
        let tvArchiveDuration: FlexibleValue?
        enum CodingKeys: String, CodingKey {
            case streamID = "stream_id", name, icon = "stream_icon", guideID = "epg_channel_id", categoryID = "category_id"
            case tvArchive = "tv_archive", tvArchiveDuration = "tv_archive_duration"
        }
    }

    private struct Category: Decodable {
        let id: FlexibleValue
        let name: String?
        enum CodingKeys: String, CodingKey { case id = "category_id", name = "category_name" }
    }

    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    private struct BoundedArray<Element: Decodable>: Decodable {
        let values: [Element]

        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            var values: [Element] = []
            while !container.isAtEnd {
                guard values.count < IPTVImportLimits.maximumChannels else { throw IPTVXtreamError.tooLarge }
                values.append(try container.decode(Element.self))
                if values.count.isMultiple(of: 512) { try Task.checkCancellation() }
            }
            self.values = values
        }
    }
}

// MARK: - Portal VOD Models & Title Matching

enum IPTVVODKind: String, Codable, CaseIterable, Equatable, Sendable {
    case movie
    case series
}

struct IPTVVODItem: Identifiable, Equatable, Sendable {
    let id: String
    let sourceID: UUID
    let sourceName: String
    let sourceKind: IPTVSource.Kind
    let kind: IPTVVODKind
    let providerID: String
    let name: String
    let normalizedTitle: String
    let year: Int?
    let tmdbID: Int?
    let posterURL: URL?
    let backdropURL: URL?
    let category: String?
    let rating: Double?
    let plot: String?
    let containerExtension: String?
    let streamURL: URL?
    let stalkerCommand: String?

    static let contentIDPrefix = "iptv-vod:"

    static func makeContentID(sourceID: UUID, kind: IPTVVODKind, providerID: String) -> String {
        "\(contentIDPrefix)\(sourceID.uuidString.lowercased()):\(kind.rawValue):\(providerID)"
    }

    static func isPortalVODContentID(_ id: String) -> Bool {
        id.lowercased().hasPrefix(contentIDPrefix)
    }
}

struct IPTVVODEpisode: Identifiable, Equatable, Sendable {
    let id: String
    let providerID: String
    let season: Int
    let episode: Int
    let title: String
    let plot: String?
    let posterURL: URL?
    let duration: String?
    let streamURL: URL?
    let stalkerCommand: String?
    let stalkerEpisodeNumber: Int?
}

struct IPTVVODSeriesDetails: Equatable, Sendable {
    let item: IPTVVODItem
    let plot: String?
    let backdropURL: URL?
    let cast: [String]
    let director: [String]
    let genres: [String]
    let seasons: [Int]
    let episodesBySeason: [Int: [IPTVVODEpisode]]

    var allEpisodes: [IPTVVODEpisode] {
        seasons.flatMap { episodesBySeason[$0] ?? [] }
    }
}

/// Normalizes IPTV portal titles (stripping language/quality prefixes like `"EN | "` or `"4K - "`
/// and trailing year/quality tags) so portal VOD entries match main catalog titles reliably.
enum IPTVVODTitleMatcher {
    private static let leadingTagRegex = try! NSRegularExpression(
        pattern: #"^(?:\[[^\]]+\]\s*|\([^)]+\)\s*|(?:[A-Z]{2,5}|4K|UHD|FHD|HD|SD|MULTI|SUB|DUB|VOD|TOP|NEW|CAM|HEVC|HDR)\s*(?:\||:|-|–|—)\s*)+"#
    )
    private static let trailingYearRegex = try! NSRegularExpression(
        pattern: #"(?:\(|\[|\s)(19\d{2}|20\d{2})(?:\)|\])?\s*$"#
    )
    private static let inlineYearRegex = try! NSRegularExpression(
        pattern: #"\b(19\d{2}|20\d{2})\b"#
    )
    private static let trailingBracketTagRegex = try! NSRegularExpression(
        pattern: #"(?:\s*(?:\[[^\]]+\]|\((?:4k|uhd|fhd|hd|sd|hdr|hevc|multi|sub|dub|extended|uncut|unrated|remastered|director'?s cut)[^)]*\)))+\s*$"#,
        options: .caseInsensitive
    )

    static func parseTitleAndYear(_ rawTitle: String, explicitYear: String? = nil) -> (normalizedTitle: String, year: Int?) {
        var working = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var detectedYear = extractYear(from: explicitYear)

        let leadingRange = NSRange(location: 0, length: (working as NSString).length)
        working = leadingTagRegex.stringByReplacingMatches(in: working, range: leadingRange, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let bracketRange = NSRange(location: 0, length: (working as NSString).length)
        working = trailingBracketTagRegex.stringByReplacingMatches(in: working, range: bracketRange, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let yearRange = NSRange(location: 0, length: (working as NSString).length)
        if let match = trailingYearRegex.firstMatch(in: working, range: yearRange),
           match.numberOfRanges > 1,
           let swiftRange = Range(match.range(at: 1), in: working),
           let parsedYear = Int(working[swiftRange]) {
            if detectedYear == nil { detectedYear = parsedYear }
            working = trailingYearRegex.stringByReplacingMatches(in: working, range: yearRange, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return (normalize(working), detectedYear)
    }

    static func normalize(_ title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        var tokens: [String] = []
        var current = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens.joined(separator: " ")
    }

    static func extractYear(from raw: String?) -> Int? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let range = NSRange(location: 0, length: (raw as NSString).length)
        guard let match = inlineYearRegex.firstMatch(in: raw, range: range),
              match.numberOfRanges > 1,
              let swiftRange = Range(match.range(at: 1), in: raw) else { return nil }
        return Int(raw[swiftRange])
    }

    static func matches(
        item: IPTVVODItem,
        kind: IPTVVODKind,
        tmdbID: Int?,
        title: String?,
        year: Int?
    ) -> Bool {
        guard item.kind == kind else { return false }
        if let tmdbID, tmdbID > 0, let itemTMDB = item.tmdbID, itemTMDB == tmdbID {
            return true
        }
        guard let title, !title.isEmpty else { return false }
        let normalizedQuery = parseTitleAndYear(title).normalizedTitle
        guard !normalizedQuery.isEmpty, item.normalizedTitle == normalizedQuery else { return false }
        if let year, let itemYear = item.year {
            return abs(itemYear - year) <= 1
        }
        return true
    }
}

private extension String {
    var nonEmptyOrNil: String? {
        isEmpty ? nil : self
    }
}
