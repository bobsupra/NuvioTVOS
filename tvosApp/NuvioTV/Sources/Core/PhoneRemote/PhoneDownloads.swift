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
            if let no = refusal(of: mark, playing: playing) { return no }
            manager.remove(item.id)
            return nil
        }
        if way == "send" {
            if item.state == .done, manager.nas != nil, !item.isOnNAS { manager.send(item.id) }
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

    /// Why it can't be deleted now.
    static func refusal(of mark: String, playing: URL?) -> String? {
        guard let playing, playing.isFileURL, let item = DownloadManager.shared.items.first(where: { PhonePlayer.mark($0.id) == mark }) else { return nil }
        return playing.lastPathComponent == item.file ? "This file is playing now." : nil
    }

    // MARK: Its page in the menu

    /// For the page's rows, by their marks. A channel has a logo.
    private(set) static var pictures: [String: (url: URL, isLogo: Bool)] = [:]

    /// The screen of the TV: what stands above the list, and a row for each download with what its menu offers.
    static func tell(_ say: PhoneMenu.Say) {
        let manager = DownloadManager.shared
        let on = L10n.string("tvos_common_on", fallback: "On"), off = L10n.string("tvos_common_off", fallback: "Off")
        let symbol = { (name: String) in PhoneStreams.shared.symbol(name) }
        pictures = [:]
        say("loads", [
            "t": TVTab.downloads.title,
            "s": L10n.format("downloads_space", fallback: "%1$@ downloaded · %2$@ free", DownloadText.size(DownloadFiles.used(by: manager.items)), DownloadText.size(DownloadFiles.free())),
            "top": [
                ["i": "nas", "p": symbol("externaldrive"), "n": manager.nas?.title ?? "NAS", "v": manager.nas == nil ? off : on],
                [
                    "i": "limit", "p": symbol("gauge.with.dots.needle.33percent"), "n": L10n.string("downloads_limit", fallback: "Speed Limit"),
                    "v": manager.speedLimit == 0 ? off : DownloadText.speed(Double(manager.speedLimit)),
                ],
                [
                    "i": "corner", "p": symbol(manager.showsCorner ? "checkmark.circle.fill" : "circle"),
                    "n": L10n.string("downloads_corner", fallback: "Show progress in the corner"), "v": manager.showsCorner ? on : off,
                ],
            ],
            "limit": [
                "t": L10n.string("downloads_limit_title", fallback: "Download Speed Limit"),
                "s": L10n.string(
                    "downloads_limit_text",
                    fallback: "All downloads share it. Set it lower than your line, so that streaming and other devices have enough. Recordings and what is sent to a NAS are not limited."
                ),
                "l": DownloadManager.speedLimits.map { ["i": String($0), "n": DownloadText.limit($0), "on": $0 == manager.speedLimit] as [String: Any] },
            ] as [String: Any],
            "of": manager.items.count, "note": DownloadsView.notes(manager.items), "none": symbol("arrow.down.circle"),
            "empty": [
                L10n.string("downloads_empty_title", fallback: "Nothing downloaded yet"),
                L10n.string(
                    "downloads_empty_text",
                    fallback: "Hold Select on a source and choose Download. It works with direct links and with torrents your debrid service has ready. The download goes on when you close Nuvio and while the Apple TV sleeps."
                ),
                L10n.string(
                    "downloads_in_app_text",
                    fallback: "Usenet and torrents over P2P download at full speed while Nuvio is open. While it is closed or the Apple TV sleeps, they download in parts, whenever tvOS gives Nuvio a moment."
                ),
            ],
        ] as [String: Any])
        for start in stride(from: 0, to: manager.items.count, by: 25) {
            say("loads:\(start)", manager.items[start..<min(start + 25, manager.items.count)].map(row))
        }
    }

    static func row(_ item: DownloadItem) -> [String: Any] {
        let manager = DownloadManager.shared, mark = PhonePlayer.mark(item.id)
        let look = DownloadRow(item: item, speed: manager.speeds[item.id], secondsLeft: manager.secondsLeft(item), holdup: manager.holdups[item.id])
        var row: [String: Any] = [
            "i": mark, "n": String(item.meta.name.prefix(80)), "e": String(look.line.prefix(100)), "d": String(look.details.prefix(200)),
            "p": PhoneStreams.shared.symbol(look.symbol), "ways": ways(for: item).map { ["i": $0.id, "n": $0.name, "p": PhoneStreams.shared.symbol($0.symbol), "red": $0.isRed] as [String: Any] },
        ]
        if item.state == .done { row["done"] = true }
        if let problem = item.problem { row["bad"] = String(problem.prefix(300)) }
        if item.isMoving || item.state == .paused { row["part"] = ((item.fraction ?? 0) * 1000).rounded() / 1000 }
        if let badge = look.mark { row["b"] = [badge.title, PhoneStreams.shared.symbol(badge.symbol)] }
        let picture = item.recording == nil ? item.episode?.thumbnail ?? item.meta.backdropUrl ?? item.meta.posterUrl : item.meta.posterUrl
        if let url = picture.flatMap(URL.init(string:)) {
            pictures["load:" + mark] = (url, item.recording != nil)
            row["pic"] = "load:" + mark
            if item.recording != nil { row["logo"] = true }
        }
        return row
    }

    /// The same as `DownloadChoices` on the TV.
    private static func ways(for item: DownloadItem) -> [(id: String, name: String, symbol: String, isRed: Bool)] {
        let forget = ("delete", L10n.string("downloads_forget", fallback: "Remove from List"), "trash", true)
        switch item.state {
        case .done:
            var ways = [("play", L10n.string("action_play", fallback: "Play"), "play.fill", false)]
            if let nas = DownloadManager.shared.nas, !item.isOnNAS { ways.append(("send", L10n.format("nas_send", fallback: "Save to %@", nas.title), "externaldrive.badge.plus", false)) }
            return ways + [item.file == nil ? forget : ("delete", L10n.string("downloads_delete", fallback: "Delete Download"), "trash", true)]
        case .sending: return [("keep", L10n.string("nas_stop", fallback: "Stop and Keep It Here"), "xmark.circle", false)]
        case .downloading, .paused:
            let stop = ("delete", L10n.string("downloads_stop", fallback: "Stop and Delete"), "xmark.circle", true)
            if item.canPause { return [("pause", L10n.string("downloads_pause", fallback: "Pause"), "pause.circle", false), stop] }
            if item.state == .paused { return [("resume", L10n.string("downloads_resume", fallback: "Resume"), "arrow.down.circle", false), stop] }
            if item.isLiveRecording { return [("keep", L10n.string("recording_keep", fallback: "Stop and Keep What Is Recorded"), "stop.circle", false), stop] }
            return [stop]
        case .planned: return [("delete", L10n.string("recording_cancel", fallback: "Don't Record"), "xmark.circle", true)]
        case .failed, .removed:
            return (item.canRetry ? [("again", L10n.string("calendar_retry", fallback: "Try again"), "arrow.clockwise", false)] : []) + [forget]
        }
    }

    /// What stands above the list.
    static func set(_ what: String, _ value: String) {
        let manager = DownloadManager.shared
        if what == "corner" { manager.showsCorner.toggle() }
        if what == "limit", let limit = DownloadManager.speedLimits.first(where: { String($0) == value }) { manager.speedLimit = limit }
    }
}
