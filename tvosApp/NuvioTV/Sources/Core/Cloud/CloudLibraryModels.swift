import Foundation

// MARK: - Cloud library model
//
// Browses the files a user already has saved in their debrid account
// (Premiumize / TorBox) and plays them through the built-in player. Sits on top
// of the same provider credentials as `Core/Debrid`. Ported from the Android
// app's `core/cloud`.

/// The kind of cloud entry, which decides how its download link is requested.
enum CloudItemType: String, CaseIterable, Identifiable {
    case torrent
    case usenet
    case webDownload
    case file

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .torrent:
            return L10n.string("cloud_library_type_torrents", fallback: "Torrents")
        case .usenet:
            return L10n.string("cloud_library_type_usenet", fallback: "Usenet")
        case .webDownload:
            return L10n.string("cloud_library_type_web", fallback: "Web")
        case .file:
            return L10n.string("cloud_library_type_files", fallback: "Files")
        }
    }
}

/// One playable (or non-playable) file inside a cloud item.
struct CloudFile: Identifiable, Equatable {
    let id: String
    let name: String
    let sizeBytes: Int64?
    let mimeType: String?
    let playable: Bool
    /// A ready direct URL when the provider already exposes one (Premiumize);
    /// otherwise `nil` and the link is requested on demand (TorBox).
    let playbackUrl: String?
}

/// A saved cloud entry (a torrent/usenet/web download or a single file),
/// grouping one or more files.
struct CloudItem: Identifiable, Equatable {
    let providerId: String
    let id: String
    let type: CloudItemType
    let name: String
    let status: String?
    let sizeBytes: Int64?
    let files: [CloudFile]

    /// Stable across providers and item types for use as a SwiftUI id.
    var stableKey: String { "\(providerId):\(type.rawValue):\(id)" }

    var playableFiles: [CloudFile] { files.filter(\.playable) }
}

/// Outcome of turning a cloud file into a playable URL.
enum CloudPlaybackResult {
    case success(url: URL, filename: String?, videoSize: Int64?)
    case missingCredentials
    case notPlayable
    case failed(String?)
}

/// A cloud backend that can list a user's saved items and resolve one to a link.
protocol CloudLibraryProvider {
    var providerId: String { get }
    var displayName: String { get }
    func listItems(apiKey: String) async throws -> [CloudItem]
    func resolvePlayback(apiKey: String, item: CloudItem, file: CloudFile) async -> CloudPlaybackResult
}

/// Resolved cloud file ready for playback, preserving parsed episode/title
/// metadata alongside the original release filename and file size.
struct CloudPlaybackSelection: Equatable, Sendable {
    let url: URL
    let meta: NuvioMeta
    let subtitle: String
    let filename: String?
    let videoSize: Int64?
    let episodes: [NuvioVideo]
    let currentEpisode: NuvioVideo?

    init(
        url: URL,
        meta: NuvioMeta,
        subtitle: String,
        filename: String?,
        videoSize: Int64?,
        episodes: [NuvioVideo] = [],
        currentEpisode: NuvioVideo? = nil
    ) {
        self.url = url
        self.meta = meta
        self.subtitle = subtitle
        self.filename = filename
        self.videoSize = videoSize
        self.episodes = episodes
        self.currentEpisode = currentEpisode
    }

    func applyingResolvedMetadata(
        _ resolvedMeta: NuvioMeta,
        season: Int?,
        episode: Int?
    ) -> CloudPlaybackSelection {
        let posterEnsured = MetadataFallbackResolver.ensurePosterIfIMDbPresent(resolvedMeta)
        let videos = posterEnsured.isSeries ? (posterEnsured.videos ?? []) : []
        let matchedEpisode: NuvioVideo? = {
            guard let season, let episode else { return nil }
            return videos.first { $0.season == season && $0.episode == episode }
        }()
        let nextSubtitle: String = {
            guard let season, let episode else { return subtitle }
            if let epTitle = matchedEpisode?.title.trimmingCharacters(in: .whitespacesAndNewlines),
               !epTitle.isEmpty,
               epTitle.caseInsensitiveCompare("TBA") != .orderedSame {
                return "S\(season) · E\(episode) · \(epTitle)"
            }
            return subtitle.isEmpty ? "S\(season) · E\(episode)" : subtitle
        }()
        return CloudPlaybackSelection(
            url: url,
            meta: posterEnsured,
            subtitle: nextSubtitle,
            filename: filename,
            videoSize: videoSize,
            episodes: videos,
            currentEpisode: matchedEpisode
        )
    }
}

enum CloudPlaybackMetadataResolver {
    static func resolve(
        for selection: CloudPlaybackSelection,
        itemName: String,
        timeoutSeconds: TimeInterval? = MetadataFallbackResolver.defaultTimeoutSeconds,
        resolveTmdbToImdb: @escaping @Sendable (Int, String) async -> String? = { tmdbId, type in
            await CinemetaCatalogRepository.resolveImdbFromTmdb(tmdbId: tmdbId, type: type)
        },
        resolveTitleToImdb: @escaping @Sendable (String, Int?, Bool) async -> String? = { title, year, isSeries in
            await CinemetaCatalogRepository.resolveBestImdbFromCinemetaSearch(
                title: title,
                year: year,
                isSeries: isSeries
            )
        },
        fetchMetadata: @escaping @Sendable (String, String) async -> NuvioMeta? = { id, type in
            try? await CinemetaCatalogRepository().getMetadata(id: id, type: type)
        }
    ) async -> CloudPlaybackSelection {
        let resolved = await MetadataFallbackResolver.resolve(
            id: selection.meta.id,
            type: selection.meta.type,
            baseMeta: selection.meta,
            filename: selection.filename,
            extraTitles: [itemName],
            timeoutSeconds: timeoutSeconds,
            resolveTmdbToImdb: resolveTmdbToImdb,
            resolveTitleToImdb: resolveTitleToImdb,
            fetchMetadata: fetchMetadata
        )
        guard let resolved else { return selection }
        let numbers = EpisodeTagResolver.episodeNumbers(in: selection.subtitle)
            ?? selection.filename.flatMap { EpisodeTagResolver.episodeNumbers(in: $0) }
            ?? EpisodeTagResolver.episodeNumbers(in: itemName)
        return selection.applyingResolvedMetadata(
            resolved,
            season: numbers?.season,
            episode: numbers?.episode
        )
    }
}

// MARK: - Playback bridge

extension NuvioMeta {
    private static let cloudVideoExtensions: Set<String> = [
        "mkv", "mp4", "avi", "mov", "webm", "ts", "m4v", "wmv", "iso", "img", "mpg", "mpeg", "flv", "m2ts"
    ]

    /// A minimal placeholder meta so a raw cloud file can flow through the
    /// player, which is built around `NuvioMeta`. There's no catalog metadata
    /// for an arbitrary account file, so only the id/name/type are meaningful.
    static func cloudPlaceholder(id: String, name: String) -> NuvioMeta {
        NuvioMeta(
            id: id, name: name, description: nil, posterUrl: nil, backgroundUrl: nil,
            logoUrl: nil, imdbId: nil, tmdbId: nil, type: "movie", year: nil, genres: nil,
            rating: nil, releaseInfo: nil, runtime: nil, cast: nil, director: nil,
            writer: nil, certification: nil, country: nil, released: nil
        )
    }

    static func cloudSelection(
        url: URL,
        itemName: String,
        file: CloudFile,
        resolvedFilename: String?,
        resolvedVideoSize: Int64?
    ) -> CloudPlaybackSelection {
        let trimmedResolved = resolvedFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveFilename = (trimmedResolved?.isEmpty == false ? trimmedResolved! : file.name)
        let ext = (effectiveFilename as NSString).pathExtension.lowercased()
        let parseInput = cloudVideoExtensions.contains(ext) ? effectiveFilename : "\(effectiveFilename).mkv"
        let parsed = MediaFilenameParser.parse(filename: parseInput, parentPath: itemName)
        let fallbackSE = EpisodeTagResolver.episodeNumbers(in: effectiveFilename)
            ?? EpisodeTagResolver.episodeNumbers(in: itemName)
        let season = parsed?.season ?? fallbackSE?.season
        let episode = parsed?.episode ?? fallbackSE?.episode
        let isSeries = (parsed?.isSeries == true) || (season != nil && episode != nil)
        let title = parsed?.title ?? effectiveFilename
        let year = parsed?.year
        let subtitle: String = {
            if isSeries, let season, let episode {
                return "S\(season) · E\(episode)"
            }
            return ""
        }()
        let meta = NuvioMeta(
            id: "cloud:\(file.id)",
            name: title,
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: isSeries ? "series" : "movie",
            year: year,
            genres: nil,
            rating: nil,
            releaseInfo: year.map(String.init),
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )
        return CloudPlaybackSelection(
            url: url,
            meta: meta,
            subtitle: subtitle,
            filename: effectiveFilename,
            videoSize: resolvedVideoSize ?? file.sizeBytes
        )
    }
}
