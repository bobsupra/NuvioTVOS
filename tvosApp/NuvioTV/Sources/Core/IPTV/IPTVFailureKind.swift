import Foundation

/// Presentation categories deliberately omit raw URLs, response bodies and
/// transport error descriptions, which can contain account credentials.
enum IPTVFailureKind: Equatable {
    case invalidAddress, authentication, rateLimited, blockedRedirect, invalidContent, tooLarge, storage, network, other

    static func classify(_ error: Error) -> Self {
        if let error = error as? IPTVPlaylistLoadError {
            switch error {
            case .invalidURL, .invalidSourceID: return .invalidAddress
            case .invalidResponse, .invalidEncoding: return .invalidContent
            case .tooLarge: return .tooLarge
            case .httpStatus(let code): return status(code)
            }
        }
        if let error = error as? IPTVXtreamError {
            switch error {
            case .invalidConfiguration: return .invalidAddress
            case .authenticationFailed: return .authentication
            case .invalidResponse: return .invalidContent
            case .tooLarge: return .tooLarge
            case .httpStatus(let code): return status(code)
            case .blockedRedirect: return .blockedRedirect
            }
        }
        if let error = error as? IPTVStalkerError {
            switch error {
            case .invalidPortal, .invalidMAC: return .invalidAddress
            case .invalidResponse: return .invalidContent
            case .tooLarge: return .tooLarge
            case .httpStatus(let code): return status(code)
            }
        }
        if let error = error as? IPTVAddonError {
            switch error {
            case .invalidManifestURL, .invalidCatalog: return .invalidAddress
            case .catalogNotFound, .invalidResponse, .noPlayableStream: return .invalidContent
            case .tooLarge: return .tooLarge
            case .rateLimited: return .rateLimited
            case .httpStatus(let code): return status(code)
            }
        }
        if error is IPTVPlaylistParser.ParserError || error is DecodingError { return .invalidContent }
        if let error = error as? IPTVSourceStoreError {
            switch error {
            case .invalidProfile, .invalidSource, .duplicateID: return .invalidAddress
            case .keychain: return .storage
            }
        }
        if error is URLError { return .network }
        return .other
    }

    var localizationKey: String {
        switch self {
        case .invalidAddress: return "iptv_error_address"
        case .authentication: return "iptv_error_auth"
        case .rateLimited: return "iptv_error_rate_limited"
        case .blockedRedirect: return "iptv_error_redirect"
        case .invalidContent: return "iptv_error_content"
        case .tooLarge: return "iptv_error_size"
        case .storage: return "iptv_error_storage"
        case .network: return "iptv_error_network"
        case .other: return "iptv_load_error"
        }
    }

    var fallbackMessage: String {
        switch self {
        case .invalidAddress: return "Check the source address and account details."
        case .authentication: return "The provider rejected access. Check your account details."
        case .rateLimited: return "The provider is temporarily limiting requests. Wait a moment and try again."
        case .blockedRedirect: return "This source redirected to another server and was blocked for security."
        case .invalidContent: return "The provider returned data that Live TV could not read."
        case .tooLarge: return "This source is too large to load."
        case .storage: return "Could not save this source securely on this device."
        case .network: return "Could not reach the provider. Check your connection and try again."
        case .other: return "Could not load this source. Please try again."
        }
    }

    /// Safe user-facing detail when an error carries sanitized redirect context.
    static func detailMessage(for error: Error) -> String? {
        guard case IPTVXtreamError.blockedRedirect(let status, let detail) = error else {
            return nil
        }
        return "Blocked HTTP \(status) redirect to \(detail). Enter that server URL directly if you trust it."
    }

    private static func status(_ code: Int) -> Self {
        if code == 401 || code == 403 { return .authentication }
        if code == 429 { return .rateLimited }
        return .network
    }
}
