import Foundation
import CoreGraphics
import AetherEngine

struct SceneFrameCaptureResult: Sendable {
    let frame: SceneFrame?
    let unavailabilityReason: String?
    let isTransientFailure: Bool
}

@MainActor
protocol SceneFrameProviding: AnyObject {
    var isSupported: Bool { get }
    var capabilityMessage: String? { get }
    func captureCurrentFrame(maxWidth: Int, context: SceneContext) async -> SceneFrame?
    func captureCurrentFrameWithDiagnostics(maxWidth: Int, context: SceneContext) async -> SceneFrameCaptureResult
}

extension SceneFrameProviding {
    func captureCurrentFrameWithDiagnostics(maxWidth: Int, context: SceneContext) async -> SceneFrameCaptureResult {
        let frame = await captureCurrentFrame(maxWidth: maxWidth, context: context)
        if let frame {
            return SceneFrameCaptureResult(frame: frame, unavailabilityReason: nil, isTransientFailure: false)
        }
        return SceneFrameCaptureResult(
            frame: nil,
            unavailabilityReason: isSupported ? nil : (capabilityMessage ?? "Frame capture unsupported"),
            isTransientFailure: false
        )
    }
}

enum SceneFrameCaptureDiagnostics {
    static func classify(_ diagnostics: String) -> (reason: String, isTransient: Bool) {
        let reasonField = diagnostics
            .split(whereSeparator: \.isWhitespace)
            .first(where: { $0.hasPrefix("reason=") })
            .map { String($0.dropFirst("reason=".count)) }
        switch reasonField {
        case "software-4k-dv-unsupported":
            return ("InSight face recognition is unavailable for 4K Dolby Vision streams.", false)
        case "dv-native-output-unsupported", "dv-reshaping-unavailable":
            return ("InSight face recognition is unavailable for this Dolby Vision stream.", false)
        case "live-resident-segment-unsupported":
            return ("InSight face recognition is unavailable for live streams.", false)
        default:
            return ("Unable to capture the current video frame.", true)
        }
    }

    static func result(
        from capture: AetherEngine.VideoFrameAnalysisCapture,
        context: SceneContext
    ) -> SceneFrameCaptureResult {
        guard let image = capture.image else {
            print("[Scene] Capture unavailable: \(capture.diagnostics)")
            let classified = classify(capture.diagnostics)
            return SceneFrameCaptureResult(
                frame: nil,
                unavailabilityReason: classified.reason,
                isTransientFailure: classified.isTransient
            )
        }
        let frame = SceneFrame(
            image: image,
            sourceTime: capture.sourceTime,
            sessionID: context.sessionID,
            generation: context.timelineGeneration,
            captureDiagnostics: capture.diagnostics
        )
        return SceneFrameCaptureResult(frame: frame, unavailabilityReason: nil, isTransientFailure: false)
    }
}

@MainActor
final class AetherSceneFrameProvider: SceneFrameProviding {
    private weak var aetherController: AetherPlaybackController?
    
    init(controller: AetherPlaybackController?) {
        self.aetherController = controller
    }
    
    var isSupported: Bool {
        aetherController != nil
    }
    
    var capabilityMessage: String? {
        if aetherController == nil {
            return "Aether engine not active"
        }
        return nil
    }
    
    func captureCurrentFrame(maxWidth: Int = 1920, context: SceneContext) async -> SceneFrame? {
        await captureCurrentFrameWithDiagnostics(maxWidth: maxWidth, context: context).frame
    }

    func captureCurrentFrameWithDiagnostics(maxWidth: Int = 1920, context: SceneContext) async -> SceneFrameCaptureResult {
        guard let controller = aetherController else {
            return SceneFrameCaptureResult(frame: nil, unavailabilityReason: capabilityMessage, isTransientFailure: false)
        }
        let engine = controller.engine
        let capture = await controller.captureSceneFrameForAnalysis(maxWidth: maxWidth)
        guard !Task.isCancelled,
              aetherController === controller,
              controller.engine === engine else {
            return SceneFrameCaptureResult(frame: nil, unavailabilityReason: nil, isTransientFailure: true)
        }
        return SceneFrameCaptureDiagnostics.result(from: capture, context: context)
    }
}

@MainActor
final class UnsupportedSceneFrameProvider: SceneFrameProviding {
    private let reason: String
    
    init(reason: String = "Current playback backend does not support direct display pipeline frame capture.") {
        self.reason = reason
    }
    
    var isSupported: Bool { false }
    var capabilityMessage: String? { reason }
    
    func captureCurrentFrame(maxWidth: Int, context: SceneContext) async -> SceneFrame? {
        return nil
    }
}

@MainActor
final class DynamicPlayerSceneFrameProvider: SceneFrameProviding {
    private let activeEngineKindProvider: () -> PlayerBackendKind
    private let aetherControllerProvider: () -> AetherPlaybackController?
    
    init(
        activeEngineKindProvider: @escaping () -> PlayerBackendKind,
        aetherControllerProvider: @escaping () -> AetherPlaybackController?
    ) {
        self.activeEngineKindProvider = activeEngineKindProvider
        self.aetherControllerProvider = aetherControllerProvider
    }
    
    var isSupported: Bool {
        activeEngineKindProvider() == .aether && aetherControllerProvider() != nil
    }
    
    var capabilityMessage: String? {
        if activeEngineKindProvider() == .mpv {
            return "MPV backend does not support direct display pipeline frame capture."
        }
        if aetherControllerProvider() == nil {
            return "Aether engine not active"
        }
        return nil
    }
    
    func captureCurrentFrame(maxWidth: Int = 1920, context: SceneContext) async -> SceneFrame? {
        await captureCurrentFrameWithDiagnostics(maxWidth: maxWidth, context: context).frame
    }

    func captureCurrentFrameWithDiagnostics(maxWidth: Int = 1920, context: SceneContext) async -> SceneFrameCaptureResult {
        guard activeEngineKindProvider() == .aether,
              let controller = aetherControllerProvider() else {
            return SceneFrameCaptureResult(frame: nil, unavailabilityReason: capabilityMessage, isTransientFailure: false)
        }
        let engine = controller.engine
        let capture = await controller.captureSceneFrameForAnalysis(maxWidth: maxWidth)
        guard !Task.isCancelled,
              activeEngineKindProvider() == .aether,
              aetherControllerProvider() === controller,
              controller.engine === engine else {
            return SceneFrameCaptureResult(frame: nil, unavailabilityReason: nil, isTransientFailure: true)
        }
        return SceneFrameCaptureDiagnostics.result(from: capture, context: context)
    }
}
