import Foundation
import Security

enum ProviderCredentialKeychainRead {
    case value(String)
    case missing
    case failed
}

protocol ProviderCredentialKeychain: AnyObject {
    func read(service: String, account: String) -> ProviderCredentialKeychainRead
    func write(_ value: String, service: String, account: String) -> Bool
    func delete(service: String, account: String) -> Bool
}

final class SystemProviderCredentialKeychain: ProviderCredentialKeychain {
    static let shared = SystemProviderCredentialKeychain()
    private init() {}

    func read(service: String, account: String) -> ProviderCredentialKeychainRead {
        var query = Self.query(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return .failed
        }
        return .value(value)
    }

    func write(_ value: String, service: String, account: String) -> Bool {
        let data = Data(value.utf8)
        let query = Self.query(service: service, account: account)
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus == errSecSuccess { return true }
            if addStatus != errSecDuplicateItem { return false }
            let retryStatus = SecItemUpdate(
                query as CFDictionary,
                [kSecValueData as String: data] as CFDictionary
            )
            return retryStatus == errSecSuccess
        }
        return updateStatus == errSecSuccess
    }

    func delete(service: String, account: String) -> Bool {
        let status = SecItemDelete(Self.query(service: service, account: account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func query(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}

/// Profile-scoped storage for provider API keys and device tokens. UserDefaults
/// is read only as a migration source; new credentials are written only after
/// Keychain confirms that the value is durable.
enum ProviderCredentialStore {
    static let service = "tv.nuvio.provider-credentials.v1"
    static let changedNotification = Notification.Name("nuvio.tv.providerCredentials.changed")
    private static let lock = NSRecursiveLock()
    private static let standardDefaults = UserDefaults.standard
    private static let cacheLimit = 128
    private static var cachedValues: [String: String] = [:]
    private static var missingAccounts: Set<String> = []
    private static var inProgressAccounts: Set<String> = []
    // UserDefaults is written, and changes announced, only after the outermost unlock (as the
    // stores in #837 do). A write runs its observers, SwiftUI's @AppStorage among them, at once
    // on the writing thread, and they wait for SwiftUI's update lock: an account sync importing
    // a key in the background while a view body on the main thread reads one (Home's hero
    // ratings) waited on each other, and Nuvio froze on its launch screen.
    private static var lockDepth = 0
    private static var afterUnlock: [() -> Void] = []
    private static var writeSequence = 0
    /// Writes queued and not made yet, by store and key (`true`, or `nil` for a removal):
    /// reads under the lock see them first, so a marker or a removed legacy mirror is never
    /// read stale in the meantime.
    private static var pendingWrites: [PendingKey: (value: Bool?, sequence: Int)] = [:]
    static let keys: Set<String> = [
        SettingsKey.tmdbApiKey,
        SettingsKey.mdbListApiKey,
        SettingsKey.debridApiKey,
        SettingsKey.torboxAccessToken,
        SettingsKey.premiumizeAccessToken,
        SettingsKey.realDebridAccessToken,
        SettingsKey.realDebridRefreshToken,
        SettingsKey.realDebridClientID,
        SettingsKey.realDebridClientSecret,
        SettingsKey.seekrApiKey
    ]

    static func string(
        forKey key: String,
        in store: UserDefaults = ProfileSettings.current,
        profileScope: String? = nil
    ) -> String? {
        string(forKey: key, in: store, profileScope: profileScope, keychain: SystemProviderCredentialKeychain.shared)
    }

    static func string(
        forKey key: String,
        in store: UserDefaults,
        profileScope: String?,
        keychain: ProviderCredentialKeychain
    ) -> String? {
        guard keys.contains(key) else { return store.string(forKey: key) }
        enter()
        defer { leave() }
        let account = account(forKey: key, in: store, profileScope: profileScope)
        let missingKey = missingCacheKey(account: account, keychain: keychain)
        if inProgressAccounts.contains(account) { return cachedValues[account] }
        inProgressAccounts.insert(account)
        defer { inProgressAccounts.remove(account) }
        let resolvedScope = profileScope ?? ProfileSettings.credentialScope(for: store)
        let isPrimaryProfile = ProfileSettings.isPrimaryCredentialScope(resolvedScope)
        let deletionMarker = pendingDeletionMarker(for: account)
        let clearMarker = explicitClearMarker(for: account)
        if flag(clearMarker) {
            cachedValues.removeValue(forKey: account)
            if flag(deletionMarker) {
                if keychain.delete(service: service, account: account) {
                    removeDefaultsValue(forKey: deletionMarker, from: standardDefaults)
                    removeLegacyMirrors(forKey: key, in: store, isPrimaryProfile: isPrimaryProfile)
                }
            } else {
                removeLegacyMirrors(forKey: key, in: store, isPrimaryProfile: isPrimaryProfile)
            }
            return nil
        }
        if flag(deletionMarker) {
            cachedValues.removeValue(forKey: account)
            if keychain.delete(service: service, account: account) {
                removeDefaultsValue(forKey: deletionMarker, from: standardDefaults)
                removeLegacyMirrors(forKey: key, in: store, isPrimaryProfile: isPrimaryProfile)
            }
            return nil
        }
        if let cachedValue = cachedValues[account] {
            removeLegacyMirrors(forKey: key, in: store, isPrimaryProfile: isPrimaryProfile)
            return cachedValue
        }
        let legacyValue = defaultsString(forKey: key, in: store)
            ?? ((isPrimaryProfile && store !== standardDefaults)
                ? defaultsString(forKey: key, in: standardDefaults)
                : nil)
        if legacyValue == nil && missingAccounts.contains(missingKey) {
            return nil
        }
        switch keychain.read(service: service, account: account) {
        case .value(let value):
            cacheValue(value, for: account)
            missingAccounts.remove(missingKey)
            removeLegacyMirrors(forKey: key, in: store, isPrimaryProfile: isPrimaryProfile)
            return value
        case .missing:
            guard let legacyValue, !legacyValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                cacheMissing(missingKey)
                return nil
            }
            if keychain.write(legacyValue, service: service, account: account),
               case .value(let persistedValue) = keychain.read(service: service, account: account),
               persistedValue == legacyValue {
                cacheValue(persistedValue, for: account)
                missingAccounts.remove(missingKey)
                removeLegacyMirrors(forKey: key, in: store, isPrimaryProfile: isPrimaryProfile)
            }
            return legacyValue
        case .failed:
            cachedValues.removeValue(forKey: account)
            missingAccounts.remove(missingKey)
            // Keep the legacy value readable if Keychain is temporarily
            // unavailable. It is never rewritten to defaults.
            return legacyValue
        }
    }

    static func keychainReadIsAvailable(
        forKey key: String,
        in store: UserDefaults,
        profileScope: String? = nil,
        keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared
    ) -> Bool {
        guard keys.contains(key) else { return true }
        enter()
        defer { leave() }
        let account = account(forKey: key, in: store, profileScope: profileScope)
        if flag(explicitClearMarker(for: account))
            || flag(pendingDeletionMarker(for: account)) {
            return true
        }
        if case .failed = keychain.read(service: service, account: account) { return false }
        return true
    }

    @discardableResult
    static func set(
        _ value: String?,
        forKey key: String,
        in store: UserDefaults = ProfileSettings.current,
        profileScope: String? = nil
    ) -> Bool {
        set(
            value,
            forKey: key,
            in: store,
            profileScope: profileScope,
            keychain: SystemProviderCredentialKeychain.shared,
            notifyChange: true
        )
    }

    @discardableResult
    static func set(
        _ value: String?,
        forKey key: String,
        in store: UserDefaults,
        profileScope: String?,
        keychain: ProviderCredentialKeychain,
        notifyChange: Bool = true
    ) -> Bool {
        guard keys.contains(key) else { return false }
        enter()
        defer { leave() }
        let account = account(forKey: key, in: store, profileScope: profileScope)
        let missingKey = missingCacheKey(account: account, keychain: keychain)
        guard !inProgressAccounts.contains(account) else { return false }
        inProgressAccounts.insert(account)
        defer { inProgressAccounts.remove(account) }
        let resolvedScope = profileScope ?? ProfileSettings.credentialScope(for: store)
        let isPrimaryProfile = ProfileSettings.isPrimaryCredentialScope(resolvedScope)
        let deletionMarker = pendingDeletionMarker(for: account)
        let clearMarker = explicitClearMarker(for: account)
        let previousValue: String? = {
            if case .value(let value) = keychain.read(service: service, account: account) { return value }
            return nil
        }()
        let hadLegacyValue = defaultsHasValue(forKey: key, in: store)
            || (isPrimaryProfile && store !== standardDefaults && defaultsHasValue(forKey: key, in: standardDefaults))
        if let value, !value.isEmpty {
            guard keychain.write(value, service: service, account: account),
                  case .value(let persistedValue) = keychain.read(service: service, account: account),
                  persistedValue == value else { return false }
            cacheValue(value, for: account)
            missingAccounts.remove(missingKey)
            removeDefaultsValue(forKey: deletionMarker, from: standardDefaults)
            removeDefaultsValue(forKey: clearMarker, from: standardDefaults)
        } else {
            cachedValues.removeValue(forKey: account)
            missingAccounts.remove(missingKey)
            setFlagIfNeeded(clearMarker)
            setFlagIfNeeded(deletionMarker)
            guard keychain.delete(service: service, account: account) else {
                // A non-secret tombstone blocks reads if a profile ID is reused
                // before Keychain becomes available to finish the deletion.
                return false
            }
            cacheMissing(missingKey)
            removeDefaultsValue(forKey: deletionMarker, from: standardDefaults)
        }
        removeLegacyMirrors(forKey: key, in: store, isPrimaryProfile: isPrimaryProfile)
        if notifyChange && (previousValue != (value?.isEmpty == true ? nil : value) || hadLegacyValue) {
            afterUnlock.append(notifyChanged)
        }
        return true
    }

    /// Moves all legacy mirrors in this profile's defaults domain into its
    /// Keychain namespace. A failed item remains available for the next launch.
    static func migrateLegacyCredentials(in store: UserDefaults, profileScope: String) {
        for key in keys {
            _ = string(forKey: key, in: store, profileScope: profileScope)
        }
    }

    /// Adopts a credential from an older provider feature only when this
    /// profile has no local or Keychain value yet.
    @discardableResult
    static func adoptLegacyValueIfMissing(
        _ value: String,
        forKey key: String,
        in store: UserDefaults,
        profileScope: String,
        keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared
    ) -> Bool {
        guard keys.contains(key),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        enter()
        defer { leave() }
        let account = account(forKey: key, in: store, profileScope: profileScope)
        guard !flag(explicitClearMarker(for: account)) else { return false }
        switch keychain.read(service: service, account: account) {
        case .value, .failed:
            return false
        case .missing:
            let hasLegacyValue = defaultsString(forKey: key, in: store) != nil
                || (ProfileSettings.isPrimaryCredentialScope(profileScope)
                    && store !== standardDefaults
                    && defaultsString(forKey: key, in: standardDefaults) != nil)
            guard !hasLegacyValue else { return false }
            return set(
                value,
                forKey: key,
                in: store,
                profileScope: profileScope,
                keychain: keychain
            )
        }
    }

    /// Removes credentials from this profile and leaves a tombstone when
    /// Keychain is temporarily unavailable so a reused profile ID stays signed out.
    @discardableResult
    static func removeAll(in store: UserDefaults, profileScope: String) -> Bool {
        enter()
        defer { leave() }
        var succeeded = true
        var changed = false
        for key in keys {
            let account = account(forKey: key, in: store, profileScope: profileScope)
            let hadKeychainValue: Bool = {
                if case .value = SystemProviderCredentialKeychain.shared.read(service: service, account: account) {
                    return true
                }
                return false
            }()
            let hadLegacyValue = defaultsHasValue(forKey: key, in: store)
                || (ProfileSettings.isPrimaryCredentialScope(profileScope)
                    && store !== standardDefaults
                    && defaultsHasValue(forKey: key, in: standardDefaults))
            if set(
                nil,
                forKey: key,
                in: store,
                profileScope: profileScope,
                keychain: SystemProviderCredentialKeychain.shared,
                notifyChange: false
            ) == false {
                succeeded = false
            } else if hadKeychainValue || hadLegacyValue {
                changed = true
            }
        }
        if changed { afterUnlock.append(notifyChanged) }
        return succeeded
    }

    private static func account(forKey key: String, in store: UserDefaults, profileScope: String?) -> String {
        "\(profileScope ?? ProfileSettings.credentialScope(for: store)):\(key)"
    }

    private static func pendingDeletionMarker(for account: String) -> String {
        "nuvio.tv.security.providerCredentialDeletionPending.\(account)"
    }

    private static func explicitClearMarker(for account: String) -> String {
        "nuvio.tv.security.providerCredentialExplicitlyCleared.\(account)"
    }

    private static func setFlagIfNeeded(_ key: String) {
        guard !flag(key) else { return }
        queueWrite(true, forKey: key, in: standardDefaults)
    }

    private static func removeLegacyMirrors(
        forKey key: String,
        in store: UserDefaults,
        isPrimaryProfile: Bool
    ) {
        removeDefaultsValue(forKey: key, from: store)
        if isPrimaryProfile, store !== standardDefaults {
            removeDefaultsValue(forKey: key, from: standardDefaults)
        }
    }

    private static func removeDefaultsValue(forKey key: String, from store: UserDefaults) {
        guard defaultsHasValue(forKey: key, in: store) else { return }
        queueWrite(nil, forKey: key, in: store)
    }

    // MARK: - The lock and the UserDefaults writes it holds back

    private struct PendingKey: Hashable {
        let store: ObjectIdentifier
        let key: String
    }

    private static func enter() {
        lock.lock()
        lockDepth += 1
    }

    private static func leave() {
        lockDepth -= 1
        var actions: [() -> Void] = []
        if lockDepth == 0 {
            actions = afterUnlock
            afterUnlock.removeAll()
        }
        lock.unlock()
        actions.forEach { $0() }
    }

    /// Writes `true` (or removes `key` when `value` is nil) once the lock is released.
    /// Call with the lock held.
    private static func queueWrite(_ value: Bool?, forKey key: String, in store: UserDefaults) {
        writeSequence += 1
        let sequence = writeSequence
        let pendingKey = PendingKey(store: ObjectIdentifier(store), key: key)
        pendingWrites[pendingKey] = (value, sequence)
        afterUnlock.append {
            if let value {
                store.set(value, forKey: key)
            } else {
                store.removeObject(forKey: key)
            }
            lock.lock()
            if pendingWrites[pendingKey]?.sequence == sequence {
                pendingWrites.removeValue(forKey: pendingKey)
            }
            lock.unlock()
        }
    }

    /// A marker in the standard defaults, a queued write included. Call with the lock held.
    private static func flag(_ key: String) -> Bool {
        if let pending = pendingWrites[PendingKey(store: ObjectIdentifier(standardDefaults), key: key)] {
            return pending.value ?? false
        }
        return standardDefaults.bool(forKey: key)
    }

    /// A legacy mirror, unless its removal is queued. Call with the lock held.
    private static func defaultsString(forKey key: String, in store: UserDefaults) -> String? {
        if let pending = pendingWrites[PendingKey(store: ObjectIdentifier(store), key: key)], pending.value == nil {
            return nil
        }
        return store.string(forKey: key)
    }

    /// Whether `store` has `key`, a queued write included. Call with the lock held.
    private static func defaultsHasValue(forKey key: String, in store: UserDefaults) -> Bool {
        if let pending = pendingWrites[PendingKey(store: ObjectIdentifier(store), key: key)] {
            return pending.value != nil
        }
        return store.object(forKey: key) != nil
    }

    private static func missingCacheKey(account: String, keychain: ProviderCredentialKeychain) -> String {
        "\(ObjectIdentifier(keychain))|\(account)"
    }

    private static func cacheMissing(_ key: String) {
        if !missingAccounts.contains(key), missingAccounts.count >= cacheLimit,
           let evicted = missingAccounts.first {
            missingAccounts.remove(evicted)
        }
        missingAccounts.insert(key)
    }

    private static func cacheValue(_ value: String, for account: String) {
        if cachedValues[account] == nil, cachedValues.count >= cacheLimit,
           let evictedAccount = cachedValues.keys.first {
            cachedValues.removeValue(forKey: evictedAccount)
        }
        cachedValues[account] = value
    }

    static func notifyChanged() {
        let post = {
            NotificationCenter.default.post(name: changedNotification, object: nil)
            ProfileSettings.notifySettingsChanged()
        }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }
}

/// API keys and tracker app credentials the apps keep out of the settings blobs
/// and sync through `sync_pull_provider_credentials` /
/// `sync_push_provider_credentials` instead: one row per provider, with
/// `credential_json` such as `{"api_key": "…"}` or `{"client_id": "…"}`.
///
/// The Apple TV handles the MDBList, TMDB, debrid, Trakt app, and Simkl app
/// credentials, carefully in both directions so a value is never lost:
/// - a pull applies only non-empty values, so a device without one cannot
///   clear this Apple TV's;
/// - a push happens only when a non-empty value that differs from the
///   account's is saved here, and sends every row the account already has
///   with just the changed field(s) merged into that provider's
///   `credential_json`, so other rows (AnimeSkip, IntroDB) and other fields on
///   the same row stay as they are.
///
/// Debrid keys only come in, and only into an empty slot: the Apple TV's own
/// debrid sign-in stores a device token that can expire, which must neither
/// be replaced by nor sent to the account as an API key.
///
/// Trakt (`client_id`, `client_secret`, `redirect_uri`) and Simkl (`client_id`)
/// stay in `SettingsKey.deviceLocal` and keep their existing `TraktConfig` /
/// `SimklConfig` local storage rather than moving into `ProviderCredentialStore`.
enum ProviderCredentialSync {
    enum Provider: String, CaseIterable, Sendable {
        case mdblist
        case tmdb
        case realDebrid = "debrid:realdebrid"
        case premiumize = "debrid:premiumize"
        case torbox = "debrid:torbox"
        case traktClientID = "trakt:client_id"
        case traktClientSecret = "trakt:client_secret"
        case traktRedirectURI = "trakt:redirect_uri"
        case simklClientID = "simkl:client_id"

        /// The row's `provider` value in `sync_pull_provider_credentials` /
        /// `sync_push_provider_credentials`.
        var remoteProvider: String {
            switch self {
            case .traktClientID, .traktClientSecret, .traktRedirectURI:
                return "trakt"
            case .simklClientID:
                return "simkl"
            case .mdblist, .tmdb, .realDebrid, .premiumize, .torbox:
                return rawValue
            }
        }

        var field: String {
            switch self {
            case .traktClientID, .simklClientID:
                return "client_id"
            case .traktClientSecret:
                return "client_secret"
            case .traktRedirectURI:
                return "redirect_uri"
            case .mdblist, .tmdb, .realDebrid, .premiumize, .torbox:
                return "api_key"
            }
        }

        var localKey: String {
            switch self {
            case .mdblist: return SettingsKey.mdbListApiKey
            case .tmdb: return SettingsKey.tmdbApiKey
            case .realDebrid: return SettingsKey.realDebridAccessToken
            case .premiumize: return SettingsKey.premiumizeAccessToken
            case .torbox: return SettingsKey.torboxAccessToken
            case .traktClientID: return SettingsKey.traktClientID
            case .traktClientSecret: return SettingsKey.traktClientSecret
            case .traktRedirectURI: return SettingsKey.traktRedirectURI
            case .simklClientID: return SettingsKey.simklClientID
            }
        }

        var usesProviderCredentialStore: Bool {
            switch self {
            case .mdblist, .tmdb, .realDebrid, .premiumize, .torbox:
                return true
            case .traktClientID, .traktClientSecret, .traktRedirectURI, .simklClientID:
                return false
            }
        }

        var isDebrid: Bool { rawValue.hasPrefix("debrid:") }

        /// Whether a key saved on this Apple TV is sent to the account.
        var isPushed: Bool { !isDebrid }

        var debridKind: DebridProviderKind? {
            switch self {
            case .realDebrid: return .realDebrid
            case .premiumize: return .premiumize
            case .torbox: return .torbox
            case .mdblist, .tmdb, .traktClientID, .traktClientSecret, .traktRedirectURI, .simklClientID:
                return nil
            }
        }
    }

    private static let providersByRemoteName: [String: [Provider]] = Dictionary(
        grouping: Provider.allCases,
        by: \.remoteProvider
    )

    /// The non-empty value for each provider field in the pulled rows.
    static func remoteKeys(in rows: [[String: Any]]) -> [Provider: String] {
        var keys: [Provider: String] = [:]
        for row in rows {
            guard let name = (row["provider"] as? String)?.lowercased(),
                  let providers = providersByRemoteName[name],
                  let credential = row["credential_json"] as? [String: Any] else { continue }
            for provider in providers {
                guard let value = (credential[provider.field] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                      !value.isEmpty else { continue }
                keys[provider] = value
            }
        }
        return keys
    }

    /// Reads the stored local value for `provider` without inventing defaults
    /// (so an unset Trakt redirect URI returns `""` instead of an inferred URI)
    /// and without falling back to `UserDefaults.standard` on secondary profiles.
    static func localValue(
        for provider: Provider,
        in store: UserDefaults,
        profileScope: String? = nil,
        keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared
    ) -> String {
        if provider.usesProviderCredentialStore {
            return ProviderCredentialStore.string(
                forKey: provider.localKey,
                in: store,
                profileScope: profileScope,
                keychain: keychain
            )?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let stored = store.string(forKey: provider.localKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !stored.isEmpty { return stored }
        guard keychain === SystemProviderCredentialKeychain.shared else { return "" }
        switch provider {
        case .traktClientID, .traktClientSecret, .traktRedirectURI:
            let primaryScope = profileScope?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedScope = (primaryScope?.isEmpty == false) ? primaryScope! : TraktConfig.profileScope(in: store)
            for scope in TraktConfig.candidateScopes(for: resolvedScope) {
                let value: String?
                switch provider {
                case .traktClientID:
                    value = TraktKeychainStorage.shared.clientID(for: scope)
                case .traktClientSecret:
                    value = TraktKeychainStorage.shared.clientSecret(for: scope)
                case .traktRedirectURI:
                    value = TraktKeychainStorage.shared.redirectURI(for: scope)
                default:
                    value = nil
                }
                if let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                    return trimmed
                }
            }
            return ""
        default:
            return ""
        }
    }

    /// Writes the pulled values that differ from the stored ones and returns
    /// the providers that changed.
    @discardableResult
    static func apply(
        rows: [[String: Any]],
        to store: UserDefaults,
        profileScope: String? = nil,
        keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared
    ) -> [Provider] {
        var changed: [Provider] = []
        for (provider, value) in remoteKeys(in: rows).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            if provider.usesProviderCredentialStore {
                guard ProviderCredentialStore.keychainReadIsAvailable(
                    forKey: provider.localKey,
                    in: store,
                    profileScope: profileScope,
                    keychain: keychain
                ) else { continue }
                let current = localValue(
                    for: provider,
                    in: store,
                    profileScope: profileScope,
                    keychain: keychain
                )
                guard current != value else { continue }
                if provider.isDebrid, !current.isEmpty { continue }
                guard ProviderCredentialStore.set(
                    value,
                    forKey: provider.localKey,
                    in: store,
                    profileScope: profileScope,
                    keychain: keychain,
                    notifyChange: false
                ) else { continue }
                changed.append(provider)
            } else {
                let current = localValue(
                    for: provider,
                    in: store,
                    profileScope: profileScope,
                    keychain: keychain
                )
                guard current != value else { continue }
                if keychain === SystemProviderCredentialKeychain.shared {
                    switch provider {
                    case .traktClientID:
                        TraktConfig.setClientID(value, in: store)
                    case .traktClientSecret:
                        TraktConfig.setClientSecret(value, in: store)
                    case .traktRedirectURI:
                        TraktConfig.setRedirectURI(value, in: store)
                    default:
                        store.set(value, forKey: provider.localKey)
                    }
                } else {
                    store.set(value, forKey: provider.localKey)
                }
                changed.append(provider)
            }
        }
        if changed.contains(where: \.isDebrid) {
            selectDebridProviderIfNeeded(in: store, profileScope: profileScope, keychain: keychain)
        }
        if !changed.isEmpty { ProviderCredentialStore.notifyChanged() }
        return changed
    }

    /// With no debrid service chosen yet, picks the first one that now has a
    /// key, in the order the settings import uses (TorBox, Premiumize,
    /// Real-Debrid), and keeps the active key in step with the choice.
    static func selectDebridProviderIfNeeded(
        in store: UserDefaults,
        profileScope: String? = nil,
        keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared
    ) {
        var selected = DebridProviderKind(settingsValue: store.string(forKey: SettingsKey.debridProvider))
        if selected == .none {
            for provider in [Provider.torbox, .premiumize, .realDebrid] {
                let key = ProviderCredentialStore.string(
                    forKey: provider.localKey,
                    in: store,
                    profileScope: profileScope,
                    keychain: keychain
                )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !key.isEmpty, let kind = provider.debridKind {
                    selected = kind
                    break
                }
            }
        }
        guard selected != .none else { return }
        store.set(selected.rawValue, forKey: SettingsKey.debridProvider)
        let token = DebridCredentials.token(
            for: selected,
            store: store,
            profileScope: profileScope,
            keychain: keychain
        )
        _ = ProviderCredentialStore.set(
            token,
            forKey: SettingsKey.debridApiKey,
            in: store,
            profileScope: profileScope,
            keychain: keychain,
            notifyChange: false
        )
    }

    /// The push payload: every pulled row as it is, with `provider`'s field
    /// merged into its row's `credential_json` (or added when the account has none).
    static func pushRows(
        merging provider: Provider,
        value: String,
        into rows: [[String: Any]]
    ) -> [[String: Any]] {
        pushRows(merging: [provider: value], into: rows)
    }

    /// The push payload: every pulled row as it is, with each provider field
    /// in `values` merged into its `remoteProvider` row's `credential_json`
    /// (preserving sibling fields), or appended when the account has no row yet.
    static func pushRows(
        merging values: [Provider: String],
        into rows: [[String: Any]]
    ) -> [[String: Any]] {
        var updatesByRemoteName: [String: [String: String]] = [:]
        for (provider, value) in values {
            updatesByRemoteName[provider.remoteProvider, default: [:]][provider.field] = value
        }
        var result: [[String: Any]] = []
        var replaced: Set<String> = []
        for row in rows {
            guard let name = row["provider"] as? String else { continue }
            let credential = row["credential_json"] as? [String: Any] ?? [:]
            let normalized = name.lowercased()
            if let fields = updatesByRemoteName[normalized] {
                guard !replaced.contains(normalized) else { continue }
                replaced.insert(normalized)
                var merged = credential
                for (field, value) in fields {
                    merged[field] = value
                }
                result.append(["provider": normalized, "credential_json": merged])
            } else {
                result.append(["provider": name, "credential_json": credential])
            }
        }
        for remoteName in updatesByRemoteName.keys.sorted() where !replaced.contains(remoteName) {
            if let fields = updatesByRemoteName[remoteName] {
                result.append(["provider": remoteName, "credential_json": fields])
            }
        }
        return result
    }
}
