import BackgroundTasks
import Combine
import Foundation

/// The moments tvOS gives Nuvio while it is closed or the Apple TV sleeps, for what only Nuvio can
/// download (Usenet, P2P).
///
/// An app can ask for a few minutes "when it suits". tvOS chooses when and for how long: on an Apple
/// TV 4K it was twice in 45 minutes, for about a minute. Asking for several at once brings no more,
/// they all open together.
@MainActor
enum SleepDownloads {
    /// Listed under BGTaskSchedulerPermittedIdentifiers in Info.plist.
    nonisolated static let identifier = "com.nuvio.tv.downloads.sleep"
    private static var isRegistered = false
    private static var whenDone: AnyCancellable?

    /// Before launch finishes, as BGTaskScheduler requires.
    static func register() {
        isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated { begin(task) }
        }
    }

    /// Asks for the next moment, when there is something to do in it. Takes the place of what was asked before.
    static func ask() {
        guard isRegistered, DownloadManager.shared.hasWorkForSleep else { return }
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresNetworkConnectivity = true
        // The Apple TV always has it, and without saying so tvOS ends an app that computes much.
        request.requiresExternalPower = true
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func begin(_ task: BGTask) {
        ask()
        func end() {
            guard whenDone != nil else { return }
            whenDone = nil
            Task {
                await DownloadManager.shared.sleepsAgain()
                task.setTaskCompleted(success: true)
            }
        }
        task.expirationHandler = { DispatchQueue.main.async { MainActor.assumeIsolated { end() } } }
        DownloadManager.shared.wokeInSleep()
        whenDone = DownloadManager.shared.$items
            .map { !$0.contains(where: \.goesOnInSleep) }
            .filter { $0 }
            // `items` tells before it changes.
            .receive(on: DispatchQueue.main)
            .sink { _ in MainActor.assumeIsolated { end() } }
    }
}
