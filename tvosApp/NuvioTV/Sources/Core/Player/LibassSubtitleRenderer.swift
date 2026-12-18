import CoreGraphics
import Foundation
import AetherEngine
import SwiftLibass

/// One drawn subtitle frame: the picture and where it goes, in points of the overlay.
struct ASSFrameImage {
    let image: CGImage
    let imageRect: CGRect
}

/// Draws ASS/SSA subtitles with libass directly.
///
/// The track is loaded once (`loadTrack`) and later lines are added to it (`appendEvents`),
/// as players like mpv do. SwiftAssRenderer, used before, could only load a whole script, so
/// every new line reloaded it. That cleared the picture of the line on screen, libass then
/// answered "unchanged", and the line stayed hidden until the next one: the last second or so
/// of a line followed closely by another went missing. Here a reload or an append keeps the
/// picture, and "unchanged" gives it again (the same instance).
///
/// All libass work of one renderer runs on its serial `queue`. libass calls of all renderers
/// are also serialized by `libassLock`, as SwiftAssRenderer did, since font setup touches
/// process-wide state.
final class LibassSubtitleRenderer: @unchecked Sendable {
    private static let libassLock = NSLock()

    private let queue = DispatchQueue(label: "nuvio.libass-subtitles", qos: .userInteractive)

    // Owned by `queue`.
    private var library: OpaquePointer?
    private var renderer: OpaquePointer?
    private var track: UnsafeMutablePointer<ASS_Track>?
    /// How many of the track's events have their ReadOrder, and the latest start among them (ms).
    private var numberedCount = 0
    private var latestNumberedStart = Int64.min
    private var currentImage: ASSFrameImage?
    private var pixelScale: CGFloat = 1

    // Main thread: the last canvas asked for, to skip repeats.
    private var requestedCanvas: (size: CGSize, scale: CGFloat)?

    /// `fontsDirectory` holds the item's fonts on disk; `fonts` (an MKV's attachments) are also
    /// handed to libass from memory. `dialogueFontScale` scales dialogue only (ASS mode Scale).
    init(
        fontsDirectory: URL,
        fonts: [FontAttachment] = [],
        dialogueFontScale: Double? = nil
    ) {
        queue.async { [weak self] in
            self?.setUp(fontsDirectory: fontsDirectory, fonts: fonts, dialogueFontScale: dialogueFontScale)
        }
    }

    deinit {
        // Work queued with a weak reference no longer runs, and none runs now (it would hold
        // a strong one), so the libass objects can go here.
        let track = self.track
        let renderer = self.renderer
        let library = self.library
        Self.libassLock.withLock {
            if let track { ass_free_track(track) }
            if let renderer { ass_renderer_done(renderer) }
            if let library { ass_library_done(library) }
        }
    }

    // MARK: - Setup

    private func setUp(fontsDirectory: URL, fonts: [FontAttachment], dialogueFontScale: Double?) {
        Self.libassLock.withLock {
            guard let library = ass_library_init() else { return }
            guard let renderer = ass_renderer_init(library) else {
                ass_library_done(library)
                return
            }
            ass_set_fonts_dir(library, fontsDirectory.path)
            for font in fonts {
                font.data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    ass_add_font(
                        library,
                        font.filename,
                        base.assumingMemoryBound(to: CChar.self),
                        Int32(raw.count)
                    )
                }
            }
            if let dialogueFontScale {
                Self.applyDialogueFontScale(dialogueFontScale, to: renderer)
            }
            // The same font setup as SwiftAssRenderer's FontConfig with the CoreText provider.
            ass_set_extract_fonts(library, 1)
            ass_set_fonts(renderer, nil, nil, Int32(ASS_FONTPROVIDER_CORETEXT.rawValue), nil, 1)
            self.library = library
            self.renderer = renderer
        }
    }

    /// Dialogue-only font scale (selective override); nil or an invalid value turns it off.
    func setDialogueFontScale(_ scale: Double?) {
        queue.async { [weak self] in
            guard let self, let renderer = self.renderer else { return }
            Self.libassLock.withLock {
                Self.applyDialogueFontScale(scale, to: renderer)
            }
        }
    }

    private static func applyDialogueFontScale(_ scale: Double?, to renderer: OpaquePointer) {
        if let scale, scale.isFinite, scale > 0 {
            ass_set_selective_style_override_enabled(
                renderer,
                Int32(ASS_OVERRIDE_BIT_SELECTIVE_FONT_SCALE.rawValue)
            )
            ass_set_font_scale(renderer, scale)
        } else {
            ass_set_selective_style_override_enabled(renderer, 0)
            ass_set_font_scale(renderer, 1)
        }
    }

    /// Lifts bottom-aligned lines by `percent` of the way to the top (libass's line position;
    /// 0 is where the script puts them). Lines at the top or in the middle, and lines placed
    /// with `\pos` or `\move` (signs), stay where they are, as in mpv's `sub-pos`.
    func setLinePosition(_ percent: Double) {
        queue.async { [weak self] in
            guard let self, let renderer = self.renderer else { return }
            Self.libassLock.withLock {
                ass_set_line_position(renderer, percent)
            }
        }
    }

    // MARK: - Canvas

    /// The overlay's size in points and the screen scale; libass draws at size × scale pixels.
    func setCanvasSize(_ size: CGSize, scale: CGFloat) {
        if let requestedCanvas, requestedCanvas.size == size, requestedCanvas.scale == scale { return }
        requestedCanvas = (size, scale)
        queue.async { [weak self] in
            guard let self, let renderer = self.renderer else { return }
            self.pixelScale = scale
            Self.libassLock.withLock {
                ass_set_frame_size(renderer, Int32(size.width * scale), Int32(size.height * scale))
            }
        }
    }

    // MARK: - Track

    /// Replaces the track with a whole script. The picture on screen stays until a frame of
    /// the new track differs from it.
    func loadTrack(content: String) {
        queue.async { [weak self] in
            guard let self, let library = self.library else { return }
            var bytes = Array(content.utf8CString)
            Self.libassLock.withLock {
                if let old = self.track { ass_free_track(old) }
                self.track = bytes.withUnsafeMutableBufferPointer { buffer -> UnsafeMutablePointer<ASS_Track>? in
                    guard let base = buffer.baseAddress else { return nil }
                    // Without the closing NUL; libass copies the text.
                    return ass_read_memory(library, base, buffer.count - 1, nil)
                }
                // A whole script comes in script order, so its events are numbered already.
                self.numberedCount = Int(self.track?.pointee.n_events ?? 0)
                self.latestNumberedStart = self.track.map(Self.latestStart) ?? .min
            }
        }
    }

    /// Adds `Dialogue:` lines to the loaded track. Nothing on screen changes until the next frame.
    func appendEvents(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        let text = lines.joined(separator: "\n")
        let size = Int32(clamping: text.utf8.count)
        queue.async { [weak self] in
            guard let self, let track = self.track else { return }
            Self.libassLock.withLock {
                text.withCString { pointer in
                    ass_process_data(track, pointer, size)
                }
                self.numberNewEvents(track)
            }
        }
    }

    /// libass stacks the events of one layer by ReadOrder. A whole script numbers them in script
    /// order (by start, then arrival), and lines added later start at 0. Lines added in start
    /// order, as playback brings them, continue the count; only a line starting before one
    /// already there (after a skip back) numbers them all again. Numbering them all for every
    /// line took longer and longer on a track with thousands of lines (motion-tracked signs are
    /// a line per frame), and the subtitles stopped updating meanwhile.
    private func numberNewEvents(_ track: UnsafeMutablePointer<ASS_Track>) {
        let count = Int(track.pointee.n_events)
        defer { numberedCount = count }
        guard count > numberedCount, let events = track.pointee.events else { return }
        var latest = latestNumberedStart
        var inOrder = true
        for index in numberedCount..<count {
            if events[index].Start < latest {
                inOrder = false
                break
            }
            latest = events[index].Start
        }
        if inOrder {
            for index in numberedCount..<count {
                events[index].ReadOrder = Int32(clamping: index)
            }
            latestNumberedStart = latest
        } else {
            Self.numberEventsAsScriptOrder(track)
            latestNumberedStart = Self.latestStart(track)
        }
    }

    private static func latestStart(_ track: UnsafeMutablePointer<ASS_Track>) -> Int64 {
        guard let events = track.pointee.events else { return .min }
        return (0..<Int(track.pointee.n_events)).reduce(Int64.min) { max($0, events[$1].Start) }
    }

    private static func numberEventsAsScriptOrder(_ track: UnsafeMutablePointer<ASS_Track>) {
        let count = Int(track.pointee.n_events)
        guard count > 0, let events = track.pointee.events else { return }
        let order = (0..<count).sorted { first, second in
            let firstStart = events[first].Start
            let secondStart = events[second].Start
            return firstStart != secondStart ? firstStart < secondStart : first < second
        }
        for (rank, index) in order.enumerated() {
            events[index].ReadOrder = Int32(clamping: rank)
        }
    }

    /// The texts of the events shown at `offset` (seconds).
    func dialogues(at offset: TimeInterval) -> [String] {
        queue.sync {
            guard let track, let events = track.pointee.events else { return [] }
            let milliseconds = offset * 1000
            return (0..<Int(track.pointee.n_events)).compactMap { index in
                let event = events[index]
                let start = Double(event.Start)
                guard start <= milliseconds,
                      milliseconds <= start + Double(event.Duration),
                      let text = event.Text else { return nil }
                return String(cString: text)
            }
        }
    }

    // MARK: - Frames

    /// Draws the frame at `offset` (seconds) and hands it over on the renderer's queue; nil when
    /// nothing shows.
    func loadFrame(offset: TimeInterval, completion: @escaping (ASSFrameImage?) -> Void) {
        queue.async { [weak self] in
            guard let self else { return completion(nil) }
            completion(self.frame(at: offset))
        }
    }

    private func frame(at offset: TimeInterval) -> ASSFrameImage? {
        guard let renderer, let track else {
            currentImage = nil
            return nil
        }
        guard offset.isFinite else { return currentImage }
        var change: Int32 = 0
        let first: UnsafeMutablePointer<ASS_Image>? = Self.libassLock.withLock {
            ass_render_frame(renderer, track, Int64(offset * 1000), &change)
        }
        guard let first else {
            currentImage = nil
            return nil
        }
        // libass compares with its previous frame: unchanged keeps the picture already made.
        if change == 0, let currentImage {
            return currentImage
        }
        currentImage = Self.compose(first, pixelScale: pixelScale)
        return currentImage
    }

    // MARK: - Compositing

#if !NUVIO_ASS_CORE_GRAPHICS
    private static let minimumChannel = Float(0.9 / 255)
    private static let maximumChannel = Float(255.9 / 255)
#endif

    /// One picture from libass's layers (each an alpha mask with one color), blended in order as
    /// SwiftAssRenderer's BlendImagePipeline does (RenderBlend.c, MIT). Debug uses Core Graphics
    /// mask drawing; Release keeps the optimized Swift blend used by the original renderer.
    private static func compose(_ first: UnsafeMutablePointer<ASS_Image>, pixelScale: CGFloat) -> ASSFrameImage? {
        var minX = Int.max
        var minY = Int.max
        var maxX = Int.min
        var maxY = Int.min
        var node: UnsafeMutablePointer<ASS_Image>? = first
        while let current = node {
            let layer = current.pointee
            if layer.w > 0, layer.h > 0 {
                minX = min(minX, Int(layer.dst_x))
                minY = min(minY, Int(layer.dst_y))
                maxX = max(maxX, Int(layer.dst_x) + Int(layer.w))
                maxY = max(maxY, Int(layer.dst_y) + Int(layer.h))
            }
            node = layer.next
        }
        guard minX < maxX, minY < maxY else { return nil }
        let width = maxX - minX
        let height = maxY - minY
        let (pixelCount, pixelCountOverflow) = width.multipliedReportingOverflow(by: height)
        guard !pixelCountOverflow,
              width <= Int.max / 4,
              pixelCount <= Int.max / 4 else { return nil }

        let image: CGImage
#if NUVIO_ASS_CORE_GRAPHICS
        let bytesPerRow = width * 4
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ).rawValue
        ) else {
            return nil
        }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        // libass destinations use a top-left origin. A bitmap CGContext has a bottom-left origin.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        // CGImage masks use inverse coverage for clipping; this decode maps mask samples back to
        // ordinary coverage values.
        let maskDecode: [CGFloat] = [1, 0]

        node = first
        while let current = node {
            let layer = current.pointee
            node = layer.next
            let layerWidth = Int(layer.w)
            let layerHeight = Int(layer.h)
            guard layerWidth > 0, layerHeight > 0, let bitmap = layer.bitmap else { continue }
            let alpha = 255 - Int(layer.color & 0xFF)
            guard alpha > 0 else { continue }
            let stride = Int(layer.stride)
            guard stride >= layerWidth else { continue }
            let (lastRowOffset, rowOffsetOverflow) = stride.multipliedReportingOverflow(by: layerHeight - 1)
            let (_, maskLengthOverflow) = lastRowOffset.addingReportingOverflow(layerWidth)
            let (maskLength, maskSizeOverflow) = layerWidth.multipliedReportingOverflow(by: layerHeight)
            guard !rowOffsetOverflow, !maskLengthOverflow, !maskSizeOverflow else { continue }

            // libass guarantees only stride * (height - 1) + width bytes. Pack each visible row
            // bottom-up because Core Graphics applies mask images bottom-up, so Core Graphics
            // never reads unspecified padding after the final row and the top-left image stays
            // aligned with libass's top-left destinations.
            let maskBytes = UnsafeMutablePointer<UInt8>.allocate(capacity: maskLength)
            for row in 0..<layerHeight {
                let packedRow = layerHeight - 1 - row
                UnsafeMutableRawPointer(maskBytes + packedRow * layerWidth).copyMemory(
                    from: UnsafeRawPointer(bitmap + row * stride),
                    byteCount: layerWidth
                )
            }
            guard let provider = CGDataProvider(
                dataInfo: nil,
                data: UnsafeRawPointer(maskBytes),
                size: maskLength,
                releaseData: { _, data, _ in
                    UnsafeMutableRawPointer(mutating: data).deallocate()
                }
            ) else {
                maskBytes.deallocate()
                continue
            }
            guard let mask = maskDecode.withUnsafeBufferPointer({ decode in
                CGImage(
                    maskWidth: layerWidth,
                    height: layerHeight,
                    bitsPerComponent: 8,
                    bitsPerPixel: 8,
                    bytesPerRow: layerWidth,
                    provider: provider,
                    decode: decode.baseAddress,
                    shouldInterpolate: false
                )
            }) else { continue }

            let originX = Int(layer.dst_x) - minX
            let originY = Int(layer.dst_y) - minY
            let rect = CGRect(x: originX, y: originY, width: layerWidth, height: layerHeight)
            let red = CGFloat((layer.color >> 24) & 0xFF) / 255
            let green = CGFloat((layer.color >> 16) & 0xFF) / 255
            let blue = CGFloat((layer.color >> 8) & 0xFF) / 255
            context.saveGState()
            context.clip(to: rect, mask: mask)
            context.setFillColor(red: red, green: green, blue: blue, alpha: CGFloat(alpha) / 255)
            context.fill(rect)
            context.restoreGState()
        }

        guard let renderedImage = context.makeImage() else { return nil }
        image = renderedImage
#else
        // Premultiplied RGBA in floats while blending.
        let blended = UnsafeMutablePointer<Float>.allocate(capacity: pixelCount * 4)
        blended.initialize(repeating: 0, count: pixelCount * 4)
        defer { blended.deallocate() }

        node = first
        while let current = node {
            let layer = current.pointee
            node = layer.next
            let layerWidth = Int(layer.w)
            let layerHeight = Int(layer.h)
            guard layerWidth > 0, layerHeight > 0, let bitmap = layer.bitmap else { continue }
            let alpha = 255 - Int(layer.color & 0xFF)
            guard alpha > 0 else { continue }
            let stride = Int(layer.stride) >= layerWidth ? Int(layer.stride) : layerWidth
            // Mask value (0...255) to coverage: the layer's alpha times mask / 255.
            let coveragePerStep = Float(alpha) / 255 / 255
            let red = Float((layer.color >> 24) & 0xFF) / 255
            let green = Float((layer.color >> 16) & 0xFF) / 255
            let blue = Float((layer.color >> 8) & 0xFF) / 255
            let originX = Int(layer.dst_x) - minX
            let originY = Int(layer.dst_y) - minY
            for row in 0..<layerHeight {
                let mask = bitmap + row * stride
                var pixel = blended + ((originY + row) * width + originX) * 4
                for column in 0..<layerWidth {
                    let step = mask[column]
                    if step != 0 {
                        let pixelAlpha = Float(step) * coveragePerStep
                        let inverse = 1 - pixelAlpha
                        pixel[3] = pixelAlpha + pixel[3] * inverse
                        pixel[0] = red * pixelAlpha + pixel[0] * inverse
                        pixel[1] = green * pixelAlpha + pixel[1] * inverse
                        pixel[2] = blue * pixelAlpha + pixel[2] * inverse
                    }
                    pixel += 4
                }
            }
        }

        // Premultiplied BGRA, 8 bits per channel. A color never exceeds its alpha.
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: pixelCount * 4)
        for index in 0..<pixelCount {
            let source = blended + index * 4
            let target = bytes + index * 4
            let coverage = Self.channel(source[3])
            if coverage == 0 {
                target[0] = 0
                target[1] = 0
                target[2] = 0
                target[3] = 0
            } else {
                target[0] = min(Self.channel(source[2]), coverage)
                target[1] = min(Self.channel(source[1]), coverage)
                target[2] = min(Self.channel(source[0]), coverage)
                target[3] = coverage
            }
        }

        guard let provider = CGDataProvider(
            dataInfo: nil,
            data: UnsafeRawPointer(bytes),
            size: pixelCount * 4,
            releaseData: { _, data, _ in data.deallocate() }
        ) else {
            bytes.deallocate()
            return nil
        }
        guard let renderedImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else { return nil }
        image = renderedImage
#endif

        let scale = pixelScale > 0 ? pixelScale : 1
        let rect = CGRect(
            x: CGFloat(minX) / scale,
            y: CGFloat(minY) / scale,
            width: CGFloat(width) / scale,
            height: CGFloat(height) / scale
        ).integral
        return ASSFrameImage(image: image, imageRect: rect)
    }

#if !NUVIO_ASS_CORE_GRAPHICS
    @inline(__always)
    private static func channel(_ value: Float) -> UInt8 {
        value > minimumChannel ? (value < maximumChannel ? UInt8(Int(value * 255)) : 255) : 0
    }
#endif
}
