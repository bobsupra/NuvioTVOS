import Combine
import UIKit
import os

let downloadLog = Logger(subsystem: "com.pyksel.nuviotvos", category: "Downloads")

/// Downloads films and episodes to the Apple TV.
///
/// The work is done by tvOS (a background `URLSession`), in a process of its own: it goes on when
/// Nuvio is closed, when tvOS ends Nuvio, and while the Apple TV sleeps. When a file is here, tvOS
/// wakes Nuvio for a moment to take it over. What tvOS can't fetch, Nuvio does itself while it is
/// open (`InAppDownload`).
@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()
    nonisolated static let sessionID = "com.nuvio.tv.downloads"
    /// Something was added, has arrived, moved or gone.
    nonisolated static let changed = Notification.Name("nuvio.tv.downloads.changed")
    /// Asks for the Downloads screen, from whichever screen is open.
    nonisolated static let openScreen = Notification.Name("nuvio.tv.downloads.open")

    @Published private(set) var items: [DownloadItem] = []
    /// Bytes per second, by item.
    @Published private(set) var speeds: [String: Double] = [:]
    /// Set up on the Downloads screen.
    @Published private(set) var nas = NASFolder.saved
    /// Whether stopping them all, as was said, is being asked about: a wrong word would cost a film.
    @Published var asksToStop = false
    /// Something to tell the viewer, for a moment.
    @Published private(set) var note: String?
    @Published var showsCorner: Bool {
        didSet { UserDefaults.standard.set(showsCorner, forKey: Self.cornerKey) }
    }

    static let speedLimits: [Int64] = [0, 20_000_000, 10_000_000, 5_000_000, 2_000_000, 1_000_000]
    /// Bytes per second all downloads may take together. 0: as fast as they can.
    @Published var speedLimit: Int64 {
        didSet {
            UserDefaults.standard.set(speedLimit, forKey: Self.limitKey)
            shareLimit()
        }
    }
    /// Why a download Nuvio does itself stands still, by item.
    @Published private(set) var holdups: [String: String] = [:]

    private static let cornerKey = "nuvio.tv.downloads.showsCorner"
    private static let limitKey = "nuvio.tv.downloads.speedLimit"
    private let receiver = DownloadReceiver()
    private var session: URLSession!
    /// For links only Nuvio's own servers answer: ends with Nuvio.
    private var ownSession: URLSession!
    /// Of the downloads Nuvio does itself, by item.
    private var inApp: [String: (kind: InAppDownload.Kind, task: Task<Void, Never>, pace: DownloadPace)] = [:]
    /// The last one of a kind that was stopped: until it has ended, its engine has the files and connections.
    private var ending: [InAppDownload.Kind: Task<Void, Never>] = [:]
    private var isInFront = false
    /// tvOS has given Nuvio a moment while the Apple TV sleeps (`SleepDownloads`).
    private var isWoken = false
    private var observers: Set<AnyCancellable> = []
    private var noteTask: Task<Void, Never>?
    private var samples: [String: (date: Date, bytes: Int64)] = [:]
    /// What part of its share tvOS is told (`keepToLimit`), and since when that is measured.
    private var factors: [String: Double] = [:]
    private var lastFactor = 0.65
    private var windows: [String: (date: Date, bytes: Int64, share: Int64)] = [:]
    /// Started since Nuvio was: `markStopped` looks only for older ones.
    private var started: Set<String> = []
    /// The sessions tvOS has told everything about, since Nuvio was woken for them.
    private var delivered: Set<String> = []
    /// Of the recordings, by identifier (`RecordingSession`).
    private var recordingSessions: [String: URLSession] = [:]
    /// Asking the NAS whether it has all of a file, which a wake has to wait for.
    private var checks: [String: Task<Void, Never>] = [:]
    /// How often the NAS had the name already, and which names it refused during this send.
    private var refusedNames: [String: Int] = [:]
    private var refusedNASURLs: [String: Set<URL>] = [:]
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Downloads whose file is being asked for (`begin`), and ones tvOS still has to stop.
    private var beginning: Set<String> = []
    private var pausing: [String: Task<Void, Never>] = [:]
    /// The tasks of those, by number: how they end is no news.
    private var pausedTasks: Set<Int> = []

    private static var listURL: URL { DownloadFiles.url("downloads.json") }

    private init() {
        showsCorner = UserDefaults.standard.object(forKey: Self.cornerKey) as? Bool ?? true
        speedLimit = Int64(UserDefaults.standard.integer(forKey: Self.limitKey))
        try? FileManager.default.createDirectory(at: DownloadFiles.folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: Self.listURL), let saved = try? JSONDecoder().decode([DownloadItem].self, from: data) {
            items = saved
        }
        checkFiles()
        removeStrays()
        receiver.manager = self
        session = open(Self.sessionID)
        ownSession = URLSession(configuration: .default, delegate: receiver, delegateQueue: nil)
        for item in items where item.isRecordingAhead {
            for identifier in Self.sessions(of: item) { _ = recordingSession(identifier) }
        }
        session.getAllTasks { tasks in
            let running = Set(tasks.compactMap(\.taskDescription))
            Task { @MainActor in
                // What ended while Nuvio was away is reported in the first moments.
                try? await Task.sleep(for: .seconds(4))
                self.markStopped(except: running)
                await self.checkRecordings()
            }
        }
        followNuvio()
    }

    private func open(_ identifier: String) -> URLSession {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
    }

    // MARK: What the screens show

    var active: [DownloadItem] { items.filter(\.isMoving) }
    var paused: [DownloadItem] { items.filter { $0.state == .paused } }

    func item(for stream: NuvioStream, meta: NuvioMeta, episode: NuvioVideo?) -> DownloadItem? {
        guard let link = DownloadLink.name(of: stream) else { return nil }
        let key = DownloadItem.key(metaID: meta.id, episodeID: episode?.id, filename: stream.filename, link: link)
        return items.first { $0.key == key && ($0.isMoving || $0.state == .paused || $0.state == .done) }
    }

    /// What there is of a film or episode, for its source list.
    func streams(for videoID: String) -> [NuvioStream] {
        items.filter { $0.isFor(videoID) }.compactMap { $0.asStream(nas: nas, isHere: DownloadFiles.exists($0.file)) }
    }

    /// What a source made by `streams(for:)` stands for.
    func item(of source: NuvioStream) -> DownloadItem? {
        source.isDownload ? items.first { $0.asStream(nas: nas, isHere: DownloadFiles.exists($0.file))?.url == source.url } : nil
    }

    /// All running downloads together, or the paused ones. nil while no server has said how much there is.
    var overallFraction: Double? {
        let known = (active.isEmpty ? paused : active).filter { $0.total > 0 && !$0.isLiveRecording }
        let total = known.reduce(0) { $0 + $1.total }
        guard total > 0 else { return nil }
        return Double(known.reduce(0) { $0 + $1.moved }) / Double(total)
    }

    var overallSpeed: Double { active.reduce(0) { $0 + (speeds[$1.id] ?? 0) } }

    func secondsLeft(_ item: DownloadItem) -> Double? {
        guard item.total > item.moved, let speed = speeds[item.id], speed > 1000 else { return nil }
        return Double(item.total - item.moved) / speed
    }

    func show(_ text: String) {
        note = text
        noteTask?.cancel()
        noteTask = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { note = nil }
        }
    }

    // MARK: What the viewer asks for

    func start(_ stream: NuvioStream, meta: NuvioMeta, episode: NuvioVideo?, toNAS: Bool = false) {
        let torrent = DownloadItem.Torrent(stream)
        let way = DownloadLink.way(
            for: stream, hasDebrid: DebridResolver(store: ProfileSettings.current).isEnabled, hasP2P: TorrentSettings.isEnabled()
        )
        guard let way, let link = DownloadLink.name(of: stream) else {
            show(DownloadLink.obstacle(for: stream) ?? L10n.string("downloads_not_direct", fallback: "Only direct links can be downloaded."))
            return
        }
        if let known = item(for: stream, meta: meta, episode: episode) {
            if known.state == .paused {
                if toNAS, let index = items.firstIndex(where: { $0.id == known.id }) { items[index].toNAS = true }
                retry(known.id)
                show(L10n.format("downloads_added", fallback: "Downloading %@", meta.name))
                return
            }
            // Here already, or soon: it only has to go on.
            if toNAS, !known.isOnNAS, known.state != .sending, let index = items.firstIndex(where: { $0.id == known.id }) {
                items[index].toNAS = true
                save()
                send(known.id)
                show(L10n.format("nas_added", fallback: "Goes to %@ once downloaded", nas?.title ?? ""))
                return
            }
            show(known.state != .downloading
                ? L10n.string("downloads_already_here", fallback: "Already downloaded.")
                : L10n.string("downloads_already_running", fallback: "Already downloading."))
            return
        }
        let size = stream.videoSize ?? 0
        guard DownloadFiles.hasRoom(for: size, free: freeForNew) else {
            show(Self.noRoom)
            return
        }
        let key = DownloadItem.key(metaID: meta.id, episodeID: episode?.id, filename: stream.filename, link: link)
        items.removeAll { $0.key == key }
        var item = DownloadItem(
            id: UUID().uuidString, key: key, meta: meta.persistenceSnapshot, episode: episode,
            episodes: DownloadItem.episodes(around: episode, in: meta.videos), subtitles: stream.subtitles,
            source: stream.addonName, filename: stream.filename, videoHash: stream.videoHash, added: Date(),
            link: link, headers: torrent == nil ? stream.httpHeaders ?? [:] : [:]
        )
        item.torrent = torrent
        item.inApp = way == .inApp ? true : nil
        item.total = size
        item.toNAS = toNAS
        items.insert(item, at: 0)
        save()
        begin(item.id)
        show(way == .inApp
            ? Self.startedInApp(item)
            : L10n.format("downloads_added", fallback: "Downloading %@", meta.name))
    }

    /// Goes on from where it stopped when the server allows it.
    func retry(_ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].state == .failed || items[index].state == .paused,
              items[index].link != nil else { return }
        items[index].state = .downloading
        items[index].problem = nil
        if let recording = items[index].recording {
            items[index].state = .planned
            items[index].recording?.tries = 0
            items[index].recording?.isComplete = false
            save()
            ask(id, at: recording.begin)
            if recording.isLive { setAlarms(id) }
            return
        }
        save()
        begin(id)
    }

    /// What is here stays, and `retry` goes on from it.
    func pause(_ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].canPause else { return }
        items[index].state = .paused
        forget(id)
        save()
        putAway(items[index])
        runInApp()
    }

    /// Stops a download so that it can go on from the same place.
    @discardableResult
    private func putAway(_ item: DownloadItem) -> Task<Void, Never> {
        let id = item.id, session = session(of: item), stopping = stopInApp(id)
        let task = Task {
            await stopping?.value
            for task in await session.allTasks where task.taskDescription == id {
                guard let download = task as? URLSessionDownloadTask else { continue }
                pausedTasks.insert(task.taskIdentifier)
                if let data = await download.cancelByProducingResumeData(), items.contains(where: { $0.id == id }) {
                    try? data.write(to: Self.partURL(id))
                }
            }
            pausing[id] = nil
        }
        pausing[id] = task
        return task
    }

    /// What "stop the downloads" is about: not a recording, nor what goes to the NAS.
    var stoppable: [DownloadItem] { items.filter { $0.canPause || $0.state == .paused } }

    /// Does what was said and tells what came of it.
    func answer(_ said: VoiceCommand.Downloads) -> String {
        let running = items.filter(\.canPause)
        switch said {
        case .pause:
            pauseAll()
            return running.isEmpty ? ": nothing is being downloaded" : " → paused \(Self.name(running))"
        case .resume:
            let paused = paused
            resumeAll()
            return paused.isEmpty ? ": no download is paused" : " → downloading \(Self.name(paused))"
        case .stop:
            asksToStop = !stoppable.isEmpty
            return stoppable.isEmpty ? ": nothing is being downloaded" : ""
        }
    }

    static func name(_ items: [DownloadItem]) -> String { items.count == 1 ? items[0].meta.name : "\(items.count) downloads" }

    func pauseAll() { items.filter(\.canPause).forEach { pause($0.id) } }
    func resumeAll() { paused.forEach { retry($0.id) } }

    /// Sends a downloaded file to the NAS.
    func send(_ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].state == .done, !items[index].isOnNAS,
              DownloadFiles.exists(items[index].file), nas != nil else { return }
        items[index].state = .sending
        items[index].problem = nil
        items[index].sent = 0
        save()
        started.insert(id)
        refusedNames[id] = nil
        refusedNASURLs[id] = nil
        upload(id)
    }

    nonisolated static func nextAvailableNASURL(
        address: URL,
        name: String,
        avoiding refused: Set<URL>,
        maxNumber: Int = 50,
        find: (URL) async -> NASFolder.Found
    ) async -> URL? {
        for number in 1...maxNumber {
            let candidate = address.appendingPathComponent(NASFolder.numbered(name, number))
            if refused.contains(candidate) { continue }
            if case .file = await find(candidate) { continue }
            return candidate
        }
        return nil
    }

    /// Under a name the NAS doesn't have yet: nothing there is ever overwritten.
    private func upload(_ id: String) {
        guard let item = items.first(where: { $0.id == id }), item.state == .sending, let file = item.file, DownloadFiles.exists(file),
              let folder = nas, let address = folder.url else {
            return sendingEnded(id, problem: NASFolder.refusal(status: 404))
        }
        let name = NASFolder.fileName(
            filename: item.filename, title: item.meta.name, year: item.meta.year, season: item.episode?.season,
            episode: item.episode?.episode, kind: (file as NSString).pathExtension
        )
        let refused = refusedNASURLs[id, default: []]
        checks[id] = Task {
            guard let target = await Self.nextAvailableNASURL(
                address: address,
                name: name,
                avoiding: refused,
                find: { await folder.find($0) }
            ) else {
                checks[id] = nil
                sendingEnded(id, problem: NASFolder.refusal(status: 412))
                return
            }
            checks[id] = nil
            guard let index = items.firstIndex(where: { $0.id == id }), items[index].state == .sending else { return }
            items[index].nas = target
            save()
            var request = folder.request("PUT", target)
            // For a file that came there in the meantime, or a NAS that did not answer just now.
            request.setValue("*", forHTTPHeaderField: "If-None-Match")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let task = session.uploadTask(with: request, fromFile: DownloadFiles.url(file))
            task.taskDescription = id
            task.countOfBytesClientExpectsToSend = item.received
            task.resume()
        }
    }

    /// The file stays on the Apple TV.
    func stopSending(_ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].state == .sending else { return }
        items[index].state = .done
        items[index].nas = nil
        items[index].sent = nil
        forget(id)
        save()
        session.getAllTasks { tasks in tasks.filter { $0.taskDescription == id }.forEach { $0.cancel() } }
    }

    func setNAS(_ folder: NASFolder?, password: String = "") {
        if let folder { folder.save(password: password) } else { NASFolder.forget() }
        nas = folder
    }

    /// Stops the download or deletes the file. What is on the NAS stays there.
    func remove(_ id: String) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        forget(id)
        save()
        if let recording = item.recording {
            closeRecording(item)
            recording.parts.forEach { try? FileManager.default.removeItem(at: DownloadFiles.url($0.file)) }
            ContinueWatchingStore.remove(metaId: item.meta.id)
        }
        cancelTasks(id)
        if let file = item.file { try? FileManager.default.removeItem(at: DownloadFiles.url(file)) }
        let stopping = stopInApp(id) ?? item.inAppKind.flatMap { ending[$0] }
        defer { runInApp() }
        Task {
            // An engine still writes until it has stopped.
            await stopping?.value
            for place in [Self.partURL(id), Self.wholeURL(id), Self.torrentURL(id)] { try? FileManager.default.removeItem(at: place) }
        }
    }

    /// tvOS deletes files without a word.
    func checkFiles() {
        var changed = false
        for index in items.indices where items[index].state == .done && items[index].nas == nil && !DownloadFiles.exists(items[index].file) {
            items[index].state = .removed
            items[index].problem = L10n.string("downloads_removed", fallback: "Deleted by the Apple TV to free up space.")
            changed = true
        }
        if changed { save() }
    }

    // MARK: tvOS wakes Nuvio

    /// Holds the wake until everything that ended has been taken over.
    func finishBackgroundEvents(_ identifier: String = DownloadManager.sessionID) async {
        if !delivered.contains(identifier) {
            let limit = Task {
                try? await Task.sleep(for: .seconds(20))
                if !Task.isCancelled { eventsDelivered(identifier) }
            }
            await withCheckedContinuation { waiting[identifier, default: []].append($0) }
            limit.cancel()
        }
        delivered.remove(identifier)
        // One can lead to another: a recording is put together, then sent to the NAS.
        for _ in 0..<4 { for check in checks.values { await check.value } }
        await PhoneNotices.shared.settle()
    }

    fileprivate func eventsDelivered(_ identifier: String) {
        delivered.insert(identifier)
        waiting.removeValue(forKey: identifier)?.forEach { $0.resume() }
    }

    // MARK: Recordings

    func recording(_ metaID: String) -> DownloadItem? { items.first { $0.recording != nil && $0.meta.id == metaID } }

    /// The programmes being recorded or waiting for it, by the id of their `meta`.
    var recordingIDs: Set<String> { Set(items.filter(\.isRecordingAhead).map(\.meta.id)) }

    func record(_ meta: NuvioMeta, title: String, from url: URL, headers: [String: String], _ recording: Recording, toNAS: Bool = false) {
        if let known = self.recording(meta.id), known.isRecordingAhead || known.state == .sending || known.state == .done {
            show(known.isRecordingAhead
                ? L10n.string("recording_already_planned", fallback: "This program is already being recorded.")
                : L10n.string("recording_already_here", fallback: "Already recorded."))
            return
        }
        guard DownloadFiles.hasRoom(for: recording.expectedSize, free: freeForNew) else {
            show(Self.noRoom)
            return
        }
        items.removeAll { $0.recording != nil && $0.meta.id == meta.id }
        var item = DownloadItem(
            id: UUID().uuidString, key: meta.id, meta: meta, episode: nil, episodes: [], subtitles: [], source: recording.channel,
            filename: Recording.filename(title: title, channel: recording.channel, start: recording.start), videoHash: nil,
            added: Date(), link: url.absoluteString, headers: headers
        )
        item.state = .planned
        item.toNAS = toNAS
        item.recording = recording
        items.insert(item, at: 0)
        save()
        ask(item.id, at: recording.begin)
        if recording.isLive { setAlarms(item.id) }
        show(recording.begin > Date()
            ? L10n.format("recording_planned", fallback: "Will be recorded: %@", title)
            : L10n.format("recording_started", fallback: "Recording %@", title))
    }

    /// Ends a live recording and keeps what there is.
    func endRecording(_ id: String) {
        guard let item = items.first(where: { $0.id == id }), item.isRecordingAhead, item.recording?.isLive == true, checks[id] == nil else { return }
        checks[id] = Task {
            for task in await recordingSession(RecordingSession.stream(id)).allTasks {
                keep(id, received: task.countOfBytesReceived)
                task.cancel()
            }
            if let index = items.firstIndex(where: { $0.id == id }), let recording = items[index].recording, !recording.isComplete {
                items[index].recording?.parts = RecordingFiles.measured(recording.parts)
                // The first one grows from now on. Asked again after an interruption, it must not be measured.
                items[index].recording?.isComplete = true
                save()
            }
            let parts = items.first { $0.id == id }?.recording?.parts ?? [], name = "\(id).ts"
            let size = await Task.detached { (try? RecordingFiles.join(parts, into: name)) ?? 0 }.value
            checks[id] = nil
            closeRecording(item)
            guard let index = items.firstIndex(where: { $0.id == id }) else {
                // Deleted in the meantime.
                try? FileManager.default.removeItem(at: DownloadFiles.url(name))
                return
            }
            items[index].recording?.parts = []
            if size > 0 {
                arrived(id, file: name, size: size)
            } else {
                failed(id, items[index].problem ?? L10n.string("recording_nothing", fallback: "Nothing came from the channel."))
            }
        }
    }

    /// What there is so far, safe from tvOS.
    private func keep(_ id: String, received: Int64) {
        guard let index = items.firstIndex(where: { $0.id == id }), let parts = items[index].recording?.parts,
              let part = RecordingFiles.keep(received: received, as: Self.partName(id), unless: parts) else { return }
        items[index].recording?.parts.append(part)
        save()
    }

    /// An alarm: the end of the programme, or time to look after it.
    fileprivate func alarmRang(_ id: String) {
        guard let item = items.first(where: { $0.id == id }), item.isRecordingAhead, let recording = item.recording, checks[id] == nil else { return }
        if recording.isOver { return endRecording(id) }
        checks[id] = Task {
            let tasks = await recordingSession(RecordingSession.stream(id)).allTasks
            tasks.forEach { keep(id, received: $0.countOfBytesReceived) }
            checks[id] = nil
            if recording.isOver { return endRecording(id) }
            // Its line dropped just now, or tvOS gave up.
            if tasks.isEmpty { ask(id, at: recording.begin) }
        }
    }

    private static func sessions(of item: DownloadItem) -> [String] {
        [RecordingSession.stream(item.id)] + (item.recording.map { $0.isLive ? $0.alarms.indices.map { RecordingSession.alarm($0, item.id) } : [] } ?? [])
    }

    private func recordingSession(_ identifier: String) -> URLSession {
        if let session = recordingSessions[identifier] { return session }
        let session = open(identifier)
        recordingSessions[identifier] = session
        return session
    }

    private func closeRecording(_ item: DownloadItem) {
        for identifier in Self.sessions(of: item) {
            recordingSessions.removeValue(forKey: identifier)?.invalidateAndCancel()
            // It won't say so itself any more.
            if waiting[identifier] != nil { eventsDelivered(identifier) }
        }
    }

    private func ask(_ id: String, at begin: Date) {
        guard let item = items.first(where: { $0.id == id }), let url = item.link.flatMap(URL.init(string:)) else { return }
        var request = URLRequest(url: url)
        // A channel that sends nothing for half a minute is gone. An archive may need time to begin.
        request.timeoutInterval = item.recording?.isLive == true ? 30 : 180
        for (name, value) in item.headers { request.setValue(value, forHTTPHeaderField: name) }
        let task = recordingSession(RecordingSession.stream(id)).downloadTask(with: request)
        task.taskDescription = id
        if begin > Date() { task.earliestBeginDate = begin }
        task.resume()
    }

    /// All at once: what is asked for by an app that isn't open may wait for as long as tvOS likes.
    private func setAlarms(_ id: String) {
        guard let recording = items.first(where: { $0.id == id })?.recording else { return }
        for (number, date) in recording.alarms.enumerated() where date > Date() {
            let request = URLRequest(url: RecordingSession.alarmURL, cachePolicy: .reloadIgnoringLocalCacheData)
            let task = recordingSession(RecordingSession.alarm(number, id)).downloadTask(with: request)
            task.taskDescription = id
            task.earliestBeginDate = date
            task.resume()
        }
    }

    /// tvOS has come to the end of what it was asked for: the archive's file, or a channel whose
    /// line dropped or whose server said no.
    fileprivate func recordingEnded(_ id: String, _ part: Recording.Part?, problem: String?, cancelled: Bool = false) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].isRecordingAhead, let recording = items[index].recording else {
            if let part { try? FileManager.default.removeItem(at: DownloadFiles.url(part.file)) }
            return
        }
        // By `endRecording`. Otherwise by the viewer, who swiped Nuvio away among the open apps.
        if cancelled, checks[id] != nil { return }
        if !recording.isLive, let part {
            let name = "\(id).ts"
            try? FileManager.default.moveItem(at: DownloadFiles.url(part.file), to: DownloadFiles.url(name))
            return arrived(id, file: name, size: part.size)
        }
        if let part {
            if RecordingFiles.has(DownloadFiles.url(part.file), in: recording.parts) {
                try? FileManager.default.removeItem(at: DownloadFiles.url(part.file))
            } else {
                items[index].recording?.parts.append(part)
            }
            items[index].received = RecordingFiles.measured(items[index].recording?.parts ?? []).reduce(0) { $0 + $1.size }
        }
        items[index].problem = cancelled ? nil : problem
        if !cancelled { items[index].recording?.tries += 1 }
        save()
        guard checks[id] == nil else { return }
        downloadLog.notice("recording: ended \(recording.tries + 1)×, now \((part?.size ?? 0) / 1_048_576) MB")
        if cancelled {
            ask(id, at: recording.begin)
        } else if !recording.isLive {
            // The archive may need longer. What is asked for hours later is there or isn't.
            guard recording.tries < 6, recording.end.timeIntervalSinceNow > -3600 else {
                return failed(id, problem ?? L10n.string("recording_nothing", fallback: "Nothing came from the channel."))
            }
            items[index].state = .planned
            save()
            ask(id, at: max(recording.begin, Date().addingTimeInterval(600)))
        } else if recording.finish.timeIntervalSinceNow < 15 || recording.tries >= 100 {
            endRecording(id)
        } else {
            // Not at once when the channel is off or has too many viewers.
            let pause: TimeInterval = (part?.size ?? 0) > 4 * 1024 * 1024 ? 0 : recording.tries < 10 ? 30 : 120
            ask(id, at: max(recording.begin, Date().addingTimeInterval(pause)))
        }
    }

    /// What is due, and what tvOS no longer has: swiping Nuvio away among the open apps ends all it does for it.
    private func checkRecordings() async {
        for item in items where item.isRecordingAhead {
            guard let recording = item.recording else { continue }
            if recording.isLive, recording.isOver {
                endRecording(item.id)
                continue
            }
            let isAsked = await !recordingSession(RecordingSession.stream(item.id)).allTasks.isEmpty
            var hasAlarm = true
            if recording.isLive { hasAlarm = await !recordingSession(RecordingSession.alarm(recording.alarms.count - 1, item.id)).allTasks.isEmpty }
            guard checks[item.id] == nil, items.contains(where: { $0.id == item.id && $0.isRecordingAhead }) else { continue }
            if !isAsked { ask(item.id, at: recording.begin) }
            if !hasAlarm { setAlarms(item.id) }
        }
    }

    nonisolated static func partName(_ id: String) -> String { "\(id)-\(UUID().uuidString.prefix(8)).ts" }

    // MARK: What tvOS reports

    fileprivate func progressed(_ id: String, received: Int64, total: Int64) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if items[index].state == .planned {
            items[index].state = .downloading
            save()
        }
        guard items[index].state == .downloading else { return }
        if let recording = items[index].recording, recording.isLive {
            guard checks[id] == nil else { return }
            // For an alarm that comes late.
            if recording.isOver { return endRecording(id) }
            let before = samples[id]?.bytes
            guard measure(id, received) else { return }
            // A new connection begins a new file.
            if before == nil || received < before! || recording.parts.isEmpty { keep(id, received: received) }
            items[index].received = max(received, RecordingFiles.measured(items[index].recording?.parts ?? []).reduce(0) { $0 + $1.size })
            items[index].problem = nil
            return
        }
        if samples[id] == nil, total > 0, !DownloadFiles.hasRoom(for: total - received, free: DownloadFiles.free()) {
            // Only the server knew how large it is.
            fail(id, Self.noRoom, resumeData: nil)
            cancelTasks(id)
            stopInApp(id)
            runInApp()
            return
        }
        guard measure(id, received) else { return }
        if items[index].inAppKind == nil { keepToLimit(id, received) }
        items[index].received = received
        if total > 0 { items[index].total = total }
    }

    /// Once a second is enough to look at.
    private func measure(_ id: String, _ bytes: Int64) -> Bool {
        let now = Date()
        if let last = samples[id] {
            let elapsed = now.timeIntervalSince(last.date)
            guard elapsed >= 1 else { return false }
            let speed = Double(max(0, bytes - last.bytes)) / elapsed
            // After a longer gap Nuvio was not running.
            speeds[id] = elapsed > 6 ? nil : speeds[id].map { $0 * 0.7 + speed * 0.3 } ?? speed
        }
        samples[id] = (now, bytes)
        return true
    }

    fileprivate func progressedToNAS(_ id: String, sent: Int64) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].state == .sending, measure(id, sent) else { return }
        items[index].sent = sent
    }

    enum NASUploadResolution: Equatable {
        case verifyWithHEAD
        case retryWithNewName
        case fail(String)
    }

    /// HTTP 412 means an unrelated file already exists at the target name; never verify
    /// it by size or treat it as a successful upload, which would delete the local copy.
    nonisolated static func nasUploadResolution(
        status: Int?,
        problem: String?,
        refusedCount: Int,
        maxRefusals: Int = 3
    ) -> NASUploadResolution {
        if status == 412 {
            return refusedCount < maxRefusals
                ? .retryWithNewName
                : .fail(problem ?? NASFolder.refusal(status: 412)!)
        }
        if let problem { return .fail(problem) }
        return .verifyWithHEAD
    }

    /// The NAS has answered. Only its own word on the size counts: some take half a file for a whole one.
    fileprivate func answered(_ id: String, status: Int?, problem: String?) {
        guard let item = items.first(where: { $0.id == id }), item.state == .sending else { return }
        // Nothing was sent yet when Nuvio was ended.
        guard let address = item.nas else { return upload(id) }
        switch Self.nasUploadResolution(status: status, problem: problem, refusedCount: refusedNames[id, default: 0]) {
        case .fail(let message):
            return sendingEnded(id, problem: message)
        case .retryWithNewName:
            refusedNames[id, default: 0] += 1
            refusedNASURLs[id, default: []].insert(address)
            return upload(id)
        case .verifyWithHEAD:
            checks[id] = Task {
                let found = await nas?.find(address)
                checks[id] = nil
                guard items.first(where: { $0.id == id })?.state == .sending else { return }
                if found == .file(size: item.received) {
                    sendingEnded(id, problem: nil)
                } else {
                    sendingEnded(id, problem: found == .noAnswer
                        ? NASFolder.refusal(status: nil)
                        : L10n.string("nas_error_incomplete", fallback: "The NAS doesn't have the whole file."))
                }
            }
        }
    }

    private func sendingEnded(_ id: String, problem: String?) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].state == .sending else { return }
        items[index].state = .done
        items[index].problem = problem
        items[index].sent = nil
        if problem != nil {
            items[index].nas = nil
        } else if nas?.deletesHere == true, let file = items[index].file {
            try? FileManager.default.removeItem(at: DownloadFiles.url(file))
            items[index].file = nil
        }
        forget(id)
        save()
        downloadLog.notice("NAS: \(problem ?? "has it", privacy: .public)")
        show(problem == nil
            ? L10n.format("nas_sent", fallback: "Saved to %1$@: %2$@", nas?.title ?? "", items[index].meta.name)
            : L10n.format("nas_failed", fallback: "Not saved to %1$@: %2$@", nas?.title ?? "", items[index].meta.name))
        tellPhones(items[index], problem == nil
            ? L10n.format("phone_notice_on_nas", fallback: "Saved to %@.", nas?.title ?? "NAS")
            : L10n.format("phone_notice_not_on_nas", fallback: "Couldn't be saved to %@. It is on the Apple TV.", nas?.title ?? "NAS"))
    }

    private func tellPhones(_ item: DownloadItem, _ what: String) {
        PhoneNotices.shared.tell(.downloads, name: [item.meta.name, item.episode.map { "S\($0.season)E\($0.episode)" }].compactMap { $0 }.joined(separator: " "), what)
    }

    fileprivate func arrived(_ id: String, file: String, size: Int64) {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            try? FileManager.default.removeItem(at: DownloadFiles.url(file))
            return
        }
        items[index].state = .done
        items[index].problem = nil
        items[index].file = file
        items[index].received = size
        items[index].total = size
        items[index].link = nil
        items[index].headers = [:]
        forget(id)
        save()
        downloadLog.notice("done: \(size / 1_048_576) MB")
        if items[index].recording != nil {
            closeRecording(items[index])
            show(L10n.format("recording_finished", fallback: "Recorded: %@", items[index].meta.name))
        } else {
            show(L10n.format("downloads_finished", fallback: "Downloaded: %@", items[index].meta.name))
        }
        // Of one that goes on to the NAS the phone hears when it is there.
        if items[index].toNAS == true {
            send(id)
            if items.first(where: { $0.id == id })?.state != .done { return }
        }
        tellPhones(items[index], items[index].recording == nil
            ? L10n.string("phone_notice_downloaded", fallback: "Downloaded to the Apple TV.")
            : L10n.string("phone_notice_recorded", fallback: "Recorded."))
    }

    fileprivate func fail(_ id: String, _ problem: String, resumeData: Data?, task: Int? = nil) {
        if let task, pausedTasks.remove(task) != nil { return }
        guard let item = items.first(where: { $0.id == id }), item.state == .downloading else { return }
        if let resumeData { try? resumeData.write(to: Self.partURL(id)) }
        failed(id, problem)
    }

    private func failed(_ id: String, _ problem: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if items[index].recording != nil { closeRecording(items[index]) }
        items[index].state = .failed
        items[index].problem = problem
        forget(id)
        save()
        show(items[index].recording == nil
            ? L10n.format("downloads_failed", fallback: "Download failed: %@", items[index].meta.name)
            : L10n.format("recording_failed", fallback: "Not recorded: %@", items[index].meta.name))
        tellPhones(items[index], items[index].recording == nil
            ? L10n.string("phone_notice_not_downloaded", fallback: "The download failed.")
            : L10n.string("phone_notice_not_recorded", fallback: "The recording failed."))
    }

    // MARK: Inside

    private static var noRoom: String {
        L10n.string("downloads_no_room", fallback: "Not enough free space on the Apple TV.")
    }

    private static func partURL(_ id: String) -> URL { DownloadFiles.url("\(id).part") }
    /// What Nuvio has of a file it downloads itself, and the folder a torrent is written to.
    private static func wholeURL(_ id: String) -> URL { DownloadFiles.url("\(id).partial") }
    private static func torrentURL(_ id: String) -> URL { DownloadFiles.url("\(id).torrent") }

    /// The one that downloads its link.
    private func session(of item: DownloadItem) -> URLSession { item.needsNuvio ? ownSession : session }

    private func cancelTasks(_ id: String) {
        for session in [session, ownSession] {
            session?.getAllTasks { tasks in tasks.filter { $0.taskDescription == id }.forEach { $0.cancel() } }
        }
    }

    /// Goes on from the part that is here, or begins with the file's address. Once at a time: it can
    /// be paused and started again while a source still looks for the address.
    private func begin(_ id: String) {
        guard beginning.insert(id).inserted else { return }
        started.insert(id)
        func wanted() -> Int? { items.firstIndex { $0.id == id && $0.state == .downloading } }
        Task {
            defer { beginning.remove(id) }
            await pausing[id]?.value
            guard let index = wanted(), let link = items[index].link.flatMap(URL.init(string:)) else { return }
            if items[index].inAppKind != nil { return runInApp() }
            if items[index].needsNuvio, !isInFront { return }
            let part = Self.partURL(id), task: URLSessionDownloadTask
            if let data = try? Data(contentsOf: part) {
                try? FileManager.default.removeItem(at: part)
                task = session(of: items[index]).downloadTask(withResumeData: data)
            } else {
                items[index].received = 0
                let url: URL
                do {
                    if let torrent = items[index].torrent {
                        let found = try await DownloadLink.address(of: torrent, episode: items[index].episode)
                        url = found.url
                        if let index = wanted() {
                            // Of the file itself: the source may have told the whole torrent's.
                            items[index].filename = found.filename ?? items[index].filename
                            items[index].total = found.size ?? items[index].total
                            save()
                        }
                    } else {
                        url = DownloadLink.isOwn(link) && !items[index].needsNuvio
                            ? try await DownloadLink.address(of: link, headers: items[index].headers) : link
                    }
                } catch let problem as DownloadLink.Problem where goesOnInApp(id, instead: problem) {
                    // After this one has ended.
                    Task { begin(id) }
                    return
                } catch {
                    return fail(id, (error as? DownloadLink.Problem)?.text ?? error.localizedDescription, resumeData: nil)
                }
                guard let index = wanted() else { return }
                var request = URLRequest(url: url)
                for (name, value) in items[index].headers { request.setValue(value, forHTTPHeaderField: name) }
                task = session(of: items[index]).downloadTask(with: request)
                if items[index].total > 0 { task.countOfBytesClientExpectsToReceive = items[index].total }
            }
            task.taskDescription = id
            task.limit(to: told(id))
            task.resume()
            shareLimit()
        }
    }

    // MARK: What Nuvio downloads itself

    private static func startedInApp(_ item: DownloadItem) -> String {
        item.inAppKind == nil
            ? L10n.format("downloads_added_in_app", fallback: "Downloading %@ while Nuvio is open", item.meta.name)
            : L10n.format("downloads_added_in_parts", fallback: "Downloading %@, in parts while the Apple TV sleeps", item.meta.name)
    }

    /// Whether Nuvio can do what tvOS can't: read what its own server passes on, or, as playback
    /// does, get a torrent from other people when debrid doesn't have it.
    private func goesOnInApp(_ id: String, instead problem: DownloadLink.Problem) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        switch problem {
        case .served: break
        case .notCached, .debridBusy, .debridFailed, .debridUnauthorized:
            guard items[index].torrent != nil, TorrentSettings.isEnabled() else { return false }
        case .playlist, .refused: return false
        }
        items[index].inApp = true
        save()
        show(Self.startedInApp(items[index]))
        return true
    }

    /// Stops with Nuvio, goes on with it, and leaves the line to a film of the same kind that plays.
    private func followNuvio() {
        let center = NotificationCenter.default
        center.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in self?.leftFront() }.store(in: &observers)
        center.publisher(for: UIApplication.didBecomeActiveNotification).sink { [weak self] _ in self?.cameToFront() }.store(in: &observers)
        UsenetEngineManager.shared.$isBusy.combineLatest(TorrentEngineManager.shared.$isStreaming, TorrentEngineManager.shared.$beside)
            .dropFirst()
            // One episode after another: not in between.
            .debounce(for: .seconds(3), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.runInApp() }
            .store(in: &observers)
        if UIApplication.shared.applicationState == .active { cameToFront() }
    }

    private func cameToFront() {
        guard !isInFront else { return }
        isInFront = true
        for item in items where item.needsNuvio && item.inAppKind == nil && item.state == .downloading { begin(item.id) }
        runInApp()
    }

    /// tvOS leaves Nuvio about half a minute, enough to put away what is here.
    private func leftFront() {
        guard isInFront else { return }
        isInFront = false
        stopWhatMayNotRun()
        SleepDownloads.ask()
    }

    /// Something that tvOS may wake Nuvio for.
    var hasWorkForSleep: Bool { items.contains(where: \.goesOnInSleep) }

    func wokeInSleep() {
        isWoken = true
        runInApp()
    }

    /// Ends once all is put away.
    func sleepsAgain() async {
        isWoken = false
        await stopWhatMayNotRun()?.value
        await PhoneNotices.shared.settle()
    }

    private func mayRun(_ item: DownloadItem) -> Bool { item.mayRun(isInFront: isInFront, isWoken: isWoken) }

    @discardableResult
    private func stopWhatMayNotRun() -> Task<Void, Never>? {
        shareLimit()
        let running = items.filter { $0.state == .downloading && !mayRun($0) }
        guard !running.isEmpty else { return nil }
        var time = UIBackgroundTaskIdentifier.invalid
        func end() {
            UIApplication.shared.endBackgroundTask(time)
            time = .invalid
        }
        time = UIApplication.shared.beginBackgroundTask { end() }
        return Task {
            running.forEach { forget($0.id) }
            for stopping in running.map(putAway) { await stopping.value }
            save()
            end()
        }
    }

    /// Before a film of the kind plays: the account's connections are the film's.
    func makeWay(for kind: InAppDownload.Kind) async {
        for item in items where item.inAppKind == kind { stopInApp(item.id) }
        runInApp()
        await ending[kind]?.value
    }

    @discardableResult
    private func stopInApp(_ id: String) -> Task<Void, Never>? {
        guard let run = inApp.removeValue(forKey: id) else { return nil }
        run.task.cancel()
        ending[run.kind] = run.task
        return run.task
    }

    /// Starts what can go on: one of a kind at a time, the oldest first.
    private func runInApp() {
        var busy: Set<InAppDownload.Kind> = [], reasons: [String: String] = [:]
        if UsenetEngineManager.shared.isBusy { busy.insert(.usenet) }
        if TorrentEngineManager.shared.isBusy { busy.insert(.torrent) }
        let isPlaying = busy
        for item in items { if let kind = item.inAppKind, inApp[item.id] != nil { busy.insert(kind) } }
        for item in items.reversed() where item.state == .downloading && inApp[item.id] == nil {
            guard let kind = item.inAppKind else { continue }
            if busy.contains(kind) {
                reasons[item.id] = isPlaying.contains(kind)
                    ? L10n.string("downloads_waits_playing", fallback: "Goes on after the video that is playing")
                    : L10n.string("downloads_waits_turn", fallback: "Waits for the download before it")
            } else if mayRun(item) {
                busy.insert(kind)
                run(item, kind)
            }
        }
        if holdups != reasons { holdups = reasons }
        shareLimit()
    }

    private func run(_ item: DownloadItem, _ kind: InAppDownload.Kind) {
        let id = item.id, pace = DownloadPace(), before = ending[kind]
        let progress: InAppDownload.Progress = { [weak self] received, total in
            Task { @MainActor in self?.progressed(id, received: received, total: total) }
        }
        let task = Task { [weak self] in
            await before?.value
            await pace.set(self?.share ?? 0)
            do {
                try Task.checkCancellation()
                let file: InAppDownload.File, name: String
                switch kind {
                case .usenet:
                    guard let spec = item.link.flatMap(URL.init(string:)).flatMap(UsenetStreamSpec.init(url:)) else { return }
                    file = try await InAppDownload.usenet(spec, into: Self.wholeURL(id), expecting: item.total, pace: pace, progress: progress)
                    name = "\(id).\(DownloadFiles.fileExtension(names: [file.name, item.filename], mimeType: nil))"
                    try? FileManager.default.removeItem(at: DownloadFiles.url(name))
                    try FileManager.default.moveItem(at: Self.wholeURL(id), to: DownloadFiles.url(name))
                case .torrent:
                    guard let torrent = item.torrent else { return }
                    name = "\(id).\(DownloadFiles.fileExtension(names: [item.filename], mimeType: nil))"
                    file = try await InAppDownload.torrent(
                        torrent, in: Self.torrentURL(id), resume: Self.partURL(id), to: DownloadFiles.url(name), pace: pace, progress: progress
                    )
                }
                self?.endedInApp(id, name, file)
            } catch {
                // Else it was taken back: by the viewer, or until Nuvio may go on.
                if !Task.isCancelled { self?.endedInApp(id, error) }
            }
        }
        inApp[id] = (kind, task, pace)
    }

    private func endedInApp(_ id: String, _ name: String, _ file: InAppDownload.File) {
        // Paused and started again in the moment it ended: nothing is left to do.
        inApp.removeValue(forKey: id)?.task.cancel()
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].filename = items[index].filename ?? file.name }
        arrived(id, file: name, size: file.size)
        runInApp()
    }

    private func endedInApp(_ id: String, _ error: Error) {
        inApp[id] = nil
        fail(id, error.localizedDescription, resumeData: nil)
        runInApp()
    }

    // MARK: The speed limit

    /// What each of the running downloads may take of it. A recording is left alone: it has to keep
    /// up with its programme.
    private var share: Int64 {
        let running = items.filter {
            $0.state == .downloading && $0.recording == nil && holdups[$0.id] == nil && mayRun($0)
        }
        return speedLimit > 0 ? max(1, speedLimit / Int64(max(1, running.count))) : 0
    }

    private func shareLimit() {
        let share = share, told = Dictionary(uniqueKeysWithValues: items.map { ($0.id, told($0.id)) })
        for session in [session, ownSession] {
            session?.getAllTasks { tasks in
                for case let task as URLSessionDownloadTask in tasks { task.limit(to: told[task.taskDescription ?? ""] ?? share) }
            }
        }
        for run in inApp.values { Task { await run.pace.set(share) } }
    }

    private func told(_ id: String) -> Int64 {
        let share = share
        return share > 0 ? max(1, Int64(Double(share) * (factors[id] ?? lastFactor))) : 0
    }

    /// tvOS lets through more than it is told: 3.4 MB/s for 2, 8 for 5. So it is told less, by what
    /// really comes. That stays when Nuvio is closed, and is where the next download begins.
    private func keepToLimit(_ id: String, _ bytes: Int64) {
        let share = share, now = Date()
        guard share > 0 else { return windows[id] = nil }
        // A long gap means the Apple TV slept.
        guard let window = windows[id], window.share == share, now.timeIntervalSince(window.date) < 15 else {
            return windows[id] = (now, bytes, share)
        }
        let elapsed = now.timeIntervalSince(window.date)
        guard elapsed >= 10 else { return }
        windows[id] = (now, bytes, share)
        let factor = factors[id] ?? lastFactor
        let new = Self.factor(after: factor, speed: Double(bytes - window.bytes) / elapsed, limit: Double(share))
        guard abs(new - factor) > 0.02 else { return }
        factors[id] = new
        lastFactor = new
        shareLimit()
    }

    /// Never more than the limit itself: a source that is slow by itself needs none. Half the way at
    /// a time, as tvOS lets the bytes through in gusts.
    nonisolated static func factor(after factor: Double, speed: Double, limit: Double) -> Double {
        min(1, max(0.2, factor * (limit / max(1, speed)).squareRoot()))
    }

    /// What is free once the running downloads are here.
    private var freeForNew: Int64 { DownloadFiles.free() - items.reduce(0) { $0 + ($1.state == .downloading || $1.state == .paused || $1.state == .planned ? $1.ahead : 0) } }

    private func forget(_ id: String) {
        samples[id] = nil
        speeds[id] = nil
        factors[id] = nil
        windows[id] = nil
        refusedNames[id] = nil
        refusedNASURLs[id] = nil
        shareLimit()
    }

    private func markStopped(except running: Set<String>) {
        // tvOS may have deleted the list, not what it was downloading for it.
        for id in running where !items.contains(where: { $0.id == id }) { cancelTasks(id) }
        for item in items where item.state == .downloading && item.recording == nil && !item.needsNuvio
            && !running.contains(item.id) && !started.contains(item.id) {
            fail(item.id, L10n.string("downloads_stopped", fallback: "The download was stopped."), resumeData: nil)
        }
        // Its answer may have come while Nuvio had no time left: the NAS knows.
        for item in items where item.state == .sending && !running.contains(item.id) && !started.contains(item.id) && checks[item.id] == nil {
            answered(item.id, status: nil, problem: nil)
        }
    }

    /// Files nothing in the list belongs to, such as after tvOS deleted the list alone.
    private func removeStrays() {
        let known = Set(items.compactMap(\.file) + items.map { "\($0.id).part" } + [Self.listURL.lastPathComponent])
        for name in (try? FileManager.default.contentsOfDirectory(atPath: DownloadFiles.folder.path)) ?? [] where !known.contains(name) {
            // A file that came while Nuvio was starting carries the id of its item.
            if items.contains(where: { name.hasPrefix($0.id) }) { continue }
            try? FileManager.default.removeItem(at: DownloadFiles.url(name))
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: DownloadFiles.folder, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(items) else { return }
        NotificationCenter.default.post(name: Self.changed, object: nil)
        do { try data.write(to: Self.listURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) } catch {
            downloadLog.error("the list was not saved: \(error.localizedDescription, privacy: .public)")
        }
    }
}

private extension URLSessionTask {
    /// tvOS keeps to it by itself, also while Nuvio is closed. There is no public way to say so:
    /// on a tvOS that doesn't know this one, the download goes as fast as it can.
    func limit(to bytesPerSecond: Int64) {
        guard responds(to: NSSelectorFromString("set_bytesPerSecondLimit:")),
              (value(forKey: "_bytesPerSecondLimit") as? NSNumber)?.int64Value != bytesPerSecond else { return }
        setValue(NSNumber(value: bytesPerSecond), forKey: "_bytesPerSecondLimit")
    }
}

/// Hears from tvOS on its own queue. A finished file has to be moved before the call returns.
private final class DownloadReceiver: NSObject, URLSessionDownloadDelegate, URLSessionDataDelegate, @unchecked Sendable {
    /// Set once, before the session exists.
    weak var manager: DownloadManager?

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard let id = downloadTask.taskDescription, !RecordingSession.isAlarm(session.configuration.identifier) else { return }
        // An error page is not the film's progress.
        if let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) { return }
        Task { @MainActor [manager] in
            manager?.progressed(id, received: totalBytesWritten, total: max(0, totalBytesExpectedToWrite))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        if RecordingSession.isAlarm(session.configuration.identifier) { return }
        let response = downloadTask.response
        let size = ((try? FileManager.default.attributesOfItem(atPath: location.path))?[.size] as? NSNumber)?.int64Value ?? 0
        let isRecording = RecordingSession.isStream(session.configuration.identifier)
        if let refusal = DownloadFiles.refusal(status: (response as? HTTPURLResponse)?.statusCode, mimeType: response?.mimeType, size: size) {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            Task { @MainActor [manager] in
                guard isRecording else {
                    manager?.fail(id, refusal, resumeData: nil)
                    return
                }
                manager?.recordingEnded(id, nil, problem: (200..<300).contains(status)
                    ? L10n.string("recording_error_not_video", fallback: "The provider did not send any video.")
                    : L10n.format("recording_error_status", fallback: "The provider refused it (error %d).", status))
            }
            return
        }
        let kind = DownloadFiles.fileExtension(
            names: [response?.suggestedFilename, response?.url?.lastPathComponent, downloadTask.originalRequest?.url?.lastPathComponent],
            mimeType: response?.mimeType
        )
        let name = isRecording ? DownloadManager.partName(id) : "\(id).\(kind)", target = DownloadFiles.url(name)
        do {
            try FileManager.default.createDirectory(at: DownloadFiles.folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: location, to: target)
            Task { @MainActor [manager] in
                if isRecording {
                    manager?.recordingEnded(id, size > 0 ? Recording.Part(file: name, size: size) : nil, problem: nil)
                } else {
                    manager?.arrived(id, file: name, size: size)
                }
            }
        } catch {
            let problem = error.localizedDescription
            Task { @MainActor [manager] in
                if isRecording { manager?.recordingEnded(id, nil, problem: problem) } else { manager?.fail(id, problem, resumeData: nil) }
            }
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        guard task is URLSessionUploadTask, let id = task.taskDescription else { return }
        Task { @MainActor [manager] in manager?.progressedToNAS(id, sent: totalBytesSent) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription else { return }
        if RecordingSession.isAlarm(session.configuration.identifier) {
            // Any answer will do, also none. Not when it was taken back.
            if (error as? URLError)?.code != .cancelled { Task { @MainActor [manager] in manager?.alarmRang(id) } }
            return
        }
        if task is URLSessionUploadTask {
            let status = (task.response as? HTTPURLResponse)?.statusCode
            let problem = error.map(NASFolder.refusal(error:)) ?? NASFolder.refusal(status: status)
            Task { @MainActor [manager] in manager?.answered(id, status: status, problem: problem) }
            return
        }
        guard let error else { return }
        let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let problem = error.localizedDescription
        if RecordingSession.isStream(session.configuration.identifier) {
            let cancelled = (error as? URLError)?.code == .cancelled
            Task { @MainActor [manager] in manager?.recordingEnded(id, nil, problem: problem, cancelled: cancelled) }
            return
        }
        // Cancelled by the viewer: the item is gone by now, and nothing is left to say.
        Task { @MainActor [manager] in manager?.fail(id, problem, resumeData: resumeData, task: task.taskIdentifier) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        // After the calls above: they reach the main actor in this order.
        let identifier = session.configuration.identifier ?? ""
        Task { @MainActor [manager] in manager?.eventsDelivered(identifier) }
    }
}
