import Foundation
import CoreGraphics
import os

/// A bounded one-shot still. nil PTS means the source supplied no timestamp;
/// callers must label the requested time rather than claim a measured one.
// CGImage is immutable; all other stored properties are immutable Sendable values.
public struct BoundedStillFrame: @unchecked Sendable {
    public let image: CGImage
    public let actualSeconds: Double?
    public init(image: CGImage, actualSeconds: Double?) {
        self.image = image; self.actualSeconds = actualSeconds
    }
}

/// Produces still images from a media URL via an isolated FFmpeg decode context,
/// separate from playback. Three modes share one decode core: `snapshot` (frame-accurate,
/// full-res), `preview` (frame-accurate, downscaled) and `thumbnail` (keyframe-snapped, fast). Lazy: context opens on
/// first use; blocking FFmpeg work runs on a dedicated serial queue, not the cooperative pool.
/// Create one per URL; for the playing item prefer `AetherEngine.makeFrameExtractor()`.
/// What a still request produced. `.yielded` means the request stood back (a starved playback
/// pipeline, a cancel, a newer request) and is worth repeating; `.unavailable` covers every other way
/// no image came back.
public enum StillOutcome: @unchecked Sendable {
    case image(CGImage)
    case yielded
    case unavailable

    public var image: CGImage? {
        if case .image(let image) = self { return image }
        return nil
    }
}

/// Anything that hands out keyframe stills by time, so a scanner can be driven by a fake in tests.
public protocol StillSource: Sendable {
    func thumbnailOutcome(at seconds: Double, maxWidth: Int) async -> StillOutcome
}

public actor FrameExtractor: StillSource {
    private let context: FrameDecodeContext
    private let cache: FrameCache
    private let decodeQueue: DispatchQueue
    /// #93 startup: session-coupled extractors yield elective thumbnail/preview decodes while the
    /// playback pipeline is starved (see `shouldYield`). nil = never yield (standalone use).
    private let yieldWhile: (@Sendable () -> Bool)?

    /// Cancellation flag for the in-flight decode; a new request flips the previous
    /// token so a superseded scrub decode bails promptly.
    private final class CancelToken: @unchecked Sendable {
        private let lock = NSLock()
        private var _cancelled = false
        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _cancelled
        }
        func cancel() { lock.lock(); _cancelled = true; lock.unlock() }
    }
    private var currentToken: CancelToken?
    private var boundedCancellation: ProbeCancellation?

    /// Set by `shutdown()`. Once true, the extractor refuses further
    /// work instead of lazily reopening a closed context.
    private var isShutDown = false
    /// Latched once opening the stream fails due to an unsupported codec or
    /// missing/unusable video stream parameters so callers never repeatedly open
    /// redundant remote demuxers on streams that cannot decode stills.
    public private(set) var isDecodeUnsupported = false
    private var admissionGeneration: UInt64 = 0
    private var isClosingAuxiliaryContext = false
    private var contextCloseTask: Task<Void, Never>?
    private var contextCloseID: UUID?
    private let beforeContextCloseForTesting: (@Sendable () -> Void)?

    // Internal diagnostics let the @testable concurrency regression prove that
    // overlapping callers joined one close while its queue operation was held.
    private(set) var coalescedContextCloseCountForTesting = 0
    private(set) var boundedLocalStillCallCountForTesting = 0
    var isClosingContextForTesting: Bool { isClosingAuxiliaryContext }
    var isContextOpenForTesting: Bool { context.isOpen }

    private var idleInterval: Duration
    /// Resident extractors close sooner: a scrub moves on within seconds, and each open 4K decoder
    /// holds 100 to 160 MB (AE#1059). `releaseDecoder()` is the faster path the engine takes.
    nonisolated static let residentIdleInterval: Duration = .seconds(3)
    /// Coded pixel area of the decoder as of the last finished queue job, 0 while closed. Read by
    /// the engine's scrub decoder budget.
    private(set) var openDecoderPixelArea = 0
    /// The area the source decoded at the last time it was open, kept across a close so the budget
    /// can count a decoder before it reopens.
    private(set) var knownDecoderPixelArea = 0
    /// Queue jobs submitted but not yet reported back. While one runs the decoder may be opening,
    /// and `openDecoderPixelArea` cannot say so yet.
    private(set) var queueJobsInFlight = 0
    /// Stamped on the queue, so a report that reenters the actor late never overwrites a newer one.
    private final class QueueStamp: @unchecked Sendable { var value = 0 }
    private let queueStamp = QueueStamp()
    private var lastReportedStamp = 0
    /// What the scrub decoder budget counts for this extractor: the open area, or the last known
    /// one while a queue job may be opening the decoder. 0 when nothing is or may be open.
    var budgetedDecoderPixelArea: Int {
        queueJobsInFlight > 0 ? max(openDecoderPixelArea, knownDecoderPixelArea) : openDecoderPixelArea
    }
    var decoderMayBeOpen: Bool { openDecoderPixelArea > 0 || queueJobsInFlight > 0 }

    /// Counts this extractor's decoder as possibly open from the moment a caller decides to decode,
    /// before the job reaches the queue. Without it two concurrent budget passes each see the other's
    /// incoming decoder as closed and both open it (AE#1059). Paired with `endDecodeReservation()`.
    func reserveDecode() { queueJobsInFlight += 1 }
    func endDecodeReservation() { queueJobsInFlight -= 1 }
    private var idleTask: Task<Void, Never>?
    private var residentApproximation: (width: Int, frame: ScrubFrame)?
    nonisolated let residentIdentity: String?
    func clearResidentPreviewCache() {
        currentToken?.cancel()
        residentApproximation = nil
    }

    /// Closes the decoder and demuxer but keeps the cached stills, so a repeat request for this
    /// segment still answers without a decode. The next decode reopens lazily. Queued behind any
    /// decode in flight, which therefore finishes first.
    func releaseDecoder() async {
        guard !isShutDown, decoderMayBeOpen else { return }
        idleTask?.cancel()
        idleTask = nil
        let context = self.context
        await runOnQueue { context.close() }
    }

    /// Only used with a one-segment DataIOReader. No URL or provider fallback.
    /// Refined results bypass the rendered-frame cache so they carry the actual decoded PTS.
    func residentPreview(rawTarget: Double, refined: Bool, maxWidth: Int,
                                isCancelled: @escaping @Sendable () -> Bool) async -> ScrubFrame? {
        guard !isShutDown, !isClosingAuxiliaryContext, !isDecodeUnsupported, rawTarget.isFinite,
              !Task.isCancelled, !isCancelled() else { return nil }
        guard maxWidth > 0 else { return nil }
        // A cached approximation is still the latest scrub intent; retire an older refinement
        // before returning it, using the same cross-mode ownership rule as ordinary stills.
        currentToken?.cancel()
        boundedCancellation?.cancel()
        let token = CancelToken(); currentToken = token
        let generation = admissionGeneration
        defer {
            if !isShutDown, currentToken === token { scheduleIdleClose() }
        }
        let width = maxWidth
        if !refined, let cached = residentApproximation, cached.width == width {
            return cached.frame
        }
        let context = self.context
        let (result, unsupported): (ScrubFrame?, Bool) = await withTaskCancellationHandler {
            await runOnQueue {
                guard !token.isCancelled, !isCancelled() else { return (nil, false) }
                let outcome = Self.openContext(context)
                guard outcome.opened else { return (nil, outcome.unsupported) }
                var actual: Double?
                var didRefine = false
                let image = context.decodeFrame(at: 0, mode: refined ? .snapshot : .thumbnail,
                    targetWidth: width, maxSize: CGSize(width: CGFloat(width), height: CGFloat(width)),
                    isCancelled: { token.isCancelled || isCancelled() }, residentTarget: rawTarget,
                    reportResidentTime: { actual = $0; didRefine = $1 })
                guard let image, let actual, !token.isCancelled, !isCancelled() else { return (nil, false) }
                return (ScrubFrame(image: image, actualSeconds: actual, refined: didRefine), false)
            }
        } onCancel: { token.cancel() }
        guard generation == admissionGeneration, !Task.isCancelled, !isCancelled(), !token.isCancelled else { return nil }
        if unsupported { isDecodeUnsupported = true }
        if !refined, let result, result.image.bytesPerRow * result.image.height <= 512 * 1_024 {
            residentApproximation = (width, result)
        }
        return result
    }

    private init(context: FrameDecodeContext, yieldWhile: (@Sendable () -> Bool)?, residentIdentity: String? = nil,
                 idleInterval: Duration = .seconds(10),
                 beforeContextCloseForTesting: (@Sendable () -> Void)? = nil) {
        self.context = context
        self.idleInterval = idleInterval
        self.residentIdentity = residentIdentity
        self.yieldWhile = yieldWhile
        self.beforeContextCloseForTesting = beforeContextCloseForTesting
        self.cache = FrameCache(
            thumbnailLimit: 24,
            snapshotLimit: 2,
            thumbnailBucketSeconds: 1.0
        )
        // Still extraction is elective work and must yield to playback under CPU contention.
        self.decodeQueue = DispatchQueue(label: "com.aetherengine.frameextractor", qos: .utility)
    }

    /// `selectTitleID` picks the disc title for a Blu-ray / DVD ISO URL (nil = main title); it lets a
    /// still follow the currently-selected title instead of always the default one (AE#105). Inert for
    /// non-disc URLs.
    public init(url: URL, httpHeaders: [String: String] = [:],
                selectTitleID: Int? = nil,
                allowsHardwareDecode: Bool = true,
                yieldWhile: (@Sendable () -> Bool)? = nil) {
        self.init(context: FrameDecodeContext(url: url, httpHeaders: httpHeaders, selectTitleID: selectTitleID, allowsHardwareDecode: allowsHardwareDecode),
                  yieldWhile: yieldWhile)
    }

    /// An extractor on a URL the host chose, which shares the session's bytes while that is the loaded one.
    init(url: URL, httpHeaders: [String: String], sessionByteStores: SessionByteStoreLookup,
         yieldWhile: (@Sendable () -> Bool)?) {
        self.init(context: FrameDecodeContext(url: url, httpHeaders: httpHeaders,
                                              sessionByteStores: sessionByteStores),
                  yieldWhile: yieldWhile)
    }

    /// AE#792: an extractor over the session's own source, whose requests follow
    /// `updateRequestHeaders(_:)` like the session's other readers.
    init(url: URL, requestHeaderStore: RequestHeaderStore, selectTitleID: Int?,
         discImageHint: Bool = false, decryption: ClearKeyDecryption? = nil,
         sourceByteStore: SourceByteStore? = nil,
         yieldWhile: (@Sendable () -> Bool)?) {
        self.init(context: FrameDecodeContext(url: url, httpHeaders: requestHeaderStore.current,
                                              selectTitleID: selectTitleID,
                                              discImageHint: discImageHint,
                                              requestHeaderStore: requestHeaderStore,
                                              decryption: decryption,
                                              sourceByteStore: sourceByteStore),
                  yieldWhile: yieldWhile)
    }

    /// An extractor over a clone of the session's own custom reader, with the session's keys (AE#1180).
    init(reader: IOReader, formatHint: String?, selectTitleID: Int?, decryption: ClearKeyDecryption?,
         yieldWhile: (@Sendable () -> Bool)?) {
        self.init(context: FrameDecodeContext(reader: reader, formatHint: formatHint,
                                              selectTitleID: selectTitleID, decryption: decryption),
                  yieldWhile: yieldWhile)
    }

    /// Construct over a custom `IOReader` source (a clone with its own cursor).
    /// The extractor owns the reader and closes it on teardown. `selectTitleID` picks the disc title
    /// when the reader is a disc (a `DiscDirectoryReader` or an ISO); nil is the main title, and it is
    /// inert for any other source (AE#1170).
    public init(reader: IOReader, formatHint: String? = nil,
                selectTitleID: Int? = nil,
                allowsHardwareDecode: Bool = true,
                yieldWhile: (@Sendable () -> Bool)? = nil) {
        self.init(context: FrameDecodeContext(reader: reader, formatHint: formatHint,
                                              selectTitleID: selectTitleID,
                                              allowsHardwareDecode: allowsHardwareDecode),
                  yieldWhile: yieldWhile)
    }

    init(residentReader: IOReader, formatHint: String, identity: String,
         residentBudget: Duration = .milliseconds(750), toneMapper: HDRToneMapper? = nil) {
        self.init(context: FrameDecodeContext(reader: residentReader, formatHint: formatHint,
                                              residentBudget: residentBudget, toneMapper: toneMapper),
                  yieldWhile: nil, residentIdentity: identity, idleInterval: Self.residentIdleInterval)
    }

    /// Test-only construction seam for holding the serial queue at context teardown.
    init(testingReader reader: IOReader, formatHint: String,
         beforeContextClose: @escaping @Sendable () -> Void) {
        self.init(context: FrameDecodeContext(reader: reader, formatHint: formatHint),
                  yieldWhile: nil, beforeContextCloseForTesting: beforeContextClose)
    }

    /// Yield decision for elective thumbnail and preview extraction. The disposable decode pulls
    /// megabytes over the same link the segment producer needs; during startup and recovery that
    /// contention tipped the first segment past CoreMedia's ~4 s media timeout and killed the
    /// AVPlayer loader (-15628, #93 startup). Yield while a producer restart is in flight or the
    /// consumer's forward buffer has not stayed healthy long enough: a SINGLE 1 Hz tick above
    /// the floor (post-load seek shapes buffer spikes) let a 3.3 MB warm pull through the exact
    /// startup window that killed the loader, so the gate opens only after several consecutive
    /// healthy ticks. Unknown (nil) buffer resets the run, covering the cold startup window.
    public nonisolated static let yieldMinForwardBufferSeconds: Double = 3.0
    public nonisolated static let yieldHealthyTicksRequired = 3
    public nonisolated static func shouldYield(
        restartInFlight: Bool, consecutiveHealthyTicks: Int
    ) -> Bool {
        restartInFlight || consecutiveHealthyTicks < yieldHealthyTicksRequired
    }

    // MARK: - Public API

    public func thumbnail(at seconds: Double, maxWidth: Int = 320) async -> CGImage? {
        await produce(at: seconds, mode: .thumbnail, targetWidth: maxWidth, maxSize: nil,
                      isElective: true).image
    }

    /// Same still as `thumbnail(at:maxWidth:)`, but says whether a missing image yielded to a starved
    /// pipeline (worth asking again later) or could not be produced.
    public func thumbnailOutcome(at seconds: Double, maxWidth: Int) async -> StillOutcome {
        await produce(at: seconds, mode: .thumbnail, targetWidth: maxWidth, maxSize: nil,
                      isElective: true)
    }

    /// What `keyframe(at:maxWidth:)` came back with. `seconds` is nil when the source states no timestamp.
    public enum KeyframeOutcome: @unchecked Sendable {
        case image(CGImage, seconds: Double?)
        case yielded
        case unavailable
    }

    /// Whether the last `keyframe` came from a file without an index, where other keyframes may lie between it and
    /// the asked time.
    public nonisolated var isNearby: Bool { landedNearby.withLock { $0 } }
    private nonisolated let landedNearby = OSAllocatedUnfairLock(initialState: false)

    /// A keyframe near `seconds` with the time it really stands at, for a host that looks through a whole stretch
    /// of a title and has to know which picture it got (Nuvio host patch). In a Matroska file without Cues it takes
    /// the first keyframe after a cluster shortly before `seconds` instead of reading up to the last one before it.
    /// Uncached, and yields like a thumbnail.
    public func keyframe(at seconds: Double, maxWidth: Int) async -> KeyframeOutcome {
        guard !isShutDown, !isClosingAuxiliaryContext, !isDecodeUnsupported, seconds.isFinite, seconds >= 0 else { return .unavailable }
        guard !Task.isCancelled else { return .yielded }
        currentToken?.cancel()
        boundedCancellation?.cancel()
        let token = CancelToken()
        currentToken = token
        let generation = admissionGeneration
        defer { if !isShutDown, currentToken === token { scheduleIdleClose() } }
        if yieldWhile?() == true { return .yielded }
        let context = self.context
        let landed = landedNearby
        let (image, decoded, unsupported) = await withTaskCancellationHandler {
            await runOnQueue { () -> (CGImage?, Double?, Bool) in
                if token.isCancelled { return (nil, nil, false) }
                let began = Date()
                // Without an index a place takes several reads to find.
                (context.takesNearby, context.readDeadlineSeconds) = (true, 20)
                defer { landed.withLock { $0 = context.landedNearby } }
                let openResult = Self.openContext(context, logFailure: true)
                guard openResult.opened else { return (nil, nil, openResult.unsupported) }
                var decoded: Double?
                var image: CGImage?
                // Shortly before the end no keyframe may follow any more: a little further back then.
                for back in [0.0, 12, 30] where back == 0 || (context.whyNone.hasPrefix("end of file") && seconds > back) {
                    image = context.decodeFrame(at: seconds - back, mode: .thumbnail, targetWidth: maxWidth, maxSize: nil,
                                                isCancelled: { token.isCancelled }, reportDecodedTime: { decoded = $0 })
                    if image != nil || token.isCancelled { break }
                }
                if image == nil {
                    EngineLog.emit(String(format: "[FrameExtractor] no keyframe near %.1f s after %.1f s: %@", seconds, Date().timeIntervalSince(began), context.whyNone), category: .swPlayback)
                }
                return (image, decoded, false)
            }
        } onCancel: {
            token.cancel()
        }
        guard !isShutDown, !isClosingAuxiliaryContext else { return .unavailable }
        guard generation == admissionGeneration, !Task.isCancelled, !token.isCancelled else { return .yielded }
        if unsupported { isDecodeUnsupported = true }
        guard let image else { return .unavailable }
        return .image(image, seconds: decoded)
    }

    /// Produce a frame-accurate, downscaled still for interactive scrubbing.
    /// Like thumbnails, uncached previews yield while the playback pipeline is starved.
    public func preview(at seconds: Double, maxWidth: Int = 320) async -> CGImage? {
        await produce(at: seconds, mode: .preview, targetWidth: maxWidth, maxSize: nil).image
    }

    public func snapshot(at seconds: Double, maxSize: CGSize? = nil) async -> CGImage? {
        // targetWidth is inert for snapshot; FrameDecodeContext.clampedWidth governs size.
        await produce(at: seconds, mode: .snapshot, targetWidth: 0, maxSize: maxSize).image
    }

    /// AE#711 follow-up: the frame `offset` seconds after the first one this source decodes, for a
    /// one-segment cache source whose timestamps may sit on either axis. Frame-accurate like
    /// `snapshot`, uncached (the cache keys on stream time), and with the same Dolby Vision and HDR
    /// conversion as every still.
    func snapshot(afterFirstFrameBy offset: Double, maxSize: CGSize? = nil) async -> CGImage? {
        guard !isShutDown, !isClosingAuxiliaryContext, !isDecodeUnsupported, offset.isFinite, !Task.isCancelled else { return nil }
        let generation = admissionGeneration
        let context = self.context
        let outcome = await runOnQueue { () -> FrameResult in
            let openResult = Self.openContext(context, logFailure: true)
            guard openResult.opened else { return FrameResult(unsupported: openResult.unsupported) }
            return FrameResult(image: context.decodeFrame(at: 0, mode: .snapshot, targetWidth: 0, maxSize: maxSize,
                                       afterFirstFrame: offset, isCancelled: { false }))
        }
        guard generation == admissionGeneration, !Task.isCancelled else { return nil }
        if outcome.unsupported { isDecodeUnsupported = true }
        scheduleIdleClose()
        return outcome.image
    }

    /// A still for a scrub preview over a local file, with the contract of `scrubPreviewFrame`: the
    /// caller's `isCancelled` is polled through the decode, the decode stops at the same 750 ms /
    /// 900 packet bound a resident one does, and the time of the frame actually decoded comes back
    /// (nil when the source stamps none) so the caller can label the picture rather than the request.
    /// Uncached, because a cache hit would not carry that time. `refined` decodes to the target;
    /// otherwise the first frame after the seek is returned, at `maxWidth`.
    func boundedLocalStill(at seconds: Double, refined: Bool, maxWidth: Int,
                           isCancelled: @escaping @Sendable () -> Bool) async -> (image: CGImage, decodedSeconds: Double?)? {
        boundedLocalStillCallCountForTesting += 1
        guard !isShutDown, !isClosingAuxiliaryContext, !isDecodeUnsupported, seconds.isFinite, seconds >= 0,
              maxWidth > 0, !Task.isCancelled, !isCancelled() else { return nil }
        currentToken?.cancel()
        boundedCancellation?.cancel()
        let token = CancelToken()
        currentToken = token
        let generation = admissionGeneration
        let context = self.context
        let mode: FrameMode = refined ? .snapshot : .thumbnail
        let size = CGSize(width: maxWidth, height: maxWidth)
        let (result, unsupported) = await withTaskCancellationHandler {
            await runOnQueue { () -> ((image: CGImage, decodedSeconds: Double?)?, Bool) in
                if token.isCancelled || isCancelled() { return (nil, false) }
                let openResult = Self.openContext(context, logFailure: true)
                guard openResult.opened else { return (nil, openResult.unsupported) }
                var decoded: Double?
                guard let image = context.decodeFrame(
                    at: seconds, mode: mode, targetWidth: maxWidth, maxSize: refined ? size : nil,
                    isCancelled: { token.isCancelled || isCancelled() },
                    reportDecodedTime: { decoded = $0 }, bounded: true),
                    !token.isCancelled, !isCancelled() else { return (nil, false) }
                return ((image, decoded), false)
            }
        } onCancel: {
            token.cancel()
        }
        guard generation == admissionGeneration, !isShutDown, !isClosingAuxiliaryContext,
              !Task.isCancelled, !isCancelled(), !token.isCancelled else { return nil }
        if unsupported { isDecodeUnsupported = true }
        scheduleIdleClose()
        return result
    }

    /// Disposable source-backed preview with one budget spanning open, stream
    /// analysis, seek and decode. The controlled reader counts every input byte,
    /// the monotonic deadline interrupts I/O, and a late result is discarded.
    /// Unlike snapshot(), this never uses a previously opened or cached context.
    public func boundedSnapshot(at seconds: Double, maxSize: CGSize,
                                limits: ProbeLimits, cancellation: ProbeCancellation,
                                relativeToPresentationStart: Bool = false,
                                firstFrameOffset: Double? = nil,
                                requiredDolbyVisionReshaping: Bool = false) async -> BoundedStillFrame? {
        let yieldWhile = self.yieldWhile
        guard !isShutDown, !isClosingAuxiliaryContext, !isDecodeUnsupported, seconds.isFinite, !Task.isCancelled, !cancellation.isCancelled,
              firstFrameOffset.map({ $0.isFinite && $0 >= 0 }) ?? true,
              yieldWhile?() != true,
              let control = try? ProbeControl(limits: limits, cancellation: cancellation) else { return nil }
        currentToken?.cancel()
        boundedCancellation?.cancel()
        boundedCancellation = cancellation
        let token = CancelToken(); currentToken = token
        let generation = admissionGeneration
        let context = self.context
        let (result, unsupported) = await withTaskCancellationHandler {
            await runOnQueue { () -> (BoundedStillFrame?, Bool) in
                // A previously opened demuxer was outside this budget. Reject
                // it instead of letting its teardown extend this one-shot work.
                guard !context.isOpen else { control.finish(); return (nil, false) }
                defer { context.close(); control.finish() }
                guard !token.isCancelled, !cancellation.isCancelled else { return (nil, false) }
                let openResult = Self.openContext(context, control: control)
                guard openResult.opened else { return (nil, openResult.unsupported) }
                var actual: Double?
                guard let image = context.decodeFrame(at: seconds, mode: .snapshot,
                    targetWidth: 0, maxSize: maxSize,
                    afterFirstFrame: firstFrameOffset,
                    relativeToPresentationStart: relativeToPresentationStart,
                    requiredDolbyVisionReshaping: requiredDolbyVisionReshaping,
                    isCancelled: { token.isCancelled || cancellation.isCancelled || control.isStopped || yieldWhile?() == true },
                    reportDecodedTime: { actual = $0 },
                    bounded: true),
                    !token.isCancelled, !cancellation.isCancelled else { return (nil, false) }
                do { try control.complete() } catch { return (nil, false) }
                return (BoundedStillFrame(image: image, actualSeconds: actual), false)
            }
        } onCancel: {
            token.cancel()
            cancellation.cancel()
        }
        if boundedCancellation === cancellation { boundedCancellation = nil }
        guard generation == admissionGeneration, !Task.isCancelled, !cancellation.isCancelled, !token.isCancelled else { return nil }
        if unsupported { isDecodeUnsupported = true }
        return result
    }

    /// Decode a frame-accurate still at thumbnail dimensions.
    public func preciseThumbnail(
        at seconds: Double,
        maxWidth: Int = 320,
        relativeToFirstFrame: Bool = false
    ) async -> CGImage? {
        let width = max(1, maxWidth)
        return await produce(
            at: seconds,
            mode: .snapshot,
            targetWidth: 0,
            maxSize: CGSize(width: width, height: width),
            isElective: true,
            relativeToFirstFrame: relativeToFirstFrame
        ).image
    }

    /// Open the decode context ahead of the first request to hide cold-start latency
    /// (e.g. at the start of a scrub gesture).
    public func prewarm() async {
        guard !isShutDown, !isClosingAuxiliaryContext, !isDecodeUnsupported, !Task.isCancelled else { return }
        let generation = admissionGeneration
        let context = self.context
        let unsupported = await runOnQueue { () -> Bool in
            Self.openContext(context).unsupported
        }
        guard generation == admissionGeneration, !Task.isCancelled else { return }
        if unsupported { isDecodeUnsupported = true }
        scheduleIdleClose()
    }

    /// Transient teardown during active playback: cancels in-flight and bounded work,
    /// increments the admission generation to reject stale completions, and awaits queue closure.
    /// Unlike shutdown(), does NOT permanently mark the actor shut down.
    public func closeAuxiliaryContext() async {
        guard !isShutDown else {
            if let task = contextCloseTask { await task.value }
            return
        }
        if let task = contextCloseTask {
            coalescedContextCloseCountForTesting += 1
            await task.value
            return
        }
        idleTask?.cancel()
        idleTask = nil
        currentToken?.cancel()
        currentToken = nil
        boundedCancellation?.cancel()
        boundedCancellation = nil
        cache.clear()
        residentApproximation = nil
        admissionGeneration &+= 1
        let (closeID, task) = startContextClose()
        await task.value
        finishContextClose(closeID)
    }

    /// Permanently tear down the decode context and clear the cache. Awaits teardown on
    /// the decode queue, so on return the FFmpeg demuxer/codec/sws are fully released.
    /// After shutdown() the extractor is dead: thumbnail/preview/snapshot/prewarm return nil/no-op
    /// and do NOT reopen; create a new FrameExtractor to extract again.
    public func shutdown() async {
        idleTask?.cancel()
        idleTask = nil
        isShutDown = true
        admissionGeneration &+= 1
        currentToken?.cancel()
        currentToken = nil
        boundedCancellation?.cancel()
        boundedCancellation = nil
        cache.clear()
        residentApproximation = nil
        if let task = contextCloseTask {
            await task.value
            return
        }
        let (closeID, task) = startContextClose()
        await task.value
        finishContextClose(closeID)
    }

    /// All teardown paths share one serial-queue close. The task is deliberately
    /// independent of its caller so cancellation cannot strand the admission gate.
    private func startContextClose() -> (UUID, Task<Void, Never>) {
        if let contextCloseID, let contextCloseTask {
            return (contextCloseID, contextCloseTask)
        }
        let closeID = UUID()
        let context = self.context
        let decodeQueue = self.decodeQueue
        let beforeClose = beforeContextCloseForTesting
        isClosingAuxiliaryContext = true
        let task = Task {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                decodeQueue.async {
                    beforeClose?()
                    context.close()
                    continuation.resume()
                }
            }
        }
        contextCloseID = closeID
        contextCloseTask = task
        return (closeID, task)
    }

    private func finishContextClose(_ closeID: UUID) {
        guard contextCloseID == closeID else { return }
        contextCloseTask = nil
        contextCloseID = nil
        isClosingAuxiliaryContext = false
    }

    // MARK: - Core

    private func produce(
        at seconds: Double,
        mode: FrameMode,
        targetWidth: Int,
        maxSize: CGSize?,
        isElective: Bool = false,
        relativeToFirstFrame: Bool = false
    ) async -> StillOutcome {
        // Audit BIT-105: a 0/0 scrub fraction or `CMTime.indefinite.seconds` is a host bug, not a position.
        guard !isShutDown, !isClosingAuxiliaryContext, !isDecodeUnsupported, seconds.isFinite, seconds >= 0 else { return .unavailable }
        // Cancelled or superseded is not a failed still: a caller that keeps sampling asks again.
        guard !Task.isCancelled else { return .yielded }
        // A valid request owns the scrub intent even when its image is already cached or it
        // yields to playback. Retire the preceding decode before either early return.
        currentToken?.cancel()
        boundedCancellation?.cancel()
        let token = CancelToken()
        currentToken = token
        let generation = admissionGeneration
        // Every admitted outcome owns idle cleanup, including cache hits, yields and caller
        // cancellation. A late completion cannot extend the newer request's idle lifetime.
        defer {
            if !isShutDown, currentToken === token { scheduleIdleClose() }
        }
        if let hit = cache.get(mode: mode, seconds: seconds, targetWidth: targetWidth, maxSize: maxSize) {
            return .image(hit)
        }
        // Elective thumbnails and precise scrub previews yield while playback is starved; cached hits are free.
        if (isElective || mode.isElective), yieldWhile?() == true {
            EngineLog.emit("[FrameExtractor] \(mode) yielded: playback pipeline starved",
                           category: .swPlayback, level: .verbose)
            return .yielded
        }
        let context = self.context
        let result = await withTaskCancellationHandler {
            await runOnQueue { () -> FrameResult in
                if token.isCancelled { return FrameResult(image: nil) }
                let start = DispatchTime.now()
                let wasOpen = context.isOpen
                let bytesBefore = context.bytesFetched
                let openResult = Self.openContext(context, logFailure: true)
                guard openResult.opened else {
                    return FrameResult(image: nil, unsupported: openResult.unsupported)
                }
                let image = context.decodeFrame(
                    at: seconds, mode: mode,
                    targetWidth: targetWidth, maxSize: maxSize,
                    relativeToFirstFrame: relativeToFirstFrame,
                    isCancelled: { token.isCancelled }
                )
                // Per-miss cost line: correlates extraction bursts with playback stutter
                // (#93 post-recovery lag diagnosis). bytes = link bandwidth this miss consumed.
                let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
                let bytes = context.bytesFetched - bytesBefore
                EngineLog.emit(
                    "[FrameExtractor] miss mode=\(mode) t=\(String(format: "%.2f", seconds))s "
                    + "took=\(String(format: "%.0f", ms))ms bytes=\(bytes) "
                    + "reopened=\(wasOpen ? "n" : "y") image=\(image == nil ? "nil" : "ok") "
                    + "cancelled=\(token.isCancelled ? "y" : "n")",
                    category: .swPlayback, level: .verbose
                )
                return FrameResult(image: image)
            }
        } onCancel: {
            token.cancel()
        }
        // Cancellation can win after the decode's last check, or while its result waits to
        // reenter this actor. Never publish/cache that result or reset a newer request's idle timer.
        guard !isShutDown, !isClosingAuxiliaryContext else { return .unavailable }
        guard generation == admissionGeneration, !Task.isCancelled, !token.isCancelled else { return .yielded }
        if result.unsupported { isDecodeUnsupported = true }
        guard let image = result.image else { return .unavailable }
        cache.set(image, mode: mode, seconds: seconds, targetWidth: targetWidth, maxSize: maxSize)
        return .image(image)
    }

    private nonisolated static func openContext(
        _ context: FrameDecodeContext,
        control: ProbeControl? = nil,
        logFailure: Bool = false
    ) -> (opened: Bool, unsupported: Bool) {
        do {
            try context.ensureOpen(control: control)
            return (true, false)
        } catch {
            let permanent = FrameDecodeContext.isPermanentOpenFailure(error)
            if logFailure {
                EngineLog.emit("[FrameExtractor] open failed: \(error)", category: .swPlayback,
                    level: permanent ? .verbose : .info)
            }
            return (false, permanent)
        }
    }

    /// Run blocking work on the serial queue, awaiting the result without blocking the actor's executor.
    private func runOnQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        let context = self.context
        let stamp = queueStamp
        queueJobsInFlight += 1
        let (result, area, order) = await withCheckedContinuation {
            (continuation: CheckedContinuation<(T, Int, Int), Never>) in
            decodeQueue.async {
                let result = work()
                stamp.value += 1
                continuation.resume(returning: (result, context.openDecoderPixelArea, stamp.value))
            }
        }
        queueJobsInFlight -= 1
        noteDecoderArea(area, order: order)
        return result
    }

    private func noteDecoderArea(_ area: Int, order: Int) {
        if area > 0 { knownDecoderPixelArea = area }
        guard order > lastReportedStamp else { return }
        lastReportedStamp = order
        openDecoderPixelArea = area
    }

    /// Tests that wait for the idle close shorten it, so a starved runner does not spend the
    /// suite's time limit on a fixed ten-second sleep.
    func setIdleIntervalForTesting(_ interval: Duration) {
        idleInterval = interval
    }

    /// Tests that park a read on an I/O gate widen the still read deadline: a runner that stalls
    /// past 8 s between parking and releasing it otherwise fails the read, not the logic under test.
    func setReadDeadlineForTesting(_ seconds: TimeInterval) async {
        let context = self.context
        await runOnQueue { context.readDeadlineSeconds = seconds }
    }

    /// Restart the idle countdown (called after every request). After `idleInterval`
    /// idle the context closes and cache clears; the next request reopens lazily.
    private func scheduleIdleClose() {
        idleTask?.cancel()
        idleTask = Task { [weak self, idleInterval] in
            do {
                try await Task.sleep(for: idleInterval)
                await self?.idleClose()
            } catch {
                // Cancelled before the interval elapsed: nothing to do.
            }
        }
    }

    /// Transient teardown after idle: closes the context and drops the cache. Unlike
    /// shutdown() this does NOT set `isShutDown`, so the next request lazily reopens.
    private func idleClose() {
        cache.clear()
        residentApproximation = nil
        openDecoderPixelArea = 0
        let context = self.context
        let stamp = queueStamp
        // Fire-and-forget: best-effort, no caller awaits it; runOnQueue would block the actor for nothing.
        // The stamp moves so an earlier job's late report cannot mark the closed decoder open again.
        decodeQueue.async { context.close(); stamp.value += 1 }
    }
}

/// Wrapper so CGImage? crosses the `runOnQueue` Sendable boundary under Swift 6.
/// CGImage is immutable and already passed across domains here (see SubtitleImage).
private struct FrameResult: @unchecked Sendable {
    let image: CGImage?
    let unsupported: Bool

    init(image: CGImage? = nil, unsupported: Bool = false) {
        self.image = image
        self.unsupported = unsupported
    }
}
