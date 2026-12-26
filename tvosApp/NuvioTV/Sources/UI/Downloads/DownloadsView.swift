import SwiftUI

/// The films and episodes downloaded to the Apple TV, and the ones on their way.
struct DownloadsView: View {
    let onPlay: (DownloadItem) -> Void

    @ObservedObject private var manager = DownloadManager.shared
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    /// The download whose choices are shown.
    @State private var asked: DownloadItem?
    @State private var free: Int64 = 0
    @State private var editsNAS = false
    @State private var picksLimit = false
    @FocusState private var focused: String?
    /// The screen is built again after the player, and the focus goes back to what was played.
    private static var lastPlayed: String?

    private var firstFocus: String? {
        manager.items.contains { $0.id == Self.lastPlayed } ? Self.lastPlayed : manager.items.first?.id
    }

    private var used: Int64 { DownloadFiles.used(by: manager.items) }

    var body: some View {
        ZStack(alignment: .top) {
            Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 28) {
                header
                if manager.items.isEmpty { empty } else { list }
            }
            .padding(.horizontal, 40)
            .padding(.top, 20)
        }
        .toolbar(.hidden, for: .navigationBar)
        .defaultFocus($focused, firstFocus, priority: .userInitiated)
        .onAppear {
            manager.checkFiles()
            free = DownloadFiles.free()
        }
        .fullScreenCover(isPresented: $editsNAS) { NASFolderSheet() }
        .confirmationDialog(
            L10n.string("downloads_limit_title", fallback: "Download Speed Limit"), isPresented: $picksLimit, titleVisibility: .visible
        ) {
            ForEach(DownloadManager.speedLimits, id: \.self) { limit in
                Button { manager.speedLimit = limit } label: {
                    Text((limit == manager.speedLimit ? "✓ " : "") + DownloadText.limit(limit))
                }
            }
        } message: {
            Text(L10n.string(
                "downloads_limit_text",
                fallback: "All downloads share it. Set it lower than your line, so that streaming and other devices have enough. P2P, recordings and what is sent to a NAS are not limited."
            ))
        }
        .onChange(of: manager.items.map(\.state)) { _, _ in free = DownloadFiles.free() }
        // While something comes, now and then is enough.
        .onChange(of: used / 50_000_000) { _, _ in free = DownloadFiles.free() }
        .confirmationDialog(asked?.meta.name ?? "", isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }), titleVisibility: .visible, presenting: asked) { item in
            // As it is now: the download can end while this is open.
            let current = manager.items.first { $0.id == item.id } ?? item
            DownloadChoices(item: current, onPlay: play)
            if current.isMoving || current.state == .planned {
                Button(L10n.string("downloads_keep", fallback: "Continue"), role: .cancel) {}
            }
        } message: { item in
            if let problem = item.problem { Text(problem) }
        }
    }

    private func play(_ item: DownloadItem) {
        Self.lastPlayed = item.id
        onPlay(item)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 30) {
            VStack(alignment: .leading, spacing: 6) {
                Text(TVTab.downloads.title)
                    .font(.appFont(size: 46, weight: .bold))
                    .foregroundColor(.white)
                Text(L10n.format("downloads_space", fallback: "%1$@ downloaded · %2$@ free", DownloadText.size(used), DownloadText.size(free)))
                    .font(.appFont(size: 24, weight: .medium))
                    .foregroundColor(.white.opacity(0.6))
            }
            Spacer(minLength: 0)
            DownloadRowButton(focus: $focused, id: "nas") {
                editsNAS = true
            } content: {
                HStack(spacing: 14) {
                    Image(systemName: "externaldrive")
                    Text(manager.nas?.title ?? "NAS")
                    Text(manager.nas == nil ? L10n.string("tvos_common_off", fallback: "Off") : L10n.string("tvos_common_on", fallback: "On"))
                        .foregroundColor(.white.opacity(0.6))
                }
                .font(.appFont(size: 24, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 28)
                .padding(.vertical, 18)
            }
            DownloadRowButton(focus: $focused, id: "limit") {
                picksLimit = true
            } content: {
                HStack(spacing: 14) {
                    Image(systemName: "gauge.with.dots.needle.33percent")
                    Text(L10n.string("downloads_limit", fallback: "Speed Limit"))
                    Text(manager.speedLimit == 0 ? L10n.string("tvos_common_off", fallback: "Off") : DownloadText.speed(Double(manager.speedLimit)))
                        .foregroundColor(.white.opacity(0.6))
                }
                .font(.appFont(size: 24, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 28)
                .padding(.vertical, 18)
            }
            DownloadRowButton(focus: $focused, id: "corner") {
                manager.showsCorner.toggle()
            } content: {
                HStack(spacing: 14) {
                    Image(systemName: manager.showsCorner ? "checkmark.circle.fill" : "circle")
                    Text(L10n.string("downloads_corner", fallback: "Show progress in the corner"))
                    Text(manager.showsCorner ? L10n.string("tvos_common_on", fallback: "On") : L10n.string("tvos_common_off", fallback: "Off"))
                        .foregroundColor(.white.opacity(0.6))
                }
                .font(.appFont(size: 24, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 28)
                .padding(.vertical, 18)
            }
        }
        .focusSection()
    }

    private var empty: some View {
        VStack(spacing: 22) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 80, weight: .light))
                .foregroundColor(.white.opacity(0.5))
            Text(L10n.string("downloads_empty_title", fallback: "Nothing downloaded yet"))
                .font(.appFont(size: 34, weight: .semibold))
                .foregroundColor(.white)
            Text(L10n.string(
                "downloads_empty_text",
                fallback: "Hold Select on a source and choose Download. It works with direct links and with torrents your debrid service has ready. The download goes on when you close Nuvio and while the Apple TV sleeps."
            ))
            .font(.appFont(size: 26))
            .foregroundColor(.white.opacity(0.65))
            .multilineTextAlignment(.center)
            .frame(maxWidth: 980)
            Text(L10n.string(
                "downloads_in_app_text",
                fallback: "Usenet and torrents over P2P download at full speed while Nuvio is open. While it is closed or the Apple TV sleeps, they download in parts, whenever tvOS gives Nuvio a moment."
            ))
            .font(.appFont(size: 26))
            .foregroundColor(.white.opacity(0.65))
            .multilineTextAlignment(.center)
            .frame(maxWidth: 980)
            if ProfileSettings.current.bool(forKey: SettingsKey.nativeIPTVEnabled) {
                Text(L10n.string("downloads_empty_recordings", fallback: "To record a TV program, hold Select on it in the TV guide."))
                    .font(.appFont(size: 26))
                    .foregroundColor(.white.opacity(0.65))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 80)
    }

    private var notes: String {
        let storage = L10n.string(
            "downloads_storage_note", fallback: "The Apple TV may delete downloads by itself when it runs out of space and Nuvio is closed."
        )
        guard manager.items.contains(where: { $0.needsNuvio && ($0.state == .downloading || $0.state == .paused) }) else { return storage }
        return L10n.string(
            "downloads_in_app_text",
            fallback: "Usenet and torrents over P2P download at full speed while Nuvio is open. While it is closed or the Apple TV sleeps, they download in parts, whenever tvOS gives Nuvio a moment."
        ) + "\n" + storage
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(manager.items) { item in
                    DownloadRowButton(focus: $focused, id: item.id) {
                        if item.state == .done { play(item) } else { asked = item }
                    } content: {
                        DownloadRow(item: item, speed: manager.speeds[item.id], secondsLeft: manager.secondsLeft(item), holdup: manager.holdups[item.id])
                    }
                    .contextMenu { DownloadChoices(item: item, onPlay: play) }
                }
                Text(notes)
                .font(.appFont(size: 20))
                .foregroundColor(.white.opacity(0.5))
                .padding(.top, 10)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .padding(.bottom, 80)
        }
        .scrollClipDisabledIfAvailable()
        .focusSection()
    }

}

/// What can be done with one download.
private struct DownloadChoices: View {
    let item: DownloadItem
    var onPlay: (DownloadItem) -> Void = { _ in }
    private var manager: DownloadManager { .shared }

    var body: some View {
        switch item.state {
        case .done:
            Button { onPlay(item) } label: { Label(L10n.string("action_play", fallback: "Play"), systemImage: "play.fill") }
            if let nas = manager.nas, !item.isOnNAS {
                Button { manager.send(item.id) } label: {
                    Label(L10n.format("nas_send", fallback: "Save to %@", nas.title), systemImage: "externaldrive.badge.plus")
                }
            }
            Button(role: .destructive) { manager.remove(item.id) } label: {
                Label(
                    item.file == nil ? L10n.string("downloads_forget", fallback: "Remove from List") : L10n.string("downloads_delete", fallback: "Delete Download"),
                    systemImage: "trash"
                )
            }
        case .sending:
            Button { manager.stopSending(item.id) } label: {
                Label(L10n.string("nas_stop", fallback: "Stop and Keep It Here"), systemImage: "xmark.circle")
            }
        case .downloading, .paused:
            if item.canPause {
                Button { manager.pause(item.id) } label: { Label(L10n.string("downloads_pause", fallback: "Pause"), systemImage: "pause.circle") }
            } else if item.state == .paused {
                Button { manager.retry(item.id) } label: { Label(L10n.string("downloads_resume", fallback: "Resume"), systemImage: "arrow.down.circle") }
            } else if item.isLiveRecording {
                Button { manager.endRecording(item.id) } label: {
                    Label(L10n.string("recording_keep", fallback: "Stop and Keep What Is Recorded"), systemImage: "stop.circle")
                }
            }
            Button(role: .destructive) { manager.remove(item.id) } label: {
                Label(L10n.string("downloads_stop", fallback: "Stop and Delete"), systemImage: "xmark.circle")
            }
        case .planned:
            Button(role: .destructive) { manager.remove(item.id) } label: {
                Label(L10n.string("recording_cancel", fallback: "Don't Record"), systemImage: "xmark.circle")
            }
        case .failed, .removed:
            if item.canRetry {
                Button { manager.retry(item.id) } label: {
                    Label(L10n.string("calendar_retry", fallback: "Try again"), systemImage: "arrow.clockwise")
                }
            }
            Button(role: .destructive) { manager.remove(item.id) } label: {
                Label(L10n.string("downloads_forget", fallback: "Remove from List"), systemImage: "trash")
            }
        }
    }
}

/// What a title's list of sources offers for the file that is here already.
struct DownloadedSourceChoices: View {
    let source: NuvioStream
    let onPlay: () -> Void

    var body: some View {
        if let item = DownloadManager.shared.item(of: source) {
            DownloadChoices(item: item) { _ in onPlay() }
        }
        Section {
            Button { NotificationCenter.default.post(name: DownloadManager.openScreen, object: nil) } label: {
                Label(L10n.string("downloads_open", fallback: "Open Downloads"), systemImage: "list.bullet")
            }
        }
    }
}

/// The app's focus look (outline, slight growth) around any content.
private struct DownloadRowButton<Content: View>: View {
    let focus: FocusState<String?>.Binding
    let id: String
    let action: () -> Void
    @ViewBuilder let content: Content
    private var isFocused: Bool { focus.wrappedValue == id }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        Button(action: action) {
            content
                .background(shape.fill(Color.white.opacity(isFocused ? 0.18 : 0.06)))
                .overlay(shape.stroke(isFocused ? AppFocusOutline.color : .clear, lineWidth: isFocused ? AppFocusOutline.width : 0))
                .scaleEffect(isFocused ? 1.01 : 1)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused(focus, equals: id)
        .focusEffectDisabledIfAvailable()
        .contentShape(.contextMenuPreview, shape)
        .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

private struct DownloadRow: View {
    let item: DownloadItem
    let speed: Double?
    let secondsLeft: Double?
    /// Why it stands still.
    let holdup: String?

    var body: some View {
        HStack(spacing: 26) {
            picture
                .frame(width: 214, height: 120)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 14) {
                    Text(item.meta.name)
                        .font(.appFont(size: 28, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if item.recording != nil {
                        badge("IPTV", systemImage: "tv")
                    } else if item.needsNuvio, item.state == .downloading || item.state == .paused {
                        if item.inAppKind == nil {
                            badge(L10n.string("downloads_while_open", fallback: "While Nuvio is open"), systemImage: "eye")
                        } else {
                            badge(L10n.string("downloads_in_parts", fallback: "In parts while asleep"), systemImage: "moon.zzz")
                        }
                    }
                }
                if !line.isEmpty {
                    Text(line)
                        .font(.appFont(size: 22, weight: .medium))
                        .foregroundColor(.white.opacity(0.8))
                        .lineLimit(1)
                }
                Text(details)
                    .font(.appFont(size: 21))
                    .monospacedDigit()
                    .foregroundColor(item.problem != nil ? .orange : .white.opacity(0.6))
                    .lineLimit(1)
                if item.isMoving || item.state == .paused {
                    DownloadBar(fraction: item.fraction).frame(height: 8).padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
                .frame(width: 60)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func badge(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.appFont(size: 18, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color(red: 0.45, green: 0.20, blue: 0.65)))
            .fixedSize()
    }

    @ViewBuilder
    private var picture: some View {
        if item.recording != nil {
            // The channel's logo, whole.
            ZStack {
                Color.white.opacity(0.08)
                if let logo = item.meta.posterUrl.flatMap(URL.init(string:)) {
                    IPTVChannelLogoImage(url: logo, maxPixelSize: 400) { channelSymbol }.padding(16)
                } else {
                    channelSymbol
                }
            }
        } else {
            CachedPosterArtwork(
                urlString: item.episode?.thumbnail ?? item.meta.backdropUrl, fallbackURLString: item.meta.posterUrl,
                width: 214, height: 120, placeholder: { Color.white.opacity(0.08) }
            )
        }
    }

    private var channelSymbol: some View {
        Image(systemName: "tv").font(.system(size: 44, weight: .light)).foregroundColor(.white.opacity(0.5))
    }

    /// The episode, or when a programme is on.
    private var line: String {
        guard let recording = item.recording else { return item.episodeLine }
        return (recording.start..<recording.end).formatted(.interval.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    private var symbol: String {
        switch item.state {
        case .planned: return "clock"
        case .paused: return "pause.circle"
        case .downloading where item.isLiveRecording: return "record.circle"
        case .downloading: return "arrow.down.circle"
        case .sending: return "arrow.up.circle"
        case .done: return "play.circle.fill"
        case .failed, .removed: return "exclamationmark.triangle"
        }
    }

    private var details: String {
        switch item.state {
        case .done:
            if let problem = item.problem { return problem }
            return [item.isOnNAS ? DownloadManager.shared.nas?.title ?? "NAS" : nil, item.source, DownloadText.size(item.received), item.filename]
                .compactMap { $0 }.joined(separator: "  ·  ")
        case .sending:
            // tvOS lets what is sent on in the background wait a minute or more.
            guard item.moved > 0 else {
                return L10n.format("nas_waiting", fallback: "Waiting to be saved to %@…", DownloadManager.shared.nas?.title ?? "NAS")
            }
            return [
                L10n.format("nas_sending", fallback: "Saving to %@", DownloadManager.shared.nas?.title ?? "NAS"), item.fraction.map(DownloadText.percent),
                speed.map(DownloadText.speed), secondsLeft.flatMap(DownloadText.left)
            ].compactMap { $0 }.joined(separator: "  ·  ")
        case .failed, .removed:
            return item.problem ?? ""
        case .paused:
            return [
                L10n.string("downloads_paused", fallback: "Paused"), item.fraction.map(DownloadText.percent),
                item.total > 0 ? L10n.format("downloads_of", fallback: "%1$@ of %2$@", DownloadText.size(item.received), DownloadText.size(item.total)) : nil
            ].compactMap { $0 }.joined(separator: "  ·  ")
        case .planned:
            if let problem = item.problem { return [problem, L10n.string("recording_again", fallback: "Trying again")].joined(separator: "  ·  ") }
            guard let recording = item.recording, recording.begin > Date() else { return L10n.string("downloads_waiting", fallback: "Waiting for the server…") }
            return recording.isLive
                ? L10n.string("recording_waits_live", fallback: "Will be recorded while it is on")
                : L10n.string("recording_waits_archive", fallback: "Comes from the channel's archive once it is over")
        case .downloading where item.isLiveRecording:
            if let problem = item.problem { return [problem, L10n.string("recording_again", fallback: "Trying again")].joined(separator: "  ·  ") }
            let end = (item.recording?.finish ?? Date()).formatted(date: .omitted, time: .shortened)
            return [L10n.format("recording_until", fallback: "Recording until %@", end), DownloadText.size(item.received)].joined(separator: "  ·  ")
        case .downloading:
            if let holdup { return [item.fraction.map(DownloadText.percent), holdup].compactMap { $0 }.joined(separator: "  ·  ") }
            guard item.received > 0 else {
                return item.inAppKind == .torrent
                    ? L10n.string("downloads_waiting_peers", fallback: "Looking for people who share it…")
                    : L10n.string("downloads_waiting", fallback: "Waiting for the server…")
            }
            var parts = [item.fraction.map(DownloadText.percent)]
            parts.append(item.total > 0
                ? L10n.format("downloads_of", fallback: "%1$@ of %2$@", DownloadText.size(item.received), DownloadText.size(item.total))
                : DownloadText.size(item.received))
            parts.append(speed.map(DownloadText.speed))
            parts.append(secondsLeft.flatMap(DownloadText.left))
            return parts.compactMap { $0 }.joined(separator: "  ·  ")
        }
    }
}

private struct DownloadBar: View {
    let fraction: Double?

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(Color.white.opacity(0.18))
            Capsule().fill(Color.white).frame(width: max(8, proxy.size.width * (fraction ?? 0)))
        }
    }
}

/// For the app's root: opens the Downloads screen from the corner, and asks before "stop the downloads".
struct DownloadsOpening: ViewModifier {
    let openURL: (URL) -> Void
    @ObservedObject private var manager = DownloadManager.shared

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: DownloadManager.openScreen).receive(on: RunLoop.main)) { _ in
                if let url = URL(string: "nuvio://downloads") { openURL(url) }
            }
            .confirmationDialog(
                L10n.format("downloads_ask_stop", fallback: "Stop downloading %@?", DownloadManager.name(manager.stoppable)),
                isPresented: $manager.asksToStop, titleVisibility: .visible
            ) {
                Button(L10n.string("downloads_stop", fallback: "Stop and Delete"), role: .destructive) { manager.stoppable.forEach { manager.remove($0.id) } }
                if manager.stoppable.contains(where: \.canPause) {
                    Button(L10n.string("downloads_pause", fallback: "Pause")) { manager.pauseAll() }
                    Button(L10n.string("downloads_keep", fallback: "Continue"), role: .cancel) {}
                } else {
                    // "Continue" would sound like going on with what is paused.
                    Button(L10n.string("action_cancel", fallback: "Cancel"), role: .cancel) {}
                }
            } message: {
                Text(L10n.string("downloads_ask_stop_text", fallback: "What is here so far will be deleted."))
            }
    }
}

/// All running downloads in the top right corner (Downloads, Show progress in the corner), and
/// for a moment what a download has to say, which comes with the setting off too.
struct DownloadCorner: View {
    /// On the Downloads screen there is nothing to open.
    var opensScreen = true
    /// Among the tabs, the tab bar keeps its part of the top row. The sidebar opens with Left or Back too.
    var isOnTabs = false
    /// For screens that take a focus they lost back.
    static var hasFocus = false
    @ObservedObject private var manager = DownloadManager.shared

    var body: some View {
        // One row: a second one would cover the source list's filters.
        HStack(spacing: 14) {
            Spacer(minLength: 0)
            if let note = manager.note {
                Text(note)
                    .font(.appFont(size: 22, weight: .semibold))
                    .lineLimit(1)
                    .modifier(DownloadPill(isFocused: false))
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            let shown = manager.active + manager.paused
            if manager.showsCorner, !shown.isEmpty {
                DownloadCornerMenu(items: shown, opensScreen: opensScreen).equatable().fixedSize()
            }
        }
        .containerRelativeFrame(.horizontal) { [reach] width, _ in width * reach - 44 }
        .focusSection()
        .padding(.top, 30)
        .padding(.trailing, 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.2), value: manager.note)
    }

    /// How much of the top row, from the right, leads up to it.
    private var reach: Double {
        isOnTabs && ProfileSettings.current.bool(forKey: SettingsKey.useTopNavigation) ? 0.5 : 1
    }
}

/// The same in the player, only to look at, while the video stands still.
struct PausedDownloads: View {
    let isPaused: Bool
    @AppStorage(SettingsKey.playerShowDownloads) private var isOn = true
    @AppStorage(SettingsKey.playerShowCurrentTime) private var showsTime = true
    @AppStorage(SettingsKey.playerShowFinishTime) private var showsFinishTime = true
    @ObservedObject private var manager = DownloadManager.shared

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
            if isPaused, isOn, !(manager.active + manager.paused).isEmpty {
                DownloadCornerProgress(isFocused: false).transition(.opacity)
            }
        }
        // Below the clock and "Ends at".
        .padding(.top, showsTime || showsFinishTime ? 136 : 50)
        .padding(.trailing, 60)
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.2), value: isPaused)
    }
}

/// The progress as a button with a menu. Drawn again only when a download comes, goes or stops: a
/// new menu with each step of the progress would close the open one.
private struct DownloadCornerMenu: View, Equatable {
    let items: [DownloadItem]
    let opensScreen: Bool
    @FocusState private var isFocused: Bool
    /// Back leaves the corner for the screen below it, instead of leaving Nuvio.
    @State private var isLeaving = false

    static func == (lhs: DownloadCornerMenu, rhs: DownloadCornerMenu) -> Bool {
        lhs.opensScreen == rhs.opensScreen && lhs.items.map(\.id) == rhs.items.map(\.id) && lhs.items.map(\.state) == rhs.items.map(\.state)
    }

    var body: some View {
        // Only a button that is gone lets go of the focus.
        if isLeaving { DownloadCornerProgress(isFocused: false) } else { menu }
    }

    private var menu: some View {
        Menu {
            if items.count == 1, let item = items.first {
                Section(item.meta.name) { DownloadChoices(item: item) }
            } else {
                if items.contains(where: \.canPause) {
                    Button { DownloadManager.shared.pauseAll() } label: { Label(L10n.string("downloads_pause_all", fallback: "Pause All"), systemImage: "pause.circle") }
                }
                if items.contains(where: { $0.state == .paused }) {
                    Button { DownloadManager.shared.resumeAll() } label: { Label(L10n.string("downloads_resume_all", fallback: "Resume All"), systemImage: "arrow.down.circle") }
                }
                Section {
                    ForEach(items) { item in
                        Menu(item.episode == nil ? item.meta.name : "\(item.meta.name)  \(item.episodeLine)") { DownloadChoices(item: item) }
                    }
                }
            }
            if opensScreen {
                Section {
                    Button { NotificationCenter.default.post(name: DownloadManager.openScreen, object: nil) } label: {
                        Label(L10n.string("downloads_open", fallback: "Open Downloads"), systemImage: "list.bullet")
                    }
                }
            }
        } label: {
            DownloadCornerProgress(isFocused: isFocused)
        }
        .menuStyle(.borderlessButton)
        .nuvioFocusEffectDisabledIfAvailable()
        .focused($isFocused)
        .scaleEffect(isFocused ? 1.08 : 1)
        .animation(.easeOut(duration: 0.15), value: isFocused)
        .onChange(of: isFocused) { _, isFocused in DownloadCorner.hasFocus = isFocused }
        .onDisappear { DownloadCorner.hasFocus = false }
        .onExitCommand {
            isLeaving = true
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                isLeaving = false
            }
        }
    }
}

private struct DownloadCornerProgress: View {
    let isFocused: Bool
    @ObservedObject private var manager = DownloadManager.shared

    var body: some View {
        let color: Color = isFocused ? .black : .white
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(color.opacity(0.25), lineWidth: 4)
                Circle()
                    .trim(from: 0, to: manager.overallFraction ?? 0)
                    .stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: icon).font(.system(size: 13, weight: .bold))
            }
            .frame(width: 32, height: 32)
            Text(text).font(.appFont(size: 22, weight: .semibold)).monospacedDigit()
        }
        .modifier(DownloadPill(isFocused: isFocused))
    }

    private var icon: String {
        if manager.active.isEmpty { return "pause.fill" }
        if manager.active.allSatisfy(\.isLiveRecording) { return "record.circle" }
        return manager.active.allSatisfy { $0.state == .sending } ? "arrow.up" : "arrow.down"
    }

    private var text: String {
        if manager.active.isEmpty {
            return [L10n.string("downloads_paused", fallback: "Paused"), manager.overallFraction.map(DownloadText.percent)]
                .compactMap { $0 }.joined(separator: "  ·  ")
        }
        if manager.active.allSatisfy(\.isLiveRecording) {
            let recording = L10n.string("recording_mark", fallback: "Recording")
            return manager.active.count > 1 ? "\(manager.active.count)×  ·  \(recording)" : recording
        }
        var parts = [manager.overallFraction.map(DownloadText.percent)]
        if manager.active.count > 1 { parts.insert("\(manager.active.count)×", at: 0) }
        if manager.overallSpeed > 0 { parts.append(DownloadText.speed(manager.overallSpeed)) }
        let shown = parts.compactMap { $0 }
        return shown.isEmpty ? L10n.string("downloads_waiting", fallback: "Waiting for the server…") : shown.joined(separator: "  ·  ")
    }
}

/// As the system's buttons: white with the focus.
private struct DownloadPill: ViewModifier {
    let isFocused: Bool

    func body(content: Content) -> some View {
        content
            .foregroundColor(isFocused ? .black : .white)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background(Capsule().fill(isFocused ? Color.white : Color.black.opacity(0.75)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(isFocused ? 0 : 0.18), lineWidth: 1))
            .shadow(color: .black.opacity(isFocused ? 0.45 : 0), radius: 16, y: 8)
            .contentShape(Capsule())
    }
}

enum DownloadText {
    static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file, allowedUnits: [.mb, .gb])) }
    static func speed(_ bytes: Double) -> String { size(Int64(bytes)) + "/s" }
    static func limit(_ bytes: Int64) -> String {
        bytes == 0 ? L10n.string("downloads_no_limit", fallback: "No Limit") : "\(speed(Double(bytes)))  (\(bytes / 125_000) Mbit/s)"
    }
    static func percent(_ fraction: Double) -> String { "\(Int(fraction * 100)) %" }

    static func left(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds < 48 * 3600 else { return nil }
        let time = Duration.seconds(max(60, seconds)).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
        return L10n.format("downloads_left", fallback: "%@ left", time)
    }
}
