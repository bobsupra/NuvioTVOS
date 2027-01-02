#if os(tvOS)
import SwiftUI
import UIKit

@MainActor
private final class PlaybackDiagnosticHistoryModel: ObservableObject {
    @Published private(set) var snapshot: PlaybackDiagnosticTimelineStore.Snapshot?
    @Published private(set) var playbackSnapshot: PlaybackDiagnosticSessionSnapshot?
    @Published private(set) var httpErrorCount = 0
    @Published private(set) var logCount = 0
    @Published private(set) var bitstreamLogCount = 0
    @Published private(set) var exportURL: URL?
    @Published private(set) var qrImage: UIImage?
    @Published private(set) var message = ""
    private let server = PlaybackDiagnosticExportServer()
    private var requestID = UUID()

    var hasExportableDiagnostics: Bool {
        if let snapshot, !snapshot.timeline.sessions.isEmpty { return true }
        return playbackSnapshot != nil || httpErrorCount > 0 || logCount > 0 || bitstreamLogCount > 0
    }

    func refresh(preservingMessage: Bool = false) {
        let request = requestID
        playbackSnapshot = PlaybackDiagnosticsSnapshotStore.shared.latestPlayback()
        httpErrorCount = PlaybackDiagnosticsSnapshotStore.shared.httpErrors().count
        logCount = PlaybackDiagnosticLogStore.shared.snapshot().count
        bitstreamLogCount = PlaybackDiagnosticLogStore.shared.bitstreamSnapshot().count
        PlaybackDiagnosticTimelineStore.shared.snapshot { [weak self] snapshot in
            Task { @MainActor in
                guard let self, self.requestID == request else { return }
                self.snapshot = snapshot
                if snapshot.writeFailed {
                    self.message = "Some diagnostics could not be saved on this Apple TV."
                } else if !preservingMessage && self.exportURL == nil {
                    self.message = ""
                }
            }
        }
    }

    func exportHistory() {
        stopExport()
        let request = requestID
        message = "Preparing local download…"
        PlaybackDiagnosticTimelineStore.shared.snapshot { [weak self] snapshot in
            let report = PlaybackDiagnosticsSnapshotStore.shared.makeExportReport(
                timeline: snapshot.timeline.sessions.isEmpty ? nil : snapshot.timeline
            )
            guard let data = report.encoded() else {
                Task { @MainActor in
                    guard let self, self.requestID == request else { return }
                    self.message = "The diagnostic report could not be prepared."
                }
                return
            }
            Task { @MainActor in
                guard let self, self.requestID == request else { return }
                self.server.start(report: data) { [weak self] state in
                    Task { @MainActor in
                        guard let self, self.requestID == request else { return }
                        switch state {
                        case .starting:
                            self.message = "Preparing local download…"
                        case .ready(let url):
                            self.exportURL = url
                            self.qrImage = QRCode.image(from: url.absoluteString)
                            self.message = "Scan with a phone on the same trusted local network. This link expires in five minutes."
                        case .failed:
                            self.exportURL = nil
                            self.qrImage = nil
                            self.message = "Local download could not start. Check the Apple TV network connection and try again."
                        case .stopped:
                            self.exportURL = nil
                            self.qrImage = nil
                            self.message = "Local download has stopped."
                        }
                    }
                }
            }
        }
    }

    func stopExport() {
        requestID = UUID()
        server.stop()
        exportURL = nil
        qrImage = nil
        message = "Local download has stopped."
    }

    func clearHistory() {
        stopExport()
        let request = requestID
        PlaybackDiagnosticsSnapshotStore.shared.clear()
        PlaybackDiagnosticLogStore.shared.clear()
        PlaybackDiagnosticTimelineStore.shared.removeAll { [weak self] succeeded in
            Task { @MainActor in
                guard let self, self.requestID == request else { return }
                self.message = succeeded ? "Diagnostic history deleted." : "Diagnostic history could not be deleted."
                self.refresh(preservingMessage: true)
            }
        }
    }
}

struct PlaybackDiagnosticHistoryView: View {
    let accentColor: Color
    @SettingsDismiss private var dismiss
    /// Drawn as a Settings page: the page has the title, scrolling and back.
    @Environment(\.settingsSheetAsPage) private var asPage
    @StateObject private var model = PlaybackDiagnosticHistoryModel()
    @State private var confirmDelete = false
    @State private var mediaClockDisabled = BitstreamDiagnosticOverrides.mediaClockDisabled()
    @State private var keepMovieMode = BitstreamDiagnosticOverrides.keepMovieMode()
    @State private var rendererCopyMode = BitstreamDiagnosticOverrides.rendererCopyMode()
    @State private var useLegacyRenderer = BitstreamDiagnosticOverrides.useLegacyRenderer()
    @State private var idlePauseBursts = BitstreamDiagnosticOverrides.idlePauseBursts()

    var body: some View {
        Group {
            if asPage {
                history
            } else {
                ScrollView {
                    history
                        .padding(64)
                }
                .background(Color.black.ignoresSafeArea())
            }
        }
        .onAppear { model.refresh() }
        .onDisappear { model.stopExport() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in model.stopExport() }
        .onExitCommand(perform: asPage ? nil : { dismiss() })
        .settingsQuestion(
            L10n.string("diagnostic_history_delete_confirm", fallback: "Delete diagnostic history from this Apple TV?"),
            isPresented: $confirmDelete,
            answers: [.init(title: L10n.string("diagnostic_history_delete", fallback: "Delete History"), role: .destructive) { model.clearHistory() }, .cancel()]
        )
    }

    private var history: some View {
            SettingsLazyVStack(alignment: .leading, spacing: 24) {
                if !asPage {
                    Text(L10n.string("diagnostic_history_title", fallback: "Playback Diagnostic History"))
                        .phoneSettingsHead(L10n.string("diagnostic_history_title", fallback: "Playback Diagnostic History")).font(.largeTitle.bold())
                }
                Text(L10n.string("diagnostic_history_subtitle", fallback: "Recent playback actions saved on this Apple TV. A previous session without a recorded ending is not proof of a crash. Recent events may be missing after a sudden exit."))
                    .phoneSettingsNote(L10n.string("diagnostic_history_subtitle", fallback: "Recent playback actions saved on this Apple TV. A previous session without a recorded ending is not proof of a crash. Recent events may be missing after a sudden exit."))
                    .font(.system(size: 23)).foregroundStyle(.secondary)
                HStack(spacing: 24) {
                    Button(L10n.string("calendar_refresh", fallback: "Refresh")) { model.refresh() }
                        .phoneSettingsAction(L10n.string("calendar_refresh", fallback: "Refresh")) { model.refresh() }
                    Button(L10n.string("diagnostic_history_export", fallback: "Export Diagnostics")) { model.exportHistory() }
                        .phoneSettingsAction(L10n.string("diagnostic_history_export", fallback: "Export Diagnostics")) { model.exportHistory() }
                        .disabled(!model.hasExportableDiagnostics)
                    Button(L10n.string("diagnostic_history_delete", fallback: "Delete History"), role: .destructive) { confirmDelete = true }
                        .phoneSettingsAction(L10n.string("diagnostic_history_delete", fallback: "Delete History")) { confirmDelete = true }
                    if !asPage {
                        Button(L10n.string("tvos_common_done", fallback: "Done")) { dismiss() }
                    }
                }
                .buttonStyle(.bordered)
                .tint(accentColor)

                if let playback = model.playbackSnapshot {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.string("diagnostic_latest_playback", fallback: "Latest playback snapshot (credentials redacted)"))
                            .phoneSettingsNote(L10n.string("diagnostic_latest_playback", fallback: "Latest playback snapshot (credentials redacted)"))
                            .font(.title3.bold())
                        Text(verbatim: "Engine: \(playback.engine)\(playback.route.map { " · route=\($0)" } ?? "") · live=\(playback.isLive ? "true" : "false")\(playback.transportPreference.map { " · transport=\($0)" } ?? "")")
                            .phoneSettingsNote("Engine: \(playback.engine)\(playback.route.map { " · route=\($0)" } ?? "") · live=\(playback.isLive ? "true" : "false")\(playback.transportPreference.map { " · transport=\($0)" } ?? "")")
                            .font(.system(size: 20, design: .monospaced))
                        Text(verbatim: "Codec: \(playback.videoCodec ?? "unknown")\(playback.audioCodec.map { " / \($0)" } ?? "") · \(playback.resolution ?? "--") · buffer=\(playback.bufferedAheadSeconds.map { String(format: "%.1fs", $0) } ?? "--") · httpErrors=\(model.httpErrorCount) · bitstreamLogs=\(model.bitstreamLogCount)")
                            .phoneSettingsNote("Codec: \(playback.videoCodec ?? "unknown")\(playback.audioCodec.map { " / \($0)" } ?? "") · \(playback.resolution ?? "--") · buffer=\(playback.bufferedAheadSeconds.map { String(format: "%.1fs", $0) } ?? "--") · httpErrors=\(model.httpErrorCount) · bitstreamLogs=\(model.bitstreamLogCount)")
                            .font(.system(size: 20, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(24).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                }

                VStack(alignment: .leading, spacing: 14) {
                    Text(verbatim: "Bitstream Diagnostics (A/B Test)")
                        .phoneSettingsHeading("Bitstream Diagnostics (A/B Test)")
                        .font(.title3.bold())
                    Text(verbatim: "Overrides apply to the next playback and are recorded automatically inside exported JSON reports.")
                        .phoneSettingsNote("Overrides apply to the next playback and are recorded automatically inside exported JSON reports.")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 16) {
                        Button(mediaClockDisabled ? "Media Clock: Off" : "Media Clock: On") {
                            mediaClockDisabled.toggle()
                            BitstreamDiagnosticOverrides.setMediaClockDisabled(mediaClockDisabled)
                        }
                            .phoneSettingsAction(mediaClockDisabled ? "Media Clock: Off" : "Media Clock: On") {
                            mediaClockDisabled.toggle()
                            BitstreamDiagnosticOverrides.setMediaClockDisabled(mediaClockDisabled)
                        }
                        Button(keepMovieMode ? "Mode: Movie" : "Mode: Default") {
                            keepMovieMode.toggle()
                            BitstreamDiagnosticOverrides.setKeepMovieMode(keepMovieMode)
                        }
                            .phoneSettingsAction(keepMovieMode ? "Mode: Movie" : "Mode: Default") {
                            keepMovieMode.toggle()
                            BitstreamDiagnosticOverrides.setKeepMovieMode(keepMovieMode)
                        }
                        Button("Renderer Copy: \(rendererCopyMode.label)") {
                            let all = BitstreamDiagnosticOverrides.RendererCopyMode.allCases
                            let next = all[((all.firstIndex(of: rendererCopyMode) ?? 0) + 1) % all.count]
                            rendererCopyMode = next
                            BitstreamDiagnosticOverrides.setRendererCopyMode(next)
                        }
                            .phoneSettingsAction("Renderer Copy: \(rendererCopyMode.label)") {
                            let all = BitstreamDiagnosticOverrides.RendererCopyMode.allCases
                            let next = all[((all.firstIndex(of: rendererCopyMode) ?? 0) + 1) % all.count]
                            rendererCopyMode = next
                            BitstreamDiagnosticOverrides.setRendererCopyMode(next)
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(accentColor)
                    HStack(spacing: 16) {
                        Button(useLegacyRenderer ? "Path: Legacy Renderer" : "Path: Remote IO") {
                            useLegacyRenderer.toggle()
                            BitstreamDiagnosticOverrides.setUseLegacyRenderer(useLegacyRenderer)
                        }
                            .phoneSettingsAction(useLegacyRenderer ? "Path: Legacy Renderer" : "Path: Remote IO") {
                            useLegacyRenderer.toggle()
                            BitstreamDiagnosticOverrides.setUseLegacyRenderer(useLegacyRenderer)
                        }
                        Button(idlePauseBursts ? "Idle: Pause Bursts" : "Idle: Zeros") {
                            idlePauseBursts.toggle()
                            BitstreamDiagnosticOverrides.setIdlePauseBursts(idlePauseBursts)
                        }
                            .phoneSettingsAction(idlePauseBursts ? "Idle: Pause Bursts" : "Idle: Zeros") {
                            idlePauseBursts.toggle()
                            BitstreamDiagnosticOverrides.setIdlePauseBursts(idlePauseBursts)
                        }
                        Button("Reset Overrides") {
                            BitstreamDiagnosticOverrides.resetAll()
                            mediaClockDisabled = false
                            keepMovieMode = false
                            rendererCopyMode = .none
                            useLegacyRenderer = false
                            idlePauseBursts = false
                        }
                            .phoneSettingsAction("Reset Overrides") {
                            BitstreamDiagnosticOverrides.resetAll()
                            mediaClockDisabled = false
                            keepMovieMode = false
                            rendererCopyMode = .none
                            useLegacyRenderer = false
                            idlePauseBursts = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(accentColor)
                }
                .padding(24).frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))

                if !model.message.isEmpty {
                    Text(model.message)
                        .phoneSettingsNote(model.message).font(.system(size: 23))
                }
                if let url = model.exportURL {
                    HStack(spacing: 32) {
                        if let image = model.qrImage {
                            Image(uiImage: image)
                                .interpolation(.none).resizable().scaledToFit()
                                .frame(width: 240, height: 240).padding(12).background(.white)
                                .accessibilityLabel("Diagnostic download link")
                        }
                        VStack(alignment: .leading, spacing: 16) {
                            Text(url.absoluteString)
                                .phoneSettingsLink(L10n.string("diagnostic_history_export", fallback: "Export Diagnostics"), url.host ?? "", to: url).font(.system(size: 21, design: .monospaced))
                            Text(L10n.string("diagnostic_history_download_notice", fallback: "The link downloads a JSON report. No automatic upload is performed. Close this screen or choose Stop Download to end access."))
                                .phoneSettingsNote(L10n.string("diagnostic_history_download_notice", fallback: "The link downloads a JSON report. No automatic upload is performed. Close this screen or choose Stop Download to end access."))
                                .font(.system(size: 22)).foregroundStyle(.secondary)
                            Button(L10n.string("diagnostic_history_stop_download", fallback: "Stop Download")) { model.stopExport() }
                                .phoneSettingsAction(L10n.string("diagnostic_history_stop_download", fallback: "Stop Download")) { model.stopExport() }
                        }
                    }
                }

                if let snapshot = model.snapshot {
                    if snapshot.timeline.sessions.isEmpty {
                        Text(L10n.string("diagnostic_history_empty", fallback: "No saved events. Enable Persistent Playback History in Advanced Settings, then use the player."))
                            .phoneSettingsNote(L10n.string("diagnostic_history_empty", fallback: "No saved events. Enable Persistent Playback History in Advanced Settings, then use the player."))
                    }
                    ForEach(Array(snapshot.timeline.sessions.reversed())) { session in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(session.id == PlaybackTimelineRecorder.sessionID ? L10n.string("diagnostic_session_current", fallback: "This app session") : L10n.string("diagnostic_session_previous", fallback: "Previous app session"))
                                .phoneSettingsHeading(session.id == PlaybackTimelineRecorder.sessionID ? L10n.string("diagnostic_session_current", fallback: "This app session") : L10n.string("diagnostic_session_previous", fallback: "Previous app session"))
                                .font(.title2.bold())
                            Text("Nuvio \(session.appVersion) (\(session.build)) · \(session.osVersion)")
                                .phoneSettingsNote("Nuvio \(session.appVersion) (\(session.build)) · \(session.osVersion)")
                                .font(.system(size: 20)).foregroundStyle(.secondary)
                            Text(session.startedAt.formatted(date: .abbreviated, time: .standard))
                                .phoneSettingsNote(session.startedAt.formatted(date: .abbreviated, time: .standard))
                            if session.droppedEvents > 0 {
                                Text("\(session.droppedEvents) older events removed by the history limit.")
                                    .phoneSettingsNote("\(session.droppedEvents) older events removed by the history limit.").foregroundStyle(.secondary)
                            }
                            ForEach(Array(session.events.enumerated()), id: \.offset) { _, event in
                                Text("\(event.timestamp.formatted(date: .omitted, time: .standard)) · \(event.name.rawValue)\(event.engine.map { " · " + $0.rawValue } ?? "")")
                                    .font(.system(size: 20, design: .monospaced))
                                    .focusable()
                            }
                            .phoneSettingsLog(session.events.reversed().map { event in
                                "\(event.timestamp.formatted(date: .omitted, time: .standard)) · \(event.name.rawValue)\(event.engine.map { " · " + $0.rawValue } ?? "")"
                            })
                        }
                        .padding(24).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                    }
                    if snapshot.timeline.droppedPendingEvents > 0 {
                        Text(L10n.string("diagnostic_history_dropped_events", fallback: "Some events were dropped because the diagnostic queue was full."))
                            .phoneSettingsNote(L10n.string("diagnostic_history_dropped_events", fallback: "Some events were dropped because the diagnostic queue was full.")).foregroundStyle(.secondary)
                    }
                }
            }
    }
}
#endif
