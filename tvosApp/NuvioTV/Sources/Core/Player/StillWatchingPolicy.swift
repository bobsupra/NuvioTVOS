import Foundation

/// Policy for pausing consecutive auto-plays and asking whether the viewer is still watching.
enum StillWatchingPolicy {
    static let countdownSeconds = 60
    static let defaultThreshold = 3

    static func shouldPrompt(
        enabled: Bool,
        autoPlayNextEnabled: Bool,
        nextEpisodeHasAired: Bool,
        consecutiveAutoPlayCount: Int,
        threshold: Int = defaultThreshold
    ) -> Bool {
        enabled
            && autoPlayNextEnabled
            && nextEpisodeHasAired
            && threshold > 0
            && consecutiveAutoPlayCount >= threshold
    }
}
