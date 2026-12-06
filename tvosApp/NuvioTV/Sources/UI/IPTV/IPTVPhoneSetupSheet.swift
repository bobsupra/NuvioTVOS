import SwiftUI

/// Modal sheet displaying a QR code and local LAN URL so users can paste
/// IPTV playlists, portals, and custom EPG URLs from a phone browser.
struct IPTVPhoneSetupSheet: View {
    @StateObject private var server = IPTVPhoneSetupServer()
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue

    let onSourceImported: (IPTVSource) -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()

            VStack(spacing: 28) {
                Text(L10n.string("iptv_phone_setup_title", fallback: "Add Source from Phone"))
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(.white)

                Text(L10n.string(
                    "iptv_phone_setup_subtitle",
                    fallback: "Scan this QR code with your iPhone camera or open the address on any browser on the same Wi-Fi network."
                ))
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 760)

                switch server.phase {
                case .starting, .stopped:
                    VStack(spacing: 14) {
                        ProgressView()
                            .scaleEffect(1.4)
                        Text(L10n.string("iptv_phone_setup_starting", fallback: "Starting local setup server…"))
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .frame(width: 340, height: 340)

                case .failed(let message):
                    VStack(spacing: 16) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 56, weight: .medium))
                            .foregroundStyle(.orange)
                        Text(message)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.white.opacity(0.82))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 520)
                    }
                    .padding(32)
                    .background(AppPanelStyle.shape().fill(Color.white.opacity(0.06)))

                case .ready(let url):
                    VStack(spacing: 20) {
                        if let qrImage = QRCode.image(from: url.absoluteString, scale: 12) {
                            Image(uiImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 300, height: 300)
                                .padding(18)
                                .background(Color.white, in: AppPanelStyle.shape(AppPanelStyle.compactCornerRadius))
                        }

                        Text(url.absoluteString)
                            .font(.system(size: 22, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color.white.opacity(0.10)))

                        statusBadge
                    }
                }

                Button(action: onClose) {
                    Text(L10n.string("action_close", fallback: "Close"))
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 44)
                        .padding(.vertical, 16)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                        .overlay(IPTVFocusOutline(shape: Capsule()))
                }
                .buttonStyle(PosterCardButtonStyle())
            }
            .padding(48)
        }
        .onAppear { server.start() }
        .onDisappear { server.stop() }
        .onChange(of: server.receivedSource) { _, newSource in
            guard let newSource else { return }
            onSourceImported(newSource)
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        if let received = server.receivedSource {
            Label(
                L10n.format("iptv_phone_setup_received", fallback: "Received %@", received.name),
                systemImage: "checkmark.circle.fill"
            )
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(.green)
        } else if server.lastActivity != nil {
            Label(
                L10n.string("iptv_phone_setup_connected", fallback: "Phone connected — waiting for form submit"),
                systemImage: "iphone.radiowaves.left.and.right"
            )
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(Color(red: 0.72, green: 0.48, blue: 1.0))
        } else {
            Text(L10n.string("iptv_phone_setup_waiting", fallback: "Waiting for connection…"))
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
        }
    }
}
