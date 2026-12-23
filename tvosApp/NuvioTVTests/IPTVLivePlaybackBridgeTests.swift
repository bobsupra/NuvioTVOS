import XCTest
@testable import NuvioTV

/// Live TV failover, driven the way the player drives it: `LiveStreamFailoverPolicy`
/// decides which URLs to exclude, then the bridge is asked for the next stream. The
/// Retry button of the error screen runs that same request again.
@MainActor
final class IPTVLivePlaybackBridgeTests: XCTestCase {
    private var retriedURLs: Set<String> = []
    private var failedURLs: Set<String> = []

    override func tearDown() {
        IPTVLivePlaybackBridge.shared.clear()
        super.tearDown()
    }

    private func makeChannel(id: String, backupIDs: [String] = []) -> IPTVBaseChannel {
        IPTVBaseChannel(
            id: id,
            sourceID: UUID(),
            sourceName: "TestIPTV",
            rawChannelID: id,
            name: id,
            logoURL: nil,
            group: "News",
            category: "News",
            guideID: nil,
            brandColorIndex: 0,
            logoText: id.uppercased(),
            streamURL: URL(string: "https://example.test/live/\(id).m3u8"),
            backups: backupIDs.map {
                IPTVChannelBackup(
                    id: $0, sourceID: UUID(), sourceName: "BackupIPTV", rawChannelID: $0, name: $0,
                    streamURL: URL(string: "https://example.test/live/\($0).m3u8"), guideID: nil, logoURL: nil
                )
            }
        )
    }

    private func configureBridge(channels: [IPTVBaseChannel], newLinkPerRequest: Bool = false) {
        IPTVLivePlaybackBridge.shared.configure(
            channels: channels,
            favoriteChannelIDs: [],
            recentChannelIDs: [],
            currentChannelID: channels[0].id,
            guideProvider: { _ in [] },
            resolveStream: { channel, backupIndex, addonAttempt in
                let target = backupIndex == 0 ? channel.streamURL : channel.backups[backupIndex - 1].streamURL
                return IPTVResolvedLiveStream(
                    url: try XCTUnwrap(newLinkPerRequest ? target?.appending(path: UUID().uuidString) : target),
                    headers: [:],
                    channel: channel,
                    backupIndex: backupIndex,
                    addonAttempt: addonAttempt,
                    backupLabel: nil,
                    programmes: []
                )
            },
            onChannelTuned: { _ in }
        )
    }

    /// The stream at `url` failed: returns what the player loads next, nil for the error screen.
    private func failover(from url: URL, error: String? = nil) async -> URL? {
        let decision = LiveStreamFailoverPolicy.decide(
            isLive: true,
            currentURL: url.absoluteString,
            retriedURLs: retriedURLs,
            failedURLs: failedURLs,
            errorMessage: error
        )
        retriedURLs = decision.retriedURLs
        failedURLs = decision.failedURLs
        return await IPTVLivePlaybackBridge.shared.nextBackupStream(excluding: Set(decision.exclusions))?.url
    }

    func testSingleFeedChannelIsRetriedOnceBeforeTheErrorScreen() async throws {
        let channel = makeChannel(id: "solo")
        let feed = try XCTUnwrap(channel.streamURL)
        configureBridge(channels: [channel])

        let afterFirstFailure = await failover(from: feed)
        XCTAssertEqual(afterFirstFailure, feed, "The only feed must be asked for again after its first failure")

        let afterSecondFailure = await failover(from: feed)
        XCTAssertNil(afterSecondFailure, "A feed that keeps failing must end on the error screen")
    }

    func testRetryButtonReachesSingleFeedChannelAgain() async throws {
        let channel = makeChannel(id: "solo")
        let feed = try XCTUnwrap(channel.streamURL)
        configureBridge(channels: [channel])
        _ = await failover(from: feed)
        let exhausted = await failover(from: feed)
        XCTAssertNil(exhausted)

        let afterRetryPress = await failover(from: feed)
        XCTAssertEqual(afterRetryPress, feed, "Retry must ask for the only feed again")

        let afterThatFails = await failover(from: feed)
        XCTAssertNil(afterThatFails, "One press buys one attempt, not a loop")
    }

    func testUnsupportedFormatIsNotRetriedOnItsOwn() async throws {
        let first = makeChannel(id: "first")
        let second = makeChannel(id: "second")
        // As a Stalker portal does: a new link to the same stream cannot cure a format error.
        configureBridge(channels: [first, second], newLinkPerRequest: true)
        let unsupported = "Unsupported segment format"

        let afterFirstChannel = await failover(from: try XCTUnwrap(first.streamURL), error: unsupported)
        XCTAssertNil(afterFirstChannel)

        // Zapping starts a new failover history, in the player and in the bridge.
        let tuned = await IPTVLivePlaybackBridge.shared.tune(to: second)
        retriedURLs = []
        failedURLs = []
        let afterSecondChannel = await failover(from: try XCTUnwrap(tuned?.url), error: unsupported)
        XCTAssertNil(afterSecondChannel, "The error screen of the previous channel must not grant a retry here")
    }

    func testChannelWithBackupFailsOverInTheSameOrder() async throws {
        let channel = makeChannel(id: "primary", backupIDs: ["backup"])
        let primary = try XCTUnwrap(channel.streamURL)
        let backup = try XCTUnwrap(channel.backups[0].streamURL)
        configureBridge(channels: [channel])

        var current = primary
        var loaded: [URL?] = []
        for _ in 0..<4 {
            let next = await failover(from: current)
            loaded.append(next)
            current = next ?? current
        }
        XCTAssertEqual(loaded, [backup, primary, backup, nil])
    }
}
