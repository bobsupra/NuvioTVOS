import Foundation

struct IPTVResolvedLiveStream: Sendable {
    let url: URL
    let headers: [String: String]
    let channel: IPTVBaseChannel
    let backupIndex: Int
    let addonAttempt: Int
    let backupLabel: String?
    let programmes: [IPTVProgramme]
}

/// Bridges `IPTVLiveView` session context into `PlayerView` / `PlayerViewModel` so
/// fullscreen Live TV supports in-player channel zapping, the slide-over mini-guide,
/// and automatic failover across add-on links or grouped backup sources.
@MainActor
final class IPTVLivePlaybackBridge: ObservableObject {
    typealias StreamResolver = @MainActor (
        _ channel: IPTVBaseChannel,
        _ backupIndex: Int,
        _ addonAttempt: Int
    ) async throws -> IPTVResolvedLiveStream?

    static let shared = IPTVLivePlaybackBridge()

    @Published private(set) var isActive: Bool = false
    @Published private(set) var channels: [IPTVBaseChannel] = []
    @Published private(set) var favoriteChannelIDs: Set<String> = []
    @Published private(set) var recentChannelIDs: [String] = []
    @Published private(set) var currentChannelID: String?
    @Published private(set) var currentBackupIndex: Int = 0
    @Published private(set) var currentAddonAttempt: Int = 0

    private var pendingZapChannelID: String?
    /// The last failover found nothing: the player shows its error and asks again only on Retry.
    private var failoverExhausted = false
    private var guideProvider: ((IPTVBaseChannel) -> [IPTVProgramme])?
    private var resolveStream: StreamResolver?
    private var onChannelTuned: ((IPTVBaseChannel) -> Void)?

    private init() {}

    var currentChannel: IPTVBaseChannel? {
        guard let currentChannelID else { return nil }
        return channels.first(where: { $0.id == currentChannelID })
    }

    func configure(
        channels: [IPTVBaseChannel],
        favoriteChannelIDs: Set<String>,
        recentChannelIDs: [String],
        currentChannelID: String,
        guideProvider: @escaping (IPTVBaseChannel) -> [IPTVProgramme],
        resolveStream: @escaping StreamResolver,
        onChannelTuned: @escaping (IPTVBaseChannel) -> Void
    ) {
        self.channels = channels
        self.favoriteChannelIDs = favoriteChannelIDs
        self.recentChannelIDs = recentChannelIDs
        self.currentChannelID = currentChannelID
        self.currentBackupIndex = 0
        self.currentAddonAttempt = 0
        self.pendingZapChannelID = nil
        self.failoverExhausted = false
        self.guideProvider = guideProvider
        self.resolveStream = resolveStream
        self.onChannelTuned = onChannelTuned
        self.isActive = !channels.isEmpty
    }

    func updateChannelLists(
        channels: [IPTVBaseChannel],
        favoriteChannelIDs: Set<String>,
        recentChannelIDs: [String]
    ) {
        guard isActive else { return }
        self.channels = channels
        self.favoriteChannelIDs = favoriteChannelIDs
        self.recentChannelIDs = recentChannelIDs
    }

    func clear() {
        isActive = false
        channels = []
        favoriteChannelIDs = []
        recentChannelIDs = []
        currentChannelID = nil
        currentBackupIndex = 0
        currentAddonAttempt = 0
        pendingZapChannelID = nil
        failoverExhausted = false
        guideProvider = nil
        resolveStream = nil
        onChannelTuned = nil
    }

    func programmes(for channel: IPTVBaseChannel) -> [IPTVProgramme] {
        guideProvider?(channel) ?? []
    }

    func resolve(
        channel: IPTVBaseChannel,
        backupIndex: Int = 0,
        addonAttempt: Int = 0
    ) async -> IPTVResolvedLiveStream? {
        guard isActive, let resolveStream else { return nil }
        return try? await resolveStream(channel, backupIndex, addonAttempt)
    }

    func markChannelTuned(
        _ channel: IPTVBaseChannel,
        backupIndex: Int = 0,
        addonAttempt: Int = 0
    ) {
        currentChannelID = channel.id
        currentBackupIndex = backupIndex
        currentAddonAttempt = addonAttempt
        pendingZapChannelID = nil
        failoverExhausted = false
        if !recentChannelIDs.contains(channel.id) {
            recentChannelIDs.insert(channel.id, at: 0)
        } else if let existingIndex = recentChannelIDs.firstIndex(of: channel.id), existingIndex > 0 {
            recentChannelIDs.remove(at: existingIndex)
            recentChannelIDs.insert(channel.id, at: 0)
        }
        onChannelTuned?(channel)
    }

    static func zapTargetIndex(currentIndex: Int, delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((currentIndex + delta) % count + count) % count
    }

    /// Advances the pending zap selection immediately so rapid left/right presses step through
    /// channels sequentially without waiting for each async stream resolve to finish.
    func stepZapTarget(delta: Int) -> IPTVBaseChannel? {
        guard isActive, !channels.isEmpty else { return nil }
        let anchorID = pendingZapChannelID ?? currentChannelID
        let currentIndex = channels.firstIndex(where: { $0.id == anchorID }) ?? 0
        let targetIndex = Self.zapTargetIndex(currentIndex: currentIndex, delta: delta, count: channels.count)
        let target = channels[targetIndex]
        pendingZapChannelID = target.id
        return target
    }

    func zap(delta: Int) async -> IPTVResolvedLiveStream? {
        guard let target = stepZapTarget(delta: delta) else { return nil }
        return await tune(to: target, backupIndex: 0, addonAttempt: 0)
    }

    func tune(
        to channel: IPTVBaseChannel,
        backupIndex: Int = 0,
        addonAttempt: Int = 0
    ) async -> IPTVResolvedLiveStream? {
        guard isActive, let resolveStream else { return nil }
        guard let resolved = try? await resolveStream(channel, backupIndex, addonAttempt) else {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        markChannelTuned(
            resolved.channel,
            backupIndex: resolved.backupIndex,
            addonAttempt: resolved.addonAttempt
        )
        return resolved
    }

    /// Tries the next alternative add-on stream link or grouped backup channel
    /// whenever the current live stream fails or drops before playback stabilizes.
    func nextBackupStream(excluding failedURLs: Set<String>) async -> IPTVResolvedLiveStream? {
        guard isActive, let channel = currentChannel, let resolveStream else { return nil }
        // Retry arrives with every URL of the channel excluded: give them one more chance.
        let failedURLs = failoverExhausted ? [] : failedURLs
        failoverExhausted = false

        let currentScheme = activeTargetURL(for: channel, backupIndex: currentBackupIndex)?.scheme?.lowercased()
        if currentScheme == IPTVAddonProtocol.channelURLScheme {
            let maxAttempts = 4
            var attempt = currentAddonAttempt + 1
            while attempt < maxAttempts {
                if let resolved = try? await resolveStream(channel, currentBackupIndex, attempt),
                   !failedURLs.contains(resolved.url.absoluteString) {
                    currentAddonAttempt = attempt
                    return resolved
                }
                attempt += 1
            }
        }

        // Build candidate backup indices wrapping through backups (1...backups.count) and 0 (primary).
        let totalOptions = 1 + channel.backups.count
        for offset in 1..<totalOptions {
            let candidateIndex = (currentBackupIndex + offset) % totalOptions
            let scheme = activeTargetURL(for: channel, backupIndex: candidateIndex)?.scheme?.lowercased()
            let attemptsToTry = (scheme == IPTVAddonProtocol.channelURLScheme) ? [0, 1, 2] : [0]
            for attempt in attemptsToTry {
                if let resolved = try? await resolveStream(channel, candidateIndex, attempt),
                   !failedURLs.contains(resolved.url.absoluteString) {
                    currentBackupIndex = candidateIndex
                    currentAddonAttempt = attempt
                    return resolved
                }
            }
        }
        // Nothing else is left. The player excludes nothing when the current target deserves one
        // more request (a new portal link, a second connection), and its URL after that.
        if failedURLs.isEmpty,
           let resolved = try? await resolveStream(channel, currentBackupIndex, currentAddonAttempt) {
            return resolved
        }
        failoverExhausted = true
        return nil
    }

    private func activeTargetURL(for channel: IPTVBaseChannel, backupIndex: Int) -> URL? {
        if backupIndex == 0 {
            return channel.streamURL
        }
        let arrayIndex = backupIndex - 1
        guard channel.backups.indices.contains(arrayIndex) else { return nil }
        return channel.backups[arrayIndex].streamURL
    }
}
