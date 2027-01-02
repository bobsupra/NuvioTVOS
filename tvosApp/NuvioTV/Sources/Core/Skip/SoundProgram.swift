import AVFAudio
import Foundation
import os
import ShazamKit

/// What tells that two sounds are the same. Themeprint is Nuvio's own program (NuvioTV/Themeprint): it recognizes more than
/// ShazamKit does, and reads the fingerprints ShazamKit made here before as well. ShazamKit reads only its own. It takes
/// over when Themeprint can't start, or when it is asked for: `-nuvio.openings.program shazam`.
enum SoundProgram: String {
    case themeprint, shazam

    static let current: SoundProgram = {
        guard UserDefaults.standard.string(forKey: "nuvio.openings.program") != shazam.rawValue, let print = themeprint_new() else { return .shazam }
        themeprint_free(print)
        return .themeprint
    }()

    /// For sound that begins at `start`. Nil when it can't be listened to.
    func stretch(from start: Double, format: AVAudioFormat) -> (any SoundStretch)? {
        switch self {
        case .themeprint: ThemeprintStretch(from: start, format: format)
        case .shazam: ShazamStretch(from: start, format: format)
        }
    }

    /// For a whole song at once.
    func printer(format: AVAudioFormat) -> (any SoundPrinter)? {
        switch self {
        case .themeprint: ThemeprintStretch(from: 0, format: format)
        case .shazam: SHSignatureGenerator()
        }
    }

    func finder(_ sounds: [HeardEpisode]) -> any SoundFinder {
        let finder: any SoundFinder = switch self {
        case .themeprint: ThemeprintFinder()
        case .shazam: ShazamFinder()
        }
        finder.add(sounds)
        return finder
    }
}

/// Makes one fingerprint of everything it hears.
protocol SoundPrinter: AnyObject {
    func hear(_ sound: AVAudioPCMBuffer)
    var whole: Data? { get }
}

/// Sound without a gap, while it is heard.
protocol SoundStretch: AnyObject {
    /// When it begins, in seconds of the episode.
    var start: Double { get }
    var format: AVAudioFormat { get }
    /// Heard so far.
    var seconds: Double { get }
    /// So many pieces of `OpeningMatcher.window` seconds can be looked for, one after each `hop`.
    var windows: Int { get }
    func hear(_ sound: AVAudioPCMBuffer)
    /// Its fingerprints, each of `OpeningListener.pieceSeconds` at most.
    func pieces() -> [HeardEpisode.Piece]
}

/// Tells where a window of it sounds like the sounds it knows.
protocol SoundFinder: AnyObject {
    /// They are numbered on after those before.
    func add(_ sounds: [HeardEpisode])
    /// What comes next doesn't follow what was looked for before.
    func jump()
    /// `isolation` keeps it where the sounds are added from.
    func hits(_ window: Int, of sound: any SoundStretch, isolation: isolated (any Actor)?) async -> [OpeningMatcher.Hit]
}

// MARK: Themeprint

final class ThemeprintStretch: SoundStretch, SoundPrinter {
    /// A point is told once it is heard what comes after it.
    private static let settling: Double = 0.2
    private static let heardFormat = AVAudioFormat(standardFormatWithSampleRate: Double(THEMEPRINT_RATE), channels: 1)

    let start: Double
    let format: AVAudioFormat
    private(set) var seconds: Double = 0
    fileprivate let print: OpaquePointer
    private let converter: AVAudioConverter
    private var converted = 0

    init?(from start: Double, format: AVAudioFormat) {
        guard let heard = Self.heardFormat, let converter = AVAudioConverter(from: format, to: heard), let print = themeprint_new() else { return nil }
        (self.start, self.format, self.converter, self.print) = (start, format, converter, print)
    }

    deinit { themeprint_free(print) }

    private var printed: Double { Double(converted) / Double(THEMEPRINT_RATE) }

    var windows: Int { max(0, Int(((printed - OpeningMatcher.window - Self.settling) / OpeningMatcher.hop).rounded(.down)) + 1) }

    func hear(_ sound: AVAudioPCMBuffer) {
        let room = (Double(sound.frameLength) * converter.outputFormat.sampleRate / format.sampleRate).rounded(.up) + 512
        guard let low = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(room)) else { return }
        var isGiven = false
        converter.convert(to: low, error: nil) { _, status in
            status.pointee = isGiven ? .noDataNow : .haveData
            defer { isGiven = true }
            return isGiven ? nil : sound
        }
        if let samples = low.floatChannelData?[0], low.frameLength > 0 { themeprint_hear(print, samples, Int(low.frameLength)) }
        converted += Int(low.frameLength)
        seconds += Double(sound.frameLength) / format.sampleRate
    }

    /// Of `seconds` from `from` on. Nil when nothing is there.
    func cut(_ from: Double, _ seconds: Double) -> Data? {
        var bytes = 0
        return themeprint_cut(print, from, seconds, &bytes).map { Data(bytesNoCopy: $0, count: bytes, deallocator: .free) }
    }

    var whole: Data? { cut(0, seconds) }

    func pieces() -> [HeardEpisode.Piece] {
        var pieces: [HeardEpisode.Piece] = [], from: Double = 0
        while seconds - from >= OpeningListener.shortestPiece {
            // What is left isn't worth a piece of its own.
            let left = seconds - from, length = left < OpeningListener.pieceSeconds + OpeningListener.shortestPiece ? left : OpeningListener.pieceSeconds
            if let print = cut(from, length) { pieces.append(.init(start: start + from, duration: length, signature: print)) }
            from += length
        }
        return pieces
    }
}

final class ThemeprintFinder: SoundFinder {
    private static let mostHits = 64

    private let finder = themeprint_finder_new()
    private var count: Int32 = 0
    private var found = [Themeprint_Hit](repeating: Themeprint_Hit(), count: mostHits)

    deinit { themeprint_finder_free(finder) }

    func add(_ sounds: [HeardEpisode]) {
        for sound in sounds {
            for piece in sound.pieces {
                piece.signature.withUnsafeBytes { bytes in
                    guard let finder, let print = bytes.bindMemory(to: UInt8.self).baseAddress else { return }
                    themeprint_finder_add(finder, count, piece.start, print, bytes.count)
                }
            }
            count += 1
        }
    }

    func jump() { if let finder { themeprint_finder_jump(finder) } }

    func hits(_ window: Int, of sound: any SoundStretch, isolation: isolated (any Actor)?) async -> [OpeningMatcher.Hit] {
        guard let finder, count > 0, let sound = sound as? ThemeprintStretch else { return [] }
        let hits = themeprint_finder_look(finder, sound.print, Double(window) * OpeningMatcher.hop, OpeningMatcher.window, &found, Self.mostHits)
        return found[..<hits].map { .init(episode: Int($0.sound), time: $0.time, strength: $0.share, speed: $0.speed) }
    }
}

// MARK: ShazamKit

final class ShazamStretch: SoundStretch {
    let start: Double
    let format: AVAudioFormat
    private(set) var seconds: Double = 0
    /// Of each window, and of the longer piece that ends with it, except at the beginning.
    fileprivate private(set) var signatures: [(window: SHSignature?, longer: SHSignature?)] = []
    /// The last seconds of sound, for the next window. So many of the samples are before it.
    private var recent: [Float] = []
    private var past = 0
    private var done: [HeardEpisode.Piece] = []
    private var generator = SHSignatureGenerator()
    private var pieceStart: Double = 0

    init(from start: Double, format: AVAudioFormat) { (self.start, self.format) = (start, format) }

    var windows: Int { signatures.count }

    func hear(_ sound: AVAudioPCMBuffer) {
        guard let samples = sound.floatChannelData?[0] else { return }
        try? generator.append(sound, at: nil)
        seconds += Double(sound.frameLength) / format.sampleRate
        if seconds - pieceStart >= OpeningListener.pieceSeconds {
            done = pieces()
            (generator, pieceStart) = (SHSignatureGenerator(), seconds)
        }
        recent.append(contentsOf: UnsafeBufferPointer(start: samples, count: Int(sound.frameLength)))
        let count = { Int($0 * self.format.sampleRate) }, window = count(OpeningMatcher.window), reach = count(OpeningMatcher.reach)
        while recent.count >= past + window {
            signatures.append((signature(of: recent[past..<past + window]), past == reach ? signature(of: recent[..<(past + window)]) : nil))
            past += count(OpeningMatcher.hop)
            if past > reach {
                recent.removeFirst(past - reach)
                past = reach
            }
        }
    }

    func pieces() -> [HeardEpisode.Piece] {
        guard seconds - pieceStart >= OpeningListener.shortestPiece else { return done }
        return done + [.init(start: start + pieceStart, duration: seconds - pieceStart, signature: generator.signature().dataRepresentation)]
    }

    private func signature(of samples: ArraySlice<Float>) -> SHSignature? {
        guard let sound = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = sound.floatChannelData?[0] else { return nil }
        sound.frameLength = sound.frameCapacity
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        let generator = SHSignatureGenerator()
        guard (try? generator.append(sound, at: nil)) != nil else { return nil }
        return generator.signature()
    }
}

extension SHSignatureGenerator: SoundPrinter {
    func hear(_ sound: AVAudioPCMBuffer) { try? append(sound, at: nil) }
    var whole: Data? { signature().dataRepresentation }
}

final class ShazamFinder: SoundFinder {
    private var sounds: [HeardEpisode] = []
    private var session: SHSession?

    func add(_ sounds: [HeardEpisode]) {
        self.sounds += sounds
        let catalog = SHCustomCatalog()
        var isEmpty = true
        for (index, sound) in self.sounds.enumerated() {
            for piece in sound.pieces {
                // ShazamKit hands back only what the reference was filed under.
                let item = SHMediaItem(properties: [.title: "\(index)|\(piece.start)"])
                guard let signature = try? SHSignature(dataRepresentation: piece.signature),
                      (try? catalog.addReferenceSignature(signature, representing: [item])) != nil else { continue }
                isEmpty = false
            }
        }
        session = isEmpty ? nil : SHSession(catalog: catalog)
    }

    func jump() {}

    func hits(_ window: Int, of sound: any SoundStretch, isolation: isolated (any Actor)?) async -> [OpeningMatcher.Hit] {
        guard let session, let (signature, longer) = (sound as? ShazamStretch)?.signatures[window] else { return [] }
        var hits = await Self.hits(of: signature, in: session)
        for hit in await Self.hits(of: longer, in: session) {
            let time = hit.time + OpeningMatcher.reach
            guard !hits.contains(where: { $0.episode == hit.episode && abs($0.time - time) <= OpeningMatcher.tolerance }) else { continue }
            hits.append(.init(episode: hit.episode, time: time, reach: OpeningMatcher.reach))
        }
        return hits
    }

    private static func hits(of signature: SHSignature?, in session: SHSession) async -> [OpeningMatcher.Hit] {
        guard let signature, case .match(let match) = await session.result(from: signature) else { return [] }
        return match.mediaItems.compactMap { item in
            let parts = item.title?.split(separator: "|") ?? []
            guard parts.count == 2, let episode = Int(parts[0]), let start = Double(parts[1]) else { return nil }
            return .init(episode: episode, time: start + item.matchOffset)
        }
    }
}

extension AVAudioPCMBuffer {
    /// What comes after the first `seconds`. Nil when nothing does.
    func from(_ seconds: Double) -> AVAudioPCMBuffer? {
        let skipped = Int((seconds * format.sampleRate).rounded()), left = Int(frameLength) - skipped
        guard skipped > 0 else { return self }
        guard left > 0, let rest = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(left)),
              let samples = floatChannelData, let output = rest.floatChannelData else { return nil }
        rest.frameLength = AVAudioFrameCount(left)
        for channel in 0..<Int(format.channelCount) { output[channel].update(from: samples[channel] + skipped, count: left) }
        return rest
    }
}
