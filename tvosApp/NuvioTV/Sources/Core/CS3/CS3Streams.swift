import Foundation

/// Streams from a CloudStream extension, one group like a plugin's:
///
/// - for its own titles (`cs3:` ids, from its catalogs): `load`, the episode, `loadLinks`;
/// - for any other title, as Nuvio on Android does (`ExternalExtensionRunner`): a TmdbProvider
///   (StreamPlay and its kind) loads the title from its TMDB id; any other extension is searched
///   by the title's name (in the extension's language, the original one and TMDB's alternative
///   titles), the best match by name, year and type is loaded, then its episode, then
///   `loadLinks`.
enum CS3Streams {
    /// Android's per-extension cap for links; what came before it is kept.
    static let linksTimeoutMs = 60_000
    static let minTitleSimilarity = 0.5
    static let maxAlternativeTitles = 8

    /// Stops at its next step when a video starts meanwhile (`CS3Work`), and searches again
    /// once the player closes, as Nuvio on Android TV does: the stream list fills in by itself.
    /// The links found so far show through `onPartial` while the extension goes on.
    static func fetchGroup(
        target: PluginStreamDiscovery.Target,
        type: String,
        videoID: String,
        onPartial: (@Sendable (AddonStreamGroup) async -> Void)? = nil
    ) async -> AddonStreamGroup {
        let addonID = target.groupID
        let displayName = target.displayName
        let report: (@Sendable ([NuvioStream]) async -> Void)? = onPartial.map { onPartial in
            { @Sendable streams in
                await onPartial(AddonStreamGroup(addonId: addonID, displayName: displayName, streams: streams, isLoading: true, error: nil))
            }
        }
        while true {
            let generation = await CS3Work.current
            let outcome = await CS3Work.$generation.withValue(generation) {
                await CS3Work.$purpose.withValue(.streams) {
                    await CS3Streams.$partialLinks.withValue(report) {
                        await fetchGroupNow(target: target, type: type, videoID: videoID)
                    }
                }
            }
            guard outcome.stopped else { return outcome.group }
            do {
                while await CS3Work.videoPlaying {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
            } catch {
                return outcome.group
            }
            CS3Log.shared.add("\(target.scraper.name): searching again after the video (\(videoID))", scraperID: target.scraper.id)
        }
    }

    private struct GroupOutcome {
        var group: AddonStreamGroup
        /// Stopped as a video started: not a result, searched again after it.
        var stopped = false
    }

    private static func fetchGroupNow(
        target: PluginStreamDiscovery.Target,
        type: String,
        videoID: String
    ) async -> GroupOutcome {
        let scraper = target.scraper
        func group(_ streams: [NuvioStream], error: String?) -> GroupOutcome {
            GroupOutcome(group: AddonStreamGroup(addonId: target.groupID, displayName: target.displayName, streams: streams, isLoading: false, error: error))
        }
        do {
            let result: Links
            if videoID.hasPrefix("cs3:") {
                result = try await ownTitle(scraper, videoID: videoID)
            } else {
                result = try await anyTitle(scraper, type: type, videoID: videoID)
            }
            let kept = Self.usable(result)
            logLinks(result, usable: kept, scraper: scraper)
            let streams = await DebridStreamPresentation.present(
                streams: self.streams(kept, subtitles: result.subtitles, scraper: scraper)
            )
            CS3Log.shared.add("\(scraper.name): \(streams.count) stream(s) for \(videoID)", scraperID: scraper.id)
            return group(streams, error: nil)
        } catch is CancellationError {
            return group([], error: nil)
        } catch is CS3Work.Stopped {
            // Not remembered as a miss: searched again once the player closes.
            CS3Log.shared.add("\(scraper.name): stopped as a video started (\(videoID))", scraperID: scraper.id)
            var outcome = group([], error: nil)
            outcome.stopped = true
            return outcome
        } catch let miss as Miss {
            CS3Log.shared.add("\(scraper.name): \(miss.message) (\(videoID))", scraperID: scraper.id)
            return group([], error: nil)
        } catch {
            CS3Log.shared.add("\(scraper.name): streams failed: \(error.localizedDescription)", scraperID: scraper.id, level: .error)
            return group([], error: error.localizedDescription)
        }
    }

    /// Where the links found so far go while an extension's links call goes on (`linksFound`).
    @TaskLocal static var partialLinks: (@Sendable ([NuvioStream]) async -> Void)?

    /// Nothing to show, without it being an error (no match, no such episode).
    struct Miss: Error {
        let message: String
    }

    struct Links {
        var links: [[String: Any]] = []
        var subtitles: [[String: Any]] = []
        /// Labels for links of several dubs of one episode.
        var labels: [String?] = []
        /// How the extension's calls ended when not by themselves: "timed out", an error.
        var notes: [String] = []
    }

    // MARK: - Its own titles

    static func ownTitle(_ scraper: PluginScraperRecord, videoID: String) async throws -> Links {
        guard let parsed = CS3IDs.parse(videoID) else { throw Miss(message: "not one of its titles") }
        let details = try await CS3Addon.load(scraper, url: parsed.url)
        let data: [(data: String, label: String?)]
        if let season = parsed.season, let episode = parsed.episode {
            let list = CS3Addon.episodeList(details)
            let matches = list.enumerated().filter { index, entry in
                let number = CS3Addon.episodeNumbers(entry, index: index)
                return number.season == season && number.episode == episode
            }
            data = matches.prefix(3).compactMap { match -> (data: String, label: String?)? in
                guard let value = match.element["data"] as? String else { return nil }
                return (data: value, label: match.element["dub"] as? String)
            }
            guard !data.isEmpty else { throw Miss(message: "no episode S\(season)E\(episode)") }
        } else if let dataURL = details["dataUrl"] as? String {
            data = [(data: dataURL, label: nil)]
        } else if let episode = CS3Addon.episodeList(details).first?["data"] as? String {
            // A title Nuvio took for a film turned out to have episodes: its first.
            data = [(data: episode, label: nil)]
        } else {
            throw Miss(message: "nothing to play in \(parsed.url)")
        }
        return try await loadLinks(scraper, data: data)
    }

    // MARK: - Any title

    static func anyTitle(_ scraper: PluginScraperRecord, type: String, videoID: String) async throws -> Links {
        let request = PluginStreamDiscovery.request(type: type, videoID: videoID, resolvedTMDBID: nil)
        var tmdbID = request.tmdbID
        let isMovie = request.mediaType == "movie"
        if tmdbID == nil, let imdb = request.imdbID {
            tmdbID = await TmdbDetailsService.pluginTmdbId(forImdb: imdb, mediaType: isMovie ? "movie" : "tv").map(String.init)
        }
        let (season, episode) = seasonEpisode(videoID: videoID, request: request)
        if !isMovie, episode == nil { throw Miss(message: "no episode in \(videoID)") }

        let plugin = try await CS3Plugins.shared.ensureLoaded(scraper)
        guard let provider = plugin.main else { throw Miss(message: "no provider") }

        // StreamPlay and its kind: straight from the TMDB id, as CloudStream does.
        if provider.tmdb, let tmdbID, let numeric = Int(tmdbID) {
            let json = "{\"id\":\(numeric),\"type\":\"\(isMovie ? "movie" : "tv")\"}"
            let fallback = "https://www.themoviedb.org/\(isMovie ? "movie" : "tv")/\(numeric)"
            for url in [json, fallback] {
                guard let details = try? await CS3Addon.load(scraper, url: url) else { continue }
                if let data = linkData(details, isMovie: isMovie, season: season, episode: episode) {
                    return try await loadLinks(scraper, data: data)
                }
            }
            try await CS3Work.checkStillWanted()
            throw Miss(message: "the TMDB title \(numeric) gave nothing to play")
        }

        // Anime extensions: the AniList entry's page and its own episode number first.
        if !isMovie, CS3AniList.isAnimeExtension(provider), let anime = await CS3AniList.episode(videoID: videoID),
           let links = try await viaAniList(scraper, anime: anime, videoID: videoID) {
            return links
        }

        // Anime sites keep each season on its own page, so a series' match is remembered per season.
        let seasonKey = isMovie ? "" : "|s\(season.map(String.init) ?? "-")"
        let cacheKey = "\(scraper.id)|\(tmdbID ?? request.imdbID ?? videoID)|\(isMovie)\(seasonKey)"
        var titles: CS3Titles?
        let match: Match
        switch await CS3MatchCache.shared.get(cacheKey) {
        case .found(let known)?:
            match = known
        case .missed(let minutesAgo)?:
            throw Miss(message: "no match (searched \(minutesAgo) min ago)")
        case nil:
            guard let found = await CS3Titles.lookup(
                tmdbID: tmdbID,
                imdbID: request.imdbID,
                isMovie: isMovie,
                language: provider.lang
            ) else {
                throw Miss(message: "the title's name is unknown (no TMDB or Cinemeta answer)")
            }
            titles = found
            let search = try await findTitle(scraper, titles: found, isMovie: isMovie, season: season)
            guard let picked = search.match else {
                if search.answered { await CS3MatchCache.shared.setMissed(cacheKey) }
                throw Miss(message: "no match for “\(found.names.first ?? "")” (\(found.year.map(String.init) ?? "?"))")
            }
            let asked = season.map { " S\($0)" } ?? ""
            CS3Log.shared.add("\(scraper.name): “\(found.names.first ?? "")”\(asked) → “\(picked.name)” \(picked.url)", scraperID: scraper.id)
            match = picked
            await CS3MatchCache.shared.set(cacheKey, picked)
        }
        let details = try await CS3Addon.load(scraper, url: match.url)
        if let data = linkData(details, isMovie: isMovie, season: season, episode: episode) {
            return try await loadLinks(scraper, data: data)
        }
        guard !isMovie, let askedSeason = season, let askedEpisode = episode else {
            throw Miss(message: isMovie ? "nothing to play" : "no episode S\(season ?? 0)E\(episode ?? 0)")
        }

        // Anime sites number a page's episodes without a season: the episode as it is on the
        // season's own page (or the first season's), or counted through the seasons before it.
        var seasons = titles?.seasons ?? [:]
        if seasons.isEmpty, match.season == nil, askedSeason > 1 {
            seasons = await CS3Titles.lookup(tmdbID: tmdbID, imdbID: request.imdbID, isMovie: false, language: provider.lang)?.seasons ?? [:]
        }
        let counted = seasonlessNumber(season: askedSeason, episode: askedEpisode, pageSeason: match.season, seasons: seasons)
        guard let number = counted, let data = seasonlessLinkData(details, number: number) else {
            let tried = counted.map { $0 != askedEpisode ? ", nor episode \($0) counted through TMDB's seasons" : "" } ?? ""
            throw Miss(message: "no episode S\(askedSeason)E\(askedEpisode) on “\(match.name)”\(tried)")
        }
        let how = number != askedEpisode ? " (counted through TMDB's seasons)" : ""
        CS3Log.shared.add("\(scraper.name): S\(askedSeason)E\(askedEpisode) → episode \(number) of “\(match.name)”\(how)", scraperID: scraper.id)
        return try await loadLinks(scraper, data: data)
    }

    /// The AniList entry's page by the entry's names, and on it the entry's own episode number
    /// (`CS3AniList`). Nil when the site has neither, so the search goes on by TMDB's names.
    static func viaAniList(_ scraper: PluginScraperRecord, anime: CS3AniList.Episode, videoID: String) async throws -> Links? {
        let key = "\(scraper.id)|anilist:\(anime.entryID)"
        let match: Match
        switch await CS3MatchCache.shared.get(key) {
        case .found(let known)?:
            match = known
        case .missed?:
            return nil
        case nil:
            let names = await CS3AniList.names(of: anime.entryID)
            guard let first = names.first else { return nil }
            let search = try await searchNames(scraper, names: names) { items in
                CS3AniList.closestPage(items, names: names)
            }
            guard let picked = search.match else {
                if search.answered { await CS3MatchCache.shared.setMissed(key) }
                CS3Log.shared.add("\(scraper.name): AniList “\(first)” isn't on the site, by TMDB's names next", scraperID: scraper.id)
                return nil
            }
            CS3Log.shared.add("\(scraper.name): AniList “\(first)” → “\(picked.name)” \(picked.url)", scraperID: scraper.id)
            match = picked
            await CS3MatchCache.shared.set(key, picked)
        }
        let details = try await CS3Addon.load(scraper, url: match.url)
        guard let data = seasonlessLinkData(details, number: anime.episode) else {
            CS3Log.shared.add("\(scraper.name): no episode \(anime.episode) on “\(match.name)”, by TMDB's names next", scraperID: scraper.id)
            return nil
        }
        CS3Log.shared.add("\(scraper.name): \(videoID) → AniList \(anime.entryID) episode \(anime.episode) of “\(match.name)”", scraperID: scraper.id)
        return try await loadLinks(scraper, data: data)
    }

    /// The episode's number on a page whose episodes have no season (anime sites): as it is on
    /// a page of that season, or of the first one; on a page with no season of its own for a
    /// later season, counted through TMDB's seasons before it (Naruto, One Piece). Nil when the
    /// page is another season's or a count is missing.
    static func seasonlessNumber(season: Int, episode: Int, pageSeason: Int?, seasons: [Int: CS3Titles.Season]) -> Int? {
        if let pageSeason { return pageSeason == season ? episode : nil }
        if season <= 1 { return episode }
        var before = 0
        for number in 1..<season {
            guard let count = seasons[number]?.episodes, count > 0 else { return nil }
            before += count
        }
        return before + episode
    }

    /// The episode by its number alone, on a page whose episodes don't span seasons.
    static func seasonlessLinkData(_ details: [String: Any], number: Int) -> [(data: String, label: String?)]? {
        let list = CS3Addon.episodeList(details)
        let seasons = Set(list.compactMap { ($0["season"] as? NSNumber)?.intValue })
        guard seasons.count <= 1 else { return nil }
        let data = list
            .filter { ($0["episode"] as? NSNumber)?.intValue == number }
            .prefix(3)
            .compactMap { entry -> (data: String, label: String?)? in
                guard let value = entry["data"] as? String else { return nil }
                return (data: value, label: entry["dub"] as? String)
            }
        return data.isEmpty ? nil : data
    }

    /// Season and episode as Android hands them to extensions: an anime tracker's id
    /// (`kitsu:…:68`, `mal:…`, `anilist:…`, `anidb:…`) holds an absolute episode, with no season.
    static func seasonEpisode(videoID: String, request: PluginStreamDiscovery.Request) -> (Int?, Int?) {
        let parts = videoID.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3, ["kitsu", "mal", "anilist", "anidb"].contains(parts[0].lowercased()),
           !parts[1].isEmpty, Int64(parts[1]) != nil, let absolute = Int(parts[2]) {
            return (nil, absolute)
        }
        if request.mediaType == "movie" { return (nil, nil) }
        if let season = request.season, let episode = request.episode { return (season, episode) }
        let numbers = StreamsRepository.seasonEpisode(fromVideoId: videoID)
        return (numbers.season, numbers.episode)
    }

    /// What `loadLinks` takes for the film, or for the episode (Android's matching: an exact
    /// season and episode, or for an absolute number the episode without a season first).
    static func linkData(_ details: [String: Any], isMovie: Bool, season: Int?, episode: Int?) -> [(data: String, label: String?)]? {
        if isMovie || details["episodes"] == nil {
            if let data = details["dataUrl"] as? String { return [(data: data, label: nil)] }
            if isMovie { return nil }
        }
        guard let episode else { return nil }
        let list = CS3Addon.episodeList(details)
        let entries = list.map { entry -> (Int?, Int?) in
            ((entry["season"] as? NSNumber)?.intValue, (entry["episode"] as? NSNumber)?.intValue)
        }
        var matches: [Int] = []
        if let season {
            matches = entries.indices.filter { entries[$0].0 == season && entries[$0].1 == episode }
        } else {
            matches = entries.indices.filter { entries[$0].1 == episode && entries[$0].0 == nil }
            if matches.isEmpty { matches = entries.indices.filter { entries[$0].1 == episode } }
        }
        let data = matches.prefix(3).compactMap { index -> (data: String, label: String?)? in
            guard let value = list[index]["data"] as? String else { return nil }
            return (data: value, label: list[index]["dub"] as? String)
        }
        return data.isEmpty ? nil : data
    }

    /// The episode's links, from each of its data (dubs). Each call is given a key: the engine
    /// tells of the links as it finds them (shown at once through `partialLinks`), and stops
    /// the call when a video starts (`CS3Runtime.releaseMemoryForPlayback`). With a runtime
    /// from before, the call goes on as it did and only its answer counts.
    static func loadLinks(_ scraper: PluginScraperRecord, data: [(data: String, label: String?)]) async throws -> Links {
        var result = Links()
        var failure: Error?
        var cancelled = false
        let labelled = data.count > 1
        let report = CS3Streams.partialLinks
        let generation = CS3Work.generation
        for item in data {
            let label = labelled ? item.label : nil
            let key = UUID().uuidString
            let earlier = result
            await CS3Runtime.shared.watchLinks(key, generation: generation) { found in
                guard let report else { return }
                var shown = earlier
                shown.links += found
                shown.labels += Array(repeating: label, count: found.count)
                let streams = CS3Streams.streams(shown, scraper: scraper)
                Task { await report(await DebridStreamPresentation.present(streams: streams)) }
            }
            do {
                let answer = try await CS3Plugins.shared.call(
                    scraper,
                    "loadLinks",
                    ["data": item.data, "timeoutMs": linksTimeoutMs, "progress": key],
                    timeout: Double(linksTimeoutMs) / 1000 + 90
                )
                let links = (answer["links"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
                result.links += links
                result.labels += Array(repeating: label, count: links.count)
                result.subtitles += (answer["subtitles"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
                if (answer["cancelled"] as? Bool) == true {
                    cancelled = true
                } else if (answer["completed"] as? Bool) == false {
                    result.notes.append("timed out after \(linksTimeoutMs / 1000) s")
                }
                if let error = answer["error"] as? String, !error.isEmpty {
                    result.notes.append("error: \(error.prefix(160))")
                }
            } catch {
                failure = error
            }
            await CS3Runtime.shared.endWatchingLinks(key)
            if cancelled { break }
        }
        // Stopped as a video started: searched again after it (CS3Work).
        if cancelled { try await CS3Work.checkStillWanted() }
        if result.links.isEmpty, let failure { throw failure }
        return result
    }

    // MARK: - Search and match

    struct Match: Sendable {
        let name: String
        let url: String
        /// The season the page's name gives ("Season 2", "2nd Season", "II"); nil without one.
        var season: Int? = nil
    }

    struct TitleSearch {
        var match: Match?
        /// At least one search answered, so a miss means the site hasn't the title.
        var answered = false
    }

    /// Searches by the title's names (the first, its simpler form, then the others at once)
    /// and picks the best result, as Android does. The other names are searched too when the
    /// first one's results hold no match: an anime site may answer an English name with other
    /// titles and know this one only by its Japanese name.
    static func findTitle(_ scraper: PluginScraperRecord, titles: CS3Titles, isMovie: Bool, season: Int? = nil) async throws -> TitleSearch {
        let seasonYear = season.flatMap { titles.seasons[$0]?.year }
        return try await searchNames(scraper, names: titles.names) { items in
            bestMatch(items, titles: titles.names, year: titles.year, isMovie: isMovie, season: season, seasonYear: seasonYear)
        }
    }

    /// Searches by `names` in that order (the first, its simpler form, then the others at
    /// once) until `pick` finds a match among all the results so far.
    static func searchNames(
        _ scraper: PluginScraperRecord,
        names: [String],
        pick: ([CS3SearchItem]) -> Match?
    ) async throws -> TitleSearch {
        guard let primary = names.first else { return TitleSearch() }
        var items: [CS3SearchItem] = []
        var seen: Set<String> = []
        var answered = false
        func add(_ outcome: SearchOutcome) {
            if outcome.error == nil { answered = true }
            for item in outcome.items where seen.insert(item.url).inserted { items.append(item) }
        }

        // A search swallows its errors, a stop for a video included: asked after each step.
        let first = await trySearch(scraper, primary)
        try await CS3Work.checkStillWanted()
        if first.stop {
            if first.items.isEmpty, let error = first.error { throw CS3Error(error) }
            add(first)
            return TitleSearch(match: pick(items), answered: answered)
        }
        add(first)
        if let match = pick(items) { return TitleSearch(match: match, answered: true) }

        if primary.range(of: "[:\\-–—]", options: .regularExpression) != nil {
            let simplified = primary
                .replacingOccurrences(of: "[:\\-–—]", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            add(await trySearch(scraper, simplified))
            try await CS3Work.checkStillWanted()
            if let match = pick(items) { return TitleSearch(match: match, answered: true) }
        }

        let others = Array(names.dropFirst())
        if !others.isEmpty {
            let results = await withTaskGroup(of: (Int, SearchOutcome).self, returning: [(Int, SearchOutcome)].self) { group in
                for (index, name) in others.enumerated() {
                    group.addTask { (index, await CS3Streams.trySearch(scraper, name)) }
                }
                var collected: [(Int, SearchOutcome)] = []
                for await item in group { collected.append(item) }
                return collected.sorted { $0.0 < $1.0 }
            }
            for (_, outcome) in results { add(outcome) }
            try await CS3Work.checkStillWanted()
        }
        return TitleSearch(match: pick(items), answered: answered)
    }

    struct SearchOutcome: Sendable {
        var items: [CS3SearchItem] = []
        /// The site is unreachable or the extension has no search: other names won't help.
        var stop = false
        var error: String?
    }

    static func trySearch(_ scraper: PluginScraperRecord, _ query: String) async -> SearchOutcome {
        do {
            let items = try await CS3Addon.search(scraper, query: query)
            return SearchOutcome(items: items.compactMap(CS3SearchItem.init))
        } catch {
            let text = error.localizedDescription
            let stop = text.contains("UnknownHost") || text.contains("NotImplementedError") || text.contains("not implemented")
            return SearchOutcome(items: [], stop: stop, error: text)
        }
    }

    static let movieTypes: Set<String> = ["movie", "animemovie", "documentary"]
    static let tvTypes: Set<String> = ["tvseries", "anime", "ova", "cartoon", "asiandrama"]
    /// Anime, dorama and donghua sites list everything as these: a near-exact name is needed.
    static let catchAllTvTypes: Set<String> = ["anime", "ova", "asiandrama"]

    /// The best result by name, year and type. For a series' season, anime sites list every
    /// season as its own page ("… Season 2", "… 2nd Season", "… II"): the season's page wins,
    /// with the season's year, a page without a season is the first season or all of them,
    /// and other seasons' pages are left out.
    static func bestMatch(
        _ items: [CS3SearchItem],
        titles: [String],
        year: Int?,
        isMovie: Bool,
        season: Int? = nil,
        seasonYear: Int? = nil
    ) -> Match? {
        var best: (match: Match, score: Double)?
        for item in items {
            var name = item.name
            var pageSeason: Int?
            if !isMovie, let season {
                if let marker = seasonMarker(item.name, titles: titles) {
                    if marker.season != season { continue }
                    pageSeason = marker.season
                    name = marker.base
                }
            }
            let similarity = titles.map { similarity(name, $0) }.max() ?? 0
            let exact = similarity >= 0.95
            let type = item.type?.lowercased()
            if let type, !exact {
                let fits = isMovie ? movieTypes.contains(type) : tvTypes.contains(type)
                if !fits { continue }
            }
            if !isMovie, let type, catchAllTvTypes.contains(type), similarity < 0.9 { continue }
            let expectedYear = pageSeason.map { $0 > 1 ? (seasonYear ?? year) : year } ?? year
            if let expectedYear, let itemYear = item.year, abs(expectedYear - itemYear) > 1 { continue }
            var score = similarity
            if let expectedYear, item.year == expectedYear { score += 0.15 }
            if let type, isMovie ? movieTypes.contains(type) : tvTypes.contains(type) { score += 0.05 }
            if let pageSeason, pageSeason > 1 { score += 0.3 }
            guard score >= minTitleSimilarity else { continue }
            if best == nil || score > best!.score {
                best = (Match(name: item.name, url: item.url, season: pageSeason), score)
            }
        }
        return best?.match
    }

    /// The season a page's name gives and the name without it: "Season 2", "2nd Season",
    /// "S2", "Temporada 2", a Roman II–IV or a last digit 2–9 ("Oregairu 2"). A number the
    /// title itself has ("Kaiju No. 8") isn't a season.
    static func seasonMarker(_ name: String, titles: [String]) -> (season: Int, base: String)? {
        let lowered = name.lowercased()
        // The title's own names (TMDB's alternative ones may name a season, "Overlord II").
        let titleWords = Set(titles.prefix(2).flatMap { words($0) })
        let patterns: [(pattern: String, ownWord: Bool)] = [
            ("\\b(?:season|temporada|saison|staffel)\\s*(\\d{1,2})\\b", false),
            ("\\b(\\d{1,2})(?:st|nd|rd|th)\\s+season\\b", false),
            ("\\bs(\\d{1,2})\\b", false),
            ("\\b(ii|iii|iv)\\b", true),
            ("\\s(\\d)\\s*$", true)
        ]
        for (pattern, ownWord) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let found = regex.firstMatch(in: lowered, range: NSRange(lowered.startIndex..., in: lowered)),
                  let whole = Range(found.range, in: lowered),
                  let group = Range(found.range(at: 1), in: lowered) else { continue }
            let token = String(lowered[group])
            if ownWord, titleWords.contains(token) { continue }
            let parsed: Int?
            switch token {
            case "ii": parsed = 2
            case "iii": parsed = 3
            case "iv": parsed = 4
            default: parsed = Int(token)
            }
            guard let number = parsed, number >= (ownWord ? 2 : 1) else { continue }
            var base = lowered
            base.replaceSubrange(whole, with: " ")
            base = base.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " :-–—,"))
            return (number, base)
        }
        return nil
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    static func similarity(_ first: String, _ second: String) -> Double {
        let a = first.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let b = second.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if a == b { return 1 }
        if a.isEmpty || b.isEmpty { return 0 }
        let left = normalized(a)
        let right = normalized(b)
        if left == right { return 0.95 }
        if left.isEmpty || right.isEmpty { return 0 }
        if left.contains(right) || right.contains(left) {
            let shorter = Double(min(left.count, right.count))
            let longer = Double(max(left.count, right.count))
            if shorter / longer >= 0.8 { return 0.85 }
        }
        let distance = levenshtein(Array(left), Array(right))
        return 1 - Double(distance) / Double(max(left.count, right.count))
    }

    /// What sites add to names: a year, season or part markers, dub and language tags.
    static func normalized(_ lowered: String) -> String {
        var text = lowered
        let patterns = [
            "\\(\\d{4}\\)",
            "\\b\\d{4}\\b",
            "\\b(temporada|season)\\s*\\d+\\b",
            "\\b\\d{1,2}(st|nd|rd|th)\\s+season\\b",
            "\\b[st]\\d{1,2}\\b",
            "\\b(part|parte)\\s*\\d+\\b",
            "\\b(latino|castellano|subtitulado|sub\\s*espa(ñ|n)ol|espa(ñ|n)ol|dual|vose|vostfr|subbed|dubbed)\\b",
            "[:\\-–—]"
        ]
        for pattern in patterns {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    // MARK: - Streams

    /// The links worth showing: http(s) only and none with DRM (as on Android), each address
    /// once (big extensions find one through several servers), by quality, 4K first and the
    /// extension's order within one. What was left out is counted, for the log.
    struct Usable {
        var links: [(link: [String: Any], label: String?)] = []
        var notHTTP = 0
        var drm = 0
        var duplicates = 0
    }

    static func usable(_ result: Links) -> Usable {
        var usable = Usable()
        var seen = Set<String>()
        for (index, link) in result.links.enumerated() {
            guard let url = (link["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  url.hasPrefix("http://") || url.hasPrefix("https://") else {
                usable.notHTTP += 1
                continue
            }
            if let drm = link["drm"], !(drm is NSNull) {
                usable.drm += 1
                continue
            }
            guard seen.insert(url).inserted else {
                usable.duplicates += 1
                continue
            }
            usable.links.append((link: link, label: index < result.labels.count ? result.labels[index] : nil))
        }
        usable.links = usable.links.enumerated().sorted { first, second in
            let (a, b) = (qualityRank(first.element.link), qualityRank(second.element.link))
            return a != b ? a > b : first.offset < second.offset
        }.map { $0.element }
        return usable
    }

    /// A link's quality to sort by: CloudStream's number, none (-1) for "unknown" and "auto".
    static func qualityRank(_ link: [String: Any]) -> Int {
        guard let value = (link["quality"] as? NSNumber)?.intValue, value > 0, value != 400 else { return -1 }
        return value
    }

    /// The extension's links as streams (through the plugins' stream decoder): name, source,
    /// quality, the headers (Referer included) the player sends, the subtitles.
    static func streams(_ result: Links, scraper: PluginScraperRecord) -> [NuvioStream] {
        streams(usable(result), subtitles: result.subtitles, scraper: scraper)
    }

    static func streams(_ usable: Usable, subtitles: [[String: Any]], scraper: PluginScraperRecord) -> [NuvioStream] {
        let subtitleObjects: [[String: Any]] = subtitles.compactMap { subtitle in
            guard let url = subtitle["url"] as? String, !url.isEmpty else { return nil }
            return ["url": url, "lang": (subtitle["lang"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown"]
        }
        var objects: [[String: Any]] = []
        for (link, dub) in usable.links {
            guard let url = (link["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            var object: [String: Any] = ["url": url]
            let name = (link["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let source = (link["source"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            var label = name ?? source ?? scraper.name
            if let dub, !dub.isEmpty {
                label += " [\(dub)]"
            }
            object["name"] = label
            if let source, source != name { object["title"] = source }
            if let quality = qualityLabel((link["quality"] as? NSNumber)?.intValue) { object["quality"] = quality }
            var headers: [String: Any] = (link["headers"] as? [String: Any]) ?? [:]
            if let referer = link["referer"] as? String, !referer.isEmpty, headers["Referer"] == nil {
                headers["Referer"] = referer
            }
            if !headers.isEmpty { object["headers"] = headers }
            if !subtitleObjects.isEmpty { object["subtitles"] = subtitleObjects }
            objects.append(object)
        }
        return PluginStreamDiscovery.streams(from: objects, providerName: scraper.name, scraperID: scraper.id, logo: scraper.logo)
    }

    /// The CloudStream log's account of an extension's links: how many it found, which were
    /// left out and why, how its calls ended, and per link its quality, type, server and the
    /// headers it needs, to tell why one doesn't play.
    static func logLinks(_ result: Links, usable: Usable, scraper: PluginScraperRecord) {
        var left: [String] = []
        if usable.notHTTP > 0 { left.append("\(usable.notHTTP) not http") }
        if usable.drm > 0 { left.append("\(usable.drm) DRM") }
        if usable.duplicates > 0 { left.append("\(usable.duplicates) duplicate\(usable.duplicates == 1 ? "" : "s")") }
        var line = "\(scraper.name): links: \(result.links.count) from the extension, \(usable.links.count) kept"
        if !left.isEmpty { line += " (\(left.joined(separator: ", ")))" }
        if !result.notes.isEmpty { line += " · " + result.notes.joined(separator: " · ") }
        CS3Log.shared.add(line, scraperID: scraper.id)
        for (link, _) in usable.links.prefix(maxLoggedLinks) {
            CS3Log.shared.add("  " + describe(link), scraperID: scraper.id)
        }
        if usable.links.count > maxLoggedLinks {
            CS3Log.shared.add("  … and \(usable.links.count - maxLoggedLinks) more", scraperID: scraper.id)
        }
    }

    static let maxLoggedLinks = 25

    /// "1080p · M3U8 · megacloud.blog · Referer megacloud.blog · headers Origin, User-Agent".
    static func describe(_ link: [String: Any]) -> String {
        var parts: [String] = [qualityLabel((link["quality"] as? NSNumber)?.intValue) ?? "?"]
        if let type = link["type"] as? String, !type.isEmpty { parts.append(type) }
        let url = (link["url"] as? String).flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        parts.append(url?.host ?? "no server")
        if let referer = link["referer"] as? String, !referer.isEmpty {
            parts.append("Referer " + (URL(string: referer)?.host ?? referer))
        }
        let headers = ((link["headers"] as? [String: Any]) ?? [:]).keys.filter { $0.caseInsensitiveCompare("Referer") != .orderedSame }.sorted()
        if !headers.isEmpty { parts.append("headers " + headers.joined(separator: ", ")) }
        if let source = link["source"] as? String, !source.isEmpty { parts.append("“\(source)”") }
        return parts.joined(separator: " · ")
    }

    /// CloudStream's quality number as text (`Qualities.getStringByInt`): 2160 is 4K, its
    /// "unknown" (400) and "auto" (0) say nothing.
    static func qualityLabel(_ value: Int?) -> String? {
        guard let value, value > 0, value != 400 else { return nil }
        if value == 2160 { return "4K" }
        if value == 1440 { return "1440p" }
        return "\(value)p"
    }
}

/// A search or main-page item.
struct CS3SearchItem: Sendable {
    let name: String
    let url: String
    let type: String?
    let year: Int?

    init?(_ object: [String: Any]) {
        guard let name = object["name"] as? String, let url = object["url"] as? String, !url.isEmpty else { return nil }
        self.name = name
        self.url = url
        type = object["type"] as? String
        year = (object["year"] as? NSNumber)?.intValue
    }
}

/// Which page an extension's search found for a title (or a series' season), for a day: the
/// next episode doesn't search again. A search that found nothing is remembered for half an
/// hour, so a site without the title isn't asked for all its names at every episode.
actor CS3MatchCache {
    static let shared = CS3MatchCache()
    static let missLifetime: TimeInterval = 30 * 60

    enum Lookup: Sendable {
        case found(CS3Streams.Match)
        case missed(minutesAgo: Int)
    }

    private var entries: [String: (expires: Date, match: CS3Streams.Match?)] = [:]

    func get(_ key: String) -> Lookup? {
        guard let entry = entries[key], entry.expires > Date() else { return nil }
        if let match = entry.match { return .found(match) }
        let age = Self.missLifetime - entry.expires.timeIntervalSinceNow
        return .missed(minutesAgo: max(0, Int(age / 60)))
    }

    func set(_ key: String, _ match: CS3Streams.Match) {
        store(key, match, lifetime: 24 * 3600)
    }

    func setMissed(_ key: String) {
        store(key, nil, lifetime: Self.missLifetime)
    }

    private func store(_ key: String, _ match: CS3Streams.Match?, lifetime: TimeInterval) {
        if entries.count > 500 { entries = entries.filter { $0.value.expires > Date() } }
        entries[key] = (Date().addingTimeInterval(lifetime), match)
    }
}

/// A title's names to search for and its year: TMDB's (in the extension's language, English,
/// the original, the alternative Latin-script titles), or Cinemeta's name without a TMDB key.
struct CS3Titles: Sendable {
    var names: [String]
    var year: Int?
    /// A series' seasons by number (specials left out): how many episodes, the year it aired.
    var seasons: [Int: Season] = [:]

    struct Season: Sendable, Equatable {
        var episodes: Int
        var year: Int?
    }

    static func lookup(tmdbID: String?, imdbID: String?, isMovie: Bool, language: String?) async -> CS3Titles? {
        if let tmdbID, let key = TmdbDetailsService.currentApiKey, !key.isEmpty,
           let titles = await tmdb(id: tmdbID, isMovie: isMovie, language: language, key: key) {
            return titles
        }
        if let imdbID { return await cinemeta(imdbID: imdbID, isMovie: isMovie) }
        return nil
    }

    private static func tmdb(id: String, isMovie: Bool, language: String?, key: String) async -> CS3Titles? {
        let media = isMovie ? "movie" : "tv"
        var components = URLComponents(string: "https://api.themoviedb.org/3/\(media)/\(id)")
        components?.queryItems = [
            URLQueryItem(name: "api_key", value: key),
            URLQueryItem(name: "language", value: "en-US"),
            URLQueryItem(name: "append_to_response", value: "alternative_titles,translations")
        ]
        guard let url = components?.url, let json = await fetchJSON(url) else { return nil }
        let english = (json[isMovie ? "title" : "name"] as? String) ?? ""
        let original = (json[isMovie ? "original_title" : "original_name"] as? String) ?? ""
        let date = (json[isMovie ? "release_date" : "first_air_date"] as? String) ?? ""
        var localized: String?
        let code = language?.lowercased().split(separator: "-").first.map(String.init)
        if let code, code != "en",
           let translations = (json["translations"] as? [String: Any])?["translations"] as? [Any] {
            for raw in translations {
                guard let entry = raw as? [String: Any], (entry["iso_639_1"] as? String)?.lowercased() == code,
                      let data = entry["data"] as? [String: Any],
                      let title = (data[isMovie ? "title" : "name"] as? String), !title.isEmpty else { continue }
                localized = title
                break
            }
        }
        let alternativeRoot = json["alternative_titles"] as? [String: Any]
        let alternatives = ((alternativeRoot?["titles"] ?? alternativeRoot?["results"]) as? [Any] ?? [])
            .compactMap { ($0 as? [String: Any])?["title"] as? String }
            .filter(isLatinScript)
        var names: [String] = []
        func add(_ name: String?) {
            guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
            names.append(name)
        }
        add(localized)
        add(english)
        add(original)
        for alternative in alternatives.prefix(CS3Streams.maxAlternativeTitles) { add(alternative) }
        guard !names.isEmpty else { return nil }
        let seasons = isMovie ? [:] : tmdbSeasons(json["seasons"] as? [Any] ?? [])
        return CS3Titles(names: names, year: Int(date.prefix(4)), seasons: seasons)
    }

    /// TMDB's `seasons` of a series: the number, its episode count and air date.
    static func tmdbSeasons(_ list: [Any]) -> [Int: Season] {
        var seasons: [Int: Season] = [:]
        for raw in list {
            guard let entry = raw as? [String: Any],
                  let number = (entry["season_number"] as? NSNumber)?.intValue, number > 0,
                  let episodes = (entry["episode_count"] as? NSNumber)?.intValue else { continue }
            let year = (entry["air_date"] as? String).flatMap { Int($0.prefix(4)) }
            seasons[number] = Season(episodes: episodes, year: year)
        }
        return seasons
    }

    private static func cinemeta(imdbID: String, isMovie: Bool) async -> CS3Titles? {
        guard let url = URL(string: "https://v3-cinemeta.strem.io/meta/\(isMovie ? "movie" : "series")/\(imdbID).json"),
              let json = await fetchJSON(url),
              let meta = json["meta"] as? [String: Any],
              let name = meta["name"] as? String, !name.isEmpty else { return nil }
        let yearText = (meta["year"] as? String) ?? (meta["releaseInfo"] as? String) ?? ""
        let seasons = isMovie ? [:] : cinemetaSeasons(meta["videos"] as? [Any] ?? [])
        return CS3Titles(names: [name], year: Int(yearText.prefix(4)), seasons: seasons)
    }

    /// Cinemeta's episodes counted by season, each with the year its first one aired.
    static func cinemetaSeasons(_ videos: [Any]) -> [Int: Season] {
        var seasons: [Int: Season] = [:]
        for raw in videos {
            guard let video = raw as? [String: Any],
                  let number = (video["season"] as? NSNumber)?.intValue, number > 0 else { continue }
            let year = ((video["released"] as? String) ?? (video["firstAired"] as? String)).flatMap { Int($0.prefix(4)) }
            var season = seasons[number] ?? Season(episodes: 0, year: nil)
            season.episodes += 1
            if let year { season.year = min(season.year ?? year, year) }
            seasons[number] = season
        }
        return seasons
    }

    private static func fetchJSON(_ url: URL) async -> [String: Any]? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Mostly Latin letters: other scripts waste searches on the sites most extensions read.
    static func isLatinScript(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return true }
        let latin = letters.filter { $0.value < 0x0250 || (0x1E00...0x1EFF).contains($0.value) }
        return Double(latin.count) / Double(letters.count) >= 0.7
    }
}
