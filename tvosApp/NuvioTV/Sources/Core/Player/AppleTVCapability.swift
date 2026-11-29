import CoreMedia
import Foundation
import VideoToolbox

/// The real playback ceiling for the Apple TV model this process is running
/// on, used to keep `SmartPlaybackSelector` from offering a source the
/// hardware cannot actually decode.
struct AppleTVCapability: Equatable {
    let maxResolution: Int
    let supportsHDR: Bool
    let supportsDolbyVision: Bool
    let supportsHEVCHardwareDecode: Bool
    let supportsAV1HardwareDecode: Bool
    var supportsLiquidGlass: Bool = true

    init(
        maxResolution: Int,
        supportsHDR: Bool,
        supportsDolbyVision: Bool,
        supportsHEVCHardwareDecode: Bool,
        supportsAV1HardwareDecode: Bool,
        supportsLiquidGlass: Bool = true
    ) {
        self.maxResolution = maxResolution
        self.supportsHDR = supportsHDR
        self.supportsDolbyVision = supportsDolbyVision
        self.supportsHEVCHardwareDecode = supportsHEVCHardwareDecode
        self.supportsAV1HardwareDecode = supportsAV1HardwareDecode
        self.supportsLiquidGlass = supportsLiquidGlass
    }

    private static let preAV1Unrestricted = AppleTVCapability(
        maxResolution: 2160,
        supportsHDR: true,
        supportsDolbyVision: true,
        supportsHEVCHardwareDecode: true,
        supportsAV1HardwareDecode: false,
        supportsLiquidGlass: true
    )

    private static let table: [String: AppleTVCapability] = [
        // Apple TV HD / A1625 (2015, A8): 1080p SDR ceiling.
        "AppleTV5,3": AppleTVCapability(
            maxResolution: 1080,
            supportsHDR: false,
            supportsDolbyVision: false,
            supportsHEVCHardwareDecode: false,
            supportsAV1HardwareDecode: false,
            supportsLiquidGlass: false
        ),
        // Apple TV 4K 1st gen / A1842 (2017, A10X): 4K HDR playback, but PowerVR GT7900 GPU
        // cannot sustain real-time tvOS 26 Liquid Glass shaders at 4K without dropping frames.
        "AppleTV6,2": AppleTVCapability(
            maxResolution: 2160,
            supportsHDR: true,
            supportsDolbyVision: true,
            supportsHEVCHardwareDecode: true,
            supportsAV1HardwareDecode: false,
            supportsLiquidGlass: false
        ),
        "AppleTV11,1": preAV1Unrestricted,
        "AppleTV14,1": preAV1Unrestricted,
    ]

    /// Probes VideoToolbox to determine whether the current Apple TV hardware
    /// natively supports AV1 decoding (e.g. 4th gen Apple TV 4K and later).
    static func detectsNativeAV1HardwareDecode() -> Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        #endif
    }

    static func capability(
        for identifier: String,
        av1HardwareDecodeSupported: () -> Bool = detectsNativeAV1HardwareDecode
    ) -> AppleTVCapability {
        if let known = table[identifier] {
            return known
        }
        return AppleTVCapability(
            maxResolution: 2160,
            supportsHDR: true,
            supportsDolbyVision: true,
            supportsHEVCHardwareDecode: true,
            supportsAV1HardwareDecode: av1HardwareDecodeSupported(),
            supportsLiquidGlass: true
        )
    }

    /// Unknown hardware remains unrestricted until explicitly verified.
    static let current: AppleTVCapability = capability(for: hardwareIdentifier())

    /// Returns true only when this device natively supports hardware AV1
    /// decoding AND the user enabled "Prefer AV1 Sources". Synced settings
    /// from a newer Apple TV will safely have no effect on older hardware.
    func shouldPreferAV1Sources(
        in store: UserDefaults = ProfileSettings.current,
        preferenceOverride: Bool? = nil
    ) -> Bool {
        guard supportsAV1HardwareDecode else { return false }
        return preferenceOverride ?? ((store.object(forKey: SettingsKey.preferAV1Sources) as? Bool) ?? false)
    }

    func isPlayable(tags: StreamQualityTags) -> Bool {
        if tags.resolution > 0, tags.resolution > maxResolution { return false }
        if tags.isDolbyVision, !supportsDolbyVision { return false }
        if tags.isHDR, !supportsHDR { return false }
        return true
    }

    static func hardwareIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafePointer(to: &systemInfo.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }
}
