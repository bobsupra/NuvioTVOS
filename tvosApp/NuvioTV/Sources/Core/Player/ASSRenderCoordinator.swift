import Foundation
import Combine
import CoreText
import CoreMedia
import QuartzCore
import AetherEngine

/// Bridges AetherEngine's raw ASS events to libass (`LibassSubtitleRenderer`).
///
/// AetherEngine supplies the per-track ASS header (`TrackInfo.assHeader`, or
/// `sidecarASSHeader` for an external subtitle) and emits event lines when
/// `LoadOptions.preserveASSMarkup` is enabled.  The coordinator keeps the
/// renderer lifecycle on the main actor while writing embedded fonts off-main.
///
/// A renderer gets the whole script once; lines that arrive later are added to its track
/// (`appendNewEvents`), so the line on screen is never reloaded away.
struct ASSRenderSnapshot {
    let offset: TimeInterval
    let image: ASSFrameImage?
    let dialogueIdentity: [String]
    let rendererGeneration: Int
    let rendererID: ObjectIdentifier
}

@MainActor
final class ASSRenderCoordinator {
    enum ReloadEvent {
        case began
        case frameRendered(ASSRenderSnapshot)
        case finished(ASSRenderSnapshot)
    }

    private(set) var renderer: LibassSubtitleRenderer?
    let reloadSignal = PassthroughSubject<ReloadEvent, Never>()
    var onRendererChanged: ((LibassSubtitleRenderer?) -> Void)?

    private let player: AetherEngine
    private let channel: SubtitleChannel
    private var builder: ASSScriptBuilder?
    private var cancellables = Set<AnyCancellable>()
    private var generation = 0
    private var offered = Set<OfferKey>()
    /// New cues are waiting to reach the renderer.
    private var pendingReload = false
    /// The renderer on screen has had its whole script; later cues are appended.
    private var hasLoadedInitialTrack = false
    /// The script's events in the order they came (`builder` holds the same ones), with the
    /// times libass sees. Only added to, so a new cue costs the same however long the track is.
    private var events: [(start: Double, end: Double, identity: String)] = []
    /// How many of `events` the renderer on screen has.
    private var loadedEventCount = 0
    /// How many of `events` the dialogue timeline covers (`renderTarget`, `swapPreparedRendererIfDue`):
    /// the ones last given to a renderer, kept across a renderer swap until its reload.
    private var timelineEventCount = 0
    private var lastSourceTime = 0.0
    private var lastSourceTimeWallClock = CACurrentMediaTime()
    private var subtitleDelaySeconds = 0.0
    private var displayLink: CADisplayLink?
    private var isRendering = false
    private var inFlightTarget: RenderTarget?
    private var pendingRender: (offset: TimeInterval, reloadRevision: Int?, isRequiredReloadRender: Bool)?
    private var reloadRevision = 0
    private var reloadInFlightRevision: Int?
    private var requiredReloadPasses = 0
    private var timelineRevision = 0
    private var playbackRevision = 0
    private var latestRequestedTarget: RenderTarget?
    private var lastPublishedSnapshot: ASSRenderSnapshot?
    private var lastPublishedTarget: RenderTarget?
    private var installedFontKeys = Set<String>()
    private var dialogueFontScale: Double?
    /// A renderer with newly arrived fonts, made while the one on screen keeps drawing.
    /// AetherEngine reads an MKV's fonts after the first frame, so they come while subtitles
    /// already show; swapping renderers at once blanked the line on screen. The new one takes
    /// over once it has drawn a frame, between two lines (`swapPreparedRendererIfDue`).
    private var preparedRenderer: LibassSubtitleRenderer?
    private var preparedReadyAt: CFTimeInterval?
    /// The longest wait for a gap between lines before the prepared renderer takes over anyway.
    static let swapGapWait: CFTimeInterval = 8
    private var lastCanvas: (size: CGSize, scale: CGFloat)?
    /// How far the bottom lines are lifted, in points, while the player controls cover them.
    private var bottomLift: CGFloat = 0
    /// The last skip (a jump of the clock). For a moment after it, a frame asked for a time on
    /// the skip's other side (the picture not there yet) draws the skip's target instead.
    private var lastJump: (from: Double, to: Double, at: CFTimeInterval)?
    static let jumpSettleSeconds: CFTimeInterval = 1.5

    private struct OfferKey: Hashable {
        let id: Int
        let endTime: Double
    }

    struct RenderTarget {
        let offset: TimeInterval
        let identity: [String]
        let validity: Range<Double>
        let rendererGeneration: Int
        let rendererID: ObjectIdentifier
        let timelineRevision: Int
        let playbackRevision: Int
    }

    enum RenderTransitionDecision: Equatable {
        case current
        case adjacentSuccessor
        case stale
    }

    nonisolated static let adjacentTransitionGraceSeconds = 0.05
    nonisolated static let visibleReplacementHoldSeconds = 0.12

    init(player: AetherEngine, channel: SubtitleChannel = .primary) {
        self.player = player
        self.channel = channel
    }

    func setSubtitleDelay(_ seconds: Double) {
        subtitleDelaySeconds = seconds
        let target = currentPlaybackTime() - seconds
        requestRender(at: target)
    }

    func canvasDidChange(for changedRenderer: LibassSubtitleRenderer, size: CGSize, scale: CGFloat) {
        lastCanvas = (size, scale)
        if bottomLift > 0 { applyLinePosition() }
        guard let renderer, renderer === changedRenderer else { return }
        let revision: Int
        if let inFlight = reloadInFlightRevision {
            revision = inFlight
        } else {
            reloadRevision &+= 1
            revision = reloadRevision
            reloadInFlightRevision = revision
            reloadSignal.send(.began)
        }
        // If a frame was already queued before setCanvasSize's work, it may consume
        // one pass before the stale zero-offset frame is enqueued behind that work.
        requiredReloadPasses = max(requiredReloadPasses, isRendering ? 3 : 2)
        requestRender(
            at: currentPlaybackTime() - subtitleDelaySeconds,
            reloadRevision: revision,
            isRequiredReloadRender: true
        )
    }

    /// Pass `TrackInfo.assHeader` for an embedded track or `sidecarASSHeader`
    /// for a sidecar track. A missing header leaves the text overlay path active.
    func activate(header: String?, itemID: String, dialogueFontScale: Double? = nil) {
        deactivate()
        guard let header, !header.isEmpty else { return }

        generation += 1
        let currentGeneration = generation
        let fontsDirectory = Self.fontsDirectory(itemID: itemID)
        self.dialogueFontScale = dialogueFontScale
        builder = ASSScriptBuilder(header: header)
        installedFontKeys.removeAll(keepingCapacity: false)

        applyFontAttachments(player.fontAttachments, in: fontsDirectory, generation: currentGeneration)

        player.$fontAttachments
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] fonts in
                guard let self, self.generation == currentGeneration, !fonts.isEmpty else { return }
                self.applyFontAttachments(fonts, in: fontsDirectory, generation: currentGeneration)
            }
            .store(in: &cancellables)

        (channel == .primary ? player.$subtitleCues : player.$secondarySubtitleCues)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cues in self?.consume(cues) }
            .store(in: &cancellables)

        player.clock.$sourceTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sourceTime in
                guard let self else { return }
                if abs(sourceTime - self.lastSourceTime) > 1.0 {
                    self.recordJump(from: self.lastSourceTime, to: sourceTime)
                    self.dropStalePendingRender(at: sourceTime - self.subtitleDelaySeconds)
                }
                self.lastSourceTime = sourceTime
                self.lastSourceTimeWallClock = CACurrentMediaTime()
                self.flushIfDue()
                self.swapPreparedRendererIfDue()
                // When paused or seeking, CADisplayLink is inactive, so clock ticks update the frame
                if self.player.state != .playing {
                    self.requestRender(at: sourceTime - self.subtitleDelaySeconds)
                }
            }
            .store(in: &cancellables)

        player.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                if state == .playing {
                    self.startDisplayLink()
                } else {
                    self.stopDisplayLink()
                    let time = self.currentPlaybackTime() - self.subtitleDelaySeconds
                    self.requestRender(at: time)
                }
            }
            .store(in: &cancellables)
    }

    func deactivate() {
        stopDisplayLink()
        generation += 1
        cancellables.removeAll()
        renderer = nil
        onRendererChanged?(nil)
        builder = nil
        offered.removeAll(keepingCapacity: false)
        pendingReload = false
        hasLoadedInitialTrack = false
        events.removeAll(keepingCapacity: false)
        loadedEventCount = 0
        timelineEventCount = 0
        isRendering = false
        inFlightTarget = nil
        pendingRender = nil
        reloadRevision &+= 1
        reloadInFlightRevision = nil
        requiredReloadPasses = 0
        installedFontKeys.removeAll(keepingCapacity: false)
        dialogueFontScale = nil
        preparedRenderer = nil
        preparedReadyAt = nil
        lastJump = nil
        resetPublishedSnapshot()
        resetSnapshotCache()
    }

    /// Lifts the bottom lines by `points` above the player controls (0: where the script puts
    /// them). Lines at the top stay, so they don't go off the picture. Drawn at once, also
    /// while paused.
    func setBottomLift(_ points: CGFloat) {
        let points = max(0, points)
        guard bottomLift != points else { return }
        bottomLift = points
        applyLinePosition()
        requestRender(at: currentPlaybackTime() - subtitleDelaySeconds)
    }

    /// libass's line position for a lift of `points` on a canvas `height` points tall.
    nonisolated static func linePosition(lift points: CGFloat, canvasHeight height: CGFloat) -> Double {
        guard points > 0, height > 1 else { return 0 }
        return min(100, Double(points / height * 100))
    }

    private var linePosition: Double {
        Self.linePosition(lift: bottomLift, canvasHeight: lastCanvas?.size.height ?? 0)
    }

    private func applyLinePosition() {
        renderer?.setLinePosition(linePosition)
        preparedRenderer?.setLinePosition(linePosition)
    }

    /// Applied to the renderers in place; the next frame is drawn with it.
    func setDialogueFontScale(_ scale: Double?) {
        guard dialogueFontScale != scale else { return }
        dialogueFontScale = scale
        renderer?.setDialogueFontScale(scale)
        preparedRenderer?.setDialogueFontScale(scale)
        requestRender(at: currentPlaybackTime() - subtitleDelaySeconds)
    }

    private func applyFontAttachments(_ fonts: [FontAttachment], in directory: URL, generation currentGeneration: Int) {
        let keys = Set(fonts.map(\.filename))
        if renderer != nil && keys == installedFontKeys { return }
        installedFontKeys = keys

        if Self.allFontsPresent(fonts, in: directory) {
            placeRenderer(at: directory, fonts: fonts, generation: currentGeneration)
            Self.registerFontsAsync(fonts: fonts, in: directory)
        } else {
            Task.detached(priority: .userInitiated) { [weak self] in
                Self.write(fonts, to: directory)
                Self.registerFontsAsync(fonts: fonts, in: directory)
                await self?.placeRendererIfCurrent(currentGeneration, at: directory, fonts: fonts)
            }
        }
    }

    /// The first renderer goes on screen at once. One made later, for fonts that arrived while
    /// subtitles show, is prepared off screen and swapped in between two lines.
    private func placeRenderer(at directory: URL, fonts: [FontAttachment], generation currentGeneration: Int) {
        let made = makeRenderer(at: directory, fonts: fonts)
        if renderer == nil {
            install(made)
        } else {
            prepare(made, generation: currentGeneration)
        }
    }

    private func placeRendererIfCurrent(_ generation: Int, at directory: URL, fonts: [FontAttachment]) {
        guard self.generation == generation else { return }
        placeRenderer(at: directory, fonts: fonts, generation: generation)
    }

    private func makeRenderer(at directory: URL, fonts: [FontAttachment]) -> LibassSubtitleRenderer {
        let renderer = LibassSubtitleRenderer(
            fontsDirectory: directory,
            fonts: fonts,
            dialogueFontScale: dialogueFontScale
        )
        if bottomLift > 0 { renderer.setLinePosition(linePosition) }
        return renderer
    }

    /// Loads the subtitles into `prepared` and draws one frame with it, off screen: the fonts and
    /// libass set themselves up there (the slow part, slowest on the first item after launch).
    private func prepare(_ prepared: LibassSubtitleRenderer, generation currentGeneration: Int) {
        preparedRenderer = prepared
        preparedReadyAt = nil
        if let lastCanvas { prepared.setCanvasSize(lastCanvas.size, scale: lastCanvas.scale) }
        if let builder { prepared.loadTrack(content: builder.script()) }
        prepared.loadFrame(offset: currentPlaybackTime() - subtitleDelaySeconds) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == currentGeneration, self.preparedRenderer === prepared else { return }
                self.preparedReadyAt = CACurrentMediaTime()
                self.swapPreparedRendererIfDue()
            }
        }
    }

    /// The prepared renderer takes over when no line is on screen, or after `swapGapWait`.
    private func swapPreparedRendererIfDue() {
        guard let prepared = preparedRenderer, let readyAt = preparedReadyAt else { return }
        let time = currentPlaybackTime() - subtitleDelaySeconds
        let inGap = Self.dialogueIdentityState(in: events.prefix(timelineEventCount), at: time).identity.isEmpty
        let waited = CACurrentMediaTime() - readyAt
        guard inGap || waited >= Self.swapGapWait else { return }
        install(prepared)
    }

    private func install(_ renderer: LibassSubtitleRenderer) {
        preparedRenderer = nil
        preparedReadyAt = nil
        if self.renderer != nil {
            reloadInFlightRevision = nil
            requiredReloadPasses = 0
            isRendering = false
            inFlightTarget = nil
            pendingRender = nil
            resetPublishedSnapshot()
            resetSnapshotCache()
        }
        // A new renderer gets the whole script once (`flushIfDue`), then later lines appended.
        hasLoadedInitialTrack = false
        loadedEventCount = 0
        if !offered.isEmpty {
            pendingReload = true
        }
        self.renderer = renderer
        onRendererChanged?(renderer)
        let initialTime = currentPlaybackTime() - subtitleDelaySeconds
        requestRender(at: initialTime)
        if player.state == .playing {
            startDisplayLink()
        }
        flushIfDue()
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        guard player.state == .playing else { return }
        flushIfDue()
        swapPreparedRendererIfDue()
        let targetTime = currentPlaybackTime(targetTimestamp: link.targetTimestamp)
        requestRender(at: targetTime - subtitleDelaySeconds)
    }

    /// Evaluates the media time at the display link's host-time target. The software path's
    /// presentation timebase is already on the subtitle source axis; AVPlayer's item timebase
    /// is mapped back through the engine's presentation-axis map.
    private func currentPlaybackTime(targetTimestamp: CFTimeInterval? = nil) -> Double {
        let now = CACurrentMediaTime()
        let targetHostTime = targetTimestamp.flatMap { $0.isFinite ? $0 : nil } ?? now

        if let timebase = player.softwarePresentationTimebase,
           let sourceTime = Self.timebaseTime(timebase, atHostTime: targetHostTime) {
            return sourceTime
        }

        if let avPlayer = player.currentAVPlayer {
            if let timebase = avPlayer.currentItem?.timebase,
               let itemTime = Self.timebaseTime(timebase, atHostTime: targetHostTime) {
                return sourceTime(forItemSeconds: itemTime)
            }

            let t = avPlayer.currentTime()
            if t.isValid && !t.isIndefinite && t.seconds.isFinite && t.seconds >= 0 {
                let rate = player.state == .playing ? Double(avPlayer.rate) : 0
                let itemTime = targetTimestamp == nil
                    ? t.seconds
                    : Self.timeAtTarget(currentTime: t.seconds, rate: rate, now: now, target: targetHostTime)
                return sourceTime(forItemSeconds: itemTime)
            }
        }

        let elapsed = targetHostTime - lastSourceTimeWallClock
        let canAdvance = player.state == .playing && player.sourceTimeFollowsPicture
        let runningElapsed = canAdvance && elapsed >= 0 && elapsed < 0.5 ? elapsed : 0
        return lastSourceTime + runningElapsed
    }

    private func sourceTime(forItemSeconds itemSeconds: Double) -> Double {
        player.presentationAxisMap.sourceSeconds(forItemSeconds: itemSeconds)
            ?? (itemSeconds + player.playlistShiftSeconds)
    }

    nonisolated static func timebaseTime(_ timebase: CMTimebase, atHostTime hostTime: CFTimeInterval) -> Double? {
        guard hostTime.isFinite, hostTime >= 0 else { return nil }
        let hostClockTime = CMTime(seconds: hostTime, preferredTimescale: 1_000_000_000)
        let time = CMSyncConvertTime(hostClockTime, from: CMClockGetHostTimeClock(), to: timebase)
        guard time.isValid, !time.isIndefinite, time.seconds.isFinite else { return nil }
        return time.seconds
    }

    nonisolated static func timeAtTarget(
        currentTime: Double,
        rate: Double,
        now: CFTimeInterval,
        target: CFTimeInterval
    ) -> Double {
        guard currentTime.isFinite else { return 0 }
        let runningRate = rate.isFinite ? max(0, rate) : 0
        let lead = now.isFinite && target.isFinite ? max(0, target - now) : 0
        return currentTime + lead * runningRate
    }

    nonisolated static func renderTransitionDecision(
        from snapshot: RenderTarget,
        to latest: RenderTarget,
        isSeeking: Bool
    ) -> RenderTransitionDecision {
        guard snapshot.playbackRevision == latest.playbackRevision else { return .stale }
        if snapshot.timelineRevision == latest.timelineRevision,
           snapshot.identity == latest.identity,
           snapshot.validity.contains(latest.offset) {
            return .current
        }
        guard snapshot.identity != latest.identity else { return .stale }

        let snapshotEvents = Set(snapshot.identity)
        let latestEvents = Set(latest.identity)
        guard snapshot.timelineRevision == latest.timelineRevision,
              !isSeeking,
              !snapshotEvents.isEmpty,
              !latestEvents.isEmpty,
              !latestEvents.isSubset(of: snapshotEvents),
              latest.offset > snapshot.offset,
              latest.validity.lowerBound.isFinite,
              snapshot.validity.upperBound.isFinite,
              latest.offset >= snapshot.validity.upperBound else { return .stale }
        let overdue = latest.offset - snapshot.validity.upperBound
        guard overdue <= adjacentTransitionGraceSeconds,
              abs(latest.validity.lowerBound - snapshot.validity.upperBound) <= 0.000_001 else {
            return .stale
        }
        return .adjacentSuccessor
    }

    nonisolated static func shouldClearVisibleFrame(
        from published: RenderTarget,
        to latest: RenderTarget,
        replacement: RenderTarget?,
        isSeeking: Bool
    ) -> Bool {
        if published.playbackRevision == latest.playbackRevision,
           published.identity == latest.identity {
            return false
        }
        let publishedEvents = Set(published.identity)
        let latestEvents = Set(latest.identity)
        if published.playbackRevision == latest.playbackRevision,
           !publishedEvents.isEmpty,
           publishedEvents.isSubset(of: latestEvents) {
            return false
        }
        if renderTransitionDecision(from: published, to: latest, isSeeking: isSeeking) != .stale {
            return false
        }
        // A gap or a pure removal (for example a sign ending over dialogue) must clear now.
        guard !publishedEvents.isEmpty,
              !latestEvents.isEmpty,
              !latestEvents.isSubset(of: publishedEvents),
              !isSeeking,
              published.timelineRevision == latest.timelineRevision,
              published.playbackRevision == latest.playbackRevision,
              published.validity.upperBound.isFinite,
              latest.offset >= published.validity.upperBound,
              latest.offset - published.validity.upperBound <= visibleReplacementHoldSeconds,
              let replacement,
              replacement.validity.lowerBound.isFinite,
              replacement.validity.upperBound.isFinite,
              replacement.validity.lowerBound <= published.validity.upperBound + 0.000_001,
              replacement.validity.upperBound >= published.validity.upperBound - 0.000_001,
              replacement.rendererID == latest.rendererID,
              replacement.rendererGeneration == latest.rendererGeneration,
              renderTransitionDecision(from: replacement, to: latest, isSeeking: false) != .stale else {
            return true
        }
        return false
    }

    /// Single-in-flight queue gating:
    /// Never allows more than 1 frame render task on the renderer's queue at a time.
    /// Intermediate frames during heavy rendering are collapsed into `pendingRender`,
    /// completely preventing work queue backlog (which otherwise causes 200-500ms lag).
    private func requestRender(
        at requestedOffset: TimeInterval,
        reloadRevision: Int? = nil,
        isRequiredReloadRender: Bool = false
    ) {
        guard let renderer else { return }
        let offset = settledOffset(requestedOffset)
        let target = renderTarget(at: offset, for: renderer)
        latestRequestedTarget = target
        invalidatePublishedFrameIfNeeded(for: target)
        if isRendering {
            if let pendingRender {
                self.pendingRender = (
                    offset,
                    reloadRevision ?? pendingRender.reloadRevision,
                    pendingRender.isRequiredReloadRender || isRequiredReloadRender
                )
            } else if isRequiredReloadRender {
                self.pendingRender = (offset, reloadRevision, true)
            } else {
                self.pendingRender = (offset, nil, false)
            }
            return
        }

        isRendering = true
        pendingRender = nil
        inFlightTarget = target
        let captureGeneration = generation
        let captureRendererID = ObjectIdentifier(renderer)
        renderer.loadFrame(offset: offset) { [weak self] image in
            let snapshot = ASSRenderSnapshot(
                offset: offset,
                image: image,
                dialogueIdentity: target.identity,
                rendererGeneration: captureGeneration,
                rendererID: captureRendererID)
            DispatchQueue.main.async {
                guard let self,
                      self.generation == captureGeneration,
                      self.renderer === renderer else { return }
                self.isRendering = false
                self.inFlightTarget = nil
                let latestTarget = self.latestRequestedTarget ?? target
                let transition = Self.renderTransitionDecision(
                    from: target,
                    to: latestTarget,
                    isSeeking: self.isSettlingJump
                )
                let canPublishSnapshot = latestTarget.rendererID == captureRendererID
                    && latestTarget.rendererGeneration == captureGeneration
                    && target.timelineRevision == latestTarget.timelineRevision
                    && (image == nil ? transition == .current : transition != .stale)
                if isRequiredReloadRender, let reloadRevision,
                   self.reloadInFlightRevision == reloadRevision {
                    self.requiredReloadPasses = max(0, self.requiredReloadPasses - 1)
                    if self.requiredReloadPasses > 0 {
                        self.pendingRender = (
                            self.currentPlaybackTime() - self.subtitleDelaySeconds,
                            reloadRevision,
                            true
                        )
                    }
                }
                let hasPendingReloadRender = reloadRevision != nil
                    && self.pendingRender?.reloadRevision == reloadRevision
                    && self.pendingRender?.isRequiredReloadRender == true
                if let reloadRevision,
                   self.reloadInFlightRevision == reloadRevision,
                   self.requiredReloadPasses == 0,
                   !hasPendingReloadRender {
                    // Finish the reload even when this pass crossed a cue boundary while
                    // rasterizing. Publishing nil at the newest position clears an expired
                    // line; a queued ordinary pass can draw the new cue without stranding reload.
                    let finishedSnapshot = canPublishSnapshot
                        ? snapshot
                        : ASSRenderSnapshot(
                            offset: latestTarget.offset,
                            image: nil,
                            dialogueIdentity: latestTarget.identity,
                            rendererGeneration: latestTarget.rendererGeneration,
                            rendererID: latestTarget.rendererID
                        )
                    self.reloadInFlightRevision = nil
                    self.rememberPublishedSnapshot(
                        finishedSnapshot,
                        target: canPublishSnapshot ? target : latestTarget
                    )
                    self.reloadSignal.send(.finished(finishedSnapshot))
                } else if reloadRevision == nil, self.reloadInFlightRevision == nil,
                          !isRequiredReloadRender {
                    if canPublishSnapshot {
                        self.rememberPublishedSnapshot(snapshot, target: target)
                        self.reloadSignal.send(.frameRendered(snapshot))
                    } else {
                        self.invalidatePublishedFrameIfNeeded(for: latestTarget)
                    }
                }
                if let next = self.pendingRender {
                    self.pendingRender = nil
                    self.requestRender(
                        at: next.offset,
                        reloadRevision: next.reloadRevision,
                        isRequiredReloadRender: next.isRequiredReloadRender
                    )
                }
                self.flushIfDue()
            }
        }
    }

    private func renderTarget(at offset: TimeInterval, for renderer: LibassSubtitleRenderer) -> RenderTarget {
        let rendererID = ObjectIdentifier(renderer)
        if let latestRequestedTarget,
           latestRequestedTarget.rendererGeneration == generation,
           latestRequestedTarget.rendererID == rendererID,
           latestRequestedTarget.timelineRevision == timelineRevision,
           latestRequestedTarget.playbackRevision == playbackRevision,
           latestRequestedTarget.validity.contains(offset) {
            return RenderTarget(
                offset: offset,
                identity: latestRequestedTarget.identity,
                validity: latestRequestedTarget.validity,
                rendererGeneration: generation,
                rendererID: rendererID,
                timelineRevision: timelineRevision,
                playbackRevision: playbackRevision
            )
        }

        let state = Self.dialogueIdentityState(in: events.prefix(timelineEventCount), at: offset)
        return RenderTarget(
            offset: offset,
            identity: state.identity,
            validity: state.validity,
            rendererGeneration: generation,
            rendererID: rendererID,
            timelineRevision: timelineRevision,
            playbackRevision: playbackRevision
        )
    }

    private func invalidatePublishedFrameIfNeeded(for target: RenderTarget) {
        guard reloadInFlightRevision == nil,
              let published = lastPublishedSnapshot,
              let publishedTarget = lastPublishedTarget,
              let renderer,
              published.image != nil,
              published.rendererID == target.rendererID,
              published.rendererGeneration == target.rendererGeneration else { return }
        let queuedReplacement = pendingRender.map { next in
            renderTarget(at: settledOffset(next.offset), for: renderer)
        }
        let replacement = inFlightTarget ?? queuedReplacement
        guard Self.shouldClearVisibleFrame(
            from: publishedTarget,
            to: target,
            replacement: replacement,
            isSeeking: isSettlingJump
        ) else { return }

        let cleared = ASSRenderSnapshot(
            offset: target.offset,
            image: nil,
            dialogueIdentity: target.identity,
            rendererGeneration: target.rendererGeneration,
            rendererID: target.rendererID
        )
        rememberPublishedSnapshot(cleared, target: target)
        reloadSignal.send(.frameRendered(cleared))
    }

    private var isSettlingJump: Bool {
        guard let lastJump else { return false }
        return CACurrentMediaTime() - lastJump.at < Self.jumpSettleSeconds
    }

    private func rememberPublishedSnapshot(_ snapshot: ASSRenderSnapshot, target: RenderTarget) {
        lastPublishedSnapshot = snapshot
        lastPublishedTarget = target
    }

    private func resetPublishedSnapshot() {
        lastPublishedSnapshot = nil
        lastPublishedTarget = nil
    }

    private func resetSnapshotCache() {
        latestRequestedTarget = nil
    }

    nonisolated static func activeDialogueIdentity(
        in timeline: [(start: Double, end: Double, identity: String)],
        at offset: TimeInterval
    ) -> [String] {
        dialogueIdentityState(in: timeline, at: offset).identity
    }

    nonisolated static func dialogueIdentityState<Timeline: Collection>(
        in timeline: Timeline,
        at offset: TimeInterval
    ) -> (identity: [String], validity: Range<Double>)
    where Timeline.Element == (start: Double, end: Double, identity: String) {
        var identity: [String] = []
        var lower = -Double.infinity
        var upper = Double.infinity
        for event in timeline {
            // Even an unchanged composite can cross into a different ASS event.
            // Reuse its identity only until the next start or end boundary.
            if event.start <= offset { lower = max(lower, event.start) } else { upper = min(upper, event.start) }
            if event.end <= offset { lower = max(lower, event.end) } else { upper = min(upper, event.end) }
            if offset >= event.start, offset < event.end {
                identity.append(eventKey(event))
            }
        }
        return (identity, lower..<upper)
    }

    /// `start|end|line`, as the dialogue identities spell an event.
    nonisolated static func eventKey(_ event: (start: Double, end: Double, identity: String)) -> String {
        "\(event.start)|\(event.end)|\(event.identity)"
    }

    private func consume(_ cues: [SubtitleCue]) {
        guard let builder else { return }
        var added = false
        for cue in cues {
            guard case .text(let raw) = cue.body,
                  offered.insert(OfferKey(id: cue.id, endTime: cue.endTime)).inserted else { continue }
            // One line at a time, so the builder says which ones are new.
            for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
                let rawLine = String(line)
                guard builder.add(rawEventText: rawLine, start: cue.startTime, end: cue.endTime),
                      let event = Self.scriptEvent(rawLine, start: cue.startTime, end: cue.endTime) else { continue }
                events.append(event)
                added = true
            }
        }
        if added { pendingReload = true }
        flushIfDue()
    }

    /// The `Dialogue:` line `ASSScriptBuilder` writes for a raw event line
    /// (`ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text`), with its times
    /// rounded to the centiseconds the line carries.
    nonisolated static func scriptEvent(
        _ rawLine: String, start: Double, end: Double
    ) -> (start: Double, end: Double, identity: String)? {
        let fields = rawLine.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
        guard fields.count == 9, Int(fields[0]) != nil else { return nil }
        let tail = fields[2...].joined(separator: ",")
        let line = "Dialogue: \(fields[1]),\(ASSScriptBuilder.timestamp(start)),\(ASSScriptBuilder.timestamp(end)),\(tail)"
        return (scriptTime(start), scriptTime(end), line)
    }

    private nonisolated static func scriptTime(_ seconds: Double) -> Double {
        Double(Int((max(0, seconds) * 100).rounded())) / 100
    }

    /// A frame queued for the time before a seek is stale and goes. A pass that a reload in
    /// flight still needs does not: dropping it left the reload unfinished for good
    /// (`reloadInFlightRevision` set, no pass coming), every frame was then held for it, no
    /// track was ever loaded, and the subtitles stayed blank until the track was selected
    /// again. Starting playback at a resume point jumps the clock this way, sometimes just
    /// while the overlay's first canvas-size reload waits for its pass.
    private func dropStalePendingRender(at offset: TimeInterval) {
        guard let pending = pendingRender else { return }
        if pending.isRequiredReloadRender {
            pendingRender = (offset, pending.reloadRevision, true)
        } else {
            pendingRender = nil
        }
    }

    /// Safety net for the same stall from any other path: a reload in flight that still
    /// needs passes, with nothing rendering and nothing queued, gets its next pass.
    private func resumeStalledReloadIfNeeded() {
        guard let revision = reloadInFlightRevision,
              requiredReloadPasses > 0,
              !isRendering,
              pendingRender == nil else { return }
        requestRender(
            at: currentPlaybackTime() - subtitleDelaySeconds,
            reloadRevision: revision,
            isRequiredReloadRender: true
        )
    }

    /// New cues reach the renderer: the whole script the first time, after that only the new
    /// lines, added to its track at once (libass keeps the line on screen).
    private func flushIfDue() {
        resumeStalledReloadIfNeeded()
        guard pendingReload, let builder, let renderer else { return }
        guard reloadInFlightRevision == nil else { return }
        pendingReload = false
        if !hasLoadedInitialTrack {
            hasLoadedInitialTrack = true
            beginReload(renderer: renderer, builder: builder)
        } else {
            appendNewEvents(to: renderer)
        }
    }

    private func beginReload(renderer: LibassSubtitleRenderer, builder: ASSScriptBuilder) {
        reloadRevision &+= 1
        let revision = reloadRevision
        reloadInFlightRevision = revision
        requiredReloadPasses = 1
        loadedEventCount = events.count
        timelineEventCount = events.count
        timelineRevision &+= 1
        resetSnapshotCache()
        reloadSignal.send(.began)
        renderer.loadTrack(content: builder.script())
        let time = currentPlaybackTime() - subtitleDelaySeconds
        requestRender(at: time, reloadRevision: revision, isRequiredReloadRender: true)
    }

    /// Only the lines that came since the renderer last had them.
    private func appendNewEvents(to renderer: LibassSubtitleRenderer) {
        guard loadedEventCount < events.count else { return }
        let lines = events[loadedEventCount...].map { $0.identity }
        loadedEventCount = events.count
        timelineEventCount = events.count
        timelineRevision &+= 1
        resetSnapshotCache()
        renderer.appendEvents(lines)
        requestRender(at: currentPlaybackTime() - subtitleDelaySeconds)
    }

    /// A frame for a time on the other side of the last skip, while the picture settles there,
    /// draws the engine's clock instead (it follows the frame on screen): the time read from
    /// AVPlayer can still be the old position.
    private func settledOffset(_ offset: TimeInterval) -> TimeInterval {
        guard let jump = lastJump, CACurrentMediaTime() - jump.at < Self.jumpSettleSeconds else { return offset }
        let elapsed = CACurrentMediaTime() - lastSourceTimeWallClock
        let running = player.state == .playing
            && player.sourceTimeFollowsPicture
            && elapsed >= 0
            && elapsed < 0.5
            ? elapsed
            : 0
        let clock = lastSourceTime + running - subtitleDelaySeconds
        let forward = jump.to > jump.from
        guard forward ? offset < clock - 0.5 : offset > clock + 0.5 else { return offset }
        return clock
    }

    private func recordJump(from: Double, to: Double) {
        lastJump = (from, to, CACurrentMediaTime())
        playbackRevision &+= 1
    }

    private static func fontsDirectory(itemID: String) -> URL {
        let component = (itemID as NSString).lastPathComponent
        let safeID = component.isEmpty || component == ".." ? "item" : component
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ass-fonts", isDirectory: true)
            .appendingPathComponent(safeID, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private nonisolated static func allFontsPresent(_ fonts: [FontAttachment], in directory: URL) -> Bool {
        fonts.allSatisfy { font in
            let name = (font.filename as NSString).lastPathComponent
            return name.isEmpty || FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
        }
    }

    private nonisolated static func write(_ fonts: [FontAttachment], to directory: URL) {
        for font in fonts {
            let name = (font.filename as NSString).lastPathComponent
            guard !name.isEmpty else { continue }
            let destination = directory.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: destination.path) {
                try? font.data.write(to: destination, options: .atomic)
            }
        }
    }

    private nonisolated static let registeredFontsLock = NSLock()
    private nonisolated(unsafe) static var registeredFontNames = Set<String>()

    private nonisolated static func registerFontsAsync(fonts: [FontAttachment], in directory: URL) {
        Task.detached(priority: .utility) {
            for font in fonts {
                let name = (font.filename as NSString).lastPathComponent
                guard !name.isEmpty, !font.data.isEmpty else { continue }
                let shouldRegister: Bool = registeredFontsLock.withLock {
                    if registeredFontNames.contains(name) { return false }
                    registeredFontNames.insert(name)
                    return true
                }
                guard shouldRegister else { continue }
                var error: Unmanaged<CFError>?
                CTFontManagerRegisterFontsForURL(directory.appendingPathComponent(name) as CFURL, .process, &error)
            }

            guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
            for file in files {
                let ext = file.pathExtension.lowercased()
                guard ext == "ttf" || ext == "otf" || ext == "ttc" || ext == "woff" else { continue }
                let filename = file.lastPathComponent
                let shouldRegister: Bool = registeredFontsLock.withLock {
                    if registeredFontNames.contains(filename) { return false }
                    registeredFontNames.insert(filename)
                    return true
                }
                guard shouldRegister else { continue }
                var error: Unmanaged<CFError>?
                CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error)
            }
        }
    }
}
