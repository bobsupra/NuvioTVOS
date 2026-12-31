import UIKit
import XCTest
@testable import NuvioTV

/// Some files do not tell their length (a film written to a pipe). mpv then gives how far it has read.
@MainActor
final class MPVUnknownLengthTests: XCTestCase {
    private enum Length { case told(Double), none }

    /// The film below, cut after `end` bytes. Its header tells a length, or has a blank of the same size.
    private static func film(_ length: Length, end: Int? = nil) throws -> Data {
        let deflated = try XCTUnwrap(Data(base64Encoded: fixture, options: .ignoreUnknownCharacters))
        var file = try (deflated as NSData).decompressed(using: .zlib) as Data
        let element = try XCTUnwrap(file.range(of: Data([0x44, 0x89, 0x88])))
        let value = element.upperBound..<element.upperBound + 8
        switch length {
        case .told(let seconds): file.replaceSubrange(value, with: withUnsafeBytes(of: (seconds * 1000).bitPattern.bigEndian) { Data($0) })
        case .none: file.replaceSubrange(element.lowerBound..<value.upperBound, with: Data([0xEC, 0x89]) + Data(count: 9))
        }
        return file.prefix(end ?? file.count)
    }

    /// Plays `file` with mpv, for a title of ten minutes, until `condition` holds. As an action, nothing is
    /// saved in the profile, and an expired link is not looked for.
    private func play(_ file: Data, isLiveStream: Bool = false, isAction: Bool = false,
                      until condition: @MainActor (MPVPlayerViewController, PlayerViewModel) -> Bool) async throws -> Bool {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mpv-length-\(UUID().uuidString).mkv")
        try file.write(to: url)
        let model = PlayerViewModel(sessionCoordinator: PlaybackSessionCoordinator(
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        ))
        model.load(url: url, meta: NuvioMeta(id: "tt-mpv-length-\(UUID().uuidString)", name: "Film", type: "movie", runtime: "10 min"),
                   subtitle: "", resumeFrom: nil, isActionPlaybackSession: isAction)
        let controller = MPVPlayerViewController()
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            model.shutdown()
            controller.destroyPlayer()
            window.isHidden = true
            window.rootViewController = nil
            try? FileManager.default.removeItem(at: url)
        }
        controller.load(PlaybackLoadRequest(videoURL: url, isLiveStream: isLiveStream, autoplay: true))
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            controller.updateState()
            model.pollForTesting(using: controller)
            if condition(controller, model) { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }

    func testAFilmWithoutALengthIsNotAnExpiredLink() async throws {
        var lengths = Set<Int64>()
        let played = try await play(Self.film(.none)) { controller, model in
            lengths.insert(controller.durationMs)
            return model.didDetectReplacementStream || model.clock.position > 1
        }
        XCTAssertTrue(played)
        XCTAssertEqual(lengths, [0])
    }

    func testAnExpiredLinkClipIsStillFound() async throws {
        for length in [Length.told(25), .none] {
            let found = try await play(Self.film(length, end: 700)) { $1.didDetectReplacementStream }
            XCTAssertTrue(found, "\(length)")
        }
    }

    func testTheLengthIsKnownOnceTheFileIsReadToItsEnd() async throws {
        var step = 0
        let played = try await play(Self.film(.none), isAction: true) { controller, _ in
            guard !controller.isPlayerLoading, controller.hasCoherentTimeSample else { return false }
            switch step {
            case 0: controller.seekToMs(580_000)
            case 1 where controller.durationMs > 0: controller.seekToMs(100_000)
            case 2 where controller.positionMs < 200_000: return controller.durationMs > 590_000
            default: return false
            }
            step += 1
            return false
        }
        XCTAssertTrue(played, "Step \(step)")
    }

    /// mpv stops on the last picture there. Going back from it opens the file again.
    func testTheLengthIsKeptWhenTheFileIsOpenedAgain() async throws {
        var step = 0
        var length: Int64?
        _ = try await play(Self.film(.none), isAction: true) { controller, _ in
            guard !controller.isPlayerLoading, controller.hasCoherentTimeSample else { return false }
            switch step {
            case 0: controller.seekToMs(594_000, exact: true)
            case 1 where controller.isAtEndOfFile && controller.durationMs > 0: controller.seekToMs(100_000)
            case 2 where controller.positionMs < 200_000: length = controller.durationMs
            default: return false
            }
            step += 1
            return length != nil
        }
        XCTAssertEqual(length, 595_000, "Step \(step)")
    }

    func testGoingToTheBackgroundGivesNoLengthToSave() async throws {
        var saved: Int64?
        let played = try await play(Self.film(.none), isAction: true) { controller, _ in
            guard controller.positionMs > 0 else { return false }
            controller.onPlaybackSuspended = { saved = $1 }
            Self.leaveTheAppAndComeBack()
            controller.updateState()
            return true
        }
        XCTAssertTrue(played)
        XCTAssertEqual(saved, 0)
    }

    private static func leaveTheAppAndComeBack() {
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                     UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.post(name: name, object: nil)
        }
    }

    func testAFilmWithALengthAndALiveStreamAreUnchanged() async throws {
        for (length, isLiveStream) in [(Length.told(600), false), (.none, true)] {
            var first: Int64?
            _ = try await play(Self.film(length), isLiveStream: isLiveStream, isAction: true) { controller, _ in
                if controller.hasCoherentTimeSample { first = controller.durationMs }
                return first != nil
            }
            XCTAssertGreaterThan(first ?? 0, 0, "\(length)")
        }
    }

    // Ten minutes of 64x36 H.264, a picture every 5 seconds: much more than mpv reads ahead. Deflated.
    private static let fixture = """
rZh/TBNnGMfvSoECKkVDO51arHPzx5TqyObYTFqg2bpQQSq6RY0wUERBYcCGDqX3A6iCKdrFYYUINKtTEdH6u86rc0bGyNZNJnEbynTz1EysEq3ZFPZc
e+f+sZnc0aQ099x7H973k6ffe6/jtFdttoRKDE3wwvs+Jk7oxyQJuCk/s/ijdUVrMhOqoFSBiV4wGHNQhHmNiYjS7yp2UeRU0cM7eme1YT8Zrdu70tCC
NfmPZAtb18BRp95ZA0ejF57LMbTgaLH/cLzBCSfx0RP/8tMQAzL8L2Y+doqcGS/aPb37EBGZoNYbyeTMj1cu1vg+kjabNMoUIzOUmay6mSKX7Youa2Wn
ZOnG0KLzJhaG1mOI8mg9UbI224QhleZFy/Wp2nfiYnWGlFjNokQCQydfJyrQ6cH3kd66Nkx9CnvJionS22rST2Jo+nF4n4DDPgzhVixCkKzmg2g2Ej74
OzIuBz5bkpWTHz+SwISCRMwfNHTzGIkLRUJW3UyMfLX6yaNHCKOxmyLFVU31RUXfZ7mqs/6bYE77Tq2tSjs/MSVJm5ZUVQNLzIrJy/2wdM7rcTntTVqb
KSk9TbNQlzI/qcqiUsXPVsWrVLNU3AtRJB4rOU+Rq3v3KGgMsdkxBGHcTFxhwkWDA96u452H+0KVxyK+9DbX12B9I8YuaC7D19u2Y2N8UwjXWCeYYgcH
ftknY0hOivymYVYZjb8ite3A/FMcpbHO8Ggs00g5M0xu+5y9NFJjffNt6fo5ddLlT6//iiLvXp80l8bnx8A4//UwTlcm3ZRsR4P9gDoWINVYPzgtLbdM
M/oJcoZAgae1R/tovEQFA/0EGJj7WFr+R0cGh9jJIqI01lKzWDGQbEfE8qeMsxRZ0V94lsbr1TDSz4CRpt1ixSD8N0RTzszXZmUhozXWuoNwCvgsxbeW
CxQpL3DYafxcqm0Pq1WxAtqI4uX1WuuNfBq/nRHAqyyQV9+KzlCk97PMaJpAowp4ioUv/b7Yy2mAmGsMaFYW2KxvHV9TZGXUtm6ALK8NrFb+HGr3Z7ce
Akxl43O2bOkz1PrWdZoik2boFMA60MbXbWVHcTkAulxDdytj3d7rXLIfEP+4+XQt57Zx08hGmhApe/m59S2nnSLfv1LSDBid53n7tjRQ34Jcl+PEeoAV
IrwCAeROXfrGBgDUSfnLfe1hfjggqBjekQByzx0ttgPkhkqAXGjcwuzoBpoIGqkW0Lic23TRhApgxaXyddtl+ZMAwJKMQG5l/xsK7jMLLgICLxDiNuPO
j08AstcoIG+hcR0/3SoEjLtWcOCC3NbgHRKAeRv5pkJuww9naEI8sY2/3Cl7zBGA0LqEpELRbzHMPPLcwhL3k+SZXsBYegVsErjEVYQd+A5YpzxDdcs1
7t0LYVcBcA3hHwpXlPqxNBEcJhXitoGe9BAgqhhhidtlfqsHMItVQhqXk2vfmDseYJvUfOVutd/cDoAvUvnLdeQXrwNEZwafrQKXCu91jNwHkP4CYYn7
QP/rpzQRMs44DImbnHmFApamlm/inrxl2AiAVY38Q2Hxu39nAcLcJsRtUJayHyDHXAJCARrXqKuGO2tIj3s4EvcBOWUVTYSKe4cql0tcSbk9BwAzPEOX
yzVu+ZFYOSAMiJBUuBjXAVuW0A1SYYl7aV4+3N5Dm2KGIXHTlOTPwGpX8XXb2pQnBsBdNX+3itnG3TQhkaUKcZu3y2MDyLwMflsFLnFXV9u/BUx2wXAk
7tYnZth3SKqNfBO3bLXZCoDDtfwT17Is5AggLjcKSYW1t2/G00QY0vZsuesGLu0d9Wy50YNwLpL5hUdNU+TSey8ecZodGHJ8ixdD7+Go24OFOWsd8CzM
VoJe9mDhzm0O5hGOLYkxDxbBlODJgy0F97Al2C+zpdB4ruSuZUuSHWwJNidsKayfLcE9lS1FpLAluBOwpREtXKnHzZZGSdgSfO3YUuQKtgTdwpakZ6H0
Lw==
"""
}
