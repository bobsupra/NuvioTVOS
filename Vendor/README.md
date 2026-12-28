# Vendored playback dependencies

## AetherEngine (upstream main snapshot 4b183146b after 7.86.0)

Local pin of [AetherEngine upstream main snapshot 4b183146b](https://github.com/superuser404notfound/AetherEngine/commit/4b183146b5c1f938438f101b56b9c517677ee767) (including `7.86.0`, PRs `#1314`, `#1317`, `#1318`, `#1319`, `#1331`, `#1349`–`#1357`, `#1371` TrueHD back-to-back MAT bursts in loud passages, `#1374` refused 8-ch transport rebuilds, `#1377` opt-in `audioBitstreamMediaClock` & `audioBitstreamDecodesDTSX`, `#1378`, `#1379`, `#1382`, `#1384` public-API stereo HDMI clock + `BitstreamMediaClock` trait, `#1385` Play/Pause resumes paused bitstream titles, `#1386` Dolby Vision on the software host, `#1392`, `#1393` media services reset wait, `#1394` Matroska seek without Cues, `#1397` fill zoom keeps line art/SD ML upscale, `#1399` `upscaleYieldsToAtmos`, `#1402` upscaled AirPlay route changes, `#1408` picture area survey, `#1410` & `#1419` shared Picture in Picture session across items/engines, `#1412` start-position prewarm, `#1417` live catch-up burst `HOLD-BACK`, `#1421` DV over HDR10+ label on Mac, and `AE#1344` packed AC-3/E-AC-3 live ingest). Imports remain rewritten to the namespaced FFmpeg modules below, and Nuvio's static product, six enabled default traits (`TrueHDObjectAudio`, `DTSXObjectAudio`, `DualLayerDolbyVision`, `DolbyVisionFelCurves`, `DolbyVisionStillReshaping`, and `BitstreamMediaClock`), local FFmpeg path dependency, and host integration patches are retained. Recent upstream upgrades incorporate:
- `LoadOptions.transcodesVideoForAirPlayReceiver` (AE#1216), live HLS fMP4/CMAF (`EXT-X-MAP`) ingest in `HLSLiveIngestReader`, per-tune isolated sessions, and AirPlay/loopback lifecycle fixes (AE#1213, AE#1217, AE#1150).
- `LoadOptions.softwarePathHardwareDecode` (PR #1163), H.264 4:2:2/4:4:4 & HDR tvOS routing policy, `LoadOptions.dolbyVisionHandling = .baseLayerOnlyForProfile7` (AE#1157), `dolbyVisionFoldState` (AE#1158), and per-scene keyframe FEL curve refitting & reduced memory (AE#1209, AE#1156).
- `rebufferProgress` + `LoadOptions.liveRebufferResumeSeconds` (AE#1168), `LoadOptions.readsContainerAttachmentsAtFirstFrame` (AE#1202), `LoadOptions.detourBlockBudgetSeconds`, `LoadOptions.decryption` (`ClearKeyDecryption` AE#1180), `EngineNetwork.proxyConfigurations` (AE#1196), `sourceVideoStereoLayout` (PR #1154), `failureDisposition(of:event:)` (AE#1151), `SystemCaptionRequest.trackID`, and `$airPlayRouteAwaitsLoad`.
- 7.1.4 / 9.1.6 full-width linear PCM playback (`chnl` box, AE#1199), wide-speaker stereo fold fix (AE#1197), Blu-ray playlist open/switch & metadata (`discPlaylist`, `selectTitle(playlist:)`, `probe(discTitleID:)`, `TitleInfo.clips`/`streams`, play-item clip cuts AE#1169/1171/1172), local `file://` `.mpd` DASH manifests (AE#1181), DASH parallel subsegment open & seek cancellation (AE#1212, AE#1219), MKV/MP4 AAC priming sync (Sodalite#267), damaged-stretch silence/skip repair (PR #1175, AE#1208), and non-UTF-8 subtitle charset transcoding (PR #1164).
- Remote HLS timeline origin offset (`LoadOptions.timelineOrigin`, `#EXT-X-GAP` prefixing, `timelineGapSeek`), native subtitle selection state publishing (`nativeSubtitleSelectionState`, AE#1141), black-bar crop/fill geometry & scanner (`PictureAreaScanner`, `PictureFillGeometry`, `setFillPictureArea(_:animated:)`), Apple TV 4K AV1 `dav1d` routing (AE#1144), progressive range streaming (#1007), line-art upscale shader (#1039), and binaural headphones (`AudioShaping.binaural`).

Nuvio's custom remote playback startup patches, frame extraction (`thumbnail`/`boundedLocalStill` guards, 1920px analysis cap / 960px CPU reshape cap, persistent capture fallback), disc image hints, Dav1d decode tuning policy, HDR tone-mapping scrub preview pipeline, synchronized external audio track support, audio processing DSP extensions, live HLS recovery/diagnostics, and local spatial audio bridge failure reporting are fully preserved.

These local performance patches must survive a rebase as well, all listed in `Vendor/AetherEngine/CHANGELOG.md` under Unreleased:
- The persistent thumbnail output (`captureCurrentVideoFrame`) asks AVFoundation for a picture 480 pixels wide (`NativeVideoOutputPolicy.persistentCaptureSize`, `SessionLoadContract.videoFrameCaptureSize`) instead of converting every decoded frame at source size.
- The pump's "relaxed QoS is slower than real time" verdict (AE#850) is held per session (`PumpRelaxationVerdict`, handed to every producer in `HLSVideoEngine.makeProducer`), so a seek or revive does not re-measure it.
- Bounded VOD range refills in `AVIOReader` (`sourceOutrunsConsumer`) fit the remaining window room (`winHighWater - keptAhead` plus any AE#958 check overlap) after hitting high-water backpressure, so fast origins (including the local playback disk cache) complete at `connEndedAtRangeEnd` instead of cancelling mid-32MB-range with loopback TCP resets.
- A landed seek drains subtitles every 50 ms until they reach the picture (`catchUpSubtitlesAfterLanding`, called from `closeSeekTicket`), instead of waiting for the 500 ms beat.
- The subtitle packet store does not evict packets its drain has not decoded yet, up to twice the per-stream cap (`SubtitlePacketStore.setUndecodedPositions`, called from `prepareSubtitleDrainTick`).

Retain the local spatial-bridge patch that reports persistent APAC encoding failures independently of successful TrueHD decoding, along with its regression tests. The patch is merged with the 7.40 bed-split renderer and its telemetry reporting.

Nuvio also retains its supplemental-codecs guard for non-Dolby-Vision displays, including the upstream Profile 7 to Profile 8.1 conversion. Explicit host DV assertions still enable the guarded route. The tagged API, architecture, and format docs are included for upstream documentation-consistency tests.

## FFmpegBuild 4.2.2 (namespaced upstream)

Local pin of [FFmpegBuild 4.2.2](https://github.com/superuser404notfound/FFmpegBuild/tree/4.2.2) (FFmpeg n9.1, dav1d 1.5.5, zimg 3.0.6, libzvbi 0.2.46; includes `4.2.1` faster `bwdecomb_videotoolbox` GPU path and `4.2.2` `bwdif` luma pairs). The upstream release ships the nine dynamic frameworks and SwiftPM targets under the `AetherLib*` namespace so they can embed next to MPVKit’s `Libav*` stack in the same app binary. The umbrella product is `AetherFFmpegBuild`.

| Upstream module | Nuvio module / framework |
|---|---|
| Libavcodec | AetherLibavcodec |
| Libavformat | AetherLibavformat |
| Libavutil | AetherLibavutil |
| Libswresample | AetherLibswresample |
| Libswscale | AetherLibswscale |
| Libavfilter | AetherLibavfilter |
| Libdav1d | AetherLibdav1d |
| Libzimg | AetherLibzimg |
| Libzvbi | AetherLibzvbi |

### Refreshing from upstream

1. Clone upstream FFmpegBuild at the desired tag into a temp dir.
2. For 3.0.0 and later, copy the already-namespaced `AetherLib*.xcframework` trees directly; do not run `namespace_ffmpegbuild.py` on them.
3. For older unprefixed releases, restore `Lib*.xcframework` trees and run `python3 Vendor/namespace_ffmpegbuild.py` once.
4. Rebase AetherEngine and retain its `../FFmpegBuild` path dependency and `import AetherLib*` names.

Keep the AetherEngine patch surface minimal so rebases stay manageable.

The Nuvio host enables TrueHD Atmos and DTS:X spatial rendering by default on tvOS 26+ using the user's chosen `SpatialSpeakerLayout` (default `9.1.6`, delivering multichannel 24-bit LPCM for direct routes such as AirPods Pro and HDMI, and APAC over AirPlay), and defaults `AudioShaping.binaural` headphone virtualization to `Headphones Only`. LibTrueHD remains pinned to 3.2.0. DTS:X standard-presentation heights come from FFmpegBuild's patched `dca` decoder; object presentations continue to use the ordinary audio bridge. Spatial rendering requires tvOS 26 or later and a supported 48 kHz VOD source. TrueHD uses the source's channel presentation split into a speaker bed. The engine retains its ordinary audio bridge for other content, including ordinary DTS-HD MA.

## LibTorrent (libtorrent 2.1.3, built here)

The P2P engine: libtorrent 2.1.3 with Nuvio's own Objective-C front `TorrentEngine`, as a static library for the Apple TV and its simulator. Sources of the front, the build scripts with pinned checksums, licenses and the settings worth knowing are in [`LibTorrent/engine`](LibTorrent/engine/README.md).
