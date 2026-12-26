import SwiftUI

/// The QR code that opens `PhoneRemote`'s page on a phone. The one for the demo on the web
/// comes only when asked for, so nobody scans it by mistake.
struct PhoneRemoteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var remote = PhoneRemote.shared
    @State private var showsDemo = false
    @FocusState private var isDone: Bool
    let accentColor: Color

    var body: some View {
        ZStack {
            Color.black.opacity(0.32).ignoresSafeArea()

            VStack(spacing: 24) {
                Text(L10n.string("phone_remote", fallback: "Phone Remote"))
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(.white)

                Text(
                    showsDemo
                        ? L10n.string("phone_remote_sheet_both", fallback: "The large code connects the phone and holds the key to this Apple TV. The small one only opens the demo")
                        : L10n.string("phone_remote_sheet_subtitle", fallback: "Scan the code with the phone's camera on the same Wi-Fi. It holds the key to this Apple TV, so show it only to those who may control it")
                )
                .font(.system(size: 22))
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 720)
                .fixedSize(horizontal: false, vertical: true)

                if let address = remote.address {
                    HStack(alignment: .top, spacing: 72) {
                        // Larger than the other one: it holds a key too, so its squares are small.
                        code(address, side: 340, title: showsDemo ? L10n.string("phone_remote_connect", fallback: "Connect") : nil) {
                            Label(
                                remote.isConnected
                                    ? L10n.string("phone_remote_connected", fallback: "Phone connected")
                                    : L10n.string("phone_remote_waiting", fallback: "Waiting for your phone"),
                                systemImage: remote.isConnected ? "checkmark.circle.fill" : "iphone"
                            )
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.white)
                        }
                        if showsDemo {
                            code(PhoneRemote.demo, side: 220, title: L10n.string("phone_remote_demo", fallback: "Demo")) {
                                Text(L10n.string(
                                    "phone_remote_demo_subtitle",
                                    fallback: "On the web, with a made-up TV. Try the looks and take your settings over with a code"
                                ))
                                .font(.system(size: 20))
                                .foregroundStyle(.white.opacity(0.75))
                                .multilineTextAlignment(.center)
                                .frame(width: 320)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                } else {
                    Text(L10n.string("phone_remote_no_network", fallback: "This Apple TV has no local network. Check Wi-Fi or Ethernet"))
                        .font(.system(size: 22))
                        .foregroundStyle(.white.opacity(0.9))
                }

                SettingsToggleRow(
                    title: L10n.string("phone_remote_show_demo", fallback: "Show Demo"),
                    subtitle: L10n.string("phone_remote_show_demo_subtitle", fallback: "A second code, for trying the remote out on the web"),
                    isOn: $showsDemo,
                    accentColor: accentColor
                )
                .frame(maxWidth: 720)

                Button(L10n.string("common_done", fallback: "Done")) { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .tint(accentColor)
                    .focused($isDone)
            }
            .padding(.horizontal, 56)
            .padding(.vertical, 40)
            .frame(maxWidth: 1040)
            .modifier(LiquidGlassSurface(cornerRadius: AppPanelStyle.outerCornerRadius, prominent: true))
            .shadow(color: .black.opacity(0.42), radius: 36, y: 18)
            .padding(48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .defaultFocus($isDone, true)
        .onAppear { remote.refresh() }
    }

    private func code(_ address: String, side: CGFloat, title: String?, @ViewBuilder below: () -> some View) -> some View {
        VStack(spacing: 18) {
            if let title {
                Text(title)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
            }
            if let image = SettingsQRCode.image(for: address) {
                Image(decorative: image, scale: 1, orientation: .up)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: side, height: side)
                    .padding(20)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            below()
        }
    }
}
