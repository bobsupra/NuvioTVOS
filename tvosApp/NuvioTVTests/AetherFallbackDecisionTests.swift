@testable import AetherEngine
import XCTest
@testable import NuvioTV

/// A failure AetherEngine publishes, followed to the engine that gets the source next.
@MainActor
final class AetherFallbackDecisionTests: XCTestCase {
    private func backends(after error: PlaybackErrorInfo, engineSetting: String = "Auto",
                          file: StaticString = #filePath, line: UInt = #line) throws -> [PlayerBackendKind] {
        let aether = try XCTUnwrap(AetherPlaybackController(), file: file, line: line)
        var loaded: [PlayerBackendKind] = []
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            aetherControllerFactory: { aether },
            engineSettingProvider: { engineSetting },
            loadDispatcher: { _, backend, _ in loaded.append(backend) }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer { model.shutdown() }
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/film.mkv")!))

        aether.engine.publishError(error)
        let deadline = Date().addingTimeInterval(5)
        while loaded.count < 2, coordinator.lastLoadError == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }

        if loaded == [.aether] {
            XCTAssertEqual(coordinator.lastLoadError, error.message, file: file, line: line)
            XCTAssertEqual(model.status, .error(error.message), file: file, line: line)
        }
        return loaded
    }

    private func networkError(_ kind: PlaybackErrorKind, _ code: URLError.Code) -> PlaybackErrorInfo {
        PlaybackErrorInfo(kind: kind, message: "network", underlyingDomain: NSURLErrorDomain, underlyingCode: code.rawValue)
    }

    func testRefusedLinkIsNotOpenedAgainOnMPV() throws {
        for status in [401, 403, 404, 410, 500] {
            let error = PlaybackErrorInfo(kind: .sourceRefused, message: "HTTP \(status)", underlyingCode: status)
            XCTAssertEqual(try backends(after: error), [.aether], "HTTP \(status)")
        }
    }

    func testRateLimitAndFullStorageDoNotStartMPV() throws {
        for kind in [PlaybackErrorKind.sourceRateLimited, .storageExhausted] {
            XCTAssertEqual(try backends(after: PlaybackErrorInfo(kind: kind, message: "failed")), [.aether], kind.rawValue)
        }
    }

    func testUnreachableSourceDoesNotStartMPV() throws {
        for code in [URLError.Code.notConnectedToInternet, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed] {
            XCTAssertEqual(try backends(after: networkError(.sourceOpenFailed, code)), [.aether], "\(code)")
            XCTAssertEqual(try backends(after: networkError(.liveSourceUnavailable, code)), [.aether], "\(code)")
        }
    }

    func testFormatAndDecodingFailuresStillStartMPV() throws {
        for kind in [PlaybackErrorKind.sourceOpenFailed, .softwarePipelineFailed, .nativeItemFailed,
                     .audioBridgeProducedNoOutput, .dolbyVisionRequiresHardware] {
            XCTAssertEqual(try backends(after: PlaybackErrorInfo(kind: kind, message: "failed")), [.aether, .mpv], kind.rawValue)
        }
    }

    func testUnknownFailuresStillStartMPV() throws {
        let addedLater = PlaybackErrorInfo(kind: PlaybackErrorKind(rawValue: "addedLater"), message: "failed")
        XCTAssertEqual(try backends(after: addedLater), [.aether, .mpv])
        XCTAssertEqual(try backends(after: networkError(.liveSourceUnavailable, .cannotParseResponse)), [.aether, .mpv])
    }

    /// mpv accepts certificates the system refuses.
    func testRefusedCertificateStillStartsMPV() throws {
        XCTAssertEqual(try backends(after: networkError(.sourceCertificateRejected, .serverCertificateUntrusted)), [.aether, .mpv])
    }

    func testForcedAetherNeverStartsMPV() throws {
        for kind in [PlaybackErrorKind.sourceRefused, .softwarePipelineFailed] {
            let error = PlaybackErrorInfo(kind: kind, message: "failed")
            XCTAssertEqual(try backends(after: error, engineSetting: "AetherEngine"), [.aether], kind.rawValue)
        }
    }
}
