import CryptoKit
import ImageIO
import SwiftUI

/// The video on screen for the phone's page: what plays and how far it is, its picture, the episodes and
/// the sources, and what the phone changes about it. The address of a stream never goes to the phone, only
/// a mark that stands for it.
@MainActor
final class PhonePlayer {
    weak var player: PlayerViewModel?
    /// The list of sources on screen, before anything plays.
    var choice: Choice?
    /// The picture as the page shows it, "" when there is none.
    private(set) var picture = ""
    private var pictureURL: URL?
    private var pictureTask: Task<Void, Never>?
    private var marked: [String: NuvioStream] = [:]
    private var texts: [String: SubtitlePanelOption] = [:]
    /// More Like This of the title that plays, asked for once the phone shows its details.
    private var related: (id: String, titles: [RelatedTitle])?
    private var relatedTask: Task<Void, Never>?
    private var listed: (streams: [NuvioStream], current: String?, lines: [[String: Any]]) = ([], nil, [])

    struct Choice {
        let id: UUID
        let title: String
        let streams: [NuvioStream]
        let isLoading: Bool
        let pick: (NuvioStream) -> Void
    }

    private var open: PlayerViewModel? {
        guard let player, !player.didShutdown, player.activeMeta != nil else { return nil }
        return player
    }

    // MARK: To the phone

    var now: [String: Any]? {
        if let choice { return ["pick": String(choice.title.prefix(90)), "srcs": true] }
        guard let player = open, let meta = player.activeMeta else { return nil }
        let episode = player.currentEpisodeVideo
        let labels = player.resolveNowPlayingLabels(for: meta, episode: episode, isTrailer: player.isTrailerPlaybackSession)
        guard let title = labels.title else { return nil }
        var now: [String: Any] = ["title": String(title.prefix(90)), "plays": player.engine.isTransportPlaying]
        if let episode, !player.isStandalonePlaybackSession {
            now["line"] = "S\(episode.season) E\(episode.episode)"
            now["name"] = String(episode.title.prefix(90))
            now["s"] = episode.season
            now["e"] = episode.episode
        } else {
            now["line"] = String((labels.subtitle ?? "").prefix(90))
        }
        if !player.isLiveStream, player.time.duration > 0 { now["len"] = Int(player.time.duration) }
        if player.playbackSpeed != .normal { now["rate"] = Double(player.playbackSpeed.rawValue) }
        now["eps"] = player.canShowEpisodesPanel && !player.isShufflingEpisodes
        now["srcs"] = player.canShowSourcesPanel
        now["subs"] = player.canPickSubtitles
        // As the button on the TV is called.
        if let segment = player.segmentToSkip(at: player.clock.position), !segment.isPostCredits {
            now["jump"] = segment.label(targetsPostCredits: player.activeSkipTargetsPostCredits)
        }
        if let next = player.nextEpisode {
            // Its title waits in the list, which knows what was watched.
            now["next"] = ["s": next.season, "e": next.episode, "t": hidesTitles ? "" : String(next.title.prefix(80))] as [String: Any]
        }
        return now
    }

    /// What is playing, never told to the phone.
    var address: URL? { open?.activeStreamURL.flatMap(URL.init(string:)) }

    /// From the clock: `time` stands still while a panel is open.
    var position: Int? { choice != nil ? nil : open.map { Int($0.clock.position) } }

    /// How far it is loaded, the same as the TV's own timeline shows. 0 where there is no line for it.
    var buffered: Int {
        guard choice == nil, let player = open, !player.isLiveStream else { return 0 }
        return Self.seconds(player.clock.buffered)
    }

    nonisolated static func seconds(_ time: Double) -> Int { time.isFinite ? Int(min(max(time, 0), 1e6)) : 0 }

    private var hidesTitles: Bool { ProfileSettings.current.bool(forKey: SettingsKey.hideUnwatchedEpisodeTitles) }

    /// The opening and the ending for the line the phone seeks on, in the colors they have on the TV.
    var marks: [[String: Any]] {
        guard choice == nil, let player = open, !player.isLiveStream else { return [] }
        return Self.marks(player.skipSegments, duration: player.time.duration, settings: ProfileSettings.current)
    }

    nonisolated static func marks(_ segments: [SkipInterval], duration: Double, settings: UserDefaults) -> [[String: Any]] {
        segments.compactMap { segment in
            guard let place = PlaybackChapters.timelineSegments([segment], duration: duration).first else { return nil }
            let name = switch segment.type.lowercased() {
            case "op", "mixed-op": "OP"
            case "ed", "mixed-ed": "ED"
            default: segment.isIntro ? "Intro" : "Credits"
            }
            return ["a": Int(place.start * duration), "z": Int(place.end * duration), "t": name, "c": PlaybackChapters.colorHex(for: place.kind, in: settings)]
        }
    }

    /// What the title opens into on the phone. The text is the one the TV shows over a paused video.
    /// - Parameter similar: whether this phone shows More Like This too; nobody is asked for it otherwise.
    func details(similar: Bool) -> [String: Any] {
        guard choice == nil, let player = open, let meta = player.activeMeta else { return [:] }
        var details: [String: Any] = [:]
        if let about = player.pauseOverlayDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !about.isEmpty { details["about"] = String(about.prefix(1200)) }
        let isEpisode = player.currentEpisodeVideo != nil && !player.isStandalonePlaybackSession
        let facts = [meta.year.map(String.init), isEpisode ? nil : NuvioRuntimeDisplay.formatted(meta.runtime), meta.certification, meta.genres?.prefix(2).joined(separator: ", ")]
        details["facts"] = facts.compactMap { $0 }.filter { !$0.isEmpty }.map { String($0.prefix(40)) }
        let playing = player.availableSources.first(where: player.isCurrentSource)
            ?? NuvioStream(url: nil, name: player.activeFilename, description: nil, addonName: player.activeAddonName, videoSize: player.activeVideoSize)
        details.merge(Self.source(of: playing)) { $1 }
        if let track = (player.audioTracks + player.externalAudioTracks).first(where: \.isSelected) {
            details["audio"] = Self.language(of: track)
        }
        if player.canPickSubtitles, let shown = subtitlePanelOptions(for: player).first(where: \.isSelected) { details["sub"] = Self.plain(shown.language) }
        if similar, !player.isLiveStream {
            findRelated(to: meta)
            if let related, related.id == meta.id, !related.titles.isEmpty { details["like"] = related.titles.map(Self.line) }
        }
        return details
    }

    private func findRelated(to meta: NuvioMeta) {
        guard related?.id != meta.id else { return }
        related = (meta.id, [])
        relatedTask?.cancel()
        relatedTask = Task {
            let titles = await DetailsViewModel.moreLikeThis(for: meta)
            if !Task.isCancelled, related?.id == meta.id { related?.titles = Array(titles.prefix(16)) }
        }
    }

    nonisolated static func line(for title: RelatedTitle) -> [String: Any] {
        var line: [String: Any] = ["id": mark("\(title.type):\(title.id)"), "name": String(title.name.prefix(80))]
        if let year = title.year, !year.isEmpty { line["year"] = String(year.prefix(20)) }
        if let rating = title.rating, rating > 0 { line["rate"] = (rating * 10).rounded() / 10 }
        if let about = title.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !about.isEmpty { line["about"] = String(about.prefix(500)) }
        return line
    }

    private func title(_ mark: String) -> RelatedTitle? {
        related?.titles.first { Self.mark("\($0.type):\($0.id)") == mark }
    }

    /// The pictures one after another, each a message of its own: all at once would hold up the presses.
    func posters(_ marks: [String], each: @escaping @MainActor (String, String) -> Void) {
        let wanted = marks.prefix(16).compactMap { mark in title(mark)?.asMeta.posterUrl.flatMap(URL.init(string:)).map { (mark, $0) } }
        Task {
            for (mark, url) in wanted {
                if let made = await Self.small(url, side: 270) { each(mark, "data:image/jpeg;base64," + made.base64EncodedString()) }
            }
        }
    }

    func open(title mark: String) {
        guard let title = title(mark) else { return }
        CinemetaCatalogRepository.cacheCatalogMetadata(title.asMeta)
        open(id: title.id, type: title.type)
    }

    func open(id: String, type: String) {
        var link = URLComponents()
        link.scheme = "nuvio"
        link.host = "title"
        link.queryItems = [URLQueryItem(name: "type", value: type), URLQueryItem(name: "id", value: id)]
        VoiceInbox.shared.link = link.url
    }

    /// Some players know only the code, "eng".
    nonisolated static func language(of track: AudioTrack) -> String {
        let said = track.languageName.isEmpty ? track.language : track.languageName
        guard !said.isEmpty, said.lowercased() != "und" else { return plain(track.name) }
        return plain(said.count > 3 && !said.contains("-") ? said : Locale(identifier: "en").localizedString(forIdentifier: said) ?? said)
    }

    /// Quality, size and add-on. Neither the address nor the name of the file goes along.
    nonisolated static func source(of stream: NuvioStream) -> [String: Any] {
        let line = line(for: stream), tags = (line["tags"] as? [String] ?? []).filter { $0 != "Other" }
        let size = stream.videoSize.flatMap { $0 > 0 ? ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) : nil }
        return ["tags": tags, "src": plain([stream.addonName, size].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))]
    }

    /// An add-on may put an address into a name.
    nonisolated static func plain(_ name: String) -> String { name.contains("://") ? "" : String(name.prefix(60)) }

    /// One season, the playing one unless the phone names another. What is hidden as a spoiler on the TV is hidden here too.
    func episodes(season wanted: Int?) -> [String: Any] {
        guard let player = open, let meta = player.activeMeta, player.canShowEpisodesPanel, !player.isShufflingEpisodes else { return ["list": []] }
        let guide = player.spoilerEpisodeGuide, playing = player.currentEpisodeVideo
        var seasons: [Int] = []
        for episode in guide where !seasons.contains(episode.season) { seasons.append(episode.season) }
        guard let season = [wanted, playing?.season, seasons.first].compactMap({ $0 }).first(where: seasons.contains) else { return ["list": []] }
        let snapshot = WatchedStore.currentSnapshot()
        let proven = EpisodeSpoilerPolicy.watchedEpisodeKeys(for: meta, in: guide, snapshot: snapshot)
        let watched = proven.union(snapshot.catalogWatchedEpisodeKeys(meta: meta))
        let revealed = ProfileSettings.current.bool(forKey: SettingsKey.revealNextEpisodeSpoilers) ? EpisodeSpoilerPolicy.revealableNextEpisodeKey(in: guide, watchedEpisodeKeys: proven) : nil
        let today = Date().formatted(.iso8601.year().month().day())
        let lines = Self.around(guide.filter { $0.season == season }, where: { $0.id == playing?.id }).map { episode in
            let key = EpisodeSpoilerPolicy.episodeKey(for: episode), seen = watched.contains(key), on = episode.id == playing?.id
            let title = EpisodeSpoilerPolicy.revealedTitle(of: episode, hidesUnwatchedTitles: hidesTitles, isProtected: !seen && !on && key != revealed)
            var line: [String: Any] = ["e": episode.episode, "t": String((title ?? "").prefix(80))]
            if seen { line["seen"] = true }
            if let day = episode.released?.prefix(10), day.count == 10, day > today { line["day"] = String(day) }
            return line
        }
        return ["s": season, "seasons": seasons, "list": lines]
    }

    /// Asks the add-ons only when the phone opens the list, as the TV's own panel does.
    func sources(opened: Bool) -> [String: Any] {
        if let choice {
            keep(choice.streams, current: nil)
            return ["list": listed.lines, "more": choice.isLoading]
        }
        guard let player = open, player.canShowSourcesPanel else { return ["list": []] }
        if opened { player.loadSourcesIfNeeded() }
        let streams = player.availableSources, current = streams.first(where: player.isCurrentSource)?.id
        keep(streams, current: current)
        return ["list": listed.lines, "more": player.isLoadingSources]
    }

    private func keep(_ streams: [NuvioStream], current: String?) {
        guard streams != listed.streams || current != listed.current else { return }
        marked = [:]
        listed = (streams, current, Self.around(streams.filter { !$0.isNotPlayable }, most: 150, where: { $0.id == current }).map { stream in
            let id = stream.id, mark = Self.mark(id)
            marked[mark] = stream
            var line = Self.line(for: stream)
            line["id"] = mark
            if id == current { line["on"] = true }
            return line
        })
    }

    /// As in the TV's own menu: by language, the preferred ones first.
    func subtitles() -> [String: Any] {
        guard let player = open, player.canPickSubtitles else { return ["list": []] }
        let ordered = Self.ordered(subtitlePanelOptions(for: player))
        // Some films have hundreds of them.
        let shown = ordered.enumerated().filter { $0.offset < 160 || $0.element.isSelected }.map(\.element)
        texts = Dictionary(shown.map { (Self.mark($0.id), $0) }) { first, _ in first }
        return ["list": shown.map(Self.line)]
    }

    static func ordered(
        _ options: [SubtitlePanelOption],
        preferredLanguages: [String] = SubtitleLanguagePreferences.orderedFromDefaults(),
        matchRank: (String, String) -> Int? = { SubtitleLanguagePreferences.matchRank($0, target: $1) }
    ) -> [SubtitlePanelOption] {
        let groups = PlayerControls.groupedSubtitleLanguages(from: options, preferredLanguages: preferredLanguages, matchRank: matchRank)
        return options.filter { $0.kind == .generatedEnglish } + groups.flatMap { around($0.options, most: 40, where: \.isSelected) }
    }

    nonisolated static func line(for option: SubtitlePanelOption) -> [String: Any] {
        let isBuiltIn = option.badge == "Built in" || option.kind == .generatedEnglish
        let labels = isBuiltIn ? SubtitleMenuFormatter.builtInMenuLabels(option: option) : SubtitleMenuFormatter.groupedExternalMenuLabels(option: option)
        // An add-on may put an address into the name.
        let name = labels.title.contains("://") ? option.badge : labels.title
        var line: [String: Any] = ["id": mark(option.id), "name": String(name.prefix(60)), "lang": String(option.language.prefix(40))]
        let info = [isBuiltIn ? option.badge : nil, labels.subtitle].compactMap { $0 }.filter { !$0.isEmpty && !$0.contains("://") }.joined(separator: " · ")
        if !info.isEmpty { line["info"] = String(info.prefix(60)) }
        if option.isSelected { line["on"] = true }
        return line
    }

    nonisolated static func mark(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// The first tag is the resolution, the page filters by it.
    nonisolated static func line(for stream: NuvioStream) -> [String: Any] {
        let tags = StreamQualityTags.parse(stream: stream)
        func text(_ value: String?) -> [String] {
            (value ?? "").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.contains("://") }
        }
        // An add-on may put an address into any of them.
        let addOn = text(stream.addonName).first
        let name = text(stream.name).joined(separator: " "), about = text(stream.description).first
        let size = stream.videoSize.flatMap { $0 > 0 ? ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) : nil }
        let shown = [tags.resolution >= 2160 ? "4K" : tags.resolution > 0 ? "\(tags.resolution)p" : "Other", tags.isDolbyVision ? "Dolby Vision" : nil, tags.isHDR ? "HDR" : nil, tags.isAtmos ? "Atmos" : nil]
        let title = name.isEmpty ? addOn ?? about ?? "Source" : name
        return [
            "name": String(title.prefix(80)), "tags": shown.compactMap { $0 },
            "info": String([addOn == title ? nil : addOn, size, about == title ? nil : about].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ").prefix(140)),
        ]
    }

    /// At most so many, with the playing one among them: some seasons have over a thousand episodes.
    nonisolated static func around<T>(_ all: [T], most: Int = 400, where playing: (T) -> Bool) -> ArraySlice<T> {
        guard all.count > most else { return all[...] }
        let first = min(max((all.firstIndex(where: playing) ?? 0) - most / 4, 0), all.count - most)
        return all[first..<first + most]
    }

    /// The Apple TV loads the picture and hands it over, so the phone asks nobody but the Apple TV.
    func keepPicture(changed: @escaping @MainActor () -> Void) {
        let url = open.flatMap { player -> URL? in
            guard let meta = player.activeMeta else { return nil }
            let still = player.isTrailerPlaybackSession ? nil : player.currentEpisodeVideo?.thumbnail
            return [still, meta.backgroundUrl, meta.posterUrl].lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.compactMap(URL.init(string:)).first
        }
        guard url != pictureURL else { return }
        pictureURL = url
        pictureTask?.cancel()
        picture = ""
        guard let url else { return }
        pictureTask = Task {
            let made = await Self.small(url)
            guard !Task.isCancelled, pictureURL == url, let made else { return }
            picture = "data:image/jpeg;base64," + made.base64EncodedString()
            changed()
        }
    }

    nonisolated private static func small(_ url: URL, side: Int = 640) async -> Data? {
        guard let (data, _) = try? await URLSession.shared.data(from: url), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as [CFString: Any] as CFDictionary) else { return nil }
        // A message for the phone holds at most 64 KB.
        return [0.6, 0.4, 0.2].lazy.compactMap { UIImage(cgImage: image).jpegData(compressionQuality: $0) }.first { $0.count < 42_000 }
    }

    // MARK: From the phone

    func skip(_ seconds: Double) { ask(.skip(seconds: min(abs(seconds), 600), forward: seconds > 0)) }
    func seek(_ seconds: Double) { ask(.seek(seconds: min(max(0, seconds), 360_000))) }
    func next() { ask(.nextEpisode) }
    func jump() { ask(.skipIntro) }

    /// The way of the spoken commands: one that comes while the video is still opening waits for it.
    private func ask(_ action: VoicePlayerAction) {
        guard open != nil else { return }
        NotificationCenter.default.post(name: VoiceInbox.playerNotification, object: VoiceInbox.PlayerRequest(action, leave: {}))
    }

    func play(season: Int, episode: Int) {
        guard let player = open, player.canShowEpisodesPanel, let wanted = player.spoilerEpisodeGuide.first(where: { $0.season == season && $0.episode == episode }) else { return }
        player.selectEpisode(wanted)
    }

    func play(source mark: String) {
        guard let stream = marked[mark] else { return }
        if let choice {
            // One of an episode before isn't in this list.
            if choice.streams.contains(where: { $0.id == stream.id }) { choice.pick(stream) }
        } else if let player = open, player.canShowSourcesPanel {
            player.selectSource(stream)
        }
    }

    /// Without a mark, none.
    func show(subtitle mark: String) {
        guard let player = open else { return }
        if mark.isEmpty {
            guard let off = player.subtitles.first(where: { $0.id == "off" }) else { return }
            player.selectSubtitle(off)
            player.showPlayerToast("Subtitles off")
        } else if let option = texts[mark] {
            player.selectSubtitle(option)
            player.showPlayerToast("Subtitles: \(SubtitleMenuFormatter.optionDisplayTitle(for: option))")
        }
    }
}

/// The list of sources on the TV tells the phone what it shows, so that one can be picked there too.
struct PhoneSources: ViewModifier {
    let title: String
    let streams: [NuvioStream]
    let isLoading: Bool
    let pick: (NuvioStream) -> Void
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear(perform: show)
            .onChange(of: streams) { show() }
            .onChange(of: isLoading) { show() }
            .onDisappear { if PhoneRemote.shared.video.choice?.id == id { PhoneRemote.shared.video.choice = nil } }
    }

    private func show() {
        PhoneRemote.shared.video.choice = .init(id: id, title: title, streams: streams, isLoading: isLoading, pick: pick)
    }
}

/// How each phone wants its remote to look. Kept here and not in the browser: a page saved on the Home Screen
/// doesn't see what the same page kept while it was open in Safari.
enum PhoneLooks {
    private static let key = "nuvio.tv.phoneRemote.looks", most = 12

    static func look(of phone: String, in store: UserDefaults = .standard) -> [String: Any]? {
        guard let kept = all(store).last(where: { $0["phone"] == phone })?["look"] else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(kept.utf8)) as? [String: Any]
    }

    static func keep(_ look: [String: Any], of phone: String, in store: UserDefaults = .standard) {
        guard (6...16).contains(phone.count), phone.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber) }),
              JSONSerialization.isValidJSONObject(look), let data = try? JSONSerialization.data(withJSONObject: look, options: .sortedKeys), data.count < 600 else { return }
        let others = all(store).filter { $0["phone"] != phone }
        store.set(Array((others + [["phone": phone, "look": String(decoding: data, as: UTF8.self)]]).suffix(most)), forKey: key)
    }

    private static func all(_ store: UserDefaults) -> [[String: String]] { store.array(forKey: key) as? [[String: String]] ?? [] }
}
