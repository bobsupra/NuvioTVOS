import Accelerate
import Foundation

/// Confidence and offset estimate produced by `ExternalAudioSyncMatcher`.
public struct ExternalAudioSyncEstimate: Sendable, Equatable {
    /// Seconds to shift the external audio relative to the primary video
    /// (positive delays external audio; negative advances it).
    public let offsetSeconds: Double
    /// Robust z-score (MAD) of the winning correlation peak above the baseline.
    public let standout: Double
    /// Ratio of the best competing peak (> 1 s away) to the winning peak.
    public let rival: Double
    /// Maximum distance (seconds) between the first-half peak, second-half peak, and full-window peak.
    public let halvesApart: Double
    /// Duration of the primary comparison window actually analyzed (seconds).
    public let windowSeconds: Double

    public static let minStandout = 5.5
    public static let maxRival = 0.80
    public static let maxHalvesApart = 0.25

    public var isReliable: Bool {
        standout >= Self.minStandout
            && rival <= Self.maxRival
            && halvesApart <= Self.maxHalvesApart
    }

    public init(
        offsetSeconds: Double,
        standout: Double,
        rival: Double,
        halvesApart: Double,
        windowSeconds: Double
    ) {
        self.offsetSeconds = offsetSeconds
        self.standout = standout
        self.rival = rival
        self.halvesApart = halvesApart
        self.windowSeconds = windowSeconds
    }
}

/// Compact 50 fps multi-band energy & onset representation for audio-to-audio alignment.
public struct ExternalAudioBandFeatures: Sendable, Equatable {
    public let startTimeSeconds: Double
    public let frameCount: Int
    /// Locally mean-removed 50 fps feature vectors, each of length `frameCount`.
    public let low: [Float]
    public let mid: [Float]
    public let high: [Float]
    public let onset: [Float]

    public var durationSeconds: Double {
        Double(frameCount) / Double(ExternalAudioSyncMatcher.framesPerSecond)
    }

    public init(
        startTimeSeconds: Double,
        frameCount: Int,
        low: [Float],
        mid: [Float],
        high: [Float],
        onset: [Float]
    ) {
        self.startTimeSeconds = startTimeSeconds
        self.frameCount = frameCount
        self.low = low
        self.mid = mid
        self.high = high
        self.onset = onset
    }
}

/// Cross-language audio-to-audio alignment via 3-band log-energy + onset normalized cross-correlation.
public enum ExternalAudioSyncMatcher {
    public static let framesPerSecond = 50
    public static let defaultMaxShiftSeconds = 35.0
    private static let movingAverageHalfFrames = 100 // 2.0 s local context
    private static let floorDB: Double = -55.0

    /// Extract 50 fps multi-band features from contiguous mono Float32 PCM samples.
    public static func extractFeatures(
        monoPCM: [Float],
        sampleRate: Double = 48_000,
        startTimeSeconds: Double = 0
    ) -> ExternalAudioBandFeatures {
        guard sampleRate > 0, !monoPCM.isEmpty else {
            return ExternalAudioBandFeatures(
                startTimeSeconds: startTimeSeconds,
                frameCount: 0,
                low: [],
                mid: [],
                high: [],
                onset: []
            )
        }
        let hop = max(1, Int((sampleRate / Double(framesPerSecond)).rounded()))
        let frameCount = monoPCM.count / hop
        guard frameCount > 0 else {
            return ExternalAudioBandFeatures(
                startTimeSeconds: startTimeSeconds,
                frameCount: 0,
                low: [],
                mid: [],
                high: [],
                onset: []
            )
        }

        // Cascaded 4th-order filters (-24 dB/oct) isolate the M&E bass (<280 Hz) and highs (>3200 Hz)
        // from speech (300-3000 Hz) so dubbed dialogue doesn't bleed into the M&E bands.
        var lpLow1 = BiquadFilter.lowPass(280, sampleRate: sampleRate)
        var lpLow2 = BiquadFilter.lowPass(280, sampleRate: sampleRate)
        var hpMid1 = BiquadFilter.highPass(300, sampleRate: sampleRate)
        var lpMid1 = BiquadFilter.lowPass(3000, sampleRate: sampleRate)
        var hpHigh1 = BiquadFilter.highPass(3200, sampleRate: sampleRate)
        var hpHigh2 = BiquadFilter.highPass(3200, sampleRate: sampleRate)

        var rawLow = [Float](repeating: 0, count: frameCount)
        var rawMid = [Float](repeating: 0, count: frameCount)
        var rawHigh = [Float](repeating: 0, count: frameCount)
        var rawME = [Float](repeating: 0, count: frameCount)

        let invHop = 1.0 / Double(hop)
        for frame in 0..<frameCount {
            let base = frame * hop
            var sumLow = 0.0
            var sumMid = 0.0
            var sumHigh = 0.0
            for i in 0..<hop {
                let x = monoPCM[base + i]
                let l = lpLow2.process(lpLow1.process(x))
                let m = lpMid1.process(hpMid1.process(x))
                let h = hpHigh2.process(hpHigh1.process(x))
                sumLow += Double(l * l)
                sumMid += Double(m * m)
                sumHigh += Double(h * h)
            }
            let lowDB = max(10.0 * log10(sumLow * invHop + 1e-10), floorDB)
            let midDB = max(10.0 * log10(sumMid * invHop + 1e-10), floorDB)
            let highDB = max(10.0 * log10(sumHigh * invHop + 1e-10), floorDB)
            rawLow[frame] = Float(lowDB)
            rawMid[frame] = Float(midDB)
            rawHigh[frame] = Float(highDB)
            rawME[frame] = Float(0.5 * (lowDB + highDB))
        }

        // Onset envelope from the M&E (low + high) stem so transient SFX/music align across dubs.
        let softME = movingAverage(rawME, half: 2)
        var rawOnset = [Float](repeating: 0, count: frameCount)
        for i in 1..<frameCount {
            rawOnset[i] = max(softME[i] - softME[i - 1], 0)
        }

        return ExternalAudioBandFeatures(
            startTimeSeconds: startTimeSeconds,
            frameCount: frameCount,
            low: localDemean(rawLow, half: movingAverageHalfFrames),
            mid: localDemean(rawMid, half: movingAverageHalfFrames),
            high: localDemean(rawHigh, half: movingAverageHalfFrames),
            onset: localDemean(rawOnset, half: movingAverageHalfFrames)
        )
    }

    /// Estimate the presentation offset (`ExternalAudioSource.offsetSeconds`) that aligns `secondary`
    /// onto `primary`. Positive means `secondary` must be delayed relative to `primary`.
    public static func estimate(
        primary: ExternalAudioBandFeatures,
        secondary: ExternalAudioBandFeatures,
        maxShiftSeconds: Double = defaultMaxShiftSeconds
    ) -> ExternalAudioSyncEstimate? {
        let fps = Double(framesPerSecond)
        let minFrames = framesPerSecond * 10
        guard primary.frameCount >= minFrames,
              secondary.frameCount >= minFrames,
              maxShiftSeconds > 0 else {
            return nil
        }

        let pLen = primary.frameCount
        let sLen = secondary.frameCount
        let maxShiftFrames = Int((maxShiftSeconds * fps).rounded())
        let minOffsetFrames = -maxShiftFrames
        let maxOffsetFrames = maxShiftFrames
        let shiftCount = maxOffsetFrames - minOffsetFrames + 1
        guard shiftCount >= 3 else { return nil }

        // Offset `o` relates primary time `p0 + i/fps` to secondary time `s0 + j/fps = p0 + i/fps - o`,
        // hence `j = i + m` where `m = round((p0 - s0) * fps) - offsetFrames`.
        // As `offsetFrames` steps from `-maxShiftFrames` to `+maxShiftFrames`, `m` steps DOWN from
        // `mMax` to `mMin` by 1. Mapping `k = m - mMin` gives a contiguous ascending range
        // `[mMin, mMax]` that `vDSP_conv` evaluates in one call per band.
        let deltaStartFrames = Int(((primary.startTimeSeconds - secondary.startTimeSeconds) * fps).rounded())
        let mMin = deltaStartFrames - maxOffsetFrames
        let mMax = deltaStartFrames - minOffsetFrames
        let mCount = mMax - mMin + 1
        guard mCount == shiftCount else { return nil }

        let minOverlap = max(minFrames / 2, Int(Double(pLen) * 0.6))
        let half = pLen / 2

        let bands: [(p: [Float], s: [Float], weight: Float)] = [
            (primary.low, secondary.low, 1.35),
            (primary.high, secondary.high, 1.25),
            (primary.onset, secondary.onset, 1.20),
            (primary.mid, secondary.mid, 0.35),
        ]

        var firstHalfScores = [Float](repeating: 0, count: shiftCount)
        var secondHalfScores = [Float](repeating: 0, count: shiftCount)
        var fullScores = [Float](repeating: 0, count: shiftCount)
        var activeWeightTotal: Float = 0

        let padLeft = max(0, -mMin) + 4
        let padRight = max(0, (mMax + pLen) - sLen) + 4

        for band in bands {
            let pPrefixEnergy = prefixSumOfSquares(band.p)
            let sPrefixEnergy = prefixSumOfSquares(band.s)
            guard (pPrefixEnergy.last ?? 0) > 1e-4, (sPrefixEnergy.last ?? 0) > 1e-4 else { continue }

            var sPadded = [Float](repeating: 0, count: padLeft + sLen + padRight)
            band.s.withUnsafeBufferPointer { src in
                sPadded.withUnsafeMutableBufferPointer { dst in
                    dst.baseAddress!.advanced(by: padLeft).update(from: src.baseAddress!, count: sLen)
                }
            }

            let fullDots = correlateContiguous(
                signal: sPadded,
                signalStart: padLeft + mMin,
                filter: band.p,
                filterStart: 0,
                filterCount: pLen,
                shifts: mCount
            )
            let h1Dots = correlateContiguous(
                signal: sPadded,
                signalStart: padLeft + mMin,
                filter: band.p,
                filterStart: 0,
                filterCount: half,
                shifts: mCount
            )
            let h2Dots = correlateContiguous(
                signal: sPadded,
                signalStart: padLeft + mMin + half,
                filter: band.p,
                filterStart: half,
                filterCount: pLen - half,
                shifts: mCount
            )

            var addedAny = false
            for idx in 0..<shiftCount {
                let m = mMax - idx
                let k = m - mMin

                let iLo = max(0, -m)
                let iHi = min(pLen, sLen - m)
                guard iHi - iLo >= minOverlap else { continue }

                let sLo = iLo + m
                let sHi = iHi + m
                let sEnergyFull = max(0, sPrefixEnergy[sHi] - sPrefixEnergy[sLo])
                let pEnergyFull = max(0, pPrefixEnergy[iHi] - pPrefixEnergy[iLo])
                let fullDenom = (pEnergyFull * sEnergyFull).squareRoot()
                guard fullDenom > 1e-5 else { continue }

                fullScores[idx] += band.weight * (fullDots[k] / fullDenom)
                addedAny = true

                let h1Lo = max(iLo, 0)
                let h1Hi = min(iHi, half)
                if h1Hi - h1Lo >= minOverlap / 3 {
                    let eS1 = max(0, sPrefixEnergy[h1Hi + m] - sPrefixEnergy[h1Lo + m])
                    let eP1 = max(0, pPrefixEnergy[h1Hi] - pPrefixEnergy[h1Lo])
                    let d1 = (eP1 * eS1).squareRoot()
                    if d1 > 1e-5 {
                        firstHalfScores[idx] += band.weight * (h1Dots[k] / d1)
                    }
                }

                let h2Lo = max(iLo, half)
                let h2Hi = min(iHi, pLen)
                if h2Hi - h2Lo >= minOverlap / 3 {
                    let eS2 = max(0, sPrefixEnergy[h2Hi + m] - sPrefixEnergy[h2Lo + m])
                    let eP2 = max(0, pPrefixEnergy[h2Hi] - pPrefixEnergy[h2Lo])
                    let d2 = (eP2 * eS2).squareRoot()
                    if d2 > 1e-5 {
                        secondHalfScores[idx] += band.weight * (h2Dots[k] / d2)
                    }
                }
            }
            if addedAny { activeWeightTotal += band.weight }
        }

        guard activeWeightTotal > 0 else { return nil }

        func offsetAt(_ peak: (index: Int, sub: Double)) -> Double {
            (Double(minOffsetFrames + peak.index) + peak.sub) / fps
        }

        let best = peakOf(fullScores)
        let top = fullScores[best.index]
        guard top > 0 else { return nil }

        let bestOffset = offsetAt(best)
        let p1 = offsetAt(peakOf(firstHalfScores))
        let p2 = offsetAt(peakOf(secondHalfScores))
        let halvesApart = max(abs(p1 - bestOffset), abs(p2 - bestOffset))

        let apartFrames = framesPerSecond
        var rivalTop = -Float.infinity
        for k in 0..<shiftCount where abs(k - best.index) > apartFrames {
            rivalTop = max(rivalTop, fullScores[k])
        }

        let sorted = fullScores.sorted()
        let median = sorted[sorted.count / 2]
        let deviations = fullScores.map { abs($0 - median) }.sorted()
        let spread = Double(deviations[deviations.count / 2]) * 1.4826
        let standout = spread > 1e-6 ? Double(top - median) / spread : 0

        return ExternalAudioSyncEstimate(
            offsetSeconds: ExternalAudioSource.clampOffset(bestOffset),
            standout: standout,
            rival: rivalTop.isFinite ? Double(rivalTop / top) : 0,
            halvesApart: halvesApart,
            windowSeconds: primary.durationSeconds
        )
    }

    // MARK: - DSP Helpers

    private struct BiquadFilter {
        let b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
        var z1: Float = 0, z2: Float = 0

        mutating func process(_ x: Float) -> Float {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }

        static func highPass(_ frequency: Double, sampleRate: Double) -> BiquadFilter {
            let w = 2.0 * Double.pi * frequency / sampleRate
            let c = cos(w)
            let alpha = sin(w) / (2.0 * 0.7071)
            let a0 = 1.0 + alpha
            return BiquadFilter(
                b0: Float((1.0 + c) / 2.0 / a0),
                b1: Float(-(1.0 + c) / a0),
                b2: Float((1.0 + c) / 2.0 / a0),
                a1: Float(-2.0 * c / a0),
                a2: Float((1.0 - alpha) / a0)
            )
        }

        static func lowPass(_ frequency: Double, sampleRate: Double) -> BiquadFilter {
            let w = 2.0 * Double.pi * frequency / sampleRate
            let c = cos(w)
            let alpha = sin(w) / (2.0 * 0.7071)
            let a0 = 1.0 + alpha
            return BiquadFilter(
                b0: Float((1.0 - c) / 2.0 / a0),
                b1: Float((1.0 - c) / a0),
                b2: Float((1.0 - c) / 2.0 / a0),
                a1: Float(-2.0 * c / a0),
                a2: Float((1.0 - alpha) / a0)
            )
        }
    }

    private static func movingAverage(_ values: [Float], half: Int) -> [Float] {
        guard !values.isEmpty else { return [] }
        var sums = [Double](repeating: 0, count: values.count + 1)
        for i in values.indices { sums[i + 1] = sums[i] + Double(values[i]) }
        return values.indices.map { i in
            let lo = max(i - half, 0), hi = min(i + half + 1, values.count)
            return Float((sums[hi] - sums[lo]) / Double(hi - lo))
        }
    }

    private static func localDemean(_ values: [Float], half: Int) -> [Float] {
        let avg = movingAverage(values, half: half)
        return zip(values, avg).map { $0 - $1 }
    }

    private static func prefixSumOfSquares(_ values: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: values.count + 1)
        var acc = 0.0
        for i in values.indices {
            acc += Double(values[i]) * Double(values[i])
            out[i + 1] = Float(acc)
        }
        return out
    }

    /// `out[k] = sum_{t=0..<filterCount} signal[signalStart + k + t] * filter[filterStart + t]`.
    private static func correlateContiguous(
        signal: [Float],
        signalStart: Int,
        filter: [Float],
        filterStart: Int,
        filterCount: Int,
        shifts: Int
    ) -> [Float] {
        var out = [Float](repeating: 0, count: shifts)
        guard filterCount > 0, shifts > 0,
              signalStart >= 0,
              signal.count >= signalStart + shifts + filterCount - 1,
              filter.count >= filterStart + filterCount else {
            return out
        }
        signal.withUnsafeBufferPointer { sig in
            filter.withUnsafeBufferPointer { flt in
                out.withUnsafeMutableBufferPointer { dst in
                    vDSP_conv(
                        sig.baseAddress! + signalStart, 1,
                        flt.baseAddress! + filterStart, 1,
                        dst.baseAddress!, 1,
                        vDSP_Length(shifts),
                        vDSP_Length(filterCount)
                    )
                }
            }
        }
        return out
    }

    private static func peakOf(_ values: [Float]) -> (index: Int, sub: Double) {
        var index = 0
        for k in values.indices where values[k] > values[index] { index = k }
        var sub = 0.0
        if index > 0, index < values.count - 1 {
            let l = Double(values[index - 1]), c = Double(values[index]), r = Double(values[index + 1])
            let curve = l - 2.0 * c + r
            if curve < 0 { sub = min(max(0.5 * (l - r) / curve, -0.5), 0.5) }
        }
        return (index, sub)
    }
}
