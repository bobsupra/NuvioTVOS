import SwiftUI

/// Holds the app while CS3Bridge works for it (the runtime's download, a CloudStream
/// extension's conversion): a full-screen progress, and nothing else meanwhile.
struct CS3BusyGate<Content: View>: View {
    @ObservedObject private var runtime = CS3Runtime.shared
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .disabled(runtime.activity != nil)
            .overlay {
                if let activity = runtime.activity {
                    CS3ProgressScreen(activity: activity)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: runtime.activity != nil)
    }
}

extension View {
    /// The CS3Bridge progress over a full-screen cover or a sheet: the app's own gate sits under
    /// every presented screen, so one that can start a conversion (Plugins, a plugin's test,
    /// the stream picker) carries its own.
    func cs3BusyGate() -> some View {
        CS3BusyGate { self }
    }
}

/// The progress of what CS3Bridge does: a title, a line, a bar and the time it takes.
struct CS3ProgressScreen: View {
    let activity: CS3Runtime.Activity

    var body: some View {
        ZStack {
            Color.black.opacity(0.88).ignoresSafeArea()
            VStack(spacing: 28) {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 64, weight: .regular))
                    .foregroundColor(.white.opacity(0.9))
                Text(activity.title)
                    .font(.system(size: 38, weight: .bold))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                Text(activity.detail)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundColor(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 1000)
                if let progress = activity.progress {
                    ProgressView(value: min(max(progress, 0), 1))
                        .progressViewStyle(.linear)
                        .frame(width: 760)
                } else {
                    ProgressView()
                }
                TimelineView(.periodic(from: activity.startedAt, by: 1)) { context in
                    let seconds = max(0, Int(context.date.timeIntervalSince(activity.startedAt)))
                    Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                        .font(.system(size: 22, weight: .semibold).monospacedDigit())
                        .foregroundColor(.white.opacity(0.55))
                }
                Text(L10n.string(
                    "cs3_progress_footer",
                    fallback: "CloudStream plugins run on this Apple TV. Nuvio waits until this is done."
                ))
                .font(.system(size: 18, weight: .medium))
                .foregroundColor(.white.opacity(0.4))
                if activity.cancellable {
                    // Turning a plugin on: it can be turned off again meanwhile.
                    Button(L10n.string("cs3_preparing_cancel", fallback: "Cancel and Turn Off")) {
                        CS3Runtime.shared.cancelPreparing()
                    }
                    .focused($cancelFocused)
                    .padding(.top, 12)
                }
            }
            .padding(80)
            .focusSection()
        }
        // The app's gate disables everything under it, and a sheet or cover presented from there
        // inherits that: without this its Cancel couldn't take focus.
        .environment(\.isEnabled, true)
        .defaultFocus($cancelFocused, true)
        .onAppear { focusCancel(activity.cancellable) }
        .onChange(of: activity.cancellable) { _, cancellable in focusCancel(cancellable) }
    }

    /// On the next turn of the run loop: the button has to be in the hierarchy first.
    private func focusCancel(_ cancellable: Bool) {
        guard cancellable else { return }
        DispatchQueue.main.async { cancelFocused = true }
    }

    @FocusState private var cancelFocused: Bool
}

/// The CS3Bridge log (the runtime, the engine, the browser, the extensions).
struct CS3LogSheet: View {
    @SettingsDismiss private var dismiss
    @State private var lines: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(L10n.string("cs3_log_title", fallback: "CloudStream Log"))
                    .font(.system(size: 34, weight: .bold))
                    .phoneSettingsHead(L10n.string("cs3_log_title", fallback: "CloudStream Log"), CS3Runtime.shared.statusText)
                Spacer()
                Button(L10n.string("cs3_log_refresh", fallback: "Refresh")) { reload() }
                    .phoneSettingsAction(L10n.string("cs3_log_refresh", fallback: "Refresh"), act: reload)
                Button(L10n.string("cs3_log_close", fallback: "Close")) { dismiss() }
            }
            Text(CS3Runtime.shared.statusText)
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(.white.opacity(0.6))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 17, weight: .regular, design: .monospaced))
                            .foregroundColor(line.contains("✕") || line.contains("failed") ? Color(red: 1, green: 0.6, blue: 0.55) : .white.opacity(0.85))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusable()
                    }
                }
            }
            .phoneSettingsLog(lines)
        }
        .padding(60)
        .background(Color.black.opacity(0.92).ignoresSafeArea())
        .onAppear(perform: reload)
    }

    private func reload() {
        lines = CS3Log.shared.recent(400).reversed()
    }
}
