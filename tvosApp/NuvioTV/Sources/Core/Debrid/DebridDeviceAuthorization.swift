import Combine
import Foundation

/// Providers with the Android TV-style QR/device-code sign-in flow.
enum DebridAccountProvider: String, CaseIterable, Identifiable {
    case realDebrid
    case torbox
    case premiumize

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .realDebrid: return "Real-Debrid"
        case .torbox: return "TorBox"
        case .premiumize: return "Premiumize"
        }
    }

    var debridKind: DebridProviderKind {
        switch self {
        case .realDebrid: return .realDebrid
        case .torbox: return .torbox
        case .premiumize: return .premiumize
        }
    }
}

/// The short-lived approval information shown on the Apple TV.
struct DebridDeviceAuthorization: Equatable {
    let provider: DebridAccountProvider
    let deviceCode: String
    let userCode: String
    /// Full link, used as a fallback when the friendly link is not available.
    let verificationURL: String
    /// The link encoded into the QR code and displayed under it.
    let friendlyVerificationURL: String
    let pollingInterval: TimeInterval
    let expiresAt: Date?
}

struct RealDebridOAuthSession: Equatable, Sendable {
    let accessToken: String
    let refreshToken: String
    let clientID: String
    let clientSecret: String
    let expiresAt: Date?
}

enum DebridDeviceAuthorizationResult {
    case authorized(String)
    case authorizedRealDebrid(RealDebridOAuthSession)
    case pending
    case expired
    case failed(String?)
}

enum DebridCredentials {
    static func token(
        for kind: DebridProviderKind,
        store: UserDefaults,
        profileScope: String? = nil,
        keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared
    ) -> String {
        let providerKey: String?
        switch kind {
        case .torbox: providerKey = SettingsKey.torboxAccessToken
        case .premiumize: providerKey = SettingsKey.premiumizeAccessToken
        case .realDebrid: providerKey = SettingsKey.realDebridAccessToken
        case .none, .allDebrid, .debridLink: providerKey = nil
        }

        let providerValue = providerKey.flatMap {
            ProviderCredentialStore.string(forKey: $0, in: store, profileScope: profileScope, keychain: keychain)
        }
        let providerToken = providerValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !providerToken.isEmpty { return providerToken }

        // Retain existing manual credentials after upgrading to the debrid UI.
        guard DebridProviderKind(settingsValue: store.string(forKey: SettingsKey.debridProvider)) == kind else {
            return ""
        }
        return (ProviderCredentialStore.string(
            forKey: SettingsKey.debridApiKey,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func token(
        for provider: DebridAccountProvider,
        store: UserDefaults,
        profileScope: String? = nil,
        keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared
    ) -> String {
        token(for: provider.debridKind, store: store, profileScope: profileScope, keychain: keychain)
    }

    @discardableResult
    static func save(
        _ token: String,
        for provider: DebridAccountProvider,
        store: UserDefaults,
        profileScope: String? = nil,
        keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared
    ) -> Bool {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let key: String
        switch provider {
        case .torbox: key = SettingsKey.torboxAccessToken
        case .premiumize: key = SettingsKey.premiumizeAccessToken
        case .realDebrid: key = SettingsKey.realDebridAccessToken
        }
        guard ProviderCredentialStore.set(value, forKey: key, in: store, profileScope: profileScope, keychain: keychain) else {
            return false
        }

        if provider == .realDebrid {
            clearRealDebridOAuthMetadata(in: store, profileScope: profileScope, keychain: keychain)
        }

        // Keep the legacy selected-provider value in step with a new device
        // connection so stream resolution works immediately.
        store.set(provider.debridKind.rawValue, forKey: SettingsKey.debridProvider)
        _ = ProviderCredentialStore.set(value, forKey: SettingsKey.debridApiKey, in: store, profileScope: profileScope, keychain: keychain)
        markNeedsReconnect(false, for: provider.debridKind, store: store)
        return true
    }

    @discardableResult
    static func saveRealDebridOAuth(
        _ session: RealDebridOAuthSession,
        store: UserDefaults,
        profileScope: String? = nil,
        keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared
    ) -> Bool {
        let accessToken = session.accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let refreshToken = session.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientID = session.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = session.clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accessToken.isEmpty, !refreshToken.isEmpty, !clientID.isEmpty, !clientSecret.isEmpty else {
            return false
        }
        guard ProviderCredentialStore.set(
            accessToken,
            forKey: SettingsKey.realDebridAccessToken,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ) else { return false }
        guard ProviderCredentialStore.set(
            refreshToken,
            forKey: SettingsKey.realDebridRefreshToken,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ),
        ProviderCredentialStore.set(
            clientID,
            forKey: SettingsKey.realDebridClientID,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ),
        ProviderCredentialStore.set(
            clientSecret,
            forKey: SettingsKey.realDebridClientSecret,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ) else { return false }

        if let expiresAt = session.expiresAt {
            store.set(expiresAt.timeIntervalSince1970, forKey: SettingsKey.realDebridTokenExpiresAt)
        } else {
            store.removeObject(forKey: SettingsKey.realDebridTokenExpiresAt)
        }

        store.set(DebridProviderKind.realDebrid.rawValue, forKey: SettingsKey.debridProvider)
        _ = ProviderCredentialStore.set(
            accessToken,
            forKey: SettingsKey.debridApiKey,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        )
        markNeedsReconnect(false, for: .realDebrid, store: store)
        return true
    }

    static func realDebridOAuthSession(
        in store: UserDefaults,
        profileScope: String? = nil,
        keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared
    ) -> RealDebridOAuthSession? {
        let accessToken = token(for: DebridProviderKind.realDebrid, store: store, profileScope: profileScope, keychain: keychain)
        let refreshToken = (ProviderCredentialStore.string(
            forKey: SettingsKey.realDebridRefreshToken,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let clientID = (ProviderCredentialStore.string(
            forKey: SettingsKey.realDebridClientID,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = (ProviderCredentialStore.string(
            forKey: SettingsKey.realDebridClientSecret,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !refreshToken.isEmpty, !clientID.isEmpty, !clientSecret.isEmpty else { return nil }
        let expiresAt = (store.object(forKey: SettingsKey.realDebridTokenExpiresAt) as? Double)
            .map { Date(timeIntervalSince1970: $0) }
        return RealDebridOAuthSession(
            accessToken: accessToken,
            refreshToken: refreshToken,
            clientID: clientID,
            clientSecret: clientSecret,
            expiresAt: expiresAt
        )
    }

    static func remove(
        provider: DebridAccountProvider,
        store: UserDefaults,
        profileScope: String? = nil,
        keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared
    ) {
        let key: String
        switch provider {
        case .torbox: key = SettingsKey.torboxAccessToken
        case .premiumize: key = SettingsKey.premiumizeAccessToken
        case .realDebrid: key = SettingsKey.realDebridAccessToken
        }
        guard ProviderCredentialStore.set(nil, forKey: key, in: store, profileScope: profileScope, keychain: keychain) else {
            return
        }

        if provider == .realDebrid {
            clearRealDebridOAuthMetadata(in: store, profileScope: profileScope, keychain: keychain)
        }
        markNeedsReconnect(false, for: provider.debridKind, store: store)

        let selected = DebridProviderKind(settingsValue: store.string(forKey: SettingsKey.debridProvider))
        guard selected == provider.debridKind else { return }
        _ = ProviderCredentialStore.set(nil, forKey: SettingsKey.debridApiKey, in: store, profileScope: profileScope, keychain: keychain)
        store.set(DebridProviderKind.none.rawValue, forKey: SettingsKey.debridProvider)
    }

    static func needsReconnect(for kind: DebridProviderKind, store: UserDefaults) -> Bool {
        rejectedProviders(in: store).contains(kind.rawValue)
    }

    static func rejectedProviders(in store: UserDefaults) -> Set<String> {
        guard let values = store.stringArray(forKey: SettingsKey.debridAuthRejectedProviders) else {
            return []
        }
        return Set(values)
    }

    static func markNeedsReconnect(_ needed: Bool, for kind: DebridProviderKind, store: UserDefaults) {
        guard kind.hasResolver else { return }
        var current = rejectedProviders(in: store)
        let changed = needed ? current.insert(kind.rawValue).inserted : (current.remove(kind.rawValue) != nil)
        guard changed else { return }
        if current.isEmpty {
            store.removeObject(forKey: SettingsKey.debridAuthRejectedProviders)
        } else {
            store.set(current.sorted(), forKey: SettingsKey.debridAuthRejectedProviders)
        }
    }

    private static func clearRealDebridOAuthMetadata(
        in store: UserDefaults,
        profileScope: String?,
        keychain: ProviderCredentialKeychain
    ) {
        _ = ProviderCredentialStore.set(nil, forKey: SettingsKey.realDebridRefreshToken, in: store, profileScope: profileScope, keychain: keychain)
        _ = ProviderCredentialStore.set(nil, forKey: SettingsKey.realDebridClientID, in: store, profileScope: profileScope, keychain: keychain)
        _ = ProviderCredentialStore.set(nil, forKey: SettingsKey.realDebridClientSecret, in: store, profileScope: profileScope, keychain: keychain)
        store.removeObject(forKey: SettingsKey.realDebridTokenExpiresAt)
    }
}

/// Premiumize device OAuth only works with a private registered client id.
/// There is no Real-Debrid-style public open-source client — default is API key entry.
enum PremiumizeOAuthConfiguration {
    static var clientID: String {
        (Bundle.main.object(forInfoDictionaryKey: "PREMIUMIZE_CLIENT_ID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// When false (the normal open-source build), Settings uses API-key paste instead of QR.
    static var isDeviceOAuthConfigured: Bool { !clientID.isEmpty }
}

private enum DebridDeviceAuthorizationError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        }
    }
}

/// Device-authorization clients for Real-Debrid, TorBox, and optional Premiumize OAuth.
struct DebridDeviceAuthorizationService {
    private let session: URLSession
    private let decoder = JSONDecoder()

    /// Public Real-Debrid open-source client id (scopes: unrestrict, torrents, downloads, user).
    private static let realDebridOpenSourceClientID = "X245A4XAIBGVM"

    init(session: URLSession = .shared) {
        self.session = session
    }

    func start(provider: DebridAccountProvider) async throws -> DebridDeviceAuthorization {
        switch provider {
        case .realDebrid: return try await startRealDebrid()
        case .torbox: return try await startTorbox()
        case .premiumize: return try await startPremiumize()
        }
    }

    func redeem(_ authorization: DebridDeviceAuthorization) async -> DebridDeviceAuthorizationResult {
        do {
            switch authorization.provider {
            case .realDebrid: return try await redeemRealDebrid(deviceCode: authorization.deviceCode)
            case .torbox: return try await redeemTorbox(deviceCode: authorization.deviceCode)
            case .premiumize: return try await redeemPremiumize(deviceCode: authorization.deviceCode)
            }
        } catch is CancellationError {
            return .pending
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Real-Debrid (open-source device OAuth)

    private func startRealDebrid() async throws -> DebridDeviceAuthorization {
        var components = URLComponents(string: "https://api.real-debrid.com/oauth/v2/device/code")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: Self.realDebridOpenSourceClientID),
            URLQueryItem(name: "new_credentials", value: "yes")
        ]
        guard let url = components.url else {
            throw DebridDeviceAuthorizationError.message("Invalid Real-Debrid sign-in URL.")
        }

        let (data, response) = try await data(for: URLRequest(url: url))
        let auth = try decoder.decode(RealDebridDeviceStart.self, from: data)
        guard (200...299).contains(response.statusCode),
              let deviceCode = auth.deviceCode?.nonEmpty,
              let userCode = auth.userCode?.nonEmpty,
              let verificationURL = auth.verificationURL?.nonEmpty else {
            throw DebridDeviceAuthorizationError.message(
                auth.errorDescription ?? auth.error ?? "Real-Debrid could not start account linking."
            )
        }

        return DebridDeviceAuthorization(
            provider: .realDebrid,
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURL: verificationURL,
            friendlyVerificationURL: verificationURL,
            pollingInterval: TimeInterval(max(auth.interval ?? 5, 1)),
            expiresAt: auth.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) }
        )
    }

    private func redeemRealDebrid(deviceCode: String) async throws -> DebridDeviceAuthorizationResult {
        // Open-source flow: poll /device/credentials until user-bound client secrets appear,
        // then exchange them + device_code for an access token.
        var components = URLComponents(string: "https://api.real-debrid.com/oauth/v2/device/credentials")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: Self.realDebridOpenSourceClientID),
            URLQueryItem(name: "code", value: deviceCode)
        ]
        guard let credentialsURL = components.url else { return .failed("Invalid Real-Debrid credentials URL.") }

        let (data, response) = try await data(for: URLRequest(url: credentialsURL))
        let credentials = try? decoder.decode(RealDebridDeviceCredentials.self, from: data)

        if let clientID = credentials?.clientID?.nonEmpty,
           let clientSecret = credentials?.clientSecret?.nonEmpty {
            return try await exchangeRealDebridToken(
                deviceCode: deviceCode,
                clientID: clientID,
                clientSecret: clientSecret
            )
        }

        let message = [
            credentials?.error,
            credentials?.errorDescription,
            String(data: data, encoding: .utf8)
        ]
        .compactMap { $0?.lowercased() }
        .joined(separator: " ")

        if message.contains("pending") || message.contains("slow") ||
            message.contains("not authorized") || message.contains("waiting") ||
            [400, 403, 404, 409, 425].contains(response.statusCode) {
            return .pending
        }
        if message.contains("expired") || response.statusCode == 410 { return .expired }
        if (200...299).contains(response.statusCode) {
            // Unexpected success payload without credentials — keep waiting.
            return .pending
        }
        return .failed(credentials?.errorDescription ?? credentials?.error ?? "Real-Debrid authorization failed.")
    }

    private func exchangeRealDebridToken(
        deviceCode: String,
        clientID: String,
        clientSecret: String
    ) async throws -> DebridDeviceAuthorizationResult {
        let (data, response) = try await formRequest(
            url: URL(string: "https://api.real-debrid.com/oauth/v2/token")!,
            fields: [
                "client_id": clientID,
                "client_secret": clientSecret,
                "code": deviceCode,
                "grant_type": "http://oauth.net/grant_type/device/1.0"
            ]
        )
        let token = try? decoder.decode(RealDebridDeviceToken.self, from: data)
        if (200...299).contains(response.statusCode), let accessToken = token?.accessToken?.nonEmpty {
            if let refreshToken = token?.refreshToken?.nonEmpty {
                let expiresAt = token?.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) }
                return .authorizedRealDebrid(RealDebridOAuthSession(
                    accessToken: accessToken,
                    refreshToken: refreshToken,
                    clientID: clientID,
                    clientSecret: clientSecret,
                    expiresAt: expiresAt
                ))
            }
            return .authorized(accessToken)
        }

        switch token?.error?.lowercased() {
        case "authorization_pending", "slow_down": return .pending
        case "expired_token", "access_denied": return .expired
        default:
            return .failed(token?.errorDescription ?? token?.error ?? String(data: data, encoding: .utf8))
        }
    }

    private func startTorbox() async throws -> DebridDeviceAuthorization {
        var components = URLComponents(string: "https://api.torbox.app/v1/api/user/auth/device/start")!
        components.queryItems = [URLQueryItem(name: "app", value: "Nuvio")]
        guard let url = components.url else { throw DebridDeviceAuthorizationError.message("Invalid Torbox sign-in URL.") }

        let (data, response) = try await data(for: URLRequest(url: url))
        let envelope = try decoder.decode(TorboxEnvelope<TorboxDeviceStart>.self, from: data)
        guard (200...299).contains(response.statusCode), envelope.success != false,
              let auth = envelope.data,
              let deviceCode = auth.deviceCode?.nonEmpty,
              let userCode = auth.code?.nonEmpty,
              let verificationURL = auth.verificationURL?.nonEmpty else {
            throw DebridDeviceAuthorizationError.message(envelope.detail ?? envelope.error ?? "Torbox could not start account linking.")
        }

        return DebridDeviceAuthorization(
            provider: .torbox,
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURL: verificationURL,
            friendlyVerificationURL: auth.friendlyVerificationURL?.nonEmpty ?? verificationURL,
            pollingInterval: TimeInterval(max(auth.interval ?? 5, 1)),
            expiresAt: Self.date(from: auth.expiresAt)
        )
    }

    private func redeemTorbox(deviceCode: String) async throws -> DebridDeviceAuthorizationResult {
        let url = URL(string: "https://api.torbox.app/v1/api/user/auth/device/token")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(TorboxDeviceTokenRequest(deviceCode: deviceCode))

        let (data, response) = try await data(for: request)
        let envelope = try? decoder.decode(TorboxEnvelope<TorboxDeviceToken>.self, from: data)
        if (200...299).contains(response.statusCode), envelope?.success != false,
           let token = envelope?.data?.accessToken?.nonEmpty {
            return .authorized(token)
        }

        let message = [envelope?.error, envelope?.detail, String(data: data, encoding: .utf8)]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        if message.contains("pending") || message.contains("not authorized") ||
            message.contains("not been used") || message.contains("not used yet") ||
            message.contains("scan the code") || [404, 409, 425].contains(response.statusCode) {
            return .pending
        }
        if message.contains("expired") || response.statusCode == 410 { return .expired }
        return .failed(envelope?.detail ?? envelope?.error)
    }

    private func startPremiumize() async throws -> DebridDeviceAuthorization {
        let clientID = try premiumizeClientID()
        let (data, response) = try await formRequest(
            url: URL(string: "https://www.premiumize.me/token")!,
            fields: ["response_type": "device_code", "client_id": clientID]
        )
        let auth = try decoder.decode(PremiumizeDeviceStart.self, from: data)
        guard (200...299).contains(response.statusCode),
              let deviceCode = auth.deviceCode?.nonEmpty,
              let userCode = auth.userCode?.nonEmpty,
              let verificationURL = auth.verificationURI?.nonEmpty else {
            throw DebridDeviceAuthorizationError.message(auth.errorDescription ?? auth.error ?? "Premiumize could not start account linking.")
        }

        return DebridDeviceAuthorization(
            provider: .premiumize,
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURL: verificationURL,
            friendlyVerificationURL: auth.verificationURIComplete?.nonEmpty ?? verificationURL,
            pollingInterval: TimeInterval(max(auth.interval ?? 5, 1)),
            expiresAt: auth.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) }
        )
    }

    private func redeemPremiumize(deviceCode: String) async throws -> DebridDeviceAuthorizationResult {
        let clientID = try premiumizeClientID()
        let (data, response) = try await formRequest(
            url: URL(string: "https://www.premiumize.me/token")!,
            fields: ["grant_type": "device_code", "code": deviceCode, "client_id": clientID]
        )
        let token = try? decoder.decode(PremiumizeDeviceToken.self, from: data)
        if (200...299).contains(response.statusCode), let accessToken = token?.accessToken?.nonEmpty {
            return .authorized(accessToken)
        }

        switch token?.error?.lowercased() {
        case "authorization_pending", "slow_down": return .pending
        case "invalid_grant", "expired_token": return .expired
        case "access_denied": return .failed(token?.errorDescription)
        default:
            return response.statusCode == 400 && token?.error?.isEmpty != false
                ? .pending
                : .failed(token?.errorDescription ?? token?.error ?? String(data: data, encoding: .utf8))
        }
    }

    private func premiumizeClientID() throws -> String {
        guard PremiumizeOAuthConfiguration.isDeviceOAuthConfigured else {
            throw DebridDeviceAuthorizationError.message(
                "Premiumize has no public device OAuth. Use the API key from premiumize.me/account."
            )
        }
        return PremiumizeOAuthConfiguration.clientID
    }

    private func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DebridDeviceAuthorizationError.message("Invalid account-link response.")
        }
        return (data, http)
    }

    private func formRequest(url: URL, fields: [String: String]) async throws -> (Data, HTTPURLResponse) {
        var components = URLComponents()
        components.queryItems = fields.map(URLQueryItem.init(name:value:))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = components.percentEncodedQuery?.data(using: .utf8)
        return try await data(for: request)
    }

    private static func date(from value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: value)
    }
}

@MainActor
final class DebridAccountConnectionViewModel: ObservableObject {
    enum State: Equatable {
        case idle
        case starting
        case awaitingApproval
        case connected
        case failed
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var authorization: DebridDeviceAuthorization?
    @Published private(set) var statusMessage: String?
    @Published private(set) var isPolling = false

    private let service: DebridDeviceAuthorizationService
    private var flowTask: Task<Void, Never>?
    private var generation = 0

    init(service: DebridDeviceAuthorizationService = DebridDeviceAuthorizationService()) {
        self.service = service
    }

    deinit { flowTask?.cancel() }

    func connect(_ provider: DebridAccountProvider) {
        cancel()
        generation &+= 1
        let currentGeneration = generation
        state = .starting
        statusMessage = "Preparing account link…"

        flowTask = Task { [weak self, service] in
            do {
                let authorization = try await service.start(provider: provider)
                guard !Task.isCancelled else { return }
                self?.beginPolling(authorization, generation: currentGeneration)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self?.generation == currentGeneration else { return }
                self?.authorization = nil
                self?.state = .failed
                self?.statusMessage = error.localizedDescription
            }
        }
    }

    func cancel() {
        generation &+= 1
        flowTask?.cancel()
        flowTask = nil
        authorization = nil
        isPolling = false
        if state != .connected { state = .idle }
        if state != .connected { statusMessage = nil }
    }

    private func beginPolling(_ authorization: DebridDeviceAuthorization, generation: Int) {
        guard self.generation == generation else { return }
        self.authorization = authorization
        state = .awaitingApproval
        statusMessage = L10n.string("trakt_waiting_approval", fallback: "Waiting for approval…")

        flowTask = Task { [weak self, service] in
            while !Task.isCancelled {
                if let expiresAt = authorization.expiresAt, Date() >= expiresAt {
                    self?.finish(.expired, authorization: authorization, generation: generation)
                    return
                }

                do {
                    try await Task.sleep(for: .seconds(authorization.pollingInterval))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }

                self?.isPolling = true
                let result = await service.redeem(authorization)
                self?.isPolling = false
                guard !Task.isCancelled else { return }
                if self?.finish(result, authorization: authorization, generation: generation) == true { return }
            }
        }
    }

    /// Returns true when polling should stop.
    @discardableResult
    private func finish(
        _ result: DebridDeviceAuthorizationResult,
        authorization: DebridDeviceAuthorization,
        generation: Int
    ) -> Bool {
        guard self.generation == generation else { return true }
        switch result {
        case .pending:
            statusMessage = L10n.string("trakt_waiting_approval", fallback: "Waiting for approval…")
            return false
        case .authorized(let token):
            guard DebridCredentials.save(token, for: authorization.provider, store: ProfileSettings.current) else {
                state = .failed
                statusMessage = "Approval succeeded, but this Apple TV could not save the credential."
                return true
            }
            state = .connected
            statusMessage = "\(authorization.provider.displayName) connected."
            return true
        case .authorizedRealDebrid(let session):
            guard DebridCredentials.saveRealDebridOAuth(session, store: ProfileSettings.current) else {
                state = .failed
                statusMessage = "Approval succeeded, but this Apple TV could not save the credential."
                return true
            }
            state = .connected
            statusMessage = "\(authorization.provider.displayName) connected."
            return true
        case .expired:
            state = .failed
            statusMessage = "The approval code expired. Try again."
            return true
        case .failed(let message):
            state = .failed
            statusMessage = message?.nonEmpty ?? "Account linking failed. Try again."
            return true
        }
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private struct TorboxEnvelope<Value: Decodable>: Decodable {
    let success: Bool?
    let error: String?
    let detail: String?
    let data: Value?
}

private struct TorboxDeviceStart: Decodable {
    let deviceCode: String?
    let code: String?
    let verificationURL: String?
    let friendlyVerificationURL: String?
    let interval: Int?
    let expiresAt: String?

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case code
        case verificationURL = "verification_url"
        case friendlyVerificationURL = "friendly_verification_url"
        case interval
        case expiresAt = "expires_at"
    }
}

private struct TorboxDeviceTokenRequest: Encodable {
    let deviceCode: String
    enum CodingKeys: String, CodingKey { case deviceCode = "device_code" }
}

private struct TorboxDeviceToken: Decodable {
    let accessToken: String?
    enum CodingKeys: String, CodingKey { case accessToken = "access_token" }
}

private struct PremiumizeDeviceStart: Decodable {
    let deviceCode: String?
    let userCode: String?
    let verificationURI: String?
    let verificationURIComplete: String?
    let expiresIn: Int?
    let interval: Int?
    let error: String?
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case verificationURIComplete = "verification_uri_complete"
        case expiresIn = "expires_in"
        case interval
        case error
        case errorDescription = "error_description"
    }
}

private struct PremiumizeDeviceToken: Decodable {
    let accessToken: String?
    let error: String?
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case error
        case errorDescription = "error_description"
    }
}

private struct RealDebridDeviceStart: Decodable {
    let deviceCode: String?
    let userCode: String?
    let verificationURL: String?
    let expiresIn: Int?
    let interval: Int?
    let error: String?
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURL = "verification_url"
        case expiresIn = "expires_in"
        case interval
        case error
        case errorDescription = "error_description"
    }
}

private struct RealDebridDeviceCredentials: Decodable {
    let clientID: String?
    let clientSecret: String?
    let error: String?
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case clientID = "client_id"
        case clientSecret = "client_secret"
        case error
        case errorDescription = "error_description"
    }
}

private struct RealDebridDeviceToken: Decodable {
    let accessToken: String?
    let refreshToken: String?
    let expiresIn: Int?
    let error: String?
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case error
        case errorDescription = "error_description"
    }
}

enum RealDebridTokenResolution: Equatable, Sendable {
    case token(String)
    case missing
    case rejected
    case transientFailure
}

/// Refreshes Real-Debrid OAuth access tokens (device flow) before expiry or after
/// HTTP 401/403, coalescing concurrent refreshes for the same profile and refresh token.
actor RealDebridTokenRefresher {
    static let shared = RealDebridTokenRefresher()
    static let proactiveRefreshLeadTime: TimeInterval = 300

    private static let tokenEndpoint = URL(string: "https://api.real-debrid.com/oauth/v2/token")!
    private static let deviceGrantType = "http://oauth.net/grant_type/device/1.0"

    private var inFlight: [String: (id: UUID, task: Task<RealDebridTokenResolution, Never>)] = [:]

    func validAccessToken(
        in store: UserDefaults,
        forceRefresh: Bool = false,
        failedToken: String? = nil,
        session: URLSession = .shared,
        now: Date = Date(),
        profileScope: String? = nil,
        keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared
    ) async -> RealDebridTokenResolution {
        let currentToken = DebridCredentials.token(
            for: DebridProviderKind.realDebrid,
            store: store,
            profileScope: profileScope,
            keychain: keychain
        )
        guard !currentToken.isEmpty else { return .missing }

        if forceRefresh, let failedToken, !failedToken.isEmpty, currentToken != failedToken {
            return .token(currentToken)
        }

        guard let oauth = DebridCredentials.realDebridOAuthSession(
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ) else {
            if forceRefresh {
                DebridCredentials.markNeedsReconnect(true, for: .realDebrid, store: store)
                return .rejected
            }
            return .token(currentToken)
        }

        let needsRefresh = forceRefresh || (oauth.expiresAt.map { $0.timeIntervalSince(now) <= Self.proactiveRefreshLeadTime } ?? false)
        guard needsRefresh else { return .token(currentToken) }

        let resolvedScope = profileScope ?? ProfileSettings.credentialScope(for: store)
        let key = "\(resolvedScope):\(oauth.refreshToken)"
        if let existing = inFlight[key] {
            return await existing.task.value
        }

        let taskID = UUID()
        let task = Task<RealDebridTokenResolution, Never> {
            await Self.performRefresh(
                oauth: oauth,
                store: store,
                session: session,
                now: now,
                profileScope: profileScope,
                keychain: keychain
            )
        }
        inFlight[key] = (taskID, task)
        let result = await task.value
        if inFlight[key]?.id == taskID {
            inFlight.removeValue(forKey: key)
        }
        return result
    }

    private static func performRefresh(
        oauth: RealDebridOAuthSession,
        store: UserDefaults,
        session: URLSession,
        now: Date,
        profileScope: String?,
        keychain: ProviderCredentialKeychain
    ) async -> RealDebridTokenResolution {
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "client_id", value: oauth.clientID),
            URLQueryItem(name: "client_secret", value: oauth.clientSecret),
            URLQueryItem(name: "code", value: oauth.refreshToken),
            URLQueryItem(name: "grant_type", value: deviceGrantType)
        ]
        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = components.percentEncodedQuery?.data(using: .utf8)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .transientFailure }
            if (200...299).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(RealDebridDeviceToken.self, from: data),
               let newAccessToken = decoded.accessToken?.nonEmpty {
                let updated = RealDebridOAuthSession(
                    accessToken: newAccessToken,
                    refreshToken: decoded.refreshToken?.nonEmpty ?? oauth.refreshToken,
                    clientID: oauth.clientID,
                    clientSecret: oauth.clientSecret,
                    expiresAt: decoded.expiresIn.map { now.addingTimeInterval(TimeInterval($0)) }
                )
                guard DebridCredentials.saveRealDebridOAuth(
                    updated,
                    store: store,
                    profileScope: profileScope,
                    keychain: keychain
                ) else {
                    return .transientFailure
                }
                return .token(newAccessToken)
            }
            if http.statusCode == 400 || http.statusCode == 401 || http.statusCode == 403 {
                DebridCredentials.markNeedsReconnect(true, for: .realDebrid, store: store)
                return .rejected
            }
            return .transientFailure
        } catch is CancellationError {
            return .transientFailure
        } catch {
            return .transientFailure
        }
    }
}
