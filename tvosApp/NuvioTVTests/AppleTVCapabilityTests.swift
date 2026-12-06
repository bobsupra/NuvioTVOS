import XCTest
@testable import NuvioTV

final class AppleTVCapabilityTests: XCTestCase {
    private let appleTVHD = AppleTVCapability(
        maxResolution: 1080,
        supportsHDR: false,
        supportsDolbyVision: false,
        supportsHEVCHardwareDecode: false,
        supportsAV1HardwareDecode: false
    )

    private let appleTV4K = AppleTVCapability(
        maxResolution: 2160,
        supportsHDR: true,
        supportsDolbyVision: true,
        supportsHEVCHardwareDecode: true,
        supportsAV1HardwareDecode: false
    )

    func testAppleTVHDRejects4KDolbyVision() {
        let tags = StreamQualityTags.parse(name: "Movie 2160p Dolby Vision")
        XCTAssertFalse(appleTVHD.isPlayable(tags: tags))
    }

    func testAppleTVHDRejectsHDROnlyAtAnyResolution() {
        let tags = StreamQualityTags.parse(name: "Movie 1080p HDR10")
        XCTAssertFalse(appleTVHD.isPlayable(tags: tags))
    }

    func testAppleTVHDAccepts1080pSDR() {
        let tags = StreamQualityTags.parse(name: "Movie 1080p WEB-DL")
        XCTAssertTrue(appleTVHD.isPlayable(tags: tags))
    }

    func testAppleTVHDAccepts1080pHDRip() {
        let tags = StreamQualityTags.parse(name: "Movie 1080p HDRip x264")
        XCTAssertFalse(tags.isHDR)
        XCTAssertTrue(appleTVHD.isPlayable(tags: tags))
    }

    func testAppleTVHDAcceptsUntaggedStream() {
        let tags = StreamQualityTags.parse(name: "Movie")
        XCTAssertTrue(appleTVHD.isPlayable(tags: tags))
    }

    func testAppleTV4KAccepts4KDolbyVision() {
        let tags = StreamQualityTags.parse(name: "Movie 2160p Dolby Vision")
        XCTAssertTrue(appleTV4K.isPlayable(tags: tags))
    }

    func testUnknownHardwareIdentifierIsAvailable() {
        XCTAssertFalse(AppleTVCapability.hardwareIdentifier().isEmpty)
    }

    func testAppleTV4K1stGenDisablesLiquidGlass() {
        let firstGen = AppleTVCapability.capability(for: "AppleTV6,2")
        XCTAssertFalse(firstGen.supportsLiquidGlass)
        XCTAssertTrue(firstGen.supportsHDR)
        XCTAssertTrue(firstGen.supportsDolbyVision)
    }

    func testAppleTVHDDisablesLiquidGlass() {
        let hd = AppleTVCapability.capability(for: "AppleTV5,3")
        XCTAssertFalse(hd.supportsLiquidGlass)
    }

    func testAppleTV4K2ndAnd3rdGenEnableLiquidGlass() {
        let secondGen = AppleTVCapability.capability(for: "AppleTV11,1")
        XCTAssertTrue(secondGen.supportsLiquidGlass)
        XCTAssertFalse(secondGen.supportsAV1HardwareDecode)

        let thirdGen = AppleTVCapability.capability(for: "AppleTV14,1")
        XCTAssertTrue(thirdGen.supportsLiquidGlass)
        XCTAssertFalse(thirdGen.supportsAV1HardwareDecode)
    }

    func testPre4thGenModelsNeverReportAV1HardwareDecodeEvenIfProbeTrue() {
        for identifier in ["AppleTV5,3", "AppleTV6,2", "AppleTV11,1", "AppleTV14,1"] {
            let capability = AppleTVCapability.capability(for: identifier, av1HardwareDecodeSupported: { true })
            XCTAssertFalse(capability.supportsAV1HardwareDecode, identifier)
        }
    }

    func testNewerAppleTVProbesNativeAV1HardwareDecodeAndGatesSyncedPreference() {
        let suiteName = "AppleTVCapabilityTests.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suiteName)!
        defer { store.removePersistentDomain(forName: suiteName) }

        let fourthGen = AppleTVCapability.capability(for: "AppleTV17,1", av1HardwareDecodeSupported: { true })
        let legacyUnknown = AppleTVCapability.capability(for: "AppleTV99,1", av1HardwareDecodeSupported: { false })
        let thirdGen = AppleTVCapability.capability(for: "AppleTV14,1")

        XCTAssertTrue(fourthGen.supportsAV1HardwareDecode)
        XCTAssertFalse(legacyUnknown.supportsAV1HardwareDecode)
        XCTAssertFalse(thirdGen.supportsAV1HardwareDecode)

        // Default is off even on 4th gen.
        XCTAssertFalse(fourthGen.shouldPreferAV1Sources(in: store))

        // Synced/enabled preference applies on 4th gen, never on <4th gen.
        store.set(true, forKey: SettingsKey.preferAV1Sources)
        XCTAssertTrue(fourthGen.shouldPreferAV1Sources(in: store))
        XCTAssertFalse(legacyUnknown.shouldPreferAV1Sources(in: store))
        XCTAssertFalse(thirdGen.shouldPreferAV1Sources(in: store))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.preferAV1Sources))
    }
}
