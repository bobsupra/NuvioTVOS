import BackgroundTasks
import Foundation

/// Asks the add-ons for the calendar's newest episodes while Nuvio is closed or the Apple TV sleeps,
/// and tells the phones that want to know when one of them can be watched.
///
/// tvOS chooses the moments (see `SleepDownloads`), so an episode may be told about hours later.
@MainActor
enum NewEpisodeWatch {
    /// Listed under BGTaskSchedulerPermittedIdentifiers in Info.plist.
    nonisolated static let identifier = "com.nuvio.tv.episodes"
    /// Not sooner than this after the last time: the add-ons would only say the same.
    private static let pause: TimeInterval = 30 * 60
    /// Days an episode is waited for, how many are looked at, and how many of those the add-ons are asked for at a time.
    nonisolated static let days = 4, looked = 40, most = 12
    private static var isRegistered = false
    private static var running: Task<Void, Never>?

    /// What one profile was told about, by the calendar's id for the episode.
    struct Told: Codable, Equatable {
        /// False until the first look: what was there before isn't news.
        var isStarted = false
        var episodes: [String: Date] = [:]
    }

    // MARK: When

    /// Before launch finishes, as BGTaskScheduler requires.
    static func register() {
        isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated { begin(task) }
        }
        ask()
    }

    /// Asks for the next moment. Takes the place of what was asked before.
    private static func ask() {
        guard isRegistered else { return }
        guard PhoneNotices.shared.wants(.episodes) else { return BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: pause)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func begin(_ task: BGTask) {
        ask()
        let work = look()
        task.expirationHandler = { work.cancel() }
        Task {
            await work.value
            await PhoneNotices.shared.settle()
            task.setTaskCompleted(success: !work.isCancelled)
        }
    }

    /// The first phone wants to know, or the last one no longer does.
    static func turned(on isOn: Bool, store: UserDefaults) {
        for key in store.dictionaryRepresentation().keys where key.hasPrefix(storeKey) { store.removeObject(forKey: key) }
        guard store == .standard else { return }
        ask()
        if isOn { look() } else { running?.cancel() }
    }

    // MARK: The look

    @discardableResult
    private static func look() -> Task<Void, Never> {
        if let running { return running }
        let task = Task {
            await check()
            running = nil
        }
        running = task
        return task
    }

    private static func check() async {
        // Launched in the background, nothing has loaded the profile yet.
        if ProfileSettings.activeProfileID == nil { _ = ProfileViewModel() }
        guard let profile = ProfileSettings.activeProfileID, PhoneNotices.shared.wants(.episodes), !FullScreenPlayback.shared.isOpen,
              let calendar = await calendar(), !Task.isCancelled else { return }
        let now = Date(), today = CalendarDay(date: now)
        var told = read(profile)
        let due = await EpisodeNoticeChoices.wanted(
            due(calendar.days.flatMap(\.entries), today: today, now: now, told: told), in: calendar, profile: profile
        )
        let status = CalendarEntryStatusModel(availabilityDelay: .zero)
        status.updateWatched(for: due)
        await status.settle()
        guard !Task.isCancelled else { return }
        let unseen = Array(due.filter { status.watched[$0.id] != true }.prefix(most))
        await withTaskCancellationHandler {
            status.checkAvailability(for: unseen, today: today, now: now)
            await status.settle()
        } onCancel: {
            Task { @MainActor in status.cancelAvailability() }
        }
        // Somebody may have gone over to another profile, or turned it off.
        guard profile == ProfileSettings.activeProfileID, PhoneNotices.shared.wants(.episodes) else { return }
        let found = unseen.filter { status.availability[$0.id] == .available }
        phoneLog.notice("episodes: \(due.count) new, \(unseen.count) not watched, \(found.count) can be played")
        if told.isStarted {
            for entry in found {
                PhoneNotices.shared.tell(
                    .episodes, name: [entry.title, entry.episodeCode].compactMap { $0 }.joined(separator: " "),
                    L10n.string("phone_notice_episode", fallback: "A new episode can be played.")
                )
            }
        }
        for entry in found { told.episodes[entry.id] = now }
        told.episodes = told.episodes.filter { now.timeIntervalSince($0.value) < Double(days + 10) * 86_400 }
        if !Task.isCancelled { told.isStarted = true }
        write(told, profile)
    }

    /// The calendar as the Calendar tab has it, loaded again when it is some hours old.
    private static func calendar() async -> CalendarResult? {
        let model = CalendarViewModel.shared
        model.loadIfNeeded(maxAge: 3 * 3600)
        for _ in 0..<240 {
            switch model.state {
            case .notConfigured, .failed: return nil
            default: if !model.isRefreshing, let result = model.currentResult(from: model.state) { return result }
            }
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return nil }
        }
        // No answer from outside: the last one is better than none.
        return model.currentResult(from: model.state)
    }

    /// Episodes that came out in the last days and weren't told about, the newest first.
    nonisolated static func due(_ entries: [CalendarEntry], today: CalendarDay, now: Date, told: Told) -> [CalendarEntry] {
        let first = today.adding(days: -days)
        let new = entries.filter { entry in
            entry.kind == .series && entry.date >= first && told.episodes[entry.id] == nil
                && CalendarEntryRules.checksAvailability(entry, today: today, now: now)
        }
        return Array(new.sorted { ($0.date, $0.id) > ($1.date, $1.id) }.prefix(looked))
    }

    // MARK: Kept

    private static let storeKey = "nuvio.tv.phoneRemote.episodes."

    private static func read(_ profile: String) -> Told {
        UserDefaults.standard.data(forKey: storeKey + profile).flatMap { try? JSONDecoder().decode(Told.self, from: $0) } ?? Told()
    }

    private static func write(_ told: Told, _ profile: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(told), forKey: storeKey + profile)
    }
}
