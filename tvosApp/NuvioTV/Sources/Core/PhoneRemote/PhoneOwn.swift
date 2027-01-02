import AetherEngine
import Combine
import SwiftUI

/// A phone or a tablet that plays for itself: its own list of streams, its own video and its own profile, whatever
/// the television does meanwhile. Its page has the video and says where it is; here is what cuts the source for it,
/// finds the streams and keeps how far it got.
///
/// It goes by the settings and the add-ons of its own profile (`under`). What it skips and marks is in `PhoneOwnSkips.swift`,
/// its menus are in `PhoneOwnMenu.swift`.
@MainActor
final class PhoneOwn {
    private(set) var profile: Profile
    let streams = PhoneStreams(), drawn = PhoneSubtitles()
    private(set) var pages = PhoneMenu()
    private let repository = StreamsRepository()
    private var changes: AnyCancellable?
    private var choice: Choice?
    var film: Film?
    private var looking: Task<Void, Never>?, opening: Task<Void, Never>?, painting: Task<Void, Never>?, leaving: Task<Void, Never>?
    var asking: Task<Void, Never>?, reading: [Bool: Task<Void, Never>] = [:]
    private var count = 0
    private let wake = UUID()
    private var waiting: Task<Void, Never>?
    private var listed: [String: NuvioStream] = [:]

    // The menu that is open, and what a press in it does.
    var panel: Panel?
    var acts: [String: () -> Void] = [:]
    // As long as it plays for itself, whatever it plays.
    var speed = PlaybackSpeed.normal, step = PlayerSeekSettings.current, shape = PlayerAspectMode.fit
    /// The viewer's choice of tracks goes on with the next episode.
    var tracksOf = "", tracks: PlayerTrackSelection?

    // The times set by hand.
    var marking: SkipMarking?
    var markingNote: String?
    var markingPictures: MarkingPictures?
    private(set) lazy var byHand = PhoneMarking(.init(
        changed: { [weak self] in if let self { PhoneRemote.shared.tellMarking(of: self) } },
        picture: { [weak self] in if let self { PhoneRemote.shared.tellMarking(of: self, picture: $0) } },
        words: { [weak self] in if let self { PhoneRemote.shared.tell(self, $0) } },
        hasRoom: { [weak self] in self.map { PhoneRemote.shared.hasRoom(for: $0) } ?? false },
        isThere: { [weak self] in self?.hasLeft == false }))

    var skipping: Task<Void, Never>?

    /// Episodes that came by themselves one after another, and whether it is asked if anybody still watches.
    private var unasked = 0
    private var isAsking: Task<Void, Never>?
    private(set) var picture = ""
    private var pictureOf = ""

    /// The list of streams that is open.
    private struct Choice {
        var meta: NuvioMeta
        let episode: NuvioVideo?
        var fromStart = false
        var tab: String?
        var order: StreamSortOption
        var limit = 48
        /// Nil: as Settings have it.
        var cachedOnly: Bool?
        var isOpening = false
        /// Not while the title itself is still looked up.
        var isAsked = false
    }

    enum Subtitle: Equatable { case inner(Int), outer(String) }

    struct Film {
        let number: Int
        let meta: NuvioMeta
        let episode: NuvioVideo?
        let stream: NuvioStream
        let url: URL
        let headers: [String: String]
        let copy: SecondScreenCopy
        /// By the time of the source, as everything here but what goes to the page.
        var place: Double
        var plays = true
        var length = 0.0
        var isSettled = false
        var isDone = false
        var audio: Int?
        /// The subtitle and the second one, and the lines of those that are files.
        var subtitle: Subtitle?, second: Subtitle?
        var lines: [String: (cues: [SubtitleCue], isStyled: Bool)] = [:]
        /// Of the stream and of the add-ons.
        var files: [NuvioSubtitle] = []
        /// By the viewer, not by the settings.
        var isSubtitleChosen = false
        var delay = 0
        var skips: [SkipInterval] = []
        var chapters: [PlaybackChapter] = []
        /// Told online, measured on this very file or heard in it, set by hand, and what the viewer said doesn't fit.
        var told: [SkipInterval] = [], heard: [SkipInterval] = [], marked: [SkipInterval] = [], refused: [SkipInterval] = [], seen: [SkipInterval] = []
        /// Everybody who may know them was asked.
        var isLookedUp = false, isWithoutOpeningByOthers = false
        /// For the database, once it is over: one taken back until then isn't sent at all.
        var refusals: [OpeningContribution.Refusal] = []
        var saved = Date.distantPast
        var live: Live?
        /// What fetches it, where Nuvio itself does.
        var source: PhoneOwnSource?
        /// Where to read what isn't the playback.
        var aside: URL? { source == nil ? url : source?.aside }
    }

    /// A channel has no end: nothing is remembered of it, and it has no times and no other streams.
    struct Live {
        let channel: IPTVBaseChannel
        /// Which of its sources it is.
        let backup: Int
        let programmes: [IPTVProgramme]
    }

    private(set) var heard = Date.now
    /// Nobody is at its page any more, and somebody else may have its place.
    var hasLeft: Bool { Date.now.timeIntervalSince(heard) > 20 }

    init(profile: Profile) {
        self.profile = profile
        pages.own = self
        byHand.watch(own: self)
        changes = repository.$state.debounce(for: .milliseconds(200), scheduler: RunLoop.main).sink { [weak self] _ in if let self { PhoneRemote.shared.tellStreams(of: self) } }
    }

    /// Whose lists the phone sees. The television's own ones where it is the same profile.
    var otherProfile: String? { profile.id == ProfileSettings.televisionProfileID ? nil : profile.id }

    /// With the settings, the add-ons and the accounts of its own profile.
    func under<T>(_ work: () throws -> T) rethrows -> T { try ProfileSettings.under(profile.id, work) }

    func change(to profile: Profile) {
        guard profile.id != self.profile.id else { return }
        stop()
        self.profile = profile
        // Nothing of the lists of the last one stays.
        pages.leave()
        pages = PhoneMenu()
        pages.own = self
    }

    /// Its page says something every two seconds. Once it doesn't, what it played waits for a while.
    func isHeard() {
        heard = .now
        leaving?.cancel()
        leaving = Task {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            pause()
            try? await Task.sleep(for: .seconds(300))
            if !Task.isCancelled { endMarking() }
            try? await Task.sleep(for: .seconds(300))
            if !Task.isCancelled { stop() }
        }
    }

    private func pause() {
        guard film != nil else { return }
        film?.plays = false
        if marking?.step == .trying { markingBack() }
        save()
        PlaybackWakeLock.release(ownerID: wake)
    }

    // MARK: The streams

    func find(_ meta: NuvioMeta, _ episode: NuvioVideo?, fromStart: Bool = false) { under { look(for: meta, episode, fromStart: fromStart) } }

    private func look(for meta: NuvioMeta, _ episode: NuvioVideo?, fromStart: Bool) {
        opening?.cancel()
        looking?.cancel()
        choice = Choice(meta: meta, episode: episode, fromStart: fromStart, order: StreamSortOption.configured(in: ProfileSettings.current))
        let isKnown = meta.streamId.hasPrefix("tt")
        if isKnown {
            choice?.isAsked = true
            load(meta, episode)
        }
        guard !isKnown || meta.isSeries && meta.videos?.isEmpty != false else { return }
        // Its number at IMDb, and what comes after this episode.
        looking = Task {
            let whole = try? await CinemetaCatalogRepository().refreshMetadata(id: meta.id, type: meta.type)
            guard !Task.isCancelled, choice != nil else { return }
            if let whole { choice?.meta = whole }
            guard !isKnown else { return }
            choice?.isAsked = true
            load(whole ?? meta, episode)
            PhoneRemote.shared.tellStreams(of: self)
        }
    }

    private func change(_ change: (inout Choice) -> Void) {
        guard var open = choice else { return }
        change(&open)
        choice = open
        PhoneRemote.shared.tellStreams(of: self)
    }

    private func again() { if let choice { load(choice.meta, choice.episode, anew: true) } }

    private func load(_ meta: NuvioMeta, _ episode: NuvioVideo?, anew: Bool = false) {
        repository.load(
            type: meta.type, videoId: episode.map { meta.canonicalEpisodeStreamId(for: $0) } ?? meta.streamId, season: episode?.season, episode: episode?.episode,
            forceRefresh: anew, ignoresStoredAnswers: anew, titleHint: meta.name, yearHint: meta.year, tmdbIDHint: meta.tmdbId)
    }

    /// The one this profile chose last time for this title.
    private func lastPlayed(in streams: [NuvioStream], target: StreamEpisodeTarget?) -> LastManualSourceStore.Match? {
        guard let choice else { return nil }
        let playable = streams.filter { !$0.isNotPlayable && $0.unavailabilityReason == nil && target?.match(for: $0) != .mismatch }
        let sure = playable.filter { target?.match(for: $0) == .confirmed }
        return LastManualSourceStore.lastPlayedMatch(
            in: StreamPickerListBuilder.uniquePlayableSourceIDs(in: sure.isEmpty ? playable : sure), profileID: profile.id, metaID: choice.meta.id,
            type: LastManualSourceStore.contentType(for: choice.meta), season: choice.episode?.season, episode: choice.episode?.episode)
    }

    func leaveList() {
        guard let open = choice, !open.isOpening else { return }
        choice = nil
    }

    var isListOpen: Bool { choice != nil }

    /// All but playlists and discs.
    private static func canPlay(_ stream: NuvioStream, hasDebrid: Bool) -> Bool {
        guard !stream.isNotPlayable, stream.unavailabilityReason == nil else { return false }
        if stream.isDownload { return file(of: stream) != nil }
        return DownloadLink.way(for: stream, hasDebrid: hasDebrid, hasP2P: TorrentSettings.isEnabled()) != nil
    }

    /// From the Apple TV, or else from the NAS.
    private static func file(of stream: NuvioStream) -> URL? {
        guard let item = DownloadManager.shared.item(of: stream), item.state == .done else { return nil }
        return stream.url.flatMap(URL.init(string:))
    }

    /// What plays, so that nobody deletes the file.
    var address: URL? { film?.url }

    private func playable() -> [AddonStreamGroup] {
        let hasDebrid = DebridResolver(store: ProfileSettings.current).isEnabled
        return repository.state.groups.map { group in
            var group = group
            group.streams = group.streams.filter { Self.canPlay($0, hasDebrid: hasDebrid) }
            return group
        }
    }

    func list() -> PhoneStreamList? {
        guard let choice else { return nil }
        let state = repository.state, groups = choice.isAsked ? playable() : [], all = groups.flatMap(\.streams)
        var list = PhoneStreamList()
        list.title = choice.meta.name
        if let episode = choice.episode { list.episode = AniListMetaBuilder.episodeHeading(episode) }
        let settings = ProfileSettings.current, flag = { settings.object(forKey: $0) as? Bool ?? $1 }
        let left = choice.isAsked ? state.allStreams.filter { !$0.isNotPlayable }.count - all.count : 0
        list.style = .configured(in: settings)
        list.line = [choice.episode?.title ?? "", left > 0 ? "\(left) more play only on the Apple TV" : ""].filter { !$0.isEmpty }.joined(separator: "  •  ")
        list.tabs = [(nil, StreamPickerListBuilder.filterTitle(L10n.string("action_all", fallback: "All"), count: all.count, showsCount: list.style.showFilterCounts))]
            + groups.filter { !$0.streams.isEmpty || $0.isLoading }.map {
                ($0.addonId, StreamPickerListBuilder.filterTitle($0.displayName, count: $0.streams.count, isLoading: $0.isLoading, showsCount: list.style.showFilterCounts))
            }
        list.tab = choice.tab
        list.orders = StreamSortOption.allCases.filter { $0 != .recommended } + [.recommended]
        list.order = choice.order
        // The same links in the same order as on the television, by the settings of this profile.
        let hasDebrid = DebridResolver(store: settings).isEnabled, asksCached = choice.cachedOnly ?? flag(SettingsKey.cachedOnlyStreams, false)
        let target = choice.episode.map { StreamEpisodeTarget(season: $0.season, episode: $0.episode, allowsMismatch: !choice.meta.isAnime) }
        let keepsOrder = flag(SettingsKey.preserveAddonStreamOrder, false), cachedOnly = SmartPlaybackSelector.effectiveCachedOnly(asksCached, contentType: choice.meta.type)
        let shown = UsenetAvailabilityChecker.shared.ordered(StreamPickerListBuilder.displayedStreams(
            streams: all, groups: groups, selectedAddonId: choice.tab, sortOption: choice.order, includeDebrid: true, cachedOnly: cachedOnly, preserveAddonStreams: keepsOrder,
            includeUnknownCacheStatus: true, episodeTarget: target,
            preferAV1Sources: AppleTVCapability.current.shouldPreferAV1Sources(preferenceOverride: flag(SettingsKey.preferAV1Sources, false))
        ), playedFirst: UsenetSettings.playedFirst(store: settings))
        let hidesAll = StreamPickerListBuilder.cachedOnlyFilteredOutAllStreams(
            streams: all, groups: groups, selectedAddonId: choice.tab, includeDebrid: true, cachedOnly: cachedOnly, preserveAddonStreams: keepsOrder,
            includeUnknownCacheStatus: true, displayedCount: shown.count)
        list.cachedOnly = StreamPickerListBuilder.showsCachedOnlyFilter(debridEnabled: hasDebrid, cachedOnlyPreference: asksCached, contentType: choice.meta.type) ? asksCached : nil
        let badges = StreamBadgeSettingsStore.snapshot, last = lastPlayed(in: shown, target: target)
        func card(_ stream: NuvioStream, _ key: String, pick: String? = nil) -> PhoneStreamList.Card {
            .init(
                key: key, stream: stream, text: list.style.resolvedCardText(for: stream, hasOtherContent: true), presentation: TvStreamCardPresentation(stream: stream, badgeSettings: badges),
                lastPlayedAt: stream.id == last?.sourceID ? last?.updatedAt : nil, availability: UsenetAvailabilityChecker.shared.state(for: stream),
                downloadWay: DownloadLink.way(for: stream, hasDebrid: hasDebrid, hasP2P: TorrentSettings.isEnabled()), pick: pick)
        }
        var rows = Array(zip(shown, StreamPickerListBuilder.rowFocusIDs(for: shown)))
        list.total = rows.count
        if choice.order == .recommended {
            // The last played one first, then the best of each size.
            if let index = rows.firstIndex(where: { $0.0.id == last?.sourceID }) { rows.insert(rows.remove(at: index), at: 0) }
            let sure = shown.filter { target?.match(for: $0) != .mismatch && target?.match(for: $0) != .unknown }
            let ranked = sure.isEmpty ? shown.filter { target?.match(for: $0) != .mismatch } : sure, sizes = StreamPickerListBuilder.recommendedByResolution(from: ranked)
            if let best = ranked.first(where: { StreamPickerListBuilder.resolution(for: $0) > 0 }) {
                list.picks = [card(best, "recommended::overall", pick: state.isAnyLoading
                    ? L10n.string("stream_best_overall_so_far", fallback: "Best overall so far") : L10n.string("stream_best_overall", fallback: "Best overall"))]
                    + sizes.filter { $0.stream.id != best.id && $0.stream.id != last?.sourceID }.map { size in
                        card(size.stream, "recommended::\(size.resolution)", pick: L10n.format("stream_best_resolution", fallback: "Best %@", size.resolution == 2160 ? "4K" : "\(size.resolution)p"))
                    }
                list.picksNote = (choice.tab == nil
                    ? L10n.string("stream_recommendation_all_addons", fallback: "Among available results from all add-ons")
                    : L10n.string("stream_recommendation_selected_addon", fallback: "Among results from the selected add-on"))
                    + "\n" + L10n.string("stream_recommended_criteria", fallback: "Based on reported resolution, HDR, release, audio, codec, availability and size")
            }
        }
        list.cards = rows.prefix(choice.limit).map { card($0.0, $0.1) }
        list.download = { stream, toNAS in DownloadManager.shared.start(stream, meta: choice.meta, episode: choice.episode, toNAS: toNAS) }
        if choice.isOpening {
            list.state = (L10n.string("details_preparing_stream", fallback: "Preparing stream"), nil, true, false)
        } else if shown.isEmpty {
            list.state = !choice.isAsked || state.isAnyLoading || !state.hasResolvedTargets
                ? (L10n.string("details_finding_streams", fallback: "Finding streams"), nil, true, false)
                : ("Nothing to play here", left > 0 ? "What was found plays only on the Apple TV: a playlist, or P2P while it is off in Settings." : nil, false, hidesAll)
        } else if state.isAnyLoading {
            list.more = L10n.string("details_checking_more_addons", fallback: "Checking more add-ons…")
        }
        list.select = { [weak self] tab in self?.change { $0.tab = tab } }
        list.sort = { [weak self] order in self?.change { $0.order = order } }
        list.toggleCached = { [weak self] in self?.change { $0.cachedOnly = !asksCached } }
        list.refresh = { [weak self] in self?.again() }
        list.grow = { [weak self] in self?.choice?.limit = $0 }
        list.play = { [weak self] stream, _ in self?.start(stream) }
        return list
    }

    // MARK: The video

    private func start(_ stream: NuvioStream, at place: Double? = nil) {
        guard var wanted = choice else { return }
        asksNoMore()
        opening?.cancel()
        wanted.isOpening = true
        choice = wanted
        PhoneRemote.shared.tellStreams(of: self)
        opening = Task {
            do {
                var url: URL?, source: PhoneOwnSource?
                if stream.isDownload { url = Self.file(of: stream) } else if let direct = DownloadLink.url(for: stream) { url = direct } else if let spec = DownloadLink.usenet(stream) {
                    await dropSource()
                    source = try await .usenet(spec)
                } else if let torrent = DownloadItem.Torrent(stream) {
                    if DebridResolver(store: ProfileSettings.current).isEnabled {
                        do { url = try await DownloadLink.address(of: torrent, episode: wanted.episode).url } catch { if !TorrentSettings.isEnabled() { throw error } }
                    }
                    if url == nil, !Task.isCancelled {
                        await dropSource()
                        source = try await .torrent(torrent)
                    }
                }
                url = url ?? source?.url
                guard !Task.isCancelled else {
                    source?.stop()
                    return
                }
                guard let url else { throw DownloadLink.Problem.playlist }
                let meta = choice?.meta ?? wanted.meta, episode = wanted.episode
                let from = place ?? (wanted.fromStart ? 0 : ContinueWatchingStore.resumePosition(for: meta, season: episode?.season, episode: episode?.episode, ofProfile: profile.id) ?? 0)
                open(meta, episode, stream, url, source == nil ? stream.httpHeaders ?? [:] : [:], at: from, audio: nil, source: source)
                choice = nil
            } catch {
                guard !Task.isCancelled else { return }
                if film?.source?.isOver == true {
                    close()
                    film = nil
                    waiting?.cancel()
                    PlaybackWakeLock.release(ownerID: wake)
                }
                choice?.isOpening = false
                PhoneRemote.shared.tell(self, (error as? DownloadLink.Problem)?.text ?? (error as? UsenetError)?.localizedDescription ?? (error as? TorrentEngineError)?.localizedDescription ?? "This stream can’t be opened.")
                PhoneRemote.shared.tellStreams(of: self)
            }
            PhoneRemote.shared.tell(self)
        }
    }

    func open(_ meta: NuvioMeta, _ episode: NuvioVideo?, _ stream: NuvioStream, _ url: URL, _ headers: [String: String], at place: Double, audio: Int?, live: Live? = nil, source: PhoneOwnSource? = nil) {
        close(keeping: source)
        count += 1
        let languages = audio == nil ? wantedLanguages(of: meta, episode) : []
        film = Film(
            number: count, meta: meta, episode: episode, stream: stream, url: url, headers: headers,
            copy: live == nil ? AetherEngine.openForSecondScreen(url: url, headers: headers, startSeconds: place, audioTrack: audio, audioLanguages: languages)
                : AetherEngine.openLiveForSecondScreen(url: url, headers: headers, audioTrack: audio, audioLanguages: languages),
            place: place, audio: audio, live: live, source: source)
        film?.files = stream.subtitles + (source?.subtitles ?? [])
        source?.onProblem = { [weak self] in
            guard let self, film?.source === source else { return }
            PhoneRemote.shared.tell(self)
        }
        PlaybackWakeLock.acquire(ownerID: wake, activatesAudioSession: false)
        paint()
        if audio == nil, live == nil { askForSubtitles() }
        // The page is told at once when the source is open.
        waiting?.cancel()
        waiting = Task {
            for _ in 0..<300 {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let film else { return }
                if film.copy.hasFailed, let live = film.live, live.backup < live.channel.backups.count { return tune(live.channel, backup: live.backup + 1) }
                if film.copy.hasFailed || film.copy.secondScreen != nil && film.copy.contents != nil { return PhoneRemote.shared.tell(self) }
            }
        }
    }

    /// What played is over: another video comes, or none.
    private func close(keeping source: PhoneOwnSource? = nil) {
        save()
        shareRefusals()
        dropMarking()
        film?.copy.stop()
        if film?.source !== source { film?.source?.stop() }
        for task in reading.values { task.cancel() }
        reading = [:]
        asking?.cancel()
        asking = nil
        drawn.forget()
    }

    /// The next one needs the connections of this one, so what plays from it is over. It shows until the next one is there.
    private func dropSource() async {
        guard let source = film?.source else { return }
        save()
        film?.copy.stop()
        await source.stopped()
    }

    func stop() {
        opening?.cancel()
        looking?.cancel()
        skipping?.cancel()
        asksNoMore()
        leaveStills()
        close()
        film = nil
        unasked = 0
        choice = nil
        panel = nil
        pages.leaveLive()
        waiting?.cancel()
        PlaybackWakeLock.release(ownerID: wake)
    }

    /// What is known only once the source is open.
    private func settle() {
        guard let open = film, !open.isSettled, let contents = open.copy.contents else { return }
        film?.isSettled = true
        if film?.audio == nil { film?.audio = contents.audioTrack }
        guard open.live == nil else { return }
        film?.length = contents.durationSeconds
        open.source?.lasts(contents.durationSeconds)
        // Left off in a longer file: this one would only show its last picture.
        if contents.durationSeconds > 0, open.place >= contents.durationSeconds - 5 { film?.place = 0 }
        chooseSubtitle()
        lookUpSkips(of: open, contents)
    }

    // MARK: The pictures over the timeline

    private var stills: FrameExtractor?, stillsOf = 0
    private var peekAt: Double?
    private var peeking: Task<Void, Never>?, putAway: Task<Void, Never>?

    /// The picture at the place a finger passes: the nearest keyframe while it moves, the exact one once it rests.
    func peek(at seconds: Double, say: @escaping ([String: Any]) -> Void) {
        peekAt = max(0, seconds)
        guard peeking == nil, let open = film, open.length > 0, let address = open.aside, ProfileSettings.current.object(forKey: SettingsKey.seekPreviewEnabled) as? Bool ?? true else { return }
        putAway?.cancel()
        if stills == nil || stillsOf != open.number {
            leaveStills()
            (stills, stillsOf) = (FrameExtractor(url: address, httpHeaders: open.headers), open.number)
        }
        guard let stills else { return }
        peeking = Task {
            defer {
                peeking = nil
                // An open decoder of a 4K film holds over 100 MB.
                putAway = Task {
                    try? await Task.sleep(for: .seconds(6))
                    if !Task.isCancelled { leaveStills() }
                }
            }
            func show(_ image: CGImage?, _ at: Double) async {
                guard let image, let made = await PhonePicture.jpeg(image) else { return }
                say(["at": Int(at), "src": made])
            }
            while let at = peekAt, film?.number == open.number, !Task.isCancelled {
                peekAt = nil
                let place = min(at, open.length - 1) + open.copy.sourceShiftSeconds
                await show(await stills.thumbnail(at: place, maxWidth: 360), at)
                if peekAt == nil { try? await Task.sleep(for: .milliseconds(160)) }
                guard peekAt == nil else { continue }
                await show(await stills.preview(at: place, maxWidth: 480), at)
            }
        }
    }

    private func leaveStills() {
        guard let stills else { return }
        self.stills = nil
        Task { await stills.shutdown() }
    }

    /// The page says where its video is.
    func isAt(_ seconds: Double, plays: Bool, hasEnded: Bool, of number: Int) {
        guard let open = film, open.number == number else { return }
        let was = open.plays
        film?.place = max(0, seconds) + open.copy.sourceShiftSeconds
        film?.plays = plays
        open.copy.screenIsAt(seconds, rate: plays ? Double(speed.rawValue) : 0)
        if plays != was { plays ? PlaybackWakeLock.acquire(ownerID: wake, activatesAudioSession: false) : PlaybackWakeLock.release(ownerID: wake) }
        if hasEnded { return end() }
        if plays != was || open.saved.timeIntervalSinceNow < -10 { save() }
    }

    private func save() {
        guard let open = film, open.length > 0, open.place > 1 else { return }
        film?.saved = .now
        if open.place / open.length >= WatchProgressLedger.completionFraction { return complete() }
        guard !open.isDone else { return }
        LastManualSourceStore.remember(
            sourceID: open.stream.id, profileID: profile.id, metaID: open.meta.id, type: LastManualSourceStore.contentType(for: open.meta),
            season: open.episode?.season, episode: open.episode?.episode)
        ContinueWatchingStore.save(meta: open.meta, streamUrl: open.stream.directURL ?? "", position: open.place, duration: open.length, episode: open.episode, ofProfile: profile.id)
    }

    private func complete() {
        guard let open = film, !open.isDone else { return }
        film?.isDone = true
        ContinueWatchingStore.complete(meta: open.meta, duration: open.length, episode: open.episode, next: next, ofProfile: profile.id)
        if let other = otherProfile {
            WatchedStore.set(true, open.meta, [open.episode], ofProfile: other)
        } else {
            _ = WatchedStore.recordPlaybackCompletion(open.meta, season: open.episode?.season, episode: open.episode?.episode, completionID: UUID().uuidString)
        }
    }

    private var playsNext: Bool { ProfileSettings.current.object(forKey: SettingsKey.autoPlayNext) as? Bool ?? true }

    func end() {
        guard film?.live == nil else { return stop() }
        complete()
        // The next episode would take the pictures away.
        if marking != nil {
            marking?.isVideoWaiting = true
            return PhoneRemote.shared.tell(self, L10n.string("phone_marking_pauses", fallback: "Paused: a time is being marked on the phone"))
        }
        guard let next, playsNext else { return stop() }
        let hasAired = EpisodeReleasePolicy.hasAired(next.released, in: guide) || EpisodeReleasePolicy.isAiringToday(next.released)
        if StillWatchingPolicy.shouldPrompt(
            enabled: ProfileSettings.current.bool(forKey: SettingsKey.stillWatchingPromptEnabled), autoPlayNextEnabled: true, nextEpisodeHasAired: hasAired, consecutiveAutoPlayCount: unasked) {
            return askWhetherWatched()
        }
        unasked += 1
        play(next)
    }

    /// Nobody touched it for some episodes. Without an answer it stops.
    private func askWhetherWatched() {
        film?.plays = false
        PlaybackWakeLock.release(ownerID: wake)
        isAsking = Task {
            try? await Task.sleep(for: .seconds(StillWatchingPolicy.countdownSeconds))
            guard !Task.isCancelled else { return }
            stop()
            PhoneRemote.shared.tell(self)
        }
    }

    private func asksNoMore() {
        isAsking?.cancel()
        isAsking = nil
    }

    /// Whether anybody still watches.
    func stay(_ answer: String) {
        guard isAsking != nil else { return }
        asksNoMore()
        answer == "go" ? playNext() : stop()
    }

    var guide: [NuvioVideo] { film.map { TvDetailsPlayTargetBuilder.orderedEpisodes($0.meta.videos ?? []) } ?? [] }
    var next: NuvioVideo? { PlayerViewModel.nextEpisode(after: film?.episode, in: guide, meta: film?.meta) }

    func playNext() {
        unasked = 0
        if let next { play(next) }
    }

    func play(season: Int, episode: Int) {
        unasked = 0
        if let wanted = guide.first(where: { $0.season == season && $0.episode == episode }) { play(wanted) }
    }

    /// Another episode from where this one came from, else the best there is.
    private func play(_ episode: NuvioVideo) {
        guard let open = film else { return }
        save()
        find(open.meta, episode)
        choice?.isOpening = true
        let height = StreamQualityTags.parse(stream: open.stream).resolution
        opening = Task {
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                let all = playable().flatMap(\.streams)
                if !open.copy.hasFailed, let same = all.first(where: { $0.addonName == open.stream.addonName && StreamQualityTags.parse(stream: $0).resolution == height }) { return start(same) }
                if repository.state.hasResolvedTargets, !repository.state.isAnyLoading { break }
            }
            if let best = StreamPickerListBuilder.sorted(playable().flatMap(\.streams), by: .quality).first { return start(best) }
            choice = nil
            PhoneRemote.shared.tell(self, "Nothing was found for the next episode.")
        }
    }

    /// As Play does on the television where Settings let it choose the link.
    func playBest() {
        guard choice != nil else { return }
        choice?.isOpening = true
        opening?.cancel()
        opening = Task {
            let from = ContinuousClock.now, rule = StreamSelectionTimeout.rule(in: ProfileSettings.current)
            while ContinuousClock.now - from < .seconds(rule == .unlimited ? 60 : 30) {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                guard choice?.isAsked == true, repository.state.hasResolvedTargets else { continue }
                // An add-on that doesn't answer holds it up only for so long.
                let waited = (ContinuousClock.now - from) / .seconds(1)
                if !repository.state.isAnyLoading || (rule.allowsEarlyPick(elapsed: waited) ?? (waited > 8)) && automatic() != nil { break }
            }
            let best = automatic()
            if let best { return start(best) }
            choice?.isOpening = false
            PhoneRemote.shared.tellStreams(of: self)
        }
    }

    /// The link that Nuvio would take by itself for this profile, by the same settings.
    private func automatic() -> NuvioStream? {
        guard let choice else { return nil }
        let settings = ProfileSettings.current, flag = { settings.object(forKey: $0) as? Bool ?? $1 }
        let keepsOrder = flag(SettingsKey.preserveAddonStreamOrder, false), all = playable()
        let filter = StreamAutoPlaySources.Filter(settings: settings), pattern = StreamAutoPlayRegex.Matcher(settings: settings)
        let streams = filter.candidates(from: all.flatMap(\.streams), groups: all), groups = filter.candidateGroups(from: all)
        return StreamPickerListBuilder.automaticStreams(
            streams: pattern.map { $0.candidates(from: streams) } ?? streams, groups: pattern.map { $0.candidateGroups(from: groups) } ?? groups,
            sortOption: StreamSortOption.configured(in: settings), includeDebrid: true,
            cachedOnly: SmartPlaybackSelector.effectiveCachedOnly(flag(SettingsKey.cachedOnlyStreams, false), contentType: choice.meta.type),
            preserveAddonStreams: keepsOrder, includeUnknownCacheStatus: true,
            episodeTarget: choice.episode.map { StreamEpisodeTarget(season: $0.season, episode: $0.episode, allowsMismatch: !choice.meta.isAnime) },
            preferredTags: flag(SettingsKey.streamAutoPlayReuseBingeGroup, true) ? LastStreamQualityStore.load(metaId: choice.meta.id, profileId: profile.id) : nil,
            subtitleLanguages: flag(SettingsKey.smartSubtitleMatching, true) && !keepsOrder && !flag(SettingsKey.smartStreamUseTopResult, false)
                ? SubtitleLanguagePreferences.orderedFromDefaults(defaults: settings) : [],
            preferAV1Sources: flag(SettingsKey.preferAV1Sources, false)
        ).first
    }

    /// One of the finished downloads.
    func play(download mark: String) {
        let manager = DownloadManager.shared
        guard let item = manager.items.first(where: { PhonePlayer.mark($0.id) == mark }), let stream = item.asStream(nas: manager.nas, isHere: DownloadFiles.exists(item.file)) else {
            manager.checkFiles()
            return PhoneRemote.shared.tell(self, "This file isn’t here any more.")
        }
        choice = Choice(meta: item.meta, episode: item.episode, order: .quality)
        start(stream)
    }

    func play(source mark: String) {
        guard let open = film, let stream = listed[mark] else { return }
        choice = Choice(meta: open.meta, episode: open.episode, order: .quality)
        start(stream, at: open.place)
    }

    // MARK: A channel of Live TV

    func play(channel mark: String) {
        guard let channel = pages.live?.channel(mark) else { return }
        choice = nil
        tune(channel)
    }

    func zap(by step: Int) {
        guard let live = film?.live, let next = pages.live?.channel(beside: live.channel, by: step) else { return }
        tune(next)
    }

    private func tune(_ channel: IPTVBaseChannel, backup: Int = 0) {
        asksNoMore()
        opening?.cancel()
        opening = Task {
            var address: PhoneLive.Address?
            do { address = try await pages.live?.address(of: channel, backup: backup) } catch {}
            guard !Task.isCancelled else { return }
            guard let address else {
                if backup < channel.backups.count { return tune(channel, backup: backup + 1) }
                return PhoneRemote.shared.tell(self, "This channel can’t be opened.")
            }
            let meta = NuvioMeta(
                id: "iptv:" + channel.id, name: channel.name, description: nil, posterUrl: channel.logoURL?.absoluteString, backgroundUrl: nil, logoUrl: nil, imdbId: nil, tmdbId: nil,
                type: "channel", year: nil, genres: nil, rating: nil, releaseInfo: nil, runtime: nil, cast: nil, director: nil, writer: nil, certification: nil, country: nil, released: nil)
            open(meta, nil, NuvioStream(url: nil, name: channel.name, description: nil, addonName: channel.sourceName), address.url, address.headers, at: 0, audio: nil,
                 live: Live(channel: channel, backup: backup, programmes: pages.live?.programmes(of: channel) ?? []))
            pages.live?.watched(channel)
            PhoneRemote.shared.tell(self)
        }
    }

    private func now(_ live: Live, of open: Film) -> [String: Any] {
        var now: [String: Any] = [
            "title": String(open.meta.name.prefix(90)), "big": String(open.meta.name.prefix(90)), "line": String(live.channel.group.prefix(90)), "plays": open.plays, "own": open.number,
            "live": true, "zap": true, "btns": buttons, "fit": shape.rawValue,
        ]
        // The page looks by itself which of them is on.
        let programmes = live.programmes.filter { $0.end > .now }.prefix(4)
        if !programmes.isEmpty { now["guide"] = programmes.map { [Int($0.start.timeIntervalSince1970), Int($0.end.timeIntervalSince1970), String($0.title.prefix(90))] as [Any] } }
        if ProfileSettings.current.object(forKey: SettingsKey.playerShowCurrentTime) as? Bool ?? true { now["clock"] = true }
        return now
    }

    // MARK: To the page

    var now: [String: Any] {
        settle()
        guard let open = film else { return choice.map { ["pick": String($0.meta.name.prefix(90)), "srcs": true] } ?? [:] }
        if let live = open.live { return now(live, of: open) }
        let settings = ProfileSettings.current
        func isOn(_ key: String, _ fallback: Bool = true) -> Bool { settings.object(forKey: key) as? Bool ?? fallback }
        var now: [String: Any] = [
            "title": String(open.meta.name.prefix(90)), "plays": open.plays, "own": open.number, "eps": open.episode != nil, "srcs": true, "subs": true,
            "step": step, "big": String(open.meta.name.prefix(90)), "btns": buttons, "fit": shape.rawValue,
        ]
        if speed != .normal { now["rate"] = Double(speed.rawValue) }
        if let episode = open.episode {
            now["line"] = "S\(episode.season) E\(episode.episode)"
            now["name"] = String(episode.title.prefix(90))
            now["s"] = episode.season
            now["e"] = episode.episode
            now["over"] = "S\(episode.season) E\(episode.episode) • " + String(episode.title.prefix(90))
        } else { now["line"] = open.meta.year.map(String.init) ?? "" }
        if open.length > 0 {
            now["len"] = Int(open.length)
            if isOn(SettingsKey.seekPreviewEnabled) { now["peeks"] = true }
        }
        if let choice { now["beside"] = String(choice.meta.name.prefix(90)) }
        if isOn(SettingsKey.playerShowFinishTime) { now["ends"] = L10n.string("player_ends_at", fallback: "Ends at %@") }
        if isOn(SettingsKey.playerShowCurrentTime) { now["clock"] = true }
        if isOn(SettingsKey.streamBadgesInPlayer, false), let name = open.stream.filename {
            if badges.of != name { badges = (name, PhoneStreams.shared.badges(ofFile: name)) }
            now["g"] = badges.lines
        }
        // The page looks by itself which of them its video is in.
        let segments = skipsOfPage
        if !segments.isEmpty { now["skips"] = segments }
        if let offer = byHand.offer(of: self) { now["mark"] = offer }
        if let next {
            now["next"] = ["s": next.season, "e": next.episode, "t": PhonePlayer.hidesTitles ? "" : String(next.title.prefix(80))] as [String: Any]
            if isAsking != nil {
                now["still"] = [
                    "t": L10n.string("player_still_watching_title", fallback: "Are you still watching?"), "n": next.title.isEmpty || PhonePlayer.hidesTitles ? "S\(next.season) E\(next.episode)" : String(next.title.prefix(80)),
                    "go": L10n.string("player_still_watching_continue", fallback: "Continue Watching"), "no": L10n.string("player_still_watching_stop", fallback: "Stop"),
                ]
            } else if isNextNear { now["card"] = PhonePlayer.card(of: next, isStarting: choice?.isOpening == true, canStop: false) }
        }
        return now
    }

    private var badges: (of: String, lines: [[String: Any]]) = ("", [])

    /// As on the television: with the ending, or so long before the end as Settings, Up Next has it.
    private var isNextNear: Bool {
        guard let open = film, marking == nil, open.length >= 60, open.place / open.length >= 0.5 else { return false }
        if let ending = open.skips.first(where: \.isEnding) { return open.place >= ending.startTime - 0.35 }
        return open.length - open.place <= NextEpisodeThreshold.leadSeconds(duration: open.length, in: ProfileSettings.current)
    }

    var position: Int { film.map { Int(max(0, $0.place - $0.copy.sourceShiftSeconds)) } ?? 0 }
    var marks: [[String: Any]] { film.map { PhonePlayer.marks($0.skips, duration: $0.length, settings: ProfileSettings.current) } ?? [] }

    /// Where the page gets the video from, where in it to begin, and the subtitles over it.
    /// - Parameter anew: for a page that was loaded again, which goes on where it was.
    func video(anew: Bool) -> PhonePlayer.Film {
        settle()
        if anew, let film { starts = (film.number, film.place - film.copy.sourceShiftSeconds) }
        guard let open = film else { return .init() }
        guard !open.copy.hasFailed, open.source?.problem == nil else { return .init(at: ["no": open.source?.problem ?? (open.live == nil ? L10n.string("phone_no_video", fallback: "This video can’t be shown here.") : "This channel can’t be played right now."), "own": open.number, "live": open.live != nil]) }
        guard let place = open.copy.secondScreen else { return .init() }
        return .init(
            at: ["p": Int(place.port), "u": place.path, "s": 0, "own": open.number, "at": open.live == nil ? (max(0, start(of: open)) * 10).rounded() / 10 : 0, "live": open.live != nil],
            lines: open.live == nil ? lines(of: open) : nil, pictures: drawn.pictures)
    }

    private var starts: (number: Int, at: Double) = (0, 0)
    /// Told once: the place moves on, the address stays.
    private func start(of open: Film) -> Double {
        if starts.number != open.number { starts = (open.number, open.place - open.copy.sourceShiftSeconds) }
        return starts.at
    }

    private func paint() {
        guard let open = film, let address = [open.episode?.thumbnail, open.meta.backgroundUrl, open.meta.posterUrl].compactMap({ $0 }).first(where: { !$0.isEmpty }),
              address != pictureOf, let url = URL(string: address) else { return }
        pictureOf = address
        picture = ""
        painting?.cancel()
        painting = Task {
            guard let made = await PhonePlayer.small(url), !Task.isCancelled else { return }
            picture = "data:image/jpeg;base64," + made.base64EncodedString()
        }
    }

    func episodes(season: Int?) -> [String: Any] {
        guard let open = film, open.episode != nil else { return ["list": []] }
        return PhonePlayer.season(season, of: open.meta, guide: guide, playing: open.episode, profile: otherProfile)
    }

    func sources() -> [String: Any] {
        guard let open = film, open.live == nil else { return ["list": []] }
        // The list may have been opened for another title meanwhile.
        if choice == nil { load(open.meta, open.episode) }
        let shown = StreamPickerListBuilder.sorted(playable().flatMap(\.streams), by: .quality).prefix(120)
        listed = Dictionary(shown.map { (PhonePlayer.mark($0.id), $0) }) { first, _ in first }
        return ["more": repository.state.isAnyLoading, "list": shown.map { stream in
            var line = PhonePlayer.line(for: stream)
            line["id"] = PhonePlayer.mark(stream.id)
            if stream.id == open.stream.id { line["on"] = true }
            return line
        }]
    }
}

extension StreamListStyle {
    /// As Settings of a profile have the list of links.
    static func configured(in settings: UserDefaults) -> StreamListStyle {
        func text(_ key: String, _ usual: String) -> String { settings.string(forKey: key) ?? usual }
        func number(_ key: String, _ usual: Int) -> Int { settings.object(forKey: key) as? Int ?? usual }
        func isOn(_ key: String, _ usual: Bool = false) -> Bool { settings.object(forKey: key) as? Bool ?? usual }
        return StreamListStyle(
            textScale: number(SettingsKey.streamListTextScale, 100), cardSize: text(SettingsKey.streamListCardSize, CardSize.standard.rawValue),
            width: text(SettingsKey.streamListWidth, Width.standard.rawValue), nameLines: number(SettingsKey.streamListNameLines, 2),
            descriptionLines: number(SettingsKey.streamListDescriptionLines, 6), episodeHeader: isOn(SettingsKey.streamListEpisodeHeader, true),
            expandFocused: isOn(SettingsKey.streamListExpandFocused), hideFileSize: isOn(SettingsKey.streamListHideFileSize),
            hideAddonName: isOn(SettingsKey.streamListHideAddonName), hideTitle: isOn(SettingsKey.streamListHideTitle),
            hideDescription: isOn(SettingsKey.streamListHideDescription), symbolIcons: isOn(SettingsKey.streamListSymbolIcons),
            showFilterCounts: isOn(SettingsKey.streamListFilterCounts, true), titleSize: text(SettingsKey.streamListTitleSize, TitleSize.standard.rawValue),
            titleWeight: text(SettingsKey.streamListTitleWeight, TitleWeight.standard.rawValue), detailSize: text(SettingsKey.streamListDetailSize, Step.standard.rawValue),
            badgeSize: text(SettingsKey.streamListBadgeSize, Step.standard.rawValue), logoSize: text(SettingsKey.streamListLogoSize, Step.standard.rawValue),
            spacing: text(SettingsKey.streamListSpacing, Spacing.standard.rawValue), height: text(SettingsKey.streamListHeight, Height.standard.rawValue),
            badgeSpacing: text(SettingsKey.streamListBadgeSpacing, Spacing.standard.rawValue))
    }
}
