import AetherEngine
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Metal
import QuartzCore

// MARK: - Drive

/// Lets the presentation thread draw a channel's frames while it plays (`ASSMetalPresenter`).
/// The coordinator sets the plan on the main thread while frames are drawn ahead (playing, no
/// reload, no skip settling) and a Metal presenter shows its renderer. With no plan the
/// coordinator's own frames show: paused, seeking, reloading.
final class ASSPresentationDrive: @unchecked Sendable {
    struct Plan {
        let rendererID: ObjectIdentifier
        let timebase: CMTimebase
        /// Added to the timebase's time for the subtitle time: the video's display lead less the
        /// subtitle delay, and on AVPlayer's route its item-to-source shift.
        let shift: Double
        /// The display lead within `shift` (`ASSRenderCoordinator.videoDisplayLead`).
        let lead: Double
        /// The subtitle delay within `shift`.
        let delay: Double
        let epoch: Int

        /// The subtitle time of a video frame's time: the frame's time less the subtitle delay
        /// (a frame's time already is when it shows, so the display lead does not apply).
        func subtitleTime(ofVideoFrameAt seconds: Double) -> Double {
            seconds + shift - lead
        }

        func subtitleTime(atHostTime hostTime: CFTimeInterval) -> Double? {
            ASSRenderCoordinator.timebaseTime(timebase, atHostTime: hostTime).map { $0 + shift }
        }
    }

    /// The clock the video shows its frames by, which the subtitle layer follows too
    /// (`ASSVideoTimedOutput`), and where the times of those frames come from.
    struct VideoClock {
        enum Frames: Equatable {
            /// The software route's, as it hands them to its video layer (`noteVideoFrame`).
            case software
            /// AVPlayer's route: the ones the engine muxed (`itemFrames`), with the item axis now.
            case item(PresentationAxisMap)
            /// AVPlayer playing a stream by itself: not known, so one for each refresh.
            case refreshes
        }

        let timebase: CMTimebase
        /// How far ahead of the clock the video shows a frame (`videoDisplayLead`).
        let lead: Double
        var frames = Frames.software
    }

    private let lock = NSLock()
    private var plan: Plan?
    private var epoch = 0
    private var presenters: [ObjectIdentifier: Int] = [:]
    private var videoClock: VideoClock?
    private var videoFrames: [CMTime] = []
    private var videoFrameGeneration: UInt64?
    private var redrawFrom: Double?
    /// AVPlayer's route's frame times, shared by both channels.
    let itemFrames: ASSItemFrameTimes

    init(itemFrames: ASSItemFrameTimes = ASSItemFrameTimes()) {
        self.itemFrames = itemFrames
    }

    func setPlan(
        rendererID: ObjectIdentifier, timebase: CMTimebase, shift: Double, lead: Double = 0, delay: Double = 0
    ) {
        lock.lock()
        defer { lock.unlock() }
        if let plan, plan.rendererID == rendererID, plan.timebase === timebase, abs(plan.shift - shift) < 0.0005,
           abs(plan.lead - lead) < 0.0005, abs(plan.delay - delay) < 0.0005 {
            return
        }
        epoch &+= 1
        plan = Plan(
            rendererID: rendererID, timebase: timebase, shift: shift, lead: lead, delay: delay, epoch: epoch
        )
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        guard plan != nil else { return }
        epoch &+= 1
        plan = nil
    }

    func plan(for rendererID: ObjectIdentifier) -> Plan? {
        lock.withLock { plan?.rendererID == rendererID ? plan : nil }
    }

    /// Whether a frame drawn with the plan of `epoch` may still show.
    func isCurrent(_ epoch: Int) -> Bool {
        lock.withLock { plan?.epoch == epoch }
    }

    /// A presenter on screen for the renderer (`ASSFrameHostView`).
    func register(_ rendererID: ObjectIdentifier) {
        lock.withLock { presenters[rendererID, default: 0] += 1 }
    }

    func unregister(_ rendererID: ObjectIdentifier) {
        lock.withLock {
            guard let count = presenters[rendererID] else { return }
            presenters[rendererID] = count > 1 ? count - 1 : nil
        }
    }

    func hasPresenter(for rendererID: ObjectIdentifier) -> Bool {
        lock.withLock { presenters[rendererID] != nil }
    }

    // MARK: Video frames

    /// The video's clock while it plays this item, nil before it has one. Set by the coordinator
    /// whenever it learns the route.
    func setVideoClock(_ timebase: CMTimebase?, lead: Double, frames: VideoClock.Frames = .software) {
        lock.withLock {
            guard let timebase else {
                videoClock = nil
                return
            }
            if let videoClock, videoClock.timebase === timebase, abs(videoClock.lead - lead) < 0.0005,
               videoClock.frames == frames { return }
            videoClock = VideoClock(timebase: timebase, lead: lead, frames: frames)
        }
    }

    var currentVideoClock: VideoClock? {
        lock.withLock { videoClock }
    }

    /// A frame the software route handed its video layer: from the decode thread, in presentation
    /// order. A new generation (a flush, a seek) starts the list again.
    func noteVideoFrame(presentation: CMTime, generation: UInt64) {
        guard presentation.isNumeric else { return }
        lock.withLock {
            if videoFrameGeneration != generation {
                videoFrameGeneration = generation
                videoFrames.removeAll(keepingCapacity: true)
            }
            if let last = videoFrames.last, CMTimeCompare(presentation, last) <= 0 {
                videoFrames.removeAll { CMTimeCompare($0, presentation) >= 0 }
            }
            videoFrames.append(presentation)
            if videoFrames.count > 360 { videoFrames.removeFirst(videoFrames.count - 360) }
        }
    }

    /// The video frames to draw subtitles for: those after `after` up to `through` (seconds), or
    /// with nothing drawn yet (`after` nil), the last one at or before `onScreen` and those after it.
    func videoFrames(after: CMTime?, onScreen: Double, through: Double) -> (frames: [CMTime], generation: UInt64?) {
        lock.withLock {
            let limit = CMTime(seconds: through, preferredTimescale: 1_000_000)
            var start: Int
            if let after {
                start = videoFrames.firstIndex { CMTimeCompare($0, after) > 0 } ?? videoFrames.count
            } else {
                let screen = CMTime(seconds: onScreen, preferredTimescale: 1_000_000)
                let next = videoFrames.firstIndex { CMTimeCompare($0, screen) > 0 } ?? videoFrames.count
                start = max(0, next - 1)
            }
            var frames: [CMTime] = []
            while start < videoFrames.count, CMTimeCompare(videoFrames[start], limit) <= 0 {
                frames.append(videoFrames[start])
                start += 1
            }
            return (frames, videoFrameGeneration)
        }
    }

    /// Which run of the software route's frames is listed (`noteVideoFrame`), nil on AVPlayer's.
    func frameGeneration(for clock: VideoClock) -> UInt64? {
        clock.frames == .software ? lock.withLock { videoFrameGeneration } : nil
    }

    /// The frames to draw subtitles for next, in order: those after `after`, or with nothing drawn
    /// yet the one on screen first, as far ahead as frames are drawn. `rate` is the clock's.
    func framesToDraw(
        after: CMTime?, plan: Plan, clock: VideoClock, onScreen: Double, rate: Double, refresh: Double
    ) -> [ASSFrameTime] {
        let through = onScreen + ASSFrameSchedule.horizon * rate
        switch clock.frames {
        case .software:
            return videoFrames(after: after, onScreen: onScreen, through: through).frames.map {
                ASSFrameTime(presentation: $0, subtitle: plan.subtitleTime(ofVideoFrameAt: $0.seconds))
            }
        case .item(let axis):
            if let frames = itemFrames.frames(
                after: after, onScreen: onScreen, through: through, limit: 240, delay: plan.delay, axis: axis
            ) { return frames }
        case .refreshes:
            break
        }
        return Self.refreshes(
            after: after, plan: plan, onScreen: onScreen,
            through: onScreen + ASSFrameSchedule.refreshHorizon * rate, step: refresh * rate
        )
    }

    /// A frame for each refresh, `step` apart on the clock, with the subtitles of the refresh's
    /// middle (`ASSRenderCoordinator.sampleTime`).
    static func refreshes(
        after: CMTime?, plan: Plan, onScreen: Double, through: Double, step: Double
    ) -> [ASSFrameTime] {
        guard onScreen.isFinite, through.isFinite, step > 0.001 else { return [] }
        var index = (onScreen / step).rounded(.down)
        if let after { index = max(index, (after.seconds / step).rounded(.down)) }
        var frames: [ASSFrameTime] = []
        while index * step <= through, frames.count < 240 {
            let time = CMTime(seconds: index * step, preferredTimescale: 1_000_000)
            index += 1
            if let after, time.seconds < after.seconds + step / 2 { continue }
            frames.append(ASSFrameTime(
                presentation: time, subtitle: plan.subtitleTime(ofVideoFrameAt: time.seconds + step / 2)
            ))
        }
        return frames
    }

    /// New lines, or another style, from `subtitle` (seconds) on: what is drawn ahead there is old.
    func redraw(from subtitle: Double) {
        lock.withLock { redrawFrom = min(redrawFrom ?? .infinity, subtitle) }
    }

    func takeRedraw() -> Double? {
        lock.withLock {
            defer { redrawFrom = nil }
            return redrawFrom
        }
    }
}

// MARK: - GPU

/// The Metal device, queue and pipeline the presenters share, made once off the main thread
/// (`prepare`): compiling the shader takes a moment.
final class ASSGPUContext: @unchecked Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let maskPages: ASSMaskPagePool

    private static let lock = NSLock()
    private static var shared: ASSGPUContext?
    private static var started = false

    /// The context once it is made; nil before that, or where Metal is missing.
    static var ready: ASSGPUContext? {
        lock.withLock { shared }
    }

    static func prepare() {
        let start = lock.withLock { () -> Bool in
            guard !started else { return false }
            started = true
            return true
        }
        guard start else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let context = make()
            lock.withLock { shared = context }
        }
    }

    private init(device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLRenderPipelineState) {
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        maskPages = ASSMaskPagePool(device: device)
    }

    private static func make() -> ASSGPUContext? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: shaderSource, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "ASS subtitles"
            descriptor.vertexFunction = library.makeFunction(name: "assQuadVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "assQuadFragment")
            guard let attachment = descriptor.colorAttachments[0] else { return nil }
            attachment.pixelFormat = .bgra8Unorm
            // Premultiplied "over", what libass layers are blended with.
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .add
            attachment.alphaBlendOperation = .add
            attachment.sourceRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            return ASSGPUContext(device: device, queue: queue, pipeline: pipeline)
        } catch {
            return nil
        }
    }

    /// A quad for each layer: its mask's coverage times the layer's alpha, in its colour.
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct ASSQuad {
        float4 rect;
        float4 atlas;
        float4 color;
    };

    struct ASSQuadFragment {
        float4 position [[position]];
        float2 texel;
        float4 color;
    };

    vertex ASSQuadFragment assQuadVertex(uint vertexID [[vertex_id]],
                                         uint instanceID [[instance_id]],
                                         constant ASSQuad *quads [[buffer(0)]],
                                         constant float2 &canvas [[buffer(1)]]) {
        ASSQuad quad = quads[instanceID];
        float2 corner = float2(float(vertexID & 1u), float(vertexID >> 1u));
        float2 position = quad.rect.xy + corner * quad.rect.zw;
        ASSQuadFragment result;
        result.position = float4(position.x / canvas.x * 2.0 - 1.0, 1.0 - position.y / canvas.y * 2.0, 0.0, 1.0);
        result.texel = quad.atlas.xy + corner * quad.rect.zw;
        result.color = quad.color;
        return result;
    }

    fragment float4 assQuadFragment(ASSQuadFragment fragmentIn [[stage_in]],
                                    texture2d<float> page [[texture(0)]]) {
        constexpr sampler pixels(coord::pixel, filter::nearest, address::clamp_to_edge);
        float alpha = page.sample(pixels, fragmentIn.texel).r * fragmentIn.color.a;
        return float4(fragmentIn.color.rgb * alpha, alpha);
    }
    """
}

/// What the shader gets for a quad (`ASSQuad`).
struct ASSGPUQuad {
    var rect: SIMD4<Float>
    var atlas: SIMD4<Float>
    var color: SIMD4<Float>

    init(_ quad: ASSGPUFrame.Quad) {
        rect = SIMD4(Float(quad.x), Float(quad.y), Float(quad.width), Float(quad.height))
        atlas = SIMD4(Float(quad.u), Float(quad.v), 0, 0)
        color = SIMD4(
            Float((quad.color >> 24) & 0xFF) / 255,
            Float((quad.color >> 16) & 0xFF) / 255,
            Float((quad.color >> 8) & 0xFF) / 255,
            Float(255 - (quad.color & 0xFF)) / 255
        )
    }
}

/// A page of masks: memory the CPU copies rows into and the GPU reads as a linear texture, so
/// nothing is uploaded or rearranged on the way. The simulator has no such textures over shared
/// memory, so there the rows go into an ordinary texture.
final class ASSMaskPage: @unchecked Sendable {
    let texture: MTLTexture
    let width: Int
    let height: Int
    private let buffer: MTLBuffer?
    private let bytesPerRow: Int

    init(texture: MTLTexture, buffer: MTLBuffer?, bytesPerRow: Int, width: Int, height: Int) {
        self.texture = texture
        self.buffer = buffer
        self.bytesPerRow = bytesPerRow
        self.width = width
        self.height = height
    }

    /// Copies a mask of `width` × `height` bytes, `stride` apart, to `x`, `y` on the page.
    func write(_ source: UnsafePointer<UInt8>, stride: Int, x: Int, y: Int, width: Int, height: Int) {
        guard let buffer else {
            texture.replace(
                region: MTLRegionMake2D(x, y, width, height),
                mipmapLevel: 0,
                withBytes: source,
                bytesPerRow: stride
            )
            return
        }
        let base = buffer.contents()
        for row in 0..<height {
            (base + (y + row) * bytesPerRow + x).copyMemory(from: source + row * stride, byteCount: width)
        }
    }
}

/// Mask pages, taken again once no frame has them (`ASSGPUFrame` gives its own back when it goes,
/// and a frame stays until the GPU has drawn it).
final class ASSMaskPagePool: @unchecked Sendable {
    private let device: MTLDevice
    private let lock = NSLock()
    private var free: [ASSMaskPage] = []

    init(device: MTLDevice) {
        self.device = device
    }

    func take(width: Int, height: Int) -> ASSMaskPage? {
        guard width > 0, height > 0, width <= 16384, height <= 16384 else { return nil }
        let reused = lock.withLock { () -> ASSMaskPage? in
            let fitting = free.indices.filter { free[$0].width >= width && free[$0].height >= height }
            guard let index = fitting.min(by: {
                free[$0].width * free[$0].height < free[$1].width * free[$1].height
            }) else { return nil }
            return free.remove(at: index)
        }
        if let reused { return reused }
        let pageWidth = min(16384, (width + 255) / 256 * 256)
        let pageHeight = min(16384, (height + 63) / 64 * 64)
        #if !targetEnvironment(simulator)
        if let page = linearPage(width: pageWidth, height: pageHeight) { return page }
        #endif
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm, width: pageWidth, height: pageHeight, mipmapped: false
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        return ASSMaskPage(texture: texture, buffer: nil, bytesPerRow: pageWidth, width: pageWidth, height: pageHeight)
    }

    /// A page the CPU writes straight into (not in the simulator, which refuses it).
    private func linearPage(width: Int, height: Int) -> ASSMaskPage? {
        let alignment = max(1, device.minimumLinearTextureAlignment(for: .r8Unorm))
        let bytesPerRow = (width + alignment - 1) / alignment * alignment
        guard let buffer = device.makeBuffer(
            length: bytesPerRow * height,
            options: [.storageModeShared, .cpuCacheModeWriteCombined]
        ) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        descriptor.cpuCacheMode = .writeCombined
        guard let texture = buffer.makeTexture(descriptor: descriptor, offset: 0, bytesPerRow: bytesPerRow) else {
            return nil
        }
        return ASSMaskPage(texture: texture, buffer: buffer, bytesPerRow: bytesPerRow, width: width, height: height)
    }

    func give(_ pages: [ASSMaskPage]) {
        guard !pages.isEmpty else { return }
        lock.withLock {
            free.append(contentsOf: pages)
            // At most 32 MB kept: a heavy sign's page alone can be several.
            free.sort { $0.width * $0.height < $1.width * $1.height }
            var kept = 0
            free = free.prefix { page in
                kept += page.width * page.height
                return kept <= 32 << 20
            }.map { $0 }
        }
    }
}

// MARK: - Thread

/// The thread ASS frames are drawn and presented on while playing, away from the main thread.
/// There, frames shown on a refresh waited for whatever the main thread was doing: on an Apple
/// TV a SwiftUI update of the player took 16 to 32 ms four times a second, longer than a refresh,
/// and moving signs skipped.
final class ASSPresentationThread: NSObject, @unchecked Sendable {
    static let shared = ASSPresentationThread()

    private var runLoop: CFRunLoop?
    // Presentation thread.
    private var link: CADisplayLink?
    private var presenters: [ASSMetalPresenter] = []

    private override init() {
        super.init()
        let started = DispatchSemaphore(value: 0)
        let thread = Thread { [unowned self] in
            self.runLoop = CFRunLoopGetCurrent()
            // A port keeps the run loop running with no display link.
            RunLoop.current.add(NSMachPort(), forMode: .default)
            started.signal()
            while true {
                autoreleasepool {
                    _ = RunLoop.current.run(mode: .default, before: .distantFuture)
                }
            }
        }
        thread.name = "nuvio.ass-presentation"
        thread.qualityOfService = .userInteractive
        thread.start()
        started.wait()
    }

    func perform(_ block: @escaping () -> Void) {
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }

    func add(_ presenter: ASSMetalPresenter) {
        perform { [self] in
            guard !presenters.contains(where: { $0 === presenter }) else { return }
            presenters.append(presenter)
            updateLink()
        }
    }

    func remove(_ presenter: ASSMetalPresenter) {
        perform { [self] in
            presenters.removeAll { $0 === presenter }
            updateLink()
        }
    }

    private func updateLink() {
        if presenters.isEmpty {
            link?.invalidate()
            link = nil
            return
        }
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .current, forMode: .default)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        let refresh = ASSRenderCoordinator.refreshInterval(of: link)
        for presenter in presenters {
            presenter.drive(refreshAt: link.targetTimestamp, refresh: refresh)
        }
    }
}

// MARK: - Video-timed output

/// Shows a channel's frames on a display layer of their own, on the video's clock, one frame for
/// each video frame and stamped with that frame's time. The system then shows each on the refresh
/// it shows that video frame on. Drawn for refresh times instead (the CAMetalLayer path), they
/// changed a refresh before or after the video depending on where the frame times fell between
/// refreshes, and that drifted while playing, since the clock follows the audio: steady for a
/// while, then a refresh off, with a stutter between. On AVPlayer's route the clock is its item's
/// and the times are those the engine wrote the frames with.
final class ASSVideoTimedOutput: @unchecked Sendable {
    let layer: AVSampleBufferDisplayLayer
    private let videoRenderer: AVSampleBufferVideoRenderer
    private let context: ASSGPUContext

    // Presentation thread.
    private var textureCache: CVMetalTextureCache?
    private var pool: CVPixelBufferPool?
    private var poolWidth = 0, poolHeight = 0
    /// An empty picture the size of the others: a smaller one changes the layer's presentation
    /// size, and the layer then shows the next frames squeezed or not at all for a moment.
    private var clearBuffer: CVPixelBuffer?
    private var requestedTimebase: CMTimebase?
    private var lastBuffer: CVPixelBuffer?
    /// The latest frame time enqueued since the last flush, and its frame (nil: nothing on it).
    private(set) var lastEnqueued: CMTime?
    private(set) var lastFrame: ASSGPUFrame?
    var epoch: Int?
    var generation: UInt64?

    // Any thread.
    private let timebaseLock = NSLock()
    private var attachedSource: CMTimebase?

    @MainActor
    init(context: ASSGPUContext) {
        self.context = context
        layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resize
        layer.isOpaque = false
        layer.backgroundColor = nil
        layer.preventsDisplaySleepDuringVideoPlayback = false
        videoRenderer = layer.sampleBufferRenderer
    }

    /// Puts the layer on `timebase`'s clock (a child of it, so nothing here can move the video's).
    /// True once the layer has it; it is set on the main thread, so frames wait until then, and
    /// `attached` is called.
    func follow(_ timebase: CMTimebase, attached: @escaping () -> Void) -> Bool {
        if timebaseLock.withLock({ attachedSource === timebase }) { return true }
        guard requestedTimebase !== timebase else { return false }
        requestedTimebase = timebase
        var child: CMTimebase?
        guard CMTimebaseCreateWithSourceTimebase(
            allocator: kCFAllocatorDefault, sourceTimebase: timebase, timebaseOut: &child
        ) == noErr, let child else { return false }
        let now = CMTimebaseGetTime(timebase)
        _ = CMTimebaseSetRateAndAnchorTime(child, rate: 1, anchorTime: now, immediateSourceTime: now)
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { layer.controlTimebase = child }
            timebaseLock.withLock { attachedSource = timebase }
            attached()
        }
        return false
    }

    /// Drops the frames waiting to show; `removingImage` also takes the one on screen away.
    func flush(removingImage: Bool) {
        videoRenderer.flush(removingDisplayedImage: removingImage, completionHandler: nil)
        lastEnqueued = nil
        lastFrame = nil
        lastBuffer = nil
    }

    /// Stamps `frame` (nil: nothing) with `time` and hands it over; a frame equal to the last one
    /// reuses its picture. False when no picture could be had (all in use): try again next refresh.
    func enqueue(_ frame: ASSGPUFrame?, at time: CMTime, width: Int, height: Int) -> Bool {
        if videoRenderer.status == .failed || videoRenderer.requiresFlushToResumeDecoding {
            flush(removingImage: false)
        }
        let buffer: CVPixelBuffer?
        if let frame {
            if frame === lastFrame, let lastBuffer {
                buffer = lastBuffer
            } else {
                buffer = draw(frame, width: width, height: height)
            }
        } else {
            buffer = emptyBuffer(width: width, height: height)
        }
        guard let buffer else { return false }
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format
        ) == noErr, let format else { return false }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &sample
        ) == noErr, let sample else { return false }
        videoRenderer.enqueue(sample)
        lastEnqueued = time
        lastFrame = frame
        lastBuffer = frame == nil ? nil : buffer
        return true
    }

    private func emptyBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if let clearBuffer, CVPixelBufferGetWidth(clearBuffer) == width, CVPixelBufferGetHeight(clearBuffer) == height {
            return clearBuffer
        }
        clearBuffer = nil
        guard let buffer = render(nil, width: width, height: height) else { return nil }
        clearBuffer = buffer
        return buffer
    }

    private func draw(_ frame: ASSGPUFrame, width: Int, height: Int) -> CVPixelBuffer? {
        render(frame, width: width, height: height)
    }

    /// A picture from the pool with `frame` drawn on it (nil: cleared only).
    private func render(_ frame: ASSGPUFrame?, width: Int, height: Int) -> CVPixelBuffer? {
        guard width > 0, height > 0 else { return nil }
        if pool == nil || poolWidth != width || poolHeight != height {
            pool = Self.makePool(width: width, height: height)
            poolWidth = width
            poolHeight = height
        }
        if textureCache == nil {
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, context.device, nil, &textureCache)
        }
        guard let pool, let textureCache else { return nil }
        var buffer: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: 10] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            kCFAllocatorDefault, pool, limit, &buffer
        ) == kCVReturnSuccess, let buffer else { return nil }
        var cvTexture: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, buffer, nil, .bgra8Unorm, width, height, 0, &cvTexture
        ) == kCVReturnSuccess, let cvTexture, let texture = CVMetalTextureGetTexture(cvTexture) else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let commands = context.queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        if let frame { ASSMetalPresenter.encode(frame, pipeline: context.pipeline, into: encoder) }
        encoder.endEncoding()
        commands.commit()
        // A few milliseconds at most; the picture is handed over drawn, and in order.
        commands.waitUntilCompleted()
        withExtendedLifetime(cvTexture) {}
        Self.tag(buffer)
        return buffer
    }

    private static func makePool(width: Int, height: Int) -> CVPixelBufferPool? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]() as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
        return pool
    }

    /// Premultiplied sRGB, what the GPU drew.
    private static func tag(_ buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer, kCVImageBufferAlphaChannelModeKey,
                              kCVImageBufferAlphaChannelMode_PremultipliedAlpha, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey,
                              kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                              kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
    }
}

// MARK: - Presenter

/// Shows one renderer's frames in a `CAMetalLayer`. The GPU blends each libass layer's mask in its
/// colour, as mpv does, and frames go to the screen from the presentation thread. While playing
/// that thread also draws them (`drive`), one for each refresh, timed by the video's timebase, so
/// nothing on the main thread holds them; otherwise frames come from the coordinator (`show`).
final class ASSMetalPresenter: @unchecked Sendable {
    let layer = CAMetalLayer()
    /// Once the video has a clock frames show here instead, timed by it (`ASSVideoTimedOutput`).
    let videoOutput: ASSVideoTimedOutput?
    private let renderer: LibassSubtitleRenderer
    private let rendererID: ObjectIdentifier
    private let presentationDrive: ASSPresentationDrive?
    private let context: ASSGPUContext

    // Presentation thread.
    private var shownFrame: ASSGPUFrame?
    private var hasShown = false
    private var latestFrame: ASSGPUFrame?
    /// Whether frames go to `videoOutput` now (the drive knows the video's clock).
    private var showsOnVideoClock = false
    private var ahead: ASSFramesAhead?
    /// The clock at the last refresh, to notice it going back.
    private var lastClockTime = -Double.infinity

    // Any thread.
    private let stateLock = NSLock()
    private var framesShowContent = false
    private var framesComeFromDrive = false

    /// Nil for a renderer that draws pictures (`outputsGPUFrames` off).
    init?(renderer: LibassSubtitleRenderer, drive: ASSPresentationDrive?) {
        guard renderer.outputsGPUFrames, let context = ASSGPUContext.ready else { return nil }
        self.renderer = renderer
        rendererID = ObjectIdentifier(renderer)
        presentationDrive = drive
        self.context = context
        if let drive {
            // Made with the host view, on the main thread.
            videoOutput = MainActor.assumeIsolated { ASSVideoTimedOutput(context: context) }
        } else {
            videoOutput = nil
        }
        layer.device = context.device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = false
        layer.presentsWithTransaction = false
        layer.maximumDrawableCount = 3
        if let drive {
            ahead = ASSFramesAhead(renderer: renderer, drive: drive) { [weak self] in
                ASSPresentationThread.shared.perform { self?.handOverDue() }
            }
        }
    }

    /// Whether the last frame shown has something on it.
    var showsContent: Bool {
        stateLock.withLock { framesShowContent }
    }

    /// Whether the last frame shown was drawn by the presentation thread itself.
    var lastFrameCameFromDrive: Bool {
        stateLock.withLock { framesComeFromDrive }
    }

    func start() {
        ASSPresentationThread.shared.add(self)
    }

    func stop() {
        ASSPresentationThread.shared.remove(self)
        ahead?.reset()
    }

    /// Shows `frame` (nil: nothing) at the next refresh.
    func show(_ frame: ASSGPUFrame?) {
        ASSPresentationThread.shared.perform { [self] in
            latestFrame = frame
            if let clock = videoClockToShowOn() {
                showNowOnVideoClock(frame, clock: clock)
                return
            }
            present(frame, byDrive: false, force: false)
        }
    }

    /// Shows the latest frame again, after the layer's drawable size changed.
    func redisplay() {
        ASSPresentationThread.shared.perform { [self] in
            guard hasShown || latestFrame != nil else { return }
            if let clock = videoClockToShowOn() {
                showNowOnVideoClock(latestFrame, clock: clock)
                return
            }
            present(latestFrame, byDrive: false, force: true)
        }
    }

    // MARK: Video clock

    /// Puts the output on the clock. The first frame of a paused picture came before the layer had
    /// the clock, and nothing else shows it again.
    private func follow(_ clock: ASSPresentationDrive.VideoClock) -> Bool {
        videoOutput?.follow(clock.timebase) { [weak self] in
            guard let self, presentationDrive?.plan(for: rendererID) == nil else { return }
            redisplay()
        } ?? false
    }

    /// The video's clock when frames go to the video-timed output, switching outputs (and clearing
    /// the one left) when it comes or goes.
    private func videoClockToShowOn() -> ASSPresentationDrive.VideoClock? {
        let clock = videoOutput == nil ? nil : presentationDrive?.currentVideoClock
        let onVideoClock = clock != nil
        if onVideoClock != showsOnVideoClock {
            showsOnVideoClock = onVideoClock
            if onVideoClock {
                if hasShown { present(nil, byDrive: false, force: true) }
            } else {
                videoOutput?.flush(removingImage: true)
                videoOutput?.epoch = nil
                ahead?.reset()
            }
        }
        return clock
    }

    private var pixelSize: (width: Int, height: Int) {
        let size = layer.drawableSize
        return (Int(size.width.rounded()), Int(size.height.rounded()))
    }

    /// A frame from the coordinator (paused, reloading, skipping): replaces whatever waits and
    /// shows at once, stamped with the clock's time.
    private func showNowOnVideoClock(_ frame: ASSGPUFrame?, clock: ASSPresentationDrive.VideoClock) {
        guard let videoOutput else { return }
        videoOutput.epoch = nil
        ahead?.reset()
        let now = CMTimebaseGetTime(clock.timebase)
        guard follow(clock), now.isNumeric else {
            videoOutput.flush(removingImage: frame == nil)
            setShown(frame, byDrive: false)
            return
        }
        if let last = videoOutput.lastEnqueued {
            // Already showing (paused, the clock ticks it again): nothing later waits.
            if frame === videoOutput.lastFrame, CMTimeCompare(last, now) <= 0 { return }
            // Frames stamped later (drawn ahead, or before a skip back) would replace this one.
            if CMTimeCompare(last, now) >= 0 { videoOutput.flush(removingImage: false) }
        }
        let size = pixelSize
        if !videoOutput.enqueue(frame, at: now, width: size.width, height: size.height) {
            videoOutput.flush(removingImage: frame == nil)
        }
        setShown(frame, byDrive: false)
    }

    /// While playing: hands over the frames about to show, each drawn for its video frame's time, and
    /// keeps more being drawn ahead of them (`ASSFramesAhead`).
    private func driveOnVideoClock(_ clock: ASSPresentationDrive.VideoClock, refresh: CFTimeInterval) {
        guard let videoOutput, let ahead, let presentationDrive,
              let plan = presentationDrive.plan(for: rendererID), follow(clock) else { return }
        let now = CMTimebaseGetTime(clock.timebase).seconds
        guard now.isFinite else { return }
        let generation = presentationDrive.frameGeneration(for: clock)
        // A new plan (the drive taking over, a new delay), another run of frames, or the clock gone
        // back: what waits was drawn for the old one.
        if videoOutput.epoch != plan.epoch || videoOutput.generation != generation || now < lastClockTime - 0.1 {
            videoOutput.flush(removingImage: false)
            videoOutput.epoch = plan.epoch
            videoOutput.generation = generation
            ahead.reset()
        }
        lastClockTime = now
        if let changed = presentationDrive.takeRedraw() { ahead.redraw(from: changed) }
        handOverDue()
        ahead.drawNext(refresh: refresh)
    }

    /// Gives the layer the drawn frames that show soon.
    private func handOverDue() {
        guard let videoOutput, let ahead, let presentationDrive, let clock = presentationDrive.currentVideoClock,
              let plan = presentationDrive.plan(for: rendererID), videoOutput.epoch == plan.epoch else { return }
        let onScreen = CMTimebaseGetTime(clock.timebase).seconds + clock.lead
        guard onScreen.isFinite else { return }
        let through = onScreen + ASSFrameSchedule.handOver * max(1, CMTimebaseGetRate(clock.timebase))
        let size = pixelSize
        while let next = ahead.due(onScreen: onScreen, through: through) {
            guard presentationDrive.isCurrent(plan.epoch),
                  videoOutput.enqueue(next.frame, at: next.time.presentation, width: size.width, height: size.height)
            else { return }
            ahead.didHandOver(next)
            latestFrame = next.frame
            setShown(next.frame, byDrive: true)
        }
    }

    private func setShown(_ frame: ASSGPUFrame?, byDrive: Bool) {
        hasShown = true
        stateLock.withLock {
            framesShowContent = frame != nil
            framesComeFromDrive = byDrive
        }
    }

    // MARK: Presentation thread

    /// Draws and shows the frame for the refresh at `target`, while the coordinator's plan lets
    /// this thread draw. Unchanged frames (libass gives the same one again) show nothing new.
    func drive(refreshAt target: CFTimeInterval, refresh: CFTimeInterval) {
        if let clock = videoClockToShowOn() {
            driveOnVideoClock(clock, refresh: refresh)
            return
        }
        guard let presentationDrive,
              let plan = presentationDrive.plan(for: rendererID),
              let time = plan.subtitleTime(
                  atHostTime: ASSRenderCoordinator.sampleTime(ofRefreshAt: target, refresh: refresh)
              ) else { return }
        let image = renderer.renderNow(at: time)
        guard presentationDrive.isCurrent(plan.epoch) else { return }
        latestFrame = image?.gpu
        present(image?.gpu, byDrive: true, force: false)
    }

    private func present(_ frame: ASSGPUFrame?, byDrive: Bool, force: Bool) {
        if !force, frame === shownFrame, hasShown || frame == nil { return }
        guard layer.drawableSize.width >= 1, layer.drawableSize.height >= 1,
              let drawable = layer.nextDrawable() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let commands = context.queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let frame {
            Self.encode(frame, pipeline: context.pipeline, into: encoder)
        }
        encoder.endEncoding()
        if let frame {
            // The frame and its mask pages stay until the GPU has drawn with them.
            commands.addCompletedHandler { _ in withExtendedLifetime(frame) {} }
        }
        commands.present(drawable)
        commands.commit()
        shownFrame = frame
        hasShown = true
        stateLock.withLock {
            framesShowContent = frame != nil
            framesComeFromDrive = byDrive
        }
    }

    /// Draws the frame's quads in order, a batch for each run of quads on one page, into a
    /// target cleared to transparent.
    static func encode(_ frame: ASSGPUFrame, pipeline: MTLRenderPipelineState, into encoder: MTLRenderCommandEncoder) {
        guard frame.canvasWidth > 0, frame.canvasHeight > 0 else { return }
        encoder.setRenderPipelineState(pipeline)
        var canvas = SIMD2<Float>(Float(frame.canvasWidth), Float(frame.canvasHeight))
        encoder.setVertexBytes(&canvas, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        // setVertexBytes takes up to 4 KB: 80 quads of 48 bytes.
        let batchLimit = 80
        var batch: [ASSGPUQuad] = []
        batch.reserveCapacity(batchLimit)
        var batchPage = -1
        func drawBatch() {
            defer { batch.removeAll(keepingCapacity: true) }
            guard !batch.isEmpty, frame.pages.indices.contains(batchPage) else { return }
            encoder.setFragmentTexture(frame.pages[batchPage].texture, index: 0)
            batch.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                encoder.setVertexBytes(base, length: bytes.count, index: 0)
            }
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: batch.count)
        }
        for quad in frame.quads {
            if quad.page != batchPage || batch.count == batchLimit {
                drawBatch()
                batchPage = quad.page
            }
            batch.append(ASSGPUQuad(quad))
        }
        drawBatch()
    }
}
