import CryptoKit
import Foundation
import UIKit

/// CloudStream plugins on Apple TV (CS3Bridge): SkyStream's CloudStream engine in an OpenJDK
/// Zero VM. The VM's code ships in the app (Vendor/OpenJDKRuntime); its Java class library
/// and the engine (the "runtime") are downloaded the first time someone turns a CloudStream
/// plugin on, so Nuvio stays small for everyone else.
///
/// tvOS gives apps no lasting storage outside Caches, which the system may empty while Nuvio
/// isn't running: the runtime and the converted plugins come back by themselves (downloaded
/// and converted again) the next time a plugin is needed.
@MainActor
final class CS3Runtime: ObservableObject {
    static let shared = CS3Runtime()

    /// The runtime this build uses: a release of david325345/NuvioTVOS ("CS3Bridge runtime
    /// for Nuvio", which prints these values). The VM in Vendor/OpenJDKRuntime is the same
    /// VM build, from the release that first had it (r1).
    enum Release {
        static let tag = "cs3-runtime-r4"
        static let url = URL(string: "https://github.com/david325345/NuvioTVOS/releases/download/cs3-runtime-r4/cs3-runtime.zip")!
        static let sha256 = "4f0d28ed183bfbf344e26fa4ecc505a206ef5f61d636c3c00ec19e2be871a7de"
        static let size: Int64 = 38_561_297
    }

    enum InstallState: Equatable {
        case missing
        case downloading(received: Int64, total: Int64)
        case unpacking
        case ready
        case failed(String)
    }

    /// What the full-screen overlay shows while Nuvio waits for CS3Bridge (a download, a
    /// plugin's conversion): nothing else happens meanwhile.
    struct Activity: Equatable {
        var title: String
        var detail: String
        var progress: Double?
        var startedAt: Date
        /// An extension being turned on: the overlay offers Cancel.
        var cancellable = false
    }

    /// An extension being turned on (`CS3Plugins.prepare`): its overlay shows from the start
    /// (half a second in, so one converted earlier doesn't flash it), with what happens now.
    private struct Preparing {
        let name: String
        let path: String
        let startedAt: Date
        var detail: String
        var shown = false
        let onCancel: @MainActor () -> Void
    }

    private var preparing: Preparing?

    /// Links calls under way, by their key: what they found so far (`linksFound` events), the
    /// video count their search began at (`CS3Work`), and who shows them.
    private struct LinkWatcher {
        let generation: Int?
        var found: [[String: Any]] = []
        let onLinks: @MainActor ([[String: Any]]) -> Void
    }

    private var linkWatchers: [String: LinkWatcher] = [:]

    /// Engine calls running that can be stopped (the engine's cancelCall, or cancelLinks for a
    /// links call): by their key, with what they are for (`CS3Work.purpose`).
    private struct Stoppable {
        let method: String
        let purpose: CS3Work.Purpose?
    }

    private var stoppable: [String: Stoppable] = [:]
    /// Conversions cancelled on the overlay: the engine finishes them without it.
    private var cancelledPaths: Set<String> = []

    @Published private(set) var installState: InstallState
    @Published private(set) var activity: Activity? = nil
    /// Counts the videos started: CloudStream work begun before the latest one stops at its
    /// next step (`CS3Work`).
    private(set) var playbackGeneration = 0
    /// The player is on screen: stream searches stopped for it wait until it closes.
    private(set) var isPlaying = false

    private var engine: CS3Engine?
    private var web: CS3WebHost?
    private var nextID = 0
    private var installTask: Task<Void, Error>?
    /// Plugin files being loaded, by path: the names conversion progress shows.
    private var fileNames: [String: String] = [:]
    private var lastProgressLog: Double = 0
    nonisolated private static let removeKey = "cs3.runtime.removeOnLaunch"

    private init() {
        if UserDefaults.standard.bool(forKey: Self.removeKey) {
            UserDefaults.standard.removeObject(forKey: Self.removeKey)
            try? FileManager.default.removeItem(at: Self.root)
        }
        installState = Self.isInstalledOnDisk ? .ready : .missing
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in CS3Runtime.shared.releaseMemory(reason: "a memory warning") }
        }
    }

    // MARK: - Folders

    nonisolated static var root: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CS3Bridge", isDirectory: true)
    }

    nonisolated static var runtimeFolder: URL { root.appendingPathComponent("runtime-\(Release.tag)", isDirectory: true) }
    nonisolated static var javaHome: URL { runtimeFolder.appendingPathComponent("java", isDirectory: true) }
    nonisolated static var engineFolder: URL { runtimeFolder.appendingPathComponent("engine", isDirectory: true) }
    /// The engine's own data: converted plugins, the plugins' settings.
    nonisolated static var dataFolder: URL { root.appendingPathComponent("data", isDirectory: true) }
    /// The downloaded .cs3 files.
    nonisolated static var pluginsFolder: URL { root.appendingPathComponent("plugins", isDirectory: true) }
    nonisolated static var markerFile: URL { runtimeFolder.appendingPathComponent("installed.json") }

    nonisolated static var isInstalledOnDisk: Bool {
        let files = FileManager.default
        guard files.fileExists(atPath: markerFile.path),
              files.fileExists(atPath: javaHome.appendingPathComponent("lib/modules").path),
              let jars = try? files.contentsOfDirectory(atPath: engineFolder.path) else { return false }
        return jars.contains { $0.hasSuffix(".jar") }
    }

    var isReady: Bool { installState == .ready }

    /// Whether the VM runs (it can't be stopped again while Nuvio runs).
    var engineRunning: Bool { engine?.started == true }

    // MARK: - Installing

    /// Downloads and unpacks the runtime unless it is there. Shows the overlay meanwhile.
    func install() async throws {
        if Self.isInstalledOnDisk {
            installState = .ready
            return
        }
        if let installTask {
            try await installTask.value
            return
        }
        let task = Task { @MainActor in try await self.performInstall() }
        installTask = task
        defer { installTask = nil }
        do {
            try await task.value
        } catch {
            installState = .failed(error.localizedDescription)
            activity = nil
            log("runtime: \(error.localizedDescription)")
            throw error
        }
    }

    private func performInstall() async throws {
        log("runtime: downloading \(Release.url.absoluteString)")
        let expected = Release.size
        installState = .downloading(received: 0, total: expected)
        activity = Activity(
            title: L10n.string("cs3_runtime_downloading", fallback: "Downloading CloudStream support"),
            detail: L10n.string("cs3_runtime_downloading_detail", fallback: "Once: the Java runtime and the engine that run CloudStream plugins"),
            progress: 0,
            startedAt: Date()
        )
        try FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        let zip = Self.root.appendingPathComponent("cs3-runtime-download.zip")
        let file = try await CS3Download.file(from: Release.url, to: zip) { received, total in
            Task { @MainActor in
                let size = total > 0 ? total : expected
                CS3Runtime.shared.downloadProgressed(received: received, total: size)
            }
        }
        installState = .unpacking
        activity = Activity(
            title: L10n.string("cs3_runtime_installing", fallback: "Installing CloudStream support"),
            detail: L10n.string("cs3_runtime_installing_detail", fallback: "Unpacking the Java runtime and the engine"),
            progress: nil,
            startedAt: Date()
        )
        let target = Self.runtimeFolder
        let root = Self.root
        try await Task.detached(priority: .userInitiated) {
            try CS3RuntimeInstaller.install(zip: file, into: target, root: root, sha256: Release.sha256, size: Release.size)
        }.value
        installState = .ready
        activity = nil
        log("runtime: ready (\(Release.tag))")
        // An extension being turned on waited for the runtime: its overlay again.
        if preparing != nil {
            preparingStage(path: preparing?.path ?? "", L10n.string("cs3_preparing_engine", fallback: "Starting CloudStream and reading the plugin…"))
        }
    }

    // MARK: - Turning an extension on

    func beginPreparing(name: String, path: String, onCancel: @escaping @MainActor () -> Void) {
        cancelledPaths.remove(path)
        preparing = Preparing(
            name: name,
            path: path,
            startedAt: Date(),
            detail: L10n.string("cs3_preparing_start", fallback: "Getting the plugin ready…"),
            onCancel: onCancel
        )
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard var current = self.preparing, current.path == path, !current.shown,
                  self.activity == nil || self.activity?.cancellable == true else { return }
            current.shown = true
            self.preparing = current
            self.showPreparing()
        }
    }

    /// What turning the extension on does now (its download, the engine's start); nothing
    /// for another file.
    func preparingStage(path: String, _ detail: String) {
        guard var current = preparing, current.path == path else { return }
        current.detail = detail
        preparing = current
        if current.shown { showPreparing() }
    }

    func endPreparing(path: String) {
        guard preparing?.path == path else { return }
        preparing = nil
        if activity?.cancellable == true { activity = nil }
    }

    /// Cancel on the overlay: the extension is turned off again. A conversion already in the
    /// engine can't be stopped: it finishes without the overlay, and is kept for next time.
    func cancelPreparing() {
        guard let current = preparing else { return }
        preparing = nil
        cancelledPaths.insert(current.path)
        activity = nil
        log("\(current.name): turned off while being prepared")
        current.onCancel()
    }

    private func showPreparing(progress: Double? = nil) {
        guard let current = preparing else { return }
        activity = Activity(
            title: L10n.format("cs3_converting_title", fallback: "Preparing %@ for Apple TV", current.name),
            detail: current.detail,
            progress: progress,
            startedAt: current.startedAt,
            cancellable: true
        )
    }

    private func downloadProgressed(received: Int64, total: Int64) {
        guard case .downloading = installState else { return }
        installState = .downloading(received: received, total: total)
        guard var current = activity else { return }
        current.progress = total > 0 ? min(1, Double(received) / Double(total)) : nil
        current.detail = String(format: "%.0f / %.0f MB", Double(received) / 1_048_576, Double(max(total, received)) / 1_048_576)
        activity = current
    }

    /// Removes the runtime, the converted plugins and the downloaded plugin files. While the
    /// VM runs it uses them: they go when Nuvio starts the next time.
    /// - Returns: false when the removal waits for the next start.
    @discardableResult
    func remove() -> Bool {
        if engineRunning {
            UserDefaults.standard.set(true, forKey: Self.removeKey)
            log("runtime: removed when Nuvio starts the next time (the engine runs)")
            return false
        }
        try? FileManager.default.removeItem(at: Self.root)
        installState = .missing
        log("runtime: removed")
        return true
    }

    // MARK: - The engine

    private func ensureEngine() throws -> CS3Engine {
        if let engine { return engine }
        guard Self.isInstalledOnDisk else {
            throw CS3Error(L10n.string("cs3_runtime_missing", fallback: "CloudStream support is not downloaded."))
        }
        try FileManager.default.createDirectory(at: Self.dataFolder, withIntermediateDirectories: true)
        let engine = CS3Engine(javaHome: Self.javaHome.path, engineDir: Self.engineFolder.path, dataDir: Self.dataFolder.path)
        let web = CS3WebHost(engine: engine)
        web.log = { line in CS3Log.shared.add("web: \(line)") }
        engine.onEvent = { event in
            Task { @MainActor in CS3Runtime.shared.handleEvent(event) }
        }
        if let problem = web.loadWebKit() {
            log("browser: \(problem)")
        } else {
            log("browser: \(web.webKitInfo)")
        }
        self.engine = engine
        self.web = web
        log("engine: starting the VM")
        return engine
    }

    /// One engine call (``CS3Engine``'s JSON protocol), given up on after `timeout` seconds
    /// (the engine may still finish it). Installs the runtime first when it isn't there.
    func call(_ method: String, _ params: [String: Any] = [:], timeout: TimeInterval) async throws -> [String: Any] {
        if !Self.isInstalledOnDisk {
            try await install()
        }
        let engine = try ensureEngine()
        // A search, main page or details call gets a key, and a links call has its progress key:
        // the engine stops it when the task waiting for it is cancelled, or the screen that asked
        // for it goes (`stop(_:)`).
        var params = params
        let key: String?
        if Self.keyedMethods.contains(method) {
            let made = UUID().uuidString
            params["key"] = made
            key = made
        } else if method == "loadLinks" {
            key = params["progress"] as? String
        } else {
            key = nil
        }
        if let key {
            // One nobody waits for any more isn't begun.
            try Task.checkCancellation()
            stoppable[key] = Stoppable(method: method, purpose: CS3Work.purpose)
        }
        defer { if let key { stoppable[key] = nil } }
        nextID += 1
        let request: [String: Any] = ["id": nextID, "method": method, "params": params]
        let data = try JSONSerialization.data(withJSONObject: request)
        guard let body = String(data: data, encoding: .utf8) else { throw CS3Error("\(method): the request is not text") }
        let answer = CS3PendingAnswer()
        func sent() async throws -> String {
            try await withCheckedThrowingContinuation { continuation in
                guard answer.wait(continuation) else { return }
                engine.send(body) { response in
                    answer.finish(.success(response))
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                    answer.finish(.failure(CS3Error("\(method): no answer in \(Int(timeout)) s")))
                }
            }
        }
        let raw: String
        if let key {
            raw = try await withTaskCancellationHandler {
                try await sent()
            } onCancel: {
                // Nobody waits for it now: answered at once, and the engine stops the extension's work.
                answer.finish(.failure(CancellationError()))
                Task { @MainActor in CS3Runtime.shared.stopCall(key, method: method) }
            }
        } else {
            // The rest (loading, unloading, settings screens) is answered as it is.
            raw = try await sent()
        }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else {
            throw CS3Error("\(method): not JSON: \(raw.prefix(200))")
        }
        if let error = object["error"] as? [String: Any] {
            let type = (error["type"] as? String) ?? "Error"
            let message = (error["message"] as? String) ?? ""
            // Stopped (`stop(_:)`): as a cancelled task, not an extension's failure.
            if type.hasSuffix("CallCancelled") { throw CancellationError() }
            throw CS3Error("\(type): \(message)", type: type)
        }
        if let result = object["result"] as? [String: Any] { return result }
        return ["value": object["result"] ?? NSNull()]
    }

    /// The engine calls that take a key, for cancelCall (runtime r4 on).
    private static let keyedMethods: Set<String> = ["search", "mainPage", "load"]

    /// Stops the running engine calls made for [purposes] (a screen that asked for them went):
    /// how many there were.
    @discardableResult
    func stop(_ purposes: Set<CS3Work.Purpose.Kind>, except keep: ((CS3Work.Purpose) -> Bool)? = nil) -> Int {
        let keys = stoppable.compactMap { entry -> String? in
            guard let purpose = entry.value.purpose, purposes.contains(purpose.kind), keep?(purpose) != true else { return nil }
            return entry.key
        }
        for key in keys {
            if let call = stoppable[key] { stopCall(key, method: call.method) }
        }
        if !keys.isEmpty { log("stopped \(keys.count) call\(keys.count == 1 ? "" : "s") nobody waits for now") }
        return keys.count
    }

    private func stopCall(_ key: String, method: String) {
        guard engineRunning else { return }
        let stopMethod = method == "loadLinks" ? "cancelLinks" : "cancelCall"
        Task { @MainActor in
            _ = try? await self.call(stopMethod, ["key": key], timeout: 10)
        }
    }

    /// The name conversion progress shows for a plugin file.
    func noteFile(_ path: String, name: String) {
        fileNames[path] = name
    }

    /// The extension's name for its file, once it has been loaded.
    func fileName(_ path: String) -> String? {
        fileNames[path]
    }

    // MARK: - Events

    private func handleEvent(_ raw: String) {
        guard let event = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else {
            log("event: \(raw.prefix(200))")
            return
        }
        let kind = event["event"] as? String
        if kind == "convertProgress" {
            converting(event)
            return
        }
        if kind == "linksFound" {
            let links = (event["links"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
            if let key = event["key"] as? String, var watcher = linkWatchers[key], !links.isEmpty {
                watcher.found += links
                linkWatchers[key] = watcher
                watcher.onLinks(watcher.found)
            }
            return
        }
        // Extension screens (a plugin's own settings) and what extensions show or say on them.
        if CS3Screens.shared.handle(event) { return }
        if web?.handleEvent(event) == true {
            log("web: \(event["op"] ?? "solve") \(String(describing: event["url"] ?? "").prefix(140))")
            return
        }
        log("event: \(raw.prefix(300))")
    }

    /// The engine's report on a plugin's conversion (DEX to Java classes): the overlay and,
    /// every 10 s, the log.
    private func converting(_ event: [String: Any]) {
        let done = (event["done"] as? NSNumber)?.intValue ?? 0
        let total = (event["total"] as? NSNumber)?.intValue ?? 0
        let seconds = ((event["ms"] as? NSNumber)?.doubleValue ?? 0) / 1000
        let stage = event["stage"] as? String ?? ""
        let path = event["file"] as? String ?? ""
        let name = fileNames[path] ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let cancelled = cancelledPaths.contains(path)
        let mine = preparing?.path == path
        if stage == "done" {
            log(String(format: "%@: converted %ld classes in %.1f s", name, total, seconds))
            if cancelled {
                cancelledPaths.remove(path)
            } else if mine {
                preparingStage(path: path, L10n.string("cs3_preparing_loading", fallback: "Loading the converted plugin…"))
            } else {
                activity = nil
            }
            return
        }
        if stage == "read" { lastProgressLog = 0 }
        if stage == "read" || seconds - lastProgressLog >= 10 {
            lastProgressLog = seconds
            log("\(name): converting, \(done) / \(total) classes after \(Int(seconds)) s")
        }
        // Cancelled: the engine goes on, without the overlay.
        if cancelled { return }
        let detail = L10n.format(
            "cs3_converting_detail",
            fallback: "Converting %ld of %ld parts. This happens once for each version of the plugin.",
            done, total
        )
        let progress = total > 0 ? Double(done) / Double(total) : nil
        if mine, var current = preparing {
            current.detail = detail
            current.shown = true
            preparing = current
            showPreparing(progress: progress)
            return
        }
        activity = Activity(
            title: L10n.format("cs3_converting_title", fallback: "Preparing %@ for Apple TV", name),
            detail: detail,
            progress: progress,
            startedAt: Date().addingTimeInterval(-seconds)
        )
    }

    // MARK: - Memory

    /// Before playback: the plugins are unloaded and the VM gives back what it can. The
    /// converted plugins stay, so the next search loads them in a moment. Searches and
    /// catalogs still running stop at their next step instead of loading their plugin again
    /// and going on beside the video.
    func releaseMemoryForPlayback() {
        playbackGeneration += 1
        isPlaying = true
        guard engineRunning else { return }
        // Links calls of searches begun before the video stop now, not when they end.
        let generation = playbackGeneration
        let stale = linkWatchers.filter { ($0.value.generation ?? generation) < generation }.map { $0.key }
        if !stale.isEmpty {
            log("links: \(stale.count) call\(stale.count == 1 ? "" : "s") stopped as a video started")
            Task { @MainActor in
                for key in stale {
                    _ = try? await self.call("cancelLinks", ["key": key], timeout: 10)
                }
            }
        }
        releaseMemory(reason: "playback")
    }

    // MARK: - Links as they come

    /// A links call with this key began: `onLinks` gets all it found so far at each
    /// `linksFound` event.
    func watchLinks(_ key: String, generation: Int?, onLinks: @escaping @MainActor ([[String: Any]]) -> Void) {
        linkWatchers[key] = LinkWatcher(generation: generation, onLinks: onLinks)
    }

    func endWatchingLinks(_ key: String) {
        linkWatchers[key] = nil
    }

    /// The player closed: stream searches stopped for it run again.
    func playbackEnded() {
        isPlaying = false
    }

    func releaseMemory(reason: String) {
        guard engineRunning else { return }
        Task { @MainActor in
            let count = await CS3Plugins.shared.unloadAll()
            self.engine?.collectGarbage()
            self.log("memory: released for \(reason) (\(count) plugin\(count == 1 ? "" : "s") unloaded, \(CS3MemoryUsedMB()) MB used)")
        }
    }

    // MARK: - Log

    func log(_ line: String) {
        CS3Log.shared.add(line)
    }

    /// The runtime's state as a line, for Settings and the setup page.
    var statusText: String {
        switch installState {
        case .missing:
            return L10n.string("cs3_runtime_state_missing", fallback: "Not downloaded")
        case .downloading(let received, let total):
            let percent = total > 0 ? Int(Double(received) / Double(total) * 100) : 0
            return L10n.format("cs3_runtime_state_downloading", fallback: "Downloading… %ld %%", percent)
        case .unpacking:
            return L10n.string("cs3_runtime_state_unpacking", fallback: "Installing…")
        case .ready:
            return engineRunning
                ? L10n.format("cs3_runtime_state_running", fallback: "Ready · running, %ld MB used by Nuvio", CS3MemoryUsedMB())
                : L10n.string("cs3_runtime_state_ready", fallback: "Ready")
        case .failed(let message):
            return "✕ " + message
        }
    }
}

// MARK: - Errors, log

struct CS3Error: LocalizedError, Equatable {
    let message: String
    /// The engine's error type (a Java exception's name), when it gave one.
    var type: String?

    init(_ message: String, type: String? = nil) {
        self.message = message
        self.type = type
    }

    var errorDescription: String? { message }
}

/// An engine call's answer: the first of its response, its timeout and its task's cancellation.
final class CS3PendingAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?
    private var finished = false
    /// One that came before the wait began (its task cancelled first).
    private var early: Result<String, Error>?

    /// Waits for the answer; false when it came already (cancelled before), and the wait is over.
    func wait(_ continuation: CheckedContinuation<String, Error>) -> Bool {
        lock.lock()
        if finished {
            let result = early ?? .failure(CancellationError())
            lock.unlock()
            continuation.resume(with: result)
            return false
        }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    func finish(_ result: Result<String, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let waiting = continuation
        continuation = nil
        if waiting == nil { early = result }
        lock.unlock()
        waiting?.resume(with: result)
    }
}

/// What CS3Bridge did (the runtime, the engine, the browser, the plugins), for Settings and
/// the setup page on a computer (`/cs3`). Lines about one plugin also go to its own log.
final class CS3Log: @unchecked Sendable {
    static let shared = CS3Log()
    private static let limit = 2_000

    private let lock = NSLock()
    private var lines: [String] = []
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    func add(_ line: String, scraperID: String? = nil, level: PluginLogLevel = .info) {
        lock.lock()
        lines.append("\(formatter.string(from: Date())) \(line)")
        if lines.count > Self.limit { lines.removeFirst(lines.count - Self.limit) }
        lock.unlock()
        if let scraperID { PluginLogStore.shared.append(scraperID, level: level, message: line) }
    }

    func recent(_ count: Int) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(lines.suffix(count))
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Downloads

/// A download to a file with its progress.
final class CS3Download: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private let destination: URL
    private let progress: (@Sendable (Int64, Int64) -> Void)?
    private var lastReport: Int64 = 0

    private init(destination: URL, progress: (@Sendable (Int64, Int64) -> Void)?) {
        self.destination = destination
        self.progress = progress
    }

    static func file(
        from url: URL,
        to destination: URL,
        timeout: TimeInterval = 60,
        progress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> URL {
        let delegate = CS3Download(destination: destination, progress: progress)
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue(PluginRuntime.userAgent, forHTTPHeaderField: "User-Agent")
        return try await withCheckedThrowingContinuation { continuation in
            delegate.lock.lock()
            delegate.continuation = continuation
            delegate.lock.unlock()
            session.downloadTask(with: request).resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let progress else { return }
        if totalBytesWritten - lastReport >= 512 * 1024 || totalBytesWritten == totalBytesExpectedToWrite {
            lastReport = totalBytesWritten
            progress(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(CS3Error("HTTP \(http.statusCode)")))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(with: result)
    }
}

/// Checks and unpacks a downloaded runtime: `cs3-runtime/java` (the Java home) and
/// `cs3-runtime/engine` (the engine's jars).
enum CS3RuntimeInstaller {
    static func install(zip: URL, into target: URL, root: URL, sha256: String, size: Int64) throws {
        let files = FileManager.default
        defer { try? files.removeItem(at: zip) }
        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        if size > 0, Int64(data.count) != size {
            throw CS3Error("The download has \(data.count) bytes instead of \(size).")
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == sha256.lowercased() else {
            throw CS3Error("The download is damaged (its checksum doesn't match).")
        }
        let unpacked = root.appendingPathComponent("unpack-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: unpacked) }
        try CS3Zip.extract(data, to: unpacked)
        let content = unpacked.appendingPathComponent("cs3-runtime", isDirectory: true)
        guard files.fileExists(atPath: content.appendingPathComponent("java/lib/modules").path) else {
            throw CS3Error("The download holds no Java runtime.")
        }
        try? files.removeItem(at: target)
        try files.moveItem(at: content, to: target)
        let marker: [String: Any] = ["tag": CS3Runtime.Release.tag, "installed": Date().timeIntervalSince1970]
        try JSONSerialization.data(withJSONObject: marker).write(to: target.appendingPathComponent("installed.json"))
        // Older runtimes go.
        for name in (try? files.contentsOfDirectory(atPath: root.path)) ?? []
            where name.hasPrefix("runtime-") && name != target.lastPathComponent {
            try? files.removeItem(at: root.appendingPathComponent(name))
        }
    }
}
