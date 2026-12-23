import AVFoundation
import Foundation
import Speech

/// Apple's own speech recognition, for Sync by Audio on audio that isn't English. It is part of
/// tvOS 26 and later on the Apple TVs that support it: the model belongs to the system and runs
/// outside the app, so it takes next to none of the app's memory (13 MB in all in a test app on an
/// Apple TV 4K, 3rd generation, where Cohere takes about 240 MB) and hears twice as fast.
@available(tvOS 26.0, macOS 26.0, *)
nonisolated struct AppleSpeechRecognizer: Sendable {
    enum Failure: Error {
        case downloadStalled
        case tooSlow
    }

    let locale: Locale
    /// The sound the recognizer asks for (16 kHz mono).
    private let format: AVAudioFormat

    /// The longest one window may take. Half a minute of sound takes well under a second.
    static let windowLimit = 20.0
    /// A download that gets no further for this long is given up.
    static let downloadStallLimit = 60

    /// The locale Apple hears `identifier` (such as `ja-JP`) in; nil when this Apple TV has no
    /// speech recognition (older ones and the simulator don't) or not in that language.
    static func locale(for identifier: String) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier))
    }

    /// Gets tvOS' model for `locale` ready, downloading it the first time.
    static func prepare(
        _ locale: Locale,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> AppleSpeechRecognizer? {
        // An Apple TV 4K (3rd generation) lets an app hold one language at a time and refuses the
        // next one. A language let go is downloaded anew when it is needed again.
        let held = await AssetInventory.reservedLocales
        if !held.contains(locale) {
            for old in held.dropLast(max(AssetInventory.maximumReservedLocales - 1, 0)) {
                await AssetInventory.release(reservedLocale: old)
            }
        }
        let transcriber = transcriber(for: locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await download(request, progress: progress)
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            return nil
        }
        return AppleSpeechRecognizer(locale: locale, format: format)
    }

    private static func download(
        _ request: AssetInstallationRequest,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws {
        let (ends, end) = AsyncStream.makeStream(of: Result<Void, Error>?.self)
        let download = Task {
            do {
                try await request.downloadAndInstall()
                end.yield(.success(()))
            } catch {
                end.yield(.failure(error))
            }
        }
        let ticks = Task {
            while !Task.isCancelled {
                end.yield(nil)
                try? await Task.sleep(for: .seconds(1))
            }
        }
        defer {
            ticks.cancel()
            download.cancel()
        }
        var reached = -1.0
        var stalledFor = 0
        for await result in ends {
            if let result { return try result.get() }
            let fraction = request.progress.fractionCompleted
            stalledFor = fraction > reached ? 0 : stalledFor + 1
            guard stalledFor < downloadStallLimit else { throw Failure.downloadStalled }
            reached = max(reached, fraction)
            await progress(fraction)
        }
        throw CancellationError()
    }

    /// Lets tvOS drop the model from memory.
    static func letGo() async {
        await SpeechModels.endRetention()
    }

    /// Gives Apple's downloaded model back to tvOS (the setting turned off).
    static func releaseModels() async {
        for held in await AssetInventory.reservedLocales {
            await AssetInventory.release(reservedLocale: held)
        }
    }

    /// The words heard in `samples` (mono), timed from their start.
    func words(in samples: [Float], sampleRate: Double) async throws -> [SpokenWord] {
        guard let sound = converted(samples, sampleRate: sampleRate) else { return [] }
        let transcriber = Self.transcriber(for: locale)
        // The model stays in memory between windows, until `letGo`.
        let analyzer = SpeechAnalyzer(
            modules: [transcriber],
            options: .init(priority: .utility, modelRetention: .lingering))
        let started = ContinuousClock.now
        let limit = Task {
            try await Task.sleep(for: .seconds(Self.windowLimit))
            await analyzer.cancelAndFinishNow()
        }
        defer { limit.cancel() }
        let heard = try await withTaskCancellationHandler {
            async let words = transcriber.results.reduce(into: [SpokenWord]()) { $0 += Self.words(of: $1.text) }
            let (input, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
            feed.yield(AnalyzerInput(buffer: sound))
            feed.finish()
            if let end = try await analyzer.analyzeSequence(input) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await words
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
        try Task.checkCancellation()
        guard started.duration(to: .now) < .seconds(Self.windowLimit) else { throw Failure.tooSlow }
        return heard
    }

    private static func transcriber(for locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange])
    }

    private static func words(of text: AttributedString) -> [SpokenWord] {
        text.runs.compactMap { run in
            guard let range = run.audioTimeRange else { return nil }
            return AppleSpeechWords.word(
                String(text[run.range].characters),
                start: range.start.seconds,
                end: range.end.seconds)
        }
    }

    private func converted(_ samples: [Float], sampleRate: Double) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let source = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = input.floatChannelData?[0],
              let converter = AVAudioConverter(from: source, to: format) else { return nil }
        input.frameLength = input.frameCapacity
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
        let frames = (Double(samples.count) * format.sampleRate / sampleRate).rounded(.up) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        var isGiven = false
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            guard !isGiven else {
                status.pointee = .endOfStream
                return nil
            }
            isGiven = true
            status.pointee = .haveData
            return input
        }
        return failure == nil && output.frameLength > 0 ? output : nil
    }
}

/// Apple's word times, made to line subtitles up as Cohere's do.
nonisolated enum AppleSpeechWords {
    /// A word of the transcript, nil for punctuation and spaces. Apple's words end where Cohere's
    /// do, but take the pause before them along (a word after 3 s of silence starts 3 s early), and
    /// a spoken stretch would then start too soon (`SpeechUtterances`). So a word starts no earlier
    /// than it takes to say.
    static func word(_ text: String, start: Double, end: Double) -> SpokenWord? {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard start.isFinite, end.isFinite, word.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        return SpokenWord(text: word, start: min(max(start, end - duration(of: word)), end), end: end, confidence: 1)
    }

    /// About how long `word` takes to say. Measured on the words after a pause in 11 episodes:
    /// 0.05 s a letter in Spanish, French and German, 0.12 to 0.24 s a sign in Japanese, Korean
    /// and Chinese, where one is a syllable or more.
    private static func duration(of word: String) -> Double {
        word.reduce(0.08) { length, character in
            guard character.isLetter || character.isNumber else { return length }
            let isLatinLetter = character.isLetter && character.unicodeScalars.allSatisfy { $0.value < 0x370 }
            return length + (isLatinLetter ? 0.05 : 0.14)
        }
    }
}
