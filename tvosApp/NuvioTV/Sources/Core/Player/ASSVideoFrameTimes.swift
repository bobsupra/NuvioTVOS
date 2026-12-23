import AetherEngine
import CoreMedia
import Foundation

/// A frame to draw subtitles for: when it shows, and which subtitles belong on it.
struct ASSFrameTime: Equatable {
    /// On the clock the subtitle layer follows. The system shows the subtitles stamped with it on
    /// the refresh it shows the video frame of the same time on.
    let presentation: CMTime
    /// The subtitle time (source time less the subtitle delay), in seconds.
    let subtitle: Double
}

// MARK: - AVPlayer's route

/// The times of the frames the engine has muxed for AVPlayer, each on both axes: when AVPlayer shows
/// it (item) and what it is in the source (the subtitles' axis). One list for the item, shared by
/// both subtitle channels. The engine muxes well ahead of the picture and reports a frame once, so
/// the list is kept from the start of playback, subtitles on or not. A title opened again reports
/// all the segments kept from the last time at once, before the first new frame.
final class ASSItemFrameTimes: @unchecked Sendable {
    /// 24 bytes, as there are many of them.
    private struct Entry {
        private let value: Int64
        let source: Double
        private let timescale: Int32

        init(item: CMTime, source: Double) {
            value = item.value
            timescale = item.timescale
            self.source = source
        }

        var item: CMTime { CMTime(value: value, timescale: timescale) }
        var seconds: Double { Double(value) / Double(timescale) }
    }

    /// Frames kept: three hours at 24 fps, 6 MB, as a title opened again can report a whole film and
    /// go on in the middle of it. Where the list has none (a skip back past them) subtitles go by
    /// the refresh instead (`ASSPresentationDrive.framesToDraw`).
    static let capacity = 260_000
    /// Closer together than this they are the same frame.
    private static let sameFrame = 0.002
    /// A frame stays on screen until the next; with none for this long the list does not know the
    /// frames here.
    private static let longestFrame = 2.0
    /// The item axis measured during playback can differ from the one a frame was written with
    /// (`PresentationAxisMap`); below this they are the same.
    private static let axisTolerance = 0.004

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var epoch: UInt64?
    /// The earliest frame of `epoch`; the ones before it are from earlier epochs.
    private var epochStart = Double.infinity

    /// A muxed frame, in decode order. A newer epoch (the engine started muxing again, after a skip)
    /// writes everything from its first frame on anew, so the older frames there go; those before it
    /// stay, they can still play.
    func note(source: CMTime, item: CMTime, epoch: UInt64) {
        guard source.isNumeric, item.isNumeric else { return }
        let entry = Entry(item: item, source: source.seconds)
        lock.lock()
        defer { lock.unlock() }
        if let current = self.epoch, epoch < current { return }
        if self.epoch != epoch {
            self.epoch = epoch
            entries.removeSubrange(index(from: entry.seconds - Self.sameFrame)...)
            epochStart = entry.seconds
        } else if entry.seconds < epochStart {
            // A B-frame shown before the first one muxed.
            entries.removeSubrange(index(from: entry.seconds - Self.sameFrame)..<index(from: epochStart))
            epochStart = entry.seconds
        }
        // A segment reported from the last time and then muxed again: the later report counts.
        let position = index(from: entry.seconds - Self.sameFrame)
        if position < entries.count, entries[position].seconds < entry.seconds + Self.sameFrame {
            entries[position] = entry
        } else {
            entries.insert(entry, at: position)
        }
        if entries.count > Self.capacity { entries.removeFirst(Self.capacity / 6) }
    }

    /// The first entry at or after `seconds`.
    private func index(from seconds: Double) -> Int {
        // Nearly always the end: frames come in decode order.
        var low = 0, high = entries.count
        while low < high {
            let middle = (low + high) / 2
            if entries[middle].seconds < seconds { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// The frames after `after` up to `through`, or with `after` nil from the one on screen at
    /// `onScreen`, at most `limit`. Nil when the list does not know the frame on screen.
    func frames(
        after: CMTime?, onScreen: Double, through: Double, limit: Int, delay: Double, axis: PresentationAxisMap
    ) -> [ASSFrameTime]? {
        lock.lock()
        defer { lock.unlock() }
        var shown = index(from: onScreen.nextUp) - 1
        guard entries.indices.contains(shown) else { return nil }
        // Where AVPlayer really has this stretch, against where it was written.
        let shift = correction(of: entries[shown], axis: axis)
        if shift != 0 {
            shown = index(from: (onScreen - shift).nextUp) - 1
            guard entries.indices.contains(shown) else { return nil }
        }
        guard onScreen - entries[shown].seconds - shift < Self.longestFrame else { return nil }

        var position = shown
        if let after { position = max(shown, index(from: after.seconds - shift) - 1) }
        var frames: [ASSFrameTime] = []
        while position < entries.count, frames.count < limit {
            let entry = entries[position]
            position += 1
            let correction = correction(of: entry, axis: axis)
            let presentation = correction == 0
                ? entry.item
                : CMTimeAdd(entry.item, CMTime(seconds: correction, preferredTimescale: 1_000_000))
            if let after, CMTimeCompare(presentation, after) <= 0 { continue }
            guard presentation.seconds <= through else { break }
            frames.append(ASSFrameTime(presentation: presentation, subtitle: entry.source - delay))
        }
        return frames
    }

    private func correction(of entry: Entry, axis: PresentationAxisMap) -> Double {
        guard let source = axis.sourceSeconds(forItemSeconds: entry.seconds) else { return 0 }
        let difference = entry.source - source
        return abs(difference) > Self.axisTolerance ? difference : 0
    }
}

// MARK: - Drawing ahead

/// What to draw next, and when a drawn frame has been overtaken.
enum ASSFrameSchedule {
    /// How far ahead of the picture frames are drawn. A scene that takes longer to draw than it
    /// shows uses this up before the first frame is skipped.
    static let horizon = 1.0
    /// The same for streams whose frames are not known, where every refresh gets one.
    static let refreshHorizon = 0.3
    /// How far ahead a drawn frame goes to the layer, each a picture of the whole screen.
    static let handOver = 0.12
    /// Room for the GPU to put the masks together.
    static let compositing = 0.004

    /// Which of `frames` (in order) to draw: the first that can be ready when it shows. Those before
    /// it are skipped. Drawn one after another whatever their time, as before, a scene slower than
    /// the video put each frame later than the one before, and the subtitles came seconds late.
    /// `ready` is the clock's time a frame drawn from now on is done at.
    static func next(_ frames: [ASSFrameTime], ready: Double) -> ASSFrameTime? {
        frames.first { $0.presentation.seconds >= ready } ?? frames.last
    }

    /// The time the next frame is expected to take: the last one's, falling off over a few easier
    /// ones, since a heavy sign often takes turns with an unchanged frame.
    static func expectedCost(after cost: Double, previous: Double) -> Double {
        max(cost, previous * 0.8)
    }
}

/// Draws a channel's frames ahead of the picture, one after another on the renderer's queue, and
/// keeps them until they go to the layer. What waits is libass's masks, a few MB for a heavy frame,
/// not pictures of the screen (33 MB each at 4K).
final class ASSFramesAhead: @unchecked Sendable {
    struct Drawn {
        let time: ASSFrameTime
        let frame: ASSGPUFrame?
    }

    /// Mask pages kept waiting, about; at least `leastFrames` whatever they take.
    private static let maximumBytes = 48 << 20
    private static let leastFrames = 3

    private let renderer: LibassSubtitleRenderer
    private let drive: ASSPresentationDrive
    /// Called on the renderer's queue when a frame is due to go to the layer now.
    private let onDue: () -> Void

    private let lock = NSLock()
    private var drawn: [Drawn] = []
    /// The last frame drawn, being drawn, or gone to the layer.
    private var latest: CMTime?
    private var handedOver: CMTime?
    /// The frame being drawn, nil once what it was drawn from is out of date.
    private var drawing: ASSFrameTime?
    private var isDrawing = false
    private var cost = 0.0
    private var refresh = 1.0 / 60

    init(renderer: LibassSubtitleRenderer, drive: ASSPresentationDrive, onDue: @escaping () -> Void) {
        self.renderer = renderer
        self.drive = drive
        self.onDue = onDue
    }

    /// Starts over from the frame on screen (a skip, a pause, a new delay).
    func reset() {
        lock.withLock {
            drawn.removeAll()
            latest = nil
            handedOver = nil
            drawing = nil
        }
    }

    /// Draws the waiting frames from `subtitle` on again: the script or its style changed there.
    func redraw(from subtitle: Double) {
        lock.withLock {
            if let drawing, drawing.subtitle >= subtitle { self.drawing = nil }
            drawn.removeAll { $0.time.subtitle >= subtitle }
            latest = drawing?.presentation ?? drawn.last?.time.presentation ?? handedOver
        }
    }

    /// The next frame for the layer, up to `through`. One whose successor should be on screen
    /// already (at `onScreen`) is passed over.
    func due(onScreen: Double, through: Double) -> Drawn? {
        lock.withLock {
            while drawn.count > 1, drawn[1].time.presentation.seconds <= onScreen { drawn.removeFirst() }
            guard let first = drawn.first, first.time.presentation.seconds <= through else { return nil }
            return first
        }
    }

    func didHandOver(_ frame: Drawn) {
        lock.withLock {
            guard let first = drawn.first, first.time == frame.time else { return }
            drawn.removeFirst()
            handedOver = frame.time.presentation
        }
    }

    /// Draws the next frame if there is one to draw and none is being drawn; when it is done the one
    /// after follows, without waiting for a refresh.
    func drawNext(refresh: Double? = nil) {
        guard let plan = drive.plan(for: ObjectIdentifier(renderer)), let clock = drive.currentVideoClock else { return }
        let now = CMTimebaseGetTime(clock.timebase).seconds
        guard now.isFinite else { return }
        let rate = max(0, CMTimebaseGetRate(clock.timebase))
        lock.lock()
        if let refresh { self.refresh = refresh }
        guard !isDrawing, hasRoom else {
            lock.unlock()
            return
        }
        let onScreen = now + clock.lead
        let frames = drive.framesToDraw(
            after: latest, plan: plan, clock: clock, onScreen: onScreen, rate: rate, refresh: self.refresh
        )
        // The first after a skip or a pause is the one on screen, late or not.
        let ready = onScreen + (cost + ASSFrameSchedule.compositing) * rate
        guard let next = latest == nil ? frames.first : ASSFrameSchedule.next(frames, ready: ready) else {
            lock.unlock()
            return
        }
        isDrawing = true
        drawing = next
        latest = next.presentation
        lock.unlock()
        renderer.drawFrame(at: next.subtitle + 0.0005) { [weak self] image, cost in
            self?.finish(next, image: image, cost: cost, epoch: plan.epoch)
        }
    }

    private var hasRoom: Bool {
        guard drawn.count >= Self.leastFrames else { return true }
        var bytes = 0
        var previous: ASSGPUFrame?
        for frame in drawn {
            if let frame = frame.frame, frame !== previous { bytes += frame.byteCount }
            previous = frame.frame
        }
        return bytes < Self.maximumBytes
    }

    private func finish(_ time: ASSFrameTime, image: ASSFrameImage?, cost: Double, epoch: Int) {
        let isCurrent = drive.isCurrent(epoch)
        let kept = lock.withLock { () -> Bool in
            isDrawing = false
            self.cost = ASSFrameSchedule.expectedCost(after: cost, previous: self.cost)
            guard isCurrent, drawing == time else { return false }
            drawing = nil
            drawn.append(Drawn(time: time, frame: image?.gpu))
            return true
        }
        if kept, let clock = drive.currentVideoClock {
            let now = CMTimebaseGetTime(clock.timebase).seconds
            let rate = max(1, CMTimebaseGetRate(clock.timebase))
            if time.presentation.seconds <= now + clock.lead + ASSFrameSchedule.handOver * rate { onDue() }
        }
        drawNext()
    }
}
