import AVFoundation
import Foundation

struct RecapSoundtrackTrack: Identifiable, Equatable, Sendable {
    let id: String
    let trackTitle: String
    let artist: String
    let sourceTitle: String
    let artworkURL: URL?
    let previewURL: URL?
}

/// Resolves theme/soundtrack metadata and 30-second iTunes preview clips
/// for each slide's top-watched movie, series, or Live TV broadcast.
actor RecapSoundtrackService {
    static let shared = RecapSoundtrackService()

    private let urlSession: URLSession
    private var cache: [String: RecapSoundtrackTrack] = [:]

    init(urlSession: URLSession = .shared) {
        self.urlSession = urlSession
    }

    struct TrackQuery: Equatable, Sendable {
        let slideID: String
        let title: String
        let contentId: String
        let mediaType: String
        let isLiveTV: Bool
    }

    /// Maps each Recap slide ID to the top-watched content query for that slide.
    static func slideTrackQueries(for data: YearRecapData) -> [TrackQuery] {
        var queries: [TrackQuery] = []

        let primarySeries = data.topSeries.first
        let primaryMovie = data.topMovies.first

        // Overview & Summary anchor on the #1 overall title (by watch seconds)
        let topOverallIsSeries: Bool = {
            switch (primarySeries, primaryMovie) {
            case let (s?, m?): return s.watchSeconds >= m.watchSeconds
            case (_?, nil): return true
            default: return false
            }
        }()

        if topOverallIsSeries, let s = primarySeries {
            queries.append(TrackQuery(slideID: "overview", title: s.title, contentId: s.id, mediaType: "series", isLiveTV: false))
            queries.append(TrackQuery(slideID: "summary", title: s.title, contentId: s.id, mediaType: "series", isLiveTV: false))
        } else if let m = primaryMovie {
            queries.append(TrackQuery(slideID: "overview", title: m.title, contentId: m.id, mediaType: "movie", isLiveTV: false))
            queries.append(TrackQuery(slideID: "summary", title: m.title, contentId: m.id, mediaType: "movie", isLiveTV: false))
        }

        if let s = primarySeries {
            queries.append(TrackQuery(slideID: "series", title: s.title, contentId: s.id, mediaType: "series", isLiveTV: false))
        }

        if let m = primaryMovie {
            queries.append(TrackQuery(slideID: "movies", title: m.title, contentId: m.id, mediaType: "movie", isLiveTV: false))
        }

        // Genres slide uses #2 movie or #2 series so the music changes as you swipe
        if let secondMovie = data.topMovies.dropFirst().first {
            queries.append(TrackQuery(slideID: "genres", title: secondMovie.title, contentId: secondMovie.id, mediaType: "movie", isLiveTV: false))
        } else if let secondSeries = data.topSeries.dropFirst().first {
            queries.append(TrackQuery(slideID: "genres", title: secondSeries.title, contentId: secondSeries.id, mediaType: "series", isLiveTV: false))
        } else if let m = primaryMovie {
            queries.append(TrackQuery(slideID: "genres", title: m.title, contentId: m.id, mediaType: "movie", isLiveTV: false))
        } else if let s = primarySeries {
            queries.append(TrackQuery(slideID: "genres", title: s.title, contentId: s.id, mediaType: "series", isLiveTV: false))
        }

        // Live TV slide looks up the top programme / channel theme (falling back to top VOD title)
        if let topChannel = data.topLiveChannels.first {
            let liveQueryTitle = topChannel.topProgrammeTitle ?? topChannel.name
            queries.append(TrackQuery(slideID: "liveTV", title: liveQueryTitle, contentId: topChannel.id, mediaType: "channel", isLiveTV: true))
        } else if let m = primaryMovie {
            queries.append(TrackQuery(slideID: "liveTV", title: m.title, contentId: m.id, mediaType: "movie", isLiveTV: false))
        } else if let s = primarySeries {
            queries.append(TrackQuery(slideID: "liveTV", title: s.title, contentId: s.id, mediaType: "series", isLiveTV: false))
        }

        // Cadence slide uses #2 series (or #2 movie) for variety
        if let secondSeries = data.topSeries.dropFirst().first {
            queries.append(TrackQuery(slideID: "cadence", title: secondSeries.title, contentId: secondSeries.id, mediaType: "series", isLiveTV: false))
        } else if let secondMovie = data.topMovies.dropFirst().first {
            queries.append(TrackQuery(slideID: "cadence", title: secondMovie.title, contentId: secondMovie.id, mediaType: "movie", isLiveTV: false))
        } else if let s = primarySeries {
            queries.append(TrackQuery(slideID: "cadence", title: s.title, contentId: s.id, mediaType: "series", isLiveTV: false))
        } else if let m = primaryMovie {
            queries.append(TrackQuery(slideID: "cadence", title: m.title, contentId: m.id, mediaType: "movie", isLiveTV: false))
        }

        return queries
    }

    func resolveSoundtracks(for data: YearRecapData) async -> [String: RecapSoundtrackTrack] {
        let queries = Self.slideTrackQueries(for: data)
        guard !queries.isEmpty else { return [:] }

        // Deduplicate lookups by normalized title+type
        var uniqueQueriesByKey: [String: TrackQuery] = [:]
        for q in queries {
            let key = "\(q.mediaType)|\(q.title.lowercased())"
            if uniqueQueriesByKey[key] == nil {
                uniqueQueriesByKey[key] = q
            }
        }

        var resolvedByKey: [String: RecapSoundtrackTrack] = [:]
        await withTaskGroup(of: (String, RecapSoundtrackTrack?).self) { group in
            for (key, query) in uniqueQueriesByKey {
                group.addTask {
                    let track = await self.resolveTrack(for: query)
                    return (key, track)
                }
            }
            for await (key, track) in group {
                if let track {
                    resolvedByKey[key] = track
                }
            }
        }

        var bySlideID: [String: RecapSoundtrackTrack] = [:]
        let fallbackTrack = resolvedByKey.values.first
        for q in queries {
            let key = "\(q.mediaType)|\(q.title.lowercased())"
            if let track = resolvedByKey[key] {
                bySlideID[q.slideID] = track
            } else if q.isLiveTV, let fallbackTrack {
                // If a Live TV programme/channel has no iTunes theme match, use top watched soundtrack
                bySlideID[q.slideID] = fallbackTrack
            }
        }
        return bySlideID
    }

    private func resolveTrack(for query: TrackQuery) async -> RecapSoundtrackTrack? {
        let cleanTitle = query.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return nil }
        let cacheKey = "\(query.mediaType)|\(cleanTitle.lowercased())"
        if let cached = cache[cacheKey] {
            return cached
        }

        // 1. Check Nuvio's curated SceneSoundtrackCatalog first for known movies/series
        if !query.isLiveTV {
            let sceneContext = SceneContext(
                canonicalId: query.contentId,
                mediaType: query.mediaType,
                title: cleanTitle,
                season: query.mediaType == "series" ? 1 : nil,
                episode: query.mediaType == "series" ? 1 : nil,
                imdbId: NuvioMeta.canonicalImdbID(from: query.contentId)
            )
            if let curatedSong = SceneSoundtrackCatalog.soundtracks(for: sceneContext).first?.song {
                let curatedSearch = "\(curatedSong.artist) \(curatedSong.title)"
                if let matched = await searchITunes(term: curatedSearch, sourceTitle: cleanTitle, fallbackArtwork: curatedSong.artworkURL) {
                    cache[cacheKey] = matched
                    return matched
                }
            }
        }

        // 2. Query iTunes Search API for "<title> soundtrack" / "<title> theme"
        let searchTerms: [String] = query.isLiveTV
            ? ["\(cleanTitle) theme", "\(cleanTitle) soundtrack"]
            : ["\(cleanTitle) soundtrack", "\(cleanTitle) main theme"]

        for term in searchTerms {
            if let found = await searchITunes(term: term, sourceTitle: cleanTitle, fallbackArtwork: nil) {
                cache[cacheKey] = found
                return found
            }
        }
        return nil
    }

    private func searchITunes(term: String, sourceTitle: String, fallbackArtwork: URL?) async -> RecapSoundtrackTrack? {
        guard let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed),
              let url = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=song&limit=6") else {
            return nil
        }
        do {
            let (data, response) = try await urlSession.data(from: url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return Self.parseITunesTrack(from: data, sourceTitle: sourceTitle, fallbackArtwork: fallbackArtwork)
        } catch {
            return nil
        }
    }

    static func parseITunesTrack(
        from data: Data,
        sourceTitle: String,
        fallbackArtwork: URL? = nil
    ) -> RecapSoundtrackTrack? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              !results.isEmpty else {
            return nil
        }

        let needle = sourceTitle.lowercased()
        let scored: [(score: Int, item: [String: Any])] = results.compactMap { item in
            guard let trackName = item["trackName"] as? String, !trackName.isEmpty,
                  let previewStr = item["previewUrl"] as? String, !previewStr.isEmpty,
                  URL(string: previewStr) != nil else {
                return nil
            }
            let artistName = (item["artistName"] as? String) ?? ""
            let albumName = (item["collectionName"] as? String) ?? ""
            let combined = "\(trackName) \(artistName) \(albumName)".lowercased()
            var score = 0
            if combined.contains(needle) { score += 10 }
            if combined.contains("soundtrack") || combined.contains("original") || combined.contains("score") { score += 4 }
            if combined.contains("theme") || combined.contains("main title") { score += 3 }
            return (score, item)
        }

        guard let best = scored.max(by: { $0.score < $1.score })?.item else {
            return nil
        }

        let trackName = (best["trackName"] as? String) ?? sourceTitle
        let artistName = (best["artistName"] as? String) ?? "Original Soundtrack"
        let previewURL = (best["previewUrl"] as? String).flatMap(URL.init(string:))
        let artURL: URL? = {
            if let art100 = best["artworkUrl100"] as? String {
                let hiRes = art100.replacingOccurrences(of: "100x100bb.jpg", with: "600x600bb.jpg")
                return URL(string: hiRes) ?? URL(string: art100)
            }
            return fallbackArtwork
        }()
        let trackId = (best["trackId"] as? Int).map(String.init)
            ?? "\(sourceTitle.lowercased())-\(trackName.lowercased())"

        return RecapSoundtrackTrack(
            id: trackId,
            trackTitle: trackName,
            artist: artistName,
            sourceTitle: sourceTitle,
            artworkURL: artURL,
            previewURL: previewURL
        )
    }
}

/// Loops 30-second soundtrack previews with gentle volume fade-ins for Recap slides.
@MainActor
final class RecapAudioPlayer: ObservableObject {
    @Published private(set) var currentTrack: RecapSoundtrackTrack?
    @Published private(set) var isPlaying = false
    @Published var isMuted = false {
        didSet {
            player?.volume = isMuted ? 0 : targetVolume
        }
    }

    private var player: AVPlayer?
    private var endObserver: NSObjectProtocol?
    private var fadeTask: Task<Void, Never>?
    private let targetVolume: Float = 0.55

    func play(track: RecapSoundtrackTrack?) {
        guard let track, let previewURL = track.previewURL else {
            return
        }
        if currentTrack?.previewURL == previewURL, player != nil {
            if !isPlaying {
                player?.play()
                isPlaying = true
            }
            return
        }

        stopPlaybackOnly()
        currentTrack = track

        let item = AVPlayerItem(url: previewURL)
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.automaticallyWaitsToMinimizeStalling = true
        avPlayer.volume = isMuted ? 0 : 0.05
        self.player = avPlayer

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak avPlayer] _ in
            avPlayer?.seek(to: .zero)
            avPlayer?.play()
        }

        avPlayer.play()
        isPlaying = true

        if !isMuted {
            fadeTask = Task { @MainActor [weak self, weak avPlayer] in
                let steps = 8
                for step in 1...steps {
                    try? await Task.sleep(nanoseconds: 55_000_000)
                    guard !Task.isCancelled, let self, let avPlayer, !self.isMuted else { return }
                    avPlayer.volume = self.targetVolume * (Float(step) / Float(steps))
                }
            }
        }
    }

    func toggleMute() {
        isMuted.toggle()
    }

    func stop() {
        stopPlaybackOnly()
        currentTrack = nil
    }

    private func stopPlaybackOnly() {
        fadeTask?.cancel()
        fadeTask = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player?.pause()
        player = nil
        isPlaying = false
    }
}
