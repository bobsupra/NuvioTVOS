import Foundation
import Combine
import UIKit
import AetherEngine

// MARK: - Handoff & Launch Models

struct IPTVMultiviewHandoffSession {
    let channel: IPTVBaseChannel
    let engine: AetherEngine
    let url: URL
    let headers: [String: String]
    let probe: SourceProbe?
    let startedAt: Date
}

@MainActor
final class IPTVMultiviewLaunchContext: Identifiable {
    let id = UUID()
    var adoptedSession: IPTVMultiviewHandoffSession?
    let initialChannel: IPTVBaseChannel?
    let entersFromFullScreen: Bool

    init(
        adoptedSession: IPTVMultiviewHandoffSession? = nil,
        initialChannel: IPTVBaseChannel? = nil,
        entersFromFullScreen: Bool = false
    ) {
        self.adoptedSession = adoptedSession
        self.initialChannel = initialChannel
        self.entersFromFullScreen = entersFromFullScreen
    }
}

// MARK: - Layout & Playback State

enum IPTVMultiviewLayoutMode: Equatable, Sendable {
    case grid
    case focus(mainId: UUID)
}

enum IPTVMultiviewPlaybackState: Equatable, Sendable {
    case loading
    case buffering
    case playing
    case paused
    case failed
}

struct IPTVMultiviewStreamSlot: Identifiable, Sendable {
    let id: UUID
    var channel: IPTVBaseChannel
    var backupIndex: Int = 0
    var playbackState: IPTVMultiviewPlaybackState
    var isMuted: Bool
    var isUnavailable: Bool = false
    var resolvedURL: URL?
    var resolvedHeaders: [String: String] = [:]
    var startedAt: Date?

    var canTakeFullScreen: Bool {
        switch playbackState {
        case .playing, .paused, .buffering:
            return resolvedURL != nil
        case .loading, .failed:
            return false
        }
    }
}

// MARK: - Layout Planner (Rivulet 16:9 Port)

enum IPTVMultiviewLayoutPlanner {
    struct Plan: Equatable, Sendable {
        var tiles: [CGRect] = []
        var placeholders: [CGRect] = []
    }

    /// Computes strictly 16:9 frames matching Rivulet's `LiveMultiviewViewController.plan`.
    /// When `mainIndex` is provided, places that tile at 66% width on the left with remaining
    /// tiles (and an optional placeholder) stacked in a right column aligned to the main tile's top.
    /// Otherwise uses balanced grid layout: 1 = fit, 2 = side-by-side, 3 = 2 top + 1 centered bottom, 4 = 2x2.
    static func plan(
        count: Int,
        mainIndex: Int?,
        placeholder: Bool,
        in rect: CGRect,
        gap: CGFloat
    ) -> Plan {
        var plan = Plan()
        guard count > 0, rect.width > 0, rect.height > 0 else {
            if placeholder, rect.width > 0, rect.height > 0 {
                plan.placeholders = [fit(in: rect)]
            }
            return plan
        }

        if let mainIndex, mainIndex >= 0, mainIndex < count {
            let sideCount = max(1, count - 1 + (placeholder ? 1 : 0))
            var mainW = rect.width * 0.66
            var mainH = mainW * 9 / 16
            if mainH > rect.height {
                mainH = rect.height
                mainW = mainH * 16 / 9
            }

            var sideW = max(1, rect.width - mainW - gap)
            var sideH = sideW * 9 / 16
            let columnGaps = CGFloat(sideCount - 1) * gap
            if CGFloat(sideCount) * sideH + columnGaps > rect.height {
                sideH = max(1, (rect.height - columnGaps) / CGFloat(sideCount))
                sideW = sideH * 16 / 9
            }
            let columnH = CGFloat(sideCount) * sideH + columnGaps
            let totalW = mainW + gap + sideW
            let x = rect.minX + (rect.width - totalW) / 2
            let top = rect.minY + (rect.height - max(mainH, columnH)) / 2

            let main = CGRect(x: x, y: top, width: mainW, height: mainH)
            // Lone channel in edit mode prompts with an empty 0.48x tile centered beside main.
            if count == 1, placeholder {
                let w = mainW * 0.48
                let h = w * 9 / 16
                let left = rect.minX + (rect.width - (mainW + gap + w)) / 2
                plan.tiles = [CGRect(x: left, y: top, width: mainW, height: mainH)]
                plan.placeholders = [CGRect(
                    x: left + mainW + gap,
                    y: top + mainH / 2 - h / 2,
                    width: w,
                    height: h
                )]
                return plan
            }

            var side: [CGRect] = []
            for i in 0..<sideCount {
                side.append(CGRect(
                    x: x + mainW + gap,
                    y: top + CGFloat(i) * (sideH + gap),
                    width: sideW,
                    height: sideH
                ))
            }

            var next = 0
            for index in 0..<count {
                if index == mainIndex {
                    plan.tiles.append(main)
                } else {
                    plan.tiles.append(side[min(next, side.count - 1)])
                    next += 1
                }
            }
            if placeholder, next < side.count {
                plan.placeholders = [side[next]]
            }
            return plan
        }

        switch count {
        case 1:
            plan.tiles = [fit(in: rect)]
        case 2:
            var w = (rect.width - gap) / 2
            var h = w * 9 / 16
            if h > rect.height {
                h = rect.height
                w = h * 16 / 9
            }
            let x = rect.minX + (rect.width - (w * 2 + gap)) / 2
            let y = rect.minY + (rect.height - h) / 2
            plan.tiles = [
                CGRect(x: x, y: y, width: w, height: h),
                CGRect(x: x + w + gap, y: y, width: w, height: h)
            ]
        default:
            var h = (rect.height - gap) / 2
            var w = h * 16 / 9
            if w * 2 + gap > rect.width {
                w = (rect.width - gap) / 2
                h = w * 9 / 16
            }
            let x = rect.minX + (rect.width - (w * 2 + gap)) / 2
            let y = rect.minY + (rect.height - (h * 2 + gap)) / 2
            let cells = [
                CGRect(x: x, y: y, width: w, height: h),
                CGRect(x: x + w + gap, y: y, width: w, height: h),
                CGRect(x: x, y: y + h + gap, width: w, height: h),
                CGRect(x: x + w + gap, y: y + h + gap, width: w, height: h)
            ]
            plan.tiles = Array(cells.prefix(min(count, 4)))
            if count == 3 {
                plan.tiles[2].origin.x = rect.midX - w / 2
            }
        }
        return plan
    }

    private static func fit(in rect: CGRect) -> CGRect {
        var w = rect.width
        var h = w * 9 / 16
        if h > rect.height {
            h = rect.height
            w = h * 16 / 9
        }
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }
}

// MARK: - Add More Shelves Ranker

struct IPTVMultiviewAddMoreShelf: Identifiable, Sendable {
    let id: String
    let title: String
    let channels: [IPTVBaseChannel]
}

enum IPTVMultiviewAddMoreRanker {
    static func shelves(
        playing: [IPTVBaseChannel],
        allChannels: [IPTVBaseChannel],
        favoriteIDs: Set<String>,
        recentIDs: [String]
    ) -> [IPTVMultiviewAddMoreShelf] {
        let activeIDs = Set(playing.map(\.id))
        let playingGroups = Set(playing.map { $0.group.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        let recentRank: [String: Int] = Dictionary(
            uniqueKeysWithValues: recentIDs.enumerated().map { ($1, $0) }
        )

        let candidates = allChannels.enumerated().compactMap { offset, channel -> (offset: Int, channel: IPTVBaseChannel)? in
            guard channel.streamURL != nil, !activeIDs.contains(channel.id) else { return nil }
            return (offset, channel)
        }
        guard !candidates.isEmpty else { return [] }

        let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.channel.id, $0.channel) })

        let addMoreChannels = candidates
            .sorted { lhs, rhs in
                let lg = lhs.channel.group.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let rg = rhs.channel.group.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let lSameGroup = playingGroups.contains(lg)
                let rSameGroup = playingGroups.contains(rg)
                if lSameGroup != rSameGroup { return lSameGroup }

                let lFav = favoriteIDs.contains(lhs.channel.id)
                let rFav = favoriteIDs.contains(rhs.channel.id)
                if lFav != rFav { return lFav }

                let lRec = recentRank[lhs.channel.id]
                let rRec = recentRank[rhs.channel.id]
                switch (lRec, rRec) {
                case let (.some(a), .some(b)):
                    if a != b { return a < b }
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                case (.none, .none):
                    break
                }
                return lhs.offset < rhs.offset
            }
            .prefix(60)
            .map(\.channel)

        var result: [IPTVMultiviewAddMoreShelf] = [
            IPTVMultiviewAddMoreShelf(
                id: "add",
                title: L10n.string("iptv_multiview_add_more", fallback: "Add More"),
                channels: Array(addMoreChannels)
            )
        ]

        let favChannels = candidates.map(\.channel).filter { favoriteIDs.contains($0.id) }
        if !favChannels.isEmpty {
            result.append(IPTVMultiviewAddMoreShelf(
                id: "favorites",
                title: L10n.string("iptv_nav_favorites", fallback: "Favorites"),
                channels: Array(favChannels.prefix(60))
            ))
        }

        let recentChannels = recentIDs.compactMap { byID[$0] }
        if !recentChannels.isEmpty {
            result.append(IPTVMultiviewAddMoreShelf(
                id: "recent",
                title: L10n.string("iptv_nav_recent", fallback: "Recently watched"),
                channels: Array(recentChannels.prefix(60))
            ))
        }

        var groupOrder: [String] = []
        var grouped: [String: [IPTVBaseChannel]] = [:]
        for item in candidates {
            let group = item.channel.group.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !group.isEmpty else { continue }
            if grouped[group] == nil {
                groupOrder.append(group)
            }
            if (grouped[group]?.count ?? 0) < 40 {
                grouped[group, default: []].append(item.channel)
            }
        }

        // Put groups matching currently playing channels first, then preserve order up to 12 shelves.
        let orderedGroups = groupOrder.sorted { lhs, rhs in
            let lPlaying = playingGroups.contains(lhs.lowercased())
            let rPlaying = playingGroups.contains(rhs.lowercased())
            if lPlaying != rPlaying { return lPlaying }
            return false
        }

        for group in orderedGroups.prefix(12) {
            guard let items = grouped[group], !items.isEmpty else { continue }
            result.append(IPTVMultiviewAddMoreShelf(
                id: "group:\(group)",
                title: group,
                channels: items
            ))
        }

        return result
    }
}

// MARK: - Pane Player Wrapper

@MainActor
final class IPTVMultiviewPanePlayer {
    let engine: AetherEngine
    let playerView: AetherPlayerView

    private(set) var lastProbe: SourceProbe?
    private weak var boundSurface: AetherPlayerView?
    private var loadTask: Task<Void, Never>?
    private var stateCancellables = Set<AnyCancellable>()
    private var generation: UInt64 = 0

    init?() {
        guard let engine = try? AetherEngine() else { return nil }
        self.engine = engine
        self.playerView = AetherPlayerView()
        self.playerView.backgroundColor = .clear
        self.playerView.clipsToBounds = true
        self.engine.ownsVideoNowPlayingSession = false
        self.engine.nativeAudioSessionActivationEnabled = true
        self.engine.videoGravity = .resizeAspectFill
        bind(surface: self.playerView)
    }

    init(adopting session: IPTVMultiviewHandoffSession) {
        self.engine = session.engine
        self.lastProbe = session.probe
        self.playerView = AetherPlayerView()
        self.playerView.backgroundColor = .clear
        self.playerView.clipsToBounds = true
        self.engine.ownsVideoNowPlayingSession = false
        self.engine.nativeAudioSessionActivationEnabled = true
        self.engine.videoGravity = .resizeAspectFill
        if self.engine.state != .playing {
            self.engine.play()
        }
    }

    var isPlaying: Bool {
        engine.state == .playing
    }

    func bind(surface: AetherPlayerView) {
        if let boundSurface, boundSurface !== surface {
            engine.unbind(view: boundSurface)
        }
        boundSurface = surface
        engine.videoGravity = .resizeAspectFill
        engine.bind(view: surface)
    }

    func unbind(surface: AetherPlayerView) {
        engine.unbind(view: surface)
        if boundSurface === surface {
            boundSurface = nil
        }
    }

    func setMuted(_ muted: Bool) {
        engine.volume = muted ? 0.0 : 1.0
    }

    func togglePlayPause() {
        if isPlaying {
            engine.pause()
        } else {
            engine.play()
        }
    }

    func attachStateObservers(onStateChange: @escaping @MainActor (IPTVMultiviewPlaybackState) -> Void) {
        stateCancellables.removeAll()
        let gen = generation

        let emit = { [weak self] in
            guard let self, self.generation == gen else { return }
            onStateChange(self.mappedState())
        }

        engine.$playbackPhase
            .receive(on: DispatchQueue.main)
            .sink { _ in emit() }
            .store(in: &stateCancellables)

        engine.$hasFirstFrameReadyForDisplay
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { _ in emit() }
            .store(in: &stateCancellables)

        engine.$errorInfo
            .receive(on: DispatchQueue.main)
            .sink { _ in emit() }
            .store(in: &stateCancellables)
    }

    private func mappedState() -> IPTVMultiviewPlaybackState {
        if engine.errorInfo != nil {
            return .failed
        }
        switch engine.playbackPhase {
        case .playing:
            return engine.hasFirstFrameReadyForDisplay ? .playing : .loading
        case .paused:
            return .paused
        case .rebuffering, .stalled:
            return .buffering
        case .error, .ended:
            return .failed
        case .loading, .seeking, .idle:
            return .loading
        }
    }

    func load(
        url: URL,
        headers: [String: String],
        muted: Bool,
        onStateChange: @escaping @MainActor (IPTVMultiviewPlaybackState) -> Void,
        onLoadError: @escaping @MainActor () -> Void
    ) {
        stop()
        generation &+= 1
        let gen = generation

        bind(surface: boundSurface ?? playerView)
        setMuted(muted)
        attachStateObservers(onStateChange: onStateChange)

        var options = LoadOptions(
            displayCriteriaOwner: .host,
            httpHeaders: headers,
            matchContentEnabled: false,
            isLive: true,
            liveJoinProfile: .fastZap,
            liveStartupGraceSeconds: 0.5,
            liveStartupSingleSegmentMinimumSeconds: 1.5,
            liveEdgeCushionSeconds: 3.0,
            liveJoinStartsImmediately: true,
            nativeRemoteHLS: false,
            preserveASSMarkup: true,
            prepareNativeSubtitles: false,
            nativeAudioTrackMenu: true,
            generatesBackgroundScrubPreviews: false,
            confirmAtmos: false,
            maxConcurrentSourceRequests: 1,
            heldSourceConnection: true,
            retainsSessionCacheAfterStop: false,
            progressiveSegmentDelivery: false,
            autoplay: true,
            nativeVideoFrameRecovery: true
        )
        options.deinterlaceDecomb = AetherPlaybackController.isProgressiveDeinterlacingEnabled()

        loadTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.generation == gen else { return }
            do {
                let probe = try await self.engine.load(url: url, options: options)
                guard !Task.isCancelled, self.generation == gen else { return }
                self.lastProbe = probe
                self.setMuted(muted)
                self.engine.play()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.generation == gen else { return }
                onLoadError()
            }
        }
    }

    func detachForFullscreenHandoff() -> (engine: AetherEngine, probe: SourceProbe?) {
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        stateCancellables.removeAll()
        let probe = lastProbe
        lastProbe = nil
        engine.volume = 1.0
        if let boundSurface {
            engine.unbind(view: boundSurface)
            self.boundSurface = nil
        }
        engine.unbind(view: playerView)
        return (engine, probe)
    }

    func stop() {
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        stateCancellables.removeAll()
        lastProbe = nil
        engine.stop(resetDisplayCriteria: false)
    }
}

// MARK: - Controller

@MainActor
final class IPTVMultiviewController: ObservableObject {
    static let maxStreams = 4

    typealias StreamResolver = @MainActor (_ channel: IPTVBaseChannel, _ backupIndex: Int) async throws -> (URL, [String: String])

    @Published private(set) var streams: [IPTVMultiviewStreamSlot] = [] {
        didSet {
            if streams.count <= 1, layoutMode != .grid {
                layoutMode = .grid
            } else if case .focus(let mainId) = layoutMode, !streams.contains(where: { $0.id == mainId }) {
                layoutMode = .grid
            }
        }
    }
    @Published var focusedSlotIndex: Int = 0 {
        didSet {
            guard focusedSlotIndex != oldValue else { return }
            applyFocusAudioRouting()
        }
    }
    @Published var layoutMode: IPTVMultiviewLayoutMode = .grid

    private var panePlayers: [UUID: IPTVMultiviewPanePlayer] = [:]
    private var resolveTasks: [UUID: Task<Void, Never>] = [:]
    private var recoveryTasks: [UUID: Task<Void, Never>] = [:]
    private var stalledSince: [UUID: Date] = [:]
    private var recoveryAttempts: [UUID: Int] = [:]
    private var recoveringSlots: Set<UUID> = []
    private var stoppedSlots: Set<UUID> = []
    private var healthMonitorTask: Task<Void, Never>?

    private let maxRecoveryAttempts = 5
    private let loadingRecoveryThreshold: TimeInterval = 25
    private let bufferingRecoveryThreshold: TimeInterval = 20
    private let testingMode: Bool

    init(testingMode: Bool = false) {
        self.testingMode = testingMode
    }

    var canAddStream: Bool {
        streams.count < Self.maxStreams
    }

    var activeChannelIDs: Set<String> {
        Set(streams.map { $0.channel.id })
    }

    var isFocusLayout: Bool {
        if case .focus = layoutMode { return true }
        return false
    }

    var focusedStream: IPTVMultiviewStreamSlot? {
        guard focusedSlotIndex >= 0, focusedSlotIndex < streams.count else { return nil }
        return streams[focusedSlotIndex]
    }

    func panePlayer(for slotId: UUID) -> IPTVMultiviewPanePlayer? {
        panePlayers[slotId]
    }

    func isSlotMuted(_ index: Int) -> Bool {
        guard streams.indices.contains(index) else { return true }
        return streams[index].isMuted
    }

    // MARK: - Adoption & Stream Mutations

    func adoptSession(_ session: IPTVMultiviewHandoffSession) {
        guard canAddStream, !activeChannelIDs.contains(session.channel.id) else {
            session.engine.stop(resetDisplayCriteria: false)
            return
        }
        let isMuted = !streams.isEmpty
        let slotId = UUID()
        let slot = IPTVMultiviewStreamSlot(
            id: slotId,
            channel: session.channel,
            backupIndex: 0,
            playbackState: .playing,
            isMuted: isMuted,
            isUnavailable: false,
            resolvedURL: session.url,
            resolvedHeaders: session.headers,
            startedAt: session.startedAt
        )
        let player = IPTVMultiviewPanePlayer(adopting: session)
        player.setMuted(isMuted)
        panePlayers[slotId] = player
        recoveryAttempts[slotId] = 0
        streams.append(slot)
        let insertedIndex = streams.count - 1
        if !isMuted {
            focusedSlotIndex = insertedIndex
        }
        player.attachStateObservers { [weak self] state in
            self?.handlePlayerStateChange(slotId: slotId, newState: state)
        }
        ensureHealthMonitorRunning()
    }

    func addChannel(
        _ channel: IPTVBaseChannel,
        backupIndex: Int = 0,
        resolve: @escaping StreamResolver
    ) async {
        if let existingIdx = streams.firstIndex(where: { $0.channel.id == channel.id }) {
            setFocus(to: existingIdx)
            return
        }
        guard canAddStream else {
            let targetIndex = max(0, min(focusedSlotIndex, streams.count - 1))
            await replaceStream(at: targetIndex, with: channel, backupIndex: backupIndex, resolve: resolve)
            return
        }

        let isMuted = !streams.isEmpty
        let slotId = UUID()
        let slot = IPTVMultiviewStreamSlot(
            id: slotId,
            channel: channel,
            backupIndex: backupIndex,
            playbackState: .loading,
            isMuted: isMuted
        )
        streams.append(slot)
        let insertedIndex = streams.count - 1
        recoveryAttempts[slotId] = 0
        ensureHealthMonitorRunning()

        // Focus the newly added stream so audio routes cleanly to it.
        setFocus(to: insertedIndex)

        await startLoadingSlot(slotId: slotId, channel: channel, backupIndex: backupIndex, resolve: resolve)
    }

    func replaceStream(
        at index: Int,
        with channel: IPTVBaseChannel,
        backupIndex: Int = 0,
        resolve: @escaping StreamResolver
    ) async {
        guard streams.indices.contains(index) else { return }
        let oldSlot = streams[index]
        if activeChannelIDs.contains(channel.id) && channel.id != oldSlot.channel.id {
            return
        }

        cleanupSlotResources(slotId: oldSlot.id, stopEngine: true)

        let newSlotId = UUID()
        let isMuted = (index != focusedSlotIndex)
        let replacement = IPTVMultiviewStreamSlot(
            id: newSlotId,
            channel: channel,
            backupIndex: backupIndex,
            playbackState: .loading,
            isMuted: isMuted
        )
        streams[index] = replacement
        recoveryAttempts[newSlotId] = 0
        if case .focus(let mainId) = layoutMode, mainId == oldSlot.id {
            layoutMode = .focus(mainId: newSlotId)
        }
        ensureHealthMonitorRunning()
        setFocus(to: index)

        await startLoadingSlot(slotId: newSlotId, channel: channel, backupIndex: backupIndex, resolve: resolve)
    }

    func removeStream(at index: Int) {
        guard streams.indices.contains(index) else { return }
        let slot = streams[index]
        cleanupSlotResources(slotId: slot.id, stopEngine: true)
        dropSlot(at: index)
    }

    func detachStream(at index: Int) -> IPTVMultiviewHandoffSession? {
        guard streams.indices.contains(index) else { return nil }
        let slot = streams[index]
        guard slot.canTakeFullScreen, let url = slot.resolvedURL else {
            return nil
        }

        if testingMode {
            cleanupSlotResources(slotId: slot.id, stopEngine: false)
            dropSlot(at: index)
            return nil
        }

        guard let player = panePlayers.removeValue(forKey: slot.id) else {
            return nil
        }
        cleanupSlotResources(slotId: slot.id, stopEngine: false)
        let detached = player.detachForFullscreenHandoff()
        dropSlot(at: index)
        return IPTVMultiviewHandoffSession(
            channel: slot.channel,
            engine: detached.engine,
            url: url,
            headers: slot.resolvedHeaders,
            probe: detached.probe,
            startedAt: slot.startedAt ?? Date()
        )
    }

    func stopAll() {
        healthMonitorTask?.cancel()
        healthMonitorTask = nil
        let currentSlots = streams
        for slot in currentSlots {
            cleanupSlotResources(slotId: slot.id, stopEngine: true)
        }
        streams.removeAll()
        panePlayers.removeAll()
        resolveTasks.removeAll()
        recoveryTasks.removeAll()
        stalledSince.removeAll()
        recoveryAttempts.removeAll()
        recoveringSlots.removeAll()
        stoppedSlots.removeAll()
        focusedSlotIndex = 0
        layoutMode = .grid
    }

    // MARK: - Focus, Layout & Transport

    func setFocus(to newIndex: Int) {
        guard streams.indices.contains(newIndex) else { return }
        for idx in streams.indices {
            let shouldMute = (idx != newIndex)
            if streams[idx].isMuted != shouldMute {
                streams[idx].isMuted = shouldMute
            }
            panePlayers[streams[idx].id]?.setMuted(shouldMute)
        }
        if focusedSlotIndex != newIndex {
            focusedSlotIndex = newIndex
        }
    }

    func setFocusedLayout(on slotId: UUID) {
        guard streams.count > 1, streams.contains(where: { $0.id == slotId }) else { return }
        layoutMode = .focus(mainId: slotId)
    }

    func resetLayout() {
        guard layoutMode != .grid else { return }
        layoutMode = .grid
    }

    func togglePlayPauseOnFocused() {
        guard let slot = focusedStream else { return }
        if testingMode {
            guard let idx = streams.firstIndex(where: { $0.id == slot.id }) else { return }
            streams[idx].playbackState = (streams[idx].playbackState == .playing) ? .paused : .playing
            return
        }
        panePlayers[slot.id]?.togglePlayPause()
    }

    // MARK: - Private Stream Loading & Health Monitoring

    private func startLoadingSlot(
        slotId: UUID,
        channel: IPTVBaseChannel,
        backupIndex: Int,
        resolve: @escaping StreamResolver
    ) async {
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (url, headers) = try await resolve(channel, backupIndex)
                guard !Task.isCancelled,
                      !self.stoppedSlots.contains(slotId),
                      let idx = self.streams.firstIndex(where: { $0.id == slotId }) else {
                    return
                }
                self.streams[idx].resolvedURL = url
                self.streams[idx].resolvedHeaders = headers
                self.streams[idx].startedAt = Date()

                if self.testingMode {
                    self.streams[idx].playbackState = .playing
                    self.streams[idx].isUnavailable = false
                    self.stalledSince[slotId] = nil
                    self.recoveryAttempts[slotId] = 0
                    return
                }

                guard let player = self.panePlayers[slotId] ?? IPTVMultiviewPanePlayer() else {
                    self.markUnavailable(slotId: slotId)
                    return
                }
                self.panePlayers[slotId] = player
                self.stalledSince[slotId] = Date()
                let muted = self.streams[idx].isMuted

                player.load(
                    url: url,
                    headers: headers,
                    muted: muted,
                    onStateChange: { [weak self] state in
                        self?.handlePlayerStateChange(slotId: slotId, newState: state)
                    },
                    onLoadError: { [weak self] in
                        self?.handlePlayerStateChange(slotId: slotId, newState: .failed)
                    }
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, !self.stoppedSlots.contains(slotId) else { return }
                self.markUnavailable(slotId: slotId)
            }
        }
        resolveTasks[slotId] = task
        await task.value
        resolveTasks[slotId] = nil
    }

    private func handlePlayerStateChange(slotId: UUID, newState: IPTVMultiviewPlaybackState) {
        guard !stoppedSlots.contains(slotId),
              let idx = streams.firstIndex(where: { $0.id == slotId }) else {
            return
        }
        streams[idx].playbackState = newState
        switch newState {
        case .playing:
            streams[idx].isUnavailable = false
            stalledSince[slotId] = nil
            recoveryAttempts[slotId] = 0
            recoveryTasks[slotId]?.cancel()
            recoveryTasks[slotId] = nil
        case .paused:
            stalledSince[slotId] = nil
            recoveryTasks[slotId]?.cancel()
            recoveryTasks[slotId] = nil
        case .loading, .buffering:
            if stalledSince[slotId] == nil {
                stalledSince[slotId] = Date()
            }
        case .failed:
            scheduleAutoRecovery(for: slotId)
        }
    }

    private func ensureHealthMonitorRunning() {
        guard !testingMode, healthMonitorTask == nil else { return }
        healthMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, let self else { break }
                self.checkForStalledStreams()
            }
        }
    }

    private func checkForStalledStreams() {
        let now = Date()
        for slot in streams {
            guard !stoppedSlots.contains(slot.id),
                  let since = stalledSince[slot.id] else { continue }
            let elapsed = now.timeIntervalSince(since)
            switch slot.playbackState {
            case .loading where elapsed >= loadingRecoveryThreshold:
                scheduleAutoRecovery(for: slot.id)
            case .buffering where elapsed >= bufferingRecoveryThreshold:
                scheduleAutoRecovery(for: slot.id)
            default:
                break
            }
        }
    }

    private func scheduleAutoRecovery(for slotId: UUID) {
        guard !testingMode,
              !stoppedSlots.contains(slotId),
              recoveryTasks[slotId] == nil,
              !recoveringSlots.contains(slotId),
              streams.contains(where: { $0.id == slotId }) else { return }

        let attempt = recoveryAttempts[slotId, default: 0]
        guard attempt < maxRecoveryAttempts else {
            markUnavailable(slotId: slotId)
            return
        }

        let delaySeconds = min(pow(2.0, Double(min(attempt, 4))), 15.0)
        recoveryTasks[slotId] = Task { @MainActor [weak self] in
            if delaySeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            self.recoveryTasks[slotId] = nil
            await self.performAutoRecovery(for: slotId)
        }
    }

    private func performAutoRecovery(for slotId: UUID) async {
        guard !stoppedSlots.contains(slotId),
              !recoveringSlots.contains(slotId),
              let idx = streams.firstIndex(where: { $0.id == slotId }) else { return }

        recoveringSlots.insert(slotId)
        defer { recoveringSlots.remove(slotId) }

        let currentAttempt = recoveryAttempts[slotId, default: 0]
        recoveryAttempts[slotId] = currentAttempt + 1

        let slot = streams[idx]
        guard let url = slot.resolvedURL, let player = panePlayers[slotId] else {
            markUnavailable(slotId: slotId)
            return
        }
        streams[idx].playbackState = .loading
        stalledSince[slotId] = Date()
        player.load(
            url: url,
            headers: slot.resolvedHeaders,
            muted: streams[idx].isMuted,
            onStateChange: { [weak self] state in
                self?.handlePlayerStateChange(slotId: slotId, newState: state)
            },
            onLoadError: { [weak self] in
                self?.handlePlayerStateChange(slotId: slotId, newState: .failed)
            }
        )
    }

    private func markUnavailable(slotId: UUID) {
        guard let idx = streams.firstIndex(where: { $0.id == slotId }) else { return }
        streams[idx].playbackState = .failed
        streams[idx].isUnavailable = true
        stalledSince[slotId] = nil
    }

    private func dropSlot(at index: Int) {
        guard streams.indices.contains(index) else { return }
        let removedId = streams[index].id
        streams.remove(at: index)
        stoppedSlots.remove(removedId)

        if streams.isEmpty {
            focusedSlotIndex = 0
            healthMonitorTask?.cancel()
            healthMonitorTask = nil
        } else if index < focusedSlotIndex {
            setFocus(to: focusedSlotIndex - 1)
        } else if focusedSlotIndex >= streams.count {
            setFocus(to: streams.count - 1)
        } else if index == focusedSlotIndex {
            setFocus(to: focusedSlotIndex)
        }
    }

    private func cleanupSlotResources(slotId: UUID, stopEngine: Bool) {
        stoppedSlots.insert(slotId)
        resolveTasks[slotId]?.cancel()
        resolveTasks[slotId] = nil
        recoveryTasks[slotId]?.cancel()
        recoveryTasks[slotId] = nil
        stalledSince[slotId] = nil
        recoveryAttempts[slotId] = nil
        if stopEngine {
            panePlayers.removeValue(forKey: slotId)?.stop()
        }
    }

    private func applyFocusAudioRouting() {
        for idx in streams.indices {
            let muted = (idx != focusedSlotIndex)
            if streams[idx].isMuted != muted {
                streams[idx].isMuted = muted
            }
            panePlayers[streams[idx].id]?.setMuted(muted)
        }
    }
}
