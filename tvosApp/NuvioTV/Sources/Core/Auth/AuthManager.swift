//
//  AuthManager.swift
//  NuvioTV
//
//  Observable orchestrator for the account system: global auth state, session
//  persistence, email sign-in/up, and the QR (TV) login start/poll/exchange
//  loop. Mirrors the Android AccountViewModel + AuthManager split.
//

import SwiftUI
import Combine
import UIKit
import Security

@MainActor
final class AuthManager: ObservableObject {
    /// Synchronous boundary for transient, account-bound consumers. Emit before replacing
    /// credentials or backend storage; a queued SwiftUI auth-state observer is too late.
    let contextWillChange = PassthroughSubject<Void, Never>()
    private struct AuthOperation: Equatable {
        let generation: Int
        let backendIdentity: String
    }

    private struct QROperation: Equatable {
        let generation: Int
        let authGeneration: Int
        let backendIdentity: String
    }

    // Global auth state.
    @Published private(set) var authState: AuthState = .loading

    /// The stored session is dead and only a fresh sign-in can revive it: the
    /// server refused the refresh token itself.
    ///
    /// Deliberately not the same as `.signedOut` — the account, its profiles and
    /// all local data are still here, and the user is still "signed in" as far
    /// as this Apple TV is concerned. What stopped working is sync, and without
    /// this flag it stops *silently*: every request answers "JWT expired", the
    /// pull never applies anything, and Home renders an account that looks empty
    /// rather than one that needs signing in again.
    @Published private(set) var sessionNeedsReauthentication = false {
        willSet {
            if newValue && !sessionNeedsReauthentication { contextWillChange.send(()) }
        }
    }

    // QR login UI state.
    @Published var qrImage: UIImage?
    /// The code polled and exchanged: the device code, or the legacy TV code.
    @Published var qrCode: String?
    /// The short code to type at `qrVerificationURI`; nil with the legacy sign-in.
    @Published var qrUserCode: String?
    @Published var qrVerificationURI: String?

    /// The code shown under the QR: the short code as `XXX-XXX`, or the
    /// legacy TV code when the server has no device sign-in.
    var qrDisplayCode: String? {
        if let short = qrUserCode, !short.isEmpty {
            return short.count == 6 ? "\(short.prefix(3))-\(short.dropFirst(3))" : short
        }
        guard let code = qrCode, !code.isEmpty else { return nil }
        return code
    }

    /// Where the short code is typed, without the scheme ("nuvio.tv/link").
    /// Nil with the legacy sign-in, whose code is not meant to be typed.
    var qrManualEntryLink: String? {
        guard let short = qrUserCode, !short.isEmpty else { return nil }
        let uri = qrVerificationURI.flatMap { $0.isEmpty ? nil : $0 } ?? AuthConfig.officialDeviceLoginWebBaseURL
        return uri.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }

    @Published var qrStatusMessage: String?
    @Published var qrExpiresAt: Date?

    // Shared.
    @Published var isBusy = false
    @Published var errorMessage: String?
    @Published private(set) var discoveredServer: DiscoveredServer?
    @Published private(set) var isDiscoveringServer = false

    private let store = SessionStore()
    private let configurationStore = ServerConfigurationStore()
    private let discoveryService = ServerDiscoveryService()
    /// Authoritative for the current process. Persistence is a restore aid, not
    /// a prerequisite for using a session that just authenticated successfully.
    private var currentSession: AuthSession?

    private var qrNonce: String?
    private var qrAnonAccessToken: String?
    private var pollTask: Task<Void, Never>?
    private var refreshTask: Task<AuthSession?, Never>?
    private var refreshOperation: AuthOperation?
    private var qrStartTask: Task<Void, Never>?
    private var authOperationGeneration = 0
    private var qrOperationGeneration = 0
    private var discoveryGeneration = 0
    private var discoveryInFlight = false

    var isAuthenticated: Bool { authState.isAuthenticated }
    var isBackendConfigured: Bool { AuthConfig.isConfigured }
    var serverCapabilities: ServerCapabilities { AuthConfig.capabilities }

    var currentEmail: String? {
        if case let .fullAccount(_, email) = authState { return email }
        return nil
    }

    /// Whether the login gate should be shown on launch (not signed in and the
    /// user hasn't previously chosen to continue without an account).
    var shouldShowLoginGate: Bool {
        !isAuthenticated && !store.didSkipLogin
    }

    /// Present in UserDefaults for as long as this install exists. UserDefaults
    /// dies with an app deletion but the Keychain does not, so a missing marker
    /// means a fresh install carrying a previous install's session.
    private static let installMarkerKey = "nuvio.auth.installMarker"

    init() {
        clearLeftoverSessionOnFreshInstall()
        restoreSession()
    }

    /// Deleting the app must mean a clean slate: without this, a reinstall
    /// restores the old account from the surviving Keychain item while every
    /// bit of local state (profiles, add-ons, watch data) is gone — a
    /// half-signed-in limbo. First launch of a fresh install drops any
    /// leftover session so the login gate shows.
    private func clearLeftoverSessionOnFreshInstall() {
        let defaults = UserDefaults.standard

        #if DEBUG && targetEnvironment(simulator)
        // `simctl install` can replace the app data container during an
        // iterative debug build even though the simulator Keychain survives.
        // Keep the Keychain session in that development-only case so a rebuild
        // does not repeatedly force the developer through TV sign-in.
        defaults.set(true, forKey: Self.installMarkerKey)
        return
        #endif

        guard !defaults.bool(forKey: Self.installMarkerKey) else { return }
        defaults.set(true, forKey: Self.installMarkerKey)
        store.clear()
        store.didSkipLogin = false
    }

    // MARK: - Session restore / persistence

    private func restoreSession() {
        guard let session = store.load() else {
            currentSession = nil
            authState = .signedOut
            return
        }
        guard session.backendIdentity == AuthConfig.backendIdentity || (session.backendIdentity == nil && !AuthConfig.isCustom) else {
            store.clear()
            store.didSkipLogin = false
            authState = .signedOut
            return
        }
        currentSession = session
        authState = .fullAccount(userId: session.userId, email: session.email ?? "")
        if session.isExpired {
            Task { _ = await self.refreshSessionForSync() }
        }
    }

    func currentSessionForSync() -> AuthSession? {
        if let currentSession { return currentSession }
        let restored = store.load()
        currentSession = restored
        return restored
    }

    func validSessionForSync(validateWithServer: Bool = false) async -> AuthSession? {
        guard let session = currentSessionForSync() else { return nil }
        var candidate = session
        var attemptedRefresh = false
        if session.isExpired {
            attemptedRefresh = true
            // A malformed/stale local expiry must not discard an access token
            // that the server still accepts. Prefer a refresh, but validate the
            // existing token below when refreshing is temporarily unavailable.
            if let refreshed = await refreshSessionForSync() {
                candidate = refreshed
            } else if sessionNeedsReauthentication {
                // The refresh token was refused outright. Handing the caller a
                // token that is past its own expiry only buys one "JWT expired"
                // per request, which is what made a dead session look like an
                // empty account.
                return nil
            }
        }
        let operation = currentAuthOperation()
        guard isSession(candidate, for: operation) else { return nil }
        guard validateWithServer else { return candidate }

        let service = makeService()

        do {
            _ = try await service.getUser(accessToken: candidate.accessToken, timeout: 20)
            guard isCurrent(operation) else { return nil }
            return candidate
        } catch let error as AuthError where Self.isCredentialRejection(error) {
            // The server is authoritative. A token can be revoked/rejected
            // before its locally stored expiry, so refresh once on a real
            // rejection. Matching 401 alone was not enough: GoTrue answers 403
            // (`bad_jwt`) for an expired access token, which fell through to the
            // permissive branch below and kept the dead token in play.
            guard !attemptedRefresh else { return nil }
            return await refreshSessionForSync()
        } catch {
            // A transient validation outage should not discard a locally valid
            // session; the sync request will surface its own network failure.
            return isCurrent(operation) ? candidate : nil
        }
    }

    /// Whether a failure means the credential itself was refused, as opposed to
    /// the request never reaching a verdict. GoTrue answers 400 (`invalid_grant`)
    /// or 401 for a refused refresh token and 403 (`bad_jwt`) for an expired
    /// access token; PostgREST answers 401. Anything else — offline, DNS, 5xx —
    /// says nothing about the session and must never cost the user their login.
    private static func isCredentialRejection(_ error: AuthError) -> Bool {
        guard let statusCode = error.statusCode else { return false }
        return [400, 401, 403].contains(statusCode)
    }

    func refreshSessionForSync() async -> AuthSession? {
        if let refreshTask, let operation = refreshOperation {
            guard let refreshed = await refreshTask.value,
                  isCurrent(operation), isAuthenticated else { return nil }
            if currentSession?.refreshToken != refreshed.refreshToken {
                apply(session: refreshed)
            }
            return refreshed
        }

        guard let session = currentSessionForSync() else { return nil }
        let operation = currentAuthOperation()
        guard isSession(session, for: operation) else { return nil }
        let service = makeService()
        let task = Task { [weak self, service] () -> AuthSession? in
            do {
                return try await service.refresh(refreshToken: session.refreshToken)
            } catch {
                // Only the server refusing the refresh token is fatal: a TV that
                // is merely offline must not be told to sign in again.
                if let self, self.isCurrent(operation),
                   let authError = error as? AuthError, Self.isCredentialRejection(authError) {
                    self.sessionNeedsReauthentication = true
                    print("Nuvio session cannot be renewed (\(authError.message)). Sign in again to resume sync.")
                }
                return nil
            }
        }
        refreshTask = task
        refreshOperation = operation
        guard let refreshed = await task.value else {
            if refreshOperation == operation {
                refreshTask = nil
                refreshOperation = nil
            }
            return nil
        }
        guard refreshOperation == operation else { return nil }
        refreshTask = nil
        refreshOperation = nil
        // Never resurrect a session after sign-out while refresh was in flight.
        guard isAuthenticated, isCurrent(operation) else { return nil }
        // A caller that joined this refresh can resume first and apply its session.
        if currentSession == refreshed { return refreshed }
        guard currentSession?.refreshToken == session.refreshToken else { return nil }
        apply(session: refreshed)
        return refreshed
    }

    private func apply(session: AuthSession) {
        guard isSession(session, for: currentAuthOperation()) else { return }
        if currentSession?.userId != session.userId { contextWillChange.send(()) }
        currentSession = session
        // A working session, however it was obtained, retires the warning.
        sessionNeedsReauthentication = false
        if !store.save(session) {
            // Do not strand a successful login on Home just because secure
            // persistence is unavailable in this simulator/install. The live
            // in-memory session remains valid for all sync requests.
            print("Nuvio session is active, but secure persistence failed.")
        }
        authState = .fullAccount(userId: session.userId, email: session.email ?? "")
    }

    // MARK: - Skip / sign out

    func skipLogin() {
        store.didSkipLogin = true
    }

    func requireLogin() {
        store.didSkipLogin = false
        if !isAuthenticated {
            authState = .signedOut
        }
    }

    func signOut() {
        contextWillChange.send(())
        let operation = beginAuthOperation()
        let service = makeService()
        pollTask?.cancel()
        qrStartTask?.cancel()
        refreshTask?.cancel()
        refreshTask = nil
        refreshOperation = nil
        let session = currentSession ?? store.load()
        currentSession = nil
        store.clear()
        store.didSkipLogin = false
        // Saved Continue Watching rows belong to the account that signed out.
        RemoteContinueWatchingRowCache.removeAll()
        clearQrState()
        sessionNeedsReauthentication = false
        authState = .signedOut
        Task { [weak self, service] in
            guard let self, let accessToken = session?.accessToken, self.isCurrent(operation) else { return }
            try? await service.signOut(accessToken: accessToken)
        }
    }

    func discoverCustomServer(input: String) async {
        discoveryGeneration &+= 1
        let operation = discoveryGeneration
        discoveryInFlight = true
        isDiscoveringServer = true
        errorMessage = nil
        discoveredServer = nil
        do {
            let discovered = try await discoveryService.discover(input: input)
            guard isCurrentDiscovery(operation) else { return }
            discoveredServer = discovered
        } catch {
            guard isCurrentDiscovery(operation) else { return }
            discoveredServer = nil
            errorMessage = friendly(error)
        }
        guard isCurrentDiscovery(operation) else { return }
        isDiscoveringServer = false
        discoveryInFlight = false
    }

    func clearDiscoveredServer() {
        discoveryGeneration &+= 1
        discoveredServer = nil
        errorMessage = nil
        if discoveryInFlight {
            discoveryInFlight = false
            isDiscoveringServer = false
        }
    }

    @discardableResult
    func activateCustomConfiguration(_ configuration: ServerConfiguration) -> Bool {
        contextWillChange.send(())
        invalidateAuthOperations()
        clearQrState()
        discoveredServer = nil
        currentSession = nil
        store.clear()
        store.didSkipLogin = false
        guard configurationStore.save(configuration) else {
            errorMessage = "Could not save the server configuration."
            return false
        }
        sessionNeedsReauthentication = false
        errorMessage = nil
        authState = .signedOut
        return true
    }

    func useOfficialServer() {
        contextWillChange.send(())
        invalidateAuthOperations()
        clearQrState()
        currentSession = nil
        store.clear()
        store.didSkipLogin = false
        configurationStore.clear()
        discoveredServer = nil
        sessionNeedsReauthentication = false
        errorMessage = nil
        authState = .signedOut
    }

    // MARK: - Email

    func signIn(email: String, password: String) async {
        await runEmail { service in
            try await service.signInWithEmail(email: email, password: password)
        }
    }

    func signUp(email: String, password: String) async {
        await runEmail { service in
            try await service.signUpWithEmail(email: email, password: password)
        }
    }

    private func runEmail(_ op: @escaping (AuthService) async throws -> AuthSession) async {
        guard ensureConfigured() else { return }
        guard AuthConfig.capabilities.emailPasswordAuth else {
            errorMessage = "Email sign-in is not supported by this server."
            return
        }
        let operation = beginAuthOperation()
        let service = makeService()
        isBusy = true
        errorMessage = nil
        do {
            let session = try await op(service)
            guard isCurrent(operation) else { return }
            apply(session: session)
        } catch {
            guard isCurrent(operation) else { return }
            errorMessage = friendly(error)
        }
        if isCurrent(operation) { isBusy = false }
    }

    // MARK: - QR login

    func startQrLogin(force: Bool = false) {
        guard ensureConfigured() else { return }
        guard AuthConfig.capabilities.tvLogin else {
            stopQrLogin()
            clearQrState()
            errorMessage = "QR sign-in is not supported by this server."
            return
        }

        // Reuse the current pending session when possible: every fresh start
        // consumes an anonymous sign-in plus a TV-login session server-side,
        // and both are rate-limited. Re-entering the screen or toggling
        // QR/Email must not mint new sessions while one is still valid;
        // only the explicit Refresh QR button forces a new one.
        if !force,
           let expires = qrExpiresAt, expires.timeIntervalSinceNow > 30,
           qrCode != nil, qrNonce != nil, qrAnonAccessToken != nil, qrImage != nil {
            qrStatusMessage = "Waiting for approval on your phone…"
            startPolling(
                intervalSeconds: 2,
                operation: currentAuthOperation(),
                qrOperation: beginQROperation(),
                service: makeService()
            )
            return
        }

        let operation = beginAuthOperation()
        let qrOperation = beginQROperation()
        let service = makeService()
        pollTask?.cancel()
        qrStartTask?.cancel()
        clearQrState()
        isBusy = true
        errorMessage = nil
        qrStatusMessage = "Preparing QR login…"

        let nonce = Self.makeNonce()
        qrNonce = nonce

        qrStartTask = Task { [weak self, service] in
            do {
                let anon = try await service.signInAnonymously()
                guard let self,
                      self.isCurrent(operation),
                      self.isCurrent(qrOperation) else { return }
                self.qrAnonAccessToken = anon.accessToken
                let pollInterval: Int
                if let device = try await service.startDeviceLoginSession(
                    accessToken: anon.accessToken,
                    deviceNonce: nonce,
                    deviceName: Self.deviceName
                ) {
                    guard self.isCurrent(operation), self.isCurrent(qrOperation) else { return }
                    self.qrCode = device.deviceCode
                    self.qrUserCode = device.userCode
                    self.qrVerificationURI = device.verificationURI
                    self.qrImage = QRCode.image(from: device.verificationURIComplete)
                    self.qrExpiresAt = Self.parseDate(device.expiresAt)
                    pollInterval = device.pollIntervalSeconds
                } else {
                    let start = try await service.startTvLoginSession(
                        accessToken: anon.accessToken,
                        deviceNonce: nonce,
                        deviceName: Self.deviceName
                    )
                    guard self.isCurrent(operation), self.isCurrent(qrOperation) else { return }
                    self.qrCode = start.code
                    self.qrUserCode = nil
                    self.qrVerificationURI = nil
                    self.qrImage = QRCode.image(from: start.webUrl)
                    self.qrExpiresAt = Self.parseDate(start.expiresAt)
                    pollInterval = start.pollIntervalSeconds
                }
                self.qrStatusMessage = "Scan QR, approve in browser, then return here."
                self.isBusy = false
                self.startPolling(
                    intervalSeconds: max(pollInterval, 2),
                    operation: operation,
                    qrOperation: qrOperation,
                    service: service
                )
            } catch {
                guard let self,
                      self.isCurrent(operation),
                      self.isCurrent(qrOperation) else { return }
                self.errorMessage = self.friendly(error)
                self.qrStatusMessage = "Failed to start QR login"
                self.isBusy = false
            }
        }
    }

    func stopQrLogin() {
        qrOperationGeneration &+= 1
        pollTask?.cancel()
        pollTask = nil
        qrStartTask?.cancel()
        qrStartTask = nil
        isBusy = false
    }

    private func startPolling(
        intervalSeconds: Int,
        operation: AuthOperation? = nil,
        qrOperation: QROperation? = nil,
        service: AuthService? = nil
    ) {
        pollTask?.cancel()
        let operation = operation ?? currentAuthOperation()
        let qrOperation = qrOperation ?? currentQROperation()
        let service = service ?? makeService()
        pollTask = Task { [weak self, service] in
            var interval = intervalSeconds
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
                if Task.isCancelled { return }
                guard let self else { return }
                guard self.isCurrent(operation), self.isCurrent(qrOperation) else { return }
                interval = await self.pollOnce(
                    currentInterval: interval,
                    operation: operation,
                    qrOperation: qrOperation,
                    service: service
                )
            }
        }
    }

    /// Runs a single poll; returns the (possibly updated) poll interval.
    private func pollOnce(
        currentInterval: Int,
        operation: AuthOperation,
        qrOperation: QROperation,
        service: AuthService
    ) async -> Int {
        guard isCurrent(operation), isCurrent(qrOperation) else { return currentInterval }
        guard let code = qrCode, let nonce = qrNonce, let anon = qrAnonAccessToken else {
            return currentInterval
        }
        do {
            let result = try await service.pollTvLoginSession(accessToken: anon, code: code, deviceNonce: nonce)
            guard isCurrent(operation), isCurrent(qrOperation) else { return currentInterval }
            var interval = currentInterval
            if let secs = result.pollIntervalSeconds { interval = max(secs, 2) }
            if let exp = result.expiresAt.flatMap(Self.parseDate) { qrExpiresAt = exp }

            switch result.status.lowercased() {
            case "approved":
                qrStatusMessage = "Login approved. Finishing sign in…"
                await exchange(
                    code: code,
                    nonce: nonce,
                    anon: anon,
                    operation: operation,
                    qrOperation: qrOperation,
                    service: service
                )
                pollTask?.cancel()
                pollTask = nil
            case "pending":
                qrStatusMessage = "Waiting for approval on your phone…"
            case "expired", "used", "cancelled":
                qrStatusMessage = "QR login expired. Generate a new code."
                // Dead session: drop the expiry so the reuse path in
                // startQrLogin() can't resurrect it.
                qrExpiresAt = nil
                pollTask?.cancel()
                pollTask = nil
            default:
                qrStatusMessage = "Status: \(result.status)"
            }
            return interval
        } catch {
            guard isCurrent(operation), isCurrent(qrOperation) else { return currentInterval }
            errorMessage = friendly(error)
            return currentInterval
        }
    }

    private func exchange(
        code: String,
        nonce: String,
        anon: String,
        operation: AuthOperation,
        qrOperation: QROperation,
        service: AuthService
    ) async {
        isBusy = true
        do {
            let session = try await service.exchangeTvLoginSession(accessToken: anon, code: code, deviceNonce: nonce)
            guard isCurrent(operation), isCurrent(qrOperation) else { return }
            apply(session: session)
            qrStatusMessage = "Signed in successfully"
            clearQrState()
        } catch {
            guard isCurrent(operation), isCurrent(qrOperation) else { return }
            errorMessage = friendly(error)
            qrStatusMessage = "Could not complete QR sign in"
        }
        if isCurrent(operation) { isBusy = false }
    }

    private func clearQrState() {
        qrImage = nil
        qrCode = nil
        qrUserCode = nil
        qrVerificationURI = nil
        qrExpiresAt = nil
        qrNonce = nil
        qrAnonAccessToken = nil
    }

    private func beginAuthOperation() -> AuthOperation {
        authOperationGeneration &+= 1
        return currentAuthOperation()
    }

    private func currentAuthOperation() -> AuthOperation {
        AuthOperation(
            generation: authOperationGeneration,
            backendIdentity: AuthConfig.backendIdentity
        )
    }

    private func beginQROperation() -> QROperation {
        qrOperationGeneration &+= 1
        return currentQROperation()
    }

    private func currentQROperation() -> QROperation {
        QROperation(
            generation: qrOperationGeneration,
            authGeneration: authOperationGeneration,
            backendIdentity: AuthConfig.backendIdentity
        )
    }

    private func makeService() -> AuthService {
        AuthService(configuration: AuthConfig.currentConfiguration)
    }

    private func isSession(_ session: AuthSession, for operation: AuthOperation) -> Bool {
        session.backendIdentity == operation.backendIdentity ||
            (session.backendIdentity == nil && !AuthConfig.isCustom)
    }

    private func invalidateAuthOperations() {
        authOperationGeneration &+= 1
        qrOperationGeneration &+= 1
        pollTask?.cancel()
        pollTask = nil
        qrStartTask?.cancel()
        qrStartTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        refreshOperation = nil
        discoveryGeneration &+= 1
        discoveryInFlight = false
        isDiscoveringServer = false
        isBusy = false
    }

    private func isCurrent(_ operation: AuthOperation) -> Bool {
        authOperationGeneration == operation.generation && AuthConfig.backendIdentity == operation.backendIdentity
    }

    private func isCurrent(_ operation: QROperation) -> Bool {
        qrOperationGeneration == operation.generation &&
            authOperationGeneration == operation.authGeneration &&
            AuthConfig.backendIdentity == operation.backendIdentity
    }

    private func isCurrentDiscovery(_ operation: Int) -> Bool {
        discoveryGeneration == operation
    }

    // MARK: - Helpers

    @discardableResult
    private func ensureConfigured() -> Bool {
        if AuthConfig.isConfigured { return true }
        errorMessage = "Account sign-in is unavailable because no server is configured."
        return false
    }

    private func friendly(_ error: Error) -> String {
        (error as? AuthError)?.message ?? error.localizedDescription
    }

    private static var deviceName: String {
        UIDevice.current.name
    }

    private static func makeNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static func parseDate(_ s: String) -> Date? {
        if let d = isoFormatter.date(from: s) { return d }
        return ISO8601DateFormatter().date(from: s)
    }
}

/// Keychain-backed session persistence. The old UserDefaults key is migrated
/// once so existing installs do not lose a session when upgrading.
struct SessionStore {
    private let legacySessionKey = "nuvio.auth.session"
    private let skipKey = "nuvio.auth.skippedLogin"
    private let keychainService = "com.nuvio.app.tv.auth"
    private let keychainAccount = "session"
    private let defaults = UserDefaults.standard

    func load() -> AuthSession? {
        if let data = loadKeychainData(),
           let session = try? JSONDecoder().decode(AuthSession.self, from: data) {
            return session
        }
        return migrateLegacySession()
    }

    @discardableResult
    func save(_ session: AuthSession) -> Bool {
        guard let data = try? JSONEncoder().encode(session) else { return false }
        let saved = saveKeychainData(data)
        didSkipLogin = false
        return saved
    }

    func clear() {
        deleteKeychainData()
        defaults.removeObject(forKey: legacySessionKey)
    }

    var didSkipLogin: Bool {
        get { defaults.bool(forKey: skipKey) }
        nonmutating set { defaults.set(newValue, forKey: skipKey) }
    }

    private func migrateLegacySession() -> AuthSession? {
        guard let data = defaults.data(forKey: legacySessionKey),
              let session = try? JSONDecoder().decode(AuthSession.self, from: data) else {
            return nil
        }
        if saveKeychainData(data) {
            defaults.removeObject(forKey: legacySessionKey)
        }
        return session
    }

    private var keychainQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
    }

    private func loadKeychainData() -> Data? {
        var query = keychainQuery
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    private func saveKeychainData(_ data: Data) -> Bool {
        var addQuery = keychainQuery
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        addQuery[kSecValueData as String] = data

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecDuplicateItem {
            return SecItemUpdate(
                keychainQuery as CFDictionary,
                [kSecValueData as String: data] as CFDictionary
            ) == errSecSuccess
        }
        return status == errSecSuccess
    }

    private func deleteKeychainData() {
        SecItemDelete(keychainQuery as CFDictionary)
    }
}
