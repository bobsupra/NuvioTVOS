import CryptoKit
import Foundation

/// The CloudStream extensions the engine has loaded: their .cs3 files (downloaded when
/// needed), their conversion (once per file version, with the full-screen overlay) and the
/// calls that go to their providers.
///
/// One extension loads at a time, so a conversion has the Apple TV to itself.
@MainActor
final class CS3Plugins {
    static let shared = CS3Plugins()

    /// A provider of a loaded extension, as the engine describes it.
    struct Provider: Sendable, Equatable {
        let name: String
        let hasMainPage: Bool
        let sections: [String]
        let types: [String]
        let lang: String?
        let tmdb: Bool
    }

    struct Loaded: Sendable {
        let path: String
        let providers: [Provider]

        var main: Provider? { providers.first }
    }

    private var loaded: [String: Loaded] = [:]
    private var loading: [String: Task<Loaded, Error>] = [:]
    private let gate = CS3Gate()

    // MARK: - Loading

    /// Loads the extension (downloading and converting it when needed) and returns its
    /// providers. Concurrent callers wait for the same load.
    func ensureLoaded(_ scraper: PluginScraperRecord) async throws -> Loaded {
        // A search begun before a video started doesn't load its plugin again beside it.
        try CS3Work.checkStillWanted()
        if let current = loaded[scraper.id], current.path == Self.file(for: scraper).path {
            return current
        }
        if let task = loading[scraper.id] { return try await task.value }
        let task = Task { @MainActor in try await self.load(scraper) }
        loading[scraper.id] = task
        defer { loading[scraper.id] = nil }
        return try await task.value
    }

    private func load(_ scraper: PluginScraperRecord) async throws -> Loaded {
        guard let info = scraper.cs3 else { throw CS3Error("Not a CloudStream extension.") }
        await gate.enter()
        defer { Task { await self.gate.leave() } }
        let file = Self.file(for: scraper)
        do {
            if !FileManager.default.fileExists(atPath: file.path) {
                guard let url = CS3Repository.url(info.fileURL) else { throw CS3Error("The extension's address is not valid.") }
                CS3Log.shared.add("\(scraper.name): downloading \(info.fileURL)", scraperID: scraper.id)
                CS3Runtime.shared.preparingStage(path: file.path, L10n.string("cs3_preparing_download", fallback: "Downloading the plugin…"))
                try FileManager.default.createDirectory(at: CS3Runtime.pluginsFolder, withIntermediateDirectories: true)
                // Earlier versions of the same extension go.
                Self.removeFiles(of: scraper, except: file)
                _ = try await CS3Download.file(from: url, to: file, timeout: 60)
            }
            let runtime = CS3Runtime.shared
            runtime.noteFile(file.path, name: scraper.name)
            runtime.preparingStage(
                path: file.path,
                runtime.engineRunning
                    ? L10n.string("cs3_preparing_read", fallback: "Reading the plugin…")
                    : L10n.string("cs3_preparing_engine", fallback: "Starting CloudStream and reading the plugin…")
            )
            let started = Date()
            let result = try await runtime.call("loadPlugin", ["path": file.path, "url": info.fileURL], timeout: 1_800)
            return try record(result, of: scraper, file: file, started: started)
        } catch {
            CS3Log.shared.add("\(scraper.name): \(error.localizedDescription)", scraperID: scraper.id, level: .error)
            PluginStore.shared.updateCS3Info(scraper.id) { info in
                info.lastError = error.localizedDescription
            }
            throw error
        }
    }

    /// What the engine said of a loaded extension: its providers, kept here and in the store, and the log.
    private func record(_ result: [String: Any], of scraper: PluginScraperRecord, file: URL, started: Date) throws -> Loaded {
        let providers = Self.providers(result["providers"])
        guard !providers.isEmpty else { throw CS3Error("The extension registered no provider.") }
        let notes = result["notes"] as? [String: Any] ?? [:]
        let cached = (notes["cached"] as? Bool) == true
        let stubbed = (notes["stubbedMethods"] as? [Any])?.compactMap { $0 as? String } ?? []
        let hasSettings = (result["hasSettings"] as? Bool) == true
        CS3Log.shared.add(
            String(format: "%@: loaded in %.1f s%@ · %@%@%@", scraper.name, Date().timeIntervalSince(started),
                   cached ? " (converted earlier)" : "",
                   providers.map(\.name).joined(separator: ", "),
                   hasSettings ? " · has settings" : "",
                   stubbed.isEmpty ? "" : " · \(stubbed.count) method(s) too big to convert"),
            scraperID: scraper.id
        )
        if !stubbed.isEmpty {
            // They throw when called: which of the extension's sources (or extractors) they are tells what's missing.
            CS3Log.shared.add(
                "\(scraper.name): not converted (fails if used): " + stubbed.map(Self.describeStubbed).joined(separator: ", "),
                scraperID: scraper.id,
                level: .warn
            )
        }
        let loaded = Loaded(path: file.path, providers: providers)
        self.loaded[scraper.id] = loaded
        PluginStore.shared.updateCS3Info(scraper.id) { info in
            guard let main = providers.first else { return }
            info.provider = main.name
            info.hasMainPage = main.hasMainPage
            info.sections = main.sections
            info.tmdb = main.tmdb
            info.lang = main.lang
            info.hasSettings = hasSettings
            info.loadedVersion = info.fileVersion
            info.lastError = nil
        }
        return loaded
    }

    /// A method the engine left unconverted, as the log shows it: `Class.method (16412 statements)`.
    /// The engine names it `com.example.Class.method (too big to convert (16412 statements))`.
    nonisolated static func describeStubbed(_ entry: String) -> String {
        var name = entry
        var why = ""
        if let open = entry.range(of: " ("), entry.hasSuffix(")") {
            name = String(entry[..<open.lowerBound])
            why = String(entry[open.upperBound..<entry.index(before: entry.endIndex)])
        }
        // The class and the method, without the package.
        let parts = name.split(separator: ".")
        if parts.count > 2 { name = parts.suffix(2).joined(separator: ".") }
        if let match = why.range(of: #"too big to convert \((\d+) statements\)"#, options: .regularExpression) {
            let digits = why[match].filter(\.isNumber)
            why = "\(digits) statements"
        }
        return why.isEmpty ? name : "\(name) (\(why))"
    }

    // MARK: - Its own settings

    /// Opens the extension's settings screen (loading it first when it isn't): the screen's session and the
    /// extension's file.
    func openSettings(_ scraper: PluginScraperRecord) async throws -> (session: Int, path: String) {
        var plugin = try await ensureLoaded(scraper)
        do {
            return (try await Self.openSettings(at: plugin.path), plugin.path)
        } catch let error as CS3Error where error.message.contains("isn't loaded") {
            // Unloaded meanwhile (playback, memory): once more.
            loaded[scraper.id] = nil
            plugin = try await ensureLoaded(scraper)
            return (try await Self.openSettings(at: plugin.path), plugin.path)
        }
    }

    private static func openSettings(at path: String) async throws -> Int {
        // The engine waits for the main thread (up to 30 s on a busy one) and then 3 s for a window.
        let result = try await CS3Runtime.shared.call("openSettings", ["path": path], timeout: 45)
        guard let session = (result["session"] as? NSNumber)?.intValue else {
            throw CS3Error("The plugin's settings screen did not open.")
        }
        return session
    }

    /// Unloads the extension and loads it again, so its `load()` runs anew and reads what its settings
    /// screen saved (CloudStream restarts for it).
    func reload(_ scraper: PluginScraperRecord) async throws {
        guard let info = scraper.cs3 else { throw CS3Error("Not a CloudStream extension.") }
        await gate.enter()
        defer { Task { await self.gate.leave() } }
        let file = Self.file(for: scraper)
        let started = Date()
        loaded[scraper.id] = nil
        let result = try await CS3Runtime.shared.call("reloadPlugin", ["path": file.path, "url": info.fileURL], timeout: 300)
        _ = try record(result, of: scraper, file: file, started: started)
    }

    /// Settings turned the extension on: it is downloaded and converted now, with the
    /// overlay from the start (what happens, the time, Cancel), so the first search doesn't
    /// wait for it. A failure, or Cancel, turns it off again.
    func prepare(_ scraperID: String) {
        Task { @MainActor in
            guard let scraper = PluginStore.shared.scraper(id: scraperID), scraper.cs3 != nil else { return }
            let path = Self.file(for: scraper).path
            let runtime = CS3Runtime.shared
            runtime.beginPreparing(name: scraper.name, path: path) {
                PluginStore.shared.setScraperEnabled(scraperID, enabled: false)
            }
            defer { runtime.endPreparing(path: path) }
            do {
                _ = try await self.ensureLoaded(scraper)
                // Cancelled meanwhile: the engine finished, the extension stays off and unloaded.
                if PluginStore.shared.scraper(id: scraperID)?.enabled != true { self.unload(scraperID) }
            } catch {
                PluginStore.shared.setScraperEnabled(scraperID, enabled: false)
            }
        }
    }

    /// Unloads every extension (before playback, on a memory warning). They load again
    /// from the engine's conversions when needed.
    @discardableResult
    func unloadAll() async -> Int {
        let current = Array(loaded.values)
        loaded.removeAll()
        guard CS3Runtime.shared.engineRunning else { return 0 }
        for plugin in current {
            _ = try? await CS3Runtime.shared.call("unloadPlugin", ["path": plugin.path], timeout: 30)
        }
        return current.count
    }

    /// The extension was turned off or its repository went.
    func unload(_ scraperID: String) {
        guard let plugin = loaded.removeValue(forKey: scraperID), CS3Runtime.shared.engineRunning else { return }
        Task { @MainActor in
            _ = try? await CS3Runtime.shared.call("unloadPlugin", ["path": plugin.path], timeout: 30)
        }
    }

    /// Its repository went: the extension and its files.
    func remove(_ scraper: PluginScraperRecord) {
        unload(scraper.id)
        Self.removeFiles(of: scraper, except: nil)
    }

    // MARK: - Calls

    /// A call to the extension's main provider (`mainPage`, `search`, `load`, `loadLinks`):
    /// `provider` and `plugin` are added.
    func call(
        _ scraper: PluginScraperRecord,
        _ method: String,
        _ params: [String: Any],
        timeout: TimeInterval
    ) async throws -> [String: Any] {
        try CS3Work.checkStillWanted()
        let plugin = try await ensureLoaded(scraper)
        guard let provider = plugin.main else { throw CS3Error("The extension has no provider.") }
        var full = params
        full["provider"] = provider.name
        full["plugin"] = plugin.path
        do {
            return try await CS3Runtime.shared.call(method, full, timeout: timeout)
        } catch let error as CS3Error where error.message.contains("no loaded provider") {
            // Unloaded meanwhile (playback, memory): once more.
            loaded[scraper.id] = nil
            let again = try await ensureLoaded(scraper)
            full["plugin"] = again.path
            return try await CS3Runtime.shared.call(method, full, timeout: timeout)
        }
    }

    // MARK: - Files

    /// Where the extension's file is kept: one name per file version, so the engine's
    /// conversion of an older version isn't taken for it.
    static func file(for scraper: PluginScraperRecord) -> URL {
        let version = scraper.cs3?.fileVersion ?? 0
        return CS3Runtime.pluginsFolder.appendingPathComponent("\(fileStem(scraper.id))-v\(version).cs3")
    }

    private static func fileStem(_ scraperID: String) -> String {
        SHA256.hash(data: Data(scraperID.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func removeFiles(of scraper: PluginScraperRecord, except keep: URL?) {
        let folder = CS3Runtime.pluginsFolder
        let stem = fileStem(scraper.id) + "-v"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where name.hasPrefix(stem) && name != keep?.lastPathComponent {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    static func providers(_ value: Any?) -> [Provider] {
        ((value as? [Any]) ?? []).compactMap { raw in
            guard let object = raw as? [String: Any], let name = object["name"] as? String else { return nil }
            return Provider(
                name: name,
                hasMainPage: (object["hasMainPage"] as? Bool) ?? false,
                sections: (object["sections"] as? [Any])?.compactMap { $0 as? String } ?? [],
                types: (object["types"] as? [Any])?.compactMap { $0 as? String } ?? [],
                lang: object["lang"] as? String,
                tmdb: (object["tmdb"] as? Bool) ?? false
            )
        }
    }
}

/// One at a time: callers wait in order.
actor CS3Gate {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}

/// CloudStream work for a stream search or a catalog, marked with the number of videos started
/// when it began (`CS3Runtime.playbackGeneration`). Once a video starts, such work stops at its
/// next step: calls already in the engine finish, but no further search, page, links or reload
/// of an unloaded plugin follows; going on beside the video made its start stutter. A stream
/// search stopped this way runs again once the player closes. Work begun while a video plays
/// (its next episode) goes on.
enum CS3Work {
    @TaskLocal static var generation: Int?

    /// What an engine call is for: the screen that asked for it stops it when it goes
    /// (`CS3Runtime.stop(_:)`).
    enum Purpose: Sendable, Equatable {
        /// The search screen's search for these words.
        case search(String)
        /// A title's details page.
        case details
        /// A title's streams.
        case streams

        enum Kind: Sendable, Hashable { case search, details, streams }

        var kind: Kind {
            switch self {
            case .search: return .search
            case .details: return .details
            case .streams: return .streams
            }
        }

        /// The words a search is for, as the search screen compares them.
        static func words(_ query: String) -> String {
            query.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        }
    }

    @TaskLocal static var purpose: Purpose?

    struct Stopped: LocalizedError {
        var errorDescription: String? { "stopped as a video started" }
    }

    /// The mark for work starting now.
    @MainActor
    static var current: Int { CS3Runtime.shared.playbackGeneration }

    @MainActor
    static var videoPlaying: Bool { CS3Runtime.shared.isPlaying }

    @MainActor
    static func checkStillWanted() throws {
        if let started = generation, started != CS3Runtime.shared.playbackGeneration { throw Stopped() }
    }
}
