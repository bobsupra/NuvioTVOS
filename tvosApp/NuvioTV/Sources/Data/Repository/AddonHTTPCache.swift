import CryptoKit
import Foundation

/// Conditional requests for add-on catalog and meta GETs.
///
/// Many self-hosted add-ons answer with `Cache-Control: no-cache, must-revalidate, max-age=0`
/// (often with `Pragma: no-cache` and `Expires: 0`) plus an `ETag`. `URLCache` then never keeps or
/// revalidates the answer, so every launch downloads every catalog page and series guide again,
/// even though the server would answer `If-None-Match` with an empty 304. This keeps each answer's
/// body and validators on disk (`Library/Caches/AddonHTTPCache/`) and asks conditionally; a 304
/// reuses the stored body.
///
/// Entries are keyed by a SHA-256 of the full URL. Add-on URLs can carry the add-on's
/// configuration and keys, so the URL itself is never stored or logged. Least recently used
/// entries are evicted past `capBytes`, and `no-store` answers are never kept.
final class AddonHTTPCache: @unchecked Sendable {
    struct Entry: Codable, Equatable {
        var etag: String?
        var lastModified: String?
        var size: Int
        var lastUsed: Date
        /// When the server last gave or confirmed this body (a 200 or a 304).
        var validatedAt: Date?
    }

    /// Set for a background metadata load whose title was refreshed within its window
    /// (`AddonRefreshTimes`): when that refresh started. A stored answer the server gave or
    /// confirmed since then belongs to that refresh, so it is used without asking again; an older
    /// one (for example from an add-on that failed during that refresh) is asked for as usual.
    /// Nil: always ask the server.
    @TaskLocal static var storedCopyValidSince: Date?

    static let defaultCapBytes = 25 * 1024 * 1024
    /// A single answer larger than this is not kept.
    static let maxEntryBytes = 4 * 1024 * 1024
    static let folderName = "AddonHTTPCache"

    /// Nil under XCTest: tests install their own so one test's answers never reach another.
    private static let sharedLock = NSLock()
    nonisolated(unsafe) private static var sharedInstance: AddonHTTPCache? = {
        guard NSClassFromString("XCTestCase") == nil else { return nil }
        return AddonHTTPCache(directory: defaultDirectory)
    }()

    static var shared: AddonHTTPCache? {
        sharedLock.withLock { sharedInstance }
    }

    static func setSharedForTesting(_ cache: AddonHTTPCache?) {
        sharedLock.withLock { sharedInstance = cache }
    }

    static var defaultDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent(folderName, isDirectory: true)
    }

    let directory: URL
    let capBytes: Int
    /// Guards the index only; body files are read and written outside it.
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var totalBytes = 0
    private var indexSaveScheduled = false
    private let ioQueue = DispatchQueue(label: "nuvio.addon-http-cache.index", qos: .utility)

    /// Guarded by `lock`.
    private final class Flight: @unchecked Sendable {
        let startedAt = ContinuousClock.now
        var task: Task<Data, Error>?
        var callers = 0
    }
    /// The newest request in flight by key, guarded by `lock`.
    private var flights: [String: Flight] = [:]
    /// How old a request another caller started can get before a caller sends its own.
    private let sharedRequestPatience: Duration

    init(directory: URL, capBytes: Int = AddonHTTPCache.defaultCapBytes, sharedRequestPatience: Duration = .seconds(1)) {
        self.directory = directory
        self.capBytes = capBytes
        self.sharedRequestPatience = sharedRequestPatience
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        loadIndex()
    }

    // MARK: - Keys and eligibility

    static func key(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Stremio catalog and meta GETs to a real add-on host. Plugins (virtual add-ons answered in
    /// process) are not network requests; TMDB and Trakt requests never come through here.
    static func isEligible(_ request: URLRequest) -> Bool {
        guard let url = request.url,
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              (request.httpMethod ?? "GET").uppercased() == "GET",
              !PluginAddonRegistry.isVirtualAddon(url) else { return false }
        let parts = url.path.split(separator: "/")
        return parts.contains("catalog") || parts.contains("meta")
    }

    // MARK: - Reading

    func entry(forKey key: String) -> Entry? {
        lock.withLock { entries[key] }
    }

    /// The stored body, marking it recently used. With `validatedSince`, only a body the server
    /// gave or confirmed at or after that time.
    func body(forKey key: String, validatedSince: Date? = nil, now: Date = Date()) -> Data? {
        let usable: Bool = lock.withLock {
            guard let entry = entries[key] else { return false }
            guard let validatedSince else { return true }
            return (entry.validatedAt ?? .distantPast) >= validatedSince
        }
        guard usable else { return nil }
        guard let data = try? Data(contentsOf: bodyURL(key)) else {
            remove(key)
            return nil
        }
        lock.withLock { entries[key]?.lastUsed = now }
        scheduleIndexSave()
        return data
    }

    /// Adds `If-None-Match` / `If-Modified-Since` for a stored answer.
    func addValidators(to request: inout URLRequest, key: String) {
        guard let entry = entry(forKey: key) else { return }
        if let etag = entry.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified = entry.lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
    }

    // MARK: - Writing

    static func forbidsStorage(_ response: HTTPURLResponse) -> Bool {
        let cacheControl = (response.value(forHTTPHeaderField: "Cache-Control") ?? "").lowercased()
        return cacheControl.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "no-store" }
    }

    /// A 200: replaces what was stored (or drops it for `no-store`).
    func store(_ data: Data, response: HTTPURLResponse, key: String, now: Date = Date()) {
        guard !Self.forbidsStorage(response), data.count <= Self.maxEntryBytes,
              write(data, to: bodyURL(key)) else {
            remove(key)
            return
        }
        let entry = Entry(
            etag: response.value(forHTTPHeaderField: "ETag"),
            lastModified: response.value(forHTTPHeaderField: "Last-Modified"),
            size: data.count,
            lastUsed: now,
            validatedAt: now
        )
        let evicted: [String] = lock.withLock {
            if let old = entries[key] { totalBytes -= old.size }
            entries[key] = entry
            totalBytes += entry.size
            return evictLocked()
        }
        deleteBodies(evicted)
        scheduleIndexSave()
    }

    /// A 304: the stored body, now confirmed, with any new validators the server sent.
    func revalidated(_ response: HTTPURLResponse, key: String, now: Date = Date()) -> Data? {
        guard let data = body(forKey: key, now: now) else { return nil }
        if Self.forbidsStorage(response) {
            remove(key)
            return data
        }
        lock.withLock {
            entries[key]?.validatedAt = now
            if let etag = response.value(forHTTPHeaderField: "ETag") { entries[key]?.etag = etag }
            if let lastModified = response.value(forHTTPHeaderField: "Last-Modified") { entries[key]?.lastModified = lastModified }
        }
        scheduleIndexSave()
        return data
    }

    func remove(_ key: String) {
        let removed: Bool = lock.withLock {
            guard let old = entries.removeValue(forKey: key) else { return false }
            totalBytes -= old.size
            return true
        }
        deleteBodies([key])
        if removed { scheduleIndexSave() }
    }

    /// Settings › Clear cache: everything, in memory and on disk.
    func clear() {
        lock.withLock {
            entries.removeAll()
            totalBytes = 0
        }
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    var storedBytes: Int { lock.withLock { totalBytes } }
    var storedKeys: Set<String> { lock.withLock { Set(entries.keys) } }
    /// How many callers wait for the request in flight for `key` (tests).
    func callersInFlight(forKey key: String) -> Int { lock.withLock { flights[key]?.callers ?? 0 } }

    // MARK: - Internals

    private func bodyURL(_ key: String) -> URL {
        directory.appendingPathComponent(key + ".body")
    }

    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    /// Recreates the folder when Clear cache or the system removed it since launch.
    private func write(_ data: Data, to url: URL) -> Bool {
        if (try? data.write(to: url, options: .atomic)) != nil { return true }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    private func deleteBodies(_ keys: [String]) {
        for key in keys { try? FileManager.default.removeItem(at: bodyURL(key)) }
    }

    /// Index bookkeeping only; returns the keys whose bodies the caller deletes.
    private func evictLocked() -> [String] {
        guard totalBytes > capBytes else { return [] }
        // Down to 80% so a full cache isn't trimmed on every store.
        let target = capBytes * 4 / 5
        var evicted: [String] = []
        for (key, entry) in entries.sorted(by: { $0.value.lastUsed < $1.value.lastUsed }) {
            guard totalBytes > target else { break }
            entries.removeValue(forKey: key)
            totalBytes -= entry.size
            evicted.append(key)
        }
        return evicted
    }

    private func loadIndex() {
        let decoded = (try? Data(contentsOf: indexURL)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let bodies = Set(files.filter { $0.hasSuffix(".body") }.map { String($0.dropLast(".body".count)) })
        // A body without an index entry (the app quit before the index was saved) has no validators.
        deleteBodies(Array(bodies.subtracting(decoded.keys)))
        let evicted: [String] = lock.withLock {
            entries = decoded.filter { bodies.contains($0.key) }
            totalBytes = entries.values.reduce(0) { $0 + $1.size }
            return evictLocked()
        }
        deleteBodies(evicted)
    }

    private func scheduleIndexSave() {
        let schedule: Bool = lock.withLock {
            guard !indexSaveScheduled else { return false }
            indexSaveScheduled = true
            return true
        }
        guard schedule else { return }
        ioQueue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.saveIndexNow() }
    }

    /// Writes the index now (tests; the app saves it a second after a change).
    func saveIndexNow() {
        let snapshot: [String: Entry] = lock.withLock {
            indexSaveScheduled = false
            return entries
        }
        if let data = try? JSONEncoder().encode(snapshot) {
            _ = write(data, to: indexURL)
        }
    }

    // MARK: - Request path

    /// A GET through `session`: conditional when an answer is stored, the stored body on a 304.
    /// Throws `URLError(.badServerResponse)` for a non-2xx answer, like a plain request.
    static func data(for request: URLRequest, session: URLSession, cache: AddonHTTPCache? = shared) async throws -> Data {
        guard let cache, isEligible(request), let url = request.url else {
            return try await plainData(for: request, session: session)
        }
        let key = key(for: url)
        if let since = storedCopyValidSince, let body = cache.body(forKey: key, validatedSince: since) {
            return body
        }
        return try await cache.shared(key) { try await answer(to: request, session: session, cache: cache, key: key) }
    }

    /// A caller that asks while a request for the address is in flight waits for its answer instead
    /// of asking the add-on again, but only while that request is young: one that hangs would hold
    /// every later caller. Past `sharedRequestPatience` the caller sends its own, and takes the
    /// first answer of the two. A request belongs to all its callers: it outlives the one that
    /// started it, and is cancelled only once every caller has left. It leaves the table when it
    /// ends, so a failure is never handed to a later caller.
    private func shared(_ key: String, _ request: @escaping @Sendable () async throws -> Data) async throws -> Data {
        let (results, result) = AsyncStream.makeStream(of: Result<Data, Error>?.self)
        var joined: [Flight] = []
        defer { joined.forEach { leave($0, key: key) } }

        func ask() {
            let (flight, task, isOwn) = join(key, request)
            joined.append(flight)
            Task { result.yield(await task.result) }
            guard !isOwn else { return }
            Task { [sharedRequestPatience] in
                try await Task.sleep(until: flight.startedAt + sharedRequestPatience)
                result.yield(nil)
            }
        }

        ask()
        var failures = 0
        for await result in results {
            switch result {
            case .success(let data): return data
            case .failure(let error):
                failures += 1
                if failures == joined.count { throw error }
            case nil: ask()
            }
        }
        // Only the caller's own cancellation ends the stream.
        throw URLError(.cancelled)
    }

    /// The young request in flight for `key`, or a new one.
    private func join(
        _ key: String, _ request: @escaping @Sendable () async throws -> Data
    ) -> (flight: Flight, task: Task<Data, Error>, isOwn: Bool) {
        lock.withLock {
            if let flight = flights[key], let task = flight.task, ContinuousClock.now - flight.startedAt < sharedRequestPatience {
                flight.callers += 1
                return (flight, task, false)
            }
            let flight = Flight()
            let task = Task {
                defer { self.lock.withLock { if self.flights[key] === flight { self.flights[key] = nil } } }
                return try await request()
            }
            flight.task = task
            flight.callers = 1
            flights[key] = flight
            return (flight, task, true)
        }
    }

    private func leave(_ flight: Flight, key: String) {
        let abandoned: Task<Data, Error>? = lock.withLock {
            flight.callers -= 1
            guard flight.callers == 0 else { return nil }
            if flights[key] === flight { flights[key] = nil }
            return flight.task
        }
        abandoned?.cancel()
    }

    private static func answer(to request: URLRequest, session: URLSession, cache: AddonHTTPCache, key: String) async throws -> Data {
        var conditional = request
        // These validators are ours: URLCache must not answer or turn the 304 into its own 200.
        conditional.cachePolicy = .reloadIgnoringLocalCacheData
        cache.addValidators(to: &conditional, key: key)
        let (data, response) = try await session.data(for: conditional)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 304 {
            if let body = cache.revalidated(http, key: key) { return body }
            // The stored copy went away meanwhile: ask again without validators.
            var plain = request
            plain.cachePolicy = .reloadIgnoringLocalCacheData
            let (fresh, freshResponse) = try await session.data(for: plain)
            guard let freshHTTP = freshResponse as? HTTPURLResponse, 200..<300 ~= freshHTTP.statusCode else {
                throw URLError(.badServerResponse)
            }
            if freshHTTP.statusCode == 200 { cache.store(fresh, response: freshHTTP, key: key) }
            return fresh
        }
        guard 200..<300 ~= http.statusCode else { throw URLError(.badServerResponse) }
        if http.statusCode == 200 { cache.store(data, response: http, key: key) }
        return data
    }

    /// An answer that didn't decode is dropped, so the next request isn't a 304 to the same body.
    static func discard(_ url: URL, cache: AddonHTTPCache? = shared) {
        cache?.remove(key(for: url))
    }

    private static func plainData(for request: URLRequest, session: URLSession) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

/// When each title's full metadata was last refreshed, kept across launches in
/// `Library/Caches/AddonHTTPCache/refresh-times.json` (content ids and times only). Without it a
/// relaunch refreshes the guide of every Up Next show again, however recently that happened.
///
/// Within `window` of a refresh, background loads of that title use the add-on answers stored since
/// the refresh without a request; after it they ask again (conditionally), so a new episode still
/// reaches Up Next within the window.
final class AddonRefreshTimes: @unchecked Sendable {
    static let window: TimeInterval = 30 * 60
    static let maxEntries = 2_000
    static let fileName = "refresh-times.json"

    private static let sharedLock = NSLock()
    nonisolated(unsafe) private static var sharedInstance: AddonRefreshTimes? = {
        guard NSClassFromString("XCTestCase") == nil else { return nil }
        return AddonRefreshTimes(fileURL: AddonHTTPCache.defaultDirectory.appendingPathComponent(fileName))
    }()

    /// Shared and on disk in the app; nil under XCTest unless a test installs one.
    static var shared: AddonRefreshTimes? {
        sharedLock.withLock { sharedInstance }
    }

    static func setSharedForTesting(_ times: AddonRefreshTimes?) {
        sharedLock.withLock { sharedInstance = times }
    }

    private struct Times: Codable {
        /// Refreshed at: when that load started.
        var a: Double
        /// Current until.
        var u: Double
    }

    private let fileURL: URL?
    private let lock = NSLock()
    private var times: [String: Times] = [:]
    private var saveScheduled = false
    private let ioQueue = DispatchQueue(label: "nuvio.addon-refresh-times", qos: .utility)

    /// `fileURL` nil: memory only.
    init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL,
           let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode([String: Times].self, from: data) {
            times = stored
        }
    }

    /// When the title was last refreshed, if that is still within the window.
    func refreshedAt(_ id: String, now: Date = Date()) -> Date? {
        lock.withLock {
            guard let entry = times[id], now.timeIntervalSince1970 < entry.u else { return nil }
            return Date(timeIntervalSince1970: entry.a)
        }
    }

    func isFresh(_ id: String, now: Date = Date()) -> Bool {
        refreshedAt(id, now: now) != nil
    }

    /// `now`: when the refresh started, so every answer it got was given or confirmed after it.
    func noteRefreshed(_ id: String, now: Date = Date()) {
        let until = now.addingTimeInterval(Self.window)
        lock.withLock { times[id] = Times(a: now.timeIntervalSince1970, u: until.timeIntervalSince1970) }
        scheduleSave(now: now)
    }

    /// Settings › Clear cache.
    func clear() {
        lock.withLock { times.removeAll() }
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    var count: Int { lock.withLock { times.count } }

    private func scheduleSave(now: Date) {
        guard fileURL != nil else {
            lock.withLock { prune(now: now) }
            return
        }
        let schedule: Bool = lock.withLock {
            guard !saveScheduled else { return false }
            saveScheduled = true
            return true
        }
        guard schedule else { return }
        ioQueue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.saveNow() }
    }

    /// Expired entries go; past `maxEntries`, those expiring soonest. Call holding `lock`.
    private func prune(now: Date) {
        let cutoff = now.timeIntervalSince1970
        times = times.filter { $0.value.u > cutoff }
        guard times.count > Self.maxEntries else { return }
        let keep = times.sorted { $0.value.u > $1.value.u }.prefix(Self.maxEntries)
        times = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
    }

    /// Writes the file now (tests; the app saves a second after a change).
    func saveNow(now: Date = Date()) {
        let snapshot: [String: Times] = lock.withLock {
            saveScheduled = false
            prune(now: now)
            return times
        }
        guard let fileURL, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
