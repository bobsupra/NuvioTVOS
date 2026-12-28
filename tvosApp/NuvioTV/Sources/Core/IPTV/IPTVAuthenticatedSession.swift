import Foundation

/// Used for account API requests, not media playback: provider credentials may
/// appear in query parameters or headers and must not follow cross-origin redirects.
enum IPTVAuthenticatedSession {
    static let shared = URLSession(configuration: .ephemeral, delegate: RedirectGuard(), delegateQueue: nil)

    static func allowsRedirect(from source: URL, to destination: URL) -> Bool {
        if IPTVStalkerRedirectGuard.sameOrigin(source, destination) {
            return true
        }
        guard let sourceScheme = source.scheme?.lowercased(),
              let destinationScheme = destination.scheme?.lowercased(),
              sourceScheme == "http",
              destinationScheme == "https",
              let sourceHost = source.host?.lowercased(),
              let destinationHost = destination.host?.lowercased(),
              !sourceHost.isEmpty,
              sourceHost == destinationHost else {
            return false
        }
        let sourcePort = source.port ?? 80
        let destinationPort = destination.port ?? 443
        return sourcePort == 80 && destinationPort == 443
    }

    /// Returns a credential-free summary for a blocked redirect containing only
    /// the destination origin (`scheme://host[:port]`), block reason, and
    /// whether userinfo or credential query keys are present.
    static func blockedRedirectDetail(from source: URL?, to destination: URL?) -> String {
        guard let destination,
              let components = URLComponents(url: destination, resolvingAgainstBaseURL: false),
              let destScheme = components.scheme?.lowercased(),
              !destScheme.isEmpty else {
            return "invalid target"
        }
        guard destScheme == "http" || destScheme == "https" else {
            return "unsupported scheme"
        }
        guard let rawHost = components.host?.lowercased(),
              !rawHost.isEmpty,
              rawHost.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else {
            return "invalid target"
        }

        let formattedHost = rawHost.contains(":") && !rawHost.hasPrefix("[") ? "[\(rawHost)]" : rawHost
        let defaultPort = destScheme == "https" ? 443 : 80
        let portSuffix: String
        if let port = components.port, port != defaultPort {
            portSuffix = ":\(port)"
        } else {
            portSuffix = ""
        }
        let origin = "\(destScheme)://\(formattedHost)\(portSuffix)"

        let reason: String
        if let source,
           let sourceScheme = source.scheme?.lowercased(),
           let sourceHost = source.host?.lowercased() {
            let isDowngrade = sourceScheme == "https" && destScheme == "http"
            if sourceHost != rawHost {
                reason = isDowngrade ? "different host, https→http downgrade" : "different host"
            } else if isDowngrade {
                reason = "https→http downgrade"
            } else {
                reason = "different port"
            }
        } else {
            reason = "unverified origin"
        }

        let hasUserInfo = components.user != nil || components.password != nil
        let hasCredentialQuery = components.queryItems?.contains(where: { item in
            let name = item.name.lowercased()
            return name == "username" || name == "password"
        }) ?? false
        let credentialsLabel = (hasUserInfo || hasCredentialQuery) ? "yes" : "no"

        return "\(origin) (\(reason); credentials: \(credentialsLabel))"
    }

    final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            let source = task.currentRequest?.url ?? task.originalRequest?.url
            let followed = source.flatMap { current in
                request.url.map { IPTVAuthenticatedSession.allowsRedirect(from: current, to: $0) }
            } ?? false
            let detail = followed ? nil : IPTVAuthenticatedSession.blockedRedirectDetail(from: source, to: request.url)
            (task.delegate as? IPTVBoundedDataDownloader)?.recordRedirect(
                status: response.statusCode,
                followed: followed,
                detail: detail
            )
            completionHandler(followed ? request : nil)
        }
    }
}
