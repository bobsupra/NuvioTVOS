import CoreGraphics

/// Whether native decoded-video outputs are safe for the source's Dolby Vision representation.
/// Profile 5 has no compatible base layer, and Profile 10 needs a known compatible base layer;
/// unknown profile metadata is treated conservatively. Other sources and DV profiles may use output.
enum NativeVideoOutputPolicy {
    static func allowsNativeVideoOutput(
        sourceVideoFormat: VideoFormat,
        dolbyVisionProfile: Int?,
        baseLayerCompatibilityID: Int?
    ) -> Bool {
        guard sourceVideoFormat == .dolbyVision else { return true }
        guard let dolbyVisionProfile else { return false }
        if dolbyVisionProfile == 5 { return false }
        if dolbyVisionProfile == 10 {
            return baseLayerCompatibilityID.map { $0 > 0 } == true
        }
        return true
    }

    /// Whether a persistent `AVPlayerItemVideoOutput` for passive playback thumbnail capture
    /// may stay attached on tvOS. Keeping an output attached during HDR or Dolby Vision
    /// playback can interfere with AVFoundation's HDR/Dolby Vision compositing, and remote
    /// HLS bypass mounts without probing the source format first.
    static func allowsPersistentVideoFrameCapture(
        sourceVideoFormat: VideoFormat,
        isRemoteBypass: Bool = false
    ) -> Bool {
        !isRemoteBypass && sourceVideoFormat == .sdr
    }

    /// Widest still a host reads from the persistent thumbnail output.
    static let persistentCaptureMaxWidth = 480

    /// The size the persistent thumbnail output should vend: the source's displayed picture scaled
    /// down to `persistentCaptureMaxWidth`, never up, with even dimensions.
    ///
    /// The output converts every decoded frame for as long as it is attached, whether or not anyone
    /// reads it. At source size that is 8 MB of BGRA per 1080p frame and 33 MB per 4K frame, for a
    /// still the host shows a few hundred pixels wide. nil when the source's size is not known, which
    /// leaves the output at source size as before.
    static func persistentCaptureSize(
        sourceWidth: Int32,
        sourceHeight: Int32,
        pixelAspectRatio: Double
    ) -> CGSize? {
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }
        let aspect = pixelAspectRatio.isFinite && pixelAspectRatio > 0 ? pixelAspectRatio : 1
        let displayWidth = Double(sourceWidth) * aspect
        let displayHeight = Double(sourceHeight)
        guard displayWidth >= 2, displayHeight >= 2 else { return nil }
        let scale = min(1, Double(persistentCaptureMaxWidth) / displayWidth)
        // Even dimensions: the output may be asked for a chroma-subsampled format.
        let width = max(2, Int((displayWidth * scale / 2).rounded()) * 2)
        let height = max(2, Int((displayHeight * scale / 2).rounded()) * 2)
        return CGSize(width: width, height: height)
    }
}
