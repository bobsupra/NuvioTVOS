import Foundation

// Xtream endpoint structure informed by OpenIPTV's XtreamAPIService at
// ec9c1a5e94555179a5d57926057e1287d9cc090f. See ThirdParty/OpenIPTV-LICENSE.txt.
enum IPTVXtreamOutput: String, Codable, CaseIterable { case mpegTS = "ts", hls = "m3u8" }

/// Per-provider live stream transport preference (Automatic / HLS / MPEG-TS).
enum IPTVTransportPreference: String, Codable, CaseIterable, Equatable, Sendable {
    case automatic = "auto"
    case hls = "hls"
    case mpegTS = "ts"

    var xtreamOutput: IPTVXtreamOutput {
        switch self {
        case .hls: return .hls
        case .automatic, .mpegTS: return .mpegTS
        }
    }

    /// Rewrites compatible IPTV stream URLs (`.ts` / `.m3u8` path extensions or `output=`
    /// query parameters) to honor an explicit per-provider transport preference while
    /// preserving percent-encoded path credentials untouched.
    func resolvedStreamURL(from url: URL) -> URL {
        guard self != .automatic,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }

        if var queryItems = components.queryItems,
           let index = queryItems.firstIndex(where: { $0.name.lowercased() == "output" }),
           let current = queryItems[index].value?.lowercased() {
            switch self {
            case .hls where current == "ts" || current == "mpegts":
                queryItems[index].value = "m3u8"
                components.queryItems = queryItems
                return components.url ?? url
            case .mpegTS where current == "m3u8" || current == "hls":
                queryItems[index].value = "ts"
                components.queryItems = queryItems
                return components.url ?? url
            default:
                break
            }
        }

        let encodedPath = components.percentEncodedPath
        let lowerPath = encodedPath.lowercased()
        switch self {
        case .hls where lowerPath.hasSuffix(".ts"):
            components.percentEncodedPath = String(encodedPath.dropLast(3)) + ".m3u8"
            return components.url ?? url
        case .mpegTS where lowerPath.hasSuffix(".m3u8"):
            components.percentEncodedPath = String(encodedPath.dropLast(5)) + ".ts"
            return components.url ?? url
        default:
            return url
        }
    }
}

struct IPTVXtreamCredentials: Equatable {
    let server: URL
    let username: String
    let password: String
    var output: IPTVXtreamOutput = .mpegTS
}

enum IPTVXtreamError: Error, Equatable {
    case invalidConfiguration
    case invalidResponse
    case httpStatus(Int)
    case authenticationFailed
    case tooLarge
}

struct IPTVXtreamClient {
    private let session: URLSession
    private static let maxBytes = 64 * 1024 * 1024

    init(session: URLSession = IPTVAuthenticatedSession.shared) { self.session = session }

    func loadChannels(credentials: IPTVXtreamCredentials, sourceID: String) async throws -> [IPTVChannel] {
        guard !sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw IPTVXtreamError.invalidConfiguration }
        let authData = try await request(credentials: credentials, action: nil)
        let auth = try JSONDecoder().decode(Authentication.self, from: authData)
        guard auth.userInfo.auth.value == "1" else { throw IPTVXtreamError.authenticationFailed }
        // Categories enrich the channel list; an unavailable category endpoint
        // should not hide otherwise playable channels.
        var categoryNames: [String: String] = [:]
        do {
            let categories = try await request(credentials: credentials, action: "get_live_categories")
            let decoded = try JSONDecoder().decode(BoundedArray<Lossy<Category>>.self, from: categories).values
            for category in decoded.compactMap(\.value) {
                if let id = category.id.value, let name = category.name, !name.isEmpty { categoryNames[id] = name }
            }
        } catch {
            try Task.checkCancellation()
        }
        let data = try await request(credentials: credentials, action: "get_live_streams")
        let entries = try JSONDecoder().decode(BoundedArray<Lossy<LiveStream>>.self, from: data).values
        try Task.checkCancellation()
        let source = sourceID
        var streams: [IPTVPlaylistParser.Stream] = []
        streams.reserveCapacity(entries.count)
        for (index, lossy) in entries.enumerated() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            guard let entry = lossy.value,
                  let id = entry.streamID.value, !id.isEmpty,
                  let name = entry.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let url = Self.liveURL(credentials: credentials, streamID: id) else { continue }
            var stream = IPTVPlaylistParser.Stream(title: name, url: url.absoluteString,
                                                    tvgLogo: entry.icon, tvgID: entry.guideID,
                                                    tvgName: nil, groupTitle: entry.categoryID.flatMap { $0.value }.flatMap { categoryNames[$0] })
            stream.providerID = id
            streams.append(stream)
        }
        let playlist = IPTVPlaylistParser.Playlist(tvgURL: nil, imageURL: nil, xTvgURL: nil, tvgLogo: nil, streams: streams)
        do {
            return try IPTVChannelImporter.channels(from: [playlist], sourceID: source, baseURL: nil)
        } catch IPTVChannelImportError.tooLarge {
            throw IPTVXtreamError.tooLarge
        }
    }

    private func request(credentials: IPTVXtreamCredentials, action: String?) async throws -> Data {
        guard let url = Self.apiURL(credentials: credentials, action: action) else { throw IPTVXtreamError.invalidConfiguration }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("NuvioTV", forHTTPHeaderField: "User-Agent")
        do {
            return try await IPTVBoundedDataDownloader.download(
                request,
                in: session,
                maximumBytes: Self.maxBytes
            ).data
        } catch IPTVBoundedDownloadError.invalidResponse {
            throw IPTVXtreamError.invalidResponse
        } catch IPTVBoundedDownloadError.httpStatus(let status) {
            throw IPTVXtreamError.httpStatus(status)
        } catch IPTVBoundedDownloadError.tooLarge {
            throw IPTVXtreamError.tooLarge
        }
    }

    static func apiURL(credentials: IPTVXtreamCredentials, action: String?) -> URL? {
        guard valid(credentials), var components = URLComponents(url: credentials.server, resolvingAgainstBaseURL: false) else { return nil }
        let prefix = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = "/" + ([prefix, "player_api.php"].filter { !$0.isEmpty }.joined(separator: "/"))
        components.queryItems = [URLQueryItem(name: "username", value: credentials.username), URLQueryItem(name: "password", value: credentials.password)]
        if let action { components.queryItems?.append(URLQueryItem(name: "action", value: action)) }
        return components.url
    }

    /// Xtream XMLTV uses the same account as the API; keep the URL private and
    /// use the authenticated session's same-origin redirect policy.
    static func guideURL(credentials: IPTVXtreamCredentials) -> URL? {
        guard valid(credentials), var components = URLComponents(url: credentials.server, resolvingAgainstBaseURL: false) else { return nil }
        let prefix = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = "/" + ([prefix, "xmltv.php"].filter { !$0.isEmpty }.joined(separator: "/"))
        components.queryItems = [URLQueryItem(name: "username", value: credentials.username), URLQueryItem(name: "password", value: credentials.password)]
        return components.url
    }

    static func liveURL(credentials: IPTVXtreamCredentials, streamID: String) -> URL? {
        guard valid(credentials), !streamID.isEmpty,
              streamID.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              var components = URLComponents(url: credentials.server, resolvingAgainstBaseURL: false) else { return nil }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        guard let user = credentials.username.addingPercentEncoding(withAllowedCharacters: allowed),
              let password = credentials.password.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        let prefix = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.percentEncodedPath = "/" + ([prefix, "live", user, password, "\(streamID).\(credentials.output.rawValue)"].filter { !$0.isEmpty }.joined(separator: "/"))
        return components.url
    }

    private static func valid(_ credentials: IPTVXtreamCredentials) -> Bool {
        guard let c = URLComponents(url: credentials.server, resolvingAgainstBaseURL: false),
              let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil else { return false }
        return !credentials.username.isEmpty && !credentials.password.isEmpty
    }

    private struct Authentication: Decodable {
        let userInfo: UserInfo
        enum CodingKeys: String, CodingKey { case userInfo = "user_info" }
        struct UserInfo: Decodable { let auth: FlexibleValue }
    }

    private struct FlexibleValue: Decodable {
        let value: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let text = try? c.decode(String.self) { value = text }
            else if let number = try? c.decode(Int.self) { value = String(number) }
            else { value = nil }
        }
    }

    private struct LiveStream: Decodable {
        let streamID: FlexibleValue
        let name: String?
        let icon: String?
        let guideID: String?
        let categoryID: FlexibleValue?
        enum CodingKeys: String, CodingKey {
            case streamID = "stream_id", name, icon = "stream_icon", guideID = "epg_channel_id", categoryID = "category_id"
        }
    }

    private struct Category: Decodable {
        let id: FlexibleValue
        let name: String?
        enum CodingKeys: String, CodingKey { case id = "category_id", name = "category_name" }
    }

    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    private struct BoundedArray<Element: Decodable>: Decodable {
        let values: [Element]

        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            var values: [Element] = []
            while !container.isAtEnd {
                guard values.count < IPTVImportLimits.maximumChannels else { throw IPTVXtreamError.tooLarge }
                values.append(try container.decode(Element.self))
                if values.count.isMultiple(of: 512) { try Task.checkCancellation() }
            }
            self.values = values
        }
    }
}
