import Foundation
import SwiftUI

/// Normalizes IPTV channel names for cross-source duplicate grouping,
/// EPG `<display-name>` fallback matching, and sports broadcast matching.
enum IPTVChannelNameNormalizer {
    private static let leadingRegionRegex = try! NSRegularExpression(
        pattern: #"^(?:(?:\[[A-Za-z0-9\s/._-]{1,12}\]\s*(?:[:|\-•/]+\s*)?|\([A-Za-z0-9\s/._-]{1,12}\)\s*(?:[:|\-•/]+\s*)?|(?:us|usa|uk|ca|de|fr|es|it|nl|au|nz|in|pt|br|mx|ar|se|no|dk|fi|pl|tr|ae|sa|intl|eu|latam|na|hd|fhd|uhd|4k|sd|vip|raw)\s*[:|\-•/]+\s*))+"#,
        options: [.caseInsensitive]
    )

    private static let trailingQualityRegex = try! NSRegularExpression(
        pattern: #"(?:\s*(?:\[(?:4k|uhd|fhd|hd|sd|hevc|h\.?265|h\.?264|1080[pi]?|720p|60fps|50fps|raw|vip|backup|bk\d*|alt)\]|\((?:4k|uhd|fhd|hd|sd|hevc|h\.?265|h\.?264|1080[pi]?|720p|60fps|50fps|raw|vip|backup|bk\d*|alt)\)))+\s*$"#,
        options: [.caseInsensitive]
    )

    private static let qualityTokenRegex = try! NSRegularExpression(
        pattern: #"\b(?:4k|2160p|uhd|fhd|1080p|1080i|hd|720p|sd|hevc|h265|h264|60fps|50fps|raw|vip|backup|bk)\b"#,
        options: [.caseInsensitive]
    )

    private static let suffixTokenSet: Set<String> = [
        "4k", "2160p", "uhd", "fhd", "1080p", "1080i", "hd", "720p", "sd",
        "hevc", "h265", "h264", "60fps", "50fps", "raw", "vip", "backup", "bk"
    ]

    static func canonicalTokens(for rawName: String) -> [String] {
        var working = rawName
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let leadingRange = NSRange(location: 0, length: (working as NSString).length)
        working = leadingRegionRegex.stringByReplacingMatches(in: working, range: leadingRange, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let trailingRange = NSRange(location: 0, length: (working as NSString).length)
        working = trailingQualityRegex.stringByReplacingMatches(in: working, range: trailingRange, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var tokens = working.split { !$0.isLetter && !$0.isNumber }.map { String($0).lowercased() }
        while tokens.count > 1, let last = tokens.last, suffixTokenSet.contains(last) {
            tokens.removeLast()
        }
        return tokens
    }

    static func canonicalKey(for rawName: String) -> String {
        canonicalTokens(for: rawName).joined()
    }

    static func qualityScore(for rawName: String) -> Int {
        let range = NSRange(location: 0, length: (rawName as NSString).length)
        let matches = qualityTokenRegex.matches(in: rawName, range: range).compactMap { match -> String? in
            guard let swiftRange = Range(match.range, in: rawName) else { return nil }
            return rawName[swiftRange].lowercased()
        }
        if matches.contains("4k") || matches.contains("2160p") || matches.contains("uhd") {
            return 4
        }
        if matches.contains("fhd") || matches.contains("1080p") || matches.contains("1080i") {
            return 3
        }
        if matches.contains("hd") || matches.contains("720p") {
            return 2
        }
        if matches.contains("sd") {
            return 0
        }
        return 1
    }

    static func normalizeForEPG(_ rawName: String) -> String {
        canonicalKey(for: rawName)
    }
}

struct IPTVChannelBackup: Identifiable, Equatable, Sendable {
    let id: String
    let sourceID: UUID
    let sourceName: String
    let rawChannelID: String
    let name: String
    let streamURL: URL?
    let guideID: String?
    let logoURL: URL?
    var catchupInfo: IPTVCatchupInfo? = nil
}

struct IPTVBaseChannel: Identifiable, Equatable, Sendable {
    static let brandColors: [Color] = [
        Color(red: 0.15, green: 0.40, blue: 0.85),
        Color(red: 0.85, green: 0.20, blue: 0.35),
        Color(red: 0.10, green: 0.65, blue: 0.45),
        Color(red: 0.55, green: 0.25, blue: 0.85),
        Color(red: 0.90, green: 0.45, blue: 0.15),
        Color(red: 0.20, green: 0.60, blue: 0.85)
    ]

    let id: String
    let sourceID: UUID
    let sourceName: String
    let rawChannelID: String
    let name: String
    let logoURL: URL?
    let group: String
    let category: String
    let guideID: String?
    let brandColorIndex: Int
    let logoText: String
    let streamURL: URL?
    var catchupInfo: IPTVCatchupInfo?
    var backups: [IPTVChannelBackup]
    var memberSourceIDs: Set<UUID>

    init(
        id: String,
        sourceID: UUID,
        sourceName: String,
        rawChannelID: String,
        name: String,
        logoURL: URL?,
        group: String,
        category: String,
        guideID: String?,
        brandColorIndex: Int,
        logoText: String,
        streamURL: URL?,
        catchupInfo: IPTVCatchupInfo? = nil,
        backups: [IPTVChannelBackup] = [],
        memberSourceIDs: Set<UUID>? = nil
    ) {
        self.id = id
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.rawChannelID = rawChannelID
        self.name = name
        self.logoURL = logoURL
        self.group = group
        self.category = category
        self.guideID = guideID
        self.brandColorIndex = brandColorIndex
        self.logoText = logoText
        self.streamURL = streamURL
        self.catchupInfo = catchupInfo
        self.backups = backups
        self.memberSourceIDs = memberSourceIDs ?? [sourceID]
    }

    var brandColor: Color {
        Self.brandColors[brandColorIndex]
    }

    static func colorIndex(for name: String) -> Int {
        Int(UInt(bitPattern: name.hashValue) % UInt(brandColors.count))
    }

    /// Guide lookup keys in priority order: explicit primary guide ID, synthetic
    /// name-matched guide ID, then any backup guide keys.
    func guideLookupKeys() -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        func append(_ value: String?) {
            guard let value, !value.isEmpty, seen.insert(value).inserted else { return }
            result.append(value)
        }
        append(guideID)
        append(IPTVPreparedLineup.syntheticNameGuideID(sourceID: sourceID, rawChannelID: rawChannelID))
        for backup in backups {
            append(backup.guideID)
            append(IPTVPreparedLineup.syntheticNameGuideID(sourceID: backup.sourceID, rawChannelID: backup.rawChannelID))
        }
        return result
    }
}

struct IPTVPreparedSourceInput: Sendable {
    let source: IPTVSource
    let channels: [IPTVChannel]
    let stalkerChannels: [IPTVStalkerChannel]
    let addonChannels: [IPTVAddonChannel]
}

struct IPTVIndexedChannel: Identifiable, Equatable {
    let number: Int
    let channel: IPTVBaseChannel
    var id: String { channel.id }
}

struct IPTVChannelEPGSnapshot: Equatable {
    let programTitle: String
    let programTime: String
    let programProgress: CGFloat?
    let nextShow1Title: String
    let nextShow1Time: String
    let nextShow2Title: String
    let nextShow2Time: String
}

enum IPTVChannelGrouping {
    static func group(_ channels: [IPTVBaseChannel], enabled: Bool) -> [IPTVBaseChannel] {
        guard enabled, channels.count > 1 else { return channels }

        var groupIndicesByKey: [String: [Int]] = [:]
        var orderedKeys: [String] = []
        var ungroupedIndices = Set<Int>()

        for (index, channel) in channels.enumerated() {
            let key = IPTVChannelNameNormalizer.canonicalKey(for: channel.name)
            guard key.count >= 2 else {
                ungroupedIndices.insert(index)
                continue
            }
            if groupIndicesByKey[key] == nil {
                orderedKeys.append(key)
            }
            groupIndicesByKey[key, default: []].append(index)
        }

        // Preserve overall playlist appearance order by keying each merged group on its first appearance index.
        var outputItems: [(firstIndex: Int, channel: IPTVBaseChannel)] = []
        outputItems.reserveCapacity(channels.count)

        for index in ungroupedIndices.sorted() {
            outputItems.append((index, channels[index]))
        }

        for key in orderedKeys {
            guard let indices = groupIndicesByKey[key], let firstIdx = indices.first else { continue }
            if indices.count == 1 {
                outputItems.append((firstIdx, channels[firstIdx]))
                continue
            }

            let ranked = indices.sorted { lhsIdx, rhsIdx in
                let lhs = channels[lhsIdx]
                let rhs = channels[rhsIdx]
                let lhsScore = IPTVChannelNameNormalizer.qualityScore(for: lhs.name)
                let rhsScore = IPTVChannelNameNormalizer.qualityScore(for: rhs.name)
                if lhsScore != rhsScore { return lhsScore > rhsScore }
                let lhsHasGuide = lhs.guideID != nil
                let rhsHasGuide = rhs.guideID != nil
                if lhsHasGuide != rhsHasGuide { return lhsHasGuide }
                let lhsHasLogo = lhs.logoURL != nil
                let rhsHasLogo = rhs.logoURL != nil
                if lhsHasLogo != rhsHasLogo { return lhsHasLogo }
                return lhsIdx < rhsIdx
            }

            guard let primaryIdx = ranked.first else { continue }
            let chosen = channels[primaryIdx]
            var backups: [IPTVChannelBackup] = []
            backups.reserveCapacity(ranked.count - 1)
            var memberSources: Set<UUID> = [chosen.sourceID]
            var fallbackGuide = chosen.guideID
            var fallbackLogo = chosen.logoURL

            for memberIdx in ranked.dropFirst() {
                let member = channels[memberIdx]
                memberSources.formUnion(member.memberSourceIDs)
                if fallbackGuide == nil { fallbackGuide = member.guideID }
                if fallbackLogo == nil { fallbackLogo = member.logoURL }
                backups.append(IPTVChannelBackup(
                    id: member.id,
                    sourceID: member.sourceID,
                    sourceName: member.sourceName,
                    rawChannelID: member.rawChannelID,
                    name: member.name,
                    streamURL: member.streamURL,
                    guideID: member.guideID,
                    logoURL: member.logoURL,
                    catchupInfo: member.catchupInfo
                ))
            }

            let merged = IPTVBaseChannel(
                id: chosen.id,
                sourceID: chosen.sourceID,
                sourceName: chosen.sourceName,
                rawChannelID: chosen.rawChannelID,
                name: chosen.name,
                logoURL: fallbackLogo,
                group: chosen.group,
                category: chosen.category,
                guideID: fallbackGuide,
                brandColorIndex: chosen.brandColorIndex,
                logoText: chosen.logoText,
                streamURL: chosen.streamURL,
                catchupInfo: chosen.catchupInfo,
                backups: chosen.backups + backups,
                memberSourceIDs: memberSources
            )
            outputItems.append((firstIdx, merged))
        }

        return outputItems.sorted { $0.firstIndex < $1.firstIndex }.map(\.channel)
    }
}

struct IPTVPreparedLineup: Sendable {
    static let allCategoriesID = "Alle"

    let baseChannels: [IPTVBaseChannel]
    let baseChannelsByID: [String: IPTVBaseChannel]
    let baseCategoryGroups: [String]
    let baseCategoryGroupsBySourceID: [UUID: [String]]
    let favoriteKeys: [String: String]
    let orderedFavoriteKeys: [String]
    let hasGuideIDs: Bool

    static let empty = IPTVPreparedLineup(
        baseChannels: [],
        baseChannelsByID: [:],
        baseCategoryGroups: [],
        baseCategoryGroupsBySourceID: [:],
        favoriteKeys: [:],
        orderedFavoriteKeys: [],
        hasGuideIDs: false
    )

    static func guidePrefix(for sourceID: UUID) -> String {
        "\(sourceID.uuidString)|"
    }

    static func scopedGuideID(sourceID: UUID, rawGuideID: String) -> String {
        "\(sourceID.uuidString)|\(rawGuideID)"
    }

    static func syntheticNameGuideID(sourceID: UUID, rawChannelID: String) -> String {
        scopedGuideID(sourceID: sourceID, rawGuideID: "name:\(rawChannelID)")
    }

    func channel(matchingID id: String) -> IPTVBaseChannel? {
        if let direct = baseChannelsByID[id] { return direct }
        return baseChannels.first { $0.backups.contains(where: { $0.id == id }) }
    }

    static func build(
        channels: [IPTVChannel],
        stalkerChannels: [IPTVStalkerChannel],
        addonChannels: [IPTVAddonChannel] = [],
        sourceID: UUID,
        liveBadge: String,
        miscCategory: String
    ) -> IPTVPreparedLineup {
        let placeholderSource = IPTVSource(
            id: sourceID,
            name: "",
            playlistURL: "https://placeholder.invalid"
        )
        return build(
            sources: [
                IPTVPreparedSourceInput(
                    source: placeholderSource,
                    channels: channels,
                    stalkerChannels: stalkerChannels,
                    addonChannels: addonChannels
                )
            ],
            liveBadge: liveBadge,
            miscCategory: miscCategory
        )
    }

    static func build(
        sources inputs: [IPTVPreparedSourceInput],
        liveBadge: String,
        miscCategory: String,
        groupDuplicates: Bool = false,
        channelPreferences: IPTVChannelPreferences = .empty
    ) -> IPTVPreparedLineup {
        let totalCount = inputs.reduce(0) {
            $0 + $1.channels.count + $1.stalkerChannels.count + $1.addonChannels.count
        }
        let isMultiSource = inputs.count > 1
        var rawChannels: [IPTVBaseChannel] = []
        rawChannels.reserveCapacity(totalCount)
        var seenRawIDs = Set<String>()
        seenRawIDs.reserveCapacity(totalCount)
        var groupSet = Set<String>()
        var rawFavoriteKeys: [String: String] = [:]
        rawFavoriteKeys.reserveCapacity(totalCount)
        var hasGuideIDs = false

        for input in inputs {
            let sourceID = input.source.id
            let sourceName = input.source.name

            for ch in input.channels {
                let scopedGuide = ch.guideID.map { Self.scopedGuideID(sourceID: sourceID, rawGuideID: $0) }
                if scopedGuide != nil { hasGuideIDs = true }
                let group = ch.group ?? ""
                if !group.isEmpty, group != Self.allCategoriesID {
                    groupSet.insert(group)
                }
                let displayName = IPTVChannelPreferencesStore.displayName(
                    for: ch.id,
                    defaultName: ch.name,
                    preferences: channelPreferences
                )
                let item = IPTVBaseChannel(
                    id: ch.id,
                    sourceID: sourceID,
                    sourceName: sourceName,
                    rawChannelID: ch.id,
                    name: displayName,
                    logoURL: ch.logoURL,
                    group: group,
                    category: ch.group ?? liveBadge,
                    guideID: scopedGuide,
                    brandColorIndex: IPTVBaseChannel.colorIndex(for: displayName),
                    logoText: String(displayName.prefix(3)).uppercased(),
                    streamURL: ch.streamURL,
                    catchupInfo: ch.catchupInfo
                )
                guard seenRawIDs.insert(item.id).inserted else { continue }
                rawChannels.append(item)
                rawFavoriteKeys[item.id] = IPTVFavoritesStore.key(sourceID: sourceID, channelID: ch.id)
            }

            for stk in input.stalkerChannels {
                let group = stk.categoryName ?? ""
                if !group.isEmpty, group != Self.allCategoriesID {
                    groupSet.insert(group)
                }
                let logoURL: URL?
                if let rawLogo = stk.logo, !rawLogo.isEmpty,
                   let parsed = URL(string: rawLogo),
                   let scheme = parsed.scheme?.lowercased(),
                   scheme == "http" || scheme == "https" {
                    logoURL = parsed
                } else {
                    logoURL = nil
                }
                let baseID = isMultiSource ? "\(sourceID.uuidString):\(stk.id)" : stk.id
                let displayName = IPTVChannelPreferencesStore.displayName(
                    for: baseID,
                    defaultName: stk.name,
                    preferences: channelPreferences
                )
                let item = IPTVBaseChannel(
                    id: baseID,
                    sourceID: sourceID,
                    sourceName: sourceName,
                    rawChannelID: stk.id,
                    name: displayName,
                    logoURL: logoURL,
                    group: group,
                    category: stk.categoryName ?? miscCategory,
                    guideID: nil,
                    brandColorIndex: IPTVBaseChannel.colorIndex(for: displayName),
                    logoText: String(displayName.prefix(3)).uppercased(),
                    streamURL: URL(string: "stalker://channel/\(stk.id)")
                )
                guard seenRawIDs.insert(item.id).inserted else { continue }
                rawChannels.append(item)
                rawFavoriteKeys[item.id] = IPTVFavoritesStore.key(sourceID: sourceID, channelID: stk.id)
            }

            for addon in input.addonChannels {
                let scopedGuide = addon.guideID.map { Self.scopedGuideID(sourceID: sourceID, rawGuideID: $0) }
                if scopedGuide != nil { hasGuideIDs = true }
                let group = addon.group ?? ""
                if !group.isEmpty, group != Self.allCategoriesID {
                    groupSet.insert(group)
                }
                let displayName = IPTVChannelPreferencesStore.displayName(
                    for: addon.id,
                    defaultName: addon.name,
                    preferences: channelPreferences
                )
                let item = IPTVBaseChannel(
                    id: addon.id,
                    sourceID: sourceID,
                    sourceName: sourceName,
                    rawChannelID: addon.id,
                    name: displayName,
                    logoURL: addon.logoURL,
                    group: group,
                    category: addon.group ?? liveBadge,
                    guideID: scopedGuide,
                    brandColorIndex: IPTVBaseChannel.colorIndex(for: displayName),
                    logoText: String(displayName.prefix(3)).uppercased(),
                    streamURL: IPTVAddonProtocol.channelURL(for: addon.id)
                )
                guard seenRawIDs.insert(item.id).inserted else { continue }
                rawChannels.append(item)
                rawFavoriteKeys[item.id] = IPTVFavoritesStore.key(sourceID: sourceID, channelID: addon.id)
            }
        }

        let finalChannels = IPTVChannelGrouping.group(rawChannels, enabled: groupDuplicates)
        var baseChannelsByID: [String: IPTVBaseChannel] = [:]
        baseChannelsByID.reserveCapacity(finalChannels.count)
        var favoriteKeys: [String: String] = [:]
        favoriteKeys.reserveCapacity(finalChannels.count)
        var orderedKeys: [String] = []
        orderedKeys.reserveCapacity(finalChannels.count)

        var groupsBySource: [UUID: Set<String>] = [:]
        for channel in finalChannels {
            baseChannelsByID[channel.id] = channel
            let key = rawFavoriteKeys[channel.id] ?? IPTVFavoritesStore.key(sourceID: channel.sourceID, channelID: channel.rawChannelID)
            favoriteKeys[channel.id] = key
            orderedKeys.append(key)
            if !channel.group.isEmpty, channel.group != Self.allCategoriesID {
                groupsBySource[channel.sourceID, default: []].insert(channel.group)
                for memberSourceID in channel.memberSourceIDs {
                    groupsBySource[memberSourceID, default: []].insert(channel.group)
                }
            }
        }

        let sortedGroups = groupSet.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let sortedGroupsBySource = groupsBySource.mapValues {
            $0.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }

        return IPTVPreparedLineup(
            baseChannels: finalChannels,
            baseChannelsByID: baseChannelsByID,
            baseCategoryGroups: sortedGroups,
            baseCategoryGroupsBySourceID: sortedGroupsBySource,
            favoriteKeys: favoriteKeys,
            orderedFavoriteKeys: orderedKeys,
            hasGuideIDs: hasGuideIDs
        )
    }
}
