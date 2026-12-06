import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

struct IPTVProgramme: Equatable, Codable, Sendable {
    let channelID: String
    let title: String
    let start: Date
    let end: Date
}

enum IPTVXMLTVError: Error, Equatable { case invalidDocument, tooLarge }

/// Reads only programmes relevant to the requested channels and time window.
/// Does not fetch a guide or persist it; callers decide how to handle failure.
enum IPTVXMLTV {
    static let maximumXMLBytes = 128 * 1024 * 1024
    static let maximumProgrammes = 150_000
    private static let epgShareChannelIDRegex = try! NSRegularExpression(
        pattern: #"^(.+)\.[^.]+\.\(([A-Z]{2}),[^()]+\)\.([a-z]{2})$"#
    )

    static func parse(
        _ data: Data,
        channelIDs: Set<String>,
        window: Range<Date>,
        allowEPGShareAliases: Bool = false,
        channelNamesByID: [String: [String]] = [:],
        timeOffsetSeconds: TimeInterval = 0
    ) throws -> [IPTVProgramme] {
        guard data.count <= maximumXMLBytes else { throw IPTVXMLTVError.tooLarge }
        let parser = XMLParser(data: data)
        return try parse(
            parser,
            channelIDs: channelIDs,
            window: window,
            allowEPGShareAliases: allowEPGShareAliases,
            channelNamesByID: channelNamesByID,
            timeOffsetSeconds: timeOffsetSeconds
        )
    }

    static func parse(
        contentsOf fileURL: URL,
        byteCount: Int,
        channelIDs: Set<String>,
        window: Range<Date>,
        allowEPGShareAliases: Bool = false,
        channelNamesByID: [String: [String]] = [:],
        timeOffsetSeconds: TimeInterval = 0
    ) throws -> [IPTVProgramme] {
        guard byteCount <= maximumXMLBytes else { throw IPTVXMLTVError.tooLarge }
        guard let stream = InputStream(url: fileURL) else { throw IPTVXMLTVError.invalidDocument }
        let parser = XMLParser(stream: stream)
        return try parse(
            parser,
            channelIDs: channelIDs,
            window: window,
            allowEPGShareAliases: allowEPGShareAliases,
            channelNamesByID: channelNamesByID,
            timeOffsetSeconds: timeOffsetSeconds
        )
    }

    private static func parse(
        _ parser: XMLParser,
        channelIDs: Set<String>,
        window: Range<Date>,
        allowEPGShareAliases: Bool,
        channelNamesByID: [String: [String]],
        timeOffsetSeconds: TimeInterval
    ) throws -> [IPTVProgramme] {
        let aliases = allowEPGShareAliases ? channelAliases(for: channelIDs) : [:]
        let reader = Reader(
            channelIDs: channelIDs,
            aliases: aliases,
            channelNamesByID: channelNamesByID,
            timeOffsetSeconds: timeOffsetSeconds,
            window: window
        )
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), reader.sawRoot else {
            if reader.exceededLimit { throw IPTVXMLTVError.tooLarge }
            throw IPTVXMLTVError.invalidDocument
        }
        return reader.programmes.sorted { $0.start < $1.start }
    }

    /// EPGShare-style IDs can append a territory and locale to a station ID.
    /// Only map the anchored `<station>.<territory>.(CC,locale).cc` form when
    /// its country codes agree and exactly one requested channel has that station and country.
    private static func channelAliases(for requested: Set<String>) -> [String: String] {
        var stationTargets: [String: [String]] = [:]
        for channelID in requested {
            guard let separator = channelID.lastIndex(of: ".") else { continue }
            let station = channelID[..<separator]
            let country = channelID[channelID.index(after: separator)...]
            guard !station.isEmpty, country.count == 2, country.allSatisfy(\.isLetter) else { continue }
            let key = normalizedStation(station) + "." + country.lowercased()
            stationTargets[key, default: []].append(channelID)
        }
        return Dictionary(uniqueKeysWithValues: stationTargets.compactMap { station, targets in
            targets.count == 1 ? (station, targets[0]) : nil
        })
    }

    private static func normalizedStation(_ station: some StringProtocol) -> String {
        station.lowercased().replacingOccurrences(of: ".", with: "").replacingOccurrences(of: " ", with: "")
    }

    private final class Reader: NSObject, XMLParserDelegate {
        let channelIDs: Set<String>
        let aliases: [String: String]
        let channelNamesByID: [String: [String]]
        let timeOffsetSeconds: TimeInterval
        let window: Range<Date>
        var programmes: [IPTVProgramme] = []
        var nameMatchedTargets: [String: [String]] = [:]
        var sawRoot = false
        var exceededLimit = false
        var depth = 0
        var current: (channels: [String], start: Date, end: Date)?
        var currentChannelTagID: String?
        var displayName = ""
        var readingDisplayName = false
        var title = ""
        var readingTitle = false
        let formatter: DateFormatter = {
            let result = DateFormatter()
            result.locale = Locale(identifier: "en_US_POSIX")
            result.timeZone = TimeZone(secondsFromGMT: 0)
            result.dateFormat = "yyyyMMddHHmmss Z"
            result.isLenient = false
            return result
        }()

        init(
            channelIDs: Set<String>,
            aliases: [String: String],
            channelNamesByID: [String: [String]],
            timeOffsetSeconds: TimeInterval,
            window: Range<Date>
        ) {
            self.channelIDs = channelIDs
            self.aliases = aliases
            self.channelNamesByID = channelNamesByID
            self.timeOffsetSeconds = timeOffsetSeconds
            self.window = window
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
            if Task.isCancelled { parser.abortParsing(); return }
            depth += 1
            if depth == 1 { sawRoot = elementName == "tv" }
            guard sawRoot else { return }
            if elementName == "channel", depth == 2, !channelNamesByID.isEmpty {
                currentChannelTagID = attributes["id"]
                displayName = ""
                readingDisplayName = false
            } else if elementName == "display-name", depth == 3, currentChannelTagID != nil {
                displayName = ""
                readingDisplayName = true
            } else if elementName == "programme", depth == 2 {
                current = nil
                title = ""
                guard let rawID = attributes["channel"] else { return }
                let targets = matchedChannelIDs(rawID)
                guard !targets.isEmpty,
                      let rawStart = attributes["start"], let parsedStart = parseDate(rawStart),
                      let rawEnd = attributes["stop"], let parsedEnd = parseDate(rawEnd) else { return }
                let start = timeOffsetSeconds != 0 ? parsedStart.addingTimeInterval(timeOffsetSeconds) : parsedStart
                let end = timeOffsetSeconds != 0 ? parsedEnd.addingTimeInterval(timeOffsetSeconds) : parsedEnd
                guard start < end, start < window.upperBound, end > window.lowerBound else { return }
                current = (targets, start, end)
            } else if elementName == "title", depth == 3, current != nil, title.isEmpty {
                readingTitle = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if readingTitle { title.append(string) }
            if readingDisplayName { displayName.append(string) }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "display-name", depth == 3, readingDisplayName {
                readingDisplayName = false
                if let channelTagID = currentChannelTagID {
                    let normalized = IPTVChannelNameNormalizer.normalizeForEPG(displayName)
                    if !normalized.isEmpty, let targets = channelNamesByID[normalized], !targets.isEmpty {
                        var existing = nameMatchedTargets[channelTagID] ?? []
                        for target in targets where !existing.contains(target) {
                            existing.append(target)
                        }
                        nameMatchedTargets[channelTagID] = existing
                    }
                }
            } else if elementName == "channel", depth == 2 {
                currentChannelTagID = nil
                displayName = ""
                readingDisplayName = false
            }
            if elementName == "title", depth == 3 { readingTitle = false }
            if elementName == "programme", depth == 2, let entry = current {
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    for targetChannelID in entry.channels {
                        guard programmes.count < IPTVXMLTV.maximumProgrammes else {
                            exceededLimit = true
                            parser.abortParsing()
                            return
                        }
                        programmes.append(IPTVProgramme(channelID: targetChannelID, title: trimmed, start: entry.start, end: entry.end))
                    }
                }
                current = nil
            }
            depth -= 1
        }

        private func parseDate(_ text: String) -> Date? {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // XMLTV timestamps without an offset use UTC.
            return formatter.date(from: value.contains(" ") ? value : value + " +0000")
        }

        private func matchedChannelIDs(_ rawID: String) -> [String] {
            var matched: [String] = []
            if channelIDs.contains(rawID) {
                matched.append(rawID)
            } else if !aliases.isEmpty,
                      let match = IPTVXMLTV.epgShareChannelIDRegex.firstMatch(in: rawID, range: NSRange(rawID.startIndex..., in: rawID)),
                      match.numberOfRanges == 4,
                      let stationRange = Range(match.range(at: 1), in: rawID),
                      let countryRange = Range(match.range(at: 2), in: rawID),
                      let suffixRange = Range(match.range(at: 3), in: rawID) {
                let station = IPTVXMLTV.normalizedStation(rawID[stationRange])
                let country = rawID[countryRange]
                let suffix = rawID[suffixRange]
                let key = station + "." + suffix
                if country.lowercased() == suffix,
                   let target = aliases[key],
                   target.lowercased().hasSuffix("." + suffix) {
                    matched.append(target)
                }
            }
            if matched.isEmpty, let byName = nameMatchedTargets[rawID] {
                matched.append(contentsOf: byName)
            }
            return matched
        }
    }
}
