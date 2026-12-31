import SwiftUI
import UIKit

/// The TV's list of streams as it is on screen: the add-ons above it, its order and filter, the cards and what
/// holding one of them offers. The list on the TV fills it in and does the work; the phone draws the same.
struct PhoneStreamList {
    struct Card {
        /// Of the row on the TV.
        let key: String
        let stream: NuvioStream
        let text: StreamListStyle.ResolvedCardText
        let presentation: TvStreamCardPresentation
        var lastPlayedAt: Date?
        var availability: UsenetAvailabilityChecker.State?
        var downloadWay: DownloadLink.Way?
        /// Best overall, Best 4K.
        var pick: String?
        var speed: String?
    }

    /// A question on the TV, which the phone can answer too.
    struct Question {
        let title: String
        let text: String
        let yes: String
        var no: String?
        let answer: (Bool) -> Void
    }

    // Beside the list.
    var title = ""
    var episode = ""
    var line = ""
    /// Above the list, when it takes the whole width: the episode, its title and what is known of it.
    var head: [String] = []
    var ratings: [(name: String, value: String)] = []
    var flags: [String] = []

    // Above it.
    var tabs: [(id: String?, title: String)] = []
    var tab: String?
    var isRefreshing = false
    var orders: [StreamSortOption] = []
    var order = StreamSortOption.quality
    /// Nil where the TV doesn't offer it.
    var cachedOnly: Bool?
    var isChanged = false

    var style = StreamListStyle()
    var cards: [Card] = []
    var total = 0
    var picks: [Card] = []
    var picksNote = ""
    /// Instead of the cards, or below them.
    var state: (title: String, text: String?, isWorking: Bool, offersAll: Bool)?
    var more = ""
    var question: Question?

    var select: (String?) -> Void = { _ in }
    var sort: (StreamSortOption) -> Void = { _ in }
    var toggleCached: () -> Void = {}
    var refresh: (() -> Void)?
    /// More rows, with their badges.
    var grow: (Int) -> Void = { _ in }
    var play: (NuvioStream, ExternalPlayer?) -> Void = { _, _ in }
    var download: (NuvioStream, _ toNAS: Bool) -> Void = { _, _ in }
}

/// A title's page as the app shows it, or keeps it behind the player for the phone.
struct PhoneStreamsPage {
    let id: String
    let type: String
    var episode: NuvioVideo?
    var isBehindVideo = true
}

@MainActor
final class PhoneStreams {
    static let shared = PhoneStreams()

    private enum Picture { case asset(String, isMark: Bool), symbol(String), badge(URL), logo(URL), player(ExternalPlayer) }
    private var pictures: [String: Picture] = [:]
    private var streams: [String: NuvioStream] = [:]
    /// How many cards the page wants; it asks for more at the end of the list.
    private var wanted = 24
    private static let part = 12

    // MARK: To the phone

    func tell(_ list: PhoneStreamList, wanted: Int?, say: (String, Any) -> Void) {
        if let wanted { self.wanted = min(max(wanted, 24), 600) }
        if list.cards.count < min(self.wanted, list.total) { list.grow(self.wanted) }
        streams = [:]
        var told: [String: Any] = [
            "t": String(list.title.prefix(120)), "e": String(list.episode.prefix(60)), "l": String(list.line.prefix(160)),
            "rates": list.ratings.map { ["n": $0.name, "v": $0.value] }, "flags": list.flags,
            "tabs": list.tabs.map { ["i": $0.id.map(PhonePlayer.mark) ?? "", "n": String($0.title.prefix(60)), "on": $0.id == list.tab] as [String: Any] },
            "sorts": list.orders.map { ["i": $0.rawValue, "n": Self.name(of: $0), "on": $0 == list.order] as [String: Any] },
            "sortBy": L10n.string("details_sort_streams_by", fallback: "Sort streams by"),
            "dot": list.isChanged, "turns": list.isRefreshing, "more": list.more, "note": list.picksNote,
            "n": list.cards.count, "all": list.total, "places": list.cards.first.map { $0.presentation.badgePlacement == .bottom ? "b" : "t" } ?? "t",
            "names": list.style.nameLines ?? 0, "lines": list.style.descriptionLines ?? 0, "look": Self.look(of: list.style),
        ]
        if !list.head.isEmpty { told["head"] = list.head.map { String($0.prefix(160)) } }
        if list.refresh != nil { told["again"] = L10n.string("details_refresh_sources", fallback: "Refresh sources") }
        if let cached = list.cachedOnly {
            told["cache"] = cached ? L10n.string("details_all_cache", fallback: "All cache") : L10n.string("details_cached_only", fallback: "Cached only")
        }
        if let state = list.state {
            told["state"] = ["t": state.title, "s": state.text ?? "", "busy": state.isWorking, "all": state.offersAll ? L10n.string("details_all_cache", fallback: "All cache") : ""] as [String: Any]
        }
        if let question = list.question { told["ask"] = ["t": question.title, "s": question.text, "yes": question.yes, "no": question.no ?? ""] }
        if list.style.symbolIcons {
            told["signs"] = StreamSymbolText.symbols.mapValues { mark("sign:" + $0, .symbol($0)) }
        }
        told["picks"] = list.picks.map { line(for: $0, in: list) }
        told["ways"] = ways
        say("strm", told)
        let cards = list.cards.map { line(for: $0, in: list) }
        for first in stride(from: 0, to: cards.count, by: Self.part) {
            say("strs:\(first)", Array(cards[first..<min(first + Self.part, cards.count)]))
        }
    }

    /// The words of the menu that a held card has on the TV.
    private var ways: [String: Any] {
        let nas = DownloadManager.shared.nas?.title
        return [
            "with": L10n.string("details_play_with", fallback: "Play with"),
            "players": ExternalPlayer.allCases.map { ["i": $0.rawValue, "p": mark("player:" + $0.rawValue, .player($0)), "o": $0.isInstalled] as [String: Any] },
            "get": L10n.string("downloads_download", fallback: "Download"),
            "nas": nas.map { L10n.format("downloads_download_to", fallback: "Download to %@", $0) } ?? "",
            "asleep": nas.map { L10n.format("downloads_goes_on_nas", fallback: "Goes on in sleep, saved to the Apple TV or %@", $0) } ?? L10n.string("downloads_goes_on", fallback: "Goes on in sleep, saved to the Apple TV"),
            "inApp": L10n.string("downloads_in_app_only", fallback: "Downloads in parts while the Apple TV sleeps"),
            "play": L10n.string("action_play", fallback: "Play"),
        ]
    }

    /// Settings › Playback › Stream List, in points of the television's screen.
    private static func look(of style: StreamListStyle) -> [String: Any] {
        func weight(_ weight: Font.Weight) -> Int { weight == .regular ? 400 : weight == .medium ? 500 : weight == .semibold ? 600 : 700 }
        let sizes = style.metrics, layout = style.layout(width: 1920, height: 1080)
        return [
            "a": style.primaryTitleFontSize, "aw": weight(style.primaryTitleFontWeight), "b": style.secondaryTitleFontSize, "bw": weight(style.secondaryTitleFontWeight),
            "d": style.detailFont(26), "dl": style.detailLineSpacing, "f": style.detailFont(22), "n": style.font(22), "g": style.badgeScale, "gg": style.badgeGapFactor,
            "ph": sizes.horizontalPadding, "pv": sizes.verticalPadding, "min": sizes.minHeight, "gap": sizes.cardSpacing, "line": sizes.lineSpacing, "pad": sizes.panelPadding, "logo": sizes.logoSize,
            "side": layout.showsSummary ? layout.summaryWidth : 0, "wide": layout.panelWidth, "top": layout.showsHeader,
        ]
    }

    private static func name(of order: StreamSortOption) -> String {
        order == .recommended ? L10n.string("stream_sort_recommended", fallback: "Nuvio Recommended") : L10n.optionLabel(order.rawValue)
    }

    private func line(for card: PhoneStreamList.Card, in list: PhoneStreamList) -> [String: Any] {
        let stream = card.stream, id = PhonePlayer.mark(card.key)
        streams[id] = stream
        var line: [String: Any] = ["i": id]
        // An add-on may put an address into any of them.
        func put(_ key: String, _ value: String?, _ most: Int) {
            let text = (value ?? "").components(separatedBy: .newlines).filter { !$0.contains("://") }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { line[key] = String(text.prefix(most)) }
        }
        if let pick = card.pick {
            line["pick"] = pick
            put("a", stream.name?.replacingOccurrences(of: "\n", with: " · "), 160)
            put("d", stream.description?.replacingOccurrences(of: "\n", with: " · "), 260)
            line["foot"] = [card.speed, StreamBadgeSizing.fileSizeLabel(for: stream), stream.addonName].compactMap { $0 }.filter { !$0.isEmpty && !$0.contains("://") }
            return line
        }
        put("a", card.text.primaryName, 200)
        put("b", card.text.secondaryName, 200)
        put("d", card.text.descriptionText, 700)
        let badges = badges(of: card.presentation)
        if !badges.isEmpty { line["g"] = badges }
        if !list.style.hideFileSize, let size = card.presentation.fileSizeLabel { line["z"] = size }
        if card.presentation.showAddonLogo {
            line["logo"] = logo(of: stream)
            if !list.style.hideAddonName { put("ad", stream.addonName, 60) }
        }
        if let date = card.lastPlayedAt { line["last"] = L10n.string("details_last_played", fallback: "Last played") + " " + NuvioLastPlayedDisplay.formatted(from: date) }
        if stream.debridCacheStatusUnavailable == true { line["warn"] = L10n.string("debrid_cache_status_unavailable", fallback: "Cache status unavailable") }
        if let state = card.availability {
            let told = TvStreamAvailabilityLine.told(state)
            line["use"] = ["c": told.kind, "t": told.text]
        }
        if stream.isDownload {
            line["got"] = DownloadManager.shared.item(of: stream).map { item -> [[String]] in
                var ways: [[String]] = []
                if let nas = DownloadManager.shared.nas, item.state == .done, !item.isOnNAS { ways.append(["send", L10n.format("nas_send", fallback: "Save to %@", nas.title)]) }
                ways.append(["delete", item.file == nil ? L10n.string("downloads_forget", fallback: "Remove from List") : L10n.string("downloads_delete", fallback: "Delete Download")])
                return ways
            } ?? []
        } else if let way = card.downloadWay {
            line["get"] = way == .inApp ? "inApp" : "asleep"
        } else if let obstacle = DownloadLink.obstacle(for: stream) {
            line["not"] = obstacle
        }
        return line
    }

    /// A picture where the TV has one, else the words.
    private func badges(of card: TvStreamCardPresentation) -> [[String: Any]] { badges(card.nuvioBadges, card.importedBadges) }

    /// Those the player shows under the title.
    func badges(ofFile name: String) -> [[String: Any]] {
        let shown = PlayerStreamBadgeStrip.badges(filename: name, source: ProfileSettings.current.string(forKey: SettingsKey.streamPlayerBadgeSource) ?? "")
        return badges(shown.nuvio, shown.imported)
    }

    private func badges(_ own: [NuvioStreamBadge], _ imported: [StreamBadgeFilter]) -> [[String: Any]] {
        own.map { badge in
            var line: [String: Any] = ["n": badge.accessibilityName, "t": badge.label ?? ""]
            if let asset = badge.logoAsset {
                line["p"] = mark("badge:" + asset, .asset(asset, isMark: true))
                line["h"] = Double(badge.logoHeightShare)
            }
            return line
        } + imported.map { badge in
            var line: [String: Any] = ["n": String(badge.name.prefix(40)), "c": badge.textColor, "bg": badge.tagColor, "bc": badge.borderColor]
            let address = badge.imageURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = URL(string: address), !address.isEmpty { line["p"] = mark("badge:" + address, .badge(url)) }
            return line
        }
    }

    private func logo(of stream: NuvioStream) -> String {
        if let own = IntegrationLogo(streamLogoReference: stream.addonLogoURL) {
            return own.assetName.map { mark("logo:" + $0, .asset($0, isMark: false)) } ?? mark("logo:" + own.symbolName, .symbol(own.symbolName))
        }
        guard let address = stream.addonLogoURL, let url = URL(string: address) else { return mark("logo:play.tv.fill", .symbol("play.tv.fill")) }
        return mark("logo:" + address, .logo(url))
    }

    /// The name the page knows a picture by. It never gets the address.
    private func mark(_ id: String, _ picture: Picture) -> String {
        let mark = "st:" + PhonePlayer.mark(id)
        pictures[mark] = picture
        return mark
    }

    func symbol(_ name: String) -> String { mark("sign:" + name, .symbol(name)) }
    func logo(_ url: URL) -> String { mark("logo:" + url.absoluteString, .logo(url)) }
    func asset(_ name: String, isGlyph: Bool) -> String { mark("asset:" + name, .asset(name, isMark: isGlyph)) }

    /// One after another: most of them are in the app or already loaded for the list on the TV.
    func pictures(_ marks: [String], each: @escaping @MainActor ([String: Any]) -> Void) {
        let wanted = marks.prefix(24).compactMap { mark in pictures[mark].map { (mark, $0) } }
        guard !wanted.isEmpty else { return }
        Task {
            for (mark, picture) in wanted {
                if let data = await Self.data(of: picture) { each(["id": mark, "src": "data:image/png;base64," + data.base64EncodedString()]) }
            }
        }
    }

    private static func data(of picture: Picture) async -> Data? {
        switch picture {
        case .asset(let name, let isMark): UIImage(named: name).flatMap { drawn($0, height: 96, isWhite: isMark) }
        case .symbol(let name): UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 60, weight: .semibold)).flatMap { drawn($0, height: 96, isWhite: true) }
        case .player(let player): player.menuIcon.flatMap { drawn($0, height: 96, isWhite: false) }
        case .badge(let url): await StreamBadgeImageStore.shared.image(for: url).flatMap { drawn($0, height: 90, isWhite: false) }
        case .logo(let url): await PhonePlayer.image(url, side: 180).flatMap { drawn($0, height: 120, isWhite: false) }
        }
    }

    private static func drawn(_ image: UIImage, height: CGFloat, isWhite: Bool) -> Data? {
        guard image.size.height > 0, image.size.width > 0 else { return nil }
        let size = CGSize(width: min((height * image.size.width / image.size.height).rounded(), 900), height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let made = UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
            (isWhite ? image.withTintColor(.white, renderingMode: .alwaysOriginal) : image).draw(in: CGRect(origin: .zero, size: size))
        }
        // A message for the phone holds at most 64 KB.
        return made.count < 44_000 ? made : height > 50 ? drawn(image, height: height / 2, isWhite: isWhite) : nil
    }

    // MARK: From the phone

    /// - Returns: why it couldn't be done.
    func act(_ way: String, on id: String, item: String, list: PhoneStreamList) -> String? {
        switch way {
        case "tab":
            if let tab = list.tabs.first(where: { ($0.id.map(PhonePlayer.mark) ?? "") == id }) { list.select(tab.id) }
        case "sort":
            if let order = list.orders.first(where: { $0.rawValue == id }) { list.sort(order) }
        case "cache":
            if list.cachedOnly != nil || list.state?.offersAll == true { list.toggleCached() }
        case "again": list.refresh?()
        case "yes", "no": list.question?.answer(way == "yes")
        case "play":
            guard let stream = streams[id] else { return nil }
            if let reason = stream.unavailabilityReason { return reason }
            let player = ExternalPlayer(rawValue: item)
            if let player, !player.isInstalled { return nil }
            list.play(stream, player)
        case "get", "nas":
            guard let stream = streams[id], !stream.isDownload, way == "get" || DownloadManager.shared.nas != nil else { return nil }
            list.download(stream, way == "nas")
        case "send", "delete":
            guard let stream = streams[id], let download = DownloadManager.shared.item(of: stream) else { return nil }
            if way == "send" { DownloadManager.shared.send(download.id) } else { DownloadManager.shared.remove(download.id) }
        default: break
        }
        return nil
    }
}
