import Combine
import Foundation

/// Collects what may have changed the calendar's shows until the calendar looks.
///
/// Every saved playback position is such a change, and finding out whether the shows differ goes
/// through the watch history on the main thread. So several changes in a row are looked at once,
/// and those made during playback when the player closes.
@MainActor
final class CalendarSourceChanges {
    struct Kinds: OptionSet {
        let rawValue: Int

        static let watched = Kinds(rawValue: 1)
        static let continueWatching = Kinds(rawValue: 2)
        static let manualFollows = Kinds(rawValue: 4)
        /// To be loaded again even with the same shows.
        static let refresh = Kinds(rawValue: 8)
    }

    /// Called when it is time to look; `take` says at what.
    var onDue: (() -> Void)?

    private var waiting: Kinds = []
    private let player: FullScreenPlayback
    private let delay: Duration
    private var task: Task<Void, Never>?
    private var playerClosed: AnyCancellable?

    init(player: FullScreenPlayback = .shared, delay: Duration = .milliseconds(200)) {
        self.player = player
        self.delay = delay
        playerClosed = player.$isOpen.dropFirst().filter { !$0 }.sink { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule() }
        }
    }

    func add(_ kinds: Kinds) {
        waiting.formUnion(kinds)
        schedule()
    }

    /// What changed since the last time; the caller looks at it now.
    func take() -> Kinds {
        task?.cancel()
        defer { waiting = [] }
        return waiting
    }

    private func schedule() {
        task?.cancel()
        guard !waiting.isEmpty else { return }
        task = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, !self.player.isOpen else { return }
            self.onDue?()
        }
    }
}
