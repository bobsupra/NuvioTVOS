import Accelerate
import Foundation

// Sync by Audio: when no embedded subtitles can be the reference, the add-on
// subtitle is lined up with where people speak in the soundtrack. The playing audio (AetherEngine's
// audio tap) becomes a speech level 50 times a second; every so often the subtitle lines are slid
// along the last two and a half minutes of it to find where their starts and ends meet speech
// best, and the subtitle delay follows, so a shift that changes partway (another cut, a recap,
// an ad break) is followed too.

enum AudioSubtitleSync {
    /// Speech levels per second (20 ms frames).
    static let framesPerSecond = 50
    /// The furthest a subtitle is looked for either way (seconds).
    static let maxShift = 60.0
    /// The most the subtitle delay takes (`PlayerViewModel.setSubtitleDelayMs`).
    /// Shifts beyond this (or with an FPS rate change) apply via a retimed copy instead.
    static let maxDelay = 30.0
    /// Candidate frame-rate ratios (unit first so it wins ties).
    static let candidateScales: [Double] = [
        1.0, 24.0 / 23.976, 23.976 / 24.0,
        25.0 / 23.976, 23.976 / 25.0, 25.0 / 24.0, 24.0 / 25.0,
    ]
    /// Non-unit rate must beat unit peak by this factor to be adopted.
    static let nonUnitScaleMargin = 1.15
    /// The audio one estimate looks at: this much before the playhead and after it (the tap runs
    /// up to about 12 s ahead).
    static let windowBefore = 135.0
    static let windowAfter = 15.0
    /// Audio needed for a provisional early estimate vs. a confirmed lock (seconds).
    static let provisionalMinHeard = 20.0
    static let minHeard = 40.0
    /// Seconds between estimates while searching, once following, and after unmatched timeout.
    static let searchEvery = 3.0
    static let followEvery = 8.0
    static let unmatchedTimeout = 300.0
    static let unmatchedSearchEvery = 15.0
    /// Audio the speech model hears without a match before it is let go. Speech lines up within
    /// minutes or not at all: over 432 listens to 11 episodes, the last match came after 396 s.
    static let speechGiveUpAfter = 600.0
    /// After this long locked, analyze 1 minute in 3 to reduce CPU/heat.
    static let dutyCycleAfter = 600.0
    static let dutyWindow = 60.0
    static let dutyCycle = 3
    /// A change waits at most this long for a moment without a line on screen.
    static let maxGapWait = 6.0

    /// The dialogue lines (songs and signs left out), overlapping ones merged.
    static func intervals(of cues: [SubtitleTimingCue]) -> [ClosedRange<Double>] {
        merged(SubtitleSyncParts.Target(cues).lines.map { $0.start...max($0.start, $0.end) })
    }

    /// Every line as it is shown, for finding a moment without one.
    static func shown(_ cues: [SubtitleTimingCue]) -> [ClosedRange<Double>] {
        merged(cues.map { $0.start...max($0.start, $0.end) })
    }

    static func merged(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, range.lowerBound <= last.upperBound + 0.05 {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                out.append(range)
            }
        }
        return out
    }

    // MARK: Estimate

    /// Where the lines meet speech best in `levels` (dB per frame, NaN where nothing was heard),
    /// the first of which is frame `firstFrame` of the source. Lines are in the subtitle's own time.
    static func estimate(
        levels: [Float],
        firstFrame: Int,
        lines: [ClosedRange<Double>],
        maxShift: Double = maxShift,
        centerShift: Double = 0,
        allowScaleSearch: Bool = false,
        isProbability: Bool = false
    ) -> AudioSyncEstimate? {
        guard let prepared = PreparedAudioWindow(levels: levels, firstFrame: firstFrame, isProbability: isProbability) else {
            return nil
        }
        guard let unit = estimateForScale(
            prepared: prepared,
            lines: lines,
            maxShift: maxShift,
            centerShift: centerShift,
            scale: 1.0) else {
            return nil
        }
        guard allowScaleSearch,
              unit.heard >= minHeard,
              (!unit.isSure || unit.standout < 5.0) else {
            return unit
        }
        var best = unit
        for scale in candidateScales.dropFirst() {
            guard let candidate = estimateForScale(
                prepared: prepared,
                lines: lines,
                maxShift: maxShift,
                centerShift: 0,
                scale: scale),
                  candidate.isSure,
                  candidate.peakScore >= unit.peakScore * nonUnitScaleMargin,
                  candidate.peakScore > best.peakScore else {
                continue
            }
            best = candidate
        }
        return best
    }

    /// Precomputed speech scores, normalized level, and onset vectors for one audio window,
    /// reused across all candidate FPS scales instead of recomputing 7×.
    private struct PreparedAudioWindow {
        let firstFrame: Int
        let count: Int
        let heardCount: Int
        let speakingCount: Int
        let anchorTime: Double
        let level: [Float]
        let onset: [Float]
        let levelSumSq: Float
        let onsetSumSq: Float

        init?(levels: [Float], firstFrame: Int, isProbability: Bool) {
            let count = levels.count
            guard count >= framesPerSecond * 20 else { return nil }
            let scores: [Float]
            let heard: [Bool]
            if isProbability {
                var s = [Float](repeating: 0, count: count)
                var h = [Bool](repeating: false, count: count)
                for i in 0..<count where !levels[i].isNaN {
                    s[i] = min(max(levels[i], 0), 1)
                    h[i] = true
                }
                scores = s
                heard = h
            } else {
                guard let speech = AudioSubtitleSync.speechScores(levels) else { return nil }
                scores = speech.scores
                heard = speech.heard
            }
            var heardCount = 0
            var heardFrameSum = 0.0
            for i in 0..<count where heard[i] {
                heardCount += 1
                heardFrameSum += Double(firstFrame + i)
            }
            guard heardCount >= framesPerSecond * 20 else { return nil }

            let wide = AudioSubtitleSync.movingAverage(scores, half: 100)
            var level = [Float](repeating: 0, count: count)
            for i in 0..<count where heard[i] { level[i] = scores[i] - wide[i] }
            let soft = AudioSubtitleSync.movingAverage(scores, half: 2)
            var onset = [Float](repeating: 0, count: count)
            var onsetSum: Float = 0
            for i in 1..<count where heard[i] {
                onset[i] = max(soft[i] - soft[i - 1], 0)
                onsetSum += onset[i]
            }
            let onsetMean = onsetSum / Float(heardCount)
            for i in 0..<count where heard[i] { onset[i] -= onsetMean }

            self.firstFrame = firstFrame
            self.count = count
            self.heardCount = heardCount
            self.speakingCount = zip(scores, heard).reduce(0) { $0 + ($1.1 && $1.0 >= 0.5 ? 1 : 0) }
            self.anchorTime = heardFrameSum / Double(heardCount) / Double(framesPerSecond)
            self.level = level
            self.onset = onset
            self.levelSumSq = AudioSubtitleSync.sumOfSquares(level)
            self.onsetSumSq = AudioSubtitleSync.sumOfSquares(onset)
        }
    }

    private static func estimateForScale(
        prepared: PreparedAudioWindow,
        lines: [ClosedRange<Double>],
        maxShift: Double,
        centerShift: Double,
        scale: Double
    ) -> AudioSyncEstimate? {
        let fps = Double(framesPerSecond)
        let count = prepared.count
        let firstFrame = prepared.firstFrame
        let shiftFrames = Int(maxShift * fps)
        let centerFrames = Int((centerShift * fps).rounded())
        guard !lines.isEmpty else { return nil }

        // The lines over the window and as far as they may be shifted around `centerShift`.
        let extent = count + 2 * shiftFrames
        let origin = firstFrame - centerFrames - shiftFrames
        var mask = [Float](repeating: 0, count: extent)
        var starts = [Float](repeating: 0, count: extent)
        for line in lines {
            let a = Int((line.lowerBound * scale * fps).rounded()) - origin
            let b = Int((line.upperBound * scale * fps).rounded()) - origin
            guard b >= 0, a < extent else { continue }
            let lo = max(a, 0), hi = min(b, extent)
            if lo < hi { for j in lo..<hi { mask[j] = 1 } }
            if a >= 0 { starts[a] = 1 }
        }
        guard mask.contains(1) else { return nil }
        let maskWide = movingAverage(mask, half: 100)
        var lineLevel = [Float](repeating: 0, count: extent)
        for j in 0..<extent { lineLevel[j] = mask[j] - maskWide[j] }
        var lineStart = movingAverage(starts, half: 5).map { $0 * 10 }
        let startMean = lineStart.reduce(0, +) / Float(extent)
        for j in 0..<extent { lineStart[j] -= startMean }

        let span = Float(count) / Float(extent)
        let levelNorm = (prepared.levelSumSq * sumOfSquares(lineLevel) * span).squareRoot()
        let onsetNorm = (prepared.onsetSumSq * sumOfSquares(lineStart) * span).squareRoot()
        guard levelNorm > 0, onsetNorm > 0 else { return nil }

        // Each half of the window on its own, then both: a real match shows in both halves.
        let shifts = 2 * shiftFrames + 1
        let half = count / 2
        func fit(from lo: Int, to hi: Int) -> [Float] {
            let a = correlate(lineLevel, prepared.level, from: lo, to: hi, shifts: shifts)
            let b = correlate(lineStart, prepared.onset, from: lo, to: hi, shifts: shifts)
            return zip(a, b).map { $0 / levelNorm + $1 / onsetNorm }
        }
        let first = fit(from: 0, to: half)
        let second = fit(from: half, to: count)
        let both = zip(first, second).map { $0 + $1 }

        func shift(at peak: (index: Int, offset: Double)) -> Double {
            (Double(centerFrames + shiftFrames) - (Double(peak.index) + peak.offset)) / fps
        }
        let best = peakOf(both)
        let bestShift = shift(at: best)
        let top = both[best.index]
        guard top > 0 else { return nil }
        let apart = framesPerSecond
        var rivalTop = -Float.infinity
        for k in 0..<shifts where abs(k - best.index) > apart { rivalTop = max(rivalTop, both[k]) }
        let sorted = both.sorted()
        let median = sorted[sorted.count / 2]
        let deviations = both.map { abs($0 - median) }.sorted()
        let spread = Double(deviations[deviations.count / 2]) * 1.4826
        let standout = spread > 0 ? Double(top - median) / spread : 0
        let halvesApart = max(abs(shift(at: peakOf(first)) - bestShift), abs(shift(at: peakOf(second)) - bestShift))

        let windowStart = Double(firstFrame) / fps
        let windowEnd = Double(firstFrame + count) / fps
        let linesInWindow = lines.filter { $0.lowerBound * scale + bestShift < windowEnd && $0.upperBound * scale + bestShift > windowStart }.count
        let heardSeconds = Double(prepared.heardCount) / fps

        return AudioSyncEstimate(
            shift: bestShift,
            standout: standout,
            rival: rivalTop.isFinite ? Double(rivalTop / top) : 0,
            halvesApart: halvesApart,
            lines: linesInWindow,
            heard: heardSeconds,
            speech: Double(prepared.speakingCount) / Double(prepared.heardCount),
            scale: scale,
            peakScore: Double(top),
            isProvisional: heardSeconds < minHeard,
            anchorTime: prepared.anchorTime)
    }

    /// 0…1 per frame: how far above the quiet of its surroundings the speech band is.
    static func speechScores(_ levels: [Float]) -> (scores: [Float], heard: [Bool])? {
        let block = 500
        var centers: [Double] = []
        var floors: [Float] = []
        var start = 0
        while start < levels.count {
            let end = min(start + block, levels.count)
            let heard = levels[start..<end].filter { !$0.isNaN }.sorted()
            if heard.count >= 100 {
                floors.append(heard[Int(Double(heard.count - 1) * 0.2)])
                centers.append(Double(start + end) / 2)
            }
            start = end
        }
        guard !floors.isEmpty else { return nil }
        var scores = [Float](repeating: 0, count: levels.count)
        var heard = [Bool](repeating: false, count: levels.count)
        var j = 0
        for i in levels.indices where !levels[i].isNaN {
            let x = Double(i)
            while j + 1 < centers.count, centers[j + 1] <= x { j += 1 }
            let floor: Float
            if x <= centers[0] {
                floor = floors[0]
            } else if j + 1 >= centers.count {
                floor = floors[floors.count - 1]
            } else {
                let t = Float((x - centers[j]) / (centers[j + 1] - centers[j]))
                floor = floors[j] + (floors[j + 1] - floors[j]) * t
            }
            scores[i] = min(max((levels[i] - floor - 3) / 12, 0), 1)
            heard[i] = true
        }
        return (scores, heard)
    }

    /// The mean of each value and the `half` on either side (fewer at the ends).
    static func movingAverage(_ values: [Float], half: Int) -> [Float] {
        guard !values.isEmpty else { return [] }
        var sums = [Double](repeating: 0, count: values.count + 1)
        for i in values.indices { sums[i + 1] = sums[i] + Double(values[i]) }
        return values.indices.map { i in
            let lo = max(i - half, 0), hi = min(i + half + 1, values.count)
            return Float((sums[hi] - sums[lo]) / Double(hi - lo))
        }
    }

    /// `out[k]` = Σ over t in lo..<hi of `lines[k + t] · audio[t]`.
    /// Uses real FFT cross-correlation (`vDSP_fft_zrip`) for wide shift searches and falls back to
    /// direct `vDSP_conv` when `shifts <= 256`.
    static func correlate(_ lines: [Float], _ audio: [Float], from lo: Int, to hi: Int, shifts: Int) -> [Float] {
        var out = [Float](repeating: 0, count: shifts)
        let length = hi - lo
        guard length > 0, shifts > 0, lines.count >= hi + shifts - 1 else { return out }
        if shifts <= 256 {
            return correlateDirect(lines, audio, from: lo, to: hi, shifts: shifts)
        }
        let linesLen = length + shifts - 1
        var fftSize = 16
        var log2n: vDSP_Length = 4
        while fftSize < linesLen {
            fftSize <<= 1
            log2n += 1
        }
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return correlateDirect(lines, audio, from: lo, to: hi, shifts: shifts)
        }
        defer { vDSP_destroy_fftsetup(setup) }
        let half = fftSize / 2

        var xBuf = [Float](repeating: 0, count: fftSize)
        var yBuf = [Float](repeating: 0, count: fftSize)
        lines.withUnsafeBufferPointer { lPtr in
            xBuf.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.update(from: lPtr.baseAddress! + lo, count: linesLen)
            }
        }
        audio.withUnsafeBufferPointer { aPtr in
            yBuf.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.update(from: aPtr.baseAddress! + lo, count: length)
            }
        }

        var xReal = [Float](repeating: 0, count: half)
        var xImag = [Float](repeating: 0, count: half)
        var yReal = [Float](repeating: 0, count: half)
        var yImag = [Float](repeating: 0, count: half)
        var zReal = [Float](repeating: 0, count: half)
        var zImag = [Float](repeating: 0, count: half)

        xReal.withUnsafeMutableBufferPointer { xr in
            xImag.withUnsafeMutableBufferPointer { xi in
                yReal.withUnsafeMutableBufferPointer { yr in
                    yImag.withUnsafeMutableBufferPointer { yi in
                        zReal.withUnsafeMutableBufferPointer { zr in
                            zImag.withUnsafeMutableBufferPointer { zi in
                                var xSplit = DSPSplitComplex(realp: xr.baseAddress!, imagp: xi.baseAddress!)
                                var ySplit = DSPSplitComplex(realp: yr.baseAddress!, imagp: yi.baseAddress!)
                                var zSplit = DSPSplitComplex(realp: zr.baseAddress!, imagp: zi.baseAddress!)

                                xBuf.withUnsafeBufferPointer { ptr in
                                    ptr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                                        vDSP_ctoz($0, 2, &xSplit, 1, vDSP_Length(half))
                                    }
                                }
                                yBuf.withUnsafeBufferPointer { ptr in
                                    ptr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                                        vDSP_ctoz($0, 2, &ySplit, 1, vDSP_Length(half))
                                    }
                                }
                                vDSP_fft_zrip(setup, &xSplit, 1, log2n, FFTDirection(FFT_FORWARD))
                                vDSP_fft_zrip(setup, &ySplit, 1, log2n, FFTDirection(FFT_FORWARD))

                                // X * conj(Y) -> Z (vDSP_zvcmul computes conj(A) * B, so swap args).
                                vDSP_zvcmul(&ySplit, 1, &xSplit, 1, &zSplit, 1, vDSP_Length(half))
                                // DC and Nyquist are packed pure-real in slot 0.
                                zr[0] = xr[0] * yr[0]
                                zi[0] = xi[0] * yi[0]

                                vDSP_fft_zrip(setup, &zSplit, 1, log2n, FFTDirection(FFT_INVERSE))
                                xBuf.withUnsafeMutableBufferPointer { dst in
                                    dst.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                                        vDSP_ztoc(&zSplit, 1, $0, 2, vDSP_Length(half))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        // Each forward zrip scales by 2 (product 4×); inverse sums fftSize terms -> divide by 4 * fftSize.
        var scale = Float(1.0 / Double(4 * fftSize))
        xBuf.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                vDSP_vsmul(src.baseAddress!, 1, &scale, dst.baseAddress!, 1, vDSP_Length(shifts))
            }
        }
        return out
    }

    static func correlateDirect(_ lines: [Float], _ audio: [Float], from lo: Int, to hi: Int, shifts: Int) -> [Float] {
        var out = [Float](repeating: 0, count: shifts)
        guard hi > lo, lines.count >= hi + shifts - 1 else { return out }
        lines.withUnsafeBufferPointer { l in
            audio.withUnsafeBufferPointer { a in
                out.withUnsafeMutableBufferPointer { o in
                    vDSP_conv(l.baseAddress! + lo, 1, a.baseAddress! + lo, 1,
                              o.baseAddress!, 1, vDSP_Length(shifts), vDSP_Length(hi - lo))
                }
            }
        }
        return out
    }

    /// The highest value and where between its neighbours the true top lies (−0.5…0.5).
    static func peakOf(_ values: [Float]) -> (index: Int, offset: Double) {
        var index = 0
        for k in values.indices where values[k] > values[index] { index = k }
        var offset = 0.0
        if index > 0, index < values.count - 1 {
            let l = Double(values[index - 1]), c = Double(values[index]), r = Double(values[index + 1])
            let curve = l - 2 * c + r
            if curve < 0 { offset = min(max(0.5 * (l - r) / curve, -0.5), 0.5) }
        }
        return (index, offset)
    }

    private static func sumOfSquares(_ values: [Float]) -> Float {
        values.reduce(0) { $0 + $1 * $1 }
    }
}

/// One look at the window: how far to shift the subtitle, and how sure that is.
struct AudioSyncEstimate: Equatable, Sendable {
    /// Seconds to show the subtitle later (the subtitle delay that lines it up).
    var shift: Double
    /// How far the best fit stands above the rest (a robust z-score).
    var standout: Double
    /// The best fit more than a second away, against the best (1 = as good).
    var rival: Double
    /// How far the best fits of the window's two halves are from the whole's (seconds).
    var halvesApart: Double
    /// Subtitle lines in the window.
    var lines: Int
    /// Seconds of audio in the window, and the share of it that sounded like speech.
    var heard: Double
    var speech: Double
    /// Frame-rate ratio (1.0 when no rate change is needed).
    var scale: Double = 1.0
    /// Raw normalized peak correlation score (for comparing FPS scales).
    var peakScore: Double = 0
    /// True when produced from 20–40 s of heard audio (before confirmed lock threshold).
    var isProvisional: Bool = false
    /// Mean media time (seconds) of the heard audio frames backing this estimate.
    var anchorTime: Double = 0

    static let minStandout = 4.0
    static let maxRival = 0.9
    static let maxHalvesApart = 0.3
    static let minLines = 8
    static let provisionalMinLines = 5

    var isSure: Bool { doubt == nil }

    /// Why it isn't sure.
    var doubt: String? {
        let requiredLines = (isProvisional && abs(shift) <= 8.0) ? Self.provisionalMinLines : Self.minLines
        if lines < requiredLines { return "only \(lines) lines here" }
        if !isProvisional, halvesApart > Self.maxHalvesApart { return String(format: "halves %.1f s apart", halvesApart) }
        if isProvisional, halvesApart > 0.6 { return String(format: "halves %.1f s apart", halvesApart) }
        if standout < Self.minStandout { return String(format: "standout %.1f < %.0f", standout, Self.minStandout) }
        if rival > (isProvisional ? 0.85 : Self.maxRival) { return String(format: "a rival fit at %.2f", rival) }
        return nil
    }
}

/// Band energy (300–3400 Hz, where speech is) of the playing audio in 20 ms frames, numbered from
/// the start of the source (frame f covers f/50 ..< (f+1)/50 s).
struct SpeechLevelMeter {
    struct Biquad {
        var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
        var z1: Float = 0, z2: Float = 0

        mutating func process(_ x: Float) -> Float {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }

        mutating func reset() {
            z1 = 0
            z2 = 0
        }

        static func highPass(_ frequency: Double, rate: Double) -> Biquad {
            let w = 2 * Double.pi * frequency / rate, c = cos(w), alpha = sin(w) / (2 * 0.7071)
            let a0 = 1 + alpha
            return Biquad(b0: Float((1 + c) / 2 / a0), b1: Float(-(1 + c) / a0), b2: Float((1 + c) / 2 / a0),
                          a1: Float(-2 * c / a0), a2: Float((1 - alpha) / a0))
        }

        static func lowPass(_ frequency: Double, rate: Double) -> Biquad {
            let w = 2 * Double.pi * frequency / rate, c = cos(w), alpha = sin(w) / (2 * 0.7071)
            let a0 = 1 + alpha
            return Biquad(b0: Float((1 - c) / 2 / a0), b1: Float((1 - c) / a0), b2: Float((1 - c) / 2 / a0),
                          a1: Float(-2 * c / a0), a2: Float((1 - alpha) / a0))
        }
    }

    let sampleRate: Double
    let frameLength: Int
    private var highPass: Biquad
    private var lowPass: Biquad
    private var frame: Int?
    private var sum: Double = 0
    private var count = 0
    private var nextSample: Int64?

    init(sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
        frameLength = max(Int(sampleRate) / AudioSubtitleSync.framesPerSecond, 1)
        highPass = .highPass(300, rate: sampleRate)
        lowPass = .lowPass(3400, rate: sampleRate)
    }

    /// Adds samples whose first plays at `time` (source seconds); returns the frames finished.
    mutating func add(_ samples: UnsafeBufferPointer<Float>, at time: Double, discontinuity: Bool) -> [(frame: Int, level: Float)] {
        guard time.isFinite, time >= 0, !samples.isEmpty else { return [] }
        var first = Int64((time * sampleRate).rounded())
        if discontinuity || nextSample.map({ abs($0 - first) > Int64(sampleRate * 0.05) }) ?? true {
            highPass.reset()
            lowPass.reset()
            frame = nil
            sum = 0
            count = 0
        } else if let nextSample {
            first = nextSample
        }
        var finished: [(frame: Int, level: Float)] = []
        let length = Int64(frameLength)
        for i in 0..<samples.count {
            let index = Int((first + Int64(i)) / length)
            if index != frame {
                if let done = flush() { finished.append(done) }
                frame = index
            }
            let band = highPass.process(samples[i])
            let y = lowPass.process(band)
            sum += Double(y * y)
            count += 1
        }
        nextSample = first + Int64(samples.count)
        // A frame that is complete now needn't wait for the next buffer.
        if count >= frameLength, let done = flush() {
            finished.append(done)
            frame = nil
        }
        return finished
    }

    private mutating func flush() -> (frame: Int, level: Float)? {
        defer {
            sum = 0
            count = 0
        }
        guard let frame, count >= frameLength / 2 else { return nil }
        return (frame, Float(10 * log10(sum / Double(count) + 1e-10)))
    }
}

/// The speech levels heard so far, by frame (NaN where nothing was heard).
struct SpeechLevelTimeline {
    static let blockSize = 500
    private var blocks: [Int: [Float]] = [:]
    private(set) var heardFrames = 0

    mutating func set(_ level: Float, at frame: Int) {
        guard frame >= 0 else { return }
        let block = frame / Self.blockSize, slot = frame % Self.blockSize
        if blocks[block] == nil { blocks[block] = [Float](repeating: .nan, count: Self.blockSize) }
        if blocks[block]![slot].isNaN { heardFrames += 1 }
        blocks[block]![slot] = level
    }

    func levels(from first: Int, count: Int) -> [Float] {
        guard count > 0 else { return [] }
        return (first..<(first + count)).map { frame in
            guard frame >= 0, let block = blocks[frame / Self.blockSize] else { return .nan }
            return block[frame % Self.blockSize]
        }
    }
}

/// When the delay changes: the first sure estimate is taken as it is; after that a different
/// one has to come twice (and be more than `changeAbove` away) before the delay follows it.
struct AudioShiftTracker: Equatable {
    static let changeAbove = 0.3
    static let agreeWithin = 0.2

    enum Step: Equatable {
        case apply(Double)
        /// Not sure, or a change seen once.
        case hold
        /// The applied shift still fits.
        case keep
    }

    private(set) var applied: Double?
    private(set) var appliedIsProvisional = false
    private(set) var candidate: Double?

    mutating func take(_ estimate: AudioSyncEstimate) -> Step {
        guard estimate.isSure else { return .hold }
        if estimate.isProvisional {
            guard applied == nil else { return .hold }
            if let candidate, abs(estimate.shift - candidate) <= 0.3 {
                self.candidate = nil
                return .apply(estimate.shift)
            }
            candidate = estimate.shift
            return .hold
        }
        guard let applied else { return .apply(estimate.shift) }
        if appliedIsProvisional {
            candidate = nil
            if abs(estimate.shift - applied) <= Self.changeAbove {
                appliedIsProvisional = false
                return .keep
            }
            return .apply(estimate.shift)
        }
        if abs(estimate.shift - applied) <= Self.changeAbove {
            candidate = nil
            return .keep
        }
        if let candidate, abs(estimate.shift - candidate) <= Self.agreeWithin {
            self.candidate = nil
            return .apply((estimate.shift + candidate) / 2)
        }
        candidate = estimate.shift
        return .hold
    }

    mutating func didApply(_ shift: Double, provisional: Bool = false) {
        applied = shift
        appliedIsProvisional = provisional
        candidate = nil
    }
}

/// Keeps the voice estimate from jumping. It can line up with music, or with another episode's
/// lines, and still come out sure (+46.5 s ×0.959 on one opening), but such a fit doesn't last. So a
/// move past `aloneLimit` from where the subtitle is, or a rate change, is taken only once it has
/// kept coming for `holdFor` of newly heard audio. Smaller corrections are taken at once.
///
/// Replayed over 540 listens to 11 episodes, sure but wrong moves went from 51 to 0; a right move
/// of 20 to 45 s comes about a minute later.
struct AudioJumpGuard: Equatable {
    static let aloneLimit = 3.0
    static let holdFor = 60.0
    static let agreeWithin = 0.5

    /// The big move seen first, and how much audio had been heard by then.
    private(set) var waiting: AudioSyncEstimate?
    private var heardAtFirst = 0.0

    static func isJump(_ estimate: AudioSyncEstimate, from current: Double) -> Bool {
        abs(estimate.scale - 1.0) > 0.0005 || abs(estimate.shift - current) > aloneLimit
    }

    /// Whether a sure estimate may be taken now. `heard` is all the audio heard so far, in seconds.
    mutating func allows(_ estimate: AudioSyncEstimate, from current: Double, heard: Double) -> Bool {
        guard Self.isJump(estimate, from: current) else {
            waiting = nil
            return true
        }
        guard !estimate.isProvisional else { return false }
        guard let waiting,
              abs(waiting.shift - estimate.shift) <= Self.agreeWithin,
              abs(waiting.scale - estimate.scale) <= 0.0005 else {
            waiting = estimate
            heardAtFirst = heard
            return false
        }
        return heard - heardAtFirst >= Self.holdFor
    }

    /// How long the waiting move has held.
    func held(at heard: Double) -> Double { waiting == nil ? 0 : max(0, heard - heardAtFirst) }
}

/// Fits a continuous linear drift (`mediaTime = scale * subtitleTime + offset`) across
/// confirmed Audio Sync checkpoints so small frame-rate or clock mismatches (e.g. `24` vs
/// `23.976` fps ≈ 0.1%, ~1 s per 17 min) are tracked smoothly instead of drifting and stepping.
///
/// Checkpoints are bucketed in 30 s slices so overlapping sliding windows don't inflate confidence.
/// Fitting uses a Theil-Sen median slope, inlier filtering, weighted OLS refit, and a single-step
/// comparison so outliers and sudden scene cuts never create a fake drift slope.
struct AudioDriftTracker: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        var bucket: Int
        var subtitleTime: Double
        var shift: Double
        var weight: Double
    }

    struct Model: Equatable, Sendable {
        /// `mediaTime = scale * subtitleTime + offset`
        var scale: Double
        var offset: Double
        var span: Double
        var points: Int
        var mad: Double

        var slope: Double { scale - 1.0 }

        func delay(atSubtitleTime subtitleTime: Double) -> Double {
            slope * subtitleTime + offset
        }

        /// Delay `mediaTime - subtitleTime` evaluated on the media clock.
        func delay(atMediaTime mediaTime: Double) -> Double {
            guard scale > 0 else { return offset }
            return (1.0 - 1.0 / scale) * mediaTime + offset / scale
        }

        var mapping: SubtitleSyncMapping {
            SubtitleSyncMapping(scale: scale, offset: offset)
        }
    }

    static let bucketSeconds: Double = 30.0
    static let maxPoints = 240
    static let minPoints = 5
    static let minSpan: Double = 300.0
    static let minPairDX: Double = 15.0
    static let minTotalDrift: Double = 0.35
    static let minAbsSlope: Double = 0.00015
    static let maxAbsSlope: Double = 0.05
    static let maxLinearMAD: Double = 0.16
    static let constantMADRatio: Double = 0.65
    static let minInlierShare: Double = 0.75
    static let inlierTolerance: Double = 0.25
    static let stepSSEMargin: Double = 0.85
    /// A confirmed shift this far from the current expectation starts a fresh segment (scene cut).
    static let resetJumpThreshold: Double = 0.75
    private static let maxTheilSenSamples = 64

    private(set) var points: [Point] = []
    private(set) var model: Model?

    mutating func reset() {
        points.removeAll()
        model = nil
    }

    /// Records a confident checkpoint (`shift = mediaTime - subtitleTime`). Returns the updated
    /// drift model when linear drift is statistically supported, or `nil` otherwise.
    @discardableResult
    mutating func record(subtitleTime: Double, shift: Double, standout: Double = 8.0) -> Model? {
        guard subtitleTime.isFinite, shift.isFinite, subtitleTime >= 0 else { return model }
        let bucket = Int((subtitleTime / Self.bucketSeconds).rounded(.down))
        let weight = min(max(standout, 1.0), 12.0)
        if let existing = points.firstIndex(where: { $0.bucket == bucket }) {
            if weight >= points[existing].weight {
                points[existing] = Point(bucket: bucket, subtitleTime: subtitleTime, shift: shift, weight: weight)
            }
        } else {
            let point = Point(bucket: bucket, subtitleTime: subtitleTime, shift: shift, weight: weight)
            let insertAt = points.firstIndex(where: { $0.subtitleTime > subtitleTime }) ?? points.count
            points.insert(point, at: insertAt)
            if points.count > Self.maxPoints, points.count > 2 {
                // Drop the weakest interior point to preserve the full observed span.
                var weakest = 1
                for i in 2..<(points.count - 1) where points[i].weight < points[weakest].weight {
                    weakest = i
                }
                points.remove(at: weakest)
            }
        }
        refit()
        return model
    }

    private mutating func refit() {
        guard points.count >= Self.minPoints,
              let first = points.first,
              let last = points.last,
              last.subtitleTime - first.subtitleTime >= Self.minSpan else {
            model = nil
            return
        }

        // Subsample evenly for Theil-Sen when many buckets have accumulated.
        let sample: [Point]
        if points.count <= Self.maxTheilSenSamples {
            sample = points
        } else {
            sample = (0..<Self.maxTheilSenSamples).map { i in
                let idx = i * (points.count - 1) / (Self.maxTheilSenSamples - 1)
                return points[idx]
            }
        }
        var slopes: [Double] = []
        slopes.reserveCapacity(sample.count * (sample.count - 1) / 2)
        for i in 0..<sample.count {
            for j in (i + 1)..<sample.count {
                let dx = sample[j].subtitleTime - sample[i].subtitleTime
                guard dx >= Self.minPairDX else { continue }
                slopes.append((sample[j].shift - sample[i].shift) / dx)
            }
        }
        guard !slopes.isEmpty else {
            model = nil
            return
        }
        let medianSlope = Self.median(slopes)
        let medianIntercept = Self.median(points.map { $0.shift - medianSlope * $0.subtitleTime })

        let inliers = points.filter {
            abs($0.shift - (medianSlope * $0.subtitleTime + medianIntercept)) <= Self.inlierTolerance
        }
        guard inliers.count >= Self.minPoints,
              Double(inliers.count) / Double(points.count) >= Self.minInlierShare,
              let inlierFirst = inliers.first,
              let inlierLast = inliers.last else {
            model = nil
            return
        }
        let inlierSpan = inlierLast.subtitleTime - inlierFirst.subtitleTime
        guard inlierSpan >= Self.minSpan else {
            model = nil
            return
        }

        // Weighted OLS over inliers.
        var wSum = 0.0
        var wxSum = 0.0
        var wySum = 0.0
        for p in inliers {
            wSum += p.weight
            wxSum += p.weight * p.subtitleTime
            wySum += p.weight * p.shift
        }
        guard wSum > 0 else {
            model = nil
            return
        }
        let meanX = wxSum / wSum
        let meanY = wySum / wSum
        var sxx = 0.0
        var sxy = 0.0
        for p in inliers {
            let dx = p.subtitleTime - meanX
            sxx += p.weight * dx * dx
            sxy += p.weight * dx * (p.shift - meanY)
        }
        guard sxx > 0 else {
            model = nil
            return
        }
        let slope = sxy / sxx
        let offset = meanY - slope * meanX

        guard abs(slope) >= Self.minAbsSlope,
              abs(slope) <= Self.maxAbsSlope,
              abs(slope) * inlierSpan >= Self.minTotalDrift else {
            model = nil
            return
        }

        let madLinear = Self.median(inliers.map { abs($0.shift - (slope * $0.subtitleTime + offset)) })
        let constantShift = Self.median(inliers.map(\.shift))
        let madConstant = Self.median(inliers.map { abs($0.shift - constantShift) })
        guard madLinear <= Self.maxLinearMAD,
              madConstant > 0,
              madLinear <= Self.constantMADRatio * madConstant else {
            model = nil
            return
        }

        // Reject step cuts where a single piecewise-constant split fits better than a line.
        let sseLinear = inliers.reduce(0.0) { acc, p in
            let r = p.shift - (slope * p.subtitleTime + offset)
            return acc + r * r
        }
        var prefixY = [Double](repeating: 0, count: inliers.count + 1)
        var prefixY2 = [Double](repeating: 0, count: inliers.count + 1)
        for (idx, p) in inliers.enumerated() {
            prefixY[idx + 1] = prefixY[idx] + p.shift
            prefixY2[idx + 1] = prefixY2[idx] + p.shift * p.shift
        }
        let totalY = prefixY[inliers.count]
        let totalY2 = prefixY2[inliers.count]
        var bestStepSSE = Double.infinity
        if inliers.count >= 4 {
            for split in 2...(inliers.count - 2) {
                let leftN = Double(split)
                let rightN = Double(inliers.count - split)
                let leftY = prefixY[split]
                let rightY = totalY - leftY
                let leftSSE = max(0, prefixY2[split] - (leftY * leftY) / leftN)
                let rightSSE = max(0, (totalY2 - prefixY2[split]) - (rightY * rightY) / rightN)
                bestStepSSE = min(bestStepSSE, leftSSE + rightSSE)
            }
        }
        guard bestStepSSE >= sseLinear * Self.stepSSEMargin else {
            model = nil
            return
        }

        model = Model(
            scale: 1.0 + slope,
            offset: offset,
            span: inlierSpan,
            points: inliers.count,
            mad: madLinear)
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[mid] }
        return 0.5 * (sorted[mid - 1] + sorted[mid])
    }
}

enum AudioSyncGap {
    /// Whether the delay can change at `time` without a line jumping: none is on screen with the
    /// old delay or the new one, and none is due within `lead`.
    static func isClear(at time: Double, shown: [ClosedRange<Double>], from old: Double, to new: Double, lead: Double = 0.4) -> Bool {
        for delay in [old, new] {
            for line in shown where line.lowerBound + delay <= time + lead && line.upperBound + delay >= time {
                return false
            }
        }
        return true
    }
}

// MARK: - ASR Word-Anchor Sync

/// One recognised word at media time `time`, grouped into speech segments.
struct HeardWordAnchor: Equatable, Sendable {
    let time: Double
    let text: String
    let segment: Int
    let key: String

    init(time: Double, text: String, segment: Int) {
        self.time = time
        self.text = text
        self.segment = segment
        self.key = WordAnchorMatcher.normalize(text)
    }

    /// Converts `SpokenWord` output from `SpeechWordRecognizer` into segmented anchors,
    /// starting a new segment after silence gaps longer than `segmentGap`.
    static func from(spokenWords: [SpokenWord], segmentGap: Double = 0.8) -> [HeardWordAnchor] {
        let sorted = spokenWords.sorted { $0.start < $1.start }
        var out: [HeardWordAnchor] = []
        out.reserveCapacity(sorted.count)
        var segment = 0
        var lastEnd: Double?
        for word in sorted {
            if let lastEnd, word.start - lastEnd > segmentGap {
                segment += 1
            }
            out.append(HeardWordAnchor(time: word.start, text: word.text, segment: segment))
            lastEnd = max(lastEnd ?? word.end, word.end)
        }
        return out
    }
}

/// Media time = subtitle time * `scale` + `shift`, plus support metrics from heard words.
struct WordAnchorFit: Equatable, Sendable {
    let scale: Double
    let shift: Double
    let score: Double
    let segments: Int
    let runnerUp: Double
    let span: Double
    let anchorTime: Double

    static let minSegments = 3
    static let minScore = 3.0
    static let minRatio = 2.5

    var isConfident: Bool {
        segments >= Self.minSegments && score >= Self.minScore && score >= Self.minRatio * max(runnerUp, 0.5)
    }
}

/// Matches recognised English words (from `FluidAudio` Parakeet) against a subtitle's words.
/// Every non-stop word occurring at most 6 times votes for `mediaTime - subtitleTime` with weight
/// `1 / occurrences` plus `+1` for each adjacent word matching in order inside the same segment.
struct WordAnchorMatcher: Sendable {
    private struct SubWord: Sendable {
        let time: Double
        let word: String
        let firstInCue: Bool
    }

    private struct Vote: Sendable {
        let media: Double
        let sub: Double
        let units: Int
        let segment: Int
        let place: Int
        let firstInCue: Bool
    }

    private let words: [SubWord]
    private let index: [String: [Int]]

    static let maxShift: Double = 60.0
    static let windowSec: Double = 0.7
    static let maxOccurrences = 6
    static let minRateSpan: Double = 180.0
    static let minRateSegments = 5
    static let localWindow: Double = 120.0
    static let rateMargin: Double = 1.3
    /// 60ths so `1/1..1/6` and whole neighbour bonuses sum exactly.
    static let weightUnits = 60
    static let placeCapUnits = 90
    static let rateCandidates: [Double] = [
        24_000.0 / 23_976.0, 23_976.0 / 24_000.0,
        25.0 / 23.976, 23.976 / 25.0,
        25.0 / 24.0, 24.0 / 25.0,
    ]
    private static let stopWords: Set<String> = Set(
        ("the a an and or but to of in on at for is it i you he she we they me my your our his her its " +
         "be are was were am do did not no yes so that this with as what who how why oh uh um")
            .split(separator: " ").map(String.init)
    )
    private static let tagRegex = try! NSRegularExpression(pattern: #"<[^>]+>|\{[^}]*\}"#)
    private static let nonWordRegex = try! NSRegularExpression(pattern: #"[^\p{L}\p{N}']"#)

    init(cues: [(start: Double, end: Double, text: String)]) {
        var builtWords: [SubWord] = []
        var builtIndex: [String: [Int]] = [:]
        for cue in cues.sorted(by: { $0.start < $1.start }) {
            let tokens = Self.tokenize(cue.text)
            guard !tokens.isEmpty else { continue }
            let duration = max(cue.end - cue.start, 0.001)
            for (k, word) in tokens.enumerated() {
                let time = cue.start + duration * Double(k) / Double(tokens.count)
                builtIndex[word, default: []].append(builtWords.count)
                builtWords.append(SubWord(time: time, word: word, firstInCue: k == 0))
            }
        }
        words = builtWords
        index = builtIndex
    }

    var isEmpty: Bool { words.isEmpty }

    func fit(heard: [HeardWordAnchor], maxShift: Double = maxShift) -> WordAnchorFit? {
        let votes = makeVotes(from: heard)
        guard !votes.isEmpty else { return nil }
        let unit = cluster(votes: votes, scale: 1.0, maxShift: maxShift, placeCap: nil)
        let minMedia = votes.map(\.media).min() ?? 0
        let maxMedia = votes.map(\.media).max() ?? 0
        if maxMedia - minMedia < Self.minRateSpan { return unit }

        let unitScore = unit?.score ?? 0
        var best = unit
        for scale in Self.rateCandidates {
            guard let candidate = cluster(votes: votes, scale: scale, maxShift: maxShift, placeCap: nil),
                  candidate.segments >= Self.minRateSegments else { continue }
            if candidate.score > (best?.score ?? 0) * Self.rateMargin,
               candidate.score > unitScore * Self.rateMargin {
                best = candidate
            }
        }
        if let best, best != unit { return best }

        // Place-capped fallback so an opening-heavy transcript can't drown out drift across a film.
        let unitByPlace = cluster(votes: votes, scale: 1.0, maxShift: maxShift, placeCap: Self.placeCapUnits)
        var bestByPlace: WordAnchorFit?
        for scale in Self.rateCandidates {
            guard let candidate = cluster(votes: votes, scale: scale, maxShift: maxShift, placeCap: Self.placeCapUnits),
                  candidate.segments >= Self.minRateSegments,
                  candidate.span >= Self.minRateSpan,
                  candidate.isConfident else { continue }
            if candidate.score > (bestByPlace?.score ?? 0) * Self.rateMargin,
               candidate.score > (unitByPlace?.score ?? 0) * Self.rateMargin {
                bestByPlace = candidate
            }
        }
        return bestByPlace ?? unit
    }

    private func makeVotes(from heard: [HeardWordAnchor]) -> [Vote] {
        var votes: [Vote] = []
        var segmentIDs: [Int: Int] = [:]
        var placeIDs: [Int: Int] = [:]
        for i in heard.indices {
            let h = heard[i]
            guard h.key.count >= 3, !Self.stopWords.contains(h.key),
                  let occurrences = index[h.key],
                  occurrences.count <= Self.maxOccurrences else { continue }
            let next = i + 1 < heard.count ? heard[i + 1] : nil
            let prev = i > 0 ? heard[i - 1] : nil
            let segIdx: Int
            if let existing = segmentIDs[h.segment] { segIdx = existing }
            else { segIdx = segmentIDs.count; segmentIDs[h.segment] = segIdx }
            let placeKey = Int(h.time / Self.localWindow)
            let placeIdx: Int
            if let existing = placeIDs[placeKey] { placeIdx = existing }
            else { placeIdx = placeIDs.count; placeIDs[placeKey] = placeIdx }

            for j in occurrences {
                var weight = Self.weightUnits / occurrences.count
                if let next, next.segment == h.segment, j + 1 < words.count, words[j + 1].word == next.key {
                    weight += Self.weightUnits
                }
                if let prev, prev.segment == h.segment, j > 0, words[j - 1].word == prev.key {
                    weight += Self.weightUnits
                }
                votes.append(Vote(
                    media: h.time,
                    sub: words[j].time,
                    units: weight,
                    segment: segIdx,
                    place: placeIdx,
                    firstInCue: words[j].firstInCue))
            }
        }
        return votes
    }

    private func cluster(
        votes: [Vote],
        scale: Double,
        maxShift: Double,
        placeCap: Int?
    ) -> WordAnchorFit? {
        let kept = votes.compactMap { v -> (vote: Vote, shift: Double)? in
            let s = v.media - scale * v.sub
            return abs(s) <= maxShift ? (v, s) : nil
        }.sorted { $0.shift < $1.shift }
        guard !kept.isEmpty else { return nil }

        var perSegment: [Int: Int] = [:]
        var perPlace: [Int: Int] = [:]
        var activeSegments = 0
        var activeUnits = 0

        func add(_ v: Vote) {
            let sc = perSegment[v.segment, default: 0]
            if sc == 0 { activeSegments += 1 }
            perSegment[v.segment] = sc + 1
            if let placeCap {
                let old = perPlace[v.place, default: 0]
                let new = old + v.units
                perPlace[v.place] = new
                activeUnits += min(new, placeCap) - min(old, placeCap)
            } else {
                activeUnits += v.units
            }
        }
        func remove(_ v: Vote) {
            let sc = (perSegment[v.segment] ?? 1) - 1
            if sc <= 0 { activeSegments -= 1; perSegment[v.segment] = 0 }
            else { perSegment[v.segment] = sc }
            if let placeCap {
                let old = perPlace[v.place, default: 0]
                let new = old - v.units
                perPlace[v.place] = new
                activeUnits += min(new, placeCap) - min(old, placeCap)
            } else {
                activeUnits -= v.units
            }
        }

        var bestScore = -1
        var bestFrom = 0
        var bestTo = 0
        var bestSegments = 0
        var from = 0
        for to in kept.indices {
            add(kept[to].vote)
            while kept[to].shift - kept[from].shift > Self.windowSec {
                remove(kept[from].vote)
                from += 1
            }
            let score = activeUnits * min(activeSegments, 6)
            if score > bestScore {
                bestScore = score
                bestFrom = from
                bestTo = to
                bestSegments = activeSegments
            }
        }

        let inCluster = kept[bestFrom...bestTo]
        let firsts = inCluster.filter(\.vote.firstInCue).map(\.shift)
        let center = firsts.count >= 2 ? Self.median(firsts) : Self.median(inCluster.map(\.shift))
        let times = inCluster.map(\.vote.media)
        let minTime = times.min() ?? 0
        let maxTime = times.max() ?? 0

        // Strongest competing cluster more than 2 s away.
        let far = kept.filter { abs($0.shift - center) > 2.0 }
        var runnerUp = 0
        perSegment.removeAll(keepingCapacity: true)
        perPlace.removeAll(keepingCapacity: true)
        activeSegments = 0
        activeUnits = 0
        var f = 0
        for t in far.indices {
            add(far[t].vote)
            while far[t].shift - far[f].shift > Self.windowSec {
                remove(far[f].vote)
                f += 1
            }
            runnerUp = max(runnerUp, activeUnits)
        }

        return WordAnchorFit(
            scale: scale,
            shift: center,
            score: Double(bestScore) / Double(Self.weightUnits * 6),
            segments: bestSegments,
            runnerUp: Double(runnerUp) / Double(Self.weightUnits),
            span: maxTime - minTime,
            anchorTime: Self.median(times))
    }

    static func normalize(_ word: String) -> String {
        let lower = word.lowercased()
        let range = NSRange(lower.startIndex..., in: lower)
        let stripped = nonWordRegex.stringByReplacingMatches(in: lower, range: range, withTemplate: "")
        return stripped.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
    }

    static func tokenize(_ text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        let clean = tagRegex.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
        return clean.split(whereSeparator: \.isWhitespace)
            .map { normalize(String($0)) }
            .filter { !$0.isEmpty }
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) * 0.5
    }
}

/// Bridges a non-English target subtitle to an English ASR word-anchor mapping using timing-only
/// alignment (`SubtitleSyncAligner`), or directly against live Generated English subtitle cues.
enum SubtitleASRBridge {
    static let liveMinCues = 20
    static let liveMinSpan: Double = 60.0
    static let liveMaxShift: Double = 60.0
    static let liveMinCoverage: Double = 0.80

    static func combine(
        targetCues: [SubtitleTimingCue],
        englishReferenceCues: [SubtitleTimingCue],
        englishFit: WordAnchorFit
    ) -> SubtitleSyncMapping? {
        guard englishFit.isConfident else { return nil }
        let alignment = SubtitleSyncAligner.align(target: targetCues, reference: englishReferenceCues)
        guard alignment.verdict == .confident,
              let bridge = alignment.plan?.main ?? alignment.fit?.mapping else {
            return nil
        }
        // Media = englishScale * (bridgeScale * target + bridgeOffset) + englishShift
        return SubtitleSyncMapping(
            scale: englishFit.scale * bridge.scale,
            offset: englishFit.scale * bridge.offset + englishFit.shift)
    }

    /// Aligns a target subtitle directly against live Generated English subtitle cues (which are
    /// already timed on the audio clock). Aligns the shorter live cues *into* the wider target
    /// window and inverts the mapping so `checkable` stays ~100% even for short partial transcripts.
    static func alignAgainstLiveReference(
        targetCues: [SubtitleTimingCue],
        generatedCues: [SubtitleTimingCue],
        maxShift: Double = liveMaxShift
    ) -> (mapping: SubtitleSyncMapping, fit: SubtitleSyncFit)? {
        let generated = generatedCues.filter { $0.isDialogue && $0.end > $0.start }.sorted { $0.start < $1.start }
        guard generated.count >= liveMinCues,
              let firstGen = generated.first,
              let lastGen = generated.last,
              (lastGen.end - firstGen.start) >= liveMinSpan else {
            return nil
        }
        let windowTarget = targetCues.filter {
            $0.isDialogue && $0.end >= firstGen.start - maxShift && $0.start <= lastGen.end + maxShift
        }
        guard windowTarget.count >= liveMinCues else { return nil }
        let alignment = SubtitleSyncAligner.align(target: generated, reference: windowTarget)
        guard alignment.verdict == .confident,
              let fit = alignment.fit,
              fit.coverage >= liveMinCoverage else {
            return nil
        }
        let forward = alignment.plan?.main ?? fit.mapping
        guard forward.scale > 0 else { return nil }
        let inverse = keepingOwnRate(
            SubtitleSyncMapping(scale: 1.0 / forward.scale, offset: -forward.offset / forward.scale),
            heard: firstGen.start...lastGen.end)
        guard abs(inverse.offset) <= maxShift else { return nil }
        return (inverse, fit)
    }

    /// The words of a sung opening can happen to fit dialogue half a minute away, but only for a
    /// while. So speech heard by Apple's recognizer moves a subtitle by more than this at once only
    /// when it said the same before the newest `heardSpeechHold` seconds of it. Replayed over 3,728
    /// starts in 11 episodes and 6 languages, wrong matches went from 3 to 0.
    static let heardSpeechAloneLimit = 3.0
    static let heardSpeechHold = 40.0

    /// Whether `mapping`, found in `words`, may move the subtitle from `current` (its delay now).
    static func heardSpeechHolds(
        _ mapping: SubtitleSyncMapping,
        words: [SpokenWord],
        targetCues: [SubtitleTimingCue],
        from current: Double
    ) -> Bool {
        guard abs(mapping.offset - current) > heardSpeechAloneLimit || abs(mapping.scale - 1) > 0.0005 else { return true }
        guard let last = words.map(\.end).max() else { return false }
        let earlier = words.filter { $0.end < last - heardSpeechHold }
        guard let before = alignAgainstLiveReference(
            targetCues: targetCues,
            generatedCues: SpeechUtterances.cues(from: earlier))?.mapping else { return false }
        // Compared where the earlier speech was heard.
        let middle = ((earlier.first?.start ?? 0) + (earlier.last?.end ?? 0)) / 2
        func delay(_ mapping: SubtitleSyncMapping) -> Double { mapping.offset + (mapping.scale - 1) * middle }
        return abs(delay(before) - delay(mapping)) <= 0.5
    }

    /// A rate this close to 1 can't be told from 1 in minutes of heard speech (×0.999 moves a line
    /// 0.1 s per 100 s), yet taken whole it moves far parts of the subtitle by over a second. Real
    /// rate changes (25 against 23.976 fps, ×0.959) are far outside it.
    static let liveRateTolerance = 0.002

    /// `mapping` (subtitle time to media time) at the subtitle's own rate when its rate is within
    /// `liveRateTolerance` of 1, holding the subtitle where it was heard.
    static func keepingOwnRate(_ mapping: SubtitleSyncMapping, heard: ClosedRange<Double>) -> SubtitleSyncMapping {
        guard mapping.scale != 1, abs(mapping.scale - 1) < liveRateTolerance else { return mapping }
        let middle = (heard.lowerBound + heard.upperBound) / 2
        // The subtitle time shown at the middle of what was heard.
        let shown = (middle - mapping.offset) / mapping.scale
        return SubtitleSyncMapping(scale: 1, offset: middle - shown)
    }
}

// MARK: - Silero VAD v5 (16 kHz, float16, Accelerate-backed)

/// Parsed weights for the 16 kHz branch of Silero VAD v5 (MIT License, Silero Team).
final class SileroVadWeights: @unchecked Sendable {
    let enc0Weight: [Float]
    let enc0Bias: [Float]
    let enc1Weight: [Float]
    let enc1Bias: [Float]
    let enc2Weight: [Float]
    let enc2Bias: [Float]
    let enc3Weight: [Float]
    let enc3Bias: [Float]
    /// Row-major `[4 * 128, 128 + 128]`: input weights followed by recurrent weights (i, f, g, o).
    let lstmWeight: [Float]
    let lstmBias: [Float]
    let decoderWeight: [Float]
    let decoderBias: Float

    private static let magic = Array("NSVAD16\0".utf8)

    private static let sharedLock = NSLock()
    nonisolated(unsafe) private static var cachedShared: SileroVadWeights?
    nonisolated(unsafe) private static var didAttemptLoad = false

    static func bundled() -> SileroVadWeights? {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        if didAttemptLoad { return cachedShared }
        didAttemptLoad = true
        guard let url = Bundle.main.url(forResource: "silero_vad_v5_16k", withExtension: "bin"),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        cachedShared = try? read(from: data)
        return cachedShared
    }

    init(
        enc0Weight: [Float], enc0Bias: [Float],
        enc1Weight: [Float], enc1Bias: [Float],
        enc2Weight: [Float], enc2Bias: [Float],
        enc3Weight: [Float], enc3Bias: [Float],
        lstmWeight: [Float], lstmBias: [Float],
        decoderWeight: [Float], decoderBias: Float
    ) {
        self.enc0Weight = enc0Weight
        self.enc0Bias = enc0Bias
        self.enc1Weight = enc1Weight
        self.enc1Bias = enc1Bias
        self.enc2Weight = enc2Weight
        self.enc2Bias = enc2Bias
        self.enc3Weight = enc3Weight
        self.enc3Bias = enc3Bias
        self.lstmWeight = lstmWeight
        self.lstmBias = lstmBias
        self.decoderWeight = decoderWeight
        self.decoderBias = decoderBias
    }

    enum LoadError: Error {
        case invalidMagic
        case invalidTensorCount(Int)
        case truncated
        case invalidShape
    }

    static func read(from data: Data) throws -> SileroVadWeights {
        let bytes = [UInt8](data)
        var cursor = 0
        guard bytes.count >= magic.count + 4 else { throw LoadError.truncated }
        guard Array(bytes[0..<magic.count]) == magic else { throw LoadError.invalidMagic }
        cursor += magic.count

        func readUInt32() throws -> Int {
            guard cursor + 4 <= bytes.count else { throw LoadError.truncated }
            let value = Int(bytes[cursor])
                | (Int(bytes[cursor + 1]) << 8)
                | (Int(bytes[cursor + 2]) << 16)
                | (Int(bytes[cursor + 3]) << 24)
            cursor += 4
            return value
        }
        func readUInt16() throws -> UInt16 {
            guard cursor + 2 <= bytes.count else { throw LoadError.truncated }
            let value = UInt16(bytes[cursor]) | (UInt16(bytes[cursor + 1]) << 8)
            cursor += 2
            return value
        }

        let count = try readUInt32()
        guard count == 14 else { throw LoadError.invalidTensorCount(count) }
        var tensors: [[Float]] = []
        tensors.reserveCapacity(count)
        for _ in 0..<count {
            let size = try readUInt32()
            guard size >= 0, cursor + size * 2 <= bytes.count else { throw LoadError.truncated }
            var values = [Float](repeating: 0, count: size)
            for i in 0..<size {
                values[i] = halfToFloat(try readUInt16())
            }
            tensors.append(values)
        }
        guard tensors[0].count == 128 * 129 * 3,
              tensors[1].count == 128,
              tensors[2].count == 64 * 128 * 3,
              tensors[3].count == 64,
              tensors[4].count == 64 * 64 * 3,
              tensors[5].count == 64,
              tensors[6].count == 128 * 64 * 3,
              tensors[7].count == 128,
              tensors[8].count == 512 * 128,
              tensors[9].count == 512 * 128,
              tensors[10].count == 512,
              tensors[11].count == 512,
              tensors[12].count == 128,
              tensors[13].count == 1 else {
            throw LoadError.invalidShape
        }
        var lstmWeight = [Float](repeating: 0, count: 512 * 256)
        let weightIh = tensors[8]
        let weightHh = tensors[9]
        for g in 0..<512 {
            for k in 0..<128 {
                lstmWeight[g * 256 + k] = weightIh[g * 128 + k]
                lstmWeight[g * 256 + 128 + k] = weightHh[g * 128 + k]
            }
        }
        let lstmBias = (0..<512).map { tensors[10][$0] + tensors[11][$0] }
        return SileroVadWeights(
            enc0Weight: tensors[0], enc0Bias: tensors[1],
            enc1Weight: tensors[2], enc1Bias: tensors[3],
            enc2Weight: tensors[4], enc2Bias: tensors[5],
            enc3Weight: tensors[6], enc3Bias: tensors[7],
            lstmWeight: lstmWeight, lstmBias: lstmBias,
            decoderWeight: tensors[12], decoderBias: tensors[13][0])
    }

    private static func halfToFloat(_ half: UInt16) -> Float {
        let sign = UInt32(half & 0x8000) << 16
        let exponent = Int((half >> 10) & 0x1F)
        let mantissa = UInt32(half & 0x3FF)
        if exponent == 0 {
            let magnitude = Float(mantissa) * 5.9604645e-8
            return sign != 0 ? -magnitude : magnitude
        }
        let bits: UInt32
        if exponent == 0x1F {
            bits = sign | 0x7F80_0000 | (mantissa << 13)
        } else {
            bits = sign | UInt32(exponent - 15 + 127) << 23 | (mantissa << 13)
        }
        return Float(bitPattern: bits)
    }
}

/// Pure Swift + Accelerate inference for Silero VAD v5 (16 kHz mono, 512 samples / 32 ms chunks).
final class SileroVad {
    static let sampleRate = 16_000
    static let chunkSamples = 512
    static let chunkDuration = Double(chunkSamples) / Double(sampleRate)
    private static let contextSamples = 64
    private static let reflectPad = 64
    private static let paddedSamples = contextSamples + chunkSamples + reflectPad // 640
    private static let stftSize = 256
    private static let stftHop = 128
    private static let stftBins = stftSize / 2 + 1 // 129
    private static let stftFrames = (paddedSamples - stftSize) / stftHop + 1 // 4
    private static let lstmInputSize = 128
    private static let lstmHiddenSize = 128

    private static let hannWindow: [Float] = (0..<stftSize).map { i in
        Float(0.5 - 0.5 * cos(2.0 * Double.pi * Double(i) / Double(stftSize)))
    }

    private let weights: SileroVadWeights
    private let fftSetup: FFTSetup
    private var context = [Float](repeating: 0, count: contextSamples)
    private var padded = [Float](repeating: 0, count: paddedSamples)
    private var windowed = [Float](repeating: 0, count: stftSize)
    private var fftReal = [Float](repeating: 0, count: stftSize / 2)
    private var fftImag = [Float](repeating: 0, count: stftSize / 2)
    private var magnitude = [Float](repeating: 0, count: stftBins * stftFrames)
    private var enc0 = [Float](repeating: 0, count: 128 * 4)
    private var enc1 = [Float](repeating: 0, count: 64 * 2)
    private var enc2 = [Float](repeating: 0, count: 64 * 1)
    private var enc3 = [Float](repeating: 0, count: 128 * 1)
    private var lstmInput = [Float](repeating: 0, count: lstmInputSize + lstmHiddenSize)
    private var gates = [Float](repeating: 0, count: 4 * lstmHiddenSize)
    private var cell = [Float](repeating: 0, count: lstmHiddenSize)
    private var column = [Float](repeating: 0, count: stftBins * 3)

    init(weights: SileroVadWeights) {
        self.weights = weights
        self.fftSetup = vDSP_create_fftsetup(vDSP_Length(8), FFTRadix(kFFTRadix2))!
    }

    deinit {
        vDSP_destroy_fftsetup(fftSetup)
    }

    func reset() {
        for i in context.indices { context[i] = 0 }
        for i in lstmInput.indices { lstmInput[i] = 0 }
        for i in cell.indices { cell[i] = 0 }
    }

    /// Returns speech probability (`0...1`) for exactly `chunkSamples` (512) mono 16 kHz samples.
    func process(_ chunk: UnsafeBufferPointer<Float>) -> Float {
        precondition(chunk.count == Self.chunkSamples)
        let inputLength = Self.contextSamples + Self.chunkSamples
        for i in 0..<Self.contextSamples { padded[i] = context[i] }
        for i in 0..<Self.chunkSamples { padded[Self.contextSamples + i] = chunk[i] }
        // Right reflect pad of 64 samples matching Silero ONNX export.
        for j in 0..<Self.reflectPad {
            padded[inputLength + j] = padded[inputLength - 2 - j]
        }
        for i in 0..<Self.contextSamples {
            context[i] = chunk[Self.chunkSamples - Self.contextSamples + i]
        }

        computeStftMagnitude()
        conv1d(input: magnitude, inChannels: Self.stftBins, inLength: Self.stftFrames,
               weight: weights.enc0Weight, bias: weights.enc0Bias, outChannels: 128, stride: 1, output: &enc0)
        conv1d(input: enc0, inChannels: 128, inLength: 4,
               weight: weights.enc1Weight, bias: weights.enc1Bias, outChannels: 64, stride: 2, output: &enc1)
        conv1d(input: enc1, inChannels: 64, inLength: 2,
               weight: weights.enc2Weight, bias: weights.enc2Bias, outChannels: 64, stride: 2, output: &enc2)
        conv1d(input: enc2, inChannels: 64, inLength: 1,
               weight: weights.enc3Weight, bias: weights.enc3Bias, outChannels: 128, stride: 1, output: &enc3)
        return lstmStep()
    }

    private func computeStftMagnitude() {
        let half = Self.stftSize / 2
        for frame in 0..<Self.stftFrames {
            let start = frame * Self.stftHop
            padded.withUnsafeBufferPointer { padPtr in
                Self.hannWindow.withUnsafeBufferPointer { winPtr in
                    vDSP_vmul(padPtr.baseAddress! + start, 1, winPtr.baseAddress!, 1, &windowed, 1, vDSP_Length(Self.stftSize))
                }
            }
            fftReal.withUnsafeMutableBufferPointer { rPtr in
                fftImag.withUnsafeMutableBufferPointer { iPtr in
                    var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                    windowed.withUnsafeBufferPointer { wPtr in
                        wPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexPtr in
                            vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, vDSP_Length(8), FFTDirection(FFT_FORWARD))
                    // vDSP_fft_zrip scales output by 2×; realp[0] = DC, imagp[0] = Nyquist.
                    magnitude[0 * Self.stftFrames + frame] = abs(rPtr[0]) * 0.5
                    magnitude[half * Self.stftFrames + frame] = abs(iPtr[0]) * 0.5
                    for bin in 1..<half {
                        let re = rPtr[bin] * 0.5
                        let im = iPtr[bin] * 0.5
                        magnitude[bin * Self.stftFrames + frame] = (re * re + im * im).squareRoot()
                    }
                }
            }
        }
    }

    private func conv1d(
        input: [Float],
        inChannels: Int,
        inLength: Int,
        weight: [Float],
        bias: [Float],
        outChannels: Int,
        stride: Int,
        output: inout [Float]
    ) {
        let outLength = (inLength - 1) / stride + 1
        let width = inChannels * 3
        weight.withUnsafeBufferPointer { wPtr in
            column.withUnsafeMutableBufferPointer { colPtr in
                for t in 0..<outLength {
                    let center = t * stride
                    var j = 0
                    var row = 0
                    for _ in 0..<inChannels {
                        colPtr[j] = center > 0 ? input[row + center - 1] : 0
                        colPtr[j + 1] = input[row + center]
                        colPtr[j + 2] = center + 1 < inLength ? input[row + center + 1] : 0
                        j += 3
                        row += inLength
                    }
                    for o in 0..<outChannels {
                        var dot: Float = 0
                        vDSP_dotpr(wPtr.baseAddress! + o * width, 1, colPtr.baseAddress!, 1, &dot, vDSP_Length(width))
                        let acc = bias[o] + dot
                        output[o * outLength + t] = acc > 0 ? acc : 0
                    }
                }
            }
        }
    }

    private func lstmStep() -> Float {
        let hidden = Self.lstmHiddenSize
        let width = Self.lstmInputSize + hidden
        for k in 0..<Self.lstmInputSize { lstmInput[k] = enc3[k] }
        weights.lstmWeight.withUnsafeBufferPointer { wPtr in
            lstmInput.withUnsafeBufferPointer { xPtr in
                for g in 0..<(4 * hidden) {
                    var dot: Float = 0
                    vDSP_dotpr(wPtr.baseAddress! + g * width, 1, xPtr.baseAddress!, 1, &dot, vDSP_Length(width))
                    gates[g] = weights.lstmBias[g] + dot
                }
            }
        }
        var logit = weights.decoderBias
        for j in 0..<hidden {
            let i = Self.sigmoid(gates[j])
            let f = Self.sigmoid(gates[hidden + j])
            let c = Foundation.tanh(gates[2 * hidden + j])
            let o = Self.sigmoid(gates[3 * hidden + j])
            let nextCell = f * cell[j] + i * c
            cell[j] = nextCell
            let h = o * Foundation.tanh(nextCell)
            lstmInput[Self.lstmInputSize + j] = h
            if h > 0 { logit += weights.decoderWeight[j] * h }
        }
        return Self.sigmoid(logit)
    }

    private static func sigmoid(_ x: Float) -> Float {
        Float(1.0 / (1.0 + exp(-Double(x))))
    }
}

/// Thread-safe speech gate wrapping `SileroVad` for short recognition windows (e.g. Parakeet).
/// Short-circuits on the first chunk at or above `threshold` so speech windows pass almost instantly;
/// returns `true` for windows shorter than a single 32 ms chunk so short edges are never dropped.
final class SileroVadSpeechGate: @unchecked Sendable {
    static let defaultThreshold: Float = 0.25

    private let lock = NSLock()
    private let vad: SileroVad
    private let threshold: Float

    init(weights: SileroVadWeights, threshold: Float = SileroVadSpeechGate.defaultThreshold) {
        self.vad = SileroVad(weights: weights)
        self.threshold = threshold
    }

    static func bundled(threshold: Float = defaultThreshold) -> SileroVadSpeechGate? {
        SileroVadWeights.bundled().map { SileroVadSpeechGate(weights: $0, threshold: threshold) }
    }

    func containsSpeech(samples: [Float], sampleRate: Double) -> Bool {
        guard sampleRate > 0, !samples.isEmpty else { return false }
        let ratio = sampleRate / Double(SileroVad.sampleRate)
        let estimated16k = Int(Double(samples.count) / max(ratio, 0.001))
        guard estimated16k >= SileroVad.chunkSamples else { return true }

        lock.lock()
        defer { lock.unlock() }
        vad.reset()
        let halfKernel = max(1, Int(ratio * 0.5))
        var chunk = [Float]()
        chunk.reserveCapacity(SileroVad.chunkSamples)
        var position: Double = 0
        let count = samples.count
        var evaluatedAny = false
        while position < Double(count) {
            let center = Int(position)
            let lo = max(0, center - halfKernel)
            let hi = min(count - 1, center + halfKernel)
            var sum: Float = 0
            var n = 0
            for idx in lo...hi {
                sum += samples[idx]
                n += 1
            }
            chunk.append(n > 0 ? sum / Float(n) : 0)
            if chunk.count == SileroVad.chunkSamples {
                evaluatedAny = true
                let prob = chunk.withUnsafeBufferPointer { vad.process($0) }
                chunk.removeAll(keepingCapacity: true)
                if prob >= threshold { return true }
            }
            position += ratio
        }
        return !evaluatedAny
    }
}

/// Resamples incoming PCM audio to 16 kHz mono (anti-aliased linear/boxcar downsampler) and feeds
/// Silero VAD v5 chunks, mapping the resulting 32 ms speech probabilities onto the 50 Hz frame grid.
final class SileroVadMeter {
    private let vad: SileroVad
    private(set) var sampleRate: Double
    private var ratio: Double
    private var position: Double = 0
    private var chunk = [Float]()
    private var chunkStartTime: Double = 0
    private var nextExpectedTime: Double?
    private var warmupRemaining = 2

    init(weights: SileroVadWeights, sampleRate: Double = 48_000) {
        self.vad = SileroVad(weights: weights)
        self.sampleRate = sampleRate
        self.ratio = sampleRate / Double(SileroVad.sampleRate)
        self.chunk.reserveCapacity(SileroVad.chunkSamples)
    }

    func updateSampleRate(_ newRate: Double) {
        guard newRate > 0, newRate != sampleRate else { return }
        sampleRate = newRate
        ratio = newRate / Double(SileroVad.sampleRate)
        reset()
    }

    func reset() {
        vad.reset()
        position = 0
        chunk.removeAll(keepingCapacity: true)
        nextExpectedTime = nil
        warmupRemaining = 2
    }

    /// Consumes PCM samples starting at `time` (source seconds) and returns `(frame, probability)`
    /// entries on the 50 Hz (`20 ms`) frame grid.
    func add(_ samples: UnsafeBufferPointer<Float>, at time: Double, discontinuity: Bool) -> [(frame: Int, probability: Float)] {
        guard time.isFinite, time >= 0, !samples.isEmpty else { return [] }
        if discontinuity || nextExpectedTime.map({ abs($0 - time) > 0.05 }) ?? true {
            reset()
            chunkStartTime = time
        }
        let duration = Double(samples.count) / sampleRate
        nextExpectedTime = time + duration

        let inputCount = samples.count
        var out: [(frame: Int, probability: Float)] = []
        let fps = Double(AudioSubtitleSync.framesPerSecond)
        let halfKernel = max(1, Int(ratio * 0.5))

        while position < Double(inputCount) {
            let center = Int(position)
            let lo = max(0, center - halfKernel)
            let hi = min(inputCount - 1, center + halfKernel)
            var sum: Float = 0
            var count = 0
            for idx in lo...hi {
                sum += samples[idx]
                count += 1
            }
            if chunk.isEmpty {
                chunkStartTime = time + position / sampleRate
            }
            chunk.append(count > 0 ? sum / Float(count) : 0)
            if chunk.count == SileroVad.chunkSamples {
                let prob = chunk.withUnsafeBufferPointer { vad.process($0) }
                chunk.removeAll(keepingCapacity: true)
                if warmupRemaining > 0 {
                    warmupRemaining -= 1
                } else {
                    let firstFrame = Int((chunkStartTime * fps).rounded(.down))
                    let lastFrame = max(firstFrame, Int(((chunkStartTime + SileroVad.chunkDuration) * fps).rounded(.down)) - 1)
                    for f in firstFrame...lastFrame {
                        out.append((frame: f, probability: prob))
                    }
                }
            }
            position += ratio
        }
        position -= Double(inputCount)
        return out
    }
}

// MARK: - Smart Audio-Language Router

/// Chooses the single best already-downloaded speech model for the playing audio track
/// without ever loading two models in RAM at once or triggering extra downloads:
/// - English / untagged → Parakeet (110M or Ultra) for word-anchor sync or English bridging.
/// - 24 non-English European languages covered by Parakeet Ultra (TDT 0.6B v3) → reuses Ultra
///   in timing-only mode so any subtitle language can align with no extra download.
/// - Everything else (e.g. Japanese/Korean/Chinese/Arabic/Vietnamese, or European when only 110M
///   is downloaded) → skips English Parakeet and stays cleanly on Silero VAD v5.
enum AudioSyncLanguageRouter {
    enum AudioLanguageKind: Equatable, Sendable {
        case english
        /// One of the 24 non-English European languages supported by `AsrModelVersion.ultra`.
        case ultraEuropean(String)
        case otherNonEnglish(String)
        case unknown
    }

    enum Route: Equatable, Sendable {
        case parakeetEnglishWords(SpeechModelQuality)
        case parakeetUltraTiming(language: String)
        case vadOnly(reason: String)
    }

    /// Maps ISO-639-1, ISO-639-2/B/T codes, and common English track names to canonical 2-letter codes.
    static let canonicalCodes: [String: String] = [
        // English
        "en": "en", "eng": "en", "english": "en",
        // 24 non-English European languages supported by Parakeet Ultra / TDT v3
        "bg": "bg", "bul": "bg", "bulgarian": "bg",
        "hr": "hr", "hrv": "hr", "croatian": "hr",
        "cs": "cs", "cze": "cs", "ces": "cs", "czech": "cs",
        "da": "da", "dan": "da", "danish": "da",
        "nl": "nl", "dut": "nl", "nld": "nl", "dutch": "nl",
        "et": "et", "est": "et", "estonian": "et",
        "fi": "fi", "fin": "fi", "finnish": "fi",
        "fr": "fr", "fre": "fr", "fra": "fr", "french": "fr",
        "de": "de", "ger": "de", "deu": "de", "german": "de",
        "el": "el", "gre": "el", "ell": "el", "greek": "el",
        "hu": "hu", "hun": "hu", "hungarian": "hu",
        "it": "it", "ita": "it", "italian": "it",
        "lv": "lv", "lav": "lv", "latvian": "lv",
        "lt": "lt", "lit": "lt", "lithuanian": "lt",
        "mt": "mt", "mlt": "mt", "maltese": "mt",
        "pl": "pl", "pol": "pl", "polish": "pl",
        "pt": "pt", "por": "pt", "portuguese": "pt",
        "ro": "ro", "rum": "ro", "ron": "ro", "romanian": "ro",
        "ru": "ru", "rus": "ru", "russian": "ru",
        "sk": "sk", "slo": "sk", "slk": "sk", "slovak": "sk",
        "sl": "sl", "slv": "sl", "slovenian": "sl",
        "es": "es", "spa": "es", "spanish": "es",
        "sv": "sv", "swe": "sv", "swedish": "sv",
        "uk": "uk", "ukr": "uk", "ukrainian": "uk",
        // Common non-Ultra languages (so we explicitly skip English Parakeet)
        "ja": "ja", "jpn": "ja", "japanese": "ja",
        "ko": "ko", "kor": "ko", "korean": "ko",
        "zh": "zh", "chi": "zh", "zho": "zh", "chinese": "zh", "mandarin": "zh", "cantonese": "zh",
        "ar": "ar", "ara": "ar", "arabic": "ar",
        "vi": "vi", "vie": "vi", "vietnamese": "vi",
        "tr": "tr", "tur": "tr", "turkish": "tr",
        "hi": "hi", "hin": "hi", "hindi": "hi",
        "th": "th", "tha": "th", "thai": "th",
        "he": "he", "heb": "he", "hebrew": "he",
        "fa": "fa", "per": "fa", "fas": "fa", "persian": "fa",
        "id": "id", "ind": "id", "indonesian": "id",
        "ms": "ms", "may": "ms", "msa": "ms", "malay": "ms",
        "no": "no", "nor": "no", "nob": "no", "nno": "no", "norwegian": "no",
    ]

    static let ultraEuropeanCodes: Set<String> = [
        "bg", "hr", "cs", "da", "nl", "et", "fi", "fr", "de", "el", "hu", "it",
        "lv", "lt", "mt", "pl", "pt", "ro", "ru", "sk", "sl", "es", "sv", "uk",
    ]

    private static let unknownTags: Set<String> = ["", "und", "mul", "zxx", "mis", "unknown", "none"]

    static func classify(language: String, languageName: String = "", name: String = "") -> AudioLanguageKind {
        for raw in [language, languageName] {
            if let code = normalizedCode(raw) {
                return kind(for: code)
            }
        }
        // Fall back to word tokens inside the track title (e.g. "Japanese Stereo").
        let tokens = name.lowercased()
            .split { !$0.isLetter }
            .map(String.init)
        for token in tokens where token.count >= 4 {
            if let code = canonicalCodes[token] {
                return kind(for: code)
            }
        }
        let cleaned = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = cleaned.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? cleaned
        if !unknownTags.contains(base) {
            return .otherNonEnglish(base)
        }
        return .unknown
    }

    static func route(
        language: String,
        languageName: String = "",
        name: String = "",
        selectedQuality: SpeechModelQuality,
        hasStandard: Bool,
        hasUltra: Bool
    ) -> Route {
        let preferredEnglish: SpeechModelQuality? = {
            if selectedQuality == .highAccuracy, hasUltra { return .highAccuracy }
            if selectedQuality == .standard, hasStandard { return .standard }
            if hasUltra { return .highAccuracy }
            if hasStandard { return .standard }
            return nil
        }()

        switch classify(language: language, languageName: languageName, name: name) {
        case .english, .unknown:
            if let preferredEnglish {
                return .parakeetEnglishWords(preferredEnglish)
            }
            return .vadOnly(reason: "no speech model downloaded")
        case .ultraEuropean(let code):
            if hasUltra {
                return .parakeetUltraTiming(language: code)
            }
            return .vadOnly(reason: "non-English audio (\(code)); Parakeet Ultra not downloaded")
        case .otherNonEnglish(let code):
            return .vadOnly(reason: "non-English audio (\(code)); using Silero VAD")
        }
    }

    private static func normalizedCode(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if let direct = canonicalCodes[trimmed] { return direct }
        let base = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? trimmed
        return canonicalCodes[base]
    }

    private static func kind(for code: String) -> AudioLanguageKind {
        if code == "en" { return .english }
        if ultraEuropeanCodes.contains(code) { return .ultraEuropean(code) }
        return .otherNonEnglish(code)
    }
}
