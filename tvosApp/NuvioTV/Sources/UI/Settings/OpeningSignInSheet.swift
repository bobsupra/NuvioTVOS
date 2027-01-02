import SwiftUI

/// Signs in to GitHub with a code on another device, for sharing openings. Says first what others
/// will see, because it can't be taken back.
struct OpeningSignInSheet: View {
    /// With the account's name, once the viewer has entered the code.
    let onSignedIn: (String) -> Void
    /// Instead of closing.
    var onCancel: (() -> Void)?

    @SettingsDismiss private var dismiss
    @State private var code: OpeningGitHub.Code?
    @State private var error: String?
    /// Each one asks for a new code.
    @State private var attempt = 0
    @FocusState private var isCancelFocused: Bool

    var body: some View {
        VStack(spacing: 28) {
            Text(L10n.string("tvos_settings_share_openings_sign_in", fallback: "Sign In to GitHub to Share"))
                .phoneSettingsHead(L10n.string("tvos_settings_share_openings_sign_in", fallback: "Sign In to GitHub to Share"))
                .font(.system(size: 42, weight: .regular))
                .foregroundColor(.white)
            message(L10n.string(
                "tvos_settings_share_openings_public",
                fallback: "What you share is public under the name of your GitHub account, so anyone can see which episodes and movies you sent. Nuvio can do nothing else with your account."
            ))

            if let error {
                Text(error)
                    .phoneSettingsNote(error)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundColor(Color(red: 1.0, green: 0.43, blue: 0.43))
                    .multilineTextAlignment(.center)
            } else if let code {
                if let image = QRCode.image(from: code.page.absoluteString, scale: 10) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 260, height: 260)
                        .padding(16)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
                VStack(spacing: 12) {
                    Text(code.userCode)
                        .phoneSettingsCode(code.userCode, link: code.page.absoluteString)
                        .font(.system(size: 54, weight: .bold, design: .rounded))
                        .tracking(4)
                        .foregroundColor(.white)
                    Text(code.page.absoluteString)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.54))
                }
                HStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text(L10n.string("trakt_waiting_approval", fallback: "Waiting for approval…"))
                        .phoneSettingsNote(L10n.string("trakt_waiting_approval", fallback: "Waiting for approval…"))
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.64))
                }
            } else {
                ProgressView().controlSize(.large).tint(.white).frame(height: 320)
            }

            HStack(spacing: 18) {
                ProviderLoginGlassButton(
                    title: L10n.string("action_cancel", fallback: "Cancel"), isPrimary: false, focusBinding: $isCancelFocused
                ) { onCancel?() ?? dismiss() }
                if error != nil {
                    ProviderLoginGlassButton(title: L10n.string("action_retry", fallback: "Retry"), isPrimary: true) { attempt += 1 }
                }
            }
        }
        .frame(width: 960)
        .padding(.horizontal, 88)
        .padding(.vertical, 56)
        .task(id: attempt) { await signIn() }
        // It can take the place of another view, whose button had the focus: Back needs one to go to.
        .task {
            try? await Task.sleep(for: .milliseconds(100))
            isCancelFocused = true
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 23, weight: .medium))
            .foregroundColor(.white.opacity(0.68))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        .phoneSettingsNote(text)
    }

    private func signIn() async {
        (code, error) = (nil, nil)
        let profile = ProfileSettings.activeProfileScope
        do {
            let new = try await OpeningGitHub.shared.code()
            code = new
            let login = try await OpeningGitHub.shared.signIn(with: new, for: profile)
            onSignedIn(login.userName)
            dismiss()
        } catch {
            // Closing the sheet ends it as well.
            guard !Task.isCancelled else { return }
            switch error as? OpeningGitHub.SignInError {
            case .denied: self.error = L10n.string("tvos_settings_share_openings_denied", fallback: "The sign-in was refused at GitHub.")
            case .expired: self.error = L10n.string("tvos_settings_share_openings_expired", fallback: "The code has expired.")
            default: self.error = L10n.string("tvos_settings_share_openings_no_answer", fallback: "GitHub isn't answering. Try again in a moment.")
            }
        }
    }
}
