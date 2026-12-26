import XCTest
@testable import NuvioTV

/// Settings › Integrations › Usenet › Usenet Direct: what the row finds, and what installing does.
@MainActor
final class UsenetDirectPluginTests: XCTestCase {
    private var store: PluginStore { PluginStore.shared }
    private var savedAutoUpdate: Any?
    private var savedEnabled = true

    override func setUp() async throws {
        savedAutoUpdate = UserDefaults.standard.object(forKey: PluginStore.autoUpdateKey)
        store.setAutoUpdates(false)
        store.ensureLoaded()
        savedEnabled = store.state.pluginsEnabled
        try XCTSkipIf(
            UsenetDirectPlugin.installed(in: store.state.scrapers) != nil,
            "Usenet Direct is installed in this simulator; the test would remove it."
        )
        UsenetDirectStub.requests = 0
        UsenetDirectStub.isDown = false
        URLProtocol.registerClass(UsenetDirectStub.self)
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(UsenetDirectStub.self)
        if UsenetDirectStub.requests > 0 { store.removeRepository(UsenetDirectPlugin.manifestURL) }
        store.setPluginsEnabled(savedEnabled)
        store.setAutoUpdates(savedAutoUpdate as? Bool ?? true)
        if savedAutoUpdate == nil { UserDefaults.standard.removeObject(forKey: PluginStore.autoUpdateKey) }
    }

    func testInstallingAddsThePluginAndTurnsPluginsOn() async throws {
        store.setPluginsEnabled(false)

        let scraper = try await UsenetDirectPlugin.install()

        XCTAssertEqual(scraper.scraperID, "usenet-direct")
        XCTAssertEqual(scraper.repositoryURL, UsenetDirectPlugin.manifestURL)
        XCTAssertTrue(store.state.pluginsEnabled)
        XCTAssertTrue(UsenetDirectPlugin.isOn(scraper, pluginsEnabled: store.state.pluginsEnabled))
    }

    func testTurningItBackOnDownloadsNothing() async throws {
        let scraper = try await UsenetDirectPlugin.install()
        store.setScraperEnabled(scraper.id, enabled: false)
        store.setPluginsEnabled(false)
        let before = UsenetDirectStub.requests

        let again = try await UsenetDirectPlugin.install()

        XCTAssertEqual(again.id, scraper.id)
        XCTAssertTrue(again.enabled)
        XCTAssertTrue(store.state.pluginsEnabled)
        XCTAssertEqual(UsenetDirectStub.requests, before)
        XCTAssertEqual(store.repositories.filter { $0.manifestURL == UsenetDirectPlugin.manifestURL }.count, 1)
    }

    func testARepositoryWithoutThePluginIsLeftOutAgain() async throws {
        store.setPluginsEnabled(false)
        let other = UsenetDirectPlugin.manifestURL.replacingOccurrences(of: "manifest.json", with: "other/manifest.json")

        do {
            _ = try await UsenetDirectPlugin.install(from: other)
            XCTFail("A repository without Usenet Direct must not count as installed")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Usenet Direct isn't in the repository at this address.")
        }

        XCTAssertFalse(store.repositories.contains { $0.manifestURL == other })
        XCTAssertFalse(store.state.pluginsEnabled)
    }

    func testAnotherAddressCanBeUsed() async throws {
        let moved = UsenetDirectPlugin.manifestURL.replacingOccurrences(of: "manifest.json", with: "moved/manifest.json")
        defer { store.removeRepository(moved) }

        let scraper = try await UsenetDirectPlugin.install(from: "  " + moved + " ")

        XCTAssertEqual(scraper.repositoryURL, moved)
        XCTAssertFalse(store.repositories.contains { $0.manifestURL == UsenetDirectPlugin.manifestURL })
    }

    func testAFailedDownloadChangesNothing() async throws {
        store.setPluginsEnabled(false)
        UsenetDirectStub.isDown = true

        do {
            _ = try await UsenetDirectPlugin.install()
            XCTFail("Installing without the repository must fail")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }

        XCTAssertNil(UsenetDirectPlugin.installed(in: store.state.scrapers))
        XCTAssertFalse(store.state.pluginsEnabled)
    }

    func testTheOneThatIsOnIsFoundWhicheverRepositoryItCameFrom() async throws {
        var off = try await UsenetDirectPlugin.install()
        let on = off
        off.enabled = false

        XCTAssertEqual(UsenetDirectPlugin.installed(in: [off, on]), on)
        XCTAssertEqual(UsenetDirectPlugin.installed(in: [off]), off)
        XCTAssertNil(UsenetDirectPlugin.installed(in: []))
        XCTAssertFalse(UsenetDirectPlugin.isOn(off, pluginsEnabled: true))
        XCTAssertFalse(UsenetDirectPlugin.isOn(on, pluginsEnabled: false))
    }
}

/// Serves the plugin's repository, so the tests need no network.
private final class UsenetDirectStub: URLProtocol {
    private static let lock = NSLock()
    private static var storedRequests = 0
    private static var storedIsDown = false

    static var requests: Int {
        get { lock.withLock { storedRequests } }
        set { lock.withLock { storedRequests = newValue } }
    }

    static var isDown: Bool {
        get { lock.withLock { storedIsDown } }
        set { lock.withLock { storedIsDown = newValue } }
    }

    private static let folder = UsenetDirectPlugin.manifestURL.replacingOccurrences(of: "manifest.json", with: "")

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.absoluteString.hasPrefix(folder) == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.requests += 1
        let manifest = """
        { "name": "Usenet Direct", "version": "1",
          "scrapers": [{ "id": "\(url.path.contains("/other/") ? "something-else" : "usenet-direct")", "name": "Usenet Direct", "filename": "usenet-direct.js", "hasSettings": true }] }
        """
        let body = url.lastPathComponent == "manifest.json" ? manifest : "module.exports = {};"
        let response = HTTPURLResponse(url: url, statusCode: Self.isDown ? 503 : 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((Self.isDown ? "" : body).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
