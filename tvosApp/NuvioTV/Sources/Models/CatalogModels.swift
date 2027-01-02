//
//  CatalogModels.swift
//  NuvioTV
//
//  Swift data models for catalog browsing
//

import AVFoundation
import Foundation
import os

// MARK: - Catalog Models

/// Catalog collection with items
struct NuvioCatalog: Identifiable, Codable {
    let id: String
    let name: String
    let description: String
    let itemIds: [String]
    let items: [NuvioMeta]?
    let contentType: String?
    let catalogId: String?
    /// Source add-on for Home pagination. Nil means the built-in Cinemeta base.
    let addonId: String?
    /// The source add-on's display name ("Cinemeta", "AIOStreams | ElfHosted"),
    /// resolved from its manifest while the row was loaded. Settings shows it
    /// under the row title so two add-ons offering a "Trending" catalog can be
    /// told apart, the way the Android client labels its rows.
    let addonName: String?
    /// Required genre extra used for the initial add-on request, if any.
    let catalogGenre: String?
    /// Manifest source retained so Home can match folder references to the
    /// exact add-on manifest even when a row came from an older snapshot.
    let manifestURL: String?
    /// Explicit manifest Home policy; nil preserves older manifest behavior.
    let manifestShowInHome: Bool?
    /// Preferred poster shape for items in this catalog ("landscape", "square", "poster").
    let posterShape: String?

    var tileShape: CollectionTileShape {
        if let posterShape {
            return CollectionTileShape.fromStored(posterShape, fallback: .poster)
        }
        return items?.first(where: { $0.tileShape != .poster })?.tileShape ?? .poster
    }

    init(
        id: String,
        name: String,
        description: String,
        itemIds: [String],
        items: [NuvioMeta]? = nil,
        contentType: String? = nil,
        catalogId: String? = nil,
        addonId: String? = nil,
        addonName: String? = nil,
        catalogGenre: String? = nil,
        manifestURL: String? = nil,
        manifestShowInHome: Bool? = nil,
        posterShape: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.itemIds = itemIds
        self.items = items
        self.contentType = contentType
        self.catalogId = catalogId
        self.addonId = addonId
        self.addonName = addonName
        self.catalogGenre = catalogGenre
        self.manifestURL = manifestURL
        self.manifestShowInHome = manifestShowInHome
        self.posterShape = posterShape
    }
}

/// A rating returned by an external metadata provider such as IMDb, TMDB, or Stremio add-on.
struct NuvioExternalRating: Codable, Hashable, Identifiable, Sendable {
    let source: String
    let value: Double
    let url: String?
    let name: String?
    let iconUrl: String?
    let max: Double?

    var id: String { source }

    init(
        source: String,
        value: Double,
        url: String? = nil,
        name: String? = nil,
        iconUrl: String? = nil,
        max: Double? = nil
    ) {
        self.source = source
        self.value = value
        self.url = url
        self.name = name
        self.iconUrl = iconUrl
        self.max = max
    }

    enum CodingKeys: String, CodingKey {
        case source, value, url, name, iconUrl, max
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.source = try container.decode(String.self, forKey: .source)
        self.value = try container.decode(Double.self, forKey: .value)
        self.url = try container.decodeIfPresent(String.self, forKey: .url)
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.iconUrl = try container.decodeIfPresent(String.self, forKey: .iconUrl)
        self.max = try container.decodeIfPresent(Double.self, forKey: .max)
    }
}

/// Direct playable trailer stream provided by a metadata add-on (`meta.trailerStreams`).
struct NuvioTrailerStream: Codable, Equatable, Hashable, Sendable {
    let url: String
    let title: String?
    let name: String?
    let requestHeaders: [String: String]?

    init(
        url: String,
        title: String? = nil,
        name: String? = nil,
        requestHeaders: [String: String]? = nil
    ) {
        self.url = url
        self.title = title
        self.name = name
        self.requestHeaders = requestHeaders
    }

    var displayLabel: String {
        let parts = [name, title]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? "Addon Stream" : parts.joined(separator: " · ")
    }

    var scoreLabel: String {
        [name, title]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// Content metadata
struct NuvioMeta: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let description: String?
    let posterUrl: String?
    let backgroundUrl: String?
    let logoUrl: String?
    let imdbId: String?
    let tmdbId: Int?
    let type: String
    let year: Int?
    let genres: [String]?
    let rating: Double?
    let releaseInfo: String?
    let runtime: String?
    let cast: [String]?
    let director: [String]?
    let writer: [String]?
    let certification: String?
    let country: String?
    let language: String?
    let released: String?
    /// Series release status from Cinemeta ("Ended", "Continuing"). nil for movies.
    let status: String?
    /// Series episodes (Stremio `videos`). nil/empty for movies.
    let videos: [NuvioVideo]?
    /// YouTube trailer ids from Cinemeta `trailers` / `trailerStreams`.
    let trailerYtIds: [String]?
    /// Direct playable trailer URLs from add-on `trailerStreams` (when provided).
    let trailerStreams: [NuvioTrailerStream]?
    /// Optional ratings fetched from the user's enabled MDBList providers.
    /// This is transient enrichment and is intentionally omitted from compact
    /// library/watch-state snapshots.
    let externalRatings: [NuvioExternalRating]?
    /// Card shape from add-on metadata ("landscape", "square", "poster").
    let posterShape: String?
    /// Indicates this card was served by a third-party add-on catalog rather than Cinemeta.
    /// Used by Search enrichment and deduplication to keep the add-on's custom artwork intact.
    let isFromAddon: Bool?
    /// Custom landscape artwork URL from add-on metadata ("landscapePoster" / "landscape_poster").
    let landscapePosterUrl: String?

    var landscapePoster: String? {
        landscapePosterUrl
    }

    var backdropUrl: String? {
        backgroundUrl ?? landscapePosterUrl ?? posterUrl
    }

    var tileShape: CollectionTileShape {
        CollectionTileShape.fromStored(posterShape, fallback: .poster)
    }

    static func isSeriesType(_ type: String) -> Bool {
        let normalized = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return [
            "series", "show", "shows", "tv", "tvshow", "tvshows",
            "tv_series", "tv-series", "tv_show", "tv-show",
            "anime", "miniseries", "mini-series", "mini_series", "serial"
        ].contains(normalized)
    }

    var isSeries: Bool {
        Self.isSeriesType(type) || videos?.isEmpty == false
    }

    var isMovie: Bool {
        !isSeries
    }

    /// Whether this item represents anime based on content type, ID prefix, genres, or country/language metadata.
    var isAnime: Bool {
        let typeLower = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if typeLower == "anime" {
            return true
        }
        let idLower = id.lowercased()
        if idLower.hasPrefix("kitsu:") || idLower.hasPrefix("mal:") || idLower.hasPrefix("anilist:") || idLower.hasPrefix("anidb:") || idLower.hasPrefix("anime:") {
            return true
        }
        if let genres {
            for g in genres {
                let gl = g.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if gl == "anime" || gl == "japanese animation" {
                    return true
                }
                if gl == "animation" {
                    if let country = country?.lowercased(), country.contains("japan") || country.contains("jp") {
                        return true
                    }
                    if let language = language?.lowercased(), language.contains("ja") || language.contains("japanese") {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// Whether this item represents live sports/event content based on type or sports channel/stream IDs.
    /// Do not treat VOD genre tags (e.g. "Sport" on movies or series) as live sports streams.
    var isSports: Bool {
        let idLower = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if idLower.hasPrefix("catchup:") || idLower.hasPrefix("recap:") {
            return false
        }
        let typeLower = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if typeLower == "sports" || typeLower == "sport" || (typeLower == "tv" && idLower.contains("sport")) {
            return true
        }
        return idLower.hasPrefix("streamed:")
            || idLower.contains("nuvio_sport")
            || idLower.contains("streamed.pk")
    }

    /// True when this metadata represents a live TV channel, live sports stream,
    /// collection leaf, or cloud file rather than a VOD title with trailers/episodes.
    var isLiveOrChannelContent: Bool {
        if CinemetaCatalogRepository.isLiveContentType(type) { return true }
        let normalizedId = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let typeLower = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if typeLower == "tv" && normalizedId.contains("sport") { return true }
        if normalizedId.hasPrefix("leaf:")
            || normalizedId.hasPrefix("streamed:")
            || normalizedId.hasPrefix("iptv:")
            || normalizedId.hasPrefix("live:")
            || normalizedId.hasPrefix("channel:")
            || normalizedId.hasPrefix("stream:")
            || normalizedId.hasPrefix("pp-live:")
            || normalizedId.hasPrefix("folder:")
            || normalizedId.hasPrefix("file:")
            || normalizedId.contains("cdnlive")
            || normalizedId.contains("daddylive")
            || normalizedId.contains("streamed.pk")
            || normalizedId.contains("nuvio_sport") {
            return true
        }
        var normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while let first = normalizedName.first, !first.isLetter && !first.isNumber && first != "[" && first != "(" {
            normalizedName.removeFirst()
            normalizedName = normalizedName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return normalizedName.hasPrefix("now:")
            || normalizedName.hasPrefix("live:")
            || normalizedName.hasPrefix("[live]")
            || normalizedName.hasPrefix("(live)")
    }

    var supportsTrailerLookup: Bool {
        !isLiveOrChannelContent
    }

    /// Identifies anime streams by release groups, file naming conventions, or stream description tags.
    static func isAnimeStream(filename: String?, streamName: String?, streamDescription: String?) -> Bool {
        let text = [filename, streamName, streamDescription].compactMap { $0 }.joined(separator: " ").lowercased()
        guard !text.isEmpty else { return false }
        let animeTags = [
            "[subsplease]", "[erai-raws]", "[judas]", "[horriblesubs]", "[asw]", "[emg]",
            "[anime time]", "[vivid]", "[commie]", "[coalgirls]", "[dame-desu-yo]", "[tsundere]",
            "[mtbb]", "[golumpa]", "[ember]", "[cleo]", "[beatrice-raws]", "[nandesuka]",
            "[kaleido]", "[moozzi2]", "[ctr]", "[bluraydesu]", "[yameii]", "[bakedfish]",
            "[lostyears]", "[pas]", "[dkb]", "[kametsu]", "[sallysubs]", "[underwater]",
            "subsplease", "erai-raws", "horriblesubs"
        ]
        for tag in animeTags {
            if text.contains(tag) {
                return true
            }
        }
        return false
    }

    /// Canonical type used for persisted and watched-state identity. Providers
    /// can label a video-bearing series as a movie, but episode identity must
    /// still use the series namespace.
    var canonicalType: String {
        isSeries ? "series" : type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Returns a canonical IMDb id from a direct id or the AIO/RPDB wrapper.
    /// Do not infer ids from arbitrary embedded text: only the complete value
    /// may be an IMDb id (optionally prefixed by `rpdb:`).
    static func canonicalImdbID(from value: String) -> String? {
        var candidate = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.prefix(5).caseInsensitiveCompare("rpdb:") == .orderedSame {
            candidate = String(candidate.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard candidate.count > 2,
              candidate.prefix(2).caseInsensitiveCompare("tt") == .orderedSame,
              candidate.dropFirst(2).allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            return nil
        }
        return "tt\(candidate.dropFirst(2))"
    }

    /// The IMDb id some add-ons put after their own prefix ("cotonet:tt16418808"): the
    /// first segment of the colon-separated id, after the first one, that is as a whole an
    /// IMDb id. A leading IMDb id is left to the caller's own rules.
    static func imdbIDAfterAddonPrefix(in id: String) -> String? {
        id.split(separator: ":").dropFirst().lazy.compactMap { canonicalImdbID(from: String($0)) }.first
    }

    /// Canonical stream lookup id: the additive-imdb id when known (what stream
    /// add-ons declare in their `idPrefixes`), otherwise the meta id. Items can
    /// carry non-canonical ids ("tmdb:123", "simkl:42") which stream add-ons do
    /// not claim, causing "No compatible add-ons".
    var streamId: String {
        if let canonical = imdbId.flatMap(Self.canonicalImdbID(from:)) {
            return canonical
        }
        return Self.canonicalImdbID(from: id) ?? imdbId ?? id
    }

    /// True when this metadata matches candidateId (direct id, imdbId, streamId, or tmdbId prefix).
    func matches(id candidateId: String) -> Bool {
        if id.caseInsensitiveCompare(candidateId) == .orderedSame {
            return true
        }
        if let imdbId, imdbId.caseInsensitiveCompare(candidateId) == .orderedSame {
            return true
        }
        if streamId.caseInsensitiveCompare(candidateId) == .orderedSame {
            return true
        }
        if candidateId.hasPrefix("tmdb:"),
           let tmdbNum = Int(candidateId.dropFirst(5)),
           tmdbId == tmdbNum {
            return true
        }
        return false
    }

    /// Compact copy for watched / library-style persistence.
    /// Drops the full episode guide (can be huge) and non-finite ratings so a
    /// single bad `Double.nan` cannot make `JSONEncoder` silently drop the
    /// entire watched list (Continue Watching already guards against this).
    var persistenceSnapshot: NuvioMeta {
        NuvioMeta(
            id: id,
            name: name,
            description: description,
            posterUrl: posterUrl,
            backgroundUrl: backgroundUrl,
            logoUrl: logoUrl,
            imdbId: imdbId,
            tmdbId: tmdbId,
            type: canonicalType,
            year: year,
            genres: genres,
            rating: rating.flatMap { $0.isFinite ? $0 : nil },
            releaseInfo: releaseInfo,
            runtime: runtime,
            cast: cast,
            director: director,
            writer: writer,
            certification: certification,
            country: country,
            language: language,
            released: released,
            status: status,
            videos: nil,
            trailerYtIds: trailerYtIds,
            trailerStreams: trailerStreams,
            externalRatings: nil,
            posterShape: posterShape,
            isFromAddon: isFromAddon,
            landscapePosterUrl: landscapePosterUrl
        )
    }

    /// Localized media type label ("Movie" / "Series" / "Anime") for display.
    var localizedTypeLabel: String {
        switch type.lowercased() {
        case "movie":
            return L10n.string("type_movie", fallback: "Movie")
        case "series", "tv", "show", "tvshow":
            return L10n.string("type_series", fallback: "Series")
        case "anime":
            return L10n.string("type_anime", fallback: "Anime")
        default:
            return type.capitalized
        }
    }

    /// Release status badge text ("ONGOING" / "ENDED" / "RELEASED"); shared by the details header
    /// and the Home hero.
    var statusBadgeLabel: String? {
        if let status = status?.trimmingCharacters(in: .whitespacesAndNewlines), !status.isEmpty {
            let lower = status.lowercased()
            switch lower {
            case "continuing", "returning series", "ongoing":
                return L10n.string("tvos_status_ongoing", fallback: "ONGOING")
            case "ended":
                return L10n.string("tvos_status_ended", fallback: "ENDED")
            case "canceled", "cancelled":
                return L10n.string("tvos_status_canceled", fallback: "CANCELED")
            case "in production":
                return L10n.string("tvos_status_in_production", fallback: "IN PRODUCTION")
            case "planned":
                return L10n.string("tvos_status_planned", fallback: "PLANNED")
            case "pilot":
                return L10n.string("tvos_status_pilot", fallback: "PILOT")
            case "rumored":
                return L10n.string("tvos_status_rumored", fallback: "RUMORED")
            case "released":
                return L10n.string("tvos_status_released", fallback: "RELEASED")
            default:
                return status.uppercased()
            }
        }
        if !isSeries && (released != nil || year != nil || releaseInfo != nil) {
            return L10n.string("tvos_status_released", fallback: "RELEASED")
        }
        return nil
    }

    /// Add-on catalog cards commonly omit fields that are available from their
    /// full `/meta` response. Keep the catalog's artwork/copy intact while
    /// filling what the hero and the landscape shelf artwork cannot otherwise
    /// display: runtime/status, and any missing/blank poster, backdrop, or
    /// title logo.
    var needsHeroMetadataEnrichment: Bool {
        let hasRuntime = runtime?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let hasStatus = status?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let hasLogo = logoUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let hasBackdrop = backgroundUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        return !hasRuntime || (isSeries && !hasStatus) || !hasLogo || !hasBackdrop
    }

    /// Search records also need both external identifiers so watched-state
    /// matching can resolve the same title as Discovery.
    var needsSearchMetadataEnrichment: Bool {
        needsHeroMetadataEnrichment
            || trimmedNonEmpty(imdbId) == nil
            || tmdbId == nil
    }

    /// Merges a refreshed `/meta` record into this catalog card. Catalog values
    /// win wherever they are present — so a source-provided logo is never
    /// replaced by a TMDB one — while missing or blank artwork (poster,
    /// backdrop, title logo), IMDb/TMDB ids, missing year, runtime, and status
    /// are filled from the full record. The refreshed record itself only
    /// carries TMDB artwork when that integration/artwork option is enabled, so
    /// a disabled TMDB can never inject or suppress logos here.
    func fillingMissingHeroMetadata(from fullMeta: NuvioMeta) -> NuvioMeta {
        let resolvedPoster = trimmedNonEmpty(posterUrl) ?? fullMeta.posterUrl
        let resolvedBackground = trimmedNonEmpty(backgroundUrl) ?? fullMeta.backgroundUrl
        let resolvedLandscape = trimmedNonEmpty(landscapePosterUrl) ?? fullMeta.landscapePosterUrl
        let resolvedLogo = trimmedNonEmpty(logoUrl) ?? fullMeta.logoUrl
        let resolvedRuntime = trimmedNonEmpty(runtime) ?? fullMeta.runtime
        let resolvedStatus = trimmedNonEmpty(status) ?? fullMeta.status

        return NuvioMeta(
            id: id,
            name: name,
            description: description,
            posterUrl: resolvedPoster,
            backgroundUrl: resolvedBackground,
            logoUrl: resolvedLogo,
            imdbId: imdbId ?? fullMeta.imdbId,
            tmdbId: tmdbId ?? fullMeta.tmdbId,
            type: type,
            year: year ?? fullMeta.year,
            genres: genres,
            rating: rating,
            releaseInfo: releaseInfo,
            runtime: resolvedRuntime,
            cast: cast,
            director: director,
            writer: writer,
            certification: certification ?? fullMeta.certification,
            country: country ?? fullMeta.country,
            language: language ?? fullMeta.language,
            released: released ?? fullMeta.released,
            status: resolvedStatus,
            videos: (videos?.isEmpty == false ? videos : nil) ?? fullMeta.videos,
            trailerYtIds: trailerYtIds,
            trailerStreams: (trailerStreams?.isEmpty == false ? trailerStreams : nil) ?? fullMeta.trailerStreams,
            externalRatings: externalRatings ?? fullMeta.externalRatings,
            posterShape: posterShape ?? fullMeta.posterShape,
            isFromAddon: isFromAddon ?? fullMeta.isFromAddon,
            landscapePosterUrl: resolvedLandscape
        )
    }

    /// Merges full metadata into a placeholder or partial card (such as Cloud
    /// files or library items without server artwork), filling missing posters,
    /// external IDs, descriptions, credits, and episode guides while keeping
    /// the current content identity by default.
    func enrichingMissingMetadata(
        from fullMeta: NuvioMeta,
        preservingID: Bool = true
    ) -> NuvioMeta {
        guard preservingID else { return fullMeta }

        let currentPoster = trimmedNonEmpty(posterUrl)
        let currentBackground = trimmedNonEmpty(backgroundUrl)
        let currentLandscape = trimmedNonEmpty(landscapePosterUrl)
        let currentLogo = trimmedNonEmpty(logoUrl)
        let currentImdb = trimmedNonEmpty(imdbId)
        let resolvedPoster = currentPoster ?? trimmedNonEmpty(fullMeta.posterUrl)
        let resolvedBackground = currentBackground ?? trimmedNonEmpty(fullMeta.backgroundUrl)
        let resolvedLandscape = currentLandscape ?? trimmedNonEmpty(fullMeta.landscapePosterUrl)
        let resolvedLogo = currentLogo ?? trimmedNonEmpty(fullMeta.logoUrl)
        let resolvedImdb = currentImdb ?? trimmedNonEmpty(fullMeta.imdbId)
        let resolvedName: String = {
            if let candidate = trimmedNonEmpty(fullMeta.name),
               currentPoster == nil && currentImdb == nil {
                return candidate
            }
            return trimmedNonEmpty(name) ?? trimmedNonEmpty(fullMeta.name) ?? name
        }()
        let resolvedVideos = (videos?.isEmpty == false ? videos : nil) ?? fullMeta.videos
        let resolvedType = (trimmedNonEmpty(type) == nil || (NuvioMeta.isSeriesType(fullMeta.type) && resolvedVideos?.isEmpty == false))
            ? fullMeta.type
            : type

        return NuvioMeta(
            id: id,
            name: resolvedName,
            description: trimmedNonEmpty(description) ?? trimmedNonEmpty(fullMeta.description),
            posterUrl: resolvedPoster,
            backgroundUrl: resolvedBackground,
            logoUrl: resolvedLogo,
            imdbId: resolvedImdb,
            tmdbId: tmdbId ?? fullMeta.tmdbId,
            type: resolvedType,
            year: year ?? fullMeta.year,
            genres: (genres?.isEmpty == false ? genres : nil) ?? fullMeta.genres,
            rating: rating ?? fullMeta.rating,
            releaseInfo: trimmedNonEmpty(releaseInfo) ?? trimmedNonEmpty(fullMeta.releaseInfo),
            runtime: trimmedNonEmpty(runtime) ?? trimmedNonEmpty(fullMeta.runtime),
            cast: (cast?.isEmpty == false ? cast : nil) ?? fullMeta.cast,
            director: (director?.isEmpty == false ? director : nil) ?? fullMeta.director,
            writer: (writer?.isEmpty == false ? writer : nil) ?? fullMeta.writer,
            certification: trimmedNonEmpty(certification) ?? trimmedNonEmpty(fullMeta.certification),
            country: trimmedNonEmpty(country) ?? trimmedNonEmpty(fullMeta.country),
            language: trimmedNonEmpty(language) ?? trimmedNonEmpty(fullMeta.language),
            released: trimmedNonEmpty(released) ?? trimmedNonEmpty(fullMeta.released),
            status: trimmedNonEmpty(status) ?? trimmedNonEmpty(fullMeta.status),
            videos: resolvedVideos,
            trailerYtIds: (trailerYtIds?.isEmpty == false ? trailerYtIds : nil) ?? fullMeta.trailerYtIds,
            trailerStreams: (trailerStreams?.isEmpty == false ? trailerStreams : nil) ?? fullMeta.trailerStreams,
            externalRatings: externalRatings ?? fullMeta.externalRatings,
            posterShape: posterShape ?? fullMeta.posterShape,
            isFromAddon: isFromAddon ?? fullMeta.isFromAddon,
            landscapePosterUrl: resolvedLandscape
        )
    }

    /// Search-specific merge for a compact result and its refreshed `/meta`
    /// record. For Cinemeta search records, artwork can be stale even when it
    /// is present, so the refreshed poster, backdrop, and logo win. For third-party
    /// add-on results with custom artwork, the catalog poster is kept intact.
    func mergingSearchMetadata(from fullMeta: NuvioMeta, preferAddonArtwork: Bool = true) -> NuvioMeta {
        let keepCatalogPoster = preferAddonArtwork && isFromAddon == true && (trimmedNonEmpty(posterUrl) != nil || trimmedNonEmpty(landscapePosterUrl) != nil)
        let resolvedPoster = keepCatalogPoster
            ? (trimmedNonEmpty(posterUrl) ?? trimmedNonEmpty(fullMeta.posterUrl))
            : (trimmedNonEmpty(fullMeta.posterUrl) ?? trimmedNonEmpty(posterUrl))
        let resolvedLandscape = (keepCatalogPoster ? trimmedNonEmpty(landscapePosterUrl) : nil)
            ?? trimmedNonEmpty(fullMeta.landscapePosterUrl)
            ?? trimmedNonEmpty(landscapePosterUrl)
        let resolvedBackground = (keepCatalogPoster ? trimmedNonEmpty(backgroundUrl) : nil)
            ?? trimmedNonEmpty(fullMeta.backgroundUrl)
            ?? trimmedNonEmpty(backgroundUrl)
        let resolvedLogo = (keepCatalogPoster ? trimmedNonEmpty(logoUrl) : nil)
            ?? trimmedNonEmpty(fullMeta.logoUrl)
            ?? trimmedNonEmpty(logoUrl)
        let heroMerged = fillingMissingHeroMetadata(from: fullMeta)

        return NuvioMeta(
            id: id,
            name: name,
            description: description,
            posterUrl: resolvedPoster,
            backgroundUrl: resolvedBackground,
            logoUrl: resolvedLogo,
            imdbId: trimmedNonEmpty(imdbId) ?? trimmedNonEmpty(fullMeta.imdbId),
            tmdbId: tmdbId ?? fullMeta.tmdbId,
            type: type,
            year: year ?? fullMeta.year,
            genres: genres,
            rating: rating,
            releaseInfo: releaseInfo,
            runtime: heroMerged.runtime,
            cast: cast,
            director: director,
            writer: writer,
            certification: certification ?? fullMeta.certification,
            country: country ?? fullMeta.country,
            language: language ?? fullMeta.language,
            released: released ?? fullMeta.released,
            status: heroMerged.status,
            // Search cards start with compact catalog records, which often
            // have no guide at all. Keep the refreshed guide so a watched
            // checkmark can resolve series completion directly on the card
            // after background enrichment, without another metadata fetch.
            videos: videos ?? fullMeta.videos,
            trailerYtIds: trailerYtIds ?? fullMeta.trailerYtIds,
            trailerStreams: (trailerStreams?.isEmpty == false ? trailerStreams : nil) ?? fullMeta.trailerStreams,
            externalRatings: externalRatings,
            posterShape: posterShape ?? fullMeta.posterShape,
            isFromAddon: isFromAddon ?? fullMeta.isFromAddon,
            landscapePosterUrl: resolvedLandscape
        )
    }

    /// Preserves existing transient enrichment fields (external ratings badges,
    /// cast/director/writer credits) from a previously resolved `NuvioMeta` instance
    /// when merging with a newly fetched full `/meta` record that does not provide them.
    func preservingEnrichment(from existing: NuvioMeta?) -> NuvioMeta {
        guard let existing, matches(id: existing.id) || existing.matches(id: id) else { return self }
        var resolved = self
        if let existingRatings = existing.externalRatings, !existingRatings.isEmpty {
            // The ratings already shown (MDBList's, the add-ons') stay when the full title brings
            // only its own, as an AniList title does with its AniList score.
            resolved = resolved.addingRatings(existingRatings)
        } else if resolved.externalRatings == nil, let existingRatings = existing.externalRatings {
            resolved = resolved.withExternalRatings(existingRatings)
        }
        let castToUse = (resolved.cast == nil || resolved.cast?.isEmpty == true) ? existing.cast : resolved.cast
        let directorToUse = (resolved.director == nil || resolved.director?.isEmpty == true) ? existing.director : resolved.director
        let writerToUse = (resolved.writer == nil || resolved.writer?.isEmpty == true) ? existing.writer : resolved.writer
        let certToUse = (resolved.certification == nil || resolved.certification?.isEmpty == true) ? existing.certification : resolved.certification
        let genresToUse = (resolved.genres == nil || resolved.genres?.isEmpty == true) ? existing.genres : resolved.genres
        let trailerStreamsToUse = (resolved.trailerStreams?.isEmpty == false) ? resolved.trailerStreams : existing.trailerStreams

        if castToUse != resolved.cast || directorToUse != resolved.director || writerToUse != resolved.writer || certToUse != resolved.certification || genresToUse != resolved.genres || trailerStreamsToUse != resolved.trailerStreams {
            resolved = NuvioMeta(
                id: resolved.id,
                name: resolved.name,
                description: resolved.description,
                posterUrl: resolved.posterUrl,
                backgroundUrl: resolved.backgroundUrl,
                logoUrl: resolved.logoUrl,
                imdbId: resolved.imdbId,
                tmdbId: resolved.tmdbId,
                type: resolved.type,
                year: resolved.year,
                genres: genresToUse,
                rating: resolved.rating,
                releaseInfo: resolved.releaseInfo,
                runtime: resolved.runtime,
                cast: castToUse,
                director: directorToUse,
                writer: writerToUse,
                certification: certToUse,
                country: resolved.country,
                language: resolved.language,
                released: resolved.released,
                status: resolved.status,
                videos: resolved.videos,
                trailerYtIds: resolved.trailerYtIds,
                trailerStreams: trailerStreamsToUse,
                externalRatings: resolved.externalRatings,
                posterShape: resolved.posterShape,
                isFromAddon: resolved.isFromAddon ?? existing.isFromAddon,
                landscapePosterUrl: resolved.landscapePosterUrl
            )
        }
        return resolved
    }

    func withPosterUrl(_ newPosterUrl: String?) -> NuvioMeta {
        guard posterUrl != newPosterUrl else { return self }
        return NuvioMeta(
            id: id,
            name: name,
            description: description,
            posterUrl: newPosterUrl,
            backgroundUrl: backgroundUrl,
            logoUrl: logoUrl,
            imdbId: imdbId,
            tmdbId: tmdbId,
            type: type,
            year: year,
            genres: genres,
            rating: rating,
            releaseInfo: releaseInfo,
            runtime: runtime,
            cast: cast,
            director: director,
            writer: writer,
            certification: certification,
            country: country,
            language: language,
            released: released,
            status: status,
            videos: videos,
            trailerYtIds: trailerYtIds,
            trailerStreams: trailerStreams,
            externalRatings: externalRatings,
            posterShape: posterShape,
            isFromAddon: isFromAddon,
            landscapePosterUrl: landscapePosterUrl
        )
    }

    func withImdbId(_ newImdbId: String?) -> NuvioMeta {
        guard imdbId != newImdbId else { return self }
        return NuvioMeta(
            id: id,
            name: name,
            description: description,
            posterUrl: posterUrl,
            backgroundUrl: backgroundUrl,
            logoUrl: logoUrl,
            imdbId: newImdbId,
            tmdbId: tmdbId,
            type: type,
            year: year,
            genres: genres,
            rating: rating,
            releaseInfo: releaseInfo,
            runtime: runtime,
            cast: cast,
            director: director,
            writer: writer,
            certification: certification,
            country: country,
            language: language,
            released: released,
            status: status,
            videos: videos,
            trailerYtIds: trailerYtIds,
            trailerStreams: trailerStreams,
            externalRatings: externalRatings,
            posterShape: posterShape,
            isFromAddon: isFromAddon,
            landscapePosterUrl: landscapePosterUrl
        )
    }

    func withTmdbId(_ newTmdbId: Int?) -> NuvioMeta {
        guard tmdbId != newTmdbId else { return self }
        return NuvioMeta(
            id: id,
            name: name,
            description: description,
            posterUrl: posterUrl,
            backgroundUrl: backgroundUrl,
            logoUrl: logoUrl,
            imdbId: imdbId,
            tmdbId: newTmdbId,
            type: type,
            year: year,
            genres: genres,
            rating: rating,
            releaseInfo: releaseInfo,
            runtime: runtime,
            cast: cast,
            director: director,
            writer: writer,
            certification: certification,
            country: country,
            language: language,
            released: released,
            status: status,
            videos: videos,
            trailerYtIds: trailerYtIds,
            trailerStreams: trailerStreams,
            externalRatings: externalRatings,
            posterShape: posterShape,
            isFromAddon: isFromAddon,
            landscapePosterUrl: landscapePosterUrl
        )
    }

    func withCertification(_ newCertification: String?) -> NuvioMeta {
        NuvioMeta(
            id: id,
            name: name,
            description: description,
            posterUrl: posterUrl,
            backgroundUrl: backgroundUrl,
            logoUrl: logoUrl,
            imdbId: imdbId,
            tmdbId: tmdbId,
            type: type,
            year: year,
            genres: genres,
            rating: rating,
            releaseInfo: releaseInfo,
            runtime: runtime,
            cast: cast,
            director: director,
            writer: writer,
            certification: newCertification ?? certification,
            country: country,
            language: language,
            released: released,
            status: status,
            videos: videos,
            trailerYtIds: trailerYtIds,
            trailerStreams: trailerStreams,
            externalRatings: externalRatings,
            posterShape: posterShape,
            isFromAddon: isFromAddon,
            landscapePosterUrl: landscapePosterUrl
        )
    }

    /// This title's ratings, then `others` of the sources it has none of: its own score replaces
    /// another's copy of it.
    func addingRatings(_ others: [NuvioExternalRating]) -> NuvioMeta {
        let own = externalRatings ?? []
        let ownSources = Set(own.map { AddonRatingsService.normalizedSourceKey($0.source) })
        let added = others.filter { !ownSources.contains(AddonRatingsService.normalizedSourceKey($0.source)) }
        guard !added.isEmpty else { return self }
        return withExternalRatings(own + added)
    }

    func withExternalRatings(_ ratings: [NuvioExternalRating]) -> NuvioMeta {
        NuvioMeta(
            id: id,
            name: name,
            description: description,
            posterUrl: posterUrl,
            backgroundUrl: backgroundUrl,
            logoUrl: logoUrl,
            imdbId: imdbId,
            tmdbId: tmdbId,
            type: type,
            year: year,
            genres: genres,
            rating: rating,
            releaseInfo: releaseInfo,
            runtime: runtime,
            cast: cast,
            director: director,
            writer: writer,
            certification: certification,
            country: country,
            language: language,
            released: released,
            status: status,
            videos: videos,
            trailerYtIds: trailerYtIds,
            trailerStreams: trailerStreams,
            externalRatings: ratings.isEmpty ? nil : ratings,
            posterShape: posterShape,
            isFromAddon: isFromAddon,
            landscapePosterUrl: landscapePosterUrl
        )
    }

    func withVideos(_ newVideos: [NuvioVideo]?) -> NuvioMeta {
        let videosToUse = newVideos ?? videos
        let hasVideos = videosToUse?.isEmpty == false
        let resolvedType = (hasVideos && !Self.isSeriesType(type)) ? "series" : type
        return NuvioMeta(
            id: id,
            name: name,
            description: description,
            posterUrl: posterUrl,
            backgroundUrl: backgroundUrl,
            logoUrl: logoUrl,
            imdbId: imdbId,
            tmdbId: tmdbId,
            type: resolvedType,
            year: year,
            genres: genres,
            rating: rating,
            releaseInfo: releaseInfo,
            runtime: runtime,
            cast: cast,
            director: director,
            writer: writer,
            certification: certification,
            country: country,
            language: language,
            released: released,
            status: status,
            videos: videosToUse,
            trailerYtIds: trailerYtIds,
            trailerStreams: trailerStreams,
            externalRatings: externalRatings,
            posterShape: posterShape,
            isFromAddon: isFromAddon,
            landscapePosterUrl: landscapePosterUrl
        )
    }

    /// Returns a copy whose matching `(season, episode)` entry in `videos`
    /// carries `released`, so `ContinueWatchingItem.effectiveEpisodeReleaseDate`
    /// (which prefers `meta.videos` over `item.released`) reflects an enriched
    /// episode air date without discarding the rest of the guide.
    func updatingEpisodeReleaseDate(
        season: Int?,
        episode: Int?,
        released: String?
    ) -> NuvioMeta {
        guard let season, let episode,
              let released = EpisodeReleasePolicy.firstValidRelease(released),
              let videos,
              let index = videos.firstIndex(where: { $0.season == season && $0.episode == episode }),
              EpisodeReleasePolicy.firstValidRelease(videos[index].released) != released else {
            return self
        }
        var updated = videos
        let current = updated[index]
        updated[index] = NuvioVideo(
            id: current.id,
            title: current.title,
            season: current.season,
            episode: current.episode,
            thumbnail: current.thumbnail,
            overview: current.overview,
            released: released,
            rating: current.rating
        )
        return withVideos(updated)
    }

    init(
        id: String,
        name: String,
        description: String? = nil,
        posterUrl: String? = nil,
        backgroundUrl: String? = nil,
        logoUrl: String? = nil,
        imdbId: String? = nil,
        tmdbId: Int? = nil,
        type: String,
        year: Int? = nil,
        genres: [String]? = nil,
        rating: Double? = nil,
        releaseInfo: String? = nil,
        runtime: String? = nil,
        cast: [String]? = nil,
        director: [String]? = nil,
        writer: [String]? = nil,
        certification: String? = nil,
        country: String? = nil,
        language: String? = nil,
        released: String? = nil,
        status: String? = nil,
        videos: [NuvioVideo]? = nil,
        trailerYtIds: [String]? = nil,
        trailerStreams: [NuvioTrailerStream]? = nil,
        externalRatings: [NuvioExternalRating]? = nil,
        posterShape: String? = nil,
        isFromAddon: Bool? = nil,
        landscapePosterUrl: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.posterUrl = posterUrl
        self.backgroundUrl = backgroundUrl
        self.logoUrl = logoUrl
        self.imdbId = imdbId
        self.tmdbId = tmdbId
        self.type = type
        self.year = year
        self.genres = genres
        self.rating = rating
        self.releaseInfo = releaseInfo
        self.runtime = runtime
        self.cast = cast
        self.director = director
        self.writer = writer
        self.certification = certification
        self.country = country
        self.language = language
        self.released = released
        self.status = status
        self.videos = videos
        self.trailerYtIds = trailerYtIds
        self.trailerStreams = trailerStreams
        self.externalRatings = externalRatings
        self.posterShape = posterShape
        self.isFromAddon = isFromAddon
        self.landscapePosterUrl = landscapePosterUrl
    }

    func withIsFromAddon(_ isFromAddon: Bool?) -> NuvioMeta {
        NuvioMeta(
            id: id,
            name: name,
            description: description,
            posterUrl: posterUrl,
            backgroundUrl: backgroundUrl,
            logoUrl: logoUrl,
            imdbId: imdbId,
            tmdbId: tmdbId,
            type: type,
            year: year,
            genres: genres,
            rating: rating,
            releaseInfo: releaseInfo,
            runtime: runtime,
            cast: cast,
            director: director,
            writer: writer,
            certification: certification,
            country: country,
            language: language,
            released: released,
            status: status,
            videos: videos,
            trailerYtIds: trailerYtIds,
            trailerStreams: trailerStreams,
            externalRatings: externalRatings,
            posterShape: posterShape,
            isFromAddon: isFromAddon,
            landscapePosterUrl: landscapePosterUrl
        )
    }
}

/// The last answer, kept for the last question: for a lookup every card makes in its body,
/// each time with the same setting.
final class LastValueMemo<Input: Equatable, Output>: @unchecked Sendable {
    private let lock = NSLock()
    private var last: (input: Input, output: Output)?

    func value(for input: Input, compute: (Input) -> Output) -> Output {
        lock.lock()
        defer { lock.unlock() }
        if let last, last.input == input { return last.output }
        let output = compute(input)
        last = (input, output)
        return output
    }
}

enum CustomPosterScreen: String, CaseIterable, Hashable, Identifiable, Sendable {
    case home
    case continueWatching = "continue_watching"
    case collections
    case library
    case search
    case details
    case tvRecommendations = "tv_recommendations"

    var id: String { rawValue }

    static let tvOSScreens: [CustomPosterScreen] = allCases.filter { $0 != .tvRecommendations }

    var title: String {
        switch self {
        case .home: return L10n.string("nav_home", fallback: "Home")
        case .continueWatching: return L10n.string("home_continue_watching", fallback: "Continue Watching")
        case .collections: return L10n.string("tmdb_collections_title", fallback: "Collections")
        case .library: return L10n.string("nav_library", fallback: "Library")
        case .search: return L10n.string("nav_search", fallback: "Search")
        case .details: return L10n.string("action_details", fallback: "Details")
        case .tvRecommendations: return L10n.string("tvos_custom_poster_tv_recommendations", fallback: "TV Recommendations")
        }
    }

    /// Every poster card asks this in its body, with the same setting each time: answered once
    /// per setting, not split and lowercased for every card on every redraw.
    private static let storageValueMemo = LastValueMemo<String?, Set<CustomPosterScreen>>()

    static func fromStorageValue(_ rawValue: String?) -> Set<CustomPosterScreen> {
        storageValueMemo.value(for: rawValue, compute: parseStorageValue)
    }

    private static func parseStorageValue(_ rawValue: String?) -> Set<CustomPosterScreen> {
        guard let rawValue else { return Set(allCases) }
        let keys = rawValue
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        if keys.isEmpty || keys.allSatisfy(\.isEmpty) || keys.contains("none") {
            return []
        }
        if keys.contains("all") { return Set(allCases) }
        return Set(keys.compactMap(CustomPosterScreen.init(rawValue:)))
    }

    static func storageValue(for screens: Set<CustomPosterScreen>) -> String {
        if screens.isEmpty { return "none" }
        return allCases.filter(screens.contains).map(\.rawValue).joined(separator: ",")
    }
}

enum CustomPosterURLResolver {
    struct ContentIDs: Equatable, Sendable {
        let id: String
        let imdbId: String?
        let tmdbId: String?
        let tvdbId: String?
        let kitsuId: String?
        let anilistId: String?
        let malId: String?
        let anidbId: String?

        init(
            id: String,
            imdbId: String? = nil,
            tmdbId: String? = nil,
            tvdbId: String? = nil,
            kitsuId: String? = nil,
            anilistId: String? = nil,
            malId: String? = nil,
            anidbId: String? = nil
        ) {
            self.id = id
            self.imdbId = imdbId
            self.tmdbId = tmdbId
            self.tvdbId = tvdbId
            self.kitsuId = kitsuId
            self.anilistId = anilistId
            self.malId = malId
            self.anidbId = anidbId
        }
    }

    private static let rpdbDomains = [
        "ratingposterdb.com",
        "aioratings.com",
        "top-posters.com",
        "btttr.cc"
    ]

    private static let pipeRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: "\\{([a-zA-Z0-9_]+(?:\\|[a-zA-Z0-9_]+)+)(\\?)?\\}",
            options: []
        )
    }()

    static func extractIDs(metaId: String, explicitImdbId: String? = nil) -> ContentIDs {
        var imdbId: String? = nil
        var tmdbId: String? = nil
        var tvdbId: String? = nil
        var kitsuId: String? = nil
        var anilistId: String? = nil
        var malId: String? = nil
        var anidbId: String? = nil

        let trimmedId = metaId.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedId.hasPrefix("tt") {
            imdbId = trimmedId
        } else if trimmedId.hasPrefix("tmdb:") {
            tmdbId = String(trimmedId.dropFirst("tmdb:".count))
        } else if trimmedId.hasPrefix("tvdb:") {
            tvdbId = String(trimmedId.dropFirst("tvdb:".count))
        } else if trimmedId.hasPrefix("kitsu:") {
            kitsuId = String(trimmedId.dropFirst("kitsu:".count))
        } else if trimmedId.hasPrefix("anilist:") {
            anilistId = String(trimmedId.dropFirst("anilist:".count))
        } else if trimmedId.hasPrefix("mal:") {
            malId = String(trimmedId.dropFirst("mal:".count))
        } else if trimmedId.hasPrefix("anidb:") {
            anidbId = String(trimmedId.dropFirst("anidb:".count))
        }

        if let explicit = explicitImdbId?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            imdbId = explicit
        }

        return ContentIDs(
            id: trimmedId,
            imdbId: imdbId,
            tmdbId: tmdbId,
            tvdbId: tvdbId,
            kitsuId: kitsuId,
            anilistId: anilistId,
            malId: malId,
            anidbId: anidbId
        )
    }

    static func extractIDs(from meta: NuvioMeta) -> ContentIDs {
        let metaId = meta.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let extracted = extractIDs(metaId: metaId)

        let explicitImdb = NuvioMeta.canonicalImdbID(from: meta.imdbId ?? "")
            ?? NuvioMeta.canonicalImdbID(from: metaId)
        let resolvedImdb = explicitImdb ?? extracted.imdbId

        let explicitTmdb = meta.tmdbId.flatMap { $0 > 0 ? String($0) : nil }
            ?? namespacedTMDBID(from: metaId)
        let resolvedTmdb = explicitTmdb ?? extracted.tmdbId

        return ContentIDs(
            id: extracted.id,
            imdbId: resolvedImdb,
            tmdbId: resolvedTmdb,
            tvdbId: extracted.tvdbId,
            kitsuId: extracted.kitsuId,
            anilistId: extracted.anilistId,
            malId: extracted.malId,
            anidbId: extracted.anidbId
        )
    }

    static func resolve(
        pattern: String,
        meta: NuvioMeta,
        shape: String = "poster"
    ) -> String? {
        // No usable pattern (most often none is set): nothing to read from the title.
        guard preparedPatternMemo.value(for: pattern, compute: preparePattern) != nil else { return nil }
        let ids = extractIDs(from: meta)
        let contentType = meta.isSeries ? "series" : "movie"
        return resolve(pattern: pattern, ids: ids, type: contentType, shape: shape)
    }

    static func resolve(
        pattern: String,
        meta: NuvioMeta,
        screen: CustomPosterScreen,
        enabledScreens: String?,
        shape: String = "poster"
    ) -> String? {
        guard CustomPosterScreen.fromStorageValue(enabledScreens).contains(screen) else { return nil }
        return resolve(pattern: pattern, meta: meta, shape: shape)
    }

    static func sanitizePattern(_ input: String) -> String {
        var trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // Automatically extract pattern from JSON payloads (e.g. copied config exports or backups)
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
            if let data = trimmed.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let candidateKeys = [
                    "pattern",
                    "custom_poster_url_pattern",
                    "customPosterURLPattern",
                    "url",
                    "poster",
                    "poster_url",
                    "posterUrl",
                    "template",
                    "custom_poster_url"
                ]
                for key in candidateKeys {
                    if let val = json[key] as? String, !val.isEmpty {
                        trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                        break
                    }
                }
                if trimmed.hasPrefix("{") {
                    for (_, val) in json {
                        if let str = val as? String {
                            let candidate = str.trimmingCharacters(in: .whitespacesAndNewlines)
                            if candidate.lowercased().hasPrefix("http://") || candidate.lowercased().hasPrefix("https://") {
                                trimmed = candidate
                                break
                            }
                        }
                    }
                }
            }
        }

        // Strip enclosing quotes if copied with wrapping quotes
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return trimmed
    }

    static func resolve(
        pattern: String,
        ids: ContentIDs,
        type: String,
        shape: String = "poster"
    ) -> String? {
        guard let prepared = preparedPatternMemo.value(for: pattern, compute: preparePattern) else { return nil }
        if prepared.isRPDBFamily {
            return resolveRPDBWithFallback(pattern: prepared.decoded, ids: ids, type: type, shape: shape)
        } else {
            return resolvePattern(pattern: prepared.decoded, ids: ids, type: type, shape: shape)
        }
    }

    private struct PreparedPattern {
        let decoded: String
        let isRPDBFamily: Bool
    }

    /// The pattern as cards use it, made once per pattern: every poster card resolves its
    /// artwork in its body, and made each time it was trimmed, decoded and matched against a
    /// regular expression (built anew) for every card on every redraw.
    private static let preparedPatternMemo = LastValueMemo<String, PreparedPattern?>()

    private static func preparePattern(_ pattern: String) -> PreparedPattern? {
        let trimmedPattern = sanitizePattern(pattern)
        if trimmedPattern.isEmpty { return nil }

        let decoded = decodePatternPlaceholders(trimmedPattern)
        if !containsPlaceholder(decoded) { return nil }
        return PreparedPattern(decoded: decoded, isRPDBFamily: isRPDBFamily(decoded))
    }

    private static func resolvePattern(
        pattern: String,
        ids: ContentIDs,
        type: String,
        shape: String
    ) -> String? {
        guard ["poster", "landscape", "square"].contains(shape) else { return nil }

        let supportsShape = pattern.contains("{shape}") || pattern.contains("{shape?}")
        if !supportsShape && shape != "poster" {
            return nil
        }

        let (rawId, rawIdType) = extractRawIDAndType(ids: ids)
        let typedRawId: String
        if rawIdType == "tmdb", let tmdb = ids.tmdbId, !tmdb.isEmpty {
            typedRawId = tmdb
        } else if rawIdType == "tvdb", let tvdb = ids.tvdbId, !tvdb.isEmpty {
            typedRawId = tvdb
        } else {
            typedRawId = rawId
        }
        let typedId = formatTypedID(rawID: typedRawId, idType: rawIdType, contentType: type)

        let idLookup: [String: String] = [
            "id": ids.id,
            "stremio_id": ids.id,
            "id_type": rawIdType,
            "typed_id": typedId,
            "type": type,
            "shape": shape,
            "imdb_id": ids.imdbId ?? "",
            "tmdb_id": ids.tmdbId ?? "",
            "tvdb_id": ids.tvdbId ?? "",
            "kitsu_id": ids.kitsuId ?? "",
            "anilist_id": ids.anilistId ?? "",
            "mal_id": ids.malId ?? "",
            "anidb_id": ids.anidbId ?? ""
        ]

        guard var url = resolvePipePlaceholders(pattern: pattern, lookup: idLookup) else {
            return nil
        }

        for (key, value) in idLookup {
            let optional = "{\(key)?}"
            if url.contains(optional) {
                url = url.replacingOccurrences(of: optional, with: value)
            }
            let placeholder = "{\(key)}"
            if url.contains(placeholder) {
                if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return nil
                }
                url = url.replacingOccurrences(of: placeholder, with: value)
            }
        }

        // Resolve any remaining optional placeholders {xxx?} to empty string
        url = url.replacingOccurrences(
            of: "\\{[a-zA-Z0-9_]+\\?\\}",
            with: "",
            options: .regularExpression
        )

        if url.range(of: "\\{[^}]+\\}", options: .regularExpression) != nil {
            return nil
        }

        guard !url.isEmpty,
              !url.contains(where: \.isWhitespace) else {
            return nil
        }

        let validURL: URL?
        if let components = URLComponents(string: url),
           let scheme = components.scheme?.lowercased(),
           scheme == "http" || scheme == "https",
           let host = components.host, !host.isEmpty,
           let u = components.url {
            validURL = u
        } else if let u = URL(string: url),
                  let scheme = u.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = u.host, !host.isEmpty {
            validURL = u
        } else {
            return nil
        }

        return validURL?.absoluteString ?? url
    }

    private static func resolvePipePlaceholders(pattern: String, lookup: [String: String]) -> String? {
        guard let regex = pipeRegex else { return pattern }
        var url = pattern
        while let match = regex.firstMatch(in: url, options: [], range: NSRange(location: 0, length: (url as NSString).length)) {
            let nsURL = url as NSString
            let fullToken = nsURL.substring(with: match.range(at: 0))
            let keysBody = nsURL.substring(with: match.range(at: 1))
            let isOptional = match.range(at: 2).location != NSNotFound
            let keys = keysBody.split(separator: "|").map(String.init)

            let resolved = keys.lazy.compactMap { key -> String? in
                guard let val = lookup[key], !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return nil
                }
                return val
            }.first

            if let resolved {
                url = url.replacingOccurrences(of: fullToken, with: resolved)
            } else if isOptional {
                url = url.replacingOccurrences(of: fullToken, with: "")
            } else {
                return nil
            }
        }
        return url
    }

    private static func extractRawIDAndType(ids: ContentIDs) -> (rawID: String, rawIDType: String) {
        let metaId = ids.id
        if metaId.hasPrefix("tt") {
            return (metaId, "imdb")
        } else if let colonIndex = metaId.firstIndex(of: ":") {
            let prefix = String(metaId[..<colonIndex])
            let rawId = String(metaId[metaId.index(after: colonIndex)...])
            return (rawId, prefix)
        } else {
            return (metaId, "unknown")
        }
    }

    private static func formatTypedID(rawID: String, idType: String, contentType: String) -> String {
        if idType == "imdb" { return rawID }
        if idType == "tmdb" || idType == "tvdb" {
            let prefix = contentType == "movie" ? "movie" : "series"
            return "\(prefix)-\(rawID)"
        }
        return rawID
    }

    private static func isRPDBFamily(_ pattern: String) -> Bool {
        rpdbDomains.contains { pattern.contains($0) }
    }

    private static func containsPlaceholder(_ pattern: String) -> Bool {
        pattern.range(of: "\\{[a-zA-Z0-9_]+[|?]?", options: .regularExpression) != nil
    }

    private static func decodePatternPlaceholders(_ rawPattern: String) -> String {
        rawPattern
            .replacingOccurrences(of: "%7B", with: "{", options: .caseInsensitive)
            .replacingOccurrences(of: "%7D", with: "}", options: .caseInsensitive)
            .replacingOccurrences(of: "%7C", with: "|", options: .caseInsensitive)
    }

    private static func resolveRPDBWithFallback(
        pattern: String,
        ids: ContentIDs,
        type: String,
        shape: String
    ) -> String? {
        if let direct = resolvePattern(pattern: pattern, ids: ids, type: type, shape: shape) {
            return direct
        }

        let typePrefix = type == "movie" ? "movie" : "series"
        var fallbacks: [String] = []

        if pattern.contains("{imdb_id}") {
            if let tmdbId = ids.tmdbId, !tmdbId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fallbacks.append(
                    pattern
                        .replacingOccurrences(of: "/imdb/", with: "/tmdb/")
                        .replacingOccurrences(of: "{imdb_id}", with: "\(typePrefix)-\(tmdbId)")
                )
            }
            if let tvdbId = ids.tvdbId, !tvdbId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fallbacks.append(
                    pattern
                        .replacingOccurrences(of: "/imdb/", with: "/tvdb/")
                        .replacingOccurrences(of: "{imdb_id}", with: "\(typePrefix)-\(tvdbId)")
                )
            }
        } else if pattern.contains("{tmdb_id}") || pattern.contains("{type}-{tmdb_id}") {
            if let imdbId = ids.imdbId, !imdbId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fallbacks.append(
                    pattern
                        .replacingOccurrences(of: "/tmdb/", with: "/imdb/")
                        .replacingOccurrences(of: "\(typePrefix)-{tmdb_id}", with: imdbId)
                        .replacingOccurrences(of: "{type}-{tmdb_id}", with: imdbId)
                        .replacingOccurrences(of: "{tmdb_id}", with: imdbId)
                )
            }
            if let tvdbId = ids.tvdbId, !tvdbId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fallbacks.append(
                    pattern
                        .replacingOccurrences(of: "/tmdb/", with: "/tvdb/")
                        .replacingOccurrences(of: "{tmdb_id}", with: tvdbId)
                )
            }
        } else if pattern.contains("{tvdb_id}") || pattern.contains("{type}-{tvdb_id}") {
            if let imdbId = ids.imdbId, !imdbId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fallbacks.append(
                    pattern
                        .replacingOccurrences(of: "/tvdb/", with: "/imdb/")
                        .replacingOccurrences(of: "\(typePrefix)-{tvdb_id}", with: imdbId)
                        .replacingOccurrences(of: "{type}-{tvdb_id}", with: imdbId)
                        .replacingOccurrences(of: "{tvdb_id}", with: imdbId)
                )
            }
            if let tmdbId = ids.tmdbId, !tmdbId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fallbacks.append(
                    pattern
                        .replacingOccurrences(of: "/tvdb/", with: "/tmdb/")
                        .replacingOccurrences(of: "{tvdb_id}", with: tmdbId)
                )
            }
        }

        for fallback in fallbacks {
            if let resolved = resolvePattern(pattern: fallback, ids: ids, type: type, shape: shape) {
                return resolved
            }
        }

        return nil
    }

    private static func namespacedTMDBID(from rawID: String) -> String? {
        let parts = rawID.split(whereSeparator: { $0 == ":" || $0 == "/" })
        guard parts.contains(where: { $0.caseInsensitiveCompare("tmdb") == .orderedSame }),
              let candidate = parts.last,
              let value = Int(candidate), value > 0 else {
            return nil
        }
        return String(value)
    }
}

/// A single series episode (Stremio `videos[]`).
struct NuvioVideo: Identifiable, Codable, Hashable, Sendable {
    let id: String          // e.g. "tt0903747:1:1"
    let title: String
    let season: Int
    let episode: Int
    let thumbnail: String?
    let overview: String?
    let released: String?
    let rating: String?

    init(
        id: String,
        title: String,
        season: Int = 0,
        episode: Int = 0,
        thumbnail: String? = nil,
        overview: String? = nil,
        released: String? = nil,
        rating: String? = nil
    ) {
        self.id = id
        self.title = title
        self.season = season
        self.episode = episode
        self.thumbnail = thumbnail
        self.overview = overview
        self.released = released
        self.rating = rating
    }

    init(
        id: String,
        title: String,
        released: String?,
        season: Int,
        episode: Int,
        thumbnail: String? = nil,
        overview: String? = nil,
        rating: String? = nil
    ) {
        self.id = id
        self.title = title
        self.season = season
        self.episode = episode
        self.thumbnail = thumbnail
        self.overview = overview
        self.released = released
        self.rating = rating
    }
}

extension NuvioMeta {
    /// Returns the stream lookup id for an episode. Metadata enrichment can
    /// replace Cinemeta's IMDb episode id with a TMDB id, while stream add-ons
    /// still expect the parent series id plus season/episode.
    func canonicalEpisodeStreamId(for video: NuvioVideo) -> String {
        let rawId = video.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let parentId = streamId.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = ":\(video.season):\(video.episode)"

        if rawId.hasSuffix(suffix) {
            let rawParentId = String(rawId.dropLast(suffix.count))
            let rawIMDbId = Self.canonicalImdbID(from: rawParentId)
            let metaIMDbId = Self.canonicalImdbID(from: parentId)

            // Preserve a correctly namespaced IMDb id, but normalize its case.
            if let rawIMDbId, rawIMDbId == metaIMDbId {
                return "\(rawIMDbId)\(suffix)"
            }

            // Non-IMDb providers can be valid when the metadata uses the same
            // provider namespace for the parent and the episode.
            if metaIMDbId == nil,
               rawParentId.caseInsensitiveCompare(parentId) == .orderedSame {
                return rawId
            }
        }

        if let metaIMDbId = Self.canonicalImdbID(from: parentId) {
            return "\(metaIMDbId)\(suffix)"
        }
        return rawId
    }

    /// Canonical lookup id for external subtitle add-ons and plugins.
    /// Uses `canonicalEpisodeStreamId(for:)` / `streamId` so library and server
    /// titles (`plex-`, `jellyfin-`, `tmdb:`) query by their IMDb id + S/E
    /// instead of a synthetic local id.
    func subtitleContentId(
        currentEpisode: NuvioVideo?,
        subtitle: String = "",
        streamURL: String? = nil
    ) -> String {
        if let currentEpisode {
            return canonicalEpisodeStreamId(for: currentEpisode)
        }
        if isSeries {
            let numbers = EpisodeTagResolver.episodeNumbers(in: subtitle)
                ?? streamURL.flatMap { EpisodeTagResolver.episodeNumbers(in: $0) }
            if let numbers {
                return "\(streamId):\(numbers.season):\(numbers.episode)"
            }
        }
        return streamId
    }
}

enum EpisodeReleasePolicy {
    static let showUnairedNextUpKey = "nuvio.tv.settings.layout.showUnairedNextUp"
    static let upcomingNextSeasonWindowDays = 7
    /// The window during which an aired up-next episode is presented as new.
    static let newEpisodeWindowDays = 60

    // ISO8601DateFormatter is expensive to construct and its instances are
    // shared behind this lock because release dates are read from SwiftUI and
    // sync work on several threads. Keep both successful and failed parses so
    // malformed metadata cannot repeatedly take the formatter path.
    // Cache sized for large-season series (1000+ episodes like One Piece).
    private static let releaseDateCacheLimit = 4096
    private static let releaseDateCacheLock = NSLock()
    private static let fractionalISO8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let standardISO8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    private struct CachedReleaseDate {
        let value: Date?
        let hasTimeComponent: Bool
    }
    private static var releaseDateCache: [String: CachedReleaseDate] = [:]
    private static var releaseDateCacheOrder: [String] = []

    static var showUnairedNextUp: Bool {
        if ProfileSettings.current.object(forKey: showUnairedNextUpKey) == nil {
            return true
        }
        return ProfileSettings.current.bool(forKey: showUnairedNextUpKey)
    }

    /// Returns the first nonempty candidate that parses as a release date.
    static func firstValidRelease(_ candidates: String?...) -> String? {
        candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && releaseDate(for: $0) != nil }
    }

    static func hasAired(
        _ released: String?,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Bool {
        // A date-only release (e.g. "2026-08-13") is a calendar-day statement.
        // Comparing it as absolute UTC time makes "today" flip to "already
        // aired" once local time passes UTC midnight — 02:00 in UTC+2. Keep it
        // day-based so an episode airing today stays "today" all day, exactly
        // as `isAiringToday` compares calendar days.
        let trimmed = released?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let day = rawIsoDayPrefix(trimmed), day == trimmed {
            return day < todayIsoDay(now: now, timeZone: timeZone)
        }
        guard let releaseDate = releaseDate(for: released) else { return true }
        return now >= releaseDate
    }

    /// Episodes scheduled for the current calendar day remain visible even
    /// before their exact release time, including when future Up Next
    /// suggestions are off.
    static func isAiringToday(
        _ released: String?,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Bool {
        isoDay(released, timeZone: timeZone) == todayIsoDay(now: now, timeZone: timeZone)
    }

    static func hasDatedEpisodes(in videos: [NuvioVideo]?) -> Bool {
        guard let videos else { return false }
        return videos.contains { releaseDate(for: $0.released) != nil }
    }

    static func hasAired(
        _ released: String?,
        in videos: [NuvioVideo]?,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Bool {
        if releaseDate(for: released) == nil, hasDatedEpisodes(in: videos) {
            return false
        }
        return hasAired(released, now: now, timeZone: timeZone)
    }

    static func hasAired(
        _ released: String?,
        seriesHasDatedEpisodes: Bool,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Bool {
        if releaseDate(for: released) == nil, seriesHasDatedEpisodes { return false }
        return hasAired(released, now: now, timeZone: timeZone)
    }

    static func shouldSurfaceNextEpisode(
        watchedSeason: Int?,
        candidateSeason: Int?,
        released: String?,
        seriesHasDatedEpisodes: Bool = false,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Bool {
        let isSeasonRollover = seasonSortKey(candidateSeason ?? 0) != seasonSortKey(watchedSeason ?? 0)
        if seriesHasDatedEpisodes && releaseDate(for: released) == nil {
            // In a series whose episodes carry release dates, an undated
            // entry (such as an unannounced next-season placeholder like S05E01)
            // has not aired yet. Never surface it on a season rollover; within
            // a season, honor the user's Show Unaired Next Up preference.
            return !isSeasonRollover && showUnairedNextUp
        }
        if !isSeasonRollover {
            return showUnairedNextUp
                || isAiringToday(released, now: now, timeZone: timeZone)
                || hasAired(released, now: now, timeZone: timeZone)
        }
        if hasAired(released, now: now, timeZone: timeZone) {
            return true
        }
        if isAiringToday(released, now: now, timeZone: timeZone) {
            return true
        }
        guard showUnairedNextUp else {
            return false
        }
        guard let releaseDate = calendarDayDate(for: released, timeZone: timeZone) else {
            return true
        }
        let days = gregorianCalendar(in: timeZone)
            .dateComponents([.day], from: today(now: now, timeZone: timeZone), to: releaseDate).day
        return days.map { (0...upcomingNextSeasonWindowDays).contains($0) } ?? false
    }

    static func airDateText(
        for released: String?,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String? {
        guard let released, !hasAired(released, now: now, timeZone: timeZone) else { return nil }
        if isAiringToday(released, now: now, timeZone: timeZone) {
            return L10n.string("date_today", fallback: "Today")
        }
        return NuvioDateDisplay.formattedDate(released, timeZone: timeZone)
            ?? isoDay(released, timeZone: timeZone)
            ?? released.prefix(10).description
    }

    /// True when `released` is a real timestamp within the last `days` days.
    /// This mirrors Android's release-alert window, which uses elapsed time
    /// rather than only comparing calendar dates.
    static func isRecentlyReleased(_ released: String?, within days: Int) -> Bool {
        guard let releaseDate = releaseDate(for: released) else { return false }
        let elapsed = Date().timeIntervalSince(releaseDate)
        let window = Double(max(days, 0)) * 24 * 60 * 60
        return elapsed >= 0 && elapsed < window
    }

    /// True when an aired up-next episode is a genuine new drop rather than a
    /// backlog entry.
    ///
    /// Recency alone is not enough: an episode that was already out when the
    /// viewer finished the previous one is something they are behind on, not
    /// news, however recently it aired. So it also has to have released *after*
    /// the seeding episode was watched — the same rule the Android client's
    /// release-alert state uses (`calculateReleaseAlertState`).
    static func isNewEpisodeDrop(released: String?, seedWatchedAt: Date) -> Bool {
        guard let releaseDate = releaseDate(for: released),
              releaseDate > seedWatchedAt else { return false }
        return isRecentlyReleased(released, within: newEpisodeWindowDays)
    }

    /// Parses the exact release timestamp when one is supplied. Date-only
    /// values fall back to midnight UTC, matching Android's
    /// `parseReleaseDateToEpochMs` behavior.
    static func releaseDate(for released: String?) -> Date? {
        releaseDateEntry(for: released)?.value
    }

    /// Parses `released` only when it contains an explicit time component
    /// (e.g. `"2026-12-07T04:00:00.000Z"` or `"2026-12-07T04:00:00+02:00"`).
    /// Date-only values (`"2026-12-07"`) and unparseable strings return `nil`.
    static func timestampDate(for released: String?) -> Date? {
        guard let entry = releaseDateEntry(for: released), entry.hasTimeComponent else {
            return nil
        }
        return entry.value
    }

    private static func releaseDateEntry(for released: String?) -> CachedReleaseDate? {
        guard let raw = released?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }

        releaseDateCacheLock.lock()
        defer { releaseDateCacheLock.unlock() }
        if let cached = releaseDateCache[raw] {
            return cached
        }

        let parsed: Date?
        let hasTimeComponent: Bool
        if let date = fastUTCDate(raw) {
            parsed = date
            hasTimeComponent = raw.utf8.count > 10
        } else if !raw.contains("T"), !raw.contains("t"), let day = rawIsoDayPrefix(raw) {
            parsed = midnightUTC(forIsoDay: day)
            hasTimeComponent = false
        } else if let date = fractionalISO8601Formatter.date(from: raw) {
            parsed = date
            hasTimeComponent = true
        } else if let date = standardISO8601Formatter.date(from: raw) {
            parsed = date
            hasTimeComponent = true
        } else if let day = rawIsoDayPrefix(raw) {
            parsed = midnightUTC(forIsoDay: day)
            hasTimeComponent = false
        } else {
            parsed = nil
            hasTimeComponent = false
        }

        let entry = CachedReleaseDate(value: parsed, hasTimeComponent: hasTimeComponent)
        cacheReleaseDate(entry, for: raw)
        return entry
    }

    private static func midnightUTC(forIsoDay day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts[1]
        components.day = parts[2]
        return calendar.date(from: components)
    }

    /// "2008-01-20", "2008-01-20T19:00:00Z" and "2008-01-20T19:00:00.000Z", the shapes addons
    /// send, read by hand (a day alone is midnight UTC, as below). Through the system's date
    /// formatters, a long series' episodes, each looked at for the first time, held the main
    /// thread for 400 ms as Details opened. Any other shape (an offset, a space instead of "T")
    /// is nil here and left to the formatters.
    static func fastUTCDate(_ raw: String) -> Date? {
        let bytes = Array(raw.utf8)
        func number(_ start: Int, _ count: Int) -> Int? {
            guard start + count <= bytes.count else { return nil }
            var value = 0
            for index in start..<(start + count) {
                let byte = bytes[index]
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        guard bytes.count >= 10, bytes[4] == 45, bytes[7] == 45,
              let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        var seconds = 0
        var fraction = 0.0
        if bytes.count > 10 {
            // "T", ":" twice, then the seconds, an optional fraction, and "Z".
            guard bytes.count >= 20, bytes[10] == 84, bytes[13] == 58, bytes[16] == 58,
                  let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2),
                  hour < 24, minute < 60, second < 60 else { return nil }
            var index = 19
            if bytes[index] == 46 {
                index += 1
                let digitsStart = index
                var scale = 0.1
                while index < bytes.count, bytes[index] >= 48, bytes[index] <= 57 {
                    fraction += Double(bytes[index] - 48) * scale
                    scale /= 10
                    index += 1
                }
                guard index > digitsStart else { return nil }
            }
            guard index == bytes.count - 1, bytes[index] == 90 else { return nil }
            seconds = hour * 3_600 + minute * 60 + second
        }
        // Days since 1970-01-01 (Howard Hinnant's days_from_civil).
        let shiftedYear = month <= 2 ? year - 1 : year
        let era = (shiftedYear >= 0 ? shiftedYear : shiftedYear - 399) / 400
        let yearOfEra = shiftedYear - era * 400
        let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        return Date(timeIntervalSince1970: Double(days * 86_400 + seconds) + fraction)
    }

    private static func cacheReleaseDate(_ entry: CachedReleaseDate, for raw: String) {
        releaseDateCache[raw] = entry
        releaseDateCacheOrder.append(raw)
        if releaseDateCacheOrder.count > releaseDateCacheLimit {
            let evicted = releaseDateCacheOrder.removeFirst()
            releaseDateCache.removeValue(forKey: evicted)
        }
    }

    /// Parses the calendar day portion at midnight in `timeZone`. This is used only for
    /// the upcoming-season visibility window, which is date-based on Android.
    private static func calendarDayDate(
        for value: String?,
        timeZone: TimeZone = .current
    ) -> Date? {
        guard let day = isoDay(value, timeZone: timeZone) else { return nil }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var components = DateComponents()
        components.calendar = gregorianCalendar(in: timeZone)
        components.timeZone = timeZone
        components.year = parts[0]
        components.month = parts[1]
        components.day = parts[2]
        return components.date
    }

    static func isoDay(_ value: String?, timeZone: TimeZone = .current) -> String? {
        if let timestamp = timestampDate(for: value) {
            let day = formatIsoDay(timestamp, in: timeZone)
            return day.isEmpty ? nil : day
        }
        return rawIsoDayPrefix(value)
    }

    private static func rawIsoDayPrefix(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count >= 10 else { return nil }
        let day = String(raw.prefix(10))
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              parts[0].count == 4,
              parts[1].count == 2,
              parts[2].count == 2,
              parts.allSatisfy({ Int($0) != nil }) else {
            return nil
        }
        return day
    }

    private static func gregorianCalendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func formatIsoDay(_ date: Date, in timeZone: TimeZone) -> String {
        let components = gregorianCalendar(in: timeZone)
            .dateComponents([.year, .month, .day], from: date)
        guard let year = components.year,
              let month = components.month,
              let day = components.day else { return "" }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func todayIsoDay(
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        formatIsoDay(now, in: timeZone)
    }

    private static func today(
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Date {
        gregorianCalendar(in: timeZone).startOfDay(for: now)
    }

    private static func seasonSortKey(_ season: Int) -> Int {
        season <= 0 ? Int.max : season
    }
}

/// Catalog-level completion for series. Specials are excluded, and an episode
/// dated today or later does not hold back the badge until it has aired under
/// the app's existing date-only release policy.
enum CatalogWatchedPolicy {
    static func airedRegularEpisodes(_ videos: [NuvioVideo]?) -> [NuvioVideo] {
        let seriesHasDatedEpisodes = EpisodeReleasePolicy.hasDatedEpisodes(in: videos)
        return (videos ?? []).filter {
            $0.season > 0
                && $0.episode > 0
                && EpisodeReleasePolicy.hasAired($0.released, seriesHasDatedEpisodes: seriesHasDatedEpisodes)
        }
    }

    static func hasWatchedAllAiredEpisodes(
        videos: [NuvioVideo]?,
        watchedEpisodeKeys: Set<String>
    ) -> Bool {
        let episodes = airedRegularEpisodes(videos)
        guard !episodes.isEmpty, !watchedEpisodeKeys.isEmpty else { return false }
        for video in episodes {
            let key = "\(video.season):\(video.episode)"
            if !watchedEpisodeKeys.contains(key) {
                return false
            }
        }
        return true
    }

    /// Highest repeat count among seasons whose regular aired episodes are all
    /// watched that many times. Missing episode counts contribute zero; specials
    /// and unaired episodes are excluded by `airedRegularEpisodes`.
    static func completedSeasonWatchCount(
        videos: [NuvioVideo]?,
        episodeCounts: [String: Int]
    ) -> Int {
        let episodesBySeason = Dictionary(grouping: airedRegularEpisodes(videos), by: \.season)
        return episodesBySeason.map { season, episodes in
            let episodeNumbers = Set(episodes.map(\.episode))
            guard !episodeNumbers.isEmpty else { return 0 }
            return episodeNumbers.map { episode in
                max(0, episodeCounts["\(season):\(episode)"] ?? 0)
            }.min() ?? 0
        }.max() ?? 0
    }
}

/// Aggregate watched progress for the Details episode section. The denominator
/// intentionally matches catalog watched badges: regular aired episodes only,
/// excluding specials and future releases.
struct WatchedEpisodeSummary: Equatable {
    let watchedCount: Int
    let totalCount: Int

    var progress: Double {
        guard totalCount > 0 else { return 0 }
        return Double(watchedCount) / Double(totalCount)
    }

    static func make(
        videos: [NuvioVideo]?,
        watchedEpisodeKeys: Set<String>
    ) -> WatchedEpisodeSummary? {
        make(
            airedEpisodes: CatalogWatchedPolicy.airedRegularEpisodes(videos),
            watchedEpisodeKeys: watchedEpisodeKeys
        )
    }

    static func make(
        airedEpisodes: [NuvioVideo],
        watchedEpisodeKeys: Set<String>
    ) -> WatchedEpisodeSummary? {
        guard !airedEpisodes.isEmpty else { return nil }
        let watchedCount = airedEpisodes.reduce(into: 0) { count, video in
            if watchedEpisodeKeys.contains("\(video.season):\(video.episode)") {
                count += 1
            }
        }
        return WatchedEpisodeSummary(
            watchedCount: watchedCount,
            totalCount: airedEpisodes.count
        )
    }
}

enum UpNextEpisodeSelectionPolicy {
    static let preferenceKey = "nuvio.tv.settings.layout.upNextFromFurthestEpisode"

    static var prefersFurthestEpisode: Bool {
        if ProfileSettings.current.object(forKey: preferenceKey) == nil {
            return true
        }
        return ProfileSettings.current.bool(forKey: preferenceKey)
    }

    static func prefers(
        candidateSeason: Int,
        candidateEpisode: Int,
        candidateWatchedAt: Date,
        over currentSeason: Int,
        currentEpisode: Int,
        currentWatchedAt: Date,
        preferFurthestEpisode: Bool
    ) -> Bool {
        if preferFurthestEpisode {
            if candidateSeason != currentSeason {
                return candidateSeason > currentSeason
            }
            if candidateEpisode != currentEpisode {
                return candidateEpisode > currentEpisode
            }
            return candidateWatchedAt > currentWatchedAt
        }
        if candidateWatchedAt != currentWatchedAt {
            return candidateWatchedAt > currentWatchedAt
        }
        if candidateSeason != currentSeason {
            return candidateSeason > currentSeason
        }
        return candidateEpisode > currentEpisode
    }
}

/// Shared title-level release filtering. A year-only check misses titles dated
/// later in the current year, which is the common shape returned by metadata
/// providers.
enum ContentReleasePolicy {
    static func isUnreleased(_ meta: NuvioMeta, today: String? = nil) -> Bool {
        let today = today ?? todayIsoDay()

        if let released = isoDay(meta.released) {
            return released > today
        }
        if let releaseInfo = isoDay(meta.releaseInfo) {
            return releaseInfo > today
        }

        guard let releaseYear = meta.year ?? leadingYear(meta.releaseInfo),
              let currentYear = Int(today.prefix(4)) else {
            return false
        }
        return releaseYear > currentYear
    }

    private static func isoDay(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count >= 10 else {
            return nil
        }
        let day = String(raw.prefix(10))
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              parts[0].count == 4,
              parts[1].count == 2,
              parts[2].count == 2,
              parts.allSatisfy({ Int($0) != nil }) else {
            return nil
        }
        return day
    }

    private static func leadingYear(_ value: String?) -> Int? {
        guard let value, value.count >= 4 else { return nil }
        return Int(value.prefix(4))
    }

    static func todayIsoDay() -> String {
        let components = Calendar(identifier: .gregorian)
            .dateComponents(in: TimeZone.current, from: Date())
        guard let year = components.year,
              let month = components.month,
              let day = components.day else {
            return ""
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}

/// Titles without the unreleased ones, worked out once per list: filtered in a computed
/// property, every title's release date was checked several times on every redraw, which
/// Search and Discover do on every focus move.
final class ReleasedTitlesMemo {
    private var revision = -1
    private var hidesUnreleased = false
    private(set) var titles: [NuvioMeta] = []
    private(set) var ids: [String] = []
    private let isUnreleased: (NuvioMeta) -> Bool

    /// The release test is replaceable so that a test can count it.
    init(isUnreleased: @escaping (NuvioMeta) -> Bool = { ContentReleasePolicy.isUnreleased($0) }) {
        self.isUnreleased = isUnreleased
    }

    func update(_ source: [NuvioMeta], revision: Int, hideUnreleased: Bool) {
        guard revision != self.revision || hideUnreleased != hidesUnreleased else { return }
        self.revision = revision
        hidesUnreleased = hideUnreleased
        titles = hideUnreleased ? source.filter { !isUnreleased($0) } : source
        ids = titles.map(\.id)
    }
}

/// Video stream information
struct NuvioSubtitle: Identifiable, Codable, Equatable, Sendable {
    var id: String { url }
    let url: String
    let language: String
    let label: String?
    /// Where the subtitle came from ("OpenSubtitles v3", stream add-on name);
    /// shown as the badge in the player's subtitle picker.
    var source: String? = nil
}

struct NuvioStream: Identifiable, Codable, Equatable, Sendable {
    /// Stable identity for lists and focus. Prefer URL / torrent key; never mint a
    /// fresh UUID on each access (that forces full SwiftUI list rebuilds).
    var id: String {
        let parsed = TorrentSourceParser.parse(
            url: url,
            infoHash: infoHash,
            fileIdx: fileIdx
        )
        if let directURL = parsed.directURL, !directURL.isEmpty {
            return directURL
        }
        if let infoHash = parsed.infoHash, !infoHash.isEmpty {
            return "\(infoHash):\(parsed.fileIdx ?? -1)"
        }
        // Deterministic content fallback for rare shells with no playable key.
        return "stream:\(name ?? "")|\(description ?? "")|\(addonName ?? "")|\(filename ?? "")"
    }
    let url: String?
    let name: String?
    let description: String?
    let addonName: String?
    let subtitles: [NuvioSubtitle]
    /// The source add-on's manifest `logo`, shown on the stream card instead of a
    /// generic placeholder. `nil` when the add-on manifest has no logo.
    let addonLogoURL: String?
    /// Torrent info-hash from add-ons like Torrentio. Present when the add-on
    /// returns a torrent instead of a direct URL; Debrid or the local P2P
    /// engine can turn it into a playable link. See `Core/Torrent`.
    let infoHash: String?
    /// Index of the wanted file inside the torrent (for multi-file torrents).
    let fileIdx: Int?
    /// Optional tracker/DHT hints the add-on attaches to the torrent.
    let sources: [String]
    /// Suggested filename for the wanted file, used by some debrid file pickers.
    let filename: String?
    /// Stremio `behaviorHints.videoSize`, retained for the Android-compatible
    /// stream file-size badge.
    let videoSize: Int64?
    /// Stremio `behaviorHints.videoHash` for exact OpenSubtitles matching.
    let videoHash: String?
    /// Stremio `behaviorHints.bingeGroup` — same release group for episode autoplay.
    let bingeGroup: String?
    /// Explicit cached flag from the add-on when present; otherwise inferred from text.
    let isCached: Bool?
    /// Per-stream request headers supplied by a Stremio add-on through
    /// `behaviorHints.proxyHeaders.request`. Some hosts reject playback without
    /// the add-on's Referer or User-Agent.
    let httpHeaders: [String: String]?
    /// Direct storyboard/trickplay manifest URL (WebVTT) when supplied by the stream add-on.
    let trickplayURL: URL?
    /// Stremio `behaviorHints.notPlayable` or `behaviorHints.action` for non-media helper/action items.
    let notPlayable: Bool?
    /// True when a Debrid cache check could not determine this torrent's status.
    /// The stream remains playable on demand; this only adds a picker label.
    let debridCacheStatusUnavailable: Bool?
    /// AIOStreams' own reading of the release (`streamData.parsedFile`): release group,
    /// resolution, source, audio, languages… as words. Only badge rules read it; it isn't shown.
    let releaseInfo: String?

    var isNotPlayable: Bool {
        notPlayable == true
    }

    init(
        url: String?,
        name: String?,
        description: String?,
        addonName: String?,
        subtitles: [NuvioSubtitle] = [],
        addonLogoURL: String? = nil,
        infoHash: String? = nil,
        fileIdx: Int? = nil,
        sources: [String] = [],
        filename: String? = nil,
        videoSize: Int64? = nil,
        videoHash: String? = nil,
        bingeGroup: String? = nil,
        isCached: Bool? = nil,
        httpHeaders: [String: String]? = nil,
        trickplayURL: URL? = nil,
        notPlayable: Bool? = nil,
        debridCacheStatusUnavailable: Bool? = nil,
        releaseInfo: String? = nil
    ) {
        let parsed = TorrentSourceParser.parse(
            url: url,
            infoHash: infoHash,
            fileIdx: fileIdx
        )
        self.url = parsed.directURL ?? (parsed.infoHash == nil ? url : nil)
        self.name = name
        self.description = description
        self.addonName = addonName
        self.subtitles = subtitles
        self.addonLogoURL = addonLogoURL
        self.infoHash = parsed.infoHash
        self.fileIdx = parsed.fileIdx
        self.sources = TorrentSourceParser.normalizedTrackers(sources)
        self.filename = filename
        self.videoSize = videoSize
        self.videoHash = videoHash
        self.bingeGroup = bingeGroup
        self.isCached = isCached
        self.httpHeaders = httpHeaders
        self.trickplayURL = trickplayURL
        self.notPlayable = notPlayable
        self.debridCacheStatusUnavailable = debridCacheStatusUnavailable
        self.releaseInfo = releaseInfo
    }

    /// Explicit availability notice from a source add-on. Ordinary titles, filenames, and add-on names
    /// are deliberately not inspected.
    var unavailabilityReason: String? {
        for value in [name, description].compactMap({ $0 }) {
            for rawLine in value.components(separatedBy: .newlines) {
                let line = rawLine
                    .replacingOccurrences(of: "\u{FE0F}", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { continue }

                let hasLockPrefix = line.hasPrefix("🔒")
                var notice = hasLockPrefix
                    ? String(line.dropFirst("🔒".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    : line
                let isNote = notice.lowercased().hasPrefix("note:")
                if isNote {
                    notice = String(notice.dropFirst("note:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                } else if !hasLockPrefix && !Self.isExplicitAccessNotice(notice) {
                    continue
                }

                let lowercased = notice.lowercased()
                let startsInPrefix = "starts in "
                if isNote, lowercased.hasPrefix(startsInPrefix) {
                    let duration = String(notice.dropFirst(startsInPrefix.count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if Self.isAvailabilityDuration(duration) {
                        return "Starts in \(duration)."
                    }
                }

                if Self.isLockedNotice(notice) {
                    return "This source is locked."
                }
                if Self.isUpgradeNotice(notice) {
                    return "This source requires an upgrade to watch."
                }
                if Self.isLoginOrAccessNotice(notice) {
                    return "This source requires login or access."
                }
            }
        }
        return nil
    }

    private static func isAvailabilityDuration(_ value: String) -> Bool {
        let units = #"(?:seconds?|secs?|s|minutes?|mins?|m|hours?|hrs?|h|days?|d)"#
        let unitSequence = #"(?i)^\d+(?:\.\d+)?\s*"# + units
            + #"(?:\s*(?:,|and)?\s*\d+(?:\.\d+)?\s*"# + units + #")*$"#
        return value.range(of: unitSequence, options: .regularExpression) != nil
            || value.range(of: #"^\d{1,2}:\d{2}(?::\d{2})?$"#, options: .regularExpression) != nil
    }

    private static func isLockedNotice(_ value: String) -> Bool {
        let lowercased = value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return lowercased == "locked"
            || lowercased.hasPrefix("locked:")
            || lowercased.hasPrefix("locked -")
            || lowercased.hasPrefix("locked —")
    }

    private static func isUpgradeNotice(_ value: String) -> Bool {
        let lowercased = value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return lowercased == "upgrade to watch"
            || lowercased == "upgrade required to watch"
            || lowercased == "subscription required"
            || lowercased == "premium access required"
    }

    private static func isLoginOrAccessNotice(_ value: String) -> Bool {
        let lowercased = value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return lowercased == "login required"
            || lowercased == "login required to watch"
            || lowercased == "sign in required"
            || lowercased == "sign-in required"
            || lowercased == "sign in to watch"
            || lowercased == "sign-in to watch"
            || lowercased == "access required"
            || lowercased == "access required to watch"
            || lowercased == "requires login"
            || lowercased == "requires sign-in"
    }

    private static func isExplicitAccessNotice(_ value: String) -> Bool {
        isUpgradeNotice(value) || isLoginOrAccessNotice(value)
    }

    /// The direct HTTP URL, if this stream is not a magnet/torrent transport.
    /// Computed from all supported forms so decoded legacy values behave like
    /// streams normalized by `StreamAddonStreamDTO`.
    var directURL: String? {
        TorrentSourceParser.parse(url: url, infoHash: infoHash, fileIdx: fileIdx).directURL
    }

    /// The explicit or URL-embedded torrent hash.
    var effectiveInfoHash: String? {
        TorrentSourceParser.parse(url: url, infoHash: infoHash, fileIdx: fileIdx).infoHash
    }

    /// The explicit or URL-embedded file index.
    var effectiveFileIdx: Int? {
        TorrentSourceParser.parse(url: url, infoHash: infoHash, fileIdx: fileIdx).fileIdx
    }

    /// A stream that has no direct URL but carries a torrent info-hash. It can
    /// be resolved by Debrid or streamed through the embedded P2P engine.
    var isDebridResolvable: Bool {
        let parsed = TorrentSourceParser.parse(url: url, infoHash: infoHash, fileIdx: fileIdx)
        return parsed.directURL == nil && parsed.infoHash != nil
    }

    /// A stream that has no direct URL but carries a torrent info-hash: it can
    /// be streamed directly via the embedded P2P BitTorrent engine.
    var isTorrentStream: Bool {
        isDebridResolvable
    }

    /// Returns true if the stream is from a direct streaming provider (such as Pengu / PenguPlay)
    /// that serves direct HTTP streams rather than torrent/debrid-cached torrents.
    var isDirectProviderStream: Bool {
        guard let direct = directURL, !direct.isEmpty, !isDebridResolvable else {
            return false
        }
        let lowerAddon = (addonName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerUrl = direct.lowercased()

        // Explicit direct providers like Pengu / PenguPlay
        if lowerAddon.contains("pengu") || lowerUrl.contains("pengu") {
            return true
        }

        // Known torrent / debrid scraper addons where non-cached direct links represent
        // uncached downloads rather than direct media streams.
        let torrentAggregatorNeedles = [
            "torrentio", "mediafusion", "comet", "annatar",
            "knightcrawler", "jackettio", "jackett", "orion", "debridio"
        ]
        if torrentAggregatorNeedles.contains(where: { lowerAddon.contains($0) }) {
            return false
        }

        // If the URL points to a known debrid service unrestriction or download endpoint:
        let debridServiceNeedles = ["real-debrid", "torbox", "premiumize", "alldebrid", "debrid-link"]
        if debridServiceNeedles.contains(where: { lowerUrl.contains($0) }) {
            return false
        }

        return true
    }

    /// True when the stream is known or strongly labeled as debrid-cached, or originates
    /// from a direct HTTP provider (such as Pengu) that provides direct playable links.
    var isLikelyCached: Bool {
        if isDirectProviderStream {
            return true
        }
        return StreamQualityTags.parse(stream: self).isCached
    }

    /// Returns a copy tagged with the source add-on's logo. Used to attach the
    /// logo after streams are fetched, so the logo lookup never blocks them.
    func withAddonLogoURL(_ logo: String?) -> NuvioStream {
        NuvioStream(
            url: url, name: name, description: description, addonName: addonName,
            subtitles: subtitles, addonLogoURL: logo, infoHash: infoHash,
            fileIdx: fileIdx, sources: sources, filename: filename, videoSize: videoSize,
            videoHash: videoHash, bingeGroup: bingeGroup, isCached: isCached,
            httpHeaders: httpHeaders, trickplayURL: trickplayURL, notPlayable: notPlayable,
            debridCacheStatusUnavailable: debridCacheStatusUnavailable, releaseInfo: releaseInfo
        )
    }

    func withDebridCacheStatusUnavailable(_ unavailable: Bool) -> NuvioStream {
        NuvioStream(
            url: url, name: name, description: description, addonName: addonName,
            subtitles: subtitles, addonLogoURL: addonLogoURL, infoHash: infoHash,
            fileIdx: fileIdx, sources: sources, filename: filename, videoSize: videoSize,
            videoHash: videoHash, bingeGroup: bingeGroup, isCached: isCached,
            httpHeaders: httpHeaders, trickplayURL: trickplayURL, notPlayable: notPlayable,
            debridCacheStatusUnavailable: unavailable, releaseInfo: releaseInfo
        )
    }

    /// Merges external subtitle-add-on results without dropping torrent metadata
    /// (infoHash, fileIdx, sources, filename) or branding (logo, addon name).
    func mergingExternalSubtitles(_ external: [NuvioSubtitle]) -> NuvioStream {
        guard !external.isEmpty else { return self }
        var seen = Set(subtitles.map(\.url))
        var merged = subtitles
        for subtitle in external where seen.insert(subtitle.url).inserted {
            merged.append(subtitle)
        }
        return NuvioStream(
            url: url,
            name: name,
            description: description,
            addonName: addonName,
            subtitles: merged,
            addonLogoURL: addonLogoURL,
            infoHash: infoHash,
            fileIdx: fileIdx,
            sources: sources,
            filename: filename,
            videoSize: videoSize,
            videoHash: videoHash,
            bingeGroup: bingeGroup,
            isCached: isCached,
            httpHeaders: httpHeaders,
            trickplayURL: trickplayURL,
            notPlayable: notPlayable,
            debridCacheStatusUnavailable: debridCacheStatusUnavailable,
            releaseInfo: releaseInfo
        )
    }
}

/// One add-on's stream results in the progressive picker, matching Android's
/// `AddonStreamGroup`: created as loading before requests start, then updated
/// independently as that add-on completes, fails, or times out.
struct AddonStreamGroup: Identifiable, Sendable {
    var id: String { addonId }
    /// Stable identity (manifest URL / manifest id) — never the display name.
    let addonId: String
    let displayName: String
    var streams: [NuvioStream]
    var isLoading: Bool
    var error: String?

    init(
        addonId: String,
        displayName: String,
        streams: [NuvioStream] = [],
        isLoading: Bool = true,
        error: String? = nil
    ) {
        self.addonId = addonId
        self.displayName = displayName
        self.streams = streams
        self.isLoading = isLoading
        self.error = error
    }
}

enum StreamsEmptyStateReason: Equatable {
    case noAddonsConfigured
    case noCompatibleAddons
    /// No add-on that answered takes the title, and these (display names) could not be asked.
    case addonsUnreachable([String])
    case noStreamsFound
}

/// Shared stream-discovery snapshot observed by Details and reused when
/// returning from playback for the same request key.
struct StreamsDiscoveryState {
    var requestKey: String? = nil
    /// Monotonic publication counter. Advances whenever the repository replaces
    /// this snapshot, including metadata-only updates with unchanged stream ids.
    var revision: UInt64 = 0
    var groups: [AddonStreamGroup] = []
    var isAnyLoading: Bool = false
    var emptyStateReason: StreamsEmptyStateReason? = nil
    /// True once this request finished its initial setup (even if empty).
    var hasResolvedTargets: Bool = false

    var allStreams: [NuvioStream] {
        groups.flatMap(\.streams)
    }

    var hasAnyStreams: Bool {
        groups.contains { !$0.streams.isEmpty }
    }
}

enum PlaybackMarkers {
    static let trailerSubtitle = "Trailer"
}

enum EpisodeTagResolver {
    static func episodeNumbers(in text: String) -> (season: Int, episode: Int)? {
        let patterns = [
            #"(?i)(?:^|[^A-Za-z0-9])S(\d{1,2})[\s._·•-]*E(\d{1,3})(?:[^A-Za-z0-9]|$)"#,
            #"(?i)(?:^|[^A-Za-z0-9])(\d{1,2})x(\d{1,3})(?:[^A-Za-z0-9]|$)"#,
            #"(?i)(?:season|s)[\s._·•-]*(\d{1,2})[\s._·•-]*(?:episode|ep|e)[\s._·•-]*(\d{1,3})"#,
            #"(?i)(?:^|[^A-Za-z0-9])tt\d+:(\d{1,2}):(\d{1,3})(?:[^A-Za-z0-9]|$)"#
        ]

        for pattern in patterns {
            guard let match = text.range(of: pattern, options: .regularExpression) else { continue }
            let numbers = text[match]
                .components(separatedBy: CharacterSet.decimalDigits.inverted)
                .filter { !$0.isEmpty }
                .compactMap { Int($0) }

            if numbers.count >= 2 {
                return (numbers[numbers.count - 2], numbers[numbers.count - 1])
            }
        }

        return nil
    }
}

/// Evidence that a stream points at the requested episode. Only explicit,
/// unambiguous single-episode labels count as a match or mismatch.
struct StreamEpisodeTarget: Equatable, Hashable, Sendable {
    let season: Int
    let episode: Int
    let allowsMismatch: Bool

    init(season: Int, episode: Int, allowsMismatch: Bool = true) {
        self.season = season
        self.episode = episode
        self.allowsMismatch = allowsMismatch
    }

    enum Match: String, CaseIterable, Sendable {
        case confirmed
        case unknown
        case mismatch
    }

    func match(for stream: NuvioStream) -> Match {
        // A dedicated filename is the strongest signal when it names one file.
        if let filename = stream.filename {
            switch Self.evidence(in: (filename as NSString).lastPathComponent) {
            case .episode(let tag): return match(tag: tag)
            case .ambiguous: return .unknown
            case .none: break
            }
        }

        let labels = [stream.name, stream.description].compactMap { $0 }
        let evidence = labels.map { Self.evidence(in: $0) }
        if evidence.contains(where: {
            if case .ambiguous = $0 { return true }
            return false
        }) { return .unknown }
        let parsed = evidence.compactMap { item -> StreamEpisodeTarget? in
            if case .episode(let tag) = item { return tag }
            return nil
        }
        if !parsed.isEmpty {
            let distinct = Set(parsed)
            guard distinct.count == 1 else { return .unknown }
            return match(tag: parsed[0])
        }

        if let rawURL = stream.url, let url = URL(string: rawURL) {
            return match(url: url)
        }
        return .unknown
    }

    func match(filename: String) -> Match {
        let basename = (filename as NSString).lastPathComponent
        guard case .episode(let tag) = Self.evidence(in: basename) else { return .unknown }
        return match(tag: tag)
    }

    func match(url: URL) -> Match {
        // Ignore query parameters: providers often place opaque IDs or tokens there.
        guard let component = url.pathComponents.last,
              component != "/", !component.isEmpty,
              Self.isStructuredFilename(component),
              let result = match(label: component) else { return .unknown }
        return result
    }

    private func match(label: String) -> Match? {
        guard case .episode(let tag) = Self.evidence(in: label) else { return nil }
        return match(tag: tag)
    }

    private func match(tag: StreamEpisodeTarget) -> Match {
        if tag.season == season && tag.episode == episode { return .confirmed }
        return allowsMismatch ? .mismatch : .unknown
    }

    private static func isStructuredFilename(_ value: String) -> Bool {
        let lower = value.lowercased()
        return [".mkv", ".mp4", ".m4v", ".avi", ".mov", ".ts", ".webm", ".m3u8", ".mpd"].contains { lower.hasSuffix($0) }
    }

    private static let episodeTagPatterns: [NSRegularExpression] = [
        #"(?i)(?<![A-Za-z0-9])S(\d{1,2})[\s._-]*E(\d{1,3})(?![A-Za-z0-9])"#,
        #"(?i)(?<![A-Za-z0-9])(\d{1,2})x(\d{1,3})(?![A-Za-z0-9])"#,
        #"(?i)\bseason[\s._-]*(\d{1,2})[\s._-]*(?:episode|ep)[\s._-]*(\d{1,3})(?!\d)"#,
        #"(?i)(?<![A-Za-z0-9])tt\d+:(\d{1,2}):(\d{1,3})(?![A-Za-z0-9])"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private enum EpisodeEvidence {
        case none
        case ambiguous
        case episode(StreamEpisodeTarget)
    }

    private static let ambiguousPatterns: [NSRegularExpression] = [
        #"(?i)(?<![A-Za-z0-9])(?:complete\s+)?(?:series|season)\s*(?:\d+\s*)?(?:pack|collection)(?![A-Za-z0-9])"#,
        #"(?i)(?<![A-Za-z0-9])(?:episodes?|eps?)\s*\d+\s*[-–&,+]\s*\d+(?![A-Za-z0-9])"#,
        #"(?i)(?<![A-Za-z0-9])S\d{1,2}\s*[-–]\s*S?\d{1,2}(?![A-Za-z0-9])"#,
        #"(?i)(?<![A-Za-z0-9])S\d{1,2}E\d{1,3}\s*[-–]\s*E?\d{1,3}(?![A-Za-z0-9])"#,
        #"(?i)(?<![A-Za-z0-9])S\d{1,2}E\d{1,3}(?:\s*[,/+&]\s*E?\d{1,3})+(?![A-Za-z0-9])"#,
        #"(?i)(?<![A-Za-z0-9])\d{1,2}x\d{1,3}\s*[-–]\s*(?:\d{1,2}x)?\d{1,3}(?![A-Za-z0-9])"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private static func evidence(in text: String) -> EpisodeEvidence {
        // A label that advertises a pack, episode set, or range cannot safely
        // identify the one file represented by the stream.
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        if ambiguousPatterns.contains(where: { !$0.matches(in: text, range: range).isEmpty }) { return .ambiguous }

        var values: Set<StreamEpisodeTarget> = []
        for regex in episodeTagPatterns {
            for result in regex.matches(in: text, range: range) {
                guard result.numberOfRanges >= 3,
                      let seasonRange = Range(result.range(at: 1), in: text),
                      let episodeRange = Range(result.range(at: 2), in: text),
                      let s = Int(text[seasonRange]), let e = Int(text[episodeRange]) else { continue }
                values.insert(StreamEpisodeTarget(season: s, episode: e))
            }
        }
        guard values.count == 1 else { return values.isEmpty ? .none : .ambiguous }
        return .episode(values.first!)
    }
}

enum TrailerSourceMode: String, CaseIterable, Sendable {
    case auto
    case trailerioOnly
    case directOnly
    case youtubeOnly

    static func fromStored(_ raw: String?) -> TrailerSourceMode {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let mode = TrailerSourceMode(rawValue: trimmed) else {
            return .auto
        }
        return mode
    }

    var allowsYouTubeFallback: Bool {
        switch self {
        case .auto, .youtubeOnly: return true
        case .trailerioOnly, .directOnly: return false
        }
    }

    var displayTitle: String {
        switch self {
        case .auto:
            return L10n.string("tvos_settings_option_auto", fallback: "Auto")
        case .trailerioOnly:
            return L10n.string("tvos_settings_trailer_source_trailerio_only", fallback: "Trailerio Only")
        case .directOnly:
            return L10n.string("tvos_settings_trailer_source_direct_only", fallback: "Direct Streams Only")
        case .youtubeOnly:
            return L10n.string("tvos_settings_trailer_source_youtube_only", fallback: "YouTube / TMDB")
        }
    }
}

enum TrailerLanguagePreference {
    static let autoValue = "auto"
    static let followAppValue = "app"

    enum Mode: Equatable, Sendable {
        case auto
        case followApp
        case explicit(String)
    }

    static func mode(in store: UserDefaults) -> Mode {
        let raw = store.string(forKey: SettingsKey.trailerLanguage)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.isEmpty || raw.caseInsensitiveCompare(autoValue) == .orderedSame {
            return .auto
        }
        if raw.caseInsensitiveCompare(followAppValue) == .orderedSame {
            return .followApp
        }
        return .explicit(TmdbMetadataLanguage.normalized(raw))
    }

    static func resolvedAppLanguage(
        in store: UserDefaults,
        systemLanguage: String = Locale.preferredLanguages.first ?? "en"
    ) -> String {
        let raw = store.string(forKey: SettingsKey.language)
            ?? UserDefaults.standard.string(forKey: SettingsKey.language)
        let appLanguage = AppLanguage.fromStored(raw)
        guard appLanguage == .system else {
            return TmdbMetadataLanguage.normalized(appLanguage.tag)
        }
        let exact = AppLanguage.fromStored(systemLanguage)
        if exact != .system {
            return TmdbMetadataLanguage.normalized(exact.tag)
        }
        let base = systemLanguage.replacingOccurrences(of: "_", with: "-")
            .split(separator: "-").first.map(String.init) ?? "en"
        let supported = AppLanguage.fromStored(base)
        return TmdbMetadataLanguage.normalized(supported == .system ? "en" : supported.tag)
    }

    static func isTmdbTrailerIntegrationActive(in store: UserDefaults) -> Bool {
        let tmdbEnabled = (store.object(forKey: SettingsKey.tmdbEnabled) as? Bool) ?? false
        let tmdbUseTrailers = (store.object(forKey: SettingsKey.tmdbUseTrailers) as? Bool) ?? true
        let apiKey = TmdbDetailsService.resolvedApiKey(in: store) ?? ""
        return tmdbEnabled && tmdbUseTrailers && !apiKey.isEmpty
    }

    /// Resolves the language used for trailer source selection independently of TMDB
    /// metadata/artwork localization. When set to `auto`, TMDB's language is used only
    /// while TMDB trailer integration is active; otherwise it defaults to English (`en`)
    /// so direct HD sources (addon `trailerStreams`, Trailerio, IMDb) are not bypassed
    /// for untagged or localized YouTube entries.
    static func resolvedLanguage(
        in store: UserDefaults,
        systemLanguage: String = Locale.preferredLanguages.first ?? "en"
    ) -> String {
        switch mode(in: store) {
        case .auto:
            guard isTmdbTrailerIntegrationActive(in: store) else {
                return "en"
            }
            return TmdbMetadataLanguage.resolvedLanguage(in: store, systemLanguage: systemLanguage)
        case .followApp:
            return resolvedAppLanguage(in: store, systemLanguage: systemLanguage)
        case .explicit(let tag):
            return tag
        }
    }
}

enum TrailerSettings {
    static func sourceMode(in store: UserDefaults = ProfileSettings.current) -> TrailerSourceMode {
        TrailerSourceMode.fromStored(store.string(forKey: SettingsKey.trailerSource))
    }

    static func resolvedLanguage(
        in store: UserDefaults = ProfileSettings.current,
        systemLanguage: String = Locale.preferredLanguages.first ?? "en"
    ) -> String {
        TrailerLanguagePreference.resolvedLanguage(in: store, systemLanguage: systemLanguage)
    }

    static func resolutionIdentity(in store: UserDefaults = ProfileSettings.current) -> String {
        let mode = sourceMode(in: store).rawValue
        let lang = resolvedLanguage(in: store)
        return "\(mode)|\(lang)"
    }
}

enum TrailerProviderKind: String, Sendable {
    case addonTrailerStreams = "Addon trailerStreams"
    case trailerio = "Trailerio"
    case imdb = "IMDb"
    case youtube = "YouTube"
    case backendProxy = "Trailer Proxy"

    var timelineResolvedEvent: PlaybackDiagnosticTimeline.EventName {
        switch self {
        case .addonTrailerStreams: return .trailerResolvedAddonStreams
        case .trailerio: return .trailerResolvedTrailerio
        case .imdb: return .trailerResolvedImdb
        case .youtube: return .trailerResolvedYouTube
        case .backendProxy: return .trailerResolvedProxy
        }
    }
}

struct TrailerPlaybackSource {
    let videoUrl: String
    let audioUrl: String?
    let requestHeaders: [String: String]
    let qualityLabel: String?
    let diagnostics: String?
    let providerKind: TrailerProviderKind?
    let providerName: String?
    let youtubeVideoId: String?
    /// YouTube's caption tracks for the video, offered in the player's subtitle panel.
    /// Empty for every other trailer source.
    let captions: [NuvioSubtitle]
    /// Height of the best video the source offers, when it is known (YouTube sources).
    let videoHeight: Int?

    init(
        videoUrl: String,
        audioUrl: String? = nil,
        requestHeaders: [String: String] = [:],
        qualityLabel: String? = nil,
        diagnostics: String? = nil,
        providerKind: TrailerProviderKind? = nil,
        providerName: String? = nil,
        youtubeVideoId: String? = nil,
        captions: [NuvioSubtitle] = [],
        videoHeight: Int? = nil
    ) {
        self.videoUrl = videoUrl
        self.audioUrl = audioUrl
        self.requestHeaders = requestHeaders
        self.qualityLabel = qualityLabel
        self.diagnostics = diagnostics
        self.providerKind = providerKind
        self.providerName = providerName
        self.youtubeVideoId = youtubeVideoId
        self.captions = captions
        self.videoHeight = videoHeight
    }

    /// True when the source is known to top out below 720p, as some localized YouTube
    /// trailers do (Czech for The Dark Knight: 272p).
    var isBelowHD: Bool {
        guard let videoHeight, videoHeight > 0 else { return false }
        return videoHeight < 720
    }

    func withYouTubeMetadata(videoId: String) -> TrailerPlaybackSource {
        TrailerPlaybackSource(
            videoUrl: videoUrl,
            audioUrl: audioUrl,
            requestHeaders: requestHeaders,
            qualityLabel: qualityLabel,
            diagnostics: diagnostics,
            providerKind: providerKind ?? .youtube,
            providerName: providerName ?? qualityLabel ?? "YouTube",
            youtubeVideoId: youtubeVideoId ?? videoId,
            captions: captions,
            videoHeight: videoHeight
        )
    }

    /// Highest `videokbrate` asked of Plex's trailer source. That host serves one MP4 per
    /// rate, and for 8000 (what Trailerio's links ask for) it serves the largest file it has,
    /// which for some trailers is the master: 838 MB, about 50 Mbps, for Fraggle Rock: A
    /// Holiday Gift's two-minute trailer, which stalls on most connections. At 7000 the same
    /// trailer is 38.6 MB.
    static let plexTrailerMaxKbps = 7000

    /// `urlString` with `videokbrate` lowered to `plexTrailerMaxKbps` when it is a Plex
    /// trailer source (internetvideoarchive.net) link asking for more; unchanged otherwise.
    static func withoutMasterFile(_ urlString: String) -> String {
        guard var components = URLComponents(string: urlString),
              components.host?.hasSuffix("internetvideoarchive.net") == true,
              var items = components.queryItems,
              let index = items.firstIndex(where: { $0.name == "videokbrate" }),
              let rate = items[index].value.flatMap(Int.init), rate > plexTrailerMaxKbps else { return urlString }
        items[index].value = String(plexTrailerMaxKbps)
        components.queryItems = items
        return components.url?.absoluteString ?? urlString
    }

    /// Creates an AVPlayerItem for the trailer stream.
    func makePlayerItem(preferredForwardBufferDuration: TimeInterval? = nil) -> AVPlayerItem? {
        guard let url = URL(string: Self.withoutMasterFile(videoUrl)) else { return nil }
        var options: [String: Any] = [:]
        if let userAgent = requestHeaders["User-Agent"], !userAgent.isEmpty {
            options[AVURLAssetHTTPUserAgentKey] = userAgent
        }
        let extraHeaders = requestHeaders.filter { key, value in
            key.caseInsensitiveCompare("User-Agent") != .orderedSame && !value.isEmpty
        }
        if !extraHeaders.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = extraHeaders
        }
        let videoAsset = options.isEmpty
            ? AVURLAsset(url: url)
            : AVURLAsset(url: url, options: options)

        let item = AVPlayerItem(asset: videoAsset)
        if let preferredForwardBufferDuration {
            item.preferredForwardBufferDuration = preferredForwardBufferDuration
        }
        item.preferredPeakBitRate = 0
        item.preferredMaximumResolution = .zero
        return item
    }
}

final class TrailerPlaybackDiagnostics: @unchecked Sendable {
    static let shared = TrailerPlaybackDiagnostics()
    static let didUpdateNotification = Notification.Name("nuvio.tv.trailer.diagnostics.updated")

    struct Snapshot: Equatable, Sendable {
        let token: UUID
        let metaId: String
        let metaTitle: String
        let context: String
        let sourceMode: TrailerSourceMode
        let resolvedLanguage: String
        let tmdbEnabled: Bool
        let providerKind: TrailerProviderKind?
        let providerDetail: String?
        let youtubeVideoId: String?
        var observedResolution: String?
        var playbackError: String?
        var updatedAt: Date

        var formattedSummary: String {
            var parts: [String] = []
            if let providerKind {
                parts.append(providerKind.rawValue)
            } else {
                parts.append("None")
            }
            if let providerDetail, !providerDetail.isEmpty {
                parts.append(providerDetail)
            }
            if let youtubeVideoId, !youtubeVideoId.isEmpty {
                parts.append("yt:\(youtubeVideoId)")
            }
            if let observedResolution, !observedResolution.isEmpty {
                parts.append(observedResolution)
            } else if let playbackError, !playbackError.isEmpty {
                parts.append("Failed: \(playbackError)")
            }
            parts.append("\(sourceMode.displayTitle) · \(resolvedLanguage)")
            if !context.isEmpty {
                parts.append(context)
            }
            return parts.joined(separator: " · ")
        }
    }

    private let lock = NSLock()
    private var latestSnapshot: Snapshot?

    var currentSnapshot: Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        return latestSnapshot
    }

    var settingsSummary: String {
        currentSnapshot?.formattedSummary
            ?? L10n.string("tvos_settings_trailer_diagnostic_none", fallback: "None recorded yet")
    }

    @discardableResult
    func recordResolution(
        meta: NuvioMeta,
        context: String,
        source: TrailerPlaybackSource?,
        store: UserDefaults = ProfileSettings.current
    ) -> UUID {
        recordResolution(
            meta: meta,
            context: context,
            sourceMode: TrailerSettings.sourceMode(in: store),
            resolvedLanguage: TrailerSettings.resolvedLanguage(in: store),
            tmdbEnabled: TrailerLanguagePreference.isTmdbTrailerIntegrationActive(in: store),
            source: source
        )
    }

    @discardableResult
    func recordResolution(
        meta: NuvioMeta,
        context: String,
        sourceMode: TrailerSourceMode,
        resolvedLanguage: String,
        tmdbEnabled: Bool,
        source: TrailerPlaybackSource?
    ) -> UUID {
        let token = UUID()
        let detail = source?.providerName ?? source?.qualityLabel
        let snapshot = Snapshot(
            token: token,
            metaId: meta.id,
            metaTitle: meta.name,
            context: context,
            sourceMode: sourceMode,
            resolvedLanguage: resolvedLanguage,
            tmdbEnabled: tmdbEnabled,
            providerKind: source?.providerKind,
            providerDetail: detail,
            youtubeVideoId: source?.youtubeVideoId,
            observedResolution: nil,
            playbackError: source == nil ? "No trailer source resolved" : nil,
            updatedAt: Date()
        )
        lock.lock()
        latestSnapshot = snapshot
        lock.unlock()

        let providerLabel = source?.providerKind?.rawValue ?? "none"
        let detailLabel = detail ?? "none"
        let ytLabel = source?.youtubeVideoId ?? "-"
        PlaybackDiagnosticLogStore.shared.append(
            source: "Trailer",
            message: "Resolved [\(context)] id=\(meta.id) mode=\(sourceMode.rawValue) lang=\(resolvedLanguage) tmdb=\(tmdbEnabled) provider=\(providerLabel) detail=\"\(detailLabel)\" ytId=\(ytLabel)",
            systemLogLevel: source == nil ? .warning : .notice
        )

        let event: PlaybackDiagnosticTimeline.EventName = source?.providerKind?.timelineResolvedEvent ?? .trailerResolutionFailed
        postUpdateAndTimeline(event)
        return token
    }

    func recordPlaybackReady(token: UUID, resolution: String?) {
        lock.lock()
        guard var current = latestSnapshot, current.token == token else {
            lock.unlock()
            return
        }
        let changed = resolution != nil && current.observedResolution != resolution
        if let resolution, !resolution.isEmpty {
            current.observedResolution = resolution
        }
        current.playbackError = nil
        current.updatedAt = Date()
        latestSnapshot = current
        lock.unlock()

        if changed {
            let providerLabel = current.providerKind?.rawValue ?? "unknown"
            let ytLabel = current.youtubeVideoId ?? "-"
            PlaybackDiagnosticLogStore.shared.append(
                source: "Trailer",
                message: "Playback ready [\(current.context)] id=\(current.metaId) provider=\(providerLabel) ytId=\(ytLabel) resolution=\(resolution ?? "unknown")",
                systemLogLevel: .notice
            )
            postUpdateAndTimeline(.trailerPlaybackStarted)
        } else {
            postUpdateOnly()
        }
    }

    func recordPlaybackFailed(token: UUID, errorDescription: String) {
        lock.lock()
        guard var current = latestSnapshot, current.token == token else {
            lock.unlock()
            return
        }
        current.playbackError = errorDescription
        current.updatedAt = Date()
        latestSnapshot = current
        lock.unlock()

        let providerLabel = current.providerKind?.rawValue ?? "unknown"
        let ytLabel = current.youtubeVideoId ?? "-"
        PlaybackDiagnosticLogStore.shared.append(
            source: "Trailer",
            message: "Playback failed [\(current.context)] id=\(current.metaId) provider=\(providerLabel) ytId=\(ytLabel) error=\"\(errorDescription)\"",
            systemLogLevel: .warning
        )
        postUpdateAndTimeline(.trailerPlaybackFailed)
    }

    private func postUpdateOnly() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
        }
    }

    private func postUpdateAndTimeline(_ event: PlaybackDiagnosticTimeline.EventName) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
            PlaybackTimelineRecorder.record(event)
        }
    }
}

/// Observes an `AVPlayerItem`'s actual decoded video dimensions and failure state
/// for trailer diagnostics without retaining the item strongly.
final class TrailerAVPlayerDiagnosticObserver: @unchecked Sendable {
    private let token: UUID
    private var statusObserver: NSKeyValueObservation?
    private var sizeObserver: NSKeyValueObservation?
    private var failedObserver: NSObjectProtocol?
    private var lock = os_unfair_lock_s()
    private var didReportStarted = false
    private var lastReportedResolution: String?

    init(item: AVPlayerItem, token: UUID) {
        self.token = token
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            self?.handleUpdate(for: observedItem)
        }
        sizeObserver = item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] observedItem, _ in
            self?.handleUpdate(for: observedItem)
        }
        failedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let error = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)?.localizedDescription
                ?? "Failed to play to end"
            TrailerPlaybackDiagnostics.shared.recordPlaybackFailed(token: self.token, errorDescription: error)
        }
    }

    private func handleUpdate(for item: AVPlayerItem) {
        if item.status == .failed {
            let description = item.error?.localizedDescription ?? "AVPlayerItem failed"
            TrailerPlaybackDiagnostics.shared.recordPlaybackFailed(token: token, errorDescription: description)
            return
        }
        if let resolution = Self.formattedResolution(for: item) {
            reportResolutionIfChanged(resolution)
            return
        }
        if item.status == .readyToPlay {
            var shouldReport = false
            os_unfair_lock_lock(&lock)
            if !didReportStarted {
                didReportStarted = true
                shouldReport = true
            }
            os_unfair_lock_unlock(&lock)
            if shouldReport {
                TrailerPlaybackDiagnostics.shared.recordPlaybackReady(token: token, resolution: nil)
            }
            DispatchQueue.global(qos: .utility).async { [weak self, weak item] in
                guard let self, let item else { return }
                let tracks = item.tracks.compactMap(\.assetTrack).filter { $0.mediaType == .video }
                guard !tracks.isEmpty else { return }
                Task { [weak self] in
                    guard let self else { return }
                    for track in tracks {
                        if let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                            let transformed = natural.applying(transform)
                            let w = Int(abs(transformed.width).rounded())
                            let h = Int(abs(transformed.height).rounded())
                            if w > 0, h > 0 {
                                self.reportResolutionIfChanged("\(w)×\(h)")
                                return
                            }
                        }
                    }
                }
            }
        }
    }

    private func reportResolutionIfChanged(_ resolution: String) {
        var shouldReport = false
        os_unfair_lock_lock(&lock)
        if resolution != lastReportedResolution {
            lastReportedResolution = resolution
            didReportStarted = true
            shouldReport = true
        }
        os_unfair_lock_unlock(&lock)
        if shouldReport {
            TrailerPlaybackDiagnostics.shared.recordPlaybackReady(token: token, resolution: resolution)
        }
    }

    static func formattedResolution(for item: AVPlayerItem) -> String? {
        let presentation = item.presentationSize
        if presentation.width > 0, presentation.height > 0 {
            return "\(Int(presentation.width.rounded()))×\(Int(presentation.height.rounded()))"
        }
        return nil
    }

    func invalidate() {
        statusObserver?.invalidate()
        statusObserver = nil
        sizeObserver?.invalidate()
        sizeObserver = nil
        if let failedObserver {
            NotificationCenter.default.removeObserver(failedObserver)
            self.failedObserver = nil
        }
    }

    deinit {
        invalidate()
    }
}

enum ContinueWatchingFeatureFlags {
    /// Next Up remains enabled in normal builds. Set this false only when
    /// isolating the cost of the Next Up metadata path.
    static let nextUpCardsEnabled = true
}

/// The one unwatched episode that may be revealed by the episode spoiler
/// setting. Selection follows the full guide order and the furthest watched
/// episode, so out-of-order watch history never reveals several later cards.
enum EpisodeSpoilerPolicy {
    /// An episode's title, or nil when Hide Unwatched Titles is on and the episode is still
    /// protected. `isProtected` is only checked with the setting on.
    static func revealedTitle(
        of episode: NuvioVideo,
        hidesUnwatchedTitles: Bool,
        isProtected: @autoclosure () -> Bool
    ) -> String? {
        if hidesUnwatchedTitles && isProtected() { return nil }
        return episode.title
    }

    static func completedLedgerEpisodeKeysByContentID() -> [String: Set<String>] {
        completedLedgerEpisodeKeysByContentID(from: WatchProgressLedger.records())
    }

    static func completedLedgerEpisodeKeysByContentID(
        from records: [WatchProgressRecord]
    ) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for record in records {
            guard record.isSeries,
                  record.isEpisode,
                  WatchProgressLedger.isComplete(record),
                  let season = record.season, season > 0,
                  let episode = record.episode, episode > 0 else {
                continue
            }
            let contentID = record.contentId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !contentID.isEmpty else { continue }
            result[contentID, default: []].insert("\(season):\(episode)")
        }
        return result
    }

    static func completedLedgerEpisodeKeys(
        for meta: NuvioMeta,
        from records: [WatchProgressRecord]
    ) -> Set<String> {
        let contentIDs = exactProgressContentIDs(for: meta)
        return records.reduce(into: Set<String>()) { result, record in
            guard contentIDs.contains(record.contentId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()),
                  record.isSeries,
                  record.isEpisode,
                  WatchProgressLedger.isComplete(record),
                  let season = record.season, season > 0,
                  let episode = record.episode, episode > 0 else {
                return
            }
            result.insert("\(season):\(episode)")
        }
    }

    /// The evidence of one title, for a page that shows only that title: its completed episodes
    /// under each id it is known by, so a cached copy also says which title it was read for.
    static func completedLedgerEpisodeKeysByContentID(
        for meta: NuvioMeta?,
        from records: [WatchProgressRecord] = WatchProgressLedger.records()
    ) -> [String: Set<String>] {
        guard let meta else { return [:] }
        let episodeKeys = completedLedgerEpisodeKeys(for: meta, from: records)
        return Dictionary(uniqueKeysWithValues: exactProgressContentIDs(for: meta).map { ($0, episodeKeys) })
    }

    /// False when the title gained an id, or another title took its place, since `evidence` was read.
    static func completedLedgerEvidence(_ evidence: [String: Set<String>], isFor meta: NuvioMeta?) -> Bool {
        Set(evidence.keys) == (meta.map { exactProgressContentIDs(for: $0) } ?? [])
    }

    /// Watch evidence for spoiler decisions uses stable IDs and completed
    /// playback records. The catalog title/year fallback is intentionally
    /// excluded because two different series can share a title.
    static func watchedEpisodeKeys(
        for meta: NuvioMeta,
        in episodes: [NuvioVideo]?,
        snapshot: WatchedSnapshot? = nil,
        completedLedgerKeysByContentID: [String: Set<String>]? = nil,
        includeAniList: Bool = true
    ) -> Set<String> {
        guard let episodes, !episodes.isEmpty else { return [] }
        let snapshot = snapshot ?? WatchedStore.currentSnapshot()
        var result = snapshot.watchedEpisodeKeys(meta: meta)
        for episode in episodes where snapshot.episodeWatchCount(
            meta: meta,
            season: episode.season,
            episode: episode.episode
        ) > 0 {
            result.insert(episodeKey(for: episode))
        }
        if includeAniList {
            result.formUnion(AniListAccount.watchedEpisodeKeys(meta: meta))
        }
        result.formUnion(PlexWatched.watchedEpisodeKeys(meta: meta))

        let ledgerKeys = completedLedgerKeysByContentID ?? completedLedgerEpisodeKeysByContentID()
        return trustedWatchedEpisodeKeys(
            for: meta,
            exactEpisodeKeys: result,
            completedLedgerKeysByContentID: ledgerKeys
        )
    }

    static func trustedWatchedEpisodeKeys(
        for meta: NuvioMeta,
        exactEpisodeKeys: Set<String>,
        completedLedgerKeysByContentID: [String: Set<String>]
    ) -> Set<String> {
        var result = exactEpisodeKeys
        for contentID in exactProgressContentIDs(for: meta) {
            result.formUnion(completedLedgerKeysByContentID[contentID] ?? [])
        }
        return result
    }

    static func revealableNextEpisodeKey(
        in episodes: [NuvioVideo]?,
        watchedEpisodeKeys: Set<String>,
        guideIsOrdered: Bool = false
    ) -> String? {
        guard let episodes, !watchedEpisodeKeys.isEmpty else { return nil }

        // Specials (season 0 or invalid numbering) are not part of the regular
        // next-up sequence and must remain protected without explicit evidence.
        let regularEpisodes = episodes.enumerated()
            .filter { $0.element.season > 0 && $0.element.episode > 0 }
        let ordered: [NuvioVideo]
        if guideIsOrdered {
            ordered = regularEpisodes.map(\.element)
        } else {
            ordered = regularEpisodes
            .sorted { lhs, rhs in
                if lhs.element.season != rhs.element.season {
                    return lhs.element.season < rhs.element.season
                }
                if lhs.element.episode != rhs.element.episode {
                    return lhs.element.episode < rhs.element.episode
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
        }
        guard ordered.count > 1 else { return nil }

        guard let furthestWatchedIndex = ordered.indices.last(where: {
            watchedEpisodeKeys.contains(episodeKey(for: ordered[$0]))
        }) else {
            return nil
        }

        let nextIndex = furthestWatchedIndex + 1
        guard ordered.indices.contains(nextIndex) else { return nil }
        let predecessor = ordered[furthestWatchedIndex]
        let nextEpisode = ordered[nextIndex]
        let predecessorKey = episodeKey(for: predecessor)
        let nextEpisodeKey = episodeKey(for: ordered[nextIndex])
        guard watchedEpisodeKeys.contains(predecessorKey),
              predecessorKey != nextEpisodeKey,
              !watchedEpisodeKeys.contains(nextEpisodeKey),
              isConsecutiveGuideSuccessor(nextEpisode, after: predecessor, in: ordered) else {
            return nil
        }
        return nextEpisodeKey
    }

    static func isRevealableNextEpisode(
        _ episode: NuvioVideo,
        in episodes: [NuvioVideo]?,
        watchedEpisodeKeys: Set<String>
    ) -> Bool {
        revealableNextEpisodeKey(in: episodes, watchedEpisodeKeys: watchedEpisodeKeys)
            == episodeKey(for: episode)
    }

    static func episodeKey(for episode: NuvioVideo) -> String {
        "\(episode.season):\(episode.episode)"
    }

    private static func exactProgressContentIDs(for meta: NuvioMeta) -> Set<String> {
        var result = Set<String>()
        for rawValue in [meta.id, meta.imdbId].compactMap({ $0 }) {
            let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !normalized.isEmpty { result.insert(normalized) }
        }
        if let tmdbID = meta.tmdbId {
            result.insert(String(tmdbID))
            result.insert("tmdb:\(tmdbID)")
        }
        return result
    }

    private static func isConsecutiveGuideSuccessor(
        _ next: NuvioVideo,
        after previous: NuvioVideo,
        in ordered: [NuvioVideo]
    ) -> Bool {
        if next.season == previous.season {
            return next.episode == previous.episode + 1
        }
        guard next.season == previous.season + 1, next.episode == 1 else { return false }
        let previousSeasonEpisodes = ordered.filter { $0.season == previous.season }
        guard previousSeasonEpisodes.last?.id == previous.id else { return false }
        return previousSeasonEpisodes.enumerated().allSatisfy { index, episode in
            episode.episode == index + 1
        }
    }
}

struct ContinueWatchingItem: Identifiable, Codable, Equatable, Sendable {
    var id: String { meta.id }
    let meta: NuvioMeta
    let streamUrl: String
    let position: Double
    let duration: Double
    let lastWatchedAt: Date
    /// Which episode this progress belongs to (nil for movies and for entries
    /// saved before episode tracking existed — optionals keep old JSON decoding).
    let season: Int?
    let episode: Int?
    let released: String?
    /// Fresh episode metadata is stored independently from `meta.videos` so a
    /// placeholder episode guide entry (for example "TBA") can be corrected
    /// without discarding the rest of the series metadata.
    let episodeTitleOverride: String?
    let episodeOverviewOverride: String?
    let episodeThumbnailOverride: String?
    /// True when this entry is a fresh next-episode suggestion (the previous
    /// episode was finished) rather than real playback progress. Optional so
    /// old persisted JSON keeps decoding.
    let isUpNext: Bool?
    /// Which season the finished episode that seeded this suggestion belonged to.
    /// `season` above is the *suggested* episode's, so the two are the only way
    /// to tell a season rollover from a step within a season. Nil for progress
    /// entries, for JSON written before this existed, and wherever the seed is
    /// unknown — a rollover is then simply not claimed.
    let upNextSeedSeason: Int?
    // Capture the phase so a release during an open Home session invalidates
    // the row even when the metadata and episode numbers haven't changed.
    enum PremiereStatus: String, Codable, Sendable { case upcoming, today, aired }
    let premiereStatus: PremiereStatus?
    var isLibraryPremiere: Bool { premiereStatus != nil }

    /// The episode this entry points at, resolved once at construction.
    ///
    /// Everything below — the title, the artwork, the overview, the aired check,
    /// the badge — used to re-derive this on every read, and the derivation walks
    /// `meta.videos` end to end. A card's body reads four or five of them, and
    /// SwiftUI re-evaluates that body repeatedly while the row scrolls, so a
    /// long-running series had its whole episode guide scanned several times per
    /// card per frame. Derived state, so it is deliberately absent from the
    /// persisted JSON and rebuilt on decode instead.
    private let resolved: ResolvedEpisode

    private struct ResolvedEpisode {
        let numbers: (season: Int, episode: Int)?
        let video: NuvioVideo?
    }

    var isUpNextEntry: Bool { isUpNext == true }
    /// The episode guide travels with refreshed metadata. Prefer it over the
    /// stored enrichment override so an air-date correction is reflected without
    /// waiting for a progress record to be rebuilt.
    private var effectiveEpisodeReleaseDate: String? {
        EpisodeReleasePolicy.firstValidRelease(episodeVideo?.released, released)
    }
    var hasAired: Bool {
        if let premiereStatus { return premiereStatus == .aired }
        return EpisodeReleasePolicy.hasAired(effectiveEpisodeReleaseDate, in: meta.videos)
    }
    var isAiringToday: Bool { EpisodeReleasePolicy.isAiringToday(effectiveEpisodeReleaseDate) }
    var airDateText: String? { EpisodeReleasePolicy.airDateText(for: effectiveEpisodeReleaseDate) }
    var upNextBadgeText: String {
        guard isUpNextEntry else { return remainingText }
        if isLibraryPremiere {
            if hasAired { return L10n.string("cw_premiere", fallback: "PREMIERE") }
            if isAiringToday { return L10n.string("cw_premiere_today", fallback: "PREMIERES TODAY") }
            if let airDateText { return L10n.format("cw_premiere_date", fallback: "PREMIERES %@", airDateText.uppercased()) }
        }
        if hasAired {
            if isNewSeasonDrop { return L10n.string("cw_badge_new_season", fallback: "NEW SEASON") }
            return isNewEpisodeDrop ? L10n.string("cw_badge_new_episode", fallback: "NEW EPISODE") : L10n.string("cw_badge_next_up", fallback: "NEXT UP")
        }
        if let airDateText { return L10n.format("cw_badge_airs_date", fallback: "AIRS %@", airDateText.uppercased()) }
        return L10n.string("cw_badge_upcoming", fallback: "UPCOMING")
    }

    /// An aired up-next episode reads as a "New Episode" drop only while it is
    /// inside the release-alert window *and* it aired after the episode that
    /// seeded this card was watched — `lastWatchedAt` on an up-next entry is the
    /// finished episode's timestamp, not this one's. Without the second half a
    /// show the viewer is simply behind on claims a drop it never had: the badge
    /// said "New Episode" for any episode released in the last two months, even
    /// one that was already out weeks before they watched the previous one.
    var isNewEpisodeDrop: Bool {
        isUpNextEntry && hasAired && EpisodeReleasePolicy.isNewEpisodeDrop(
            released: effectiveEpisodeReleaseDate,
            seedWatchedAt: lastWatchedAt
        )
    }

    /// A new drop that also crosses a season boundary — a returning show rather
    /// than the next episode of one already running, which is the more useful
    /// thing to say. Both season numbers have to be known, so a card whose seed
    /// season was never recorded stays "New Episode" instead of guessing.
    /// Android's `isNewSeasonRelease` reads the same way.
    var isNewSeasonDrop: Bool {
        guard isNewEpisodeDrop,
              let upNextSeedSeason,
              let season = resolved.numbers?.season else { return false }
        return season != upNextSeedSeason
    }

    /// Where this card sits in the row's newest-first order.
    ///
    /// A genuine drop is ranked by when it aired, not by when the viewer finished
    /// the previous episode — otherwise a show they have been away from for
    /// months sinks to the bottom of the row on the very day it comes back, which
    /// is exactly the day it deserves the top. Everything else keeps its watch
    /// time, so this only ever promotes a card the badge already calls news.
    /// Mirrors the Android client's `sortTimestamp`.
    var recencySortDate: Date {
        guard isNewEpisodeDrop,
              let releaseDate = EpisodeReleasePolicy.releaseDate(
                for: effectiveEpisodeReleaseDate
              ) else { return lastWatchedAt }
        return releaseDate
    }

    init(
        meta: NuvioMeta,
        streamUrl: String,
        position: Double,
        duration: Double,
        lastWatchedAt: Date,
        season: Int? = nil,
        episode: Int? = nil,
        released: String? = nil,
        episodeTitleOverride: String? = nil,
        episodeOverviewOverride: String? = nil,
        episodeThumbnailOverride: String? = nil,
        isUpNext: Bool? = nil,
        upNextSeedSeason: Int? = nil,
        premiereStatus: PremiereStatus? = nil
    ) {
        self.meta = meta
        self.streamUrl = streamUrl
        self.position = position
        self.duration = duration
        self.lastWatchedAt = lastWatchedAt
        self.season = season
        self.episode = episode
        self.released = released
        self.episodeTitleOverride = episodeTitleOverride
        self.episodeOverviewOverride = episodeOverviewOverride
        self.episodeThumbnailOverride = episodeThumbnailOverride
        self.isUpNext = isUpNext
        self.upNextSeedSeason = upNextSeedSeason
        self.premiereStatus = premiereStatus
        self.resolved = Self.resolveEpisode(
            meta: meta,
            streamUrl: streamUrl,
            season: season,
            episode: episode
        )
    }

    /// Decoding rebuilds the resolved episode rather than reading it: it is
    /// derived from `meta` and the stored numbers, so keeping it out of the JSON
    /// leaves the persisted shape (and every older payload) untouched.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        meta = try container.decode(NuvioMeta.self, forKey: .meta)
        streamUrl = try container.decode(String.self, forKey: .streamUrl)
        position = try container.decode(Double.self, forKey: .position)
        duration = try container.decode(Double.self, forKey: .duration)
        lastWatchedAt = try container.decode(Date.self, forKey: .lastWatchedAt)
        season = try container.decodeIfPresent(Int.self, forKey: .season)
        episode = try container.decodeIfPresent(Int.self, forKey: .episode)
        released = try container.decodeIfPresent(String.self, forKey: .released)
        episodeTitleOverride = try container.decodeIfPresent(String.self, forKey: .episodeTitleOverride)
        episodeOverviewOverride = try container.decodeIfPresent(String.self, forKey: .episodeOverviewOverride)
        episodeThumbnailOverride = try container.decodeIfPresent(String.self, forKey: .episodeThumbnailOverride)
        isUpNext = try container.decodeIfPresent(Bool.self, forKey: .isUpNext)
        premiereStatus = try container.decodeIfPresent(PremiereStatus.self, forKey: .premiereStatus)
        upNextSeedSeason = try container.decodeIfPresent(Int.self, forKey: .upNextSeedSeason)
        resolved = Self.resolveEpisode(
            meta: meta,
            streamUrl: streamUrl,
            season: season,
            episode: episode
        )
    }

    /// Only the stored fields; `resolved` is derived and never encoded.
    private enum CodingKeys: String, CodingKey {
        case meta
        case streamUrl
        case position
        case duration
        case lastWatchedAt
        case season
        case episode
        case released
        case episodeTitleOverride
        case episodeOverviewOverride
        case episodeThumbnailOverride
        case isUpNext
        case upNextSeedSeason
        case premiereStatus
    }

    /// Returns a copy with missing metadata/artwork filled from `resolvedMeta`,
    /// preserving playback identity, stream URL, and resume progress.
    func enrichingMetadata(from resolvedMeta: NuvioMeta, compactMeta: Bool = false) -> ContinueWatchingItem {
        let mergedMeta = meta.enrichingMissingMetadata(from: resolvedMeta, preservingID: true)
        let persistedMeta = compactMeta ? mergedMeta.persistenceSnapshot : mergedMeta
        let numbers = episodeNumbers
        let matchedEpisode = numbers.flatMap { num in
            mergedMeta.videos?.first { $0.season == num.season && $0.episode == num.episode }
        }
        let cleanTitle = matchedEpisode?.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let validTitle = cleanTitle.flatMap {
            ($0.isEmpty || $0.caseInsensitiveCompare("TBA") == .orderedSame) ? nil : $0
        }
        let currentTitle = episodeTitleOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let nextTitle = (currentTitle.isEmpty || currentTitle.caseInsensitiveCompare("TBA") == .orderedSame)
            ? (validTitle ?? episodeTitleOverride)
            : episodeTitleOverride
        let currentOverview = episodeOverviewOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let nextOverview = currentOverview.isEmpty
            ? (matchedEpisode?.overview ?? episodeOverviewOverride)
            : episodeOverviewOverride
        let currentThumbnail = episodeThumbnailOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let nextThumbnail = currentThumbnail.isEmpty
            ? (matchedEpisode?.thumbnail ?? episodeThumbnailOverride)
            : episodeThumbnailOverride

        return ContinueWatchingItem(
            meta: persistedMeta,
            streamUrl: streamUrl,
            position: position,
            duration: duration,
            lastWatchedAt: lastWatchedAt,
            season: season,
            episode: episode,
            released: released ?? matchedEpisode?.released,
            episodeTitleOverride: nextTitle,
            episodeOverviewOverride: nextOverview,
            episodeThumbnailOverride: nextThumbnail,
            isUpNext: isUpNext,
            upNextSeedSeason: upNextSeedSeason,
            premiereStatus: premiereStatus
        )
    }

    /// Episode numbers for display, plus the guide entry they point at. Entries
    /// saved before episode tracking have nil season/episode; for those, fall
    /// back to a stream filename tag when possible, then to the first playable
    /// episode in stored series metadata.
    private static func resolveEpisode(
        meta: NuvioMeta,
        streamUrl: String,
        season: Int?,
        episode: Int?
    ) -> ResolvedEpisode {
        guard let numbers = resolveNumbers(
            meta: meta,
            streamUrl: streamUrl,
            season: season,
            episode: episode
        ) else {
            return ResolvedEpisode(numbers: nil, video: nil)
        }
        let video = meta.videos?.first {
            $0.season == numbers.season && $0.episode == numbers.episode
        }
        return ResolvedEpisode(numbers: numbers, video: video)
    }

    private static func resolveNumbers(
        meta: NuvioMeta,
        streamUrl: String,
        season: Int?,
        episode: Int?
    ) -> (season: Int, episode: Int)? {
        if let season, let episode { return (season, episode) }
        guard meta.isSeries else { return nil }
        if let numbers = EpisodeTagResolver.episodeNumbers(in: streamUrl) {
            return numbers
        }
        return firstPlayableEpisode(in: meta).map { ($0.season, $0.episode) }
    }

    private static func firstPlayableEpisode(in meta: NuvioMeta) -> NuvioVideo? {
        guard let videos = meta.videos, !videos.isEmpty else { return nil }
        let sorted = videos.sorted {
            (seasonSortKey($0.season), $0.episode) < (seasonSortKey($1.season), $1.episode)
        }
        return sorted.first { $0.season > 0 } ?? sorted.first
    }

    private static func seasonSortKey(_ season: Int) -> Int {
        season <= 0 ? Int.max : season
    }

    private var resolvedNumbers: (season: Int, episode: Int)? {
        resolved.numbers
    }

    var episodeNumbers: (season: Int, episode: Int)? {
        resolved.numbers
    }

    /// "S1 E3 · Title" line for the episode in progress; nil when unknown.
    var episodeDisplayLine: String? {
        guard let label = episodeLabel else { return nil }
        if let title = episodeDisplayTitle {
            return "\(label) · \(title)"
        }
        return label
    }

    /// "S1 E3" label for the episode in progress; nil when unknown.
    var episodeLabel: String? {
        guard let numbers = resolvedNumbers else { return nil }
        return AniListMetaBuilder.episodeCode(id: meta.id, season: numbers.season, episode: numbers.episode)
    }

    /// The full episode entry from the stored series meta, carrying the
    /// episode's title and overview for display.
    var episodeVideo: NuvioVideo? {
        resolved.video
    }

    var episodeDisplayTitle: String? {
        meaningfulEpisodeText(episodeTitleOverride) ?? meaningfulEpisodeText(episodeVideo?.title)
    }

    var episodeOverview: String? {
        meaningfulEpisodeText(episodeOverviewOverride) ?? meaningfulEpisodeText(episodeVideo?.overview)
    }

    var episodeArtworkURL: String? {
        for candidate in [episodeThumbnailOverride, episodeVideo?.thumbnail] {
            guard let candidate else { continue }
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    /// Player-style episode line ("S1 · E3 · Title"); nil when unknown.
    var episodeSubtitle: String? {
        guard let numbers = resolvedNumbers else { return nil }
        let title = episodeDisplayTitle ?? "Episode \(numbers.episode)"
        return "S\(numbers.season) · E\(numbers.episode) · \(title)"
    }

    private func meaningfulEpisodeText(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty,
              value.caseInsensitiveCompare("TBA") != .orderedSame else {
            return nil
        }
        return value
    }

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    var resumePosition: Double {
        guard duration > 0 else { return max(0, position) }
        return max(0, min(position, max(duration - 5, 0)))
    }

    var remainingText: String {
        // Synced rows can arrive without a runtime; there is no honest number to
        // show for those, so offer the action instead.
        guard duration > 0 else { return L10n.string("action_resume", fallback: "Resume").uppercased() }
        let remaining = max(0, duration - position)
        let minutes = Int(remaining / 60)
        let hours = minutes / 60
        let remainder = minutes % 60

        if hours > 0 {
            return L10n.format("cw_hours_minutes_left", fallback: "%1$dh %2$dm left", hours, remainder)
        }
        return L10n.format("cw_minutes_left", fallback: "%dm left", max(minutes, 1))
    }

    func isContentEqual(to other: ContinueWatchingItem) -> Bool {
        meta == other.meta
            && streamUrl == other.streamUrl
            && position == other.position
            && duration == other.duration
            && lastWatchedAt == other.lastWatchedAt
            && season == other.season
            && episode == other.episode
            && released == other.released
            && isUpNext == other.isUpNext
            && episodeTitleOverride == other.episodeTitleOverride
            && episodeOverviewOverride == other.episodeOverviewOverride
            && episodeThumbnailOverride == other.episodeThumbnailOverride
            && upNextSeedSeason == other.upNextSeedSeason
            && premiereStatus == other.premiereStatus
    }

    static func == (lhs: ContinueWatchingItem, rhs: ContinueWatchingItem) -> Bool {
        lhs.isContentEqual(to: rhs)
    }
}

/// What selecting a Continue Watching card opens, as Android's "On Select" setting.
/// The default keeps the earlier behavior: an episode that has not aired yet opens
/// Details, and everything else plays.
enum ContinueWatchingSelectAction: String, CaseIterable {
    case stream = "Open Stream"
    case details = "Open Details"
    case detailsForUpcoming = "Details for Upcoming Only"

    static let defaultAction = ContinueWatchingSelectAction.detailsForUpcoming

    static func stored(_ raw: String?) -> ContinueWatchingSelectAction {
        raw.flatMap(ContinueWatchingSelectAction.init(rawValue:)) ?? defaultAction
    }

    static func current(in store: UserDefaults = ProfileSettings.current) -> ContinueWatchingSelectAction {
        stored(store.string(forKey: SettingsKey.continueWatchingSelectAction))
    }

    /// True when selecting `item` should open its Details page instead of playing it.
    func opensDetails(for item: ContinueWatchingItem) -> Bool {
        switch self {
        case .stream: return false
        case .details: return true
        case .detailsForUpcoming: return ContinueWatchingSortPolicy.isUpcomingItem(item)
        }
    }

    var localizedTitle: String {
        switch self {
        case .stream: return L10n.string("layout_cw_click_stream", fallback: "Open Stream")
        case .details: return L10n.string("layout_cw_click_details", fallback: "Open Details")
        case .detailsForUpcoming:
            return L10n.string("layout_cw_click_details_upcoming", fallback: "Details for Upcoming Only")
        }
    }

    var localizedDescription: String {
        switch self {
        case .stream:
            return L10n.string("layout_cw_click_stream_desc", fallback: "Pick a source or resume playback")
        case .details:
            return L10n.string("layout_cw_click_details_desc", fallback: "Open the details page of the title")
        case .detailsForUpcoming:
            return L10n.string(
                "layout_cw_click_details_upcoming_desc",
                fallback: "Open details for episodes that have not aired yet, the stream for the rest"
            )
        }
    }
}

/// Orders the Continue Watching row.
///
/// Every recency comparison here reads `recencySortDate` rather than
/// `lastWatchedAt`: the two differ only for a genuine new drop, which ranks by
/// its air date so a returning show surfaces the day it returns instead of at
/// the age of the episode that seeded it.
enum ContinueWatchingSortPolicy {
    private struct SortEntry {
        let item: ContinueWatchingItem
        let index: Int
        let isUpcoming: Bool
        let recencyDate: Date
        let airDate: Date?
        let releaseOrderDate: Date?
    }

    static func isUpcomingItem(_ item: ContinueWatchingItem) -> Bool {
        item.isUpNextEntry && !item.hasAired && !item.isAiringToday
    }

    static func sorted(_ items: [ContinueWatchingItem], preference: String) -> [ContinueWatchingItem] {
        let entries = makeEntries(items, includeReleaseOrderDate: preference == "Release order")
        switch preference {
        case "Streaming Style":
            let (released, unreleased) = partitionEntries(entries)
            return released.map(\.item) + unreleased.map(\.item)
        case "Separate Upcoming Row":
            return partitionEntries(entries).released.map(\.item)
        case "Recently watched":
            return entries
                .sorted { lhs, rhs in
                    if lhs.recencyDate != rhs.recencyDate {
                        return lhs.recencyDate > rhs.recencyDate
                    }
                    return lhs.index < rhs.index
                }
                .map(\.item)
        case "Release order":
            return entries
                .sorted { lhs, rhs in
                    switch (lhs.releaseOrderDate, rhs.releaseOrderDate) {
                    case let (left?, right?) where left != right: return left > right
                    case (_?, nil): return true
                    case (nil, _?): return false
                    default: break
                    }
                    if lhs.recencyDate != rhs.recencyDate {
                        return lhs.recencyDate > rhs.recencyDate
                    }
                    return lhs.index < rhs.index
                }
                .map(\.item)
        case "Next up":
            return entries
                .sorted { lhs, rhs in
                    if lhs.item.isUpNextEntry != rhs.item.isUpNextEntry {
                        return lhs.item.isUpNextEntry
                    }
                    if lhs.recencyDate != rhs.recencyDate {
                        return lhs.recencyDate > rhs.recencyDate
                    }
                    return lhs.index < rhs.index
                }
                .map(\.item)
        case "Default":
            return sortEntriesByRecency(entries).map(\.item)
        default:
            return items
        }
    }

    /// Extracts the unaired/upcoming episodes for a dedicated Upcoming row,
    /// ordered with soonest air date first.
    static func upcomingItems(_ items: [ContinueWatchingItem]) -> [ContinueWatchingItem] {
        let (_, unreleased) = partitionByAirStatus(items)
        return unreleased
    }

    static func partitionByAirStatus(
        _ items: [ContinueWatchingItem]
    ) -> (released: [ContinueWatchingItem], unreleased: [ContinueWatchingItem]) {
        let (released, unreleased) = partitionEntries(makeEntries(items))
        return (released.map(\.item), unreleased.map(\.item))
    }

    private static func makeEntries(
        _ items: [ContinueWatchingItem],
        includeReleaseOrderDate: Bool = false
    ) -> [SortEntry] {
        items.enumerated().map { index, item in
            let airDate = airDate(item)
            return SortEntry(
                item: item,
                index: index,
                isUpcoming: isUpcomingItem(item),
                recencyDate: item.recencySortDate,
                airDate: airDate,
                releaseOrderDate: includeReleaseOrderDate
                    ? releaseOrderDate(item, airDate: airDate)
                    : nil
            )
        }
    }

    private static func partitionEntries(
        _ entries: [SortEntry]
    ) -> (released: [SortEntry], unreleased: [SortEntry]) {
        let released = entries.filter { !$0.isUpcoming }
        let unreleased = entries.filter(\.isUpcoming)
        let sortedReleased = sortEntriesByRecency(released)
        let sortedUnreleased = unreleased.sorted { lhs, rhs in
            let dateL = lhs.airDate
            let dateR = rhs.airDate
            switch (dateL, dateR) {
            case let (dateL?, dateR?) where dateL != dateR:
                return dateL < dateR
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.index < rhs.index
            }
        }

        return (sortedReleased, sortedUnreleased)
    }

    private static func sortByRecency(_ items: [ContinueWatchingItem]) -> [ContinueWatchingItem] {
        sortEntriesByRecency(makeEntries(items)).map(\.item)
    }

    private static func sortEntriesByRecency(_ entries: [SortEntry]) -> [SortEntry] {
        entries
            .sorted { lhs, rhs in
                if lhs.recencyDate != rhs.recencyDate {
                    return lhs.recencyDate > rhs.recencyDate
                }
                return lhs.index < rhs.index
            }
    }

    private static func airDate(_ item: ContinueWatchingItem) -> Date? {
        EpisodeReleasePolicy.firstValidRelease(item.episodeVideo?.released, item.released)
            .flatMap { EpisodeReleasePolicy.releaseDate(for: $0) }
    }

    private static func releaseOrderDate(_ item: ContinueWatchingItem, airDate: Date?) -> Date? {
        if let airDate { return airDate }
        if let date = EpisodeReleasePolicy.firstValidRelease(item.meta.released)
            .flatMap({ EpisodeReleasePolicy.releaseDate(for: $0) }) {
            return date
        }
        guard let year = item.meta.year else { return nil }
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = 1
        components.day = 1
        return components.date
    }

}

enum ContinueWatchingStore {
    /// Posted whenever the list changes (progress saved, item removed, profile
    /// switched) so views like Home can refresh their Continue Watching row
    /// without relying on `onAppear` — which no longer re-fires now that Home
    /// stays mounted behind the Details/Player overlays.
    static let changedNotification = Notification.Name("nuvio.tv.continueWatching.changed")

    /// Base key. Used on its own for the legacy (pre-profile) shared list and
    /// suffixed with the active profile id for per-profile watch history.
    private static let baseKey = "nuvio.tv.continueWatching.items"
    private static let storageDirectoryName = "nuvio-continue-watching"
    private static let maxItems = 50
    private static let maxEpisodeResumePoints = 200

    /// Continue Watching intentionally keeps one visible row per show. Resume
    /// points cannot share that shape: each episode needs an independent key or
    /// the show's latest row leaks into a different episode.
    private struct EpisodeResumePoint: Codable {
        let metaId: String
        let imdbId: String?
        let tmdbId: Int?
        let season: Int
        let episode: Int
        let episodeId: String?
        let position: Double
        let duration: Double
        let updatedAt: Date
    }

    /// Last durable-storage result, suitable for the on-screen sync diagnostic.
    static private(set) var persistenceDiagnostic = "not attempted"

    /// Decoded rows for `cachedKey`, mirroring ``WatchProgressLedger``'s memo.
    ///
    /// `items()` is not an occasional call: it runs on every Home refresh, every
    /// resume lookup, every Top Shelf write, and once per page the Continue
    /// Watching row materialises. A synced list carries several megabytes of
    /// episode metadata, so decoding it per call put a multi-megabyte
    /// `JSONDecoder` run on the main actor at exactly the moment the user was
    /// scrolling into the next page. Every write path below refreshes or clears
    /// this, because a stale row is worse than a slow one.
    private static var cachedItems: [ContinueWatchingItem]?
    private static var cachedKey: String?
    /// The row the file of `cachedKey` holds, so that saving it again writes nothing.
    /// Its bytes cannot tell: `JSONEncoder` does not fix the order of the keys, so the same row
    /// mostly gives other bytes.
    private static var storedRow: [ContinueWatchingItem]?
    private static var writeGeneration: UInt64 = 0
    private static let cacheLock = NSLock()
    private static let topShelfSnapshotLock = NSLock()
    /// The saves' file writes, and the removals that must not be undone by one, in the order they were made.
    private static let diskWrites = DispatchQueue(label: "nuvio.continueWatching.writes", qos: .utility)
    /// Runs when a save is about to write its file; a test can hold the save there, or make it fail.
    static var beforeFileWriteForTesting: (() throws -> Void)?

    /// Waits for the writes made off the main thread.
    static func waitForPendingWrites() {
        diskWrites.sync {}
    }

    /// Since when the Top Shelf's feed lacks what the player's periodic saves recorded. Main thread only.
    private static var owesTopShelfFeedSince: TimeInterval?
    /// tvOS can end the app during a film, and nothing writes the feed then: a periodic save writes
    /// one that has waited this long.
    private static let topShelfFeedMaxDelay: TimeInterval = 300
    static var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private static func invalidateCache(ifStillAt generation: UInt64? = nil) {
        cacheLock.withLock {
            if let generation, generation != writeGeneration { return }
            cachedItems = nil
            cachedKey = nil
            storedRow = nil
            writeGeneration &+= 1
        }
    }

    private enum PersistenceError: LocalizedError {
        case verificationFailed

        var errorDescription: String? {
            switch self {
            case .verificationFailed:
                return "the saved progress could not be verified"
            }
        }
    }

    struct DebugSnapshot {
        let profileId: String
        let source: String
        let byteCount: Int
        let decodedCount: Int
        let keptCount: Int
        let decodeError: String?
    }

    /// Identifier of the profile whose watch history is currently active.
    /// Set at launch and whenever the user switches profiles so each profile
    /// keeps its own Continue Watching list (app settings stay shared device-wide).
    private(set) static var activeProfileId: String?

    /// Point the store at a profile. Call on launch and on every profile switch
    /// so reads/writes land in that profile's bucket.
    static func setActiveProfile(_ profileId: String?) {
        let changed = cacheLock.withLock { () -> Bool in
            guard activeProfileId != profileId else { return false }
            activeProfileId = profileId
            cachedItems = nil
            cachedKey = nil
            storedRow = nil
            writeGeneration &+= 1
            return true
        }
        guard changed else { return }
        // The raw ledger is profile-scoped too; it must move first so anything
        // reading progress during this switch sees the new profile's rows.
        WatchProgressLedger.setActiveProfile(profileId)
        WatchSessionLogStore.setActiveProfile(profileId)
        ContinueWatchingDismissStore.setActiveProfile(profileId)
        // Plex cards Home merged belong to the previous profile.
        PlexContinueWatchingMerge.reset()
        migrateLegacyHistoryIfNeeded()
        // Carry a pre-ledger install's history across, so upgrading users keep
        // their row and it becomes syncable.
        WatchProgressLedger.backfillIfEmpty(from: items())
        // Recover movie rows a rejected payload left marked as synced.
        WatchProgressLedger.repushMoviesOnceIfNeeded()
        // Rebuild Top Shelf on every profile load. Its App Group snapshot may
        // have been cleared by an update or signing change even when the local
        // Continue Watching file is still intact.
        writeTopShelfFeed()
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    private static var storageKey: String { storageKey(for: activeProfileId) }

    private static func storageKey(for profileId: String?) -> String {
        guard let id = profileId, !id.isEmpty else { return baseKey }
        return "\(baseKey).\(id)"
    }

    private static var episodeResumeStorageKey: String {
        episodeResumeStorageKey(for: activeProfileId)
    }

    private static func episodeResumeStorageKey(for profileId: String?) -> String {
        "\(storageKey(for: profileId)).episodeResumePoints.v1"
    }

    static func items() -> [ContinueWatchingItem] {
        let (key, profileId, generation, cached) = cacheLock.withLock { () -> (String, String?, UInt64, [ContinueWatchingItem]?) in
            let key = storageKey
            let items = cachedKey == key ? cachedItems : nil
            return (key, activeProfileId, writeGeneration, items)
        }
        if let cached {
            return cached
        }

        guard let data = data(for: key) else {
            cacheLock.withLock {
                guard activeProfileId == profileId, writeGeneration == generation else { return }
                cachedItems = []
                cachedKey = key
                storedRow = nil
            }
            return []
        }
        let decoded: [ContinueWatchingItem]
        do {
            decoded = try makeDecoder().decode([ContinueWatchingItem].self, from: data)
        } catch {
            // Keep the payload intact so debugSnapshot() can report the actual
            // corruption instead of turning it into an unexplained missing file.
            // Deliberately uncached: a sync pull may rewrite this file moments
            // later, and caching the empty result would hide the recovery.
            cacheLock.withLock {
                persistenceDiagnostic = "decode failed: \(diagnosticText(for: error))"
            }
            return []
        }

        let kept = decoded
            .filter { shouldKeep(position: $0.position, duration: $0.duration) }
            .sorted {
                if $0.recencySortDate == $1.recencySortDate { return $0.meta.id < $1.meta.id }
                return $0.recencySortDate > $1.recencySortDate
            }
        cacheLock.withLock {
            guard activeProfileId == profileId, writeGeneration == generation else { return }
            cachedItems = kept
            cachedKey = key
            storedRow = decoded
        }
        return kept
    }

    static func item(for meta: NuvioMeta) -> ContinueWatchingItem? {
        let all = items()
        if let exact = all.first(where: { $0.meta.id == meta.id }) {
            return exact
        }
        if let match = all.first(where: { WatchedStore.sameContent($0.meta, meta) }) {
            return match
        }
        let candidateIDs = Set(LastPlaybackStreamStore.candidateKeys(for: meta.id, meta: meta))
        return all.first { item in
            let itemCandidates = LastPlaybackStreamStore.candidateKeys(for: item.meta.id, meta: item.meta)
            return !candidateIDs.isDisjoint(with: itemCandidates)
        }
    }

    static func item(for metaId: String) -> ContinueWatchingItem? {
        let all = items()
        if let exact = all.first(where: { $0.meta.id == metaId }) {
            return exact
        }
        let candidateIDs = Set(LastPlaybackStreamStore.candidateKeys(for: metaId))
        return all.first { item in
            let itemCandidates = LastPlaybackStreamStore.candidateKeys(for: item.meta.id, meta: item.meta)
            return !candidateIDs.isDisjoint(with: itemCandidates)
        }
    }

    /// Accounts for every entry between the stored file and the rendered row.
    ///
    /// A count that drops between these stages is the whole question when a user
    /// reports "only N showed", and each stage discards for a different reason:
    /// the file is capped, `shouldKeep` drops finished playback, and Home hides
    /// unreleased titles when that preference is on.
    static func rowDiagnostic() -> String {
        guard let data = data(for: storageKey) else {
            return "stored file missing (rebuilds from ledger on next Home load)"
        }
        return rowDiagnostic(decoding: data, persistence: persistenceDiagnostic)
    }

    /// `rowDiagnostic()` with the decoding (every entry, with its title's episodes) away from
    /// the main thread: Settings showing it read it in its body, and it took 30-170 ms on each
    /// redraw as Settings opened. (The file is read where the rest of the store runs.)
    @MainActor
    static func rowDiagnosticInBackground() async -> String {
        guard let data = data(for: storageKey) else {
            return "stored file missing (rebuilds from ledger on next Home load)"
        }
        let persistence = persistenceDiagnostic
        return await Task.detached(priority: .utility) {
            ContinueWatchingStore.rowDiagnostic(decoding: data, persistence: persistence)
        }.value
    }

    private static func rowDiagnostic(decoding data: Data, persistence: String) -> String {
        let decoded: [ContinueWatchingItem]
        do {
            decoded = try makeDecoder().decode([ContinueWatchingItem].self, from: data)
        } catch {
            return "stored file unreadable: \(diagnosticText(for: error)); \(persistence)"
        }
        let kept = decoded.filter { shouldKeep(position: $0.position, duration: $0.duration) }
        let upNext = kept.filter(\.isUpNextEntry).count
        let unaired = kept.filter { $0.isUpNextEntry && !$0.hasAired }.count
        return "cap \(maxItems); stored \(decoded.count), passing filter \(kept.count), "
            + "of those up-next \(upNext) (unaired \(unaired)); \(persistence)"
    }

    /// Exact per-episode resume lookup. A series request never falls back to
    /// the show's latest Continue Watching row unless that row identifies the
    /// same season and episode.
    static func resumePosition(
        for meta: NuvioMeta,
        season: Int?,
        episode: Int?,
        episodeId: String? = nil
    ) -> Double? {
        guard meta.isSeries else {
            if let pos = item(for: meta)?.resumePosition ?? item(for: meta.id)?.resumePosition {
                return pos
            }
            if let record = WatchProgressLedger.candidateRecord(for: meta, season: season, episode: episode),
               record.position > 0, !WatchProgressLedger.isComplete(record) {
                return clampedResume(position: record.position, duration: record.duration)
            }
            return nil
        }
        guard let season, let episode else { return nil }
        let watchedAt = WatchedStore.items().first {
            WatchedStore.sameContent($0.meta, meta)
                && $0.season == season && $0.episode == episode
        }?.watchedAt

        if let point = episodeResumePoints().first(where: {
            resumePoint($0, matches: meta, season: season, episode: episode, episodeId: episodeId)
        }) {
            if let watchedAt, watchedAt >= point.updatedAt { return nil }
            return clampedResume(position: point.position, duration: point.duration)
        }

        // Migration path for progress written before the per-episode ledger.
        if let legacy = items().first(where: {
            guard (WatchedStore.sameContent($0.meta, meta) || $0.meta.id == meta.id), !$0.isUpNextEntry else { return false }
            if let storedSeason = $0.season, let storedEpisode = $0.episode {
                return storedSeason == season && storedEpisode == episode
            }
            return EpisodeTagResolver.episodeNumbers(in: $0.streamUrl).map {
                $0.season == season && $0.episode == episode
            } ?? false
        }) {
            if let watchedAt, watchedAt >= legacy.lastWatchedAt { return nil }
            saveEpisodeResumePoint(
                meta: meta,
                season: season,
                episode: episode,
                episodeId: episodeId,
                position: legacy.position,
                duration: legacy.duration,
                updatedAt: legacy.lastWatchedAt
            )
            return legacy.resumePosition
        }

        // Check durable WatchProgressLedger if no local item or resume point found
        if let record = WatchProgressLedger.candidateRecord(for: meta, season: season, episode: episode),
           record.position > 0, !WatchProgressLedger.isComplete(record) {
            if let watchedAt, watchedAt >= record.lastWatchedAt { return nil }
            return clampedResume(position: record.position, duration: record.duration)
        }

        return nil
    }

    /// Read-only storage diagnostics for the on-screen Home failure panel.
    /// It deliberately bypasses `items()` so a corrupt payload is reported
    /// instead of being silently removed before the user can photograph it.
    static func debugSnapshot() -> DebugSnapshot {
        let key = storageKey
        let source: String
        let rawData: Data?
        if let url = storageURL(for: key), let data = try? Data(contentsOf: url) {
            source = "Caches"
            rawData = data
        } else if let match = legacyStorageURLs(for: key).lazy
            .compactMap({ url in (try? Data(contentsOf: url)).map { (url, $0) } })
            .first {
            source = "legacy \(match.0.deletingLastPathComponent().lastPathComponent)"
            rawData = match.1
        } else if let data = UserDefaults.standard.data(forKey: key) {
            source = "UserDefaults (legacy)"
            rawData = data
        } else {
            // Not an error: evicted or not yet built. The ledger rebuilds it.
            source = "missing"
            rawData = nil
        }

        guard let rawData else {
            return DebugSnapshot(
                profileId: activeProfileId ?? "none",
                source: source,
                byteCount: 0,
                decodedCount: 0,
                keptCount: 0,
                decodeError: nil
            )
        }
        do {
            let decoded = try makeDecoder().decode([ContinueWatchingItem].self, from: rawData)
            return DebugSnapshot(
                profileId: activeProfileId ?? "none",
                source: source,
                byteCount: rawData.count,
                decodedCount: decoded.count,
                keptCount: decoded.filter { shouldKeep(position: $0.position, duration: $0.duration) }.count,
                decodeError: nil
            )
        } catch {
            return DebugSnapshot(
                profileId: activeProfileId ?? "none",
                source: source,
                byteCount: rawData.count,
                decodedCount: 0,
                keptCount: 0,
                decodeError: error.localizedDescription
            )
        }
    }

    static func save(
        meta: NuvioMeta,
        streamUrl: String,
        position: Double,
        duration: Double,
        season: Int? = nil,
        episode: Int? = nil,
        episodeId: String? = nil,
        allowUnknownDuration: Bool = false
    ) {
        // A temporarily unavailable MPV time-pos must not erase a valid resume
        // point. Only a coherent, started sample is allowed to replace/remove
        // existing progress.
        guard position.isFinite,
              duration.isFinite,
              position > 0,
              (duration >= 60 || (allowUnknownDuration && duration == 0)) else {
            print("[ContinueWatching][Store] save rejected: meta=\(meta.id), pos=\(position), dur=\(duration)")
            return
        }

        // If an item for this title already exists and has the same episode, stream,
        // and playback position within 1 second, the progress is unchanged.
        let existing = item(for: meta.id)
        if let existing,
           existing.season == (season ?? existing.season),
           existing.episode == (episode ?? existing.episode),
           abs(existing.position - position) < 1.0,
           existing.streamUrl == streamUrl {
            return
        }

        #if DEBUG
        print("[ContinueWatching][Store] save: meta=\(meta.id), S\(season.map(String.init) ?? "nil")E\(episode.map(String.init) ?? "nil"), pos=\(position)/\(duration)")
        #endif

        // Record the raw row before any display rule runs. A finished episode is
        // not "nothing to store" — it is precisely the seed that produces the
        // next episode's Next Up card, here and on every other device.
        WatchProgressLedger.upsert(
            WatchProgressRecord(
                progressKey: WatchProgressLedger.progressKey(
                    contentId: meta.id,
                    season: season,
                    episode: episode
                ),
                contentId: meta.id,
                contentType: meta.isSeries ? "series" : "movie",
                videoId: WatchProgressLedger.videoId(
                    contentId: meta.id,
                    season: season,
                    episode: episode
                ),
                season: season,
                episode: episode,
                position: position,
                duration: duration,
                lastWatchedAt: Date(),
                isPendingPush: true
            )
        )

        guard shouldKeep(position: position, duration: duration) else {
            #if DEBUG
            print("[ContinueWatching][Store] save: shouldKeep=false (pos=\(position)/dur=\(duration) >= \(WatchProgressLedger.completionFraction)) -> removing from store")
            #endif
            if let season, let episode {
                removeEpisodeResumePoint(meta: meta, season: season, episode: episode)
            }
            remove(metaId: meta.id, retainingLedger: true)
            return
        }

        if meta.isSeries, let season, let episode {
            saveEpisodeResumePoint(
                meta: meta,
                season: season,
                episode: episode,
                episodeId: episodeId,
                position: position,
                duration: duration,
                updatedAt: Date()
            )
        }

        // A save that doesn't know its episode (resume paths that only carry a
        // stream URL) must not erase the episode identity an earlier save recorded.
        let item = ContinueWatchingItem(
            meta: meta,
            streamUrl: streamUrl,
            position: position,
            duration: duration,
            lastWatchedAt: Date(),
            season: season ?? existing?.season,
            episode: episode ?? existing?.episode,
            released: existing?.released
        )
        let updated = ([item] + items().filter { $0.meta.id != meta.id }).prefix(maxItems)
        #if DEBUG
        print("[ContinueWatching][Store] save: persisting \(updated.count) items in store")
        #endif
        persist(Array(updated))
    }

    /// Records a genuine watch-through.
    ///
    /// The ledger row becomes a completed row rather than being deleted: that
    /// completed row is exactly what seeds the following episode's Next Up card,
    /// here and on every other device. Position-at-runtime is how the phone
    /// marks a finished row, and it is the only completion signal the sync
    /// payload can carry — there is no `is_completed` column on the wire.
    static func markPlaybackCompleted(
        meta: NuvioMeta,
        duration: Double,
        season: Int? = nil,
        episode: Int? = nil
    ) {
        guard duration.isFinite, duration > 0 else { return }
        #if DEBUG
        print("[ContinueWatching][Store] markPlaybackCompleted: meta=\(meta.id), S\(season.map(String.init) ?? "nil")E\(episode.map(String.init) ?? "nil"), dur=\(duration)")
        #endif
        ContinueWatchingDismissStore.clear(contentId: meta.id)
        WatchProgressLedger.upsert(
            WatchProgressRecord(
                progressKey: WatchProgressLedger.progressKey(
                    contentId: meta.id,
                    season: season,
                    episode: episode
                ),
                contentId: meta.id,
                contentType: meta.isSeries ? "series" : "movie",
                videoId: WatchProgressLedger.videoId(
                    contentId: meta.id,
                    season: season,
                    episode: episode
                ),
                season: season,
                episode: episode,
                position: duration,
                duration: duration,
                lastWatchedAt: Date(),
                isPendingPush: true
            )
        )
        if let season, let episode {
            removeEpisodeResumePoint(meta: meta, season: season, episode: episode)
        }
        remove(metaId: meta.id, retainingLedger: true)
    }

    /// Display-only "Next Up" suggestion. Deliberately absent from the ledger: a
    /// suggestion is not playback, and pushing one would create a phantom
    /// just-started row on every other device.
    static func saveUpNext(
        meta: NuvioMeta,
        duration: Double,
        season: Int,
        episode: Int,
        released: String? = nil,
        seedSeason: Int? = nil
    ) {
        #if DEBUG
        print("[ContinueWatching][Store] saveUpNext: meta=\(meta.id), S\(season)E\(episode), dur=\(duration)")
        #endif
        let item = ContinueWatchingItem(
            meta: meta,
            streamUrl: "",
            position: 1,
            duration: max(duration, 120),
            lastWatchedAt: Date(),
            season: season,
            episode: episode,
            released: released,
            isUpNext: true,
            upNextSeedSeason: seedSeason
        )
        let updated = ([item] + items().filter { $0.meta.id != meta.id }).prefix(maxItems)
        persist(Array(updated))
    }

    /// Continue Watching can be restored before account sync runs. Refresh only
    /// incomplete episode guides here so the Home hero does not stay stuck on a
    /// series synopsis when Cinemeta later supplies the episode overview/still.
    static func refreshMissingEpisodeDetails() async {
        let refreshStarted = TVHomeDebugTrace.now()
        let profileId = activeProfileId
        let current = items()
        let plan = current.filter(needsEpisodeGuideRefresh)
        guard !plan.isEmpty else { return }

        let repository = CinemetaCatalogRepository()

        // Resolve missing episode guides concurrently. A row with a big series
        // guide used to refresh one title at a time, so a handful of missing
        // overviews translated into just as many sequential network round-trips
        // before the row finished rebuilding.
        TVHomeDebugTrace.log(
            "cw.episodeRefresh.begin items=\(current.count) missing=\(plan.count)"
        )

        let latestByID: [String: NuvioMeta] = await withTaskGroup(
            of: (String, NuvioMeta?).self
        ) { group in
            var results: [String: NuvioMeta] = [:]
            var iterator = plan.makeIterator()
            var inFlight = 0

            func addNext() {
                guard let meta = iterator.next()?.meta else { return }
                inFlight += 1
                group.addTask {
                    guard let raw = try? await repository.refreshMetadata(
                        id: meta.id,
                        type: meta.type
                    ) else {
                        return (meta.id, nil)
                    }
                    return (meta.id, await TmdbDetailsService.localizedMetadata(for: raw))
                }
            }

            for _ in 0..<min(4, plan.count) { addNext() }
            while inFlight > 0 {
                guard let (id, latest) = await group.next() else { break }
                inFlight -= 1
                if let latest { results[id] = latest }
                addNext()
            }
            return results
        }

        guard !latestByID.isEmpty else { return }
        // The profile and the row can change during the requests, and `persist`
        // writes to the active profile: read the row again and only add details to
        // it. Profiles switch on the main actor, so none can slip in here.
        let stored = await MainActor.run {
            guard activeProfileId == profileId else { return false }
            return persist(items().map { item in
                guard let latest = latestByID[item.meta.id],
                      needsEpisodeGuideRefresh(item) else { return item }
                let numbers = item.episodeNumbers
                let latestEpisode = latest.videos?.first(where: {
                    $0.season == numbers?.season && $0.episode == numbers?.episode
                })
                return ContinueWatchingItem(
                    meta: latest,
                    streamUrl: item.streamUrl,
                    position: item.position,
                    duration: item.duration,
                    lastWatchedAt: item.lastWatchedAt,
                    season: item.season,
                    episode: item.episode,
                    released: latestEpisode?.released ?? item.released,
                    episodeTitleOverride: item.episodeTitleOverride,
                    episodeOverviewOverride: item.episodeOverviewOverride,
                    episodeThumbnailOverride: item.episodeThumbnailOverride,
                    isUpNext: item.isUpNext,
                    upNextSeedSeason: item.upNextSeedSeason
                )
            })
        }
        guard stored else { return }
        TVHomeDebugTrace.log(
            "cw.episodeRefresh.end refreshed=\(latestByID.count) "
                + "ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: refreshStarted))"
        )
    }

    private static func needsEpisodeGuideRefresh(_ item: ContinueWatchingItem) -> Bool {
        guard ContinueWatchingFeatureFlags.nextUpCardsEnabled,
              item.meta.isSeries,
              item.episodeNumbers != nil else { return false }
        return episodeText(item.episodeOverview).isEmpty
    }

    private static func episodeText(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Upgrades any existing Continue Watching row matching `resolvedMeta` with
    /// newly discovered artwork, IDs, or episode metadata while preserving
    /// playback identity and resume position.
    @discardableResult
    static func enrichArtwork(with resolvedMeta: NuvioMeta) -> Bool {
        let current = items()
        guard !current.isEmpty else { return false }

        var changed = false
        let updated: [ContinueWatchingItem] = current.map { item in
            guard item.meta.id == resolvedMeta.id || WatchedStore.sameContent(item.meta, resolvedMeta) else {
                return item
            }
            let candidate = item.enrichingMetadata(from: resolvedMeta)
            if candidate != item {
                changed = true
            }
            return candidate
        }

        guard changed else { return false }
        return persist(updated)
    }

    /// Removes a title from the rendered row.
    ///
    /// `retainingLedger` keeps the underlying synced rows — used when an episode
    /// simply finished, where the row still has to seed Next Up. A user-initiated
    /// removal clears both, so the title does not come back on the next rebuild.
    static func remove(metaId: String, retainingLedger: Bool = false) {
        print("[ContinueWatching][Store] remove: metaId=\(metaId), retainingLedger=\(retainingLedger)")
        if !retainingLedger {
            WatchProgressLedger.removeContent(id: metaId)
        }
        persist(items().filter { $0.meta.id != metaId })
    }

    /// Resolves the raw ledger row behind a watched mark the user made by hand.
    ///
    /// ``removeWatched(_:)`` clears the rendered row and the episode's resume
    /// point, but ``ContinueWatchingBuilder`` rebuilds the row from
    /// ``WatchProgressLedger`` — so a row still sitting there as in-progress
    /// puts the progress bar straight back on the next Home load or sync pull.
    /// Completing the row rather than deleting it keeps the Next Up seed a
    /// finished episode is meant to produce, exactly as
    /// ``markPlaybackCompleted(meta:duration:season:episode:)`` does.
    static func markLedgerWatched(meta: NuvioMeta, season: Int? = nil, episode: Int? = nil) {
        guard let record = WatchProgressLedger.record(
            contentId: meta.id,
            season: season,
            episode: episode
        ), !WatchProgressLedger.isComplete(record) else { return }

        print("[ContinueWatching][Store] markLedgerWatched: completing ledger row for \(meta.id) S\(season.map(String.init) ?? "nil")E\(episode.map(String.init) ?? "nil")")

        // A row whose runtime was never learned cannot express completion as
        // position-over-runtime, and there is no other completion flag on the
        // wire. Dropping it is the only way to stop it rebuilding as progress.
        guard record.duration > 0 else {
            print("[ContinueWatching][Store] markLedgerWatched: duration is 0, removing record key \(record.progressKey)")
            WatchProgressLedger.remove(keys: [record.progressKey])
            return
        }

        WatchProgressLedger.upsert(
            WatchProgressRecord(
                progressKey: record.progressKey,
                contentId: record.contentId,
                contentType: record.contentType,
                videoId: record.videoId,
                season: record.season,
                episode: record.episode,
                position: record.duration,
                duration: record.duration,
                lastWatchedAt: Date(),
                isPendingPush: true
            )
        )
    }

    /// Removes resume rows that are older than a durable watched mark. Episode
    /// marks only remove the matching episode; a later rewatch/progress update
    /// wins by timestamp and remains visible.
    static func removeWatched(_ watchedItems: [WatchedStoreItem]) {
        guard !watchedItems.isEmpty else { return }
        let newestWatchedByIdentity = WatchedStore.newestWatchedDatesByIdentity(watchedItems)
        removeEpisodeResumePoints(watchedItems: watchedItems)
        let current = items()
        let remaining = current.filter { progress in
            let season: Int?
            let episode: Int?
            if progress.meta.isSeries {
                guard let progressEpisode = progress.episodeNumbers else { return true }
                season = progressEpisode.season
                episode = progressEpisode.episode
            } else {
                season = nil
                episode = nil
            }
            let keys = WatchedStore.watchedIdentityKeys(
                metaId: progress.meta.id,
                imdbId: progress.meta.imdbId,
                tmdbId: progress.meta.tmdbId,
                contentType: progress.meta.canonicalType,
                season: season,
                episode: episode
            )
            let isSuperseded = keys.contains {
                newestWatchedByIdentity[$0].map { $0 >= progress.lastWatchedAt } ?? false
            }
            if isSuperseded {
                print("[ContinueWatching][Store] removeWatched: removing \(progress.meta.id) S\(season.map(String.init) ?? "nil")E\(episode.map(String.init) ?? "nil") - marked watched at date >= progress date (\(progress.lastWatchedAt))")
            }
            return !isSuperseded
        }
        guard remaining.count != current.count else { return }
        print("[ContinueWatching][Store] removeWatched: updated CW items from \(current.count) -> \(remaining.count)")
        persist(remaining)
    }

    /// Installs a freshly derived list. `ContinueWatchingBuilder` owns the
    /// derivation; this store only persists and publishes the result.
    static func replaceAll(_ newItems: [ContinueWatchingItem]) {
        let current = items()
        let ordered = Array(newItems.sorted {
            if $0.recencySortDate == $1.recencySortDate { return $0.meta.id < $1.meta.id }
            return $0.recencySortDate > $1.recencySortDate
        }.prefix(maxItems))
        guard ordered != current else { return }
        let newIds = Set(ordered.map(\.meta.id))
        let dropped = current.filter { !newIds.contains($0.meta.id) }
        if !dropped.isEmpty {
            print("[ContinueWatching][Store] replaceAll: dropping \(dropped.count) items previously in store: \(dropped.map { "\($0.meta.id) (pos=\($0.position)/\($0.duration), upNext=\($0.isUpNextEntry))" })")
        }
        print("[ContinueWatching][Store] replaceAll: replacing \(current.count) items with \(ordered.count) items: \(ordered.map { "\($0.meta.id) (pos=\($0.position)/\($0.duration), upNext=\($0.isUpNextEntry))" })")
        guard persist(ordered) else { return }

        // Keep per-episode resume points in step so opening an episode directly
        // still resumes where the account left it.
        for item in ordered where item.meta.isSeries && !item.isUpNextEntry {
            guard let season = item.season,
                  let episode = item.episode,
                  shouldKeep(position: item.position, duration: item.duration) else {
                continue
            }
            let episodeId = item.meta.videos?.first {
                $0.season == season && $0.episode == episode
            }?.id
            saveEpisodeResumePoint(
                meta: item.meta,
                season: season,
                episode: episode,
                episodeId: episodeId,
                position: item.position,
                duration: item.duration,
                updatedAt: item.lastWatchedAt
            )
        }
    }

    private static func shouldKeep(position: Double, duration: Double) -> Bool {
        // Any started playback counts (> 0), matching the phone app's rule —
        // a stricter threshold here hides items the phone still lists.
        guard position > 0 else { return false }
        // An unknown runtime is not evidence of completion. The phone stores
        // duration-less rows and keeps them resumable; treating them as
        // finished here is what made synced titles vanish from this device.
        guard duration > 0 else { return true }
        return (position / duration) < WatchProgressLedger.completionFraction
    }

    private static let episodeResumeDirectoryName = "EpisodeResumePoints"

    private static func episodeResumePoints() -> [EpisodeResumePoint] {
        guard let data = readEpisodeResumeData(forKey: episodeResumeStorageKey) else { return [] }
        guard let decoded = try? makeDecoder().decode([EpisodeResumePoint].self, from: data) else {
            LargePayloadStore.remove(key: episodeResumeStorageKey, directory: episodeResumeDirectoryName)
            return []
        }
        return decoded.sorted { $0.updatedAt > $1.updatedAt }
    }

    private static func readEpisodeResumeData(forKey key: String) -> Data? {
        if let data = LargePayloadStore.read(key: key, directory: episodeResumeDirectoryName) {
            return data
        }
        guard let legacy = UserDefaults.standard.data(forKey: key) else { return nil }
        if LargePayloadStore.write(legacy, key: key, directory: episodeResumeDirectoryName) {
            UserDefaults.standard.removeObject(forKey: key)
        }
        return legacy
    }

    private static func persistEpisodeResumePoints(_ points: [EpisodeResumePoint]) {
        guard let data = try? makeEncoder().encode(points) else { return }
        if LargePayloadStore.write(data, key: episodeResumeStorageKey, directory: episodeResumeDirectoryName) {
            // Only when a legacy copy is really there. Removing a key that does not exist still
            // posts `UserDefaults.didChangeNotification`, and this runs on every progress save:
            // each one woke every settings observer in the app for nothing.
            if UserDefaults.standard.object(forKey: episodeResumeStorageKey) != nil {
                UserDefaults.standard.removeObject(forKey: episodeResumeStorageKey)
            }
        }
    }

    private static func saveEpisodeResumePoint(
        meta: NuvioMeta,
        season: Int,
        episode: Int,
        episodeId: String?,
        position: Double,
        duration: Double,
        updatedAt: Date
    ) {
        guard position > 5 else { return }
        guard shouldKeep(position: position, duration: duration) else {
            removeEpisodeResumePoint(meta: meta, season: season, episode: episode)
            return
        }
        let current = episodeResumePoints()
        if let existing = current.first(where: {
            resumePoint($0, matches: meta, season: season, episode: episode, episodeId: episodeId)
        }), existing.updatedAt > updatedAt {
            return
        }
        let point = EpisodeResumePoint(
            metaId: meta.id,
            imdbId: meta.imdbId,
            tmdbId: meta.tmdbId,
            season: season,
            episode: episode,
            episodeId: episodeId,
            position: position,
            duration: duration,
            updatedAt: updatedAt
        )
        let updated = ([point] + current.filter {
            !resumePoint($0, matches: meta, season: season, episode: episode, episodeId: episodeId)
        }).prefix(maxEpisodeResumePoints)
        persistEpisodeResumePoints(Array(updated))
    }

    private static func removeEpisodeResumePoint(meta: NuvioMeta, season: Int, episode: Int) {
        let current = episodeResumePoints()
        let remaining = current.filter {
            !resumePoint($0, matches: meta, season: season, episode: episode, episodeId: nil)
        }
        guard remaining.count != current.count else { return }
        persistEpisodeResumePoints(remaining)
    }

    private static func removeEpisodeResumePoints(watchedItems: [WatchedStoreItem]) {
        let newestWatchedByIdentity = WatchedStore.newestWatchedDatesByIdentity(watchedItems)
        let current = episodeResumePoints()
        let remaining = current.filter { point in
            let keys = WatchedStore.watchedIdentityKeys(
                metaId: point.metaId,
                imdbId: point.imdbId,
                tmdbId: point.tmdbId,
                contentType: "series",
                season: point.season,
                episode: point.episode
            )
            return !keys.contains {
                newestWatchedByIdentity[$0].map { $0 >= point.updatedAt } ?? false
            }
        }
        guard remaining.count != current.count else { return }
        persistEpisodeResumePoints(remaining)
    }

    private static func resumePoint(
        _ point: EpisodeResumePoint,
        matches meta: NuvioMeta,
        season: Int,
        episode: Int,
        episodeId: String?
    ) -> Bool {
        guard point.season == season, point.episode == episode else { return false }
        let sameShow = point.metaId == meta.id
            || (point.imdbId != nil && point.imdbId == meta.imdbId)
            || (point.tmdbId != nil && point.tmdbId == meta.tmdbId)
        guard sameShow else { return false }
        if let episodeId, let storedEpisodeId = point.episodeId {
            return storedEpisodeId == episodeId
        }
        return true
    }

    private static func clampedResume(position: Double, duration: Double) -> Double? {
        guard position > 5, shouldKeep(position: position, duration: duration) else { return nil }
        // With no known runtime there is nothing to clamp against; resume where
        // the row says playback stopped.
        guard duration > 0 else { return position }
        return max(0, min(position, max(duration - 5, 0)))
    }

    @discardableResult
    private static func persist(_ items: [ContinueWatchingItem]) -> Bool {
        TVHomeDebugTrace.measure("cw.persist items=\(items.count)") {
            let persistStarted = TVHomeDebugTrace.now()
            // The Top Shelf is not on screen while the player saves its position: see `ProgressAnnouncements`.
            let holdsTopShelfFeed = ProgressAnnouncements.areHeld
                && owesTopShelfFeedSince.map { uptime() - $0 < topShelfFeedMaxDelay } ?? true
            let storedItems = Array(items.prefix(maxItems))
            let key = storageKey
            let kept = storedItems
                .filter { shouldKeep(position: $0.position, duration: $0.duration) }
                .sorted {
                    if $0.recencySortDate == $1.recencySortDate { return $0.meta.id < $1.meta.id }
                    return $0.recencySortDate > $1.recencySortDate
                }

            let (previousItems, generation) = cacheLock.withLock { () -> ([ContinueWatchingItem]?, UInt64) in
                let prev = cachedItems
                cachedItems = kept
                cachedKey = key
                writeGeneration &+= 1
                return (prev, writeGeneration)
            }

            diskWrites.async {
                // tvOS may have emptied Caches while the app was suspended.
                let isFileGone = storageURL(for: key).map { !FileManager.default.fileExists(atPath: $0.path) } ?? false
                let shouldProceed = cacheLock.withLock { () -> Bool in
                    guard writeGeneration == generation, cachedKey == key, isFileGone || storedRow != storedItems else { return false }
                    // The file is about to change, so a save made meanwhile must not skip its own write.
                    storedRow = nil
                    return true
                }
                guard shouldProceed else { return }

                guard let data = try? makeEncoder().encode(storedItems) else {
                    persistenceDiagnostic = "encode failed"
                    return
                }

                guard let url = storageURL(for: key) else {
                    persistenceDiagnostic = "save failed: Caches unavailable"
                    return
                }

                do {
                    try beforeFileWriteForTesting?()
                    try writeAndVerify(data, to: url)

                    let isStillCurrent = cacheLock.withLock { () -> Bool in
                        guard writeGeneration == generation, cachedKey == key else { return false }
                        storedRow = storedItems
                        persistenceDiagnostic = "Caches: \(storedItems.count) item(s), \(data.count) bytes"
                        return true
                    }
                    guard isStillCurrent else { return }

                    for legacyURL in legacyStorageURLs(for: key) {
                        try? FileManager.default.removeItem(at: legacyURL)
                    }
                    let defaults = UserDefaults.standard
                    if defaults.object(forKey: key) != nil {
                        defaults.removeObject(forKey: key)
                    }
                    let markerKey = fallbackMarkerKey(for: key)
                    if defaults.object(forKey: markerKey) != nil {
                        defaults.removeObject(forKey: markerKey)
                    }

                    if !holdsTopShelfFeed { writeTopShelfFeed() }
                } catch {
                    // A newer save writes next: it must not be cancelled.
                    invalidateCache(ifStillAt: generation)
                    persistenceDiagnostic = "save failed: \(diagnosticText(for: error))"
                }
            }

            let isUnchanged: Bool
            if let previousItems {
                isUnchanged = previousItems.count == kept.count && zip(previousItems, kept).allSatisfy { old, new in
                    old.meta.id == new.meta.id &&
                    old.season == new.season &&
                    old.episode == new.episode &&
                    abs(old.position - new.position) < 1.0 &&
                    old.isUpNext == new.isUpNext
                }
            } else {
                isUnchanged = false
            }

            if holdsTopShelfFeed {
                owesTopShelfFeedSince = owesTopShelfFeedSince ?? uptime()
            } else if !isUnchanged, Thread.isMainThread {
                // This save writes the feed itself.
                owesTopShelfFeedSince = nil
            }

            if !isUnchanged, !ProgressAnnouncements.holds(changedNotification) {
                TVHomeDebugTrace.log("cw.persist posting changedNotification elapsed=\(TVHomeDebugTrace.elapsedMilliseconds(since: persistStarted))ms")
                NotificationCenter.default.post(name: changedNotification, object: nil)
            }
            return true
        }
    }

    /// Mirrors Nuvio Sync's local Continue Watching list into the App Group.
    /// Remote-provider snapshots are written by Home after their fetch completes.
    static func writeTopShelfFeed() {
        guard TopShelfFeedStore.isAvailable else { return }
        topShelfSnapshotLock.lock()
        defer { topShelfSnapshotLock.unlock() }
        guard TraktSettingsStore.watchProgressSource == .nuvioSync else { return }
        writeTopShelfFeedLocked(from: items())
    }

    /// Writes the feed the periodic saves left behind, unless a later save did.
    static func writeOwedTopShelfFeed() {
        guard owesTopShelfFeedSince != nil else { return }
        owesTopShelfFeedSince = nil
        writeTopShelfFeed()
    }

    /// Mirrors the visible provider snapshot after Home finishes fetching it.
    static func writeTopShelfFeed(from selectedItems: [ContinueWatchingItem]) {
        guard TopShelfFeedStore.isAvailable else { return }
        topShelfSnapshotLock.lock()
        defer { topShelfSnapshotLock.unlock() }
        writeTopShelfFeedLocked(from: selectedItems)
    }

    private static func writeTopShelfFeedLocked(from selectedItems: [ContinueWatchingItem]) {
        // Plex's titles in progress join the shelf as they join Home's row,
        // and take the place Home's sort gives them.
        var selectedItems = selectedItems
        let withPlex = PlexContinueWatchingMerge.mergedWithLatest(into: selectedItems)
        if !withPlex.elementsEqual(selectedItems, by: { $0.isContentEqual(to: $1) }) {
            let preference = ProfileSettings.current.string(forKey: SettingsKey.continueWatchingSort) ?? "Default"
            selectedItems = ContinueWatchingSortPolicy.sorted(withPlex, preference: preference)
        }
        let dismissals = ContinueWatchingDismissStore.keys()
        selectedItems = selectedItems.filter { !ContinueWatchingDismissStore.isDismissed($0, keys: dismissals) }
        // Each entry keeps its place on Home's row, so the shelf can show both
        // sections as one row in that order.
        let allItems = Array(selectedItems.enumerated())
        let inProgress = allItems.filter { !$0.element.isUpNextEntry }.prefix(10)
        // Unaired suggestions can't be played yet, so they stay off the shelf.
        let upNextCandidates = allItems
            .filter { $0.element.isUpNextEntry && ($0.element.hasAired || $0.element.isAiringToday) }
        let configuration = TopShelfConfigurationStore.load()
        let upNext = configuration.shufflesUpNext
            ? Array(upNextCandidates.shuffled().prefix(20))
            : Array(upNextCandidates.prefix(10))
        // Register these snapshots before any detached work can reorder them.
        // Mapping at most twenty cards is cheap; disk/network/artwork stay async.
        TopShelfFeedStore.write(inProgress.map { topShelfEntry(for: $0.element, homeOrder: $0.offset) },
                                section: .continueWatching,
                                title: L10n.string("home_continue_watching", fallback: "Continue Watching"))
        TopShelfFeedStore.write(upNext.map { topShelfEntry(for: $0.element, homeOrder: $0.offset) },
                                section: .upNext,
                                title: L10n.string("cw_badge_next_up", fallback: "Up Next").capitalized)
    }

    private static func topShelfEntry(for item: ContinueWatchingItem, homeOrder: Int) -> TopShelfEntry {
        let fraction = item.duration > 0 ? min(max(item.position / item.duration, 0), 1) : nil
        var subtitleParts: [String] = []
        if let season = item.season, let episode = item.episode {
            subtitleParts.append(AniListMetaBuilder.episodeCode(id: item.meta.id, season: season, episode: episode, separator: " · "))
        } else if let year = item.meta.year {
            subtitleParts.append(String(year))
        }
        if let remaining = remainingTimeText(
            seconds: max(0, item.duration - item.position)
        ) {
            subtitleParts.append("\(remaining) left")
        }
        return TopShelfEntry(
            meta: item.meta,
            subtitle: subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: "  ·  "),
            progress: item.isUpNextEntry ? nil : fraction,
            action: .resume,
            screen: .continueWatching,
            homeOrder: homeOrder
        )
    }

    private static func remainingTimeText(seconds: Double) -> String? {
        guard seconds >= 60 else { return nil }
        let totalMinutes = Int((seconds / 60).rounded())
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    /// Deletes one profile's resume state, leaving every other profile alone.
    /// Use this rather than ``eraseAllProfiles()`` for anything that is only
    /// cleaning up after itself — see ``WatchedStore/eraseProfile(_:)``.
    static func eraseProfile(_ profileId: String) {
        invalidateCache()
        WatchProgressLedger.eraseProfile(profileId)
        ContinueWatchingDismissStore.eraseProfile(profileId)
        CollectionPlaybackOriginStore.eraseProfile(profileId)
        LargePayloadStore.remove(key: episodeResumeStorageKey(for: profileId), directory: episodeResumeDirectoryName)
        for key in [storageKey(for: profileId), episodeResumeStorageKey(for: profileId)] {
            UserDefaults.standard.removeObject(forKey: key)
            if let url = storageURL(for: key) {
                diskWrites.sync { try? FileManager.default.removeItem(at: url) }
            }
        }
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    /// Deletes every profile's watch history (and the legacy shared list).
    /// Called on sign-out so the next user starts with no resume state.
    static func eraseAllProfiles() {
        invalidateCache()
        WatchProgressLedger.eraseAllProfiles()
        ContinueWatchingDismissStore.eraseAllProfiles()
        CollectionPlaybackOriginStore.eraseAllProfiles()
        LargePayloadStore.removeDirectory(episodeResumeDirectoryName)
        let defaults = UserDefaults.standard
        defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(baseKey) }
            .forEach { defaults.removeObject(forKey: $0) }
        if let directory = storageDirectoryURL {
            diskWrites.sync { try? FileManager.default.removeItem(at: directory) }
        }
        for legacyDirectory in legacyStorageDirectoryURLs {
            try? FileManager.default.removeItem(at: legacyDirectory)
        }
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    /// One-time copy of the old shared list into the active profile's bucket so
    /// existing users keep their Continue Watching when profiles arrive. Only the
    /// first profile that becomes active inherits it; afterwards the legacy key
    /// is cleared so other profiles start clean.
    private static func migrateLegacyHistoryIfNeeded() {
        guard let id = activeProfileId, !id.isEmpty else { return }
        let profileKey = "\(baseKey).\(id)"
        // Nothing to migrate, or this profile already has its own history.
        guard data(for: profileKey) == nil,
              let legacyData = data(for: baseKey),
              let profileURL = storageURL(for: profileKey) else { return }
        do {
            try writeAndVerify(legacyData, to: profileURL)
            // The active profile's file now holds the legacy list.
            invalidateCache()
            removeStorage(for: baseKey)
            persistenceDiagnostic = "migrated shared progress to profile \(id)"
        } catch {
            // The shared copy remains the source of truth until this succeeds.
            persistenceDiagnostic = "profile migration failed: \(diagnosticText(for: error))"
        }
    }

    /// Caches is the only directory a tvOS app can actually write to on real
    /// hardware. Application Support and Documents both raise "you don't have
    /// permission" on device while succeeding in the Simulator, which is how the
    /// old primary path shipped: every physical Apple TV was silently running on
    /// what the code called its fallback.
    ///
    /// Caches being evictable is acceptable here because this file is a derived
    /// view. [[WatchProgressLedger]] holds the durable history in UserDefaults,
    /// and `ContinueWatchingBuilder` rebuilds this from it on the next Home load.
    private static var storageDirectoryURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Nuvio", isDirectory: true)
            .appendingPathComponent(storageDirectoryName, isDirectory: true)
    }

    /// Read-only migration sources, newest scheme first. Older builds aimed at
    /// Application Support (which worked only in the Simulator) and, before that,
    /// Documents. Anything found here is copied into Caches and removed.
    private static var legacyStorageDirectoryURLs: [URL] {
        let manager = FileManager.default
        var urls: [URL] = []
        if let applicationSupport = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            urls.append(
                applicationSupport
                    .appendingPathComponent("Nuvio", isDirectory: true)
                    .appendingPathComponent(storageDirectoryName, isDirectory: true)
            )
        }
        if let documents = manager.urls(for: .documentDirectory, in: .userDomainMask).first {
            urls.append(documents.appendingPathComponent(storageDirectoryName, isDirectory: true))
        }
        return urls
    }

    private static func storageURL(for key: String) -> URL? {
        storageDirectoryURL?.appendingPathComponent(fileName(for: key))
    }

    private static func legacyStorageURLs(for key: String) -> [URL] {
        legacyStorageDirectoryURLs.map { $0.appendingPathComponent(fileName(for: key)) }
    }

    private static func fileName(for key: String) -> String {
        let encoded = Data(key.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return "\(encoded).json"
    }

    private static func data(for key: String) -> Data? {
        if let url = storageURL(for: key),
           let data = try? Data(contentsOf: url) {
            if data.isEmpty {
                try? FileManager.default.removeItem(at: url)
            } else {
                return data
            }
        }

        // Nothing in Caches: either this is the first read after an upgrade, or
        // tvOS evicted the file. Recover whatever an older build left behind and
        // move it into Caches. A miss here is not an error — the ledger can
        // rebuild the whole view.
        for legacyURL in legacyStorageURLs(for: key) {
            guard let data = try? Data(contentsOf: legacyURL) else { continue }
            if let url = storageURL(for: key) {
                do {
                    try writeAndVerify(data, to: url)
                    try? FileManager.default.removeItem(at: legacyURL)
                    persistenceDiagnostic = "migrated progress from \(legacyURL.deletingLastPathComponent().lastPathComponent)"
                } catch {
                    persistenceDiagnostic = "migration failed: \(diagnosticText(for: error))"
                }
            }
            return data
        }

        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: key) else { return nil }
        if let url = storageURL(for: key) {
            do {
                try writeAndVerify(data, to: url)
                defaults.removeObject(forKey: key)
                defaults.removeObject(forKey: fallbackMarkerKey(for: key))
                persistenceDiagnostic = "migrated UserDefaults progress"
            } catch {
                // Preserve the legacy value until the destination is verified.
                persistenceDiagnostic = "UserDefaults migration failed: \(diagnosticText(for: error))"
            }
        }
        return data
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "Infinity",
            negativeInfinity: "-Infinity",
            nan: "NaN"
        )
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Infinity",
            negativeInfinity: "-Infinity",
            nan: "NaN"
        )
        return decoder
    }

    private static func writeAndVerify(_ data: Data, to url: URL) throws {
        try write(data, to: url)
        guard let saved = try? Data(contentsOf: url), saved == data else {
            throw PersistenceError.verificationFailed
        }
    }

    private static func fallbackMarkerKey(for key: String) -> String {
        "\(key).userDefaultsFallback"
    }

    private static func diagnosticText(for error: Error) -> String {
        let singleLine = error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
        return String(singleLine.prefix(160))
    }

    private static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: [.atomic])
    }

    /// Drops the derived file the way tvOS does when it reclaims Caches, leaving
    /// the ledger untouched. Exists so the recovery path is actually covered.
    ///
    /// The cache is invalidated before the file is removed. The removal waits for
    /// a save still writing in the background, and one that has not started then
    /// sees a stale generation and writes nothing.
    static func simulateStorageEvictionForTesting() {
        invalidateCache()
        removeStorage(for: storageKey)
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    private static func removeStorage(for key: String) {
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: fallbackMarkerKey(for: key))
        if let url = storageURL(for: key) {
            diskWrites.sync { try? FileManager.default.removeItem(at: url) }
        }
        for legacyURL in legacyStorageURLs(for: key) {
            try? FileManager.default.removeItem(at: legacyURL)
        }
    }
}

/// Cards the user removed from Continue Watching by hand.
///
/// Local progress is deleted outright when a card is removed, but a Trakt- or
/// Simkl-backed row is rebuilt from the provider on every refresh, and a synced
/// Nuvio row can be restored by a pull that races the delete. A removal only
/// stays removed if this device also remembers it.
///
/// The key carries the episode the card was showing, so the removal is scoped
/// to exactly what the user dismissed: finishing a later episode produces a
/// different key, and any fresh progress for the title clears its keys outright
/// (see `ContinueWatchingStore.save`), so a show they return to always comes
/// back on its own.
enum ContinueWatchingDismissStore {
    static let changedNotification = Notification.Name("nuvio.tv.continueWatching.dismissed")

    private static let baseKey = "nuvio.tv.continueWatching.dismissedKeys"
    private static let pendingDismissedKeysBaseKey = "nuvio.tv.continueWatching.pendingDismissedKeys"
    private static let resumedContentIDsBaseKey = "nuvio.tv.continueWatching.resumedContentIDs"
    private static let separator = "|"
    private static let legacySeparator = "\u{1f}"

    private static let cacheLock = NSRecursiveLock()
    private static var cache: [String: Set<String>] = [:]
    private static var pendingDismissedKeysCache: [String: Set<String>] = [:]
    private static var resumedContentIDsCache: [String: Set<String>] = [:]
    private static var _activeProfileId: String?

    static var activeProfileId: String? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return _activeProfileId
    }

    /// Driven by `ContinueWatchingStore.setActiveProfile` so removals follow the
    /// same profile scope as the row they hide.
    static func setActiveProfile(_ profileId: String?) {
        cacheLock.lock()
        _activeProfileId = profileId
        cacheLock.unlock()
    }

    private static func storageKey(for profileId: String?) -> String {
        guard let id = profileId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return baseKey }
        return "\(baseKey).\(id)"
    }

    private static func resumedContentIDsStorageKey(for profileId: String?) -> String {
        guard let id = profileId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return resumedContentIDsBaseKey
        }
        return "\(resumedContentIDsBaseKey).\(id)"
    }

    private static func pendingDismissedKeysStorageKey(for profileId: String?) -> String {
        guard let id = profileId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return pendingDismissedKeysBaseKey
        }
        return "\(pendingDismissedKeysBaseKey).\(id)"
    }

    private static func dismissalKeysLocked(for key: String) -> Set<String> {
        if let cached = cache[key] { return cached }
        let loaded = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        cache[key] = loaded
        return loaded
    }

    private static func resumedContentIDsLocked(for key: String) -> Set<String> {
        if let cached = resumedContentIDsCache[key] { return cached }
        let loaded = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let normalized = Set(loaded)
        resumedContentIDsCache[key] = normalized
        return normalized
    }

    private static func pendingDismissedKeysLocked(for key: String) -> Set<String> {
        if let cached = pendingDismissedKeysCache[key] { return cached }
        let loaded = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        pendingDismissedKeysCache[key] = loaded
        return loaded
    }

    private static func setDismissalKeysLocked(_ keys: Set<String>, for key: String) {
        cache[key] = keys
        if keys.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(Array(keys), forKey: key)
        }
    }

    private static func setResumedContentIDsLocked(_ ids: Set<String>, for key: String) {
        resumedContentIDsCache[key] = ids
        if ids.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(Array(ids), forKey: key)
        }
    }

    private static func setPendingDismissedKeysLocked(_ keys: Set<String>, for key: String) {
        pendingDismissedKeysCache[key] = keys
        if keys.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(Array(keys), forKey: key)
        }
    }

    private static func contentID(fromDismissalKey key: String) -> String {
        if let delimiter = key.firstIndex(of: Character(separator)) {
            return String(key[..<delimiter]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let delimiter = key.firstIndex(of: Character(legacySeparator)) {
            return String(key[..<delimiter]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isContentWideDismissal(_ key: String, for contentId: String) -> Bool {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizedKey == contentId
            || normalizedKey == "\(contentId)\(separator)-1\(separator)-1"
            || normalizedKey == "\(contentId)\(legacySeparator)-1\(legacySeparator)-1"
    }

    /// Scoped counterpart to ``eraseAllProfiles()`` — see
    /// ``WatchedStore/eraseProfile(_:)``.
    static func eraseProfile(_ profileId: String) {
        let key = storageKey(for: profileId)
        let pendingKey = pendingDismissedKeysStorageKey(for: profileId)
        let resumedKey = resumedContentIDsStorageKey(for: profileId)
        cacheLock.lock()
        cache.removeValue(forKey: key)
        pendingDismissedKeysCache.removeValue(forKey: pendingKey)
        resumedContentIDsCache.removeValue(forKey: resumedKey)
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: pendingKey)
        UserDefaults.standard.removeObject(forKey: resumedKey)
        let shouldNotify = _activeProfileId == profileId
        cacheLock.unlock()
        if shouldNotify { postChangedNotification() }
    }

    static func key(for item: ContinueWatchingItem) -> String {
        let numbers = item.episodeNumbers
        return key(contentId: item.meta.id, season: numbers?.season, episode: numbers?.episode)
    }

    static func key(contentId: String, season: Int?, episode: Int?) -> String {
        let id = contentId.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(id)\(separator)\(season ?? -1)\(separator)\(episode ?? -1)"
    }

    private static func legacyKey(contentId: String, season: Int?, episode: Int?) -> String {
        let id = contentId.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(id)\(legacySeparator)\(season ?? -1)\(legacySeparator)\(episode ?? -1)"
    }

    static func keys() -> Set<String> {
        cacheLock.lock()
        let key = storageKey(for: _activeProfileId)
        let result = dismissalKeysLocked(for: key)
        cacheLock.unlock()
        return result
    }

    static func keys(profileId: String?) -> Set<String> {
        cacheLock.lock()
        let targetKey = storageKey(for: profileId)
        let loaded = dismissalKeysLocked(for: targetKey)
        cacheLock.unlock()
        return loaded
    }

    /// Keys safe to send to another device. A stale settings pull can race a
    /// locally resumed title, so exports apply the persisted resume markers too.
    static func keysForExport(profileId: String?) -> Set<String> {
        cacheLock.lock()
        let targetKey = storageKey(for: profileId)
        let markerKey = resumedContentIDsStorageKey(for: profileId)
        let keys = dismissalKeysLocked(for: targetKey)
        let resumedIDs = resumedContentIDsLocked(for: markerKey)
        let filtered = Set(keys.filter { !resumedIDs.contains(contentID(fromDismissalKey: $0)) })
        cacheLock.unlock()
        return filtered
    }

    /// Whether a title resumed here waits to leave the account's list. A pull forgets those not on it.
    static func hasResumedTitles(profileId: String?) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return !resumedContentIDsLocked(for: resumedContentIDsStorageKey(for: profileId)).isEmpty
    }

    static func isDismissed(_ item: ContinueWatchingItem) -> Bool {
        isDismissed(item, keys: keys())
    }

    static func isDismissed(_ item: ContinueWatchingItem, keys current: Set<String>) -> Bool {
        let numbers = item.episodeNumbers
        let id = item.meta.id.trimmingCharacters(in: .whitespacesAndNewlines)
        return isDismissed(contentID: id, season: numbers?.season, episode: numbers?.episode, keys: current)
    }

    static func isDismissed(contentID id: String, season: Int?, episode: Int?, keys current: Set<String>) -> Bool {
        guard !current.isEmpty else { return false }
        let exact = key(contentId: id, season: season, episode: episode)
        let wildcard = "\(id)\(separator)-1\(separator)-1"
        let legacyExact = legacyKey(contentId: id, season: season, episode: episode)
        let legacyWildcard = "\(id)\(legacySeparator)-1\(legacySeparator)-1"
        return current.contains(id)
            || current.contains(exact)
            || current.contains(wildcard)
            || current.contains(legacyExact)
            || current.contains(legacyWildcard)
    }

    static func dismiss(_ item: ContinueWatchingItem) {
        let id = item.meta.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        let numbers = item.episodeNumbers
        let specificKey = key(contentId: id, season: numbers?.season, episode: numbers?.episode)
        cacheLock.lock()
        let profileId = _activeProfileId
        let targetKey = storageKey(for: profileId)
        let pendingKey = pendingDismissedKeysStorageKey(for: profileId)
        let markerKey = resumedContentIDsStorageKey(for: profileId)
        var resumedIDs = resumedContentIDsLocked(for: markerKey)
        if resumedIDs.remove(id) != nil {
            setResumedContentIDsLocked(resumedIDs, for: markerKey)
        }
        var current = dismissalKeysLocked(for: targetKey)
        current.insert(specificKey)
        if numbers == nil {
            current.insert("\(id)\(separator)-1\(separator)-1")
        }
        var pendingKeys = pendingDismissedKeysLocked(for: pendingKey)
        pendingKeys.insert(specificKey)
        if numbers == nil {
            pendingKeys.insert("\(id)\(separator)-1\(separator)-1")
        }
        setDismissalKeysLocked(current, for: targetKey)
        setPendingDismissedKeysLocked(pendingKeys, for: pendingKey)
        cacheLock.unlock()
        print("[ContinueWatchingDismissStore] dismiss: item \(item.meta.id), inserted \(specificKey), total keys=\(current.count)")
        postChangedNotification()
    }

    static func dismiss(contentId: String) {
        let id = contentId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        let wildcard = "\(id)\(separator)-1\(separator)-1"
        cacheLock.lock()
        let profileId = _activeProfileId
        let targetKey = storageKey(for: profileId)
        let pendingKey = pendingDismissedKeysStorageKey(for: profileId)
        let markerKey = resumedContentIDsStorageKey(for: profileId)
        var resumedIDs = resumedContentIDsLocked(for: markerKey)
        if resumedIDs.remove(id) != nil {
            setResumedContentIDsLocked(resumedIDs, for: markerKey)
        }
        var current = dismissalKeysLocked(for: targetKey)
        current.insert(wildcard)
        var pendingKeys = pendingDismissedKeysLocked(for: pendingKey)
        pendingKeys.insert(wildcard)
        setDismissalKeysLocked(current, for: targetKey)
        setPendingDismissedKeysLocked(pendingKeys, for: pendingKey)
        cacheLock.unlock()
        print("[ContinueWatchingDismissStore] dismiss: contentId \(contentId), inserted \(wildcard), total keys=\(current.count)")
        postChangedNotification()
    }

    /// Retires every removal recorded for a title.
    static func clear(contentId: String) {
        let id = contentId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        cacheLock.lock()
        let profileId = _activeProfileId
        let targetKey = storageKey(for: profileId)
        let pendingKey = pendingDismissedKeysStorageKey(for: profileId)
        let markerKey = resumedContentIDsStorageKey(for: profileId)
        let current = dismissalKeysLocked(for: targetKey)
        let remaining = Set(current.filter { contentID(fromDismissalKey: $0) != id })
        let currentPending = pendingDismissedKeysLocked(for: pendingKey)
        let remainingPending = Set(currentPending.filter { contentID(fromDismissalKey: $0) != id })
        var resumedIDs = resumedContentIDsLocked(for: markerKey)
        let markerInserted = resumedIDs.insert(id).inserted
        if remaining != current {
            setDismissalKeysLocked(remaining, for: targetKey)
        }
        if remainingPending != currentPending {
            setPendingDismissedKeysLocked(remainingPending, for: pendingKey)
        }
        if markerInserted {
            setResumedContentIDsLocked(resumedIDs, for: markerKey)
        }
        cacheLock.unlock()
        let dismissalsChanged = remaining != current || remainingPending != currentPending
        guard dismissalsChanged else { return }
        print("[ContinueWatchingDismissStore] clear: cleared dismissals for \(contentId) (from \(current.count) -> \(remaining.count) keys)")
        postChangedNotification()
    }

    static func replaceKeys(_ keys: Set<String>, profileId: String?) {
        cacheLock.lock()
        let targetKey = storageKey(for: profileId)
        let pendingKey = pendingDismissedKeysStorageKey(for: profileId)
        let markerKey = resumedContentIDsStorageKey(for: profileId)
        let resumedIDs = resumedContentIDsLocked(for: markerKey)
        let filtered = Set(keys.filter { !resumedIDs.contains(contentID(fromDismissalKey: $0)) })
        setDismissalKeysLocked(filtered, for: targetKey)
        setPendingDismissedKeysLocked([], for: pendingKey)
        let shouldNotify = profileId == _activeProfileId
        cacheLock.unlock()
        print("[ContinueWatchingDismissStore] replaceKeys: replacing keys with \(filtered.count) items for profile=\(profileId ?? "nil")")
        if shouldNotify { postChangedNotification() }
    }

    static func reconcileRemoteKeys(_ remoteKeys: Set<String>, profileId: String?) {
        cacheLock.lock()
        let targetKey = storageKey(for: profileId)
        let pendingKey = pendingDismissedKeysStorageKey(for: profileId)
        let markerKey = resumedContentIDsStorageKey(for: profileId)
        let currentKeys = dismissalKeysLocked(for: targetKey)
        let currentPending = pendingDismissedKeysLocked(for: pendingKey)
        let currentResumedIDs = resumedContentIDsLocked(for: markerKey)

        let remoteContentIDs = Set(remoteKeys.map(contentID(fromDismissalKey:)))
        let remoteContentWideIDs = Set(remoteKeys.compactMap { key -> String? in
            let id = contentID(fromDismissalKey: key)
            return isContentWideDismissal(key, for: id) ? id : nil
        })
        let remainingResumedIDs = Set(currentResumedIDs.filter { remoteContentIDs.contains($0) })
        var reconciledKeys = Set(remoteKeys.filter {
            !remainingResumedIDs.contains(contentID(fromDismissalKey: $0))
        })
        var remainingPending = currentPending
        for key in currentPending {
            let contentId = contentID(fromDismissalKey: key)
            if remoteKeys.contains(key)
                || remoteContentWideIDs.contains(contentId)
                || remainingResumedIDs.contains(contentId) {
                remainingPending.remove(key)
            } else {
                reconciledKeys.insert(key)
            }
        }

        if reconciledKeys != currentKeys {
            setDismissalKeysLocked(reconciledKeys, for: targetKey)
        }
        if remainingPending != currentPending {
            setPendingDismissedKeysLocked(remainingPending, for: pendingKey)
        }
        if remainingResumedIDs != currentResumedIDs {
            setResumedContentIDsLocked(remainingResumedIDs, for: markerKey)
        }
        let shouldNotify = reconciledKeys != currentKeys && profileId == _activeProfileId
        cacheLock.unlock()
        if shouldNotify { postChangedNotification() }
    }

    static func acknowledgePushedKeys(_ sentKeys: Set<String>, profileId: String?) {
        cacheLock.lock()
        let pendingKey = pendingDismissedKeysStorageKey(for: profileId)
        let markerKey = resumedContentIDsStorageKey(for: profileId)
        let currentPending = pendingDismissedKeysLocked(for: pendingKey)
        let currentResumedIDs = resumedContentIDsLocked(for: markerKey)

        let sentContentIDs = Set(sentKeys.map(contentID(fromDismissalKey:)))
        let sentContentWideIDs = Set(sentKeys.compactMap { key -> String? in
            let id = contentID(fromDismissalKey: key)
            return isContentWideDismissal(key, for: id) ? id : nil
        })
        let remainingPending = Set(currentPending.filter { key in
            let id = contentID(fromDismissalKey: key)
            return !sentKeys.contains(key) && !sentContentWideIDs.contains(id)
        })
        let remainingResumedIDs = Set(currentResumedIDs.filter { sentContentIDs.contains($0) })
        guard remainingPending != currentPending || remainingResumedIDs != currentResumedIDs else {
            cacheLock.unlock()
            return
        }

        if remainingPending != currentPending {
            setPendingDismissedKeysLocked(remainingPending, for: pendingKey)
        }
        if remainingResumedIDs != currentResumedIDs {
            setResumedContentIDsLocked(remainingResumedIDs, for: markerKey)
        }
        cacheLock.unlock()
    }

    private static func postChangedNotification() {
        let profile = activeProfileId
        let rewrite: () -> Void = {
            guard TraktSettingsStore.watchProgressSource == .nuvioSync,
                  activeProfileId == profile else { return }
            ContinueWatchingStore.writeTopShelfFeed()
        }
        if Thread.isMainThread {
            NotificationCenter.default.post(name: changedNotification, object: nil)
            rewrite()
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: changedNotification, object: nil)
                rewrite()
            }
        }
    }

    /// Deletes every profile's removals (and the legacy shared set) on sign-out.
    static func eraseAllProfiles() {
        cacheLock.lock()
        cache.removeAll()
        pendingDismissedKeysCache.removeAll()
        resumedContentIDsCache.removeAll()
        let defaults = UserDefaults.standard
        defaults.dictionaryRepresentation().keys
            .filter {
                $0.hasPrefix(baseKey)
                    || $0.hasPrefix(pendingDismissedKeysBaseKey)
                    || $0.hasPrefix(resumedContentIDsBaseKey)
            }
            .forEach { defaults.removeObject(forKey: $0) }
        cacheLock.unlock()
        postChangedNotification()
    }
}

struct LibraryStoreItem: Identifiable, Codable, Equatable, Sendable {
    var id: String { meta.id }
    let meta: NuvioMeta
    let addedAt: Date
    var status: LibraryListStatus?
    var statusUpdatedAt: Date?

    var effectiveStatus: LibraryListStatus {
        status ?? .planToWatch
    }

    init(
        meta: NuvioMeta,
        addedAt: Date,
        status: LibraryListStatus? = nil,
        statusUpdatedAt: Date? = nil
    ) {
        self.meta = meta
        self.addedAt = addedAt
        self.status = status
        self.statusUpdatedAt = statusUpdatedAt
    }

    enum CodingKeys: String, CodingKey {
        case meta
        case addedAt
        case status
        case statusUpdatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        meta = try container.decode(NuvioMeta.self, forKey: .meta)
        addedAt = try container.decode(Date.self, forKey: .addedAt)
        if let rawStatus = try? container.decodeIfPresent(String.self, forKey: .status) {
            status = LibraryListStatus.fromWireValue(rawStatus)
        } else {
            status = nil
        }
        statusUpdatedAt = try? container.decodeIfPresent(Date.self, forKey: .statusUpdatedAt)
    }

    var stremioMeta: StremioMeta {
        StremioMeta(
            id: meta.id,
            name: meta.name,
            contentType: meta.type,
            poster: meta.posterUrl,
            background: meta.backgroundUrl,
            logo: meta.logoUrl,
            description: meta.description,
            releaseInfo: meta.releaseInfo ?? meta.year.map(String.init),
            imdbRating: meta.rating.map { String(format: "%.1f", $0) },
            year: meta.year.map(Int32.init),
            genres: meta.genres,
            runtime: meta.runtime
        )
    }
}

enum LibraryStore {
    static let changedNotification = Notification.Name("nuvio.tv.library.changed")

    private static let baseKey = "nuvio.tv.library.items"
    private static let storageDirectoryName = "LibraryStore"
    private(set) static var activeProfileId: String?

    private struct Mutation: Codable, Equatable, Sendable {
        let token: UUID
        let item: LibraryStoreItem?
        var acknowledgedGeneration: Int64?
    }

    private struct Envelope: Codable, Equatable, Sendable {
        var items: [LibraryStoreItem]
        var acknowledgmentGeneration: Int64
        var mutations: [String: Mutation]
    }

    struct PullContext: Sendable {
        let profileId: String
        let acknowledgmentGeneration: Int64
    }

    struct PushSnapshot: Sendable {
        let profileId: String
        let items: [LibraryStoreItem]
        let pendingMutationTokens: [String: UUID]
    }

    private static let cacheLock = NSRecursiveLock()
    private static var cachedEnvelope: Envelope?
    private static var cachedKey: String?
    private static var cachedItemKeys: Set<String>?

    static func setActiveProfile(_ profileId: String?) {
        cacheLock.lock()
        let changed = (activeProfileId != profileId)
        activeProfileId = profileId
        if changed {
            cachedEnvelope = nil
            cachedKey = nil
            cachedItemKeys = nil
        }
        cacheLock.unlock()

        guard changed else { return }
        postChangedNotification()
    }

    private static func postChangedNotification() {
        writeTopShelfFeed()
        if Thread.isMainThread {
            NotificationCenter.default.post(name: changedNotification, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: changedNotification, object: nil)
            }
        }
    }

    private static let topShelfSnapshotLock = NSLock()

    /// Mirrors the most recently added library titles into the App Group for
    /// the Top Shelf Library row. No-op when the shared container isn't available.
    static func writeTopShelfFeed() {
        TopShelfLibraryFeed.write()
    }

    private static var storageKey: String {
        storageKey(for: activeProfileId)
    }

    private static func storageKey(for profileId: String?) -> String {
        guard let id = profileId, !id.isEmpty else { return baseKey }
        return "\(baseKey).\(id)"
    }

    private static func readData(forKey key: String) -> Data? {
        if let data = LargePayloadStore.read(key: key, directory: storageDirectoryName) {
            return data
        }
        guard let legacy = UserDefaults.standard.data(forKey: key) else { return nil }
        if LargePayloadStore.write(legacy, key: key, directory: storageDirectoryName) {
            UserDefaults.standard.removeObject(forKey: key)
        }
        return legacy
    }

    @discardableResult
    private static func writeData(_ data: Data, forKey key: String) -> Bool {
        let written = LargePayloadStore.write(data, key: key, directory: storageDirectoryName)
        // Removing a key that is not there still posts `UserDefaults.didChangeNotification`.
        if written, UserDefaults.standard.object(forKey: key) != nil {
            UserDefaults.standard.removeObject(forKey: key)
        }
        return written
    }

    static func items() -> [LibraryStoreItem] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return readEnvelopeLocked(forProfileId: activeProfileId).items
    }

    static func items(forProfileId profileId: String?) -> [LibraryStoreItem] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return readEnvelopeLocked(forProfileId: profileId).items
    }

    static func contains(metaId: String, type: String) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let key = itemKey(type: type, id: metaId)
        let activeKey = storageKey(for: activeProfileId)
        if cachedKey == activeKey, let cachedItemKeys {
            return cachedItemKeys.contains(key)
        }
        return readEnvelopeLocked(forProfileId: activeProfileId).items.contains {
            itemKey($0) == key
        }
    }

    @discardableResult
    static func toggle(meta: NuvioMeta) -> Bool {
        let key = itemKey(meta)
        cacheLock.lock()
        let profileId = activeProfileId
        var envelope = readEnvelopeLocked(forProfileId: profileId)
        let previousEnvelope = envelope
        let wasPresent = envelope.items.contains { itemKey($0) == key }
        if wasPresent {
            envelope.items.removeAll { itemKey($0) == key }
            envelope.mutations[key] = Mutation(token: UUID(), item: nil, acknowledgedGeneration: nil)
        } else {
            let item = LibraryStoreItem(meta: meta, addedAt: Date())
            envelope.items = upserting(item, into: envelope.items)
            envelope.mutations[key] = Mutation(token: UUID(), item: item, acknowledgedGeneration: nil)
        }
        let didPersist = persistEnvelopeLocked(envelope, forProfileId: profileId)
        let shouldNotify = didPersist && previousEnvelope != envelope && profileId == activeProfileId
        cacheLock.unlock()
        if shouldNotify { postChangedNotification() }
        return didPersist ? !wasPresent : wasPresent
    }

    static func add(_ meta: NuvioMeta) {
        let item = LibraryStoreItem(meta: meta, addedAt: Date())
        let key = itemKey(item)
        cacheLock.lock()
        let profileId = activeProfileId
        var envelope = readEnvelopeLocked(forProfileId: profileId)
        let previousEnvelope = envelope
        envelope.items = upserting(item, into: envelope.items)
        envelope.mutations[key] = Mutation(token: UUID(), item: item, acknowledgedGeneration: nil)
        let didPersist = persistEnvelopeLocked(envelope, forProfileId: profileId)
        let shouldNotify = didPersist && previousEnvelope != envelope && profileId == activeProfileId
        cacheLock.unlock()
        if shouldNotify { postChangedNotification() }
    }

    static func status(metaId: String, type: String) -> LibraryListStatus? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let key = itemKey(type: type, id: metaId)
        return readEnvelopeLocked(forProfileId: activeProfileId).items.first {
            itemKey($0) == key
        }?.effectiveStatus
    }

    static func statusMap(forProfileId profileId: String? = activeProfileId) -> [String: LibraryListStatus] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let items = readEnvelopeLocked(forProfileId: profileId).items
        var map: [String: LibraryListStatus] = [:]
        map.reserveCapacity(items.count)
        for item in items {
            map[item.meta.id] = item.effectiveStatus
        }
        return map
    }

    static func setStatus(_ status: LibraryListStatus, for meta: NuvioMeta, updatedAt: Date = Date()) {
        let key = itemKey(meta)
        cacheLock.lock()
        let profileId = activeProfileId
        var envelope = readEnvelopeLocked(forProfileId: profileId)
        let previousEnvelope = envelope
        let updatedItem: LibraryStoreItem
        if let existing = envelope.items.first(where: { itemKey($0) == key }) {
            updatedItem = LibraryStoreItem(
                meta: existing.meta,
                addedAt: existing.addedAt,
                status: status,
                statusUpdatedAt: updatedAt
            )
        } else {
            updatedItem = LibraryStoreItem(
                meta: meta,
                addedAt: updatedAt,
                status: status,
                statusUpdatedAt: updatedAt
            )
        }
        envelope.items = upserting(updatedItem, into: envelope.items)
        envelope.mutations[key] = Mutation(token: UUID(), item: updatedItem, acknowledgedGeneration: nil)
        let didPersist = persistEnvelopeLocked(envelope, forProfileId: profileId)
        let shouldNotify = didPersist && previousEnvelope != envelope && profileId == activeProfileId
        cacheLock.unlock()
        if shouldNotify { postChangedNotification() }
    }

    static func remove(metaId: String, type: String) {
        let key = itemKey(type: type, id: metaId)
        cacheLock.lock()
        let profileId = activeProfileId
        var envelope = readEnvelopeLocked(forProfileId: profileId)
        let previousEnvelope = envelope
        envelope.items.removeAll { itemKey($0) == key }
        envelope.mutations[key] = Mutation(token: UUID(), item: nil, acknowledgedGeneration: nil)
        let didPersist = persistEnvelopeLocked(envelope, forProfileId: profileId)
        let shouldNotify = didPersist && previousEnvelope != envelope && profileId == activeProfileId
        cacheLock.unlock()
        if shouldNotify { postChangedNotification() }
    }

    static func replaceAll(_ newItems: [LibraryStoreItem]) {
        cacheLock.lock()
        let profileId = activeProfileId
        var envelope = readEnvelopeLocked(forProfileId: profileId)
        let previousEnvelope = envelope
        envelope.items = sortedUnique(newItems)
        envelope.mutations = [:]
        let didPersist = persistEnvelopeLocked(envelope, forProfileId: profileId)
        let shouldNotify = didPersist && previousEnvelope != envelope && profileId == activeProfileId
        cacheLock.unlock()
        if shouldNotify { postChangedNotification() }
    }

    static func capturePullContext(profileId: String) -> PullContext {
        cacheLock.lock()
        let envelope = readEnvelopeLocked(forProfileId: profileId)
        cacheLock.unlock()
        return PullContext(
            profileId: profileId,
            acknowledgmentGeneration: envelope.acknowledgmentGeneration
        )
    }

    @discardableResult
    static func reconcileRemote(_ remoteItems: [LibraryStoreItem], context: PullContext) -> Bool {
        cacheLock.lock()
        let current = readEnvelopeLocked(forProfileId: context.profileId)
        var visibleByKey = Dictionary(
            uniqueKeysWithValues: sortedUnique(remoteItems).map { (itemKey($0), $0) }
        )
        var survivingMutations: [String: Mutation] = [:]

        for (key, mutation) in current.mutations {
            if let acknowledgedGeneration = mutation.acknowledgedGeneration,
               acknowledgedGeneration <= context.acknowledgmentGeneration {
                continue
            }
            survivingMutations[key] = mutation
            if let item = mutation.item {
                visibleByKey[key] = item
            } else {
                visibleByKey.removeValue(forKey: key)
            }
        }

        let reconciledItems = sortedUnique(Array(visibleByKey.values))
        let reconciled = Envelope(
            items: reconciledItems,
            acknowledgmentGeneration: current.acknowledgmentGeneration,
            mutations: survivingMutations
        )
        guard reconciled != current else {
            cacheLock.unlock()
            return true
        }

        let visibleChanged = reconciled.items != current.items
        let didPersist = persistEnvelopeLocked(reconciled, forProfileId: context.profileId)
        let shouldNotify = didPersist && visibleChanged && context.profileId == activeProfileId
        cacheLock.unlock()
        if shouldNotify { postChangedNotification() }
        return didPersist
    }

    static func capturePushSnapshot(profileId: String) -> PushSnapshot {
        cacheLock.lock()
        let envelope = readEnvelopeLocked(forProfileId: profileId)
        let pendingMutationTokens = envelope.mutations.reduce(into: [String: UUID]()) { result, entry in
            if entry.value.acknowledgedGeneration == nil {
                result[entry.key] = entry.value.token
            }
        }
        cacheLock.unlock()
        return PushSnapshot(
            profileId: profileId,
            items: envelope.items,
            pendingMutationTokens: pendingMutationTokens
        )
    }

    @discardableResult
    static func acknowledgePush(_ snapshot: PushSnapshot) -> Bool {
        guard !snapshot.pendingMutationTokens.isEmpty else { return false }
        cacheLock.lock()
        var envelope = readEnvelopeLocked(forProfileId: snapshot.profileId)
        let matchingKeys = snapshot.pendingMutationTokens.compactMap { entry -> String? in
            guard let mutation = envelope.mutations[entry.key],
                  mutation.token == entry.value,
                  mutation.acknowledgedGeneration == nil else { return nil }
            return entry.key
        }
        guard !matchingKeys.isEmpty else {
            cacheLock.unlock()
            return false
        }

        envelope.acknowledgmentGeneration &+= 1
        let generation = envelope.acknowledgmentGeneration
        for key in matchingKeys {
            envelope.mutations[key]?.acknowledgedGeneration = generation
        }
        let didPersist = persistEnvelopeLocked(envelope, forProfileId: snapshot.profileId)
        cacheLock.unlock()
        return didPersist
    }

    private static func readEnvelopeLocked(forProfileId profileId: String?) -> Envelope {
        let key = storageKey(for: profileId)
        if profileId == activeProfileId, cachedKey == key, let cachedEnvelope {
            return cachedEnvelope
        }

        let envelope: Envelope
        if let data = readData(forKey: key) {
            if let decoded = try? JSONDecoder().decode(Envelope.self, from: data) {
                envelope = Envelope(
                    items: sortedUnique(decoded.items),
                    acknowledgmentGeneration: decoded.acknowledgmentGeneration,
                    mutations: decoded.mutations
                )
            } else if let legacyItems = try? JSONDecoder().decode([LibraryStoreItem].self, from: data) {
                envelope = Envelope(
                    items: sortedUnique(legacyItems),
                    acknowledgmentGeneration: 0,
                    mutations: [:]
                )
            } else {
                LargePayloadStore.remove(key: key, directory: storageDirectoryName)
                envelope = Envelope(items: [], acknowledgmentGeneration: 0, mutations: [:])
            }
        } else {
            envelope = Envelope(items: [], acknowledgmentGeneration: 0, mutations: [:])
        }
        cacheEnvelopeLocked(envelope, forProfileId: profileId)
        return envelope
    }

    private static func persistEnvelopeLocked(_ envelope: Envelope, forProfileId profileId: String?) -> Bool {
        let normalized = Envelope(
            items: sortedUnique(envelope.items),
            acknowledgmentGeneration: envelope.acknowledgmentGeneration,
            mutations: envelope.mutations
        )
        guard let data = try? JSONEncoder().encode(normalized),
              writeData(data, forKey: storageKey(for: profileId)) else { return false }
        cacheEnvelopeLocked(normalized, forProfileId: profileId)
        return true
    }

    private static func cacheEnvelopeLocked(_ envelope: Envelope, forProfileId profileId: String?) {
        guard profileId == activeProfileId else { return }
        cachedEnvelope = envelope
        cachedKey = storageKey(for: profileId)
        cachedItemKeys = Set(envelope.items.map(itemKey))
    }

    private static func itemKey(_ item: LibraryStoreItem) -> String {
        itemKey(type: item.meta.type, id: item.meta.id)
    }

    private static func itemKey(_ meta: NuvioMeta) -> String {
        itemKey(type: meta.type, id: meta.id)
    }

    private static func itemKey(type: String, id: String) -> String {
        let normalizedType = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(normalizedType):\(normalizedID)"
    }

    private static func upserting(_ item: LibraryStoreItem, into items: [LibraryStoreItem]) -> [LibraryStoreItem] {
        sortedUnique(items.filter { itemKey($0) != itemKey(item) } + [item])
    }

    private static func sortedUnique(_ items: [LibraryStoreItem]) -> [LibraryStoreItem] {
        var byKey: [String: LibraryStoreItem] = [:]
        for item in items {
            let key = itemKey(item)
            if let existing = byKey[key], existing.addedAt >= item.addedAt { continue }
            byKey[key] = item
        }
        return byKey.values.sorted {
            if $0.addedAt != $1.addedAt { return $0.addedAt > $1.addedAt }
            return itemKey($0) < itemKey($1)
        }
    }

    /// Deletes one profile's library, leaving every other profile alone.
    static func eraseProfile(_ profileId: String) {
        cacheLock.lock()
        if activeProfileId == profileId {
            cachedEnvelope = nil
            cachedKey = nil
            cachedItemKeys = nil
        }
        let key = storageKey(for: profileId)
        UserDefaults.standard.removeObject(forKey: key)
        LargePayloadStore.remove(key: key, directory: storageDirectoryName)
        let shouldNotify = activeProfileId == profileId
        cacheLock.unlock()
        if shouldNotify { postChangedNotification() }
    }

    /// Deletes every profile's library (and the legacy shared one) on sign-out.
    static func eraseAllProfiles() {
        cacheLock.lock()
        cachedEnvelope = nil
        cachedKey = nil
        cachedItemKeys = nil
        let defaults = UserDefaults.standard
        defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(baseKey) }
            .forEach { defaults.removeObject(forKey: $0) }
        LargePayloadStore.removeDirectory(storageDirectoryName)
        cacheLock.unlock()
        postChangedNotification()
    }
}

// MARK: - Account collections (synced read-only from the phone/Android apps)

/// Mirrors the Android app's serialized collection JSON
/// (`CollectionsDataStore.SerializableCollection`). Only the fields tvOS
/// renders are declared; unknown fields in the blob are ignored, and every
/// optional has a default so older/newer payload shapes still decode.
/// How a collection folder opens — mirrors Android `FolderViewMode`.
enum CollectionFolderViewMode: String, CaseIterable, Hashable {
    case tabbedGrid = "TABBED_GRID"
    case rows = "ROWS"
    case followLayout = "FOLLOW_LAYOUT"

    /// Rows-style layout (horizontal catalog strips), including follow-home.
    var usesCatalogRows: Bool {
        usesCatalogRows(homeLayout: "Modern")
    }

    func usesCatalogRows(homeLayout: String) -> Bool {
        switch self {
        case .rows: return true
        case .tabbedGrid: return false
        case .followLayout: return homeLayout != "Grid View"
        }
    }

    static func fromStored(_ value: String?) -> CollectionFolderViewMode {
        guard let value else { return .tabbedGrid }
        switch value.uppercased() {
        case "ROWS": return .rows
        case "FOLLOW_LAYOUT": return .followLayout
        case "TABBED_GRID": return .tabbedGrid
        default:
            switch value.lowercased() {
            case "rows": return .rows
            case "follow_layout": return .followLayout
            default: return .tabbedGrid
            }
        }
    }
}

struct NuvioCollection: Decodable, Identifiable, Equatable {
    let id: String
    let title: String
    let templateID: String?
    var pinToTop: Bool
    /// Tabs vs Rows when browsing a folder inside this collection.
    var viewMode: CollectionFolderViewMode
    var showAllTab: Bool
    var showFocusedHero: Bool
    var folders: [NuvioCollectionFolder]

    enum CodingKeys: String, CodingKey {
        case id, title, templateID, pinToTop, folders, viewMode, showAllTab, showFocusedHero
        case pin_to_top, view_mode, show_all_tab, show_focused_hero
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        templateID = try c.decodeIfPresent(String.self, forKey: .templateID)
        pinToTop = try c.decodeIfPresent(Bool.self, forKey: .pinToTop)
            ?? c.decodeIfPresent(Bool.self, forKey: .pin_to_top)
            ?? false
        let modeRaw = try c.decodeIfPresent(String.self, forKey: .viewMode)
            ?? c.decodeIfPresent(String.self, forKey: .view_mode)
        viewMode = CollectionFolderViewMode.fromStored(modeRaw)
        showAllTab = try c.decodeIfPresent(Bool.self, forKey: .showAllTab)
            ?? c.decodeIfPresent(Bool.self, forKey: .show_all_tab)
            ?? true
        showFocusedHero = try c.decodeIfPresent(Bool.self, forKey: .showFocusedHero)
            ?? c.decodeIfPresent(Bool.self, forKey: .show_focused_hero)
            ?? true
        folders = try c.decodeIfPresent([NuvioCollectionFolder].self, forKey: .folders) ?? []
    }
}

/// Folder card aspect on Home — mirrors Android `PosterShape` / `tileShape`.
enum CollectionTileShape: String, CaseIterable, Identifiable, Hashable, Codable {
    case poster = "POSTER"
    case landscape = "LANDSCAPE"
    case square = "SQUARE"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .poster: return L10n.string("tvos_settings_tile_shape_poster", fallback: "Poster")
        case .landscape: return L10n.string("tvos_settings_tile_shape_landscape", fallback: "Landscape")
        case .square: return L10n.string("tvos_settings_tile_shape_square", fallback: "Square")
        }
    }

    /// Width / height, matching Android `PosterShape.aspectRatio()`.
    var aspectRatio: Double {
        switch self {
        case .poster: return 0.675
        case .landscape: return 1.78
        case .square: return 1
        }
    }

    static func fromStored(_ value: String?, fallback: CollectionTileShape = .poster) -> CollectionTileShape {
        guard let value else { return fallback }
        switch value.uppercased() {
        case "POSTER": return .poster
        case "LANDSCAPE": return .landscape
        case "SQUARE": return .square
        default:
            switch value.lowercased() {
            case "poster": return .poster
            case "landscape": return .landscape
            case "square": return .square
            default: return fallback
            }
        }
    }

    static func fromAspectRatio(_ ratio: Double?, fallback: CollectionTileShape = .poster) -> CollectionTileShape {
        guard let ratio, ratio.isFinite, ratio > 0 else { return fallback }
        if ratio >= 1.2 { return .landscape }
        if ratio >= 0.85 { return .square }
        return .poster
    }
}

struct NuvioCollectionFolder: Decodable, Identifiable, Equatable {
    let id: String
    let title: String
    var coverImageUrl: String?
    var coverEmoji: String?
    var focusGifUrl: String?
    var focusGifEnabled: Bool
    var hideTitle: Bool
    var heroBackdropUrl: String?
    var heroVideoUrl: String?
    var titleLogoUrl: String?
    /// Optional tvOS presentation hint used by curated collection templates.
    var presentationStyle: String?
    /// Android `tileShape`: POSTER / LANDSCAPE / SQUARE.
    var tileShape: CollectionTileShape
    var sources: [NuvioCollectionSource]
    /// Legacy pre-`sources` field still present in old blobs.
    var catalogSources: [NuvioCollectionCatalogSource]

    enum CodingKeys: String, CodingKey {
        case id, title, coverImageUrl, coverEmoji, tileShape, sources, catalogSources
        case focusGifUrl, focusGifEnabled, hideTitle
        case heroBackdropUrl, heroVideoUrl, titleLogoUrl
        case presentationStyle
        case cover_image_url, cover_emoji, tile_shape, catalog_sources
        case focus_gif_url, focus_gif_enabled, hide_title
        case hero_backdrop_url, hero_video_url, title_logo_url
        case presentation_style
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        coverImageUrl = try c.decodeIfPresent(String.self, forKey: .coverImageUrl)
            ?? c.decodeIfPresent(String.self, forKey: .cover_image_url)
        coverEmoji = try c.decodeIfPresent(String.self, forKey: .coverEmoji)
            ?? c.decodeIfPresent(String.self, forKey: .cover_emoji)
        focusGifUrl = try c.decodeIfPresent(String.self, forKey: .focusGifUrl)
            ?? c.decodeIfPresent(String.self, forKey: .focus_gif_url)
        focusGifEnabled = try c.decodeIfPresent(Bool.self, forKey: .focusGifEnabled)
            ?? c.decodeIfPresent(Bool.self, forKey: .focus_gif_enabled)
            ?? true
        hideTitle = try c.decodeIfPresent(Bool.self, forKey: .hideTitle)
            ?? c.decodeIfPresent(Bool.self, forKey: .hide_title)
            ?? false
        heroBackdropUrl = try c.decodeIfPresent(String.self, forKey: .heroBackdropUrl)
            ?? c.decodeIfPresent(String.self, forKey: .hero_backdrop_url)
        heroVideoUrl = try c.decodeIfPresent(String.self, forKey: .heroVideoUrl)
            ?? c.decodeIfPresent(String.self, forKey: .hero_video_url)
        titleLogoUrl = try c.decodeIfPresent(String.self, forKey: .titleLogoUrl)
            ?? c.decodeIfPresent(String.self, forKey: .title_logo_url)
        presentationStyle = try c.decodeIfPresent(String.self, forKey: .presentationStyle)
            ?? c.decodeIfPresent(String.self, forKey: .presentation_style)
        let shapeRaw = try c.decodeIfPresent(String.self, forKey: .tileShape)
            ?? c.decodeIfPresent(String.self, forKey: .tile_shape)
        tileShape = CollectionTileShape.fromStored(shapeRaw, fallback: .square)
        sources = try c.decodeIfPresent([NuvioCollectionSource].self, forKey: .sources) ?? []
        catalogSources = try c.decodeIfPresent([NuvioCollectionCatalogSource].self, forKey: .catalogSources)
            ?? c.decodeIfPresent([NuvioCollectionCatalogSource].self, forKey: .catalog_sources)
            ?? []
    }

    init(
        id: String,
        title: String,
        coverImageUrl: String? = nil,
        coverEmoji: String? = nil,
        focusGifUrl: String? = nil,
        focusGifEnabled: Bool = true,
        hideTitle: Bool = false,
        heroBackdropUrl: String? = nil,
        heroVideoUrl: String? = nil,
        titleLogoUrl: String? = nil,
        presentationStyle: String? = nil,
        tileShape: CollectionTileShape = .square,
        sources: [NuvioCollectionSource] = [],
        catalogSources: [NuvioCollectionCatalogSource] = []
    ) {
        self.id = id
        self.title = title
        self.coverImageUrl = coverImageUrl
        self.coverEmoji = coverEmoji
        self.focusGifUrl = focusGifUrl
        self.focusGifEnabled = focusGifEnabled
        self.hideTitle = hideTitle
        self.heroBackdropUrl = heroBackdropUrl
        self.heroVideoUrl = heroVideoUrl
        self.titleLogoUrl = titleLogoUrl
        self.presentationStyle = presentationStyle
        self.tileShape = tileShape
        self.sources = sources
        self.catalogSources = catalogSources
    }

    /// Provider-aware sources used by the folder browser. Modern payloads keep
    /// the heterogeneous `sources` array; legacy payloads are promoted from
    /// `catalogSources` exactly as the Compose client does.
    var resolvedSources: [NuvioCollectionSource] {
        if !sources.isEmpty { return sources }
        return catalogSources.map {
            NuvioCollectionSource(
                provider: "addon",
                addonId: $0.addonId,
                type: $0.type,
                catalogId: $0.catalogId,
                genre: $0.genre
            )
        }
    }

    /// Compatibility accessor for settings that only need add-on catalogs.
    var addonCatalogSources: [NuvioCollectionCatalogSource] {
        var seen = Set<String>()
        var merged: [NuvioCollectionCatalogSource] = []
        for source in resolvedSources {
            guard source.provider.isEmpty || source.provider.lowercased() == "addon",
                  let addonId = source.addonId, !addonId.isEmpty,
                  let type = source.type, !type.isEmpty,
                  let catalogId = source.catalogId, !catalogId.isEmpty else { continue }
            let key = "\(addonId)_\(type)_\(catalogId)_\(source.genre ?? "")"
            guard seen.insert(key).inserted else { continue }
            merged.append(
                NuvioCollectionCatalogSource(
                    addonId: addonId,
                    type: type,
                    catalogId: catalogId,
                    genre: source.genre
                )
            )
        }
        return merged
    }
}

fileprivate extension KeyedDecodingContainer {
    /// An integer id that some clients save as text ("8687275"). A value that is
    /// neither a number nor a numeric string reads as nil instead of throwing, so
    /// one odd id cannot make a whole collection fail to load.
    func decodeLenientInteger<T: FixedWidthInteger & Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        if let number = try? decodeIfPresent(T.self, forKey: key) { return number }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            return T(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }
}

struct NuvioCollectionSource: Decodable, Hashable {
    var provider: String
    var jellyfinServerID: String?
    var jellyfinItemID: String?
    var addonId: String?
    var type: String?
    var catalogId: String?
    var genre: String?
    var tmdbSourceType: String?
    var title: String?
    var tmdbId: Int?
    var traktListId: Int64?
    var mdblistId: Int?
    var mdblistSlug: String?
    var mdblistUrl: String?
    var mediaType: String?
    var sortBy: String?
    var sortHow: String?
    var filters: NuvioTmdbCollectionFilters?

    enum CodingKeys: String, CodingKey {
        case provider, jellyfinServerID, jellyfinItemID, addonId, type, catalogId, genre, tmdbSourceType, title
        case tmdbId, traktListId, mdblistId, mdblistSlug, mdblistUrl
        case mediaType, sortBy, sortHow, filters
        case jellyfin_server_id, jellyfin_item_id, addon_id, catalog_id, tmdb_source_type, tmdb_id, trakt_list_id
        case mdblist_id, mdblist_slug, mdblist_url
        case media_type, sort_by, sort_how
    }

    init(
        provider: String = "addon",
        jellyfinServerID: String? = nil,
        jellyfinItemID: String? = nil,
        addonId: String? = nil,
        type: String? = nil,
        catalogId: String? = nil,
        genre: String? = nil,
        tmdbSourceType: String? = nil,
        title: String? = nil,
        tmdbId: Int? = nil,
        traktListId: Int64? = nil,
        mdblistId: Int? = nil,
        mdblistSlug: String? = nil,
        mdblistUrl: String? = nil,
        mediaType: String? = nil,
        sortBy: String? = nil,
        sortHow: String? = nil,
        filters: NuvioTmdbCollectionFilters? = nil
    ) {
        self.provider = provider
        self.jellyfinServerID = jellyfinServerID
        self.jellyfinItemID = jellyfinItemID
        self.addonId = addonId
        self.type = type
        self.catalogId = catalogId
        self.genre = genre
        self.tmdbSourceType = tmdbSourceType
        self.title = title
        self.tmdbId = tmdbId
        self.traktListId = traktListId
        self.mdblistId = mdblistId
        self.mdblistSlug = mdblistSlug
        self.mdblistUrl = mdblistUrl
        self.mediaType = mediaType
        self.sortBy = sortBy
        self.sortHow = sortHow
        self.filters = filters
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? "addon"
        jellyfinServerID = try c.decodeIfPresent(String.self, forKey: .jellyfinServerID)
            ?? c.decodeIfPresent(String.self, forKey: .jellyfin_server_id)
        jellyfinItemID = try c.decodeIfPresent(String.self, forKey: .jellyfinItemID)
            ?? c.decodeIfPresent(String.self, forKey: .jellyfin_item_id)
        addonId = try c.decodeIfPresent(String.self, forKey: .addonId)
            ?? c.decodeIfPresent(String.self, forKey: .addon_id)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        catalogId = try c.decodeIfPresent(String.self, forKey: .catalogId)
            ?? c.decodeIfPresent(String.self, forKey: .catalog_id)
        genre = try c.decodeIfPresent(String.self, forKey: .genre)
        tmdbSourceType = try c.decodeIfPresent(String.self, forKey: .tmdbSourceType)
            ?? c.decodeIfPresent(String.self, forKey: .tmdb_source_type)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        tmdbId = c.decodeLenientInteger(Int.self, forKey: .tmdbId)
            ?? c.decodeLenientInteger(Int.self, forKey: .tmdb_id)
        traktListId = c.decodeLenientInteger(Int64.self, forKey: .traktListId)
            ?? c.decodeLenientInteger(Int64.self, forKey: .trakt_list_id)
        mdblistId = c.decodeLenientInteger(Int.self, forKey: .mdblistId)
            ?? c.decodeLenientInteger(Int.self, forKey: .mdblist_id)
        mdblistSlug = try c.decodeIfPresent(String.self, forKey: .mdblistSlug)
            ?? c.decodeIfPresent(String.self, forKey: .mdblist_slug)
        mdblistUrl = try c.decodeIfPresent(String.self, forKey: .mdblistUrl)
            ?? c.decodeIfPresent(String.self, forKey: .mdblist_url)
        mediaType = try c.decodeIfPresent(String.self, forKey: .mediaType)
            ?? c.decodeIfPresent(String.self, forKey: .media_type)
        sortBy = try c.decodeIfPresent(String.self, forKey: .sortBy)
            ?? c.decodeIfPresent(String.self, forKey: .sort_by)
        sortHow = try c.decodeIfPresent(String.self, forKey: .sortHow)
            ?? c.decodeIfPresent(String.self, forKey: .sort_how)
        filters = try c.decodeIfPresent(NuvioTmdbCollectionFilters.self, forKey: .filters)
    }

    var normalizedProvider: String {
        let value = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value.isEmpty ? "addon" : value
    }

    var routeKey: String {
        switch normalizedProvider {
        case "jellyfin":
            return "jellyfin_\(jellyfinServerID ?? "")_\(jellyfinItemID ?? "")"
        case "tmdb":
            return "tmdb_\(tmdbSourceType ?? "")_\(tmdbId.map(String.init) ?? "")_\(mediaType ?? "")_\(sortBy ?? "")_\(filters?.routeKey ?? "")"
        case "trakt":
            return "trakt_\(traktListId.map(String.init) ?? "")_\(mediaType ?? "")_\(sortBy ?? "")_\(sortHow ?? "")"
        case "mdblist":
            let listIdentifier = mdblistId.map(String.init) ?? mdblistSlug ?? mdblistUrl ?? catalogId ?? ""
            return "mdblist_\(listIdentifier)_\(mediaType ?? "")_\(sortBy ?? "")_\(sortHow ?? "")"
        default:
            return "addon_\(addonId ?? "")_\(type ?? "")_\(catalogId ?? "")_\(genre ?? "")"
        }
    }
}

enum TmdbDateNormalizer {
    static func normalize(_ input: String?, isEndDate: Bool = false) -> String? {
        guard let raw = input?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }

        // Handle compound range string like "01 January 2000 to 31 December 2010"
        let lower = raw.lowercased()
        if lower.contains(" to ") {
            let parts = raw.components(separatedBy: lower.contains(" to ") ? " to " : " TO ")
            if parts.count >= 2 {
                let target = isEndDate ? parts[1] : parts[0]
                return normalizeSingleDate(target, isEndDate: isEndDate)
            }
        }
        if raw.contains(" – ") || raw.contains(" - ") {
            let sep = raw.contains(" – ") ? " – " : " - "
            let parts = raw.components(separatedBy: sep)
            if parts.count >= 2 {
                let target = isEndDate ? parts[1] : parts[0]
                return normalizeSingleDate(target, isEndDate: isEndDate)
            }
        }

        return normalizeSingleDate(raw, isEndDate: isEndDate)
    }

    private static func normalizeSingleDate(_ input: String, isEndDate: Bool) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // If already ISO YYYY-MM-DD
        let isoRegex = #"^\d{4}-\d{2}-\d{2}$"#
        if trimmed.range(of: isoRegex, options: .regularExpression) != nil {
            return trimmed
        }

        // If 4-digit year like "2000"
        if let year = Int(trimmed), year >= 1880, year <= 2100 {
            return isEndDate ? "\(year)-12-31" : "\(year)-01-01"
        }

        let formats = [
            "d MMMM yyyy",      // 01 January 2000, 1 January 2000
            "d MMM yyyy",       // 01 Jan 2000, 1 Jan 2000
            "MMMM d, yyyy",     // January 1, 2000
            "MMMM d yyyy",      // January 1 2000
            "MMM d, yyyy",      // Jan 1, 2000
            "MMM d yyyy",       // Jan 1 2000
            "yyyy/MM/dd",       // 2000/01/01
            "yyyy.MM.dd",       // 2000.01.01
            "dd-MM-yyyy",       // 01-01-2000
            "dd/MM/yyyy",       // 01/01/2000
            "MM/dd/yyyy"        // 01/01/2000
        ]

        let outputFormatter = DateFormatter()
        outputFormatter.locale = Locale(identifier: "en_US_POSIX")
        outputFormatter.dateFormat = "yyyy-MM-dd"
        outputFormatter.timeZone = TimeZone(secondsFromGMT: 0)

        let inputFormatter = DateFormatter()
        inputFormatter.timeZone = TimeZone(secondsFromGMT: 0)

        // Try en_US_POSIX first (English month names like January, December)
        inputFormatter.locale = Locale(identifier: "en_US_POSIX")
        for format in formats {
            inputFormatter.dateFormat = format
            if let date = inputFormatter.date(from: trimmed) {
                return outputFormatter.string(from: date)
            }
        }

        // Try current user locale
        inputFormatter.locale = Locale.current
        for format in formats {
            inputFormatter.dateFormat = format
            if let date = inputFormatter.date(from: trimmed) {
                return outputFormatter.string(from: date)
            }
        }

        return trimmed
    }
}

struct NuvioTmdbCollectionFilters: Codable, Hashable {
    var withGenres: String?
    var withoutGenres: String?
    var releaseDateGte: String?
    var releaseDateLte: String?
    var voteAverageGte: Double?
    var voteAverageLte: Double?
    var voteCountGte: Int?
    var voteCountLte: Int?
    var withOriginalLanguage: String?
    var withoutOriginalLanguage: String?
    var withOriginCountry: String?
    var withoutOriginCountry: String?
    var withKeywords: String?
    var withoutKeywords: String?
    var withCompanies: String?
    var withoutCompanies: String?
    var withNetworks: String?
    var year: Int?
    var watchRegion: String?
    var withWatchProviders: String?
    var withoutWatchProviders: String?

    enum CodingKeys: String, CodingKey {
        case withGenres, withoutGenres, releaseDateGte, releaseDateLte
        case voteAverageGte, voteAverageLte, voteCountGte, voteCountLte
        case withOriginalLanguage, withoutOriginalLanguage
        case withOriginCountry, withoutOriginCountry
        case withKeywords, withoutKeywords
        case withCompanies, withoutCompanies
        case withNetworks, year, watchRegion
        case withWatchProviders, withoutWatchProviders

        case with_genres, without_genres, release_date_gte, release_date_lte
        case vote_average_gte, vote_average_lte, vote_count_gte, vote_count_lte
        case with_original_language, without_original_language
        case with_origin_country, without_origin_country
        case with_keywords, without_keywords
        case with_companies, without_companies
        case with_networks, watch_region
        case with_watch_providers, without_watch_providers
    }

    init(
        withGenres: String? = nil,
        withoutGenres: String? = nil,
        releaseDateGte: String? = nil,
        releaseDateLte: String? = nil,
        voteAverageGte: Double? = nil,
        voteAverageLte: Double? = nil,
        voteCountGte: Int? = nil,
        voteCountLte: Int? = nil,
        withOriginalLanguage: String? = nil,
        withoutOriginalLanguage: String? = nil,
        withOriginCountry: String? = nil,
        withoutOriginCountry: String? = nil,
        withKeywords: String? = nil,
        withoutKeywords: String? = nil,
        withCompanies: String? = nil,
        withoutCompanies: String? = nil,
        withNetworks: String? = nil,
        year: Int? = nil,
        watchRegion: String? = nil,
        withWatchProviders: String? = nil,
        withoutWatchProviders: String? = nil
    ) {
        self.withGenres = withGenres
        self.withoutGenres = withoutGenres
        self.releaseDateGte = TmdbDateNormalizer.normalize(releaseDateGte, isEndDate: false)
        self.releaseDateLte = TmdbDateNormalizer.normalize(releaseDateLte, isEndDate: true)
        self.voteAverageGte = voteAverageGte
        self.voteAverageLte = voteAverageLte
        self.voteCountGte = voteCountGte
        self.voteCountLte = voteCountLte
        self.withOriginalLanguage = withOriginalLanguage
        self.withoutOriginalLanguage = withoutOriginalLanguage
        self.withOriginCountry = withOriginCountry
        self.withoutOriginCountry = withoutOriginCountry
        self.withKeywords = withKeywords
        self.withoutKeywords = withoutKeywords
        self.withCompanies = withCompanies
        self.withoutCompanies = withoutCompanies
        self.withNetworks = withNetworks
        self.year = year
        self.watchRegion = watchRegion
        self.withWatchProviders = withWatchProviders
        self.withoutWatchProviders = withoutWatchProviders
    }

    private struct AnyCodingKey: CodingKey {
        var stringValue: String
        var intValue: Int?
        init?(stringValue: String) { self.stringValue = stringValue; self.intValue = nil }
        init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
    }

    init(from decoder: Decoder) throws {
        let anyContainer = try? decoder.container(keyedBy: AnyCodingKey.self)
        func string(for keys: [String]) -> String? {
            guard let container = anyContainer else { return nil }
            for key in keys {
                if let k = AnyCodingKey(stringValue: key),
                   let val = try? container.decodeIfPresent(String.self, forKey: k),
                   !val.isEmpty {
                    return val
                }
            }
            return nil
        }
        func double(for keys: [String]) -> Double? {
            guard let container = anyContainer else { return nil }
            for key in keys {
                if let k = AnyCodingKey(stringValue: key) {
                    if let val = try? container.decodeIfPresent(Double.self, forKey: k) {
                        return val
                    }
                    if let str = try? container.decodeIfPresent(String.self, forKey: k),
                       let val = Double(str) {
                        return val
                    }
                }
            }
            return nil
        }
        func int(for keys: [String]) -> Int? {
            guard let container = anyContainer else { return nil }
            for key in keys {
                if let k = AnyCodingKey(stringValue: key) {
                    if let val = try? container.decodeIfPresent(Int.self, forKey: k) {
                        return val
                    }
                    if let str = try? container.decodeIfPresent(String.self, forKey: k),
                       let val = Int(str) {
                        return val
                    }
                }
            }
            return nil
        }

        withGenres = string(for: ["withGenres", "with_genres"])
        withoutGenres = string(for: ["withoutGenres", "without_genres"])
        releaseDateGte = TmdbDateNormalizer.normalize(
            string(for: ["releaseDateGte", "release_date_gte", "primary_release_date.gte", "release_date.gte"]),
            isEndDate: false
        )
        releaseDateLte = TmdbDateNormalizer.normalize(
            string(for: ["releaseDateLte", "release_date_lte", "primary_release_date.lte", "release_date.lte"]),
            isEndDate: true
        )
        voteAverageGte = double(for: ["voteAverageGte", "vote_average_gte", "vote_average.gte"])
        voteAverageLte = double(for: ["voteAverageLte", "vote_average_lte", "vote_average.lte"])
        voteCountGte = int(for: ["voteCountGte", "vote_count_gte", "vote_count.gte"])
        voteCountLte = int(for: ["voteCountLte", "vote_count_lte", "vote_count.lte"])
        withOriginalLanguage = string(for: ["withOriginalLanguage", "with_original_language"])
        withoutOriginalLanguage = string(for: ["withoutOriginalLanguage", "without_original_language"])
        withOriginCountry = string(for: ["withOriginCountry", "with_origin_country"])
        withoutOriginCountry = string(for: ["withoutOriginCountry", "without_origin_country"])
        withKeywords = string(for: ["withKeywords", "with_keywords"])
        withoutKeywords = string(for: ["withoutKeywords", "without_keywords"])
        withCompanies = string(for: ["withCompanies", "with_companies"])
        withoutCompanies = string(for: ["withoutCompanies", "without_companies"])
        withNetworks = string(for: ["withNetworks", "with_networks"])
        year = int(for: ["year", "primary_release_year"])
        watchRegion = string(for: ["watchRegion", "watch_region"])
        withWatchProviders = string(for: ["withWatchProviders", "with_watch_providers"])
        withoutWatchProviders = string(for: ["withoutWatchProviders", "without_watch_providers"])
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(withGenres, forKey: .withGenres)
        try c.encodeIfPresent(withGenres, forKey: .with_genres)
        try c.encodeIfPresent(withoutGenres, forKey: .withoutGenres)
        try c.encodeIfPresent(withoutGenres, forKey: .without_genres)
        try c.encodeIfPresent(releaseDateGte, forKey: .releaseDateGte)
        try c.encodeIfPresent(releaseDateGte, forKey: .release_date_gte)
        try c.encodeIfPresent(releaseDateLte, forKey: .releaseDateLte)
        try c.encodeIfPresent(releaseDateLte, forKey: .release_date_lte)
        try c.encodeIfPresent(voteAverageGte, forKey: .voteAverageGte)
        try c.encodeIfPresent(voteAverageGte, forKey: .vote_average_gte)
        try c.encodeIfPresent(voteAverageLte, forKey: .voteAverageLte)
        try c.encodeIfPresent(voteAverageLte, forKey: .vote_average_lte)
        try c.encodeIfPresent(voteCountGte, forKey: .voteCountGte)
        try c.encodeIfPresent(voteCountGte, forKey: .vote_count_gte)
        try c.encodeIfPresent(voteCountLte, forKey: .voteCountLte)
        try c.encodeIfPresent(voteCountLte, forKey: .vote_count_lte)
        try c.encodeIfPresent(withOriginalLanguage, forKey: .withOriginalLanguage)
        try c.encodeIfPresent(withOriginalLanguage, forKey: .with_original_language)
        try c.encodeIfPresent(withoutOriginalLanguage, forKey: .withoutOriginalLanguage)
        try c.encodeIfPresent(withoutOriginalLanguage, forKey: .without_original_language)
        try c.encodeIfPresent(withOriginCountry, forKey: .withOriginCountry)
        try c.encodeIfPresent(withOriginCountry, forKey: .with_origin_country)
        try c.encodeIfPresent(withoutOriginCountry, forKey: .withoutOriginCountry)
        try c.encodeIfPresent(withoutOriginCountry, forKey: .without_origin_country)
        try c.encodeIfPresent(withKeywords, forKey: .withKeywords)
        try c.encodeIfPresent(withKeywords, forKey: .with_keywords)
        try c.encodeIfPresent(withoutKeywords, forKey: .withoutKeywords)
        try c.encodeIfPresent(withoutKeywords, forKey: .without_keywords)
        try c.encodeIfPresent(withCompanies, forKey: .withCompanies)
        try c.encodeIfPresent(withCompanies, forKey: .with_companies)
        try c.encodeIfPresent(withoutCompanies, forKey: .withoutCompanies)
        try c.encodeIfPresent(withoutCompanies, forKey: .without_companies)
        try c.encodeIfPresent(withNetworks, forKey: .withNetworks)
        try c.encodeIfPresent(withNetworks, forKey: .with_networks)
        try c.encodeIfPresent(year, forKey: .year)
        try c.encodeIfPresent(watchRegion, forKey: .watchRegion)
        try c.encodeIfPresent(watchRegion, forKey: .watch_region)
        try c.encodeIfPresent(withWatchProviders, forKey: .withWatchProviders)
        try c.encodeIfPresent(withWatchProviders, forKey: .with_watch_providers)
        try c.encodeIfPresent(withoutWatchProviders, forKey: .withoutWatchProviders)
        try c.encodeIfPresent(withoutWatchProviders, forKey: .without_watch_providers)
    }

    var routeKey: String {
        var parts: [String] = []
        parts.append(withGenres ?? "")
        parts.append(withoutGenres ?? "")
        parts.append(releaseDateGte ?? "")
        parts.append(releaseDateLte ?? "")
        if let voteAverageGte {
            parts.append(String(voteAverageGte))
        } else {
            parts.append("")
        }
        if let voteAverageLte {
            parts.append(String(voteAverageLte))
        } else {
            parts.append("")
        }
        if let voteCountGte {
            parts.append(String(voteCountGte))
        } else {
            parts.append("")
        }
        if let voteCountLte {
            parts.append(String(voteCountLte))
        } else {
            parts.append("")
        }
        parts.append(withOriginalLanguage ?? "")
        parts.append(withoutOriginalLanguage ?? "")
        parts.append(withOriginCountry ?? "")
        parts.append(withoutOriginCountry ?? "")
        parts.append(withKeywords ?? "")
        parts.append(withoutKeywords ?? "")
        parts.append(withCompanies ?? "")
        parts.append(withoutCompanies ?? "")
        parts.append(withNetworks ?? "")
        if let year {
            parts.append(String(year))
        } else {
            parts.append("")
        }
        parts.append(watchRegion ?? "")
        parts.append(withWatchProviders ?? "")
        parts.append(withoutWatchProviders ?? "")
        return parts.joined(separator: ",")
    }
}

struct NuvioCollectionCatalogSource: Codable, Equatable {
    let addonId: String
    let type: String
    let catalogId: String
    var genre: String?

    init(addonId: String, type: String, catalogId: String, genre: String? = nil) {
        self.addonId = addonId
        self.type = type
        self.catalogId = catalogId
        self.genre = genre
    }
}

/// One folder card inside a Home collection row (Android-style grouping).
/// Selecting it opens the folder's resolved catalog sources, rather than
/// flattening those catalogs into top-level Home rows.
struct TVCollectionFolderItem: Identifiable, Hashable, Sendable {
    let id: String
    let collectionId: String
    let folderId: String
    let title: String
    let coverImageUrl: String?
    let coverEmoji: String?
    let focusGifUrl: String?
    let focusGifEnabled: Bool
    let hideTitle: Bool
    /// Full-screen Modern Home backdrop when this folder is focused.
    let heroBackdropUrl: String?
    /// Optional looping hero trailer URL (Android Modern Home; not yet played on tvOS).
    let heroVideoUrl: String?
    /// Optional wordmark shown in the hero title area instead of plain text.
    let titleLogoUrl: String?
    let presentationStyle: String?
    let tileShape: CollectionTileShape
    let sources: [NuvioCollectionSource]
    /// Parent collection view mode (Tabs / Rows / Follow layout).
    let viewMode: CollectionFolderViewMode
    let showAllTab: Bool
    let showFocusedHero: Bool
    /// The folder's card on Home in TV App, chosen on this Apple TV (`CollectionTVAppCardStyles`).
    /// Nil draws the card by its tile shape.
    let tvAppCardStyle: TVAppHome.FolderCardStyle?

    init(
        collectionId: String,
        folder: NuvioCollectionFolder,
        sources: [NuvioCollectionSource],
        viewMode: CollectionFolderViewMode = .tabbedGrid,
        showAllTab: Bool = true,
        showFocusedHero: Bool = true,
        tvAppCardStyle: TVAppHome.FolderCardStyle? = nil
    ) {
        self.collectionId = collectionId
        self.folderId = folder.id
        self.id = "\(collectionId)_\(folder.id)"
        self.title = folder.title
        self.coverImageUrl = folder.coverImageUrl
        self.coverEmoji = folder.coverEmoji
        self.focusGifUrl = folder.focusGifUrl
        self.focusGifEnabled = folder.focusGifEnabled
        self.hideTitle = folder.hideTitle
        self.heroBackdropUrl = folder.heroBackdropUrl
        self.heroVideoUrl = folder.heroVideoUrl
        self.titleLogoUrl = folder.titleLogoUrl
        self.presentationStyle = folder.presentationStyle
        self.tileShape = folder.tileShape
        self.sources = sources
        self.viewMode = viewMode
        self.showAllTab = showAllTab
        self.showFocusedHero = showFocusedHero
        self.tvAppCardStyle = tvAppCardStyle
    }

    func showsFocusedHero(homeLayout: String) -> Bool {
        viewMode.usesCatalogRows(homeLayout: homeLayout) && showFocusedHero
    }

    /// Focus GIF overlay URL when the toggle is on and a URL is set.
    var activeFocusGifURLString: String? {
        guard focusGifEnabled else { return nil }
        let trimmed = focusGifUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Backdrop for the full-screen Home layer — matches Android
    /// `firstNonBlank(heroBackdropUrl, coverImageUrl)`.
    var preferredHeroBackdropURLString: String? {
        // Cinematic templates use transparent/wordmark artwork as their tile;
        // do not enlarge that logo into the full-screen Home backdrop.
        let style = presentationStyle?.uppercased()
        let usesLogoTile = style == "STREAMING_SERVICE" || style == "STUDIO_FRANCHISE"
        let candidates = usesLogoTile
            ? [heroBackdropUrl]
            : [heroBackdropUrl, coverImageUrl]
        for candidate in candidates {
            let url = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !url.isEmpty { return url }
        }
        return nil
    }

    var preferredTitleLogoURLString: String? {
        let url = titleLogoUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return url.isEmpty ? nil : url
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    static func == (lhs: TVCollectionFolderItem, rhs: TVCollectionFolderItem) -> Bool {
        lhs.id == rhs.id
            && lhs.focusGifUrl == rhs.focusGifUrl
            && lhs.focusGifEnabled == rhs.focusGifEnabled
            && lhs.hideTitle == rhs.hideTitle
            && lhs.tileShape == rhs.tileShape
            && lhs.coverEmoji == rhs.coverEmoji
            && lhs.coverImageUrl == rhs.coverImageUrl
            && lhs.heroBackdropUrl == rhs.heroBackdropUrl
            && lhs.titleLogoUrl == rhs.titleLogoUrl
            && lhs.presentationStyle == rhs.presentationStyle
            && lhs.sources == rhs.sources
            && lhs.viewMode == rhs.viewMode
            && lhs.showAllTab == rhs.showAllTab
            && lhs.showFocusedHero == rhs.showFocusedHero
            && lhs.tvAppCardStyle == rhs.tvAppCardStyle
    }
}

/// Per-profile cache of the account's collections. Written only by the sync
/// pull (Android/phone remain the editors); read by the Home screen.
enum CollectionsStore {
    static let changedNotification = Notification.Name("nuvio.tv.collections.changed")

    private static let baseKey = "nuvio.tv.collections.json"
    private static let lastPulledIdsKey = "nuvio.tv.collections.lastPulledIds"
    private static let storageDirectoryName = "CollectionsStore"

    private static let cacheLock = NSRecursiveLock()
    private static var cachedRaw: [String: [[String: Any]]] = [:]
    private static var cachedCollections: [String: [NuvioCollection]] = [:]
    private static var cachedLastPulledIds: [String: Set<String>] = [:]
    private static var _activeProfileId: String?

    static var activeProfileId: String? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return _activeProfileId
    }

    static func setActiveProfile(_ profileId: String?) {
        cacheLock.lock()
        guard _activeProfileId != profileId else {
            cacheLock.unlock()
            return
        }
        _activeProfileId = profileId
        cacheLock.unlock()
        postChangedNotification()
    }

    private static func postChangedNotification() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: changedNotification, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: changedNotification, object: nil)
            }
        }
    }

    private static var storageKey: String {
        storageKey(for: activeProfileId)
    }

    private static func storageKey(for profileId: String?) -> String {
        guard let id = profileId, !id.isEmpty else { return baseKey }
        return "\(baseKey).\(id)"
    }

    private static var lastPulledIdsStorageKey: String {
        lastPulledIdsStorageKey(for: activeProfileId)
    }

    private static func lastPulledIdsStorageKey(for profileId: String?) -> String {
        guard let id = profileId, !id.isEmpty else { return lastPulledIdsKey }
        return "\(lastPulledIdsKey).\(id)"
    }

    private static func readData(forKey key: String) -> Data? {
        if let data = LargePayloadStore.read(key: key, directory: storageDirectoryName) {
            return data
        }
        guard let legacy = UserDefaults.standard.data(forKey: key) else { return nil }
        if LargePayloadStore.write(legacy, key: key, directory: storageDirectoryName) {
            UserDefaults.standard.removeObject(forKey: key)
        }
        return legacy
    }

    @discardableResult
    private static func writeData(_ data: Data, forKey key: String) -> Bool {
        let written = LargePayloadStore.write(data, key: key, directory: storageDirectoryName)
        // Removing a key that is not there still posts `UserDefaults.didChangeNotification`.
        if written, UserDefaults.standard.object(forKey: key) != nil {
            UserDefaults.standard.removeObject(forKey: key)
        }
        return written
    }

    /// Collection ids present in the last successful account pull. Used when
    /// pushing a local edit so remote-only collections (created on Android
    /// after this device last synced) are not wiped, while intentional deletes
    /// of previously-pulled ids still go through.
    static func lastPulledCollectionIds() -> Set<String> {
        cacheLock.lock()
        let key = lastPulledIdsStorageKey
        if let cached = cachedLastPulledIds[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        guard let data = readData(forKey: key),
              let ids = try? JSONDecoder().decode([String].self, from: data) else {
            cacheLock.lock()
            cachedLastPulledIds[key] = []
            cacheLock.unlock()
            return []
        }
        let set = Set(ids)
        cacheLock.lock()
        cachedLastPulledIds[key] = set
        cacheLock.unlock()
        return set
    }

    private static func rememberPulledIds(_ ids: [String]) {
        let key = lastPulledIdsStorageKey
        cacheLock.lock()
        cachedLastPulledIds[key] = Set(ids)
        cacheLock.unlock()
        guard let data = try? JSONEncoder().encode(ids) else { return }
        _ = writeData(data, forKey: key)
    }

    /// Decode one collection at a time so a single bad row cannot drop the rest.
    static func collections() -> [NuvioCollection] {
        cacheLock.lock()
        defer { cacheLock.unlock() }

        let key = storageKey
        if let cached = cachedCollections[key] {
            return cached
        }

        let rows = rawCollections()
        let result = rows.compactMap { row -> NuvioCollection? in
            guard let data = try? JSONSerialization.data(withJSONObject: row) else { return nil }
            do {
                return try JSONDecoder().decode(NuvioCollection.self, from: data)
            } catch {
                let id = row["id"] as? String ?? "?"
                let title = row["title"] as? String ?? "?"
                print("CollectionsStore: skip undecodable collection id=\(id) title=\(title): \(error)")
                return nil
            }
        }
        cachedCollections[key] = result
        return result
    }

    /// Replaces the cache with the account's blob. Raw data is stored as-is so
    /// fields tvOS doesn't model yet survive round-trips of the app version.
    /// Accepts the blob when at least one collection decodes (or the array is
    /// empty); a single corrupt row no longer blocks the whole apply.
    static func applyRemote(_ json: Data) {
        guard let rows = parseCollectionsArray(from: json) else {
            print("CollectionsStore.applyRemote: payload is not a JSON array (\(json.count) bytes)")
            return
        }

        let decoded = rows.compactMap { row -> NuvioCollection? in
            guard let data = try? JSONSerialization.data(withJSONObject: row) else { return nil }
            return try? JSONDecoder().decode(NuvioCollection.self, from: data)
        }
        if !rows.isEmpty && decoded.isEmpty {
            return
        }

        cacheLock.lock()
        let key = storageKey
        if collections() == decoded {
            cacheLock.unlock()
            rememberPulledIds(decoded.map(\.id))
            return
        }

        // Prefer re-encoded raw rows so a double-encoded string input is stored cleanly.
        let storeData = (try? JSONSerialization.data(withJSONObject: rows)) ?? json
        _ = writeData(storeData, forKey: key)
        cachedRaw[key] = rows
        cachedCollections[key] = decoded
        cacheLock.unlock()
        rememberPulledIds(decoded.map(\.id))
        postChangedNotification()
    }

    /// Posted after a local edit (create/pin/delete/add-source) so the sync
    /// manager pushes the new blob to the account; object is the raw
    /// `[[String: Any]]` collections array. User info carries the profile that
    /// owned the edit so delayed delivery cannot adopt a newly active profile.
    static let locallyEditedNotification = Notification.Name("nuvio.tv.collections.locallyEdited")
    static let editedProfileIdUserInfoKey = "profileId"

    /// The stored blob as untyped JSON dictionaries. Local edits mutate these
    /// dicts instead of the typed models so fields only the Android app knows
    /// (view modes, tile shapes, TMDB sources, …) survive the round-trip.
    static func rawCollections() -> [[String: Any]] {
        cacheLock.lock()
        defer { cacheLock.unlock() }

        let key = storageKey
        if let cached = cachedRaw[key] {
            return cached
        }

        guard let data = readData(forKey: key) else {
            cachedRaw[key] = []
            return []
        }
        guard let rows = parseCollectionsArray(from: data) else {
            LargePayloadStore.remove(key: key, directory: storageDirectoryName)
            cachedRaw[key] = []
            return []
        }
        let streamingMigration = migrateStreamingServicesTemplate(in: rows)
        let studiosMigration = migrateStudiosFranchisesTemplate(in: streamingMigration.rows)
        let genresMigration = migrateDiscoverGenresTemplate(in: studiosMigration.rows)
        let asianMigration = migrateAsianFilmAndSeriesTemplate(in: genresMigration.rows)
        if (streamingMigration.changed || studiosMigration.changed || genresMigration.changed || asianMigration.changed),
           let migratedData = try? JSONSerialization.data(withJSONObject: asianMigration.rows) {
            _ = writeData(migratedData, forKey: key)
        }
        cachedRaw[key] = asianMigration.rows
        return asianMigration.rows
    }

    /// Keeps previously added Streaming Services collections in sync with
    /// one-time template additions while preserving later user customization.
    private static func migrateStreamingServicesTemplate(
        in rows: [[String: Any]]
    ) -> (rows: [[String: Any]], changed: Bool) {
        var migrated = rows
        var changed = false

        for collectionIndex in migrated.indices {
            var collection = migrated[collectionIndex]
            let version = (collection["templateVersion"] as? NSNumber)?.intValue
                ?? (collection["templateVersion"] as? Int)
                ?? 0
            guard version < 6,
                  var folders = collection["folders"] as? [[String: Any]],
                  folders.contains(where: {
                      ($0["presentationStyle"] as? String)?.uppercased() == "STREAMING_SERVICE"
                  }) else { continue }

            if version < 2 {
                for folderIndex in folders.indices {
                    guard (folders[folderIndex]["presentationStyle"] as? String)?.uppercased()
                        == "STREAMING_SERVICE" else { continue }
                    var sources = (folders[folderIndex]["sources"] as? [[String: Any]]) ?? []
                    let titles = Set(sources.compactMap { $0["title"] as? String })

                    if !titles.contains("Recent Movies"),
                       var recentMovies = sources.first(where: {
                           ($0["provider"] as? String)?.lowercased() == "tmdb"
                               && ($0["mediaType"] as? String)?.lowercased() == "movie"
                       }) {
                        recentMovies["title"] = "Recent Movies"
                        recentMovies["sortBy"] = "primary_release_date.desc"
                        sources.append(recentMovies)
                    }

                    if !titles.contains("Recent Shows"),
                       var recentShows = sources.first(where: {
                           ($0["provider"] as? String)?.lowercased() == "tmdb"
                               && ["tv", "series", "show"].contains(
                                   ($0["mediaType"] as? String)?.lowercased() ?? ""
                               )
                       }) {
                        recentShows["title"] = "Recent Shows"
                        recentShows["sortBy"] = "first_air_date.desc"
                        sources.append(recentShows)
                    }
                    folders[folderIndex]["sources"] = sources
                }
            }

            let hasCrunchyroll = folders.contains { isCrunchyrollStreamingServiceFolder($0) }
            if !hasCrunchyroll {
                folders.append(crunchyrollStreamingServiceFolder())
            }
            if version < 4 {
                for folderIndex in folders.indices
                where isCrunchyrollStreamingServiceFolder(folders[folderIndex]) {
                    folders[folderIndex]["coverImageUrl"] = crunchyrollLogoURL
                    folders[folderIndex]["titleLogoUrl"] = crunchyrollLogoURL
                }
            }
            if version < 6 {
                for folderIndex in folders.indices {
                    let title = folders[folderIndex]["title"] as? String ?? ""
                    if let backdropPath = streamingServiceBackdropPath(for: title) {
                        folders[folderIndex]["heroBackdropUrl"] = studioTemplateImageURL(
                            backdropPath,
                            width: "w1280"
                        )
                    }
                }
            }

            collection["templateID"] = "streaming-services"
            collection["templateVersion"] = 6
            collection["folders"] = folders
            migrated[collectionIndex] = collection
            changed = true
        }
        return (migrated, changed)
    }

    private static let crunchyrollLogoURL =
        "https://upload.wikimedia.org/wikipedia/commons/0/08/Crunchyroll_Logo.png"

    private static func streamingServiceBackdropPath(for title: String) -> String? {
        switch title.lowercased() {
        case "netflix": return "/aVvRQJ2Ckhlym4uh0YGc166CUoP.jpg"
        case "prime video", "amazon prime video": return "/JYgqp8g2kI3SEus9XBDSHukfBN.jpg"
        case "disney+", "disney plus": return "/14QbnygCuTO0vl7CAFmPf1fgZfV.jpg"
        case "max", "hbo max": return "/577eXC8wFQT0eUrJcgznSiFPRmk.jpg"
        case "apple tv+", "apple tv plus": return "/uTWhbLc7Bj4qNSdW3ZvZKL8cOHv.jpg"
        case "hulu": return "/q3pCsNvJ7CmdJUz2sJEEUY3pOPC.jpg"
        case "paramount+", "paramount plus": return "/zQCOimbHIq5BrLHThidw2bThZem.jpg"
        case "peacock": return "/obtdxPgmfykYwVnvuYXC5f2xKlQ.jpg"
        case "crunchyroll": return "/1RgPyOhN4DRs225BGTlHJqCudII.jpg"
        default: return nil
        }
    }

    private static func isCrunchyrollStreamingServiceFolder(_ folder: [String: Any]) -> Bool {
        if (folder["title"] as? String)?.caseInsensitiveCompare("Crunchyroll") == .orderedSame {
            return true
        }
        let sources = folder["sources"] as? [[String: Any]] ?? []
        return sources.contains { source in
            let filters = source["filters"] as? [String: Any]
            return (filters?["withWatchProviders"] as? String) == "283"
                || (filters?["withWatchProviders"] as? NSNumber)?.intValue == 283
        }
    }

    private static func crunchyrollStreamingServiceFolder() -> [String: Any] {
        let filters: [String: Any] = [
            "withWatchProviders": "283",
            "watchRegion": "US"
        ]
        return [
            "id": UUID().uuidString,
            "title": "Crunchyroll",
            "coverImageUrl": crunchyrollLogoURL,
            "titleLogoUrl": crunchyrollLogoURL,
            "presentationStyle": "STREAMING_SERVICE",
            "tileShape": "LANDSCAPE",
            "hideTitle": true,
            "focusGifEnabled": false,
            "sources": [
                [
                    "provider": "tmdb",
                    "tmdbSourceType": "DISCOVER",
                    "title": "Movies • Popular",
                    "mediaType": "movie",
                    "sortBy": "popularity.desc",
                    "filters": filters
                ],
                [
                    "provider": "tmdb",
                    "tmdbSourceType": "DISCOVER",
                    "title": "Series • Popular",
                    "mediaType": "tv",
                    "sortBy": "popularity.desc",
                    "filters": filters
                ],
                [
                    "provider": "tmdb",
                    "tmdbSourceType": "DISCOVER",
                    "title": "Recent Movies",
                    "mediaType": "movie",
                    "sortBy": "primary_release_date.desc",
                    "filters": filters
                ],
                [
                    "provider": "tmdb",
                    "tmdbSourceType": "DISCOVER",
                    "title": "Recent Shows",
                    "mediaType": "tv",
                    "sortBy": "first_air_date.desc",
                    "filters": filters
                ]
            ]
        ]
    }

    private struct StudioTemplateConfiguration {
        let logoPath: String
        let backdropPath: String
        let movieSourceType: String
        let movieID: Int?
        let seriesSourceType: String
        let seriesID: Int?
        let filters: [String: Any]?
    }

    /// Upgrades the first Studios & Franchises template to the cinematic,
    /// four-catalog presentation without requiring users to recreate it.
    private static func migrateStudiosFranchisesTemplate(
        in rows: [[String: Any]]
    ) -> (rows: [[String: Any]], changed: Bool) {
        var migrated = rows
        var changed = false

        for collectionIndex in migrated.indices {
            var collection = migrated[collectionIndex]
            let version = (collection["templateVersion"] as? NSNumber)?.intValue
                ?? (collection["templateVersion"] as? Int)
                ?? 0
            let templateID = (collection["templateID"] as? String)?.lowercased()
            let title = collection["title"] as? String
            let isStudiosTemplate = templateID == "studios-franchises"
                || title?.caseInsensitiveCompare("Studios & Franchises") == .orderedSame
            guard isStudiosTemplate,
                  version < 3,
                  var folders = collection["folders"] as? [[String: Any]] else { continue }

            if version < 2 {
                for folderIndex in folders.indices {
                    let folderTitle = folders[folderIndex]["title"] as? String ?? ""
                    guard let configuration = studioTemplateConfiguration(for: folderTitle) else { continue }
                    let logoURL = studioTemplateImageURL(configuration.logoPath, width: "w500")

                    folders[folderIndex]["coverImageUrl"] = logoURL
                    folders[folderIndex]["titleLogoUrl"] = logoURL
                    folders[folderIndex]["heroBackdropUrl"] = studioTemplateImageURL(
                        configuration.backdropPath,
                        width: "w1280"
                    )
                    folders[folderIndex]["presentationStyle"] = "STUDIO_FRANCHISE"
                    folders[folderIndex]["tileShape"] = "LANDSCAPE"
                    folders[folderIndex]["hideTitle"] = true
                    folders[folderIndex]["focusGifEnabled"] = false
                    folders[folderIndex]["sources"] = studioTemplateCatalogSources(configuration)
                }
            }
            if version < 3 {
                folders.removeAll { folder in
                    let title = folder["title"] as? String ?? ""
                    return title.caseInsensitiveCompare("Harry Potter") == .orderedSame
                        || title.caseInsensitiveCompare("Wizarding World") == .orderedSame
                }
            }

            collection["templateID"] = "studios-franchises"
            collection["templateVersion"] = 3
            collection["viewMode"] = "ROWS"
            collection["showAllTab"] = false
            collection["folders"] = folders
            migrated[collectionIndex] = collection
            changed = true
        }
        return (migrated, changed)
    }

    private static func studioTemplateConfiguration(
        for title: String
    ) -> StudioTemplateConfiguration? {
        let company: (Int, String, String)?
        switch title.lowercased() {
        case "a24":
            company = (41077, "/1ZXsGaFPgrgS6ZZGS37AqD5uU12.png", "/wjwMC7u3xWKkrronolBqsIy4L0L.jpg")
        case "pixar":
            company = (3, "/1TjvGVDMYsj6JBxOAkUHpPEwLf7.png", "/8sSKdEmlmqF4kJUd28SqthXC4yZ.jpg")
        case "warner bros.", "warner bros":
            company = (174, "/zhD3hhtKB5qyv7ZeL4uLpNxgMVU.png", "/cu3lhUReOdqFAo5K1jesoftwiBj.jpg")
        case "universal", "universal pictures":
            company = (33, "/8lvHyhjr8oUKOOy2dKXoALWKdp0.png", "/sSIzzVhhLfgLKVBcAUv0X6cLYz9.jpg")
        case "marvel", "marvel studios":
            company = (420, "/hUzeosd33nzE5MCNsZxCGEKTXaQ.png", "/qeQJx07rK2xm8SD2sJxFKhE7gs0.jpg")
        case "dc", "dc entertainment":
            company = (9993, "/2Tc1P3Ac8M479naPp1kYT3izLS5.png", "/rWYtghaUJSDvQm4jmXiCPXBHUdQ.jpg")
        case "hbo":
            return StudioTemplateConfiguration(
                logoPath: "/tuomPhY2UtuPTqqFnKMVHvSb724.png",
                backdropPath: "/577eXC8wFQT0eUrJcgznSiFPRmk.jpg",
                movieSourceType: "COMPANY",
                movieID: 3268,
                seriesSourceType: "NETWORK",
                seriesID: 49,
                filters: nil
            )
        default:
            company = nil
        }

        guard let company else { return nil }
        return StudioTemplateConfiguration(
            logoPath: company.1,
            backdropPath: company.2,
            movieSourceType: "COMPANY",
            movieID: company.0,
            seriesSourceType: "COMPANY",
            seriesID: company.0,
            filters: nil
        )
    }

    private static func studioTemplateCatalogSources(
        _ configuration: StudioTemplateConfiguration
    ) -> [[String: Any]] {
        [
            studioTemplateSource(
                title: "Movies • Popular",
                sourceType: configuration.movieSourceType,
                id: configuration.movieID,
                mediaType: "movie",
                sortBy: "popularity.desc",
                filters: configuration.filters
            ),
            studioTemplateSource(
                title: "Series • Popular",
                sourceType: configuration.seriesSourceType,
                id: configuration.seriesID,
                mediaType: "tv",
                sortBy: "popularity.desc",
                filters: configuration.filters
            ),
            studioTemplateSource(
                title: "Recent Movies",
                sourceType: configuration.movieSourceType,
                id: configuration.movieID,
                mediaType: "movie",
                sortBy: "primary_release_date.desc",
                filters: configuration.filters
            ),
            studioTemplateSource(
                title: "Recent Shows",
                sourceType: configuration.seriesSourceType,
                id: configuration.seriesID,
                mediaType: "tv",
                sortBy: "first_air_date.desc",
                filters: configuration.filters
            )
        ]
    }

    private static func studioTemplateSource(
        title: String,
        sourceType: String,
        id: Int?,
        mediaType: String,
        sortBy: String,
        filters: [String: Any]?
    ) -> [String: Any] {
        var source: [String: Any] = [
            "provider": "tmdb",
            "tmdbSourceType": sourceType,
            "title": title,
            "mediaType": mediaType,
            "sortBy": sortBy
        ]
        if let id { source["tmdbId"] = id }
        if let filters { source["filters"] = filters }
        return source
    }

    private static func studioTemplateImageURL(_ path: String, width: String) -> String {
        "https://image.tmdb.org/t/p/\(width)\(path)"
    }

    /// Keeps existing Discover by Genre templates in sync with backdrop and
    /// four-catalog additions while leaving later user edits alone.
    private static func migrateDiscoverGenresTemplate(
        in rows: [[String: Any]]
    ) -> (rows: [[String: Any]], changed: Bool) {
        var migrated = rows
        var changed = false

        for collectionIndex in migrated.indices {
            var collection = migrated[collectionIndex]
            let version = (collection["templateVersion"] as? NSNumber)?.intValue
                ?? (collection["templateVersion"] as? Int)
                ?? 0
            let templateID = (collection["templateID"] as? String)?.lowercased()
            let title = collection["title"] as? String
            let isGenreTemplate = templateID == "discover-genres"
                || title?.caseInsensitiveCompare("Discover by Genre") == .orderedSame
            guard isGenreTemplate,
                  version < 3,
                  var folders = collection["folders"] as? [[String: Any]] else { continue }

            if version < 2 {
                for folderIndex in folders.indices {
                    let folderTitle = folders[folderIndex]["title"] as? String ?? ""
                    guard let backdropPath = discoverGenreBackdropPath(for: folderTitle) else { continue }
                    folders[folderIndex]["heroBackdropUrl"] = studioTemplateImageURL(
                        backdropPath,
                        width: "w1280"
                    )
                }
            }

            if version < 3 {
                for folderIndex in folders.indices {
                    let folderTitle = folders[folderIndex]["title"] as? String ?? ""
                    var sources = folders[folderIndex]["sources"] as? [[String: Any]] ?? []

                    if !sources.contains(where: { ($0["mediaType"] as? String)?.lowercased() == "tv" }),
                       let keyword = discoverGenreSeriesKeyword(for: folderTitle) {
                        sources.append([
                            "provider": "tmdb",
                            "tmdbSourceType": "DISCOVER",
                            "title": "Series • Popular",
                            "mediaType": "tv",
                            "sortBy": "popularity.desc",
                            "filters": ["withKeywords": keyword]
                        ])
                    }

                    let titles = Set(sources.compactMap { $0["title"] as? String })
                    if !titles.contains("Recent Movies"),
                       var recentMovies = sources.first(where: {
                           ($0["mediaType"] as? String)?.lowercased() == "movie"
                       }) {
                        recentMovies["title"] = "Recent Movies"
                        recentMovies["sortBy"] = "primary_release_date.desc"
                        sources.append(recentMovies)
                    }
                    if !titles.contains("Recent Shows"),
                       var recentShows = sources.first(where: {
                           ($0["mediaType"] as? String)?.lowercased() == "tv"
                       }) {
                        recentShows["title"] = "Recent Shows"
                        recentShows["sortBy"] = "first_air_date.desc"
                        sources.append(recentShows)
                    }
                    folders[folderIndex]["sources"] = sources
                }
            }

            collection["templateID"] = "discover-genres"
            collection["templateVersion"] = 3
            collection["folders"] = folders
            migrated[collectionIndex] = collection
            changed = true
        }
        return (migrated, changed)
    }

    private static func discoverGenreSeriesKeyword(for title: String) -> String? {
        switch title.lowercased() {
        case "horror": return "315058"
        case "romance": return "9840"
        default: return nil
        }
    }

    private static func discoverGenreBackdropPath(for title: String) -> String? {
        switch title.lowercased() {
        case "action & adventure": return "/sSIzzVhhLfgLKVBcAUv0X6cLYz9.jpg"
        case "animation": return "/1RgPyOhN4DRs225BGTlHJqCudII.jpg"
        case "comedy": return "/xWBiXclrRmTggQHMRsIn84YHavs.jpg"
        case "crime": return "/qO55CD8tgVL1T4WKn6zYFFiD6lL.jpg"
        case "documentary": return "/eCP3PAiu442zkJWczdLdvALePNK.jpg"
        case "drama": return "/Af907x5h9W1wVis8XrSd7ynTWuy.jpg"
        case "family": return "/kxQiIJ4gVcD3K6o14MJ72p5yRcE.jpg"
        case "horror": return "/rZfmzpixLKLR3Hg2u0WgC7XLFl8.jpg"
        case "mystery & thriller": return "/flxau5Iu7bChQHsESqvGZ3FQRaI.jpg"
        case "romance": return "/1oKLEA9JOhvaBwLpqjROisvWMy7.jpg"
        case "sci-fi & fantasy": return "/qeQJx07rK2xm8SD2sJxFKhE7gs0.jpg"
        case "war & history": return "/cu3lhUReOdqFAo5K1jesoftwiBj.jpg"
        default: return nil
        }
    }

    /// Keeps existing Asian Film & Series templates synchronized with template versioning.
    private static func migrateAsianFilmAndSeriesTemplate(
        in rows: [[String: Any]]
    ) -> (rows: [[String: Any]], changed: Bool) {
        var migrated = rows
        var changed = false

        for collectionIndex in migrated.indices {
            var collection = migrated[collectionIndex]
            let version = (collection["templateVersion"] as? NSNumber)?.intValue
                ?? (collection["templateVersion"] as? Int)
                ?? 0
            let templateID = (collection["templateID"] as? String)?.lowercased()
            let title = collection["title"] as? String
            let isAsianTemplate = templateID == "asian-film-series"
                || title?.caseInsensitiveCompare("Asian Film & Series") == .orderedSame
                || title?.caseInsensitiveCompare("Asian Film and Series") == .orderedSame
            guard isAsianTemplate,
                  version < 1,
                  let folders = collection["folders"] as? [[String: Any]] else { continue }

            collection["templateID"] = "asian-film-series"
            collection["templateVersion"] = 1
            collection["folders"] = folders
            migrated[collectionIndex] = collection
            changed = true
        }
        return (migrated, changed)
    }

    /// Accepts a JSON array, or a JSON string that itself encodes an array
    /// (double-encoded blobs some backends have returned).
    private static func parseCollectionsArray(from data: Data) -> [[String: Any]]? {
        let object = try? JSONSerialization.jsonObject(with: data)
        if let array = object as? [[String: Any]] {
            return array
        }
        if let text = object as? String,
           let inner = text.data(using: .utf8),
           let array = (try? JSONSerialization.jsonObject(with: inner)) as? [[String: Any]] {
            return array
        }
        return nil
    }

    /// Persists a local edit and asks the sync manager to push it.
    /// Accepts partial decode (same as applyRemote) so one odd row does not
    /// block saving the rest of the list.
    /// Returns false when nothing was saved.
    @discardableResult
    static func saveLocalEdit(_ raw: [[String: Any]]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: raw) else { return false }
        let decoded = raw.compactMap { row -> NuvioCollection? in
            guard let item = try? JSONSerialization.data(withJSONObject: row) else { return nil }
            return try? JSONDecoder().decode(NuvioCollection.self, from: item)
        }
        guard raw.isEmpty || !decoded.isEmpty else {
            print("CollectionsStore.saveLocalEdit: refused — no decodable collections")
            return false
        }
        cacheLock.lock()
        let key = storageKey
        _ = writeData(data, forKey: key)
        cachedRaw[key] = raw
        cachedCollections[key] = decoded
        let editedProfileId = activeProfileId ?? ""
        cacheLock.unlock()
        postChangedNotification()
        if Thread.isMainThread {
            NotificationCenter.default.post(
                name: locallyEditedNotification, object: raw,
                userInfo: [editedProfileIdUserInfoKey: editedProfileId]
            )
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: locallyEditedNotification, object: raw,
                    userInfo: [editedProfileIdUserInfoKey: editedProfileId]
                )
            }
        }
        return true
    }

    /// Merge a local edit into the latest remote blob.
    /// - Local rows win on the same id (edits / creates on this device).
    /// - Remote-only rows are kept unless their id was known from the last pull
    ///   and is missing locally (intentional delete on this device).
    static func mergeLocalEdit(
        local: [[String: Any]],
        remote: [[String: Any]],
        previouslyPulledIds: Set<String>
    ) -> [[String: Any]] {
        let localIds = Set(local.compactMap { $0["id"] as? String })
        let intentionalDeletes = previouslyPulledIds.subtracting(localIds)

        var byId: [String: [String: Any]] = [:]
        var order: [String] = []

        for row in remote {
            guard let id = row["id"] as? String, !id.isEmpty else { continue }
            if intentionalDeletes.contains(id) { continue }
            byId[id] = row
            order.append(id)
        }
        for row in local {
            guard let id = row["id"] as? String, !id.isEmpty else { continue }
            if byId[id] == nil { order.append(id) }
            byId[id] = row
        }

        let merged = order.compactMap { byId[$0] }
        return merged
    }

    /// Deletes one profile's collections, leaving every other profile alone.
    static func eraseProfile(_ profileId: String) {
        let key = storageKey(for: profileId)
        let lastPulledKey = lastPulledIdsStorageKey(for: profileId)
        cacheLock.lock()
        cachedRaw.removeValue(forKey: key)
        cachedCollections.removeValue(forKey: key)
        cachedLastPulledIds.removeValue(forKey: lastPulledKey)
        cacheLock.unlock()
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: lastPulledKey)
        LargePayloadStore.remove(key: key, directory: storageDirectoryName)
        LargePayloadStore.remove(key: lastPulledKey, directory: storageDirectoryName)
        postChangedNotification()
    }

    /// Deletes every profile's collections on sign-out.
    static func eraseAllProfiles() {
        cacheLock.lock()
        cachedRaw.removeAll()
        cachedCollections.removeAll()
        cachedLastPulledIds.removeAll()
        cacheLock.unlock()
        let defaults = UserDefaults.standard
        defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(baseKey) || $0.hasPrefix(lastPulledIdsKey) }
            .forEach { defaults.removeObject(forKey: $0) }
        LargePayloadStore.removeDirectory(storageDirectoryName)
        postChangedNotification()
    }
}

struct WatchedPlaybackCompletionUpload: Codable, Equatable, Sendable, Identifiable {
    let completionID: String
    /// Raw `TraktWatchProgressSource` provider value.
    let provider: String
    /// Stable provider account identity captured when playback completed. Never a token.
    let accountID: String?
    /// Compact immutable identity/title snapshot used for retries after catalog enrichment.
    let meta: NuvioMeta
    let season: Int?
    let episode: Int?
    let watchedAt: Date

    var id: String { "\(provider):\(completionID)" }

    init(
        completionID: String,
        provider: TraktWatchProgressSource,
        accountID: String?,
        meta: NuvioMeta,
        season: Int?,
        episode: Int?,
        watchedAt: Date
    ) {
        self.completionID = completionID
        self.provider = provider.rawValue
        self.accountID = accountID
        self.meta = Self.compactMetaSnapshot(meta)
        self.season = season
        self.episode = episode
        self.watchedAt = watchedAt
    }

    private static func compactMetaSnapshot(_ meta: NuvioMeta) -> NuvioMeta {
        NuvioMeta(
            id: meta.id,
            name: meta.name,
            imdbId: meta.imdbId,
            tmdbId: meta.tmdbId,
            type: meta.canonicalType,
            year: meta.year
        )
    }
}

/// A durable library-only mark or unmark waiting for one provider account.
/// Unlike playback completions, this event must not change resume history.
struct WatchedLibraryMutationUpload: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let provider: String
    let accountID: String?
    let profileID: String?
    let meta: NuvioMeta
    let season: Int?
    let episode: Int?
    let episodes: [Int]
    let isWatched: Bool
    let isPrimaryTarget: Bool
    let changedAt: Date
    var attemptCount: Int
    var nextAttemptAt: Date?

    private enum CodingKeys: String, CodingKey {
        case id, provider, accountID, profileID, meta, season, episode, episodes
        case isWatched, isPrimaryTarget, changedAt, attemptCount, nextAttemptAt
    }

    init(
        id: String = UUID().uuidString,
        provider: TraktWatchProgressSource,
        accountID: String?,
        profileID: String?,
        meta: NuvioMeta,
        season: Int?,
        episode: Int?,
        episodes: [Int] = [],
        isWatched: Bool,
        isPrimaryTarget: Bool = false,
        changedAt: Date = Date(),
        attemptCount: Int = 0,
        nextAttemptAt: Date? = nil
    ) {
        self.id = id
        self.provider = provider.rawValue
        self.accountID = accountID
        self.profileID = profileID
        self.meta = WatchedStore.playbackCompletionMetaSnapshot(meta)
        self.season = season
        self.episode = episode
        self.episodes = Array(Set(episodes)).sorted()
        self.isWatched = isWatched
        self.isPrimaryTarget = isPrimaryTarget
        self.changedAt = changedAt
        self.attemptCount = attemptCount
        self.nextAttemptAt = nextAttemptAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        provider = try container.decode(String.self, forKey: .provider)
        accountID = try container.decodeIfPresent(String.self, forKey: .accountID)
        profileID = try container.decodeIfPresent(String.self, forKey: .profileID)
        meta = try container.decode(NuvioMeta.self, forKey: .meta)
        season = try container.decodeIfPresent(Int.self, forKey: .season)
        episode = try container.decodeIfPresent(Int.self, forKey: .episode)
        episodes = try container.decodeIfPresent([Int].self, forKey: .episodes) ?? []
        isWatched = try container.decode(Bool.self, forKey: .isWatched)
        isPrimaryTarget = try container.decodeIfPresent(Bool.self, forKey: .isPrimaryTarget) ?? false
        changedAt = try container.decode(Date.self, forKey: .changedAt)
        attemptCount = try container.decodeIfPresent(Int.self, forKey: .attemptCount) ?? 0
        nextAttemptAt = try container.decodeIfPresent(Date.self, forKey: .nextAttemptAt)
    }

    func affects(_ item: WatchedStoreItem) -> Bool {
        guard WatchedStore.sameContent(meta, item.meta), season == item.season else { return false }
        if !episodes.isEmpty { return item.episode.map(episodes.contains) ?? false }
        if let episode { return item.episode == episode }
        return item.episode == nil
    }

    func overlaps(_ other: WatchedLibraryMutationUpload) -> Bool {
        guard WatchedStore.sameContent(meta, other.meta) else { return false }
        let coversTitle = season == nil && episode == nil && episodes.isEmpty
        let otherCoversTitle = other.season == nil && other.episode == nil && other.episodes.isEmpty
        if coversTitle || otherCoversTitle { return true }
        guard season == other.season else { return false }
        let coversSeason = episode == nil && episodes.isEmpty
        let otherCoversSeason = other.episode == nil && other.episodes.isEmpty
        if coversSeason || otherCoversSeason { return true }
        let left = Set(episodes.isEmpty ? episode.map { [$0] } ?? [] : episodes)
        let right = Set(other.episodes.isEmpty ? other.episode.map { [$0] } ?? [] : other.episodes)
        return !left.isDisjoint(with: right)
    }
}

struct WatchedLibraryMutationTarget: Equatable, Sendable {
    let provider: TraktWatchProgressSource
    let accountID: String?
}

struct WatchedLibraryMutationContext: Equatable, Sendable {
    let librarySource: TraktLibrarySourceMode
    let profileID: String?
    let targets: [WatchedLibraryMutationTarget]
}

struct WatchedStoreItem: Identifiable, Codable, Equatable, Sendable {
    var id: String {
        if let season, let episode {
            return "\(meta.canonicalType):\(meta.id):s\(season)e\(episode)"
        }
        return "\(meta.canonicalType):\(meta.id)"
    }
    let meta: NuvioMeta
    let watchedAt: Date
    /// Which episode this entry marks; nil for movies and whole-title marks.
    let season: Int?
    let episode: Int?

    /// Which backends have this mark, as `TraktWatchProgressSource` raw values.
    ///
    /// The store is one shared list, but each backend keeps its own account, and
    /// a mark made under one is deliberately not pushed to the others. Without
    /// recording who confirmed a row, switching the selected source shows the
    /// union — a title watched only in Nuvio Sync keeps its checkmark under
    /// Simkl, which is not what either account says.
    ///
    /// A title can genuinely be watched in more than one place, so this is a set
    /// rather than a single owner. Empty means "not yet attributed": rows written
    /// before this existed, which ``migrateSourcesIfNeeded()`` backfills and
    /// which stay visible everywhere until it does.
    var sources: Set<String>
    /// Provider-local completion counts. Older watched rows have no count
    /// payload and are interpreted as one watch for each attributed source.
    var watchCountsBySource: [String: Int]
    /// Account bindings for accepted provider marks. Missing bindings identify
    /// legacy rows that have not yet been confirmed by an authenticated pull.
    var sourceAccountIDsBySource: [String: String]
    /// Provider-specific change times prevent an older in-flight pull from
    /// undoing a newer mark or unmark after its upload has been acknowledged.
    var sourceChangedAtBySource: [String: Date]
    /// Last confirmed/local desired watched state per provider. `false` entries
    /// act as provider-scoped deletion tombstones until a later full pull confirms.
    var sourceStateBySource: [String: Bool]
    /// Idempotency key for the latest playback completion counted per provider.
    var lastCountedPlaybackIDsBySource: [String: String]
    /// Durable provider upload events. Kept with the watched row so each event
    /// and its local count are committed by the same atomic watched-file write.
    var pendingPlaybackCompletions: [WatchedPlaybackCompletionUpload]
    /// Durable user-initiated library changes. These are intentionally separate
    /// from playback completions so they never alter Continue Watching state.
    var pendingLibraryMutations: [WatchedLibraryMutationUpload]
    /// Preserves the legacy union behavior for rows whose original owner was
    /// never recorded. Library views remain strict and do not treat this flag as
    /// evidence that a selected provider contains the mark.
    var legacyUnattributed: Bool

    enum CodingKeys: String, CodingKey {
        case meta, watchedAt, season, episode, sources, watchCountsBySource, sourceAccountIDsBySource
        case sourceChangedAtBySource, sourceStateBySource, lastCountedPlaybackIDsBySource
        case pendingPlaybackCompletions, pendingLibraryMutations, legacyUnattributed
    }

    init(
        meta: NuvioMeta,
        watchedAt: Date,
        season: Int? = nil,
        episode: Int? = nil,
        sources: Set<String> = [],
        watchCountsBySource: [String: Int] = [:],
        sourceAccountIDsBySource: [String: String] = [:],
        sourceChangedAtBySource: [String: Date] = [:],
        sourceStateBySource: [String: Bool] = [:],
        lastCountedPlaybackIDsBySource: [String: String] = [:],
        pendingPlaybackCompletions: [WatchedPlaybackCompletionUpload] = [],
        pendingLibraryMutations: [WatchedLibraryMutationUpload] = [],
        legacyUnattributed: Bool? = nil
    ) {
        self.meta = meta
        self.watchedAt = watchedAt
        self.season = season
        self.episode = episode
        self.sources = sources
        self.watchCountsBySource = watchCountsBySource
        self.sourceAccountIDsBySource = sourceAccountIDsBySource
        self.sourceChangedAtBySource = sourceChangedAtBySource
        self.sourceStateBySource = sourceStateBySource
        self.lastCountedPlaybackIDsBySource = lastCountedPlaybackIDsBySource
        self.pendingPlaybackCompletions = pendingPlaybackCompletions
        self.pendingLibraryMutations = pendingLibraryMutations
        self.legacyUnattributed = legacyUnattributed
            ?? (sources.isEmpty && pendingPlaybackCompletions.isEmpty && pendingLibraryMutations.isEmpty)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        meta = try container.decode(NuvioMeta.self, forKey: .meta)
        watchedAt = try container.decode(Date.self, forKey: .watchedAt)
        season = try container.decodeIfPresent(Int.self, forKey: .season)
        episode = try container.decodeIfPresent(Int.self, forKey: .episode)
        sources = try container.decodeIfPresent(Set<String>.self, forKey: .sources) ?? []
        watchCountsBySource = try container.decodeIfPresent([String: Int].self, forKey: .watchCountsBySource) ?? [:]
        sourceAccountIDsBySource = try container.decodeIfPresent(
            [String: String].self,
            forKey: .sourceAccountIDsBySource
        ) ?? [:]
        sourceChangedAtBySource = try container.decodeIfPresent(
            [String: Date].self,
            forKey: .sourceChangedAtBySource
        ) ?? [:]
        sourceStateBySource = try container.decodeIfPresent(
            [String: Bool].self,
            forKey: .sourceStateBySource
        ) ?? [:]
        lastCountedPlaybackIDsBySource = try container.decodeIfPresent(
            [String: String].self,
            forKey: .lastCountedPlaybackIDsBySource
        ) ?? [:]
        pendingPlaybackCompletions = try container.decodeIfPresent(
            [WatchedPlaybackCompletionUpload].self,
            forKey: .pendingPlaybackCompletions
        ) ?? []
        pendingLibraryMutations = try container.decodeIfPresent(
            [WatchedLibraryMutationUpload].self,
            forKey: .pendingLibraryMutations
        ) ?? []
        legacyUnattributed = try container.decodeIfPresent(Bool.self, forKey: .legacyUnattributed)
            ?? (sources.isEmpty && pendingPlaybackCompletions.isEmpty && pendingLibraryMutations.isEmpty)
    }

    /// Visible when the active source confirmed it, or when nothing has attributed
    /// it yet — an unattributed row is not evidence that the source *lacks* it.
    func isVisible(under source: TraktWatchProgressSource) -> Bool {
        if legacyUnattributed { return true }
        guard !sources.isEmpty else {
            return pendingPlaybackCompletions.isEmpty && pendingLibraryMutations.isEmpty
        }
        return sources.contains { $0.caseInsensitiveCompare(source.rawValue) == .orderedSame }
    }

    func adding(
        source: TraktWatchProgressSource,
        accountID: String? = nil,
        changedAt: Date? = nil
    ) -> WatchedStoreItem {
        var accountBindings = sourceAccountIDsBySource
        if let accountID { accountBindings[source.rawValue] = accountID }
        var changedAtBySource = sourceChangedAtBySource
        if let changedAt { changedAtBySource[source.rawValue] = changedAt }
        else if changedAtBySource[source.rawValue] == nil { changedAtBySource[source.rawValue] = watchedAt }
        var stateBySource = sourceStateBySource
        stateBySource[source.rawValue] = true
        return WatchedStoreItem(
            meta: meta,
            watchedAt: watchedAt,
            season: season,
            episode: episode,
            sources: sources.union([source.rawValue]),
            watchCountsBySource: watchCountsBySource,
            sourceAccountIDsBySource: accountBindings,
            sourceChangedAtBySource: changedAtBySource,
            sourceStateBySource: stateBySource,
            lastCountedPlaybackIDsBySource: lastCountedPlaybackIDsBySource,
            pendingPlaybackCompletions: pendingPlaybackCompletions,
            pendingLibraryMutations: pendingLibraryMutations,
            legacyUnattributed: legacyUnattributed
        )
    }

    func removing(source: TraktWatchProgressSource) -> WatchedStoreItem {
        var copy = self
        copy.sources = Set(copy.sources.filter { $0.caseInsensitiveCompare(source.rawValue) != .orderedSame })
        copy.watchCountsBySource = copy.watchCountsBySource.filter {
            $0.key.caseInsensitiveCompare(source.rawValue) != .orderedSame
        }
        copy.lastCountedPlaybackIDsBySource = copy.lastCountedPlaybackIDsBySource.filter {
            $0.key.caseInsensitiveCompare(source.rawValue) != .orderedSame
        }
        copy.sourceAccountIDsBySource = copy.sourceAccountIDsBySource.filter {
            $0.key.caseInsensitiveCompare(source.rawValue) != .orderedSame
        }
        copy.sourceChangedAtBySource = copy.sourceChangedAtBySource.filter {
            $0.key.caseInsensitiveCompare(source.rawValue) != .orderedSame
        }
        copy.sourceStateBySource = copy.sourceStateBySource.filter {
            $0.key.caseInsensitiveCompare(source.rawValue) != .orderedSame
        }
        return copy
    }

    func isLibraryVisible(
        under source: TraktWatchProgressSource,
        accountID: String? = nil
    ) -> Bool {
        guard sources.contains(where: { $0.caseInsensitiveCompare(source.rawValue) == .orderedSame }) else {
            return false
        }
        guard let accountID else { return true }
        let storedAccountID = sourceAccountIDsBySource.first {
            $0.key.caseInsensitiveCompare(source.rawValue) == .orderedSame
        }?.value
        return storedAccountID == accountID
    }
}

/// File storage for payloads that must never reach `UserDefaults`.
///
/// tvOS aborts the process outright on an oversized preferences write —
/// `__CFPREFERENCES_HAS_DETECTED_THIS_APP_TRYING_TO_STORE_TOO_MUCH_DATA__`,
/// a `SIGABRT` with nothing to catch. Anything holding a `NuvioMeta` per row
/// reaches megabytes on a real account and must live in a file instead.
///
/// Uses verified Application Support storage with a Caches fallback. There is
/// deliberately no `UserDefaults`
/// tier — falling back to preferences is the crash this exists to prevent, and
/// every caller is a cache or a store that can survive a failed write.
enum LargePayloadStore {
    /// Newest wins rather than preferred-tier-wins: when Application Support
    /// turns unwritable the stale file there usually can't be deleted either,
    /// and it would shadow the fresh Caches copy forever.
    static func read(key: String, directory: String) -> Data? {
        urls(key: key, directory: directory)
            .compactMap { url -> (Data, Date)? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                if data.isEmpty {
                    try? FileManager.default.removeItem(at: url)
                    return nil
                }
                let modifiedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                return (data, modifiedAt)
            }
            .max { $0.1 < $1.1 }?
            .0
    }

    /// Returns whether the payload reached durable storage. Callers that also
    /// hold a legacy `UserDefaults` copy should clear it only on `true`.
    @discardableResult
    static func write(_ data: Data, key: String, directory: String) -> Bool {
        for url in urls(key: key, directory: directory) {
            do {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try data.write(to: url, options: [.atomic])
                // A stale copy on the other tier would outrank this one on the
                // next read if it happened to carry a newer timestamp.
                removeAll(key: key, directory: directory, except: url)
                return true
            } catch {
                continue
            }
        }
        print("Nuvio large payload write failed for \(key)")
        return false
    }

    static func remove(key: String, directory: String) {
        removeAll(key: key, directory: directory, except: nil)
    }

    /// Every key stored in `directory`, on either tier.
    static func keys(directory: String) -> Set<String> {
        var keys = Set<String>()
        for base in [applicationSupportBase, cachesBase] {
            guard let url = base?.appendingPathComponent(directory, isDirectory: true),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { continue }
            for name in names {
                if let key = key(forFileName: name) { keys.insert(key) }
            }
        }
        return keys
    }

    /// Reverses `fileName(forKey:)`.
    private static func key(forFileName name: String) -> String? {
        guard name.hasSuffix(".json") else { return nil }
        var encoded = String(name.dropLast(5))
            .replacingOccurrences(of: "_", with: "/")
            .replacingOccurrences(of: "-", with: "+")
        while encoded.count % 4 != 0 { encoded += "=" }
        guard let data = Data(base64Encoded: encoded) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func removeDirectory(_ directory: String) {
        for base in [applicationSupportBase, cachesBase] {
            guard let url = base?.appendingPathComponent(directory, isDirectory: true) else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Purges legacy oversized preferences from standard and all known profile suites
    /// at launch before SwiftUI view bindings run.
    static func purgeAllKnownPreferences() {
        purgeLegacyOversizedPreferences(in: .standard)
        let profileIds = ["guest", "default", "1", "2", "3", "4", "5", "6"]
        for id in profileIds {
            if let suite = UserDefaults(suiteName: "nuvio.tv.profile.settings.\(id)") {
                purgeLegacyOversizedPreferences(in: suite)
            }
        }
    }

    /// Purges legacy oversized blobs and unbounded preference keys from UserDefaults
    /// to keep domains well under tvOS preferences IPC size limits and prevent
    /// __CFPREFERENCES_HAS_DETECTED_THIS_APP_TRYING_TO_STORE_TOO_MUCH_DATA__ aborts.
    static func purgeLegacyOversizedPreferences(in store: UserDefaults = .standard) {
        let legacyKeys = [
            "nuvio.tv.settings.layout.homeCatalogTitles",
            "nuvio.tv.settings.integrations.jellyfinLibraryIndex",
            "nuvio.tv.settings.integrations.smbLibraryIndex",
            "nuvio.tv.remoteProgress.localCheckpoints.v1",
            "nuvio.tv.avatarCatalog.v1",
            "nuvio.watched.v1",
            "nuvio.library.v1",
            "nuvio.episodeResume.v1",
            "nuvio.continueWatching.v1",
            "nuvio.simkl.all",
            "nuvio.simkl.history",
            "nuvio.simkl.activities",
            "nuvio.simkl.playbacks"
        ]
        // Removing an absent key still tells every observer of the store that it changed.
        for key in legacyKeys where store.object(forKey: key) != nil {
            store.removeObject(forKey: key)
        }
        let legacyPrefixes = [
            "nuvio.tv.bingeGroup.",
            "nuvio.tv.lastStreamQuality.",
            "nuvio.tv.lastPlaybackStream.",
            "nuvio.watched.v1.",
            "nuvio.library.v1.",
            "nuvio.episodeResume.v1."
        ]
        let dict = store.dictionaryRepresentation()
        for key in dict.keys {
            if legacyPrefixes.contains(where: { key.hasPrefix($0) }) {
                store.removeObject(forKey: key)
            }
        }
    }

    private static func removeAll(key: String, directory: String, except keep: URL?) {
        for url in urls(key: key, directory: directory) where url != keep {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Preferred tier first.
    private static func urls(key: String, directory: String) -> [URL] {
        [applicationSupportBase, cachesBase].compactMap { base in
            base?
                .appendingPathComponent(directory, isDirectory: true)
                .appendingPathComponent(fileName(forKey: key), isDirectory: false)
        }
    }

    private static var applicationSupportBase: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    private static var cachesBase: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Nuvio", isDirectory: true)
    }

    /// Base64 so a profile-scoped key with `/` or `.` can't escape the
    /// directory or collide. Same encoding ``WatchedStore`` uses.
    private static func fileName(forKey key: String) -> String {
        Data(key.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
            + ".json"
    }
}

/// File-backed storage for the profile's Home catalog layout payloads.
/// Legacy UserDefaults values are removed only after a durable file copy exists.
enum HomeCatalogPayloadStore {
    static let durableBackupKey = "nuvio.tv.homeCatalogLayout.durableBackup.v1"
    static let maxDurableBackupBytes = 24 * 1024

    private static let directoryName = "homeCatalogSettings"
    private static let snapshotKeyPrefix = "homeCatalogSnapshot_"
    private static let payloadKeys = [
        SettingsKey.homeCatalogOrder,
        SettingsKey.homeCatalogSyncedOrder,
        SettingsKey.homeCatalogDisabled,
        SettingsKey.homeCollectionDisabled,
        SettingsKey.homeCatalogCustomTitles,
        SettingsKey.homeCatalogExplicitEnabled,
        SettingsKey.homeCatalogDeleted,
        SettingsKey.homeCatalogAddonManifestOrder
    ]
    /// Priority-ordered keys mirrored into the size-capped UserDefaults backup.
    /// Excludes derived manifest ordering so user layout always fits first.
    private static let durableBackupKeys = [
        SettingsKey.homeCatalogOrder,
        SettingsKey.homeCatalogDisabled,
        SettingsKey.homeCollectionDisabled,
        SettingsKey.homeCatalogExplicitEnabled,
        SettingsKey.homeCatalogDeleted,
        SettingsKey.homeCatalogSyncedOrder,
        SettingsKey.homeCatalogCustomTitles
    ]
    private struct Snapshot: Codable {
        var values: [String: Data] = [:]
    }

    private static let lock = NSRecursiveLock()
    private static var snapshots: [String: Snapshot] = [:]
    private static var customTitlesByProfile: [String: [String: String]] = [:]

    static func resetInMemoryCacheForTesting() {
        lock.lock()
        snapshots.removeAll()
        customTitlesByProfile.removeAll()
        lock.unlock()
    }

    static func data(
        forKey key: String,
        in settings: UserDefaults = ProfileSettings.current,
        profileID: String? = nil
    ) -> Data? {
        var legacyToRemove: String?
        var scopeForInvalidation: String?
        var resolvedScope = ""
        var backupToPersist: Data?
        var shouldPersistBackup = false
        let result: Data? = {
            lock.lock()
            defer { lock.unlock() }

            let scope = profileScope(in: settings, profileID: profileID)
            resolvedScope = scope
            let loaded = loadSnapshot(for: scope, in: settings)
            var snapshot = loaded.snapshot
            let stored = snapshot.values[key]
            if let legacy = settings.data(forKey: key) {
                if stored != legacy {
                    snapshot.values[key] = legacy
                    if writeSnapshot(snapshot, for: scope) {
                        legacyToRemove = key
                        scopeForInvalidation = scope
                        backupToPersist = encodeDurableBackup(from: snapshot)
                        shouldPersistBackup = true
                    }
                    return legacy
                }
                legacyToRemove = key
                backupToPersist = encodeDurableBackup(from: snapshot)
                shouldPersistBackup = true
                return legacy
            }

            if let backfill = loaded.backupToBackfill {
                backupToPersist = backfill
                shouldPersistBackup = true
            }
            return stored
        }()

        if let keyToRemove = legacyToRemove {
            settings.removeObject(forKey: keyToRemove)
            if let scope = scopeForInvalidation {
                lock.lock()
                invalidateCustomTitlesCache(for: keyToRemove, scope: scope)
                lock.unlock()
            }
        }
        if shouldPersistBackup {
            persistDurableBackup(backupToPersist, for: resolvedScope, in: settings)
        }
        return result
    }

    /// Returns true when the value is already durable or the new bytes reached disk.
    @discardableResult
    static func write(
        _ data: Data,
        forKey key: String,
        in settings: UserDefaults = ProfileSettings.current,
        profileID: String? = nil
    ) -> Bool {
        let (success, shouldRemove, scope, backupToPersist, shouldPersistBackup) = { () -> (Bool, Bool, String, Data?, Bool) in
            lock.lock()
            defer { lock.unlock() }

            let scope = profileScope(in: settings, profileID: profileID)
            let loaded = loadSnapshot(for: scope, in: settings)
            var snapshot = loaded.snapshot
            let legacy = settings.data(forKey: key)
            if snapshot.values[key] == data, (legacy == nil || legacy == data) {
                return (true, legacy != nil, scope, loaded.backupToBackfill, loaded.backupToBackfill != nil)
            }

            snapshot.values[key] = data
            guard writeSnapshot(snapshot, for: scope) else { return (false, false, scope, nil, false) }
            invalidateCustomTitlesCache(for: key, scope: scope)
            return (true, true, scope, encodeDurableBackup(from: snapshot), true)
        }()

        if shouldRemove {
            settings.removeObject(forKey: key)
        }
        if shouldPersistBackup {
            persistDurableBackup(backupToPersist, for: scope, in: settings)
        }
        return success
    }

    /// Writes related catalog blobs as one atomic file replacement.
    @discardableResult
    static func writeBatch(
        _ values: [String: Data],
        in settings: UserDefaults = ProfileSettings.current,
        profileID: String? = nil
    ) -> Bool {
        let (success, keysToRemove, scope, backupToPersist, shouldPersistBackup) = { () -> (Bool, [String], String, Data?, Bool) in
            lock.lock()
            defer { lock.unlock() }

            let scope = profileScope(in: settings, profileID: profileID)
            let loaded = loadSnapshot(for: scope, in: settings)
            var snapshot = loaded.snapshot
            let didChange = values.contains { entry in
                let legacy = settings.data(forKey: entry.key)
                return snapshot.values[entry.key] != entry.value
                    || (legacy != nil && legacy != entry.value)
            }
            if didChange {
                for (key, value) in values {
                    snapshot.values[key] = value
                }
                guard writeSnapshot(snapshot, for: scope) else { return (false, [], scope, nil, false) }
            }

            for key in values.keys {
                invalidateCustomTitlesCache(for: key, scope: scope)
            }
            let backup = didChange ? encodeDurableBackup(from: snapshot) : loaded.backupToBackfill
            let persistBackup = didChange || loaded.backupToBackfill != nil
            return (true, Array(values.keys), scope, backup, persistBackup)
        }()

        if success {
            for key in keysToRemove {
                settings.removeObject(forKey: key)
            }
            if shouldPersistBackup {
                persistDurableBackup(backupToPersist, for: scope, in: settings)
            }
        }
        return success
    }

    static func remove(
        forKey key: String,
        in settings: UserDefaults = ProfileSettings.current,
        profileID: String? = nil
    ) {
        let (shouldRemoveLegacy, scope, backupToPersist, shouldPersistBackup) = { () -> (Bool, String, Data?, Bool) in
            lock.lock()
            defer { lock.unlock() }

            let scope = profileScope(in: settings, profileID: profileID)
            let loaded = loadSnapshot(for: scope, in: settings)
            var snapshot = loaded.snapshot
            let didRemove = snapshot.values.removeValue(forKey: key) != nil
            if didRemove, !writeSnapshot(snapshot, for: scope) {
                return (false, scope, nil, false)
            }
            invalidateCustomTitlesCache(for: key, scope: scope)
            let backup = didRemove ? encodeDurableBackup(from: snapshot) : loaded.backupToBackfill
            let persistBackup = didRemove || loaded.backupToBackfill != nil
            return (true, scope, backup, persistBackup)
        }()

        if shouldRemoveLegacy {
            settings.removeObject(forKey: key)
        }
        if shouldPersistBackup {
            persistDurableBackup(backupToPersist, for: scope, in: settings)
        }
    }

    @discardableResult
    static func migrateLegacyPreferences(in settings: UserDefaults, profileID: String? = nil) -> Bool {
        let (success, keysToClean, scope, backupToPersist, shouldPersistBackup) = { () -> (Bool, [String], String, Data?, Bool) in
            lock.lock()
            defer { lock.unlock() }

            let scope = profileScope(in: settings, profileID: profileID)
            let loaded = loadSnapshot(for: scope, in: settings)
            var snapshot = loaded.snapshot
            var migratedKeys: [String] = []
            var didChange = false
            for key in payloadKeys where settings.data(forKey: key) != nil {
                if let legacy = settings.data(forKey: key), snapshot.values[key] != legacy {
                    snapshot.values[key] = legacy
                    didChange = true
                }
                migratedKeys.append(key)
            }

            guard !migratedKeys.isEmpty else {
                return (true, [], scope, loaded.backupToBackfill, loaded.backupToBackfill != nil)
            }
            let hasFileCopy = migratedKeys.allSatisfy { snapshot.values[$0] != nil }
            guard hasFileCopy else { return (false, [], scope, nil, false) }
            if didChange && !writeSnapshot(snapshot, for: scope) { return (false, [], scope, nil, false) }
            for key in migratedKeys {
                invalidateCustomTitlesCache(for: key, scope: scope)
            }
            return (true, migratedKeys, scope, encodeDurableBackup(from: snapshot), true)
        }()

        if success {
            for key in keysToClean {
                settings.removeObject(forKey: key)
            }
            if shouldPersistBackup {
                persistDurableBackup(backupToPersist, for: scope, in: settings)
            }
        }
        return success
    }

    static func migrateAllKnownPreferences() -> Bool {
        var succeeded = migrateLegacyPreferences(in: .standard)
        for profileID in ["guest", "default", "1", "2", "3", "4", "5", "6"] {
            guard let suite = UserDefaults(suiteName: "nuvio.tv.profile.settings.\(profileID)") else { continue }
            if !migrateLegacyPreferences(in: suite, profileID: profileID) {
                succeeded = false
            }
        }
        return succeeded
    }

    static func removeAll(in settings: UserDefaults, profileID: String? = nil) {
        lock.lock()
        let scope = profileScope(in: settings, profileID: profileID)
        LargePayloadStore.remove(key: snapshotKey(for: scope), directory: directoryName)
        snapshots[scope] = Snapshot()
        customTitlesByProfile.removeValue(forKey: scope)
        lock.unlock()

        settings.removeObject(forKey: durableBackupStorageKey(for: scope, in: settings))
        for key in payloadKeys {
            settings.removeObject(forKey: key)
        }
    }

    static func customCatalogTitles(
        in settings: UserDefaults = ProfileSettings.current,
        profileID: String? = nil
    ) -> [String: String] {
        lock.lock()
        defer { lock.unlock() }

        let scope = profileScope(in: settings, profileID: profileID)
        if let cached = customTitlesByProfile[scope] { return cached }
        let titles: [String: String]
        if let data = self.data(forKey: SettingsKey.homeCatalogCustomTitles, in: settings, profileID: profileID),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            titles = decoded
        } else {
            titles = [:]
        }
        customTitlesByProfile[scope] = titles
        return titles
    }

    private static func loadSnapshot(
        for scope: String,
        in settings: UserDefaults
    ) -> (snapshot: Snapshot, backupToBackfill: Data?) {
        if let cached = snapshots[scope] { return (cached, nil) }

        let fileSnapshot = LargePayloadStore.read(key: snapshotKey(for: scope), directory: directoryName)
            .flatMap { try? PropertyListDecoder().decode(Snapshot.self, from: $0) }
        let storageKey = durableBackupStorageKey(for: scope, in: settings)
        let backupSnapshot = settings.data(forKey: storageKey)
            .flatMap { try? PropertyListDecoder().decode(Snapshot.self, from: $0) }

        if var file = fileSnapshot {
            if let backup = backupSnapshot {
                var didRestoreAny = false
                for (key, value) in backup.values where file.values[key] == nil {
                    file.values[key] = value
                    didRestoreAny = true
                }
                if didRestoreAny {
                    _ = writeSnapshot(file, for: scope)
                }
                snapshots[scope] = file
                return (file, nil)
            }
            snapshots[scope] = file
            return (file, encodeDurableBackup(from: file))
        }

        if let backup = backupSnapshot {
            snapshots[scope] = backup
            _ = writeSnapshot(backup, for: scope)
            return (backup, nil)
        }

        let empty = Snapshot()
        snapshots[scope] = empty
        return (empty, nil)
    }

    private static func durableBackupStorageKey(for scope: String, in settings: UserDefaults) -> String {
        if settings === UserDefaults.standard && scope != "standard" {
            return "\(durableBackupKey).\(scope)"
        }
        return durableBackupKey
    }

    private static func encodeDurableBackup(from snapshot: Snapshot) -> Data? {
        var durable = Snapshot()
        var bestEncoded: Data?
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary

        for key in durableBackupKeys {
            guard let value = snapshot.values[key],
                  value.count <= maxDurableBackupBytes else { continue }
            var candidate = durable
            candidate.values[key] = value
            guard let encoded = try? encoder.encode(candidate),
                  encoded.count <= maxDurableBackupBytes else { continue }
            durable = candidate
            bestEncoded = encoded
        }
        return durable.values.isEmpty ? nil : bestEncoded
    }

    private static func persistDurableBackup(
        _ backupData: Data?,
        for scope: String,
        in settings: UserDefaults
    ) {
        let storageKey = durableBackupStorageKey(for: scope, in: settings)
        if settings.data(forKey: storageKey) == backupData { return }
        if let backupData {
            settings.set(backupData, forKey: storageKey)
        } else {
            settings.removeObject(forKey: storageKey)
        }
    }

    private static func writeSnapshot(_ snapshot: Snapshot, for scope: String) -> Bool {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(snapshot),
              LargePayloadStore.write(data, key: snapshotKey(for: scope), directory: directoryName) else {
            return false
        }
        snapshots[scope] = snapshot
        return true
    }

    private static func snapshotKey(for scope: String) -> String {
        snapshotKeyPrefix + scope
    }

    private static func profileScope(in settings: UserDefaults, profileID: String?) -> String {
        if let id = profileID, !id.isEmpty { return "profile:\(id)" }
        if settings === UserDefaults.standard { return "standard" }
        if let id = settings.string(forKey: "nuvio.tv.profile.settings.profileID"), !id.isEmpty {
            return "profile:\(id)"
        }
        if let id = ProfileSettings.activeProfileID, !id.isEmpty { return "profile:\(id)" }
        return "profile:default"
    }

    private static func invalidateCustomTitlesCache(for key: String, scope: String) {
        guard key == SettingsKey.homeCatalogCustomTitles else { return }
        customTitlesByProfile.removeValue(forKey: scope)
    }
}

/// An in-memory, pre-indexed lookup snapshot for watched history.
/// Precalculates hash sets and dictionaries so UI elements (like `WatchedCheckmarkBadge`)
/// can query watched status in O(1) time with 0 JSON decodes and 0 disk I/O.
struct WatchedSnapshot {
    private typealias CountsBySource = [String: Int]
    private typealias CountsByEpisode = [String: CountsBySource]

    private struct SeriesTitleCountEntry {
        let year: Int?
        var countsByEpisode: CountsByEpisode
    }

    let source: TraktWatchProgressSource
    let visibleItems: [WatchedStoreItem]
    private let additionalVisibleSources: Set<TraktWatchProgressSource>

    /// Keyed by "\(type)|\(identityKey)" so series and movies with overlapping IDs cannot collide.
    let wholeTitleIdentityKeysByType: [String: Set<String>]
    /// Set of all catalog title keys (e.g. "series\u{1f}imdb:tt1234567")
    let wholeTitleCatalogIdentityKeys: Set<String>
    /// Whole title meta IDs (lowercased) keyed by normalized type: [type: Set<metaId.lowercased()>]
    let wholeTitleMetaIdsByType: [String: Set<String>]
    /// Series year entries keyed by normalized title: [normalizedTitle: [year: Int?]]
    let wholeTitleSeriesByNormalizedTitle: [String: [Int?]]

    /// Episode keys ("\(season):\(episode)") keyed by "\(type)|\(identityKey)"
    let episodeKeysByIdentityKey: [String: Set<String>]
    /// Episode keys keyed by meta ID (lowercased): [metaId.lowercased(): Set<"season:episode">]
    let episodeKeysByMetaId: [String: Set<String>]
    /// Episode keys grouped by normalized series title and year
    let episodeKeysBySeriesTitle: [String: [(year: Int?, keys: Set<String>)]]

    /// Episode watch timestamps keyed by "\(type)|\(identityKey)": [typeKey: ["\(season):\(episode)": Date]]
    let episodeWatchedDatesByIdentityKey: [String: [String: Date]]
    /// Episode watch timestamps keyed by lowercased metaId: [metaId.lowercased(): ["\(season):\(episode)": Date]]
    let episodeWatchedDatesByMetaId: [String: [String: Date]]
    /// Whole title watch timestamps keyed by "\(type)|\(identityKey)": [typeKey: Date]
    let wholeTitleWatchedDatesByIdentityKey: [String: Date]
    /// Whole title watch timestamps keyed by lowercased metaId: [metaId.lowercased(): Date]
    let wholeTitleWatchedDatesByMetaId: [String: Date]
    /// Provider-local whole-title counts keyed by the same title identities.
    private let wholeTitleCountsByIdentityKey: [String: CountsBySource]
    private let wholeTitleCountsByMetaId: [String: CountsBySource]
    /// Provider-local episode counts indexed by identity, meta id, and title/year.
    private let episodeCountsByIdentityKey: [String: CountsByEpisode]
    private let episodeCountsByMetaId: [String: CountsByEpisode]
    private let episodeCountsBySeriesTitle: [String: [SeriesTitleCountEntry]]

    init(
        items: [WatchedStoreItem],
        source: TraktWatchProgressSource,
        additionalVisibleSources: Set<TraktWatchProgressSource> = [],
        strictSourceOnly: Bool = false,
        libraryAccountID: String? = nil,
        libraryProfileID: String? = nil
    ) {
        self.source = source
        self.additionalVisibleSources = additionalVisibleSources
        var pendingMutationsByIdentity: [String: WatchedLibraryMutationUpload] = [:]
        if strictSourceOnly {
            for event in items.flatMap(\.pendingLibraryMutations) where
                event.provider.caseInsensitiveCompare(source.rawValue) == .orderedSame
                    && event.accountID == libraryAccountID
                    && event.profileID == libraryProfileID
                    && event.isPrimaryTarget {
                let episodes: [Int?]
                if !event.episodes.isEmpty {
                    episodes = event.episodes.map(Optional.some)
                } else {
                    episodes = [event.episode]
                }
                for episode in episodes {
                    for key in WatchedStore.watchedIdentityKeys(
                        metaId: event.meta.id,
                        imdbId: event.meta.imdbId,
                        tmdbId: event.meta.tmdbId,
                        contentType: event.meta.canonicalType,
                        season: event.season,
                        episode: episode
                    ) {
                        if let existing = pendingMutationsByIdentity[key],
                           (existing.changedAt, existing.id) > (event.changedAt, event.id) {
                            continue
                        }
                        pendingMutationsByIdentity[key] = event
                    }
                }
            }
        }
        let visible: [WatchedStoreItem] = items.compactMap { item in
            if strictSourceOnly {
                let identityKeys = WatchedStore.watchedIdentityKeys(
                    metaId: item.meta.id,
                    imdbId: item.meta.imdbId,
                    tmdbId: item.meta.tmdbId,
                    contentType: item.meta.canonicalType,
                    season: item.season,
                    episode: item.episode
                )
                let pendingPrimaryMutation = identityKeys
                    .compactMap { pendingMutationsByIdentity[$0] }
                    .max {
                        if $0.changedAt != $1.changedAt { return $0.changedAt < $1.changedAt }
                        return $0.id < $1.id
                    }
                if let pendingPrimaryMutation {
                    guard pendingPrimaryMutation.isWatched else { return nil }
                    var optimistic = item
                    optimistic.sources.insert(source.rawValue)
                    optimistic.watchCountsBySource[source.rawValue] = max(
                        1,
                        optimistic.watchCountsBySource[source.rawValue] ?? 0
                    )
                    return optimistic
                }
                return item.isLibraryVisible(under: source, accountID: libraryAccountID) ? item : nil
            }
            return item.isVisible(under: source)
                || additionalVisibleSources.contains { item.isVisible(under: $0) }
                ? item
                : nil
        }
        self.visibleItems = visible

        var wholeTitleKeysByType: [String: Set<String>] = [:]
        var wholeTitleCatalogKeys = Set<String>()
        var metaIdsByType: [String: Set<String>] = [:]
        var seriesByNormalizedTitle: [String: [Int?]] = [:]

        var epByIdentity: [String: Set<String>] = [:]
        var epByMetaId: [String: Set<String>] = [:]
        var epBySeriesTitle: [String: [(year: Int?, keys: Set<String>)]] = [:]

        var epDatesByIdentity: [String: [String: Date]] = [:]
        var epDatesByMetaId: [String: [String: Date]] = [:]
        var wholeTitleDatesByIdentity: [String: Date] = [:]
        var wholeTitleDatesByMetaId: [String: Date] = [:]
        var wholeTitleCountsByIdentity: [String: CountsBySource] = [:]
        var wholeTitleCountsByMetaId: [String: CountsBySource] = [:]
        var epCountsByIdentity: [String: CountsByEpisode] = [:]
        var epCountsByMetaId: [String: CountsByEpisode] = [:]
        var epCountsBySeriesTitle: [String: [SeriesTitleCountEntry]] = [:]

        for item in visible {
            let isEpisode = item.season != nil && item.episode != nil
            let type = isEpisode ? "series" : WatchedStore.normalizedType(item.meta.canonicalType)
            let sourceCounts = Self.countsBySource(for: item, activeSource: source)

            if !isEpisode {
                let contentKeys = WatchedStore.contentIdentityKeys(for: item.meta)
                for key in contentKeys {
                    let typeKey = "\(type)|\(key)"
                    Self.mergeCounts(sourceCounts, into: &wholeTitleCountsByIdentity[typeKey, default: [:]])
                    wholeTitleKeysByType[type, default: []].insert(typeKey)
                    if let existing = wholeTitleDatesByIdentity[typeKey] {
                        if item.watchedAt > existing {
                            wholeTitleDatesByIdentity[typeKey] = item.watchedAt
                        }
                    } else {
                        wholeTitleDatesByIdentity[typeKey] = item.watchedAt
                    }
                }
                wholeTitleCatalogKeys.formUnion(WatchedStore.catalogTitleIdentityKeys(for: item.meta))

                let lowerId = item.meta.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !lowerId.isEmpty {
                    Self.mergeCounts(
                        sourceCounts,
                        into: &wholeTitleCountsByMetaId["\(type)|\(lowerId)", default: [:]]
                    )
                    metaIdsByType[type, default: []].insert(lowerId)
                    if let existing = wholeTitleDatesByMetaId[lowerId] {
                        if item.watchedAt > existing {
                            wholeTitleDatesByMetaId[lowerId] = item.watchedAt
                        }
                    } else {
                        wholeTitleDatesByMetaId[lowerId] = item.watchedAt
                    }
                }

                if type == "series" {
                    let normTitle = WatchedStore.normalizedCatalogTitle(item.meta.name)
                    if !normTitle.isEmpty {
                        seriesByNormalizedTitle[normTitle, default: []].append(item.meta.year)
                    }
                }
            } else if let season = item.season, let episode = item.episode {
                let epKey = "\(season):\(episode)"
                let lowerId = item.meta.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !lowerId.isEmpty {
                    Self.mergeEpisodeCounts(
                        sourceCounts,
                        for: epKey,
                        into: &epCountsByMetaId["\(type)|\(lowerId)", default: [:]]
                    )
                    epByMetaId[lowerId, default: []].insert(epKey)
                    if let existing = epDatesByMetaId[lowerId]?[epKey] {
                        if item.watchedAt > existing {
                            epDatesByMetaId[lowerId, default: [:]][epKey] = item.watchedAt
                        }
                    } else {
                        epDatesByMetaId[lowerId, default: [:]][epKey] = item.watchedAt
                    }
                }

                let contentKeys = WatchedStore.contentIdentityKeys(for: item.meta)
                for key in contentKeys {
                    let typeKey = "\(type)|\(key)"
                    Self.mergeEpisodeCounts(
                        sourceCounts,
                        for: epKey,
                        into: &epCountsByIdentity[typeKey, default: [:]]
                    )
                    epByIdentity[typeKey, default: []].insert(epKey)
                    if let existing = epDatesByIdentity[typeKey]?[epKey] {
                        if item.watchedAt > existing {
                            epDatesByIdentity[typeKey, default: [:]][epKey] = item.watchedAt
                        }
                    } else {
                        epDatesByIdentity[typeKey, default: [:]][epKey] = item.watchedAt
                    }
                }

                if type == "series" {
                    let normTitle = WatchedStore.normalizedCatalogTitle(item.meta.name)
                    if !normTitle.isEmpty {
                        let year = item.meta.year
                        if var existing = epBySeriesTitle[normTitle] {
                            if let idx = existing.firstIndex(where: { $0.year == year }) {
                                existing[idx].keys.insert(epKey)
                            } else {
                                existing.append((year: year, keys: [epKey]))
                            }
                            epBySeriesTitle[normTitle] = existing
                        } else {
                            epBySeriesTitle[normTitle] = [(year: year, keys: [epKey])]
                        }

                        if var countEntries = epCountsBySeriesTitle[normTitle],
                           let idx = countEntries.firstIndex(where: { $0.year == year }) {
                            Self.mergeEpisodeCounts(
                                sourceCounts,
                                for: epKey,
                                into: &countEntries[idx].countsByEpisode
                            )
                            epCountsBySeriesTitle[normTitle] = countEntries
                        } else {
                            var countsByEpisode: CountsByEpisode = [:]
                            Self.mergeEpisodeCounts(sourceCounts, for: epKey, into: &countsByEpisode)
                            epCountsBySeriesTitle[normTitle, default: []].append(
                                SeriesTitleCountEntry(year: year, countsByEpisode: countsByEpisode)
                            )
                        }
                    }
                }
            }
        }

        self.wholeTitleIdentityKeysByType = wholeTitleKeysByType
        self.wholeTitleCatalogIdentityKeys = wholeTitleCatalogKeys
        self.wholeTitleMetaIdsByType = metaIdsByType
        self.wholeTitleSeriesByNormalizedTitle = seriesByNormalizedTitle
        self.episodeKeysByIdentityKey = epByIdentity
        self.episodeKeysByMetaId = epByMetaId
        self.episodeKeysBySeriesTitle = epBySeriesTitle

        self.episodeWatchedDatesByIdentityKey = epDatesByIdentity
        self.episodeWatchedDatesByMetaId = epDatesByMetaId
        self.wholeTitleWatchedDatesByIdentityKey = wholeTitleDatesByIdentity
        self.wholeTitleWatchedDatesByMetaId = wholeTitleDatesByMetaId
        self.wholeTitleCountsByIdentityKey = wholeTitleCountsByIdentity
        self.wholeTitleCountsByMetaId = wholeTitleCountsByMetaId
        self.episodeCountsByIdentityKey = epCountsByIdentity
        self.episodeCountsByMetaId = epCountsByMetaId
        self.episodeCountsBySeriesTitle = epCountsBySeriesTitle
    }

    private static func countsBySource(
        for item: WatchedStoreItem,
        activeSource: TraktWatchProgressSource
    ) -> CountsBySource {
        let storedCounts = item.watchCountsBySource.reduce(into: CountsBySource()) { result, entry in
            let key = entry.key.lowercased()
            result[key] = max(result[key] ?? 0, max(1, entry.value))
        }

        if item.legacyUnattributed {
            var result = storedCounts
            let activeKey = activeSource.rawValue.lowercased()
            result[activeKey] = max(1, result[activeKey] ?? 0)
            return result
        }

        var attributedCounts: CountsBySource = [:]
        for attributedSource in item.sources {
            let key = attributedSource.lowercased()
            attributedCounts[key] = max(1, storedCounts[key] ?? 0)
        }
        return attributedCounts
    }

    private static func mergeCounts(_ incoming: CountsBySource, into target: inout CountsBySource) {
        for (sourceKey, count) in incoming {
            target[sourceKey] = max(target[sourceKey] ?? 0, count)
        }
    }

    private static func mergeEpisodeCounts(
        _ incoming: CountsBySource,
        for episodeKey: String,
        into target: inout CountsByEpisode
    ) {
        var counts = target[episodeKey] ?? [:]
        mergeCounts(incoming, into: &counts)
        target[episodeKey] = counts
    }

    private func selectedCount(from counts: CountsBySource) -> Int {
        let activeKey = source.rawValue.lowercased()
        if let count = counts[activeKey] { return count }
        guard additionalVisibleSources.contains(.trakt) else { return 0 }
        return counts[TraktWatchProgressSource.trakt.rawValue.lowercased()] ?? 0
    }

    /// Provider-local count for a whole-title watched mark. Episode-only rows
    /// are intentionally excluded; `catalogWatchCount(meta:)` handles TV.
    func watchCount(meta: NuvioMeta, additionalMeta: NuvioMeta? = nil) -> Int {
        let type = WatchedStore.normalizedType(meta.canonicalType)
        var identityKeys = WatchedStore.contentIdentityKeys(for: meta)
        if let additionalMeta {
            identityKeys.formUnion(WatchedStore.contentIdentityKeys(for: additionalMeta))
        }
        var counts: CountsBySource = [:]
        for key in identityKeys {
            Self.mergeCounts(
                wholeTitleCountsByIdentityKey["\(type)|\(key)"] ?? [:],
                into: &counts
            )
        }
        var metas = [meta]
        if let additionalMeta { metas.append(additionalMeta) }
        for candidate in metas {
            let lowerId = candidate.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            Self.mergeCounts(wholeTitleCountsByMetaId["\(type)|\(lowerId)"] ?? [:], into: &counts)
        }
        return selectedCount(from: counts)
    }

    func episodeWatchCount(meta: NuvioMeta, season: Int, episode: Int) -> Int {
        let type = WatchedStore.normalizedType(meta.canonicalType)
        let episodeKey = "\(season):\(episode)"
        var counts: CountsBySource = [:]
        for key in WatchedStore.contentIdentityKeys(for: meta) {
            Self.mergeCounts(
                episodeCountsByIdentityKey["\(type)|\(key)"]?[episodeKey] ?? [:],
                into: &counts
            )
        }
        let lowerId = meta.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        Self.mergeCounts(episodeCountsByMetaId["\(type)|\(lowerId)"]?[episodeKey] ?? [:], into: &counts)
        return selectedCount(from: counts)
    }

    /// Watch counts for episodes matched by stable ids or the existing
    /// normalized series-title/year fallback used by catalog watched badges.
    func catalogEpisodeWatchCounts(meta: NuvioMeta) -> [String: Int] {
        let type = WatchedStore.normalizedType(meta.canonicalType)
        var countsByEpisode: CountsByEpisode = [:]
        for key in WatchedStore.contentIdentityKeys(for: meta) {
            guard let matched = episodeCountsByIdentityKey["\(type)|\(key)"] else { continue }
            for (episodeKey, counts) in matched {
                Self.mergeEpisodeCounts(counts, for: episodeKey, into: &countsByEpisode)
            }
        }

        if type == "series" {
            let normalizedTitle = WatchedStore.normalizedCatalogTitle(meta.name)
            for entry in episodeCountsBySeriesTitle[normalizedTitle] ?? [] {
                if let targetYear = meta.year, let entryYear = entry.year, targetYear != entryYear {
                    continue
                }
                for (episodeKey, counts) in entry.countsByEpisode {
                    Self.mergeEpisodeCounts(counts, for: episodeKey, into: &countsByEpisode)
                }
            }
        }

        return countsByEpisode.reduce(into: [String: Int]()) { result, entry in
            let count = selectedCount(from: entry.value)
            if count > 0 { result[entry.key] = count }
        }
    }

    /// The catalog badge uses the highest fully watched regular season. A
    /// title-level marker remains a one-watch fallback for compact/legacy rows.
    func catalogWatchCount(meta: NuvioMeta) -> Int {
        guard WatchedStore.normalizedType(meta.canonicalType) == "series" else {
            return watchCount(meta: meta)
        }
        let completedSeasonCount = CatalogWatchedPolicy.completedSeasonWatchCount(
            videos: meta.videos,
            episodeCounts: catalogEpisodeWatchCounts(meta: meta)
        )
        if completedSeasonCount > 0 { return completedSeasonCount }
        return watchCount(meta: meta) > 0 ? 1 : 0
    }

    func contains(metaId: String, type: String) -> Bool {
        let normType = WatchedStore.normalizedType(type)
        let lowerId = metaId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return wholeTitleMetaIdsByType[normType]?.contains(lowerId) ?? false
    }

    func contains(meta: NuvioMeta) -> Bool {
        let type = WatchedStore.normalizedType(meta.canonicalType)
        guard let storedKeys = wholeTitleIdentityKeysByType[type], !storedKeys.isEmpty else {
            return false
        }
        let contentKeys = WatchedStore.contentIdentityKeys(for: meta)
        return contentKeys.contains { storedKeys.contains("\(type)|\($0)") }
    }

    func containsCatalogTitle(meta: NuvioMeta) -> Bool {
        if contains(meta: meta) { return true }
        guard WatchedStore.normalizedType(meta.canonicalType) == "series" else { return false }
        let normTitle = WatchedStore.normalizedCatalogTitle(meta.name)
        guard !normTitle.isEmpty, let years = wholeTitleSeriesByNormalizedTitle[normTitle] else {
            return false
        }
        if let targetYear = meta.year {
            return years.contains { $0 == nil || $0 == targetYear }
        }
        return true
    }

    func containsEpisode(metaId: String, season: Int, episode: Int) -> Bool {
        let lowerId = metaId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return episodeKeysByMetaId[lowerId]?.contains("\(season):\(episode)") ?? false
    }

    func containsEpisode(meta: NuvioMeta, season: Int, episode: Int) -> Bool {
        let type = WatchedStore.normalizedType(meta.canonicalType)
        let targetEpKey = "\(season):\(episode)"
        let contentKeys = WatchedStore.contentIdentityKeys(for: meta)
        return contentKeys.contains { key in
            episodeKeysByIdentityKey["\(type)|\(key)"]?.contains(targetEpKey) ?? false
        }
    }

    func watchedEpisodeKeys(metaId: String) -> Set<String> {
        let lowerId = metaId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return episodeKeysByMetaId[lowerId] ?? []
    }

    func watchedEpisodeKeys(meta: NuvioMeta) -> Set<String> {
        let type = WatchedStore.normalizedType(meta.canonicalType)
        let contentKeys = WatchedStore.contentIdentityKeys(for: meta)
        var result = Set<String>()
        for key in contentKeys {
            if let matched = episodeKeysByIdentityKey["\(type)|\(key)"] {
                result.formUnion(matched)
            }
        }
        return result
    }

    func catalogWatchedEpisodeKeys(meta: NuvioMeta) -> Set<String> {
        var result = watchedEpisodeKeys(meta: meta)
        guard WatchedStore.normalizedType(meta.canonicalType) == "series" else { return result }
        let normTitle = WatchedStore.normalizedCatalogTitle(meta.name)
        guard !normTitle.isEmpty, let seriesEntries = episodeKeysBySeriesTitle[normTitle] else {
            return result
        }
        for entry in seriesEntries {
            if let targetYear = meta.year, let entryYear = entry.year {
                if targetYear == entryYear {
                    result.formUnion(entry.keys)
                }
            } else {
                result.formUnion(entry.keys)
            }
        }
        return result
    }

    /// O(1) in-memory check to quickly determine whether any episodes of a series have watch history.
    func hasWatchedAnyEpisodes(for meta: NuvioMeta) -> Bool {
        let type = WatchedStore.normalizedType(meta.canonicalType)
        let contentKeys = WatchedStore.contentIdentityKeys(for: meta)
        for key in contentKeys {
            if let matched = episodeKeysByIdentityKey["\(type)|\(key)"], !matched.isEmpty {
                return true
            }
        }
        let lowerId = meta.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let matched = episodeKeysByMetaId[lowerId], !matched.isEmpty {
            return true
        }
        guard type == "series" else { return false }
        let normTitle = WatchedStore.normalizedCatalogTitle(meta.name)
        guard !normTitle.isEmpty, let seriesEntries = episodeKeysBySeriesTitle[normTitle] else {
            return false
        }
        for entry in seriesEntries {
            if let targetYear = meta.year, let entryYear = entry.year {
                if targetYear == entryYear && !entry.keys.isEmpty {
                    return true
                }
            } else if !entry.keys.isEmpty {
                return true
            }
        }
        return false
    }

    func watchedAt(metaId: String, season: Int, episode: Int) -> Date? {
        let epKey = "\(season):\(episode)"
        let lowerId = metaId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let date = episodeWatchedDatesByMetaId[lowerId]?[epKey] {
            return date
        }
        if lowerId.hasPrefix("imdb:") {
            let bareId = String(lowerId.dropFirst(5))
            if let date = episodeWatchedDatesByMetaId[bareId]?[epKey] {
                return date
            }
        } else if lowerId.hasPrefix("tt") {
            let prefixedId = "imdb:\(lowerId)"
            if let date = episodeWatchedDatesByMetaId[prefixedId]?[epKey] {
                return date
            }
        }
        let contentKeys = WatchedStore.contentIdentityKeys(metaId: metaId, imdbId: nil, tmdbId: nil)
        for key in contentKeys {
            if let date = episodeWatchedDatesByIdentityKey["series|\(key)"]?[epKey] {
                return date
            }
        }
        return nil
    }

    func watchedAt(meta: NuvioMeta, season: Int, episode: Int) -> Date? {
        let epKey = "\(season):\(episode)"
        let lowerId = meta.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let date = episodeWatchedDatesByMetaId[lowerId]?[epKey] {
            return date
        }
        if lowerId.hasPrefix("imdb:") {
            let bareId = String(lowerId.dropFirst(5))
            if let date = episodeWatchedDatesByMetaId[bareId]?[epKey] {
                return date
            }
        } else if lowerId.hasPrefix("tt") {
            let prefixedId = "imdb:\(lowerId)"
            if let date = episodeWatchedDatesByMetaId[prefixedId]?[epKey] {
                return date
            }
        }
        let type = "series"
        let contentKeys = WatchedStore.contentIdentityKeys(for: meta)
        for key in contentKeys {
            if let date = episodeWatchedDatesByIdentityKey["\(type)|\(key)"]?[epKey] {
                return date
            }
        }
        return nil
    }

    func watchedAt(metaId: String) -> Date? {
        let lowerId = metaId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let date = wholeTitleWatchedDatesByMetaId[lowerId] {
            return date
        }
        if lowerId.hasPrefix("imdb:") {
            let bareId = String(lowerId.dropFirst(5))
            if let date = wholeTitleWatchedDatesByMetaId[bareId] {
                return date
            }
        } else if lowerId.hasPrefix("tt") {
            let prefixedId = "imdb:\(lowerId)"
            if let date = wholeTitleWatchedDatesByMetaId[prefixedId] {
                return date
            }
        }
        let contentKeys = WatchedStore.contentIdentityKeys(metaId: metaId, imdbId: nil, tmdbId: nil)
        for key in contentKeys {
            for type in ["movie", "series"] {
                if let date = wholeTitleWatchedDatesByIdentityKey["\(type)|\(key)"] {
                    return date
                }
            }
        }
        return nil
    }

    func watchedAt(meta: NuvioMeta) -> Date? {
        let type = WatchedStore.normalizedType(meta.canonicalType)
        let lowerId = meta.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let date = wholeTitleWatchedDatesByMetaId[lowerId] {
            return date
        }
        if lowerId.hasPrefix("imdb:") {
            let bareId = String(lowerId.dropFirst(5))
            if let date = wholeTitleWatchedDatesByMetaId[bareId] {
                return date
            }
        } else if lowerId.hasPrefix("tt") {
            let prefixedId = "imdb:\(lowerId)"
            if let date = wholeTitleWatchedDatesByMetaId[prefixedId] {
                return date
            }
        }
        let contentKeys = WatchedStore.contentIdentityKeys(for: meta)
        for key in contentKeys {
            if let date = wholeTitleWatchedDatesByIdentityKey["\(type)|\(key)"] {
                return date
            }
        }
        return nil
    }
}

enum WatchedStore {
    static let changedNotification = Notification.Name("nuvio.tv.watched.changed")
    private(set) static var nuvioSyncChangeGeneration: UInt = 0

    private struct WatchedRowIdentity: Hashable {
        let season: Int?
        let episode: Int?
    }

    private struct LibraryMutationScope: Equatable {
        let season: Int?
        let episode: Int?
        let episodes: [Int]

        var rowIdentities: [WatchedRowIdentity] {
            if !episodes.isEmpty {
                return episodes.sorted().map { WatchedRowIdentity(season: season, episode: $0) }
            }
            return [WatchedRowIdentity(season: season, episode: episode)]
        }

        var anchor: WatchedRowIdentity {
            WatchedRowIdentity(season: season, episode: episode ?? episodes.sorted().first)
        }

        var eventEpisode: Int? {
            guard episodes.isEmpty else { return episode }
            return episode
        }
    }

    struct PlaybackProviderAccountBinding: Hashable, Sendable {
        let provider: String
        let accountID: String
    }

    private static let baseKey = "nuvio.tv.watched.items"
    private static let storageDirectoryName = "WatchedStore"
    private(set) static var activeProfileId: String?

    /// Last durable-storage result, for diagnostics on physical devices where
    /// Application Support writes can fail while Simulator succeeds.
    static private(set) var persistenceDiagnostic = "not attempted"
    /// Deterministic storage-failure seam for atomic watched/outbox regression tests.
    static var failNextPersistenceForTesting = false

    private static let cacheLock = NSRecursiveLock()
    private static var cachedItems: [WatchedStoreItem]?
    private static var cachedKey: String?
    private static var cachedData: Data?
    private static var cachedSnapshot: WatchedSnapshot?
    private struct LibrarySnapshotCacheKey: Hashable {
        let storageKey: String
        let source: TraktWatchProgressSource
        let accountID: String?
    }
    private static var cachedLibrarySnapshots: [LibrarySnapshotCacheKey: WatchedSnapshot] = [:]
    private static var cachedSource: TraktWatchProgressSource?
    private static var cachedTraktHistoryVisibility = false
    private static var cachedAdditionalSources: Set<TraktWatchProgressSource> = []
    private static var cacheGeneration = 0
    @MainActor private static var libraryHistorySyncTasks: [String: Task<Bool, Never>] = [:]

    private struct NuvioWatchedProjection: Equatable {
        let identity: [String]
        let contentID: String
        let contentType: String
        let title: String
        let watchedAt: Date
        let season: Int?
        let episode: Int?
        let hasMark: Bool
        let accountID: String?
        let sourceWatchedAt: Date?
        let watchCount: Int?
        let lastPlaybackID: String?
        let pendingCompletions: [WatchedPlaybackCompletionUpload]
        let pendingLibraryMutationIDs: [String]
    }

    private static func nuvioWatchedProjection(_ items: [WatchedStoreItem]) -> [NuvioWatchedProjection] {
        let source = TraktWatchProgressSource.nuvioSync.rawValue
        return items.compactMap { item in
            let hasMark = item.sources.contains { $0.caseInsensitiveCompare(source) == .orderedSame }
            let count = item.watchCountsBySource.first {
                $0.key.caseInsensitiveCompare(source) == .orderedSame
            }?.value
            let lastID = item.lastCountedPlaybackIDsBySource.first {
                $0.key.caseInsensitiveCompare(source) == .orderedSame
            }?.value
            let completions = item.pendingPlaybackCompletions.filter {
                $0.provider.caseInsensitiveCompare(source) == .orderedSame
            }
            let mutations = item.pendingLibraryMutations.filter {
                $0.provider.caseInsensitiveCompare(source) == .orderedSame
            }
            guard hasMark || !completions.isEmpty || !mutations.isEmpty else { return nil }
            return NuvioWatchedProjection(
                identity: contentIdentityKeys(for: item.meta).sorted(),
                contentID: item.meta.id,
                contentType: item.meta.type,
                title: item.meta.name,
                watchedAt: item.watchedAt,
                season: item.season,
                episode: item.episode,
                hasMark: hasMark,
                accountID: item.sourceAccountIDsBySource.first {
                    $0.key.caseInsensitiveCompare(TraktWatchProgressSource.nuvioSync.rawValue) == .orderedSame
                }?.value,
                sourceWatchedAt: item.sourceChangedAtBySource.first {
                    $0.key.caseInsensitiveCompare(TraktWatchProgressSource.nuvioSync.rawValue) == .orderedSame
                }?.value ?? item.watchedAt,
                watchCount: count,
                lastPlaybackID: lastID,
                pendingCompletions: completions,
                pendingLibraryMutationIDs: mutations.map(\.id).sorted()
            )
        }.sorted {
            let leftIdentity = $0.identity.joined(separator: ",")
            let rightIdentity = $1.identity.joined(separator: ",")
            let left = "\(leftIdentity)|\($0.contentID)|\($0.contentType)|\($0.season ?? -1)|\($0.episode ?? -1)"
            let right = "\(rightIdentity)|\($1.contentID)|\($1.contentType)|\($1.season ?? -1)|\($1.episode ?? -1)"
            return left < right
        }
    }

    private enum PersistenceError: LocalizedError {
        case storageUnavailable(String)
        case verificationFailed

        var errorDescription: String? {
            switch self {
            case .storageUnavailable(let label):
                return "\(label) is unavailable"
            case .verificationFailed:
                return "the saved watched list could not be verified"
            }
        }
    }

    static func setActiveProfile(_ profileId: String?) {
        cacheLock.lock()
        let changed = (activeProfileId != profileId)
        activeProfileId = profileId
        if changed {
            invalidateCacheLocked()
        }
        cacheLock.unlock()

        guard changed else { return }
        warmup(profileId: profileId)
        migrateSourcesIfNeeded()
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    static func invalidateCache() {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        invalidateCacheLocked()
    }

    private static func invalidateCacheLocked() {
        cacheGeneration &+= 1
        cachedItems = nil
        cachedKey = nil
        cachedData = nil
        cachedSnapshot = nil
        cachedLibrarySnapshots = [:]
        cachedSource = nil
        cachedTraktHistoryVisibility = false
        cachedAdditionalSources = []
    }

    /// Pre-warms the in-memory cache in the background off the main actor.
    static func warmup(profileId: String? = nil) {
        let state = warmupState(profileId: profileId)
        Task.detached(priority: .userInitiated) {
            guard !state.isAlreadyCached else { return }
            guard let data = readData(forKey: state.key) else { return }

            if let decoded = try? makeDecoder().decode([WatchedStoreItem].self, from: data)
                .sorted(by: { $0.watchedAt > $1.watchedAt }) {
                installWarmedItems(
                    decoded,
                    data: data,
                    profileId: state.profileId,
                    key: state.key,
                    generation: state.generation
                )
            }
        }
    }

    private struct WarmupState {
        let profileId: String?
        let key: String
        let generation: Int
        let isAlreadyCached: Bool
    }

    private static func warmupState(profileId: String?) -> WarmupState {
        cacheLock.lock()
        defer { cacheLock.unlock() }

        let targetProfile = profileId ?? activeProfileId
        let key = storageKey(for: targetProfile)
        return WarmupState(
            profileId: targetProfile,
            key: key,
            generation: cacheGeneration,
            isAlreadyCached: cachedKey == key && cachedItems != nil
        )
    }

    private static func installWarmedItems(
        _ items: [WatchedStoreItem],
        data: Data,
        profileId: String?,
        key: String,
        generation: Int
    ) {
        cacheLock.lock()
        defer { cacheLock.unlock() }

        guard activeProfileId == profileId, cacheGeneration == generation else { return }
        guard cachedKey != key || cachedItems == nil else { return }
        cachedItems = items
        cachedKey = key
        cachedData = data
        cachedSnapshot = nil
        cachedLibrarySnapshots = [:]
    }

    /// Backfills rows written before `sources` existed using the existing local
    /// history migration. The library-specific snapshot still requires explicit
    /// provider attribution before it displays a row.
    private static func migrateSourcesIfNeeded() {
        guard let id = activeProfileId, !id.isEmpty else { return }
        let flagKey = "nuvio.tv.watched.sourcesMigrated.\(id)"
        let store = ProfileSettings.store(for: id)
        guard !store.bool(forKey: flagKey) else { return }

        let current = items()
        guard !current.isEmpty else {
            store.set(true, forKey: flagKey)
            return
        }
        let simklKeys = Set(
            SimklSyncCache.history(in: store)
                .flatMap(\.items)
                .flatMap(watchedIdentityKeys)
        )
        let migrated = current.map { item -> WatchedStoreItem in
            guard item.sources.isEmpty else { return item }
            let source: TraktWatchProgressSource =
                watchedIdentityKeys(item).isDisjoint(with: simklKeys) ? .nuvioSync : .simkl
            var attributed = item.adding(source: source)
            attributed.legacyUnattributed = false
            return attributed
        }
        guard persist(migrated) else { return }
        store.set(true, forKey: flagKey)
    }

    private static var storageKey: String { storageKey(for: activeProfileId) }

    private static func storageKey(for profileId: String?) -> String {
        guard let id = profileId, !id.isEmpty else { return baseKey }
        return "\(baseKey).\(id)"
    }

    static func items() -> [WatchedStoreItem] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return itemsLocked(profileId: activeProfileId)
    }

    /// Reads the specified profile. Passing nil explicitly accesses the legacy
    /// unscoped store; omitting profileId follows the active profile above.
    static func items(profileId: String?) -> [WatchedStoreItem] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return itemsLocked(profileId: profileId)
    }

    /// Returns queued completion events for one provider and profile in stable
    /// upload order. Account filtering is intentionally left to the provider
    /// worker, which has the current authenticated account identity.
    static func pendingPlaybackCompletions(
        provider: TraktWatchProgressSource,
        profileId: String? = activeProfileId
    ) -> [WatchedPlaybackCompletionUpload] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return itemsLocked(profileId: profileId)
            .flatMap(\.pendingPlaybackCompletions)
            .filter { $0.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame }
            .sorted {
                if $0.watchedAt != $1.watchedAt { return $0.watchedAt < $1.watchedAt }
                return $0.id < $1.id
            }
    }

    static func pendingLibraryMutations(
        provider: TraktWatchProgressSource,
        profileId: String? = activeProfileId,
        readyOnly: Bool = false
    ) -> [WatchedLibraryMutationUpload] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let events = mergedLibraryMutations(
            itemsLocked(profileId: profileId)
                .flatMap(\.pendingLibraryMutations)
                .filter { $0.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame }
        )
        guard readyOnly else { return events }
        let now = Date()
        return events.filter { event in
            guard (event.nextAttemptAt ?? .distantPast) <= now else { return false }
            let hasEarlierOverlappingEvent = events.contains { older in
                guard older.id != event.id,
                      older.accountID == event.accountID,
                      older.profileID == event.profileID,
                      (older.changedAt < event.changedAt
                        || (older.changedAt == event.changedAt && older.id < event.id)) else { return false }
                return older.overlaps(event)
            }
            return !hasEarlierOverlappingEvent
        }
    }

    /// Acknowledges exactly one event for exactly one provider account and
    /// profile. A retry after a successful acknowledgement is an idempotent
    /// success; a different account's event is untouched.
    @discardableResult
    static func acknowledgePlaybackCompletion(
        completionID: String,
        provider: TraktWatchProgressSource,
        accountID: String?,
        profileId: String? = activeProfileId
    ) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let current = itemsLocked(profileId: profileId)
        var didRemove = false
        var foundProviderEvent = false
        let updated = current.compactMap { item -> WatchedStoreItem? in
            var copy = item
            let remaining = copy.pendingPlaybackCompletions.filter { event in
                let matchesProviderEvent = event.completionID == completionID
                    && event.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame
                if matchesProviderEvent { foundProviderEvent = true }
                let matches = matchesProviderEvent && event.accountID == accountID
                if matches { didRemove = true }
                return !matches
            }
            copy.pendingPlaybackCompletions = remaining
            if copy.sources.isEmpty,
               copy.pendingPlaybackCompletions.isEmpty,
               copy.pendingLibraryMutations.isEmpty,
               !copy.legacyUnattributed {
                return nil
            }
            return copy
        }
        guard didRemove else { return !foundProviderEvent }
        return persistLocked(updated, profileId: profileId)
    }

    /// Removes exactly one account-bound library mutation. A successful mark
    /// only becomes that provider's accepted source after the server responds.
    @discardableResult
    static func acknowledgeLibraryMutation(
        id: String,
        provider: TraktWatchProgressSource,
        accountID: String,
        profileId: String?
    ) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let current = itemsLocked(profileId: profileId)
        var acknowledged: WatchedLibraryMutationUpload?
        var foundProviderEvent = false
        for event in current.flatMap(\.pendingLibraryMutations) where event.id == id
            && event.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame {
            foundProviderEvent = true
            if event.accountID == accountID, event.profileID == profileId {
                acknowledged = event
                break
            }
        }
        guard let acknowledged else { return !foundProviderEvent }

        var rows = current
        if acknowledged.isWatched {
            let identities: [WatchedRowIdentity]
            if !acknowledged.episodes.isEmpty {
                identities = acknowledged.episodes.map {
                    WatchedRowIdentity(season: acknowledged.season, episode: $0)
                }
            } else {
                identities = [WatchedRowIdentity(season: acknowledged.season, episode: acknowledged.episode)]
            }
            for identity in identities where !rows.contains(where: {
                sameContent($0.meta, acknowledged.meta)
                    && $0.season == identity.season
                    && $0.episode == identity.episode
            }) {
                rows.append(WatchedStoreItem(
                    meta: acknowledged.meta,
                    watchedAt: acknowledged.changedAt,
                    season: identity.season,
                    episode: identity.episode,
                    legacyUnattributed: false
                ))
            }
        }

        let updated = rows.compactMap { item -> WatchedStoreItem? in
            var copy = item
            copy.pendingLibraryMutations.removeAll { $0.id == id }
            if acknowledged.affects(item) {
                let hasNewerIntent = rows
                    .flatMap(\.pendingLibraryMutations)
                    .contains { later in
                        later.id != id
                            && later.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame
                            && later.accountID == accountID
                            && later.profileID == profileId
                            && later.changedAt > acknowledged.changedAt
                            && later.affects(item)
                    }
                let hasNewerProviderState = (copy.sourceChangedAtBySource[provider.rawValue] ?? .distantPast)
                    > acknowledged.changedAt
                    && copy.sourceAccountIDsBySource[provider.rawValue] == accountID
                if !hasNewerIntent && !hasNewerProviderState, acknowledged.isWatched {
                    copy.sources.insert(provider.rawValue)
                    copy.watchCountsBySource[provider.rawValue] = max(
                        1,
                        copy.watchCountsBySource[provider.rawValue] ?? 0
                    )
                    copy.sourceAccountIDsBySource[provider.rawValue] = accountID
                    copy.sourceChangedAtBySource[provider.rawValue] = acknowledged.changedAt
                    copy.sourceStateBySource[provider.rawValue] = true
                } else if !hasNewerIntent && !hasNewerProviderState {
                    copy = copy.removing(source: provider)
                    copy.sourceAccountIDsBySource[provider.rawValue] = accountID
                    copy.sourceChangedAtBySource[provider.rawValue] = acknowledged.changedAt
                    copy.sourceStateBySource[provider.rawValue] = false
                }
            }
            if copy.sources.isEmpty,
               copy.pendingPlaybackCompletions.isEmpty,
               copy.pendingLibraryMutations.isEmpty,
               !copy.legacyUnattributed {
                return nil
            }
            return copy
        }
        return persistLocked(updated, profileId: profileId)
    }

    @discardableResult
    static func acknowledgeLibraryMutationPartial(
        id: String,
        provider: TraktWatchProgressSource,
        accountID: String,
        profileId: String?,
        unresolvedEpisodes: [Int]
    ) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let current = itemsLocked(profileId: profileId)
        let event = current.flatMap(\.pendingLibraryMutations).first {
            $0.id == id
                && $0.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame
                && $0.accountID == accountID
                && $0.profileID == profileId
        }
        guard let event else {
            return !current.flatMap(\.pendingLibraryMutations).contains(where: {
                $0.id == id && $0.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame
            })
        }

        let originalEpisodes = event.episodes.isEmpty
            ? event.episode.map { [$0] } ?? []
            : event.episodes
        guard !originalEpisodes.isEmpty else { return false }
        let originalSet = Set(originalEpisodes)
        let unresolvedSet = Set(unresolvedEpisodes).intersection(originalSet)
        let acceptedEpisodes = originalSet.subtracting(unresolvedSet).sorted()
        var rows = current.map { item -> WatchedStoreItem in
            var copy = item
            copy.pendingLibraryMutations.removeAll { $0.id == id }
            return copy
        }

        for episode in acceptedEpisodes {
            let identity = WatchedRowIdentity(season: event.season, episode: episode)
            let matchingIndices = rows.indices.filter {
                sameContent(rows[$0].meta, event.meta)
                    && rows[$0].season == identity.season
                    && rows[$0].episode == identity.episode
            }
            if matchingIndices.isEmpty {
                let candidate = WatchedStoreItem(
                    meta: event.meta,
                    watchedAt: event.changedAt,
                    season: identity.season,
                    episode: identity.episode,
                    legacyUnattributed: false
                )
                let hasNewerIntent = current.flatMap(\.pendingLibraryMutations).contains { later in
                    later.id != id
                        && later.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame
                        && later.accountID == accountID
                        && later.profileID == profileId
                        && later.changedAt > event.changedAt
                        && later.affects(candidate)
                }
                guard !hasNewerIntent else { continue }
                rows.append(WatchedStoreItem(
                    meta: candidate.meta,
                    watchedAt: event.changedAt,
                    season: identity.season,
                    episode: identity.episode,
                    sources: [provider.rawValue],
                    watchCountsBySource: [provider.rawValue: 1],
                    sourceAccountIDsBySource: [provider.rawValue: accountID],
                    sourceChangedAtBySource: [provider.rawValue: event.changedAt],
                    sourceStateBySource: [provider.rawValue: true],
                    legacyUnattributed: false
                ))
                continue
            }
            for index in matchingIndices {
                let hasNewerIntent = current.flatMap(\.pendingLibraryMutations).contains { later in
                    later.id != id
                        && later.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame
                        && later.accountID == accountID
                        && later.profileID == profileId
                        && later.changedAt > event.changedAt
                        && later.affects(rows[index])
                }
                guard !hasNewerIntent else { continue }
                rows[index].sources.insert(provider.rawValue)
                rows[index].watchCountsBySource[provider.rawValue] = max(
                    1,
                    rows[index].watchCountsBySource[provider.rawValue] ?? 0
                )
                rows[index].sourceAccountIDsBySource[provider.rawValue] = accountID
                rows[index].sourceChangedAtBySource[provider.rawValue] = event.changedAt
                rows[index].sourceStateBySource[provider.rawValue] = true
            }
        }

        if !unresolvedSet.isEmpty {
            let remaining = unresolvedSet.sorted()
            let attemptCount = event.attemptCount + 1
            let exponent = min(max(attemptCount - 1, 0), 8)
            let delay = min(900.0, 5.0 * pow(2.0, Double(exponent)))
            let partial = WatchedLibraryMutationUpload(
                id: event.id,
                provider: provider,
                accountID: accountID,
                profileID: profileId,
                meta: event.meta,
                season: event.season,
                episode: remaining.count == 1 ? remaining[0] : nil,
                episodes: remaining.count > 1 ? remaining : [],
                isWatched: event.isWatched,
                isPrimaryTarget: event.isPrimaryTarget,
                changedAt: event.changedAt,
                attemptCount: attemptCount,
                nextAttemptAt: Date().addingTimeInterval(delay)
            )
            let anchor = WatchedRowIdentity(
                season: partial.season,
                episode: partial.episode ?? partial.episodes.first
            )
            if let anchorIndex = rows.firstIndex(where: {
                sameContent($0.meta, partial.meta)
                    && $0.season == anchor.season
                    && $0.episode == anchor.episode
            }) {
                rows[anchorIndex].pendingLibraryMutations.append(partial)
            } else {
                rows.append(WatchedStoreItem(
                    meta: partial.meta,
                    watchedAt: partial.changedAt,
                    season: anchor.season,
                    episode: anchor.episode,
                    pendingLibraryMutations: [partial],
                    legacyUnattributed: false
                ))
            }
        }

        let updated = rows.filter {
            !$0.sources.isEmpty
                || !$0.pendingPlaybackCompletions.isEmpty
                || !$0.pendingLibraryMutations.isEmpty
                || $0.legacyUnattributed
        }
        let saved = persistLocked(mergedByIdentity(updated), profileId: profileId)
        guard saved, !unresolvedSet.isEmpty else { return saved }
        let nextAttemptAt = Date().addingTimeInterval(
            min(900.0, 5.0 * pow(2.0, Double(min(max(event.attemptCount, 0), 8))))
        )
        let delay = max(0, nextAttemptAt.timeIntervalSinceNow)
        Task.detached(priority: .utility) {
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            scheduleLibraryMutationFlush(provider, profileId: profileId)
        }
        return true
    }

    /// Keeps a failed provider write durable and backs off retries without
    /// changing its original ordering or rebinding it to a new account.
    @discardableResult
    static func deferLibraryMutation(
        id: String,
        provider: TraktWatchProgressSource,
        accountID: String,
        profileId: String?,
        now: Date = Date()
    ) -> Bool {
        cacheLock.lock()
        let current = itemsLocked(profileId: profileId)
        var didDefer = false
        let updated = current.map { item -> WatchedStoreItem in
            var copy = item
            copy.pendingLibraryMutations = copy.pendingLibraryMutations.map { event in
                guard event.id == id,
                      event.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame,
                      event.accountID == accountID,
                      event.profileID == profileId else { return event }
                let attemptCount = event.attemptCount + 1
                let exponent = min(max(attemptCount - 1, 0), 8)
                let delay = min(900.0, 5.0 * pow(2.0, Double(exponent)))
                didDefer = true
                return WatchedLibraryMutationUpload(
                    id: event.id,
                    provider: provider,
                    accountID: event.accountID,
                    profileID: event.profileID,
                    meta: event.meta,
                    season: event.season,
                    episode: event.episode,
                    episodes: event.episodes,
                    isWatched: event.isWatched,
                    isPrimaryTarget: event.isPrimaryTarget,
                    changedAt: event.changedAt,
                    attemptCount: attemptCount,
                    nextAttemptAt: now.addingTimeInterval(delay)
                )
            }
            return copy
        }
        guard didDefer else {
            cacheLock.unlock()
            return false
        }
        let nextAttemptAt = updated
            .flatMap(\.pendingLibraryMutations)
            .first { $0.id == id }?
            .nextAttemptAt ?? now.addingTimeInterval(5)
        let saved = persistLocked(updated, profileId: profileId)
        cacheLock.unlock()
        guard saved else { return false }

        let delay = max(0, nextAttemptAt.timeIntervalSinceNow)
        Task.detached(priority: .utility) {
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            scheduleLibraryMutationFlush(provider, profileId: profileId)
        }
        return true
    }

    private static func itemsLocked(profileId: String?) -> [WatchedStoreItem] {
        let key = storageKey(for: profileId)
        if cachedKey == key, let cachedItems {
            return cachedItems
        }
        guard let data = readData(forKey: key) else {
            if profileId == activeProfileId {
                cachedItems = []
                cachedKey = key
                cachedData = nil
                cachedSnapshot = nil
            }
            return []
        }
        do {
            let decoded = try makeDecoder().decode([WatchedStoreItem].self, from: data)
                .sorted { $0.watchedAt > $1.watchedAt }
            if profileId == activeProfileId {
                cachedItems = decoded
                cachedKey = key
                cachedData = data
                cachedSnapshot = nil
            }
            return decoded
        } catch {
            // Keep the payload intact so a later successful write can replace
            // it; silent decode-to-empty would wipe history on the next mark.
            persistenceDiagnostic = "decode failed: \(diagnosticText(for: error))"
            print("[WatchedStore] Decode failed for \(key): \(error.localizedDescription)")
            return []
        }
    }

    /// Precomputed indexed lookup snapshot for O(1) queries.
    static func currentSnapshot() -> WatchedSnapshot {
        cacheLock.lock()
        defer { cacheLock.unlock() }

        let profileId = activeProfileId
        let key = storageKey(for: profileId)
        let currentSource = TraktSettingsStore.watchProgressSource(in: ProfileSettings.current)
        let shouldShowConnectedTraktHistory = currentSource != .trakt
            && RemoteTrackingState.shouldMirrorWatchedHistoryToTrakt(in: ProfileSettings.current)
        var additionalSources: Set<TraktWatchProgressSource> = []
        if shouldShowConnectedTraktHistory {
            additionalSources.insert(.trakt)
        }
        for source in TraktWatchProgressSource.allCases where source != currentSource && source != .nuvioSync {
            if RemoteTrackingState.isScrobbleEnabled(for: source, in: ProfileSettings.current) {
                additionalSources.insert(source)
            }
        }

        if cachedKey == key,
           let snapshot = cachedSnapshot,
           cachedSource == currentSource,
           cachedTraktHistoryVisibility == shouldShowConnectedTraktHistory,
           cachedAdditionalSources == additionalSources {
            return snapshot
        }

        let allItems = itemsLocked(profileId: profileId)
        let snapshot = WatchedSnapshot(
            items: allItems,
            source: currentSource,
            additionalVisibleSources: additionalSources
        )
        cachedSnapshot = snapshot
        cachedSource = currentSource
        cachedTraktHistoryVisibility = shouldShowConnectedTraktHistory
        cachedAdditionalSources = additionalSources
        return snapshot
    }

    /// Whole-title watched state (movies, or a series marked watched
    /// explicitly). Episode-level entries deliberately don't count here so one
    /// finished episode doesn't checkmark the whole series poster.
    static func contains(metaId: String, type: String) -> Bool {
        currentSnapshot().contains(metaId: metaId, type: type)
    }

    /// Rows the selected backend has, plus connected Trakt history. Trakt is an
    /// account-level watched-history mirror and remains visible even when a
    /// different provider owns Continue Watching. ``items()`` stays the full
    /// local union, because sync pushes and history transfers work from that.
    static func visibleItems() -> [WatchedStoreItem] {
        currentSnapshot().visibleItems
    }

    /// Strict source-only index for library surfaces. `librarySourceMode` is
    /// independent from the playback owner, so this snapshot never adds the
    /// selected resume provider, Trakt mirrors, or scrobble targets.
    static func librarySnapshot(
        for librarySource: TraktLibrarySourceMode,
        profileId: String? = activeProfileId
    ) -> WatchedSnapshot {
        let source = watchedSource(for: librarySource)
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let store = ProfileSettings.store(for: profileId)
        let accountID = libraryAccountBinding(for: source, in: store, profileId: profileId)
        let key = LibrarySnapshotCacheKey(
            storageKey: storageKey(for: profileId),
            source: source,
            accountID: accountID
        )
        if profileId == activeProfileId, let cached = cachedLibrarySnapshots[key] {
            return cached
        }
        let snapshot = WatchedSnapshot(
            items: itemsLocked(profileId: profileId),
            source: source,
            strictSourceOnly: true,
            libraryAccountID: accountID,
            libraryProfileID: profileId
        )
        if profileId == activeProfileId {
            cachedLibrarySnapshots[key] = snapshot
        }
        return snapshot
    }

    static func isWatchedForLibrary(
        meta: NuvioMeta,
        source: TraktLibrarySourceMode,
        profileId: String? = activeProfileId
    ) -> Bool {
        let snapshot = librarySnapshot(for: source, profileId: profileId)
        if snapshot.contains(meta: meta) { return true }
        guard meta.isSeries, let videos = meta.videos, !videos.isEmpty else { return false }
        return CatalogWatchedPolicy.hasWatchedAllAiredEpisodes(
            videos: videos,
            watchedEpisodeKeys: snapshot.catalogWatchedEpisodeKeys(meta: meta)
        )
    }

    @discardableResult
    static func setLibraryWatched(
        _ meta: NuvioMeta,
        season: Int? = nil,
        episode: Int? = nil,
        isWatched: Bool,
        context: WatchedLibraryMutationContext
    ) -> Bool {
        if meta.isSeries, season == nil, episode == nil {
            let episodesBySeason = airedRegularEpisodeNumbers(bySeason: meta)
            if meta.videos != nil, episodesBySeason.isEmpty { return false }
            let scopes = episodesBySeason.keys.sorted().map { season in
                LibraryMutationScope(
                    season: season,
                    episode: nil,
                    episodes: (episodesBySeason[season] ?? []).sorted()
                )
            }
            if scopes.isEmpty {
                return applyLibraryMutation(
                    meta: meta,
                    scopes: [LibraryMutationScope(season: nil, episode: nil, episodes: [])],
                    isWatched: isWatched,
                    context: context,
                    removesWholeTitleMarker: !isWatched
                )
            }
            return applyLibraryMutation(
                meta: meta,
                scopes: scopes,
                isWatched: isWatched,
                context: context,
                removesWholeTitleMarker: !isWatched
            )
        }
        return applyLibraryMutation(
            meta: meta,
            scopes: [LibraryMutationScope(season: season, episode: episode, episodes: [])],
            isWatched: isWatched,
            context: context
        )
    }

    @discardableResult
    static func setLibrarySeasonWatched(
        _ meta: NuvioMeta,
        season: Int,
        episodes: [Int],
        isWatched: Bool,
        context: WatchedLibraryMutationContext
    ) -> Bool {
        let episodeNumbers = Array(Set(episodes.filter { $0 > 0 })).sorted()
        guard season >= 0, !episodeNumbers.isEmpty else { return false }
        return applyLibraryMutation(
            meta: meta,
            scopes: [LibraryMutationScope(season: season, episode: nil, episodes: episodeNumbers)],
            isWatched: isWatched,
            context: context
        )
    }

    @discardableResult
    static func setLibraryWatchedUpTo(
        _ meta: NuvioMeta,
        season: Int,
        episode: Int,
        context: WatchedLibraryMutationContext
    ) -> Bool {
        guard season >= 0, episode > 0 else { return false }
        var episodesBySeason: [Int: Set<Int>] = [:]
        if let videos = meta.videos, !videos.isEmpty {
            if season > 0 {
                let seriesHasDatedEpisodes = EpisodeReleasePolicy.hasDatedEpisodes(in: videos)
                let eligible = videos.filter { video in
                    guard video.season > 0, video.episode > 0 else { return false }
                    if video.season < season { return EpisodeReleasePolicy.hasAired(video.released, seriesHasDatedEpisodes: seriesHasDatedEpisodes) }
                    if video.season == season {
                        return video.episode <= episode
                            && (EpisodeReleasePolicy.hasAired(video.released, seriesHasDatedEpisodes: seriesHasDatedEpisodes) || video.episode == episode)
                    }
                    return false
                }
                episodesBySeason = Dictionary(grouping: eligible, by: \.season)
                    .mapValues { Set($0.map(\.episode)) }
            } else {
                let eligible = videos.filter { $0.season == season && $0.episode <= episode }
                episodesBySeason = Dictionary(grouping: eligible, by: \.season)
                    .mapValues { Set($0.map(\.episode)) }
            }
        }
        episodesBySeason[season, default: []].insert(episode)
        if season > 0,
           (episodesBySeason[season]?.count ?? 0) <= 1,
           episode > 1,
           meta.videos == nil || meta.videos?.isEmpty == true {
            episodesBySeason[season] = Set(1...episode)
        }
        let scopes = episodesBySeason.keys.sorted().map { season in
            LibraryMutationScope(
                season: season,
                episode: nil,
                episodes: (episodesBySeason[season] ?? []).sorted()
            )
        }
        guard !scopes.isEmpty else { return false }
        return applyLibraryMutation(meta: meta, scopes: scopes, isWatched: true, context: context)
    }

    @discardableResult
    private static func applyLibraryMutation(
        meta: NuvioMeta,
        scopes: [LibraryMutationScope],
        isWatched: Bool,
        context: WatchedLibraryMutationContext,
        removesWholeTitleMarker: Bool = false
    ) -> Bool {
        guard isCurrentLibraryMutationContext(context) else { return false }
        cacheLock.lock()
        guard isCurrentLibraryMutationContext(context) else {
            cacheLock.unlock()
            return false
        }
        let profileId = context.profileID
        let primary = watchedSource(for: context.librarySource)
        let libraryChangedAt = Date()
        var current = itemsLocked(profileId: profileId)
        let wholeTitleMarkerWasOwnedByNuvio = removesWholeTitleMarker
            && current.contains(where: { item in
                sameContent(item.meta, meta)
                    && item.season == nil
                    && item.episode == nil
                    && item.isLibraryVisible(
                        under: .nuvioSync,
                        accountID: context.targets.first(where: { $0.provider == .nuvioSync })?.accountID
                    )
            })
        var rowIdentities = Set(scopes.flatMap(\.rowIdentities))
        if removesWholeTitleMarker { rowIdentities.insert(WatchedRowIdentity(season: nil, episode: nil)) }

        for identity in rowIdentities {
            let matchingIndexes = current.indices.filter {
                sameContent(current[$0].meta, meta)
                    && current[$0].season == identity.season
                    && current[$0].episode == identity.episode
            }
            let matchingRows = matchingIndexes.map { current[$0] }
            var row = mergedByIdentity(matchingRows).first ?? WatchedStoreItem(
                meta: meta.persistenceSnapshot,
                watchedAt: Date(),
                season: identity.season,
                episode: identity.episode,
                legacyUnattributed: false
            )
            if isWatched {
                for target in context.targets {
                    let source = target.provider.rawValue
                    if primary == .nuvioSync && target.provider == primary && target.accountID == nil {
                        row.sources.insert(source)
                        row.watchCountsBySource[source] = max(1, row.watchCountsBySource[source] ?? 0)
                        row.sourceChangedAtBySource[source] = libraryChangedAt
                        row.sourceStateBySource[source] = true
                    }
                }
            } else {
                for target in context.targets {
                    guard target.provider == primary else { continue }
                    let storedAccountID = row.sourceAccountIDsBySource.first {
                        $0.key.caseInsensitiveCompare(target.provider.rawValue) == .orderedSame
                    }?.value
                    if let storedAccountID, storedAccountID != target.accountID {
                        continue
                    }
                    row = row.removing(source: target.provider)
                    guard let accountID = target.accountID else { continue }
                    row.sourceAccountIDsBySource[target.provider.rawValue] = accountID
                    row.sourceChangedAtBySource[target.provider.rawValue] = libraryChangedAt
                    row.sourceStateBySource[target.provider.rawValue] = false
                }
            }
            if !matchingIndexes.isEmpty {
                for index in matchingIndexes.reversed() { current.remove(at: index) }
            }
            if !row.sources.isEmpty
                || !row.pendingPlaybackCompletions.isEmpty
                || !row.pendingLibraryMutations.isEmpty
                || !row.sourceStateBySource.isEmpty
                || row.legacyUnattributed {
                current.append(row)
            }
        }

        var providersToFlush = Set<TraktWatchProgressSource>()
        for scope in scopes {
            let scopeRows = scope.rowIdentities
            for target in context.targets {
                let isLocalPrimary = isWatched && target.provider == primary && primary == .nuvioSync
                guard let accountID = target.accountID else { continue }
                if isWatched, !isLocalPrimary,
                   scopeRows.allSatisfy({ identity in
                       current.contains(where: {
                           sameContent($0.meta, meta)
                               && $0.season == identity.season && $0.episode == identity.episode
                               && $0.isLibraryVisible(under: target.provider, accountID: target.accountID)
                       })
                   }),
                   !hasPendingOppositeLibraryMutation(
                       in: current,
                       provider: target.provider,
                       accountID: accountID,
                       meta: meta,
                       scope: scope,
                       desiredState: true
                   ) {
                    continue
                }
                let event = WatchedLibraryMutationUpload(
                    provider: target.provider,
                    accountID: accountID,
                    profileID: profileId,
                    meta: meta,
                    season: scope.season,
                    episode: scope.eventEpisode,
                    episodes: scope.episodes,
                    isWatched: isWatched,
                    isPrimaryTarget: target.provider == primary,
                    changedAt: libraryChangedAt
                )
                upsertLibraryMutation(event, scope: scope, into: &current)
                providersToFlush.insert(target.provider)
            }
        }

        if wholeTitleMarkerWasOwnedByNuvio,
           !scopes.contains(where: { $0.season == nil && $0.episode == nil && $0.episodes.isEmpty }),
           let target = context.targets.first(where: { $0.provider == .nuvioSync }),
           let accountID = target.accountID {
            let titleScope = LibraryMutationScope(season: nil, episode: nil, episodes: [])
            let event = WatchedLibraryMutationUpload(
                provider: .nuvioSync,
                accountID: accountID,
                profileID: profileId,
                meta: meta,
                season: nil,
                episode: nil,
                episodes: [],
                isWatched: false,
                isPrimaryTarget: target.provider == primary,
                changedAt: libraryChangedAt
            )
            upsertLibraryMutation(event, scope: titleScope, into: &current)
            providersToFlush.insert(.nuvioSync)
        }

        let updated = mergedByIdentity(current)
        guard isCurrentLibraryMutationContext(context) else {
            cacheLock.unlock()
            return false
        }
        let saved = persistLocked(updated, profileId: profileId)
        cacheLock.unlock()
        guard saved else { return false }
        for provider in providersToFlush {
            scheduleLibraryMutationFlush(provider, profileId: profileId)
        }
        return true
    }

    private static func hasPendingOppositeLibraryMutation(
        in items: [WatchedStoreItem],
        provider: TraktWatchProgressSource,
        accountID: String,
        meta: NuvioMeta,
        scope: LibraryMutationScope,
        desiredState: Bool
    ) -> Bool {
        items.flatMap(\.pendingLibraryMutations).contains { event in
            event.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame
                && event.accountID == accountID
                && event.isWatched != desiredState
                && sameContent(event.meta, meta)
                && eventMatchesScope(event, scope: scope)
        }
    }

    private static func eventMatchesScope(
        _ event: WatchedLibraryMutationUpload,
        scope: LibraryMutationScope
    ) -> Bool {
        event.season == scope.season
            && event.episode == scope.eventEpisode
            && event.episodes.sorted() == scope.episodes.sorted()
    }

    private static func eventAffects(
        _ event: WatchedLibraryMutationUpload,
        identity: WatchedRowIdentity
    ) -> Bool {
        guard event.season == identity.season else { return false }
        if !event.episodes.isEmpty { return identity.episode.map(event.episodes.contains) ?? false }
        if let episode = event.episode { return identity.episode == episode }
        return identity.episode == nil
    }

    private static func upsertLibraryMutation(
        _ event: WatchedLibraryMutationUpload,
        scope: LibraryMutationScope,
        into items: inout [WatchedStoreItem]
    ) {
        let anchor = scope.anchor
        let matchingIndices = items.indices.filter {
            sameContent(items[$0].meta, event.meta)
                && items[$0].season == anchor.season
                && items[$0].episode == anchor.episode
        }
        let index: Int
        if let first = matchingIndices.first {
            index = first
        } else {
            index = items.count
            items.append(WatchedStoreItem(
                meta: event.meta,
                watchedAt: event.changedAt,
                season: anchor.season,
                episode: anchor.episode,
                pendingLibraryMutations: [event],
                legacyUnattributed: false
            ))
            return
        }
        items[index].pendingLibraryMutations.removeAll { existing in
            existing.provider.caseInsensitiveCompare(event.provider) == .orderedSame
                && existing.accountID == event.accountID
                && existing.profileID == event.profileID
                && sameContent(existing.meta, event.meta)
                && eventMatchesScope(existing, scope: scope)
        }
        items[index].pendingLibraryMutations = mergedLibraryMutations(
            items[index].pendingLibraryMutations + [event]
        )
    }

    static func watchedSource(for librarySource: TraktLibrarySourceMode) -> TraktWatchProgressSource {
        switch librarySource {
        case .trakt: return .trakt
        case .simkl: return .simkl
        case .mdblist: return .mdblist
        case .wetrakr: return .wetrakr
        case .local: return .nuvioSync
        }
    }

    /// Captures the selected library owner and the exact accounts that can
    /// receive this action. Views retain this value so delayed callbacks cannot
    /// accidentally write to a newly selected profile or relinked account.
    static func captureLibraryMutationContext(
        for librarySource: TraktLibrarySourceMode,
        profileId: String? = activeProfileId
    ) -> WatchedLibraryMutationContext? {
        guard activeProfileId == profileId,
              ProfileSettings.activeProfileID == profileId else { return nil }
        let store = ProfileSettings.store(for: profileId)
        let configuredSource = TraktSettingsStore.librarySourceMode(in: store)
        let isLocalFallback = librarySource == .local
            && configuredSource != .local
            && !RemoteTrackingState.isLibrarySourceAuthenticated(configuredSource, in: store, profileScope: profileId)
        guard ProfileSettings.isActiveStore(store),
              configuredSource == librarySource || isLocalFallback,
              let targets = libraryMutationTargets(for: librarySource, in: store, profileId: profileId) else {
            return nil
        }
        return WatchedLibraryMutationContext(
            librarySource: librarySource,
            profileID: profileId,
            targets: targets
        )
    }

    @MainActor
    static func syncLibraryHistory(
        for librarySource: TraktLibrarySourceMode,
        profileId: String? = activeProfileId
    ) async -> Bool {
        guard let context = captureLibraryMutationContext(for: librarySource, profileId: profileId) else {
            return false
        }
        let primary = watchedSource(for: librarySource)
        let primaryAccountID = context.targets.first { $0.provider == primary }?.accountID ?? "local"
        let key = "\(profileId ?? "legacy")|\(librarySource.rawValue)|\(primaryAccountID)"
        if let existing = libraryHistorySyncTasks[key] {
            return await existing.value
        }
        let task = Task { @MainActor in
            let store = ProfileSettings.store(for: profileId)
            let succeeded: Bool
            switch librarySource {
            case .trakt:
                succeeded = await TraktHistoryService.syncWatchedHistory(store: store)
            case .simkl:
                succeeded = await SimklHistoryService.syncWatchedHistory(
                    store: store,
                    force: true,
                    profileScope: profileId
                )
            case .mdblist:
                succeeded = await MdbListProgressService.syncWatchedHistory(
                    store: store,
                    profileScope: profileId
                )
            case .wetrakr:
                succeeded = await WeTrakrProgressService.syncWatchedHistory(store: store)
            case .local:
                guard let syncManager = NuvioSyncManager.current else { return false }
                syncManager.refreshAccountIfIdle()
                succeeded = true
            }
            return succeeded && isCurrentLibraryMutationContext(context)
        }
        libraryHistorySyncTasks[key] = task
        let result = await task.value
        libraryHistorySyncTasks.removeValue(forKey: key)
        return result
    }

    /// Binds Nuvio Sync library writes to the account/profile pair currently
    /// used by NuvioSyncService. Events created while signed out remain local
    /// and are never rebound to a later account.
    static func setNuvioSyncAccountBinding(_ accountID: String?, profileId: String?) {
        guard let profileId, !profileId.isEmpty else { return }
        cacheLock.lock()
        let store = ProfileSettings.store(for: profileId)
        let key = "nuvio.tv.watched.nuvioSyncAccountBinding"
        let previous = store.string(forKey: key)
        let trimmed = accountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        // Every sync push binds the same account again: an unchanged write still woke
        // every view that reads the profile's settings, Home and the player among them.
        store.setIfChanged(normalized, forKey: key)
        let changed = previous != normalized
        if changed, profileId == activeProfileId { cachedLibrarySnapshots = [:] }
        cacheLock.unlock()
        if changed {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: changedNotification, object: nil)
            }
        }
    }

    static func nuvioSyncAccountBinding(profileId: String? = activeProfileId) -> String? {
        guard let profileId, !profileId.isEmpty else { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let value = ProfileSettings.store(for: profileId)
            .string(forKey: "nuvio.tv.watched.nuvioSyncAccountBinding")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    private static func libraryMutationTargets(
        for librarySource: TraktLibrarySourceMode,
        in store: UserDefaults,
        profileId: String?
    ) -> [WatchedLibraryMutationTarget]? {
        let primary = watchedSource(for: librarySource)
        var sources = Set([primary])
        sources.formUnion(RemoteTrackingState.activeScrobbleSources(in: store))
        if RemoteTrackingState.isNuvioSyncScrobbleEnabled(in: store) {
            sources.insert(.nuvioSync)
        }

        var targets: [WatchedLibraryMutationTarget] = []
        for source in sources.sorted(by: { $0.rawValue < $1.rawValue }) {
            let accountID = libraryAccountBinding(for: source, in: store, profileId: profileId)
            if source == primary {
                if source != .nuvioSync, accountID == nil { return nil }
                targets.append(WatchedLibraryMutationTarget(provider: source, accountID: accountID))
            } else if accountID != nil {
                targets.append(WatchedLibraryMutationTarget(provider: source, accountID: accountID))
            }
        }
        return targets
    }

    private static func libraryAccountBinding(
        for provider: TraktWatchProgressSource,
        in store: UserDefaults,
        profileId: String?
    ) -> String? {
        switch provider {
        case .trakt:
            return TraktHistoryService.completionAccountID(in: store, profileId: profileId)
        case .simkl:
            guard RemoteTrackingState.isProgressSourceAuthenticated(
                .simkl,
                in: store,
                profileScope: profileId
            ) else { return nil }
            let id = SimklAuthStore.accountBindingID(in: store)
            return id.isEmpty ? nil : id
        case .mdblist:
            let scope = profileId ?? MdbListRuntimeSession.profileScope()
            guard RemoteTrackingState.isProgressSourceAuthenticated(
                .mdblist,
                in: store,
                profileScope: scope
            ) else { return nil }
            let id = MdbListAuthStore.accountBindingID(in: store)
            return id.isEmpty ? nil : id
        case .wetrakr:
            return WeTrakrProgressService.completionAccountID(in: store, profileId: profileId)
        case .nuvioSync:
            return nuvioSyncAccountBinding(profileId: profileId)
        }
    }

    private static func isCurrentLibraryMutationContext(_ context: WatchedLibraryMutationContext) -> Bool {
        guard activeProfileId == context.profileID,
              ProfileSettings.activeProfileID == context.profileID else { return false }
        guard let current = captureLibraryMutationContext(
            for: context.librarySource,
            profileId: context.profileID
        ) else { return false }
        return current == context
    }

    static func attributedRemoteItems(
        _ remoteItems: [WatchedStoreItem],
        to provider: TraktWatchProgressSource,
        accountID: String? = nil
    ) -> [WatchedStoreItem] {
        remoteItems.map { item in
            var copy = item
            copy.legacyUnattributed = false
            return copy.adding(source: provider, accountID: accountID, changedAt: item.watchedAt)
        }
    }

    /// Alias-aware keys for catalog badges. A Trakt IMDb row and a TMDB-backed
    /// catalog preview for the same title must resolve to the same checkmark.
    static func visibleWholeTitleIdentityKeys() -> Set<String> {
        currentSnapshot().wholeTitleCatalogIdentityKeys
    }

    static func catalogTitleIdentityKeys(for meta: NuvioMeta) -> Set<String> {
        let type = normalizedType(meta.canonicalType)
        return Set(contentIdentityKeys(for: meta).map { "\(type)\u{1f}\($0)" })
    }

    static func contains(meta: NuvioMeta) -> Bool {
        currentSnapshot().contains(meta: meta)
    }

    /// Watched state for the Details title action. A fully watched series may
    /// have only episode rows after a Trakt pull, so the aggregate episode
    /// policy must be considered alongside an explicit title marker.
    static func isWatchedForDisplay(meta: NuvioMeta) -> Bool {
        contains(meta: meta) || (meta.isSeries && hasSeriesWatchedState(meta)) || PlexWatched.isWatched(meta: meta)
    }

    /// Catalog cards can use a provider-local id while the watched marker was
    /// saved from the canonical Details response. Fall back to the normalized
    /// series title/year in that case so the portrait checkmark still appears.
    static func containsCatalogTitle(meta: NuvioMeta) -> Bool {
        currentSnapshot().containsCatalogTitle(meta: meta) || PlexWatched.isWatched(meta: meta)
    }

    static func containsEpisode(metaId: String, season: Int, episode: Int) -> Bool {
        currentSnapshot().containsEpisode(metaId: metaId, season: season, episode: episode)
    }

    static func containsEpisode(meta: NuvioMeta, season: Int, episode: Int) -> Bool {
        currentSnapshot().containsEpisode(meta: meta, season: season, episode: episode)
    }

    static func watchedAt(metaId: String, season: Int, episode: Int) -> Date? {
        currentSnapshot().watchedAt(metaId: metaId, season: season, episode: episode)
    }

    static func watchedAt(meta: NuvioMeta, season: Int, episode: Int) -> Date? {
        currentSnapshot().watchedAt(meta: meta, season: season, episode: episode)
    }

    static func watchedAt(metaId: String) -> Date? {
        currentSnapshot().watchedAt(metaId: metaId)
    }

    static func watchedAt(meta: NuvioMeta) -> Date? {
        currentSnapshot().watchedAt(meta: meta)
    }

    static func watchCount(meta: NuvioMeta) -> Int {
        currentSnapshot().watchCount(meta: meta)
    }

    static func episodeWatchCount(meta: NuvioMeta, season: Int, episode: Int) -> Int {
        currentSnapshot().episodeWatchCount(meta: meta, season: season, episode: episode)
    }

    static func catalogEpisodeWatchCounts(meta: NuvioMeta) -> [String: Int] {
        currentSnapshot().catalogEpisodeWatchCounts(meta: meta)
    }

    static func catalogWatchCount(meta: NuvioMeta) -> Int {
        currentSnapshot().catalogWatchCount(meta: meta)
    }

    /// "season:episode" keys of every watched episode of a series, for the
    /// Details episode strip.
    static func watchedEpisodeKeys(metaId: String) -> Set<String> {
        currentSnapshot().watchedEpisodeKeys(metaId: metaId)
    }

    static func watchedEpisodeKeys(meta: NuvioMeta) -> Set<String> {
        currentSnapshot().watchedEpisodeKeys(meta: meta)
    }

    /// Episode keys for a catalog badge. Some add-ons return a provider-local
    /// id without IMDb/TMDB aliases, while synced history still names the same
    /// show by its canonical id. Prefer normal id matching, then allow an exact
    /// normalized title match when the years do not conflict.
    static func catalogWatchedEpisodeKeys(meta: NuvioMeta) -> Set<String> {
        currentSnapshot().catalogWatchedEpisodeKeys(meta: meta)
    }

    /// Fast O(1) in-memory check to quickly determine whether any episodes of a series have watch history.
    static func hasWatchedAnyEpisodes(for meta: NuvioMeta) -> Bool {
        currentSnapshot().hasWatchedAnyEpisodes(for: meta)
    }

    /// Toggles whole-title watched state and returns the **actual** persisted
    /// result. For a series, marking the title also marks every aired regular
    /// episode in its guide; specials and unaired episodes are left alone.
    /// Callers must not assume the opposite of the previous value — a failed
    /// device write keeps the prior state.
    @discardableResult
    static func toggle(meta: NuvioMeta) -> Bool {
        if meta.isSeries {
            if contains(meta: meta) || hasSeriesWatchedState(meta) {
                removeSeriesWatched(meta)
            } else {
                markSeriesWatched(meta)
            }
        } else if contains(meta: meta) {
            remove(meta: meta)
        } else {
            markWatched(meta)
        }
        return contains(meta: meta)
    }

    /// Episode completion is also a watched state when a remote snapshot has
    /// no whole-title marker. This keeps the series toggle reversible after a
    /// sync or after episode rows were created by playback.
    private static func hasSeriesWatchedState(_ meta: NuvioMeta) -> Bool {
        guard let videos = meta.videos, !videos.isEmpty else { return false }
        return CatalogWatchedPolicy.hasWatchedAllAiredEpisodes(
            videos: videos,
            watchedEpisodeKeys: catalogWatchedEpisodeKeys(meta: meta)
        )
    }

    /// Creates the local title marker and the episode rows needed for a
    /// completed-series mark in one durable write. Existing special and
    /// upcoming rows are intentionally retained, but eligible episode rows
    /// are replaced with the current source attribution and timestamp.
    @discardableResult
    private static func markSeriesWatched(_ meta: NuvioMeta) -> Bool {
        let episodesBySeason = airedRegularEpisodeNumbers(bySeason: meta)
        // A complete guide with no aired regular episodes has nothing that a
        // whole-series action is allowed to mark. A missing guide is retained
        // as a title-only fallback for compact catalog cards.
        if meta.videos != nil, episodesBySeason.isEmpty { return false }
        let current = items()
        let watchedAt = Date()
        let source = TraktSettingsStore.watchProgressSource(in: ProfileSettings.current)
        let episodeItems = episodesBySeason
            .keys
            .sorted()
            .flatMap { season in
                (episodesBySeason[season] ?? []).sorted().map { episode in
                    manualMark(
                        meta: meta,
                        watchedAt: watchedAt,
                        season: season,
                        episode: episode,
                        source: source,
                        currentItems: current
                    )
                }
            }
        let episodeKeys = Set(episodeItems.compactMap { item -> String? in
            guard let season = item.season, let episode = item.episode else { return nil }
            return String(season) + ":" + String(episode)
        })
        let titleItem = manualMark(
            meta: meta,
            watchedAt: watchedAt,
            season: nil,
            episode: nil,
            source: source,
            currentItems: current
        )
        let updated = [titleItem] + episodeItems + current.filter { item in
            guard sameContent(item.meta, meta) else { return true }
            guard let season = item.season, let episode = item.episode else {
                return false
            }
            return !episodeKeys.contains(String(season) + ":" + String(episode))
        }
        guard persist(updated) else { return false }

        clearTombstone(meta: meta, season: nil, episode: nil)
        for item in episodeItems {
            guard let season = item.season, let episode = item.episode else { continue }
            clearTombstone(meta: meta, season: season, episode: episode)
            ContinueWatchingStore.markLedgerWatched(meta: meta, season: season, episode: episode)
        }
        ContinueWatchingStore.removeWatched(episodeItems)
        ContinueWatchingDismissStore.clear(contentId: meta.id)
        syncSeriesWatchedEpisodes(meta, episodesBySeason: episodesBySeason, isWatched: true)
        return true
    }

    /// Removes the aggregate title marker and all aired regular episode rows
    /// for a series. Specials and unaired rows are deliberately retained so a
    /// future release or a separately watched special is not changed by the
    /// whole-series control.
    @discardableResult
    private static func removeSeriesWatched(_ meta: NuvioMeta) -> Bool {
        let episodesBySeason = airedRegularEpisodeNumbers(bySeason: meta)
        let episodeKeys = Set(episodesBySeason.flatMap { season, episodes in
            episodes.map { String(season) + ":" + String($0) }
        })
        let currentItems = items()
        let removedTitle = currentItems.first {
            sameContent($0.meta, meta) && $0.season == nil && $0.episode == nil
        }
        let resetBindings = unwatchResetProviderBindings(in: ProfileSettings.current, profileId: activeProfileId)
        let updated = removingWatchedRows(currentItems, resetBindings: resetBindings) { item in
            guard sameContent(item.meta, meta) else { return false }
            guard let season = item.season, let episode = item.episode else { return true }
            return episodeKeys.contains(String(season) + ":" + String(episode))
        }
        guard persist(updated) else { return false }

        let titleMeta = removedTitle?.meta ?? meta.persistenceSnapshot
        addTombstone(meta: titleMeta, season: nil, episode: nil)
        enqueueTraktRemovalIfConnected(meta: titleMeta, season: nil, episode: nil)
        for season in episodesBySeason.keys.sorted() {
            for episode in (episodesBySeason[season] ?? []).sorted() {
                addTombstone(meta: meta, season: season, episode: episode)
            }
        }
        syncSeriesWatchedEpisodes(meta, episodesBySeason: episodesBySeason, isWatched: false)
        retireCompletedLedgerRows(meta: meta, season: nil, episodes: nil)
        return true
    }

    /// Uses the same completion policy as catalog badges: season zero and
    /// episode zero are specials, while a missing release date is treated as
    /// aired by ``EpisodeReleasePolicy`` for compatibility with existing
    /// metadata providers.
    private static func airedRegularEpisodeNumbers(bySeason meta: NuvioMeta) -> [Int: Set<Int>] {
        let videos = meta.videos ?? []
        let seriesHasDatedEpisodes = EpisodeReleasePolicy.hasDatedEpisodes(in: videos)
        return Dictionary(grouping: videos.filter {
            $0.season > 0 && $0.episode > 0
                && EpisodeReleasePolicy.hasAired($0.released, seriesHasDatedEpisodes: seriesHasDatedEpisodes)
        }, by: \.season).mapValues { Set($0.map(\.episode)) }
    }

    /// Sends only the concrete aired episode rows to remote history services.
    /// A bare series mutation can be interpreted as the entire show, including
    /// specials and future episodes, so it is deliberately never sent here.
    private static func syncSeriesWatchedEpisodes(
        _ meta: NuvioMeta,
        episodesBySeason: [Int: Set<Int>],
        isWatched: Bool
    ) {
        let store = ProfileSettings.current
        let profileId = activeProfileId
        for season in episodesBySeason.keys.sorted() {
            let episodes = (episodesBySeason[season] ?? []).sorted()
            guard !episodes.isEmpty else { continue }
            if RemoteTrackingState.shouldMirrorWatchedHistoryToTrakt(in: store) {
                for episode in episodes {
                    _ = enqueuePendingTraktMutation(
                        meta: meta,
                        season: season,
                        episode: episode,
                        isWatched: isWatched,
                        store: store,
                        profileId: profileId
                    )
                }
                schedulePendingProviderFlush(.trakt, store: store, profileId: profileId)
            }
            if RemoteTrackingState.shouldSyncWatchedHistory(to: .simkl, in: store) {
                Task {
                    _ = await SimklHistoryService.setWatched(
                        meta,
                        season: season,
                        episodes: episodes,
                        isWatched: isWatched,
                        store: store
                    )
                }
            }
            if RemoteTrackingState.shouldSyncWatchedHistory(to: .mdblist, in: store) {
                Task { @MainActor in
                    _ = await MdbListProgressService.setWatched(
                        meta,
                        season: season,
                        episodes: episodes,
                        isWatched: isWatched,
                        store: store,
                        profileScope: profileId
                    )
                }
            }
            if TraktSettingsStore.watchProgressSource(in: store) == .wetrakr
                || RemoteTrackingState.isScrobbleEnabled(for: .wetrakr, in: store) {
                for episode in episodes {
                    _ = enqueueSelectedWeTrakrMutation(
                        meta: meta,
                        season: season,
                        episode: episode,
                        isWatched: isWatched,
                        store: store,
                        profileId: profileId
                    )
                }
                schedulePendingProviderFlush(.wetrakr, store: store, profileId: profileId)
            }
        }
    }

    /// Episode equivalent of the working movie/title toggle. It uses the same
    /// durable local store and Trakt mutation path as playback completion.
    @discardableResult
    static func toggleEpisode(meta: NuvioMeta, season: Int, episode: Int) -> Bool {
        if containsEpisode(meta: meta, season: season, episode: episode) {
            removeEpisode(meta: meta, season: season, episode: episode)
        } else {
            markWatched(meta, season: season, episode: episode)
        }
        return containsEpisode(meta: meta, season: season, episode: episode)
    }

    /// Marks or clears every listed episode of one season in a single write.
    ///
    /// Looping ``toggleEpisode(meta:season:episode:)`` would re-read and re-persist
    /// the whole watched file per episode and send one request per episode to the
    /// backend — a twenty-episode season is twenty of each, and Simkl serialises
    /// writes behind a 20-second lock. The rows written here are identical to the
    /// ones ``markWatched(_:season:episode:)`` writes, so checkmarks, Continue
    /// Watching and sync attribution can't tell the two paths apart.
    @discardableResult
    static func setSeasonWatched(
        meta: NuvioMeta,
        season: Int,
        episodes: [Int],
        isWatched: Bool
    ) -> Bool {
        let episodeNumbers = Set(episodes)
        guard !episodeNumbers.isEmpty else { return false }

        let current = items()
        let snapshot = meta.persistenceSnapshot
        let watchedAt = Date()
        let source = TraktSettingsStore.watchProgressSource(in: ProfileSettings.current)
        let untouched = current.filter { item in
            guard sameContent(item.meta, meta), item.season == season,
                  let episode = item.episode else { return true }
            return !episodeNumbers.contains(episode)
        }
        let written = episodeNumbers.sorted().map { episode in
            manualMark(
                meta: meta,
                watchedAt: watchedAt,
                season: season,
                episode: episode,
                source: source,
                currentItems: current
            )
        }
        let resetBindings = isWatched
            ? []
            : unwatchResetProviderBindings(in: ProfileSettings.current, profileId: activeProfileId)
        let updated = isWatched
            ? written + untouched
            : removingWatchedRows(current, resetBindings: resetBindings) { item in
                guard sameContent(item.meta, meta), item.season == season,
                      let episode = item.episode else { return false }
                return episodeNumbers.contains(episode)
            }
        guard persist(updated) else { return false }

        for episode in episodeNumbers.sorted() {
            if isWatched {
                clearTombstone(meta: meta, season: season, episode: episode)
            } else {
                addTombstone(meta: snapshot, season: season, episode: episode)
            }
        }
        if isWatched {
            // Same ordering rule as the single-episode path: resume progress is
            // only dropped once the marks it is being replaced by are durable.
            ContinueWatchingStore.removeWatched(written)
            ContinueWatchingDismissStore.clear(contentId: meta.id)
        } else {
            retireCompletedLedgerRows(meta: meta, season: season, episodes: episodeNumbers.sorted())
        }

        let traktStore = ProfileSettings.current
        if RemoteTrackingState.shouldMirrorWatchedHistoryToTrakt(in: traktStore) {
            let profileId = activeProfileId
            // The pending ledger stays per episode — it is what confirms and
            // retries each row individually on the next pull.
            for episode in episodeNumbers.sorted() {
                _ = enqueuePendingTraktMutation(
                    meta: meta,
                    season: season,
                    episode: episode,
                    isWatched: isWatched,
                    store: traktStore,
                    profileId: profileId
                )
            }
            schedulePendingProviderFlush(.trakt, store: traktStore, profileId: profileId)
        }
        if RemoteTrackingState.shouldSyncWatchedHistory(to: .simkl, in: traktStore) {
            Task {
                _ = await SimklHistoryService.setWatched(
                    meta,
                    season: season,
                    episodes: episodeNumbers.sorted(),
                    isWatched: isWatched,
                    store: traktStore
                )
            }
        }
        if RemoteTrackingState.shouldSyncWatchedHistory(to: .mdblist, in: traktStore) {
            Task { @MainActor in
                _ = await MdbListProgressService.setWatched(
                    meta,
                    season: season,
                    episodes: episodeNumbers.sorted(),
                    isWatched: isWatched,
                    store: traktStore,
                    profileScope: activeProfileId
                )
            }
        }
        if TraktSettingsStore.watchProgressSource(in: traktStore) == .wetrakr
            || RemoteTrackingState.isScrobbleEnabled(for: .wetrakr, in: traktStore) {
            for episode in episodeNumbers.sorted() {
                _ = enqueueSelectedWeTrakrMutation(
                    meta: meta,
                    season: season,
                    episode: episode,
                    isWatched: isWatched,
                    store: traktStore,
                    profileId: activeProfileId
                )
            }
            schedulePendingProviderFlush(.wetrakr, store: traktStore, profileId: activeProfileId)
        }
        // Season actions write episode rows (the same rows playback uses), so
        // reconcile the local aggregate marker as well. This makes the
        // portrait card checkmark appear as soon as manually marking seasons
        // completes every aired regular episode in the series, and removes it
        // again when any season is marked unwatched.
        reconcileWholeSeriesMarker(for: meta)
        return true
    }

    /// Marks all episodes up to and including the specified episode as watched in a single write.
    ///
    /// For regular series (season > 0), this marks all aired regular episodes in preceding seasons
    /// and all aired episodes in the current season up to `episode` (including the target episode).
    /// For specials (season <= 0), this marks all specials in season 0 up to `episode`.
    @discardableResult
    static func markWatchedUpTo(
        meta: NuvioMeta,
        season: Int,
        episode: Int
    ) -> Bool {
        var episodesBySeason: [Int: Set<Int>] = [:]

        if let videos = meta.videos, !videos.isEmpty {
            if season > 0 {
                let seriesHasDatedEpisodes = EpisodeReleasePolicy.hasDatedEpisodes(in: videos)
                let eligible = videos.filter { v in
                    guard v.season > 0, v.episode > 0 else { return false }
                    if v.season < season {
                        return EpisodeReleasePolicy.hasAired(v.released, seriesHasDatedEpisodes: seriesHasDatedEpisodes)
                    } else if v.season == season {
                        return v.episode <= episode && (EpisodeReleasePolicy.hasAired(v.released, seriesHasDatedEpisodes: seriesHasDatedEpisodes) || v.episode == episode)
                    } else {
                        return false
                    }
                }
                episodesBySeason = Dictionary(grouping: eligible, by: \.season)
                    .mapValues { Set($0.map(\.episode)) }
            } else {
                let eligible = videos.filter { v in
                    v.season == season && v.episode <= episode
                }
                episodesBySeason = Dictionary(grouping: eligible, by: \.season)
                    .mapValues { Set($0.map(\.episode)) }
            }
        }

        // Always ensure at least the targeted episode is included
        episodesBySeason[season, default: []].insert(episode)
        if season > 0 && (episodesBySeason[season]?.count ?? 0) <= 1 && episode > 1 && (meta.videos == nil || meta.videos?.isEmpty == true) {
            // Fallback when meta.videos is not populated: mark 1...episode for this season
            episodesBySeason[season] = Set(1...episode)
        }

        let current = items()
        let watchedAt = Date()
        let source = TraktSettingsStore.watchProgressSource(in: ProfileSettings.current)

        let written = episodesBySeason.keys.sorted().flatMap { s in
            (episodesBySeason[s] ?? []).sorted().map { ep in
                manualMark(
                    meta: meta,
                    watchedAt: watchedAt,
                    season: s,
                    episode: ep,
                    source: source,
                    currentItems: current
                )
            }
        }

        guard !written.isEmpty else { return false }

        let writtenKeys = Set(written.compactMap { item -> String? in
            guard let s = item.season, let ep = item.episode else { return nil }
            return "\(s):\(ep)"
        })

        let untouched = current.filter { item in
            guard sameContent(item.meta, meta),
                  let s = item.season,
                  let ep = item.episode else { return true }
            return !writtenKeys.contains("\(s):\(ep)")
        }

        guard persist(written + untouched) else { return false }

        for item in written {
            guard let s = item.season, let ep = item.episode else { continue }
            clearTombstone(meta: meta, season: s, episode: ep)
            ContinueWatchingStore.markLedgerWatched(meta: meta, season: s, episode: ep)
        }

        ContinueWatchingStore.removeWatched(written)
        if meta.isSeries {
            ContinueWatchingDismissStore.clear(contentId: meta.id)
        }

        let markedAt = watchedAt
        for item in written {
            Task { @MainActor in
                TraktProgressService.forgetLocalPlayback(
                    meta: meta,
                    season: item.season,
                    episode: item.episode,
                    recordedNoLaterThan: markedAt,
                    notify: false
                )
            }
        }

        syncSeriesWatchedEpisodes(meta, episodesBySeason: episodesBySeason, isWatched: true)
        reconcileWholeSeriesMarker(for: meta)
        return true
    }

    /// Keeps the local title marker in sync with episode-level season actions.
    /// The marker is only a local UI/indexing aid; remote history remains
    /// episode-based so specials and unaired episodes are never implied.
    private static func reconcileWholeSeriesMarker(for meta: NuvioMeta) {
        guard normalizedType(meta.canonicalType) == "series",
              let videos = meta.videos,
              !videos.isEmpty else { return }

        let allAiredEpisodesWatched = CatalogWatchedPolicy.hasWatchedAllAiredEpisodes(
            videos: videos,
            watchedEpisodeKeys: catalogWatchedEpisodeKeys(meta: meta)
        )
        let matchesSeries: (WatchedStoreItem) -> Bool = { item in
            item.season == nil && item.episode == nil
                && (sameContent(item.meta, meta) || sameCatalogSeriesTitle(item.meta, meta))
        }
        let current = items()
        let hasTitleMarker = current.contains(where: matchesSeries)
        guard allAiredEpisodesWatched != hasTitleMarker else { return }

        let updated: [WatchedStoreItem]
        if allAiredEpisodesWatched {
            let source = TraktSettingsStore.watchProgressSource(in: ProfileSettings.current)
            let marker = manualMark(
                meta: meta,
                watchedAt: Date(),
                season: nil,
                episode: nil,
                source: source,
                currentItems: current
            )
            updated = [marker] + current.filter { !matchesSeries($0) }
        } else {
            updated = current.filter { !matchesSeries($0) }
        }
        // Retain deletion protection until the replacement watched state is durable.
        guard persist(updated) else { return }
        if allAiredEpisodesWatched {
            clearTombstone(meta: meta, season: nil, episode: nil)
        }
    }

    private static func manualMark(
        meta: NuvioMeta,
        watchedAt: Date,
        season: Int?,
        episode: Int?,
        source: TraktWatchProgressSource,
        currentItems: [WatchedStoreItem]
    ) -> WatchedStoreItem {
        let matching = currentItems.filter {
            sameContent($0.meta, meta) && $0.season == season && $0.episode == episode
        }
        var sources: Set<String> = [source.rawValue]
        var countsBySource: [String: Int] = [:]
        var accountIDsBySource: [String: String] = [:]
        var changedAtBySource: [String: Date] = [:]
        var stateBySource: [String: Bool] = [:]
        var lastIDsBySource: [String: String] = [:]
        var lastIDDates: [String: Date] = [:]
        var pendingCompletions: [WatchedPlaybackCompletionUpload] = []
        var pendingLibraryMutations: [WatchedLibraryMutationUpload] = []
        var legacyUnattributed = false
        for item in matching {
            legacyUnattributed = legacyUnattributed || item.legacyUnattributed
            sources.formUnion(item.sources)
            for (provider, count) in item.watchCountsBySource {
                countsBySource[provider] = max(countsBySource[provider] ?? 0, count)
            }
            for (provider, accountID) in item.sourceAccountIDsBySource {
                accountIDsBySource[provider] = accountID
            }
            for (provider, changedAt) in item.sourceChangedAtBySource {
                if changedAt >= (changedAtBySource[provider] ?? .distantPast) {
                    changedAtBySource[provider] = changedAt
                    stateBySource[provider] = item.sourceStateBySource[provider]
                }
            }
            for (provider, completionID) in item.lastCountedPlaybackIDsBySource {
                if item.watchedAt >= (lastIDDates[provider] ?? .distantPast) {
                    lastIDDates[provider] = item.watchedAt
                    lastIDsBySource[provider] = completionID
                }
            }
            pendingCompletions = mergedPlaybackCompletions(
                pendingCompletions + item.pendingPlaybackCompletions
            )
            pendingLibraryMutations = mergedLibraryMutations(
                pendingLibraryMutations + item.pendingLibraryMutations
            )
        }
        if let accountID = libraryAccountBinding(
            for: source,
            in: ProfileSettings.store(for: activeProfileId),
            profileId: activeProfileId
        ) {
            accountIDsBySource[source.rawValue] = accountID
        }
        changedAtBySource[source.rawValue] = watchedAt
        stateBySource[source.rawValue] = true
        return WatchedStoreItem(
            meta: meta.persistenceSnapshot,
            watchedAt: watchedAt,
            season: season,
            episode: episode,
            sources: sources,
            watchCountsBySource: countsBySource,
            sourceAccountIDsBySource: accountIDsBySource,
            sourceChangedAtBySource: changedAtBySource,
            sourceStateBySource: stateBySource,
            lastCountedPlaybackIDsBySource: lastIDsBySource,
            pendingPlaybackCompletions: pendingCompletions,
            pendingLibraryMutations: pendingLibraryMutations,
            legacyUnattributed: legacyUnattributed
        )
    }

    private static func mergedPlaybackCompletions(
        _ events: [WatchedPlaybackCompletionUpload]
    ) -> [WatchedPlaybackCompletionUpload] {
        var byID: [String: WatchedPlaybackCompletionUpload] = [:]
        for event in events where byID[event.id] == nil {
            byID[event.id] = event
        }
        return byID.values.sorted {
            if $0.watchedAt != $1.watchedAt { return $0.watchedAt < $1.watchedAt }
            return $0.id < $1.id
        }
    }

    private static func mergedLibraryMutations(
        _ events: [WatchedLibraryMutationUpload]
    ) -> [WatchedLibraryMutationUpload] {
        var byID: [String: WatchedLibraryMutationUpload] = [:]
        for event in events where byID[event.id] == nil {
            byID[event.id] = event
        }
        return byID.values.sorted {
            if $0.changedAt != $1.changedAt { return $0.changedAt < $1.changedAt }
            return $0.id < $1.id
        }
    }

    @discardableResult
    static func recordPlaybackCompletion(
        _ meta: NuvioMeta,
        season: Int? = nil,
        episode: Int? = nil,
        completionID: String,
        source capturedSource: TraktWatchProgressSource? = nil,
        completionAccounts: [String: String]? = nil
    ) -> Bool {
        let completionID = completionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !completionID.isEmpty else { return false }

        let settings = ProfileSettings.current
        let source = capturedSource ?? TraktSettingsStore.watchProgressSource(in: settings)
        let sourceKey = source.rawValue
        let profileId = activeProfileId
        let completionTargets = playbackCompletionTargets(
            selectedSource: source,
            settings: settings,
            profileId: profileId,
            capturedAccounts: completionAccounts
        )
        cacheLock.lock()
        let current = itemsLocked(profileId: profileId)
        let matching = current.filter {
            sameContent($0.meta, meta) && $0.season == season && $0.episode == episode
        }
        let existing = mergedByIdentity(matching).first
        if let alreadyCountedID = existing?.lastCountedPlaybackIDsBySource.first(where: {
            $0.key.caseInsensitiveCompare(sourceKey) == .orderedSame
        })?.value, alreadyCountedID == completionID {
            cacheLock.unlock()
            return true
        }

        var targetSourceKeys: Set<String> = [sourceKey]
        for activeSource in RemoteTrackingState.activeScrobbleSources(in: settings) {
            targetSourceKeys.insert(activeSource.rawValue)
        }
        if RemoteTrackingState.isNuvioSyncScrobbleEnabled(in: settings) {
            targetSourceKeys.insert(TraktWatchProgressSource.nuvioSync.rawValue)
        }
        for target in completionTargets {
            targetSourceKeys.insert(target.provider.rawValue)
        }

        var countsBySource = existing?.watchCountsBySource ?? [:]
        for key in targetSourceKeys {
            let priorCount: Int
            if let storedCount = countsBySource.first(where: {
                $0.key.caseInsensitiveCompare(key) == .orderedSame
            })?.value {
                priorCount = max(1, storedCount)
            } else if existing?.pendingPlaybackCompletions.isEmpty == false {
                priorCount = 0
            } else if (existing?.sources.isEmpty == true && existing?.watchCountsBySource.isEmpty == true)
                || existing?.sources.contains(where: {
                    $0.caseInsensitiveCompare(key) == .orderedSame
                }) == true {
                priorCount = 1
            } else {
                priorCount = 0
            }
            countsBySource[key] = priorCount + 1
        }

        let watchedAt = Date()
        var lastIDsBySource = existing?.lastCountedPlaybackIDsBySource ?? [:]
        var accountIDsBySource = existing?.sourceAccountIDsBySource ?? [:]
        var changedAtBySource = existing?.sourceChangedAtBySource ?? [:]
        var sourceStates = existing?.sourceStateBySource ?? [:]
        for key in targetSourceKeys {
            lastIDsBySource[key] = completionID
            if let provider = TraktWatchProgressSource(rawValue: key),
               let accountID = libraryAccountBinding(for: provider, in: settings, profileId: profileId) {
                accountIDsBySource[key] = accountID
            }
            changedAtBySource[key] = watchedAt
            sourceStates[key] = true
        }
        var pendingCompletions = existing?.pendingPlaybackCompletions ?? []
        for target in completionTargets {
            let event = WatchedPlaybackCompletionUpload(
                completionID: completionID,
                provider: target.provider,
                accountID: target.accountID,
                meta: meta,
                season: season,
                episode: episode,
                watchedAt: watchedAt
            )
            guard !pendingCompletions.contains(where: { $0.id == event.id }) else { continue }
            pendingCompletions.append(event)
        }
        let item = WatchedStoreItem(
            meta: meta.persistenceSnapshot,
            watchedAt: watchedAt,
            season: season,
            episode: episode,
            sources: (existing?.sources ?? []).union(targetSourceKeys),
            watchCountsBySource: countsBySource,
            sourceAccountIDsBySource: accountIDsBySource,
            sourceChangedAtBySource: changedAtBySource,
            sourceStateBySource: sourceStates,
            lastCountedPlaybackIDsBySource: lastIDsBySource,
            pendingPlaybackCompletions: pendingCompletions,
            pendingLibraryMutations: existing?.pendingLibraryMutations ?? [],
            legacyUnattributed: existing?.legacyUnattributed ?? false
        )
        let updated = [item] + current.filter {
            !(sameContent($0.meta, meta) && $0.season == season && $0.episode == episode)
        }
        let saved = persistLocked(updated, profileId: profileId)
        cacheLock.unlock()
        guard saved else { return false }
        finishPersistedWatchedMark(item, meta: meta, source: source, profileId: profileId)
        return true
    }

    private static func playbackCompletionTargets(
        selectedSource: TraktWatchProgressSource,
        settings: UserDefaults,
        profileId: String?,
        capturedAccounts: [String: String]?
    ) -> [(provider: TraktWatchProgressSource, accountID: String?)] {
        var targets: [(provider: TraktWatchProgressSource, accountID: String?)] = []
        func capturedAccount(_ provider: TraktWatchProgressSource) -> String? {
            guard let value = capturedAccounts?.first(where: {
                $0.key.caseInsensitiveCompare(provider.rawValue) == .orderedSame
            })?.value, !value.isEmpty else { return nil }
            return value
        }

        func appendTarget(provider: TraktWatchProgressSource, accountID: String?) {
            guard !targets.contains(where: { $0.provider == provider }) else { return }
            targets.append((provider, accountID))
        }

        if let capturedAccounts {
            switch selectedSource {
            case .trakt:
                appendTarget(provider: .trakt, accountID: capturedAccount(.trakt))
            case .wetrakr:
                appendTarget(provider: .wetrakr, accountID: capturedAccount(.wetrakr))
            default:
                break
            }
            if capturedAccounts.keys.contains(where: {
                $0.caseInsensitiveCompare(TraktWatchProgressSource.trakt.rawValue) == .orderedSame
            }) {
                appendTarget(provider: .trakt, accountID: capturedAccount(.trakt))
            }
            if capturedAccounts.keys.contains(where: {
                $0.caseInsensitiveCompare(TraktWatchProgressSource.wetrakr.rawValue) == .orderedSame
            }) {
                appendTarget(provider: .wetrakr, accountID: capturedAccount(.wetrakr))
            }
        } else {
            if selectedSource == .trakt
                || RemoteTrackingState.isScrobbleEnabled(for: .trakt, in: settings)
                || RemoteTrackingState.shouldMirrorWatchedHistoryToTrakt(in: settings) {
                appendTarget(provider: .trakt, accountID: TraktHistoryService.completionAccountID(in: settings, profileId: profileId))
            }
            if selectedSource == .wetrakr
                || RemoteTrackingState.isScrobbleEnabled(for: .wetrakr, in: settings) {
                appendTarget(provider: .wetrakr, accountID: currentWeTrakrCompletionAccountID(in: settings, profileId: profileId))
            }
        }
        return targets
    }

    /// Metadata sent by the two outbox providers is immutable and identity-only.
    static func playbackCompletionMetaSnapshot(_ meta: NuvioMeta) -> NuvioMeta {
        NuvioMeta(
            id: meta.id,
            name: meta.name,
            imdbId: meta.imdbId,
            tmdbId: meta.tmdbId,
            type: meta.canonicalType,
            year: meta.year
        )
    }

    private static func currentWeTrakrCompletionAccountID(
        in settings: UserDefaults,
        profileId: String?
    ) -> String? {
        guard ProfileSettings.isActiveStore(settings),
              let state = WeTrakrRuntimeSession.authenticatedState(store: settings, profileScope: profileId),
              let rawAccountID = state.accountID else { return nil }
        let accountID = rawAccountID.trimmingCharacters(in: .whitespacesAndNewlines)
        return accountID.isEmpty ? nil : accountID
    }

    private static func finishPersistedWatchedMark(
        _ item: WatchedStoreItem,
        meta: NuvioMeta,
        source: TraktWatchProgressSource,
        profileId: String?
    ) {
        clearTombstone(meta: meta, season: item.season, episode: item.episode)
        if meta.isSeries {
            ContinueWatchingDismissStore.clear(contentId: meta.id)
        }

        ContinueWatchingStore.markLedgerWatched(meta: meta, season: item.season, episode: item.episode)
        ContinueWatchingStore.removeWatched([item])
        let markedAt = item.watchedAt
        Task { @MainActor in
            TraktProgressService.forgetLocalPlaybackForCompletion(
                meta: meta,
                season: item.season,
                episode: item.episode,
                profileId: profileId,
                recordedNoLaterThan: markedAt,
                notify: true
            )
        }
        let traktStore = ProfileSettings.store(for: profileId)
        if source != .trakt && source != .wetrakr,
           item.pendingPlaybackCompletions.contains(where: {
               $0.provider == TraktWatchProgressSource.trakt.rawValue && $0.accountID != nil
           }) {
            Task {
                _ = await TraktHistoryService.flushPendingPlaybackCompletions(
                    store: traktStore,
                    profileId: profileId
                )
            }
        }
        if source != .trakt && source != .wetrakr,
           item.pendingPlaybackCompletions.contains(where: {
               $0.provider == TraktWatchProgressSource.wetrakr.rawValue && $0.accountID != nil
           }) {
            Task { @MainActor in
                _ = await WeTrakrProgressService.flushPendingPlaybackCompletions(
                    store: traktStore,
                    profileId: profileId
                )
            }
        }
        if RemoteTrackingState.shouldSyncWatchedHistory(to: .simkl, in: traktStore) {
            Task {
                _ = await SimklHistoryService.setWatched(
                    meta,
                    season: item.season,
                    episode: item.episode,
                    isWatched: true,
                    store: traktStore
                )
            }
        }
        if RemoteTrackingState.shouldSyncWatchedHistory(to: .mdblist, in: traktStore) {
            Task { @MainActor in
                _ = await MdbListProgressService.setWatched(
                    meta,
                    season: item.season,
                    episode: item.episode,
                    isWatched: true,
                    store: traktStore,
                    profileScope: activeProfileId
                )
            }
        }
    }

    @discardableResult
    static func markWatched(_ meta: NuvioMeta, season: Int? = nil, episode: Int? = nil) -> Bool {
        print("[WatchedStore] markWatched called: meta=\(meta.id), S\(season.map(String.init) ?? "nil")E\(episode.map(String.init) ?? "nil")")
        // A new mark is attributed to the selected backend immediately. Trakt
        // is also mirrored when connected, even if another backend owns resume.
        let current = items()
        let source = TraktSettingsStore.watchProgressSource(in: ProfileSettings.current)
        let item = manualMark(
            meta: meta,
            watchedAt: Date(),
            season: season,
            episode: episode,
            source: source,
            currentItems: current
        )
        let updated = [item] + current.filter {
            !(sameContent($0.meta, meta)
                && $0.season == season && $0.episode == episode)
        }
        guard persist(updated) else { return false }
        // The mark is durable now, so it is safe to cancel any pending remote
        // delete. A failed watched-list write must leave that protection intact.
        clearTombstone(meta: meta, season: season, episode: episode)

        if meta.isSeries {
            ContinueWatchingDismissStore.clear(contentId: meta.id)
        }

        // Only clear Continue Watching after the watched mark is durable, so a
        // failed write does not drop resume progress with nothing to replace it.
        // The rendered row, the raw ledger it is rebuilt from, and the remote
        // provider's optimistic layer all have to be cleared: leaving any one of
        // them holding this episode puts the resume bar back on the next render.
        ContinueWatchingStore.markLedgerWatched(meta: meta, season: season, episode: episode)
        ContinueWatchingStore.removeWatched([item])
        let markedAt = item.watchedAt
        let completionProfileId = activeProfileId
        Task { @MainActor in
            TraktProgressService.forgetLocalPlaybackForCompletion(
                meta: meta,
                season: season,
                episode: episode,
                profileId: completionProfileId,
                recordedNoLaterThan: markedAt,
                notify: true
            )
        }
        let traktStore = ProfileSettings.current
        if RemoteTrackingState.shouldMirrorWatchedHistoryToTrakt(in: traktStore) {
            let profileId = activeProfileId
            _ = enqueuePendingTraktMutation(
                meta: meta,
                season: season,
                episode: episode,
                isWatched: true,
                store: traktStore,
                profileId: profileId
            )
            schedulePendingProviderFlush(.trakt, store: traktStore, profileId: profileId)
        }
        if RemoteTrackingState.shouldSyncWatchedHistory(to: .simkl, in: traktStore) {
            Task {
                _ = await SimklHistoryService.setWatched(
                    meta,
                    season: season,
                    episode: episode,
                    isWatched: true,
                    store: traktStore
                )
            }
        }
        if RemoteTrackingState.shouldSyncWatchedHistory(to: .mdblist, in: traktStore) {
            Task { @MainActor in
                _ = await MdbListProgressService.setWatched(
                    meta,
                    season: season,
                    episode: episode,
                    isWatched: true,
                    store: traktStore,
                    profileScope: activeProfileId
                )
            }
        }
        if TraktSettingsStore.watchProgressSource(in: traktStore) == .wetrakr
            || RemoteTrackingState.isScrobbleEnabled(for: .wetrakr, in: traktStore) {
            _ = enqueueSelectedWeTrakrMutation(
                meta: meta,
                season: season,
                episode: episode,
                isWatched: true,
                store: traktStore,
                profileId: activeProfileId
            )
            schedulePendingProviderFlush(.wetrakr, store: traktStore, profileId: activeProfileId)
        }
        return true
    }

    @discardableResult
    static func remove(meta: NuvioMeta) -> Bool {
        let currentItems = items()
        let removed = currentItems.first {
            sameContent($0.meta, meta) && $0.season == nil && $0.episode == nil
        }
        let resetBindings = unwatchResetProviderBindings(in: ProfileSettings.current, profileId: activeProfileId)
        let updated = removingWatchedRows(currentItems, resetBindings: resetBindings) {
            sameContent($0.meta, meta) && $0.season == nil && $0.episode == nil
        }
        guard persist(updated) else { return false }
        let removedMeta = removed?.meta ?? meta.persistenceSnapshot
        addTombstone(meta: removedMeta, season: nil, episode: nil)
        enqueueTraktRemovalIfConnected(meta: removedMeta, season: nil, episode: nil)
        retireCompletedLedgerRows(meta: removedMeta, season: nil, episodes: nil)
        return true
    }

    private static func unwatchResetProviderBindings(
        in settings: UserDefaults,
        profileId: String?
    ) -> Set<PlaybackProviderAccountBinding> {
        let selectedSource = TraktSettingsStore.watchProgressSource(in: settings)
        var bindings: Set<PlaybackProviderAccountBinding> = []
        if selectedSource == .trakt
            || RemoteTrackingState.isScrobbleEnabled(for: .trakt, in: settings)
            || RemoteTrackingState.shouldMirrorWatchedHistoryToTrakt(in: settings) {
            if let accountID = TraktHistoryService.completionAccountID(in: settings, profileId: profileId) {
                bindings.insert(PlaybackProviderAccountBinding(
                    provider: TraktWatchProgressSource.trakt.rawValue,
                    accountID: accountID
                ))
            }
        }
        if selectedSource == .wetrakr
            || RemoteTrackingState.isScrobbleEnabled(for: .wetrakr, in: settings) {
            if let accountID = currentWeTrakrCompletionAccountID(in: settings, profileId: profileId) {
                bindings.insert(PlaybackProviderAccountBinding(
                    provider: TraktWatchProgressSource.wetrakr.rawValue,
                    accountID: accountID
                ))
            }
        }
        return bindings
    }

    /// Explicit unwatch drops locally visible state and cancels only provider
    /// uploads that the action will reset. Other provider events stay in a
    /// hidden outbox-only row until their own account drains them.
    static func removingWatchedRows(
        _ current: [WatchedStoreItem],
        resetBindings: Set<PlaybackProviderAccountBinding>,
        matching predicate: (WatchedStoreItem) -> Bool
    ) -> [WatchedStoreItem] {
        current.compactMap { item in
            guard predicate(item) else { return item }
            let remainingEvents = item.pendingPlaybackCompletions.filter { event in
                !resetBindings.contains(where: {
                    $0.provider.caseInsensitiveCompare(event.provider) == .orderedSame
                        && $0.accountID == event.accountID
                })
            }
            let remainingLibraryMutations = item.pendingLibraryMutations
            guard !remainingEvents.isEmpty || !remainingLibraryMutations.isEmpty else { return nil }
            var outboxOnly = item
            outboxOnly.sources = []
            outboxOnly.watchCountsBySource = [:]
            outboxOnly.lastCountedPlaybackIDsBySource = [:]
            outboxOnly.pendingPlaybackCompletions = remainingEvents
            outboxOnly.legacyUnattributed = false
            return outboxOnly
        }
    }

    /// Removes the whole-title mark only; per-episode history stays. Leaves a
    /// tombstone so the next sync deletes the remote row instead of pulling the
    /// mark right back. Tombstone is written only after the local list saves.
    @discardableResult
    static func remove(metaId: String, type: String) -> Bool {
        let currentItems = items()
        let resetBindings = unwatchResetProviderBindings(in: ProfileSettings.current, profileId: activeProfileId)
        let removed = currentItems.first {
            $0.meta.id == metaId
                && $0.meta.type.caseInsensitiveCompare(type) == .orderedSame
                && $0.season == nil && $0.episode == nil
        }
        let updated = removingWatchedRows(currentItems, resetBindings: resetBindings) {
            $0.meta.id == metaId
                && $0.meta.type.caseInsensitiveCompare(type) == .orderedSame
                && $0.season == nil && $0.episode == nil
        }
        guard persist(updated) else { return false }
        guard let removed else { return true }
        addTombstone(meta: removed.meta, season: nil, episode: nil)
        enqueueTraktRemovalIfConnected(meta: removed.meta, season: nil, episode: nil)
        retireCompletedLedgerRows(meta: removed.meta, season: nil, episodes: nil)
        return true
    }

    @discardableResult
    static func removeEpisode(meta: NuvioMeta, season: Int, episode: Int) -> Bool {
        let currentItems = items()
        let resetBindings = unwatchResetProviderBindings(in: ProfileSettings.current, profileId: activeProfileId)
        let updated = removingWatchedRows(currentItems, resetBindings: resetBindings) {
            sameContent($0.meta, meta) && $0.season == season && $0.episode == episode
        }
        guard persist(updated) else { return false }
        addTombstone(meta: meta, season: season, episode: episode)
        enqueueTraktRemovalIfConnected(meta: meta, season: season, episode: episode)
        retireCompletedLedgerRows(meta: meta, season: season, episodes: [episode])
        return true
    }

    /// Retires complete ledger rows for unmarked episodes/titles, deletes remote
    /// sync watch progress, and rebuilds Continue Watching. Partial rows are retained
    /// as real resume points.
    static func retireCompletedLedgerRows(
        meta: NuvioMeta,
        season: Int? = nil,
        episodes: [Int]? = nil
    ) {
        let profileId = cacheLock.withLock { activeProfileId }
        retireCompletedLedgerRows(
            meta: meta,
            season: season,
            episodes: episodes,
            profileId: profileId
        )
    }

    static func retireCompletedLedgerRows(
        meta: NuvioMeta,
        season: Int? = nil,
        episodes: [Int]? = nil,
        profileId: String?
    ) {
        var contentKeys = contentIdentityKeys(for: meta)
        contentKeys.insert(meta.id.lowercased())
        if let imdbId = meta.imdbId?.lowercased() {
            contentKeys.insert(imdbId)
        }
        let allRecords = WatchProgressLedger.records(profileId: profileId)
        let matchingRecords = allRecords.filter { record in
            let recordKeys = contentIdentityKeys(metaId: record.contentId, imdbId: nil, tmdbId: nil)
            guard !contentKeys.isDisjoint(with: recordKeys)
                || contentKeys.contains(record.contentId.lowercased())
                || record.contentId.caseInsensitiveCompare(meta.id) == .orderedSame else {
                return false
            }
            if let season {
                guard record.season == season else { return false }
                if let episodes {
                    guard let ep = record.episode, episodes.contains(ep) else { return false }
                }
                return true
            } else if !meta.isSeries {
                return record.season == nil && record.episode == nil
            } else {
                return true
            }
        }

        let completedRecords = matchingRecords.filter { WatchProgressLedger.isComplete($0) }
        let keysToRemove = completedRecords.map(\.progressKey)

        if !keysToRemove.isEmpty {
            WatchProgressLedger.remove(keys: keysToRemove, profileId: profileId)
            Task { @MainActor in
                await NuvioSyncManager.current?.deleteRemoteWatchProgress(keys: keysToRemove, profileId: profileId)
            }
        }

        if profileId == activeProfileId {
            let removeContinueWatchingRow: @MainActor () -> Void = {
                guard ContinueWatchingStore.activeProfileId == profileId else { return }
                ContinueWatchingStore.remove(metaId: meta.id, retainingLedger: true)
                ContinueWatchingBuilder.scheduleRebuild(reason: "unmarked watched")
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { removeContinueWatchingRow() }
            } else {
                Task { @MainActor in removeContinueWatchingRow() }
            }
        }
    }

    private static func enqueueTraktRemovalIfConnected(
        meta: NuvioMeta,
        season: Int?,
        episode: Int?
    ) {
        let traktStore = ProfileSettings.current
        if RemoteTrackingState.shouldMirrorWatchedHistoryToTrakt(in: traktStore) {
            let profileId = activeProfileId
            _ = enqueuePendingTraktMutation(
                meta: meta,
                season: season,
                episode: episode,
                isWatched: false,
                store: traktStore,
                profileId: profileId
            )
            schedulePendingProviderFlush(.trakt, store: traktStore, profileId: profileId)
        }
        if RemoteTrackingState.shouldSyncWatchedHistory(to: .simkl, in: traktStore) {
            Task {
                _ = await SimklHistoryService.setWatched(
                    meta,
                    season: season,
                    episode: episode,
                    isWatched: false,
                    store: traktStore
                )
            }
        }
        if RemoteTrackingState.shouldSyncWatchedHistory(to: .mdblist, in: traktStore) {
            Task { @MainActor in
                _ = await MdbListProgressService.setWatched(
                    meta,
                    season: season,
                    episode: episode,
                    isWatched: false,
                    store: traktStore,
                    profileScope: activeProfileId
                )
            }
        }
        if (TraktSettingsStore.watchProgressSource(in: traktStore) == .wetrakr
            || RemoteTrackingState.isScrobbleEnabled(for: .wetrakr, in: traktStore)),
           enqueueSelectedWeTrakrMutation(
               meta: meta,
               season: season,
               episode: episode,
               isWatched: false,
               store: traktStore,
               profileId: activeProfileId
           ) {
            schedulePendingProviderFlush(.wetrakr, store: traktStore, profileId: activeProfileId)
        }
    }

    @discardableResult
    private static func enqueueSelectedWeTrakrMutation(
        meta: NuvioMeta,
        season: Int?,
        episode: Int?,
        isWatched: Bool,
        store: UserDefaults,
        profileId: String?
    ) -> Bool {
        guard TraktSettingsStore.watchProgressSource(in: store) == .wetrakr
            || RemoteTrackingState.isScrobbleEnabled(for: .wetrakr, in: store),
              !(meta.isSeries && season == nil && episode == nil && !isWatched) else { return false }
        let accountID = currentWeTrakrCompletionAccountID(in: store, profileId: profileId)
        return enqueuePendingProviderMutation(
            meta: meta,
            season: season,
            episode: episode,
            isWatched: isWatched,
            provider: .wetrakr,
            accountID: accountID,
            profileId: profileId
        )
    }

    private static func schedulePendingProviderFlush(
        _ provider: TraktWatchProgressSource,
        store: UserDefaults,
        profileId: String?
    ) {
        switch provider {
        case .trakt:
            guard TraktHistoryService.completionAccountID(in: store, profileId: profileId) != nil else { return }
            Task {
                _ = await TraktHistoryService.flushPendingPlaybackCompletions(
                    store: store,
                    profileId: profileId
                )
            }
        case .wetrakr:
            guard currentWeTrakrCompletionAccountID(in: store, profileId: profileId) != nil else { return }
            Task { @MainActor in
                _ = await WeTrakrProgressService.flushPendingPlaybackCompletions(
                    store: store,
                    profileId: profileId
                )
            }
        case .simkl, .mdblist, .nuvioSync:
            break
        }
    }

    private static func scheduleLibraryMutationFlush(
        _ provider: TraktWatchProgressSource,
        profileId: String?
    ) {
        let store = ProfileSettings.store(for: profileId)
        switch provider {
        case .trakt:
            Task { @MainActor in
                _ = await TraktHistoryService.flushPendingPlaybackCompletions(
                    store: store,
                    profileId: profileId
                )
            }
        case .simkl:
            Task { @MainActor in
                _ = await SimklHistoryService.flushPendingLibraryMutations(
                    store: store,
                    profileScope: profileId
                )
            }
        case .mdblist:
            Task { @MainActor in
                _ = await MdbListProgressService.flushPendingLibraryMutations(
                    store: store,
                    profileScope: profileId
                )
            }
        case .wetrakr:
            Task { @MainActor in
                _ = await WeTrakrProgressService.flushPendingPlaybackCompletions(
                    store: store,
                    profileId: profileId
                )
            }
        case .nuvioSync:
            Task { @MainActor in
                NuvioSyncManager.current?.schedulePush(scope: .watched, delay: 0)
            }
        }
    }

    /// Merges a FULL remote snapshot. Tombstones (locally removed marks) block
    /// their remote row and stay alive until a pull shows the row is really
    /// gone from the server — the pushed delete is best-effort, so the pull is
    /// the confirmation. A newer re-watch on another device supersedes one.
    @discardableResult
    static func mergeRemote(
        _ remoteItems: [WatchedStoreItem],
        confirmsTombstoneDeletions: Bool = true
    ) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return mergeRemoteLocked(
            remoteItems,
            confirmsTombstoneDeletions: confirmsTombstoneDeletions,
            profileId: activeProfileId
        )
    }

    @discardableResult
    static func mergeRemote(
        _ remoteItems: [WatchedStoreItem],
        confirmsTombstoneDeletions: Bool = true,
        profileId: String?
    ) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return mergeRemoteLocked(
            remoteItems,
            confirmsTombstoneDeletions: confirmsTombstoneDeletions,
            profileId: profileId
        )
    }

    private static func mergeAuthoritativeProviderSnapshot(
        _ remoteItems: [WatchedStoreItem],
        provider: TraktWatchProgressSource,
        currentAccountID: String?,
        syncStartedAt: Date,
        profileId: String?
    ) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return mergeRemoteLocked(
            remoteItems,
            confirmsTombstoneDeletions: false,
            profileId: profileId,
            authoritativeProvider: provider,
            currentAccountID: currentAccountID,
            syncStartedAt: syncStartedAt
        )
    }

    private static func providerWatchCount(
        _ item: WatchedStoreItem,
        provider: TraktWatchProgressSource
    ) -> Int? {
        if let count = item.watchCountsBySource.first(where: {
            $0.key.caseInsensitiveCompare(provider.rawValue) == .orderedSame
        })?.value {
            return max(1, count)
        }
        if item.sources.contains(where: { $0.caseInsensitiveCompare(provider.rawValue) == .orderedSame }) {
            return 1
        }
        if item.sources.isEmpty, item.watchCountsBySource.isEmpty, item.pendingPlaybackCompletions.isEmpty {
            return 1
        }
        return nil
    }

    private static func replacingProviderWatchCount(
        _ item: WatchedStoreItem,
        provider: TraktWatchProgressSource,
        count: Int
    ) -> WatchedStoreItem {
        var copy = item
        copy.watchCountsBySource = copy.watchCountsBySource.filter {
            $0.key.caseInsensitiveCompare(provider.rawValue) != .orderedSame
        }
        copy.watchCountsBySource[provider.rawValue] = max(1, count)
        return copy
    }

    private static func hasPendingCompletion(
        _ item: WatchedStoreItem,
        provider: TraktWatchProgressSource,
        accountID: String?
    ) -> Bool {
        guard let accountID else { return false }
        return item.pendingPlaybackCompletions.contains {
            $0.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame
                && $0.accountID == accountID
        }
    }

    private static func hasPendingLibraryMutation(
        _ item: WatchedStoreItem,
        provider: TraktWatchProgressSource,
        accountID: String?,
        profileId: String?
    ) -> Bool {
        item.pendingLibraryMutations.contains {
            $0.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame
                && $0.accountID == accountID
                && $0.profileID == profileId
                && $0.affects(item)
        }
    }

    private static func providerChangedAt(
        _ item: WatchedStoreItem,
        provider: TraktWatchProgressSource
    ) -> Date {
        item.sourceChangedAtBySource.first {
            $0.key.caseInsensitiveCompare(provider.rawValue) == .orderedSame
        }?.value ?? item.watchedAt
    }

    @discardableResult
    private static func clearConfirmedProviderRemovalTombstones(
        provider: TraktWatchProgressSource,
        accountID: String?,
        remoteItems: [WatchedStoreItem],
        syncStartedAt: Date,
        profileId: String?
    ) -> Bool {
        let current = itemsLocked(profileId: profileId)
        var didChange = false
        let updated = current.compactMap { item -> WatchedStoreItem? in
            var copy = item
            let sourceState = copy.sourceStateBySource.first {
                $0.key.caseInsensitiveCompare(provider.rawValue) == .orderedSame
            }
            let sourceAccountID = copy.sourceAccountIDsBySource.first {
                $0.key.caseInsensitiveCompare(provider.rawValue) == .orderedSame
            }?.value
            guard sourceState?.value == false,
                  sourceAccountID == accountID,
                  providerChangedAt(copy, provider: provider) <= syncStartedAt else {
                return copy
            }
            let remoteRow = remoteItems.first {
                sameContent($0.meta, copy.meta)
                    && $0.season == copy.season
                    && $0.episode == copy.episode
            }
            if let remoteRow, remoteRow.watchedAt <= providerChangedAt(copy, provider: provider) {
                return copy
            }
            copy.sourceStateBySource = copy.sourceStateBySource.filter {
                $0.key.caseInsensitiveCompare(provider.rawValue) != .orderedSame
            }
            copy.sourceChangedAtBySource = copy.sourceChangedAtBySource.filter {
                $0.key.caseInsensitiveCompare(provider.rawValue) != .orderedSame
            }
            copy.sourceAccountIDsBySource = copy.sourceAccountIDsBySource.filter {
                $0.key.caseInsensitiveCompare(provider.rawValue) != .orderedSame
            }
            didChange = true
            if copy.sources.isEmpty,
               copy.pendingPlaybackCompletions.isEmpty,
               copy.pendingLibraryMutations.isEmpty,
               !copy.legacyUnattributed {
                return nil
            }
            return copy
        }
        guard didChange else { return true }
        return persistLocked(updated, profileId: profileId)
    }

    private static func mergeRemoteLocked(
        _ remoteItems: [WatchedStoreItem],
        confirmsTombstoneDeletions: Bool,
        profileId: String?,
        authoritativeProvider: TraktWatchProgressSource? = nil,
        currentAccountID: String? = nil,
        syncStartedAt: Date? = nil
    ) -> Bool {
        let removedMarks = tombstonesLocked(profileId: profileId)
        guard !remoteItems.isEmpty || !removedMarks.isEmpty else { return true }

        let stillBlocking = removedMarks.filter { tombstone in
            let matchingRemote = remoteItems.first {
                tombstoneMatches(tombstone, item: $0)
            }
            if confirmsTombstoneDeletions {
                guard let matchingRemote else { return false }
                return matchingRemote.watchedAt <= tombstone.removedAt
            }
            // A Trakt snapshot cannot confirm that the separate Nuvio backend
            // applied its delete. Keep the tombstone unless Trakt contains a
            // genuinely newer re-watch.
            return matchingRemote == nil || matchingRemote!.watchedAt <= tombstone.removedAt
        }
        if stillBlocking.count != removedMarks.count {
            _ = persistTombstonesLocked(stillBlocking, profileId: profileId)
        }

        let current = itemsLocked(profileId: profileId)
        let pendingLibraryRemovals: [WatchedLibraryMutationUpload]
        let acknowledgedLibraryRemovals: [WatchedStoreItem]
        if let authoritativeProvider, let currentAccountID {
            pendingLibraryRemovals = current
                .flatMap(\.pendingLibraryMutations)
                .filter {
                    $0.provider.caseInsensitiveCompare(authoritativeProvider.rawValue) == .orderedSame
                        && $0.accountID == currentAccountID
                        && $0.profileID == profileId
                        && !$0.isWatched
                }
            acknowledgedLibraryRemovals = current.filter { item in
                item.sourceStateBySource.first {
                    $0.key.caseInsensitiveCompare(authoritativeProvider.rawValue) == .orderedSame
                }?.value == false
                    && item.sourceAccountIDsBySource.first {
                        $0.key.caseInsensitiveCompare(authoritativeProvider.rawValue) == .orderedSame
                    }?.value == currentAccountID
            }
        } else {
            pendingLibraryRemovals = []
            acknowledgedLibraryRemovals = []
        }
        let accepted = remoteItems.filter { item in
            !stillBlocking.contains { tombstoneMatches($0, item: item) }
                && !pendingLibraryRemovals.contains {
                    $0.affects(item) && $0.changedAt >= item.watchedAt
                }
                && !acknowledgedLibraryRemovals.contains { removed in
                    sameContent(removed.meta, item.meta)
                        && removed.season == item.season
                        && removed.episode == item.episode
                        && authoritativeProvider.map {
                            providerChangedAt(removed, provider: $0) >= item.watchedAt
                        } == true
                }
        }

        let mergeAccepted: [WatchedStoreItem]
        var authoritativeCountsByIdentity: [String: Int] = [:]
        var protectedCountIdentities = Set<String>()
        if let authoritativeProvider, let syncStartedAt, let currentAccountID {
            let pendingMutations = allProviderMutations(profileId: profileId).filter {
                $0.provider.caseInsensitiveCompare(authoritativeProvider.rawValue) == .orderedSame
            }
            let pendingLibraryMutations = current
                .flatMap(\.pendingLibraryMutations)
                .filter { $0.provider.caseInsensitiveCompare(authoritativeProvider.rawValue) == .orderedSame }
            var protectedLocalCountsByIdentity: [String: Int] = [:]
            for item in current {
                let providerEvents = item.pendingPlaybackCompletions.filter {
                    $0.provider.caseInsensitiveCompare(authoritativeProvider.rawValue) == .orderedSame
                }
                let hasCurrentAccountCompletion = providerEvents.contains { $0.accountID == currentAccountID }
                let providerLibraryEvents = pendingLibraryMutations.filter { $0.affects(item) }
                let hasCurrentAccountLibraryMutation = providerLibraryEvents.contains {
                    $0.accountID == currentAccountID && $0.profileID == profileId
                }
                let hasOtherAccountWork = providerEvents.contains { $0.accountID != currentAccountID }
                    || providerLibraryEvents.contains {
                        $0.accountID != currentAccountID || $0.profileID != profileId
                    }
                    || pendingMutations.contains {
                        $0.accountID != currentAccountID && pendingMatches($0, item: item)
                    }
                let hasCurrentAccountMutation = pendingMutations.contains {
                    $0.accountID == currentAccountID && pendingMatches($0, item: item)
                } || hasCurrentAccountLibraryMutation
                let protectsNewerLocalCount = providerChangedAt(item, provider: authoritativeProvider) > syncStartedAt
                    && !hasOtherAccountWork
                guard hasCurrentAccountCompletion || hasCurrentAccountMutation || protectsNewerLocalCount else {
                    continue
                }
                let keys = watchedIdentityKeys(item)
                protectedCountIdentities.formUnion(keys)
                guard let count = providerWatchCount(item, provider: authoritativeProvider) else { continue }
                for key in keys { protectedLocalCountsByIdentity[key] = count }
            }

            for item in accepted {
                let remoteCount = providerWatchCount(item, provider: authoritativeProvider) ?? 1
                for key in watchedIdentityKeys(item) {
                    authoritativeCountsByIdentity[key] = remoteCount
                }
            }
            mergeAccepted = accepted.map { item in
                guard let protectedCount = watchedIdentityKeys(item)
                    .compactMap({ protectedLocalCountsByIdentity[$0] }).first else { return item }
                return replacingProviderWatchCount(item, provider: authoritativeProvider, count: protectedCount)
            }
        } else {
            mergeAccepted = accepted
        }

        var merged = mergedByIdentity(current + mergeAccepted)
        if let authoritativeProvider {
            for index in merged.indices where merged[index].legacyUnattributed {
                let confirmed = accepted.contains { remote in
                    remote.isLibraryVisible(under: authoritativeProvider)
                        && sameContent(remote.meta, merged[index].meta)
                        && remote.season == merged[index].season
                        && remote.episode == merged[index].episode
                }
                if confirmed { merged[index].legacyUnattributed = false }
            }
        }
        if let authoritativeProvider, !authoritativeCountsByIdentity.isEmpty {
            for index in merged.indices {
                let keys = watchedIdentityKeys(merged[index])
                guard keys.isDisjoint(with: protectedCountIdentities),
                      let remoteCount = keys.compactMap({ authoritativeCountsByIdentity[$0] }).first else {
                    continue
                }
                merged[index] = replacingProviderWatchCount(
                    merged[index],
                    provider: authoritativeProvider,
                    count: remoteCount
                )
            }
        }
        if merged == current {
            return true
        }
        guard persistLocked(merged, profileId: profileId) else { return false }
        if profileId == activeProfileId {
            Task { @MainActor in
                guard ContinueWatchingStore.activeProfileId == profileId else { return }
                let playbackVisibleItems = currentSnapshot().visibleItems
                ContinueWatchingStore.removeWatched(playbackVisibleItems)
            }
        }
        return true
    }

    /// Applies Nuvio Sync's authoritative watched snapshot while removing rows
    /// previously attributed to Nuvio Sync that no longer exist on the server.
    /// Local marks created after this pull began are preserved, and ownership
    /// from other trackers (Trakt/Simkl/MDBList) is preserved.
    @discardableResult
    static func reconcileNuvioSnapshot(
        _ remoteItems: [WatchedStoreItem],
        syncStartedAt: Date
    ) -> Bool {
        let profileId = cacheLock.withLock { activeProfileId }
        return reconcileNuvioSnapshot(
            remoteItems,
            syncStartedAt: syncStartedAt,
            profileId: profileId
        )
    }

    @discardableResult
    static func reconcileNuvioSnapshot(
        _ remoteItems: [WatchedStoreItem],
        syncStartedAt: Date,
        profileId: String?,
        currentAccountID: String? = nil
    ) -> Bool {
        var obsoleteItemsToRetire: [WatchedStoreItem] = []
        let didReconcile: Bool = cacheLock.withLock {
            let nuvioAccountID = currentAccountID ?? nuvioSyncAccountBinding(profileId: profileId)
            let preparedRemote = attributedRemoteItems(
                remoteItems,
                to: .nuvioSync,
                accountID: nuvioAccountID
            )
            guard mergeRemoteLocked(
                preparedRemote,
                confirmsTombstoneDeletions: true,
                profileId: profileId,
                authoritativeProvider: .nuvioSync,
                currentAccountID: nuvioAccountID,
                syncStartedAt: syncStartedAt
            ) else {
                return false
            }

            let remoteKeys = Set(preparedRemote.flatMap(watchedIdentityKeys))
            let current = itemsLocked(profileId: profileId)
            let obsolete = current.filter { item in
                guard providerChangedAt(item, provider: .nuvioSync) <= syncStartedAt,
                      item.pendingPlaybackCompletions.isEmpty,
                      !hasPendingLibraryMutation(
                        item,
                        provider: .nuvioSync,
                        accountID: currentAccountID ?? nuvioSyncAccountBinding(profileId: profileId),
                        profileId: profileId
                      ),
                      item.sources.contains(TraktWatchProgressSource.nuvioSync.rawValue) else {
                    return false
                }
                let keys = watchedIdentityKeys(item)
                return keys.isDisjoint(with: remoteKeys)
            }
            guard !obsolete.isEmpty else { return true }

            let obsoleteIDs = Set(obsolete.map(\.id))
            let updated = current.compactMap { item -> WatchedStoreItem? in
                guard obsoleteIDs.contains(item.id) else { return item }
                let retained = item.removing(source: .nuvioSync)
                return retained.sources.isEmpty
                    && retained.pendingPlaybackCompletions.isEmpty
                    && retained.pendingLibraryMutations.isEmpty
                    && !retained.legacyUnattributed ? nil : retained
            }
            let changed = updated.count != current.count || zip(updated, current).contains {
                $0.id != $1.id || $0.sources != $1.sources
            }
            guard !changed || persistLocked(updated, profileId: profileId) else { return false }
            guard clearConfirmedProviderRemovalTombstones(
                provider: .nuvioSync,
                accountID: nuvioAccountID,
                remoteItems: preparedRemote,
                syncStartedAt: syncStartedAt,
                profileId: profileId
            ) else { return false }

            obsoleteItemsToRetire = obsolete
            return true
        }

        guard didReconcile else { return false }

        // Perform ledger row retirement outside cacheLock to prevent nested store locks / deadlock!
        for item in obsoleteItemsToRetire {
            retireCompletedLedgerRows(
                meta: item.meta,
                season: item.season,
                episodes: item.episode.map { [$0] },
                profileId: profileId
            )
        }
        return true
    }

    /// Applies Trakt as the authoritative snapshot for Trakt's attribution.
    /// Local marks created after this request began are preserved; absence
    /// removes only Trakt ownership and never blocks an independent Nuvio or
    /// Simkl mark for the same episode.
    @discardableResult
    static func reconcileTraktSnapshot(
        _ remoteItems: [WatchedStoreItem],
        syncStartedAt: Date
    ) -> Bool {
        let profileId = activeProfileId
        let accountID = TraktHistoryService.completionAccountID(
            in: ProfileSettings.current,
            profileId: profileId
        )
        return reconcileTraktSnapshot(
            remoteItems,
            syncStartedAt: syncStartedAt,
            currentAccountID: accountID
        )
    }

    @discardableResult
    static func mergeTraktPartialSnapshot(
        _ remoteItems: [WatchedStoreItem],
        syncStartedAt: Date,
        currentAccountID: String?,
        profileId: String? = activeProfileId
    ) -> Bool {
        mergeAuthoritativeProviderSnapshot(
            attributedRemoteItems(remoteItems, to: .trakt, accountID: currentAccountID),
            provider: .trakt,
            currentAccountID: currentAccountID,
            syncStartedAt: syncStartedAt,
            profileId: profileId
        )
    }

    @discardableResult
    static func reconcileTraktSnapshot(
        _ remoteItems: [WatchedStoreItem],
        syncStartedAt: Date,
        currentAccountID: String?
    ) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let remoteItems = attributedRemoteItems(remoteItems, to: .trakt, accountID: currentAccountID)
        let profileId = activeProfileId
        guard mergeAuthoritativeProviderSnapshot(
            remoteItems,
            provider: .trakt,
            currentAccountID: currentAccountID,
            syncStartedAt: syncStartedAt,
            profileId: profileId
        ) else { return false }

        let remoteKeys = Set(remoteItems.flatMap(traktIdentityKeys))
        let pendingMarks = currentAccountID.map { accountID in
            pendingProviderMutations(provider: .trakt, profileId: profileId)
                .filter { $0.isWatched && $0.accountID == accountID }
        } ?? []
        let current = items()
        let obsolete = current.filter { item in
            guard providerChangedAt(item, provider: .trakt) <= syncStartedAt,
                  item.sources.contains(TraktWatchProgressSource.trakt.rawValue),
                  isRepresentedByTraktSnapshot(item) else { return false }
            let keys = traktIdentityKeys(item)
            guard keys.isDisjoint(with: remoteKeys) else { return false }
            guard !hasPendingLibraryMutation(
                    item,
                    provider: .trakt,
                    accountID: currentAccountID,
                    profileId: profileId
                  ),
                  !hasPendingCompletion(
                item,
                provider: .trakt,
                accountID: currentAccountID
            ) else { return false }
            return !pendingMarks.contains { pendingMatches($0, item: item) }
        }
        if !obsolete.isEmpty {
            let obsoleteIDs = Set(obsolete.map(\.id))
            let updated = current.compactMap { item -> WatchedStoreItem? in
                guard obsoleteIDs.contains(item.id) else { return item }
                let retained = item.removing(source: .trakt)
                return retained.sources.isEmpty
                    && retained.pendingPlaybackCompletions.isEmpty
                    && retained.pendingLibraryMutations.isEmpty
                    && !retained.legacyUnattributed
                    ? nil
                    : retained
            }
            guard persist(updated, profileId: profileId) else { return false }
        }
        confirmPendingTraktMutations(
            against: remoteItems,
            profileId: profileId,
            currentAccountID: currentAccountID
        )
        guard clearConfirmedProviderRemovalTombstones(
            provider: .trakt,
            accountID: currentAccountID,
            remoteItems: remoteItems,
            syncStartedAt: syncStartedAt,
            profileId: profileId
        ) else { return false }
        return true
    }

    /// Applies Simkl's cached remote snapshot while removing only rows that
    /// were previously supplied by Simkl. Local or Trakt-only marks are not
    /// treated as deletions, and marks created while the pull was running win.
    @discardableResult
    static func reconcileSimklSnapshot(
        _ remoteItems: [WatchedStoreItem],
        previousRemoteItems: [WatchedStoreItem],
        syncStartedAt: Date,
        currentAccountID: String? = nil
    ) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let remoteItems = attributedRemoteItems(remoteItems, to: .simkl, accountID: currentAccountID)
        let profileId = activeProfileId
        guard mergeAuthoritativeProviderSnapshot(
            remoteItems,
            provider: .simkl,
            currentAccountID: currentAccountID,
            syncStartedAt: syncStartedAt,
            profileId: profileId
        ) else { return false }

        let currentRemoteKeys = Set(remoteItems.flatMap(watchedIdentityKeys))
        let removedRemoteKeys = Set(previousRemoteItems.flatMap(watchedIdentityKeys))
            .subtracting(currentRemoteKeys)
        guard !removedRemoteKeys.isEmpty else { return true }

        let current = items()
        let updated = current.compactMap { item -> WatchedStoreItem? in
            guard providerChangedAt(item, provider: .simkl) <= syncStartedAt,
                  item.pendingPlaybackCompletions.isEmpty,
                  !hasPendingLibraryMutation(
                    item,
                    provider: .simkl,
                    accountID: currentAccountID,
                    profileId: profileId
                  ),
                  !watchedIdentityKeys(item).isDisjoint(with: removedRemoteKeys),
                  item.sources.contains(TraktWatchProgressSource.simkl.rawValue) else {
                return item
            }
            let retained = item.removing(source: .simkl)
            return retained.sources.isEmpty
                && retained.pendingPlaybackCompletions.isEmpty
                && retained.pendingLibraryMutations.isEmpty
                && !retained.legacyUnattributed ? nil : retained
        }
        let changed = updated.count != current.count || zip(updated, current).contains {
            $0.id != $1.id || $0.sources != $1.sources
        }
        guard !changed || persist(updated) else { return false }
        return clearConfirmedProviderRemovalTombstones(
            provider: .simkl,
            accountID: currentAccountID,
            remoteItems: remoteItems,
            syncStartedAt: syncStartedAt,
            profileId: profileId
        )
    }

    /// Applies MDBList's complete watched snapshot while removing only rows
    /// previously attributed to MDBList. Local, Trakt, and Simkl ownership is
    /// preserved when the same title is known by more than one source.
    @discardableResult
    static func reconcileMdbListSnapshot(
        _ remoteItems: [WatchedStoreItem],
        previousRemoteItems: [WatchedStoreItem],
        syncStartedAt: Date,
        currentAccountID: String? = nil
    ) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let source = TraktWatchProgressSource.mdblist.rawValue
        let remoteItems = attributedRemoteItems(remoteItems, to: .mdblist, accountID: currentAccountID)
        let profileId = activeProfileId
        guard mergeAuthoritativeProviderSnapshot(
            remoteItems,
            provider: .mdblist,
            currentAccountID: currentAccountID,
            syncStartedAt: syncStartedAt,
            profileId: profileId
        ) else { return false }

        let currentRemoteKeys = Set(remoteItems.flatMap(watchedIdentityKeys))
        let removedRemoteKeys = Set(previousRemoteItems.flatMap(watchedIdentityKeys))
            .subtracting(currentRemoteKeys)
        guard !removedRemoteKeys.isEmpty else { return true }

        let current = items()
        let updated = current.compactMap { item -> WatchedStoreItem? in
            guard providerChangedAt(item, provider: .mdblist) <= syncStartedAt,
                  item.pendingPlaybackCompletions.isEmpty,
                  !hasPendingLibraryMutation(
                    item,
                    provider: .mdblist,
                    accountID: currentAccountID,
                    profileId: profileId
                  ),
                  !watchedIdentityKeys(item).isDisjoint(with: removedRemoteKeys),
                  item.sources.contains(source) else {
                return item
            }
            var retained = item
            retained.sources.remove(source)
            retained.watchCountsBySource = retained.watchCountsBySource.filter {
                $0.key.caseInsensitiveCompare(source) != .orderedSame
            }
            retained.lastCountedPlaybackIDsBySource = retained.lastCountedPlaybackIDsBySource.filter {
                $0.key.caseInsensitiveCompare(source) != .orderedSame
            }
            return retained.sources.isEmpty
                && retained.pendingPlaybackCompletions.isEmpty
                && retained.pendingLibraryMutations.isEmpty
                && !retained.legacyUnattributed ? nil : retained
        }
        let changed = updated.count != current.count || zip(updated, current).contains {
            $0.id != $1.id || $0.sources != $1.sources
        }
        guard !changed || persist(updated) else { return false }
        return clearConfirmedProviderRemovalTombstones(
            provider: .mdblist,
            accountID: currentAccountID,
            remoteItems: remoteItems,
            syncStartedAt: syncStartedAt,
            profileId: profileId
        )
    }

    @discardableResult
    static func mergeMdbListPartialSnapshot(
        _ remoteItems: [WatchedStoreItem],
        syncStartedAt: Date,
        currentAccountID: String?,
        profileId: String? = activeProfileId
    ) -> Bool {
        mergeAuthoritativeProviderSnapshot(
            attributedRemoteItems(remoteItems, to: .mdblist, accountID: currentAccountID),
            provider: .mdblist,
            currentAccountID: currentAccountID,
            syncStartedAt: syncStartedAt,
            profileId: profileId
        )
    }

    /// Applies WeTrakr's remote snapshot while removing only rows previously
    /// attributed to WeTrakr. Local, Trakt, and Simkl ownership is preserved.
    @discardableResult
    static func reconcileWeTrakrSnapshot(
        _ remoteItems: [WatchedStoreItem],
        previousRemoteItems: [WatchedStoreItem],
        syncStartedAt: Date
    ) -> Bool {
        let profileId = activeProfileId
        let accountID = currentWeTrakrCompletionAccountID(
            in: ProfileSettings.current,
            profileId: profileId
        )
        return reconcileWeTrakrSnapshot(
            remoteItems,
            previousRemoteItems: previousRemoteItems,
            syncStartedAt: syncStartedAt,
            currentAccountID: accountID
        )
    }

    @discardableResult
    static func reconcileWeTrakrSnapshot(
        _ remoteItems: [WatchedStoreItem],
        previousRemoteItems: [WatchedStoreItem],
        syncStartedAt: Date,
        currentAccountID: String?
    ) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let source = TraktWatchProgressSource.wetrakr.rawValue
        let remoteItems = attributedRemoteItems(remoteItems, to: .wetrakr, accountID: currentAccountID)
        let profileId = activeProfileId
        guard mergeAuthoritativeProviderSnapshot(
            remoteItems,
            provider: .wetrakr,
            currentAccountID: currentAccountID,
            syncStartedAt: syncStartedAt,
            profileId: profileId
        ) else { return false }

        let currentRemoteKeys = Set(remoteItems.flatMap(watchedIdentityKeys))
        let removedRemoteKeys = Set(previousRemoteItems.flatMap(watchedIdentityKeys))
            .subtracting(currentRemoteKeys)
        guard !removedRemoteKeys.isEmpty else { return true }

        let current = items()
        let pendingMarks: [PendingProviderMutation] = currentAccountID.map { accountID in
            pendingProviderMutations(provider: .wetrakr, profileId: profileId)
                .filter { $0.isWatched && $0.accountID == accountID }
        } ?? []
        let updated = current.compactMap { item -> WatchedStoreItem? in
            guard providerChangedAt(item, provider: .wetrakr) <= syncStartedAt,
                  !watchedIdentityKeys(item).isDisjoint(with: removedRemoteKeys),
                  item.sources.contains(source) else {
                return item
            }
            guard !hasPendingLibraryMutation(
                    item,
                    provider: .wetrakr,
                    accountID: currentAccountID,
                    profileId: profileId
                  ),
                  !hasPendingCompletion(item, provider: .wetrakr, accountID: currentAccountID),
                  !pendingMarks.contains(where: { pendingMatches($0, item: item) }) else {
                return item
            }
            var retained = item
            retained.sources.remove(source)
            retained.watchCountsBySource = retained.watchCountsBySource.filter {
                $0.key.caseInsensitiveCompare(source) != .orderedSame
            }
            retained.lastCountedPlaybackIDsBySource = retained.lastCountedPlaybackIDsBySource.filter {
                $0.key.caseInsensitiveCompare(source) != .orderedSame
            }
            return retained.sources.isEmpty
                && retained.pendingPlaybackCompletions.isEmpty
                && retained.pendingLibraryMutations.isEmpty
                && !retained.legacyUnattributed
                ? nil
                : retained
        }
        let changed = updated.count != current.count || zip(updated, current).contains {
            $0.id != $1.id
                || $0.sources != $1.sources
                || $0.watchCountsBySource != $1.watchCountsBySource
                || $0.lastCountedPlaybackIDsBySource != $1.lastCountedPlaybackIDsBySource
                || $0.pendingPlaybackCompletions != $1.pendingPlaybackCompletions
        }
        guard !changed || persist(updated) else { return false }
        return clearConfirmedProviderRemovalTombstones(
            provider: .wetrakr,
            accountID: currentAccountID,
            remoteItems: remoteItems,
            syncStartedAt: syncStartedAt,
            profileId: profileId
        )
    }

    private static func hasStandardMediaID(for meta: NuvioMeta) -> Bool {
        contentIdentityKeys(for: meta).contains {
            $0.hasPrefix("imdb:") || $0.hasPrefix("tmdb:")
        }
    }

    static func sameContent(_ lhs: NuvioMeta, _ rhs: NuvioMeta) -> Bool {
        guard normalizedType(lhs.canonicalType) == normalizedType(rhs.canonicalType) else { return false }
        let leftKeys = contentIdentityKeys(for: lhs)
        let rightKeys = contentIdentityKeys(for: rhs)
        if !leftKeys.isDisjoint(with: rightKeys) {
            return true
        }
        if hasStandardMediaID(for: lhs) && hasStandardMediaID(for: rhs) {
            return false
        }
        if sameCatalogSeriesTitle(lhs, rhs) {
            return true
        }
        if lhs.isMovie && rhs.isMovie {
            let leftTitle = normalizedCatalogTitle(lhs.name)
            let rightTitle = normalizedCatalogTitle(rhs.name)
            if !leftTitle.isEmpty && leftTitle == rightTitle {
                if let y1 = lhs.year, let y2 = rhs.year {
                    return y1 == y2
                }
                return true
            }
        }
        return false
    }

    static func sameCatalogSeriesTitle(_ lhs: NuvioMeta, _ rhs: NuvioMeta) -> Bool {
        if hasStandardMediaID(for: lhs) && hasStandardMediaID(for: rhs) {
            guard !contentIdentityKeys(for: lhs).isDisjoint(with: contentIdentityKeys(for: rhs)) else {
                return false
            }
        }
        guard normalizedType(lhs.canonicalType) == "series",
              normalizedType(rhs.canonicalType) == "series",
              normalizedCatalogTitle(lhs.name) == normalizedCatalogTitle(rhs.name),
              !normalizedCatalogTitle(lhs.name).isEmpty else {
            return false
        }
        if let lhsYear = lhs.year, let rhsYear = rhs.year {
            return lhsYear == rhsYear
        }
        return true
    }

    static func normalizedCatalogTitle(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .filter { $0.isLetter || $0.isNumber }
    }

    static func isRepresentedByTraktSnapshot(_ item: WatchedStoreItem) -> Bool {
        // Trakt represents a watched show as episode rows, not as a distinct
        // whole-series row. Keep the local title-level marker while reconciling
        // the episode history that Trakt can actually describe.
        if normalizedType(item.meta.canonicalType) == "series",
           item.season == nil,
           item.episode == nil { return false }
        return !traktIdentityKeys(item).isEmpty
    }

    /// Deduplicates a watched snapshot in one indexed pass. The previous
    /// implementation scanned every accumulated row for every incoming row,
    /// which made a large Trakt history quadratic and could block tvOS's main
    /// thread long enough to trigger the scene-update watchdog.
    static func mergedByIdentity(_ items: [WatchedStoreItem]) -> [WatchedStoreItem] {
        var merged: [WatchedStoreItem] = []
        merged.reserveCapacity(items.count)
        var indexByIdentity: [String: Int] = [:]
        indexByIdentity.reserveCapacity(items.count)

        for item in items {
            let identityKeys = watchedIdentityKeys(item)
            let existingIndex = identityKeys.compactMap { indexByIdentity[$0] }.min()

            if let existingIndex {
                // The newer row wins on timing, but attribution accumulates:
                // dropping the loser's sources would forget that the other
                // backend also has this mark.
                let existing = merged[existingIndex]
                let combinedSources = existing.sources.union(item.sources)
                var combinedCounts = existing.watchCountsBySource
                for (provider, count) in item.watchCountsBySource {
                    combinedCounts[provider] = max(combinedCounts[provider] ?? 0, count)
                }
                var combinedAccountIDs = existing.sourceAccountIDsBySource
                var combinedChangedAt = existing.sourceChangedAtBySource
                var combinedSourceStates = existing.sourceStateBySource
                for (provider, accountID) in item.sourceAccountIDsBySource {
                    let accountChanged = combinedAccountIDs[provider] != nil
                        && combinedAccountIDs[provider] != accountID
                    let incomingChangedAt = item.sourceChangedAtBySource[provider] ?? item.watchedAt
                    let existingChangedAt = combinedChangedAt[provider] ?? .distantPast
                    if accountChanged || incomingChangedAt >= existingChangedAt {
                        combinedAccountIDs[provider] = accountID
                        combinedChangedAt[provider] = incomingChangedAt
                        combinedSourceStates[provider] = item.sourceStateBySource[provider]
                    }
                }
                for (provider, changedAt) in item.sourceChangedAtBySource where
                    combinedChangedAt[provider] == nil || changedAt > combinedChangedAt[provider]! {
                    combinedChangedAt[provider] = changedAt
                    combinedSourceStates[provider] = item.sourceStateBySource[provider]
                }
                var combinedCompletionIDs = existing.lastCountedPlaybackIDsBySource
                for (provider, completionID) in item.lastCountedPlaybackIDsBySource {
                    if combinedCompletionIDs[provider] == nil || item.watchedAt >= existing.watchedAt {
                        combinedCompletionIDs[provider] = completionID
                    }
                }
                let combinedPlaybackCompletions = mergedPlaybackCompletions(
                    existing.pendingPlaybackCompletions + item.pendingPlaybackCompletions
                )
                let combinedLibraryMutations = mergedLibraryMutations(
                    existing.pendingLibraryMutations + item.pendingLibraryMutations
                )
                let isLegacyUnattributed = existing.legacyUnattributed || item.legacyUnattributed
                if item.watchedAt > existing.watchedAt {
                    merged[existingIndex] = item
                }
                merged[existingIndex].sources = combinedSources
                merged[existingIndex].watchCountsBySource = combinedCounts
                merged[existingIndex].sourceAccountIDsBySource = combinedAccountIDs
                merged[existingIndex].sourceChangedAtBySource = combinedChangedAt
                merged[existingIndex].sourceStateBySource = combinedSourceStates
                merged[existingIndex].lastCountedPlaybackIDsBySource = combinedCompletionIDs
                merged[existingIndex].pendingPlaybackCompletions = combinedPlaybackCompletions
                merged[existingIndex].pendingLibraryMutations = combinedLibraryMutations
                merged[existingIndex].legacyUnattributed = isLegacyUnattributed
                // Retain every alias learned for this content so a later row
                // can match by IMDb, TMDB, or catalog id without another scan.
                for key in identityKeys {
                    indexByIdentity[key] = min(indexByIdentity[key] ?? existingIndex, existingIndex)
                }
            } else {
                let index = merged.count
                merged.append(item)
                for key in identityKeys {
                    indexByIdentity[key] = index
                }
            }
        }

        return merged.sorted { $0.watchedAt > $1.watchedAt }
    }

    static func newestWatchedDatesByIdentity(_ items: [WatchedStoreItem]) -> [String: Date] {
        var newestByIdentity: [String: Date] = [:]
        newestByIdentity.reserveCapacity(items.count)
        for item in items {
            for key in watchedIdentityKeys(item) {
                if item.watchedAt > (newestByIdentity[key] ?? .distantPast) {
                    newestByIdentity[key] = item.watchedAt
                }
            }
        }
        return newestByIdentity
    }

    private static func watchedIdentityKeys(_ item: WatchedStoreItem) -> Set<String> {
        watchedIdentityKeys(
            metaId: item.meta.id,
            imdbId: item.meta.imdbId,
            tmdbId: item.meta.tmdbId,
            contentType: item.meta.canonicalType,
            season: item.season,
            episode: item.episode
        )
    }

    static func watchedIdentityKeys(
        metaId: String,
        imdbId: String?,
        tmdbId: Int?,
        contentType: String,
        season: Int?,
        episode: Int?
    ) -> Set<String> {
        let type = season != nil && episode != nil ? "series" : normalizedType(contentType)
        let season = season.map(String.init) ?? "-"
        let episode = episode.map(String.init) ?? "-"
        return Set(contentIdentityKeys(metaId: metaId, imdbId: imdbId, tmdbId: tmdbId).map {
            "\(type)|\($0)|\(season)|\(episode)"
        })
    }

    private static let identityTrimmingCharacters = CharacterSet.whitespacesAndNewlines

    static func contentIdentityKeys(for meta: NuvioMeta) -> Set<String> {
        contentIdentityKeys(metaId: meta.id, imdbId: meta.imdbId, tmdbId: meta.tmdbId)
    }

    static func contentIdentityKeys(
        metaId: String,
        imdbId: String?,
        tmdbId: Int?
    ) -> Set<String> {
        var keys: Set<String> = []
        let rawID = metaId.trimmingCharacters(in: identityTrimmingCharacters).lowercased()
        if !rawID.isEmpty {
            if rawID.hasPrefix("tt") {
                keys.insert("imdb:\(rawID)")
            } else if rawID.hasPrefix("imdb:") || rawID.hasPrefix("tmdb:") || rawID.hasPrefix("trakt:") || rawID.hasPrefix("simkl:") || rawID.hasPrefix("wetrakr:") {
                keys.insert(rawID)
            } else {
                keys.insert("id:\(rawID)")
            }
        }
        if let imdb = imdbId?.trimmingCharacters(in: identityTrimmingCharacters).lowercased(),
           !imdb.isEmpty {
            keys.insert("imdb:\(imdb)")
        }
        if let tmdbId {
            keys.insert("tmdb:\(tmdbId)")
        }
        return keys
    }

    static func normalizedType(_ type: String) -> String {
        switch type.lowercased() {
        case "series", "tv", "show", "tvshow": return "series"
        default: return type.lowercased()
        }
    }

    private static func traktIdentityKeys(_ item: WatchedStoreItem) -> Set<String> {
        Set(contentIdentityKeys(for: item.meta).map {
            "\($0)|\(item.season.map(String.init) ?? "-")|\(item.episode.map(String.init) ?? "-")"
        })
    }

    // MARK: Pending Trakt mutations

    struct PendingTraktMutation: Codable, Equatable, Identifiable {
        let id: String
        /// Raw `TraktWatchProgressSource` provider value. Missing legacy values
        /// decode as Trakt so existing pending resets retain their behavior.
        let provider: String
        /// Stable account identity captured at the time of the manual action.
        let accountID: String?
        let meta: NuvioMeta
        let season: Int?
        let episode: Int?
        let isWatched: Bool
        let changedAt: Date
        /// New provider-bound mutations are removed only by their exact drainer
        /// acknowledgement. Legacy Trakt rows retain snapshot confirmation.
        let requiresExactAcknowledgment: Bool

        enum CodingKeys: String, CodingKey {
            case id, provider, accountID, meta, season, episode, isWatched, changedAt
            case requiresExactAcknowledgment
        }

        init(
            id: String,
            provider: TraktWatchProgressSource = .trakt,
            accountID: String? = nil,
            meta: NuvioMeta,
            season: Int?,
            episode: Int?,
            isWatched: Bool,
            changedAt: Date,
            requiresExactAcknowledgment: Bool = true
        ) {
            self.id = id
            self.provider = provider.rawValue
            self.accountID = accountID
            self.meta = meta
            self.season = season
            self.episode = episode
            self.isWatched = isWatched
            self.changedAt = changedAt
            self.requiresExactAcknowledgment = requiresExactAcknowledgment
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            provider = try container.decodeIfPresent(String.self, forKey: .provider)
                ?? TraktWatchProgressSource.trakt.rawValue
            accountID = try container.decodeIfPresent(String.self, forKey: .accountID)
            meta = try container.decode(NuvioMeta.self, forKey: .meta)
            season = try container.decodeIfPresent(Int.self, forKey: .season)
            episode = try container.decodeIfPresent(Int.self, forKey: .episode)
            isWatched = try container.decode(Bool.self, forKey: .isWatched)
            changedAt = try container.decode(Date.self, forKey: .changedAt)
            requiresExactAcknowledgment = try container.decodeIfPresent(
                Bool.self,
                forKey: .requiresExactAcknowledgment
            ) ?? false
        }
    }

    typealias PendingProviderMutation = PendingTraktMutation

    private static func pendingTraktStorageKey(for profileId: String?) -> String {
        "\(storageKey(for: profileId)).pendingTrakt"
    }

    static func pendingTraktMutations(profileId: String? = activeProfileId) -> [PendingTraktMutation] {
        pendingProviderMutations(provider: .trakt, profileId: profileId)
    }

    static func pendingProviderMutations(
        provider: TraktWatchProgressSource,
        profileId: String? = activeProfileId
    ) -> [PendingTraktMutation] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return allProviderMutations(profileId: profileId)
            .filter { $0.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame }
            .sorted {
                if $0.changedAt != $1.changedAt { return $0.changedAt < $1.changedAt }
                return $0.id < $1.id
            }
    }

    @discardableResult
    static func acknowledgeProviderMutation(
        id: String,
        provider: TraktWatchProgressSource,
        profileId: String? = activeProfileId
    ) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let current = allProviderMutations(profileId: profileId)
        let updated = current.filter {
            !($0.id == id && $0.provider.caseInsensitiveCompare(provider.rawValue) == .orderedSame)
        }
        guard updated.count != current.count else { return true }
        return persistPendingTraktMutations(updated, profileId: profileId)
    }

    private static func allProviderMutations(profileId: String?) -> [PendingTraktMutation] {
        guard let data = readData(forKey: pendingTraktStorageKey(for: profileId)),
              let decoded = try? makeDecoder().decode([PendingTraktMutation].self, from: data) else {
            return []
        }
        return decoded.sorted {
            if $0.changedAt != $1.changedAt { return $0.changedAt < $1.changedAt }
            return $0.id < $1.id
        }
    }

    @discardableResult
    private static func enqueuePendingTraktMutation(
        meta: NuvioMeta,
        season: Int?,
        episode: Int?,
        isWatched: Bool,
        store: UserDefaults? = nil,
        profileId: String?
    ) -> Bool {
        let settings = store ?? ProfileSettings.store(for: profileId)
        return enqueuePendingProviderMutation(
            meta: meta,
            season: season,
            episode: episode,
            isWatched: isWatched,
            provider: .trakt,
            accountID: TraktHistoryService.completionAccountID(in: settings, profileId: profileId),
            profileId: profileId
        )
    }

    @discardableResult
    private static func enqueuePendingProviderMutation(
        meta: NuvioMeta,
        season: Int?,
        episode: Int?,
        isWatched: Bool,
        provider: TraktWatchProgressSource,
        accountID: String?,
        profileId: String?
    ) -> Bool {
        let entry = PendingTraktMutation(
            id: UUID().uuidString,
            provider: provider,
            accountID: accountID,
            meta: playbackCompletionMetaSnapshot(meta),
            season: season,
            episode: episode,
            isWatched: isWatched,
            changedAt: Date()
        )
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let current = allProviderMutations(profileId: profileId)
        let updated = current.filter { old in
            old.provider.caseInsensitiveCompare(provider.rawValue) != .orderedSame
                || old.accountID != accountID
                || !samePendingContent(old.meta, season: old.season, episode: old.episode,
                                      and: meta, season: season, episode: episode)
        } + [entry]
        return persistPendingTraktMutations(updated, profileId: profileId)
    }

    private static func confirmPendingTraktMutations(
        against remoteItems: [WatchedStoreItem],
        profileId: String?,
        currentAccountID: String?
    ) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let allPending = allProviderMutations(profileId: profileId)
        let legacyPending = allPending.filter {
            $0.provider.caseInsensitiveCompare(TraktWatchProgressSource.trakt.rawValue) == .orderedSame
                && !$0.requiresExactAcknowledgment
                && currentAccountID != nil
                && $0.accountID == currentAccountID
        }
        guard !legacyPending.isEmpty else { return }
        let remainingLegacy = legacyPending.filter { mutation in
            let existsRemotely = remoteItems.contains { pendingMatches(mutation, item: $0) }
            return mutation.isWatched ? !existsRemotely : existsRemotely
        }
        guard remainingLegacy.count != legacyPending.count else { return }
        let remainingIDs = Set(remainingLegacy.map(\.id))
        let confirmedIDs = Set(legacyPending.map(\.id)).subtracting(remainingIDs)
        _ = persistPendingTraktMutations(
            allPending.filter { !confirmedIDs.contains($0.id) },
            profileId: profileId
        )
    }

    private static func pendingMatches(
        _ pending: PendingTraktMutation,
        item: WatchedStoreItem
    ) -> Bool {
        // Episode mutations require exact season/episode identity. This also
        // handles legacy movie-typed, video-less episode snapshots by ignoring
        // their stale type namespace.
        if pending.season != nil, pending.episode != nil {
            return samePendingContent(
                pending.meta, season: pending.season, episode: pending.episode,
                and: item.meta, season: item.season, episode: item.episode
            )
        }

        // A whole-series mutation intentionally matches any episode row for
        // the same title, preserving the prior wildcard behavior.
        guard sameContent(pending.meta, item.meta) else { return false }
        if normalizedType(pending.meta.canonicalType) == "series",
           pending.season == nil,
           pending.episode == nil {
            return true
        }
        return pending.season == item.season && pending.episode == item.episode
    }

    private static func samePendingContent(
        _ lhs: NuvioMeta,
        season lhsSeason: Int?,
        episode lhsEpisode: Int?,
        and rhs: NuvioMeta,
        season rhsSeason: Int?,
        episode rhsEpisode: Int?
    ) -> Bool {
        guard lhsSeason == rhsSeason, lhsEpisode == rhsEpisode else { return false }
        if lhsSeason != nil, lhsEpisode != nil {
            return !contentIdentityKeys(for: lhs).isDisjoint(with: contentIdentityKeys(for: rhs))
        }
        return sameContent(lhs, rhs)
    }

    @discardableResult
    private static func persistPendingTraktMutations(
        _ entries: [PendingTraktMutation],
        profileId: String?
    ) -> Bool {
        guard let data = try? makeEncoder().encode(entries) else { return false }
        return writeData(data, forKey: pendingTraktStorageKey(for: profileId))
    }

    static func clearPendingTraktMutations(profileId: String?) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let remaining = allProviderMutations(profileId: profileId).filter {
            $0.provider.caseInsensitiveCompare(TraktWatchProgressSource.trakt.rawValue) != .orderedSame
        }
        _ = persistPendingTraktMutations(remaining, profileId: profileId)
    }

    // MARK: Tombstones — locally deleted marks awaiting remote deletion

    struct Tombstone: Codable, Equatable {
        let metaId: String
        let contentType: String?
        let imdbId: String?
        let tmdbId: Int?
        let season: Int?
        let episode: Int?
        let removedAt: Date
    }

    private static var tombstoneStorageKey: String {
        tombstoneStorageKey(for: activeProfileId)
    }

    private static func tombstoneStorageKey(for profileId: String?) -> String {
        guard let id = profileId, !id.isEmpty else { return "\(baseKey).tombstones" }
        return "\(baseKey).tombstones.\(id)"
    }

    static func tombstones() -> [Tombstone] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return tombstonesLocked(profileId: activeProfileId)
    }

    static func tombstones(profileId: String?) -> [Tombstone] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return tombstonesLocked(profileId: profileId)
    }

    private static func tombstonesLocked(profileId: String?) -> [Tombstone] {
        guard let data = readData(forKey: tombstoneStorageKey(for: profileId)),
              let decoded = try? JSONDecoder().decode([Tombstone].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func addTombstone(meta: NuvioMeta, season: Int?, episode: Int?) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        addTombstoneLocked(meta: meta, season: season, episode: episode, profileId: activeProfileId)
    }

    private static func addTombstone(meta: NuvioMeta, season: Int?, episode: Int?, profileId: String?) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        addTombstoneLocked(meta: meta, season: season, episode: episode, profileId: profileId)
    }

    private static func addTombstoneLocked(meta: NuvioMeta, season: Int?, episode: Int?, profileId: String?) {
        let entry = Tombstone(
            metaId: meta.id,
            contentType: meta.canonicalType,
            imdbId: meta.imdbId,
            tmdbId: meta.tmdbId,
            season: season,
            episode: episode,
            removedAt: Date()
        )
        let updated = tombstonesLocked(profileId: profileId).filter {
            !(tombstoneContentMatches($0, meta: meta)
                && $0.season == season && $0.episode == episode)
        } + [entry]
        _ = persistTombstonesLocked(updated, profileId: profileId)
    }

    private static func clearTombstone(meta: NuvioMeta, season: Int?, episode: Int?) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        clearTombstoneLocked(meta: meta, season: season, episode: episode, profileId: activeProfileId)
    }

    private static func clearTombstone(meta: NuvioMeta, season: Int?, episode: Int?, profileId: String?) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        clearTombstoneLocked(meta: meta, season: season, episode: episode, profileId: profileId)
    }

    private static func clearTombstoneLocked(meta: NuvioMeta, season: Int?, episode: Int?, profileId: String?) {
        let updated = tombstonesLocked(profileId: profileId).filter {
            !(tombstoneContentMatches($0, meta: meta)
                && $0.season == season && $0.episode == episode)
        }
        _ = persistTombstonesLocked(updated, profileId: profileId)
    }

    private static func tombstoneMatches(_ tombstone: Tombstone, item: WatchedStoreItem) -> Bool {
        guard tombstoneContentMatches(tombstone, meta: item.meta) else { return false }
        if normalizedType(tombstone.contentType ?? item.meta.canonicalType) == "series",
           tombstone.season == nil,
           tombstone.episode == nil {
            return true
        }
        return tombstone.season == item.season && tombstone.episode == item.episode
    }

    private static func tombstoneContentMatches(_ tombstone: Tombstone, meta: NuvioMeta) -> Bool {
        let tombstoneType = tombstone.season != nil && tombstone.episode != nil
            ? "series"
            : tombstone.contentType.map(normalizedType)
        if let tombstoneType,
           tombstoneType != normalizedType(meta.canonicalType) {
            return false
        }
        let tombstoneKeys = contentIdentityKeys(
            metaId: tombstone.metaId,
            imdbId: tombstone.imdbId,
            tmdbId: tombstone.tmdbId
        )
        return !tombstoneKeys.isDisjoint(with: contentIdentityKeys(for: meta))
    }

    /// Called after the remote rows were deleted successfully.
    static func clearTombstones(_ cleared: [Tombstone]) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let remaining = tombstonesLocked(profileId: activeProfileId).filter { !cleared.contains($0) }
        _ = persistTombstonesLocked(remaining, profileId: activeProfileId)
    }

    static func clearTombstones(_ cleared: [Tombstone], profileId: String?) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let remaining = tombstonesLocked(profileId: profileId).filter { !cleared.contains($0) }
        _ = persistTombstonesLocked(remaining, profileId: profileId)
    }

    @discardableResult
    private static func persistTombstones(_ entries: [Tombstone]) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return persistTombstonesLocked(entries, profileId: activeProfileId)
    }

    @discardableResult
    private static func persistTombstones(_ entries: [Tombstone], profileId: String?) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return persistTombstonesLocked(entries, profileId: profileId)
    }

    @discardableResult
    private static func persistTombstonesLocked(_ entries: [Tombstone], profileId: String?) -> Bool {
        guard let data = try? JSONEncoder().encode(entries) else { return false }
        return writeData(data, forKey: tombstoneStorageKey(for: profileId))
    }

    static func replaceAll(_ newItems: [WatchedStoreItem]) {
        _ = persist(sanitizedSnapshot(newItems))
    }

    static func replaceAll(_ newItems: [WatchedStoreItem], profileId: String?) {
        _ = persist(sanitizedSnapshot(newItems), profileId: profileId)
    }

    private static func sanitizedSnapshot(_ newItems: [WatchedStoreItem]) -> [WatchedStoreItem] {
        // Re-snapshot so older rows with non-finite ratings or bloated guides
        // cannot poison a later encode of the full list.
        newItems.map {
            WatchedStoreItem(
                meta: $0.meta.persistenceSnapshot,
                watchedAt: $0.watchedAt,
                season: $0.season,
                episode: $0.episode,
                sources: $0.sources,
                watchCountsBySource: $0.watchCountsBySource,
                sourceAccountIDsBySource: $0.sourceAccountIDsBySource,
                sourceChangedAtBySource: $0.sourceChangedAtBySource,
                sourceStateBySource: $0.sourceStateBySource,
                lastCountedPlaybackIDsBySource: $0.lastCountedPlaybackIDsBySource,
                pendingPlaybackCompletions: $0.pendingPlaybackCompletions,
                pendingLibraryMutations: $0.pendingLibraryMutations,
                legacyUnattributed: $0.legacyUnattributed
            )
        }
        .sorted { $0.watchedAt > $1.watchedAt }
    }

    @discardableResult
    private static func persist(_ items: [WatchedStoreItem]) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return persistLocked(items, profileId: activeProfileId)
    }

    @discardableResult
    private static func persist(_ items: [WatchedStoreItem], profileId: String?) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return persistLocked(items, profileId: profileId)
    }

    @discardableResult
    private static func persistLocked(_ items: [WatchedStoreItem], profileId: String?) -> Bool {
        let sorted = items.sorted { $0.watchedAt > $1.watchedAt }
        let key = storageKey(for: profileId)

        if failNextPersistenceForTesting {
            failNextPersistenceForTesting = false
            persistenceDiagnostic = "write failed (injected test failure)"
            return false
        }

        guard let data = try? makeEncoder().encode(sorted) else {
            persistenceDiagnostic = "encode failed"
            return false
        }

        let saved = writeData(data, forKey: key)
        guard saved else {
            persistenceDiagnostic = "write failed"
            return false
        }

        let previousItems = profileId == activeProfileId ? cachedItems : nil
        if let previousItems,
           nuvioWatchedProjection(previousItems) != nuvioWatchedProjection(sorted) {
            nuvioSyncChangeGeneration &+= 1
        }
        if profileId == activeProfileId {
            cacheGeneration &+= 1
            cachedItems = sorted
            cachedKey = key
            cachedData = data
            cachedSnapshot = nil
            cachedLibrarySnapshots = [:]
            persistenceDiagnostic = "\(sorted.count) item(s), \(data.count) bytes"
        }

        let isUnchanged: Bool
        if let previousItems {
            isUnchanged = previousItems.count == sorted.count && zip(previousItems, sorted).allSatisfy { old, new in
                old.id == new.id
                    && old.watchedAt == new.watchedAt
                    && old.sources == new.sources
                    && old.watchCountsBySource == new.watchCountsBySource
                    && old.sourceAccountIDsBySource == new.sourceAccountIDsBySource
                    && old.sourceChangedAtBySource == new.sourceChangedAtBySource
                    && old.sourceStateBySource == new.sourceStateBySource
                    && old.lastCountedPlaybackIDsBySource == new.lastCountedPlaybackIDsBySource
                    && old.pendingPlaybackCompletions == new.pendingPlaybackCompletions
                    && old.pendingLibraryMutations == new.pendingLibraryMutations
                    && old.legacyUnattributed == new.legacyUnattributed
            }
        } else {
            isUnchanged = false
        }

        if !isUnchanged {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: changedNotification, object: nil)
            }
        }
        return true
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        // Same strategy as ContinueWatchingStore — default JSONEncoder throws on
        // Double.nan and a bare `try?` would drop the whole watched write.
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "Infinity",
            negativeInfinity: "-Infinity",
            nan: "NaN"
        )
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Infinity",
            negativeInfinity: "-Infinity",
            nan: "NaN"
        )
        return decoder
    }

    /// Deletes one profile's watched marks and tombstones, leaving every other
    /// profile untouched.
    ///
    /// ``eraseAllProfiles()`` is a sign-out operation — it removes the whole
    /// storage directory. Anything that only needs to clean up after itself
    /// (tests, in particular, which run inside the app's own container and so
    /// share these files with a real install) must use this instead.
    static func eraseProfile(_ profileId: String) {
        invalidateCache()
        let keys = [
            storageKey(for: profileId),
            tombstoneStorageKey(for: profileId),
            pendingTraktStorageKey(for: profileId)
        ]
        for key in keys {
            UserDefaults.standard.removeObject(forKey: key)
            if let url = storageURL(forKey: key) {
                try? FileManager.default.removeItem(at: url)
            }
            if let url = fallbackStorageURL(forKey: key) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    /// Deletes every profile's watched marks and tombstones (the tombstone keys
    /// share `baseKey` as their prefix) on sign-out.
    static func eraseAllProfiles() {
        invalidateCache()
        let defaults = UserDefaults.standard
        defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(baseKey) }
            .forEach { defaults.removeObject(forKey: $0) }
        if let directory = storageDirectoryURL {
            try? FileManager.default.removeItem(at: directory)
        }
        if let directory = fallbackStorageDirectoryURL {
            try? FileManager.default.removeItem(at: directory)
        }
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    // MARK: - Durable file storage (Application Support + Caches)

    private static func readData(forKey key: String) -> Data? {
        // A failed preferred-tier write can leave an older file beside a newer
        // fallback. Always choose the newest verified byte stream instead of
        // blindly preferring the stale primary copy.
        if let stored = newestStoredFile(forKey: key) {
            if stored.isFallback, let primaryURL = storageURL(forKey: key) {
                // Promote directly to the primary path. Calling writeData here
                // could succeed on the same tier and then delete the only good
                // fallback while incorrectly reporting a recovery.
                do {
                    try writeAndVerify(stored.data, to: primaryURL, verify: nil)
                    try? FileManager.default.removeItem(at: stored.url)
                    persistenceDiagnostic = "recovered \(primaryStorageLabel) storage"
                } catch {
                    persistenceDiagnostic = "using \(fallbackStorageLabel): \(diagnosticText(for: error))"
                }
            } else if !stored.isFallback,
                      let fallbackURL = fallbackStorageURL(forKey: key),
                      FileManager.default.fileExists(atPath: fallbackURL.path) {
                try? FileManager.default.removeItem(at: fallbackURL)
            }
            return stored.data
        }

        guard let defaultsData = UserDefaults.standard.data(forKey: key) else {
            return nil
        }

        // Older builds stored watched history in UserDefaults. Large accounts
        // can exceed tvOS preferences limits, so migrate each profile key to a
        // file the first time it is touched.
        if writeData(defaultsData, forKey: key, updateDiagnostic: false) {
            UserDefaults.standard.removeObject(forKey: key)
            persistenceDiagnostic = "migrated UserDefaults watched history"
        }
        return defaultsData
    }

    private struct StoredFile {
        let data: Data
        let url: URL
        let modifiedAt: Date
        let isFallback: Bool
    }

    private static func newestStoredFile(forKey key: String) -> StoredFile? {
        var candidates: [StoredFile] = []
        if let url = storageURL(forKey: key),
           let data = try? Data(contentsOf: url) {
            if data.isEmpty {
                try? FileManager.default.removeItem(at: url)
            } else {
                let modifiedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                candidates.append(StoredFile(data: data, url: url, modifiedAt: modifiedAt, isFallback: false))
            }
        }
        if let url = fallbackStorageURL(forKey: key),
           let data = try? Data(contentsOf: url) {
            if data.isEmpty {
                try? FileManager.default.removeItem(at: url)
            } else {
                let modifiedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                candidates.append(StoredFile(data: data, url: url, modifiedAt: modifiedAt, isFallback: true))
            }
        }
        return candidates.max { lhs, rhs in
            if lhs.modifiedAt == rhs.modifiedAt {
                // A remaining fallback represents a primary-write failure, so
                // let it win coarse filesystem timestamp ties.
                return !lhs.isFallback && rhs.isFallback
            }
            return lhs.modifiedAt < rhs.modifiedAt
        }
    }

    /// Writes `data` with a verify-read. Physical tvOS tries Caches first because
    /// some sideloaded containers reject Application Support; Simulator builds
    /// retain Application Support as the preferred tier.
    /// Optional `verify` round-trips the payload through JSON decode so a write
    /// that `items()` cannot load never reports success.
    @discardableResult
    private static func writeData(
        _ data: Data,
        forKey key: String,
        updateDiagnostic: Bool = true,
        verify: ((Data) throws -> Void)? = nil
    ) -> Bool {
        var primaryError: Error?

        if let url = storageURL(forKey: key) {
            do {
                try writeAndVerify(data, to: url, verify: verify)
                if let fallbackURL = fallbackStorageURL(forKey: key),
                   FileManager.default.fileExists(atPath: fallbackURL.path) {
                    try? FileManager.default.removeItem(at: fallbackURL)
                }
                if updateDiagnostic {
                    persistenceDiagnostic = "\(primaryStorageLabel): \(data.count) bytes"
                }
                return true
            } catch {
                primaryError = error
            }
        } else {
            primaryError = PersistenceError.storageUnavailable(primaryStorageLabel)
        }

        // Keep a verified copy on the secondary tier if the preferred location
        // is unavailable for this installation.
        if let fallbackURL = fallbackStorageURL(forKey: key) {
            do {
                try writeAndVerify(data, to: fallbackURL, verify: verify)
                if let primaryURL = storageURL(forKey: key),
                   FileManager.default.fileExists(atPath: primaryURL.path) {
                    try? FileManager.default.removeItem(at: primaryURL)
                }
                let reason = primaryError.map(diagnosticText(for:)) ?? "unknown error"
                if updateDiagnostic {
                    persistenceDiagnostic = "\(fallbackStorageLabel): \(data.count) bytes; \(reason)"
                }
                return true
            } catch {
                let primaryReason = primaryError.map(diagnosticText(for:)) ?? "unknown error"
                persistenceDiagnostic = "save failed: \(primaryReason); \(fallbackStorageLabel): \(diagnosticText(for: error))"
                print("Nuvio watched storage write failed: \(persistenceDiagnostic)")
                return false
            }
        }

        let reason = primaryError.map(diagnosticText(for:)) ?? "unknown error"
        persistenceDiagnostic = "save failed: \(reason); \(fallbackStorageLabel) unavailable"
        print("Nuvio watched storage write failed: \(persistenceDiagnostic)")
        return false
    }

    private static func writeAndVerify(
        _ data: Data,
        to url: URL,
        verify: ((Data) throws -> Void)?
    ) throws {
        if let verify {
            try verify(data)
        }
        try write(data, to: url)
        guard let saved = try? Data(contentsOf: url), saved == data else {
            throw PersistenceError.verificationFailed
        }
        if let verify {
            try verify(saved)
        }
    }

    private static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: [.atomic])
    }

    private static var storageDirectoryURL: URL? {
        #if os(tvOS) && !targetEnvironment(simulator)
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Nuvio", isDirectory: true)
            .appendingPathComponent(storageDirectoryName, isDirectory: true)
        #else
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(storageDirectoryName, isDirectory: true)
        #endif
    }

    private static var fallbackStorageDirectoryURL: URL? {
        #if os(tvOS) && !targetEnvironment(simulator)
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(storageDirectoryName, isDirectory: true)
        #else
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Nuvio", isDirectory: true)
            .appendingPathComponent(storageDirectoryName, isDirectory: true)
        #endif
    }

    private static var primaryStorageLabel: String {
        #if os(tvOS) && !targetEnvironment(simulator)
        return "Caches"
        #else
        return "Application Support"
        #endif
    }

    private static var fallbackStorageLabel: String {
        #if os(tvOS) && !targetEnvironment(simulator)
        return "Application Support fallback"
        #else
        return "Caches fallback"
        #endif
    }

    private static func storageURL(forKey key: String) -> URL? {
        storageDirectoryURL?.appendingPathComponent(fileName(forKey: key), isDirectory: false)
    }

    private static func fallbackStorageURL(forKey key: String) -> URL? {
        fallbackStorageDirectoryURL?.appendingPathComponent(fileName(forKey: key), isDirectory: false)
    }

    private static func fileName(forKey key: String) -> String {
        Data(key.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
            + ".json"
    }

    private static func diagnosticText(for error: Error) -> String {
        let singleLine = error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
        return String(singleLine.prefix(160))
    }
}

// MARK: - Per-profile settings

/// Backs every app setting with a per-profile `UserDefaults` suite so changing
/// the theme (or any other preference) on one profile never affects another.
///
/// SwiftUI views read it through `.defaultAppStorage(ProfileSettings.store(for:))`
/// so the 100-odd `@AppStorage` sites need no changes; the few direct
/// `UserDefaults` reads (subtitle style/language, reset) use `.current`.
///
/// A new profile is seeded with a copy of the active profile's settings at
    /// creation, then diverges independently. Existing installs whose settings live
    /// in `.standard` migrate that snapshot into each profile the first time it is
    /// used, so nobody loses their preferences when profiles arrive.
enum ProfileSettings {
    private static let suitePrefix = "nuvio.tv.profile.settings"
    private static let seededFlag = "nuvio.tv.profile.settings.seeded"
    private static let profileScopeKey = "nuvio.tv.profile.settings.profileID"
    private static let primaryProfileKey = "nuvio.tv.profile.settings.isPrimary"
    private static let traktIsolationMigrationKey = "nuvio.tv.profile.settings.traktIsolation.v1"
    private static let simklIsolationMigrationKey = "nuvio.tv.profile.settings.simklIsolation.v1"
    private static let mdbListIsolationMigrationKey = "nuvio.tv.profile.settings.mdbListIsolation.v1"
    private static let previousTrailerSoundMigrationKey = "nuvio.tv.profile.settings.trailerSound.v1"
    private static let trailerSoundMigrationKey = "nuvio.tv.profile.settings.trailerSound.v2"
    private static let trailerSoundLegacyFallbackKey = "nuvio.tv.profile.settings.trailerSound.legacyFallback"
    private static let nextEpisodeCountdownCleanupKey = "nuvio.tv.profile.settings.nextEpisodeCountdownCleanup.v1"
    static let settingsChangedNotification = Notification.Name("nuvio.tv.profile.settings.changed")
    /// Posted on the main thread after the active profile changes to another one
    /// (or to none), so state kept across profiles can be reset.
    static let activeProfileChangedNotification = Notification.Name("nuvio.tv.profile.active.changed")

    private static func postActiveProfileChanged() {
        let post = { NotificationCenter.default.post(name: activeProfileChangedNotification, object: nil) }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }

    /// Values identifying connected external tracking/metadata accounts on the device.
    /// They are deliberately not copied when a new profile is created: a profile
    /// must connect its own accounts explicitly.
    private static let profileLocalIntegrationKeys: Set<String> = [
        // Sharing openings
        SettingsKey.askedToShareOpenings,
        SettingsKey.askedToShareOpeningsOnUpdate,
        // Trakt
        SettingsKey.traktConnected,
        SettingsKey.traktClientID,
        SettingsKey.traktClientSecret,
        SettingsKey.traktRedirectURI,
        // Simkl
        SettingsKey.simklClientID,
        SettingsKey.simklAccessToken,
        SettingsKey.simklRefreshToken,
        SettingsKey.simklPlanToWatchHomeCatalogs,
        // WeTrakr
        SettingsKey.wetrakrAccessToken,
        SettingsKey.wetrakrRefreshToken,
        // MDBList
        SettingsKey.mdbListApiKey,
        SettingsKey.mdbListEnabled,
        // Provider credentials stay local to the profile that entered them.
        SettingsKey.tmdbApiKey,
        SettingsKey.debridApiKey,
        SettingsKey.torboxAccessToken,
        SettingsKey.premiumizeAccessToken,
        SettingsKey.realDebridAccessToken,
        SettingsKey.realDebridRefreshToken,
        SettingsKey.realDebridClientID,
        SettingsKey.realDebridClientSecret,
        SettingsKey.realDebridTokenExpiresAt,
        SettingsKey.debridAuthRejectedProviders,
        SettingsKey.seekrApiKey
    ]

    private static var profileLocalTraktKeys: Set<String> { profileLocalIntegrationKeys }

    /// The first time, takes the server list stored under `key` for this Apple TV's own: until then
    /// nothing says which part of it was synced here, and a settings sync may replace it next.
    static func keepOwnServers(from key: String, under ownKey: String) {
        guard current.data(forKey: ownKey) == nil else { return }
        current.set(current.data(forKey: key) ?? Data("[]".utf8), forKey: ownKey)
    }

    static func notifySettingsChanged() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: settingsChangedNotification, object: nil)
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: settingsChangedNotification, object: nil)
                NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
            }
        }
    }

    /// Settings store for the active profile. `.standard` until one is loaded
    /// (e.g. on the login / "Who's watching?" screens).
    private(set) static var current: UserDefaults {
        get { lent?.store ?? shown }
        set { shown = newValue }
    }
    private(set) static var activeProfileID: String? {
        get { lent?.id ?? televisionProfileID }
        set { televisionProfileID = newValue }
    }
    nonisolated(unsafe) private static var shown: UserDefaults = .standard
    /// The one that is on, whoever asks.
    nonisolated(unsafe) private(set) static var televisionProfileID: String?

    private struct Lent: @unchecked Sendable {
        let id: String
        let store: UserDefaults
    }
    @TaskLocal private static var lent: Lent?

    /// Done under a profile that isn't the one on the television: it and every task it starts reads and writes that one's
    /// settings and add-ons. One that was never opened on this Apple TV has none yet, so it goes by those of the television.
    static func under<T>(_ profile: String, _ work: () throws -> T) rethrows -> T {
        let store = store(for: profile)
        guard profile != televisionProfileID, store.bool(forKey: seededFlag) else { return try $lent.withValue(nil, operation: work) }
        return try $lent.withValue(Lent(id: profile, store: store), operation: work)
    }

    static func hasSettings(_ profile: String) -> Bool { profile == televisionProfileID || store(for: profile).bool(forKey: seededFlag) }

    /// Stable Keychain namespace for secrets belonging to the active profile.
    static var activeProfileScope: String { activeProfileID ?? "default" }

    /// The suite backing a given profile id, or `.standard` when there is none.
    /// Each profile's suite is created once and reused, so every call for a
    /// profile returns the same object. ContentView passes this to
    /// `.defaultAppStorage` in its body; a new object on every body run made
    /// SwiftUI treat the storage as changed and redraw every `@AppStorage`
    /// view (all rows and cards) each time ContentView re-rendered.
    ///
    /// This accessor must stay read-only. On upgrade, a profile suite may still
    /// contain a legacy oversized preference blob; writing the identity marker
    /// here would reach cfprefsd before `setActiveProfile` has purged it.
    static func store(for profileId: String?) -> UserDefaults {
        guard let id = profileId, !id.isEmpty else { return .standard }
        storesLock.lock()
        defer { storesLock.unlock() }
        if let cached = stores[id] { return cached }
        guard let suite = UserDefaults(suiteName: "\(suitePrefix).\(id)") else { return .standard }
        stores[id] = suite
        return suite
    }

    /// Resolves a cached profile suite without treating `.standard` as the
    /// active profile. Credential services also pass explicit IDs while a
    /// profile is being activated, before its suite marker is written.
    static func credentialScope(for store: UserDefaults) -> String {
        if store === UserDefaults.standard { return "default" }
        storesLock.lock()
        defer { storesLock.unlock() }
        if let activeProfileID, current === store { return activeProfileID }
        if let match = stores.first(where: { $0.value === store }) { return match.key }
        return "default"
    }

    private static let storesLock = NSLock()
    nonisolated(unsafe) private static var stores: [String: UserDefaults] = [:]

    /// Point reads/writes at a profile. Called on launch and on every switch.
    /// Seeds the profile from the pre-profile global settings the first time it
    /// is used so existing installs keep their preferences.
    static func setActiveProfile(_ profileId: String?, isPrimary: Bool? = nil) {
        guard let id = profileId, !id.isEmpty else { return }
        let suite = store(for: id)
        let profileMigrationSucceeded = HomeCatalogPayloadStore.migrateLegacyPreferences(in: suite, profileID: id)
        let standardMigrationSucceeded = HomeCatalogPayloadStore.migrateLegacyPreferences(in: .standard)
        let canMutatePreferences = profileMigrationSucceeded && standardMigrationSucceeded
        let primary = isPrimary ?? (id == "1")
        let needsSeed = !suite.bool(forKey: seededFlag)
        if canMutatePreferences {
            LargePayloadStore.purgeLegacyOversizedPreferences(in: suite)
            LargePayloadStore.purgeLegacyOversizedPreferences(in: .standard)
            // Mark only after cleanup. See the read-only `store(for:)` accessor.
            if suite.string(forKey: profileScopeKey) != id {
                suite.set(id, forKey: profileScopeKey)
            }
            seedFromGlobalIfNeeded(suite, isPrimary: primary)
        }

        // Profile selection remains active when disk migration fails. In that
        // case, skip preference mutations so an oversized legacy domain is not
        // sent back through cfprefsd.
        let changed = activeProfileID != id
        current = suite
        activeProfileID = id
        if changed { postActiveProfileChanged() }
        guard canMutatePreferences else { return }

        suite.set(primary, forKey: primaryProfileKey)
        migrateTraktIsolationIfNeeded(in: suite, isPrimary: primary)
        migrateSimklIsolationIfNeeded(in: suite, profileScope: id, isPrimary: primary)
        migrateMdbListIsolationIfNeeded(in: suite, profileScope: id, isPrimary: primary)
        ProviderCredentialStore.migrateLegacyCredentials(in: suite, profileScope: id)
        if primary {
            migrateOAuthMirrorsFromStandard(in: suite, profileScope: id)
        }
        _ = SimklAuthStore.state(in: suite, profileScope: id, tokenStorage: SimklKeychainTokenStorage())
        _ = WeTrakrAuthStore.state(in: suite, profileScope: id, tokenStorage: WeTrakrKeychainTokenStorage())
        migrateTrailerSoundIfNeeded(in: suite)
        SettingsBackground.migrateRemovedChoices(in: suite)
        clearMisimportedNextEpisodeCountdownIfNeeded(in: suite)
        AISubtitleKeyStore.migrateLegacyKey(from: suite, profileScope: id)
        if needsSeed {
            AISubtitleKeyStore.migrateLegacyKey(from: .standard, profileScope: id)
        }
        // Must run after `current` is pointed at the profile, and after the
        // watch-state stores have been scoped, because it inspects this
        // profile's Trakt/Simkl credentials.
        TraktSettingsStore.migrateWatchProgressSourceIfNeeded(in: suite)
    }

    static func clearActiveProfile() {
        let changed = activeProfileID != nil
        current = .standard
        activeProfileID = nil
        if changed { postActiveProfileChanged() }
    }

    /// The old sound preference now belongs only to card previews. Copy its
    /// value once into the new, broader trailer sound setting when a profile
    /// first loads. Mark even profiles without the old key so a later card
    /// preference change is never mistaken for upgrade data.
    static func migrateTrailerSoundIfNeeded(in store: UserDefaults) {
        guard !store.bool(forKey: trailerSoundMigrationKey) else { return }
        if store.object(forKey: SettingsKey.trailerSound) == nil {
            let previousMigrationAlreadyRan = store.bool(forKey: previousTrailerSoundMigrationKey)
            let legacyValue = store.object(forKey: SettingsKey.trailerPreviewSound) as? Bool
            if !previousMigrationAlreadyRan, let legacyValue {
                store.set(legacyValue, forKey: SettingsKey.trailerSound)
            } else {
                store.set(false, forKey: SettingsKey.trailerSound)
            }
            store.set(true, forKey: trailerSoundLegacyFallbackKey)
        }
        store.set(true, forKey: trailerSoundMigrationKey)
    }

    /// The choices of the Next Episode countdown row that older builds had.
    private static let nextEpisodeCountdownRowChoices: Set<Int> = [5, 10, 15, 20, 30]

    /// Whether a stored Next Episode countdown is one the old Settings row
    /// could have saved. Anything else came from the account sync, which
    /// used to copy the other apps' add-on wait into this key.
    static func isNextEpisodeCountdownRowValue(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue == Double(number.intValue) else { return false }
        return nextEpisodeCountdownRowChoices.contains(number.intValue)
    }

    /// Runs once per profile. Removes a stored Next Episode countdown that
    /// the old Settings row could not have saved, so the default applies
    /// again. A value the row could have saved is kept: it cannot be told
    /// apart from the viewer's own choice.
    static func clearMisimportedNextEpisodeCountdownIfNeeded(in store: UserDefaults) {
        guard !store.bool(forKey: nextEpisodeCountdownCleanupKey) else { return }
        if let stored = store.object(forKey: SettingsKey.autoPlayNextCountdown),
           !isNextEpisodeCountdownRowValue(stored) {
            store.removeObject(forKey: SettingsKey.autoPlayNextCountdown)
        }
        store.set(true, forKey: nextEpisodeCountdownCleanupKey)
    }

    /// A legacy account payload may arrive after profile activation. Import it
    /// while the new setting is absent or still holds the local migration
    /// fallback; subsequent syncs preserve the user's independent value.
    static func importLegacyTrailerSoundIfNeeded(_ legacyValue: Bool, in store: UserDefaults) {
        guard store.object(forKey: SettingsKey.trailerSound) == nil
                || store.bool(forKey: trailerSoundLegacyFallbackKey) else { return }
        store.set(legacyValue, forKey: SettingsKey.trailerSound)
        store.removeObject(forKey: trailerSoundLegacyFallbackKey)
    }

    /// Called when the user changes Trailer Sound or a sync imports its new
    /// key, so a later legacy import cannot replace the explicit preference.
    static func markTrailerSoundExplicit(in store: UserDefaults) {
        store.removeObject(forKey: trailerSoundLegacyFallbackKey)
    }

    /// Keep the default sound value exportable after Reset Settings removes
    /// all published keys while the one-time migration marker remains.
    static func resetTrailerSoundPreference(in store: UserDefaults) {
        store.set(false, forKey: SettingsKey.trailerSound)
        markTrailerSoundExplicit(in: store)
    }

    /// Returns whether a captured settings store still belongs to the active
    /// profile. Provider requests use this before and after suspension points
    /// so a late completion cannot write through the previous profile's link.
    static func isActiveStore(_ store: UserDefaults) -> Bool {
        if let scope = store.string(forKey: profileScopeKey) {
            guard let activeID = activeProfileID else { return false }
            return scope == activeID
        }
        guard activeProfileID != nil else { return true }
        return store === current || store === UserDefaults.standard
    }

    /// Whether this store represents the account's primary profile. This is
    /// used only to migrate legacy auth state; secondary profiles may still
    /// connect their own Trakt account explicitly.
    static func isPrimaryProfileStore(_ store: UserDefaults) -> Bool {
        if let value = store.object(forKey: primaryProfileKey) as? Bool {
            return value
        }
        if store === current, let activeProfileID {
            return activeProfileID == "1"
        }
        return store.string(forKey: profileScopeKey) == "1"
    }

    /// False for an id that no profile of this Apple TV has used.
    static func isSecondaryProfile(_ profileId: String) -> Bool {
        store(for: profileId).object(forKey: primaryProfileKey) as? Bool == false
    }

    static func isPrimaryCredentialScope(_ profileScope: String) -> Bool {
        isPrimaryProfileStore(store(for: profileScope))
    }

    /// Deletes the given profiles' settings suites and the pre-profile copies
    /// in `.standard`, so sign-out leaves no add-ons, API keys, or preferences
    /// behind. Points `current` back at `.standard` first so nothing keeps
    /// writing into a removed suite.
    static func eraseAll(profileIds: [String]) {
        current = .standard
        activeProfileID = nil
        IPTVSourceStore.removeAllSources(profileIDs: profileIds)
        let simklTokenStorage = SimklKeychainTokenStorage()
        let wetrakrTokenStorage = WeTrakrKeychainTokenStorage()
        let mdbListTokenStorage = MdbListKeychainTokenStorage()
        for id in Set(profileIds) where !id.isEmpty {
            let profileDefaults = store(for: id)
            _ = ProviderCredentialStore.removeAll(in: profileDefaults, profileScope: id)
            HomeCatalogPayloadStore.removeAll(in: profileDefaults, profileID: id)
            SimklAuthStore.clearAuth(
                profileScope: id,
                store: profileDefaults,
                tokenStorage: simklTokenStorage
            )
            WeTrakrAuthStore.clearAuth(
                profileScope: id,
                store: profileDefaults,
                tokenStorage: wetrakrTokenStorage
            )
            MdbListAuthStore.clearAuth(
                profileScope: id,
                store: store(for: id),
                tokenStorage: mdbListTokenStorage
            )
            AISubtitleKeyStore.remove(profileScope: id)
            Task { await AISubtitleTranslationCache.shared.removeAll(profileScope: id) }
            StreamBadgeSettingsStore.removeRules(for: id)
            AniListAccount.removeLogin(for: id)
            MALKeychain.remove(for: id)
            OpeningShare.removeProfile(id)
            UserDefaults.standard.removePersistentDomain(forName: "\(suitePrefix).\(id)")
        }
        HomeCatalogPayloadStore.removeAll(in: .standard)
        AISubtitleKeyStore.remove(profileScope: "default")
        // Keychain logins outlive the removed suites. Profile ids 1-6 and
        // "guest" are reused by the next account, and Trakt falls back across
        // "guest", "1" and "default", so the previous user's sessions would be
        // restored without these.
        TraktKeychainStorage.shared.clearAll()
        AniListAccount.removeLogin(for: "default")
        AniListAccount.clearStates()
        MALKeychain.remove(for: "default")
        OpeningShare.removeProfile("default")
        Task { await MALAccount.lists.forget() }
        Task { await AISubtitleTranslationCache.shared.removeAll(profileScope: "default") }
        StreamBadgeSettingsStore.removeRules(for: "default")
        SimklAuthStore.clearAuth(
            profileScope: "default",
            store: .standard,
            tokenStorage: simklTokenStorage
        )
        WeTrakrAuthStore.clearAuth(
            profileScope: "default",
            store: .standard,
            tokenStorage: wetrakrTokenStorage
        )
        MdbListAuthStore.clearAuth(
            profileScope: "default",
            store: .standard,
            tokenStorage: mdbListTokenStorage
        )
        mdbListTokenStorage.removeAll()
        // Removing the suites no longer takes the sync caches with them — they
        // are files now, and would otherwise be inherited by the next account.
        SimklSyncCache.eraseAll()
        AIHomeCatalogs.eraseAll()
        // Interrupted Jellyfin syncs keep the server's library listing in checkpoint pages.
        JellyfinSyncCheckpoints.eraseAll()
        LargePayloadStore.purgeLegacyOversizedPreferences(in: .standard)
        _ = ProviderCredentialStore.removeAll(in: .standard, profileScope: "default")
        if let primaryProfileId = Set(profileIds).first(where: { isPrimaryCredentialScope($0) }) {
            _ = ProviderCredentialStore.removeAll(in: .standard, profileScope: primaryProfileId)
        }
        for key in SettingsKey.all {
            UserDefaults.standard.removeObject(forKey: key)
        }
        // Recent searches were kept in `.standard` for every profile before they moved into
        // each profile's suite (removed above with the suites).
        UserDefaults.standard.removeObject(forKey: SearchHistoryStore.storageKey)
    }

    /// Clone the current profile's settings into a freshly created profile, then
    /// mark it seeded so the global migration never overwrites the copy.
    static func seedNewProfile(_ profileId: String, copyingFrom source: UserDefaults? = nil) {
        let destination = store(for: profileId)
        let sourceStore = source ?? current
        // First: clearing a login below finds the Keychain items through these two.
        destination.set(profileId, forKey: profileScopeKey)
        destination.set(false, forKey: primaryProfileKey)
        copySettings(from: sourceStore, to: destination, includeProfileLocalIntegrationSettings: false)
        if destination.object(forKey: SettingsKey.trailerSound) == nil,
           sourceStore.bool(forKey: previousTrailerSoundMigrationKey)
                || sourceStore.bool(forKey: trailerSoundMigrationKey) {
            // Older migration code could mark a profile initialized before its
            // card preference changed, leaving Trailer Sound absent. Preserve
            // the new setting's off default when cloning that profile.
            destination.set(false, forKey: SettingsKey.trailerSound)
            destination.set(true, forKey: trailerSoundLegacyFallbackKey)
        } else if sourceStore.bool(forKey: trailerSoundLegacyFallbackKey) {
            destination.set(true, forKey: trailerSoundLegacyFallbackKey)
        }
        clearTraktProfileState(in: destination)
        clearSimklProfileState(in: destination, profileScope: profileId)
        clearWeTrakrProfileState(in: destination, profileScope: profileId)
        clearMdbListProfileState(in: destination, profileScope: profileId)
        _ = ProviderCredentialStore.removeAll(in: destination, profileScope: profileId)
        // Secrets never cross profile boundaries. Keep AI translation disabled
        // until this profile explicitly supplies its own Keychain credential.
        destination.set(false, forKey: SettingsKey.aiSubtitlesEnabled)
        destination.removeObject(forKey: SettingsKey.aiSubtitlesGeminiAPIKey)
        destination.set(true, forKey: seededFlag)
        destination.set(true, forKey: traktIsolationMigrationKey)
        destination.set(true, forKey: simklIsolationMigrationKey)
        destination.set(true, forKey: mdbListIsolationMigrationKey)
    }

    private static func seedFromGlobalIfNeeded(_ suite: UserDefaults, isPrimary: Bool) {
        guard !suite.bool(forKey: seededFlag) else { return }
        copySettings(
            from: .standard,
            to: suite,
            includeProfileLocalIntegrationSettings: isPrimary
        )
        suite.set(true, forKey: seededFlag)
    }

    private static func copySettings(
        from source: UserDefaults,
        to destination: UserDefaults,
        includeProfileLocalIntegrationSettings: Bool = false
    ) {
        guard source != destination else { return }
        for key in SettingsKey.all
            where key != SettingsKey.aiSubtitlesGeminiAPIKey
                && (includeProfileLocalIntegrationSettings || !profileLocalIntegrationKeys.contains(key)) {
            if let value = source.object(forKey: key) {
                destination.set(value, forKey: key)
            }
        }
    }

    /// One-time cleanup for profiles created before Trakt credentials and the
    /// connection marker were treated as profile-local. A primary profile keeps
    /// its legacy login; a secondary profile must explicitly reconnect.
    private static func migrateTraktIsolationIfNeeded(
        in store: UserDefaults,
        isPrimary: Bool
    ) {
        guard !store.bool(forKey: traktIsolationMigrationKey) else {
            // Profile `1` could take the primary's login after this migration had run.
            if !isPrimary, TraktAuthStore.holdsPrimaryLogin(in: store) { TraktAuthStore.clearAuth(store: store) }
            return
        }
        if !isPrimary {
            clearTraktProfileState(in: store)
        }
        store.set(true, forKey: traktIsolationMigrationKey)
    }

    private static func clearTraktProfileState(in store: UserDefaults) {
        [
            SettingsKey.traktConnected,
            SettingsKey.traktClientID,
            SettingsKey.traktClientSecret,
            SettingsKey.traktRedirectURI
        ].forEach { store.removeObject(forKey: $0) }
        store.removeObject(forKey: SettingsKey.traktWatchProgressSource)
        store.removeObject(forKey: SettingsKey.watchProgressSourceChosenByUser)
        store.removeObject(forKey: SettingsKey.traktLibrarySourceMode)
        store.removeObject(forKey: SettingsKey.traktMoreLikeThisSource)
        TraktAuthStore.clearAuth(store: store)
    }

    private static func migrateSimklIsolationIfNeeded(
        in store: UserDefaults,
        profileScope: String,
        isPrimary: Bool
    ) {
        guard !store.bool(forKey: simklIsolationMigrationKey) else { return }
        if !isPrimary {
            clearSimklProfileState(in: store, profileScope: profileScope)
        }
        store.set(true, forKey: simklIsolationMigrationKey)
    }

    private static func clearSimklProfileState(in store: UserDefaults, profileScope: String) {
        store.removeObject(forKey: SettingsKey.simklAccessToken)
        store.removeObject(forKey: SettingsKey.simklRefreshToken)
        store.removeObject(forKey: SettingsKey.simklClientID)
        store.removeObject(forKey: SettingsKey.simklPlanToWatchHomeCatalogs)
        SimklAuthStore.clearAuth(
            profileScope: profileScope,
            store: store,
            tokenStorage: SimklKeychainTokenStorage()
        )
        RemoteTrackingState.normalizeWatchProgressSource(in: store)
        RemoteTrackingState.normalizeLibrarySource(in: store)
        RemoteTrackingState.normalizeMoreLikeThisSource(in: store)
    }

    private static func clearWeTrakrProfileState(in store: UserDefaults, profileScope: String) {
        store.removeObject(forKey: SettingsKey.wetrakrClientID)
        store.removeObject(forKey: SettingsKey.wetrakrClientSecret)
        store.removeObject(forKey: SettingsKey.wetrakrConnected)
        store.removeObject(forKey: SettingsKey.wetrakrAccessToken)
        store.removeObject(forKey: SettingsKey.wetrakrRefreshToken)
        WeTrakrAuthStore.clearAuth(
            profileScope: profileScope,
            store: store,
            tokenStorage: WeTrakrKeychainTokenStorage()
        )
        RemoteTrackingState.normalizeWatchProgressSource(in: store)
        RemoteTrackingState.normalizeLibrarySource(in: store)
    }

    private static func migrateOAuthMirrorsFromStandard(in profileStore: UserDefaults, profileScope: String) {
        let keychain = SystemProviderCredentialKeychain.shared
        let tokenMirrors: [(account: String, key: String, service: String, authMarker: String)] = [
            ("accessToken.\(profileScope)", SettingsKey.simklAccessToken, "com.nuvio.tv.simkl.auth", "nuvio.tv.simkl.auth.hasAccessToken"),
            ("refreshToken.\(profileScope)", SettingsKey.simklRefreshToken, "com.nuvio.tv.simkl.auth", "nuvio.tv.simkl.auth.hasAccessToken"),
            ("accessToken.\(profileScope)", SettingsKey.wetrakrAccessToken, "com.nuvio.tv.wetrakr.auth", "nuvio.tv.wetrakr.auth.hasAccessToken"),
            ("refreshToken.\(profileScope)", SettingsKey.wetrakrRefreshToken, "com.nuvio.tv.wetrakr.auth", "nuvio.tv.wetrakr.auth.hasAccessToken")
        ]
        for mirror in tokenMirrors {
            guard profileStore.bool(forKey: mirror.authMarker),
                  let legacy = UserDefaults.standard.string(forKey: mirror.key),
                  !legacy.isEmpty else { continue }
            switch keychain.read(service: mirror.service, account: mirror.account) {
            case .value:
                UserDefaults.standard.removeObject(forKey: mirror.key)
            case .missing:
                guard keychain.write(legacy, service: mirror.service, account: mirror.account),
                      case .value(let durable) = keychain.read(service: mirror.service, account: mirror.account),
                      durable == legacy else { continue }
                UserDefaults.standard.removeObject(forKey: mirror.key)
            case .failed:
                continue
            }
        }
    }

    private static func migrateMdbListIsolationIfNeeded(
        in store: UserDefaults,
        profileScope: String,
        isPrimary: Bool
    ) {
        guard !store.bool(forKey: mdbListIsolationMigrationKey) else { return }
        if !isPrimary {
            clearMdbListProfileState(in: store, profileScope: profileScope)
        }
        store.set(true, forKey: mdbListIsolationMigrationKey)
    }

    private static func clearMdbListProfileState(in store: UserDefaults, profileScope: String) {
        _ = ProviderCredentialStore.set(
            nil,
            forKey: SettingsKey.mdbListApiKey,
            in: store,
            profileScope: profileScope
        )
        store.removeObject(forKey: SettingsKey.mdbListEnabled)
        MdbListAuthStore.clearAuth(
            profileScope: profileScope,
            store: store,
            tokenStorage: MdbListKeychainTokenStorage()
        )
        RemoteTrackingState.normalizeWatchProgressSource(in: store)
        RemoteTrackingState.normalizeLibrarySource(in: store)
    }
}

/// Paginated catalog page
struct CatalogPage {
    let items: [NuvioMeta]
    let hasMore: Bool
    let page: Int
    let nextSkip: Int?

    init(
        items: [NuvioMeta],
        hasMore: Bool,
        page: Int,
        nextSkip: Int? = nil
    ) {
        self.items = items
        self.hasMore = hasMore
        self.page = page
        self.nextSkip = nextSkip
    }
}

/// Discover catalog option derived from add-on manifests and Cinemeta.
struct DiscoverCatalogOption: Identifiable, Equatable, Hashable {
    let key: String
    let addonId: String
    let addonName: String
    let manifestURL: URL
    let type: String
    let catalogId: String
    let catalogName: String
    let genreOptions: [String]
    let genreRequired: Bool
    let supportsPagination: Bool

    var id: String { key }

    init(
        key: String,
        addonId: String,
        addonName: String,
        manifestURL: URL,
        type: String,
        catalogId: String,
        catalogName: String,
        genreOptions: [String] = [],
        genreRequired: Bool = false,
        supportsPagination: Bool = false
    ) {
        self.key = key
        self.addonId = addonId
        self.addonName = addonName
        self.manifestURL = manifestURL
        self.type = type
        self.catalogId = catalogId
        self.catalogName = catalogName
        self.genreOptions = genreOptions
        self.genreRequired = genreRequired
        self.supportsPagination = supportsPagination
    }
}

// MARK: - Filter & Sort Models

/// Filter state for catalog browsing
struct FilterState: Equatable {
    var contentType: String = "movie"
    var genre: String? = nil
    var year: Int? = nil
    var sort: SortOption = .trending
}

/// Sort options for catalog
enum SortOption: String, CaseIterable {
    case trending = "top"
    case popular = "popular"
    case newest = "newest"
    case rating = "rating"

    var displayName: String {
        switch self {
        case .trending: return "Trending"
        case .popular: return "Popular"
        case .newest: return "Newest"
        case .rating: return "Top Rated"
        }
    }

    var catalogId: String {
        return self.rawValue
    }
}

// MARK: - UI State

/// UI state for catalog browse screen
struct CatalogBrowseUiState {
    var isLoading: Bool = false
    var items: [NuvioMeta] = []
    var currentPage: Int = 1
    var hasMore: Bool = true
    var filterState: FilterState = FilterState()
    var availableGenres: [String] = []
    var error: String? = nil
    var isLoadingMore: Bool = false
}

/// TMDB movie collection franchise (e.g. Marvel Cinematic Universe / Star Wars / Harry Potter).
struct TmdbMovieCollection: Identifiable, Equatable {
    let id: Int
    let name: String
    let overview: String?
    let posterURL: String?
    let backdropURL: String?
    let items: [RelatedTitle]
}

/// UI state for details screen
struct DetailsUiState {
    var isLoading: Bool = true
    var meta: NuvioMeta? = nil
    var streams: [NuvioStream] = []
    /// Per-add-on groups for the stream picker (stable ids, loading/error).
    var streamGroups: [AddonStreamGroup] = []
    /// Mirrors `StreamsDiscoveryState.revision` for cheap picker cache invalidation.
    var streamsRevision: UInt64 = 0
    var isLoadingStreams: Bool = false
    var streamsEmptyReason: StreamsEmptyStateReason? = nil
    var error: String? = nil
    var isInWatchlist: Bool = false
    var isWatched: Bool = false
    /// Related titles under the cast row (TMDB, Trakt, or Simkl recommendations).
    var moreLikeThis: [RelatedTitle] = []
    /// Counts the pictures found for an anime title's Related row after it was drawn (MyAnimeList
    /// names its relations without pictures): a change draws the row again with them.
    var relatedPicturesRevision: Int = 0
    /// Movie collection franchise (TMDB movie series).
    var collection: TmdbMovieCollection? = nil
    /// Production companies + networks from TMDB.
    var companies: [MetaCompany] = []
    /// TMDB creator/director and cast people, including profile photos.
    var people: [TmdbPersonMetadata] = []
    /// Simkl community rating, catalog rank, and drop rate.
    var simklRatings: SimklTitleRatings? = nil
    /// The authenticated user's optional MDBList rating for this title.
    var mdbListUserRating: Int? = nil
    /// Top liked Trakt comments (max 5).
    var comments: [TraktCommentReview] = []
    /// An anime's reviews from AniList and MAL (`AnimeReviews`), shown with the comments.
    var aniListReviews: [TraktCommentReview] = []
    var malReviews: [TraktCommentReview] = []
    /// IMDb parental guide advisories (violence, profanity, nudity, etc.), loaded when enabled in Details Page settings.
    var parentalGuide: [PlayerContentWarning] = []
}

/// Nil for missing or whitespace-only values, so blank artwork/status fields
/// from a compact catalog card count as "missing" when merging a full `/meta`
/// record into it.
func trimmedNonEmpty(_ value: String?) -> String? {
    guard let value else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

// MARK: - The Continue Watching of a profile that isn't on

/// For a phone that plays on its own under another profile than the television's. Read from the files and written back at
/// once: the caches and the Top Shelf belong to the profile that is on.
extension ContinueWatchingStore {
    static func items(ofProfile id: String) -> [ContinueWatchingItem] {
        guard id != activeProfileId else { return items() }
        waitForPendingWrites()
        guard let data = data(for: storageKey(for: id)), let all = try? makeDecoder().decode([ContinueWatchingItem].self, from: data) else { return [] }
        return all.filter { shouldKeep(position: $0.position, duration: $0.duration) }.sorted { $0.recencySortDate > $1.recencySortDate }
    }

    static func item(for meta: NuvioMeta, ofProfile id: String) -> ContinueWatchingItem? {
        items(ofProfile: id).first { $0.meta.id == meta.id || WatchedStore.sameContent($0.meta, meta) }
    }

    /// Where the title or the episode was left, nil when it is to start from the beginning.
    static func resumePosition(for meta: NuvioMeta, season: Int?, episode: Int?, ofProfile id: String) -> Double? {
        guard id != activeProfileId else { return resumePosition(for: meta, season: season, episode: episode) }
        guard let record = WatchProgressLedger.record(contentId: meta.id, season: season, episode: episode, profileId: id), !WatchProgressLedger.isComplete(record) else { return nil }
        return clampedResume(position: record.position, duration: record.duration)
    }

    static func save(meta: NuvioMeta, streamUrl: String, position: Double, duration: Double, episode: NuvioVideo?, ofProfile id: String) {
        guard id != activeProfileId else {
            return save(meta: meta, streamUrl: streamUrl, position: position, duration: duration, season: episode?.season, episode: episode?.episode, episodeId: episode?.id)
        }
        guard position.isFinite, duration.isFinite, position > 0, duration >= 60 else { return }
        note(meta, episode, position, duration, id)
        guard shouldKeep(position: position, duration: duration) else { return remove(metaId: meta.id, ofProfile: id) }
        put(ContinueWatchingItem(
            meta: meta, streamUrl: streamUrl, position: position, duration: duration, lastWatchedAt: Date(),
            season: episode?.season, episode: episode?.episode, released: episode?.released), id)
    }

    /// Seen to the end, with the next episode as what goes on.
    static func complete(meta: NuvioMeta, duration: Double, episode: NuvioVideo?, next: NuvioVideo?, ofProfile id: String) {
        guard duration.isFinite, duration > 0 else { return }
        if id == activeProfileId {
            markPlaybackCompleted(meta: meta, duration: duration, season: episode?.season, episode: episode?.episode)
            if let next { saveUpNext(meta: meta, duration: duration, season: next.season, episode: next.episode, released: next.released, seedSeason: episode?.season) }
            return
        }
        note(meta, episode, duration, duration, id)
        remove(metaId: meta.id, ofProfile: id)
        guard let next else { return }
        put(ContinueWatchingItem(
            meta: meta, streamUrl: "", position: 1, duration: max(duration, 120), lastWatchedAt: Date(), season: next.season, episode: next.episode,
            released: next.released, isUpNext: true, upNextSeedSeason: episode?.season), id)
    }

    static func remove(metaId: String, ofProfile id: String) {
        guard id != activeProfileId else { return remove(metaId: metaId) }
        let all = items(ofProfile: id), left = all.filter { $0.meta.id != metaId }
        if left.count != all.count { write(left, id) }
    }

    private static func note(_ meta: NuvioMeta, _ episode: NuvioVideo?, _ position: Double, _ duration: Double, _ id: String) {
        WatchProgressLedger.upsert(WatchProgressRecord(
            progressKey: WatchProgressLedger.progressKey(contentId: meta.id, season: episode?.season, episode: episode?.episode),
            contentId: meta.id, contentType: meta.isSeries ? "series" : "movie",
            videoId: WatchProgressLedger.videoId(contentId: meta.id, season: episode?.season, episode: episode?.episode),
            season: episode?.season, episode: episode?.episode, position: position, duration: duration, lastWatchedAt: Date(), isPendingPush: true
        ), profileId: id)
    }

    private static func put(_ item: ContinueWatchingItem, _ id: String) { write([item] + items(ofProfile: id).filter { $0.meta.id != item.meta.id }, id) }

    private static func write(_ items: [ContinueWatchingItem], _ id: String) {
        let key = storageKey(for: id)
        guard let url = storageURL(for: key), let data = try? makeEncoder().encode(Array(items.prefix(maxItems))) else { return }
        diskWrites.sync { try? writeAndVerify(data, to: url) }
        // The television has switched to this profile meanwhile.
        if cacheLock.withLock({ cachedKey == key }) {
            invalidateCache()
            NotificationCenter.default.post(name: changedNotification, object: nil)
        }
    }
}

extension WatchedStore {
    static func snapshot(ofProfile id: String) -> WatchedSnapshot {
        id == activeProfileId ? currentSnapshot() : WatchedSnapshot(items: items(profileId: id), source: .nuvioSync, additionalVisibleSources: [])
    }

    /// The whole title, or one episode of it, in a profile that isn't on.
    static func set(_ isWatched: Bool, _ meta: NuvioMeta, _ episodes: [NuvioVideo?], ofProfile id: String) {
        var all = items(profileId: id)
        for episode in episodes {
            all.removeAll { sameContent($0.meta, meta) && $0.season == episode?.season && $0.episode == episode?.episode }
            if isWatched { all.append(manualMark(meta: meta, watchedAt: Date(), season: episode?.season, episode: episode?.episode, source: .nuvioSync, currentItems: all)) }
        }
        replaceAll(all, profileId: id)
    }
}

extension CollectionsStore {
    static func collections(ofProfile id: String) -> [NuvioCollection] {
        guard id != activeProfileId else { return collections() }
        guard let data = readData(forKey: storageKey(for: id)), let rows = parseCollectionsArray(from: data) else { return [] }
        return rows.compactMap { row in (try? JSONSerialization.data(withJSONObject: row)).flatMap { try? JSONDecoder().decode(NuvioCollection.self, from: $0) } }
    }
}

extension LibraryStore {
    static func set(_ isKept: Bool, _ meta: NuvioMeta, ofProfile id: String) {
        let key = itemKey(meta)
        cacheLock.lock()
        defer { cacheLock.unlock() }
        var envelope = readEnvelopeLocked(forProfileId: id)
        let item = isKept ? LibraryStoreItem(meta: meta, addedAt: Date()) : nil
        envelope.items.removeAll { itemKey($0) == key }
        if let item { envelope.items = upserting(item, into: envelope.items) }
        envelope.mutations[key] = Mutation(token: UUID(), item: item, acknowledgedGeneration: nil)
        _ = persistEnvelopeLocked(envelope, forProfileId: id)
    }
}
