//
//  PluginStoreRefreshTests.swift
//  NuvioTVTests
//
//  Updating a plugin repository when a provider's file does not download:
//  the provider installed on this Apple TV stays, with the user's switch and
//  its code.
//

import XCTest
@testable import NuvioTV

@MainActor
final class PluginStoreRefreshTests: XCTestCase {
    private var store: PluginStore { PluginStore.shared }
    private var manifestURL = ""
    private var savedAutoUpdate: Any?

    override func setUp() async throws {
        // The app's own daily update must not take the test repository mid-test.
        savedAutoUpdate = UserDefaults.standard.object(forKey: PluginStore.autoUpdateKey)
        store.setAutoUpdates(false)
        manifestURL = "https://\(UUID().uuidString.lowercased())\(PluginRepositoryStub.hostSuffix)/manifest.json"
        URLProtocol.registerClass(PluginRepositoryStub.self)
    }

    override func tearDown() async throws {
        store.removeRepository(manifestURL)
        URLProtocol.unregisterClass(PluginRepositoryStub.self)
        PluginRepositoryStub.files = [:]
        store.setAutoUpdates(savedAutoUpdate as? Bool ?? true)
        if savedAutoUpdate == nil { UserDefaults.standard.removeObject(forKey: PluginStore.autoUpdateKey) }
    }

    func testProviderWhoseUpdateFailsKeepsItsSwitchAndItsCode() async throws {
        serve(version: "1", alpha: (200, "a1"), beta: (200, "b1"))
        try await store.addRepository(manifestURL)
        store.setScraperEnabled(id("b"), enabled: false)
        let beta = try XCTUnwrap(store.scraper(id: id("b")))

        serve(version: "2", alpha: (200, "a2"), beta: (503, ""))
        await store.refreshRepository(manifestURL)

        XCTAssertEqual(store.scrapers(in: manifestURL).map(\.name), ["Alpha", "Beta"])
        XCTAssertEqual(store.scraper(id: id("b")), beta)
        let keptCode = await store.code(for: beta)
        XCTAssertEqual(keptCode, "b1")
        let repository = try XCTUnwrap(store.repositories.first { $0.manifestURL == manifestURL })
        XCTAssertEqual(repository.version, "2")
        XCTAssertEqual(repository.errorMessage, "Not downloaded: Beta")

        serve(version: "3", alpha: (200, "a3"), beta: (200, "b3"))
        await store.refreshRepository(manifestURL)

        XCTAssertEqual(store.scraper(id: id("b"))?.enabled, false)
    }

    func testUpdateWhereEveryFileFailsLeavesTheRepositoryAsItWas() async throws {
        serve(version: "1", alpha: (200, "a1"), beta: (200, "b1"))
        var expected = try await store.addRepository(manifestURL)
        let providers = store.scrapers(in: manifestURL)

        serve(version: "2", alpha: (503, ""), beta: (503, ""))
        await store.refreshRepository(manifestURL)

        expected.errorMessage = "The providers' code could not be downloaded."
        XCTAssertEqual(store.repositories.first { $0.manifestURL == manifestURL }, expected)
        XCTAssertEqual(store.scrapers(in: manifestURL), providers)
    }

    func testNewRepositoryLeavesOutAProviderThatDidNotDownload() async throws {
        serve(version: "1", alpha: (200, "a1"), beta: (503, ""))
        let added = try await store.addRepository(manifestURL)

        XCTAssertEqual(store.scrapers(in: manifestURL).map(\.name), ["Alpha"])
        XCTAssertEqual(added.errorMessage, "Not downloaded: Beta")
    }

    private func serve(version: String, alpha: (Int, String), beta: (Int, String)) {
        let manifest = """
        {
          "name": "R", "version": "\(version)",
          "scrapers": [
            { "id": "a", "name": "Alpha", "filename": "a.js" },
            { "id": "b", "name": "Beta", "filename": "b.js" }
          ]
        }
        """
        PluginRepositoryStub.files = ["/manifest.json": (200, manifest), "/a.js": alpha, "/b.js": beta]
    }

    private func id(_ scraperID: String) -> String {
        PluginScraperRecord.makeID(repositoryURL: manifestURL, scraperID: scraperID)
    }
}

/// Serves a test repository to `URLSession.shared`, which the store downloads
/// with: it takes the test hosts only and leaves the app's own requests alone.
private final class PluginRepositoryStub: URLProtocol {
    static let hostSuffix = ".plugin-test.invalid"
    private static let lock = NSLock()
    private static var storedFiles: [String: (Int, String)] = [:]

    /// Status and body by path.
    static var files: [String: (Int, String)] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedFiles
        }
        set {
            lock.lock()
            storedFiles = newValue
            lock.unlock()
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(hostSuffix) == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let (status, body) = Self.files[url.path] ?? (404, "")
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
