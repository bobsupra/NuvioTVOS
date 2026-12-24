import Foundation

/// The folder on a NAS that finished downloads are sent to, over WebDAV.
///
/// WebDAV and not Samba, which Nuvio plays from: tvOS sends files by itself, also while the
/// Apple TV sleeps, only over http(s).
struct NASFolder: Codable, Equatable, Sendable {
    /// As typed, such as "192.168.1.10:5005/video".
    var address = ""
    var username = ""
    /// What the menus call it.
    var name = ""
    /// Only once the NAS says it has all of it.
    var deletesHere = true

    private static let key = "nuvio.tv.downloads.nas"
    private static let passwordID = "downloads-nas", scope = "device"

    static var saved: NASFolder? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(NASFolder.self, from: $0) }
    }

    var title: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "NAS" : name
    }

    static var password: String { SMBCredentialStore.password(forServerID: passwordID, profileScope: scope) }

    func save(password: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key)
        SMBCredentialStore.save(password, forServerID: Self.passwordID, profileScope: Self.scope)
    }

    static func forget() {
        UserDefaults.standard.removeObject(forKey: key)
        SMBCredentialStore.remove(forServerID: passwordID, profileScope: scope)
    }

    /// Ends with a slash. nil for what is no web address.
    var url: URL? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        if !text.hasSuffix("/") { text += "/" }
        guard let url = URL(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false, url.user == nil
        else { return nil }
        return url
    }

    /// Whether a link is to a file in the folder. Links are written down in several places;
    /// the password, which `headers` has, only in the Keychain.
    static func has(_ link: String) -> Bool {
        guard let folder = saved?.url?.absoluteString else { return false }
        return link.hasPrefix(folder)
    }

    /// Sent without being asked for: otherwise a whole film would go out before the NAS says no.
    func headers(password: String = NASFolder.password) -> [String: String] {
        guard !username.isEmpty else { return [:] }
        return ["Authorization": "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()]
    }

    func request(_ method: String, _ url: URL, password: String = NASFolder.password) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (name, value) in headers(password: password) { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    /// The release's own name when it has one: it says the quality, and Nuvio's Samba library
    /// reads it. Otherwise "Title (2024).mkv" or "Title S01E02.mkv".
    static func fileName(filename: String?, title: String, year: Int?, season: Int?, episode: Int?, kind: String) -> String {
        var name = ((filename ?? "") as NSString).deletingPathExtension
        if name.isEmpty {
            name = title
            if let season, let episode {
                name += String(format: " S%02dE%02d", season, episode)
            } else if let year {
                name += " (\(year))"
            }
        }
        // What Windows and Samba refuse in a name.
        name = name.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters))
            .joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return "\(name.isEmpty ? "Nuvio" : name).\(kind)"
    }

    /// Why the NAS did not take it. nil when it did.
    static func refusal(status: Int?) -> String? {
        switch status {
        case .some(200..<300): return nil
        case .some(401), .some(403): return L10n.string("nas_error_sign_in", fallback: "The NAS refused the name or password, or the folder can't be written to.")
        case .some(404), .some(409): return L10n.string("nas_error_folder", fallback: "The folder isn't on the NAS.")
        case .some(413), .some(507): return L10n.string("nas_error_full", fallback: "The NAS has no room for the file.")
        case .some(405), .some(501): return L10n.string("nas_error_webdav", fallback: "WebDAV isn't turned on at this address.")
        case .some(let status): return L10n.format("nas_error_status", fallback: "The NAS answered with error %d.", status)
        case nil: return L10n.string("nas_error_answer", fallback: "The NAS did not answer.")
        }
    }

    static func refusal(error: Error) -> String {
        switch (error as? URLError)?.code {
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .secureConnectionFailed:
            return L10n.string("nas_error_certificate", fallback: "The NAS has no trusted certificate. At home, use its http:// address.")
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut, .networkConnectionLost, .notConnectedToInternet:
            return refusal(status: nil)!
        default: return error.localizedDescription
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }()

    /// Writes a small file and deletes it again. nil when that worked.
    func problem(password: String) async -> String? {
        guard let folder = url else { return L10n.string("nas_error_address", fallback: "Type an address such as 192.168.1.10:5005/video.") }
        let probe = folder.appendingPathComponent("nuvio-test-\(UUID().uuidString.prefix(8)).txt")
        do {
            var look = request("PROPFIND", folder, password: password)
            look.setValue("0", forHTTPHeaderField: "Depth")
            let (_, response) = try await Self.session.data(for: look)
            let answer = response as? HTTPURLResponse
            if answer?.statusCode == 401, let wants = answer?.value(forHTTPHeaderField: "WWW-Authenticate")?.lowercased(), !wants.contains("basic") {
                return L10n.string("nas_error_digest", fallback: "The NAS wants another kind of sign-in. Turn on Basic for WebDAV.")
            }
            // A web page answers PROPFIND with 200 or an error of its own.
            if answer?.statusCode != 207 { return Self.refusal(status: answer?.statusCode == 200 ? 405 : answer?.statusCode) }
            let (_, written) = try await Self.session.upload(for: request("PUT", probe, password: password), from: Data("Nuvio".utf8))
            if let refusal = Self.refusal(status: (written as? HTTPURLResponse)?.statusCode) { return refusal }
            _ = try? await Self.session.data(for: request("DELETE", probe, password: password))
            return nil
        } catch {
            return Self.refusal(error: error)
        }
    }

    enum Found: Equatable { case nothing, file(size: Int64?), noAnswer }

    func find(_ url: URL) async -> Found {
        guard let (_, response) = try? await Self.session.data(for: request("HEAD", url)), let answer = response as? HTTPURLResponse else { return .noAnswer }
        switch answer.statusCode {
        case 200: return .file(size: answer.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init))
        case 404, 410: return .nothing
        default: return .noAnswer
        }
    }

    /// "Film.mkv", then "Film (2).mkv" and so on.
    static func numbered(_ name: String, _ number: Int) -> String {
        guard number > 1 else { return name }
        let parts = name as NSString
        return "\(parts.deletingPathExtension) (\(number)).\(parts.pathExtension)"
    }
}
