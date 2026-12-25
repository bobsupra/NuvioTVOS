import Foundation

/// Sharing without an account: what the viewer's Nuvio found goes to an inbox at Cloudflare, which the
/// database's workflow empties. What came this way is kept apart from what GitHub accounts sent.
///
/// The inbox knows a sender only by a random number made for this: it tells nothing about the viewer or
/// the Apple TV, isn't published, and is there to take back everything one sender made up.
struct OpeningInbox: Sendable {
    /// `cloudflare/worker.js` of the database's repository. With nil sharing works only with a GitHub account.
    private static let published: String? = "https://inbox.nuvio-openings.workers.dev"

    static var site: URL? { OpeningDatabase.address("nuvio.openings.inbox", published: published) }

    /// The inbox takes no longer ones.
    static let maxCharacters = 65_536

    let site: URL
    var fetch: OpeningGitHub.Fetch = OpeningGitHub.download

    func send(_ contribution: Data, from sender: String) async -> OpeningShare.Answer {
        guard String(decoding: contribution, as: UTF8.self).utf16.count <= Self.maxCharacters else { return .refused }
        var request = URLRequest(url: site.appendingPathComponent("v1/contributions"))
        request.httpMethod = "POST"
        request.httpBody = contribution
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(sender, forHTTPHeaderField: "X-Nuvio-Sender")
        guard let (_, status) = try? await fetch(request) else { return .notNow }
        return switch status {
        case 200..<300: .accepted
        case 400, 413: .refused
        // Also 429, enough for one day.
        default: .notNow
        }
    }

    // MARK: The number

    private static let service = "com.nuvio.tv.openings.sender"
    static var keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared

    /// Nil when the profile doesn't share this way.
    static func sender(of profileScope: String) -> String? {
        guard case .value(let text) = keychain.read(service: service, account: profileScope) else { return nil }
        return UUID(uuidString: text)?.uuidString.lowercased()
    }

    static func start(for profileScope: String) {
        guard sender(of: profileScope) == nil else { return }
        _ = keychain.write(UUID().uuidString, service: service, account: profileScope)
    }

    /// Turned on again, the profile gets another number.
    static func stop(for profileScope: String) {
        _ = keychain.delete(service: service, account: profileScope)
    }
}
