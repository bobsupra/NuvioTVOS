//
//  PluginAIOQueueTests.swift
//  NuvioTVTests
//
//  Plugin searches for the AIOStreams running in Nuvio: a search nobody waits
//  for any more (AIOStreams gave up on the add-on) leaves the plugin queue and
//  stops, the same search asked twice runs once, and Nuvio waits for the
//  built-in AIOStreams longer than AIOStreams waits for its add-ons.
//

import Network
import XCTest
@testable import NuvioTV

final class PluginAIOQueueTests: XCTestCase {
    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("condition not met in time")
    }

    func testCancelledCallerLeavesThePluginQueueWithoutASlot() async throws {
        let limiter = PluginConcurrency(limit: 1)
        let first = await limiter.acquire()
        XCTAssertTrue(first)

        let waiter = Task { await limiter.acquire() }
        try await waitUntil { await limiter.queued == 1 }
        waiter.cancel()
        let waited = await waiter.value
        XCTAssertFalse(waited, "a cancelled caller gets no slot")
        let queuedAfterCancel = await limiter.queued
        XCTAssertEqual(queuedAfterCancel, 0)

        // The slot still passes to the next one in line.
        let next = Task { await limiter.acquire() }
        try await waitUntil { await limiter.queued == 1 }
        await limiter.release()
        let nextGot = await next.value
        XCTAssertTrue(nextGot)
        await limiter.release()
        let again = await limiter.acquire()
        XCTAssertTrue(again, "the slot is free again")

        // Already cancelled: no slot, no waiting.
        let late = Task { () -> Bool in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            return await limiter.acquire()
        }
        late.cancel()
        let lateGot = await late.value
        XCTAssertFalse(lateGot)
    }

    func testTheSameSearchRunsOnceAndStopsWhenNobodyWaits() async throws {
        let searches = PluginAIOBridge.RunningSearches()
        let (task, joinedFirst) = await searches.join("czechshare\nseries\ntt1:1:2") {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            return PluginAIOBridge.StreamList(objects: [])
        }
        let (same, joinedSecond) = await searches.join("czechshare\nseries\ntt1:1:2") {
            XCTFail("a second search must not start")
            return PluginAIOBridge.StreamList(objects: [])
        }
        XCTAssertFalse(joinedFirst)
        XCTAssertTrue(joinedSecond)
        XCTAssertEqual(task, same)

        await searches.leave("czechshare\nseries\ntt1:1:2", task: task, cancelled: true)
        XCTAssertFalse(task.isCancelled, "one request still waits")
        await searches.leave("czechshare\nseries\ntt1:1:2", task: task, cancelled: true)
        XCTAssertTrue(task.isCancelled, "nobody waits any more")
        let left = await searches.count
        XCTAssertEqual(left, 0)
    }

    func testAFinishedSearchIsNotKept() async throws {
        let searches = PluginAIOBridge.RunningSearches()
        let (task, _) = await searches.join("usenet\nmovie\ntt2") {
            PluginAIOBridge.StreamList(objects: [["nzbUrl": "https://example.invalid/a.nzb"]])
        }
        let list = await task.value
        XCTAssertEqual(list.objects.count, 1)
        await searches.leave("usenet\nmovie\ntt2", task: task, cancelled: false)
        XCTAssertFalse(task.isCancelled)
        let left = await searches.count
        XCTAssertEqual(left, 0)
    }

    func testServerCancelsTheWorkOfAClientThatHangsUp() async throws {
        final class Box: @unchecked Sendable { var url: URL? }
        let box = Box()
        let ready = expectation(description: "server ready")
        let cancelled = expectation(description: "request work cancelled")
        let core = PluginHTTPServerCore(token: "hangup", idleTimeout: nil) { _ in
            do {
                try await Task.sleep(nanoseconds: 30_000_000_000)
            } catch {
                cancelled.fulfill()
            }
            return .json([:])
        }
        core.start(preferredPort: nil, host: "127.0.0.1", onState: { state in
            if case .ready(let url) = state {
                box.url = url
                ready.fulfill()
            }
        }, onActivity: {})
        await fulfillment(of: [ready], timeout: 5)
        defer { core.stop() }
        let port = try XCTUnwrap(box.url?.port.flatMap { NWEndpoint.Port(rawValue: UInt16($0)) })

        let client = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        client.start(queue: .global())
        let request = "GET /hangup/stremio/slow HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        client.send(content: Data(request.utf8), completion: .contentProcessed { _ in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { client.cancel() }
        })
        await fulfillment(of: [cancelled], timeout: 5)
    }

    /// The server kept answering only its first 32 connections (a `newConnectionLimit`
    /// counts them all, not those open at once), then AIOStreams' plugin requests and
    /// `plugins.json` waited without an answer until Nuvio restarted.
    func testServerKeepsAnsweringAfterManyConnections() async throws {
        final class Box: @unchecked Sendable { var url: URL? }
        let box = Box()
        let ready = expectation(description: "server ready")
        let core = PluginHTTPServerCore(token: "many", idleTimeout: nil) { _ in .json(["ok": true]) }
        core.start(preferredPort: nil, host: "127.0.0.1", onState: { state in
            if case .ready(let url) = state {
                box.url = url
                ready.fulfill()
            }
        }, onActivity: {})
        await fulfillment(of: [ready], timeout: 5)
        defer { core.stop() }
        let base = try XCTUnwrap(box.url)

        let session = URLSession(configuration: .ephemeral)
        let connections = PluginHTTPServerCore.maxOpenConnections * 3
        for index in 0..<connections {
            var request = URLRequest(url: base.appendingPathComponent("stremio/health"))
            request.timeoutInterval = 3
            // A new connection each time, as AIOStreams opens them (`agent: false`).
            request.setValue("close", forHTTPHeaderField: "Connection")
            let (_, response) = try await session.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "request \(index + 1) of \(connections)")
        }
    }

    func testNuvioWaitsLongerForTheBuiltInAIOStreams() {
        let aio = URL(string: "http://127.0.0.1:\(AIOStreamsHost.aioPort)/stremio/u/p/stream/series/tt1:1:1.json")!
        let other = URL(string: "https://torrentio.strem.fun/stream/series/tt1:1:1.json")!
        XCTAssertEqual(StreamsRepository.requestTimeout(forStreamURL: aio), StreamsRepository.builtInAIORequestTimeout)
        XCTAssertEqual(StreamsRepository.requestTimeout(forStreamURL: other), StreamsRepository.streamRequestTimeout)
        XCTAssertGreaterThan(StreamsRepository.builtInAIORequestTimeout, 20, "more than the 20 s AIOStreams gives its Nuvio plugins")
    }

    func testNuvioWaitsLongerForAHostedAIOStreams() {
        let user = "2c1f0a2e-1f7e-4b0e-9d5e-1a2b3c4d5e6f"
        let hosted = URL(string: "https://aio.example.com/stremio/\(user)/eyJpdiI6InEifQ/stream/movie/tt1375666.json")!
        let underPath = URL(string: "https://example.com/aio/stremio/\(user)/eyJpdiI6InEifQ/stream/series/tt1:1:1.json")!
        let lookalike = URL(string: "https://example.com/stremio/stream/movie/tt1375666.json")!
        XCTAssertEqual(StreamsRepository.requestTimeout(forStreamURL: hosted), StreamsRepository.hostedAIORequestTimeout)
        XCTAssertEqual(StreamsRepository.requestTimeout(forStreamURL: underPath), StreamsRepository.hostedAIORequestTimeout)
        XCTAssertEqual(StreamsRepository.requestTimeout(forStreamURL: lookalike), StreamsRepository.streamRequestTimeout)
        XCTAssertGreaterThan(StreamsRepository.hostedAIORequestTimeout, StreamsRepository.streamRequestTimeout)
    }
}
