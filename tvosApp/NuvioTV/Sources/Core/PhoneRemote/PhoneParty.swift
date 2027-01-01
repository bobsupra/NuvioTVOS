import Foundation
import SwiftUI

/// The Watch Party page of the phone: the same rooms, asked for through the television's own service. Only what
/// needs the screen, a source or the player, goes to the television.
@MainActor
final class PhoneParty {
    static let shared = PhoneParty()

    /// What the page on the TV is given by the app.
    struct Doors {
        let owner: WatchPartyAppOwner
        let canUseAccount: Bool
        let isChoosing: Bool
        let chooseSource: (WatchPartyMedia) -> Void
        let chooseSharedSource: (WatchPartyStream) -> Void
        let returnToPlayer: () -> Bool
        let cancelSelection: () -> Void
        let openProfile: () -> Void
        let roomExited: (WatchPartyPlaybackContext) -> Void
        let detailsMedia: WatchPartyMedia?
    }

    var doors: Doors?
    /// For its pictures, by their marks: a poster, a face or a logo.
    private(set) var pictures: [String: URL] = [:]
    private(set) var background: URL?

    private var code = ""
    private var preview: WatchPartyPreview?
    /// A recent room the server says nothing about, with why.
    private var saved: (room: WatchPartyRecentRoom, note: String)?
    /// The room whose title has changed: it is confirmed before a source is chosen.
    private var review: (room: String, key: String)?
    private var seen: (room: String, key: String)?
    private var operation: Task<Void, Never>?

    /// Whether a title's page offers to start a room.
    var isOffered: Bool { TVTab.allCases.contains(.party) && doors?.canUseAccount == true && doors?.owner.service != nil && doors?.owner.service?.session?.party == nil }

    private func symbol(_ name: String) -> String { PhoneStreams.shared.symbol(name) }

    private func picture(_ mark: String, _ address: String?) -> String? {
        guard let url = address.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).flatMap(URL.init(string:)), url.scheme?.lowercased() == "https" else { return nil }
        pictures["party:" + mark] = url
        return "party:" + mark
    }

    // MARK: What it shows

    func tell(_ say: PhoneMenu.Say, keep: (WatchPartyMedia) -> [String: Any]) {
        say("party", page(keep))
    }

    private func page(_ keep: (WatchPartyMedia) -> [String: Any]) -> [String: Any] {
        pictures = [:]
        background = nil
        var told: [String: Any] = ["t": TVTab.party.title, "s": L10n.string("party_lobby_header_subtitle", fallback: "Create a private room or join a friend with their room code.")]
        guard let doors, let service = doors.owner.service else {
            told["none"] = L10n.string("party_signin_profile_prompt", fallback: "Sign in and choose a profile to use Watch Party.")
            return told
        }
        guard doors.canUseAccount else {
            told["gate"] = [
                "p": symbol("person.crop.circle.badge.checkmark"), "n": L10n.string("party_profile_gate_title", fallback: "Choose a profile to continue"),
                "s": L10n.string("party_profile_gate_subtitle", fallback: "Sign in to create or join a Watch Party."),
            ]
            return told
        }
        if let room = service.session, let party = room.party {
            told["room"] = tell(room, party, doors, keep)
        } else {
            seen = nil
            review = nil
            lobby(&told, service)
        }
        told.merge(notes(doors.owner, service)) { $1 }
        return told
    }

    private func lobby(_ told: inout [String: Any], _ service: WatchPartyService) {
        let isBusy = service.busy || operation != nil || service.membershipOutcomeUncertain
        var join: [String: Any] = [
            "p": symbol("person.2.fill"), "t": L10n.string("party_join_room_title", fallback: "Join a room"),
            "s": L10n.string("party_join_room_subtitle", fallback: "Enter the six-character code shared by the room's host."),
            "h": L10n.string("party_room_code_header", fallback: "ROOM CODE · 6 CHARACTERS"), "f": L10n.string("party_room_code_placeholder", fallback: "Room Code"), "code": code,
            "do": button("preview", "eye", L10n.string("party_preview_room_title", fallback: "Preview room"),
                         L10n.string("party_preview_room_subtitle", fallback: "Check the host and exact movie or episode before joining"), off: isBusy),
        ]
        if let preview, let media = preview.media {
            let host = preview.host.flatMap { $0.displayName.isEmpty ? nil : $0.displayName } ?? L10n.string("party_host_label", fallback: "Host")
            join["pre"] = [
                "h": L10n.string("party_invitation_preview_header", fallback: "INVITATION PREVIEW"), "n": name(media.title), "e": episode(media.season, media.episode, media.episodeTitle) ?? "",
                "l": [L10n.format("party_hosted_by", fallback: "Hosted by %@", host), L10n.format("party_participants_count", fallback: "%d of %d participants", preview.members, preview.maxMembers)],
                "pic": picture("preview", media.poster) ?? "",
                "do": [
                    button("join", "checkmark.circle", L10n.string("party_join_this_room_title", fallback: "Join this room"),
                           L10n.string("party_join_this_room_subtitle", fallback: "Confirm this movie or episode"), off: isBusy || preview.isFull),
                    button("change", "pencil", L10n.string("party_change_room_code", fallback: "Change room code"), ""),
                ],
            ] as [String: Any]
        } else if let (room, note) = saved {
            join["pre"] = [
                "h": L10n.string("party_saved_session_header", fallback: "SAVED SESSION DETAILS"), "n": name(room.title), "e": episode(room.season, room.episode, room.episodeTitle) ?? "",
                "l": [
                    L10n.format("party_hosted_by", fallback: "Hosted by %@", room.hostName),
                    L10n.format("party_participants_when_last_joined", fallback: "%d of %d participants when last joined", room.memberCount, room.maxMembers),
                    L10n.format("party_last_joined", fallback: "Last joined %@", room.lastUsed.formatted(date: .abbreviated, time: .shortened)), note,
                ],
                "pic": picture("preview", room.poster) ?? "",
                "do": [button("change", "pencil", L10n.string("party_enter_another_code_title", fallback: "Enter another room code"),
                              L10n.string("party_enter_another_code_subtitle", fallback: "Use a different invitation code"))],
            ] as [String: Any]
        }
        told["join"] = join
        told["make"] = [
            "p": symbol("plus.circle.fill"), "t": L10n.string("party_create_room_title", fallback: "Create a room"),
            "s": L10n.string("party_create_room_subtitle", fallback: "Choose a movie or episode, then invite everyone with your room code."),
            "note": L10n.string("party_start_paused_hint", fallback: "Rooms start paused. Press Play when your source is ready."),
            "do": button("make", "plus", L10n.string("party_choose_title", fallback: "Choose a title"), L10n.string("party_start_private_room_subtitle", fallback: "Start a new private room"), off: isBusy),
        ] as [String: Any]
        told["last"] = [
            "t": L10n.string("party_recent_rooms", fallback: "Recent rooms"), "none": L10n.string("party_recent_rooms_empty", fallback: "Rooms you join or create will appear here."),
            "l": service.recentRooms().map { room in
                [
                    "i": room.roomID, "n": name(room.title), "e": episode(room.season, room.episode, room.episodeTitle) ?? "", "c": L10n.format("party_code_with_value", fallback: "Code · %@", WatchPartyCode.formatted(room.code)),
                    "m": L10n.format("party_members_count", fallback: "%d of %d members", room.memberCount, room.maxMembers), "pic": picture("room" + PhonePlayer.mark(room.roomID), room.poster) ?? "",
                ]
            },
        ] as [String: Any]
    }

    private func tell(_ room: WatchPartySession, _ party: WatchPartyInfo, _ doors: Doors, _ keep: (WatchPartyMedia) -> [String: Any]) -> [String: Any] {
        code = ""
        preview = nil
        saved = nil
        if let seen, seen.room == party.id, seen.key != party.media.key { review = (party.id, party.media.key) }
        if let review, review.room != party.id { self.review = nil }
        seen = (party.id, party.media.key)

        let media = WatchPartyDetailsPresentationPolicy.artwork(for: party.media, fallback: doors.detailsMedia)
        let host = room.members.first { $0.id == party.hostMemberID }?.displayName
        let isBusy = doors.owner.service?.busy == true || operation != nil, isIn = room.membershipExit == nil, isReady = room.connection == .ready && isIn
        let isGuest = room.memberID != nil && party.hostMemberID != nil && room.memberID != party.hostMemberID, asks = review != nil
        background = (media.background ?? media.poster).flatMap(URL.init(string:))
        var told: [String: Any] = [
            "t": L10n.string("party_title", fallback: "Watch party"), "by": L10n.format("party_hosted_by", fallback: "Hosted by %@", host ?? L10n.string("party_your_friends", fallback: "your friends")),
            "seats": L10n.format("party_seats_count", fallback: "%d of %d seats", room.members.count, party.maxMembers), "n": name(media.title), "e": episode(media.season, media.episode, media.episodeTitle) ?? "",
            "d": String((media.description ?? "").prefix(600)), "card": keep(media), "wide": background != nil,
            "h": L10n.string("party_code_label", fallback: "Party code"), "code": WatchPartyCode.normalize(party.code), "link": "nuvio://party/" + WatchPartyCode.normalize(party.code),
            "l": room.members.map { member in
                [
                    "n": member.displayName.isEmpty ? L10n.string("party_viewer_label", fallback: "Viewer") : member.displayName, "host": member.id == party.hostMemberID,
                    "s": presence(room.presence[member.id]?.status), "pic": picture("face" + PhonePlayer.mark(member.id), member.avatarURL) ?? "",
                ] as [String: Any]
            },
            "none": L10n.string("party_waiting_viewers", fallback: "Waiting for viewers to join…"), "crown": symbol("crown.fill"),
            "ends": [L10n.string("party_end_room_everyone_desc", fallback: "End this room for everyone?"), L10n.string("party_end_room_confirm_title", fallback: "End room")],
            "hint": L10n.string("party_invite_code_hint", fallback: "Or enter this code in Watch Party. Each guest selects a source before playback."),
        ]
        if let logo = media.logo.flatMap({ URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }) { told["logo"] = PhoneStreams.shared.logo(logo) }
        if let notice = WatchPartySharedSourceNotice.text(hostName: host, stream: room.sharedStream, mediaKey: party.media.key, isGuest: isGuest, connected: isReady) {
            told["notice"] = [symbol("antenna.radiowaves.left.and.right"), notice]
        }
        if asks {
            let title = media.title + (episode(media.season, media.episode, media.episodeTitle).map { " · " + $0 } ?? "")
            told["warn"] = [symbol("exclamationmark.triangle.fill"), L10n.format("party_room_changed_status", fallback: "The room changed to %@. Confirm before choosing a source.", title)]
        }

        // In the order of the TV's own page.
        var ways: [[String: Any]] = []
        if isGuest, let stream = room.sharedStream, stream.mediaKey == party.media.key, !asks, isReady {
            ways.append(button("shared", "play.fill", L10n.string("party_use_host_source_title", fallback: "Use host's source · BETA"),
                               L10n.string("party_use_host_source_subtitle", fallback: "Play the compatible source shared by the host"), off: isBusy || doors.isChoosing))
        }
        if isGuest, room.sharedStream == nil, !asks, isReady {
            ways.append(button("refresh", "arrow.clockwise", L10n.string("party_refresh_host_source_title", fallback: "Refresh host's shared source · BETA"),
                               L10n.string("party_refresh_host_source_subtitle", fallback: "Ask the host to refresh the shared source"), off: isBusy))
        }
        if asks {
            ways.append(button("confirm", "checkmark.shield", L10n.string("party_confirm_title_action", fallback: "Confirm current movie or episode"),
                               L10n.string("party_confirm_title_subtitle", fallback: "Verify this title before selecting a source"), off: isBusy || !isReady))
        } else if doors.owner.presentation?.mount.isCurrent == true {
            ways.append(button("return", "play.rectangle.fill", L10n.string("party_return_to_player_title", fallback: "Return to player"),
                               L10n.string("party_return_to_player_subtitle", fallback: "Resume fullscreen playback"), off: isBusy || !isIn))
            ways.append(button("catch", "arrow.down.to.line", L10n.string("party_catch_up_title", fallback: "Catch up with room"),
                               L10n.string("party_catch_up_subtitle", fallback: "Return to the shared playback position"), off: isBusy || !isReady))
        } else {
            ways.append(button("source", "play.fill", L10n.string("party_choose_my_source_title", fallback: "Choose my source"),
                               L10n.string("party_choose_my_source_subtitle", fallback: "Pick any source you have for this title or episode"), off: isBusy || !isReady))
        }
        ways.append(button("invite", "square.and.arrow.up", L10n.string("party_invite_friend", fallback: "Invite a friend"),
                           L10n.string("party_invite_friend_subtitle", fallback: "Share this room's code with someone"), off: isBusy || !isReady || !WatchPartyCode.isValid(party.code)))
        if room.connection != .ready, isIn {
            ways.append(button("resume", "arrow.clockwise", L10n.string("party_reconnect_title", fallback: "Reconnect"), L10n.string("party_reconnect_subtitle", fallback: "Restore the room connection"), off: isBusy))
        }
        ways.append(button("leave", "rectangle.portrait.and.arrow.right", L10n.string("party_leave_room_title", fallback: "Leave room"),
                           L10n.string("party_leave_room_subtitle", fallback: "Leave this Watch Party"), off: isBusy))
        if party.hostMemberID == room.memberID {
            ways.append(button("end", "xmark.circle", L10n.string("party_end_room_everyone_title", fallback: "End room for everyone"),
                               L10n.string("party_end_room_everyone_subtitle", fallback: "Close this room for all members"), off: isBusy))
        }
        told["ways"] = ways
        return told
    }

    /// What went wrong, and what is being waited for.
    private func notes(_ owner: WatchPartyAppOwner, _ service: WatchPartyService) -> [String: Any] {
        var told: [String: Any] = [:], lines: [[String]] = []
        let warning = symbol("exclamationmark.triangle.fill")
        if service.busy || operation != nil { told["busy"] = L10n.string("party_contacting_room", fallback: "Contacting room…") }
        if let message = owner.message { lines.append([warning, message]) }
        if let failure = service.failure { lines.append([warning, WatchPartyLobbyView.failureText(failure)]) }
        if service.session?.membershipExit != nil {
            lines.append([symbol("person.crop.circle.badge.xmark"), service.session?.party != nil
                ? L10n.string("party_membership_ended_leave", fallback: "This membership ended. Leave this room before joining again.")
                : L10n.string("party_membership_ended_new_request", fallback: "Your previous room membership ended. Joining again requires a new request.")])
        }
        if service.membershipOutcomeUncertain {
            lines.append([symbol("questionmark.circle.fill"), L10n.string("party_uncertain_outcome_message", fallback: "The server may have accepted the last request. Check the room with its host before trying again.")])
            told["ack"] = L10n.string("party_uncertain_outcome_ack", fallback: "I checked — allow a new attempt")
        }
        told["notes"] = lines
        return told
    }

    private func button(_ id: String, _ sign: String, _ title: String, _ text: String, off: Bool = false) -> [String: Any] {
        ["i": id, "p": symbol(sign), "n": title, "s": text, "off": off]
    }

    private func name(_ title: String) -> String { title.isEmpty ? L10n.string("party_untitled_room", fallback: "Untitled room") : String(title.prefix(100)) }

    private func episode(_ season: Int?, _ episode: Int?, _ title: String?) -> String? {
        guard let season, let episode else { return nil }
        let number = L10n.format("party_season_episode_format", fallback: "Season %1$d · Episode %2$d", season, episode)
        guard let title, !title.isEmpty else { return number }
        return "\(number) · \(title.prefix(80))"
    }

    private func presence(_ status: WatchPartyMemberStatus?) -> String { WatchPartyLobbyView.presenceLabel(status) }

    // MARK: What it does

    /// - Returns: whether the television has to do the rest, once nothing covers its tabs.
    func act(_ way: String, _ value: String) -> Bool {
        guard let doors, let service = doors.owner.service else { return way == "profile" && doors != nil }
        switch way {
        case "profile", "source", "shared": return true
        case "preview": look(WatchPartyCode.normalize(value), service)
        case "recent": if let room = service.recentRooms().first(where: { $0.roomID == value }) { look(WatchPartyCode.normalize(room.code), service, saved: room) }
        case "change":
            code = ""
            preview = nil
            saved = nil
        case "join": join(doors, service)
        case "refresh":
            guard let room = service.session else { break }
            run {
                let isSent = try await room.requestHostStreamRefresh()
                doors.owner.message = isSent
                    ? L10n.string("party_source_refresh_requested", fallback: "Source refresh requested. If the host is online and sharing, the source should appear shortly.")
                    : L10n.string("party_source_refresh_wait", fallback: "Please wait a few seconds before requesting the source again.")
            }
        case "confirm":
            guard let room = service.session, room.party?.id == review?.room, room.party?.media.key == review?.key, room.connection == .ready, room.membershipExit == nil else { break }
            review = nil
            doors.owner.message = nil
        case "return":
            if !doors.returnToPlayer() {
                doors.owner.message = L10n.string("party_return_to_player_unavailable", fallback: "Playback isn't active right now. Choose your source to rejoin the player.")
            }
        case "catch": if let presentation = doors.owner.presentation, presentation.mount.isCurrent { presentation.mount.viewModel.catchUpWithWatchParty() }
        case "resume": run { try await service.resume() }
        case "leave", "end":
            guard !service.busy, operation == nil, let context = service.session?.playbackContext else { break }
            doors.cancelSelection()
            doors.owner.finishPlayback()
            run {
                try await service.leave(endForEveryone: way == "end")
                guard !Task.isCancelled, service.isCurrent(context.request), service.session?.party == nil else { return }
                doors.roomExited(context)
            }
        case "ack": service.acknowledgeUncertainMembershipOutcome()
        default: break
        }
        return false
    }

    /// The part of the television: a source is chosen and plays there.
    func onTV(_ way: String) {
        guard let doors else { return }
        switch way {
        case "profile": doors.openProfile()
        case "source": if let media = doors.owner.service?.session?.party?.media, review == nil { doors.chooseSource(media) }
        case "shared": if let stream = doors.owner.service?.session?.sharedStream, review == nil { doors.chooseSharedSource(stream) }
        default: break
        }
    }

    /// A room for the title whose page the phone shows. A series needs an episode.
    func create(_ meta: NuvioMeta, _ episode: NuvioVideo?) {
        guard let doors, doors.canUseAccount, let service = doors.owner.service, service.session?.party == nil, !service.membershipOutcomeUncertain else { return }
        guard let media = try? WatchPartyLaunchPolicy.mediaForDetails(meta, episode: episode) else {
            doors.owner.message = "Choose a valid movie or a specific episode to host a room."
            return
        }
        run(L10n.string("party_error_could_not_create", fallback: "Watch Party could not create the room. Check the room status before retrying.")) { try await service.create(media: media, playback: nil) }
    }

    private func look(_ asked: String, _ service: WatchPartyService, saved room: WatchPartyRecentRoom? = nil) {
        guard WatchPartyCode.isValid(asked) else { return }
        code = asked
        preview = nil
        saved = room.map { ($0, "Checking if this room is still active…") }
        run {
            do {
                let result = try await service.preview(code: asked)
                guard self.code == asked else { return }
                guard result.error == nil, let media = result.media else {
                    if let room { self.saved = (room, "Room preview unavailable. Showing saved room details.") } else {
                        self.doors?.owner.message = L10n.string("party_preview_unavailable", fallback: "Room preview unavailable. Check the invitation code.")
                    }
                    return
                }
                try WatchPartyLaunchPolicy.validate(media)
                self.preview = result
                self.saved = nil
            } catch {
                guard self.code == asked, let room else { throw error }
                self.saved = (room, WatchPartyLobbyView.recentRoomPreviewFailureMessage(error))
            }
        }
    }

    private func join(_ doors: Doors, _ service: WatchPartyService) {
        guard let expected = preview?.media?.key, WatchPartyCode.isValid(code) else { return }
        let asked = code
        doors.cancelSelection()
        run {
            try await service.join(code: asked)
            guard let party = service.session?.party, WatchPartyMediaReviewPolicy.needsConfirmation(previewKey: expected, joinedKey: party.media.key) else { return }
            self.review = (party.id, party.media.key)
            doors.owner.message = L10n.string("party_content_changed_notice", fallback: "Room content changed since preview. Confirm the current title before choosing a source.")
        }
    }

    private func run(_ problem: String? = nil, _ action: @escaping @MainActor () async throws -> Void) {
        guard let owner = doors?.owner, owner.service?.busy != true, operation == nil else { return }
        owner.message = nil
        operation = Task {
            do { try await action() } catch {
                if !Task.isCancelled { owner.message = problem ?? L10n.string("party_error_room_request", fallback: "Could not complete the room request. Review the room status before trying again.") }
            }
            operation = nil
            PhoneRemote.shared.tellParty()
        }
    }
}

/// Among the tabs: the app gives the phone's page what it gives the television's own.
struct PhonePartySource: View {
    let doors: PhoneParty.Doors

    var body: some View {
        let _ = { PhoneParty.shared.doors = doors }()
        Color.clear
    }
}
