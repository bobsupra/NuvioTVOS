// Adapted from Bro IPTV Player, PlaylistParser.swift, commit
// d9ad086685993ecd2ee82dc5479d25a105e569c1 (MIT).
// Copyright (c) 2026 Mikhail Demidov. See ThirdParty/BroIPTV-LICENSE.txt.
import Foundation

enum IPTVImportLimits {
    static let maximumChannels = 100_000
}

struct IPTVPlaylistParser {

    struct Playlist: Equatable, Sendable {
        let tvgURL: String? // URL to an archive with program guide
        let imageURL: String? // URL to an archive with images (png, jpg) for stream logos
        let xTvgURL: String? // Backup url for `tvgURL`
        let tvgLogo: String? // URL to the playlist's main logo image
        let streams: [Stream]
    }

    struct Stream: Sendable, Hashable {
        let title: String
        let url: String
        let tvgLogo: String?
        let tvgID: String?
        let tvgName: String?
        let groupTitle: String?
        /// An upstream-stable identifier, when supplied by a provider API.
        var providerID: String? = nil
        var catchupInfo: IPTVCatchupInfo? = nil
    }

    enum ParserError: Error, Equatable {
        case invalidEncoding
        case invalidFormat
        case hlsPlaylist
        case tooLarge
    }

    private struct PlaylistBuilder {
        var tvgURL: String?
        var imageURL: String?
        var xTvgURL: String?
        var tvgLogo: String?
        var streams: [Stream] = []

        var playlist: Playlist {
            Playlist(
                tvgURL: tvgURL,
                imageURL: imageURL,
                xTvgURL: xTvgURL,
                tvgLogo: tvgLogo,
                streams: streams
            )
        }
    }

    private struct PendingStream {
        let title: String
        let tvgLogo: String?
        let tvgID: String?
        let tvgName: String?
        let groupTitle: String?
        let catchupInfo: IPTVCatchupInfo?

        func resolve(url: String) -> Stream {
            Stream(
                title: title,
                url: url,
                tvgLogo: tvgLogo,
                tvgID: tvgID,
                tvgName: tvgName,
                groupTitle: groupTitle,
                catchupInfo: catchupInfo
            )
        }
    }

    private static let m3uHeader = "#EXTM3U"
    private static let streamInfoHeader = "#EXTINF:"
    /// RFC 8216 HLS directives that identify a media or multivariant HLS manifest
    /// rather than an IPTV channel list. Non-HLS custom `#EXT-X-*` metadata lines
    /// (such as EPGenius's `#EXT-X-CREDENTIALS`) are ignored like other comments.
    private static let hlsPlaylistTags: Set<String> = [
        "#EXT-X-VERSION",
        "#EXT-X-TARGETDURATION",
        "#EXT-X-MEDIA-SEQUENCE",
        "#EXT-X-DISCONTINUITY-SEQUENCE",
        "#EXT-X-ENDLIST",
        "#EXT-X-PLAYLIST-TYPE",
        "#EXT-X-I-FRAMES-ONLY",
        "#EXT-X-PART-INF",
        "#EXT-X-SERVER-CONTROL",
        "#EXT-X-BYTERANGE",
        "#EXT-X-DISCONTINUITY",
        "#EXT-X-KEY",
        "#EXT-X-MAP",
        "#EXT-X-PROGRAM-DATE-TIME",
        "#EXT-X-GAP",
        "#EXT-X-BITRATE",
        "#EXT-X-PART",
        "#EXT-X-DATERANGE",
        "#EXT-X-SKIP",
        "#EXT-X-PRELOAD-HINT",
        "#EXT-X-RENDITION-REPORT",
        "#EXT-X-MEDIA",
        "#EXT-X-STREAM-INF",
        "#EXT-X-I-FRAME-STREAM-INF",
        "#EXT-X-SESSION-KEY",
        "#EXT-X-CONTENT-STEERING",
        "#EXT-X-INDEPENDENT-SEGMENTS",
        "#EXT-X-START",
        "#EXT-X-DEFINE"
    ]
    private static let attributeRegex = try! NSRegularExpression(
        pattern: #"([A-Za-z0-9_-]+)\s*=\s*("([^"]*)"|([^\s,]+))"#
    )

    private let content: String

    init(string: String) {
        content = Self.normalize(string)
    }

    init(data: Data, encoding: String.Encoding = .utf8) throws {
        guard let string = String(data: data, encoding: encoding) else {
            throw ParserError.invalidEncoding
        }

        content = Self.normalize(string)
    }

    func parse(maximumItems: Int = IPTVImportLimits.maximumChannels) throws -> [Playlist] {
        var playlists: [Playlist] = []
        var currentPlaylist: PlaylistBuilder?
        var pendingStream: PendingStream?
        var hasHeader = false
        var parserError: ParserError?
        var streamCount = 0
        var playlistCount = 0
        var lineCount = 0
        var wasCancelled = false
        content.enumerateLines { rawLine, stop in
            lineCount += 1
            if lineCount.isMultiple(of: 1_024), Task<Never, Never>.isCancelled {
                wasCancelled = true
                stop = true
                return
            }
            guard parserError == nil else {
                stop = true
                return
            }
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)

            if line.isEmpty {
                return
            }

            if Self.isHLSPlaylistTag(line) {
                parserError = .hlsPlaylist
                stop = true
                return
            }

            if Self.hasCaseInsensitivePrefix(line, Self.m3uHeader) {
                guard playlistCount < maximumItems else {
                    parserError = .tooLarge
                    stop = true
                    return
                }
                playlistCount += 1
                if let currentPlaylist {
                    playlists.append(currentPlaylist.playlist)
                }

                currentPlaylist = Self.buildPlaylist(from: line)
                pendingStream = nil
                hasHeader = true
                return
            }

            guard currentPlaylist != nil else {
                return
            }

            if Self.hasCaseInsensitivePrefix(line, Self.streamInfoHeader) {
                pendingStream = Self.buildStream(from: line)
                return
            }

            if line.hasPrefix("#") {
                return
            }

            guard let resolvedStream = pendingStream else {
                return
            }

            guard streamCount < maximumItems else {
                parserError = .tooLarge
                stop = true
                return
            }
            // Kodi-style lists append request headers after "|"; they are not part of the address.
            let address = String(line.prefix { $0 != "|" })
            currentPlaylist?.streams.append(resolvedStream.resolve(url: address))
            streamCount += 1
            pendingStream = nil
        }

        if wasCancelled { throw CancellationError() }
        if let parserError { throw parserError }

        guard hasHeader else {
            throw ParserError.invalidFormat
        }

        if let currentPlaylist {
            playlists.append(currentPlaylist.playlist)
        }


        return playlists
    }

    private static func isHLSPlaylistTag(_ line: String) -> Bool {
        guard line.hasPrefix("#") else { return false }
        let tag = line.prefix { $0 != ":" && !$0.isWhitespace }.uppercased()
        guard tag.hasPrefix("#EXT-X-") else { return false }
        return hlsPlaylistTags.contains(tag)
    }

    private static func hasCaseInsensitivePrefix(_ line: String, _ prefix: String) -> Bool {
        line.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil
    }

    private static func normalize(_ string: String) -> String {
        let withoutBOM = string.hasPrefix("\u{feff}") ? String(string.dropFirst()) : string
        return withoutBOM
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func buildPlaylist(from line: String) -> PlaylistBuilder {
        let attributes = parseAttributes(in: String(line.dropFirst(m3uHeader.count)))

        return PlaylistBuilder(
            tvgURL: attributes["url-tvg"],
            imageURL: attributes["url-img"],
            xTvgURL: attributes["x-tvg-url"],
            tvgLogo: attributes["tvg-logo"]
        )
    }

    private static func buildStream(from line: String) -> PendingStream {
        let body = String(line.dropFirst(streamInfoHeader.count))
        let (metadata, title) = splitMetadataAndTitle(in: body)
        let attributes = parseAttributes(in: metadata)

        return PendingStream(
            title: title,
            tvgLogo: attributes["tvg-logo"],
            tvgID: attributes["tvg-id"],
            tvgName: attributes["tvg-name"],
            groupTitle: attributes["group-title"],
            catchupInfo: IPTVCatchupURLBuilder.parseM3U(attributes: attributes)
        )
    }

    private static func splitMetadataAndTitle(in line: String) -> (metadata: String, title: String) {
        var isInsideQuotes = false

        // Commas inside quoted attributes are part of metadata, not the title separator.
        for index in line.indices {
            let character = line[index]

            if character == "\"" {
                isInsideQuotes.toggle()
                continue
            }

            if character == ",", !isInsideQuotes {
                let metadata = String(line[..<index]).trimmingCharacters(in: .whitespaces)
                let titleStart = line.index(after: index)
                let title = String(line[titleStart...]).trimmingCharacters(in: .whitespaces)

                return (metadata, title)
            }
        }

        return (line.trimmingCharacters(in: .whitespaces), "")
    }

    private static func parseAttributes(in line: String) -> [String: String] {
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        var attributes: [String: String] = [:]

        for match in attributeRegex.matches(in: line, range: nsRange) {
            guard
                let keyRange = Range(match.range(at: 1), in: line)
            else {
                continue
            }

            let key = String(line[keyRange])
            let valueRange = Range(match.range(at: 3), in: line)
                ?? Range(match.range(at: 4), in: line)

            guard let valueRange else {
                continue
            }

            attributes[key.lowercased()] = String(line[valueRange])
        }

        return attributes
    }
}
