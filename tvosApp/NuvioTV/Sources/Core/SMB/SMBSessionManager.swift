import Foundation
import AetherEngineSMB

/// State of a configured server's browser session, published for the
/// Settings row (Connect / Disconnect button, status dot, share list).
enum SMBConnectionState: Equatable {
    case disconnected
    case connecting
    case connected(shares: [SMBShareInfo])
    case failed(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

/// State of a "Test connection" round-trip, surfaced inline on the server row.
enum SMBTestState: Equatable {
    case idle
    case testing
    case reachable(latencyMs: Int)
    case failed(String)
}

/// State of a library scan, published for the share-selection sheet's
/// progress view and result report.
enum SMBScanState: Equatable {
    case idle
    case scanning(found: Int, currentPath: String)
    case done(SMBScanReport)
    case failed(String)
}

/// Summary of a completed scan, shown in the share-selection sheet.
struct SMBScanReport: Equatable {
    var matchedTitles: Int
    var matchedEpisodes: Int
    var unmatched: [String]
    var skipped: Int
}

/// Owns the live `SMBBrowser` for each configured server and drives Connect /
/// Disconnect / Test / Scan from Settings. Also the single place that turns a
/// `SMBServerConfig` into an `AetherEngineSMB.SMBAuthMode`, so a stream
/// resolved at playback time (`AetherPlaybackController`) authenticates
/// identically to what "Connect" already verified.
@MainActor
final class SMBSessionManager: ObservableObject {
    static let shared = SMBSessionManager()

    @Published private(set) var connectionStates: [String: SMBConnectionState] = [:]
    @Published private(set) var testStates: [String: SMBTestState] = [:]
    @Published private(set) var scanStates: [String: SMBScanState] = [:]

    private var browsers: [String: SMBBrowser] = [:]
    private var scanTasks: [String: Task<Void, Never>] = [:]
    private var connectionGenerations: [String: Int] = [:]

    private init() {}

    func connectionState(for serverID: String) -> SMBConnectionState {
        connectionStates[serverID] ?? .disconnected
    }

    func testState(for serverID: String) -> SMBTestState {
        testStates[serverID] ?? .idle
    }

    func scanState(for serverID: String) -> SMBScanState {
        scanStates[serverID] ?? .idle
    }

    // MARK: - Connect / Disconnect

    /// Best-effort connect to every configured server, run once at cold
    /// launch (and again on profile switch) so browsing and playback don't
    /// require a manual "Connect" tap in Settings first. Servers are
    /// independent hosts, so they race concurrently; skips a server already
    /// `.connecting`/`.connected`, and one that's offline just ends up
    /// `.failed` — same outcome as a manual Connect that fails.
    func connectAll() async {
        await withTaskGroup(of: Void.self) { group in
            for server in SMBServerStore.shared.servers {
                switch connectionState(for: server.id) {
                case .connecting, .connected:
                    continue
                case .disconnected, .failed:
                    group.addTask { [weak self] in
                        await self?.connect(server)
                    }
                }
            }
        }
        // Shares picked before a fresh install, restored by settings sync, or
        // never scanned: scan once connected, so their titles show in Library.
        for server in SMBServerStore.shared.servers {
            guard case .connected = connectionState(for: server.id) else { continue }
            if case .scanning = scanState(for: server.id) { continue }
            let indexedTitles = SMBLibraryIndex.shared.titlesByServerID[server.id]?.count ?? 0
            guard Self.needsFirstScanHere(server, indexedTitles: indexedTitles) else { continue }
            scan(server)
        }
    }

    /// Picked shares with nothing indexed on this Apple TV, on a server that was
    /// never scanned or had titles when it last was.
    nonisolated static func needsFirstScanHere(_ server: SMBServerConfig, indexedTitles: Int) -> Bool {
        !server.selectedShares.isEmpty && indexedTitles == 0
            && (server.lastScanDate == nil || (server.lastScanTitleCount ?? 0) > 0)
    }

    func connect(_ server: SMBServerConfig) async {
        let generation = (connectionGenerations[server.id] ?? 0) &+ 1
        connectionGenerations[server.id] = generation
        connectionStates[server.id] = .connecting
        let browser = SMBBrowser(host: server.host, port: server.port, auth: authMode(for: server))
        do {
            try await browser.connect()
            guard connectionGenerations[server.id] == generation,
                  !Task.isCancelled else {
                await browser.disconnect()
                return
            }
            let shares = try await browser.shares()
            guard connectionGenerations[server.id] == generation,
                  !Task.isCancelled else {
                await browser.disconnect()
                return
            }
            browsers[server.id] = browser
            connectionStates[server.id] = .connected(shares: shares)
        } catch {
            await browser.disconnect()
            if connectionGenerations[server.id] == generation, !Task.isCancelled {
                connectionStates[server.id] = .failed(error.localizedDescription)
            }
        }
    }

    func disconnect(_ server: SMBServerConfig) async {
        connectionGenerations[server.id] = (connectionGenerations[server.id] ?? 0) &+ 1
        scanTasks[server.id]?.cancel()
        scanTasks[server.id] = nil
        let browser = browsers.removeValue(forKey: server.id)
        connectionStates[server.id] = .disconnected
        testStates[server.id] = .idle
        scanStates[server.id] = .idle
        if let browser {
            await browser.disconnect()
        }
    }

    func setBrowserForTesting(_ browser: SMBBrowser, forServerID serverID: String) {
        browsers[serverID] = browser
    }

    /// "Test connection": only meaningful once connected — round-trips an
    /// SMB2 Echo so a silently dropped session shows as failed rather than
    /// stale "Connected" state.
    func test(_ server: SMBServerConfig) async {
        guard let browser = browsers[server.id] else { return }
        testStates[server.id] = .testing
        let started = DispatchTime.now()
        do {
            try await browser.echo()
            let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000)
            testStates[server.id] = .reachable(latencyMs: elapsedMs)
        } catch {
            testStates[server.id] = .failed(error.localizedDescription)
        }
    }

    // MARK: - Scan

    /// Recursively walks `server.selectedShares` and indexes matched titles.
    /// Only meaningful once connected. Cancels a prior in-flight scan for the
    /// same server.
    func scan(_ server: SMBServerConfig) {
        guard let browser = browsers[server.id] else { return }
        let profileID = ProfileSettings.activeProfileID ?? "default"
        scanTasks[server.id]?.cancel()
        scanStates[server.id] = .scanning(found: 0, currentPath: "")

        scanTasks[server.id] = Task { [weak self] in
            guard let self else { return }
            do {
                let scanResult = try await SMBLibraryScanner.scan(
                    server: server,
                    browser: browser
                ) { found, path in
                    Task { @MainActor in
                        self.scanStates[server.id] = .scanning(found: found, currentPath: path)
                    }
                }
                try Task.checkCancellation()

                let resolution = await SMBLibraryResolver.resolve(scanResult.files, serverID: server.id)
                try Task.checkCancellation()
                // The index and the server list now belong to another profile:
                // the result would be saved there. Left as scanning, the server
                // would be skipped by the automatic scan back on its profile.
                guard (ProfileSettings.activeProfileID ?? "default") == profileID else {
                    scanStates[server.id] = .idle
                    return
                }

                SMBLibraryIndex.shared.replace(titles: resolution.titles, forServerID: server.id)

                var updatedServer = server
                updatedServer.lastScanDate = resolution.completedAt
                updatedServer.lastScanTitleCount = resolution.titles.count
                SMBServerStore.shared.upsert(updatedServer)

                scanStates[server.id] = .done(
                    SMBScanReport(
                        matchedTitles: resolution.titles.count,
                        matchedEpisodes: resolution.titles.reduce(0) { $0 + $1.files.count },
                        unmatched: resolution.unmatched,
                        skipped: scanResult.skippedCount
                    )
                )
            } catch is CancellationError {
                // A new scan or a disconnect superseded this one; leave state to them.
            } catch {
                scanStates[server.id] = .failed(error.localizedDescription)
            }
        }
    }

    func cancelScan(forServerID serverID: String) {
        scanTasks[serverID]?.cancel()
        scanTasks[serverID] = nil
    }

    // MARK: - Auth

    /// Builds the auth mode "Connect" already verified, from a saved server
    /// config's non-secret fields plus its Keychain password.
    func authMode(for server: SMBServerConfig) -> SMBAuthMode {
        switch server.authKind {
        case .anonymous:
            return .anonymous
        case .guest:
            return .guest
        case .credentials:
            return .user(
                name: server.username,
                password: SMBCredentialStore.password(forServerID: server.id),
                domain: server.domain
            )
        }
    }
}
