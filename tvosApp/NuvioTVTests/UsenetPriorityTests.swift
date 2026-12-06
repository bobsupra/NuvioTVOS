import XCTest
@testable import NuvioTV

/// Server priorities: neighbours with the same priority share the articles, a lower one is a
/// backup (`UsenetConnectionPool`), and servers saved before priorities keep their order.
final class UsenetPriorityTests: XCTestCase {
    private func server(_ host: String, _ connections: Int, priority: Int? = nil) -> UsenetServerConfig {
        UsenetServerConfig(host: host, port: 563, useSSL: true, username: nil, password: nil,
                           maxConnections: connections, priority: priority)
    }

    func testServersWithoutAPriorityEachAreAGroupOfTheirOwn() {
        XCTAssertEqual(UsenetConnectionPool.groups(of: [server("a", 1), server("b", 1), server("c", 1)]),
                       [0..<1, 1..<2, 2..<3])
        XCTAssertEqual(UsenetConnectionPool.groups(of: []), [])
    }

    func testNeighboursWithTheSamePriorityAreOneGroup() {
        let servers = [server("a", 1, priority: 1), server("b", 1, priority: 1), server("c", 1, priority: 2),
                       server("d", 1), server("e", 1, priority: 2)]
        XCTAssertEqual(UsenetConnectionPool.groups(of: servers), [0..<2, 2..<3, 3..<4, 4..<5])
    }

    func testTheReadAheadCountsTheWholeFirstGroup() {
        let shared = UsenetConnectionPool(servers: [server("a", 20, priority: 1), server("b", 10, priority: 1),
                                                    server("c", 30, priority: 2)])
        XCTAssertEqual(shared.totalConnections, 60)
        XCTAssertEqual(shared.primaryConnections, 30, "both servers of the first group read ahead; the backup doesn't")

        let ordered = UsenetConnectionPool(servers: [server("a", 20, priority: 1), server("b", 10, priority: 2)])
        XCTAssertEqual(ordered.primaryConnections, 20)
    }

    func testArticlesStartOnEachServerOfAGroupAsOftenAsItHasConnectionsFree() {
        var starts: [Int: Int] = [:]
        for turn in 0..<300 {
            starts[UsenetConnectionPool.start(in: 2..<4, free: [20, 10], turn: UInt64(turn)), default: 0] += 1
        }
        XCTAssertEqual(starts[2], 200)
        XCTAssertEqual(starts[3], 100)
        // A server with every connection busy still gets its turn now and then.
        XCTAssertEqual(UsenetConnectionPool.start(in: 0..<2, free: [0, 5], turn: 0), 0)
        XCTAssertEqual(UsenetConnectionPool.start(in: 0..<2, free: [0, 5], turn: 1), 1)
        XCTAssertEqual(UsenetConnectionPool.start(in: 4..<5, free: [3], turn: 7), 4)
    }

    func testConnectionsOpenedAheadAreSpreadOverTheGroup() {
        XCTAssertEqual(UsenetConnectionPool.spread(4, over: [10, 10]), [0, 1, 0, 1])
        XCTAssertEqual(UsenetConnectionPool.spread(4, over: [1, 10]), [0, 1, 1, 1])
        XCTAssertEqual(UsenetConnectionPool.spread(4, over: [0, 0]), [])
        XCTAssertEqual(UsenetConnectionPool.spread(3, over: [5]), [0, 0, 0])
    }

    func testServersSavedBeforePrioritiesKeepTheirOrder() {
        let saved = (1...7).map { UsenetSavedServer(name: "", host: "s\($0).example", port: 563, useSSL: true,
                                                    username: "", connections: 5) }
        XCTAssertEqual(UsenetSettings.withPriorities(saved).map(\.priority), [1, 2, 3, 4, 5, 5, 5])

        var chosen = saved[0]
        chosen.priority = 3
        XCTAssertEqual(UsenetSettings.withPriorities([chosen, saved[1]]).map(\.priority), [3, 2])
    }

    func testANewServerComesAfterTheSavedOnes() {
        let store = UserDefaults(suiteName: "usenet-priority-\(UUID().uuidString)")!
        XCTAssertEqual(UsenetSettings.newServerPriority(store: store), 1)
        var first = UsenetSavedServer(name: "", host: "a.example", port: 563, useSSL: true, username: "", connections: 5)
        first.priority = 2
        store.set(try? JSONEncoder().encode([first]), forKey: UsenetSettings.serversKey)
        XCTAssertEqual(UsenetSettings.newServerPriority(store: store), 3)
    }

    func testOwnServersAreOrderedByPriority() {
        var a = UsenetSavedServer(name: "", host: "a.example", port: 563, useSSL: true, username: "", connections: 5)
        var b = a
        b.host = "b.example"
        var c = a
        c.host = "c.example"
        a.priority = 2
        b.priority = 1
        c.priority = 2
        XCTAssertEqual(UsenetSettings.byPriority([a, b, c]).map(\.host), ["b.example", "a.example", "c.example"])
    }

    func testAddonServersWithoutAPriorityComeFirstAndOthersJoinYoursByPriority() {
        let own = [server("mine1.example", 10, priority: 1), server("mine2.example", 10, priority: 2)]
        let plain = server("addon.example", 5)
        let ranked = server("ranked.example", 5, priority: 2)
        XCTAssertEqual(UsenetSettings.merged(addon: [plain, ranked], own: own).map(\.host),
                       ["addon.example", "mine1.example", "ranked.example", "mine2.example"])
        // One of yours the add-on sends too is used once, as the add-on's.
        let same = server("mine1.example", 3)
        XCTAssertEqual(UsenetSettings.merged(addon: [same], own: own).map(\.host), ["mine1.example", "mine2.example"])
    }

    func testAPriorityTravelsInTheServerURL() throws {
        let parsed = try XCTUnwrap(UsenetServerConfig(url: "nntps://u:p@news.example.com:563/8?priority=2"))
        XCTAssertEqual(parsed.priority, 2)
        XCTAssertEqual(parsed.maxConnections, 8)
        XCTAssertEqual(UsenetServerConfig(url: parsed.urlString), parsed)
        XCTAssertNil(UsenetServerConfig(url: "nntps://news.example.com/8")?.priority)
        XCTAssertEqual(UsenetServerConfig(url: "nntps://news.example.com/8?priority=9")?.priority, 5)

        let spec = UsenetStreamSpec(nzbURL: URL(string: "https://i.example/a.nzb?t=get&apikey=k")!, servers: [parsed])
        XCTAssertEqual(UsenetStreamSpec(url: spec.url)?.servers, [parsed])
    }
}
