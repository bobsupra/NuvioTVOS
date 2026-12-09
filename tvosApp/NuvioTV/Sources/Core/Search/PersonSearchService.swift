import Foundation

/// Finds actors, directors and writers by name with TMDB's `/search/person`, for the
/// search screen's People filter. A result opens `PersonBrowseView` by its TMDB id.
enum PersonSearchService {
    enum Failure: Error {
        case noApiKey
        case requestFailed
    }

    /// Whether people can be searched: TMDB needs the user's own API key.
    static var isAvailable: Bool { TmdbDetailsService.currentApiKey != nil }

    private static let cache = PersonSearchCache()

    static func search(_ query: String) async throws -> [TmdbPersonMetadata] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let apiKey = TmdbDetailsService.currentApiKey else { throw Failure.noApiKey }
        let language = TmdbDetailsService.preferredLanguage
        let cacheKey = "\(language)|\(trimmed.lowercased())"
        if let cached = await cache.value(for: cacheKey) { return cached }

        var components = URLComponents(string: "https://api.themoviedb.org/3/search/person")!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "query", value: trimmed),
            URLQueryItem(name: "language", value: language),
            URLQueryItem(name: "include_adult", value: "false")
        ]
        guard let url = components.url else { throw Failure.requestFailed }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let payload = try? JSONDecoder().decode(SearchPayload.self, from: data) else {
            throw Failure.requestFailed
        }
        let people = people(from: payload)
        await cache.insert(people, for: cacheKey)
        return people
    }

    /// TMDB orders by relevance and popularity already. Someone with no photo and no
    /// known work is almost always a namesake nobody is looking for, so they go last.
    static func people(from payload: SearchPayload) -> [TmdbPersonMetadata] {
        let results = (payload.results ?? []).filter { $0.adult != true }
        let ranked = results.filter(\.isNotable) + results.filter { !$0.isNotable }
        return ranked.compactMap { item in
            let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { return nil }
            let profileURL = item.profilePath.map { path in
                let clean = path.hasPrefix("/") ? String(path.dropFirst()) : path
                return "https://image.tmdb.org/t/p/w342/\(clean)"
            }
            return TmdbPersonMetadata(
                name: name,
                role: item.knownForSummary,
                profileURL: profileURL,
                tmdbId: item.id
            )
        }
    }

    struct SearchPayload: Decodable {
        let results: [Result]?

        struct Result: Decodable {
            let id: Int
            let name: String?
            let adult: Bool?
            let profilePath: String?
            let knownForDepartment: String?
            let knownFor: [KnownFor]?

            enum CodingKeys: String, CodingKey {
                case id, name, adult
                case profilePath = "profile_path"
                case knownForDepartment = "known_for_department"
                case knownFor = "known_for"
            }

            var isNotable: Bool { profilePath != nil || !(knownFor ?? []).isEmpty }

            /// The line under the name: their best-known title, as Trakt shows it.
            var knownForSummary: String? {
                let title = (knownFor ?? []).lazy
                    .compactMap { ($0.title ?? $0.name)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty }
                return title ?? departmentTitle
            }

            private var departmentTitle: String? {
                switch knownForDepartment {
                case "Acting": return L10n.string("search_people_department_acting", fallback: "Acting")
                case "Directing": return L10n.string("details_director", fallback: "Director")
                case "Writing": return L10n.string("search_people_department_writing", fallback: "Writing")
                default: return knownForDepartment
                }
            }
        }

        struct KnownFor: Decodable {
            let title: String?
            let name: String?
        }
    }
}

private actor PersonSearchCache {
    private var entries: [String: [TmdbPersonMetadata]] = [:]
    private var order: [String] = []

    func value(for key: String) -> [TmdbPersonMetadata]? { entries[key] }

    func insert(_ people: [TmdbPersonMetadata], for key: String) {
        if entries[key] == nil { order.append(key) }
        entries[key] = people
        while order.count > 40 {
            entries[order.removeFirst()] = nil
        }
    }
}
