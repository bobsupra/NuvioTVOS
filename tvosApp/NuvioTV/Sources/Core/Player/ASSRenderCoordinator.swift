import Foundation
import Combine
import CoreText
import CoreMedia
import QuartzCore
import UIKit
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
    /// The presentation thread draws this channel's frames while it plays (`ASSMetalPresenter`).
    let presentationDrive: ASSPresentationDrive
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
    private var pendingRender: (offset: TimeInterval, reloadRevision: Int?, isRequiredReloadRender: Bool, scheduled: Bool)?
    /// While playing, a frame is drawn ahead, for the screen refresh it will show on, and waits
    /// here until that refresh (`presentDueFrames`), as mpv has a frame's subtitles drawn before
    /// the frame shows. Drawing for the time of the request and showing the result once ready put
    /// every frame a render late, later in heavy scenes, and a line that ended blanked all lines
    /// until the next frame was drawn.
    private var readyFrames: [(snapshot: ASSRenderSnapshot, target: RenderTarget)] = []
    /// How long a frame takes from request to its completion on the main thread, in seconds
    /// (a peak that decays), so frames are asked for that far ahead.
    private var renderCost: CFTimeInterval = 0.02
    /// The newest request was for a frame drawn ahead, not for the time it was made.
    private var latestRequestIsScheduled = false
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
    /// Whether the presentation thread draws the frames now (`drivePresentationIfPossible`).
    private var isDrivingPresentation = false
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
    nonisolated static let clockStepBackHoldSeconds = 0.5

    init(
        player: AetherEngine, channel: SubtitleChannel = .primary,
        itemFrames: ASSItemFrameTimes = ASSItemFrameTimes()
    ) {
        self.player = player
        self.channel = channel
        presentationDrive = ASSPresentationDrive(itemFrames: itemFrames)
        ASSGPUContext.prepare()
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
        stopDrivingPresentation()
        readyFrames.removeAll()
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
                    self.dropStalePendingRender(at: sourceTime + self.displayLead - self.subtitleDelaySeconds)
                }
                self.lastSourceTime = sourceTime
                self.lastSourceTimeWallClock = CACurrentMediaTime()
                self.updateVideoClock()
                self.flushIfDue()
                self.swapPreparedRendererIfDue()
                // When paused or seeking, CADisplayLink is inactive, so clock ticks update the frame
                // (for the picture, which leads the clock by the display's latency, paused too)
                if self.player.state != .playing {
                    self.requestRender(at: sourceTime + self.displayLead - self.subtitleDelaySeconds)
                }
            }
            .store(in: &cancellables)

        player.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                self.updateVideoClock()
                if state == .playing {
                    self.startDisplayLink()
                } else {
                    self.stopDisplayLink()
                    self.readyFrames.removeAll()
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
        readyFrames.removeAll()
        latestRequestIsScheduled = false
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
        presentationDrive.redraw(from: -.infinity)
    }

    /// Applied to the renderers in place; the next frame is drawn with it.
    func setDialogueFontScale(_ scale: Double?) {
        guard dialogueFontScale != scale else { return }
        dialogueFontScale = scale
        renderer?.setDialogueFontScale(scale)
        preparedRenderer?.setDialogueFontScale(scale)
        presentationDrive.redraw(from: -.infinity)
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
            dialogueFontScale: dialogueFontScale,
            gpuFrames: ASSGPUContext.ready != nil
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
        stopDrivingPresentation()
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
        readyFrames.removeAll()
        // A new renderer gets the whole script once (`flushIfDue`), then later lines appended.
        hasLoadedInitialTrack = false
        loadedEventCount = 0
        if !offered.isEmpty {
            pendingReload = true
        }
        self.renderer = renderer
        updateVideoClock()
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
        stopDrivingPresentation()
        displayLink?.invalidate()
        displayLink = nil
    }

    /// Tells the presentation thread the video's clock, which the video-timed output shows frames
    /// by, and whose frames they are: the software route's, or on AVPlayer's the ones the engine
    /// muxed. A stream AVPlayer opens itself, and a live one, whose item starts at a time of its
    /// own, gives no frame times.
    private func updateVideoClock() {
        if let timebase = player.softwarePresentationTimebase {
            presentationDrive.setVideoClock(timebase, lead: displayLead)
        } else {
            let knowsFrames = player.videoRoute == .loopback && !player.isLive
            presentationDrive.setVideoClock(
                player.currentAVPlayer?.currentItem?.timebase,
                lead: displayLead,
                frames: knowsFrames ? .item(player.presentationAxisMap) : .refreshes
            )
        }
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        updateVideoClock()
        guard player.state == .playing else {
            stopDrivingPresentation()
            return
        }
        flushIfDue()
        swapPreparedRendererIfDue()
        if drivePresentationIfPossible() { return }
        let targetTime = currentPlaybackTime(
            targetTimestamp: Self.sampleTime(ofRefreshAt: link.targetTimestamp, refresh: Self.refreshInterval(of: link))
        ) - subtitleDelaySeconds
        guard canDrawAhead else {
            readyFrames.removeAll()
            requestRender(at: targetTime)
            return
        }
        presentDueFrames(at: targetTime)
        requestFrameAhead()
    }

    /// Hands the frames to the presentation thread while they are drawn ahead and a Metal
    /// presenter shows this renderer: it draws one for each refresh and shows it there, so a busy
    /// main thread holds none of them. The plan carries what the thread needs for the time of a
    /// refresh (the timebase, the display lead, the delay), renewed on each refresh here. True
    /// while the thread draws.
    private func drivePresentationIfPossible() -> Bool {
        guard canDrive, let renderer,
              presentationDrive.hasPresenter(for: ObjectIdentifier(renderer)) else {
            stopDrivingPresentation()
            return false
        }
        let rendererID = ObjectIdentifier(renderer)
        let lead = displayLead
        if let timebase = player.softwarePresentationTimebase {
            presentationDrive.setPlan(
                rendererID: rendererID, timebase: timebase, shift: lead - subtitleDelaySeconds, lead: lead,
                delay: subtitleDelaySeconds
            )
        } else if let timebase = player.currentAVPlayer?.currentItem?.timebase,
                  let itemTime = Self.timebaseTime(timebase, atHostTime: CACurrentMediaTime()) {
            presentationDrive.setPlan(
                rendererID: rendererID,
                timebase: timebase,
                shift: sourceTime(forItemSeconds: itemTime) - itemTime + lead - subtitleDelaySeconds,
                lead: lead,
                delay: subtitleDelaySeconds
            )
        } else {
            stopDrivingPresentation()
            return false
        }
        if !isDrivingPresentation {
            isDrivingPresentation = true
            readyFrames.removeAll()
            // What shows is the thread's now.
            resetPublishedSnapshot()
        }
        return true
    }

    /// Frames come from here again (before a reload, a skip, a pause or a new renderer).
    private func stopDrivingPresentation() {
        presentationDrive.clear()
        isDrivingPresentation = false
    }

    /// Frames are drawn ahead while playing, except during a reload (it has its own passes) and
    /// while the picture settles after a skip (`settledOffset` corrects those times).
    private var canDrawAhead: Bool {
        canPlayAhead && !isSettlingJump
    }

    /// The presentation thread need not wait for the picture to settle where the video has a clock:
    /// its frames carry the times of the video's and follow that clock, right after a skip too.
    /// Drawn here meanwhile, a sign that changes every frame blinked for that second and a half.
    private var canDrive: Bool {
        canPlayAhead && (!isSettlingJump || presentationDrive.currentVideoClock != nil)
    }

    private var canPlayAhead: Bool {
        displayLink != nil
            && player.state == .playing
            && reloadInFlightRevision == nil
    }

    /// Asks for the frame of the refresh it will be ready for: the render takes `renderCost`,
    /// and a frame ready between two refreshes shows on the later one.
    private func requestFrameAhead() {
        // The presentation thread draws every refresh, so it shows any change on the next one.
        if isDrivingPresentation, canDrive { return }
        guard canDrawAhead, let link = displayLink else {
            requestRender(at: currentPlaybackTime() - subtitleDelaySeconds)
            return
        }
        let refresh = Self.refreshInterval(of: link)
        let nextRefresh = Self.upcomingRefresh(
            target: link.targetTimestamp, refresh: refresh, now: CACurrentMediaTime()
        )
        let showAt = nextRefresh + Self.presentationLead(renderCost: renderCost, refresh: refresh)
        requestRender(
            at: currentPlaybackTime(targetTimestamp: Self.sampleTime(ofRefreshAt: showAt, refresh: refresh))
                - subtitleDelaySeconds,
            scheduled: true
        )
    }

    /// The media time of the next screen refresh, the one a frame shown now appears on, as its
    /// subtitles are drawn for it (`sampleTime`).
    private func nextRefreshTime() -> TimeInterval {
        let target = displayLink.map {
            let refresh = Self.refreshInterval(of: $0)
            return Self.sampleTime(
                ofRefreshAt: Self.upcomingRefresh(target: $0.targetTimestamp, refresh: refresh, now: CACurrentMediaTime()),
                refresh: refresh
            )
        }
        return currentPlaybackTime(targetTimestamp: target) - subtitleDelaySeconds
    }

    /// The host time a refresh's subtitles are drawn for: the middle of the time that refresh is
    /// on screen, not its start. The video changes on the refresh nearest its frame's time, so a
    /// frame time just after a refresh's start was already on screen there while subtitles drawn
    /// for the start still showed the line before it. On an Apple TV at 50 Hz with 25 fps video,
    /// every sign then stepped one refresh (20 ms) after the video for a whole playback, which
    /// read as the signs shaking against what they follow.
    nonisolated static func sampleTime(ofRefreshAt timestamp: CFTimeInterval, refresh: CFTimeInterval) -> CFTimeInterval {
        guard timestamp.isFinite, refresh.isFinite, refresh > 0 else { return timestamp }
        return timestamp + refresh / 2
    }

    /// The display link's last target, or the refresh after it on the same grid once that has
    /// passed (a request between two display link calls), so frames are drawn for refresh times.
    nonisolated static func upcomingRefresh(
        target: CFTimeInterval,
        refresh: CFTimeInterval,
        now: CFTimeInterval
    ) -> CFTimeInterval {
        guard target.isFinite, refresh.isFinite, refresh > 0, now.isFinite else { return now }
        guard now > target else { return target }
        return target + ((now - target) / refresh).rounded(.up) * refresh
    }

    nonisolated static func refreshInterval(of link: CADisplayLink) -> CFTimeInterval {
        let measured = link.targetTimestamp - link.timestamp
        let interval = measured.isFinite && measured > 0 ? measured : link.duration
        return interval.isFinite && interval > 0 ? min(max(interval, 1.0 / 240), 1.0 / 20) : 1.0 / 60
    }

    /// How far past the next refresh to draw: whole refreshes covering the render's cost and a
    /// little for the hop to the main thread, at least two. With one, a quick render that came
    /// back a little late (a new line's glyphs, a busy main thread) missed its refresh and its
    /// sign showed a refresh late; a frame drawn early only waits in `readyFrames`.
    nonisolated static func presentationLead(renderCost: CFTimeInterval, refresh: CFTimeInterval) -> CFTimeInterval {
        let refresh = refresh.isFinite && refresh > 0 ? refresh : 1.0 / 60
        let cost = renderCost.isFinite ? min(max(renderCost, 0), 0.3) : 0
        let refreshes = max(2, ((cost * 1.25 + 0.004) / refresh).rounded(.up))
        return refreshes * refresh
    }

    /// The last of `offsets` (in time order) due by `displayTime`: a frame drawn for a refresh
    /// shows on it, and a late one at once.
    nonisolated static func dueFrameIndex(
        offsets: [TimeInterval],
        displayTime: TimeInterval,
        tolerance: TimeInterval
    ) -> Int? {
        offsets.lastIndex { $0 <= displayTime + tolerance }
    }

    /// Whether the picture on screen goes although no newer frame is ready: after a skip, or when
    /// no line shows at `displayTime` any more. A line that ended while others still show stays
    /// drawn until the next frame (a refresh or so), instead of all lines blinking off meanwhile.
    nonisolated static func shouldClearWithoutReplacement(
        published: RenderTarget,
        playbackRevision: Int,
        displayTime: TimeInterval,
        identityAtDisplayTime: () -> [String]
    ) -> Bool {
        guard published.playbackRevision == playbackRevision else { return true }
        if published.validity.contains(displayTime) { return false }
        return identityAtDisplayTime().isEmpty
    }

    /// Shows the newest ready frame due by `displayTime`, or clears an expired picture with
    /// nothing to follow it.
    private func presentDueFrames(at displayTime: TimeInterval) {
        guard reloadInFlightRevision == nil, !isDrivingPresentation, let renderer else { return }
        let rendererID = ObjectIdentifier(renderer)
        readyFrames = readyFrames.compactMap { frame in
            guard frame.target.rendererID == rendererID,
                  frame.target.rendererGeneration == generation,
                  frame.target.playbackRevision == playbackRevision else { return nil }
            return onCurrentTimeline(frame.target).map { (frame.snapshot, $0) }
        }
        let tolerance = displayLink.map { Self.refreshInterval(of: $0) / 2 } ?? 0.008
        if let index = Self.dueFrameIndex(
            offsets: readyFrames.map(\.target.offset),
            displayTime: displayTime,
            tolerance: tolerance
        ) {
            let due = readyFrames[index]
            readyFrames.removeFirst(index + 1)
            rememberPublishedSnapshot(due.snapshot, target: due.target)
            reloadSignal.send(.frameRendered(due.snapshot))
            return
        }
        guard let published = lastPublishedSnapshot,
              published.image != nil,
              let publishedTarget = lastPublishedTarget,
              publishedTarget.rendererID == rendererID,
              Self.shouldClearWithoutReplacement(
                  published: publishedTarget,
                  playbackRevision: playbackRevision,
                  displayTime: displayTime,
                  identityAtDisplayTime: {
                      Self.dialogueIdentityState(in: self.events.prefix(self.timelineEventCount), at: displayTime).identity
                  }
              ) else { return }
        let target = renderTarget(at: displayTime, for: renderer)
        let cleared = ASSRenderSnapshot(
            offset: displayTime,
            image: nil,
            dialogueIdentity: target.identity,
            rendererGeneration: target.rendererGeneration,
            rendererID: target.rendererID
        )
        rememberPublishedSnapshot(cleared, target: target)
        reloadSignal.send(.frameRendered(cleared))
    }

    /// A frame drawn before lines were added still holds if the lines active at its time are
    /// the same (new lines nearly always start later). It comes back restamped with the current
    /// timeline, so the check runs once per frame rather than on every refresh it waits for.
    private func onCurrentTimeline(_ target: RenderTarget) -> RenderTarget? {
        if target.timelineRevision == timelineRevision { return target }
        let state = Self.dialogueIdentityState(in: events.prefix(timelineEventCount), at: target.offset)
        guard state.identity == target.identity else { return nil }
        return RenderTarget(
            offset: target.offset,
            identity: target.identity,
            validity: state.validity,
            rendererGeneration: target.rendererGeneration,
            rendererID: target.rendererID,
            timelineRevision: timelineRevision,
            playbackRevision: target.playbackRevision
        )
    }

    /// A frame drawn ahead waits for its refresh; one that came late shows at once.
    private func acceptFrameDrawnAhead(_ snapshot: ASSRenderSnapshot, target: RenderTarget) {
        guard canDrawAhead,
              !isDrivingPresentation,
              let renderer,
              target.rendererID == ObjectIdentifier(renderer),
              target.rendererGeneration == generation,
              target.playbackRevision == playbackRevision else { return }
        readyFrames.removeAll { $0.target.offset >= target.offset }
        readyFrames.append((snapshot, target))
        if readyFrames.count > 8 { readyFrames.removeFirst(readyFrames.count - 8) }
        presentDueFrames(at: nextRefreshTime())
    }

    private func noteRenderCost(_ seconds: CFTimeInterval) {
        guard seconds.isFinite, seconds >= 0 else { return }
        let refresh = displayLink.map { Self.refreshInterval(of: $0) } ?? 1.0 / 60
        renderCost = Self.nextRenderCost(current: renderCost, measured: seconds, refresh: refresh)
    }

    /// The cost to plan the next frame with. It rises by at most one refresh per render and falls
    /// slowly. A render is timed until its frame is back on the main thread, so a stall there (the
    /// player's periodic progress save holds it 0.1 to 0.2 s on an Apple TV) reads as one slow
    /// render. Taken whole, it drew the next frame that far ahead, and the picture held for every
    /// refresh in between: a 0.2 s stall froze the signs for 0.3 s.
    nonisolated static func nextRenderCost(
        current: CFTimeInterval,
        measured: CFTimeInterval,
        refresh: CFTimeInterval
    ) -> CFTimeInterval {
        let refresh = refresh.isFinite && refresh > 0 ? refresh : 1.0 / 60
        let current = current.isFinite && current >= 0 ? current : 0
        guard measured.isFinite, measured >= 0 else { return current }
        if measured >= current { return min(measured, current + refresh) }
        return current * 0.9 + measured * 0.1
    }

    /// Evaluates the media time at the display link's host-time target. The software path's
    /// presentation timebase is already on the subtitle source axis; AVPlayer's item timebase
    /// is mapped back through the engine's presentation-axis map.
    private func currentPlaybackTime(targetTimestamp: CFTimeInterval? = nil) -> Double {
        let now = CACurrentMediaTime()
        let targetHostTime = targetTimestamp.flatMap { $0.isFinite ? $0 : nil } ?? now
        let displayLead = self.displayLead

        if let timebase = player.softwarePresentationTimebase,
           let sourceTime = Self.timebaseTime(timebase, atHostTime: targetHostTime) {
            return sourceTime + displayLead
        }

        if let avPlayer = player.currentAVPlayer {
            if let timebase = avPlayer.currentItem?.timebase,
               let itemTime = Self.timebaseTime(timebase, atHostTime: targetHostTime) {
                return sourceTime(forItemSeconds: itemTime) + displayLead
            }

            let t = avPlayer.currentTime()
            if t.isValid && !t.isIndefinite && t.seconds.isFinite && t.seconds >= 0 {
                let rate = player.state == .playing ? Double(avPlayer.rate) : 0
                let itemTime = targetTimestamp == nil
                    ? t.seconds
                    : Self.timeAtTarget(currentTime: t.seconds, rate: rate, now: now, target: targetHostTime)
                return sourceTime(forItemSeconds: itemTime) + displayLead
            }
        }

        let elapsed = targetHostTime - lastSourceTimeWallClock
        let canAdvance = player.state == .playing && player.sourceTimeFollowsPicture
        let runningElapsed = canAdvance && elapsed >= 0 && elapsed < 0.5 ? elapsed : 0
        return lastSourceTime + runningElapsed + displayLead
    }

    /// The video's lead over the clock on this display (`videoDisplayLead`).
    private var displayLead: Double {
        Self.videoDisplayLead(calibratedLatency: UIScreen.main.calibratedLatency)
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

    /// How far ahead of the clock AVFoundation shows the video. With a display latency known to the
    /// system (`UIScreen.calibratedLatency`), each frame is presented that much early so it reaches
    /// the panel with its sound, and the composed picture shows the frame for clock + latency. The
    /// subtitle layer is drawn for the clock and gets no such correction. On an Apple TV 4K (3rd
    /// generation) the libass signs trailed the picture by 80 ms (two frames), paused too, on the
    /// software and the native route alike. MPVKit draws picture and subtitles into one image.
    nonisolated static func videoDisplayLead(calibratedLatency: CFTimeInterval) -> Double {
        guard calibratedLatency.isFinite, calibratedLatency > 0 else { return 0 }
        return min(calibratedLatency, 0.5)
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

    /// Frames on either side of a skip carry different playback revisions, so neither rule here
    /// takes one for the other. After the skip the new revision's frames follow each other as in
    /// play: treating the whole settle as a seek cleared the subtitles at every change for 1.5 s,
    /// a blank refresh or two until the next frame came back.
    nonisolated static func renderTransitionDecision(
        from snapshot: RenderTarget,
        to latest: RenderTarget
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
        replacement: RenderTarget?
    ) -> Bool {
        if published.playbackRevision != latest.playbackRevision {
            // A skip. The picture has already moved by the time it is seen here (the engine's
            // time follows the frame on screen), so clearing first only put a blank of a refresh
            // or a few between the old subtitles and the new: the old frame stays until the
            // first one drawn after the skip replaces it.
            guard let replacement else { return true }
            return replacement.playbackRevision != latest.playbackRevision
                || replacement.rendererID != latest.rendererID
                || replacement.rendererGeneration != latest.rendererGeneration
        }
        if published.identity == latest.identity {
            return false
        }
        let publishedEvents = Set(published.identity)
        let latestEvents = Set(latest.identity)
        if !publishedEvents.isEmpty,
           publishedEvents.isSubset(of: latestEvents) {
            return false
        }
        if renderTransitionDecision(from: published, to: latest) != .stale {
            return false
        }
        // The engine's clock starts a little before the picture a skip shows (a quarter of a
        // second on the test file) and so steps back once playback resumes: the frame drawn for
        // the waiting picture stays until the one for the earlier time is drawn, as across the
        // skip itself, instead of a blank in between.
        if !latestEvents.isEmpty,
           latest.offset < published.offset,
           published.offset - latest.offset <= clockStepBackHoldSeconds,
           let replacement,
           replacement.playbackRevision == latest.playbackRevision,
           replacement.rendererID == latest.rendererID,
           replacement.rendererGeneration == latest.rendererGeneration,
           renderTransitionDecision(from: replacement, to: latest) == .current {
            return false
        }
        // A gap or a pure removal (for example a sign ending over dialogue) must clear now.
        guard !publishedEvents.isEmpty,
              !latestEvents.isEmpty,
              !latestEvents.isSubset(of: publishedEvents),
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
              renderTransitionDecision(from: replacement, to: latest) != .stale else {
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
        isRequiredReloadRender: Bool = false,
        scheduled: Bool = false
    ) {
        guard let renderer else { return }
        // While playing, frames are drawn ahead for every refresh; any other ordinary request
        // (new lines, a lift, a font scale) is drawn by the next of them.
        if !scheduled, reloadRevision == nil, !isRequiredReloadRender,
           canDrawAhead || (isDrivingPresentation && canDrive) {
            requestFrameAhead()
            return
        }
        let offset = settledOffset(requestedOffset)
        let target = renderTarget(at: offset, for: renderer)
        latestRequestedTarget = target
        latestRequestIsScheduled = scheduled
        if isRendering {
            if let pendingRender {
                let revision = reloadRevision ?? pendingRender.reloadRevision
                let required = pendingRender.isRequiredReloadRender || isRequiredReloadRender
                self.pendingRender = (offset, revision, required, scheduled && revision == nil && !required)
            } else if isRequiredReloadRender {
                self.pendingRender = (offset, reloadRevision, true, false)
            } else {
                self.pendingRender = (offset, nil, false, scheduled)
            }
            if !scheduled { invalidatePublishedFrameIfNeeded(for: target) }
            return
        }

        isRendering = true
        pendingRender = nil
        inFlightTarget = target
        // Checked once this frame is on its way, so a sign it directly follows stays until it
        // comes instead of a blank in between. A frame drawn ahead is for a later refresh; what
        // is on screen now is `presentDueFrames`'s.
        if !scheduled { invalidatePublishedFrameIfNeeded(for: target) }
        let captureGeneration = generation
        let captureRendererID = ObjectIdentifier(renderer)
        let requestedAt = CACurrentMediaTime()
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
                if scheduled, reloadRevision == nil, !isRequiredReloadRender {
                    self.noteRenderCost(CACurrentMediaTime() - requestedAt)
                    self.acceptFrameDrawnAhead(snapshot, target: target)
                    self.startPendingRender()
                    self.flushIfDue()
                    return
                }
                let latestTarget = self.latestRequestedTarget ?? target
                let transition = Self.renderTransitionDecision(from: target, to: latestTarget)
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
                            true,
                            false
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
                          !isRequiredReloadRender, !self.isDrivingPresentation {
                    if canPublishSnapshot {
                        self.rememberPublishedSnapshot(snapshot, target: target)
                        self.reloadSignal.send(.frameRendered(snapshot))
                    } else if !self.latestRequestIsScheduled {
                        self.invalidatePublishedFrameIfNeeded(for: latestTarget)
                    }
                }
                self.startPendingRender()
                self.flushIfDue()
            }
        }
    }

    /// The request that waited for the frame in flight; one drawn ahead is asked for afresh,
    /// for the refresh it can now be ready for.
    private func startPendingRender() {
        guard let next = pendingRender else { return }
        pendingRender = nil
        if next.scheduled {
            requestFrameAhead()
        } else {
            requestRender(
                at: next.offset,
                reloadRevision: next.reloadRevision,
                isRequiredReloadRender: next.isRequiredReloadRender
            )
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
        // A frame still in flight from before a skip is no replacement; the one queued after it is.
        let current = inFlightTarget.flatMap { $0.playbackRevision == target.playbackRevision ? $0 : nil }
        let replacement = current ?? queuedReplacement ?? inFlightTarget
        guard Self.shouldClearVisibleFrame(
            from: publishedTarget,
            to: target,
            replacement: replacement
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
            pendingRender = (offset, pending.reloadRevision, true, false)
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
        stopDrivingPresentation()
        readyFrames.removeAll()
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
        let start = events[loadedEventCount...].map(\.start).min() ?? 0
        loadedEventCount = events.count
        timelineEventCount = events.count
        timelineRevision &+= 1
        resetSnapshotCache()
        renderer.appendEvents(lines)
        presentationDrive.redraw(from: start)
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
        let clock = lastSourceTime + running + displayLead - subtitleDelaySeconds
        let forward = jump.to > jump.from
        guard forward ? offset < clock - 0.5 : offset > clock + 0.5 else { return offset }
        return clock
    }

    private func recordJump(from: Double, to: Double) {
        stopDrivingPresentation()
        lastJump = (from, to, CACurrentMediaTime())
        playbackRevision &+= 1
        readyFrames.removeAll()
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

