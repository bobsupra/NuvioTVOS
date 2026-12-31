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

    private static let tenMinutes = NuvioMeta(id: "tt-mpv-length", name: "Film", type: "movie", runtime: "10 min")

    /// Plays `file` with mpv, for `title`, until `condition` holds. As an action, nothing is saved in the
    /// profile, and an expired link is not looked for. `afterAether`: AetherEngine gave the file up to mpv.
    private func play(_ file: Data, as title: NuvioMeta = tenMinutes, isLiveStream: Bool = false, isAction: Bool = false,
                      afterAether: Bool = false,
                      until condition: @MainActor (MPVPlayerViewController, PlayerViewModel) -> Bool) async throws -> Bool {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mpv-length-\(UUID().uuidString).mkv")
        try file.write(to: url)
        let coordinator = PlaybackSessionCoordinator(
            engineSettingProvider: { afterAether ? "AetherEngine" : "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        model.load(url: url, meta: title, subtitle: "", resumeFrom: nil, isActionPlaybackSession: isAction)
        if afterAether { coordinator.handoffToMPV(reason: "Test", resumeSeconds: 0) }
        let controller = coordinator.mpvController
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

    /// Just after a jump mpv still gives the old time. Read then, it made the app take the end for a false one
    /// and go back. That moment is short: read at once, ten times.
    func testAJumpToTheEndIsNotTakenBack() async throws {
        for attempt in 0..<10 {
            let length = attempt.isMultiple(of: 2) ? Length.none : .told(595)
            var jumped = false
            var saved: Int64?
            let ended = try await play(Self.film(length), isAction: true) { controller, _ in
                if jumped {
                    guard controller.isAtEndOfFile else { return false }
                    Self.leaveTheAppAndComeBack()
                    return true
                }
                guard controller.isPlayerPlaying, controller.hasCoherentTimeSample else { return false }
                controller.onPlaybackSuspended = { position, _ in saved = position }
                controller.seekToMs(594_000, exact: true)
                for _ in 0..<5 { controller.updateState() }
                jumped = true
                return false
            }
            guard ended else { return XCTFail("Taken back, \(length)") }
            XCTAssertGreaterThan(saved ?? 0, 590_000, "\(length)")
        }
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

    /// A film whose catalog entry has no runtime either, watched in a profile of its own.
    private func filmInItsOwnProfile() -> NuvioMeta {
        let profile = "mpv-length-\(UUID().uuidString)"
        let previous = (settings: ProfileSettings.activeProfileID,
                        isPrimary: ProfileSettings.isPrimaryProfileStore(ProfileSettings.current),
                        watched: WatchedStore.activeProfileId, progress: ContinueWatchingStore.activeProfileId)
        ProfileSettings.setActiveProfile(profile, isPrimary: false)
        WatchedStore.setActiveProfile(profile)
        ContinueWatchingStore.setActiveProfile(profile)
        addTeardownBlock { @MainActor in
            ContinueWatchingStore.eraseProfile(profile)
            WatchedStore.eraseProfile(profile)
            WatchedStore.setActiveProfile(previous.watched)
            ContinueWatchingStore.setActiveProfile(previous.progress)
            if let settings = previous.settings {
                ProfileSettings.setActiveProfile(settings, isPrimary: previous.isPrimary)
            } else {
                ProfileSettings.clearActiveProfile()
            }
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profile)")
        }
        return NuvioMeta(id: "tt9900187", name: "Film", type: "movie")
    }

    /// Goes to 1:40 in `film`, then does `leave` once, and plays on until `condition` holds.
    private func leave(_ film: NuvioMeta, afterAether: Bool = false,
                       by leave: @MainActor (PlayerViewModel) -> Void,
                       until condition: @MainActor () -> Bool = { true }) async throws -> Bool {
        var step = 0
        return try await play(Self.film(.none), as: film, afterAether: afterAether) { controller, model in
            switch step {
            case 0 where !controller.isPlayerLoading && controller.hasCoherentTimeSample: controller.seekToMs(100_000)
            case 1 where !controller.isPlayerLoading && model.clock.position > 99: leave(model)
            case 2: return condition()
            default: return false
            }
            step += 1
            return false
        }
    }

    func testAFilmWithoutALengthIsKeptWhereItWasLeft() async throws {
        for afterAether in [false, true] {
            let film = filmInItsOwnProfile()
            let left = try await leave(film, afterAether: afterAether) { $0.saveProgress(force: true) }
            XCTAssertTrue(left, "after AetherEngine: \(afterAether)")

            let kept = try XCTUnwrap(ContinueWatchingStore.item(for: film), "after AetherEngine: \(afterAether)")
            XCTAssertEqual(kept.position, 100, accuracy: 10)
            XCTAssertEqual(kept.duration, 0, "The length mpv has read is not the film's")
            XCTAssertEqual(ContentView.resumePosition(for: kept), kept.position)
            XCTAssertEqual(ContentView.resumePosition(for: film, episode: nil), kept.position)
            XCTAssertEqual(WatchProgressLedger.continueWatchingCandidates().map(\.contentId), [film.id])
        }
    }

    /// It starts over, as any watched movie whose progress has no length: no card may say that it resumes.
    func testAFilmAlreadyMarkedWatchedLeavesNoCard() async throws {
        let film = filmInItsOwnProfile()
        XCTAssertTrue(WatchedStore.markWatched(film))
        let left = try await leave(film) { $0.saveProgress(force: true) }
        XCTAssertTrue(left)
        XCTAssertNil(ContinueWatchingStore.item(for: film))
        XCTAssertEqual(WatchProgressLedger.continueWatchingCandidates(), [])
        XCTAssertNil(ContentView.resumePosition(for: film, episode: nil))
    }

    func testLeavingTheAppKeepsTheFilmWhereItWasLeft() async throws {
        let film = filmInItsOwnProfile()
        let kept = try await leave(film, by: { _ in Self.leaveTheAppAndComeBack() }) {
            ContinueWatchingStore.item(for: film).map { $0.position > 90 } ?? false
        }
        XCTAssertTrue(kept)
    }

    /// Trakt takes a percentage only, which cannot be told: the app keeps the position itself, for an hour.
    func testTheFilmIsKeptWhenTraktHoldsTheProgress() async throws {
        let film = filmInItsOwnProfile()
        let store = ProfileSettings.current
        let profile = ContinueWatchingStore.activeProfileId
        let keychain = TraktKeychainStorage.shared
        TraktKeychainStorage.shared = TraktKeychainStorage(keychain: InMemoryProviderCredentialKeychain())
        addTeardownBlock { @MainActor in
            TraktProgressService.forgetLocalPlaybackForCompletion(meta: film, profileId: profile, notify: false)
            // The app keeps what it read in memory, whatever the Keychain.
            TraktKeychainStorage.shared.removeSession(for: profile ?? "")
            TraktKeychainStorage.shared.setClientID(nil, for: profile ?? "")
            TraktKeychainStorage.shared = keychain
        }
        TraktConfig.setClientID("client-id", in: store)
        TraktAuthStore.saveToken(
            TraktTokenResponse(accessToken: "token", tokenType: "Bearer", expiresIn: 7_776_000, refreshToken: "refresh",
                               createdAt: Int(Date().timeIntervalSince1970)),
            clientID: "client-id", store: store
        )
        store.set(TraktWatchProgressSource.trakt.rawValue, forKey: SettingsKey.traktWatchProgressSource)

        let left = try await leave(film) { $0.saveProgress(force: true, eventAction: .pause) }
        XCTAssertTrue(left)
        XCTAssertEqual(TraktProgressService.currentContinueWatchingItem(for: film)?.position ?? 0, 100, accuracy: 10)
    }

    func testAWatchPartyCanStartOnTheFilm() async throws {
        let film = filmInItsOwnProfile()
        var room: Result<WatchPartyRoomCreationSnapshot, Error>?
        var sample: WatchPartyPlayerSample?
        _ = try await play(Self.film(.none), as: film) { controller, model in
            guard !controller.isPlayerLoading, model.clock.position > 1 else { return false }
            if room == nil {
                room = Result { try model.watchPartyRoomCreationSnapshot() }
                _ = try? model.attachWatchPartyPlayerBridge(isCurrent: { true }).onSample = { sample = $0 }
            }
            return sample?.coherent == true
        }
        XCTAssertNoThrow(try XCTUnwrap(room).get())
        XCTAssertEqual(sample?.coherent, true)
        XCTAssertGreaterThan(sample?.durationMs ?? 0, 0)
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
