import Foundation
import CoreGraphics
import AVFoundation

extension AetherEngine {
    /// One frame and its capture-time provenance for analysis surfaces.
    public struct VideoFrameAnalysisCapture: @unchecked Sendable {
        public let image: CGImage?
        /// The engine's requested source timestamp sampled before any asynchronous capture/decode.
        public let sourceTime: Double
        /// Immutable route, source format/profile, target, result reason, and per-frame metadata.
        public let diagnostics: String

        public init(image: CGImage?, sourceTime: Double, diagnostics: String) {
            self.image = image
            self.sourceTime = sourceTime
            self.diagnostics = diagnostics
        }
    }
}

/// Thread-safe mirror of the active session's starvation inputs for extractor yield closures,
/// which run on the extractor's decode queue off the main actor. MainActor writes (load / stop /
/// telemetry tick), off-main reads. The session reference stays weak so a dangling extractor
/// from a previous session can never gate or retain a torn-down pipeline.
final class ExtractorYieldState: @unchecked Sendable {
    private let lock = NSLock()
    /// A pipeline is playing and stills must defer to it. Set on every playback path; before
    /// Sodalite#118 only the loopback session set it, so a transcode or software session had no gate.
    private var _active = false
    private weak var _session: HLSVideoEngine?
    /// Consecutive 1 Hz ticks with a healthy pipeline; any thin or unknown tick resets the run.
    /// Hysteresis against post-load buffer spikes (#93 startup).
    private var _consecutiveHealthyTicks = 0

    func activate(session: HLSVideoEngine) {
        lock.lock()
        _active = true
        _session = session
        _consecutiveHealthyTicks = 0
        lock.unlock()
    }

    /// Remote HLS and the software host: no producer session to ask about restarts, only ticks.
    func activatePipeline() {
        lock.lock()
        _active = true
        _session = nil
        _consecutiveHealthyTicks = 0
        lock.unlock()
    }

    func deactivate() {
        lock.lock()
        _active = false
        _session = nil
        _consecutiveHealthyTicks = 0
        lock.unlock()
    }

    func recordTick(healthy: Bool) {
        lock.lock()
        _consecutiveHealthyTicks = healthy ? _consecutiveHealthyTicks + 1 : 0
        lock.unlock()
    }

    /// The native paths' tick: AVPlayer's forward buffer against the floor. nil (unknown) is unhealthy.
    func setForwardBuffer(_ seconds: Double?) {
        recordTick(healthy: (seconds ?? -1) >= FrameExtractor.yieldMinForwardBufferSeconds)
    }

    /// The reader runway a playing software session needs before stills may use the link: the decoded
    /// cushion is a fraction of a second and only empties once the stall has happened, so the bytes
    /// fetched ahead of the demuxer are the early warning on a thin line.
    static let softwareMinimumReaderRunwayBytes = 4 * 1_048_576

    /// A software tick's verdict; nil leaves the healthy run as it is.
    func recordSoftwareTick(_ healthy: Bool?) {
        guard let healthy else { return }
        recordTick(healthy: healthy)
    }

    /// The software path has no forward buffer in seconds (the pump is renderer-back-pressured). A
    /// paused pipeline cannot starve; after a paused seek it holds one frame and a zero cushion, and
    /// gating on that cost every scrub preview until play. A playing one is healthy while its cushion
    /// is not empty, its reader runway (when it has a reader) is deep enough, and it is not rebuffering.
    /// A seek or a load gives no verdict: resetting the run there held every preview back for three
    /// seconds after each seek. Live is not held to the runway, because near the edge the reader only
    /// has what the origin sent so far, a few MB at most, and every DVR preview would stand back.
    static func softwareTickVerdict(state: PlaybackState, isLive: Bool, isRebuffering: Bool,
                                    displayCushionSeconds: Double?, readerWindowAheadBytes: Int?) -> Bool? {
        guard !isRebuffering else { return false }
        switch state {
        case .paused: return true
        case .seeking, .loading: return nil
        case .playing: break
        default: return false
        }
        guard (displayCushionSeconds ?? 0) > 0 else { return false }
        if isLive { return true }
        return (readerWindowAheadBytes ?? Int.max) >= softwareMinimumReaderRunwayBytes
    }

    /// Session returned outside the lock so its own lock-guarded accessors are never
    /// nested under this one.
    func snapshot() -> (active: Bool, session: HLSVideoEngine?, consecutiveHealthyTicks: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (_active, _session, _consecutiveHealthyTicks)
    }

    func shouldYieldNow() -> Bool {
        let snap = snapshot()
        guard snap.active else { return false }
        return FrameExtractor.shouldYield(
            restartInFlight: snap.session?.restartInFlight ?? false,
            consecutiveHealthyTicks: snap.consecutiveHealthyTicks
        )
    }
}

extension AetherEngine {
    /// Vends a `FrameExtractor` for the currently loaded source, or nil if nothing
    /// loaded. URL sources use URL + HTTP headers; custom IOReader sources use an
    /// independent reader clone (nil when the reader is forward-only / one-shot).
    /// Caller owns the extractor's lifecycle (engine does not retain it); call
    /// shutdown() for prompt teardown, else the idle-close timer cleans up.
    /// Session-coupled: elective thumbnail decodes yield while the playback pipeline
    /// is starved (#93 startup). For arbitrary items with no active session (Recents),
    /// construct FrameExtractor(url:httpHeaders:) directly.
    public func makeFrameExtractor() -> FrameExtractor? {
        if isCustomSource {
            // Scrub preview runs a second demuxer concurrently with playback, so it
            // needs an independent reader; nil (scrub skipped) if the source can't clone.
            guard let clone = customReader?.makeIndependentReader() else { return nil }
            // The selected disc title applies here too (AE#1170): a disc folder or a custom ISO
            // reader is recognized like a URL image, and without the id the stills came from the
            // main title whatever was playing.
            return FrameExtractor(reader: clone, formatHint: customFormatHint,
                                  selectTitleID: activeDiscTitleID,
                                  decryption: loadedOptions.decryption,
                                  yieldWhile: sessionYieldSignal())
        }
        guard let url = loadedURL else { return nil }
        // For a disc image, pin the extractor to the currently-selected title so stills follow the
        // title switch instead of always decoding the default one (AE#105). The host rebuilds the
        // extractor when the disc title changes.
        return FrameExtractor(url: url, requestHeaderStore: sessionRequestHeaders,
                              selectTitleID: activeDiscTitleID,
                              discImageHint: loadedOptions.discImageHint,
                              decryption: loadedOptions.decryption,
                              sourceByteStore: sourceByteStore,
                              yieldWhile: sessionYieldSignal())
    }

    /// Session-coupled extractor over a HOST-chosen URL: stills often come from the original
    /// file even while playback runs a different representation (e.g. a transcode), so the
    /// extraction URL cannot be derived from the loaded one. The yield coupling is the same
    /// as `makeFrameExtractor()`: the extractor's link traffic defers to a starved pipeline.
    ///
    /// While `url` and `httpHeaders` are the ones the session loaded with, the extractor reads the bytes
    /// that session shares (`LoadOptions.sharesSourceBytes`), also when it was built before the load.
    /// On a one-request origin it does not, and sends its own requests.
    public func makeFrameExtractor(url: URL, httpHeaders: [String: String] = [:]) -> FrameExtractor {
        FrameExtractor(url: url, httpHeaders: httpHeaders, sessionByteStores: sessionByteStores,
                       yieldWhile: sessionYieldSignal())
    }

    /// Starvation signal for session-coupled extractors. Reads live state at call time (the
    /// host may build the extractor before the session finishes wiring); no active pipeline
    /// means no gate.
    private func sessionYieldSignal() -> (@Sendable () -> Bool) {
        let state = extractorYieldState
        return { state.shouldYieldNow() }
    }

    /// Thread-safe playback-priority gate for an external scene-analysis extractor. It uses the same
    /// weak session snapshot and starvation hysteresis as the engine's own still extractors.
    /// A yield stays latched for this request, even if playback recovers during decoder teardown.
    public func frameAnalysisYieldSignal() -> @Sendable () -> Bool {
        let sourceShouldYield = sessionYieldSignal()
        let observedYield = ProbeCancellation()
        return {
            if sourceShouldYield() { observedYield.cancel() }
            return observedYield.isCancelled
        }
    }

    /// Captures the currently displayed video frame directly from the active playback pipeline.
    /// Operates directly on the decoded CVPixelBuffer in presentation memory.
    ///
    /// Guarantees:
    /// - 0 additional HTTP range requests
    /// - 0 secondary demuxers
    /// - 0 secondary video decoders
    public func captureCurrentVideoFrame(maxWidth: Int = 320) -> CGImage? {
        if let softwareHost {
            return softwareHost.captureCurrentFrame(maxWidth: maxWidth)
        }
        if let nativeHost {
            return nativeHost.captureCurrentFrame(maxWidth: maxWidth)
        }
        return nil
    }

    /// Captures a frame and records the source timestamp and exact conversion path used.
    /// Native P5/P10 sources are decoded only from the currently resident segment and reshaped
    /// through their RPU; a cache miss never falls back to AVPlayer's IPT-PQ base-layer output.
    public func captureVideoFrameForAnalysis(maxWidth: Int = 960) async -> VideoFrameAnalysisCapture {
        let generation = loadGeneration
        let requestedSourceTime = sourceTime
        let sourceFormat = sourceVideoFormat
        let sourceProfile = sourceDVProfile
        let sourceCompatibilityID = sourceDVBLCompatID
        let effectiveFormat = effectiveVideoFormat
        let native = nativeHost
        let software = softwareHost
        let session = nativeVideoSession
        let nativeSessionID = native?.sessionID
        let width = min(1920, max(1, maxWidth))
        let cpuReshapeWidth = min(960, width)
        let route = Self.videoFrameAnalysisRoute(
            sourceVideoFormat: sourceFormat,
            sourceDVProfile: sourceProfile,
            sourceDVBLCompatID: sourceCompatibilityID,
            effectiveVideoFormat: effectiveFormat,
            hasSoftwareHost: software != nil)

        func result(image: CGImage? = nil, reason: String, detail: String? = nil,
                    sourceTime resultSourceTime: Double? = nil) -> VideoFrameAnalysisCapture {
            let profile = sourceProfile.map(String.init) ?? "none"
            let compatibilityID = sourceCompatibilityID.map(String.init) ?? "none"
            let capturedTime = resultSourceTime ?? requestedSourceTime
            let target = String(format: "%.3f", capturedTime)
            let suffix = detail.map { " \($0)" } ?? ""
            return VideoFrameAnalysisCapture(
                image: image,
                sourceTime: capturedTime,
                diagnostics: "route=\(route) sourceFormat=\(sourceFormat) sourceDVProfile=\(profile) "
                    + "sourceDVBLCompatID=\(compatibilityID) effectiveFormat=\(effectiveFormat) "
                    + "loadGeneration=\(generation) targetTime=\(target) "
                    + "reason=\(reason)\(suffix)")
        }

        func requestIsCurrent() -> Bool {
            !Task.isCancelled
                && loadGeneration == generation
                && nativeHost === native
                && softwareHost === software
                && nativeVideoSession === session
                && native?.sessionID == nativeSessionID
        }

        guard !Task.isCancelled else { return result(reason: "cancelled-before-capture") }

        if let software {
            let image = software.captureCurrentFrame(maxWidth: width)
            guard requestIsCurrent() else { return result(reason: "cancelled-or-superseded") }
            return result(image: image, reason: image == nil ? "software-frame-unavailable" : "ok")
        }

        guard let native else { return result(reason: "native-host-unavailable") }
        if route == "resident-dovi-rpu" {
            guard OptionalComponent.dolbyVisionStillReshaping.isBuiltIn else {
                return result(reason: "dv-reshaping-unavailable")
            }
            guard !isLive else { return result(reason: "live-resident-segment-unsupported") }
            guard let session else { return result(reason: "native-session-unavailable") }
            let itemSeconds = native.avPlayer.currentTime().seconds
            guard itemSeconds.isFinite else { return result(reason: "native-item-time-unavailable") }
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            let shouldYield = frameAnalysisYieldSignal()
            guard !shouldYield() else { return result(reason: "playback-priority-yield") }

            let source = await BlockingWork.detached(priority: .userInitiated) { [session] in
                session.scrubThumbnailSource(atSeconds: itemSeconds)
            }.value
            guard requestIsCurrent() else { return result(reason: "cancelled-or-superseded") }
            guard let source else { return result(reason: "resident-segment-cache-miss") }
            guard !shouldYield() else {
                return result(reason: "playback-priority-yield", detail: "segment=\(source.segmentIndex)")
            }

            let reader = await BlockingWork.detached(priority: .userInitiated) { [source] in
                source.makeReader()
            }.value
            guard let reader else {
                return result(reason: "resident-segment-read-failed", detail: "segment=\(source.segmentIndex)")
            }
            guard requestIsCurrent() else {
                reader.close()
                return result(reason: "cancelled-or-superseded")
            }
            guard !shouldYield() else {
                reader.close()
                return result(reason: "playback-priority-yield", detail: "segment=\(source.segmentIndex)")
            }

            let firstFrameOffset = max(0, itemSeconds - source.startSeconds)
            guard firstFrameOffset.isFinite else {
                reader.close()
                return result(reason: "resident-segment-offset-invalid")
            }
            let remaining = Self.seconds(until: deadline)
            guard remaining > 0 else {
                reader.close()
                return result(reason: "resident-decode-budget-expired")
            }
            let limits = ProbeLimits(
                maxInputBytes: 64 * 1_024 * 1_024,
                maxPackets: 4_096,
                maxPacketBytes: 16 * 1_024 * 1_024,
                timeBudget: remaining)
            let extractor = FrameExtractor(reader: reader, formatHint: "mp4",
                                           allowsHardwareDecode: true, yieldWhile: shouldYield)
            let cancellation = ProbeCancellation()
            let still = await extractor.boundedSnapshot(
                at: 0,
                maxSize: CGSize(width: cpuReshapeWidth, height: cpuReshapeWidth),
                limits: limits,
                cancellation: cancellation,
                firstFrameOffset: firstFrameOffset,
                requiredDolbyVisionReshaping: true)
            let decodeUnsupported = await extractor.isDecodeUnsupported
            await extractor.shutdown()
            guard requestIsCurrent() else { return result(reason: "cancelled-or-superseded") }
            let yieldedAfterDecode = shouldYield()
            guard let still else {
                let reason: String
                if Task.isCancelled {
                    reason = "cancelled"
                } else if yieldedAfterDecode {
                    reason = "playback-priority-yield"
                } else if decodeUnsupported && (sourceVideoWidth > 1920 || sourceVideoHeight > 1080) {
                    reason = "software-4k-dv-unsupported"
                } else {
                    reason = "resident-dv-decode-failed-or-budget-expired"
                }
                return result(reason: reason,
                              detail: "segment=\(source.segmentIndex) firstFrameOffset=\(String(format: "%.3f", firstFrameOffset))")
            }
            guard !yieldedAfterDecode else {
                return result(reason: "playback-priority-yield",
                              detail: "segment=\(source.segmentIndex) firstFrameOffset=\(String(format: "%.3f", firstFrameOffset))")
            }
            return result(
                image: still.image,
                reason: "ok",
                detail: "segment=\(source.segmentIndex) firstFrameOffset=\(String(format: "%.3f", firstFrameOffset)) "
                    + "decodedPTS=\(still.actualSeconds.map { String(format: "%.3f", $0) } ?? "unknown")")
        }

        if sourceVideoFormat == .dolbyVision,
           !NativeVideoOutputPolicy.allowsNativeVideoOutput(
               sourceVideoFormat: sourceVideoFormat,
               dolbyVisionProfile: sourceDVProfile,
               baseLayerCompatibilityID: sourceDVBLCompatID
           ) {
            // Keep native output off DV5, unknown DV profiles, and DV10 without a compatible
            // base layer; the resident RPU path remains available for those sources.
            return result(reason: "dv-native-output-unsupported")
        }

        let requestedPixelFormat = native.sessionContract.videoFrameCapturePixelFormat
        var pixelBuffer = await native.captureDisplayedFrame(pixelFormat: requestedPixelFormat)
        guard requestIsCurrent() else { return result(reason: "cancelled-or-superseded") }
        if pixelBuffer == nil {
            pixelBuffer = await native.captureDisplayedFrame()
            guard requestIsCurrent() else { return result(reason: "cancelled-or-superseded") }
        }
        guard let pixelBuffer else {
            if native.sessionContract.allowsVideoFrameCapture,
               let fallbackImage = native.captureCurrentFrame(maxWidth: width) {
                let capturedSourceTime = sourceTime
                guard requestIsCurrent() else { return result(reason: "cancelled-or-superseded") }
                return result(image: fallbackImage, reason: "ok", detail: "persistent-output-fallback",
                              sourceTime: capturedSourceTime)
            }
            return result(reason: "native-output-frame-unavailable")
        }
        var frameMetadata: String?
        let image = native.renderThumbnail(from: pixelBuffer, maxWidth: width, diagnosticsCreated: {
            frameMetadata = $0
        })
        let capturedSourceTime = sourceTime
        guard requestIsCurrent() else { return result(reason: "cancelled-or-superseded") }
        return result(image: image,
                      reason: image == nil ? "native-thumbnail-render-failed" : "ok",
                      detail: frameMetadata,
                      sourceTime: capturedSourceTime)
    }

    /// Compatibility wrapper for callers that only need the image.
    public func captureCurrentVideoFrameOnDemand(maxWidth: Int = 320) async -> CGImage? {
        await captureVideoFrameForAnalysis(maxWidth: maxWidth).image
    }

    nonisolated static func videoFrameAnalysisRoute(
        sourceVideoFormat: VideoFormat,
        sourceDVProfile: Int?,
        sourceDVBLCompatID: Int?,
        effectiveVideoFormat _: VideoFormat,
        hasSoftwareHost: Bool
    ) -> String {
        if hasSoftwareHost { return "software" }
        if sourceVideoFormat == .dolbyVision,
           !NativeVideoOutputPolicy.allowsNativeVideoOutput(
               sourceVideoFormat: sourceVideoFormat,
               dolbyVisionProfile: sourceDVProfile,
               baseLayerCompatibilityID: sourceDVBLCompatID
           ) {
            return "resident-dovi-rpu"
        }
        return "native-output"
    }

    private nonisolated static func seconds(until deadline: ContinuousClock.Instant) -> Double {
        let components = ContinuousClock.now.duration(to: deadline).components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
