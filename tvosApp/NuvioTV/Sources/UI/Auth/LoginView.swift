//
//  LoginView.swift
//  NuvioTV
//
//  Full-screen login gate shown before profile selection. Offers QR (TV) login
//  and email/password sign-in, plus "Continue without account". Ported from the
//  Android AuthQrSignInScreen / AuthSignInScreen.
//

import SwiftUI

struct LoginView: View {
    @ObservedObject var auth: AuthManager
    let onContinue: () -> Void

    enum Method: String, CaseIterable, Identifiable {
        case qr = "QR Code"
        case email = "Email"
        var id: String { rawValue }

        var localizedTitle: String {
            switch self {
            case .qr: return L10n.string("auth_method_qr", fallback: "QR Code")
            case .email: return L10n.string("auth_method_email", fallback: "Email")
            }
        }
    }

    @State private var method: Method = .qr
    @State private var email = ""
    @State private var password = ""
    @State private var isSignUp = false
    @State private var didTriggerContinue = false
    @State private var showingServerOptions = false
    @State private var backendInput = ""
    @State private var trustServer = false

    var body: some View {
        ZStack {
            Color.tvBackground.ignoresSafeArea()

            HStack(alignment: .center, spacing: 64) {
                leftPane
                    .frame(maxWidth: .infinity, alignment: .leading)
                rightPane
                    .frame(width: 760)
            }
            .padding(.horizontal, 120)
            .padding(.vertical, 80)
        }
        .onAppear {
            if auth.isAuthenticated {
                triggerContinue()
                return
            }
            selectSupportedMethod(startQR: true)
        }
        .onDisappear { auth.stopQrLogin() }
        .onChange(of: method) { _, newMethod in
            auth.errorMessage = nil
            if newMethod == .qr && auth.serverCapabilities.tvLogin {
                auth.startQrLogin()
            } else {
                auth.stopQrLogin()
            }
        }
        .onChange(of: auth.authState) { _, state in
            if state.isAuthenticated { triggerContinue(delay: 0.9) }
        }
        .onChange(of: auth.serverCapabilities) { _, _ in
            selectSupportedMethod(startQR: true)
        }
    }

    private func selectSupportedMethod(startQR: Bool) {
        if method == .qr && auth.serverCapabilities.tvLogin {
            if startQR { auth.startQrLogin() }
        } else if auth.serverCapabilities.tvLogin {
            method = .qr
        } else if auth.serverCapabilities.emailPasswordAuth {
            method = .email
        }
    }

    private func triggerContinue(delay: Double = 0) {
        guard !didTriggerContinue else { return }
        didTriggerContinue = true
        auth.stopQrLogin()
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { onContinue() }
        } else {
            onContinue()
        }
    }

    // MARK: - Left pane (branding)

    private var leftPane: some View {
        VStack(alignment: .leading, spacing: 22) {
            Image("BrandWordmark")
                .resizable()
                .scaledToFit()
                .frame(width: 300)

            Text(auth.isAuthenticated
                 ? L10n.string("auth_signed_in", fallback: "You're signed in")
                 : L10n.string("auth_sign_in_nuvio", fallback: "Sign in to Nuvio"))
                .font(.system(size: 40, weight: .bold))
                .foregroundColor(.white)

            Text(auth.isAuthenticated
                 ? L10n.string(
                     "auth_signed_in_description",
                     fallback: "Your account is connected on this TV. Your library, addons and progress will sync."
                 )
                 : L10n.string(
                     "auth_sign_in_description",
                     fallback: "Scan a QR code with your phone or sign in with your email to sync your library, addons and watch progress."
                 ))
                .font(.system(size: 24, weight: .regular))
                .foregroundColor(.white.opacity(0.6))
                .frame(maxWidth: 560, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            if let email = auth.currentEmail, !email.isEmpty {
                Text(email)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(Color(red: 0.49, green: 1.0, blue: 0.61))
                    .padding(.top, 8)
            }
        }
    }

    // MARK: - Right pane (login card)

    private var rightPane: some View {
        VStack(alignment: .center, spacing: 24) {
            if !auth.isAuthenticated {
                methodToggle
            }

            serverOptions

            if auth.isAuthenticated {
                connectedContent
            } else if method == .qr {
                qrContent
            } else {
                emailContent
            }

            if let error = auth.errorMessage, !error.isEmpty {
                statusPill(error, isError: true)
            }

            if !auth.isBackendConfigured {
                statusPill(L10n.string("auth_no_account_server", fallback: "No account server is configured."), isError: false)
            }

            Divider().background(Color.white.opacity(0.1)).padding(.vertical, 4)

            LoginButton(title: L10n.string("auth_continue_without_account", fallback: "Continue without account"), systemImage: "arrow.right") {
                auth.skipLogin()
                triggerContinue()
            }
        }
        .padding(40)
        .loginGlassPanel()
    }

    private var methodToggle: some View {
        HStack(spacing: 12) {
            ForEach(Method.allCases.filter { $0 == .qr ? auth.serverCapabilities.tvLogin : auth.serverCapabilities.emailPasswordAuth }) { m in
                MethodTab(title: m.localizedTitle, isSelected: method == m) {
                    if method != m { method = m }
                }
            }
        }
    }

    private var serverOptions: some View {
        VStack(spacing: 12) {
            LoginButton(
                title: showingServerOptions
                    ? L10n.string("auth_hide_server_options", fallback: "Hide Server Options")
                    : L10n.string("auth_use_self_hosted_server", fallback: "Use a Self-Hosted Server"),
                systemImage: "server.rack"
            ) {
                showingServerOptions.toggle()
                if showingServerOptions { backendInput = AuthConfig.apiBaseURL == AuthConfig.officialAPIBaseURL ? "" : AuthConfig.apiBaseURL }
            }
            if showingServerOptions {
                LoginGlassField(
                    placeholder: L10n.string("auth_backend_url", fallback: "Backend URL"),
                    text: $backendInput,
                    keyboardType: .URL
                )
                    .onChange(of: backendInput) { _, _ in
                        auth.clearDiscoveredServer()
                        trustServer = false
                    }
                LoginButton(
                    title: auth.isDiscoveringServer
                        ? L10n.string("auth_checking_server", fallback: "Checking Server…")
                        : L10n.string("auth_check_server", fallback: "Check Server"),
                    systemImage: "checkmark.shield",
                    disabled: auth.isDiscoveringServer || backendInput.isEmpty
                ) {
                    trustServer = false
                    auth.clearDiscoveredServer()
                    Task { await auth.discoverCustomServer(input: backendInput) }
                }
                if let discovered = auth.discoveredServer {
                    Text(L10n.format(
                        "auth_found_server",
                        fallback: "Found %@",
                        discovered.configuration.backendURL
                    ))
                        .font(.system(size: 18, weight: .semibold)).foregroundColor(.white)
                    let methods = [
                        discovered.configuration.capabilities.emailPasswordAuth
                            ? L10n.string("auth_method_email", fallback: "Email")
                            : nil,
                        discovered.configuration.capabilities.tvLogin
                            ? L10n.string("auth_method_qr", fallback: "QR")
                            : nil
                    ]
                    .compactMap { $0 }
                    .joined(separator: " ")
                    Text(L10n.format("auth_sign_in_methods", fallback: "Sign-in: %@", methods))
                        .font(.system(size: 17)).foregroundColor(.white.opacity(0.7))
                    ForEach(discovered.securityWarnings, id: \.self) { warning in
                        Text(warning).font(.system(size: 16)).foregroundColor(.orange).multilineTextAlignment(.center)
                    }
                    Toggle(
                        L10n.string("auth_trust_server", fallback: "I trust this server"),
                        isOn: $trustServer
                    )
                        .foregroundColor(.white)
                    LoginButton(
                        title: L10n.string("action_connect", fallback: "Connect"),
                        systemImage: "link",
                        prominent: true,
                        disabled: auth.isDiscoveringServer || !trustServer
                    ) {
                        let configuration = discovered.configuration
                        let selectedMethod: Method = configuration.capabilities.tvLogin ? .qr : .email
                        let shouldStartQR = selectedMethod == .qr && method == .qr
                        guard auth.activateCustomConfiguration(configuration) else { return }
                        showingServerOptions = false
                        trustServer = false
                        method = selectedMethod
                        if shouldStartQR { auth.startQrLogin() }
                    }
                }
                if AuthConfig.isCustom {
                    LoginButton(title: L10n.string("auth_use_official_server", fallback: "Use Official Server"), systemImage: "arrow.uturn.backward") {
                        let shouldStartQR = method == .qr
                        auth.useOfficialServer()
                        method = .qr
                        showingServerOptions = false
                        if shouldStartQR { auth.startQrLogin() }
                    }
                }
            }
        }
    }

    // MARK: QR content

    private var qrContent: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 280, height: 280)

                if let qr = auth.qrImage {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 248, height: 248)
                } else if auth.isBusy {
                    ProgressView()
                        .scaleEffect(1.3)
                        .tint(.black)
                } else {
                    Text(L10n.string("auth_qr_unavailable", fallback: "QR unavailable.\nRefresh to retry."))
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.black.opacity(0.6))
                        .multilineTextAlignment(.center)
                }
            }

            if let link = auth.qrManualEntryLink {
                Text(L10n.format("auth_qr_manual_instruction", fallback: "Or go to %@ and enter", link))
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(.white.opacity(0.7))
            }

            if let code = auth.qrDisplayCode {
                Text(L10n.format("auth_qr_code", fallback: "Code: %@", code))
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.white)
            }

            if let expires = auth.qrExpiresAt {
                CountdownText(target: expires)
            }

            if let status = auth.qrStatusMessage, !status.isEmpty, auth.errorMessage == nil {
                Text(status)
                    .font(.system(size: 20))
                    .foregroundColor(.white.opacity(0.66))
                    .multilineTextAlignment(.center)
            }

            LoginButton(title: L10n.string("auth_refresh_qr", fallback: "Refresh QR"), systemImage: "arrow.clockwise", disabled: auth.isBusy) {
                auth.startQrLogin(force: true)
            }
        }
    }

    // MARK: Email content

    private var emailContent: some View {
        VStack(spacing: 16) {
            Text(isSignUp
                 ? L10n.string("auth_create_account_title", fallback: "Create your account")
                 : L10n.string("auth_sign_in_email_title", fallback: "Sign in with email"))
                .font(.system(size: 28, weight: .bold))
                .foregroundColor(.white)

            LoginGlassField(
                placeholder: L10n.string("account_email", fallback: "Email"),
                text: $email,
                keyboardType: .emailAddress,
                textContentType: .emailAddress
            )

            LoginGlassField(
                placeholder: L10n.string("account_password", fallback: "Password"),
                text: $password,
                isSecure: true,
                textContentType: isSignUp ? .newPassword : .password
            )

            LoginButton(
                title: isSignUp
                    ? L10n.string("action_create_account", fallback: "Create Account")
                    : L10n.string("action_sign_in", fallback: "Sign In"),
                systemImage: "envelope.fill",
                prominent: true,
                disabled: auth.isBusy || email.isEmpty || password.isEmpty
            ) {
                Task {
                    if isSignUp {
                        await auth.signUp(email: email, password: password)
                    } else {
                        await auth.signIn(email: email, password: password)
                    }
                }
            }

            LoginLinkButton(
                title: isSignUp
                    ? L10n.string("auth_already_have_account", fallback: "Already have an account? Sign in")
                    : L10n.string("auth_new_to_nuvio", fallback: "New to Nuvio? Create an account")
            ) {
                isSignUp.toggle()
                auth.errorMessage = nil
            }
        }
    }

    // MARK: Connected content

    private var connectedContent: some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 72))
                .foregroundColor(Color(red: 0.49, green: 1.0, blue: 0.61))
            Text(auth.qrStatusMessage ?? L10n.string("auth_signed_in_successfully", fallback: "Signed in successfully"))
                .font(.system(size: 24, weight: .semibold))
                .foregroundColor(.white)
            ProgressView().tint(.white)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    private func statusPill(_ text: String, isError: Bool) -> some View {
        Text(text)
            .font(.system(size: 19, weight: .medium))
            .foregroundColor(isError ? Color(red: 1.0, green: 0.43, blue: 0.43) : .white.opacity(0.7))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background((isError ? Color.red.opacity(0.18) : Color.white.opacity(0.06)))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Components

struct MethodTab: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundColor(isSelected || focused ? .black : .white)
                .padding(.horizontal, 28)
                .frame(height: 52)
                .loginGlassCapsule(highlighted: isSelected || focused)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focused)
        .focusEffectDisabledIfAvailable()
        .scaleEffect(focused ? 1.05 : 1)
        .animation(.easeOut(duration: 0.12), value: focused)
    }
}

struct LoginButton: View {
    let title: String
    var systemImage: String? = nil
    var prominent: Bool = false
    var disabled: Bool = false
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .font(.system(size: 22, weight: .semibold))
            .foregroundColor(foreground)
            .padding(.horizontal, 26)
            .frame(height: 58)
            .frame(maxWidth: .infinity)
            .loginGlassCapsule(highlighted: focused, prominent: prominent)
            .opacity(disabled ? 0.5 : 1)
            .scaleEffect(focused && !disabled ? 1.03 : 1)
        }
        // PosterCardButtonStyle (not .plain): the plain style draws its own
        // white focus platter on tvOS even with focusEffectDisabled().
        .buttonStyle(PosterCardButtonStyle())
        .disabled(disabled)
        .focused($focused)
        .focusEffectDisabledIfAvailable()
        .animation(.easeOut(duration: 0.12), value: focused)
    }

    private var foreground: Color {
        if focused { return .black }
        return prominent ? .black : .white
    }
}

/// Email/password entry styled like the Search bar and Settings fields: a
/// Liquid Glass capsule with a hidden off-screen UITextField driving editing,
/// because a native focused TextField/SecureField on tvOS always paints its
/// own white pill over custom chrome.
struct LoginGlassField: View {
    let placeholder: String
    @Binding var text: String
    var isSecure: Bool = false
    var keyboardType: UIKeyboardType = .default
    var textContentType: UITextContentType? = nil

    @FocusState private var focused: Bool
    @State private var isEditing = false

    var body: some View {
        Button {
            isEditing = true
        } label: {
            ZStack(alignment: .leading) {
                HiddenLoginTextField(
                    text: $text,
                    isEditing: $isEditing,
                    isSecure: isSecure,
                    keyboardType: keyboardType,
                    textContentType: textContentType
                )
                .frame(width: 1, height: 1)
                .offset(x: -4_000)
                .allowsHitTesting(false)

                Text(displayText)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundColor(text.isEmpty ? .white.opacity(0.45) : .white)
                    .lineLimit(1)
                    .padding(.horizontal, 24)
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 58)
            .modifier(GlassCapsule(focused: focused || isEditing))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focused)
        .focusEffectDisabledIfAvailable()
    }

    private var displayText: String {
        guard !text.isEmpty else { return placeholder }
        return isSecure ? String(repeating: "•", count: text.count) : text
    }
}

/// Off-screen UITextField that drives editing for LoginGlassField. Mirrors the
/// Settings tab's private helper: never focusable itself, invisible, and only
/// used to summon the keyboard and receive text.
struct HiddenLoginTextField: UIViewRepresentable {
    @Binding var text: String
    @Binding var isEditing: Bool
    var isSecure: Bool = false
    var keyboardType: UIKeyboardType = .default
    var textContentType: UITextContentType? = nil

    func makeUIView(context: Context) -> HiddenLoginUITextField {
        let textField = HiddenLoginUITextField(frame: .zero)
        textField.delegate = context.coordinator
        textField.backgroundColor = .clear
        textField.textColor = .clear
        textField.tintColor = .clear
        textField.returnKeyType = .done
        textField.keyboardAppearance = .dark
        textField.autocorrectionType = .no
        textField.autocapitalizationType = .none
        textField.isSecureTextEntry = isSecure
        textField.keyboardType = keyboardType
        textField.textContentType = textContentType
        textField.addTarget(
            context.coordinator,
            action: #selector(Coordinator.textDidChange(_:)),
            for: .editingChanged
        )
        return textField
    }

    func updateUIView(_ uiView: HiddenLoginUITextField, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }

        if isEditing && !uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.becomeFirstResponder()
            }
        } else if !isEditing && uiView.isFirstResponder {
            DispatchQueue.main.async {
                if uiView.isFirstResponder {
                    uiView.resignFirstResponder()
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, isEditing: $isEditing)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        private let text: Binding<String>
        private let isEditing: Binding<Bool>

        init(text: Binding<String>, isEditing: Binding<Bool>) {
            self.text = text
            self.isEditing = isEditing
        }

        @objc func textDidChange(_ sender: UITextField) {
            text.wrappedValue = sender.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            isEditing.wrappedValue = false
            textField.resignFirstResponder()
            return true
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            isEditing.wrappedValue = false
        }
    }
}

final class HiddenLoginUITextField: UITextField {
    override var canBecomeFocused: Bool { false }
}

/// Small text-link button (e.g. sign-in/sign-up toggle) with the shared glass
/// capsule focus treatment instead of the system's white platter.
struct LoginLinkButton: View {
    let title: String
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(focused ? .white : .white.opacity(0.7))
                .padding(.horizontal, 24)
                .frame(height: 46)
                .modifier(GlassCapsule(focused: focused))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focused)
        .focusEffectDisabledIfAvailable()
        .scaleEffect(focused ? 1.04 : 1)
        .animation(.easeOut(duration: 0.12), value: focused)
    }
}

/// Live "Expires in mm:ss" countdown.
struct CountdownText: View {
    let target: Date

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 1)) { context in
            let remaining = max(0, Int(target.timeIntervalSince(context.date)))
            Text(L10n.format(
                "auth_expires_in",
                fallback: "Expires in %02d:%02d",
                remaining / 60,
                remaining % 60
            ))
                .font(.system(size: 19))
                .foregroundColor(.white.opacity(0.55))
        }
    }
}

extension View {
    /// Capsule chrome shared by the login/profile buttons and tabs: Liquid
    /// Glass on tvOS 26+, translucent white fill on older versions.
    /// `highlighted` renders the solid-white selected/focused state (pair it
    /// with black text); `prominent` brightens the resting state for the
    /// primary call-to-action. On a glass panel the capsule takes the fills
    /// of older versions, since glass on glass is layered glass.
    func loginGlassCapsule(highlighted: Bool, prominent: Bool = false) -> some View {
        modifier(LoginGlassCapsule(highlighted: highlighted, prominent: prominent))
    }

    /// Liquid Glass panel behind the whole login card, with a material
    /// fallback for tvOS < 26 that keeps the previous translucent look.
    @ViewBuilder
    func loginGlassPanel() -> some View {
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            // The buttons and fields on the panel skip their own glass.
            environment(\.onGlassPanel, true)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        } else {
            background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
        }
    }
}

/// What `loginGlassCapsule` draws.
private struct LoginGlassCapsule: ViewModifier {
    let highlighted: Bool
    let prominent: Bool

    @Environment(\.onGlassPanel) private var onGlassPanel

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass, !onGlassPanel {
            content.glassEffect(
                highlighted
                    ? Glass.regular.tint(.white.opacity(0.92))
                    : prominent ? Glass.regular.tint(.white.opacity(0.75)) : Glass.regular,
                in: Capsule()
            )
        } else {
            content
                .background(
                    highlighted
                        ? Color.white
                        : Color.white.opacity(prominent ? 0.92 : 0.12)
                )
                .clipShape(Capsule())
        }
    }
}

private struct OnGlassPanelKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True for views drawn on a Liquid Glass panel. Apple asks apps not to layer Liquid Glass on
    /// Liquid Glass, so a glass control that reads this draws the look it has on Apple TVs
    /// without Liquid Glass. A panel sets it for its content, only where the panel draws glass.
    var onGlassPanel: Bool {
        get { self[OnGlassPanelKey.self] }
        set { self[OnGlassPanelKey.self] = newValue }
    }
}
