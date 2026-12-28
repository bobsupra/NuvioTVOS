import SwiftUI

/// Says what sharing openings and endings is good for and what is sent, and lets the viewer leave it
/// on, share with a GitHub account, or turn it off. Nothing is sent before they have chosen.
struct OpeningSharingSheet: View {
    var foundInEpisode = false

    @Environment(\.dismiss) private var dismiss
    @State private var signsIn = false
    @FocusState private var isOnFocused: Bool

    private let profile = ProfileSettings.activeProfileScope

    var body: some View {
        // Until there is an inbox, a GitHub account is the only way.
        let isChoice = OpeningInbox.site != nil
        Group {
            if signsIn || !isChoice {
                OpeningSignInSheet(
                    onSignedIn: { _ in
                        ProfileSettings.store(for: profile).set(true, forKey: SettingsKey.askedToShareOpenings)
                        OpeningShare.start(for: profile)
                    },
                    onCancel: isChoice ? { signsIn = false } : nil
                )
            } else {
                question
            }
        }
        // From the sign-in back to the question.
        .onExitCommand { if signsIn, isChoice { signsIn = false } else { dismiss() } }
    }

    private var question: some View {
        VStack(spacing: 28) {
            Text(L10n.string("tvos_share_openings_title", fallback: "Help Everyone Skip Openings"))
                .font(.system(size: 42, weight: .regular))
                .foregroundColor(.white)
            message(foundInEpisode
                ? L10n.string(
                    "tvos_share_openings_how",
                    fallback: "Nuvio found an opening or ending in this episode. Share the timestamps so other users get the Skip button right away."
                )
                : L10n.string(
                    "tvos_share_openings_how_update",
                    fallback: "Nuvio now recognizes openings and endings by sound so Skip buttons fit every release. Share the timestamps it finds so other users get them right away."
                ), opacity: 0.86)
            message(L10n.string(
                "tvos_share_openings_what",
                fallback: "Shared: show, episode, timestamps, audio fingerprint, and basic file info (size, length, languages, hashed name).\nNever shared: stream links or personal data."
            ))
            message(L10n.string(
                "tvos_share_openings_github",
                fallback: "Anonymous uploads keep a random ID and hashed IP privately to block spam. GitHub uploads are trusted first (your username will be public)."
            ))
            HStack(spacing: 18) {
                ProviderLoginGlassButton(
                    title: L10n.string("tvos_share_openings_on", fallback: "Share Anonymously"), isPrimary: true, focusBinding: $isOnFocused
                ) {
                    ProfileSettings.store(for: profile).set(true, forKey: SettingsKey.askedToShareOpenings)
                    OpeningShare.start(for: profile, anonymously: true)
                    dismiss()
                }
                ProviderLoginGlassButton(title: L10n.string("tvos_share_openings_account", fallback: "Share with GitHub"), isPrimary: false) {
                    signsIn = true
                }
                ProviderLoginGlassButton(title: L10n.string("tvos_share_openings_off", fallback: "Don't Share"), isPrimary: false) {
                    ProfileSettings.store(for: profile).set(true, forKey: SettingsKey.askedToShareOpenings)
                    OpeningShare.stop(for: profile)
                    dismiss()
                }
            }
        }
        .frame(width: 1100)
        .padding(.horizontal, 88)
        .padding(.vertical, 56)
        .onAppear { isOnFocused = true }
    }

    private func message(_ text: String, opacity: Double = 0.62) -> some View {
        Text(text)
            .font(.system(size: 23, weight: .medium))
            .foregroundColor(.white.opacity(opacity))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Asks once on Home after updating (dismissing without choosing keeps the post-episode prompt
/// armed), and once after the player closes when recognizing by sound has found something.
struct OpeningSharingQuestion: ViewModifier {
    let isPlaying: Bool
    var isReadyForUpdatePrompt = false

    private enum Prompt: String, Identifiable {
        case update
        case afterMatch
        var id: String { rawValue }
    }

    @State private var activePrompt: Prompt?

    func body(content: Content) -> some View {
        content
            .task(id: isReadyForUpdatePrompt) {
                guard isReadyForUpdatePrompt, activePrompt == nil,
                      (try? await Task.sleep(for: .milliseconds(1200))) != nil,
                      OpeningShare.shouldAskOnUpdate(profile: ProfileSettings.activeProfileScope, settings: ProfileSettings.current) else { return }
                ProfileSettings.current.set(true, forKey: SettingsKey.askedToShareOpeningsOnUpdate)
                activePrompt = .update
            }
            .task(id: isPlaying) {
                // The screen behind the player takes the focus first.
                guard !isPlaying, activePrompt == nil, OpeningShare.hasFound,
                      (try? await Task.sleep(for: .seconds(1))) != nil,
                      OpeningShare.shouldAsk(profile: ProfileSettings.activeProfileScope, settings: ProfileSettings.current) else { return }
                ProfileSettings.current.set(true, forKey: SettingsKey.askedToShareOpenings)
                activePrompt = .afterMatch
            }
            .sheet(item: $activePrompt) { prompt in
                OpeningSharingSheet(foundInEpisode: prompt == .afterMatch)
            }
    }
}
