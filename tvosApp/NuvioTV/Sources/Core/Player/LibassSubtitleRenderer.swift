import CoreGraphics
import QuartzCore
import Foundation
import Metal
import AetherEngine
import SwiftLibass

/// One drawn subtitle frame: a picture for each separate area of it (a line, a sign) and where
/// each goes, in points of the overlay. One picture of everything spanned the whole screen when
/// a title at the top, a sign in the middle and dialogue at the bottom showed together: about
/// 7 million pixels at 4K, 17 to 34 ms to compose each frame on an Apple TV, longer than a
/// refresh, so signs missed refreshes. VLC also draws libass output in a few small regions.
struct ASSFrameImage {
    struct Piece {
        let image: CGImage
        let rect: CGRect
    }

    let pieces: [Piece]
    /// All pieces together.
    let imageRect: CGRect
    /// The frame as the GPU draws it (`ASSMetalPresenter`), from a renderer that makes those
    /// (`outputsGPUFrames`); `pieces` is then empty.
    let gpu: ASSGPUFrame?

    init(pieces: [Piece]) {
        self.pieces = pieces
        imageRect = pieces.dropFirst().reduce(pieces.first?.rect ?? .null) { $0.union($1.rect) }
        gpu = nil
    }

    init(gpu: ASSGPUFrame, scale: CGFloat) {
        pieces = []
        self.gpu = gpu
        let scale = scale > 0 ? scale : 1
        imageRect = CGRect(
            x: CGFloat(gpu.bounds.minX) / scale,
            y: CGFloat(gpu.bounds.minY) / scale,
            width: CGFloat(gpu.bounds.maxX - gpu.bounds.minX) / scale,
            height: CGFloat(gpu.bounds.maxY - gpu.bounds.minY) / scale
        )
    }

    /// The first piece's picture (a frame with one area has just that one).
    var image: CGImage? { pieces.first?.image }
}

/// One frame for the GPU, as mpv draws libass output: each layer's mask (one byte of coverage a
/// pixel) is copied onto a page the GPU reads, and a quad for each layer, in libass's order, puts
/// its mask on the canvas in the layer's colour. Blending the quads one over another is what
/// `blend` does on the CPU, so no picture of the frame is made at all, and the masks are copied
/// once, straight from libass. The pages go back to their pool when the frame goes.
final class ASSGPUFrame: @unchecked Sendable {

    struct Quad: Equatable {
        let page: Int
        /// Where the layer goes, in canvas pixels.
        let x: Int32
        let y: Int32
        let width: Int32
        let height: Int32
        /// Where its mask is on the page.
        let u: Int32
        let v: Int32
        /// libass's RGBA, with A the transparency.
        let color: UInt32
    }

    /// The pixel size libass drew for (`setCanvasSize`).
    let canvasWidth: Int
    let canvasHeight: Int
    let pages: [ASSMaskPage]
    let quads: [Quad]
    let bounds: ASSPixelRect
    private let pool: ASSMaskPagePool?

    init(
        canvasWidth: Int,
        canvasHeight: Int,
        pages: [ASSMaskPage],
        quads: [Quad],
        bounds: ASSPixelRect,
        pool: ASSMaskPagePool?
    ) {
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
        self.pages = pages
        self.quads = quads
        self.bounds = bounds
        self.pool = pool
    }

    /// The memory its mask pages take.
    var byteCount: Int {
        pages.reduce(0) { $0 + $1.width * $1.height }
    }

    deinit {
        pool?.give(pages)
    }
}

/// A rectangle of libass pixels, maximum edges exclusive.
struct ASSPixelRect: Hashable {
    var minX: Int
    var minY: Int
    var maxX: Int
    var maxY: Int

    var area: Int { max(0, maxX - minX) * max(0, maxY - minY) }

    func union(_ other: ASSPixelRect) -> ASSPixelRect {
        ASSPixelRect(
            minX: min(minX, other.minX), minY: min(minY, other.minY),
            maxX: max(maxX, other.maxX), maxY: max(maxY, other.maxY)
        )
    }

    /// Whether the two overlap or come within `gap` pixels of each other.
    func isNear(_ other: ASSPixelRect, gap: Int) -> Bool {
        minX - gap < other.maxX && other.minX - gap < maxX
            && minY - gap < other.maxY && other.minY - gap < maxY
    }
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
    /// How much libass keeps of what it has drawn. With its own limit one renderer took 240 MB in a
    /// scene of heavy signs at 4K, and 62 MB with this one, at the same speed: what moves is drawn
    /// anew every frame anyway, and signs that stand still stayed as fast.
    private static let bitmapCacheMegabytes: Int32 = 32

    /// The libass in the app, MPVKit's, as `ass_library_version` gives it (0xMMmmpp00).
    static var libassVersion: Int32 { ass_library_version() }

    private let queue = DispatchQueue(label: "nuvio.libass-subtitles", qos: .userInteractive)

    // Owned by `queue`.
    private var library: OpaquePointer?
    private var renderer: OpaquePointer?
    private var track: UnsafeMutablePointer<ASS_Track>?
    /// How many of the track's events have their ReadOrder, and the latest start among them (ms).
    private var numberedCount = 0
    private var latestNumberedStart = Int64.min
    private var currentImage: ASSFrameImage?
    /// The previous frame's pictures with what they were made of, so an area that did not
    /// change (dialogue under a moving sign) keeps its picture instead of being blended again.
    private var previousPieces: [ComposedPiece] = []
    private var pixelScale: CGFloat = 1
    private var canvasPixelWidth = 0
    private var canvasPixelHeight = 0
    /// Frames for the GPU (`ASSFrameImage.gpu`) instead of pictures, for `ASSMetalPresenter`.
    let outputsGPUFrames: Bool

    // Main thread: the last canvas asked for, to skip repeats.
    private var requestedCanvas: (size: CGSize, scale: CGFloat)?

    /// `fontsDirectory` holds the item's fonts on disk; `fonts` (an MKV's attachments) are also
    /// handed to libass from memory. `dialogueFontScale` scales dialogue only (ASS mode Scale).
    init(
        fontsDirectory: URL,
        fonts: [FontAttachment] = [],
        dialogueFontScale: Double? = nil,
        gpuFrames: Bool = false
    ) {
        outputsGPUFrames = gpuFrames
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
            ass_set_cache_limits(renderer, 0, Self.bitmapCacheMegabytes)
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
            self.canvasPixelWidth = Int(size.width * scale)
            self.canvasPixelHeight = Int(size.height * scale)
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

    /// Draws the frame at `offset` (seconds) on the renderer's queue and hands it over there with the
    /// seconds it took: for frames drawn ahead of the picture (`ASSFramesAhead`).
    func drawFrame(at offset: TimeInterval, completion: @escaping (ASSFrameImage?, TimeInterval) -> Void) {
        queue.async { [weak self] in
            guard let self else { return completion(nil, 0) }
            // One frame follows another here for as long as it plays, so the queue may not drain.
            autoreleasepool {
                let started = CACurrentMediaTime()
                let image = self.frame(at: offset)
                completion(image, CACurrentMediaTime() - started)
            }
        }
    }

    /// Draws the frame at `offset` on the calling thread, waiting for the renderer's queue: for
    /// the presentation thread, which shows it at once.
    func renderNow(at offset: TimeInterval) -> ASSFrameImage? {
        queue.sync { frame(at: offset) }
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
        if change == 0, let currentImage { return currentImage }
        currentImage = outputsGPUFrames ? gpuFrame(first) : compose(first)
        return currentImage
    }

    // MARK: - Compositing

    /// The areas of one frame, each a picture of its own: libass layers that overlap or come
    /// near each other go together, so a picture holds no layer of another, and the order of
    /// the layers matters only inside one. Areas whose bounds touch merge until none do; past
    /// `maximumPieces`, the two whose union adds least area merge (as VLC's BuildRegions does).
    /// `members` keep libass's order.
    nonisolated static func pieceGroups(
        _ rects: [ASSPixelRect],
        gap: Int,
        maximumPieces: Int = 12
    ) -> [(members: [Int], bounds: ASSPixelRect)] {
        var groups: [(members: [Int], bounds: ASSPixelRect)] = []
        for (index, rect) in rects.enumerated() where rect.area > 0 {
            var merged = (members: [index], bounds: rect)
            var position = groups.count - 1
            while position >= 0 {
                if groups[position].bounds.isNear(merged.bounds, gap: gap) {
                    merged.members += groups[position].members
                    merged.bounds = merged.bounds.union(groups[position].bounds)
                    groups.remove(at: position)
                    position = groups.count - 1
                } else {
                    position -= 1
                }
            }
            groups.append(merged)
        }
        let limit = max(1, maximumPieces)
        while groups.count > limit {
            var best = (first: 0, second: 1, added: Int.max)
            for first in 0..<groups.count {
                for second in (first + 1)..<groups.count {
                    let union = groups[first].bounds.union(groups[second].bounds)
                    let added = union.area - groups[first].bounds.area - groups[second].bounds.area
                    if added < best.added { best = (first, second, added) }
                }
            }
            let absorbed = groups.remove(at: best.second)
            groups[best.first].members += absorbed.members
            groups[best.first].bounds = groups[best.first].bounds.union(absorbed.bounds)
            // A grown area can now touch another one.
            var changed = true
            while changed {
                changed = false
                outer: for first in 0..<groups.count {
                    for second in (first + 1)..<groups.count
                    where groups[first].bounds.isNear(groups[second].bounds, gap: 0) {
                        let other = groups.remove(at: second)
                        groups[first].members += other.members
                        groups[first].bounds = groups[first].bounds.union(other.bounds)
                        changed = true
                        break outer
                    }
                }
            }
        }
        return groups.map { (members: $0.members.sorted(), bounds: $0.bounds) }
    }

    /// One area's picture and what it was made of: each layer's place, size and color, and its
    /// mask packed row after row.
    private struct ComposedPiece {
        struct Layer: Equatable {
            let x: Int32
            let y: Int32
            let width: Int32
            let height: Int32
            let color: UInt32
        }

        let scale: CGFloat
        let bounds: ASSPixelRect
        let layers: [Layer]
        let masks: [UInt8]
        let piece: ASSFrameImage.Piece
    }

    /// The pictures of libass's layers (each an alpha mask with one color), one for each area
    /// (`pieceGroups`), blended in order as SwiftAssRenderer's BlendImagePipeline does
    /// (RenderBlend.c, MIT). Debug uses Core Graphics mask drawing; Release blends in 8 bits.
    /// An area whose layers equal those of one in the previous frame, masks compared byte for
    /// byte, keeps that picture.
    private func compose(_ first: UnsafeMutablePointer<ASS_Image>) -> ASSFrameImage? {
        var layers: [UnsafeMutablePointer<ASS_Image>] = []
        var rects: [ASSPixelRect] = []
        var node: UnsafeMutablePointer<ASS_Image>? = first
        while let current = node {
            let layer = current.pointee
            node = layer.next
            guard layer.w > 0, layer.h > 0, layer.bitmap != nil, Int(layer.stride) >= Int(layer.w),
                  255 - Int(layer.color & 0xFF) > 0 else { continue }
            layers.append(current)
            rects.append(ASSPixelRect(
                minX: Int(layer.dst_x), minY: Int(layer.dst_y),
                maxX: Int(layer.dst_x) + Int(layer.w), maxY: Int(layer.dst_y) + Int(layer.h)
            ))
        }
        guard !layers.isEmpty else {
            previousPieces = []
            return nil
        }
        let scale = pixelScale > 0 ? pixelScale : 1
        // Edges on whole points, so a picture is shown at its own size, unscaled.
        let step = max(1, Int(scale.rounded()))
        let gap = max(8, Int((16 * scale).rounded()))
        var pieces: [ASSFrameImage.Piece] = []
        var composed: [ComposedPiece] = []
        for group in Self.pieceGroups(rects, gap: gap) {
            let members = group.members.map { layers[$0] }
            let bounds = ASSPixelRect(
                minX: Self.floor(group.bounds.minX, to: step),
                minY: Self.floor(group.bounds.minY, to: step),
                maxX: Self.ceil(group.bounds.maxX, to: step),
                maxY: Self.ceil(group.bounds.maxY, to: step)
            )
            let description = members.map { pointer in
                let layer = pointer.pointee
                return ComposedPiece.Layer(
                    x: layer.dst_x, y: layer.dst_y, width: layer.w, height: layer.h, color: layer.color
                )
            }
            if let kept = previousPieces.first(where: {
                $0.scale == scale && $0.bounds == bounds && $0.layers == description
                    && Self.masks(of: members, equal: $0.masks)
            }) {
                pieces.append(kept.piece)
                composed.append(kept)
                continue
            }
            guard let image = Self.composePiece(members, bounds: bounds) else { continue }
            let piece = ASSFrameImage.Piece(
                image: image,
                rect: CGRect(
                    x: CGFloat(bounds.minX) / scale,
                    y: CGFloat(bounds.minY) / scale,
                    width: CGFloat(bounds.maxX - bounds.minX) / scale,
                    height: CGFloat(bounds.maxY - bounds.minY) / scale
                )
            )
            pieces.append(piece)
            composed.append(ComposedPiece(
                scale: scale, bounds: bounds, layers: description,
                masks: Self.packedMasks(of: members), piece: piece
            ))
        }
        previousPieces = composed
        return pieces.isEmpty ? nil : ASSFrameImage(pieces: pieces)
    }

    /// The frame for the GPU: the layers' masks copied onto pages, and a quad for each layer.
    private func gpuFrame(_ first: UnsafeMutablePointer<ASS_Image>) -> ASSFrameImage? {
        var layers: [ASS_Image] = []
        var node: UnsafeMutablePointer<ASS_Image>? = first
        while let current = node {
            let layer = current.pointee
            node = layer.next
            guard layer.w > 0, layer.h > 0, layer.bitmap != nil, Int(layer.stride) >= Int(layer.w),
                  255 - Int(layer.color & 0xFF) > 0 else { continue }
            layers.append(layer)
        }
        guard !layers.isEmpty, let pool = ASSGPUContext.ready?.maskPages else { return nil }
        let widest = layers.reduce(0) { max($0, Int($1.w)) }
        let packing = Self.packMasks(
            layers.map { (width: Int($0.w), height: Int($0.h)) },
            pageWidth: min(4096, max(1024, widest)),
            maximumPageHeight: 4096
        )
        var pages: [ASSMaskPage] = []
        for size in packing.pages {
            guard let page = pool.take(width: size.width, height: size.height) else {
                pool.give(pages)
                return nil
            }
            pages.append(page)
        }
        var quads: [ASSGPUFrame.Quad] = []
        quads.reserveCapacity(layers.count)
        var bounds: ASSPixelRect?
        for (index, layer) in layers.enumerated() {
            guard let bitmap = layer.bitmap else { continue }
            let spot = packing.spots[index]
            let width = Int(layer.w)
            pages[spot.page].write(
                bitmap, stride: Int(layer.stride), x: spot.x, y: spot.y, width: width, height: Int(layer.h)
            )
            quads.append(ASSGPUFrame.Quad(
                page: spot.page, x: layer.dst_x, y: layer.dst_y, width: layer.w, height: layer.h,
                u: Int32(spot.x), v: Int32(spot.y), color: layer.color
            ))
            let rect = ASSPixelRect(
                minX: Int(layer.dst_x), minY: Int(layer.dst_y),
                maxX: Int(layer.dst_x) + width, maxY: Int(layer.dst_y) + Int(layer.h)
            )
            bounds = bounds.map { $0.union(rect) } ?? rect
        }
        guard let bounds else {
            pool.give(pages)
            return nil
        }
        let frame = ASSGPUFrame(
            canvasWidth: canvasPixelWidth,
            canvasHeight: canvasPixelHeight,
            pages: pages,
            quads: quads,
            bounds: bounds,
            pool: pool
        )
        return ASSFrameImage(gpu: frame, scale: pixelScale)
    }

    /// Where each mask goes on the pages of an `ASSGPUFrame`: in rows, tallest first, on pages
    /// `pageWidth` wide and at most `maximumPageHeight` high, `padding` apart. A mask too big for
    /// that gets a page of its own. Each page is as big as what is on it.
    nonisolated static func packMasks(
        _ sizes: [(width: Int, height: Int)],
        pageWidth: Int,
        maximumPageHeight: Int,
        padding: Int = 1
    ) -> (spots: [(page: Int, x: Int, y: Int)], pages: [(width: Int, height: Int)]) {
        var spots = [(page: Int, x: Int, y: Int)](repeating: (0, 0, 0), count: sizes.count)
        var pages: [(width: Int, height: Int)] = []
        var rowPage: Int?
        var x = 0
        var rowY = 0
        var rowHeight = 0
        let order = sizes.indices.sorted {
            sizes[$0].height != sizes[$1].height ? sizes[$0].height > sizes[$1].height : $0 < $1
        }
        for index in order {
            let (width, height) = sizes[index]
            if width > pageWidth || height > maximumPageHeight {
                spots[index] = (pages.count, 0, 0)
                pages.append((width, height))
                continue
            }
            if rowPage != nil, x > 0, x + width > pageWidth {
                rowY += rowHeight + padding
                x = 0
                rowHeight = 0
            }
            if rowPage == nil || rowY + height > maximumPageHeight {
                rowPage = pages.count
                pages.append((0, 0))
                x = 0
                rowY = 0
                rowHeight = 0
            }
            guard let page = rowPage else { continue }
            spots[index] = (page, x, rowY)
            pages[page] = (max(pages[page].width, x + width), max(pages[page].height, rowY + height))
            x += width + padding
            rowHeight = max(rowHeight, height)
        }
        return (spots, pages)
    }

    /// The layers' masks, each row of each layer one after another (libass pads rows to its
    /// stride).
    private static func packedMasks(of layers: [UnsafeMutablePointer<ASS_Image>]) -> [UInt8] {
        let total = layers.reduce(0) { $0 + Int($1.pointee.w) * Int($1.pointee.h) }
        var masks = [UInt8](repeating: 0, count: total)
        masks.withUnsafeMutableBytes { buffer in
            guard var target = buffer.baseAddress else { return }
            for pointer in layers {
                let layer = pointer.pointee
                guard let bitmap = layer.bitmap else { continue }
                let width = Int(layer.w)
                for row in 0..<Int(layer.h) {
                    target.copyMemory(from: bitmap + row * Int(layer.stride), byteCount: width)
                    target += width
                }
            }
        }
        return masks
    }

    private static func masks(of layers: [UnsafeMutablePointer<ASS_Image>], equal packed: [UInt8]) -> Bool {
        packed.withUnsafeBytes { buffer in
            guard var stored = buffer.baseAddress else { return layers.isEmpty }
            var remaining = buffer.count
            for pointer in layers {
                let layer = pointer.pointee
                guard let bitmap = layer.bitmap else { return false }
                let width = Int(layer.w)
                for row in 0..<Int(layer.h) {
                    guard remaining >= width,
                          memcmp(bitmap + row * Int(layer.stride), stored, width) == 0 else { return false }
                    stored += width
                    remaining -= width
                }
            }
            return remaining == 0
        }
    }

    private static func floor(_ value: Int, to step: Int) -> Int {
        value >= 0 ? value / step * step : -((-value + step - 1) / step * step)
    }

    private static func ceil(_ value: Int, to step: Int) -> Int {
        -floor(-value, to: step)
    }

    /// One area's picture: `layers` in libass's order, inside `bounds`.
    private static func composePiece(_ layers: [UnsafeMutablePointer<ASS_Image>], bounds: ASSPixelRect) -> CGImage? {
        let minX = bounds.minX
        let minY = bounds.minY
        let width = bounds.maxX - bounds.minX
        let height = bounds.maxY - bounds.minY
        guard width > 0, height > 0 else { return nil }
        let (pixelCount, pixelCountOverflow) = width.multipliedReportingOverflow(by: height)
        guard !pixelCountOverflow,
              width <= Int.max / 4,
              pixelCount <= Int.max / 4 else { return nil }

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

        for current in layers {
            let layer = current.pointee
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

        return context.makeImage()
#else
        // Premultiplied BGRA, 8 bits per channel, blended in place: each layer touches only its
        // own pixels (a float buffer of the whole picture, converted afterwards, cost several
        // times more).
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: pixelCount * 4)
        bytes.initialize(repeating: 0, count: pixelCount * 4)

        for current in layers {
            let layer = current.pointee
            let layerWidth = Int(layer.w)
            let layerHeight = Int(layer.h)
            guard layerWidth > 0, layerHeight > 0, let bitmap = layer.bitmap else { continue }
            let originX = Int(layer.dst_x) - minX
            let originY = Int(layer.dst_y) - minY
            guard originX >= 0, originY >= 0,
                  originX + layerWidth <= width, originY + layerHeight <= height else { continue }
            blend(
                mask: bitmap, stride: Int(layer.stride), width: layerWidth, height: layerHeight,
                color: layer.color, into: bytes + (originY * width + originX) * 4, pixelsPerRow: width
            )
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
        return CGImage(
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
        )
#endif
    }

    /// Blends one libass layer (an alpha mask in one RGBA color, alpha inverted as libass gives
    /// it) over premultiplied BGRA pixels starting at `pixels`, `pixelsPerRow` wide.
    nonisolated static func blend(
        mask: UnsafePointer<UInt8>,
        stride: Int,
        width: Int,
        height: Int,
        color: UInt32,
        into pixels: UnsafeMutablePointer<UInt8>,
        pixelsPerRow: Int
    ) {
        let alpha = 255 - Int(color & 0xFF)
        guard alpha > 0, width > 0, height > 0 else { return }
        let stride = max(stride, width)
        let red = Int((color >> 24) & 0xFF)
        let green = Int((color >> 16) & 0xFF)
        let blue = Int((color >> 8) & 0xFF)
        for row in 0..<height {
            let maskRow = mask + row * stride
            var pixel = pixels + row * pixelsPerRow * 4
            for column in 0..<width {
                let maskStep = Int(maskRow[column])
                if maskStep != 0 {
                    // Coverage 0...255: the layer's alpha times the mask.
                    let coverage = divideBy255(maskStep * alpha)
                    let inverse = 255 - coverage
                    // A color never exceeds its alpha.
                    let newAlpha = coverage + divideBy255(Int(pixel[3]) * inverse)
                    pixel[0] = UInt8(min(divideBy255(blue * coverage + Int(pixel[0]) * inverse), newAlpha))
                    pixel[1] = UInt8(min(divideBy255(green * coverage + Int(pixel[1]) * inverse), newAlpha))
                    pixel[2] = UInt8(min(divideBy255(red * coverage + Int(pixel[2]) * inverse), newAlpha))
                    pixel[3] = UInt8(newAlpha)
                }
                pixel += 4
            }
        }
    }

    /// `value / 255` rounded, for 0...65025.
    @inline(__always)
    private nonisolated static func divideBy255(_ value: Int) -> Int {
        (value + 128 + ((value + 128) >> 8)) >> 8
    }
}
