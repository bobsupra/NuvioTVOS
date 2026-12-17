import SwiftUI
import HDMIBitstreamProbeCore
#if canImport(UIKit)
import UIKit
#endif

@main
struct HDMIBitstreamProbeHostApp: App {
    var body: some Scene {
        WindowGroup {
            ProbeDashboardView()
        }
    }
}

@MainActor
private final class ProbeDashboardViewModel: ObservableObject {
    @Published var routeSummary: String = ""
    @Published var isHDMIRoute: Bool = false
    @Published var useAudibleTones: Bool = false
    @Published var allowPCMCarrier: Bool = false
    @Published var experimentalAVROptIn: Bool = false
    @Published var atmosActivatorRunning: Bool = false
    @Published var selectedStrategy: ProbeRunner.TransportStrategy = .sampleBufferCompressedFourCC
    @Published var isBusy: Bool = false
    @Published var activeStepTitle: String = ""
    @Published var activeStepInstruction: String = ""
    @Published var guidedReport: ProbeRunner.GuidedTestReport?
    @Published var experimentalReport: ExperimentalAVRReport?
    @Published var fixtureInventory: [String] = []
    @Published var showAdvancedControls: Bool = false
    @Published var logLines: [String] = []

    private let runner = ProbeRunner()
    private let experimentalRunner = ExperimentalAVRRunner()
    private let atmosActivator = ProbeAtmosRouteActivator()

    init() {
        refreshRoute()
        refreshFixtureInventory()
        // Restore last persisted experimental checkpoint so results survive a crash or media-services reset.
        experimentalReport = ExperimentalAVRRunner.loadPersistedReport()
    }

    func refreshRoute() {
        let snap = AudioRouteInspector.currentSnapshot()
        routeSummary = snap.oneLineSummary
        isHDMIRoute = ExperimentalAVRRunner.isHDMIOnly(snap)
    }

    func refreshFixtureInventory() {
        fixtureInventory = SampleCatalog.experimentalFixtureInventorySummary(preferAudibleTone: useAudibleTones)
    }

    func startGuidedBaselineTest() {
        guard !isBusy else { return }
        stopActivatorIfNeeded(reason: "standard guided baseline")
        isBusy = true
        guidedReport = nil
        let audible = useAudibleTones
        let runner = self.runner

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let report = runner.runGuidedAVRTest(
                audibleTone: audible,
                stepDurationSeconds: 5.0
            ) { [self] title, instruction in
                DispatchQueue.main.async { [self] in
                    activeStepTitle = title
                    activeStepInstruction = instruction
                    refreshRoute()
                }
            }
            DispatchQueue.main.async { [self] in
                isBusy = false
                guidedReport = report
                refreshRoute()
            }
        }
    }

    func startExperimentalAVRTest(experiments: [ExperimentalAVRExperimentKind] = ExperimentalAVRExperimentKind.allCases) {
        guard !isBusy else { return }
        guard experimentalAVROptIn else {
            activeStepTitle = "Opt-In Required"
            activeStepInstruction = "Lower your AVR volume and enable the Experimental AVR opt-in toggle first."
            return
        }
        refreshRoute()
        guard isHDMIRoute else {
            activeStepTitle = "HDMI Route Required"
            activeStepInstruction = "Experimental TrueHD & DTS tests only run on an active HDMI route. Current: \(routeSummary)"
            return
        }
        stopActivatorIfNeeded(reason: "experimental AVR test")
        isBusy = true
        let audible = useAudibleTones
        let expRunner = self.experimentalRunner

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let report = expRunner.runSuite(
                experiments: experiments,
                audibleTone: audible,
                stepDurationSeconds: 4.0,
                policy: .experimentalAVR
            ) { [self] title, detail, latestReport in
                DispatchQueue.main.async { [self] in
                    activeStepTitle = title
                    activeStepInstruction = detail
                    experimentalReport = latestReport
                    refreshRoute()
                }
            }
            DispatchQueue.main.async { [self] in
                isBusy = false
                experimentalReport = report
                refreshRoute()
            }
        }
    }

    func toggleAtmosActivator() {
        guard !isBusy else { return }
        if atmosActivator.isActive {
            atmosActivator.stop()
            atmosActivatorRunning = false
            appendLog("Atmos route activator STOPPED.")
        } else {
            let started = atmosActivator.start()
            atmosActivatorRunning = started
            appendLog(started
                ? "Atmos route activator STARTED (silent-atmos.mp4 looped)."
                : "Atmos route activator unavailable: requires active HDMI and the bundled silent media fixture.")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.refreshRoute()
        }
    }

    func runCodec(_ codec: TargetBitstreamCodec) {
        guard !isBusy else { return }
        stopActivatorIfNeeded(reason: "manual probe")
        isBusy = true
        let strategy = selectedStrategy
        let audible = useAudibleTones
        let policy = ProbeSafetyPolicy(
            tier: .standardGuided,
            allowMTCPlusSubmission: false,
            allowPCMCarrierIEC61937: allowPCMCarrier,
            requireHDMIOnly: true,
            stopImmediatelyOnAutomaticFlush: true,
            stopImmediatelyOnMediaServicesReset: true,
            maxPlaybackSeconds: 6.0,
            requireSilentFixturesInAutomatedTests: false
        )
        activeStepTitle = "Testing \(codec.displayName)"
        activeStepInstruction = "Local software check: \(strategy.rawValue). Receiver confirmation remains external."
        let runner = self.runner
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let outcome = runner.runCodecExperiment(
                codec: codec,
                strategy: strategy,
                durationSeconds: 5.0,
                preferAudibleTone: audible,
                policy: policy
            )
            DispatchQueue.main.async { [self] in
                isBusy = false
                refreshRoute()
                activeStepTitle = "Finished \(codec.displayName)"
                activeStepInstruction = outcome.softwarePlaybackSucceeded
                    ? "Local renderer accepted; clock=\(outcome.syncTimeSeconds.map { String(format: "%.2fs", $0) } ?? "unavailable"). AVR confirmation: unknown."
                    : "Software playback not confirmed; \(outcome.abortReason ?? outcome.openStatusDescription). AVR confirmation: unknown."
                appendLog("[\(outcome.id)] localSoftware=\(outcome.softwarePlaybackSucceeded) open=\(outcome.openStatusDescription) renderer=\(outcome.rendererStatus ?? "unknown") clock=\(outcome.syncTimeSeconds.map { String(format: "%.2fs", $0) } ?? "unavailable") packets=\(outcome.packetsSubmitted) abort=\(outcome.abortReason ?? "none") notes=\(outcome.notes.joined(separator: "; "))")
                if let err = outcome.rendererError {
                    appendLog("  err: \(err)")
                }
            }
        }
    }

    private func stopActivatorIfNeeded(reason: String) {
        if atmosActivator.isActive {
            atmosActivator.stop()
            atmosActivatorRunning = false
            appendLog("Stopped the Atmos route activator before the \(reason).")
        }
    }

    private func appendLog(_ line: String) {
        logLines.append(line)
        if logLines.count > 80 {
            logLines.removeFirst(logLines.count - 80)
        }
        fputs("HDMI_PROBE_UI \(line)\n", stderr)
    }
}

private struct ProbeDashboardView: View {
    @StateObject private var vm = ProbeDashboardViewModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                // Header & Route Status
                VStack(alignment: .leading, spacing: 8) {
                    Text("AetherEngine — HDMI Bitstream Tester")
                        .font(.title2)
                    Text("Standard Guided Test checks safe HDMI baseline capabilities ('mtc+' blocked). Use the separate Experimental AVR section below for explicit opt-in TrueHD & DTS passthrough research.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 14) {
                        Text(vm.isHDMIRoute ? "HDMI ROUTE ACTIVE" : "NON-HDMI ROUTE (BLOCKED)")
                            .font(.caption)
                            .bold()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(vm.isHDMIRoute ? Color.green.opacity(0.35) : Color.red.opacity(0.45))
                            .cornerRadius(8)
                        Text(vm.routeSummary)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                // Tier 1: Standard Guided Baseline Controls (mtc+ blocked)
                VStack(alignment: .leading, spacing: 12) {
                    Text("1. Standard Guided HDMI Baseline (Safe — 'mtc+' Blocked)")
                        .font(.headline)
                    HStack(spacing: 24) {
                        Button(vm.isBusy ? "Running Test..." : "Start Guided HDMI Baseline") {
                            vm.startGuidedBaselineTest()
                        }
                        .disabled(vm.isBusy)

                        Button(vm.useAudibleTones ? "Audio: Quiet -24dB Tone" : "Audio: Digital Silence") {
                            vm.useAudibleTones.toggle()
                            vm.refreshFixtureInventory()
                        }
                        .disabled(vm.isBusy)

                        Button("Refresh Route") {
                            vm.refreshRoute()
                            vm.refreshFixtureInventory()
                        }
                        .disabled(vm.isBusy)
                    }
                }

                // Tier 2: Dedicated Experimental AVR Passthrough Section (Explicit Opt-In)
                VStack(alignment: .leading, spacing: 14) {
                    Text("2. Experimental AVR Passthrough (TrueHD 'mtct' / 'mtc+' & DTS / DTS-HD)")
                        .font(.headline)
                        .foregroundStyle(.orange)

                    Text("WARNING: LOWER AVR / SOUNDBAR VOLUME FIRST. HDMI-only route required. Experimental 'mtc+' experiments may trigger a tvOS media-services reset. Each test runs once (no automatic retries), stops immediately on automatic flush, renderer failure, or media-services reset, and checkpoints to disk before each step.")
                        .font(.caption)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.22))
                        .cornerRadius(10)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Detected TrueHD / DTS Fixtures (drop truehd_atmos.thd, dtshd_ma.dtshd, dtsx.dtshd into Samples/ for genuine Atmos/HD-MA):")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ForEach(vm.fixtureInventory, id: \.self) { line in
                            Text("  • \(line)")
                                .font(.system(.caption2, design: .monospaced))
                        }
                    }

                    Toggle("Opt-In: AVR volume is LOW, route is direct HDMI, and I accept experimental TrueHD/DTS risk", isOn: $vm.experimentalAVROptIn)
                        .disabled(vm.isBusy)

                    HStack(spacing: 20) {
                        Button(vm.isBusy ? "Running..." : "Test TrueHD & DTS Passthrough") {
                            vm.startExperimentalAVRTest()
                        }
                        .disabled(vm.isBusy || !vm.experimentalAVROptIn || !vm.isHDMIRoute)

                        Button(vm.showAdvancedControls ? "Hide Advanced" : "Advanced Controls") {
                            vm.showAdvancedControls.toggle()
                        }
                    }

                    if vm.experimentalAVROptIn {
                        Text("Run Single Isolated Experiment:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 270))], spacing: 12) {
                            ForEach(ExperimentalAVRExperimentKind.allCases) { kind in
                                Button(kind.displayTitle) {
                                    vm.startExperimentalAVRTest(experiments: [kind])
                                }
                                .disabled(vm.isBusy || !vm.isHDMIRoute)
                            }
                        }
                    }
                }
                .padding(22)
                .background(Color.orange.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Color.orange.opacity(0.45), lineWidth: 1.5)
                )
                .cornerRadius(14)

                // Live Step Banner
                if !vm.activeStepTitle.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(vm.activeStepTitle)
                            .font(.title3)
                            .bold()
                        Text(vm.activeStepInstruction)
                            .font(.headline)
                        Text("Live Route: \(vm.routeSummary)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(vm.isBusy ? Color.blue.opacity(0.28) : Color.green.opacity(0.22))
                    .cornerRadius(14)
                }

                // Crash-Surviving Experimental AVR Checkpoint Card
                if let expReport = vm.experimentalReport {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("EXPERIMENTAL AVR CHECKPOINT (PERSISTED BEFORE EACH STEP)")
                            .font(.headline)
                            .foregroundStyle(.orange)

                        Group {
                            Text("Run: \(expReport.startedAtISO8601)  |  OS: \(expReport.deviceOS)  |  Audio: \(expReport.audibleToneMode ? "-24dB Tone" : "Silent")")
                            Text("Initial Route: \(expReport.initialRoute)")
                            if let halt = expReport.haltReason {
                                Text("HALTED: \(halt)")
                                    .foregroundStyle(.red)
                                    .bold()
                            }
                            Text("Checkpoint: \(expReport.checkpointFilePath?.components(separatedBy: "/").last ?? "unavailable") | AVR: unknown")
                        }
                        .font(.system(.caption, design: .monospaced))

                        Divider()

                        ForEach(expReport.steps) { step in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(step.title)")
                                    .font(.system(.caption, design: .monospaced))
                                    .bold()
                                Text("  \(step.summaryLine)")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(color(for: step.state))
                            }
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.65))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(Color.orange.opacity(0.7), lineWidth: 2)
                    )
                    .cornerRadius(14)
                }

                // Standard Guided Baseline Debug Summary Card
                if let report = vm.guidedReport {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("STANDARD GUIDED SUMMARY — TAKE A PHOTO OF THIS BOX")
                            .font(.headline)
                            .foregroundStyle(.yellow)

                        Group {
                            Text("OS: \(report.deviceOS)  |  ToneMode: \(report.audibleToneMode ? "-24dB Tone" : "Silent")")
                            Text("Route: \(report.routeHeader)")
                            Text("Rates accepted: [\(report.acceptedSampleRates)] | Channels: [\(report.acceptedChannels)]")
                            Text("AudioQueue opened: [\(report.acceptedAudioQueueFourCCs)] | SBR local software gate: [\(report.acceptedSBRFourCCs)]")
                            Text("Discovery: \(report.discovery.discoverySkipReason ?? "completed") | AVR: unknown")
                            Text("JSON: \(report.savedReportLocation?.components(separatedBy: "/").last ?? report.reportSaveError ?? "unavailable")")
                        }
                        .font(.system(.caption, design: .monospaced))

                        Divider()

                        ForEach(report.steps) { step in
                            Text("\(step.stepTitle): \(step.photoSummaryLine)")
                                .font(.system(.caption, design: .monospaced))
                                .bold()
                                .foregroundStyle(step.passedSoftwareGate ? .blue : (step.skipReason == nil ? .red : .orange))
                        }

                        Text("Please report your receiver model, direct HDMI or eARC connection, any front-panel text you observed, and whether you heard audio. Local renderer status does not confirm receiver decoding.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.65))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(Color.yellow.opacity(0.6), lineWidth: 2)
                    )
                    .cornerRadius(14)
                }

                // Optional Advanced / Manual Probe Controls
                if vm.showAdvancedControls {
                    Divider()
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Advanced Manual Controls")
                            .font(.headline)

                        HStack(spacing: 16) {
                            Button(vm.atmosActivatorRunning ? "Stop Atmos Activator" : "Start Atmos Activator") {
                                vm.toggleAtmosActivator()
                            }
                            .disabled(vm.isBusy)
                            ForEach(ProbeRunner.TransportStrategy.allCases, id: \.self) { strategy in
                                Button(shortLabel(for: strategy)) {
                                    vm.selectedStrategy = strategy
                                }
                                .disabled(vm.isBusy)
                            }
                        }

                        Text("Selected Strategy: \(vm.selectedStrategy.rawValue)")
                            .font(.system(.caption, design: .monospaced))

                        Toggle("Opt-In: Allow Bit-Exact Int16 PCM Carrier IEC 61937 (receiver volume MUST be minimum)", isOn: $vm.allowPCMCarrier)
                            .disabled(vm.isBusy)

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260))], spacing: 14) {
                            ForEach(TargetBitstreamCodec.allCases, id: \.self) { codec in
                                Button(codec.displayName) {
                                    vm.runCodec(codec)
                                }
                                .disabled(vm.isBusy)
                            }
                        }

                        if !vm.logLines.isEmpty {
                            ForEach(Array(vm.logLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(.caption2, design: .monospaced))
                            }
                        }
                    }
                }
            }
            .padding(56)
        }
        .onAppear {
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = true
            #endif
        }
    }

    private func color(for state: ExperimentalStepState) -> Color {
        switch state {
        case .completed: return .green
        case .inProgress: return .blue
        case .completedClockStalled, .stoppedOnAutomaticFlush, .skipped, .pending: return .orange
        case .stoppedOnRendererFailure, .stoppedOnMediaServicesReset, .blockedNonHDMI, .blockedByPolicy: return .red
        }
    }

    private func shortLabel(for strategy: ProbeRunner.TransportStrategy) -> String {
        switch strategy {
        case .audioQueueCompressedFourCC: return "AQ 4CC"
        case .sampleBufferCompressedFourCC: return "SBR 4CC"
        case .remoteIOPCMCarrier16Bit: return "RemoteIO PCM"
        case .audioQueuePCMCarrier16Bit: return "AQ PCM"
        }
    }
}
