import AetherEngine
import Foundation
import os

/// What `MPVSound` needs of mpv.
@MainActor
protocol MPVSoundRecorder: AnyObject {
    /// mpv's `stream-record`: what it loads is also written there. Nil ends it.
    func record(to path: String?)
    /// How far mpv has loaded, in seconds of the file. Nil while it isn't at one.
    var loadedUntil: Double? { get }
    var hasLoadedAll: Bool { get }
    var playedUntil: Double { get }
}

/// The sound mpv has loaded. mpv plays it on its own, but it can write whatever it loads to a file as well,
/// ahead of playback and without loading anything twice. That file is a pipe here. mpv counts the time in it
/// from where the recording began, so `MPVSoundClock` tells where in the video that is.
@MainActor
final class MPVSound {
    private struct Recording {
        let pipe: MPVSoundPipe
        let sound: MPVRecordedSound
    }

    private struct Listener {
        let continuation: AsyncStream<AudioTapBuffer>.Continuation
        let end: Double
    }

    private weak var recorder: MPVSoundRecorder?
    private var recording: Recording?
    private var listeners: [UUID: Listener] = [:]
    private var checking: Task<Void, Never>?
    private var isHopeless = false
    private var withoutSound = 0
    private var silentChecks = 0
    private var unheardChecks = 0
    private var loadedBefore = 0.0

    private static let interval = Duration.milliseconds(250)
    private static let tries = 3
    /// Loading goes on, and nothing is heard: five seconds.
    private static let silentLimit = 20
    /// Nobody came to listen: fifteen seconds of playback.
    private static let unheardLimit = 60

    /// For mpv to record to from the file's first packet on.
    let path: String?

    init(recorder: MPVSoundRecorder) {
        self.recorder = recorder
        let first = Self.makeRecording(start: 0)
        (recording, path) = (first, first?.pipe.path)
        read(first)
        checking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.interval)
                guard !Task.isCancelled else { return }
                self?.check()
            }
        }
    }

    /// Whatever was loaded since the file was opened, or since the last listener left, and what comes, up to
    /// `end` seconds of the video.
    func listen(upTo end: Double) -> (id: UUID, stream: AsyncStream<AudioTapBuffer>) {
        let id = UUID()
        // As much as mpv has loaded ahead at most.
        let (stream, continuation) = AsyncStream.makeStream(of: AudioTapBuffer.self)
        listeners[id] = Listener(continuation: continuation, end: end)
        shareListeners()
        return (id, stream)
    }

    func stopListening(_ id: UUID) {
        listeners.removeValue(forKey: id)?.continuation.finish()
        shareListeners()
        if listeners.isEmpty { end() }
    }

    /// Before mpv goes there. What it has loaded already it doesn't record again.
    func willSeek(to seconds: Double) {
        guard let recorder else { return }
        if seconds < recorder.playedUntil || seconds >= recorder.loadedUntil ?? 0 { end() }
    }

    func stop() {
        checking?.cancel()
        end()
        listeners.values.forEach { $0.continuation.finish() }
        listeners = [:]
    }

    private func shareListeners() {
        recording?.sound.set(listeners: listeners.values.map { ($0.continuation, $0.end) })
    }

    private static func makeRecording(start: Double?) -> Recording? {
        do {
            return Recording(pipe: try MPVSoundPipe(), sound: MPVRecordedSound(start: start))
        } catch {
            print("[MPVSound] No pipe: \(error)")
            return nil
        }
    }

    private func read(_ recording: Recording?) {
        guard let recording else {
            isHopeless = true
            return
        }
        recording.pipe.read(into: recording.sound) { [weak self] pipe in
            Task { @MainActor in self?.ended(pipe) }
        }
    }

    /// Where it goes on isn't known until mpv has loaded something.
    private func goOn() {
        recording = Self.makeRecording(start: nil)
        silentChecks = 0
        read(recording)
        shareListeners()
        if let recording { recorder?.record(to: recording.pipe.path) }
    }

    /// `check` goes on with another one while somebody still listens.
    private func end() {
        guard let ending = recording else { return }
        recording = nil
        ending.sound.stop()
        recorder?.record(to: nil)
        ending.pipe.close()
    }

    private func check() {
        guard !isHopeless, let recorder, let loaded = recorder.loadedUntil else { return }
        let hasLoadedMore = loaded != loadedBefore
        loadedBefore = loaded
        guard let recording else {
            if !recorder.hasLoadedAll, isWanted(from: loaded) { goOn() }
            return
        }
        if listeners.isEmpty, recorder.playedUntil > 0 {
            unheardChecks += 1
            if unheardChecks >= Self.unheardLimit { return end() }
        }
        // Read before mpv is asked again, so what was heard is never ahead of what was loaded.
        if let heard = recording.sound.heardUntil {
            guard let loaded = recorder.loadedUntil else { return }
            let isThere = recording.sound.check(loaded: loaded, heard: heard, at: ProcessInfo.processInfo.systemUptime)
            let isOver = recording.sound.start.map { !listeners.isEmpty && !isWanted(from: $0 + heard) } ?? false
            if !isThere || isOver { end() }
        } else if hasLoadedMore {
            silentChecks += 1
            if silentChecks >= Self.silentLimit { failed() }
        }
    }

    private func isWanted(from seconds: Double) -> Bool {
        listeners.values.contains { $0.end > seconds }
    }

    /// mpv has closed it: another audio track plays, or the file is over.
    private func ended(_ pipe: MPVSoundPipe) {
        guard let recording, recording.pipe === pipe else { return }
        if recording.sound.heardUntil != nil { end() } else { failed() }
    }

    /// It can't be recorded or not read, or it was too late for this file.
    private func failed() {
        withoutSound += 1
        isHopeless = withoutSound >= Self.tries
        end()
    }
}

/// One recording's sound. What is heard before somebody listens, or before its time is known, waits.
final class MPVRecordedSound: Sendable {
    private struct State {
        var clock: MPVSoundClock
        var heardUntil: Double?
        var waiting: [AudioTapBuffer] = []
        var waitingSeconds = 0.0
        var listeners: [(continuation: AsyncStream<AudioTapBuffer>.Continuation, end: Double)] = []
        var isOver = false
    }

    private let state: OSAllocatedUnfairLock<State>
    /// 35 MB, until the first picture shows.
    private static let longestWait = 180.0

    init(start: Double?) {
        state = OSAllocatedUnfairLock(uncheckedState: State(clock: MPVSoundClock(start: start)))
    }

    /// In seconds of the recording.
    var heardUntil: Double? { state.withLock { $0.heardUntil } }
    /// In seconds of the video.
    var start: Double? { state.withLock { $0.clock.start } }

    /// False when the recording went on somewhere else meanwhile.
    func check(loaded: Double, heard: Double, at now: Double) -> Bool {
        state.withLock {
            let isThere = $0.clock.check(heard: heard, loaded: loaded, at: now)
            Self.handOver(&$0)
            return isThere
        }
    }

    func set(listeners: [(AsyncStream<AudioTapBuffer>.Continuation, Double)]) {
        state.withLockUnchecked {
            $0.listeners = listeners.map { (continuation: $0.0, end: $0.1) }
            Self.handOver(&$0)
        }
    }

    /// mpv may be somewhere else already.
    func stop() {
        state.withLock {
            $0.isOver = true
            $0.waiting = []
        }
    }

    /// On the pipe's thread. False once nobody needs more.
    func hear(_ sound: AudioTapBuffer) -> Bool {
        state.withLockUnchecked {
            guard !$0.isOver else { return false }
            let seconds = Double(sound.buffer.frameLength) / sound.buffer.format.sampleRate
            $0.heardUntil = sound.sourceTime + seconds
            if $0.waitingSeconds < Self.longestWait {
                $0.waiting.append(sound)
                $0.waitingSeconds += seconds
            }
            Self.handOver(&$0)
            return true
        }
    }

    private static func handOver(_ state: inout State) {
        guard let start = state.clock.start, !state.listeners.isEmpty else { return }
        for sound in state.waiting {
            // Filled on the first read, which two listeners at once would both do (see PlaybackAudioTapBroker).
            _ = sound.buffer.floatChannelData
            let time = start + sound.sourceTime
            let moved = AudioTapBuffer(buffer: sound.buffer, sourceTime: time, discontinuity: sound.discontinuity, channels: sound.channels)
            for listener in state.listeners where listener.end > time { listener.continuation.yield(moved) }
        }
        state.waiting = []
        state.waitingSeconds = 0
    }
}

/// Where in the video a recording of mpv's began. It writes no more than a moment after it has loaded something,
/// so that is how far it has loaded less how far the recording goes, once it doesn't load at full speed any more.
struct MPVSoundClock {
    /// In seconds of the video; nil until it is known.
    private(set) var start: Double?
    private var seen: [(at: Double, loaded: Double, told: Double)] = []
    private var wrong = 0

    private static let stretch = 1.5
    private static let fewestChecks = 5
    /// Seconds of the video loaded in one, at most: twice as fast as it plays, and mpv loads in batches.
    private static let fastest = 4.0
    private static let longestDelay = 6.0
    private static let wrongChecks = 3

    init(start: Double?) {
        self.start = start
    }

    /// False when the recording went on somewhere else meanwhile.
    mutating func check(heard: Double, loaded: Double, at now: Double) -> Bool {
        guard heard > 0 else { return true }
        let told = loaded - heard
        if let start {
            wrong = told < start - 1 || told > start + Self.longestDelay ? wrong + 1 : 0
            return wrong < Self.wrongChecks
        }
        seen.append((now, loaded, told))
        seen.removeAll { now - $0.at > Self.stretch }
        guard let first = seen.first, seen.count >= Self.fewestChecks,
              loaded - first.loaded <= (now - first.at) * Self.fastest else { return true }
        start = max(0, seen.map(\.told).min() ?? 0)
        return true
    }
}

/// A pipe mpv writes to as if it were a Matroska file. mpv stands still while the pipe is full, so it is read to its
/// end whatever happens, and it is gone before anybody stops reading: mpv would wait for a reader, or fill the disk.
final class MPVSoundPipe: @unchecked Sendable {
    let path: String
    private let folder: URL
    private let lock = NSLock()
    /// Without a writer the reader would be at the end. This is one until mpv is.
    private var holder: Int32
    private let input: Int32

    struct Failure: Error { let code: Int32 }

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("mpv-sound-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        path = folder.appendingPathComponent("sound.mkv").path
        guard mkfifo(path, S_IRUSR | S_IWUSR) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: folder)
            throw Failure(code: code)
        }
        holder = open(path, O_RDWR)
        input = open(path, O_RDONLY)
        guard holder >= 0, input >= 0 else {
            let code = errno
            [holder, input].filter { $0 >= 0 }.forEach { Darwin.close($0) }
            try? FileManager.default.removeItem(at: folder)
            throw Failure(code: code)
        }
    }

    /// On a thread of its own, until mpv closes it.
    func read(into sound: MPVRecordedSound, onEnd: @escaping @Sendable (MPVSoundPipe) -> Void) {
        let thread = Thread { [self] in
            do {
                try RecordedSound.read(Reader(input: input, onFirstByte: close), onSound: sound.hear)
            } catch {
                print("[MPVSound] Can't be read: \(error)")
            }
            var rest = [UInt8](repeating: 0, count: 256 * 1024)
            while Self.read(input, &rest, rest.count) > 0 {}
            Darwin.close(input)
            onEnd(self)
        }
        thread.name = "MPVSound"
        thread.qualityOfService = .utility
        thread.stackSize = 1 << 20
        thread.start()
    }

    /// mpv can't open it any more. If it has, it is read until mpv closes it.
    func close() {
        lock.withLock {
            guard holder >= 0 else { return }
            try? FileManager.default.removeItem(at: folder)
            Darwin.close(holder)
            holder = -1
        }
    }

    private static func read(_ input: Int32, _ bytes: UnsafeMutablePointer<UInt8>, _ count: Int) -> Int {
        while true {
            let size = Darwin.read(input, bytes, count)
            if size >= 0 || errno != EINTR { return size }
        }
    }

    private final class Reader: IOReader, @unchecked Sendable {
        private let input: Int32
        private var onFirstByte: (() -> Void)?

        init(input: Int32, onFirstByte: @escaping () -> Void) {
            self.input = input
            self.onFirstByte = onFirstByte
        }

        var discImageProbeEnabled: Bool { false }

        func read(_ buffer: UnsafeMutablePointer<UInt8>?, size: Int32) -> Int32 {
            guard let buffer else { return -1 }
            let count = MPVSoundPipe.read(input, buffer, Int(size))
            if count > 0 {
                onFirstByte?()
                onFirstByte = nil
            }
            return Int32(count)
        }

        func seek(offset: Int64, whence: Int32) -> Int64 { -1 }
        func close() {}
        func cancel() {}
        func makeIndependentReader() -> IOReader? { nil }
    }
}
