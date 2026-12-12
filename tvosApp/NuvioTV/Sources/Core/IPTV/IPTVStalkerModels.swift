import Foundation

/// Stalker channels require a portal call to obtain a playback URL. `command`
/// and the portal response can contain account information: never log either.
struct IPTVStalkerChannel: Equatable, Identifiable, Codable, Sendable {
    let id: String
    let name: String
    let command: String
    let logo: String?
    let categoryID: String?
    var categoryName: String? = nil
}

struct IPTVStalkerCategory: Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let title: String
}

struct IPTVStalkerPage {
    let channels: [IPTVStalkerChannel]
    let rawCount: Int
    let totalItems: Int?
    let lastPage: Int?
}

struct IPTVStalkerPagination {
    private(set) var rawRowsReceived = 0
    private(set) var totalItems: Int?
    private(set) var lastPage: Int?

    mutating func didLoad(_ page: IPTVStalkerPage, number pageNumber: Int) -> Bool {
        let (updatedCount, overflow) = rawRowsReceived.addingReportingOverflow(page.rawCount)
        rawRowsReceived = overflow ? Int.max : updatedCount
        if let totalItems = page.totalItems, totalItems > 0 { self.totalItems = totalItems }
        if let lastPage = page.lastPage { self.lastPage = lastPage }

        if let totalItems { return rawRowsReceived >= totalItems }
        return lastPage.map { pageNumber >= $0 } ?? false
    }
}

enum IPTVStalkerError: Error, Equatable {
    case invalidPortal
    case invalidMAC
    case invalidResponse
    case httpStatus(Int)
    case tooLarge
}

enum IPTVStalkerProtocol {
    /// Accepts common MAC spellings and returns the canonical portal form.
    static func normalizedMAC(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let hex = text.filter { $0 != ":" && $0 != "-" }
        guard hex.utf8.count == 12,
              hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else { return nil }
        let chars = Array(hex)
        return stride(from: 0, to: 12, by: 2).map { String(chars[$0...$0 + 1]) }.joined(separator: ":")
    }

    /// The user provides the portal endpoint explicitly; guessing an endpoint
    /// can silently send account identifiers to the wrong path. Only the
    /// common client landing paths are translated to the API endpoint.
    static func requestURL(portal: URL, type: String, action: String, extra: [URLQueryItem] = []) -> URL? {
        guard var components = URLComponents(url: portal, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return nil }
        if let endpointPath = clientEndpointPaths(components.percentEncodedPath).first {
            components.percentEncodedPath = endpointPath
        }
        components.queryItems = [URLQueryItem(name: "type", value: type), URLQueryItem(name: "action", value: action),
                                 URLQueryItem(name: "JsHttpRequest", value: "1-xml")] + extra
        return components.url
    }

    static func portalEndpoints(for portal: URL) -> [URL] {
        guard let components = URLComponents(url: portal, resolvingAgainstBaseURL: false) else { return [portal] }
        let paths = clientEndpointPaths(components.percentEncodedPath)
        guard !paths.isEmpty else { return [portal] }
        return paths.compactMap { path in
            var endpoint = components
            endpoint.percentEncodedPath = path
            return endpoint.url
        }
    }

    static func shouldTryHandshakeFallback(after error: Error) -> Bool {
        if let stalkerError = error as? IPTVStalkerError {
            switch stalkerError {
            case .httpStatus(401), .httpStatus(403):
                return false
            case .invalidResponse, .httpStatus:
                return true
            case .invalidPortal, .invalidMAC, .tooLarge:
                return false
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled:
                return false
            default:
                return true
            }
        }
        return false
    }

    private static func clientEndpointPaths(_ path: String) -> [String] {
        let lowercasedPath = path.lowercased()
        for suffix in ["/c/index.html", "/c/", "/c"] where lowercasedPath.hasSuffix(suffix) {
            let prefix = String(path.dropLast(suffix.count))
            return [prefix + "/server/load.php", prefix + "/c/portal.php", prefix + "/portal.php"]
        }
        if path.isEmpty || path == "/" {
            return ["/server/load.php", "/c/portal.php", "/portal.php"]
        }
        return []
    }

    /// Strips UTF-8 BOM, leading whitespace, and any leading PHP/HTML noise before the JSON root.
    static func sanitizedJSONData(_ data: Data) -> Data {
        var slice = data[...]
        if slice.starts(with: [0xEF, 0xBB, 0xBF]) {
            slice = slice.dropFirst(3)
        }
        while let first = slice.first,
              first == 0x20 || first == 0x09 || first == 0x0A || first == 0x0D {
            slice = slice.dropFirst()
        }
        if let first = slice.first, first == 0x7B || first == 0x5B {
            return Data(slice)
        }
        if let jsonStart = slice.firstIndex(where: { $0 == 0x7B || $0 == 0x5B }) {
            return Data(slice[jsonStart...])
        }
        return Data(slice)
    }

    static func hasAcceptedProfile(from data: Data) -> Bool {
        let cleaned = sanitizedJSONData(data)
        guard !cleaned.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: cleaned) as? [String: Any],
              let js = root["js"] as? [String: Any],
              let rawID = js["id"] else {
            return false
        }
        return !(rawID is NSNull)
    }

    static func handshakeToken(from data: Data) throws -> String {
        let cleaned = sanitizedJSONData(data)
        guard let root = try? JSONSerialization.jsonObject(with: cleaned) as? [String: Any] else {
            throw IPTVStalkerError.invalidResponse
        }
        let js = root["js"] as? [String: Any]
        let candidates: [Any?] = [
            js?["token"],
            js?["Token"],
            root["token"],
            root["Token"]
        ]
        for candidate in candidates {
            if let value = flexibleString(candidate), !value.isEmpty {
                return value
            }
        }
        throw IPTVStalkerError.invalidResponse
    }

    static func playbackURL(from data: Data, relativeTo portalBaseURL: URL? = nil) throws -> URL {
        let cleaned = sanitizedJSONData(data)
        guard let root = try? JSONSerialization.jsonObject(with: cleaned) as? [String: Any],
              let js = root["js"] as? [String: Any],
              let rawCommand = (flexibleString(js["cmd"]) ?? flexibleString(js["url"])),
              let token = rawCommand.split(whereSeparator: { $0.isWhitespace }).last,
              let url = URL(string: String(token), relativeTo: portalBaseURL)?.absoluteURL,
              isValidResolvedPlaybackURL(url) else {
            throw IPTVStalkerError.invalidResponse
        }
        return url
    }

    static func directCommandURL(from command: String) -> URL? {
        guard let token = command.split(whereSeparator: { $0.isWhitespace }).last else { return nil }
        let raw = String(token)
        guard !raw.contains("{"), !raw.contains("}"), !raw.contains("["), !raw.contains("]"),
              let url = URL(string: raw),
              isValidResolvedPlaybackURL(url) else {
            return nil
        }
        return url
    }

    static func isValidResolvedPlaybackURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        if host == "localhost" || host == "127.0.0.1" || host == "0.0.0.0" {
            return false
        }
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let streamItem = components.queryItems?.first(where: { $0.name.lowercased() == "stream" }) {
            let value = streamItem.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if value.isEmpty {
                return false
            }
        }
        return true
    }

    static func orderedCategories(from data: Data) throws -> [IPTVStalkerCategory] {
        let cleaned = sanitizedJSONData(data)
        guard let root = try JSONSerialization.jsonObject(with: cleaned) as? [String: Any],
              let payload = root["js"] else { throw IPTVStalkerError.invalidResponse }
        let rows = extractRows(from: payload)
        guard let rows else { throw IPTVStalkerError.invalidResponse }
        var categories: [IPTVStalkerCategory] = []
        var seenIDs = Set<String>()
        for row in rows {
            guard let id = flexibleString(row["id"]), !id.isEmpty, id != "*" else { continue }
            guard let name = (flexibleString(row["title"]) ?? flexibleString(row["name"])),
                  !name.isEmpty else { continue }
            let lower = name.lowercased()
            if lower == "all" || lower == "alle" { continue }
            guard seenIDs.insert(id).inserted else { continue }
            categories.append(IPTVStalkerCategory(id: id, title: name))
        }
        return categories
    }

    static func categoryNames(from data: Data) throws -> [String: String] {
        let ordered = try orderedCategories(from: data)
        var categories: [String: String] = [:]
        categories.reserveCapacity(ordered.count)
        for category in ordered {
            categories[category.id] = category.title
        }
        return categories
    }

    static func channels(from data: Data) throws -> [IPTVStalkerChannel] {
        try page(from: data).channels
    }

    static func page(from data: Data) throws -> IPTVStalkerPage {
        let cleaned = sanitizedJSONData(data)
        let rootObject: [String: Any]
        do {
            guard let parsed = try JSONSerialization.jsonObject(with: cleaned) as? [String: Any] else {
                throw IPTVStalkerError.invalidResponse
            }
            rootObject = parsed
        } catch let error as IPTVStalkerError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw IPTVStalkerError.invalidResponse
        }

        guard let jsValue = rootObject["js"] else {
            throw IPTVStalkerError.invalidResponse
        }

        let rows: [[String: Any]]
        let totalItems: Int?
        let lastPage: Int?

        if let directRows = jsValue as? [[String: Any]] {
            rows = directRows
            totalItems = nil
            lastPage = nil
        } else if let jsDict = jsValue as? [String: Any],
                  let extractedRows = extractRows(from: jsDict["data"]) {
            rows = extractedRows
            totalItems = flexibleInt(jsDict["total_items"])
            lastPage = flexibleInt(jsDict["total_pages"]).flatMap { $0 > 0 ? $0 : nil }
        } else {
            throw IPTVStalkerError.invalidResponse
        }

        if rows.count > IPTVImportLimits.maximumChannels {
            throw IPTVStalkerError.tooLarge
        }

        var seen = Set<String>()
        var channels: [IPTVStalkerChannel] = []
        channels.reserveCapacity(rows.count)
        for (index, row) in rows.enumerated() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            guard let id = flexibleString(row["id"]), !id.isEmpty,
                  let name = flexibleString(row["name"]), !name.isEmpty else { continue }
            var command = flexibleString(row["cmd"]) ?? ""
            if command.isEmpty,
               let cmds = row["cmds"] as? [[String: Any]],
               let firstURL = cmds.lazy.compactMap({ flexibleString($0["url"]) ?? flexibleString($0["cmd"]) }).first(where: { !$0.isEmpty }) {
                command = firstURL
            }
            guard !command.isEmpty, seen.insert(id).inserted else { continue }

            let rawLogo = flexibleString(row["logo"])
            let logo = (rawLogo == "0" || rawLogo?.lowercased() == "false") ? nil : rawLogo
            let categoryID = flexibleString(row["tv_genre_id"])
                ?? flexibleString(row["category_id"])
                ?? flexibleString(row["genre_id"])
            channels.append(IPTVStalkerChannel(
                id: id,
                name: name,
                command: command,
                logo: logo,
                categoryID: categoryID
            ))
        }
        try Task.checkCancellation()
        return IPTVStalkerPage(
            channels: channels,
            rawCount: rows.count,
            totalItems: totalItems,
            lastPage: lastPage
        )
    }

    private static func extractRows(from value: Any?) -> [[String: Any]]? {
        if let array = value as? [[String: Any]] {
            return array
        }
        if let js = value as? [String: Any] {
            if let dataArray = js["data"] as? [[String: Any]] {
                return dataArray
            }
            if let dataMap = js["data"] as? [String: Any] {
                return orderedDictionaryRows(from: dataMap)
            }
            // Also support direct object-keyed map (without nested "data" wrapper).
            if js["data"] == nil && !js.isEmpty {
                let candidateRows = orderedDictionaryRows(from: js)
                if !candidateRows.isEmpty && candidateRows.count == js.count {
                    return candidateRows
                }
            }
        }
        if let map = value as? [String: Any] {
            if map.isEmpty { return nil }
            let rows = orderedDictionaryRows(from: map)
            return rows.isEmpty ? nil : rows
        }
        return nil
    }

    private static func orderedDictionaryRows(from map: [String: Any]) -> [[String: Any]] {
        let pairs: [(key: String, row: [String: Any])] = map.compactMap { key, value in
            guard let row = value as? [String: Any] else { return nil }
            return (key, row)
        }
        return pairs
            .sorted { lhs, rhs in
                if let li = Int(lhs.key), let ri = Int(rhs.key) { return li < ri }
                return lhs.key < rhs.key
            }
            .map(\.row)
    }

    struct VODPage {
        let items: [IPTVVODItem]
        let rawCount: Int
        let totalItems: Int?
        let lastPage: Int?
    }

    struct SeasonEntry: Equatable {
        let id: String
        let seasonNumber: Int
        let name: String
        let command: String?
        let inlineEpisodeNumbers: [Int]
    }

    struct SeasonPage {
        let seasons: [SeasonEntry]
        let rawCount: Int
        let totalItems: Int?
        let lastPage: Int?
    }

    struct EpisodePage {
        let episodes: [IPTVVODEpisode]
        let rawCount: Int
        let totalItems: Int?
        let lastPage: Int?
    }

    /// Parses a Stalker `type=vod` or `type=series` `get_ordered_list` payload into normalized `IPTVVODItem`s.
    static func vodPage(
        from data: Data,
        sourceID: UUID,
        sourceName: String,
        kind: IPTVVODKind,
        categoryNames: [String: String] = [:],
        portalBaseURL: URL? = nil,
        onlySeriesFlagged: Bool = false
    ) throws -> VODPage {
        let cleaned = sanitizedJSONData(data)
        guard let root = try JSONSerialization.jsonObject(with: cleaned) as? [String: Any],
              let jsAny = root["js"] else {
            throw IPTVStalkerError.invalidResponse
        }
        let jsDict = jsAny as? [String: Any]
        guard let rows = extractRows(from: jsDict?["data"] ?? jsAny) else {
            throw IPTVStalkerError.invalidResponse
        }
        let totalItems = flexibleInt(jsDict?["total_items"]).flatMap { $0 > 0 ? $0 : nil }
        let totalPages = flexibleInt(jsDict?["total_pages"]).flatMap { $0 > 0 ? $0 : nil }
        var items: [IPTVVODItem] = []
        items.reserveCapacity(rows.count)
        var seen = Set<String>()

        for (index, row) in rows.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let isSeriesRow = flexibleBool(row["is_series"])
            if onlySeriesFlagged && !isSeriesRow { continue }
            if kind == .movie && !onlySeriesFlagged && isSeriesRow { continue }

            guard let rawID = flexibleString(row["id"]), !rawID.isEmpty,
                  let rawName = (flexibleString(row["name"]) ?? flexibleString(row["o_name"])),
                  !rawName.isEmpty else { continue }
            let cmd = flexibleString(row["cmd"])

            let contentID = IPTVVODItem.makeContentID(sourceID: sourceID, kind: kind, providerID: rawID)
            guard seen.insert(contentID).inserted else { continue }
            let explicitYear = flexibleString(row["year"]) ?? flexibleString(row["added"])
            let parsed = IPTVVODTitleMatcher.parseTitleAndYear(rawName, explicitYear: explicitYear)
            let categoryID = flexibleString(row["category_id"])
                ?? flexibleString(row["genre_id"])
                ?? flexibleString(row["cat_genre_id_1"])
            let resolvedCategory = categoryID.flatMap { categoryNames[$0] } ?? flexibleString(row["genres_str"])
            let rating = flexibleDouble(row["rating_imdb"]) ?? flexibleDouble(row["rating_kinopoisk"])
            let poster = resolveArtworkURL(flexibleString(row["screenshot_uri"]) ?? flexibleString(row["pic"]), relativeTo: portalBaseURL)
            let plot = flexibleString(row["description"])
            let tmdbID = flexibleInt(row["tmdb_id"]).flatMap { $0 > 0 ? $0 : nil }

            items.append(IPTVVODItem(
                id: contentID,
                sourceID: sourceID,
                sourceName: sourceName,
                sourceKind: .stalker,
                kind: kind,
                providerID: rawID,
                name: rawName,
                normalizedTitle: parsed.normalizedTitle,
                year: parsed.year,
                tmdbID: tmdbID,
                posterURL: poster,
                backdropURL: nil,
                category: resolvedCategory,
                rating: rating.map { min($0, 10.0) },
                plot: plot,
                containerExtension: nil,
                streamURL: nil,
                stalkerCommand: cmd
            ))
        }
        return VODPage(items: items, rawCount: rows.count, totalItems: totalItems, lastPage: totalPages)
    }

    static func stalkerSeasons(from data: Data, targetMovieID: String? = nil) throws -> [SeasonEntry] {
        try stalkerSeasonsPage(from: data, targetMovieID: targetMovieID).seasons
    }

    static func stalkerSeasonsPage(from data: Data, targetMovieID: String? = nil) throws -> SeasonPage {
        let cleaned = sanitizedJSONData(data)
        guard let root = try JSONSerialization.jsonObject(with: cleaned) as? [String: Any],
              let jsAny = root["js"] else {
            throw IPTVStalkerError.invalidResponse
        }
        let jsDict = jsAny as? [String: Any]
        guard let rows = extractRows(from: jsDict?["data"] ?? jsAny) else {
            throw IPTVStalkerError.invalidResponse
        }
        // Some portals ignore `movie_id` on `vod` `get_ordered_list` and return the full catalog
        // page. If the requested item is present with inline episode numbers while no explicit
        // season metadata exists on any row, isolate that item so unrelated catalog rows are not
        // treated as seasons.
        var candidateRows = rows
        var isolatedCatalogMatch = false
        if let targetMovieID,
           rows.count > 1,
           !rows.contains(where: { $0["season_number"] != nil || flexibleBool($0["is_season"]) }),
           let matchedRow = rows.first(where: {
               flexibleString($0["id"]) == targetMovieID && ($0["series"] as? [Any])?.isEmpty == false
           }) {
            candidateRows = [matchedRow]
            isolatedCatalogMatch = true
        }
        let totalItems = isolatedCatalogMatch ? 1 : flexibleInt(jsDict?["total_items"]).flatMap { $0 > 0 ? $0 : nil }
        let lastPage = isolatedCatalogMatch ? 1 : flexibleInt(jsDict?["total_pages"]).flatMap { $0 > 0 ? $0 : nil }
        var seasons: [SeasonEntry] = []
        for (index, row) in candidateRows.enumerated() {
            guard let id = flexibleString(row["id"]), !id.isEmpty else { continue }
            let name = flexibleString(row["name"]) ?? "Season \(index + 1)"
            let seasonNum = flexibleInt(row["season_number"])
                ?? (isolatedCatalogMatch ? nil : extractTrailingNumber(from: name))
                ?? (index + 1)
            let command = flexibleString(row["cmd"])
            var inlineNumbers: [Int] = []
            if let list = row["series"] as? [Any] {
                inlineNumbers = list.compactMap(flexibleInt).filter { $0 > 0 }.sorted()
            }
            seasons.append(SeasonEntry(
                id: id,
                seasonNumber: max(1, seasonNum),
                name: name,
                command: command,
                inlineEpisodeNumbers: inlineNumbers
            ))
        }
        return SeasonPage(
            seasons: seasons.sorted { $0.seasonNumber < $1.seasonNumber },
            rawCount: candidateRows.count,
            totalItems: totalItems,
            lastPage: lastPage
        )
    }

    static func stalkerEpisodes(
        from data: Data,
        series: IPTVVODItem,
        seasonNumber: Int,
        portalBaseURL: URL? = nil
    ) throws -> [IPTVVODEpisode] {
        try stalkerEpisodesPage(
            from: data,
            series: series,
            seasonNumber: seasonNumber,
            portalBaseURL: portalBaseURL
        ).episodes
    }

    static func stalkerEpisodesPage(
        from data: Data,
        series: IPTVVODItem,
        seasonNumber: Int,
        portalBaseURL: URL? = nil
    ) throws -> EpisodePage {
        let cleaned = sanitizedJSONData(data)
        guard let root = try JSONSerialization.jsonObject(with: cleaned) as? [String: Any],
              let jsAny = root["js"] else {
            throw IPTVStalkerError.invalidResponse
        }
        let jsDict = jsAny as? [String: Any]
        guard let rows = extractRows(from: jsDict?["data"] ?? jsAny) else {
            throw IPTVStalkerError.invalidResponse
        }
        let totalItems = flexibleInt(jsDict?["total_items"]).flatMap { $0 > 0 ? $0 : nil }
        let lastPage = flexibleInt(jsDict?["total_pages"]).flatMap { $0 > 0 ? $0 : nil }
        var episodes: [IPTVVODEpisode] = []
        for (index, row) in rows.enumerated() {
            guard let id = flexibleString(row["id"]), !id.isEmpty else { continue }
            let cmd = flexibleString(row["cmd"])
            let epNum = flexibleInt(row["series_number"])
                ?? flexibleInt(row["episode_num"])
                ?? extractTrailingNumber(from: flexibleString(row["name"]) ?? "")
                ?? (index + 1)
            guard let cmd, !cmd.isEmpty else { continue }
            let title = flexibleString(row["name"]) ?? "Episode \(epNum)"
            let plot = flexibleString(row["description"])
            let thumb = resolveArtworkURL(flexibleString(row["screenshot_uri"]), relativeTo: portalBaseURL)
            episodes.append(IPTVVODEpisode(
                id: "\(series.id):\(seasonNumber):\(epNum)",
                providerID: id,
                season: max(1, seasonNumber),
                episode: max(1, epNum),
                title: title,
                plot: plot,
                posterURL: thumb,
                duration: flexibleString(row["time"]),
                streamURL: nil,
                stalkerCommand: cmd,
                stalkerEpisodeNumber: nil
            ))
        }
        return EpisodePage(
            episodes: episodes.sorted { $0.episode < $1.episode },
            rawCount: rows.count,
            totalItems: totalItems,
            lastPage: lastPage
        )
    }

    private static func resolveArtworkURL(_ raw: String?, relativeTo portalBaseURL: URL?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        guard let url = URL(string: raw, relativeTo: portalBaseURL)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    private static func extractTrailingNumber(from text: String) -> Int? {
        let digits = text.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
        return digits.last.flatMap(Int.init)
    }

    private static func flexibleString(_ value: Any?) -> String? {
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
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

    private static func flexibleDouble(_ value: Any?) -> Double? {
        if let number = value as? Double { return number > 0 ? number : nil }
        if let number = value as? NSNumber { return number.doubleValue > 0 ? number.doubleValue : nil }
        if let string = value as? String, let val = Double(string.trimmingCharacters(in: .whitespacesAndNewlines)), val > 0 {
            return val
        }
        return nil
    }

    private static func flexibleBool(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? Int { return number != 0 }
        if let number = value as? NSNumber { return number.intValue != 0 }
        if let string = value as? String {
            let lower = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lower == "1" || lower == "true" || lower == "yes"
        }
        return false
    }
}
