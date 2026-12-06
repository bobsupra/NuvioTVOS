import Foundation

/// CloudStream repositories in Nuvio's plugin list, as Nuvio on Android reads them
/// (`ExternalRepoParser`): a repository manifest (`{"name", "pluginLists": [...]}`, CloudStream's
/// `repo.json`) or a `plugins.json` list itself. Each extension becomes a provider of the
/// repository; its .cs3 file is downloaded and converted only when it is turned on.
enum CS3Repository {
    /// Whether a downloaded repository file is CloudStream's rather than a Nuvio manifest.
    static func looksLikeCloudStream(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return false }
        if let object = root as? [String: Any] {
            return object["pluginLists"] is [Any] && object["scrapers"] == nil
        }
        if let list = root as? [Any], let first = list.first as? [String: Any] {
            return first["internalName"] != nil && first["url"] != nil && first["filename"] == nil
        }
        return false
    }

    /// One extension of a `plugins.json`.
    struct Entry {
        let name: String
        let internalName: String
        let url: String
        let version: Int
        let status: Int
        let tvTypes: [String]
        let language: String?
        let iconURL: String?
        let description: String?
        let authors: [String]

        init?(_ object: [String: Any], base: String) {
            guard let internalName = (object["internalName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !internalName.isEmpty,
                  let rawURL = (object["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawURL.isEmpty else { return nil }
            self.internalName = internalName
            url = CS3Repository.resolve(rawURL, against: base)
            name = ((object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? internalName
            version = (object["version"] as? NSNumber)?.intValue ?? 1
            status = (object["status"] as? NSNumber)?.intValue ?? 1
            tvTypes = (object["tvTypes"] as? [Any])?.compactMap { $0 as? String } ?? []
            language = (object["language"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            iconURL = (object["iconUrl"] as? String).map { $0.replacingOccurrences(of: "%size%", with: "128") }
            description = object["description"] as? String
            authors = (object["authors"] as? [Any])?.compactMap { $0 as? String } ?? []
        }
    }

    /// The repository and its providers from the downloaded file. Providers keep what an
    /// earlier copy knew of them (on or off, what the engine told) while their file is the same.
    static func records(
        manifestURL: String,
        data: Data,
        previous: [PluginScraperRecord],
        download: (URL) async throws -> Data
    ) async throws -> (PluginRepositoryRecord, [PluginScraperRecord]) {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            throw PluginStoreError.invalidManifest("This is not a CloudStream repository.")
        }
        var name = PluginStore.fallbackName(for: manifestURL)
        var description: String?
        var entries: [Entry] = []
        var failures: [String] = []
        if let object = root as? [String: Any] {
            if let title = (object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                name = title
            }
            description = object["description"] as? String
            let lists = (object["pluginLists"] as? [Any])?.compactMap { $0 as? String } ?? []
            for list in lists {
                let listURL = resolve(list, against: manifestURL)
                guard let url = URL(string: listURL) else {
                    failures.append(list)
                    continue
                }
                do {
                    let listData = try await download(url)
                    entries += parseList(listData, base: listURL)
                } catch {
                    failures.append(url.lastPathComponent)
                }
            }
        } else {
            entries = parseList(data, base: manifestURL)
        }
        guard !entries.isEmpty else {
            throw PluginStoreError.invalidManifest(
                failures.isEmpty
                    ? "The CloudStream repository lists no extensions."
                    : "The repository's plugin lists could not be downloaded."
            )
        }
        let previousByID = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var scrapers: [PluginScraperRecord] = []
        for entry in entries {
            let id = PluginScraperRecord.makeID(repositoryURL: manifestURL, scraperID: entry.internalName)
            guard seen.insert(id).inserted else { continue }
            let old = previousByID[id]
            var info = CS3PluginInfo(
                fileURL: entry.url,
                internalName: entry.internalName,
                fileVersion: entry.version,
                tvTypes: entry.tvTypes,
                language: entry.language,
                status: entry.status,
                authors: entry.authors.isEmpty ? nil : entry.authors
            )
            // What the engine told of the same file stays until it loads a new one.
            if let known = old?.cs3, known.fileURL == entry.url {
                info.provider = known.provider
                info.hasMainPage = known.hasMainPage
                info.sections = known.sections
                info.tmdb = known.tmdb
                info.lang = known.lang
                info.hasSettings = known.hasSettings
                info.loadedVersion = known.loadedVersion
                info.lastError = known.lastError
            }
            let usable = entry.status != 0
            var record = PluginScraperRecord(
                id: id,
                repositoryURL: manifestURL,
                scraperID: entry.internalName,
                name: entry.name,
                description: entry.description ?? "",
                version: String(entry.version),
                filename: entry.url,
                supportedTypes: nuvioTypes(entry.tvTypes),
                // Off until someone turns it on: turning one on converts it, which takes time.
                enabled: usable ? (old?.enabled ?? false) : false,
                manifestEnabled: usable,
                hasSettings: false,
                logo: entry.iconURL,
                contentLanguage: entry.language.map { [$0] } ?? [],
                formats: nil,
                declaresSeriesType: nil,
                resources: [PluginResources.stream, PluginResources.catalog, PluginResources.meta],
                idPrefixes: [CS3IDs.prefix(for: id)],
                catalogsJSON: nil,
                ratingSourcesJSON: nil,
                keepAlive: nil,
                configPage: nil,
                uploadedCode: nil,
                throughAIO: nil
            )
            record.cs3 = info
            record.catalogsJSON = CS3Addon.catalogsJSON(for: record)
            scrapers.append(record)
        }
        var repository = PluginRepositoryRecord(
            manifestURL: manifestURL,
            name: name,
            description: description,
            version: nil,
            author: nil,
            scraperCount: scrapers.count,
            lastUpdated: Date(),
            errorMessage: failures.isEmpty ? nil : "Not downloaded: \(failures.joined(separator: ", "))"
        )
        repository.cloudStream = true
        return (repository, scrapers)
    }

    static func parseList(_ data: Data, base: String) -> [Entry] {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        return list.compactMap { ($0 as? [String: Any]).flatMap { Entry($0, base: base) } }
    }

    /// CloudStream's types as Nuvio's (`movie`, `tv`), as Android maps them.
    static func nuvioTypes(_ tvTypes: [String]) -> [String] {
        var result: [String] = []
        for type in tvTypes {
            let value = isMovieType(type) ? "movie" : "tv"
            if !result.contains(value) { result.append(value) }
        }
        return result.isEmpty ? ["movie", "tv"] : result
    }

    static func isMovieType(_ type: String) -> Bool {
        ["movie", "animemovie", "documentary", "torrent"].contains(type.lowercased())
    }

    /// A relative address against the file it came from; any scheme but http(s) becomes https
    /// (`cloudstreamrepo://…`), as on Android.
    static func resolve(_ address: String, against base: String) -> String {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let schemeEnd = text.range(of: "://") {
            let scheme = text[..<schemeEnd.lowerBound].lowercased()
            if scheme != "http", scheme != "https" { text = "https://" + text[schemeEnd.upperBound...] }
            return text
        }
        let directory = base.split(separator: "?", maxSplits: 1).first.map(String.init) ?? base
        let folder = directory[..<(directory.lastIndex(of: "/") ?? directory.endIndex)]
        return "\(folder)/\(text.drop { $0 == "/" })"
    }

    /// A URL for an address that may hold spaces or other characters URLs escape
    /// ("CNC Verse.cs3").
    static func url(_ address: String) -> URL? {
        if !address.contains(" "), let url = URL(string: address) { return url }
        // Spaces and the like escaped; what is escaped already stays as it is.
        let escaped = (address.removingPercentEncoding ?? address)
            .addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? address
        return URL(string: escaped)
    }
}

/// Ids of CloudStream titles in Nuvio: `cs3:<provider key>:<the title's address, base64url>`,
/// and for an episode `…:<season>:<episode>` as Stremio's series ids.
enum CS3IDs {
    static func prefix(for scraperID: String) -> String {
        "cs3:\(PluginAddonRegistry.key(for: scraperID)):"
    }

    static func metaID(scraperID: String, url: String) -> String {
        prefix(for: scraperID) + encode(url)
    }

    static func videoID(metaID: String, season: Int, episode: Int) -> String {
        "\(metaID):\(season):\(episode)"
    }

    /// A CloudStream extension takes any title (it searches by name) and of the CloudStream
    /// ids its own only.
    static func accepts(scraperID: String, id: String) -> Bool {
        guard id.hasPrefix("cs3:") else { return true }
        return id.hasPrefix(prefix(for: scraperID))
    }

    struct Parsed: Equatable {
        let key: String
        let url: String
        let season: Int?
        let episode: Int?
    }

    static func parse(_ id: String) -> Parsed? {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, parts[0] == "cs3", let url = decode(parts[2]) else { return nil }
        if parts.count >= 5, let season = Int(parts[3]), let episode = Int(parts[4]) {
            return Parsed(key: parts[1], url: url, season: season, episode: episode)
        }
        return Parsed(key: parts[1], url: url, season: nil, episode: nil)
    }

    static func encode(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> String? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
