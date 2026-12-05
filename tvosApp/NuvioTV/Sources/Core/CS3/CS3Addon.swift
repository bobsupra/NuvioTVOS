import Foundation

/// A CloudStream extension as a Stremio add-on of its own on this Apple TV (a virtual add-on,
/// ``PluginAddonRegistry``): its main page's sections are catalogs, its search is a search
/// catalog, and its titles (`cs3:` ids) get their details from its `load` — Home, Discover,
/// Search and Details work as they do for add-ons. Streams: ``CS3Streams``.
enum CS3Addon {
    /// The engine gives up on a section after 30 s; a bot check before it takes up to 25 s more.
    static let catalogTimeout: TimeInterval = 75
    static let searchTimeout: TimeInterval = 75
    static let loadTimeout: TimeInterval = 120

    static let searchCatalogID = "cs3.search"
    static let mainCatalogPrefix = "cs3.main."

    /// The Stremio type of the extension's catalogs: series unless it has only films.
    static func catalogType(_ scraper: PluginScraperRecord) -> String {
        scraper.supportedTypes.contains("tv") ? "series" : "movie"
    }

    /// The catalogs (its sections, then search), as JSON for the record's `catalogsJSON`.
    /// Before the engine first loaded the extension only search is known.
    static func catalogsJSON(for scraper: PluginScraperRecord) -> String? {
        guard let info = scraper.cs3 else { return nil }
        let type = catalogType(scraper)
        var catalogs: [[String: Any]] = []
        if info.hasMainPage != false {
            let sections = info.sections ?? []
            if sections.isEmpty, info.hasMainPage == true {
                catalogs.append(["type": type, "id": mainCatalogPrefix + "all", "name": scraper.name])
            }
            for (index, section) in sections.enumerated() {
                catalogs.append(["type": type, "id": mainCatalogPrefix + String(index), "name": section])
            }
        }
        catalogs.append([
            "type": type,
            "id": searchCatalogID,
            "name": scraper.name,
            "extra": [["name": "search", "isRequired": true]]
        ])
        return PluginManifest.jsonArrayText(catalogs)
    }

    /// The virtual add-on's manifest: catalogs, and details for the extension's own ids.
    static func manifest(for scraper: PluginScraperRecord, only: Set<String>?) -> [String: Any]? {
        let wanted = only ?? [PluginResources.catalog, PluginResources.meta]
        guard wanted.contains(PluginResources.catalog) || wanted.contains(PluginResources.meta) else { return nil }
        let catalogs = wanted.contains(PluginResources.catalog)
            ? PluginAddonRegistry.sanitizedCatalogs(catalogsJSON(for: scraper))
            : []
        let types = ["movie", "series"]
        var resources: [[String: Any]] = []
        if !catalogs.isEmpty { resources.append(["name": PluginResources.catalog, "types": types]) }
        if wanted.contains(PluginResources.meta) {
            resources.append(["name": PluginResources.meta, "types": types, "idPrefixes": [CS3IDs.prefix(for: scraper.id)]])
        }
        guard !resources.isEmpty else { return nil }
        var manifest: [String: Any] = [
            "id": "nuvio.cs3.\(PluginAddonRegistry.key(for: scraper.id))",
            "version": scraper.version,
            "name": scraper.name,
            "description": scraper.description.isEmpty ? "CloudStream extension" : scraper.description,
            "types": types,
            "resources": resources,
            "catalogs": catalogs,
            "idPrefixes": [CS3IDs.prefix(for: scraper.id)]
        ]
        if let logo = scraper.logo { manifest["logo"] = logo }
        return manifest
    }

    // MARK: - Requests

    /// Stops at its next step when a video starts meanwhile (`CS3Work`).
    static func reply(scraper: PluginScraperRecord, route: PluginAddonService.Route) async -> PluginAddonService.Reply {
        let generation = await CS3Work.current
        // A search stops when the search screen goes or looks for other words, a title's details
        // when its page goes (`CS3Runtime.stop(_:)`); main pages run on, kept for the next time.
        let purpose: CS3Work.Purpose?
        switch route.resource {
        case PluginResources.catalog:
            purpose = route.extra["search"].map { CS3Work.Purpose.search(CS3Work.Purpose.words($0)) }
        case PluginResources.meta:
            purpose = .details
        default:
            purpose = nil
        }
        return await CS3Work.$generation.withValue(generation) {
            await CS3Work.$purpose.withValue(purpose) {
                await replyNow(scraper: scraper, route: route)
            }
        }
    }

    private static func replyNow(scraper: PluginScraperRecord, route: PluginAddonService.Route) async -> PluginAddonService.Reply {
        do {
            switch route.resource {
            case PluginResources.catalog:
                let items: [[String: Any]]
                if let query = route.extra["search"], !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    items = try await search(scraper, query: query)
                } else {
                    items = try await mainPage(scraper, catalogID: route.id)
                }
                return .json(["metas": items.compactMap { meta(fromItem: $0, scraper: scraper) }])
            case PluginResources.meta:
                guard let parsed = CS3IDs.parse(route.id) else { return .notFound }
                let details = try await load(scraper, url: parsed.url)
                return .json(["meta": meta(fromLoad: details, scraper: scraper, id: route.id, type: route.type)])
            default:
                return .notFound
            }
        } catch is CancellationError {
            return .failure("Cancelled")
        } catch is CS3Work.Stopped {
            CS3Log.shared.add("\(scraper.name): \(route.resource) stopped as a video started", scraperID: scraper.id)
            return .failure("Cancelled")
        } catch {
            CS3Log.shared.add("\(scraper.name): \(route.resource) failed: \(error.localizedDescription)", scraperID: scraper.id, level: .error)
            return .failure(error.localizedDescription)
        }
    }

    /// The items of one main-page section (`cs3.main.<index>`), or of the first section that
    /// has any (`cs3.main.all`).
    static func mainPage(_ scraper: PluginScraperRecord, catalogID: String) async throws -> [[String: Any]] {
        var params: [String: Any] = ["page": 1]
        let index = Int(catalogID.dropFirst(mainCatalogPrefix.count))
        if let index, let sections = scraper.cs3?.sections, sections.indices.contains(index) {
            params["section"] = sections[index]
        }
        let page = try await CS3Plugins.shared.call(scraper, "mainPage", params, timeout: catalogTimeout)
        var errors: [String] = []
        for section in (page["sections"] as? [Any]) ?? [] {
            guard let object = section as? [String: Any] else { continue }
            if let error = object["error"] as? String { errors.append(error) }
            let items = (object["items"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
            if !items.isEmpty { return items }
        }
        if let error = errors.first { throw CS3Error(error) }
        return []
    }

    static func search(_ scraper: PluginScraperRecord, query: String) async throws -> [[String: Any]] {
        let result = try await CS3Plugins.shared.call(scraper, "search", ["query": query, "page": 1], timeout: searchTimeout)
        return (result["items"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    /// A title's details (`load`), kept for ten minutes: Details and its streams ask for the
    /// same page one after the other.
    static func load(_ scraper: PluginScraperRecord, url: String) async throws -> [String: Any] {
        let key = scraper.id + "|" + url
        if let cached = await CS3LoadCache.shared.get(key) { return cached }
        let details = try await CS3Plugins.shared.call(scraper, "load", ["url": url], timeout: loadTimeout)
        await CS3LoadCache.shared.set(key, details)
        return details
    }

    // MARK: - Stremio objects

    /// A search or main-page item as a catalog meta.
    static func meta(fromItem item: [String: Any], scraper: PluginScraperRecord) -> [String: Any]? {
        guard let url = item["url"] as? String, !url.isEmpty, let name = item["name"] as? String else { return nil }
        var meta: [String: Any] = [
            "id": CS3IDs.metaID(scraperID: scraper.id, url: url),
            "type": stremioType(item["type"] as? String, fallback: catalogType(scraper)),
            "name": name
        ]
        if let poster = item["posterUrl"] as? String, !poster.isEmpty { meta["poster"] = poster }
        if let year = (item["year"] as? NSNumber)?.intValue { meta["releaseInfo"] = String(year) }
        if let score = (item["score"] as? NSNumber)?.doubleValue { meta["imdbRating"] = String(format: "%.1f", score) }
        return meta
    }

    /// `load`'s answer as a Stremio meta; a series' episodes become videos whose ids are
    /// the title's id with the season and episode.
    static func meta(fromLoad details: [String: Any], scraper: PluginScraperRecord, id: String, type: String) -> [String: Any] {
        let isSeries = details["episodes"] is [Any]
        var meta: [String: Any] = [
            "id": id,
            "type": isSeries ? "series" : stremioType(details["type"] as? String, fallback: type),
            "name": (details["name"] as? String) ?? ""
        ]
        if let poster = details["posterUrl"] as? String, !poster.isEmpty { meta["poster"] = poster }
        if let background = (details["backgroundPosterUrl"] as? String) ?? (details["posterUrl"] as? String),
           !background.isEmpty {
            meta["background"] = background
        }
        if let logo = details["logoUrl"] as? String, !logo.isEmpty { meta["logo"] = logo }
        if let plot = details["plot"] as? String, !plot.isEmpty { meta["description"] = plot }
        if let year = (details["year"] as? NSNumber)?.intValue {
            meta["releaseInfo"] = String(year)
            meta["year"] = String(year)
        }
        if let tags = details["tags"] as? [Any] {
            let genres = tags.compactMap { $0 as? String }
            if !genres.isEmpty { meta["genres"] = genres }
        }
        if let minutes = (details["duration"] as? NSNumber)?.intValue, minutes > 0 { meta["runtime"] = "\(minutes) min" }
        if let score = (details["score"] as? NSNumber)?.doubleValue { meta["imdbRating"] = String(format: "%.1f", score) }
        if let rating = details["contentRating"] as? String, !rating.isEmpty { meta["certification"] = rating }
        if let actors = details["actors"] as? [Any] {
            let names = actors.compactMap { ($0 as? [String: Any])?["name"] as? String }
            if !names.isEmpty { meta["cast"] = Array(names.prefix(20)) }
        }
        if let ids = details["syncIds"] as? [String: Any] {
            if let imdb = ids["imdb"] as? String, imdb.hasPrefix("tt") { meta["imdb_id"] = imdb }
            if let tmdb = (ids["tmdb"] as? String).flatMap(Int.init) { meta["moviedb_id"] = tmdb }
        }
        if isSeries {
            meta["videos"] = videos(details, metaID: id)
        }
        return meta
    }

    /// One video per season and episode; a second dub of the same episode is the same video
    /// (its streams come together, ``CS3Streams``).
    static func videos(_ details: [String: Any], metaID: String) -> [[String: Any]] {
        var seen = Set<String>()
        var videos: [[String: Any]] = []
        for (index, raw) in episodeList(details).enumerated() {
            let number = episodeNumbers(raw, index: index)
            guard seen.insert("\(number.season):\(number.episode)").inserted else { continue }
            var video: [String: Any] = [
                "id": CS3IDs.videoID(metaID: metaID, season: number.season, episode: number.episode),
                "season": number.season,
                "episode": number.episode,
                "title": (raw["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Episode \(number.episode)"
            ]
            if let poster = raw["posterUrl"] as? String, !poster.isEmpty { video["thumbnail"] = poster }
            if let description = raw["description"] as? String, !description.isEmpty { video["overview"] = description }
            if let date = (raw["date"] as? NSNumber)?.doubleValue, date > 0 {
                video["released"] = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: date / 1000))
            }
            videos.append(video)
        }
        return videos
    }

    static func episodeList(_ details: [String: Any]) -> [[String: Any]] {
        (details["episodes"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    /// An episode's season and number as Nuvio shows them: without a season, season 1; without
    /// a number, its place in the list.
    static func episodeNumbers(_ episode: [String: Any], index: Int) -> (season: Int, episode: Int) {
        let season = (episode["season"] as? NSNumber)?.intValue ?? 1
        let number = (episode["episode"] as? NSNumber)?.intValue ?? (index + 1)
        return (season, number)
    }

    /// CloudStream's type as Stremio's.
    static func stremioType(_ tvType: String?, fallback: String) -> String {
        guard let tvType, !tvType.isEmpty else { return fallback }
        return CS3Repository.isMovieType(tvType) ? "movie" : "series"
    }
}

/// `load` answers for ten minutes (Details, then its streams).
actor CS3LoadCache {
    static let shared = CS3LoadCache()
    private var entries: [String: (expires: Date, value: [String: Any])] = [:]

    func get(_ key: String) -> [String: Any]? {
        guard let entry = entries[key], entry.expires > Date() else { return nil }
        return entry.value
    }

    func set(_ key: String, _ value: [String: Any]) {
        if entries.count > 200 { entries = entries.filter { $0.value.expires > Date() } }
        entries[key] = (Date().addingTimeInterval(600), value)
    }
}
