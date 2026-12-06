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
        if error is IPTVStalkerError, let stalkerError = error as? IPTVStalkerError {
            switch stalkerError {
            case .invalidResponse, .httpStatus(404): return true
            default: return false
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
        return []
    }

    static func handshakeToken(from data: Data) throws -> String {
        struct Response: Decodable {
            struct Payload: Decodable {
                let token: String?
                let legacyToken: String?
                enum CodingKeys: String, CodingKey { case token, legacyToken = "Token" }
            }
            let js: Payload
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              let token = [response.js.token, response.js.legacyToken].compactMap({ $0 }).first(where: { !$0.isEmpty }) else {
            throw IPTVStalkerError.invalidResponse
        }
        return token
    }

    static func playbackURL(from data: Data) throws -> URL {
        struct Response: Decodable { struct Payload: Decodable { let cmd: String }; let js: Payload }
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              let token = response.js.cmd.split(whereSeparator: { $0.isWhitespace }).last,
              let url = URL(string: String(token)),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { throw IPTVStalkerError.invalidResponse }
        return url
    }

    static func categoryNames(from data: Data) throws -> [String: String] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["js"] else { throw IPTVStalkerError.invalidResponse }
        let rows = (payload as? [[String: Any]]) ?? ((payload as? [String: Any])?["data"] as? [[String: Any]])
        guard let rows else { throw IPTVStalkerError.invalidResponse }
        var categories: [String: String] = [:]
        for row in rows {
            let id: String?
            if let string = row["id"] as? String { id = string }
            else if let number = row["id"] as? Int { id = String(number) }
            else { id = nil }
            let name = ((row["title"] as? String) ?? (row["name"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let id, !id.isEmpty, let name, !name.isEmpty { categories[id] = name }
        }
        return categories
    }

    static func channels(from data: Data) throws -> [IPTVStalkerChannel] {
        try page(from: data).channels
    }

    static func page(from data: Data) throws -> IPTVStalkerPage {
        struct FlexibleID: Decodable {
            let value: String?
            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let number = try? container.decode(Int.self) { value = String(number) }
                else { value = try? container.decode(String.self) }
            }
        }
        struct Entry: Decodable {
            let id: FlexibleID
            let name: String
            let cmd: String
            let logo: String?
            let category: FlexibleID?
            enum CodingKeys: String, CodingKey { case id, name, cmd, logo, category = "tv_genre_id" }
        }
        struct Lossy: Decodable {
            let value: Entry?
            init(from decoder: Decoder) throws { value = try? Entry(from: decoder) }
        }
        struct FlexibleInt: Decodable {
            let value: Int?
            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let number = try? container.decode(Int.self) { value = number }
                else if let text = try? container.decode(String.self) { value = Int(text) }
                else { value = nil }
            }
        }
        struct BoundedRows: Decodable {
            let values: [Lossy]

            init(from decoder: Decoder) throws {
                var container = try decoder.unkeyedContainer()
                var values: [Lossy] = []
                while !container.isAtEnd {
                    guard values.count < IPTVImportLimits.maximumChannels else { throw IPTVStalkerError.tooLarge }
                    values.append(try container.decode(Lossy.self))
                    if values.count.isMultiple(of: 512) { try Task.checkCancellation() }
                }
                self.values = values
            }
        }
        struct Payload: Decodable {
            let data: BoundedRows
            let totalItems: FlexibleInt?
            let totalPages: FlexibleInt?
            enum CodingKeys: String, CodingKey {
                case data
                case totalItems = "total_items"
                case totalPages = "total_pages"
            }

            var lastPage: Int? {
                if let totalPages = totalPages?.value, totalPages > 0 { return totalPages }
                return nil
            }
        }
        struct Envelope: Decodable { let js: Payload }
        let decoded: Envelope
        do {
            decoded = try JSONDecoder().decode(Envelope.self, from: data)
        } catch let error as IPTVStalkerError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw IPTVStalkerError.invalidResponse
        }
        var seen = Set<String>()
        var channels: [IPTVStalkerChannel] = []
        channels.reserveCapacity(decoded.js.data.values.count)
        for (index, lossy) in decoded.js.data.values.enumerated() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            guard let entry = lossy.value,
                  let id = entry.id.value, !id.isEmpty,
                  !entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !entry.cmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(id).inserted else { continue }
            channels.append(IPTVStalkerChannel(id: id, name: entry.name, command: entry.cmd,
                                               logo: entry.logo, categoryID: entry.category?.value))
        }
        try Task.checkCancellation()
        return IPTVStalkerPage(channels: channels, rawCount: decoded.js.data.values.count,
                               totalItems: decoded.js.totalItems?.value, lastPage: decoded.js.lastPage)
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
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let js = root["js"] as? [String: Any],
              let rows = js["data"] as? [[String: Any]] else {
            throw IPTVStalkerError.invalidResponse
        }
        let totalItems = flexibleInt(js["total_items"])
        let totalPages = flexibleInt(js["total_pages"]).flatMap { $0 > 0 ? $0 : nil }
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
            if kind == .movie && (cmd == nil || cmd?.isEmpty == true) { continue }

            let contentID = IPTVVODItem.makeContentID(sourceID: sourceID, kind: kind, providerID: rawID)
            guard seen.insert(contentID).inserted else { continue }
            let explicitYear = flexibleString(row["year"]) ?? flexibleString(row["added"])
            let parsed = IPTVVODTitleMatcher.parseTitleAndYear(rawName, explicitYear: explicitYear)
            let categoryID = flexibleString(row["category_id"]) ?? flexibleString(row["genre_id"])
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
                category: categoryID.flatMap { categoryNames[$0] },
                rating: rating.map { min($0, 10.0) },
                plot: plot,
                containerExtension: nil,
                streamURL: nil,
                stalkerCommand: cmd
            ))
        }
        return VODPage(items: items, rawCount: rows.count, totalItems: totalItems, lastPage: totalPages)
    }

    static func stalkerSeasons(from data: Data) throws -> [SeasonEntry] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let js = root["js"] as? [String: Any],
              let rows = js["data"] as? [[String: Any]] else {
            throw IPTVStalkerError.invalidResponse
        }
        var seasons: [SeasonEntry] = []
        for (index, row) in rows.enumerated() {
            guard let id = flexibleString(row["id"]), !id.isEmpty else { continue }
            let name = flexibleString(row["name"]) ?? "Season \(index + 1)"
            let seasonNum = flexibleInt(row["season_number"])
                ?? extractTrailingNumber(from: name)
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
        return seasons.sorted { $0.seasonNumber < $1.seasonNumber }
    }

    static func stalkerEpisodes(
        from data: Data,
        series: IPTVVODItem,
        seasonNumber: Int,
        portalBaseURL: URL? = nil
    ) throws -> [IPTVVODEpisode] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let js = root["js"] as? [String: Any],
              let rows = js["data"] as? [[String: Any]] else {
            throw IPTVStalkerError.invalidResponse
        }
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
        return episodes.sorted { $0.episode < $1.episode }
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
