import Foundation

/// One film or episode on its way to the Apple TV, or already on it.
struct DownloadItem: Codable, Identifiable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case downloading, done, failed
        /// Stopped by the viewer; what is here stays.
        case paused
        /// A programme tvOS begins with later.
        case planned
        /// Here, and on its way to the NAS (`NASFolder`).
        case sending
        /// Downloaded once, then deleted by tvOS to make room.
        case removed
    }

    let id: String
    /// What it is, to notice the same file picked twice.
    let key: String
    /// Without its episode list, which can be long: `episodes` has the ones that matter.
    let meta: NuvioMeta
    let episode: NuvioVideo?
    /// The episode's season, for the player's episode list and the next episode.
    let episodes: [NuvioVideo]
    let subtitles: [NuvioSubtitle]
    let source: String?
    var filename: String?
    let videoHash: String?
    let added: Date
    /// Only until the file is here: a retry needs it.
    var link: String?
    var headers: [String: String]
    /// The file's name in `DownloadFiles.folder`. The folder's own path changes with each
    /// installation of Nuvio, so it is never written down.
    var file: String?
    var received: Int64 = 0
    /// 0 while the server has not said.
    var total: Int64 = 0
    var state = State.downloading
    var problem: String?
    /// Asked for with "Download to NAS": sent on once it is here.
    var toNAS: Bool?
    /// Where it is on the NAS, or is being sent to.
    var nas: URL?
    /// Bytes the NAS has so far.
    var sent: Int64?
    /// A TV programme, not a film.
    var recording: Recording?
    /// Comes through the viewer's debrid service, which is asked for the link when it begins, or
    /// else from other people (P2P).
    var torrent: Torrent?
    /// Nuvio downloads it itself, not tvOS: only while Nuvio runs (`mayRun`).
    var inApp: Bool?

    struct Torrent: Codable, Equatable, Sendable {
        let infoHash: String
        let fileIdx: Int?
        let trackers: [String]
        let filename: String?

        init?(_ stream: NuvioStream) {
            guard !stream.isNotPlayable, stream.unavailabilityReason == nil, stream.isDebridResolvable,
                  let infoHash = stream.effectiveInfoHash else { return nil }
            self.infoHash = infoHash
            fileIdx = stream.effectiveFileIdx
            trackers = stream.sources
            filename = stream.filename
        }

        /// Tells it from others. What is downloaded is the debrid service's link.
        var link: String { "magnet:?xt=urn:btih:\(infoHash)" + (fileIdx.map { "&so=\($0)" } ?? "") }

        fileprivate var stream: NuvioStream {
            NuvioStream(
                url: nil, name: nil, description: nil, addonName: nil, infoHash: infoHash, fileIdx: fileIdx,
                sources: trackers, filename: filename
            )
        }
    }

    var isMoving: Bool { state == .downloading || state == .sending }
    var needsNuvio: Bool { inApp == true }
    /// What Nuvio fetches with an engine of its own. nil for a plain link, also one of its own servers.
    var inAppKind: InAppDownload.Kind? {
        guard needsNuvio else { return nil }
        if torrent != nil { return .torrent }
        return link.flatMap(URL.init(string:)).flatMap(UsenetStreamSpec.init(url:)) == nil ? nil : .usenet
    }
    /// One with an engine of its own can use the moments tvOS gives Nuvio while the Apple TV sleeps.
    /// A link of Nuvio's own server can't: nothing starts that server then.
    var goesOnInSleep: Bool { state == .downloading && inAppKind != nil }
    /// `isWoken`: in such a moment.
    func mayRun(isInFront: Bool, isWoken: Bool) -> Bool { !needsNuvio || isInFront || (isWoken && inAppKind != nil) }
    /// A recording has to go on while the programme does.
    var canPause: Bool { state == .downloading && recording == nil }
    var isOnNAS: Bool { state == .done && nas != nil }
    /// What the progress shown is of: the way here, then the way to the NAS.
    var moved: Int64 { state == .sending ? sent ?? 0 : received }

    /// A programme on its way, or still to come.
    var isRecordingAhead: Bool { recording != nil && (state == .planned || state == .downloading) }
    var isLiveRecording: Bool { recording?.isLive == true && state == .downloading }
    /// A channel can't be asked again for what was on.
    var canRetry: Bool { link != nil && !(recording?.isLive == true && recording?.isOver == true) }
    /// What it may still take on the Apple TV.
    var ahead: Int64 { max(0, (total > 0 ? total : isRecordingAhead ? recording?.expectedSize ?? 0 : 0) - received) }

    var fraction: Double? {
        if isLiveRecording, let recording {
            return min(1, max(0, Date().timeIntervalSince(recording.begin) / max(1, recording.finish.timeIntervalSince(recording.begin))))
        }
        return total > 0 ? min(1, max(0, Double(moved) / Double(total))) : nil
    }

    /// The line the player shows under the title, as Details writes it.
    var episodeLine: String {
        guard let episode else { return "" }
        return "S\(episode.season) · E\(episode.episode) · \(episode.title)"
    }

    /// Whether a source list asks for this: "tt0111161", or "tt0903747:1:2" for an episode.
    func isFor(_ videoID: String) -> Bool {
        if let episode, episode.id == videoID { return true }
        let asked = StreamsRepository.seasonEpisode(fromVideoId: videoID)
        guard asked.season == episode?.season, asked.episode == episode?.episode else { return false }
        return LastPlaybackStreamStore.candidateKeys(for: meta.id, meta: meta).contains(StreamsRepository.baseContentId(from: videoID))
    }

    /// Name of its group among the sources.
    static var sourceName: String { L10n.string("nav_downloads", fallback: "Downloads") }

    /// The file as a source: from the Apple TV, or else from the NAS. nil while it is on its
    /// way, and once it is gone.
    func asStream(nas folder: NASFolder?, isHere: Bool) -> NuvioStream? {
        let place: (url: URL, name: String, headers: [String: String]?)
        if isHere, let file, state == .done || state == .sending {
            place = (DownloadFiles.url(file), L10n.string("downloads_on_this_tv", fallback: "On this Apple TV"), nil)
        } else if isOnNAS, let nas, let folder {
            place = (nas, folder.title, folder.headers())
        } else {
            return nil
        }
        return NuvioStream(
            url: place.url.absoluteString, name: place.name, description: filename ?? source, addonName: Self.sourceName,
            subtitles: subtitles, addonLogoURL: IntegrationLogo.downloads.streamLogoReference, filename: filename,
            videoSize: total > 0 ? total : nil, videoHash: videoHash, httpHeaders: place.headers
        )
    }

    static func key(metaID: String, episodeID: String?, filename: String?, link: String) -> String {
        [metaID, episodeID ?? "", filename?.isEmpty == false ? filename! : link].joined(separator: "|")
    }

    /// The season of `episode` and the first episode after it.
    static func episodes(around episode: NuvioVideo?, in videos: [NuvioVideo]?) -> [NuvioVideo] {
        guard let episode, let videos else { return [] }
        let ordered = videos.sorted { ($0.season <= 0 ? Int.max : $0.season, $0.episode) < ($1.season <= 0 ? Int.max : $1.season, $1.episode) }
        let season = ordered.filter { $0.season == episode.season }
        guard episode.season > 0, let next = ordered.first(where: { $0.season > episode.season }) else { return season }
        return season + [next]
    }
}

extension NuvioStream {
    /// One of the viewer's own downloads (`DownloadItem.asStream`).
    var isDownload: Bool { addonLogoURL == IntegrationLogo.downloads.streamLogoReference }
}

/// Which sources can be downloaded. tvOS does it by itself with a plain http(s) link to one file.
enum DownloadLink {
    /// How a source is downloaded: by tvOS, whatever Nuvio and the Apple TV do, or by Nuvio.
    enum Way { case system, inApp }

    /// nil for a source that can't be downloaded.
    static func way(for stream: NuvioStream, hasDebrid: Bool, hasP2P: Bool) -> Way? {
        if url(for: stream) != nil { return .system }
        if usenet(stream) != nil { return .inApp }
        guard DownloadItem.Torrent(stream) != nil else { return nil }
        return hasDebrid ? .system : hasP2P ? .inApp : nil
    }

    static func usenet(_ stream: NuvioStream) -> UsenetStreamSpec? {
        guard !stream.isNotPlayable, stream.unavailabilityReason == nil, !stream.isDownload else { return nil }
        return stream.directURL.flatMap(URL.init(string:)).flatMap(UsenetStreamSpec.init(url:))
    }

    /// nil for what needs Nuvio running (Usenet, torrents) and for playlists, which are not one file.
    /// A torrent can still come through debrid (`DownloadItem.Torrent`).
    static func url(for stream: NuvioStream) -> URL? {
        guard !stream.isNotPlayable, stream.unavailabilityReason == nil, !stream.isDownload,
              let raw = stream.directURL, let url = URL(string: raw),
              UsenetStreamSpec(url: url) == nil,
              IPTVVODLibraryIndex.parseStalkerDeferredURL(url) == nil,
              isFile(url)
        else { return nil }
        return url
    }

    private static func isFile(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return (scheme == "http" || scheme == "https") && url.host?.isEmpty == false
            && !PlaybackBackendPolicy.isHLS(url.absoluteString) && url.pathExtension.lowercased() != "mpd"
    }

    /// Why a source that plays can't be downloaded, for its menu.
    static func obstacle(for stream: NuvioStream) -> String? {
        guard !stream.isNotPlayable, stream.unavailabilityReason == nil, !stream.isDownload,
              url(for: stream) == nil, usenet(stream) == nil else { return nil }
        guard let raw = stream.directURL, let url = URL(string: raw) else {
            return L10n.string("downloads_not_torrent_p2p", fallback: "No Download: Torrent (needs debrid or P2P)")
        }
        let isPlaylist = PlaybackBackendPolicy.isHLS(raw) || url.pathExtension.lowercased() == "mpd"
        return isPlaylist ? L10n.string("downloads_not_hls", fallback: "No Download: HLS") : nil
    }

    /// What a source is told from others by.
    static func name(of stream: NuvioStream) -> String? { stream.directURL ?? DownloadItem.Torrent(stream)?.link }

    enum Problem: Error, Equatable {
        /// Nuvio passes the video on, so tvOS could not go on without it: Nuvio downloads it (`inApp`).
        case served
        case playlist
        case refused(Int)
        /// The debrid service would have to fetch the torrent first.
        case notCached
        case debridBusy
        case debridFailed
        case debridUnauthorized

        var text: String {
            switch self {
            case .served: return L10n.string("downloads_error_served", fallback: "This source runs inside Nuvio, so it can't be downloaded.")
            case .playlist: return L10n.string("downloads_error_playlist", fallback: "This source is a playlist (HLS), not one file.")
            case let .refused(status): return L10n.format("downloads_error_no_link", fallback: "The source found no link to the file (error %d).", status)
            case .notCached: return L10n.string("downloads_error_not_cached", fallback: "Your debrid service doesn't have this torrent ready. Pick another source.")
            case .debridBusy: return L10n.string("downloads_error_debrid_busy", fallback: "Your debrid service asks for a pause. Try again in a few minutes.")
            case .debridFailed: return L10n.string("downloads_error_debrid", fallback: "Your debrid service gave no link. Check it in Settings, Integrations.")
            case .debridUnauthorized: return DebridResult.unauthorized.failureMessage ?? L10n.string("debrid_auth_expired", fallback: "Your debrid sign-in expired or was rejected. Reconnect it in Settings.")
            }
        }
    }

    // MARK: Torrents through debrid

    static func address(
        of torrent: DownloadItem.Torrent, episode: NuvioVideo?,
        resolve: (NuvioStream, _ season: Int?, _ episode: Int?) async -> DebridResult? = resolve
    ) async throws -> (url: URL, filename: String?, size: Int64?) {
        switch await resolve(torrent.stream, episode?.season, episode?.episode) {
        case let .success(url, filename, size)?:
            guard isFile(url) else { throw Problem.playlist }
            return (url, filename, size)
        case .stale?: throw Problem.notCached
        case .rateLimited?: throw Problem.debridBusy
        case .unauthorized?: throw Problem.debridUnauthorized
        case .missingApiKey?, .error?, nil: throw Problem.debridFailed
        }
    }

    private static func resolve(_ stream: NuvioStream, season: Int?, episode: Int?) async -> DebridResult? {
        let debrid = DebridResolver(store: ProfileSettings.current)
        return debrid.isEnabled ? await debrid.resolvedURL(for: stream, season: season, episode: episode) : nil
    }

    // MARK: Links Nuvio answers itself

    /// The link of a plugin or of AIOStreams leads to Nuvio's own server, which finds the file's
    /// address once it is asked for. tvOS downloads without Nuvio, so it needs that address.
    static func isOwn(_ url: URL, ownAddress: () -> String? = AIOStreamsHost.localIPv4Address) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if host == "localhost" || host == "::1" || host == "0.0.0.0" || host.hasPrefix("127.") { return true }
        // Asked only for an address at home: finding out the Apple TV's own takes a moment.
        return isPrivate(host) && host == ownAddress()
    }

    static func address(
        of link: URL, headers: [String: String], isOwn: (URL) -> Bool = { DownloadLink.isOwn($0) },
        ask: (URLRequest) async throws -> (status: Int, location: String?) = ask
    ) async throws -> URL {
        var url = link
        for _ in 0..<6 {
            guard isOwn(url) else {
                guard isFile(url) else { throw Problem.playlist }
                return url
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            let answer = try await ask(request)
            guard (300..<400).contains(answer.status) else { throw (200..<300).contains(answer.status) ? Problem.served : Problem.refused(answer.status) }
            guard let next = answer.location.flatMap({ URL(string: $0, relativeTo: url) })?.absoluteURL else { throw Problem.refused(answer.status) }
            url = next
        }
        throw Problem.refused(310)
    }

    /// Only the beginning of the answer: a video would follow.
    private static func ask(_ request: URLRequest) async throws -> (status: Int, location: String?) {
        if request.url?.port == PluginLoopbackServer.shared.baseURL.port { await PluginLoopbackServer.shared.ensureAnswering() }
        let (bytes, response) = try await URLSession.shared.bytes(for: request, delegate: StayHere())
        bytes.task.cancel()
        let http = response as? HTTPURLResponse
        return (http?.statusCode ?? 0, http?.value(forHTTPHeaderField: "Location"))
    }

    private final class StayHere: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) { completionHandler(nil) }
    }

    private static func isPrivate(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 169 && parts[1] == 254)
    }
}

/// The folder the downloads are in. tvOS lets an app keep large files only in Caches, which it
/// may empty when the Apple TV runs out of space and Nuvio is not open.
enum DownloadFiles {
    /// What stays free for tvOS and Nuvio's own caches.
    static let reserve: Int64 = 2 * 1024 * 1024 * 1024

    static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    static func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    static func size(_ file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func exists(_ name: String?) -> Bool {
        name.map { FileManager.default.fileExists(atPath: url($0).path) } ?? false
    }

    static func free() -> Int64 {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity.map(Int64.init) ?? 0
    }

    /// Whole files and what is here of the ones still coming.
    static func used(by items: [DownloadItem], exists: (String?) -> Bool = exists) -> Int64 {
        items.reduce(0) {
            let isPartHere = $1.state == .downloading || $1.state == .paused || ($1.needsNuvio && $1.state == .failed)
            return $0 + (exists($1.file) || isPartHere ? $1.received : 0)
        }
    }

    /// Whether `bytes` more fit.
    static func hasRoom(for bytes: Int64, free: Int64) -> Bool { bytes <= 0 || bytes + reserve <= free }

    /// A link saved by the player, with a download's file where it is now. nil once it is gone.
    static func current(_ saved: String) -> String? {
        guard let url = URL(string: saved), url.isFileURL else { return saved }
        guard url.deletingLastPathComponent().lastPathComponent == folder.lastPathComponent else { return saved }
        return exists(url.lastPathComponent) ? Self.url(url.lastPathComponent).absoluteString : nil
    }

    private static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "ts", "m2ts", "mts", "webm", "wmv", "mpg", "mpeg", "iso", "flv", "vob", "ogm"
    ]

    /// The player goes by the extension, so the first name that has a film's wins.
    static func fileExtension(names: [String?], mimeType: String?) -> String {
        for name in names {
            let candidate = ((name ?? "") as NSString).pathExtension.lowercased()
            if videoExtensions.contains(candidate) { return candidate }
        }
        switch mimeType?.lowercased() {
        case "video/mp4", "video/x-m4v": return "mp4"
        case "video/quicktime": return "mov"
        case "video/mp2t": return "ts"
        case "video/webm": return "webm"
        case "video/x-msvideo", "video/avi": return "avi"
        default: return "mkv"
        }
    }

    /// Why what came is not a film: an error page is a finished download too.
    static func refusal(status: Int?, mimeType: String?, size: Int64) -> String? {
        if let status, !(200..<300).contains(status) {
            return L10n.format("downloads_error_status", fallback: "The server refused the link (error %d). Pick the source again.", status)
        }
        // Some servers call every file they don't know text, so a large one is taken for a film.
        guard size < 50 * 1024 * 1024 else { return nil }
        let type = mimeType?.lowercased() ?? ""
        if type.hasPrefix("text/") || type.hasPrefix("image/") || type == "application/json" || type.contains("mpegurl") {
            return L10n.string("downloads_error_not_video", fallback: "The link did not return a video file. Pick the source again.")
        }
        return nil
    }
}
