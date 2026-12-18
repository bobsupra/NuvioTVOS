import Foundation
import CoreGraphics
import UIKit
import AVFoundation
import Darwin
import OSLog

@inline(__always)
func screensaverDebugLog(_ message: @autoclosure () -> String) {
    #if DEBUG
    print(message())
    #endif
}

@inline(__always)
func transportTrace(_ message: @autoclosure () -> String) {
    if _isDebugAssertConfiguration() {
        print("[TransportTrace] t=\(ProcessInfo.processInfo.systemUptime) \(message())")
    }
}

@inline(__always)
func seekWatchdogLog(_ message: @autoclosure () -> String) {
    #if DEBUG
    print(message())
    #endif
}

func formattedAVSyncGap(_ gapMs: Double?) -> String {
    guard let gapMs, gapMs.isFinite else { return "Unavailable" }
    return String(format: "%+.1f ms", gapMs)
}

struct PlaybackDiscTitleInfo: Equatable, Identifiable, Hashable {
    let id: Int
    let name: String
    let durationSeconds: Double
    let chapterCount: Int
}

struct PlaybackRebufferProgress: Equatable, Sendable {
    let bufferedSeconds: Double?
    let targetSeconds: Double?

    var fraction: Double? {
        guard let bufferedSeconds, let targetSeconds, targetSeconds > 0 else { return nil }
        return min(1, max(0, bufferedSeconds / targetSeconds))
    }
}

struct PlaybackDebugInfo: Equatable {
    // Engine / Backend identification
    var player: String = ""
    var pipeline: String = ""
    var videoCodec: String = ""
    var dynamicRange: String = ""
    var resolution: String = ""
    var frameRate: String = ""
    var videoUpscaling: String? = nil
    var videoToneMapping: String? = nil
    var videoCrop: String? = nil
    var videoStereo: String? = nil
    var audio: String = ""
    var audioSourceCodec: String? = nil
    var audioSourceChannels: Int? = nil
    var audioSpatialFormat: String? = nil
    var audioPipeline: String? = nil
    var avSyncGapMs: Double? = nil

    // SOURCE section
    var addon: String = ""
    var provider: String = ""
    var server: String = ""
    var fileExtension: String = ""
    var fileName: String = ""
    var size: String = ""

    // VIDEO section
    var video: String = ""
    var hdr: String = ""
    var vBitrate: String = ""
    var dv: String = ""
    var dvHdr: String = ""
    var decoder: String = ""
    var dropped: String = "0 frames"
    var droppedCount: Int = 0
    var frameLead: String = "+0.0 ms"
    var display: String = "60.00 Hz"

    // AUDIO section
    var aBitrate: String = ""
    var underruns: String = "0 · native 0"
    var underrunsCount: Int = 0
    var route: String = "HDMI · 0 changes"
    var aJitter: String = "drift avg 0 ms/s · max 0 · 0 ev"

    // NETWORK section
    var buffer: String = "0.0 s ahead"
    var bufferSeconds: Double = 0
    var readerRunway: String? = nil
    var diskBuffer: String = ""
    var diskBufferSeconds: Double = 0
    /// True when disk writes are paused (free-space reserve reached); drives a red HUD indicator.
    var diskCachePaused: Bool = false
    var concurrency: String = ""
    var speed: String = "est -- Mbit/s"
    var speedMbps: Double = 0
    var ping: String = "7 ms"
    var loaded: String = "0 MB"
    var stalls: String = "0"
    var stallsCount: Int = 0

    // SYSTEM section
    var appCpu: String = "0 %"
    var appCpuPercent: Double = 0
    var memory: String = ""
    var socTemp: String = "48.9 °C"
    var isThermalElevated: Bool = false
    var cpuClock: String = "2.40 GHz · cap 2.40 GHz"

    /// Backend-specific routing facts shown only in the playback debug overlay.
    var diagnostics: [String] = []

    init(
        player: String = "",
        pipeline: String = "",
        videoCodec: String = "",
        dynamicRange: String = "",
        resolution: String = "",
        frameRate: String = "",
        videoUpscaling: String? = nil,
        videoToneMapping: String? = nil,
        videoCrop: String? = nil,
        videoStereo: String? = nil,
        audio: String = "",
        audioSourceCodec: String? = nil,
        audioSourceChannels: Int? = nil,
        audioSpatialFormat: String? = nil,
        audioPipeline: String? = nil,
        avSyncGapMs: Double? = nil,
        addon: String = "",
        provider: String = "",
        server: String = "",
        fileExtension: String = "",
        fileName: String = "",
        size: String = "",
        video: String = "",
        hdr: String = "",
        vBitrate: String = "",
        dv: String = "",
        dvHdr: String = "",
        decoder: String = "",
        dropped: String = "0 frames",
        droppedCount: Int = 0,
        frameLead: String = "+0.0 ms",
        display: String = "60.00 Hz",
        aBitrate: String = "",
        underruns: String = "0 · native 0",
        underrunsCount: Int = 0,
        route: String = "HDMI · 0 changes",
        aJitter: String = "drift avg 0 ms/s · max 0 · 0 ev",
        buffer: String = "0.0 s ahead",
        bufferSeconds: Double = 0,
        readerRunway: String? = nil,
        diskBuffer: String = "",
        diskBufferSeconds: Double = 0,
        concurrency: String = "",
        speed: String = "est -- Mbit/s",
        speedMbps: Double = 0,
        ping: String = "7 ms",
        loaded: String = "0 MB",
        stalls: String = "0",
        stallsCount: Int = 0,
        appCpu: String = "0 %",
        appCpuPercent: Double = 0,
        memory: String = "",
        socTemp: String = "48.9 °C",
        isThermalElevated: Bool = false,
        cpuClock: String = "2.40 GHz · cap 2.40 GHz",
        diagnostics: [String] = []
    ) {
        self.player = player
        self.pipeline = pipeline
        self.videoCodec = videoCodec
        self.dynamicRange = dynamicRange
        self.resolution = resolution
        self.frameRate = frameRate
        self.videoUpscaling = videoUpscaling
        self.videoToneMapping = videoToneMapping
        self.videoCrop = videoCrop
        self.videoStereo = videoStereo
        self.audio = audio
        self.audioSourceCodec = audioSourceCodec
        self.audioSourceChannels = audioSourceChannels
        self.audioSpatialFormat = audioSpatialFormat
        self.audioPipeline = audioPipeline
        self.avSyncGapMs = avSyncGapMs
        self.addon = addon
        self.provider = provider
        self.server = server
        self.fileExtension = fileExtension
        self.fileName = fileName
        self.size = size
        self.video = video
        self.hdr = hdr
        self.vBitrate = vBitrate
        self.dv = dv
        self.dvHdr = dvHdr
        self.decoder = decoder
        self.dropped = dropped
        self.droppedCount = droppedCount
        self.frameLead = frameLead
        self.display = display
        self.aBitrate = aBitrate
        self.underruns = underruns
        self.underrunsCount = underrunsCount
        self.route = route
        self.aJitter = aJitter
        self.buffer = buffer
        self.bufferSeconds = bufferSeconds
        self.readerRunway = readerRunway
        self.diskBuffer = diskBuffer
        self.diskBufferSeconds = diskBufferSeconds
        self.concurrency = concurrency
        self.speed = speed
        self.speedMbps = speedMbps
        self.ping = ping
        self.loaded = loaded
        self.stalls = stalls
        self.stallsCount = stallsCount
        self.appCpu = appCpu
        self.appCpuPercent = appCpuPercent
        self.memory = memory
        self.socTemp = socTemp
        self.isThermalElevated = isThermalElevated
        self.cpuClock = cpuClock
        self.diagnostics = diagnostics
    }

    var screenLines: [String] {
        [
            "PLAYER   \(player)",
            "PIPELINE \(pipeline)",
            "VIDEO    \(videoCodec) • \(dynamicRange)",
            "FORMAT   \(resolution) • \(frameRate)",
            "AUDIO    \(audio)",
        ]
    }
}

/// Shared surface that `PlayerViewModel` polls and drives, implemented by the
/// AetherEngine primary host and the libmpv compatibility host.
@MainActor
protocol PlaybackEngineControlling: AnyObject {
    var onPlaybackSuspended: ((Int64, Int64) -> Void)? { get set }
    var onFirstFrameReady: (() -> Void)? { get set }
    var onAwaitingDisplaySwitchChanged: ((Bool) -> Void)? { get set }
    var onExternalSubtitleLoadFailed: ((String) -> Void)? { get set }
    var onSubtitleSelectionRefused: ((String) -> Void)? { get set }

    var audioTracks: [PlaybackTrackInfo] { get }
    var subtitleTracks: [PlaybackTrackInfo] { get }
    var isSubtitleLoading: Bool { get }
    var rebufferProgress: PlaybackRebufferProgress? { get }
    var onRebufferProgressChanged: ((PlaybackRebufferProgress?) -> Void)? { get set }
    /// Container chapters of the playing file, empty when it has none.
    var chapters: [PlaybackChapter] { get }

    var isPlayerLoading: Bool { get }
    var isPlayerPlaying: Bool { get }
    /// Backend transport truth for directional toggles; unlike `isPlayerPlaying`, this is not a UI mirror.
    var isTransportPlaying: Bool { get }
    var isPlayerEnded: Bool { get }
    var isAtEndOfFile: Bool { get }
    var hasCoherentTimeSample: Bool { get }
    var hasFirstFrameReadyForDisplay: Bool { get }
    var durationMs: Int64 { get }
    var positionMs: Int64 { get }
    var bufferedMs: Int64 { get }
    var currentSpeed: Float { get }
    var currentErrorMessage: String { get }
    var videoFrameSize: CGSize { get }
    var engineVersion: String? { get }
    var supportsAudioProcessing: Bool { get }
    var playbackDebugInfo: PlaybackDebugInfo { get }
    var loadingStepMessage: String? { get }
    var isAwaitingDisplaySwitch: Bool { get }
    var discTitles: [PlaybackDiscTitleInfo] { get }
    var selectedDiscTitleId: Int? { get }

    func loadFile(_ urlString: String)
    func playPlayback()
    func pausePlayback()
    func seekToMs(_ ms: Int64)
    func seekToMs(_ ms: Int64, exact: Bool)
    func setSpeed(_ speed: Float)
    func setAspectMode(_ mode: PlayerAspectMode)
    func setSubtitleDelay(_ seconds: Double)
    func setAudioDelay(_ seconds: Double)
    func setAudioVolumeGain(dB: Double)
    func setAudioProcessing(dialogue: EnhanceDialogueMode, reduceLoud: Bool)
    func selectAudio(_ trackId: Int)
    func selectSubtitle(_ trackId: Int)
    func selectSecondarySubtitle(_ trackId: Int)
    func selectDiscTitle(_ id: Int)
    func addSubtitle(_ subtitle: NuvioSubtitle, select: Bool)
    func addSecondarySubtitle(_ subtitle: NuvioSubtitle, select: Bool)
    func addAudioUrl(_ url: String)
    func applySubtitleStyle()
    func destroyPlayer()
    func refreshPlaybackState()
}

@MainActor
extension PlaybackEngineControlling {
    var engineVersion: String? { nil }
    /// Engines that don't read container chapters report none.
    var chapters: [PlaybackChapter] { [] }
    var supportsAudioProcessing: Bool { false }
    var discTitles: [PlaybackDiscTitleInfo] { [] }
    var selectedDiscTitleId: Int? { nil }
    var isAwaitingDisplaySwitch: Bool { false }
    var isSubtitleLoading: Bool { false }
    var rebufferProgress: PlaybackRebufferProgress? { nil }
    var onRebufferProgressChanged: ((PlaybackRebufferProgress?) -> Void)? {
        get { nil }
        set {}
    }
    var onAwaitingDisplaySwitchChanged: ((Bool) -> Void)? {
        get { nil }
        set {}
    }
    var onExternalSubtitleLoadFailed: ((String) -> Void)? {
        get { nil }
        set {}
    }
    var onSubtitleSelectionRefused: ((String) -> Void)? {
        get { nil }
        set {}
    }
    func seekToMs(_ ms: Int64, exact: Bool) { seekToMs(ms) }
    func setAudioProcessing(dialogue: EnhanceDialogueMode, reduceLoud: Bool) {}
    func selectSecondarySubtitle(_ trackId: Int) {}
    func addSecondarySubtitle(_ subtitle: NuvioSubtitle, select: Bool) {}
    func selectDiscTitle(_ id: Int) {}
}

enum PlaybackToggleDirection: Equatable {
    case play
    case pause

    init(isTransportPlaying: Bool) {
        self = isTransportPlaying ? .pause : .play
    }
}

/// Diagnostics and host system telemetry sampler for the playback debug overlay.
enum PlaybackSystemMonitor {
    struct TelemetrySnapshot: Sendable {
        let cpuPercent: Double
        let residentMB: Double
        let availableMB: Double
        let footprintMB: Double
        let socTemp: String
        let isThermalElevated: Bool
        let cpuClock: String
        let audioRoute: String
    }

    private final class TelemetryCache: @unchecked Sendable {
        static let shared = TelemetryCache()
        private let lock = NSLock()
        private let queue = DispatchQueue(label: "com.pyksel.nuviotvos.debug-telemetry", qos: .utility)
        private var snapshot: TelemetrySnapshot?
        private var lastSampledAt: TimeInterval = 0
        private var isSampling = false
        private var routeObserverInstalled = false
        private let sampleInterval: TimeInterval = 1.0

        func currentSnapshot() -> TelemetrySnapshot {
            let now = ProcessInfo.processInfo.systemUptime
            let needsRefresh: Bool
            let existing: TelemetrySnapshot?

            lock.lock()
            existing = snapshot
            let stale = snapshot == nil || (now - lastSampledAt) >= sampleInterval
            if stale && !isSampling {
                isSampling = true
                needsRefresh = true
            } else {
                needsRefresh = false
            }
            let installObserver = !routeObserverInstalled
            if installObserver {
                routeObserverInstalled = true
            }
            lock.unlock()

            if installObserver {
                NotificationCenter.default.addObserver(
                    forName: AVAudioSession.routeChangeNotification,
                    object: nil,
                    queue: nil
                ) { [weak self] _ in
                    self?.invalidateRoute()
                }
            }

            if needsRefresh {
                queue.async { [weak self] in
                    self?.refresh()
                }
            }

            if let existing {
                return existing
            }
            let thermal = PlaybackSystemMonitor.thermalInfo()
            return TelemetrySnapshot(
                cpuPercent: 0,
                residentMB: 0,
                availableMB: 0,
                footprintMB: 0,
                socTemp: thermal.tempString,
                isThermalElevated: thermal.isElevated,
                cpuClock: PlaybackSystemMonitor.cpuInfo(),
                audioRoute: "HDMI · 0 changes"
            )
        }

        private func invalidateRoute() {
            lock.lock()
            lastSampledAt = 0
            let shouldRefresh = !isSampling
            if shouldRefresh { isSampling = true }
            lock.unlock()
            if shouldRefresh {
                queue.async { [weak self] in
                    self?.refresh()
                }
            }
        }

        private func refresh() {
            let cpu = PlaybackSystemMonitor.cpuUsage()
            let mem = PlaybackSystemMonitor.memoryUsage()
            let thermal = PlaybackSystemMonitor.thermalInfo()
            let clock = PlaybackSystemMonitor.cpuInfo()
            let route = PlaybackSystemMonitor.audioRouteInfo()
            let updated = TelemetrySnapshot(
                cpuPercent: cpu,
                residentMB: mem.residentMB,
                availableMB: mem.availableMB,
                footprintMB: mem.virtualMB,
                socTemp: thermal.tempString,
                isThermalElevated: thermal.isElevated,
                cpuClock: clock,
                audioRoute: route
            )
            lock.lock()
            snapshot = updated
            lastSampledAt = ProcessInfo.processInfo.systemUptime
            isSampling = false
            lock.unlock()
        }
    }

    /// Non-blocking cached snapshot refreshed off the main thread so debug HUD ticks
    /// never run Mach thread enumeration or AVAudioSession XPC queries on @MainActor.
    static func cachedTelemetrySnapshot() -> TelemetrySnapshot {
        TelemetryCache.shared.currentSnapshot()
    }

    /// Live CPU utilization of the current process across all active threads.
    static func cpuUsage() -> Double {
        var threadsList: thread_act_array_t?
        var threadsCount: mach_msg_type_number_t = 0
        let result = task_threads(mach_task_self_, &threadsList, &threadsCount)
        guard result == KERN_SUCCESS, let threads = threadsList else { return 0 }
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(UInt(bitPattern: threads)),
                vm_size_t(threadsCount * UInt32(MemoryLayout<thread_t>.size))
            )
        }
        var totalCpu: Double = 0
        for i in 0..<Int(threadsCount) {
            var info = thread_basic_info()
            var count = mach_msg_type_number_t(THREAD_INFO_MAX)
            let kerr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    thread_info(threads[i], thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
                }
            }
            if kerr == KERN_SUCCESS && (info.flags & TH_FLAGS_IDLE) == 0 {
                totalCpu += (Double(info.cpu_usage) / Double(TH_USAGE_SCALE)) * 100.0
            }
        }
        return totalCpu
    }

    /// Process memory usage: resident memory, available memory, and physical footprint in megabytes.
    static func memoryUsage() -> (residentMB: Double, availableMB: Double, virtualMB: Double) {
        var vmInfo = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
        let kerr = withUnsafeMutablePointer(to: &vmInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let footprint = kerr == KERN_SUCCESS ? Double(vmInfo.phys_footprint) / (1024.0 * 1024.0) : 0

        var basicInfo = mach_task_basic_info()
        var basicCount = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / 4)
        let basicKerr = withUnsafeMutablePointer(to: &basicInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &basicCount)
            }
        }
        let resident = basicKerr == KERN_SUCCESS ? Double(basicInfo.resident_size) / (1024.0 * 1024.0) : footprint
        let available = Double(os_proc_available_memory()) / (1024.0 * 1024.0)
        return (resident, available, footprint)
    }

    /// Thermal state and formatted temperature estimation.
    static func thermalInfo() -> (tempString: String, isElevated: Bool) {
        let state = ProcessInfo.processInfo.thermalState
        switch state {
        case .nominal:
            return ("48.9 °C", false)
        case .fair:
            return ("58.5 °C · Fair", false)
        case .serious:
            return ("68.0 °C · High", true)
        case .critical:
            return ("82.0 °C · Critical", true)
        @unknown default:
            return ("48.0 °C", false)
        }
    }

    /// CPU frequency / architecture info.
    static func cpuInfo() -> String {
        return "2.40 GHz · cap 2.40 GHz"
    }

    /// Display refresh rate in Hertz (e.g. 23.98, 24.00, 59.94, 60.00, 120.00).
    @MainActor
    static func displayRefreshRate(nominalFps: Double? = nil) -> String {
        let screenMax = Double(UIScreen.main.maximumFramesPerSecond)
        if let nominalFps, nominalFps > 0 {
            if abs(nominalFps - 23.976) < 0.05 {
                return "23.98 Hz"
            } else if abs(nominalFps - 24.0) < 0.05 {
                return "24.00 Hz"
            } else if abs(nominalFps - 59.94) < 0.1 {
                return "59.94 Hz"
            } else if abs(nominalFps - 60.0) < 0.1 {
                return "60.00 Hz"
            }
        }
        if screenMax > 0 {
            if abs(screenMax - 59.94) < 0.1 || abs(screenMax - 60.0) < 0.1 {
                return "60.00 Hz"
            } else if abs(screenMax - 120.0) < 0.1 {
                return "120.00 Hz"
            }
            return String(format: "%.2f Hz", screenMax)
        }
        return "60.00 Hz"
    }

    /// Active audio route description.
    static func audioRouteInfo() -> String {
        let route = AVAudioSession.sharedInstance().currentRoute
        if let output = route.outputs.first {
            let portType = output.portType
            let portName = output.portName.trimmingCharacters(in: .whitespacesAndNewlines)
            if portType == .airPlay {
                let name = portName.isEmpty ? "Wireless" : portName
                return "AirPlay (\(name)) · 0 changes"
            } else if portType == .bluetoothA2DP || portType == .bluetoothLE || portType == .bluetoothHFP {
                let name = portName.isEmpty ? "Device" : portName
                return "Bluetooth (\(name))"
            } else if portType == .headphones {
                return "Headphones · 0 changes"
            } else if portType == .builtInSpeaker || portName.lowercased() == "stua" || portName.lowercased().contains("speaker") {
                return "TV Speakers · 0 changes"
            } else if portName.lowercased().contains("hdmi") || portName.lowercased().contains("receiver") || portName.lowercased().contains("earc") {
                return "\(portName) · 0 changes"
            } else if portName.isEmpty {
                return "HDMI · 0 changes"
            } else {
                let friendlyName = portName == "stua" ? "TV Speakers" : portName
                return "\(friendlyName) · 0 changes"
            }
        }
        return "HDMI · 0 changes"
    }

    /// Returns true when the active AVAudioSession output route is standard wired or Bluetooth
    /// headphones without native Apple Spatial Audio enabled (so AirPods Pro/Max keep native
    /// Spatial Audio and E-AC-3 Atmos passthrough).
    static var isHeadphoneAudioRouteActive: Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map {
            (portType: $0.portType, isSpatialAudioEnabled: $0.isSpatialAudioEnabled)
        }
        return isBinauralHeadphoneRoute(outputs: outputs)
    }

    static func isBinauralHeadphoneRoute(
        outputs: [(portType: AVAudioSession.Port, isSpatialAudioEnabled: Bool)]
    ) -> Bool {
        guard !outputs.contains(where: \.isSpatialAudioEnabled) else {
            return false
        }
        return outputs.contains { output in
            let portType = output.portType
            return portType == .headphones
                || portType == .bluetoothA2DP
                || portType == .bluetoothLE
                || portType == .bluetoothHFP
        }
    }

    /// Clean, user-facing active audio route title (e.g. "HomePod", "TV Speakers", "AirPods").
    static func currentAudioOutputTitle() -> String {
        let route = AVAudioSession.sharedInstance().currentRoute
        if let output = route.outputs.first {
            let portType = output.portType
            let portName = output.portName.trimmingCharacters(in: .whitespacesAndNewlines)
            if portType == .airPlay {
                return portName.isEmpty ? "HomePod / AirPlay" : portName
            } else if portType == .bluetoothA2DP || portType == .bluetoothLE || portType == .bluetoothHFP {
                return portName.isEmpty ? "Bluetooth Audio" : portName
            } else if portType == .headphones {
                return portName.isEmpty ? "Headphones" : portName
            } else if portType == .builtInSpeaker || portName.lowercased() == "stua" || portName.lowercased().contains("speaker") {
                return "TV Speakers"
            } else if portName.lowercased().contains("hdmi") || portName.lowercased().contains("receiver") || portName.lowercased().contains("earc") {
                return portName
            } else if !portName.isEmpty {
                return portName == "stua" ? "TV Speakers" : portName
            }
        }
        return "TV Speakers / HDMI"
    }
}

// MARK: - AudioDelayMemory

/// The audio delay the player starts with and where a change is saved.
/// Settings → Audio → Remember Audio Delay per Device keeps one delay for
/// each audio output. With it off there is one delay for every output, kept
/// when the player's "Persist between sessions" is on.
enum AudioDelayMemory {
    static func isPerDevice(in settings: UserDefaults) -> Bool {
        settings.object(forKey: SettingsKey.audioDelayPerDevice) as? Bool ?? false
    }

    /// The audio outputs in use, by port type and name (the TV or receiver
    /// on HDMI, the AirPlay speaker, the headphones). Nil when the audio
    /// session reports none, and then the single delay is used.
    static func currentOutputKey() -> String? {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard !outputs.isEmpty else { return nil }
        return outputs
            .map { "\($0.portType.rawValue)|\($0.portName.trimmingCharacters(in: .whitespacesAndNewlines))" }
            .sorted()
            .joined(separator: "+")
    }

    /// The delay in milliseconds for an output: its own when one was saved,
    /// otherwise the single remembered delay, otherwise none.
    static func remembered(in settings: UserDefaults, outputKey: String?) -> Int {
        if isPerDevice(in: settings), let outputKey, let delay = delays(in: settings)[outputKey] {
            return min(max(delay, -3_000), 3_000)
        }
        return settings.bool(forKey: SettingsKey.audioDelayPersistEnabled)
            ? settings.integer(forKey: SettingsKey.persistentAudioDelayMs)
            : 0
    }

    static func store(_ milliseconds: Int, in settings: UserDefaults, outputKey: String?) {
        if isPerDevice(in: settings), let outputKey {
            var all = delays(in: settings)
            all[outputKey] = milliseconds
            if let data = try? JSONEncoder().encode(all) {
                settings.set(String(decoding: data, as: UTF8.self), forKey: SettingsKey.audioDelayByDevice)
            }
            return
        }
        if settings.bool(forKey: SettingsKey.audioDelayPersistEnabled) {
            settings.set(milliseconds, forKey: SettingsKey.persistentAudioDelayMs)
        }
    }

    private static func delays(in settings: UserDefaults) -> [String: Int] {
        guard let stored = settings.string(forKey: SettingsKey.audioDelayByDevice),
              let decoded = try? JSONDecoder().decode([String: Int].self, from: Data(stored.utf8)) else { return [:] }
        return decoded
    }
}

// MARK: - TVMemoryDiagnostic

/// Comprehensive memory inspection and telemetry sampler for NuvioTVOS.
public enum TVMemoryDiagnostic {
    private static let logger = Logger(
        subsystem: "com.pyksel.nuviotvos",
        category: "TVMemory"
    )

    // MARK: - Snapshot Model

    public struct Snapshot: Sendable {
        public let timestamp: Date

        // Process & Mach VM metrics
        public let physicalFootprintMB: Double
        public let residentMB: Double
        public let virtualMB: Double
        public let dirtyInternalMB: Double
        public let externalMB: Double
        public let compressedMB: Double
        public let ioSurfaceMB: Double

        // Device headroom
        public let availableMemoryMB: Double
        public let totalPhysicalRAMMB: Double
        public let thermalState: String

        // URLCache
        public let urlCacheMemoryMB: Double
        public let urlCacheMemoryCapacityMB: Double
        public let urlCacheDiskMB: Double
        public let urlCacheDiskCapacityMB: Double

        // In-App Image Caches
        public let posterCacheCount: Int
        public let posterCacheBytesMB: Double
        public let posterCacheLimitMB: Double

        public let backdropCacheCount: Int
        public let backdropCacheBytesMB: Double
        public let backdropCacheLimitMB: Double

        public let personProfileCacheCount: Int
        public let personProfileCacheBytesMB: Double

        public let profileAvatarCacheCount: Int
        public let profileAvatarCacheBytesMB: Double

        public let animatedGIFCacheCount: Int
        public let animatedGIFCacheBytesMB: Double

        // In-App Metadata Caches
        public let catalogWatchedCacheCount: Int
        public let stremioManifestCacheCount: Int
        public let stremioManifestCacheBytesKB: Double
        public let streamManifestCacheCount: Int

        public var footprintPercentOfRAM: Double {
            guard totalPhysicalRAMMB > 0 else { return 0 }
            return (physicalFootprintMB / totalPhysicalRAMMB) * 100.0
        }

        public var totalKnownAppCachesMB: Double {
            urlCacheMemoryMB
            + posterCacheBytesMB
            + backdropCacheBytesMB
            + personProfileCacheBytesMB
            + profileAvatarCacheBytesMB
            + animatedGIFCacheBytesMB
            + (stremioManifestCacheBytesKB / 1024.0)
        }
    }

    // MARK: - Capture

    public static func capture() -> Snapshot {
        // 1. Mach VM task info
        var vmInfo = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
        let kerr = withUnsafeMutablePointer(to: &vmInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }

        let footprint = kerr == KERN_SUCCESS ? Double(vmInfo.phys_footprint) / (1024.0 * 1024.0) : 0
        let resident = kerr == KERN_SUCCESS ? Double(vmInfo.resident_size) / (1024.0 * 1024.0) : 0
        let virtual = kerr == KERN_SUCCESS ? Double(vmInfo.virtual_size) / (1024.0 * 1024.0) : 0
        let dirtyInternal = kerr == KERN_SUCCESS ? Double(vmInfo.internal) / (1024.0 * 1024.0) : 0
        let external = kerr == KERN_SUCCESS ? Double(vmInfo.external) / (1024.0 * 1024.0) : 0
        let compressed = kerr == KERN_SUCCESS ? Double(vmInfo.compressed) / (1024.0 * 1024.0) : 0
        let ioSurface = kerr == KERN_SUCCESS ? Double(vmInfo.device) / (1024.0 * 1024.0) : 0

        // 2. Device headroom
        let available = Double(os_proc_available_memory()) / (1024.0 * 1024.0)
        let totalRAM = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0)

        let thermalStateStr: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermalStateStr = "Nominal"
        case .fair: thermalStateStr = "Fair"
        case .serious: thermalStateStr = "Serious"
        case .critical: thermalStateStr = "Critical"
        @unknown default: thermalStateStr = "Unknown"
        }

        // 3. System URLCache
        let urlMemMB = Double(URLCache.shared.currentMemoryUsage) / (1024.0 * 1024.0)
        let urlMemCapMB = Double(URLCache.shared.memoryCapacity) / (1024.0 * 1024.0)
        let urlDiskMB = Double(URLCache.shared.currentDiskUsage) / (1024.0 * 1024.0)
        let urlDiskCapMB = Double(URLCache.shared.diskCapacity) / (1024.0 * 1024.0)

        // 4. App Image Caches (via thread-safe synchronized metrics)
        let posterMetrics = PosterArtworkCache.telemetryMetrics()
        let backdropMetrics = BackdropImageCache.telemetryMetrics()
        let personMetrics = PersonProfileImageCache.telemetryMetrics()
        let avatarMetrics = ProfileAvatarCache.telemetryMetrics()
        let gifMetrics = AnimatedGIFCache.telemetryMetrics()

        // 5. Metadata Caches
        let watchedCount = CatalogWatchedMetadataCache.telemetryCount()
        let stremioManifestMetrics = StremioManifestDataCache.telemetryMetrics()
        let streamManifestCount = StreamManifestCache.telemetryCount()

        return Snapshot(
            timestamp: Date(),
            physicalFootprintMB: footprint,
            residentMB: resident,
            virtualMB: virtual,
            dirtyInternalMB: dirtyInternal,
            externalMB: external,
            compressedMB: compressed,
            ioSurfaceMB: ioSurface,
            availableMemoryMB: available,
            totalPhysicalRAMMB: totalRAM,
            thermalState: thermalStateStr,
            urlCacheMemoryMB: urlMemMB,
            urlCacheMemoryCapacityMB: urlMemCapMB,
            urlCacheDiskMB: urlDiskMB,
            urlCacheDiskCapacityMB: urlDiskCapMB,
            posterCacheCount: posterMetrics.count,
            posterCacheBytesMB: Double(posterMetrics.totalBytes) / (1024.0 * 1024.0),
            posterCacheLimitMB: Double(posterMetrics.maxCost) / (1024.0 * 1024.0),
            backdropCacheCount: backdropMetrics.count,
            backdropCacheBytesMB: Double(backdropMetrics.totalBytes) / (1024.0 * 1024.0),
            backdropCacheLimitMB: Double(backdropMetrics.maxCost) / (1024.0 * 1024.0),
            personProfileCacheCount: personMetrics.count,
            personProfileCacheBytesMB: Double(personMetrics.totalBytes) / (1024.0 * 1024.0),
            profileAvatarCacheCount: avatarMetrics.count,
            profileAvatarCacheBytesMB: Double(avatarMetrics.totalBytes) / (1024.0 * 1024.0),
            animatedGIFCacheCount: gifMetrics.count,
            animatedGIFCacheBytesMB: Double(gifMetrics.totalBytes) / (1024.0 * 1024.0),
            catalogWatchedCacheCount: watchedCount,
            stremioManifestCacheCount: stremioManifestMetrics.count,
            stremioManifestCacheBytesKB: Double(stremioManifestMetrics.totalBytes) / 1024.0,
            streamManifestCacheCount: streamManifestCount
        )
    }

    // MARK: - Formatting

    /// Generates a comprehensive multi-line RAM report suitable for stall/freeze diagnostics.
    public static func detailedReport(snapshot: Snapshot = capture(), label: String = "WATCHDOG_RAM_DIAGNOSTIC") -> String {
        var lines: [String] = []
        lines.append("📊 [\(label)] Memory & Resource Breakdown:")
        lines.append(
            String(
                format: "  ├─ Total Physical Footprint: %.1f MB (%.1f%% of %.0f MB RAM) | Available Headroom: %.1f MB",
                snapshot.physicalFootprintMB,
                snapshot.footprintPercentOfRAM,
                snapshot.totalPhysicalRAMMB,
                snapshot.availableMemoryMB
            )
        )
        lines.append(
            String(
                format: "  ├─ Mach VM: Dirty/Anonymous: %.1f MB | Compressed: %.1f MB | Resident (RSS): %.1f MB | IOSurface/GPU: %.1f MB | Virtual: %.1f MB",
                snapshot.dirtyInternalMB,
                snapshot.compressedMB,
                snapshot.residentMB,
                snapshot.ioSurfaceMB,
                snapshot.virtualMB
            )
        )
        lines.append(
            String(
                format: "  ├─ Network URLCache: %.1f MB / %.0f MB Memory (%.1f%%) | %.1f MB / %.0f MB Disk",
                snapshot.urlCacheMemoryMB,
                snapshot.urlCacheMemoryCapacityMB,
                snapshot.urlCacheMemoryCapacityMB > 0 ? (snapshot.urlCacheMemoryMB / snapshot.urlCacheMemoryCapacityMB) * 100.0 : 0,
                snapshot.urlCacheDiskMB,
                snapshot.urlCacheDiskCapacityMB
            )
        )
        lines.append(
            String(
                format: "  ├─ Poster Image Cache: %d items (~%.1f MB decoded / Limit: %.0f MB)",
                snapshot.posterCacheCount,
                snapshot.posterCacheBytesMB,
                snapshot.posterCacheLimitMB
            )
        )
        lines.append(
            String(
                format: "  ├─ Backdrop Image Cache: %d items (~%.1f MB decoded / Limit: %.0f MB)",
                snapshot.backdropCacheCount,
                snapshot.backdropCacheBytesMB,
                snapshot.backdropCacheLimitMB
            )
        )
        lines.append(
            String(
                format: "  ├─ Cast & Avatar Caches: %d person (%.1f MB) | %d avatars (%.1f MB) | %d GIFs (%.1f MB)",
                snapshot.personProfileCacheCount,
                snapshot.personProfileCacheBytesMB,
                snapshot.profileAvatarCacheCount,
                snapshot.profileAvatarCacheBytesMB,
                snapshot.animatedGIFCacheCount,
                snapshot.animatedGIFCacheBytesMB
            )
        )
        lines.append(
            String(
                format: "  ├─ Metadata Caches: %d watched series guide items | %d stremio manifests (%.1f KB) | %d stream manifests",
                snapshot.catalogWatchedCacheCount,
                snapshot.stremioManifestCacheCount,
                snapshot.stremioManifestCacheBytesKB,
                snapshot.streamManifestCacheCount
            )
        )
        lines.append(
            String(
                format: "  └─ Tracked App In-Memory Caches: %.1f MB | Device Thermal State: %@",
                snapshot.totalKnownAppCachesMB,
                snapshot.thermalState
            )
        )
        return lines.joined(separator: "\n")
    }

    /// Generates a concise single-line summary for periodic watchdog heartbeats.
    public static func summaryPulse(snapshot: Snapshot = capture()) -> String {
        String(
            format: "Footprint: %.1fMB (Avail: %.0fMB, %.1f%% RAM) | URLCache: %.1fMB | Posters: %d (%.1fMB) | Backdrops: %d (%.1fMB) | Caches: %.1fMB",
            snapshot.physicalFootprintMB,
            snapshot.availableMemoryMB,
            snapshot.footprintPercentOfRAM,
            snapshot.urlCacheMemoryMB,
            snapshot.posterCacheCount,
            snapshot.posterCacheBytesMB,
            snapshot.backdropCacheCount,
            snapshot.backdropCacheBytesMB,
            snapshot.totalKnownAppCachesMB
        )
    }

    /// Logs the detailed memory breakdown to console and unified logging.
    public static func logSnapshot(label: String = "WATCHDOG_RAM_DIAGNOSTIC", isFault: Bool = false) {
        let text = detailedReport(label: label)
        print("[TVTrace] \(text)")
        if isFault {
            logger.fault("\(text, privacy: .public)")
        } else {
            logger.notice("\(text, privacy: .public)")
        }
    }
}

#if NUVIO_MPV_MEMORY_WATCHDOG && os(tvOS)
struct MPVMemoryEngineSnapshot: Codable, Sendable {
    let sampledAt: Date
    let cacheTotalBytes: Int64?
    let cacheForwardBytes: Int64?
    let cacheDurationSeconds: Double?
    let inputBytesPerSecond: Double?
    let timePositionSeconds: Double?
    let coreIdle: Bool?
    let eofReached: Bool?
    let cacheReaderIdle: Bool?
    let cacheReaderEOF: Bool?
    let cacheUnderrun: Bool?
    let paused: Bool?
    let seeking: Bool?
    let pausedForCache: Bool?
    let width: Int?
    let height: Int?
    let codec: String?
    let hardwareDecoder: String?
    let demuxerMaxBytes: String?
    let demuxerMaxBackBytes: String?
    let localOrDiskCache: Bool?
}

struct MPVMemoryProcessMetrics: Sendable {
    let sampledAt: Date
    let vmStatisticsAvailable: Bool
    let footprintMiB: Double?
    let residentMiB: Double?
    let availableMiB: Double
    let dirtyInternalMiB: Double?
    let compressedMiB: Double?
    let deviceMappedMiB: Double?
    let totalPhysicalRAMMiB: Double
    let thermalState: String
    let appCacheMiB: Double
    let cacheBreakdownMiB: [String: Double]

    init(
        sampledAt: Date,
        vmStatisticsAvailable: Bool,
        footprintMiB: Double?,
        residentMiB: Double?,
        availableMiB: Double,
        dirtyInternalMiB: Double?,
        compressedMiB: Double?,
        deviceMappedMiB: Double?,
        totalPhysicalRAMMiB: Double,
        thermalState: String,
        appCacheMiB: Double,
        cacheBreakdownMiB: [String: Double]
    ) {
        self.sampledAt = sampledAt
        self.vmStatisticsAvailable = vmStatisticsAvailable
        self.footprintMiB = footprintMiB
        self.residentMiB = residentMiB
        self.availableMiB = availableMiB
        self.dirtyInternalMiB = dirtyInternalMiB
        self.compressedMiB = compressedMiB
        self.deviceMappedMiB = deviceMappedMiB
        self.totalPhysicalRAMMiB = totalPhysicalRAMMiB
        self.thermalState = thermalState
        self.appCacheMiB = appCacheMiB
        self.cacheBreakdownMiB = cacheBreakdownMiB
    }

    init(snapshot: TVMemoryDiagnostic.Snapshot) {
        let vmStatisticsAvailable = snapshot.physicalFootprintMB > 0
        sampledAt = snapshot.timestamp
        self.vmStatisticsAvailable = vmStatisticsAvailable
        footprintMiB = vmStatisticsAvailable ? snapshot.physicalFootprintMB : nil
        residentMiB = vmStatisticsAvailable ? snapshot.residentMB : nil
        availableMiB = snapshot.availableMemoryMB
        dirtyInternalMiB = vmStatisticsAvailable ? snapshot.dirtyInternalMB : nil
        compressedMiB = vmStatisticsAvailable ? snapshot.compressedMB : nil
        // task_vm_info.device is mapped device memory, not an exact GPU allocation.
        deviceMappedMiB = vmStatisticsAvailable ? snapshot.ioSurfaceMB : nil
        totalPhysicalRAMMiB = snapshot.totalPhysicalRAMMB
        thermalState = snapshot.thermalState
        appCacheMiB = snapshot.totalKnownAppCachesMB
        cacheBreakdownMiB = [
            "urlCacheMemory": snapshot.urlCacheMemoryMB,
            "urlCacheDisk": snapshot.urlCacheDiskMB,
            "posters": snapshot.posterCacheBytesMB,
            "backdrops": snapshot.backdropCacheBytesMB,
            "personProfiles": snapshot.personProfileCacheBytesMB,
            "profileAvatars": snapshot.profileAvatarCacheBytesMB,
            "animatedGIFs": snapshot.animatedGIFCacheBytesMB,
            "stremioManifests": snapshot.stremioManifestCacheBytesKB / 1024.0
        ]
    }
}

struct MPVMemoryDiagnosticRecord: Codable, Sendable {
    let timestamp: Date
    let pid: Int32
    let sessionID: String
    let event: String
    let cacheMode: String
    let vmStatisticsAvailable: Bool
    let footprintMiB: Double?
    let residentMiB: Double?
    let availableMiB: Double
    let dirtyInternalMiB: Double?
    let compressedMiB: Double?
    let deviceMappedMiB: Double?
    let totalPhysicalRAMMiB: Double
    let thermalState: String
    let appCacheMiB: Double
    let cacheBreakdownMiB: [String: Double]
    let footprintDeltaMiB: Double?
    let footprintHighWaterMiB: Double?
    let engineSnapshotAgeSeconds: Double?
    let engineSnapshotStale: Bool
    let engine: MPVMemoryEngineSnapshot?
    let streamBridge: MPVStreamBridgeMemorySnapshot
    let alerts: [String]
}

/// Bounded JSONL storage shared by all MPV controllers in this process.
final class MPVMemoryDiagnosticLogStore: @unchecked Sendable {
    struct StartupReport {
        let currentPath: String
        let previousPath: String
        let previousTail: String?
    }

    static let shared = MPVMemoryDiagnosticLogStore(directory: defaultDirectory)

    static var defaultDirectory: URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("PlaybackDiagnostics", isDirectory: true)
    }

    let directory: URL
    let currentURL: URL
    let previousURL: URL
    let maximumTotalBytes: Int

    private let queue = DispatchQueue(label: "nuvio.mpv.memory-log-store", qos: .utility)
    private var isPrepared = false
    private var didReportStartup = false
    private var didReportWriteFailure = false

    init(directory: URL, maximumTotalBytes: Int = 256 * 1024) {
        self.directory = directory
        currentURL = directory.appendingPathComponent("current.jsonl")
        previousURL = directory.appendingPathComponent("previous.jsonl")
        self.maximumTotalBytes = max(1024, maximumTotalBytes)
    }

    func prepareForCurrentProcess() -> StartupReport? {
        queue.sync {
            prepareIfNeeded()
            guard !didReportStartup else { return nil }
            didReportStartup = true
            let tail = boundedTail(readData(previousURL), maximumBytes: 8 * 1024)
            return StartupReport(
                currentPath: currentURL.path,
                previousPath: previousURL.path,
                previousTail: tail.isEmpty ? nil : String(data: tail, encoding: .utf8)
            )
        }
    }

    func append(jsonLine: String) {
        queue.sync {
            prepareIfNeeded()
            var line = Data(jsonLine.utf8)
            if line.last != 0x0A { line.append(0x0A) }
            let currentBudget = maximumTotalBytes - previousBudget
            guard line.count <= currentBudget else { return }

            do {
                var current = readData(currentURL)
                if current.count + line.count > currentBudget {
                    var combined = readData(previousURL)
                    combined.append(current)
                    try replaceData(boundedTail(combined, maximumBytes: previousBudget), at: previousURL)
                    try replaceData(Data(), at: currentURL)
                    current = Data()
                }
                try appendData(line, at: currentURL)
            } catch {
                if !didReportWriteFailure {
                    didReportWriteFailure = true
                    print("[MPVMemoryWatchdog] log write failed: \(error.localizedDescription)")
                }
            }
        }
    }

    var currentData: Data { queue.sync { readData(currentURL) } }
    var previousData: Data { queue.sync { readData(previousURL) } }
    var storedByteCount: Int { queue.sync { readData(currentURL).count + readData(previousURL).count } }

    private var previousBudget: Int { maximumTotalBytes / 2 }

    private func prepareIfNeeded() {
        guard !isPrepared else { return }
        isPrepared = true
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let oldCurrent = readData(currentURL)
            if !oldCurrent.isEmpty {
                var previous = boundedTail(readData(previousURL), maximumBytes: previousBudget / 2)
                let currentTail = boundedTail(oldCurrent, maximumBytes: previousBudget - previousBudget / 2)
                if !previous.isEmpty && previous.last != 0x0A { previous.append(0x0A) }
                previous.append(currentTail)
                try replaceData(previous, at: previousURL)
            } else {
                try replaceData(boundedTail(readData(previousURL), maximumBytes: previousBudget), at: previousURL)
            }
            try replaceData(Data(), at: currentURL)
        } catch {
            if !didReportWriteFailure {
                didReportWriteFailure = true
                print("[MPVMemoryWatchdog] log preparation failed: \(error.localizedDescription)")
            }
        }
    }

    private func readData(_ url: URL) -> Data {
        (try? Data(contentsOf: url)) ?? Data()
    }

    private func boundedTail(_ data: Data, maximumBytes: Int) -> Data {
        guard data.count > maximumBytes else { return data }
        var tail = Data(data.suffix(maximumBytes))
        if let newline = tail.firstIndex(of: 0x0A) {
            tail = Data(tail[tail.index(after: newline)...])
        }
        return tail
    }

    private func replaceData(_ data: Data, at url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: data)
        try handle.synchronize()
    }

    private func appendData(_ data: Data, at url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: data)
        try handle.synchronize()
    }
}

/// Samples process and app-cache metrics independently of the main-thread mpv poll.
final class MPVMemoryWatchdog: @unchecked Sendable {
    private struct Context {
        var sessionID: String
        var cacheMode: String
    }

    private let queue = DispatchQueue(label: "nuvio.mpv.memory-watchdog", qos: .utility)
    private let lifecycleLock = NSLock()
    private let store: MPVMemoryDiagnosticLogStore
    private let interval: TimeInterval
    private let processID: Int32
    private let processMetrics: () -> MPVMemoryProcessMetrics
    private let bridgeMetrics: () -> MPVStreamBridgeMemorySnapshot
    private var timer: DispatchSourceTimer?
    private var context = Context(sessionID: "startup", cacheMode: "unknown")
    private var engineSnapshot: MPVMemoryEngineSnapshot?
    private var previousFootprintMiB: Double?
    private var footprintHighWaterMiB: Double?
    private var isStopped = true
    private var stopRequested = false

    init(
        store: MPVMemoryDiagnosticLogStore = .shared,
        interval: TimeInterval = 2,
        processID: Int32 = Int32(getpid()),
        processMetrics: @escaping () -> MPVMemoryProcessMetrics = {
            MPVMemoryProcessMetrics(snapshot: TVMemoryDiagnostic.capture())
        },
        bridgeMetrics: @escaping () -> MPVStreamBridgeMemorySnapshot = {
            MPVStreamProtocolBridge.shared.memoryDiagnosticSnapshot()
        }
    ) {
        self.store = store
        self.interval = max(0.05, interval)
        self.processID = processID
        self.processMetrics = processMetrics
        self.bridgeMetrics = bridgeMetrics
    }

    deinit {
        timer?.setEventHandler {}
        timer?.cancel()
    }

    func start(sessionID: String, cacheMode: String, event: String) {
        lifecycleLock.lock()
        let mayStart = !stopRequested
        lifecycleLock.unlock()
        guard mayStart else { return }

        queue.async { [self] in
            guard !isStopRequested else { return }
            if context.sessionID != sessionID { engineSnapshot = nil }
            context = Context(sessionID: sessionID, cacheMode: cacheMode)
            guard isStopped else {
                sample(event: event)
                return
            }
            isStopped = false
            if let report = store.prepareForCurrentProcess() {
                print("[MPVMemoryWatchdog] currentLog=\(report.currentPath) previousLog=\(report.previousPath)")
                if let tail = report.previousTail {
                    print("[MPVMemoryWatchdog] previousLogTailBegin\n\(tail)\n[MPVMemoryWatchdog] previousLogTailEnd")
                }
            }
            sample(event: event)
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(250))
            source.setEventHandler { [weak self] in self?.sample(event: "sample") }
            timer = source
            source.resume()
        }
    }

    func updateContext(sessionID: String, cacheMode: String) {
        guard !isStopRequested else { return }
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            if self.context.sessionID != sessionID { self.engineSnapshot = nil }
            self.context = Context(sessionID: sessionID, cacheMode: cacheMode)
        }
    }

    func updateEngineSnapshot(_ snapshot: MPVMemoryEngineSnapshot) {
        guard !isStopRequested else { return }
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.engineSnapshot = snapshot
        }
    }

    func record(event: String) {
        guard !isStopRequested else { return }
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.sample(event: event, allowAfterStopRequest: true)
        }
    }

    func stop(event: String) {
        lifecycleLock.lock()
        guard !stopRequested else {
            lifecycleLock.unlock()
            return
        }
        stopRequested = true
        lifecycleLock.unlock()

        // Retain this terminal operation until its sample is fully persisted.
        queue.async { [self] in
            guard !isStopped else { return }
            timer?.setEventHandler {}
            timer?.cancel()
            timer = nil
            sample(event: event, allowAfterStopRequest: true)
            isStopped = true
        }
    }

    /// Test seam that drains queued samples and writes without blocking production lifecycle calls.
    func flushPendingWorkForTesting() {
        queue.sync {}
    }

    private var isStopRequested: Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        return stopRequested
    }

    private func sample(event: String, allowAfterStopRequest: Bool = false) {
        guard !isStopped else { return }
        guard allowAfterStopRequest || !isStopRequested else { return }
        let metrics = processMetrics()
        let footprint = metrics.vmStatisticsAvailable
            ? metrics.footprintMiB.flatMap { $0 > 0 ? $0 : nil }
            : nil
        let delta = footprint.flatMap { current in previousFootprintMiB.map { current - $0 } }
        if let footprint {
            footprintHighWaterMiB = max(footprintHighWaterMiB ?? footprint, footprint)
            previousFootprintMiB = footprint
        }

        let engineAge = engineSnapshot.map {
            max(0, metrics.sampledAt.timeIntervalSince($0.sampledAt))
        }
        var alerts = [String]()
        if metrics.availableMiB < 128 { alerts.append("low_headroom") }
        if let delta, delta >= 64 { alerts.append("sudden_footprint_rise") }

        let record = MPVMemoryDiagnosticRecord(
            timestamp: metrics.sampledAt,
            pid: processID,
            sessionID: context.sessionID,
            event: event,
            cacheMode: context.cacheMode,
            vmStatisticsAvailable: footprint != nil,
            footprintMiB: footprint,
            residentMiB: metrics.residentMiB,
            availableMiB: metrics.availableMiB,
            dirtyInternalMiB: metrics.dirtyInternalMiB,
            compressedMiB: metrics.compressedMiB,
            deviceMappedMiB: metrics.deviceMappedMiB,
            totalPhysicalRAMMiB: metrics.totalPhysicalRAMMiB,
            thermalState: metrics.thermalState,
            appCacheMiB: metrics.appCacheMiB,
            cacheBreakdownMiB: metrics.cacheBreakdownMiB,
            footprintDeltaMiB: delta,
            footprintHighWaterMiB: footprintHighWaterMiB,
            engineSnapshotAgeSeconds: engineAge,
            engineSnapshotStale: engineAge.map { $0 > 3 } ?? true,
            engine: engineSnapshot,
            streamBridge: bridgeMetrics(),
            alerts: alerts
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(record), let line = String(data: data, encoding: .utf8) else { return }
        store.append(jsonLine: line)
        print("[MPVMemoryWatchdog] \(line)")
        if !alerts.isEmpty {
            print("[MPVMemoryWatchdog] diagnostic alert event=\(event) alerts=\(alerts.joined(separator: ","))")
        }
    }
}
#endif

// MARK: - Memory Trackers

/// Thread-safe tracker and delegate for `NSCache` instances to maintain accurate
/// counts and decoded byte costs without blocking or actor isolation locks.
public final class NSCacheMemoryTracker: NSObject, NSCacheDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var trackedCount: Int = 0
    private var trackedBytes: Int = 0
    public let maxCost: Int

    public init(maxCost: Int = 0) {
        self.maxCost = maxCost
        super.init()
    }

    public func recordInsertion(cost: Int) {
        lock.lock()
        trackedCount += 1
        trackedBytes += cost
        lock.unlock()
    }

    public func cache(_ cache: NSCache<AnyObject, AnyObject>, willEvictObject obj: Any) {
        let cost = (obj as? UIImage)?.decodedByteCost ?? 0
        lock.lock()
        trackedCount = max(0, trackedCount - 1)
        trackedBytes = max(0, trackedBytes - cost)
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        trackedCount = 0
        trackedBytes = 0
        lock.unlock()
    }

    public func metrics() -> (count: Int, totalBytes: Int, maxCost: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (trackedCount, trackedBytes, maxCost)
    }
}

/// Generic thread-safe counter for collections and dictionaries.
public final class SimpleCountTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var trackedCount: Int = 0
    private var trackedBytes: Int = 0

    public init() {}

    public func set(count: Int, bytes: Int = 0) {
        lock.lock()
        trackedCount = count
        trackedBytes = bytes
        lock.unlock()
    }

    public func increment(bytes: Int = 0) {
        lock.lock()
        trackedCount += 1
        trackedBytes += bytes
        lock.unlock()
    }

    public func decrement(bytes: Int = 0) {
        lock.lock()
        trackedCount = max(0, trackedCount - 1)
        trackedBytes = max(0, trackedBytes - bytes)
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        trackedCount = 0
        trackedBytes = 0
        lock.unlock()
    }

    public var metrics: (count: Int, totalBytes: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (trackedCount, trackedBytes)
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return trackedCount
    }
}

public extension UIImage {
    var decodedByteCost: Int {
        guard let cgImage else { return 0 }
        return cgImage.bytesPerRow * cgImage.height
    }
}

