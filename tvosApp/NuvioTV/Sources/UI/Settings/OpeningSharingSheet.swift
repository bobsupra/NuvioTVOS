import SwiftUI

/// Says what sharing openings and endings is good for and what is sent, and lets the viewer leave it
/// on, share with a GitHub account, or turn it off. Nothing is sent before they have chosen.
struct OpeningSharingSheet: View {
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
                    onSignedIn: { _ in OpeningShare.start(for: profile) },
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
            message(L10n.string(
                "tvos_share_openings_how",
                fallback: "Nuvio looks for openings and endings by their sound in the very file you play, so the Skip button fits it, whichever release it is. Anime series and movies have theirs ready in the database. In ordinary series Nuvio learns the opening from the episodes you watch."
            ), opacity: 0.86)
            message(L10n.string(
                "tvos_share_openings_why",
                fallback: "What it finds it shares when you leave the episode. Whoever plays the same file next has the buttons right from the start. A file nobody has shared yet is searched as it plays, and then it's ready for the others too. Please leave this on: the more of us share, the better it works for everyone."
            ), opacity: 0.86)
            message(L10n.string(
                "tvos_share_openings_what",
                fallback: "Public in the database: the show and episode, the file's size, length, languages and hashed name, the times and the fingerprint. Never links or anything about you. Only to find false entries, a random number and your hashed address are kept privately."
            ))
            message(L10n.string(
                "tvos_share_openings_github",
                fallback: "Best with a GitHub account: Nuvio believes those times more. The account's name is then public."
            ))
            HStack(spacing: 18) {
                ProviderLoginGlassButton(
                    title: L10n.string("tvos_share_openings_on", fallback: "Leave It On"), isPrimary: true, focusBinding: $isOnFocused
                ) {
                    OpeningShare.start(for: profile, anonymously: true)
                    dismiss()
                }
                ProviderLoginGlassButton(title: L10n.string("tvos_share_openings_account", fallback: "Use My GitHub Account"), isPrimary: false) {
                    signsIn = true
                }
                ProviderLoginGlassButton(title: L10n.string("tvos_share_openings_off", fallback: "Turn It Off"), isPrimary: false) {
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

/// Asks once, after the player closed, those who never touched the switch in Settings: recognizing by
/// sound is on by default. Only when it has found something, so they know what it is about.
struct OpeningSharingQuestion: ViewModifier {
    let isPlaying: Bool

    @State private var isAsking = false

    func body(content: Content) -> some View {
        content
            .task(id: isPlaying) {
                // The screen behind the player takes the focus first.
                guard !isPlaying, OpeningShare.hasFound, (try? await Task.sleep(for: .seconds(1))) != nil,
                      OpeningShare.shouldAsk(profile: ProfileSettings.activeProfileScope, settings: ProfileSettings.current) else { return }
                ProfileSettings.current.set(true, forKey: SettingsKey.askedToShareOpenings)
                isAsking = true
            }
            .sheet(isPresented: $isAsking) { OpeningSharingSheet() }
    }
}
