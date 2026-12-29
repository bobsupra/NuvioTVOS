import CryptoKit
import Foundation

/// Settings → Playback → Subtitle Auto Sync.
enum SubtitleAutoSyncSettings {
    static let toleranceChoicesMs = [0, 100, 200, 300, 500]
    /// Corrections this small are left alone whatever the tolerance: no one sees 50 ms.
    static let minimumCorrection: Double = 0.05

    static func isEnabled(in settings: UserDefaults) -> Bool {
        settings.object(forKey: SettingsKey.subtitleAutoSync) as? Bool ?? false
    }

    static func isAudioFallbackEnabled(in settings: UserDefaults) -> Bool {
        settings.object(forKey: SettingsKey.subtitleAutoSyncAudioFallback) as? Bool ?? false
    }

    static func toleranceMs(in settings: UserDefaults) -> Int {
        let value = settings.integer(forKey: SettingsKey.subtitleAutoSyncToleranceMs)
        return toleranceChoicesMs.contains(value) ? value : 0
    }

    /// Auto Sync Search: Thorough. Off (Quick) is the default.
    static func isThorough(in settings: UserDefaults) -> Bool {
        settings.object(forKey: SettingsKey.subtitleAutoSyncThorough) as? Bool ?? false
    }
}

/// Why a subtitle keeps its own timing.
enum SubtitleAutoSyncIssue: String, Codable, Sendable {
    case inSync
    case unsupportedSource
    case unsupportedFormat
    case downloadFailed
    case notMatroska
    case noIndex
    case noEmbeddedSubtitles
    case tooFewLines
    case noMatch
    case ambiguous
    case indexFailed

    var message: String {
        switch self {
        case .inSync:
            return L10n.string("subtitle_autosync_in_sync", fallback: "The subtitles already match the video")
        case .unsupportedSource:
            return L10n.string("subtitle_autosync_unsupported_source", fallback: "This source can't be checked (torrent, local file or live)")
        case .unsupportedFormat:
            return L10n.string("subtitle_autosync_unsupported_format", fallback: "This subtitle format can't be synced")
        case .downloadFailed:
            return L10n.string("subtitle_autosync_download_failed", fallback: "The subtitles couldn't be downloaded")
        case .notMatroska:
            return L10n.string("subtitle_autosync_not_mkv", fallback: "Only MKV and MP4 videos can be checked")
        case .noIndex:
            return L10n.string("subtitle_autosync_no_index", fallback: "The video has no subtitle index to compare with")
        case .noEmbeddedSubtitles:
            return L10n.string("subtitle_autosync_no_embedded", fallback: "The video has no embedded subtitles to compare with")
        case .tooFewLines:
            return L10n.string("subtitle_autosync_too_few_lines", fallback: "Too few lines to compare")
        case .noMatch:
            return L10n.string("subtitle_autosync_no_match", fallback: "These subtitles don't match this video")
        case .ambiguous:
            return L10n.string("subtitle_autosync_ambiguous", fallback: "The match isn't certain, the original timing stays")
        case .indexFailed:
            return L10n.string("subtitle_autosync_index_failed", fallback: "The video's subtitle index couldn't be read")
        }
    }

    /// Worth a cached answer: the same file and subtitle give the same result next time.
    var isLasting: Bool {
        switch self {
        case .inSync, .unsupportedFormat, .notMatroska, .noIndex, .noEmbeddedSubtitles, .tooFewLines, .noMatch, .ambiguous:
            return true
        case .unsupportedSource, .downloadFailed, .indexFailed:
            return false
        }
    }
}

struct SubtitleAutoSyncResult: Codable, Equatable, Sendable {
    /// The main mapping (the part with most lines).
    var mapping: SubtitleSyncMapping
    var coverage: Double
    /// The embedded track it was lined up with ("ASS eng").
    var reference: String
    var elapsedMs: Int
    var fromCache: Bool = false
    /// Parts with shifts of their own; nil when the whole subtitle moves alike.
    var parts: [SubtitleSyncPart]? = nil
    /// What was done and noticed, in the words of the run (for the diagnostics, also from cache).
    var partNotes: [String]? = nil
    var notes: [String]? = nil
    var warnings: [String]? = nil
    /// Composite alignment quality (0…1) and median start error (ms) for progressive ranking.
    var qualityScore: Double? = nil
    var medianErrorMs: Int? = nil

    var plan: SubtitleSyncPlan {
        guard let parts, parts.count > 1 else { return .single(mapping) }
        return SubtitleSyncPlan(parts: parts)
    }

    /// "−2.4 s", "+0.8 s ×1.043" (the scale only for a frame rate change), "· 2 parts".
    var shortLabel: String {
        var label = String(format: "%@%.1f s", mapping.offset < 0 ? "−" : "+", abs(mapping.offset))
        if abs(mapping.scale - 1) > 0.0001 { label += String(format: " ×%.3f", mapping.scale) }
        if let parts, parts.count > 1 {
            label += " · " + L10n.format("subtitle_autosync_parts_short", fallback: "%d parts", parts.count)
        }
        return label
    }
}

enum SubtitleAutoSyncOutcome: Equatable, Sendable {
    case synced(fileURL: URL, result: SubtitleAutoSyncResult)
    case kept(SubtitleAutoSyncIssue)
}

/// What one run looked at, for the Auto Sync tab of the bottom panel.
struct SubtitleAutoSyncReport: Equatable, Sendable {
    /// Where the index was read ("Usenet (preview connection)", a CDN host).
    var source = ""
    /// The subtitle's format and lines ("ASS · 412 lines, 380 dialogue").
    var subtitle = ""
    /// The video's subtitle index ("4 tracks · 92 kB · 5 requests · 2.3 s"), or why it is missing.
    var index = ""
    /// The embedded tracks in the index ("ASS eng 412", "PGS eng 820").
    var tracks: [String] = []
    /// One line per embedded track tried as the reference.
    var attempts: [String] = []
    /// The answer and how long the run took.
    var result = ""
    var fromCache = false
    /// The parts with shifts of their own ("0:00–0:42 (8 lines): −0.9 s instead of −9.3 s…").
    var parts: [String] = []
    /// What else was done (songs left out, fine-tuning, the match score).
    var notes: [String] = []
    /// Lines whose shift couldn't be checked well.
    var warnings: [String] = []
}

struct SubtitleAutoSyncRun: Equatable, Sendable {
    var outcome: SubtitleAutoSyncOutcome
    var report: SubtitleAutoSyncReport
}

/// Where the playing file's bytes can be read for its subtitle index.
struct SubtitleAutoSyncSource: Hashable, Sendable {
    let url: URL
    let headers: [String: String]
    /// The file's identity across sessions (debrid links change, the file does not).
    let fileKey: String
    /// For the diagnostics.
    let description: String
}

/// Lines add-on subtitles up with the subtitles embedded in the playing file: reads the file's
/// subtitle index while the stream opens, and when a subtitle is chosen, retimes a copy of it
/// that the player loads in its place. Results are kept per file and subtitle.
actor SubtitleAutoSync {
    static let shared = SubtitleAutoSync()

    struct LoadedIndex: Sendable {
        let index: MatroskaSubtitleIndex
        let milliseconds: Int
    }

    private var indexTasks: [String: Task<Result<LoadedIndex, Error>, Never>] = [:]
    private var indexOrder: [String] = []
    private var didPrune = false

    static let cacheLifetime: TimeInterval = 30 * 24 * 3600
    static let maxCachedFiles = 300
    static let indexTimeoutSeconds: TimeInterval = 7
    static let maxSubtitleBytes = 4 * 1024 * 1024
    static let maxAlternativeCandidates = 12
    static let maxParallelAlternativeDownloads = 6
    static let maxParallelAlternativeMatches = 2
    static let download429RetryDelayNs: UInt64 = 900_000_000

    /// The source Auto Sync reads for `playbackURL`, nil for the ones it can't (torrent and other
    /// local sources, live, HLS, disc images). Usenet goes through the server's preview path,
    /// which has an NNTP connection of its own, so playback keeps its connections.
    static func source(
        playbackURL: URL,
        headers: [String: String],
        fileKey: String,
        isLive: Bool
    ) async -> SubtitleAutoSyncSource? {
        let descriptor = PlaybackThumbnailSourceFallback.isCacheProxyURL(playbackURL)
            ? await PlaybackStreamCacheManager.shared.thumbnailSource(for: playbackURL)
            : nil
        let pluginLink = await PluginRoutes.link(behind: playbackURL)
        guard let origin = SeekPreviewNetworkPolicy.previewOrigin(
            playbackURL: playbackURL,
            headerSourceURL: nil,
            descriptorRemoteURL: descriptor?.remoteURL,
            pluginLink: pluginLink,
            isLive: isLive,
            isKnownHLS: PlaybackThumbnailSourceFallback.isKnownHLSURL(playbackURL)
        ) else { return nil }
        let description: String
        if UsenetStreamServer.isStreamURL(playbackURL) {
            description = "Usenet (preview connection)"
        } else if let pluginLink {
            description = (pluginLink.host ?? "") + " (via plugin)"
        } else {
            description = (origin.host ?? origin.absoluteString) + (descriptor == nil ? "" : " (via cache)")
        }
        return SubtitleAutoSyncSource(
            url: origin, headers: descriptor?.originalHeaders ?? headers, fileKey: fileKey, description: description)
    }

    /// Starts reading the index of `source` now, so it is ready when a subtitle is chosen.
    func prefetchIndex(for source: SubtitleAutoSyncSource) {
        _ = indexTask(for: source, force: false)
    }

    private func indexTask(for source: SubtitleAutoSyncSource, force: Bool) -> Task<Result<LoadedIndex, Error>, Never> {
        if !force, let task = indexTasks[source.fileKey] { return task }
        indexTasks[source.fileKey]?.cancel()
        let task = Task<Result<LoadedIndex, Error>, Never>.detached(priority: .utility) {
            let started = Date()
            do {
                let deadline = started.addingTimeInterval(Self.indexTimeoutSeconds)
                let index = try await SubtitleContainerIndex.load(
                    from: HTTPRangeByteSource(url: source.url, headers: source.headers, deadline: deadline))
                return .success(LoadedIndex(index: index, milliseconds: Int(Date().timeIntervalSince(started) * 1000)))
            } catch {
                return .failure(error)
            }
        }
        indexTasks[source.fileKey] = task
        indexOrder.removeAll { $0 == source.fileKey }
        indexOrder.append(source.fileKey)
        while indexOrder.count > 2 {
            let old = indexOrder.removeFirst()
            indexTasks[old]?.cancel()
            indexTasks[old] = nil
        }
        return task
    }

    /// Lines `subtitle` up with the file behind `source`. `useCache` false skips the remembered
    /// answer; `force` (the AutoSubSync tab's button) reads the index again when the last read failed.
    func sync(
        subtitle: NuvioSubtitle,
        source: SubtitleAutoSyncSource,
        toleranceMs: Int,
        useCache: Bool = true,
        force: Bool = false
    ) async -> SubtitleAutoSyncRun {
        let started = Date()
        pruneCacheOnce()
        var report = SubtitleAutoSyncReport(source: source.description)
        // A Thorough search has its own cache entry, so switching to it is
        // not answered with a Quick result.
        let key = Self.cacheKey(fileKey: source.fileKey, subtitleURL: subtitle.url)
            + (SubtitleAutoSyncSettings.isThorough(in: ProfileSettings.current) ? "t" : "")
        let tolerance = max(Double(toleranceMs) / 1000, SubtitleAutoSyncSettings.minimumCorrection)
        if useCache, let cached = Self.cachedOutcome(key: key, tolerance: tolerance) {
            report.fromCache = true
            report.result = Self.describe(cached, elapsed: started)
            if case .synced(_, let result) = cached {
                report.parts = result.partNotes ?? []
                report.notes = result.notes ?? []
                report.warnings = result.warnings ?? []
            }
            await Self.reportLine(Self.hudLine(cached, started: started, cached: true))
            return SubtitleAutoSyncRun(outcome: cached, report: report)
        }
        await Self.reportLine("checking…")

        func finish(_ issue: SubtitleAutoSyncIssue, result: SubtitleAutoSyncResult? = nil) async -> SubtitleAutoSyncRun {
            if issue.isLasting {
                Self.store(key: key, entry: CacheEntry(issue: issue, result: result, file: nil, span: nil))
            }
            let outcome = SubtitleAutoSyncOutcome.kept(issue)
            report.result = Self.describe(outcome, elapsed: started)
            await Self.reportLine(Self.hudLine(outcome, started: started, cached: false))
            return SubtitleAutoSyncRun(outcome: outcome, report: report)
        }

        let data: Data
        do {
            data = try await Self.download(subtitle.url)
        } catch {
            report.subtitle = "download failed: \(error.localizedDescription)"
            return await finish(.downloadFailed)
        }
        guard let text = SubtitleTiming.decodeText(data, language: subtitle.language),
              let format = SubtitleTiming.format(of: text) else {
            report.subtitle = "\(data.count / 1024) kB, format not recognized"
            return await finish(.unsupportedFormat)
        }
        let cues = SubtitleTiming.cues(in: text, format: format)
        let dialogue = cues.filter(\.isDialogue)
        report.subtitle = "\(format.rawValue.uppercased()) · \(cues.count) lines, \(dialogue.count) dialogue"
        guard dialogue.count >= 8, let first = dialogue.first else {
            return await finish(.tooFewLines)
        }

        let loaded: LoadedIndex
        var task = indexTask(for: source, force: false)
        if force, case .failure = await task.value {
            task = indexTask(for: source, force: true)
        }
        switch await task.value {
        case .success(let value):
            loaded = value
        case .failure(let error):
            report.index = "not read: \(error)"
            return await finish(Self.issue(for: error))
        }
        let index = loaded.index
        report.index = "\(index.tracks.count) subtitle tracks · \(max(1, Int(index.bytes / 1024))) kB · "
            + "\(index.requests) requests · " + String(format: "%.1f s", Double(loaded.milliseconds) / 1000)
        let review = SubtitleSyncReference.review(in: index, targetLineCount: dialogue.count)
        let candidates = review.candidates
        // Each track with its line count, and why it was left out (or that it was tried).
        report.tracks = index.tracks.map { track in
            let line = "\(track.summary) \(track.events.count)"
            if let reason = review.skipped[track.number] { return line + " · skipped: " + reason }
            return line + (track.isForced ? " · tried (marked forced, no other track)" : " · tried")
        }
        guard !candidates.isEmpty else { return await finish(.noEmbeddedSubtitles) }

        var match: (reference: MatroskaSubtitleTrack, alignment: SubtitleSyncAlignment, fit: SubtitleSyncFit)?
        var verdict = SubtitleSyncVerdict.tooFewLines
        // Quick stops at the first confident reference. Thorough compares
        // every reference and keeps the confident one that covers most lines.
        let thorough = SubtitleAutoSyncSettings.isThorough(in: ProfileSettings.current)
        for candidate in candidates {
            let alignment = SubtitleSyncAligner.align(target: cues, reference: candidate.cues)
            report.attempts.append(Self.describe(alignment, reference: candidate))
            if alignment.verdict == .confident, let fit = alignment.fit {
                if let best = match, best.fit.coverage >= fit.coverage { continue }
                match = (candidate.track, alignment, fit)
                if thorough { continue }
                break
            }
            verdict = Self.stronger(verdict, alignment.verdict)
        }
        guard let chosen = match else {
            return await finish(verdict == .ambiguous ? .ambiguous : (verdict == .noMatch ? .noMatch : .tooFewLines))
        }

        let plan = chosen.alignment.plan ?? .single(chosen.fit.mapping)
        let remarks = chosen.alignment.remarks
        report.parts = remarks.filter(\.isPart).map(\.text)
        report.notes = remarks.filter { !$0.isPart && !$0.isWarning }.map(\.text)
        report.warnings = remarks.filter(\.isWarning).map(\.text)
        let span = first.start...max(dialogue.last?.end ?? first.end, first.start + 1)
        var result = SubtitleAutoSyncResult(
            mapping: plan.main, coverage: chosen.fit.coverage,
            reference: chosen.reference.summary, elapsedMs: Int(Date().timeIntervalSince(started) * 1000))
        result.parts = plan.isSplit ? plan.parts : nil
        result.partNotes = report.parts.isEmpty ? nil : report.parts
        result.notes = report.notes.isEmpty ? nil : report.notes
        result.warnings = report.warnings.isEmpty ? nil : report.warnings
        result.qualityScore = chosen.alignment.qualityScore
        result.medianErrorMs = Int((chosen.fit.medianError * 1000).rounded())
        if plan.largestShift(over: span) <= tolerance {
            Self.store(key: key, entry: CacheEntry(issue: .inSync, result: result, file: nil, span: [span.lowerBound, span.upperBound]))
            let outcome = SubtitleAutoSyncOutcome.kept(.inSync)
            report.result = Self.describe(outcome, elapsed: started) + " (\(result.shortLabel))"
            await Self.reportLine(Self.hudLine(outcome, started: started, cached: false) + " (\(result.shortLabel))")
            return SubtitleAutoSyncRun(outcome: outcome, report: report)
        }
        guard let retimed = SubtitleRetimer.retime(text, format: format, plan: plan),
              let fileURL = Self.writeCopy(retimed, key: key, plan: plan, format: format) else {
            return await finish(.unsupportedFormat)
        }
        Self.store(key: key, entry: CacheEntry(
            issue: nil, result: result, file: fileURL.lastPathComponent, span: [span.lowerBound, span.upperBound]))
        let outcome = SubtitleAutoSyncOutcome.synced(fileURL: fileURL, result: result)
        report.result = Self.describe(outcome, elapsed: started)
        await Self.reportLine(Self.hudLine(outcome, started: started, cached: false))
        return SubtitleAutoSyncRun(outcome: outcome, report: report)
    }

    /// When the primary subtitle fails to match, searches candidate alternative subtitles for the same
    /// language against the video's index. Downloads up to 6 in parallel, deduplicates exact
    /// constant-shift timing families so each unique timing is aligned once, matches up to 2 families
    /// in parallel, scores matches by `SubtitleSyncQuality`, optionally emits progressive upgrades
    /// via `onProgress`, and stops early only on an exceptional match.
    func findBestAlternative(
        candidates: [NuvioSubtitle],
        source: SubtitleAutoSyncSource,
        toleranceMs: Int,
        onProgress: (@Sendable (NuvioSubtitle, SubtitleAutoSyncRun) async -> Void)? = nil
    ) async -> (subtitle: NuvioSubtitle, run: SubtitleAutoSyncRun)? {
        guard !candidates.isEmpty else { return nil }
        pruneCacheOnce()
        let tolerance = max(Double(toleranceMs) / 1000, SubtitleAutoSyncSettings.minimumCorrection)
        let pool = Array(candidates.prefix(Self.maxAlternativeCandidates))

        // 1. Check cache first (return earliest synced/inSync; skip lasting failures without downloading).
        var uncached: [(index: Int, subtitle: NuvioSubtitle, key: String)] = []
        for (index, candidate) in pool.enumerated() {
            if Task.isCancelled { return nil }
            let key = Self.cacheKey(fileKey: source.fileKey, subtitleURL: candidate.url)
            if let cached = Self.cachedOutcome(key: key, tolerance: tolerance) {
                switch cached {
                case .synced, .kept(.inSync):
                    var report = SubtitleAutoSyncReport(source: source.description, fromCache: true)
                    report.result = Self.describe(cached, elapsed: Date())
                    if case .synced(_, let result) = cached {
                        report.parts = result.partNotes ?? []
                        report.notes = result.notes ?? []
                        report.warnings = result.warnings ?? []
                    }
                    return (candidate, SubtitleAutoSyncRun(outcome: cached, report: report))
                case .kept:
                    continue
                }
            }
            uncached.append((index, candidate, key))
        }
        guard !uncached.isEmpty else { return nil }

        // 2. Load the index once before fanning out downloads & alignments.
        let loaded: LoadedIndex
        switch await indexTask(for: source, force: false).value {
        case .success(let value):
            loaded = value
        case .failure:
            return nil
        }

        // 3. Download and parse uncached candidates in parallel (bounded concurrency).
        struct PreparedCandidate: Sendable {
            let index: Int
            let subtitle: NuvioSubtitle
            let key: String
            let text: String
            let format: SubtitleTextFormat
            let cues: [SubtitleTimingCue]
            let dialogue: [SubtitleTimingCue]
            let familyKey: String?
        }

        var prepared: [PreparedCandidate] = []
        var downloadCursor = 0
        await withTaskGroup(of: PreparedCandidate?.self) { group in
            func enqueueNext() {
                guard downloadCursor < uncached.count, !Task.isCancelled else { return }
                let item = uncached[downloadCursor]
                downloadCursor += 1
                group.addTask {
                    guard let data = try? await Self.download(item.subtitle.url),
                          let text = SubtitleTiming.decodeText(data, language: item.subtitle.language),
                          let format = SubtitleTiming.format(of: text) else {
                        return nil
                    }
                    let cues = SubtitleTiming.cues(in: text, format: format)
                    let dialogue = cues.filter(\.isDialogue)
                    guard dialogue.count >= 8 else {
                        Self.store(key: item.key, entry: CacheEntry(issue: .tooFewLines, result: nil, file: nil, span: nil))
                        return nil
                    }
                    return PreparedCandidate(
                        index: item.index,
                        subtitle: item.subtitle,
                        key: item.key,
                        text: text,
                        format: format,
                        cues: cues,
                        dialogue: dialogue,
                        familyKey: Self.timingFamilyKey(for: dialogue))
                }
            }
            for _ in 0..<min(Self.maxParallelAlternativeDownloads, uncached.count) {
                enqueueNext()
            }
            while let result = await group.next() {
                if let result { prepared.append(result) }
                enqueueNext()
            }
        }
        guard !Task.isCancelled, !prepared.isEmpty else { return nil }

        // 4. Deduplicate exact constant-shift timing families, keeping the earliest candidate per family.
        prepared.sort { $0.index < $1.index }
        var seenFamilies = Set<String>()
        var uniqueCandidates: [PreparedCandidate] = []
        for item in prepared {
            if let familyKey = item.familyKey {
                guard seenFamilies.insert(familyKey).inserted else { continue }
            }
            uniqueCandidates.append(item)
        }

        // 5. Align unique timing families in parallel (bounded concurrency), ranking by quality score
        //    and emitting progressive upgrades when a meaningfully better match completes.
        struct MatchResult: Sendable {
            let index: Int
            let subtitle: NuvioSubtitle
            let run: SubtitleAutoSyncRun
            let quality: Double
            let medianError: Double
            let exceptional: Bool
        }
        let index = loaded.index
        let sourceDescription = source.description
        let indexMilliseconds = loaded.milliseconds
        let upgradeCooldown: TimeInterval = 2.5
        var bestMatch: MatchResult?
        var lastEmittedAt: Date?
        var matchCursor = 0
        await withTaskGroup(of: MatchResult?.self) { group in
            func enqueueNext() {
                guard matchCursor < uniqueCandidates.count, !Task.isCancelled else { return }
                let item = uniqueCandidates[matchCursor]
                matchCursor += 1
                group.addTask {
                    let started = Date()
                    var report = SubtitleAutoSyncReport(source: sourceDescription)
                    report.subtitle = "\(item.format.rawValue.uppercased()) · \(item.cues.count) lines, \(item.dialogue.count) dialogue"
                    report.index = "\(index.tracks.count) subtitle tracks · \(max(1, Int(index.bytes / 1024))) kB · "
                        + "\(index.requests) requests · " + String(format: "%.1f s", Double(indexMilliseconds) / 1000)
                    let review = SubtitleSyncReference.review(in: index, targetLineCount: item.dialogue.count)
                    report.tracks = index.tracks.map { track in
                        let line = "\(track.summary) \(track.events.count)"
                        if let reason = review.skipped[track.number] { return line + " · skipped: " + reason }
                        return line + (track.isForced ? " · tried (marked forced, no other track)" : " · tried")
                    }
                    guard !review.candidates.isEmpty, let first = item.dialogue.first else {
                        return nil
                    }
                    var match: (reference: MatroskaSubtitleTrack, alignment: SubtitleSyncAlignment, fit: SubtitleSyncFit)?
                    var verdict = SubtitleSyncVerdict.tooFewLines
                    for candidate in review.candidates {
                        if Task.isCancelled { return nil }
                        let alignment = SubtitleSyncAligner.align(target: item.cues, reference: candidate.cues)
                        report.attempts.append(Self.describe(alignment, reference: candidate))
                        if alignment.verdict == .confident, let fit = alignment.fit {
                            match = (candidate.track, alignment, fit)
                            break
                        }
                        verdict = Self.stronger(verdict, alignment.verdict)
                    }
                    guard let chosen = match else {
                        let issue: SubtitleAutoSyncIssue = verdict == .ambiguous ? .ambiguous : (verdict == .noMatch ? .noMatch : .tooFewLines)
                        if issue.isLasting {
                            Self.store(key: item.key, entry: CacheEntry(issue: issue, result: nil, file: nil, span: nil))
                        }
                        return nil
                    }
                    let plan = chosen.alignment.plan ?? .single(chosen.fit.mapping)
                    let remarks = chosen.alignment.remarks
                    report.parts = remarks.filter(\.isPart).map(\.text)
                    report.notes = remarks.filter { !$0.isPart && !$0.isWarning }.map(\.text)
                    report.warnings = remarks.filter(\.isWarning).map(\.text)
                    let span = first.start...max(item.dialogue.last?.end ?? first.end, first.start + 1)
                    var result = SubtitleAutoSyncResult(
                        mapping: plan.main, coverage: chosen.fit.coverage,
                        reference: chosen.reference.summary, elapsedMs: Int(Date().timeIntervalSince(started) * 1000))
                    result.parts = plan.isSplit ? plan.parts : nil
                    result.partNotes = report.parts.isEmpty ? nil : report.parts
                    result.notes = report.notes.isEmpty ? nil : report.notes
                    result.warnings = report.warnings.isEmpty ? nil : report.warnings
                    result.qualityScore = chosen.alignment.qualityScore
                    result.medianErrorMs = Int((chosen.fit.medianError * 1000).rounded())
                    let exceptional = SubtitleSyncQuality.isExceptional(
                        score: chosen.alignment.qualityScore, fit: chosen.fit, plan: plan)
                    if plan.largestShift(over: span) <= tolerance {
                        Self.store(key: item.key, entry: CacheEntry(
                            issue: .inSync, result: result, file: nil, span: [span.lowerBound, span.upperBound]))
                        let outcome = SubtitleAutoSyncOutcome.kept(.inSync)
                        report.result = Self.describe(outcome, elapsed: started) + " (\(result.shortLabel))"
                        return MatchResult(
                            index: item.index,
                            subtitle: item.subtitle,
                            run: SubtitleAutoSyncRun(outcome: outcome, report: report),
                            quality: chosen.alignment.qualityScore,
                            medianError: chosen.fit.medianError,
                            exceptional: exceptional)
                    }
                    guard let retimed = SubtitleRetimer.retime(item.text, format: item.format, plan: plan),
                          let fileURL = Self.writeCopy(retimed, key: item.key, plan: plan, format: item.format) else {
                        return nil
                    }
                    Self.store(key: item.key, entry: CacheEntry(
                        issue: nil, result: result, file: fileURL.lastPathComponent, span: [span.lowerBound, span.upperBound]))
                    let outcome = SubtitleAutoSyncOutcome.synced(fileURL: fileURL, result: result)
                    report.result = Self.describe(outcome, elapsed: started)
                    return MatchResult(
                        index: item.index,
                        subtitle: item.subtitle,
                        run: SubtitleAutoSyncRun(outcome: outcome, report: report),
                        quality: chosen.alignment.qualityScore,
                        medianError: chosen.fit.medianError,
                        exceptional: exceptional)
                }
            }
            for _ in 0..<min(Self.maxParallelAlternativeMatches, uniqueCandidates.count) {
                enqueueNext()
            }
            while let result = await group.next() {
                if let candidate = result {
                    if let current = bestMatch {
                        let isBetter = SubtitleSyncQuality.isMeaningfulUpgrade(
                            candidateScore: candidate.quality,
                            candidateResidual: candidate.medianError,
                            currentScore: current.quality,
                            currentResidual: current.medianError)
                            || (abs(candidate.quality - current.quality) < 0.001 && candidate.index < current.index)
                        if isBetter {
                            bestMatch = candidate
                            let cooldownElapsed = lastEmittedAt.map { Date().timeIntervalSince($0) >= upgradeCooldown } ?? true
                            if cooldownElapsed || candidate.exceptional, let onProgress {
                                lastEmittedAt = Date()
                                await onProgress(candidate.subtitle, candidate.run)
                            }
                        }
                    } else {
                        bestMatch = candidate
                        if let onProgress {
                            lastEmittedAt = Date()
                            await onProgress(candidate.subtitle, candidate.run)
                        }
                    }
                    if candidate.exceptional {
                        group.cancelAll()
                        break
                    }
                }
                enqueueNext()
            }
        }
        guard let best = bestMatch else { return nil }
        return (best.subtitle, best.run)
    }

    /// Shift-invariant signature for exact constant-shift equivalent subtitle timelines (`>= 4`
    /// cues, identical count and rounded relative start/end offsets within 10 ms).
    static func timingFamilyKey(for cues: [SubtitleTimingCue]) -> String? {
        guard cues.count >= 4, let first = cues.first else { return nil }
        let base = first.start
        var hasher = SHA256()
        let header = "\(cues.count)|"
        hasher.update(data: Data(header.utf8))
        for cue in cues {
            let ds = Int(((cue.start - base) * 100).rounded())
            let de = Int(((cue.end - base) * 100).rounded())
            let pair = "\(ds):\(de);"
            hasher.update(data: Data(pair.utf8))
        }
        return hex(hasher.finalize(), bytes: 12)
    }

    static func stronger(_ current: SubtitleSyncVerdict, _ next: SubtitleSyncVerdict) -> SubtitleSyncVerdict {
        func rank(_ verdict: SubtitleSyncVerdict) -> Int {
            switch verdict {
            case .confident: return 3
            case .ambiguous: return 2
            case .noMatch: return 1
            case .tooFewLines: return 0
            }
        }
        return rank(next) > rank(current) ? next : current
    }

    static func issue(for error: Error) -> SubtitleAutoSyncIssue {
        switch error as? SubtitleIndexError {
        case .notMatroska: return .notMatroska
        case .noIndex, .budgetExceeded: return .noIndex
        case .noSubtitleTracks, .tracksNotFound: return .noEmbeddedSubtitles
        case .rangeUnsupported: return .unsupportedSource
        case nil: return .indexFailed
        }
    }

    static func download(_ string: String) async throws -> Data {
        guard let url = URL(string: string) else { throw URLError(.badURL) }
        if url.isFileURL { return try Data(contentsOf: url) }
        let request = URLRequest(url: url, timeoutInterval: 15)
        for attempt in 0...1 {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 429, attempt == 0 {
                    try await Task.sleep(nanoseconds: download429RetryDelayNs)
                    continue
                }
                guard (200..<300).contains(http.statusCode) else {
                    throw URLError(.badServerResponse)
                }
            }
            guard data.count <= maxSubtitleBytes else {
                throw URLError(.dataLengthExceedsMaximum)
            }
            return data
        }
        throw URLError(.badServerResponse)
    }

    // MARK: Descriptions

    static func describe(_ alignment: SubtitleSyncAlignment, reference: SubtitleSyncReference.Candidate) -> String {
        let name = "\(reference.track.summary) (\(reference.cues.count))"
        guard let fit = alignment.fit else { return "\(name): \(alignment.verdict)" }
        let mark = alignment.verdict == .confident ? "✓" : "✗ \(alignment.verdict)"
        var text = "\(name): \(mark) · \(Int((fit.coverage * 100).rounded())) % · "
            + "starts \(fit.startMatches)/\(fit.checkable) · gap \(fit.longestMiss) · "
            + String(format: "%+.2f s", fit.mapping.offset)
        if abs(fit.mapping.scale - 1) > 0.0001 { text += String(format: " ×%.4f", fit.mapping.scale) }
        if let plan = alignment.plan, plan.isSplit { text += " · \(plan.parts.count) parts" }
        text += " · match \(Int((fit.match * 100).rounded()))/\(Int((fit.chance * 100).rounded())) %"
        text += String(format: " · median %d ms", Int((fit.medianError * 1000).rounded()))
        return text
    }

    static func describe(_ outcome: SubtitleAutoSyncOutcome, elapsed started: Date) -> String {
        let seconds = String(format: "%.1f s", Date().timeIntervalSince(started))
        switch outcome {
        case .synced(_, let result):
            return "\(result.shortLabel) · \(Int((result.coverage * 100).rounded())) % · \(result.reference) · \(seconds)"
        case .kept(let issue):
            return "\(issue.message) · \(seconds)"
        }
    }

    static func hudLine(_ outcome: SubtitleAutoSyncOutcome, started: Date, cached: Bool) -> String {
        let seconds = String(format: "%.1f s", Date().timeIntervalSince(started))
        switch outcome {
        case .synced(_, let result):
            let warnings = result.warnings?.count ?? 0
            return "ok \(result.shortLabel) · \(Int((result.coverage * 100).rounded())) % · \(result.reference)"
                + (warnings > 0 ? " · ⚠\(warnings)" : "")
                + (cached ? " · cached" : " · \(seconds)")
        case .kept(.inSync):
            return "in sync" + (cached ? " · cached" : "")
        case .kept(let issue):
            return "kept: \(issue.rawValue)" + (cached ? " · cached" : " · \(seconds)")
        }
    }

    static func reportLine(_ line: String) async {
        await MainActor.run { SeekPreviewDiagnostics.shared.updateSync(line) }
    }

    // MARK: Cache

    struct CacheEntry: Codable {
        var issue: SubtitleAutoSyncIssue?
        var result: SubtitleAutoSyncResult?
        /// The retimed copy's file name.
        var file: String?
        var span: [Double]?
    }

    static var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SubtitleAutoSync", isDirectory: true)
    }

    /// "v2": answers from before the parts (phase 1) are not reused.
    static func cacheKey(fileKey: String, subtitleURL: String) -> String {
        hex(SHA256.hash(data: Data("v2|\(fileKey)|\(subtitleURL)".utf8)), bytes: 12)
    }

    private static func hex<D: Sequence>(_ digest: D, bytes: Int) -> String where D.Element == UInt8 {
        digest.prefix(bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func cachedOutcome(key: String, tolerance: Double) -> SubtitleAutoSyncOutcome? {
        let metadata = cacheDirectory.appendingPathComponent("\(key).json")
        guard let data = try? Data(contentsOf: metadata),
              let entry = try? JSONDecoder().decode(CacheEntry.self, from: data) else { return nil }
        if let issue = entry.issue { return .kept(issue) }
        guard var result = entry.result, let name = entry.file else { return nil }
        if let span = entry.span, span.count == 2, span[0] <= span[1],
           result.plan.largestShift(over: span[0]...span[1]) <= tolerance {
            return .kept(.inSync)
        }
        let file = cacheDirectory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        result.fromCache = true
        return .synced(fileURL: file, result: result)
    }

    static func store(key: String, entry: CacheEntry) {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(entry) else { return }
        try? data.write(to: cacheDirectory.appendingPathComponent("\(key).json"), options: .atomic)
    }

    /// The copy is named after the mapping too: a different answer is a different file, so a
    /// player that already loaded the old copy loads the new one instead of reusing it.
    static func writeCopy(_ text: String, key: String, plan: SubtitleSyncPlan, format: SubtitleTextFormat) -> URL? {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let signature = hex(SHA256.hash(data: Data(plan.signature.utf8)), bytes: 3)
        let file = cacheDirectory.appendingPathComponent("\(key)-\(signature).\(format.fileExtension)")
        do {
            try Data(text.utf8).write(to: file, options: .atomic)
            return file
        } catch {
            return nil
        }
    }

    private func pruneCacheOnce() {
        guard !didPrune else { return }
        didPrune = true
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(
            at: Self.cacheDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let dated = files.map { file in
            (file, (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        let cutoff = Date().addingTimeInterval(-Self.cacheLifetime)
        for (index, item) in dated.enumerated() where item.1 < cutoff || index >= Self.maxCachedFiles * 2 {
            try? manager.removeItem(at: item.0)
        }
    }
}

/// Range requests for the subtitle index. A server that ignores Range is left at once: it would
/// send the whole file.
struct HTTPRangeByteSource: SubtitleIndexByteSource {
    let url: URL
    let headers: [String: String]
    var deadline: Date? = nil

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 7
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    func read(offset: Int64, length: Int) async throws -> (data: Data, totalSize: Int64?) {
        let timeout: TimeInterval
        if let deadline {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw URLError(.timedOut) }
            timeout = min(5, remaining)
        } else {
            timeout = 5
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        for (field, value) in headers where field.caseInsensitiveCompare("Range") != .orderedSame {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.setValue("bytes=\(offset)-\(offset + Int64(length) - 1)", forHTTPHeaderField: "Range")
        let (bytes, response) = try await Self.session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 206 else {
            bytes.task.cancel()
            throw SubtitleIndexError.rangeUnsupported
        }
        var data = Data()
        data.reserveCapacity(length)
        for try await byte in bytes {
            data.append(byte)
            if data.count >= length { break }
            if let deadline, Date() >= deadline {
                bytes.task.cancel()
                throw URLError(.timedOut)
            }
        }
        bytes.task.cancel()
        return (data, SeekPreviewRangeTransport.totalSize(fromContentRange: http.value(forHTTPHeaderField: "Content-Range")))
    }
}

/// The player's subtitle list with Auto Sync's copies in place of the subtitles they were made
/// from: a loaded copy takes its original's URL (so selection and saved choices keep working on
/// the add-on subtitle), and the original's own track stays out of sight, unless the viewer went
/// back to the original timing, which hides the copy instead.
enum SubtitleAutoSyncTracks {
    static func present(_ tracks: [SubtitleTrack], copies: [String: String], originals: Set<String>) -> [SubtitleTrack] {
        guard !copies.isEmpty else { return tracks }
        let withLoadedCopy = Set(tracks.compactMap { copies[$0.externalFilename] })
        return tracks.compactMap { track in
            var track = track
            if let original = copies[track.externalFilename] {
                guard !originals.contains(original) else { return nil }
                track.externalFilename = original
                return track
            }
            if withLoadedCopy.contains(track.externalFilename), !originals.contains(track.externalFilename) {
                return nil
            }
            return track
        }
    }
}

/// What Auto Sync did with one add-on subtitle in this session.
enum SubtitleAutoSyncState: Equatable {
    case checking
    case synced(SubtitleAutoSyncResult)
    case kept(SubtitleAutoSyncIssue)
}
