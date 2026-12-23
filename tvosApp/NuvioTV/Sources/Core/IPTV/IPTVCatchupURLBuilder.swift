import Foundation

struct IPTVCatchupInfo: Equatable, Hashable, Codable, Sendable {
    enum Mode: String, Codable, Sendable {
        case xtream
        case defaultMode = "default"
        case append
        case shift
        case flussonic
        case custom
    }

    let mode: Mode
    let days: Int
    let sourceTemplate: String?
    let xtreamStreamID: String?

    init(
        mode: Mode,
        days: Int,
        sourceTemplate: String? = nil,
        xtreamStreamID: String? = nil
    ) {
        self.mode = mode
        self.days = max(1, days)
        self.sourceTemplate = sourceTemplate
        self.xtreamStreamID = xtreamStreamID
    }
}

/// Builds timeshift / catch-up replay URLs for Xtream Codes (`tv_archive`)
/// and M3U (`catchup`, `catchup-days`, `catchup-source`, `tvg-rec`) streams.
enum IPTVCatchupURLBuilder {
    static let defaultDays = 7

    static func parseM3U(attributes: [String: String]) -> IPTVCatchupInfo? {
        let rawMode = attributes["catchup"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawTemplate = attributes["catchup-source"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let template = (rawTemplate?.isEmpty == false) ? rawTemplate : nil
        let days = parsePositiveInt(attributes["catchup-days"])
            ?? parsePositiveInt(attributes["tvg-rec"])
            ?? parsePositiveInt(attributes["timeshift"])
            ?? ((rawMode != nil || template != nil) ? defaultDays : nil)

        guard let days, days > 0 else { return nil }

        let mode: IPTVCatchupInfo.Mode
        switch rawMode {
        case "append":
            mode = .append
        case "shift", "timeshift":
            mode = .shift
        case "flussonic", "flussonic-hls", "flussonic-ts", "fs":
            mode = .flussonic
        case "default":
            mode = template != nil ? .defaultMode : .shift
        case "xtream", "xc":
            mode = .xtream
        case nil:
            mode = template != nil ? .custom : .shift
        default:
            mode = template != nil ? .custom : .shift
        }

        return IPTVCatchupInfo(
            mode: mode,
            days: days,
            sourceTemplate: template,
            xtreamStreamID: nil
        )
    }

    static func isProgrammeEligible(
        _ programme: IPTVProgramme,
        catchup: IPTVCatchupInfo?,
        now: Date = Date()
    ) -> Bool {
        guard let catchup, catchup.days > 0 else { return false }
        guard programme.end <= now else { return false }
        let oldestAllowed = now.addingTimeInterval(-TimeInterval(catchup.days) * 86_400)
        return programme.start >= oldestAllowed
    }

    static func buildURL(
        channelStreamURL: URL,
        catchup: IPTVCatchupInfo,
        programme: IPTVProgramme,
        xtreamCredentials: IPTVXtreamCredentials? = nil,
        now: Date = Date()
    ) -> URL? {
        guard programme.end > programme.start else { return nil }
        let startSeconds = Int(programme.start.timeIntervalSince1970)
        let endSeconds = Int(programme.end.timeIntervalSince1970)
        let durationSeconds = max(60, endSeconds - startSeconds)
        let durationMinutes = max(1, Int(ceil(TimeInterval(durationSeconds) / 60.0)))
        let nowSeconds = Int(now.timeIntervalSince1970)
        let offsetSeconds = max(0, nowSeconds - startSeconds)

        switch catchup.mode {
        case .xtream:
            if let credentials = xtreamCredentials,
               let streamID = catchup.xtreamStreamID ?? extractXtreamStreamID(from: channelStreamURL) {
                return buildXtreamTimeshiftURL(
                    credentials: credentials,
                    streamID: streamID,
                    start: programme.start,
                    durationMinutes: durationMinutes
                )
            }
            if let template = catchup.sourceTemplate {
                return buildTemplateURL(
                    template: template,
                    baseURL: channelStreamURL,
                    start: programme.start,
                    end: programme.end,
                    durationSeconds: durationSeconds,
                    offsetSeconds: offsetSeconds,
                    nowSeconds: nowSeconds
                )
            }
            return buildShiftURL(baseURL: channelStreamURL, startSeconds: startSeconds, nowSeconds: nowSeconds)

        case .defaultMode, .custom:
            if let template = catchup.sourceTemplate {
                return buildTemplateURL(
                    template: template,
                    baseURL: channelStreamURL,
                    start: programme.start,
                    end: programme.end,
                    durationSeconds: durationSeconds,
                    offsetSeconds: offsetSeconds,
                    nowSeconds: nowSeconds
                )
            }
            return buildShiftURL(baseURL: channelStreamURL, startSeconds: startSeconds, nowSeconds: nowSeconds)

        case .append:
            guard let template = catchup.sourceTemplate else {
                return buildShiftURL(baseURL: channelStreamURL, startSeconds: startSeconds, nowSeconds: nowSeconds)
            }
            let expanded = expandTemplate(
                template,
                start: programme.start,
                end: programme.end,
                durationSeconds: durationSeconds,
                offsetSeconds: offsetSeconds,
                nowSeconds: nowSeconds
            )
            let baseString = channelStreamURL.absoluteString
            let combined: String
            if expanded.hasPrefix("?") || expanded.hasPrefix("&") {
                if baseString.contains("?"), expanded.hasPrefix("?") {
                    combined = baseString + "&" + expanded.dropFirst()
                } else {
                    combined = baseString + expanded
                }
            } else {
                combined = baseString + expanded
            }
            return URL(string: combined)

        case .shift:
            return buildShiftURL(baseURL: channelStreamURL, startSeconds: startSeconds, nowSeconds: nowSeconds)

        case .flussonic:
            return buildFlussonicURL(
                baseURL: channelStreamURL,
                startSeconds: startSeconds,
                durationSeconds: durationSeconds,
                nowSeconds: nowSeconds
            )
        }
    }

    // MARK: - Private Builders

    private static func buildXtreamTimeshiftURL(
        credentials: IPTVXtreamCredentials,
        streamID: String,
        start: Date,
        durationMinutes: Int
    ) -> URL? {
        guard IPTVXtreamClient.valid(credentials),
              var components = URLComponents(url: credentials.server, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        guard let encodedUser = credentials.username.addingPercentEncoding(withAllowedCharacters: allowed),
              let encodedPass = credentials.password.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd:HH-mm"
        let formattedStart = formatter.string(from: start)
        let ext = credentials.output.rawValue
        let prefix = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let segments = [prefix, "timeshift", encodedUser, encodedPass, String(durationMinutes), formattedStart, "\(streamID).\(ext)"]
            .filter { !$0.isEmpty }
        components.percentEncodedPath = "/" + segments.joined(separator: "/")
        return components.url
    }

    private static func buildShiftURL(baseURL: URL, startSeconds: Int, nowSeconds: Int) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        var queryItems = (components.queryItems ?? []).filter { item in
            let lower = item.name.lowercased()
            return lower != "utc" && lower != "lutc"
        }
        queryItems.append(URLQueryItem(name: "utc", value: String(startSeconds)))
        queryItems.append(URLQueryItem(name: "lutc", value: String(nowSeconds)))
        components.queryItems = queryItems
        return components.url
    }

    private static func buildFlussonicURL(
        baseURL: URL,
        startSeconds: Int,
        durationSeconds: Int,
        nowSeconds: Int
    ) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let path = components.percentEncodedPath
        if path.hasSuffix("/index.m3u8") {
            let dir = String(path.dropLast("/index.m3u8".count))
            components.percentEncodedPath = "\(dir)/archive-\(startSeconds)-\(durationSeconds).m3u8"
            return components.url
        }
        if path.hasSuffix("/video.m3u8") {
            let dir = String(path.dropLast("/video.m3u8".count))
            components.percentEncodedPath = "\(dir)/video-\(startSeconds)-\(durationSeconds).m3u8"
            return components.url
        }
        if path.hasSuffix(".ts") {
            let stem = String(path.dropLast(3))
            components.percentEncodedPath = "\(stem)-\(startSeconds)-\(durationSeconds).ts"
            return components.url
        }
        return buildShiftURL(baseURL: baseURL, startSeconds: startSeconds, nowSeconds: nowSeconds)
    }

    private static func buildTemplateURL(
        template: String,
        baseURL: URL,
        start: Date,
        end: Date,
        durationSeconds: Int,
        offsetSeconds: Int,
        nowSeconds: Int
    ) -> URL? {
        let expanded = expandTemplate(
            template,
            start: start,
            end: end,
            durationSeconds: durationSeconds,
            offsetSeconds: offsetSeconds,
            nowSeconds: nowSeconds
        )
        return URL(string: expanded, relativeTo: baseURL)?.absoluteURL
    }

    private static func expandTemplate(
        _ template: String,
        start: Date,
        end: Date,
        durationSeconds: Int,
        offsetSeconds: Int,
        nowSeconds: Int
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let sComp = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: start)
        let eComp = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: end)

        let startEpoch = String(Int(start.timeIntervalSince1970))
        let endEpoch = String(Int(end.timeIntervalSince1970))
        let durationStr = String(durationSeconds)
        let offsetStr = String(offsetSeconds)
        let nowEpoch = String(nowSeconds)

        let replacements: [(String, String)] = [
            ("${start}", startEpoch),
            ("{start}", startEpoch),
            ("{utc}", startEpoch),
            ("${end}", endEpoch),
            ("{end}", endEpoch),
            ("{utcend}", endEpoch),
            ("${duration}", durationStr),
            ("{duration}", durationStr),
            ("${offset}", offsetStr),
            ("{offset}", offsetStr),
            ("{lutc}", nowEpoch),
            // Kodi IPTV Simple, which these templates are written for, defines both as `{lutc}`.
            ("${now}", nowEpoch),
            ("${timestamp}", nowEpoch),
            ("{Y}", String(format: "%04d", sComp.year ?? 1970)),
            ("{m}", String(format: "%02d", sComp.month ?? 1)),
            ("{d}", String(format: "%02d", sComp.day ?? 1)),
            ("{H}", String(format: "%02d", sComp.hour ?? 0)),
            ("{M}", String(format: "%02d", sComp.minute ?? 0)),
            ("{S}", String(format: "%02d", sComp.second ?? 0)),
            ("{eY}", String(format: "%04d", eComp.year ?? 1970)),
            ("{em}", String(format: "%02d", eComp.month ?? 1)),
            ("{ed}", String(format: "%02d", eComp.day ?? 1)),
            ("{eH}", String(format: "%02d", eComp.hour ?? 0)),
            ("{eM}", String(format: "%02d", eComp.minute ?? 0)),
            ("{eS}", String(format: "%02d", eComp.second ?? 0))
        ]

        var output = template
        for (token, value) in replacements {
            output = output.replacingOccurrences(of: token, with: value)
        }
        // `{duration:N}` / `{offset:N}` ask for the value in units of N seconds (60 for minutes).
        return output.replacing(#/\{(duration|offset):([0-9]+)\}/#) { match in
            guard let divider = Int(match.2), divider > 0 else { return String(match.0) }
            return String((match.1 == "duration" ? durationSeconds : offsetSeconds) / divider)
        }
    }

    private static func extractXtreamStreamID(from url: URL) -> String? {
        let lastComponent = url.lastPathComponent
        let stem = lastComponent.split(separator: ".").first.map(String.init) ?? lastComponent
        guard !stem.isEmpty, stem.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        return stem
    }

    private static func parsePositiveInt(_ raw: String?) -> Int? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let value = Int(trimmed), value > 0 else { return nil }
        return value
    }
}
