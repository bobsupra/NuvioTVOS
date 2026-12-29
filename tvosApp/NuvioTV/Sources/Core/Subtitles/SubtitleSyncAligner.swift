import Foundation

/// How an add-on subtitle's times move onto the video: `time * scale + offset`, in seconds.
/// A scale other than 1 corrects a subtitle made for another frame rate (25 against 23.976).
struct SubtitleSyncMapping: Codable, Equatable, Sendable {
    var scale: Double
    var offset: Double

    static let identity = SubtitleSyncMapping(scale: 1, offset: 0)

    func callAsFunction(_ time: Double) -> Double { time * scale + offset }

    /// The largest move this mapping makes to a time in `span`.
    func largestShift(over span: ClosedRange<Double>) -> Double {
        max(abs(self(span.lowerBound) - span.lowerBound), abs(self(span.upperBound) - span.upperBound))
    }

    /// How far apart two mappings put a time in `span` at most.
    func distance(to other: SubtitleSyncMapping, over span: ClosedRange<Double>) -> Double {
        max(abs(self(span.lowerBound) - other(span.lowerBound)), abs(self(span.upperBound) - other(span.upperBound)))
    }
}

/// How well a mapping puts the subtitle's lines onto the reference.
struct SubtitleSyncFit: Equatable, Sendable {
    var mapping: SubtitleSyncMapping
    /// Share of lines that start within half a second of a reference line, or mostly overlap one.
    var coverage: Double
    /// Lines that start within half a second of a reference line.
    var startMatches: Int
    /// The longest run of lines next to nothing in the reference.
    var longestMiss: Int
    /// Median distance between matched starts after the mapping, in seconds.
    var medianError: Double
    var lineCount: Int
    /// Lines the reference can check: those landing inside its blocks (not in a long silence).
    var checkable: Int = 0
    /// Share of the lines' time the reference covers, and what chance alone gives.
    var match: Double = 0
    var chance: Double = 0
    /// What chance alone gives for a line start within `startTolerance` of a reference start.
    var startChance: Double = 0
}

enum SubtitleSyncVerdict: Equatable, Sendable {
    case confident
    /// Too few lines (in the subtitle or the reference) to judge.
    case tooFewLines
    /// No mapping puts enough lines on the reference.
    case noMatch
    /// Two different mappings fit about as well: no telling which is right.
    case ambiguous
}

struct SubtitleSyncAlignment: Equatable, Sendable {
    var fit: SubtitleSyncFit?
    var verdict: SubtitleSyncVerdict
    /// How each line moves (parts with shifts of their own), with what was noticed on the way.
    var plan: SubtitleSyncPlan? = nil
    var remarks: [SubtitleSyncRemark] = []
    /// Composite alignment quality (0…1) used to rank alternatives and decide progressive upgrades.
    var qualityScore: Double = 0
}

/// Summary metrics from banded cue/group dynamic-programming alignment (`1:1`, `1:2`, `2:1`, `1:3`, `3:1`, `2:2`).
struct SubtitleSyncGroupSummary: Equatable, Sendable {
    var matchedTarget: Int
    var targetCoverage: Double
    var referenceCoverage: Double
    var averageGroupCost: Double
    var simpleGroupRatio: Double
    var medianResidual: Double
    var longestTargetSkipRun: Int
    var matchedPairs: [(targetCenter: Double, refCenter: Double)] = []

    static func == (lhs: SubtitleSyncGroupSummary, rhs: SubtitleSyncGroupSummary) -> Bool {
        lhs.matchedTarget == rhs.matchedTarget
            && lhs.targetCoverage == rhs.targetCoverage
            && lhs.referenceCoverage == rhs.referenceCoverage
            && lhs.averageGroupCost == rhs.averageGroupCost
            && lhs.simpleGroupRatio == rhs.simpleGroupRatio
            && lhs.medianResidual == rhs.medianResidual
            && lhs.longestTargetSkipRun == rhs.longestTargetSkipRun
    }
}

/// Quality scoring and exceptional-match gate for progressive alternative selection.
enum SubtitleSyncQuality {
    static let minUpgradeGain: Double = 0.03
    static let residualUpgradeDrop: Double = 0.15
    static let residualUpgradeMinGain: Double = 0.015
    static let exceptionalQuality: Double = 0.95
    static let exceptionalCoverage: Double = 0.99
    static let exceptionalResidual: Double = 0.12

    static func score(
        fit: SubtitleSyncFit,
        plan: SubtitleSyncPlan,
        group: SubtitleSyncGroupSummary? = nil
    ) -> Double {
        let targetCov = group?.targetCoverage ?? fit.coverage
        let refCov = group?.referenceCoverage ?? min(1.0, fit.coverage)
        let avgCost = group?.averageGroupCost ?? min(2.0, fit.medianError * 4.0)
        let simpleRatio = group?.simpleGroupRatio ?? (fit.checkable > 0 ? min(1.0, Double(fit.startMatches) / Double(fit.checkable)) : 0)
        let skipRun = min(group?.longestTargetSkipRun ?? fit.longestMiss, 8)
        let residual = min(max(group?.medianResidual ?? fit.medianError, 0), 0.6)
        let edits = max(0, plan.parts.count - 1)
        let raw = 0.34 * targetCov
            + 0.20 * refCov
            + 0.28 / (1.0 + avgCost)
            + 0.18 * simpleRatio
            - 0.002 * Double(skipRun)
            - residual / 4.0
            - 0.020 * Double(edits)
        return min(max(raw, 0), 1)
    }

    static func isExceptional(score: Double, fit: SubtitleSyncFit, plan: SubtitleSyncPlan) -> Bool {
        !plan.isSplit
            && fit.medianError <= exceptionalResidual
            && score >= exceptionalQuality
            && fit.coverage >= exceptionalCoverage
    }

    static func isMeaningfulUpgrade(
        candidateScore: Double,
        candidateResidual: Double,
        currentScore: Double,
        currentResidual: Double
    ) -> Bool {
        let gain = candidateScore - currentScore
        if gain >= minUpgradeGain { return true }
        return (currentResidual - candidateResidual) >= residualUpgradeDrop && gain >= residualUpgradeMinGain
    }
}

/// Finds the mapping that lines an add-on subtitle up with a reference timeline (the subtitles
/// embedded in the video), from line timing only, so the two may be in different languages.
///
/// Every line start votes for the offsets that would put it on a reference start; the strongest
/// offsets of each frame rate ratio are then scored on all lines and refined to the median error.
/// A mapping is used only when most lines land on the reference and no other mapping comes close.
enum SubtitleSyncAligner {
    /// 1 first: it wins a tie. Then the PAL speed-up both ways, 24 against 23.976, 25 against 24.
    static let scales: [Double] = [1, 25 / 23.976, 23.976 / 25, 24 / 23.976, 23.976 / 24, 25 / 24, 24 / 25]
    static let maxOffset: Double = 300
    static let wideMaxOffset: Double = 600
    static let binWidth: Double = 0.1
    static let wideBinWidth: Double = 0.25
    static let spanScaleRange: ClosedRange<Double> = 0.94...1.06
    static let spanScaleDedup: Double = 0.00035
    static let smoothingBins = 3
    static let peaksPerScale = 3
    static let peakSeparation: Double = 1.5
    static let startTolerance: Double = 0.5
    static let minLines = 20
    static let minCoverage: Double = 0.8
    /// With a sparse reference (PGS, fewer lines than the subtitle) less coverage does, when the
    /// match is clearly above chance.
    static let minSparseCoverage: Double = 0.6
    static let sparseLift: Double = 1.5
    static let minStartShare: Double = 0.4
    static let maxMissRun = 12
    /// Match against what chance gives on a reference this dense (anime-titulky: < 1.2 = the
    /// reference doesn't belong to the subtitle).
    static let minLift: Double = 1.2
    /// A reference covering this much of the time by chance is dense (dialogue and signs in one
    /// track): its overlap tells little, so the line starts decide…
    static let denseReferenceChance: Double = 0.5
    /// …when this many times more of them land on a reference start than chance gives
    /// (KAA DVD: 68 % of the starts against ~35 % by chance, overlap 79 % against 70 %).
    static let minStartLift: Double = 1.5
    /// The main mapping has to put this share of the line starts on the reference before
    /// parts are looked for.
    static let partsMinStartShare: Double = 0.35
    /// A refined frame rate ratio at most this far from the voted one (czmask smoothDrift: 0.2 %).
    static let maxDrift: Double = 0.002
    /// A different mapping with this share of the best one's matched starts makes the result
    /// ambiguous. Starts, not overlap: a mapping a second off still overlaps most lines.
    static let rivalShare: Double = 0.8
    /// Mappings closer than this everywhere count as the same answer.
    static let distinctMappings: Double = 1.0

    static func align(target: [SubtitleTimingCue], reference: [SubtitleTimingCue]) -> SubtitleSyncAlignment {
        let prepared = SubtitleSyncParts.Target(target)
        let lines = prepared.lines
        let referenceCues = reference.sorted { $0.start < $1.start }
        if lines.count < minLines {
            // Sparse-target fallback (e.g. forced external subtitle against full dialogue reference).
            if lines.count >= 8, referenceCues.count >= max(minLines, lines.count * 3),
               let sparse = alignSparseTarget(lines: lines, referenceCues: referenceCues) {
                return sparse
            }
            return SubtitleSyncAlignment(fit: nil, verdict: .tooFewLines)
        }
        guard referenceCues.count >= minLines else {
            return SubtitleSyncAlignment(fit: nil, verdict: .tooFewLines)
        }
        let primary = alignPass(
            prepared: prepared,
            referenceCues: referenceCues,
            maxOffset: maxOffset,
            binWidth: binWidth)
        if primary.verdict == .noMatch {
            let wide = alignPass(
                prepared: prepared,
                referenceCues: referenceCues,
                maxOffset: wideMaxOffset,
                binWidth: wideBinWidth)
            if wide.verdict == .confident {
                return wide
            }
        }
        return primary
    }

    /// Aligns a sparse external target (8–19 cues, e.g. forced lines) spanning a meaningful share
    /// of a full-dialogue embedded reference (`>= 3x` cues, `>= 35%` of reference span) using strict
    /// histogram margin and residual thresholds.
    static func alignSparseTarget(
        lines: [SubtitleTimingCue],
        referenceCues: [SubtitleTimingCue]
    ) -> SubtitleSyncAlignment? {
        guard let tFirst = lines.first?.start, let tLast = lines.last?.end,
              let rFirst = referenceCues.first?.start, let rLast = referenceCues.last?.end else {
            return nil
        }
        let targetSpan = tLast - tFirst
        let refSpan = rLast - rFirst
        guard refSpan > 0, targetSpan >= 0.35 * refSpan else { return nil }
        let starts = referenceCues.map(\.start)
        let offsets = votedOffsets(
            lines: lines,
            referenceStarts: starts,
            scale: 1,
            maxOffset: maxOffset,
            binWidth: 0.25)
        guard !offsets.isEmpty else { return nil }
        let tolerance = 0.45
        typealias ScoredOffset = (offset: Double, hits: Int, median: Double)
        func evalOffset(_ rawOffset: Double) -> ScoredOffset {
            var errors: [Double] = []
            for line in lines {
                let mapped = line.start + rawOffset
                if let near = nearest(starts, to: mapped) {
                    let err = near - mapped
                    if abs(err) <= tolerance { errors.append(err) }
                }
            }
            guard !errors.isEmpty else { return (rawOffset, 0, .infinity) }
            errors.sort()
            let med = errors[errors.count / 2]
            let refined = rawOffset + med
            var refinedErrors: [Double] = []
            for line in lines {
                let mapped = line.start + refined
                if let near = nearest(starts, to: mapped) {
                    let err = near - mapped
                    if abs(err) <= tolerance { refinedErrors.append(abs(err)) }
                }
            }
            refinedErrors.sort()
            let finalMed = refinedErrors.isEmpty ? .infinity : refinedErrors[refinedErrors.count / 2]
            return (refined, refinedErrors.count, finalMed)
        }
        let scored: [ScoredOffset] = offsets.map(evalOffset).sorted { lhs, rhs in
            if lhs.hits != rhs.hits { return lhs.hits > rhs.hits }
            return lhs.median < rhs.median
        }
        guard let best = scored.first else { return nil }
        let bestRatio = Double(best.hits) / Double(lines.count)
        let runnerRatio = scored.count > 1 ? Double(scored[1].hits) / Double(lines.count) : 0
        let strict = lines.count < 15
        let minRatio = strict ? 0.88 : 0.78
        let minMargin = strict ? 0.20 : 0.15
        let maxMedian = strict ? 0.16 : 0.22
        guard bestRatio >= minRatio, (bestRatio - runnerRatio) >= minMargin, best.median <= maxMedian else {
            return nil
        }
        let mapping = SubtitleSyncMapping(scale: 1, offset: best.offset)
        let plan = SubtitleSyncPlan.single(mapping, lines: lines.count)
        let timeline = SubtitleSyncParts.Reference(referenceCues)
        let intervals = mergedIntervals(referenceCues)
        let fit = evaluate(lines: lines, referenceStarts: starts, intervals: intervals, plan: plan, timeline: timeline)
        let quality = SubtitleSyncQuality.score(fit: fit, plan: plan)
        return SubtitleSyncAlignment(
            fit: fit,
            verdict: .confident,
            plan: plan,
            remarks: [.score(match: fit.match, chance: fit.chance)],
            qualityScore: quality)
    }

    static func candidateScales(lines: [SubtitleTimingCue], referenceCues: [SubtitleTimingCue]) -> [Double] {
        var result = scales
        guard let targetFirst = lines.first?.start, let targetLast = lines.last?.end,
              let refFirst = referenceCues.first?.start, let refLast = referenceCues.last?.end else {
            return result
        }
        let targetSpan = targetLast - targetFirst
        let refSpan = refLast - refFirst
        guard targetSpan >= 60, refSpan >= 60 else { return result }
        let observed = refSpan / targetSpan
        if spanScaleRange.contains(observed),
           !result.contains(where: { abs($0 - observed) <= spanScaleDedup }) {
            result.append(observed)
        }
        return result
    }

    private static func alignPass(
        prepared: SubtitleSyncParts.Target,
        referenceCues: [SubtitleTimingCue],
        maxOffset: Double,
        binWidth: Double
    ) -> SubtitleSyncAlignment {
        let lines = prepared.lines
        let starts = referenceCues.map(\.start)
        let intervals = mergedIntervals(referenceCues)
        let span = lines[0].start...max(lines[lines.count - 1].end, lines[0].start + 1)
        let scalesToTry = candidateScales(lines: lines, referenceCues: referenceCues)

        var fits: [SubtitleSyncFit] = []
        for scale in scalesToTry {
            for offset in votedOffsets(lines: lines, referenceStarts: starts, scale: scale,
                                       maxOffset: maxOffset, binWidth: binWidth) {
                var fit = evaluate(lines: lines, referenceStarts: starts, intervals: intervals,
                                   mapping: SubtitleSyncMapping(scale: scale, offset: offset))
                for _ in 0..<2 where fit.startMatches > 0 && abs(fit.medianError) > 0.001 {
                    let refined = SubtitleSyncMapping(scale: scale, offset: fit.mapping.offset + fit.medianError)
                    let next = evaluate(lines: lines, referenceStarts: starts, intervals: intervals, mapping: refined)
                    guard next.coverage >= fit.coverage - 0.001 else { break }
                    fit = next
                }
                fits.append(fit)
            }
        }
        guard var best = fits.max(by: { better($1, than: $0) }) else {
            return SubtitleSyncAlignment(fit: nil, verdict: .noMatch)
        }
        // A frame rate change stays when it beats scale = 1 in starts, coverage, or absolute error.
        if best.mapping.scale != 1,
           let plain = fits.filter({ $0.mapping.scale == 1 }).max(by: { better($1, than: $0) }) {
            let bestAbsErr = medianAbsError(lines: lines, referenceStarts: starts, mapping: best.mapping)
            let plainAbsErr = medianAbsError(lines: lines, referenceStarts: starts, mapping: plain.mapping)
            if Double(plain.startMatches) >= Double(best.startMatches) - 0.02 * Double(lines.count),
               plain.coverage >= best.coverage - 0.015,
               plainAbsErr <= bestAbsErr + 0.03 {
                best = plain
            }
        }

        // Parts with shifts of their own, once the main mapping explains most of the subtitle.
        let timeline = SubtitleSyncParts.Reference(referenceCues)
        var remarks: [SubtitleSyncRemark] = []
        var main = best.mapping
        if let smooth = refinedDrift(lines: lines, mapping: main, starts: starts, timeline: timeline) {
            main = smooth
            remarks.append(.drift(startShift: main(span.lowerBound) - span.lowerBound,
                                  endShift: main(span.upperBound) - span.upperBound))
        }
        var plan: SubtitleSyncPlan
        if Double(best.startMatches) >= partsMinStartShare * Double(lines.count) {
            let outcome = SubtitleSyncParts.plan(target: prepared, reference: timeline, main: main)
            plan = outcome.plan
            remarks = outcome.remarks + remarks
        } else {
            plan = .single(main, lines: lines.count)
            if prepared.excluded > 0, !prepared.songs.isEmpty {
                remarks.insert(.songs(lines: prepared.excluded, songs: prepared.songs), at: 0)
            }
        }

        // 13-probe gradual drift & piecewise cut/edit refinement for episodes and films not already split.
        if lines.count >= 200, referenceCues.count >= 200, !plan.isSplit {
            let initialFit = evaluate(lines: lines, referenceStarts: starts, intervals: intervals, plan: plan, timeline: timeline)
            if let probed = probeLocalShifts(
                lines: lines,
                referenceCues: referenceCues,
                starts: starts,
                intervals: intervals,
                timeline: timeline,
                baseMapping: plan.main,
                baseFit: initialFit) {
                plan = probed.plan
                remarks += probed.remarks
            }
        }

        var fit = evaluate(lines: lines, referenceStarts: starts, intervals: intervals, plan: plan, timeline: timeline)
        fit.mapping = plan.main
        remarks.append(.score(match: fit.match, chance: fit.chance))
        let startShare = Double(fit.startMatches) / Double(max(fit.checkable, 1))
        let startLift = fit.startChance > 0 ? startShare / fit.startChance : 0
        if fit.chance >= denseReferenceChance {
            remarks.append(.startScore(share: startShare, chance: fit.startChance))
        }
        let beforeStart = lines.filter { plan($0.start) < -1 }.count
        if beforeStart > 0 { remarks.append(.beforeStart(lines: beforeStart)) }

        let lift = fit.chance > 0 ? fit.match / fit.chance : 0
        let checkable = Double(fit.checkable)
        let enoughLines = checkable >= max(Double(minLines), 0.5 * Double(lines.count))
        let covered = fit.coverage >= minCoverage
            || (fit.coverage >= minSparseCoverage && lift >= sparseLift && Double(fit.startMatches) >= minStartShare * checkable)
        let splitTranslatedStarts = fit.coverage >= 0.78 && lift >= 1.6
            && Double(fit.startMatches) >= max(Double(minLines), 0.25 * checkable)
            && fit.startChance > 0 && startLift >= 1.5
        let enoughStarts = Double(fit.startMatches) >= max(Double(minLines), minStartShare * checkable)
            || splitTranslatedStarts
        let strongOverlap = fit.coverage >= 0.75 && lift >= 1.5 && (fit.startChance == 0 || startLift >= 1.4)
        let allowedMissRun = strongOverlap ? max(maxMissRun, min(30, Int(checkable) / 30)) : maxMissRun
        let lifted = lift >= minLift || (fit.chance >= denseReferenceChance && startLift >= minStartLift)
        guard enoughLines, covered, enoughStarts, fit.longestMiss <= allowedMissRun, lifted else {
            // Rescue heavily split/merged translations via banded cue/group DP + affine refit.
            if Double(best.startMatches) >= 0.25 * Double(lines.count),
               let group = alignGroups(target: lines, reference: referenceCues, mapping: plan.main),
               group.targetCoverage >= 0.88,
               group.averageGroupCost <= 1.25,
               group.simpleGroupRatio >= 0.55 {
                let refitted = refitAffine(pairs: group.matchedPairs, base: plan.main) ?? plan.main
                let rescuedPlan = SubtitleSyncPlan.single(refitted, lines: lines.count)
                var rescuedFit = evaluate(lines: lines, referenceStarts: starts, intervals: intervals, plan: rescuedPlan, timeline: timeline)
                rescuedFit.mapping = refitted
                let rescuedLift = rescuedFit.chance > 0 ? rescuedFit.match / rescuedFit.chance : 0
                if rescuedFit.coverage >= 0.78, rescuedLift >= minLift {
                    let quality = SubtitleSyncQuality.score(fit: rescuedFit, plan: rescuedPlan, group: group)
                    return SubtitleSyncAlignment(
                        fit: rescuedFit, verdict: .confident, plan: rescuedPlan, remarks: remarks, qualityScore: quality)
                }
            }
            return SubtitleSyncAlignment(fit: fit, verdict: .noMatch, plan: plan, remarks: remarks)
        }
        // A rival is a different mapping that fits about as well. One that matches a part of the
        // plan over that part's own stretch (half of a cut episode) is that part, not a rival.
        let partRanges: [(mapping: SubtitleSyncMapping, range: ClosedRange<Double>)] = plan.parts.enumerated().map { index, part in
            let lower = index == 0 ? span.lowerBound : max(part.from, span.lowerBound)
            let upper = index + 1 < plan.parts.count ? min(plan.parts[index + 1].from, span.upperBound) : span.upperBound
            return (part.mapping, lower...max(lower, upper))
        }
        // Compare rivals against the stronger of the initial and refined (drift/split) start counts,
        // so a recovered drift solution that beats both mediocre initial peaks isn't marked ambiguous.
        let rivalBaseline = max(best.startMatches, fit.startMatches)
        let rival = fits.contains { other in
            other.mapping.distance(to: plan.main, over: span) > distinctMappings
                && other.mapping.distance(to: best.mapping, over: span) > distinctMappings
                && !partRanges.contains { other.mapping.distance(to: $0.mapping, over: $0.range) <= distinctMappings }
                && Double(other.startMatches) >= Double(rivalBaseline) * rivalShare
        }
        let verdict: SubtitleSyncVerdict = rival ? .ambiguous : .confident
        // Fast path: skip heavy group DP on slam-dunk constant-delay matches.
        let baseAbsErr = medianAbsError(lines: lines, referenceStarts: starts, mapping: plan.main)
        let isFastExactMatch = verdict == .confident
            && !plan.isSplit
            && abs(plan.main.scale - 1.0) <= 0.0001
            && fit.coverage >= 0.99
            && Double(fit.startMatches) / Double(max(fit.checkable, 1)) >= 0.92
            && fit.longestMiss <= 2
            && baseAbsErr <= 0.05
        var groupSummary = (verdict == .confident && !plan.isSplit && !isFastExactMatch)
            ? alignGroups(target: lines, reference: referenceCues, mapping: plan.main)
            : nil
        if verdict == .confident, !plan.isSplit, let summary = groupSummary,
           let refitted = refitAffine(pairs: summary.matchedPairs, base: plan.main) {
            let refinedPlan = SubtitleSyncPlan.single(refitted, lines: lines.count)
            var refinedFit = evaluate(lines: lines, referenceStarts: starts, intervals: intervals, plan: refinedPlan, timeline: timeline)
            refinedFit.mapping = refitted
            let refinedAbsErr = medianAbsError(lines: lines, referenceStarts: starts, mapping: refitted)
            let improvedStarts = refinedFit.startMatches >= fit.startMatches + 5
            let improvedErr = refinedFit.startMatches >= fit.startMatches && refinedAbsErr + 0.02 < baseAbsErr
            if refinedFit.coverage >= fit.coverage - 0.005,
               refinedFit.longestMiss <= max(fit.longestMiss, allowedMissRun),
               (improvedStarts || improvedErr) {
                plan = refinedPlan
                fit = refinedFit
                remarks.append(.drift(startShift: refitted(span.lowerBound) - span.lowerBound,
                                      endShift: refitted(span.upperBound) - span.upperBound))
                groupSummary = alignGroups(target: lines, reference: referenceCues, mapping: refitted)
            }
        }
        let quality = verdict == .confident ? SubtitleSyncQuality.score(fit: fit, plan: plan, group: groupSummary) : 0
        return SubtitleSyncAlignment(fit: fit, verdict: verdict, plan: plan, remarks: remarks, qualityScore: quality)
    }

    // MARK: Banded Cue/Group DP & Affine Refit

    private static let groupPatterns: [(t: Int, r: Int)] = [
        (1, 1), (1, 2), (2, 1), (1, 3), (3, 1), (2, 2),
    ]

    /// Banded dynamic programming aligning target cues against reference cues allowing `1:1`, `1:2`,
    /// `2:1`, `1:3`, `3:1`, and `2:2` merges/splits so differently split translations score accurately.
    static func alignGroups(
        target: [SubtitleTimingCue],
        reference: [SubtitleTimingCue],
        mapping: SubtitleSyncMapping,
        bandRadius: Int = 28
    ) -> SubtitleSyncGroupSummary? {
        let n = target.count
        let m = reference.count
        guard n >= minLines, m >= minLines else { return nil }

        let skipRefCost = 1.35
        let skipTargetCost = 1.85
        let groupComplexityCost = 0.10
        let maxGroupCost = 8.0

        func mappedSpan(_ i: Int, count: Int) -> (start: Double, end: Double) {
            let s = mapping(target[i].start)
            let e = max(mapping(target[i + count - 1].end), s + 0.05)
            return (s, e)
        }

        func groupCost(tStart: Int, tCount: Int, rStart: Int, rCount: Int) -> Double {
            let ts = mappedSpan(tStart, count: tCount)
            let rs = reference[rStart].start
            let re = max(reference[rStart + rCount - 1].end, rs + 0.05)
            let startErr = abs(ts.start - rs) / 1.25
            let endErr = abs(ts.end - re) / 1.25
            let midErr = abs(((ts.start + ts.end) - (rs + re)) * 0.5) / 1.5
            let durErr = abs((ts.end - ts.start) - (re - rs)) / 2.0
            let complexity = (tCount == 1 && rCount == 1) ? 0 : groupComplexityCost * Double(tCount + rCount - 2)
            return 0.34 * startErr + 0.34 * endErr + 0.18 * midErr + 0.14 * durErr + complexity
        }

        // Greedy-banded DP centered around the nearest reference index for each target cue.
        let refStarts = reference.map(\.start)
        var centers = [Int](repeating: 0, count: n + 1)
        for i in 0..<n {
            centers[i] = min(max(0, lowerBound(refStarts, mapping(target[i].start))), m)
        }
        centers[n] = m

        var bestPrevCost = Array(repeating: [Int: Double](), count: n + 1)
        var back = Array(repeating: [Int: (ti: Int, ri: Int, tc: Int, rc: Int)](), count: n + 1)
        let j0Low = max(0, centers[0] - bandRadius)
        let j0High = min(m, centers[0] + bandRadius)
        for j in j0Low...j0High {
            bestPrevCost[0][j] = Double(max(0, j - j0Low)) * skipRefCost
        }

        for i in 0...n {
            let row = bestPrevCost[i]
            guard !row.isEmpty else { continue }
            let nextCenter = i < n ? centers[i + 1] : m
            for (j, curCost) in row {
                // Skip reference cue.
                if j + 1 <= m && j + 1 <= centers[i] + bandRadius {
                    let nc = curCost + skipRefCost
                    if nc < (bestPrevCost[i][j + 1] ?? .infinity) {
                        bestPrevCost[i][j + 1] = nc
                        back[i][j + 1] = (i, j, 0, 1)
                    }
                }
                // Skip target cue.
                if i + 1 <= n && j >= nextCenter - bandRadius && j <= nextCenter + bandRadius {
                    let nc = curCost + skipTargetCost
                    if nc < (bestPrevCost[i + 1][j] ?? .infinity) {
                        bestPrevCost[i + 1][j] = nc
                        back[i + 1][j] = (i, j, 1, 0)
                    }
                }
                // Match groups.
                for pattern in groupPatterns {
                    let ni = i + pattern.t
                    let nj = j + pattern.r
                    guard ni <= n, nj <= m else { continue }
                    let niCenter = ni < n ? centers[ni] : m
                    guard nj >= niCenter - bandRadius - 3 && nj <= niCenter + bandRadius + 3 else { continue }
                    let gc = groupCost(tStart: i, tCount: pattern.t, rStart: j, rCount: pattern.r)
                    guard gc <= maxGroupCost else { continue }
                    let nc = curCost + gc
                    if nc < (bestPrevCost[ni][nj] ?? .infinity) {
                        bestPrevCost[ni][nj] = nc
                        back[ni][nj] = (i, j, pattern.t, pattern.r)
                    }
                }
            }
        }

        guard let endEntry = bestPrevCost[n].min(by: { $0.value < $1.value }) else { return nil }
        var ci = n
        var cj = endEntry.key
        var matchedTarget = 0
        var matchedRef = 0
        var groupCount = 0
        var simpleGroups = 0
        var costSum = 0.0
        var residuals: [Double] = []
        var pairs: [(targetCenter: Double, refCenter: Double)] = []
        var skipRun = 0
        var longestSkip = 0

        while ci > 0 || cj > 0 {
            guard let step = back[ci][cj] else { break }
            if step.tc > 0 && step.rc > 0 {
                let cost = groupCost(tStart: step.ti, tCount: step.tc, rStart: step.ri, rCount: step.rc)
                costSum += cost
                groupCount += 1
                if step.tc == 1 && step.rc == 1 { simpleGroups += 1 }
                matchedTarget += step.tc
                matchedRef += step.rc
                let tMid = (target[step.ti].start + target[step.ti + step.tc - 1].end) * 0.5
                let rMid = (reference[step.ri].start + reference[step.ri + step.rc - 1].end) * 0.5
                residuals.append(abs(mapping(tMid) - rMid))
                pairs.append((tMid, rMid))
                skipRun = 0
            } else if step.tc > 0 {
                skipRun += step.tc
                longestSkip = max(longestSkip, skipRun)
            }
            ci = step.ti
            cj = step.ri
        }
        guard groupCount > 0 else { return nil }
        residuals.sort()
        return SubtitleSyncGroupSummary(
            matchedTarget: matchedTarget,
            targetCoverage: Double(matchedTarget) / Double(n),
            referenceCoverage: Double(matchedRef) / Double(m),
            averageGroupCost: costSum / Double(groupCount),
            simpleGroupRatio: Double(simpleGroups) / Double(groupCount),
            medianResidual: residuals[residuals.count / 2],
            longestTargetSkipRun: longestSkip,
            matchedPairs: pairs)
    }

    static func refitAffine(
        pairs: [(targetCenter: Double, refCenter: Double)],
        base: SubtitleSyncMapping,
        minPairs: Int = 30
    ) -> SubtitleSyncMapping? {
        guard pairs.count >= minPairs else { return nil }
        var active = pairs
        var slope = base.scale
        var intercept = base.offset
        for _ in 0..<3 {
            let count = Double(active.count)
            let meanX = active.reduce(0) { $0 + $1.targetCenter } / count
            let meanY = active.reduce(0) { $0 + $1.refCenter } / count
            let sxx = active.reduce(0) { $0 + ($1.targetCenter - meanX) * ($1.targetCenter - meanX) }
            guard sxx > 0 else { return nil }
            slope = active.reduce(0) { $0 + ($1.targetCenter - meanX) * ($1.refCenter - meanY) } / sxx
            intercept = meanY - slope * meanX
            let kept = active.filter { abs($0.refCenter - (slope * $0.targetCenter + intercept)) <= 0.35 }
            if kept.count == active.count || kept.count < minPairs { break }
            active = kept
        }
        guard spanScaleRange.contains(slope) else { return nil }
        let dScale = abs(slope - base.scale)
        let dOffset = abs(intercept - base.offset)
        guard dScale >= 0.00015 || dOffset >= 0.15 else { return nil }
        return SubtitleSyncMapping(scale: slope, offset: intercept)
    }

    static func medianAbsError(
        lines: [SubtitleTimingCue],
        referenceStarts starts: [Double],
        mapping: SubtitleSyncMapping
    ) -> Double {
        let absErrors: [Double] = lines.compactMap { line in
            let mapped = mapping(line.start)
            guard let near = nearest(starts, to: mapped) else { return nil }
            let err = abs(near - mapped)
            return err <= startTolerance ? err : nil
        }.sorted()
        guard !absErrors.isEmpty else { return startTolerance }
        return absErrors[absErrors.count / 2]
    }

    // MARK: 13-Probe Gradual Drift & Piecewise Edit Detection

    /// Fast 3-window check followed by a 13-probe scan (`±90 s`) for long tracks (`≥400` cues) to
    /// catch gradual drift or piecewise scene cuts even without song boundaries.
    static func probeLocalShifts(
        lines: [SubtitleTimingCue],
        referenceCues: [SubtitleTimingCue],
        starts: [Double],
        intervals: [ClosedRange<Double>],
        timeline: SubtitleSyncParts.Reference,
        baseMapping: SubtitleSyncMapping,
        baseFit: SubtitleSyncFit
    ) -> (plan: SubtitleSyncPlan, remarks: [SubtitleSyncRemark])? {
        let minStep = 1.5
        let looseResidual = 0.26
        let radius = 90.0
        let fastWindow = min(120, lines.count / 5)

        func localPeak(startIndex: Int, count: Int) -> Double? {
            let safeStart = min(max(0, startIndex), max(0, lines.count - count))
            let slice = Array(lines[safeStart..<min(lines.count, safeStart + count)])
            guard slice.count >= 20 else { return nil }
            let mapped = slice.map { SubtitleTimingCue(start: baseMapping($0.start), end: baseMapping($0.end)) }
            let binWidth = 0.1
            let binCount = Int((2 * radius / binWidth).rounded()) + 1
            var votes = [Int](repeating: 0, count: binCount)
            for cue in mapped {
                var idx = lowerBound(starts, cue.start - radius)
                while idx < starts.count, starts[idx] <= cue.start + radius {
                    let bin = Int(((starts[idx] - cue.start + radius) / binWidth).rounded())
                    if bin >= 0, bin < binCount { votes[bin] += 1 }
                    idx += 1
                }
            }
            guard let peak = votes.enumerated().max(by: { $0.element < $1.element }),
                  Double(peak.element) >= Double(mapped.count) * 0.35 else {
                return nil
            }
            let shift = Double(peak.offset) * binWidth - radius
            let hits = mapped.filter { cue in
                nearest(starts, to: cue.start + shift).map { abs($0 - (cue.start + shift)) <= 0.3 } ?? false
            }.count
            return Double(hits) >= Double(mapped.count) * 0.45 ? shift : nil
        }

        let firstPeak = localPeak(startIndex: 0, count: fastWindow)
        let middlePeak = localPeak(startIndex: (lines.count - fastWindow) / 2, count: fastWindow)
        let lastPeak = localPeak(startIndex: lines.count - fastWindow, count: fastWindow)
        let fastDriftSpread: Double
        if let f = firstPeak, let l = lastPeak {
            fastDriftSpread = abs(l - f)
        } else {
            fastDriftSpread = 0
        }
        if let f = firstPeak, let m = middlePeak, let l = lastPeak,
           abs(f) < minStep, abs(m) < minStep, abs(l) < minStep,
           fastDriftSpread < 0.6,
           baseFit.medianError <= looseResidual {
            return nil
        }

        let probeCount = 13
        let probeWindow = min(80, max(35, lines.count / 14))
        var probes: [(startIndex: Int, endIndex: Int, shift: Double)] = []
        for p in 0..<probeCount {
            let startIdx = p == probeCount - 1
                ? lines.count - probeWindow
                : (lines.count - probeWindow) * p / (probeCount - 1)
            if let shift = localPeak(startIndex: startIdx, count: probeWindow) {
                probes.append((startIdx, startIdx + probeWindow, shift))
            }
        }
        guard probes.count >= 4 else { return nil }
        let hasStep = probes.contains { abs($0.shift) >= minStep }
        let minShift = probes.map(\.shift).min() ?? 0
        let maxShift = probes.map(\.shift).max() ?? 0

        // Gradual drift check.
        let adjacentSmooth = zip(probes, probes.dropFirst()).allSatisfy { abs($1.shift - $0.shift) <= 1.5 }
        if adjacentSmooth,
           probes.allSatisfy({ abs($0.shift) <= 15.0 }),
           (maxShift - minShift) >= 0.5 {
            let pairs = probes.map { probe -> (targetCenter: Double, refCenter: Double) in
                let mid = (lines[probe.startIndex].start + lines[min(lines.count - 1, probe.endIndex - 1)].end) * 0.5
                return (mid, baseMapping(mid) + probe.shift)
            }
            if let refitted = refitAffine(pairs: pairs, base: baseMapping, minPairs: 4) {
                let candidatePlan = SubtitleSyncPlan.single(refitted, lines: lines.count)
                let candidateFit = evaluate(lines: lines, referenceStarts: starts, intervals: intervals, plan: candidatePlan, timeline: timeline)
                let minStartGain = min(8, max(5, lines.count / 40))
                if candidateFit.startMatches >= baseFit.startMatches + minStartGain,
                   candidateFit.coverage >= baseFit.coverage - 0.01 {
                    let spanStart = lines[0].start
                    let spanEnd = lines[lines.count - 1].end
                    return (candidatePlan, [.drift(startShift: refitted(spanStart) - spanStart, endShift: refitted(spanEnd) - spanEnd)])
                }
            }
        }

        // Piecewise cut/edit plateau clustering (2–4 sections).
        guard hasStep else { return nil }
        struct Plateau {
            var firstIndex: Int
            var lastEndIndex: Int
            var shifts: [Double]
            var representative: Double {
                let s = shifts.sorted()
                return s[s.count / 2]
            }
        }
        var plateaus: [Plateau] = []
        for probe in probes {
            if let last = plateaus.last, abs(probe.shift - last.representative) <= 0.65 {
                plateaus[plateaus.count - 1].lastEndIndex = max(last.lastEndIndex, probe.endIndex)
                plateaus[plateaus.count - 1].shifts.append(probe.shift)
            } else {
                plateaus.append(Plateau(firstIndex: probe.startIndex, lastEndIndex: probe.endIndex, shifts: [probe.shift]))
            }
        }
        guard (2...4).contains(plateaus.count),
              let firstRep = plateaus.first?.representative,
              let lastRep = plateaus.last?.representative,
              abs(firstRep - lastRep) >= minStep,
              zip(plateaus, plateaus.dropFirst()).allSatisfy({ abs($1.representative - $0.representative) >= minStep }) else {
            return nil
        }

        // Locate exact cut boundaries by maximizing cumulative start hits across each transition zone.
        var parts: [SubtitleSyncPart] = []
        var boundaryIndices = [0]
        for k in 0..<(plateaus.count - 1) {
            let lo = max(boundaryIndices.last! + 25, min(plateaus[k].firstIndex, lines.count - 25))
            let hi = min(lines.count - 25, max(plateaus[k + 1].lastEndIndex, lo + 1))
            let leftShift = plateaus[k].representative
            let rightShift = plateaus[k + 1].representative
            var score = 0
            var bestScore = Int.min
            var bestIdx = (lo + hi) / 2
            func hitAt(_ idx: Int, shift: Double) -> Int {
                let t = baseMapping(lines[idx].start) + shift
                return nearest(starts, to: t).map { abs($0 - t) <= 0.35 ? 1 : 0 } ?? 0
            }
            for idx in lo..<hi { score += hitAt(idx, shift: rightShift) }
            bestScore = score
            bestIdx = lo
            for idx in lo..<hi {
                score += hitAt(idx, shift: leftShift) - hitAt(idx, shift: rightShift)
                if score > bestScore {
                    bestScore = score
                    bestIdx = idx + 1
                }
            }
            boundaryIndices.append(bestIdx)
        }
        boundaryIndices.append(lines.count)
        for k in 0..<plateaus.count {
            let startIdx = boundaryIndices[k]
            let endIdx = boundaryIndices[k + 1]
            let count = endIdx - startIdx
            guard count >= 25 else { return nil }
            let partMapping = SubtitleSyncMapping(scale: baseMapping.scale, offset: baseMapping.offset + plateaus[k].representative)
            parts.append(SubtitleSyncPart(from: k == 0 ? 0 : lines[startIdx].start, mapping: partMapping, lines: count))
        }
        let candidatePlan = SubtitleSyncPlan(parts: parts)
        let candidateFit = evaluate(lines: lines, referenceStarts: starts, intervals: intervals, plan: candidatePlan, timeline: timeline)
        guard candidateFit.startMatches >= baseFit.startMatches + 10,
              candidateFit.coverage >= baseFit.coverage - 0.02 else {
            return nil
        }
        let mainOffset = candidatePlan.main.offset
        let remarks: [SubtitleSyncRemark] = parts.enumerated().compactMap { index, part in
            guard abs(part.mapping.offset - mainOffset) > 0.3 else { return nil }
            let startTime = lines[boundaryIndices[index]].start
            let endTime = lines[boundaryIndices[index + 1] - 1].end
            return .part(
                range: startTime...max(startTime, endTime),
                lines: part.lines,
                shift: part.mapping.offset,
                mainShift: mainOffset,
                evidence: .split(share: candidateFit.coverage))
        }
        return (candidatePlan, remarks)
    }

    /// The slow drift of a subtitle timed for a slightly different speed (czmask smoothDrift):
    /// a line through the matched starts, used when it is within 0.2 % of the voted ratio and
    /// puts more of the lines' time on the reference.
    static func refinedDrift(
        lines: [SubtitleTimingCue],
        mapping: SubtitleSyncMapping,
        starts: [Double],
        timeline: SubtitleSyncParts.Reference
    ) -> SubtitleSyncMapping? {
        var points: [(x: Double, y: Double)] = lines.compactMap { line in
            let mapped = mapping(line.start)
            guard let near = nearest(starts, to: mapped), abs(near - mapped) <= startTolerance else { return nil }
            return (line.start, near)
        }
        guard points.count >= 30 else { return nil }
        var slope = mapping.scale
        var intercept = mapping.offset
        for _ in 0..<3 {
            let count = Double(points.count)
            let meanX = points.reduce(0) { $0 + $1.x } / count
            let meanY = points.reduce(0) { $0 + $1.y } / count
            let sxx = points.reduce(0) { $0 + ($1.x - meanX) * ($1.x - meanX) }
            guard sxx > 0 else { return nil }
            slope = points.reduce(0) { $0 + ($1.x - meanX) * ($1.y - meanY) } / sxx
            intercept = meanY - slope * meanX
            let kept = points.filter { abs($0.y - (slope * $0.x + intercept)) <= 0.3 }
            if kept.count == points.count || kept.count < 30 { break }
            points = kept
        }
        let drift = abs(slope - mapping.scale)
        guard drift <= maxDrift, drift >= 0.00005 else { return nil }
        let candidate = SubtitleSyncMapping(scale: slope, offset: intercept)
        func covered(_ mapping: SubtitleSyncMapping) -> Double {
            SubtitleSyncParts.overlap(SubtitleSyncParts.spans(lines, mapping, 0), timeline.merged)
        }
        func startHits(_ mapping: SubtitleSyncMapping) -> Int {
            lines.reduce(0) { count, line in
                let mapped = mapping(line.start)
                guard let near = nearest(starts, to: mapped) else { return count }
                return count + (abs(near - mapped) <= startTolerance ? 1 : 0)
            }
        }
        let newCoverage = covered(candidate)
        let oldCoverage = covered(mapping)
        return (newCoverage > oldCoverage * 1.002
                || (newCoverage >= oldCoverage * 0.999 && startHits(candidate) >= startHits(mapping) + 5))
            ? candidate
            : nil
    }

    /// The final fit under a plan, counted over the lines the reference can check.
    static func evaluate(
        lines: [SubtitleTimingCue],
        referenceStarts starts: [Double],
        intervals: [ClosedRange<Double>],
        plan: SubtitleSyncPlan,
        timeline: SubtitleSyncParts.Reference
    ) -> SubtitleSyncFit {
        var covered = 0
        var startMatches = 0
        var checkable = 0
        var run = 0
        var longest = 0
        var errors: [Double] = []
        var pairs: [SubtitleSyncParts.Interval] = []
        var total = 0.0
        for line in lines {
            let mapping = plan.mapping(at: line.start)
            let start = mapping(line.start)
            let end = max(mapping(line.end), start + 0.01)
            let length = min(max(mapping(line.end) - start, 0), SubtitleSyncParts.lineCap)
            pairs.append(SubtitleSyncParts.Interval(start: start, end: start + length))
            total += length
            guard timeline.isCheckable(start) else { continue }
            checkable += 1
            let error = nearest(starts, to: start).map { $0 - start }
            let startHit = error.map { abs($0) <= startTolerance } ?? false
            if startHit, let error {
                startMatches += 1
                errors.append(error)
            }
            if startHit || overlap(intervals, start...end) >= 0.5 * (end - start) {
                covered += 1
                run = 0
            } else {
                run += 1
                longest = max(longest, run)
            }
        }
        errors.sort()
        pairs.sort { $0.start < $1.start }
        let match = SubtitleSyncParts.overlap(pairs, timeline.merged) / max(total, 1)
        // Chance: how densely the reference covers the time the lines span.
        var chance = 0.0
        var startChance = 0.0
        if let first = pairs.first?.start, let last = pairs.last?.start, last > first {
            let inside = timeline.merged.reduce(0.0) { $0 + max(0, min(last, $1.end) - max(first, $1.start)) }
            chance = inside / (last - first)
            startChance = startWindowShare(starts, from: first, to: last)
        }
        return SubtitleSyncFit(
            mapping: plan.main,
            coverage: Double(covered) / Double(max(checkable, 1)),
            startMatches: startMatches,
            longestMiss: longest,
            medianError: errors.isEmpty ? 0 : errors[errors.count / 2],
            lineCount: lines.count,
            checkable: checkable,
            match: match,
            chance: chance,
            startChance: startChance)
    }

    /// The share of `from…to` within `startTolerance` of a reference start: the chance that a
    /// line start put anywhere in it hits one.
    static func startWindowShare(_ starts: [Double], from: Double, to: Double) -> Double {
        guard to > from else { return 0 }
        var covered = 0.0
        var reach = -Double.infinity
        for start in starts.sorted() {
            let low = max(start - startTolerance, from), high = min(start + startTolerance, to)
            guard high > low else { continue }
            covered += max(0, high - max(low, reach))
            reach = max(reach, high)
        }
        return min(covered / (to - from), 1)
    }

    /// Matched starts weigh most (they pin the timing down); overlap counts lines a translation
    /// split or merged differently.
    static func score(_ fit: SubtitleSyncFit) -> Double {
        0.7 * Double(fit.startMatches) / Double(max(fit.lineCount, 1)) + 0.3 * fit.coverage
    }

    static func better(_ lhs: SubtitleSyncFit, than rhs: SubtitleSyncFit) -> Bool {
        let left = score(lhs)
        let right = score(rhs)
        if abs(left - right) > 0.0001 { return left > right }
        return abs(lhs.medianError) < abs(rhs.medianError)
    }

    /// The offsets most line starts vote for at `scale`, strongest first.
    static func votedOffsets(
        lines: [SubtitleTimingCue],
        referenceStarts starts: [Double],
        scale: Double,
        maxOffset: Double = maxOffset,
        binWidth: Double = binWidth
    ) -> [Double] {
        let binCount = Int((2 * maxOffset / binWidth).rounded()) + 1
        var votes = [Int](repeating: 0, count: binCount)
        for line in lines {
            let scaled = line.start * scale
            var index = lowerBound(starts, scaled - maxOffset)
            while index < starts.count, starts[index] <= scaled + maxOffset {
                let bin = Int(((starts[index] - scaled + maxOffset) / binWidth).rounded())
                if bin >= 0, bin < binCount { votes[bin] += 1 }
                index += 1
            }
        }
        let smoothing = max(1, Int((0.3 / binWidth).rounded()))
        var smoothed = [Int](repeating: 0, count: binCount)
        var running = 0
        for index in 0..<(binCount + smoothing) {
            if index < binCount { running += votes[index] }
            if index - 2 * smoothing - 1 >= 0 { running -= votes[index - 2 * smoothing - 1] }
            let center = index - smoothing
            if center >= 0, center < binCount { smoothed[center] = running }
        }
        var offsets: [Double] = []
        let suppression = Int((peakSeparation / binWidth).rounded())
        for _ in 0..<peaksPerScale {
            guard let peak = smoothed.enumerated().max(by: { $0.element < $1.element }), peak.element > 0 else { break }
            let bin = peak.offset
            offsets.append(Double(bin) * binWidth - maxOffset)
            for index in max(0, bin - suppression)...min(binCount - 1, bin + suppression) { smoothed[index] = 0 }
        }
        return offsets
    }

    static func evaluate(
        lines: [SubtitleTimingCue],
        referenceStarts starts: [Double],
        intervals: [ClosedRange<Double>],
        mapping: SubtitleSyncMapping
    ) -> SubtitleSyncFit {
        var covered = 0
        var startMatches = 0
        var run = 0
        var longest = 0
        var errors: [Double] = []
        for line in lines {
            let start = mapping(line.start)
            let end = max(mapping(line.end), start + 0.01)
            let error = nearest(starts, to: start).map { $0 - start }
            let startHit = error.map { abs($0) <= startTolerance } ?? false
            if startHit, let error {
                startMatches += 1
                errors.append(error)
            }
            let hit = startHit || overlap(intervals, start...end) >= 0.5 * (end - start)
            if hit {
                covered += 1
                run = 0
            } else {
                run += 1
                longest = max(longest, run)
            }
        }
        errors.sort()
        let median = errors.isEmpty ? 0 : errors[errors.count / 2]
        return SubtitleSyncFit(
            mapping: mapping,
            coverage: Double(covered) / Double(lines.count),
            startMatches: startMatches,
            longestMiss: longest,
            medianError: median,
            lineCount: lines.count)
    }

    static func mergedIntervals(_ cues: [SubtitleTimingCue]) -> [ClosedRange<Double>] {
        var merged: [ClosedRange<Double>] = []
        for cue in cues.sorted(by: { $0.start < $1.start }) where cue.end > cue.start {
            if let last = merged.last, cue.start <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, cue.end)
            } else {
                merged.append(cue.start...cue.end)
            }
        }
        return merged
    }

    static func overlap(_ intervals: [ClosedRange<Double>], _ range: ClosedRange<Double>) -> Double {
        var index = max(0, lowerBoundUpper(intervals, range.lowerBound))
        var total = 0.0
        while index < intervals.count, intervals[index].lowerBound < range.upperBound {
            let low = max(intervals[index].lowerBound, range.lowerBound)
            let high = min(intervals[index].upperBound, range.upperBound)
            if high > low { total += high - low }
            index += 1
        }
        return total
    }

    static func nearest(_ sorted: [Double], to value: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let index = lowerBound(sorted, value)
        if index == 0 { return sorted[0] }
        if index == sorted.count { return sorted[sorted.count - 1] }
        return value - sorted[index - 1] <= sorted[index] - value ? sorted[index - 1] : sorted[index]
    }

    /// First index whose value is not below `value`.
    static func lowerBound(_ sorted: [Double], _ value: Double) -> Int {
        var low = 0
        var high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] < value { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// First interval that ends at or after `value`.
    private static func lowerBoundUpper(_ intervals: [ClosedRange<Double>], _ value: Double) -> Int {
        var low = 0
        var high = intervals.count
        while low < high {
            let mid = (low + high) / 2
            if intervals[mid].upperBound < value { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

/// The video's own subtitle timeline to line an add-on subtitle up with: which embedded tracks
/// to try, and their lines.
enum SubtitleSyncReference {
    static let minEvents = 8
    static let minSpan: Double = 30
    /// A text frame without a length in the index lasts until the next one, at most this long.
    static let estimatedTextDuration: Double = 4
    static let maxDuration: Double = 20
    /// PGS shows a picture and clears it: a pair this far apart is one line.
    static let pgsLineRange: ClosedRange<Double> = 0.3...15
    /// A text track with this many times the events of the leanest one is signs or karaoke.
    static let crowdedTrackFactor: Double = 3
    static let maxCandidates = 3

    static let unwantedName = try! NSRegularExpression(
        pattern: #"sign|song|forced|commentary|karaoke|lyric|\bop\b|\bed\b"#, options: [.caseInsensitive])
    static let hearingImpairedName = try! NSRegularExpression(
        pattern: #"sdh|\bcc\b|hearing|impaired"#, options: [.caseInsensitive])
    static let fullDialogueName = try! NSRegularExpression(pattern: #"full|dialog"#, options: [.caseInsensitive])
    /// A PGS track needs this many lines after pairing (anime-titulky: 20).
    static let minLines = 20

    static let pgsSilenceBoundary: Double = 10
    static let assBurstWindow: Double = 1.0
    static let assBurstMinStarts = 5
    static let assMinDuration: Double = 0.3
    static let assMaxDuration: Double = 12.0

    /// The lines of an embedded track.
    static func cues(of track: MatroskaSubtitleTrack) -> [SubtitleTimingCue] {
        var events = track.events.sorted { $0.start < $1.start }
        events = events.enumerated().filter { index, event in
            index == 0 || event.start - events[index - 1].start > 0.001
        }.map { $0.element }
        guard !events.isEmpty else { return [] }
        if track.isPGS {
            return pgsLines(events.map { $0.start })
        }
        let raw = events.enumerated().map { index, event -> (cue: SubtitleTimingCue, explicitDuration: Bool) in
            let next = index + 1 < events.count ? events[index + 1].start - event.start : estimatedTextDuration
            let explicit = event.duration.flatMap { $0 > 0 ? $0 : nil }
            let length = explicit ?? min(next, estimatedTextDuration)
            return (SubtitleTimingCue(start: event.start, end: event.start + min(max(length, 0.2), maxDuration)),
                    explicit != nil)
        }
        if track.isASS {
            return indexedASSDialogueCues(raw)
        }
        return raw.map(\.cue)
    }

    /// Timing-only filter for embedded ASS/SSA tracks read from Matroska Cues (no text/styles):
    /// drops explicit durations outside 0.3–12 s and karaoke/effect bursts (≥5 starts within 1 s).
    /// Falls back to all cues when fewer than `minLines` remain.
    static func indexedASSDialogueCues(_ items: [(cue: SubtitleTimingCue, explicitDuration: Bool)]) -> [SubtitleTimingCue] {
        guard items.count >= minLines else { return items.map(\.cue) }
        var kept: [SubtitleTimingCue] = []
        kept.reserveCapacity(items.count)
        var left = 0
        var right = 0
        for index in items.indices {
            let center = items[index].cue.start
            while left < index && center - items[left].cue.start > assBurstWindow { left += 1 }
            while right + 1 < items.count && items[right + 1].cue.start - center <= assBurstWindow { right += 1 }
            let duration = items[index].cue.end - center
            if items[index].explicitDuration, !(assMinDuration...assMaxDuration).contains(duration) {
                continue
            }
            if right - left + 1 < assBurstMinStarts {
                kept.append(items[index].cue)
            }
        }
        return kept.count >= minLines ? kept : items.map(\.cue)
    }

    /// PGS events show a picture or clear it, but not strictly in turns: a new line can replace
    /// the last one without a clear, and a lone event often sits at 0:00. Splitting on silent gaps
    /// > 10 s keeps any anomalous event contained to one scene, and each chunk gets "show" or
    /// "clear" by a dynamic programme instead of naive pairwise pairing.
    static func pgsLines(_ times: [Double]) -> [SubtitleTimingCue] {
        let events = times.sorted()
        guard events.count >= 2 else { return [] }
        var result: [SubtitleTimingCue] = []
        var startIndex = 0
        for index in 1...events.count {
            if index == events.count || events[index] - events[index - 1] > pgsSilenceBoundary {
                if index - startIndex >= 2 {
                    result += pgsLinesChunk(Array(events[startIndex..<index]))
                }
                startIndex = index
            }
        }
        return result
    }

    private static func pgsLinesChunk(_ events: [Double]) -> [SubtitleTimingCue] {
        let count = events.count
        guard count >= 2 else { return [] }
        let gaps = (0..<(count - 1)).map { events[$0 + 1] - events[$0] }
        func shown(_ length: Double) -> Double {
            if length >= 0.7, length <= 7 { return 1 }
            if length >= 0.3, length <= 10 { return 0.5 }
            if length >= 0.3, length <= 15 { return 0 }
            return -4
        }
        func cleared(_ length: Double) -> Double { length < 0.6 || length > 7 ? 1 : 0.6 }
        // [from][to]: 0 = show, 1 = clear
        let transition: [[Double]] = [[-0.4, 0], [0, -2.5]]
        var score: [[Double]] = [[0, -0.5]]
        var from: [[Int]] = [[0, 0]]
        for index in 1..<count {
            var row = [-Double.infinity, -Double.infinity]
            var origin = [0, 0]
            for state in 0..<2 {
                for previous in 0..<2 {
                    let interval = previous == 0 ? shown(gaps[index - 1]) : cleared(gaps[index - 1])
                    let value = score[index - 1][previous] + interval + transition[previous][state]
                    if value > row[state] {
                        row[state] = value
                        origin[state] = previous
                    }
                }
            }
            score.append(row)
            from.append(origin)
        }
        var states = [Int](repeating: 0, count: count)
        states[count - 1] = 1
        for index in stride(from: count - 1, to: 0, by: -1) {
            states[index - 1] = from[index][states[index]]
        }
        return (0..<(count - 1)).compactMap { index in
            guard states[index] == 0, pgsLineRange.contains(gaps[index]) else { return nil }
            return SubtitleTimingCue(start: events[index], end: events[index + 1])
        }
    }

    struct Candidate: Sendable {
        let track: MatroskaSubtitleTrack
        let cues: [SubtitleTimingCue]
    }

    /// The embedded tracks to try, best first (anime-titulky pickDialogueTrack): English ASS
    /// (translations are made from English, so the lines are split alike), ASS in another
    /// language, English SRT (SRT copies were seen running 1.4 s late), then the rest; without
    /// SDH; closest to the subtitle's line count. PGS only without text, English and "Full" or
    /// "Dialogue" first.
    static func candidates(in index: MatroskaSubtitleIndex, targetLineCount: Int) -> [Candidate] {
        review(in: index, targetLineCount: targetLineCount).candidates
    }

    /// The tracks to try, and why each of the others was left out (for the diagnostics).
    struct Review: Sendable {
        var candidates: [Candidate]
        var skipped: [UInt64: String]
    }

    static func review(in index: MatroskaSubtitleIndex, targetLineCount: Int) -> Review {
        var skipped: [UInt64: String] = [:]
        func usableTrack(_ track: MatroskaSubtitleTrack) -> Candidate? {
            if track.isCommentary { skipped[track.number] = "commentary"; return nil }
            guard track.isText || track.isPGS else {
                skipped[track.number] = "picture subtitles (\(track.codecID))"
                return nil
            }
            if matches(unwantedName, track.name) { skipped[track.number] = "name (signs, songs…)"; return nil }
            let lines = cues(of: track)
            guard lines.count >= (track.isPGS ? minLines : minEvents) else {
                skipped[track.number] = "only \(lines.count) lines in the index"
                return nil
            }
            guard let first = lines.first, let last = lines.last, last.end - first.start >= minSpan else {
                skipped[track.number] = "spans under \(Int(minSpan)) s"
                return nil
            }
            return Candidate(track: track, cues: lines)
        }
        var usable = index.tracks.filter { !$0.isForced }.compactMap(usableTrack)
        let forced = index.tracks.filter(\.isForced)
        if usable.isEmpty {
            // Some releases mark their only full track forced: with nothing else to go by, it is
            // tried like any other (signs and songs still left out by name).
            usable = forced.compactMap(usableTrack)
        } else {
            for track in forced { skipped[track.number] = "forced" }
        }
        var pool = usable.filter { $0.track.isText }
        if pool.count >= 2 {
            // Karaoke and typesetting tracks: far more events than the middle one.
            let counts = pool.map { $0.cues.count }.sorted()
            let median = counts[counts.count / 2]
            let clean = pool.filter { Double($0.cues.count) <= crowdedTrackFactor * Double(median) }
            if !clean.isEmpty {
                for crowded in pool where !clean.contains(where: { $0.track.number == crowded.track.number }) {
                    skipped[crowded.track.number] = "far more lines than the others (signs or karaoke)"
                }
                pool = clean
            }
        }
        let pgsPool = usable.filter { $0.track.isPGS }
        let sparseTextOnly = !pool.isEmpty && targetLineCount > 0 && {
            let maxTextLines = pool.map(\.cues.count).max() ?? 0
            let fullTextThreshold = max(minLines, Int(0.35 * Double(targetLineCount)))
            return maxTextLines < fullTextThreshold && pgsPool.contains { $0.cues.count >= fullTextThreshold }
        }()
        if pool.isEmpty {
            pool = pgsPool
        } else if sparseTextOnly {
            pool += pgsPool
        } else {
            for picture in pgsPool {
                skipped[picture.track.number] = "PGS, text tracks first"
            }
        }

        var seen = Set<String>()
        pool = pool.filter { candidate in
            let key = "\(candidate.cues.count):\(Int((candidate.cues[0].start * 20).rounded())):\(Int((candidate.cues[candidate.cues.count - 1].start * 20).rounded()))"
            let isNew = seen.insert(key).inserted
            if !isNew { skipped[candidate.track.number] = "same timing as another track" }
            return isNew
        }

        // Outlier rejection: if 3 or more candidate tracks exist, drop any track that no other
        // candidate confirms at near-zero delay while at least two others confirm each other.
        if pool.count >= 3 {
            var agrees = Array(repeating: Array(repeating: false, count: pool.count), count: pool.count)
            for i in 0..<pool.count {
                for j in (i + 1)..<pool.count {
                    let agreed = agreeAtNearZeroDelay(pool[i].cues, pool[j].cues)
                    agrees[i][j] = agreed
                    agrees[j][i] = agreed
                }
            }
            var outliers = Set<Int>()
            for i in 0..<pool.count {
                if !agrees[i].contains(true) {
                    let othersConfirm = pool.indices.contains { first in
                        first != i && pool.indices.contains { second in
                            second != i && second != first && agrees[first][second]
                        }
                    }
                    if othersConfirm {
                        outliers.insert(i)
                    }
                }
            }
            if !outliers.isEmpty {
                for i in outliers {
                    skipped[pool[i].track.number] = "timing differs from other embedded tracks (outlier or commentary)"
                }
                pool = pool.enumerated().filter { !outliers.contains($0.offset) }.map(\.element)
            }
        }

        let target = Double(max(targetLineCount, 1))
        func isEnglish(_ track: MatroskaSubtitleTrack) -> Bool {
            (track.language ?? "").lowercased().hasPrefix("en")
        }
        func tier(_ track: MatroskaSubtitleTrack) -> Int {
            if track.isPGS {
                let named = matches(fullDialogueName, track.name)
                return 4 + (isEnglish(track) ? 0 : 2) + (named ? 0 : 1)
            }
            switch (isEnglish(track), track.isASS) {
            case (true, true): return 0
            case (false, true): return 1
            case (true, false): return 2
            case (false, false): return 3
            }
        }
        func hearingImpaired(_ track: MatroskaSubtitleTrack) -> Bool {
            track.isHearingImpaired || matches(hearingImpairedName, track.name)
        }
        func closeness(_ candidate: Candidate) -> Double {
            abs(log(Double(candidate.cues.count) / target))
        }
        let ordered = pool.sorted { a, b in
            if tier(a.track) != tier(b.track) { return tier(a.track) < tier(b.track) }
            if hearingImpaired(a.track) != hearingImpaired(b.track) { return !hearingImpaired(a.track) }
            return closeness(a) < closeness(b)
        }
        for left in ordered.dropFirst(maxCandidates) {
            skipped[left.track.number] = "not tried (\(maxCandidates) better ones first)"
        }
        return Review(candidates: Array(ordered.prefix(maxCandidates)), skipped: skipped)
    }

    /// Whether two cue sequences agree on a constant delay within 1.0 second.
    static func agreeAtNearZeroDelay(_ first: [SubtitleTimingCue], _ second: [SubtitleTimingCue]) -> Bool {
        guard !first.isEmpty, !second.isEmpty else { return false }
        let (shorter, longer) = first.count <= second.count ? (first, second) : (second, first)
        let startsLonger = longer.map(\.start).sorted()
        var deltas: [Double] = []
        for cue in shorter {
            if let near = SubtitleSyncAligner.nearest(startsLonger, to: cue.start) {
                let diff = near - cue.start
                if abs(diff) <= 1.2 {
                    deltas.append(diff)
                }
            }
        }
        guard Double(deltas.count) >= 0.30 * Double(shorter.count) else { return false }
        deltas.sort()
        let median = deltas[deltas.count / 2]
        guard abs(median) <= 1.0 else { return false }
        let clustered = deltas.filter { abs($0 - median) <= 0.5 }.count
        return Double(clustered) >= 0.30 * Double(shorter.count)
    }

    private static func matches(_ expression: NSRegularExpression, _ value: String?) -> Bool {
        guard let value, !value.isEmpty else { return false }
        return expression.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }
}
