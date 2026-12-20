import Foundation

/// A finite, forward-only fallback queue for Usenet NZB streams in displayed order.
/// Mirrors Android's `StreamFallbackSession`: never wraps, never retries the same identity,
/// skips releases already known unplayable on the same providers, and stays bound strictly
/// to the resolved Usenet URL so torrent/HTTP failures can never reuse an earlier Usenet queue.
final class UsenetFallbackSession: @unchecked Sendable {
    enum FailureScope: Sendable {
        case release
        case provider
        case engine
    }

    struct FallbackKey: Hashable, Sendable {
        let nzbURL: String
        let fileIdx: Int?
        let fileMustInclude: String
        let headersSignature: String

        static func make(for stream: NuvioStream) -> FallbackKey {
            let spec = stream.url.flatMap(URL.init(string:)).flatMap(UsenetStreamSpec.init(url:))
            let url = (spec?.nzbURL.absoluteString ?? stream.url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let fileMatch = (spec?.fileMustInclude ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let headers = (stream.httpHeaders ?? [:])
                .sorted { $0.key.lowercased() < $1.key.lowercased() }
                .map { "\($0.key.lowercased())=\($0.value)" }
                .joined(separator: "&")
            return FallbackKey(
                nzbURL: url,
                fileIdx: spec?.fileIdx ?? stream.effectiveFileIdx,
                fileMustInclude: fileMatch,
                headersSignature: headers
            )
        }
    }

    static let defaultMaxAttempts = 5
    static let maxBudgetSeconds: TimeInterval = 120
    static let initialAttemptAllowanceSeconds: TimeInterval = 60
    static let replacementAttemptAllowanceSeconds: TimeInterval = 30

    private let selectedIsUsenet: Bool
    private let maxAttempts: Int
    private let isEnabled: () -> Bool
    private let isUnplayable: (NuvioStream) -> Bool
    private let providersKey: (NuvioStream) -> String
    private let now: () -> TimeInterval

    private var attempted: Set<FallbackKey>
    private var remaining: [NuvioStream]
    private var failedProviders: Set<String> = []
    private var engineFailed = false
    private var resolvedPlaybackURL: String?
    private(set) var preparationSpentSeconds: TimeInterval = 0
    private(set) var attempts: Int = 0
    private(set) var current: NuvioStream
    private(set) var lastFailureMessage: String?

    init(
        selected: NuvioStream,
        orderedStreams: [NuvioStream],
        maxAttempts: Int = defaultMaxAttempts,
        isEnabled: @escaping () -> Bool,
        isUnplayable: @escaping (NuvioStream) -> Bool = { _ in false },
        providersKey: @escaping (NuvioStream) -> String = { _ in "" },
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.selectedIsUsenet = UsenetStreamSpec.isUsenetURL(selected.url)
        self.maxAttempts = min(max(maxAttempts, 0), 50)
        self.isEnabled = isEnabled
        self.isUnplayable = isUnplayable
        self.providersKey = providersKey
        self.now = now
        self.current = selected

        let selectedKey = FallbackKey.make(for: selected)
        self.attempted = [selectedKey]

        if let index = orderedStreams.firstIndex(where: { FallbackKey.make(for: $0) == selectedKey }) {
            self.remaining = Array(orderedStreams.dropFirst(index + 1))
        } else {
            self.remaining = orderedStreams
        }
    }

    var enabled: Bool { selectedIsUsenet && isEnabled() }

    var isBudgetExhausted: Bool { preparationSpentSeconds >= Self.maxBudgetSeconds }

    var canAdvance: Bool {
        enabled
            && !engineFailed
            && !isBudgetExhausted
            && attempts < maxAttempts
            && remaining.contains(where: isEligible)
    }

    var currentAttemptAllowanceSeconds: TimeInterval {
        let budgetLeft = max(0, Self.maxBudgetSeconds - preparationSpentSeconds)
        if !enabled { return budgetLeft }
        let perAttempt = attempts == 0
            ? Self.initialAttemptAllowanceSeconds
            : Self.replacementAttemptAllowanceSeconds
        return min(budgetLeft, perAttempt)
    }

    func next() -> NuvioStream? {
        guard canAdvance else { return nil }
        while attempts < maxAttempts, !remaining.isEmpty {
            let candidate = remaining.removeFirst()
            guard isEligible(candidate) else { continue }
            attempted.insert(FallbackKey.make(for: candidate))
            attempts += 1
            current = candidate
            return candidate
        }
        return nil
    }

    func markResolved(stream: NuvioStream, playbackURL: String?) {
        attempted.insert(FallbackKey.make(for: stream))
        if let playbackURL, !playbackURL.isEmpty {
            resolvedPlaybackURL = playbackURL
        }
    }

    /// Ensures a later non-Usenet torrent or HTTP stream failure can never reuse this queue.
    func ownsPlayback(url: String) -> Bool {
        guard selectedIsUsenet, !url.isEmpty, let resolvedPlaybackURL else { return false }
        return url == resolvedPlaybackURL
    }

    func canFallback(from url: String) -> Bool {
        ownsPlayback(url: url) && canAdvance
    }

    func recordPreparationDuration(start: TimeInterval, end: TimeInterval? = nil) {
        let finished = end ?? now()
        preparationSpentSeconds += max(0, finished - start)
    }

    func recordFailure(stream: NuvioStream, message: String?, scope: FailureScope = .release) {
        lastFailureMessage = message
        switch scope {
        case .release:
            break
        case .provider:
            let key = providersKey(stream)
            if !key.isEmpty { failedProviders.insert(key) }
        case .engine:
            engineFailed = true
        }
    }

    private func isEligible(_ stream: NuvioStream) -> Bool {
        guard UsenetStreamSpec.isUsenetURL(stream.url) else { return false }
        let key = FallbackKey.make(for: stream)
        guard !key.nzbURL.isEmpty, !attempted.contains(key) else { return false }
        let pKey = providersKey(stream)
        if !pKey.isEmpty, failedProviders.contains(pKey) { return false }
        return !isUnplayable(stream)
    }
}
