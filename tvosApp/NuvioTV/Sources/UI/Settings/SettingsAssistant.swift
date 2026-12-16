import Foundation
import SwiftUI

// MARK: - Configuration

/// Settings → Integrations → Settings Assistant: the AI that answers a question asked in
/// the Settings search, with the viewer's own key. It uses Surprise Me's providers and
/// models, and their keys: one key per provider, shared with Surprise Me (and AI
/// Subtitles' key when none is saved there).
enum SettingsAssistantSettings {
    /// The provider chosen, without reading its key.
    static func provider(defaults: UserDefaults = ProfileSettings.current) -> SurpriseMeAIProvider {
        SurpriseMeAIProvider(rawValue: defaults.string(forKey: SettingsKey.settingsAssistantProvider) ?? "") ?? .off
    }

    static func configuration(defaults: UserDefaults = ProfileSettings.current) -> SurpriseMeAIConfiguration {
        let provider = Self.provider(defaults: defaults)
        return SurpriseMeAIConfiguration(
            provider: provider,
            apiKey: SurpriseMeAIKeyStore.apiKey(for: provider),
            model: SurpriseMeAIConfiguration.normalizedModel(defaults.string(forKey: SettingsKey.settingsAssistantModel), for: provider)
        )
    }
}

// MARK: - Guides

/// A short how-to the assistant is given with a question: what the settings can't
/// tell, such as the steps on an add-on's website. Downloaded from the guides
/// repository (`index.json` and one Markdown file each).
struct SettingsAssistantGuide: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let keywords: [String]
    let text: String
}

struct SettingsAssistantGuideIndex: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let id: String
        let title: String
        let file: String
        let keywords: [String]?
    }

    let version: Int
    let guides: [Entry]
}

/// The guides, kept in Caches. Before a question the index is asked again with its ETag,
/// so a guide changed in the repository is used at the next question (GitHub's raw
/// files can take a few minutes to show a change); unchanged, GitHub answers 304 and
/// nothing else is downloaded. Without a connection the guides kept are used; without
/// any, the assistant answers from the settings.
actor SettingsAssistantGuideStore {
    static let shared = SettingsAssistantGuideStore()

    /// The guides in the repository, as raw files (the folder the app has a copy of).
    static let baseURL = SettingsGuideDownloader.defaultSource

    struct Cache: Codable, Sendable {
        /// When the guides were last found current (downloaded, or unchanged).
        let fetchedAt: Date
        let guides: [SettingsAssistantGuide]
        /// The index's ETag, to ask whether it changed.
        var etag: String?
    }

    private let session: URLSession
    private let cacheURL: URL?
    /// The index isn't asked again sooner than this.
    private let checkInterval: TimeInterval
    private var cache: Cache?
    private var loaded = false
    private var lastCheck: Date?
    private var running: Task<[SettingsAssistantGuide], Error>?

    init(
        session: URLSession = .shared,
        cacheURL: URL? = SettingsAssistantGuideStore.defaultCacheURL,
        checkInterval: TimeInterval = 60
    ) {
        self.session = session
        self.cacheURL = cacheURL
        self.checkInterval = checkInterval
    }

    static var defaultCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SettingsAssistantGuides.json")
    }

    /// The guides kept, without downloading.
    func cached() -> Cache? {
        loadIfNeeded()
        return cache
    }

    /// The guides, current: the index is asked whether it changed (at most once a minute,
    /// unless `force`), and the guides are downloaded again only when it did.
    func guides(force: Bool = false) async throws -> [SettingsAssistantGuide] {
        loadIfNeeded()
        if !force, let cache, let lastCheck, Date().timeIntervalSince(lastCheck) < checkInterval {
            return cache.guides
        }
        // One check at a time: a question asked while the search's own check runs waits for it.
        if let running { return try await running.value }
        let task = Task { try await self.refresh(force: force) }
        running = task
        defer { running = nil }
        return try await task.value
    }

    private func refresh(force: Bool) async throws -> [SettingsAssistantGuide] {
        do {
            let etag = force ? nil : cache?.etag
            guard let changed = try await fetchIndex(ifNoneMatch: etag) else {
                // Unchanged since the guides kept were downloaded.
                lastCheck = Date()
                guard let kept = cache else { return [] }
                let current = Cache(fetchedAt: Date(), guides: kept.guides, etag: kept.etag)
                cache = current
                save(current)
                return current.guides
            }
            let guides = await download(changed.index)
            let fresh = Cache(fetchedAt: Date(), guides: guides, etag: changed.etag)
            cache = fresh
            save(fresh)
            lastCheck = Date()
            return guides
        } catch {
            if let cache { return cache.guides }
            throw error
        }
    }

    /// The index, or nil when it hasn't changed since `ifNoneMatch` (HTTP 304).
    private func fetchIndex(ifNoneMatch etag: String?) async throws -> (index: SettingsAssistantGuideIndex, etag: String?)? {
        var request = request(Self.baseURL.appendingPathComponent("index.json"))
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 304, etag != nil { return nil }
        guard (200...299).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        let index = try JSONDecoder().decode(SettingsAssistantGuideIndex.self, from: data)
        return (index: index, etag: http.value(forHTTPHeaderField: "ETag"))
    }

    private func download(_ index: SettingsAssistantGuideIndex) async -> [SettingsAssistantGuide] {
        var guides: [SettingsAssistantGuide] = []
        for entry in index.guides {
            // A file name only: the guides stay in their folder.
            guard !entry.file.contains("/"), !entry.file.contains(".."),
                  let data = try? await fetch(Self.baseURL.appendingPathComponent(entry.file)),
                  let text = String(data: data, encoding: .utf8) else { continue }
            guides.append(SettingsAssistantGuide(id: entry.id, title: entry.title, keywords: entry.keywords ?? [], text: SettingsAssistantPrompt.unlinked(text)))
        }
        return guides
    }

    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }

    private func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(for: request(url))
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL) else { return }
        cache = try? JSONDecoder().decode(Cache.self, from: data)
    }

    private func save(_ cache: Cache) {
        guard let cacheURL, let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }
}

// MARK: - Asking

/// The answer: a few sentences or steps, and the settings it points to.
struct SettingsAssistantAnswer: Equatable {
    let question: String
    let text: String
    let entries: [SettingsSearchEntry]
}

enum SettingsAssistantError: Error, Equatable {
    case rejectedKey
    case limitReached
    case http(Int)
    /// Still busy after asking again (Gemini's 503: "The model is overloaded").
    case busy(provider: String)
    case unreachable
    case unreadable

    var message: String {
        switch self {
        case .rejectedKey:
            return L10n.string("settings_assistant_error_key", fallback: "The AI provider rejected the key. Check it in Settings › Integrations › Settings Assistant.")
        case .limitReached:
            return L10n.string("settings_assistant_error_limit", fallback: "The AI provider's limit is reached. Try again later, or choose another model.")
        case .http(let status):
            return L10n.format("settings_assistant_error_http", fallback: "The AI provider didn't answer (HTTP %@).", "\(status)")
        case .busy(let provider):
            return L10n.format(
                "settings_assistant_error_busy",
                fallback: "%@ is busy right now. Try again in a minute, or choose another model.",
                provider
            )
        case .unreachable:
            return L10n.string("settings_assistant_error_unreachable", fallback: "Couldn't reach the AI provider. Check the connection and try again.")
        case .unreadable:
            return L10n.string("settings_assistant_error_unreadable", fallback: "The AI's answer couldn't be read. Try again.")
        }
    }
}

enum SettingsAssistantPrompt {
    /// How many settings an answer may point to.
    static let maxSettings = 6
    /// The guides sent with a question, in characters: all of them while they fit,
    /// otherwise the ones whose keywords the question has first.
    static let guideBudget = 48_000

    /// The guides for a question, within the budget.
    static func guides(_ guides: [SettingsAssistantGuide], for question: String, budget: Int = guideBudget) -> [SettingsAssistantGuide] {
        let total = guides.reduce(0) { sum, guide in sum + guide.text.count }
        if total <= budget { return guides }

        struct Ranked {
            let hits: Int
            let order: Int
            let guide: SettingsAssistantGuide
        }
        let words = folded(question)
        var ranked: [Ranked] = []
        for (order, guide) in guides.enumerated() {
            let hits = guide.keywords.filter { keyword in words.contains(folded(keyword)) }.count
            if hits > 0 { ranked.append(Ranked(hits: hits, order: order, guide: guide)) }
        }
        ranked.sort { lhs, rhs in
            lhs.hits != rhs.hits ? lhs.hits > rhs.hits : lhs.order < rhs.order
        }
        var chosen: [SettingsAssistantGuide] = []
        var used = 0
        for item in ranked where used + item.guide.text.count <= budget {
            chosen.append(item.guide)
            used += item.guide.text.count
        }
        return chosen
    }

    /// The settings as the prompt numbers them: path › title — what it does.
    static func settingsList(_ entries: [SettingsSearchEntry], index: SettingsSearchIndex) -> String {
        entries.enumerated().map { number, entry in
            var line = "\(number + 1). " + (index.path(of: entry) + [entry.localizedTitle]).joined(separator: " › ")
            if let subtitle = entry.localizedSubtitle, !subtitle.isEmpty {
                line += " — " + subtitle.replacingOccurrences(of: "\n", with: " ")
            }
            return line
        }.joined(separator: "\n")
    }

    static func prompt(question: String, settings: String, guides: [SettingsAssistantGuide], language: String) -> String {
        let guideText = guides.isEmpty
            ? "(none)"
            : guides.map { "=== \($0.title) ===\n\(unlinked($0.text))" }.joined(separator: "\n\n")
        return """
        You are the help assistant in the Settings of Nuvio, a movie and series app on Apple TV. \
        Answer the viewer's question about setting Nuvio up, in \(language).

        Use only the guides and the numbered list of settings below. When they don't cover the \
        question, say so in one sentence and point to the closest settings. Name settings exactly \
        as the list does, with their path (Settings › …). Steps outside the app (a website, an \
        add-on, a provider) come from the guides only; never make up a website, a menu or a setting.

        Keep it short: a sentence or two, then at most 8 short numbered steps, 150 words at most. \
        Plain text with line breaks; no Markdown headings, tables, bold or links: write a \
        setting's name as it is, never in brackets.

        Guides:
        \(guideText)

        Settings (number. path › setting — what it does):
        \(settings)

        Question: \(question)

        Answer with JSON only: {"answer":"…","settings":[12,40]}. "settings" holds up to \
        \(maxSettings) numbers from the list, most useful first: the settings the answer names \
        or the viewer should open next. Only numbers from the list.
        """
    }

    private struct Reply: Decodable {
        let answer: String?
        let settings: [Int]?
    }

    /// Reads the AI's reply: its text, and the settings it chose from the list.
    /// Numbers outside the list and repeats are dropped.
    static func parse(_ text: String, entries: [SettingsSearchEntry]) -> (text: String, entries: [SettingsSearchEntry])? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let reply = try? JSONDecoder().decode(Reply.self, from: Data(text[start...end].utf8)) else { return nil }
        let answer = unlinked(reply.answer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<Int>()
        let chosen = (reply.settings ?? []).compactMap { number -> SettingsSearchEntry? in
            let index = number - 1
            guard entries.indices.contains(index), seen.insert(index).inserted else { return nil }
            return entries[index]
        }
        guard !answer.isEmpty || !chosen.isEmpty else { return nil }
        return (answer, Array(chosen.prefix(maxSettings)))
    }

    private static let settingLink = try! NSRegularExpression(pattern: #"\[([^\]\n]+)\]\((?:setting:)?[^)\s]*\)"#)
    private static let picture = try! NSRegularExpression(pattern: #"(?m)^[ \t]*!\[([^\]\n]*)\]\([^)\s]+\)[ \t]*$"#)

    /// Text without the guides' links to settings (`[Name](setting:…)`) and bold marks: the
    /// AI reads, and shows, just the names. A picture leaves its caption.
    static func unlinked(_ text: String) -> String {
        let pictures = picture.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "(Picture: $1)")
        let range = NSRange(pictures.startIndex..., in: pictures)
        return settingLink.stringByReplacingMatches(in: pictures, range: range, withTemplate: "$1")
            .replacingOccurrences(of: "**", with: "")
    }

    /// Lowercased, without diacritics, for matching keywords.
    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    static func request(for prompt: String, configuration: SurpriseMeAIConfiguration) -> URLRequest? {
        let url: URL?
        var body: [String: Any]
        switch configuration.provider {
        case .off:
            return nil
        case .gemini:
            url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(configuration.model):generateContent")
            body = [
                "contents": [["parts": [["text": prompt]]]],
                "generationConfig": ["responseMimeType": "application/json", "temperature": 0.2],
            ]
        case .deepSeek, .openRouter, .aimlApi:
            switch configuration.provider {
            case .deepSeek: url = URL(string: "https://api.deepseek.com/chat/completions")
            case .aimlApi: url = URL(string: "https://api.aimlapi.com/v1/chat/completions")
            default: url = URL(string: "https://openrouter.ai/api/v1/chat/completions")
            }
            body = [
                "model": configuration.model,
                "messages": [["role": "user", "content": prompt]],
                "response_format": ["type": "json_object"],
            ]
            // Claude Haiku 5.5 on AI/ML API takes no temperature.
            if !(configuration.provider == .aimlApi && configuration.model == "anthropic/claude-haiku-5.5") {
                body["temperature"] = 0.2
            }
        }
        guard let url, let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if configuration.provider == .gemini {
            request.setValue(configuration.apiKey, forHTTPHeaderField: "x-goog-api-key")
        } else {
            request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = data
        return request
    }
}

/// The assistant's state in the Settings search. It outlives the search's views, so
/// Back from a setting it pointed to finds the answer still there.
@MainActor
final class SettingsAssistant: ObservableObject {
    static let shared = SettingsAssistant()

    enum State: Equatable {
        case idle
        case asking(String)
        case answered(SettingsAssistantAnswer)
        case failed(question: String, message: String)
    }

    @Published private(set) var state: State = .idle
    /// The focus of the setting last opened from the answer, for Back.
    var lastOpenedFocusID: String?

    private var task: Task<Void, Never>?
    private let guideStore: SettingsAssistantGuideStore

    init(guideStore: SettingsAssistantGuideStore = .shared) {
        self.guideStore = guideStore
    }

    /// The question the state is about, if any.
    var question: String? {
        switch state {
        case .idle: return nil
        case .asking(let question): return question
        case .answered(let answer): return answer.question
        case .failed(let question, _): return question
        }
    }

    var isAvailable: Bool { SettingsAssistantSettings.configuration().isUsable }

    /// The search opened with the assistant on: the guides are made current in the
    /// background, so the first answer doesn't wait for them.
    func prepareGuides() {
        let guideStore = guideStore
        Task.detached(priority: .utility) { _ = try? await guideStore.guides() }
    }

    /// The search's text changed: an answer to another question goes away.
    func queryChanged(_ query: String) {
        guard let question, Self.normalized(question) != Self.normalized(query) else { return }
        task?.cancel()
        task = nil
        lastOpenedFocusID = nil
        state = .idle
    }

    func ask(_ rawQuestion: String) {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        let configuration = SettingsAssistantSettings.configuration()
        guard !question.isEmpty, configuration.isUsable else { return }
        task?.cancel()
        lastOpenedFocusID = nil
        state = .asking(question)
        let language = Locale(identifier: "en").localizedString(forIdentifier: AppLocaleManager.shared.locale.identifier) ?? "English"
        let index = SettingsSearchIndex.shared
        let guideStore = guideStore
        task = Task { [weak self] in
            let guides = (try? await guideStore.guides()) ?? []
            let result = await Self.answer(
                question: question,
                index: index,
                guides: guides,
                language: language,
                configuration: configuration
            )
            guard !Task.isCancelled, let self, self.question == question else { return }
            switch result {
            case .success(let answer): self.state = .answered(answer)
            case .failure(let error): self.state = .failed(question: question, message: error.message)
            }
        }
    }

    /// Statuses that mean the provider is busy for a moment (Gemini's 503 "The model is
    /// overloaded"): the question is asked again after `retryDelays` (seconds, 2 then 5).
    nonisolated static let busyStatuses: Set<Int> = [500, 502, 503, 504]

    /// The model asked once more when the chosen one stays busy: the next of Gemini's, all on
    /// its free tier. Other providers' models can cost differently, so they get none.
    nonisolated static func fallbackModel(for configuration: SurpriseMeAIConfiguration) -> String? {
        guard configuration.provider == .gemini else { return nil }
        let models = configuration.provider.suggestedModels.map(\.id)
        guard let current = models.firstIndex(of: configuration.model) else { return models.first }
        let next = models[(current + 1) % models.count]
        return next == configuration.model ? nil : next
    }

    static func answer(
        question: String,
        index: SettingsSearchIndex,
        guides: [SettingsAssistantGuide],
        language: String,
        configuration: SurpriseMeAIConfiguration,
        session: URLSession = .shared,
        retryDelays: [Double] = [2, 5]
    ) async -> Result<SettingsAssistantAnswer, SettingsAssistantError> {
        let entries = index.entries
        let prompt = SettingsAssistantPrompt.prompt(
            question: question,
            settings: SettingsAssistantPrompt.settingsList(entries, index: index),
            guides: SettingsAssistantPrompt.guides(guides, for: question),
            language: language
        )
        // The chosen model, again while it's busy, then once the fallback.
        var attempts = [(model: configuration.model, delay: 0.0)] + retryDelays.map { (model: configuration.model, delay: $0) }
        if let fallback = fallbackModel(for: configuration) { attempts.append((model: fallback, delay: 0)) }
        for attempt in attempts {
            if attempt.delay > 0 { try? await Task.sleep(nanoseconds: UInt64(attempt.delay * 1_000_000_000)) }
            if Task.isCancelled { break }
            let asked = SurpriseMeAIConfiguration(provider: configuration.provider, apiKey: configuration.apiKey, model: attempt.model)
            let result = await ask(prompt, question: question, entries: entries, configuration: asked, session: session)
            if case .failure(.busy) = result { continue }
            return result
        }
        return .failure(.busy(provider: configuration.provider.rawValue))
    }

    /// One request to the provider.
    private static func ask(
        _ prompt: String,
        question: String,
        entries: [SettingsSearchEntry],
        configuration: SurpriseMeAIConfiguration,
        session: URLSession
    ) async -> Result<SettingsAssistantAnswer, SettingsAssistantError> {
        guard let request = SettingsAssistantPrompt.request(for: prompt, configuration: configuration) else {
            return .failure(.unreadable)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            return .failure(.unreachable)
        }
        guard let http = response as? HTTPURLResponse else { return .failure(.unreachable) }
        switch http.statusCode {
        case 200...299: break
        case 400 where configuration.provider == .gemini && String(decoding: data, as: UTF8.self).contains("API_KEY"):
            return .failure(.rejectedKey)
        case 401, 403: return .failure(.rejectedKey)
        case 402, 429: return .failure(.limitReached)
        case let status where busyStatuses.contains(status): return .failure(.busy(provider: configuration.provider.rawValue))
        default: return .failure(.http(http.statusCode))
        }
        guard let text = SurpriseMeAI.responseText(from: data, provider: configuration.provider),
              let parsed = SettingsAssistantPrompt.parse(text, entries: entries) else {
            return .failure(.unreadable)
        }
        return .success(SettingsAssistantAnswer(question: question, text: parsed.text, entries: parsed.entries))
    }

    private static func normalized(_ text: String) -> String {
        SettingsAssistantPrompt.folded(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
