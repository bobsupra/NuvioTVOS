import XCTest
@testable import NuvioTV

/// The Settings Assistant: what it sends the AI (the numbered settings, the guides that
/// fit) and how it reads the reply (only settings from the list, each once).
final class SettingsAssistantTests: XCTestCase {
    private func index() throws -> SettingsSearchIndex {
        try XCTUnwrap(SettingsSearchIndex.load(from: Bundle(for: SettingsSearchNavigator.self)))
    }

    private func guide(_ id: String, keywords: [String], length: Int) -> SettingsAssistantGuide {
        SettingsAssistantGuide(id: id, title: id, keywords: keywords, text: String(repeating: "x", count: length))
    }

    func testParseKeepsNumbersFromTheListOnceEach() throws {
        let entries = Array(try index().entries.prefix(10))
        let reply = #"Sure: {"answer":"Open the first one.","settings":[2,2,99,0,3,-1]}"#
        let parsed = try XCTUnwrap(SettingsAssistantPrompt.parse(reply, entries: entries))
        XCTAssertEqual(parsed.text, "Open the first one.")
        XCTAssertEqual(parsed.entries.map(\.id), [entries[1].id, entries[2].id])
    }

    func testTheAIReadsAPictureAsItsCaption() {
        let text = """
        ## Steps
        ![Settings › Integrations: the card under **Plugins**](images/a.jpg)
        1. Open [Start AIOStreams](setting:tvos_settings_aiostreams_start_title).
        """
        XCTAssertEqual(SettingsAssistantPrompt.unlinked(text), """
        ## Steps
        (Picture: Settings › Integrations: the card under Plugins)
        1. Open Start AIOStreams.
        """)
    }

    func testParseKeepsAtMostSixSettings() throws {
        let entries = Array(try index().entries.prefix(10))
        let reply = #"{"answer":"Many.","settings":[1,2,3,4,5,6,7,8]}"#
        let parsed = try XCTUnwrap(SettingsAssistantPrompt.parse(reply, entries: entries))
        XCTAssertEqual(parsed.entries.count, SettingsAssistantPrompt.maxSettings)
    }

    func testParseRejectsAReplyWithoutJSONOrContent() throws {
        let entries = Array(try index().entries.prefix(3))
        XCTAssertNil(SettingsAssistantPrompt.parse("I can't help with that.", entries: entries))
        XCTAssertNil(SettingsAssistantPrompt.parse(#"{"answer":"  ","settings":[42]}"#, entries: entries))
    }

    func testEveryGuideIsSentWhileTheyFit() {
        let guides = [guide("a", keywords: ["usenet"], length: 100), guide("b", keywords: ["aio"], length: 100)]
        XCTAssertEqual(SettingsAssistantPrompt.guides(guides, for: "anything", budget: 1_000).map(\.id), ["a", "b"])
    }

    func testGuidesAreChosenByKeywordsWhenTheyDontFit() {
        let guides = [
            guide("usenet", keywords: ["usenet", "nzb"], length: 600),
            guide("aio", keywords: ["aio", "aiostreams"], length: 600),
            guide("addons", keywords: ["add-on"], length: 600),
        ]
        let chosen = SettingsAssistantPrompt.guides(guides, for: "Jak nastavím AIOStreams?", budget: 1_000)
        XCTAssertEqual(chosen.map(\.id), ["aio"])
    }

    func testThePromptNumbersTheSettingsAndCarriesTheGuides() throws {
        let index = try index()
        let entries = Array(index.entries.prefix(3))
        let list = SettingsAssistantPrompt.settingsList(entries, index: index)
        let lines = list.split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].hasPrefix("1. "))
        XCTAssertTrue(lines[2].hasPrefix("3. "))
        XCTAssertTrue(lines[0].contains(entries[0].localizedTitle))

        let prompt = SettingsAssistantPrompt.prompt(
            question: "How do I add Usenet?",
            settings: list,
            guides: [SettingsAssistantGuide(id: "usenet", title: "Usenet in Nuvio", keywords: [], text: "Add Server")],
            language: "Czech"
        )
        XCTAssertTrue(prompt.contains("in Czech"))
        XCTAssertTrue(prompt.contains("=== Usenet in Nuvio ==="))
        XCTAssertTrue(prompt.contains("Question: How do I add Usenet?"))
        XCTAssertTrue(prompt.contains(list))
    }

    func testTheGuideIndexDecodes() throws {
        let json = #"{"version":1,"guides":[{"id":"aiostreams","title":"AIOStreams in Nuvio","file":"aiostreams.md","keywords":["aio"]}]}"#
        let index = try JSONDecoder().decode(SettingsAssistantGuideIndex.self, from: Data(json.utf8))
        XCTAssertEqual(index.guides.first?.file, "aiostreams.md")
        XCTAssertEqual(index.guides.first?.keywords, ["aio"])
    }

    func testTheGuidesAreAskedForChangesAndKeptWhenUnchanged() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GuideServerStub.self]
        let session = URLSession(configuration: configuration)
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("guides-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: cacheURL) }
        let index = #"{"version":1,"guides":[{"id":"a","title":"A","file":"a.md","keywords":["x"]}]}"#
        GuideServerStub.reset([
            "index.json": (200, ["ETag": "\"v1\""], Data(index.utf8)),
            "a.md": (200, [:], Data("Guide A".utf8)),
        ])
        let store = SettingsAssistantGuideStore(session: session, cacheURL: cacheURL, checkInterval: 0)

        let first = try await store.guides()
        XCTAssertEqual(first.map(\.text), ["Guide A"])

        // Unchanged: one request with the ETag, answered 304, and nothing downloaded again.
        GuideServerStub.reset(["index.json": (304, [:], Data())])
        let second = try await store.guides()
        XCTAssertEqual(second.map(\.text), ["Guide A"])
        XCTAssertEqual(GuideServerStub.requests.map(\.url?.lastPathComponent), ["index.json"])
        XCTAssertEqual(GuideServerStub.requests.first?.value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")

        // Changed: the guides are downloaded again.
        GuideServerStub.reset([
            "index.json": (200, ["ETag": "\"v2\""], Data(index.utf8)),
            "a.md": (200, [:], Data("Guide A, new".utf8)),
        ])
        let third = try await store.guides()
        XCTAssertEqual(third.map(\.text), ["Guide A, new"])

        // Offline: the guides kept.
        GuideServerStub.reset([:])
        let fourth = try await store.guides()
        XCTAssertEqual(fourth.map(\.text), ["Guide A, new"])
    }

    func testAGuideThatFailedToDownloadIsAskedForAgain() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GuideServerStub.self]
        let session = URLSession(configuration: configuration)
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("guides-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: cacheURL) }
        let index = #"{"version":1,"guides":[{"id":"a","title":"A","file":"a.md"},{"id":"b","title":"B","file":"b.md"}]}"#
        // b.md fails: the guides that arrived are used.
        GuideServerStub.reset([
            "index.json": (200, ["ETag": "\"v1\""], Data(index.utf8)),
            "a.md": (200, [:], Data("Guide A".utf8)),
        ])
        let store = SettingsAssistantGuideStore(session: session, cacheURL: cacheURL, checkInterval: 0)

        let first = try await store.guides()
        XCTAssertEqual(first.map(\.id), ["a"])

        // The next check doesn't send the ETag (GitHub would answer 304), so everything is downloaded again.
        GuideServerStub.reset([
            "index.json": (200, ["ETag": "\"v1\""], Data(index.utf8)),
            "a.md": (200, [:], Data("Guide A".utf8)),
            "b.md": (200, [:], Data("Guide B".utf8)),
        ])
        let second = try await store.guides()
        XCTAssertEqual(GuideServerStub.requests.map(\.url?.lastPathComponent), ["index.json", "a.md", "b.md"])
        XCTAssertNil(GuideServerStub.requests.first?.value(forHTTPHeaderField: "If-None-Match"))
        XCTAssertEqual(second.map(\.id), ["a", "b"])
    }

    func testWithoutAIASearchOffersTheAIProviderSetting() throws {
        let provider = try index().entries.first { $0.title == "surprise_me_ai_provider" && $0.pages.contains(.settingsAssistant) }
        XCTAssertNotNil(provider, "the Search with AI row opens Settings Assistant's AI Provider")
        XCTAssertEqual(provider?.category, "Integrations")
    }

    func testWithoutAProviderTheAssistantIsOff() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SettingsAssistantTests"))
        defaults.removePersistentDomain(forName: "SettingsAssistantTests")
        let configuration = SettingsAssistantSettings.configuration(defaults: defaults)
        XCTAssertEqual(configuration.provider, .off)
        XCTAssertFalse(configuration.isUsable)
    }

    // MARK: A busy provider

    private func geminiSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AIServerStub.self]
        return URLSession(configuration: configuration)
    }

    private static let reply = Data(#"{"candidates":[{"content":{"parts":[{"text":"{\"answer\":\"Open it.\",\"settings\":[1]}"}]}}]}"#.utf8)

    @MainActor
    private func ask(model: String) async throws -> Result<SettingsAssistantAnswer, SettingsAssistantError> {
        await SettingsAssistant.answer(
            question: "how do I set up usenet",
            index: try index(),
            guides: [],
            language: "English",
            configuration: SurpriseMeAIConfiguration(provider: .gemini, apiKey: "test", model: model),
            session: geminiSession(),
            retryDelays: [0, 0]
        )
    }

    @MainActor
    func testABusyProviderIsAskedAgain() async throws {
        AIServerStub.reset(["gemini-3.6-flash:generateContent": [(503, Data()), (200, Self.reply)]])
        let result = try await ask(model: "gemini-3.6-flash")
        XCTAssertEqual(try result.get().text, "Open it.")
        XCTAssertEqual(AIServerStub.requests.count, 2)
    }

    @MainActor
    func testAModelThatStaysBusyGivesWayToTheNextOne() async throws {
        AIServerStub.reset([
            "gemini-3.6-flash:generateContent": [(503, Data())],
            "gemini-3.8-flash:generateContent": [(200, Self.reply)],
        ])
        let result = try await ask(model: "gemini-3.6-flash")
        XCTAssertEqual(try result.get().text, "Open it.")
        XCTAssertEqual(AIServerStub.requests.map(\.url?.lastPathComponent), [
            "gemini-3.6-flash:generateContent", "gemini-3.6-flash:generateContent",
            "gemini-3.6-flash:generateContent", "gemini-3.8-flash:generateContent",
        ])
    }

    @MainActor
    func testWhenEveryTryIsBusyTheMessageSaysSo() async throws {
        AIServerStub.reset([
            "gemini-3.5-flash-lite:generateContent": [(503, Data())],
            "gemini-3.6-flash:generateContent": [(503, Data())],
        ])
        let result = try await ask(model: "gemini-3.5-flash-lite")
        XCTAssertEqual(result, .failure(.busy(provider: "Gemini")))
        XCTAssertEqual(AIServerStub.requests.count, 4)
    }

    func testOnlyGeminiHasAFallbackModel() {
        XCTAssertEqual(SettingsAssistant.fallbackModel(for: .init(provider: .gemini, apiKey: "k", model: "gemini-3.8-flash")), "gemini-3.5-flash-lite")
        XCTAssertNil(SettingsAssistant.fallbackModel(for: .init(provider: .openRouter, apiKey: "k", model: "qwen/qwen3.7-flash")))
        XCTAssertNil(SettingsAssistant.fallbackModel(for: .init(provider: .deepSeek, apiKey: "k", model: "deepseek-flash")))
        XCTAssertNil(SettingsAssistant.fallbackModel(for: .init(provider: .aimlApi, apiKey: "k", model: "alibaba/qwen3.8-flash")))
    }

    func testAIMLAPIRequestUsesLowTemperatureAndOmitsItForHaiku() throws {
        let qwen = try XCTUnwrap(SettingsAssistantPrompt.request(
            for: "hi", configuration: .init(provider: .aimlApi, apiKey: "k", model: "alibaba/qwen3.8-flash")
        ))
        XCTAssertEqual(qwen.url?.absoluteString, "https://api.aimlapi.com/v1/chat/completions")
        let qwenBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(qwen.httpBody)) as? [String: Any])
        XCTAssertEqual(qwenBody["temperature"] as? Double, 0.2)

        let haiku = try XCTUnwrap(SettingsAssistantPrompt.request(
            for: "hi", configuration: .init(provider: .aimlApi, apiKey: "k", model: "anthropic/claude-haiku-5.5")
        ))
        let haikuBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(haiku.httpBody)) as? [String: Any])
        XCTAssertNil(haikuBody["temperature"])
    }

    func testTheModelFallsBackToTheProvidersDefault() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SettingsAssistantTests.model"))
        defaults.removePersistentDomain(forName: "SettingsAssistantTests.model")
        defaults.set(SurpriseMeAIProvider.gemini.rawValue, forKey: SettingsKey.settingsAssistantProvider)
        defaults.set("an-old-model", forKey: SettingsKey.settingsAssistantModel)
        XCTAssertEqual(SettingsAssistantSettings.configuration(defaults: defaults).model, SurpriseMeAIProvider.gemini.defaultModel)
    }
}

/// Answers the guide store's requests by file name; an unknown file fails like no connection.
private final class GuideServerStub: URLProtocol {
    private static let lock = NSLock()
    private static var responses: [String: (Int, [String: String], Data)] = [:]
    private static var recorded: [URLRequest] = []

    static var requests: [URLRequest] { lock.withLock { recorded } }

    static func reset(_ responses: [String: (Int, [String: String], Data)]) {
        lock.withLock {
            self.responses = responses
            recorded = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let answer = Self.lock.withLock { () -> (Int, [String: String], Data)? in
            Self.recorded.append(request)
            return Self.responses[url.lastPathComponent]
        }
        guard let answer,
              let response = HTTPURLResponse(url: url, statusCode: answer.0, httpVersion: "HTTP/1.1", headerFields: answer.1) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.2)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Answers the AI requests by the URL's last part, one response after another (the last one
/// again when they run out).
private final class AIServerStub: URLProtocol {
    private static let lock = NSLock()
    private static var responses: [String: [(Int, Data)]] = [:]
    private static var recorded: [URLRequest] = []

    static var requests: [URLRequest] { lock.withLock { recorded } }

    static func reset(_ responses: [String: [(Int, Data)]]) {
        lock.withLock {
            self.responses = responses
            recorded = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let answer = Self.lock.withLock { () -> (Int, Data)? in
            Self.recorded.append(request)
            guard var queue = Self.responses[url.lastPathComponent], let first = queue.first else { return nil }
            if queue.count > 1 { queue.removeFirst() }
            Self.responses[url.lastPathComponent] = queue
            return first
        }
        guard let answer,
              let response = HTTPURLResponse(url: url, statusCode: answer.0, httpVersion: "HTTP/1.1", headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.1)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
