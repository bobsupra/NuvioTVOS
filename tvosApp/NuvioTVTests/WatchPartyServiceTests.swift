import XCTest
import Combine
import SwiftUI
@testable import NuvioTV

@MainActor
final class WatchPartyServiceTests: XCTestCase {
    private func environment() -> WatchPartyEnvironment {
        WatchPartyEnvironment(configuration: ServerConfiguration(backendURL: "https://party.example.test", publishableKey: "public",
                                                                  capabilities: ServerCapabilities(), discoveryURL: nil),
                              userID: "user", profileID: "profile", identity: WatchPartyIdentity(deviceID: "stable-device", displayName: "Viewer"))
    }

    private func service(_ remote: Remote, channel: Channel? = nil,
                         sleep: @escaping WatchPartySession.Sleep = { _ in try await Task.sleep(nanoseconds: 3_600_000_000_000) },
                         environment: @escaping WatchPartyService.EnvironmentProvider) -> WatchPartyService {
        let channel = channel ?? Channel()
        return WatchPartyService(environment: environment, makeRemote: { _, _, _ in remote }, makeSession: { remote, env, context, validator in
            WatchPartySession(remote: remote, context: context, deviceID: env.identity.deviceID,
                              isCurrent: validator, makeChannel: { channel },
                              connectionTasksEnabled: false,
                              sleep: sleep)
        })
    }

    func testAvatarCatalogChangesDoNotInvalidateRoomIdentity() {
        let configuration = ServerConfiguration(backendURL: "https://party.example.test", publishableKey: "public",
                                                 capabilities: ServerCapabilities(), discoveryURL: nil)
        let left = WatchPartyEnvironment(configuration: configuration, userID: "user", profileID: "profile",
                                         identity: WatchPartyIdentity(deviceID: "device", displayName: "Viewer"))
        let right = WatchPartyEnvironment(configuration: configuration, userID: "user", profileID: "profile",
                                          identity: WatchPartyIdentity(deviceID: "device", displayName: "Viewer",
                                                                       avatarURL: "https://party.example.test/avatar.png",
                                                                       avatarColor: "#123456"))
        XCTAssertEqual(left, right)
    }

    func testCreateChecksAvailabilityAndOwnsAcceptedMembership() async throws {
        let env = environment(), remote = Remote()
        let service = service(remote, environment: { env })
        defer { service.invalidateContext() }
        try await service.create(media: remote.media)
        XCTAssertEqual(Array(remote.calls.prefix(2)), ["enabled", "create"])
        XCTAssertEqual(remote.identities.first?.deviceID, "stable-device")
        XCTAssertEqual(service.session?.connection, .ready)
        XCTAssertFalse(service.busy)
        do { try await service.create(media: remote.media); XCTFail("Expected existing membership guard") }
        catch { XCTAssertEqual(error as? WatchPartyServiceError, .alreadyInRoom) }
        XCTAssertEqual(remote.calls.filter { $0 == "create" }.count, 1)
    }

    func testCreateWithCustomAvatarURLPassesThroughToRemote() async throws {
        let customURL = "https://images.example.com/custom-avatar.jpg"
        let base = environment()
        let env = WatchPartyEnvironment(
            configuration: base.configuration,
            userID: base.userID,
            profileID: base.profileID,
            identity: WatchPartyIdentity(deviceID: "stable-device", displayName: "Viewer", avatarURL: customURL, avatarColor: "#AABBCC")
        )
        let remote = Remote()
        let service = service(remote, environment: { env })
        defer { service.invalidateContext() }
        try await service.create(media: remote.media)
        XCTAssertEqual(remote.identities.first?.avatarURL, customURL)
        XCTAssertEqual(remote.identities.first?.avatarColor, "#AABBCC")
    }

    func testRealtimeFailureKeepsMembershipWithoutRepeatingCreate() async throws {
        let env = environment(), remote = Remote(), channel = Channel()
        channel.openFails = true
        let service = service(remote, channel: channel, environment: { env })
        defer { service.invalidateContext() }
        try await service.create(media: remote.media)
        XCTAssertEqual(service.session?.party?.id, "room")
        XCTAssertEqual(service.session?.connection, .recovering)
        XCTAssertFalse(service.membershipOutcomeUncertain)
        XCTAssertEqual(remote.calls.filter { $0 == "create" }.count, 1)
    }

    func testAmbiguousCreateIsNotRepeatedWithoutExplicitAcknowledgement() async throws {
        let env = environment(), remote = Remote()
        remote.createError = WatchPartyAPIError.transport
        let service = service(remote, environment: { env })
        defer { service.invalidateContext() }
        do { try await service.create(media: remote.media); XCTFail("Expected transport error") }
        catch { XCTAssertEqual(error as? WatchPartyAPIError, .transport) }
        XCTAssertTrue(service.membershipOutcomeUncertain)
        do { try await service.create(media: remote.media); XCTFail("Expected uncertain-outcome guard") }
        catch { XCTAssertEqual(error as? WatchPartyServiceError, .membershipOutcomeUncertain) }
        XCTAssertEqual(remote.calls.filter { $0 == "create" }.count, 1)
        service.acknowledgeUncertainMembershipOutcome()
        remote.createError = nil
        try await service.create(media: remote.media)
        XCTAssertEqual(remote.calls.filter { $0 == "create" }.count, 2)
    }

    func testContextInvalidationRejectsLateCreateEvenWhenIdentityReturnsToSameValue() async {
        let env = environment(), remote = Remote()
        let service = service(remote, environment: { env })
        remote.onCreate = { service.invalidateContext() }
        defer { remote.onCreate = nil; service.invalidateContext() }
        do { try await service.create(media: remote.media); XCTFail("Expected obsolete operation") }
        catch { XCTAssertEqual(error as? WatchPartyAPIError, .staleContext) }
        XCTAssertNil(service.session)
        XCTAssertFalse(service.busy)
        XCTAssertFalse(service.membershipOutcomeUncertain)
    }

    func testDisabledBackendDoesNotAttemptMembershipMutation() async {
        let env = environment(), remote = Remote()
        remote.isEnabled = false
        let service = service(remote, environment: { env })
        do { try await service.create(media: remote.media); XCTFail("Expected disabled backend") }
        catch { XCTAssertEqual(error as? WatchPartyServiceError, .unavailable) }
        XCTAssertEqual(remote.calls, ["enabled"])
        XCTAssertEqual(service.available, false)
        XCTAssertFalse(service.membershipOutcomeUncertain)
    }

    func testBusinessRejectionDoesNotBecomeAmbiguousNetworkOutcome() async {
        let env = environment(), remote = Remote()
        remote.createResult = WatchPartySnapshot(error: "party_full")
        let service = service(remote, environment: { env })
        do { try await service.create(media: remote.media); XCTFail("Expected room-full rejection") }
        catch { XCTAssertEqual(error as? WatchPartyServiceError, .rejected(.full)) }
        XCTAssertEqual(service.failure, .full)
        XCTAssertFalse(service.membershipOutcomeUncertain)
    }

    func testBusyOperationRejectsConcurrentEntry() async throws {
        let env = environment(), remote = Remote()
        let service = service(remote, environment: { env })
        defer { remote.onCreate = nil; service.invalidateContext() }
        remote.onCreate = {
            do { try await service.join(code: "ABC234"); XCTFail("Expected busy guard") }
            catch { XCTAssertEqual(error as? WatchPartyServiceError, .busy) }
        }
        try await service.create(media: remote.media)
        XCTAssertFalse(remote.calls.contains("join"))
        XCTAssertFalse(service.busy)
    }

    func testJoinNormalizesCodeAndPreviewPreservesExistingSession() async throws {
        let env = environment(), remote = Remote()
        let service = service(remote, environment: { env })
        defer { service.invalidateContext() }
        try await service.join(code: "abc-234")
        XCTAssertEqual(remote.joinedCode, "ABC234")
        let current = service.session
        _ = try await service.preview(code: "ABC234")
        XCTAssertTrue(service.session === current)
        XCTAssertEqual(service.session?.connection, .ready)
    }

    func testHostOnlyMutationAppliesSnapshotAfterControlBroadcastInvalidatesChannel() async throws {
        let env = environment(), remote = Remote(), channel = Channel()
        let service = service(remote, channel: channel, environment: { env })
        defer { remote.onSetHostOnly = nil; service.invalidateContext() }
        try await service.create(media: remote.media)
        let before = remote.snapshot
        remote.hostOnlyResult = WatchPartySnapshot(
            party: WatchPartyInfo(id: "room", code: "ABC234", hostMemberID: "me", hostOnly: true, media: remote.media),
            members: before.members,
            memberID: "me"
        )
        remote.onSetHostOnly = {
            channel.receive?(.message(name: "control", payload: Data()))
        }

        try await service.setHostOnly(enabled: false)

        XCTAssertEqual(remote.hostOnlyEnabled, false)
        XCTAssertTrue(service.session?.party?.hostOnly == true)
        XCTAssertEqual(service.session?.connection, .recovering)
        XCTAssertFalse(service.busy)
    }

    func testNewerRecoverySnapshotWinsOverLateHostOnlyResponse() async throws {
        let env = environment(), remote = Remote(), channel = Channel()
        let service = service(remote, channel: channel, sleep: { _ in }, environment: { env })
        defer { remote.onSetHostOnly = nil; service.invalidateContext() }
        try await service.create(media: remote.media)
        remote.hostOnlyResult = WatchPartySnapshot(
            party: WatchPartyInfo(id: "room", code: "ABC234", hostMemberID: "me", hostOnly: true, media: remote.media),
            members: remote.snapshot.members,
            memberID: "me"
        )
        remote.onSetHostOnly = {
            channel.receive?(.message(name: "control", payload: Data()))
            for _ in 0..<100 where service.session?.connection != .ready { await Task.yield() }
        }

        try await service.setHostOnly(enabled: true)

        XCTAssertEqual(service.session?.connection, .ready)
        XCTAssertFalse(service.session?.party?.hostOnly ?? true)
        XCTAssertFalse(service.busy)
    }

    func testChangedProfileStopsOldRoomBeforeStartingAnotherRequest() async throws {
        var env: WatchPartyEnvironment? = environment()
        let remote = Remote(), channel = Channel()
        let service = service(remote, channel: channel, environment: { env })
        defer { service.invalidateContext() }
        try await service.create(media: remote.media)
        let old = service.session
        let previous = try XCTUnwrap(env)
        env = WatchPartyEnvironment(configuration: previous.configuration, userID: previous.userID, profileID: "other",
                                    identity: previous.identity)
        _ = try await service.checkAvailability()
        XCTAssertNil(service.session)
        XCTAssertEqual(old?.connection, .stopped)
        XCTAssertFalse(channel.isConnected)
    }

    func testCallerCancellationAfterAcceptancePreservesKnownMembership() async throws {
        let env = environment(), remote = Remote(), channel = Channel()
        let service = service(remote, channel: channel, environment: { env })
        defer { channel.onOpen = nil; service.invalidateContext() }
        var operation: Task<Void, Error>?
        channel.onOpen = { operation?.cancel() }
        let task = Task { try await service.create(media: remote.media) }
        operation = task
        do { try await task.value; XCTFail("Expected caller cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(service.session?.party?.id, "room")
        XCTAssertEqual(service.session?.connection, .ready)
        XCTAssertFalse(service.membershipOutcomeUncertain)
        XCTAssertFalse(service.busy)
        XCTAssertEqual(remote.calls.filter { $0 == "create" }.count, 1)
        operation = nil
    }

    func testResumeAfterRemovalRequiresExplicitNewJoin() async throws {
        let env = environment(), remote = Remote(), channel = Channel()
        let service = service(remote, channel: channel, environment: { env })
        defer { service.invalidateContext() }
        try await service.create(media: remote.media)
        channel.receive?(.message(name: "member_left", payload: Data(#"{"member_id":"me","reason":"removed"}"#.utf8)))
        do { try await service.resume(); XCTFail("Expected explicit new-join requirement") }
        catch { XCTAssertEqual(error as? WatchPartyServiceError, .newJoinRequired) }
        XCTAssertEqual(service.session?.membershipExit, .removed)
        XCTAssertFalse(remote.calls.contains("join"))
        XCTAssertEqual(remote.calls.filter { $0 == "create" }.count, 1)
    }

    func testInvalidationRevokesEpochBeforeConsumerCleanupAndStopsRoomAfterward() async throws {
        let env = environment(), remote = Remote()
        let service = service(remote, environment: { env })
        try await service.create(media: remote.media)
        let room = try XCTUnwrap(service.session)
        let context = try XCTUnwrap(room.playbackContext)
        var callbacks = 0
        let observer = service.contextDidInvalidate.sink { _ in
            callbacks += 1
            XCTAssertFalse(service.isCurrent(context.request))
            XCTAssertTrue(service.session === room)
            XCTAssertEqual(room.connection, .ready)
            service.invalidateContext() // Reentrant teardown must not recursively notify.
        }
        service.invalidateContext()
        XCTAssertEqual(callbacks, 1)
        XCTAssertEqual(room.connection, .stopped)
        XCTAssertNil(service.session)
        observer.cancel()
    }

    func testRootAttachmentIsInertAndBoundaryStopsRoomWithoutImplicitLeaveOrJoin() async throws {
        let env = environment(), remote = Remote()
        let service = service(remote, environment: { env })
        let boundary = PassthroughSubject<Void, Never>()
        let owner = WatchPartyAppOwner(service: service, contextChanges: boundary.eraseToAnyPublisher())
        defer { owner.stop() }
        XCTAssertTrue(remote.calls.isEmpty)
        XCTAssertEqual(owner.runtime?.phase, .idle)
        try await service.create(media: remote.media)
        let room = try XCTUnwrap(service.session)
        boundary.send(())
        XCTAssertEqual(room.connection, .stopped)
        XCTAssertNil(service.session)
        XCTAssertFalse(remote.calls.contains("leave"))
        XCTAssertFalse(remote.calls.contains("join"))
        XCTAssertEqual(remote.calls.filter { $0 == "create" }.count, 1)
    }

    func testRootBoundaryRejectsLateCreateEvenWhenEnvironmentReturnsToSameValue() async {
        let env = environment(), remote = Remote()
        let service = service(remote, environment: { env })
        let boundary = PassthroughSubject<Void, Never>()
        let owner = WatchPartyAppOwner(service: service, contextChanges: boundary.eraseToAnyPublisher())
        defer { remote.onCreate = nil; owner.stop() }
        remote.onCreate = { boundary.send(()); boundary.send(()) }
        do { try await service.create(media: remote.media); XCTFail("Expected revoked root epoch") }
        catch { XCTAssertEqual(error as? WatchPartyAPIError, .staleContext) }
        XCTAssertNil(service.session)
        XCTAssertEqual(remote.calls.filter { $0 == "create" }.count, 1)
    }

    func testRootStopRemovesBoundarySubscriptionAndDoesNotAffectSuccessor() async throws {
        let env = environment(), remote = Remote()
        let service = service(remote, environment: { env })
        let boundary = PassthroughSubject<Void, Never>()
        let owner = WatchPartyAppOwner(service: service, contextChanges: boundary.eraseToAnyPublisher())
        owner.stop()
        owner.stop()
        XCTAssertNil(owner.service)
        XCTAssertNil(owner.runtime)
        _ = try await service.checkAvailability()
        boundary.send(())
        XCTAssertEqual(service.available, true)
        service.invalidateContext()
    }

    func testRootIsToldOnlyWhenTheViewerBecomesOrStopsBeingTheHost() async throws {
        let env = environment(), remote = Remote(), channel = Channel()
        remote.hostMemberID = "other"
        let service = service(remote, channel: channel, sleep: { _ in }, environment: { env })
        let owner = WatchPartyAppOwner(service: service, contextChanges: Empty().eraseToAnyPublisher())
        defer { owner.stop() }
        try await service.join(code: "ABC234")
        let room = try XCTUnwrap(service.session)
        var publications = 0
        let subscription = owner.objectWillChange.sink { publications += 1 }
        defer { subscription.cancel() }

        await reconcile(room, over: channel, host: "other", in: remote)
        XCTAssertEqual(publications, 0, "A reconnection under the same host is not the root's concern")
        await reconcile(room, over: channel, host: "me", in: remote)
        XCTAssertEqual(publications, 1)
        await reconcile(room, over: channel, host: "other", in: remote)
        XCTAssertEqual(publications, 2)
    }

    func testPlayerFollowsAHostChangeDuringPlayback() async throws {
        let env = environment(), remote = Remote(), channel = Channel()
        remote.media = WatchPartyMedia(type: "series", metaID: "tt1", metaType: "series", season: 1, episode: 1)
        remote.hostMemberID = "other"
        let service = service(remote, channel: channel, sleep: { _ in }, environment: { env })
        let owner = WatchPartyAppOwner(service: service, contextChanges: Empty().eraseToAnyPublisher())
        defer { owner.stop() }
        try await service.join(code: "ABC234")
        let room = try XCTUnwrap(service.session)
        let mount = try owner.preparePlayback(media: remote.media).mount
        let player = mount.viewModel
        var changedEpisodes: [String] = []
        let root = PartyRootStandIn(owner: owner, mount: mount) { changedEpisodes.append($0.id) }
        // The episode is already playing when the view appears: its load is claimed here.
        player.load(url: root.url, meta: root.meta, subtitle: "S1 · E1", resumeFrom: nil, currentEpisode: root.episodes[0])
        XCTAssertTrue(try mount.attach().startsLoad)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        await waitUntil { player.nextEpisode != nil }
        XCTAssertFalse(player.canShowEpisodesPanel)

        await reconcile(room, over: channel, host: "me", in: remote)
        await waitUntil { player.canShowEpisodesPanel }
        XCTAssertTrue(player.canShowEpisodesPanel, "The new host can choose the episode")
        player.selectEpisode(root.episodes[1])
        await waitUntil { !changedEpisodes.isEmpty }
        XCTAssertEqual(changedEpisodes, ["tt1:1:2"], "The new host's choice changes the room's episode")

        await reconcile(room, over: channel, host: "other", in: remote)
        await waitUntil { !player.canShowEpisodesPanel }
        XCTAssertFalse(player.canShowEpisodesPanel, "A former host no longer chooses the episode")
    }

    /// The server names a host, then tells the room's members to ask for the new state.
    func testThePhoneShowsARoomJoinsItAndLeavesIt() async throws {
        let env = environment(), remote = Remote(), channel = Channel()
        remote.media = WatchPartyMedia(type: "movie", metaID: "tt1", metaType: "movie", title: "First")
        let service = service(remote, channel: channel, sleep: { _ in }, environment: { env }), owner = WatchPartyAppOwner(service: service, contextChanges: Empty().eraseToAnyPublisher())
        var exits = 0, sources: [String] = []
        let phone = PhoneParty()
        phone.doors = .init(
            owner: owner, canUseAccount: true, isChoosing: false, chooseSource: { sources.append($0.title) }, chooseSharedSource: { _ in }, returnToPlayer: { false },
            cancelSelection: {}, openProfile: {}, roomExited: { _ in exits += 1 }, detailsMedia: nil
        )
        defer { service.invalidateContext() }
        func page() -> [String: Any] {
            var told: [String: Any] = [:]
            phone.tell({ _, value in told = value as? [String: Any] ?? [:] }) { ["i": $0.metaID, "n": $0.title] }
            XCTAssertTrue(JSONSerialization.isValidJSONObject(told))
            return told
        }
        func part(_ key: String, _ inner: String) -> Any? { (page()[key] as? [String: Any])?[inner] }
        func ways() -> [String] { (part("room", "ways") as? [[String: Any]] ?? []).compactMap { $0["i"] as? String } }

        XCTAssertNotNil(page()["make"])
        XCTAssertFalse(phone.act("preview", "abc"))
        XCTAssertTrue(remote.calls.isEmpty, "a code has six characters")
        XCTAssertFalse(phone.act("preview", "abc 234"))
        await waitUntil { part("join", "pre") != nil }
        XCTAssertEqual((part("join", "pre") as? [String: Any])?["n"] as? String, "First")
        await waitUntil { page()["busy"] == nil }

        XCTAssertFalse(phone.act("join", ""))
        await waitUntil { service.session?.party != nil && page()["busy"] == nil }
        XCTAssertEqual(remote.joinedCode, "ABC234")
        XCTAssertEqual(part("room", "code") as? String, "ABC234")
        XCTAssertEqual(ways(), ["source", "invite", "leave", "end"])
        XCTAssertTrue(phone.act("source", ""), "the television opens the sources")
        phone.onTV("source")
        XCTAssertEqual(sources, ["First"])

        // The host goes on to something else: no source before that is confirmed.
        remote.media = WatchPartyMedia(type: "movie", metaID: "tt2", metaType: "movie", title: "Second")
        await reconcile(try XCTUnwrap(service.session), over: channel, host: "me", in: remote)
        XCTAssertNotNil(part("room", "warn"))
        XCTAssertEqual(ways().first, "confirm")
        phone.onTV("source")
        XCTAssertEqual(sources, ["First"])
        XCTAssertFalse(phone.act("confirm", ""))
        XCTAssertEqual(ways().first, "source")

        XCTAssertFalse(phone.act("leave", ""))
        await waitUntil { exits == 1 && page()["busy"] == nil }
        XCTAssertEqual(exits, 1)
        XCTAssertNotNil(page()["join"])
        XCTAssertEqual(remote.calls.filter { $0 == "leave" }.count, 1)
    }

    func testThePhoneStartsARoomForAFilmAndForOneEpisode() async throws {
        let env = environment(), remote = Remote(), service = service(remote, environment: { env })
        let owner = WatchPartyAppOwner(service: service, contextChanges: Empty().eraseToAnyPublisher()), phone = PhoneParty()
        phone.doors = .init(
            owner: owner, canUseAccount: true, isChoosing: false, chooseSource: { _ in }, chooseSharedSource: { _ in }, returnToPlayer: { false },
            cancelSelection: {}, openProfile: {}, roomExited: { _ in }, detailsMedia: nil
        )
        defer { service.invalidateContext() }
        phone.create(NuvioMeta(id: "tt5", name: "Show", type: "series"), nil)
        XCTAssertNotNil(owner.message, "a series needs an episode")
        XCTAssertTrue(remote.calls.isEmpty)
        phone.create(NuvioMeta(id: "tt1", name: "Film", type: "movie"), nil)
        await waitUntil { service.session?.party != nil }
        XCTAssertEqual(Array(remote.calls.prefix(2)), ["enabled", "create"])
        phone.create(NuvioMeta(id: "tt1", name: "Film", type: "movie"), nil)
        XCTAssertEqual(remote.calls.filter { $0 == "create" }.count, 1, "one room at a time")
    }

    private func reconcile(_ room: WatchPartySession, over channel: Channel, host: String, in remote: Remote) async {
        remote.hostMemberID = host
        channel.receive?(.message(name: "control", payload: Data()))
        XCTAssertEqual(room.connection, .recovering)
        await waitUntil { room.connection == .ready }
        XCTAssertEqual(room.connection, .ready)
        XCTAssertEqual(room.party?.hostMemberID, host)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    @MainActor
    private final class Remote: WatchPartyServiceRemote {
        var media = WatchPartyMedia(type: "movie", metaID: "tt1", metaType: "movie")
        var hostMemberID = "me"
        var calls: [String] = []
        var identities: [WatchPartyIdentity] = []
        var isEnabled = true
        var createError: Error?
        var createResult: WatchPartySnapshot?
        var hostOnlyEnabled: Bool?
        var hostOnlyResult: WatchPartySnapshot?
        var onSetHostOnly: (@MainActor () async -> Void)?
        var onCreate: (@MainActor () async -> Void)?
        var joinedCode: String?
        var snapshot: WatchPartySnapshot {
            WatchPartySnapshot(party: WatchPartyInfo(id: "room", code: "ABC234", hostMemberID: hostMemberID, media: media),
                               members: [WatchPartyMember(id: "me", displayName: "Viewer")], memberID: "me", serverTimeMs: 100)
        }
        func enabled() async throws -> Bool { calls.append("enabled"); return isEnabled }
        func create(identity: WatchPartyIdentity, media: WatchPartyMedia, playback: WatchPartyPlayback?) async throws -> WatchPartySnapshot {
            calls.append("create"); identities.append(identity); await onCreate?()
            if let createError { throw createError }
            return createResult ?? snapshot
        }
        func join(code: String, identity: WatchPartyIdentity) async throws -> WatchPartySnapshot {
            calls.append("join"); joinedCode = code; return snapshot
        }
        func preview(code: String) async throws -> WatchPartyPreview { calls.append("preview"); return WatchPartyPreview(media: media) }
        func heartbeat(partyID: String, deviceID: String) async throws -> WatchPartySnapshot { calls.append("heartbeat"); return snapshot }
        func clock() async throws -> Int64 { calls.append("clock"); return 100 }
        func leave(partyID: String, deviceID: String) async throws -> WatchPartySnapshot { calls.append("leave"); return WatchPartySnapshot(ok: true) }
        func end(partyID: String, deviceID: String) async throws -> WatchPartySnapshot { calls.append("end"); return WatchPartySnapshot(ok: true) }
        func setHostOnly(partyID: String, deviceID: String, enabled: Bool) async throws -> WatchPartySnapshot {
            calls.append("setHostOnly")
            hostOnlyEnabled = enabled
            await onSetHostOnly?()
            return hostOnlyResult ?? snapshot
        }
        func update(partyID: String, deviceID: String, media: WatchPartyMedia?, playback: WatchPartyPlayback?) async throws -> WatchPartySnapshot { calls.append("update"); return snapshot }
    }

    @MainActor
    private final class Channel: WatchPartyChannel {
        var isConnected = false
        var openFails = false
        var onOpen: (() -> Void)?
        var receive: (@MainActor (WatchPartyChannelEvent) -> Void)?
        func open(partyID: String, memberID: String, receive: @escaping @MainActor (WatchPartyChannelEvent) -> Void) async throws {
            if openFails { throw WatchPartyChannelError.disconnected }
            isConnected = true
            self.receive = receive
            onOpen?()
        }
        func send(event: String, payload: Data) async throws {}
        func track(_ presence: WatchPartyPresence) async throws {}
        func refreshAuth() async throws {}
        func close() { isConnected = false }
    }
}

/// Gives the player its host status as `ContentView.playerScreen` does: read from the session when
/// the owner, the only model observed here, publishes.
private struct PartyRootStandIn: View {
    @ObservedObject var owner: WatchPartyAppOwner
    let mount: WatchPartyPlayerMount
    let onEpisodeResolved: @MainActor (NuvioVideo) -> Void
    let url = URL(fileURLWithPath: "/tmp/watch-party-host-change.mp4")
    let meta = NuvioMeta(id: "tt1", name: "Show", type: "series")
    let episodes = (1...2).map {
        NuvioVideo(id: "tt1:1:\($0)", title: "Episode \($0)", season: 1, episode: $0, released: "2024-01-01T00:00:00.000Z")
    }

    var body: some View {
        let room = owner.service?.session
        let isHost = room?.memberID != nil && room?.party?.hostMemberID == room?.memberID
        PlayerView(
            url: url, meta: meta, subtitle: "S1 · E1", httpHeaders: [:], externalSubtitles: [], resumeFrom: nil,
            episodes: episodes, currentEpisode: episodes[0],
            allowsManualEpisodeSelection: isHost,
            resolveNextStream: { _, _ in PreparedNextStream(url: url, subtitleLine: "S1 · E2", subtitles: []) },
            onWatchPartyEpisodeResolved: isHost ? { episode, _ in onEpisodeResolved(episode); return true } : nil,
            partyPlayback: mount,
            onBack: {}
        )
    }
}
