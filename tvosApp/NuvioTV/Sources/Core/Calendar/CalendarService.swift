import Foundation

enum CalendarLoadError: Error, Equatable, Sendable {
    case tmdbNotConfigured
    case invalidApiKey
    /// No title got an answer: no connection, or TMDB is down.
    case unreachable
}

/// Notices when requests stop getting through, so a calendar of hundreds of
/// titles doesn't wait for each one to time out.
actor CalendarConnection {
    static let failuresBeforeGivingUp = 8
    private var failuresInARow = 0
    var isDown: Bool { failuresInARow >= Self.failuresBeforeGivingUp }

    /// Any answer counts, also an error page; only a dead connection doesn't.
    func note(_ error: Error?) {
        failuresInARow = error is URLError ? failuresInARow + 1 : 0
    }
}

/// Loads the calendar for manual follows and automatic watch sources.
///
/// Read-only: it never changes follows, watched state or sync. A failure
/// for one title does not stop the others: it keeps what the last calendar
/// had for it, or is recorded as skipped. A missing or rejected TMDB key, or
/// no title getting an answer at all, fails the whole load. Titles with
/// nothing in the period are simply absent.
struct CalendarService: Sendable {
    typealias IdResolver = @Sendable (CalendarItem) async -> Int?

    let client: CalendarTmdb.Client
    let resolveTmdbId: IdResolver
    var maxConcurrent: Int
    var region: String
    /// Broadcast times for anime (AniList); nil leaves TMDB dates as they are.
    var animeTimes: CalendarAnimeTimes?
    /// Anime straight from AniList (calendar option); nil leaves AniList titles to TMDB.
    var aniList: CalendarAniList?
    /// TMDB's last answers; nil asks for every title.
    var titles: CalendarTitleCache?

    init(client: CalendarTmdb.Client, maxConcurrent: Int = 6, region: String,
         animeTimes: CalendarAnimeTimes? = nil, aniList: CalendarAniList? = nil, titles: CalendarTitleCache? = nil,
         resolveTmdbId: @escaping IdResolver) {
        self.client = client
        self.resolveTmdbId = resolveTmdbId
        self.maxConcurrent = max(1, maxConcurrent)
        self.region = region
        self.animeTimes = animeTimes
        self.aniList = aniList
        self.titles = titles
    }

    enum Outcome: Sendable {
        /// `missingSeasons`: their pages got no answer.
        case entries([CalendarEntry], resolvedItem: CalendarItem, missingSeasons: Set<Int>)
        case skipped(CalendarSkipReason)
        /// TMDB didn't answer; the title may well have something on.
        case unanswered(String)
        case authFailure
    }

    /// - Parameter refreshAll: asks TMDB for every title, also those asked for
    ///   a moment ago (the Refresh button).
    func load(
        items: [CalendarItem],
        first: CalendarDay,
        last: CalendarDay,
        manualFollowItemIDs: Set<String>? = nil,
        automaticFollowItemIDs: Set<String> = [],
        previous: CalendarResult? = nil,
        refreshAll: Bool = false
    ) async throws -> CalendarResult {
        guard !client.apiKey.isEmpty else { throw CalendarLoadError.tmdbNotConfigured }

        // AniList series go to AniList itself when that option is on, not to TMDB.
        // Movies released more than a year before the period cannot have a
        // release inside it; don't spend a request on each of them.
        let (aniListFollows, items) = (
            aniList == nil ? [] : items.filter(CalendarAniList.handles),
            items.filter { item in
                if aniList != nil, CalendarAniList.handles(item) { return false }
                guard item.kind == .movie, let year = item.year else { return true }
                return year >= first.year - 1
            }
        )

        // 1. Resolve ids, then drop duplicates (the same title saved twice
        //    under different ids).
        let lastKnown = LastCalendar(previous, first: first, last: last)
        let resolutions = await concurrentMap(items) { item -> (CalendarItem, Int?) in
            let known = lastKnown.tmdbIDs[item.sourceIdentityKey]
            // An id doesn't change; looking it up is a request for IMDb ones.
            if titles != nil, !refreshAll, let known { return (item, known) }
            return (item, await resolveTmdbId(item) ?? known)
        }

        var skipped: [CalendarSkippedItem] = []
        var targets: [(item: CalendarItem, tmdbId: Int, key: String)] = []
        var seenTargets = Set<String>()
        var manualFollowKeys = Set<String>()
        var manualFollowItems: [String: CalendarItem] = [:]
        var automaticFollowItems: [String: CalendarItem] = [:]
        for (item, tmdbId) in resolutions {
            let isManualFollow = manualFollowItemIDs?.contains(item.sourceIdentityKey) ?? true
            let isAutomaticFollow = automaticFollowItemIDs.contains(item.sourceIdentityKey)
            guard let tmdbId else {
                if isManualFollow {
                    skipped.append(CalendarSkippedItem(item: item, reason: .unsupportedId))
                }
                continue
            }
            let key = "\(item.kind.rawValue):\(tmdbId)"
            if seenTargets.insert(key).inserted {
                targets.append((item, tmdbId, key))
            }
            if isManualFollow {
                manualFollowKeys.insert(key)
                if manualFollowItems[key] == nil { manualFollowItems[key] = item }
            }
            if isAutomaticFollow, automaticFollowItems[key] == nil {
                automaticFollowItems[key] = item
            }
        }

        // 2. Fetch episodes / releases inside the period.
        let connection = CalendarConnection()
        let outcomes = await concurrentMap(targets) { target in
            (target, await fetch(
                item: target.item, tmdbId: target.tmdbId, first: first, last: last, connection: connection,
                refresh: refreshAll
            ))
        }
        await titles?.flush()
        // An id TMDB didn't resolve looks the same as no connection: when
        // nothing at all was answered, ask whether TMDB is there.
        let nothingAnswered = outcomes.allSatisfy { if case .unanswered = $0.1 { return true } else { return false } }
        if nothingAnswered, !items.isEmpty {
            do {
                try await client.ping()
            } catch {
                if Self.isAuthError(error) { throw CalendarLoadError.invalidApiKey }
                if CalendarTmdbError.isMissingAnswer(error) { throw CalendarLoadError.unreachable }
            }
        }

        var entries: [CalendarEntry] = []
        var unansweredCount = 0
        for (target, outcome) in outcomes {
            switch outcome {
            case .entries(let found, let resolvedItem, let missingSeasons):
                entries.append(contentsOf: found)
                if !missingSeasons.isEmpty {
                    unansweredCount += 1
                    let ids = Set(found.map(\.id))
                    entries += (lastKnown.entries[target.key] ?? []).filter { entry in
                        entry.seasonNumber.map(missingSeasons.contains) == true && !ids.contains(entry.id)
                    }
                }
                if manualFollowItems[target.key] != nil { manualFollowItems[target.key] = resolvedItem }
                if automaticFollowItems[target.key] != nil { automaticFollowItems[target.key] = resolvedItem }
            case .skipped(let reason):
                if manualFollowKeys.contains(target.key) {
                    skipped.append(CalendarSkippedItem(item: manualFollowItems[target.key] ?? target.item, reason: reason))
                }
            case .unanswered(let reason):
                unansweredCount += 1
                let kept = lastKnown.entries[target.key] ?? []
                entries.append(contentsOf: kept)
                if let known = lastKnown.items[target.key] {
                    if manualFollowItems[target.key] != nil { manualFollowItems[target.key] = known }
                    if automaticFollowItems[target.key] != nil { automaticFollowItems[target.key] = known }
                }
                // Also a title followed automatically: it would be missing
                // without a word.
                if kept.isEmpty {
                    skipped.append(CalendarSkippedItem(
                        item: manualFollowItems[target.key] ?? target.item, reason: .failed(reason)
                    ))
                }
            case .authFailure:
                throw CalendarLoadError.invalidApiKey
            }
        }

        if let animeTimes, entries.contains(where: \.isAnime) {
            var imdbByTmdb: [Int: String] = [:]
            for target in targets where target.item.kind == .series && target.item.id.hasPrefix("tt") {
                imdbByTmdb[target.tmdbId] = String(target.item.id.prefix { $0 != ":" })
            }
            entries = await animeTimes.apply(
                to: entries, imdbByTmdb: imdbByTmdb, first: first, last: last,
                tvdbID: { [client, titles] tmdb in
                    if let known = await titles?.externalIds(tmdbShow: tmdb) { return known.tvdbId }
                    return try? await client.externalIds(tmdbId: tmdb, kind: .series).tvdbId
                },
                previous: lastKnown.byID
            )
        }

        if let aniList {
            let shows = targets.filter { $0.item.kind == .series }.map { target in
                (tmdb: target.tmdbId, imdb: NuvioMeta.canonicalImdbID(from: target.item.imdbId ?? target.item.id))
            }
            let covered = await CalendarAniList.covered(shows: shows, cache: animeTimes?.cache ?? .shared)
            let found = await aniList.load(followed: aniListFollows, covered: covered, first: first, last: last)
            entries += found.entries
            if found.failed {
                unansweredCount += 1
                entries += lastKnown.byID.values.filter(\.isFromAniList).sorted { $0.id < $1.id }
            }
            for item in aniListFollows {
                let isManualFollow = manualFollowItemIDs?.contains(item.sourceIdentityKey) ?? true
                let isAutomaticFollow = automaticFollowItemIDs.contains(item.sourceIdentityKey)
                if found.failed {
                    if let key = lastKnown.keys[item.sourceIdentityKey] {
                        let known = lastKnown.items[key] ?? item
                        if isManualFollow {
                            manualFollowKeys.insert(key)
                            if manualFollowItems[key] == nil { manualFollowItems[key] = known }
                        }
                        if isAutomaticFollow, automaticFollowItems[key] == nil { automaticFollowItems[key] = known }
                    } else if isManualFollow {
                        skipped.append(CalendarSkippedItem(item: item, reason: .failed("AniList didn't answer")))
                    }
                    continue
                }
                guard let key = found.followKeys[item.id] else { continue }
                var item = item
                if let title = found.titles[item.id] {
                    item.name = CalendarText.readableLibraryTitle(item.name) ?? title.name
                    item.posterURL = item.posterURL ?? title.posterURL
                }
                if isManualFollow {
                    manualFollowKeys.insert(key)
                    if manualFollowItems[key] == nil { manualFollowItems[key] = item }
                }
                if isAutomaticFollow, automaticFollowItems[key] == nil {
                    automaticFollowItems[key] = item
                }
            }
        }

        return CalendarResult(
            firstDay: first,
            lastDay: last,
            days: CalendarBuilder.groupByDay(entries),
            skipped: skipped,
            manualFollowKeys: manualFollowKeys,
            manualFollowItems: manualFollowItems,
            automaticFollowItems: automaticFollowItems,
            unansweredCount: unansweredCount > 0 ? unansweredCount : nil
        )
    }

    /// What the last calendar knew, to fall back on.
    private struct LastCalendar: Sendable {
        /// Its entries in the period now loaded, by title ("series:1396").
        var entries: [String: [CalendarEntry]] = [:]
        var byID: [String: CalendarEntry] = [:]
        /// The followed titles by the same key, and that key by library item.
        var items: [String: CalendarItem] = [:]
        var keys: [String: String] = [:]
        /// TMDB ids by library item.
        var tmdbIDs: [String: Int] = [:]

        init(_ result: CalendarResult?, first: CalendarDay, last: CalendarDay) {
            guard let result else { return }
            for entry in result.allEntries where entry.date >= first && entry.date <= last {
                entries["\(entry.kind.rawValue):\(entry.tmdbId)", default: []].append(entry)
                byID[entry.id] = entry
            }
            items = result.manualFollowItems.merging(result.automaticFollowItems) { first, _ in first }
            for follows in [result.manualFollowItems, result.automaticFollowItems] {
                for (key, item) in follows {
                    keys[item.sourceIdentityKey] = key
                    guard let id = Int(key.drop { $0 != ":" }.dropFirst()), id > 0 else { continue }
                    tmdbIDs[item.sourceIdentityKey] = id
                }
            }
        }
    }

    func fetch(
        item: CalendarItem, tmdbId: Int, first: CalendarDay, last: CalendarDay, connection: CalendarConnection? = nil,
        refresh: Bool = true
    ) async -> Outcome {
        let key = "\(item.kind.rawValue):\(tmdbId)"
        if !refresh, let title = await titles?.title(
            key, language: client.language, region: region, first: first, last: last
        ), let outcome = outcome(of: title, item: item, tmdbId: tmdbId, first: first, last: last) {
            return outcome
        }
        if let connection, await connection.isDown { return .unanswered(Self.describe(URLError(.cannotConnectToHost))) }
        do {
            let outcome = try await request(item: item, tmdbId: tmdbId, first: first, last: last)
            await connection?.note(nil)
            return outcome
        } catch {
            await connection?.note(error)
            if Self.isAuthError(error) { return .authFailure }
            if error as? CalendarTmdbError == .notFound { await titles?.remove(key) }
            let reason = Self.describe(error)
            return CalendarTmdbError.isMissingAnswer(error) ? .unanswered(reason) : .skipped(.failed(reason))
        }
    }

    private func request(item: CalendarItem, tmdbId: Int, first: CalendarDay, last: CalendarDay) async throws -> Outcome {
        var title = CalendarTitleCache.Title()
        var missingSeasons = Set<Int>()
        switch item.kind {
        case .series:
            let details = try await client.tvDetails(tmdbId)
            title.show = details
            for number in CalendarBuilder.seasonsToFetch(for: details, first: first, last: last) {
                title.seasons.insert(number)
                do {
                    title.episodes += try await client.season(tmdbId, number: number).episodes ?? []
                } catch {
                    if Self.isAuthError(error) { return .authFailure }
                    if CalendarTmdbError.isMissingAnswer(error) { missingSeasons.insert(number) }
                    // A missing season page should not hide the rest;
                    // fall back to the episodes the show page names.
                    for known in [details.lastEpisodeToAir, details.nextEpisodeToAir].compactMap({ $0 })
                    where known.seasonNumber == number {
                        title.episodes.append(known)
                    }
                }
            }
        case .movie:
            title.movie = try await client.movieDetails(tmdbId)
        }
        // Incomplete, it is asked for again next time.
        if missingSeasons.isEmpty {
            await titles?.set(
                "\(item.kind.rawValue):\(tmdbId)", title, language: client.language, region: region, first: first
            )
        }
        return outcome(of: title, item: item, tmdbId: tmdbId, first: first, last: last, missingSeasons: missingSeasons)
            ?? .skipped(.failed(Self.describe(CalendarTmdbError.decoding)))
    }

    /// nil when `title` is not of the item's kind.
    private func outcome(
        of title: CalendarTitleCache.Title, item: CalendarItem, tmdbId: Int, first: CalendarDay, last: CalendarDay,
        missingSeasons: Set<Int> = []
    ) -> Outcome? {
        switch item.kind {
        case .series:
            guard let details = title.show else { return nil }
            let resolvedItem = self.item(
                filling: item, tmdbId: tmdbId, name: details.readableName ?? details.name, posterPath: details.posterPath
            )
            return .entries(
                CalendarBuilder.episodeEntries(
                    item: resolvedItem, details: details, episodes: title.episodes, first: first, last: last
                ),
                resolvedItem: resolvedItem,
                missingSeasons: missingSeasons
            )
        case .movie:
            guard let details = title.movie else { return nil }
            let resolvedItem = self.item(
                filling: item, tmdbId: tmdbId, name: details.title, posterPath: details.posterPath
            )
            return .entries(
                CalendarBuilder.movieEntries(
                    item: resolvedItem, details: details, region: region, first: first, last: last
                ),
                resolvedItem: resolvedItem,
                missingSeasons: []
            )
        }
    }

    private func item(filling item: CalendarItem, tmdbId: Int, name: String?, posterPath: String?) -> CalendarItem {
        let existingName = CalendarText.readableLibraryTitle(item.name)
        return CalendarItem(
            id: item.id,
            kind: item.kind,
            type: item.type,
            name: existingName ?? name,
            posterURL: item.posterURL ?? CalendarTmdb.imageURL(posterPath, size: "w342")?.absoluteString,
            year: item.year,
            imdbId: item.imdbId,
            tmdbId: item.tmdbId ?? tmdbId
        )
    }

    /// Runs `transform` over `input` with at most `maxConcurrent` calls in
    /// flight, keeping the input order.
    func concurrentMap<T: Sendable, R: Sendable>(_ input: [T], _ transform: @escaping @Sendable (T) async -> R) async -> [R] {
        guard !input.isEmpty else { return [] }
        var results = [R?](repeating: nil, count: input.count)
        await withTaskGroup(of: (Int, R).self) { group in
            var next = 0
            while next < min(maxConcurrent, input.count) {
                let index = next
                group.addTask { (index, await transform(input[index])) }
                next += 1
            }
            while let finished = await group.next() {
                results[finished.0] = finished.1
                if next < input.count {
                    let index = next
                    group.addTask { (index, await transform(input[index])) }
                    next += 1
                }
            }
        }
        return results.compactMap { $0 }
    }

    static func isAuthError(_ error: Error) -> Bool {
        guard let tmdb = error as? CalendarTmdbError else { return false }
        return tmdb == .unauthorized || tmdb == .missingApiKey
    }

    static func describe(_ error: Error) -> String {
        if let tmdb = error as? CalendarTmdbError {
            switch tmdb {
            case .http(let code): return "HTTP \(code)"
            case .decoding: return "Invalid TMDB response"
            case .notFound: return "Not found on TMDB"
            case .unauthorized, .missingApiKey: return "TMDB key rejected"
            }
        }
        return error.localizedDescription
    }
}
