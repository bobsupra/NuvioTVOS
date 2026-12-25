import Foundation

/// The viewer's GitHub account, which shared openings are sent with: as issues of the database's
/// repository, where a script checks them and puts them into the database. They sign in with a code
/// on another device, and the only thing GitHub lets Nuvio do for them is to write issues there.
actor OpeningGitHub {
    /// The app registered at GitHub and the repository it is installed in.
    struct Place: Equatable, Sendable {
        var site = URL(string: "https://github.com")!
        var api = URL(string: "https://api.github.com")!
        /// Not a secret: signing in with a code needs none.
        var clientID: String
        var repository: String
    }

    struct Login: Codable, Equatable, Sendable {
        var userName: String
        var token: String
        var refreshToken: String?
        /// Nil when it doesn't.
        var expiresAt: Date?
    }

    struct Code: Equatable, Sendable {
        /// What the viewer enters.
        let userCode: String
        let page: URL
        let deviceCode: String
        let interval: TimeInterval
        let expiresAt: Date
    }

    enum SignInError: Error, Equatable { case denied, expired, noAnswer }

    /// Where the login is kept: the Keychain, one for each profile.
    struct Store: Sendable {
        var read: @Sendable (_ profile: String) -> Login?
        var write: @Sendable (Login?, _ profile: String) -> Void

        static let keychain = Store(read: { OpeningGitHub.login(for: $0) }, write: { OpeningGitHub.keep($0, for: $1) })
    }

    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, Int)

    static let shared = OpeningGitHub(place: place, logins: logins)
    /// An answer that comes after the viewer signed out can't bring the login back.
    private static let logins = AccountLoginGenerations()

    /// Of the GitHub App "Nuvio Openings", which may only write issues in the database's repository. Not a secret.
    private static let clientID = "Iv23lie6dZOXLUqSXuSs"

    static var place: Place {
        // For trying it out, as in `OpeningDatabase`: another server in place of GitHub.
        if let told = OpeningDatabase.address("nuvio.openings.github", published: nil) {
            return Place(site: told, api: told, clientID: "test", repository: "test/openings")
        }
        return Place(clientID: clientID, repository: OpeningDatabase.repository)
    }

    /// GitHub takes no longer ones.
    static let maxCharacters = 65_536

    private let place: Place
    private let store: Store
    private let logins: AccountLoginGenerations
    private let fetch: Fetch
    private let pause: @Sendable (TimeInterval) async throws -> Void

    init(
        place: Place, store: Store = .keychain, logins: AccountLoginGenerations = AccountLoginGenerations(),
        fetch: @escaping Fetch = OpeningGitHub.download,
        pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.place = place
        self.store = store
        self.logins = logins
        self.fetch = fetch
        self.pause = pause
    }

    // MARK: Signing in

    func code() async throws -> Code {
        struct Answer: Decodable {
            let device_code: String
            let user_code: String
            let verification_uri: URL
            let expires_in: Double
            let interval: Double?
        }
        guard let (data, status) = try? await fetch(Self.form(place, "login/device/code", [:])), status == 200,
              let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw SignInError.noAnswer }
        return Code(
            userCode: answer.user_code, page: answer.verification_uri, deviceCode: answer.device_code,
            interval: max(answer.interval ?? 5, 1), expiresAt: Date().addingTimeInterval(answer.expires_in)
        )
    }

    /// Until the viewer has entered the code. The login is kept for the profile that asked for it.
    func signIn(with code: Code, for profile: String) async throws -> Login {
        let generation = logins.begin(for: profile)
        var interval = code.interval
        while Date() < code.expiresAt {
            try await pause(interval)
            switch await tokens(["device_code": code.deviceCode, "grant_type": "urn:ietf:params:oauth:grant-type:device_code"]) {
            case .tokens(var login):
                login.userName = try await name(token: login.token)
                try Task.checkCancellation()
                guard logins.commit(generation, for: profile, { store.write(login, profile) }) else { throw SignInError.noAnswer }
                return login
            case .error("slow_down"): interval += 5
            case .error("authorization_pending"), .noAnswer: break
            case .error("access_denied"): throw SignInError.denied
            case .error("expired_token"): throw SignInError.expired
            case .error: throw SignInError.noAnswer
            }
        }
        throw SignInError.expired
    }

    private enum Tokens {
        case tokens(Login)
        case error(String)
        case noAnswer
    }

    private func tokens(_ fields: [String: String]) async -> Tokens {
        struct Answer: Decodable {
            let access_token: String?
            let refresh_token: String?
            let expires_in: Double?
            let error: String?
        }
        // An error comes with the status 200 as well.
        guard let (data, status) = try? await fetch(Self.form(place, "login/oauth/access_token", fields)), status < 500, status != 429,
              let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return .noAnswer }
        if let token = answer.access_token, !token.isEmpty {
            return .tokens(Login(
                userName: "", token: token, refreshToken: answer.refresh_token,
                expiresAt: answer.expires_in.map { Date().addingTimeInterval($0) }
            ))
        }
        return answer.error.map(Tokens.error) ?? .noAnswer
    }

    private func name(token: String) async throws -> String {
        struct User: Decodable { let login: String }
        for wait in [0, 2, 5] as [TimeInterval] {
            if wait > 0 { try await pause(wait) }
            if let (data, status) = try? await fetch(Self.request(place, "user", token: token)), status == 200,
               let user = try? JSONDecoder().decode(User.self, from: data) { return user.login }
        }
        throw SignInError.noAnswer
    }

    // MARK: Sending

    func send(_ contribution: Data, from profile: String) async -> OpeningShare.Answer {
        guard let issue = Self.issue(contribution), issue.body.utf16.count <= Self.maxCharacters,
              let body = try? JSONEncoder().encode(issue) else { return .refused }
        guard var login = await validLogin(of: profile) else { return .notNow }
        var request = Self.request(place, "repos/\(place.repository)/issues", token: login.token, method: "POST", body: body)
        var answer = try? await fetch(request)
        if answer?.1 == 401 {
            // The token ended sooner than it said.
            guard let new = await renewed(login, of: profile) else { return .notNow }
            login = new
            request.setValue("Bearer \(login.token)", forHTTPHeaderField: "Authorization")
            answer = try? await fetch(request)
        }
        guard let (data, status) = answer else { return .notNow }
        switch status {
        case 200..<300:
            struct Issue: Decodable { let number: Int }
            // Closed by the viewer themself, so GitHub sends them no message about it.
            if let number = (try? JSONDecoder().decode(Issue.self, from: data))?.number {
                _ = try? await fetch(Self.request(
                    place, "repos/\(place.repository)/issues/\(number)", token: login.token, method: "PATCH", body: Data(#"{"state":"closed"}"#.utf8)
                ))
            }
            return .accepted
        case 404, 410, 422: return .refused
        default: return .notNow
        }
    }

    struct Issue: Codable, Equatable {
        let title: String
        let body: String
    }

    static func issue(_ contribution: Data) -> Issue? {
        guard let one = try? JSONDecoder().decode(OpeningContribution.self, from: contribution) else { return nil }
        return Issue(
            title: "Opening: \(one.show) " + String(format: "S%02dE%02d", one.season, one.episode),
            body: "Sent by Nuvio, because sharing openings and endings is turned on there. The database takes it from here; there is nothing to do.\n\n"
                + "```json\n\(String(decoding: contribution, as: UTF8.self))\n```\n"
        )
    }

    private func validLogin(of profile: String) async -> Login? {
        guard let login = store.read(profile) else { return nil }
        guard let end = login.expiresAt, end.timeIntervalSinceNow < 60 else { return login }
        return await renewed(login, of: profile)
    }

    /// Each refresh token works once and brings the next one.
    private func renewed(_ login: Login, of profile: String) async -> Login? {
        let generation = logins.current(for: profile)
        let keep = { [logins, store] (new: Login?) in logins.commit(generation, for: profile) { store.write(new, profile) } }
        guard let refresh = login.refreshToken else {
            _ = keep(nil)
            return nil
        }
        switch await tokens(["grant_type": "refresh_token", "refresh_token": refresh]) {
        case .tokens(var new):
            new.userName = login.userName
            return keep(new) ? new : nil
        case .error:
            // Not used for half a year, or the viewer took the permission back at GitHub.
            _ = keep(nil)
            return nil
        case .noAnswer: return nil
        }
    }

    // MARK: Requests

    private static func form(_ place: Place, _ path: String, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: place.site.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = Data(fields.merging(["client_id": place.clientID]) { $1 }.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").utf8)
        return request
    }

    private static func request(_ place: Place, _ path: String, token: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: place.api.appendingPathComponent(path))
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return request
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.httpAdditionalHeaders = ["User-Agent": "NuvioTV/1.0"]
        return URLSession(configuration: configuration)
    }()

    @Sendable static func download(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http.statusCode)
    }

    // MARK: Keychain

    private static let service = "com.nuvio.tv.openings.github"
    static var keychain: ProviderCredentialKeychain = SystemProviderCredentialKeychain.shared

    static func login(for profileScope: String) -> Login? {
        guard case .value(let text) = keychain.read(service: service, account: profileScope) else { return nil }
        return try? JSONDecoder().decode(Login.self, from: Data(text.utf8))
    }

    /// Sharing was turned off, or the profile is gone: its id can come back with somebody else.
    static func signOut(_ profileScope: String) {
        logins.invalidate(profileScope) { keep(nil, for: profileScope) }
    }

    private static func keep(_ login: Login?, for profileScope: String) {
        if let login, let data = try? JSONEncoder().encode(login) {
            _ = keychain.write(String(decoding: data, as: UTF8.self), service: service, account: profileScope)
        } else {
            _ = keychain.delete(service: service, account: profileScope)
        }
    }
}
