import Foundation

/// Every tracker integration in Nuvio that supports personal 1–10 title ratings.
enum RatingTracker: String, CaseIterable, Identifiable, Hashable, Sendable {
    case trakt
    case simkl
    case mdblist
    case wetrakr
    case anilist
    case mal
    case kitsu

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .trakt: return "Trakt"
        case .simkl: return "Simkl"
        case .mdblist: return "MDBList"
        case .wetrakr: return "WeTrakr"
        case .anilist: return "AniList"
        case .mal: return "MyAnimeList"
        case .kitsu: return "Kitsu"
        }
    }
}

/// Pure snapshot of login state and title eligibility for each rating-capable tracker.
struct TrackerRatingAvailabilityInput: Equatable, Sendable {
    let isTraktLoggedIn: Bool
    let canRateTrakt: Bool
    let isSimklLoggedIn: Bool
    let canRateSimkl: Bool
    let isMdbListLoggedIn: Bool
    let canRateMdbList: Bool
    let isWeTrakrLoggedIn: Bool
    let canRateWeTrakr: Bool
    let isAniListLoggedIn: Bool
    let aniListEntryID: Int?
    let isMALLoggedIn: Bool
    let malID: Int?
    let isKitsuLoggedIn: Bool
    let kitsuID: Int?

    var availableTrackers: [RatingTracker] {
        var result: [RatingTracker] = []
        if isTraktLoggedIn && canRateTrakt { result.append(.trakt) }
        if isSimklLoggedIn && canRateSimkl { result.append(.simkl) }
        if isMdbListLoggedIn && canRateMdbList { result.append(.mdblist) }
        if isWeTrakrLoggedIn && canRateWeTrakr { result.append(.wetrakr) }
        if isAniListLoggedIn, let aniListEntryID, aniListEntryID > 0 { result.append(.anilist) }
        if isMALLoggedIn, let malID, malID > 0 { result.append(.mal) }
        if isKitsuLoggedIn, let kitsuID, kitsuID > 0 { result.append(.kitsu) }
        return result
    }
}

/// Coordinates rating availability, reading, and writing across all supported trackers.
@MainActor
enum TrackerRatingsService {
    static func availableTrackers(
        meta: NuvioMeta,
        libraryMeta: NuvioMeta? = nil,
        aniListEntryID: Int?,
        malID: Int?,
        kitsuID: Int?
    ) -> [RatingTracker] {
        let resolvedMeta = libraryMeta ?? meta
        return TrackerRatingAvailabilityInput(
            isTraktLoggedIn: TraktAuthStore.isAuthenticated,
            canRateTrakt: TraktRatingsService.canRate(resolvedMeta),
            isSimklLoggedIn: SimklRuntimeSession.authenticatedState() != nil,
            canRateSimkl: SimklRatingsService.canRate(resolvedMeta) || SimklRatingsService.canRate(meta),
            isMdbListLoggedIn: MdbListRuntimeSession.isAuthenticated(),
            canRateMdbList: MdbListRatingsService.canRate(resolvedMeta),
            isWeTrakrLoggedIn: WeTrakrRuntimeSession.isAuthenticated(),
            canRateWeTrakr: WeTrakrRatingsService.canRate(resolvedMeta),
            isAniListLoggedIn: AniListAccount.isLoggedIn,
            aniListEntryID: aniListEntryID,
            isMALLoggedIn: MALAccount.isLoggedIn,
            malID: malID,
            isKitsuLoggedIn: KitsuAccount.isLoggedIn,
            kitsuID: kitsuID
        ).availableTrackers
    }

    static func fetchRatings(
        trackers: [RatingTracker],
        meta: NuvioMeta,
        libraryMeta: NuvioMeta?,
        aniListEntryID: Int?,
        malID: Int?,
        kitsuID: Int?,
        malStatus: MALAccount.ListStatus?,
        kitsuEntry: KitsuAccount.Entry?
    ) async -> [RatingTracker: Int] {
        let resolvedMeta = libraryMeta ?? meta
        let simklMeta = SimklRatingsService.canRate(resolvedMeta) ? resolvedMeta : meta

        var ratings: [RatingTracker: Int] = [:]

        await withTaskGroup(of: (RatingTracker, Int?).self) { group in
            for tracker in trackers {
                switch tracker {
                case .trakt:
                    group.addTask {
                        (.trakt, await TraktRatingsService.fetchRating(for: resolvedMeta))
                    }
                case .simkl:
                    group.addTask {
                        (.simkl, await SimklRatingsService.fetchRating(for: simklMeta))
                    }
                case .mdblist:
                    group.addTask {
                        (.mdblist, await MdbListRatingsService.fetchRating(for: resolvedMeta))
                    }
                case .wetrakr:
                    group.addTask {
                        (.wetrakr, await WeTrakrRatingsService.fetchRating(for: resolvedMeta))
                    }
                case .anilist:
                    if let aniListEntryID, aniListEntryID > 0 {
                        if let score = AniListAccount.entry(for: aniListEntryID)?.score, score > 0 {
                            ratings[.anilist] = scaledScore(fromAniList: score)
                        }
                    }
                case .mal:
                    if let malStatus {
                        if malStatus.score > 0 {
                            ratings[.mal] = malStatus.score
                        }
                    } else if let malID, malID > 0 {
                        group.addTask {
                            let status = await MALAccount.listStatus(mal: malID)
                            let score = status?.score ?? 0
                            return (.mal, score > 0 ? score : nil)
                        }
                    }
                case .kitsu:
                    if let kitsuEntry {
                        if let ratingTwenty = kitsuEntry.rating, ratingTwenty > 0 {
                            ratings[.kitsu] = max(1, min(10, ratingTwenty / 2))
                        }
                    } else if let kitsuID, kitsuID > 0 {
                        group.addTask {
                            let entry = await KitsuAccount.entry(kitsu: kitsuID)
                            let ratingTwenty = entry?.rating ?? 0
                            return (.kitsu, ratingTwenty > 0 ? max(1, min(10, ratingTwenty / 2)) : nil)
                        }
                    }
                }
            }

            for await (tracker, value) in group {
                if let value, (1...10).contains(value) {
                    ratings[tracker] = value
                }
            }
        }

        return ratings
    }

    struct WriteOutcome: Equatable, Sendable {
        let succeeded: Bool
        let errorMessage: String?
    }

    static func setRating(
        _ rating: Int?,
        for tracker: RatingTracker,
        meta: NuvioMeta,
        libraryMeta: NuvioMeta?,
        aniListEntryID: Int?,
        malID: Int?,
        kitsuID: Int?,
        kitsuEntry: KitsuAccount.Entry?
    ) async -> Bool {
        await submitRating(
            rating,
            for: tracker,
            meta: meta,
            libraryMeta: libraryMeta,
            aniListEntryID: aniListEntryID,
            malID: malID,
            kitsuID: kitsuID,
            kitsuEntry: kitsuEntry
        ).succeeded
    }

    static func submitRating(
        _ rating: Int?,
        for tracker: RatingTracker,
        meta: NuvioMeta,
        libraryMeta: NuvioMeta?,
        aniListEntryID: Int?,
        malID: Int?,
        kitsuID: Int?,
        kitsuEntry: KitsuAccount.Entry?
    ) async -> WriteOutcome {
        let resolvedMeta = libraryMeta ?? meta
        switch tracker {
        case .trakt:
            let ok = await TraktRatingsService.setRating(resolvedMeta, rating: rating)
            return WriteOutcome(succeeded: ok, errorMessage: ok ? nil : "Trakt rejected the rating.")
        case .simkl:
            let simklMeta = SimklRatingsService.canRate(resolvedMeta) ? resolvedMeta : meta
            let ok = await SimklRatingsService.setRating(simklMeta, rating: rating)
            return WriteOutcome(succeeded: ok, errorMessage: ok ? nil : "Simkl rejected the rating.")
        case .mdblist:
            let ok = await MdbListRatingsService.setRating(resolvedMeta, rating: rating)
            return WriteOutcome(succeeded: ok, errorMessage: ok ? nil : "MDBList rejected the rating.")
        case .wetrakr:
            let result = await WeTrakrRatingsService.submitRating(resolvedMeta, rating: rating)
            return WriteOutcome(succeeded: result.succeeded, errorMessage: result.errorMessage)
        case .anilist:
            guard let aniListEntryID, aniListEntryID > 0 else {
                return WriteOutcome(succeeded: false, errorMessage: "Missing AniList entry.")
            }
            let ok = await AniListAccount.setScore((rating ?? 0) * 10, entryID: aniListEntryID)
            return WriteOutcome(succeeded: ok, errorMessage: ok ? nil : "AniList rejected the score.")
        case .mal:
            guard let malID, malID > 0 else {
                return WriteOutcome(succeeded: false, errorMessage: "Missing MyAnimeList entry.")
            }
            let ok = await MALAccount.setScore(rating ?? 0, mal: malID)
            return WriteOutcome(succeeded: ok, errorMessage: ok ? nil : "MyAnimeList rejected the score.")
        case .kitsu:
            guard let kitsuID, kitsuID > 0 else {
                return WriteOutcome(succeeded: false, errorMessage: "Missing Kitsu entry.")
            }
            let ok = await KitsuAccount.setScore(rating ?? 0, kitsu: kitsuID, current: kitsuEntry)
            return WriteOutcome(succeeded: ok, errorMessage: ok ? nil : "Kitsu rejected the score.")
        }
    }

    static func scaledScore(fromAniList rawScore: Double) -> Int? {
        guard rawScore.isFinite, rawScore > 0 else { return nil }
        return max(1, min(10, Int((rawScore / 10.0).rounded())))
    }

    // MARK: - Formatting

    static func buttonTitle(for availableTrackers: [RatingTracker], ratings: [RatingTracker: Int]) -> String {
        let ratedValues = availableTrackers.compactMap { ratings[$0] }
        guard let first = ratedValues.first else {
            return L10n.string("details_rate", fallback: "Rate")
        }
        if Set(ratedValues).count == 1 {
            return "\(first)/10"
        }
        return L10n.format("details_rated_count", fallback: "%d Rated", ratedValues.count)
    }

    static func buttonAccessibilityLabel(for availableTrackers: [RatingTracker], ratings: [RatingTracker: Int]) -> String {
        let ratedPairs = availableTrackers.compactMap { tracker in
            ratings[tracker].map { (tracker, $0) }
        }
        guard !ratedPairs.isEmpty else {
            if availableTrackers.count == 1, let only = availableTrackers.first {
                return "Rate on \(only.displayName)"
            }
            return L10n.string("details_rate", fallback: "Rate")
        }
        if ratedPairs.count == 1, let only = ratedPairs.first {
            return "\(only.0.displayName) rating \(only.1) out of 10"
        }
        return ratedPairs.map { "\($0.0.displayName) \($0.1) out of 10" }.joined(separator: ", ")
    }

    static func trackerRowLabel(for tracker: RatingTracker, rating: Int?) -> String {
        guard let rating else { return tracker.displayName }
        return "\(tracker.displayName) · \(rating)/10"
    }
}
