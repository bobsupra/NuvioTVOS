import XCTest
import AetherEngine
@testable import NuvioTV

final class SpatialAudioSettingsTests: XCTestCase {
    func testDualLayerDolbyVisionPreferenceIsRegisteredForProfileSync() {
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.preferDualLayerDolbyVision))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.foldsDolbyVisionFEL))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.profile7HDR10BaseLayer))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.dolbyVisionOnHDR10Mode))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.softwarePathHardwareDecode))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.lowResUpscaling))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.upscaleScaler))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.hdr10ToneMapTargetPeakNits))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.losslessAudioBridge))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.preserveSubwooferBassInStereo))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.loudnessNormalizer))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.loudnessTargetPreset))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.binauralAudio))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.trueHDSpatialAudioLayout))
    }

    func testDefaultsTo714OnSupportedOSAndCanBeDisabled() {
        let name = "SpatialAudioSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        XCTAssertTrue(SpatialAudioSettings.defaultEnabled)
        XCTAssertTrue(SpatialAudioSettings.isEnabled(defaults: defaults))
        XCTAssertEqual(SpatialAudioSettings.rendering(defaults: defaults, supportsAPAC: true), .render(.l714))
        // A preference synced from a newer Apple TV must not activate spatial rendering on an older OS.
        XCTAssertEqual(SpatialAudioSettings.rendering(defaults: defaults, supportsAPAC: false), .off)
        defaults.set(false, forKey: SettingsKey.trueHDSpatialAudio)
        XCTAssertEqual(SpatialAudioSettings.rendering(defaults: defaults, supportsAPAC: true), .off)
        defaults.set(true, forKey: SettingsKey.trueHDSpatialAudio)
        XCTAssertEqual(SpatialAudioSettings.rendering(defaults: defaults, supportsAPAC: true), .render(.l714))
    }

    func testSpeakerLayoutSelectionAndInvalidFallback() {
        let name = "SpatialAudioSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set(true, forKey: SettingsKey.trueHDSpatialAudio)
        for layout in SpatialSpeakerLayout.allCases {
            defaults.set(layout.rawValue, forKey: SettingsKey.trueHDSpatialAudioLayout)
            XCTAssertEqual(SpatialAudioSettings.layout(defaults: defaults), layout)
            XCTAssertEqual(SpatialAudioSettings.rendering(defaults: defaults, supportsAPAC: true), .render(layout))
        }

        defaults.set("invalid", forKey: SettingsKey.trueHDSpatialAudioLayout)
        XCTAssertEqual(SpatialAudioSettings.layout(defaults: defaults), .l714)
        XCTAssertEqual(SpatialAudioSettings.rendering(defaults: defaults, supportsAPAC: true), .render(.l714))

        defaults.set(false, forKey: SettingsKey.trueHDSpatialAudio)
        defaults.set(SpatialSpeakerLayout.l916.rawValue, forKey: SettingsKey.trueHDSpatialAudioLayout)
        XCTAssertEqual(SpatialAudioSettings.rendering(defaults: defaults, supportsAPAC: true), .off)
    }

    func testPlaybackReadsActiveProfileInsteadOfCachingPreviousPreference() {
        let firstID = "spatial-first-\(UUID().uuidString)"
        let secondID = "spatial-second-\(UUID().uuidString)"
        defer {
            ProfileSettings.clearActiveProfile()
            for id in [firstID, secondID] {
                let name = "nuvio.tv.profile.settings.\(id)"
                UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
            }
        }

        ProfileSettings.setActiveProfile(firstID, isPrimary: false)
        ProfileSettings.current.set(true, forKey: SettingsKey.trueHDSpatialAudio)
        XCTAssertEqual(SpatialAudioSettings.rendering(supportsAPAC: true), .render(.l714))

        ProfileSettings.setActiveProfile(secondID, isPrimary: false)
        ProfileSettings.current.set(false, forKey: SettingsKey.trueHDSpatialAudio)
        XCTAssertEqual(SpatialAudioSettings.rendering(supportsAPAC: true), .off)

        ProfileSettings.setActiveProfile(firstID, isPrimary: false)
        XCTAssertEqual(SpatialAudioSettings.rendering(supportsAPAC: true), .render(.l714))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.trueHDSpatialAudio))
    }

    func testAudioShapingSubwooferRetentionAndLoudnessPresets() {
        let stereoRetention = AudioShaping(maxChannels: 2, lfeMixDB: 0)
        XCTAssertTrue(stereoRetention.isActive)
        XCTAssertEqual(stereoRetention.lfeMixDB, 0)
        XCTAssertEqual(stereoRetention.maxChannels, 2)

        let standard = AudioShaping(loudnessTargetLUFS: -24.0)
        let night = AudioShaping(loudnessTargetLUFS: -20.0)
        let boost = AudioShaping(loudnessTargetLUFS: -16.0)

        XCTAssertEqual(standard.loudnessTargetLUFS, -24.0)
        XCTAssertEqual(night.loudnessTargetLUFS, -20.0)
        XCTAssertEqual(boost.loudnessTargetLUFS, -16.0)
    }

    func testUpscaleModeOptionsAndOffState() {
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.lowResUpscaling))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.upscaleScaler))

        let autoMovie = AetherPlaybackController.resolvedUpscaleConfiguration(
            choice: "smart", lowResEnabled: true, isAnime: false
        )
        XCTAssertTrue(autoMovie.upscalesLowResolutionVideo)
        XCTAssertEqual(autoMovie.scaler, .automatic)
        XCTAssertTrue(autoMovie.upscalesFullHDVideo)

        let autoAnime = AetherPlaybackController.resolvedUpscaleConfiguration(
            choice: "smart", lowResEnabled: true, isAnime: true
        )
        XCTAssertTrue(autoAnime.upscalesLowResolutionVideo)
        XCTAssertEqual(autoAnime.scaler, .lineArt)
        XCTAssertTrue(autoAnime.upscalesFullHDVideo)

        let metalOnly = AetherPlaybackController.resolvedUpscaleConfiguration(
            choice: "automatic", lowResEnabled: true, isAnime: false
        )
        XCTAssertTrue(metalOnly.upscalesLowResolutionVideo)
        XCTAssertEqual(metalOnly.scaler, .automatic)
        XCTAssertFalse(metalOnly.upscalesFullHDVideo)

        let animeOnly = AetherPlaybackController.resolvedUpscaleConfiguration(
            choice: "lineArt", lowResEnabled: true, isAnime: true
        )
        XCTAssertTrue(animeOnly.upscalesLowResolutionVideo)
        XCTAssertEqual(animeOnly.scaler, .lineArt)
        XCTAssertFalse(animeOnly.upscalesFullHDVideo)

        let offChoice = AetherPlaybackController.resolvedUpscaleConfiguration(
            choice: "off", lowResEnabled: true, isAnime: false
        )
        XCTAssertFalse(offChoice.upscalesLowResolutionVideo)
        XCTAssertFalse(offChoice.upscalesFullHDVideo)

        let lowResDisabled = AetherPlaybackController.resolvedUpscaleConfiguration(
            choice: "smart", lowResEnabled: false, isAnime: false
        )
        XCTAssertFalse(lowResDisabled.upscalesLowResolutionVideo)
        XCTAssertFalse(lowResDisabled.upscalesFullHDVideo)
    }

    func testPlaybackRequestAnimeDetectionSelectsLineArtForSmartUpscaling() {
        let requests = [
            PlaybackLoadRequest(videoURL: URL(string: "https://video.example/movie.mkv")!, isAnime: true),
            PlaybackLoadRequest(videoURL: URL(string: "https://video.example/movie.mkv")!, streamName: "[SubsPlease] Series - 01"),
            PlaybackLoadRequest(videoURL: URL(string: "https://video.example/movie.mkv")!, filename: "[SubsPlease] Series - 01.mkv"),
            PlaybackLoadRequest(videoURL: URL(string: "https://video.example/%5BJudas%5D/Series.mkv")!),
            PlaybackLoadRequest(videoURL: URL(string: "https://anime.example/series/episode.mkv")!),
            PlaybackLoadRequest(videoURL: URL(string: "https://video.example/anime/series/episode.mkv")!)
        ]

        for request in requests {
            let upscale = AetherPlaybackController.resolvedUpscaleConfiguration(
                choice: "smart", lowResEnabled: true, isAnime: request.isAnime
            )
            XCTAssertEqual(upscale.scaler, .lineArt)
        }

        let ordinaryRequest = PlaybackLoadRequest(
            videoURL: URL(string: "https://video.example/movie.mkv?title=anime#anime")!
        )
        let ordinary = AetherPlaybackController.resolvedUpscaleConfiguration(
            choice: "smart", lowResEnabled: true, isAnime: ordinaryRequest.isAnime
        )
        XCTAssertEqual(ordinary.scaler, .automatic)
    }

    func testEWALanczosSettingsAndUpscaleSummary() {
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.upscaleLanczosMode))

        XCTAssertNil(AetherPlaybackController.resolvedEWALanczosSettings(choice: nil))
        XCTAssertNil(AetherPlaybackController.resolvedEWALanczosSettings(choice: ""))
        XCTAssertNil(AetherPlaybackController.resolvedEWALanczosSettings(choice: "off"))
        XCTAssertNil(AetherPlaybackController.resolvedEWALanczosSettings(choice: "invalid"))

        XCTAssertEqual(
            AetherPlaybackController.resolvedEWALanczosSettings(choice: "ewaLanczos"),
            EWALanczosSettings(filter: .ewaLanczos)
        )
        XCTAssertEqual(
            AetherPlaybackController.resolvedEWALanczosSettings(choice: "ewaLanczosSharp"),
            EWALanczosSettings(filter: .ewaLanczosSharp)
        )
        XCTAssertEqual(
            AetherPlaybackController.resolvedEWALanczosSettings(choice: "ewaLanczos4Sharpest"),
            EWALanczosSettings(filter: .ewaLanczos4Sharpest)
        )

        let separable = AetherPlaybackController.formatUpscaleSummary(
            scaler: .lanczos,
            ewaLanczos: nil,
            mlScale: nil,
            sourceSize: CGSize(width: 1920, height: 1080),
            targetSize: CGSize(width: 3840, height: 2160),
            degraded: false,
            disabledReason: nil
        )
        XCTAssertEqual(separable, "Lanczos-3 · 1920×1080 → 3840×2160")

        let ewaSharp = AetherPlaybackController.formatUpscaleSummary(
            scaler: .lanczos,
            ewaLanczos: EWALanczosSettings(filter: .ewaLanczosSharp),
            mlScale: nil,
            sourceSize: CGSize(width: 1280, height: 720),
            targetSize: CGSize(width: 3840, height: 2160),
            degraded: false,
            disabledReason: nil
        )
        XCTAssertEqual(ewaSharp, "EWA Lanczos Sharp · 1280×720 → 3840×2160")
    }

    func testBitstreamPassthroughProgressiveDeinterlaceAndFastVODStartOptions() {
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.hdmiBitstreamPassthrough))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.hdmiBitstreamDTSHDHighBitRate))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.progressiveDeinterlacing))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.fastVODStart))

        // HDMI bitstream passthrough presets & codec sets
        let off = AetherPlaybackController.resolvedBitstreamPassthrough(choice: nil)
        XCTAssertFalse(off.standard)
        XCTAssertFalse(off.lossless)
        XCTAssertEqual(AetherPlaybackController.resolvedBitstreamPassthrough(choice: "off").standard, false)
        XCTAssertEqual(AetherPlaybackController.resolvedBitstreamPassthrough(choice: "compressed").standard, true)
        XCTAssertEqual(AetherPlaybackController.resolvedBitstreamPassthrough(choice: "compressed").lossless, false)
        XCTAssertEqual(AetherPlaybackController.resolvedBitstreamPassthrough(choice: "dtshd").standard, true)
        XCTAssertEqual(AetherPlaybackController.resolvedBitstreamPassthrough(choice: "dtshd").lossless, true)
        XCTAssertEqual(AetherPlaybackController.resolvedBitstreamPassthrough(choice: "truehd").standard, true)
        XCTAssertEqual(AetherPlaybackController.resolvedBitstreamPassthrough(choice: "truehd").lossless, true)
        XCTAssertEqual(AetherPlaybackController.resolvedBitstreamPassthrough(choice: "lossless").standard, true)
        XCTAssertEqual(AetherPlaybackController.resolvedBitstreamPassthrough(choice: "lossless").lossless, true)

        XCTAssertEqual(AetherPlaybackController.resolvedBitstreamPassthroughCodecs(choice: "off"), [])
        XCTAssertEqual(
            AetherPlaybackController.resolvedBitstreamPassthroughCodecs(choice: "compressed"),
            [.ac3, .eac3, .dts]
        )
        XCTAssertEqual(
            AetherPlaybackController.resolvedBitstreamPassthroughCodecs(choice: "dtshd"),
            [.ac3, .eac3, .dts, .dtsHD]
        )
        XCTAssertEqual(
            AetherPlaybackController.resolvedBitstreamPassthroughCodecs(choice: "truehd"),
            [.ac3, .eac3, .dts, .trueHD]
        )
        XCTAssertEqual(
            AetherPlaybackController.resolvedBitstreamPassthroughCodecs(choice: "lossless"),
            [.ac3, .eac3, .dts, .dtsHD, .trueHD]
        )

        // DTS-HD HBR (8-channel 192 kHz) only activates when full Lossless (.dtsHD + .trueHD) is enabled and storedValue is true
        XCTAssertFalse(AetherPlaybackController.resolvedBitstreamDTSHDHighBitRate(
            codecs: [.ac3, .eac3, .dts, .dtsHD],
            storedValue: true
        ))
        XCTAssertFalse(AetherPlaybackController.resolvedBitstreamDTSHDHighBitRate(
            codecs: [.ac3, .eac3, .dts, .trueHD],
            storedValue: true
        ))
        XCTAssertFalse(AetherPlaybackController.resolvedBitstreamDTSHDHighBitRate(
            codecs: [.ac3, .eac3, .dts, .dtsHD, .trueHD],
            storedValue: nil
        ))
        XCTAssertTrue(AetherPlaybackController.resolvedBitstreamDTSHDHighBitRate(
            codecs: [.ac3, .eac3, .dts, .dtsHD, .trueHD],
            storedValue: true
        ))

        // Progressive-aware deinterlacing defaults on and can be toggled off
        XCTAssertTrue(AetherPlaybackController.isProgressiveDeinterlacingEnabled(storedValue: nil))
        XCTAssertTrue(AetherPlaybackController.isProgressiveDeinterlacingEnabled(storedValue: true))
        XCTAssertFalse(AetherPlaybackController.isProgressiveDeinterlacingEnabled(storedValue: false))

        // Fast VOD start & seeking options
        XCTAssertTrue(AetherPlaybackController.isFastVODStartEnabled(storedValue: nil))
        let vodFast = AetherPlaybackController.resolvedFastVODStartOptions(
            enabled: true, isLive: false, sequentialOrigin: false
        )
        XCTAssertEqual(vodFast.sourceTailPrefetchBytes, 512 * 1024)
        XCTAssertTrue(vodFast.boundsResumedHeadFetch)
        XCTAssertEqual(vodFast.vodSegmentDuration, 2.0)
        XCTAssertTrue(vodFast.vodStartsPromptly)

        let vodSequential = AetherPlaybackController.resolvedFastVODStartOptions(
            enabled: true, isLive: false, sequentialOrigin: true
        )
        XCTAssertNil(vodSequential.sourceTailPrefetchBytes)
        XCTAssertTrue(vodSequential.boundsResumedHeadFetch)
        XCTAssertEqual(vodSequential.vodSegmentDuration, 2.0)
        XCTAssertTrue(vodSequential.vodStartsPromptly)

        let liveDisabled = AetherPlaybackController.resolvedFastVODStartOptions(
            enabled: true, isLive: true, sequentialOrigin: false
        )
        XCTAssertNil(liveDisabled.sourceTailPrefetchBytes)
        XCTAssertFalse(liveDisabled.boundsResumedHeadFetch)
        XCTAssertNil(liveDisabled.vodSegmentDuration)
        XCTAssertFalse(liveDisabled.vodStartsPromptly)

        let vodTurnedOff = AetherPlaybackController.resolvedFastVODStartOptions(
            enabled: false, isLive: false, sequentialOrigin: false
        )
        XCTAssertNil(vodTurnedOff.sourceTailPrefetchBytes)
        XCTAssertFalse(vodTurnedOff.boundsResumedHeadFetch)
        XCTAssertNil(vodTurnedOff.vodSegmentDuration)
        XCTAssertFalse(vodTurnedOff.vodStartsPromptly)

        // Debug HUD & Scene Info should surface IEC 61937 bitstream passthrough and specific stream-copy pipelines.
        XCTAssertEqual(
            AetherPlaybackController.audioDeliveryDescription(
                .streamCopy,
                decoder: "EAC3 → receiver (IEC 61937, 48 kHz)"
            ),
            "EAC3 → receiver (IEC 61937, 48 kHz)"
        )
        XCTAssertEqual(
            AetherPlaybackController.audioDeliveryDescription(
                .streamCopy,
                decoder: "Stream-copy (EAC3+JOC Atmos)"
            ),
            "Stream-copy (EAC3+JOC Atmos)"
        )
        XCTAssertEqual(
            AetherPlaybackController.audioDeliveryDescription(.streamCopy, decoder: nil),
            "Stream-copy (fMP4 bitstream preserved)"
        )
    }

    func testBinauralAudioSettingModesAndAudioShapingPrecedence() {
        XCTAssertEqual(AetherPlaybackController.defaultBinauralMode, "off")
        XCTAssertFalse(AetherPlaybackController.isBinauralAudioEnabled(mode: nil, isHeadphoneRoute: true))
        XCTAssertFalse(AetherPlaybackController.isBinauralAudioEnabled(mode: nil, isHeadphoneRoute: false))
        XCTAssertFalse(AetherPlaybackController.isBinauralAudioEnabled(mode: "invalid", isHeadphoneRoute: true))
        XCTAssertFalse(AetherPlaybackController.isBinauralAudioEnabled(mode: "off", isHeadphoneRoute: true))
        XCTAssertFalse(AetherPlaybackController.isBinauralAudioEnabled(mode: "headphones", isHeadphoneRoute: false))
        XCTAssertTrue(AetherPlaybackController.isBinauralAudioEnabled(mode: "headphones", isHeadphoneRoute: true))
        XCTAssertTrue(AetherPlaybackController.isBinauralAudioEnabled(mode: "always", isHeadphoneRoute: false))

        // Standard wired/Bluetooth headphones qualify for automatic binaural; AirPods with native
        // Spatial Audio enabled are excluded so they keep native Spatial Audio & E-AC-3 Atmos.
        XCTAssertTrue(PlaybackSystemMonitor.isBinauralHeadphoneRoute(outputs: [
            (portType: .bluetoothA2DP, isSpatialAudioEnabled: false)
        ]))
        XCTAssertTrue(PlaybackSystemMonitor.isBinauralHeadphoneRoute(outputs: [
            (portType: .bluetoothLE, isSpatialAudioEnabled: false)
        ]))
        XCTAssertTrue(PlaybackSystemMonitor.isBinauralHeadphoneRoute(outputs: [
            (portType: .headphones, isSpatialAudioEnabled: false)
        ]))
        XCTAssertFalse(PlaybackSystemMonitor.isBinauralHeadphoneRoute(outputs: [
            (portType: .bluetoothA2DP, isSpatialAudioEnabled: true)
        ]))
        XCTAssertFalse(PlaybackSystemMonitor.isBinauralHeadphoneRoute(outputs: [
            (portType: .bluetoothLE, isSpatialAudioEnabled: true)
        ]))
        XCTAssertFalse(PlaybackSystemMonitor.isBinauralHeadphoneRoute(outputs: [
            (portType: .bluetoothA2DP, isSpatialAudioEnabled: true),
            (portType: .headphones, isSpatialAudioEnabled: false)
        ]))
        XCTAssertFalse(PlaybackSystemMonitor.isBinauralHeadphoneRoute(outputs: [
            (portType: .HDMI, isSpatialAudioEnabled: false)
        ]))
        XCTAssertFalse(PlaybackSystemMonitor.isBinauralHeadphoneRoute(outputs: [
            (portType: .airPlay, isSpatialAudioEnabled: false)
        ]))

        let hdmiBinauralHeadphones = AetherPlaybackController.resolvedAudioShaping(
            dialogue: .off,
            reduceLoud: false,
            loudnessNormalizer: false,
            loudnessPreset: nil,
            preserveSubwooferBassInStereo: true,
            binauralMode: "headphones",
            isHeadphoneRoute: false,
            isStereoRoute: true
        )
        XCTAssertFalse(hdmiBinauralHeadphones.binaural)
        XCTAssertEqual(hdmiBinauralHeadphones.maxChannels, 2)
        XCTAssertEqual(hdmiBinauralHeadphones.lfeMixDB, 0.0)

        let activeBinaural = AetherPlaybackController.resolvedAudioShaping(
            dialogue: .enhance,
            reduceLoud: false,
            loudnessNormalizer: true,
            loudnessPreset: "night",
            preserveSubwooferBassInStereo: true,
            binauralMode: "headphones",
            isHeadphoneRoute: true,
            isStereoRoute: true
        )
        XCTAssertTrue(activeBinaural.binaural)
        XCTAssertNil(activeBinaural.maxChannels)
        XCTAssertNil(activeBinaural.lfeMixDB)
        XCTAssertEqual(activeBinaural.dialogueGainDB, 3.0)
        XCTAssertEqual(activeBinaural.loudnessTargetLUFS, -20.0)
    }

    func testPreserveSubwooferBassFoldsOnlyOnStereoRoutes() {
        func shaping(preserveBass: Bool, isStereoRoute: Bool, dialogue: EnhanceDialogueMode = .off) -> AudioShaping {
            AetherPlaybackController.resolvedAudioShaping(
                dialogue: dialogue,
                reduceLoud: false,
                loudnessNormalizer: false,
                loudnessPreset: nil,
                preserveSubwooferBassInStereo: preserveBass,
                binauralMode: "off",
                isHeadphoneRoute: false,
                isStereoRoute: isStereoRoute
            )
        }

        let stereo = shaping(preserveBass: true, isStereoRoute: true)
        XCTAssertEqual(stereo.maxChannels, 2)
        XCTAssertEqual(stereo.lfeMixDB, 0.0)

        // #970: inactive shaping is what keeps E-AC-3 Atmos stream-copied to a receiver.
        let multichannel = shaping(preserveBass: true, isStereoRoute: false)
        XCTAssertEqual(multichannel, AudioShaping())
        XCTAssertFalse(multichannel.isActive)

        // The other processing still applies there, without the channel cap.
        let dialogueOnMultichannel = shaping(preserveBass: true, isStereoRoute: false, dialogue: .enhance)
        XCTAssertEqual(dialogueOnMultichannel, AudioShaping(dialogueGainDB: 3.0))

        XCTAssertEqual(shaping(preserveBass: false, isStereoRoute: true), AudioShaping())
    }

    func testStereoRouteReadsTheMaximumChannelCount() {
        XCTAssertTrue(PlaybackSystemMonitor.isStereoRoute(maximumOutputChannels: 1, isSpatialAudioEnabled: false))
        XCTAssertTrue(PlaybackSystemMonitor.isStereoRoute(maximumOutputChannels: 2, isSpatialAudioEnabled: false))
        XCTAssertFalse(PlaybackSystemMonitor.isStereoRoute(maximumOutputChannels: 6, isSpatialAudioEnabled: false))
        XCTAssertFalse(PlaybackSystemMonitor.isStereoRoute(maximumOutputChannels: 8, isSpatialAudioEnabled: false))
        XCTAssertFalse(PlaybackSystemMonitor.isStereoRoute(maximumOutputChannels: 32, isSpatialAudioEnabled: false))
        XCTAssertFalse(PlaybackSystemMonitor.isStereoRoute(maximumOutputChannels: 2, isSpatialAudioEnabled: true))
        // Unknown: leave the sound alone.
        XCTAssertFalse(PlaybackSystemMonitor.isStereoRoute(maximumOutputChannels: 0, isSpatialAudioEnabled: false))
    }

    func testRouteChangesReapplyShapingWhenBassPreservationIsOn() {
        XCTAssertTrue(AetherPlaybackController.audioShapingDependsOnRoute(binauralMode: "off", preserveSubwooferBassInStereo: true))
        XCTAssertTrue(AetherPlaybackController.audioShapingDependsOnRoute(binauralMode: "headphones", preserveSubwooferBassInStereo: false))
        XCTAssertFalse(AetherPlaybackController.audioShapingDependsOnRoute(binauralMode: "off", preserveSubwooferBassInStereo: false))
        XCTAssertFalse(AetherPlaybackController.audioShapingDependsOnRoute(binauralMode: "always", preserveSubwooferBassInStereo: false))
    }

    func testAudioOutputTelemetrySurfacesChannelsShapingAndStereoFoldWarning() {
        let flacUnshaped = AetherPlaybackController.audioOutputTelemetry(
            sourceChannels: 8,
            delivery: .bridged,
            pipeline: "TRUEHD → FLAC bridge",
            shaping: AudioShaping(),
            shapingState: .off,
            route: "TV Speakers · 0 changes"
        )
        XCTAssertEqual(flacUnshaped.outputFormat, "Surround (7.1ch)")
        XCTAssertNil(flacUnshaped.shapingDetail)
        XCTAssertFalse(flacUnshaped.stereoFoldedWarning)

        let eac3Bridge = AetherPlaybackController.audioOutputTelemetry(
            sourceChannels: 8,
            delivery: .bridged,
            pipeline: "TRUEHD → EAC3 bridge",
            shaping: AudioShaping(),
            shapingState: .off,
            route: "TV Speakers · 0 changes"
        )
        XCTAssertEqual(eac3Bridge.outputFormat, "Surround (5.1ch)")
        XCTAssertNil(eac3Bridge.shapingDetail)
        XCTAssertFalse(eac3Bridge.stereoFoldedWarning)

        let dialogueShaped = AetherPlaybackController.audioOutputTelemetry(
            sourceChannels: 6,
            delivery: .bridged,
            pipeline: "AC3 → FLAC bridge (shaped)",
            shaping: AudioShaping(dialogueGainDB: 3.0, compressor: .night),
            shapingState: .applied,
            route: "TV Speakers · 0 changes"
        )
        XCTAssertEqual(dialogueShaped.outputFormat, "Surround (5.1ch)")
        XCTAssertEqual(dialogueShaped.shapingDetail, "Dialogue +3 dB · Night mode")
        XCTAssertFalse(dialogueShaped.stereoFoldedWarning)

        let stereoFoldHDMI = AetherPlaybackController.audioOutputTelemetry(
            sourceChannels: 8,
            delivery: .bridged,
            pipeline: "TRUEHD → FLAC bridge (shaped)",
            shaping: AudioShaping(maxChannels: 2, lfeMixDB: 0.0),
            shapingState: .applied,
            route: "TV Speakers · 0 changes"
        )
        XCTAssertEqual(stereoFoldHDMI.outputFormat, "Stereo (2.0ch) · folded from 8ch")
        XCTAssertEqual(stereoFoldHDMI.shapingDetail, "Stereo + LFE fold")
        XCTAssertTrue(stereoFoldHDMI.stereoFoldedWarning)

        let binauralHeadphones = AetherPlaybackController.audioOutputTelemetry(
            sourceChannels: 8,
            delivery: .bridged,
            pipeline: "TRUEHD Atmos → APAC 9.1.6 (shaped)",
            shaping: AudioShaping(binaural: true),
            shapingState: .applied,
            route: "Headphones · 0 changes"
        )
        XCTAssertEqual(binauralHeadphones.outputFormat, "Stereo (2.0ch binaural)")
        XCTAssertEqual(binauralHeadphones.shapingDetail, "Binaural")
        XCTAssertFalse(binauralHeadphones.stereoFoldedWarning)

        let spatialBed = AetherPlaybackController.audioOutputTelemetry(
            sourceChannels: 8,
            delivery: .bridged,
            pipeline: "TrueHD Atmos → APAC 9.1.6",
            shaping: AudioShaping(),
            shapingState: .off,
            route: "HDMI · 0 changes"
        )
        XCTAssertEqual(spatialBed.outputFormat, "9.1.6 Atmos bed")
        XCTAssertNil(spatialBed.shapingDetail)
        XCTAssertFalse(spatialBed.stereoFoldedWarning)

        let unavailableShaping = AetherPlaybackController.audioOutputTelemetry(
            sourceChannels: 6,
            delivery: .playerManaged,
            pipeline: nil,
            shaping: AudioShaping(maxChannels: 2, lfeMixDB: 0.0),
            shapingState: .unavailable,
            route: "TV Speakers · 0 changes"
        )
        XCTAssertEqual(unavailableShaping.outputFormat, "Surround (5.1ch)")
        XCTAssertEqual(unavailableShaping.shapingDetail, "Unavailable (bypassed)")
        XCTAssertFalse(unavailableShaping.stereoFoldedWarning)

        let dropped = AetherPlaybackController.audioOutputTelemetry(
            sourceChannels: 6,
            delivery: .droppedNoPipeline,
            pipeline: nil,
            shaping: AudioShaping(dialogueGainDB: 3.0),
            shapingState: .off,
            route: "TV Speakers · 0 changes"
        )
        XCTAssertNil(dropped.outputFormat)
        XCTAssertNil(dropped.shapingDetail)
        XCTAssertFalse(dropped.stereoFoldedWarning)
    }

    func testHDR10ToneMappingTargetPeakOptionsAndSummary() {
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.hdr10ToneMapTargetPeakNits))

        XCTAssertNil(AetherPlaybackController.resolvedVideoProcessingOptions(choice: nil, isSupported: true))
        XCTAssertNil(AetherPlaybackController.resolvedVideoProcessingOptions(choice: "", isSupported: true))
        XCTAssertNil(AetherPlaybackController.resolvedVideoProcessingOptions(choice: "off", isSupported: true))
        XCTAssertNil(AetherPlaybackController.resolvedVideoProcessingOptions(choice: "OFF", isSupported: true))
        XCTAssertNil(AetherPlaybackController.resolvedVideoProcessingOptions(choice: "invalid", isSupported: true))
        XCTAssertNil(AetherPlaybackController.resolvedVideoProcessingOptions(choice: "0", isSupported: true))
        XCTAssertNil(AetherPlaybackController.resolvedVideoProcessingOptions(choice: "50", isSupported: true))
        XCTAssertNil(AetherPlaybackController.resolvedVideoProcessingOptions(choice: "10000", isSupported: true))

        // A preference synced from tvOS 26+ must not activate tone mapping on an older OS.
        XCTAssertNil(AetherPlaybackController.resolvedVideoProcessingOptions(choice: "600", isSupported: false))

        for preset in [300, 400, 600, 800, 1000, 1500] {
            let resolved = AetherPlaybackController.resolvedVideoProcessingOptions(
                choice: "\(preset)",
                isSupported: true
            )
            XCTAssertEqual(resolved, VideoProcessingOptions(targetPeakNits: Double(preset)))
        }

        XCTAssertNil(AetherPlaybackController.videoProcessingSummary(nil))
        let masteringSummary = AetherPlaybackController.formatVideoProcessingSummary(
            stages: [.toneMap],
            sourcePeakNits: 4000,
            sourcePeak: .mastering,
            targetPeakNits: 600,
            disabledReason: nil
        )
        XCTAssertEqual(masteringSummary, "BT.2390 · 4000 → 600 nits (mastering)")

        let maxCLLSummary = AetherPlaybackController.formatVideoProcessingSummary(
            stages: [.toneMap],
            sourcePeakNits: 1200,
            sourcePeak: .maxCLL,
            targetPeakNits: 800,
            disabledReason: nil
        )
        XCTAssertEqual(maxCLLSummary, "BT.2390 · 1200 → 800 nits (maxCLL)")

        let disabledSummary = AetherPlaybackController.formatVideoProcessingSummary(
            stages: [.toneMap],
            sourcePeakNits: 4000,
            sourcePeak: .mastering,
            targetPeakNits: 600,
            disabledReason: "HDR10+ metadata in the stream"
        )
        XCTAssertEqual(disabledSummary, "Disabled (HDR10+ metadata in the stream)")

        let debug = PlaybackDebugInfo(videoToneMapping: masteringSummary)
        XCTAssertEqual(debug.videoToneMapping, masteringSummary)
    }

    func testDynamicRangeStateDebugAndSceneFormatting() {
        let confirmedHDR10Plus = AetherPlaybackController.formattedDynamicRangeState(
            .confirmed(.hdr10Plus),
            sourceFormat: .hdr10Plus,
            dolbyVisionProfile: nil
        )
        XCTAssertEqual(confirmedHDR10Plus.sourceLabel, "HDR10+")
        XCTAssertEqual(confirmedHDR10Plus.range, "HDR10+")

        let unconfirmedDVToHDR10Plus = AetherPlaybackController.formattedDynamicRangeState(
            .unconfirmedSent(.hdr10Plus),
            sourceFormat: .dolbyVision,
            dolbyVisionProfile: 8,
            compatID: 1
        )
        XCTAssertEqual(unconfirmedDVToHDR10Plus.sourceLabel, "Dolby Vision P8.1")
        XCTAssertEqual(unconfirmedDVToHDR10Plus.range, "Dolby Vision P8.1 → HDR10+ (unconfirmed)")

        let strippedP82ToSDR = AetherPlaybackController.formattedDynamicRangeState(
            .confirmed(.sdr),
            sourceFormat: .dolbyVision,
            dolbyVisionProfile: 8,
            compatID: 2
        )
        XCTAssertEqual(strippedP82ToSDR.range, "Dolby Vision P8.2 → SDR")

        XCTAssertEqual(
            AetherPlaybackController.sceneDynamicRangeLabel(.confirmed(.hdr10Plus), isDolbyVisionSource: false),
            "HDR10+"
        )
        XCTAssertEqual(
            AetherPlaybackController.sceneDynamicRangeLabel(.unconfirmedSent(.dolbyVision), isDolbyVisionSource: true),
            "Dolby Vision (Unconfirmed)"
        )
        XCTAssertEqual(
            AetherPlaybackController.sceneDynamicRangeLabel(.confirmed(.sdr), isDolbyVisionSource: true),
            "Dolby Vision → SDR"
        )
    }

    func testDolbyVisionOnHDR10ModesFELDefaultAndMatchContentResolution() {
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.dolbyVisionOnHDR10Mode))

        // Default and explicit "hdr10PlusFirst" on an HDR10-only TV force DV while yielding to HDR10+.
        let defaultNonDV = AetherPlaybackController.resolvedDolbyVisionOnHDR10Configuration(
            mode: nil,
            panelPresentsDolbyVision: false,
            isLive: false,
            isRemoteHLS: false,
            sourceSupportsHDR10PlusPreflight: true
        )
        XCTAssertEqual(
            defaultNonDV,
            .init(
                dolbyVisionHandling: .automatic,
                forceDolbyVisionOnNonDVDisplay: true,
                preferHDR10PlusOverForcedDolbyVision: true
            )
        )

        let explicitHDR10PlusFirst = AetherPlaybackController.resolvedDolbyVisionOnHDR10Configuration(
            mode: "hdr10PlusFirst",
            panelPresentsDolbyVision: false,
            isLive: false,
            isRemoteHLS: false,
            sourceSupportsHDR10PlusPreflight: true
        )
        XCTAssertEqual(explicitHDR10PlusFirst, defaultNonDV)

        // "on" forces DV even when HDR10+ is present.
        let forcedOn = AetherPlaybackController.resolvedDolbyVisionOnHDR10Configuration(
            mode: "on",
            panelPresentsDolbyVision: false,
            isLive: false,
            isRemoteHLS: false,
            sourceSupportsHDR10PlusPreflight: true
        )
        XCTAssertEqual(
            forcedOn,
            .init(
                dolbyVisionHandling: .automatic,
                forceDolbyVisionOnNonDVDisplay: true,
                preferHDR10PlusOverForcedDolbyVision: false
            )
        )

        // "off" disables forced DV and preserves base-layer HDR10+ signaling for eligible VOD sources.
        let offVOD = AetherPlaybackController.resolvedDolbyVisionOnHDR10Configuration(
            mode: "off",
            panelPresentsDolbyVision: false,
            isLive: false,
            isRemoteHLS: false,
            sourceSupportsHDR10PlusPreflight: true
        )
        XCTAssertEqual(
            offVOD,
            .init(
                dolbyVisionHandling: .hdr10BaseLayerOnly,
                forceDolbyVisionOnNonDVDisplay: false,
                preferHDR10PlusOverForcedDolbyVision: false
            )
        )

        let offLive = AetherPlaybackController.resolvedDolbyVisionOnHDR10Configuration(
            mode: "off",
            panelPresentsDolbyVision: false,
            isLive: true,
            isRemoteHLS: false,
            sourceSupportsHDR10PlusPreflight: true
        )
        XCTAssertEqual(
            offLive,
            .init(
                dolbyVisionHandling: .automatic,
                forceDolbyVisionOnNonDVDisplay: false,
                preferHDR10PlusOverForcedDolbyVision: false
            )
        )

        // On a native Dolby Vision display, forced-DV flags are always inert regardless of mode.
        for mode in [nil, "hdr10PlusFirst", "on", "off"] {
            let dvDisplay = AetherPlaybackController.resolvedDolbyVisionOnHDR10Configuration(
                mode: mode,
                panelPresentsDolbyVision: true,
                isLive: false,
                isRemoteHLS: false,
                sourceSupportsHDR10PlusPreflight: true
            )
            XCTAssertEqual(
                dvDisplay,
                .init(
                    dolbyVisionHandling: .automatic,
                    forceDolbyVisionOnNonDVDisplay: false,
                    preferHDR10PlusOverForcedDolbyVision: false
                )
            )
        }

        // FEL curve folding defaults to enabled (matching AetherEngine / Sodalite).
        XCTAssertTrue(AetherPlaybackController.resolvedFoldsDolbyVisionFEL(nil))
        XCTAssertTrue(AetherPlaybackController.resolvedFoldsDolbyVisionFEL(true))
        XCTAssertFalse(AetherPlaybackController.resolvedFoldsDolbyVisionFEL(false))

        // Match Content prefers live AVDisplayManager readout over fallback.
        XCTAssertTrue(AetherPlaybackController.resolvedMatchContentEnabled(systemMatchContent: true, fallback: false))
        XCTAssertFalse(AetherPlaybackController.resolvedMatchContentEnabled(systemMatchContent: false, fallback: true))
        XCTAssertTrue(AetherPlaybackController.resolvedMatchContentEnabled(systemMatchContent: nil, fallback: true))
        XCTAssertFalse(AetherPlaybackController.resolvedMatchContentEnabled(systemMatchContent: nil, fallback: false))

        // Debug overlay strings differentiate DV route, FEL fold state, and tone-map state.
        XCTAssertEqual(
            AetherPlaybackController.dolbyVisionRouteDescription(
                sourceProfile: 7,
                compatID: 6,
                conversion: .profile7ToProfile81,
                felComposedFrameCount: nil,
                elType: "FEL",
                felStateLabel: "Fold Off · Mode 2",
                deliveryLabel: "Native DV"
            ),
            "P7→8.1 (Fold Off · Mode 2) · Native DV"
        )
        XCTAssertEqual(
            AetherPlaybackController.dolbyVisionRouteDescription(
                sourceProfile: 7,
                compatID: 6,
                conversion: .profile7ToProfile81,
                felComposedFrameCount: nil,
                elType: "FEL",
                felStateLabel: "FEL Curve Fold",
                deliveryLabel: "Forced DV (P5→HDR10)"
            ),
            "P7→8.1 (FEL Curve Fold) · Forced DV (P5→HDR10)"
        )
        XCTAssertEqual(
            AetherPlaybackController.dolbyVisionRouteDescription(
                sourceProfile: 8,
                compatID: 1,
                conversion: nil,
                felComposedFrameCount: nil,
                deliveryLabel: "Yielded to HDR10+"
            ),
            "P8.1 (HDR10) · Yielded to HDR10+"
        )
        XCTAssertEqual(
            AetherPlaybackController.videoProcessingSummary(
                nil,
                skipReason: "1000 ≤ 1000 nits",
                configuredTargetNits: 1000,
                isPlainHDR10Source: true
            ),
            "Skipped (1000 ≤ 1000 nits) · target 1000 nits"
        )
        XCTAssertEqual(
            AetherPlaybackController.videoProcessingSummary(
                nil,
                skipReason: nil,
                configuredTargetNits: nil,
                isPlainHDR10Source: true
            ),
            "Off"
        )
    }

    func testProfile7HDR10BaseLayerAndFELFoldStateLabelHelpers() {
        let dvPanelProfile7 = AetherPlaybackController.resolvedDolbyVisionOnHDR10Configuration(
            mode: "hdr10PlusFirst",
            panelPresentsDolbyVision: true,
            isLive: false,
            isRemoteHLS: false,
            sourceSupportsHDR10PlusPreflight: true,
            profile7HDR10BaseLayer: true
        )
        XCTAssertEqual(
            dvPanelProfile7,
            .init(
                dolbyVisionHandling: .baseLayerOnlyForProfile7,
                forceDolbyVisionOnNonDVDisplay: false,
                preferHDR10PlusOverForcedDolbyVision: false
            )
        )

        let hdr10PanelOffPreferHDR10Plus = AetherPlaybackController.resolvedDolbyVisionOnHDR10Configuration(
            mode: "off",
            panelPresentsDolbyVision: false,
            isLive: false,
            isRemoteHLS: false,
            sourceSupportsHDR10PlusPreflight: true,
            profile7HDR10BaseLayer: true
        )
        XCTAssertEqual(hdr10PanelOffPreferHDR10Plus.dolbyVisionHandling, .hdr10BaseLayerOnly)

        XCTAssertEqual(
            AetherPlaybackController.resolvedDolbyVisionFELStateLabel(
                isDualLayerActive: true,
                felComposedFrameCount: nil,
                foldState: .off(.loadOption),
                fallbackLabel: "Composed (Metal)"
            ),
            "Composed (Metal)"
        )
        XCTAssertEqual(
            AetherPlaybackController.resolvedDolbyVisionFELStateLabel(
                isDualLayerActive: false,
                felComposedFrameCount: nil,
                foldState: .active,
                fallbackLabel: nil
            ),
            "FEL Curve Fold"
        )
        XCTAssertEqual(
            AetherPlaybackController.resolvedDolbyVisionFELStateLabel(
                isDualLayerActive: false,
                felComposedFrameCount: nil,
                foldState: .paused(.displayWithoutDolbyVision),
                fallbackLabel: nil
            ),
            "Fold Paused · No DV Display"
        )
        XCTAssertEqual(
            AetherPlaybackController.resolvedDolbyVisionFELStateLabel(
                isDualLayerActive: false,
                felComposedFrameCount: nil,
                foldState: .failed,
                fallbackLabel: nil
            ),
            "Fold Failed · Stream Mapping"
        )
        XCTAssertEqual(
            AetherPlaybackController.resolvedDolbyVisionFELStateLabel(
                isDualLayerActive: false,
                felComposedFrameCount: nil,
                foldState: .off(.separateAudioSource),
                fallbackLabel: nil
            ),
            "Fold Off · External Audio"
        )
    }

    @MainActor
    func testAetherPlaybackControllerDeactivatesAudioSessionOnStop() throws {
        let controller = try XCTUnwrap(AetherPlaybackController(engine: try AetherEngine()))
        XCTAssertTrue(controller.engine.deactivatesAudioSessionOnStop)
    }

    func testDecodeDTSXAndLineArtSettingsResolution() {
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.hdmiBitstreamDecodeDTSX))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.upscaleLineArtMode))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.upscaleLineArtSize))

        XCTAssertFalse(AetherPlaybackController.resolvedBitstreamDecodeDTSX(codecs: [], storedValue: true))
        XCTAssertFalse(AetherPlaybackController.resolvedBitstreamDecodeDTSX(codecs: BitstreamCodec.compressed, storedValue: nil))
        XCTAssertTrue(AetherPlaybackController.resolvedBitstreamDecodeDTSX(codecs: BitstreamCodec.compressed, storedValue: true))
        XCTAssertTrue(AetherPlaybackController.resolvedBitstreamDecodeDTSX(codecs: BitstreamCodec.compressed.union([.dtsHD]), storedValue: true))

        XCTAssertEqual(
            AetherPlaybackController.resolvedLineArtSettings(modeChoice: nil, sizeChoice: nil),
            LineArtSettings(mode: .restore, size: .small)
        )
        XCTAssertEqual(
            AetherPlaybackController.resolvedLineArtSettings(modeChoice: "restoreSoft", sizeChoice: "medium"),
            LineArtSettings(mode: .restoreSoft, size: .medium)
        )
        XCTAssertEqual(
            AetherPlaybackController.resolvedLineArtSettings(modeChoice: "denoise", sizeChoice: "large"),
            LineArtSettings(mode: .denoise, size: .large)
        )
        XCTAssertEqual(
            AetherPlaybackController.resolvedLineArtSettings(modeChoice: "upscaleOnly", sizeChoice: "invalid"),
            LineArtSettings(mode: .upscaleOnly, size: .small)
        )

        let swPathSummary = AetherPlaybackController.formatUpscaleSummary(
            scaler: .lanczos,
            ewaLanczos: nil,
            mlScale: nil,
            sourceSize: CGSize(width: 1920, height: 1080),
            targetSize: CGSize(width: 3840, height: 2160),
            degraded: false,
            disabledReason: nil,
            holdsSoftwarePath: true
        )
        XCTAssertEqual(swPathSummary, "Lanczos-3 · 1920×1080 → 3840×2160 · SW Path")
    }
}
