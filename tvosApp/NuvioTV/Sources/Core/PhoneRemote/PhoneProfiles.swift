import Combine
import Foundation
import SwiftUI

/// "Who's watching?" on a phone: the profiles as the television's own screen has them, and the PIN of one that is locked.
@MainActor
final class PhoneProfiles {
    static let shared = PhoneProfiles()

    weak var model: ProfileViewModel?
    /// A profile that the television should open. Its PIN was already given.
    let chosen = PassthroughSubject<Profile, Never>()
    /// A profile was made on a phone.
    let created = PassthroughSubject<Void, Never>()
    /// Why the television couldn't open it, set by whoever hears `chosen`.
    var refusal: String?

    /// The profiles behind a PIN that a phone plays under, by the phone.
    private var opened: [String: String] = [:]
    private var misses = 0
    private var closedUntil = Date.distantPast

    private var profiles: [Profile] { PhoneMenu.shared.profiles }

    /// Those that a phone may play under. One behind a PIN after the phone gave it, or while the television has it open.
    func mayPlay(_ profile: Profile, on phone: String) -> Bool {
        !profile.isPinProtected || profile.id == ProfileSettings.televisionProfileID || opened[phone] == profile.id
    }

    /// The phone is a remote again, so the PIN is asked the next time, as on the television.
    func close(_ phone: String) { opened[phone] = nil }

    /// The faces, in the television's order.
    var faces: [[String: Any]] {
        AvatarCatalogStore.shared.loadIfNeeded()
        ProfileBackgroundCatalogStore.shared.loadIfNeeded()
        return profiles.map { one in
            var line: [String: Any] = [
                "i": PhonePlayer.mark(one.id), "n": String(one.name.prefix(40)), "c": UserProfileView.profileColor(for: one, in: profiles).phoneHex,
                "star": one.isAdmin, "lock": one.isPinProtected, "on": one.id == ProfileSettings.televisionProfileID,
            ]
            if let url = AvatarCatalogStore.shared.imageURL(for: one.avatarId) { line["p"] = PhoneStreams.shared.logo(url) }
            if AvatarCatalogStore.shared.item(for: one.avatarId) == nil {
                line["glow"] = true
                if line["p"] == nil { line["p"] = PhoneStreams.shared.symbol("sparkles") }
            }
            if background(of: one) != nil { line["bg"] = "back:" + PhonePlayer.mark(one.id) }
            return line
        }
    }

    /// The words of the television's screen.
    var words: [String: String] {
        let add = model?.canAddProfile == true ? L10n.string("profile_add", fallback: "Add Profile") : ""
        return [
            "add": add,
            "t": L10n.string("profile_selection_title", fallback: "Who's watching?"),
            "s": L10n.string("profile_selection_subtitle", fallback: "Select a profile to continue"),
            "star": L10n.string("profile_selection_primary_badge", fallback: "PRIMARY"),
            "pin": L10n.string("profile_pin_enter", fallback: "Enter PIN"),
            "how": L10n.string("profile_pin_overlay_unlock_heading", fallback: "Enter your PIN to access %1$s."),
            "wait": L10n.string("profile_pin_verifying", fallback: "Verifying…"),
            "no": L10n.string("profile_cancel", fallback: "Cancel"),
        ]
    }

    /// The picture behind the faces, where the profile has one.
    func background(_ mark: String) -> URL? { profiles.first { "back:" + PhonePlayer.mark($0.id) == mark }.flatMap(background) }

    private func background(of profile: Profile) -> URL? {
        ProfileBackgroundCatalogStore.shared.effectiveBackgroundURL(backgroundUrl: profile.profileBackgroundUrl, backgroundId: profile.profileBackgroundId)
    }

    /// Opens a profile on the television, or lets the phone play under it.
    /// - Returns: why not, nil when it is open.
    func open(_ mark: String, pin: String, on phone: String, isForTelevision: Bool) async -> String? {
        guard let model, let profile = profiles.first(where: { PhonePlayer.mark($0.id) == mark }) else { return "" }
        if profile.isPinProtected, !(isForTelevision ? profile.id == ProfileSettings.televisionProfileID : mayPlay(profile, on: phone)) {
            if let refusal = await refusal(of: pin, for: profile, in: model) { return refusal }
        }
        guard isForTelevision else {
            opened[phone] = profile.isPinProtected ? profile.id : nil
            return nil
        }
        guard profile.id != ProfileSettings.televisionProfileID else { return nil }
        // Somebody who listens says why not. Nobody listens before the app is ready.
        refusal = ""
        chosen.send(profile)
        return refusal
    }

    private func refusal(of pin: String, for profile: Profile, in model: ProfileViewModel) async -> String? {
        let wait = Int(closedUntil.timeIntervalSinceNow.rounded(.up))
        guard wait <= 0 else { return L10n.format("profile_pin_locked", fallback: "Profile is locked. Try again in %1$ds.", wait) }
        guard pin.count == 4, pin.allSatisfy(\.isNumber) else { return L10n.string("account_error_incorrect_pin", fallback: "Incorrect PIN.") }
        guard let refusal = await model.refusal(of: pin, for: profile.id) else {
            misses = 0
            return nil
        }
        // A phone could try all of them much faster than somebody with the Siri Remote.
        misses += 1
        if misses >= 5 { (misses, closedUntil) = (0, Date(timeIntervalSinceNow: 60)) }
        return refusal
    }
}
