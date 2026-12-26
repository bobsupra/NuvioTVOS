import Foundation

/// The downloads for the phone's page, and what the phone may do with one. Never says where a file comes from.
@MainActor
enum PhoneDownloads {
    /// All of them, the newest first, as the list on the TV.
    static var list: [[String: Any]] {
        let manager = DownloadManager.shared
        return manager.items.sorted { $0.added > $1.added }.prefix(60).map { item in
            var line = line(for: item, speed: manager.speeds[item.id])
            line["id"] = PhonePlayer.mark(item.id)
            line["can"] = way(for: item)
            let size = max(item.total, item.received)
            if size > 0 { line["size"] = DownloadText.size(size) }
            return line
        }
    }

    static func line(for item: DownloadItem, speed: Double?) -> [String: Any] {
        var line: [String: Any] = ["name": String(([item.meta.name] + (item.episode == nil ? [] : [item.episodeLine])).joined(separator: " · ").prefix(80)), "state": item.state.rawValue]
        if let fraction = item.fraction { line["part"] = (fraction * 1000).rounded() / 1000 }
        if let speed, speed > 0, item.isMoving { line["speed"] = DownloadText.speed(speed) }
        return line
    }

    /// What there is to do besides deleting, as in the TV's own menu.
    nonisolated static func way(for item: DownloadItem) -> String {
        if item.canPause { return "pause" }
        if item.isLiveRecording || item.state == .sending { return "keep" }
        if item.state == .paused { return "resume" }
        return [.failed, .removed].contains(item.state) && item.canRetry ? "again" : ""
    }

    /// Only what the list offers: the phone may be behind.
    static func act(_ way: String, on mark: String, playing: URL?) -> String? {
        let manager = DownloadManager.shared
        guard let item = manager.items.first(where: { PhonePlayer.mark($0.id) == mark }) else { return nil }
        if way == "delete" {
            if let playing, playing.isFileURL, playing.lastPathComponent == item.file { return "This file is playing now." }
            manager.remove(item.id)
            return nil
        }
        guard way == self.way(for: item) else { return nil }
        switch way {
        case "pause": manager.pause(item.id)
        case "resume", "again": manager.retry(item.id)
        case "keep": item.isLiveRecording ? manager.endRecording(item.id) : manager.stopSending(item.id)
        default: break
        }
        return nil
    }
}
