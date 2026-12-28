import Foundation

/// Versioned, secret-free JSON backup of profile settings for local export/import
/// (via LAN phone QR setup or direct file transfer).
struct LocalSettingsBackup: Codable, Equatable, Sendable {
    static let formatIdentifier = "nuvio.tvos.settings-backup"
    static let currentVersion = 1

    enum TypedValue: Codable, Equatable, Sendable {
        case bool(Bool)
        case int(Int)
        case double(Double)
        case string(String)
        case stringArray([String])
        case dataBase64(String)

        func write(to store: UserDefaults, forKey key: String) {
            switch self {
            case .bool(let value): store.set(value, forKey: key)
            case .int(let value): store.set(value, forKey: key)
            case .double(let value): store.set(value, forKey: key)
            case .string(let value): store.set(value, forKey: key)
            case .stringArray(let value): store.set(value, forKey: key)
            case .dataBase64(let encoded):
                if let data = Data(base64Encoded: encoded) {
                    store.set(data, forKey: key)
                }
            }
        }

        static func read(from object: Any) -> TypedValue? {
            if let number = object as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() {
                    return .bool(number.boolValue)
                }
                if let doubleValue = object as? Double, doubleValue.rounded() != doubleValue {
                    return .double(doubleValue)
                }
                return .int(number.intValue)
            }
            if let string = object as? String {
                return .string(string)
            }
            if let array = object as? [String] {
                return .stringArray(array)
            }
            if let data = object as? Data {
                return .dataBase64(data.base64EncodedString())
            }
            return nil
        }
    }

    struct Summary: Equatable, Sendable {
        let format: String
        let version: Int
        let exportedAt: Date
        let appVersion: String?
        let settingCount: Int
    }

    struct ImportResult: Equatable, Sendable {
        let appliedCount: Int
        let skippedCount: Int
    }

    enum BackupError: Error, LocalizedError, Equatable {
        case invalidJSON
        case unsupportedFormat(String)
        case unsupportedVersion(Int)

        var errorDescription: String? {
            switch self {
            case .invalidJSON:
                return "The backup file is not valid JSON."
            case .unsupportedFormat(let format):
                return "Unsupported backup format: \(format)."
            case .unsupportedVersion(let version):
                return "Unsupported backup version: \(version)."
            }
        }
    }

    let format: String
    let version: Int
    let exportedAt: Date
    let appVersion: String?
    let values: [String: TypedValue]

    static let homeCatalogPayloadKeys: [String] = [
        SettingsKey.homeCatalogOrder,
        SettingsKey.homeCatalogDisabled,
        SettingsKey.homeCollectionDisabled,
        SettingsKey.homeCatalogCustomTitles,
        SettingsKey.homeCatalogExplicitEnabled,
        SettingsKey.homeCatalogDeleted
    ]

    static let defaultKeys: [String] = SettingsKey.all + homeCatalogPayloadKeys

    /// Keys explicitly excluded because they contain secrets, account tokens, or device-only runtime state.
    static let excludedKeySubstrings: [String] = [
        "apikey", "api_key", "token", "secret", "password", "credential", "session", "auth", "cookie"
    ]

    static func isExportableKey(_ key: String) -> Bool {
        let lower = key.lowercased()
        return !excludedKeySubstrings.contains(where: { lower.contains($0) })
    }

    static func export(
        from store: UserDefaults = ProfileSettings.current,
        keys: [String] = LocalSettingsBackup.defaultKeys,
        appVersion: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
        now: Date = Date()
    ) -> LocalSettingsBackup {
        let catalogKeys = Set(homeCatalogPayloadKeys)
        var exported: [String: TypedValue] = [:]
        for key in keys where isExportableKey(key) {
            let raw: Any?
            if catalogKeys.contains(key) {
                raw = HomeCatalogPayloadStore.data(forKey: key, in: store) ?? store.object(forKey: key)
            } else {
                raw = store.object(forKey: key)
            }
            guard let raw, let typed = TypedValue.read(from: raw) else { continue }
            exported[key] = typed
        }
        return LocalSettingsBackup(
            format: formatIdentifier,
            version: currentVersion,
            exportedAt: now,
            appVersion: appVersion,
            values: exported
        )
    }

    static func encode(
        from store: UserDefaults = ProfileSettings.current,
        keys: [String] = LocalSettingsBackup.defaultKeys,
        appVersion: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
        now: Date = Date()
    ) throws -> Data {
        let backup = export(from: store, keys: keys, appVersion: appVersion, now: now)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(backup)
    }

    static func decode(from data: Data) throws -> LocalSettingsBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup: LocalSettingsBackup
        do {
            backup = try decoder.decode(LocalSettingsBackup.self, from: data)
        } catch {
            throw BackupError.invalidJSON
        }
        guard backup.format == formatIdentifier else {
            throw BackupError.unsupportedFormat(backup.format)
        }
        guard backup.version <= currentVersion else {
            throw BackupError.unsupportedVersion(backup.version)
        }
        return backup
    }

    func summary() -> Summary {
        Summary(
            format: format,
            version: version,
            exportedAt: exportedAt,
            appVersion: appVersion,
            settingCount: values.count
        )
    }

    @discardableResult
    func apply(
        to store: UserDefaults = ProfileSettings.current,
        allowedKeys: Set<String> = Set(LocalSettingsBackup.defaultKeys)
    ) -> ImportResult {
        let catalogKeys = Set(Self.homeCatalogPayloadKeys)
        var applied = 0
        var skipped = 0
        var appliedCatalogPayload = false
        for (key, value) in values {
            guard Self.isExportableKey(key), allowedKeys.contains(key) else {
                skipped += 1
                continue
            }
            if catalogKeys.contains(key) {
                guard case .dataBase64(let encoded) = value,
                      let rawData = Data(base64Encoded: encoded) else {
                    skipped += 1
                    continue
                }
                if HomeCatalogPayloadStore.write(rawData, forKey: key, in: store) {
                    applied += 1
                    appliedCatalogPayload = true
                } else {
                    skipped += 1
                }
                continue
            }
            value.write(to: store, forKey: key)
            applied += 1
        }
        if appliedCatalogPayload {
            let post = {
                NotificationCenter.default.post(name: TVHomeCatalogOrder.changedNotification, object: nil)
            }
            if Thread.isMainThread {
                post()
            } else {
                DispatchQueue.main.async(execute: post)
            }
        }
        return ImportResult(appliedCount: applied, skippedCount: skipped)
    }
}
