import Foundation

/// How long a debrid service that says nothing is waited for. A slow service is not a dead one: a
/// large torrent can take it longer than anyone would wait for one that is down. Past `quiet` the
/// same address is asked without a key, which the service refuses at once when it is alive. Only if
/// that gets no answer within `probe` either is the request given up. Otherwise it keeps the
/// system's limit of 60 s.
struct DebridPatience: Equatable, Sendable {
    let quiet: TimeInterval
    let probe: TimeInterval

    static let link = DebridPatience(quiet: 8, probe: 7)
    static let cacheCheck = DebridPatience(quiet: 4, probe: 4)

    func data(for request: URLRequest, session: URLSession) async throws -> (Data, URLResponse) {
        try await withThrowingTaskGroup(of: (Data, URLResponse)?.self) { group in
            group.addTask { try await session.data(for: request) }
            group.addTask {
                try await Task.sleep(for: .seconds(quiet))
                // The key can be in the query.
                var address = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
                address?.query = nil
                guard let url = address?.url else { return nil }
                var probe = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: self.probe)
                probe.httpMethod = "HEAD"
                probe.httpShouldHandleCookies = false
                do {
                    _ = try await session.data(for: probe)
                } catch let error as URLError where error.code != .timedOut {
                    // Not silence: the request itself says what is wrong.
                }
                return nil
            }
            defer { group.cancelAll() }
            while let answer = try await group.next() {
                if let answer { return answer }
            }
            throw URLError(.timedOut)
        }
    }
}
