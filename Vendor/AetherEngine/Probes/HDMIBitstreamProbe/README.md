# HDMIBitstreamProbe — AetherEngine Native HDMI Audio Bitstream Passthrough Research & POC

> [!CAUTION]
> **Phase 2.5 is a software-only probe.** The default policy blocks IEC 61937 data carried as PCM. Do not enable `allowPCMCarrierIEC61937` or run archived PCM-carrier experiments.
>
> A format accepted by an API, a `.rendering` status, submitted packets, or clock progress proves only software behavior. It does not prove HDMI bitstream output or AVR decoding. Software reports must keep physical AVR confirmation unknown/false.

---

## 1. Phase 1 Investigation Summary

### 1.1 tvOS 27.2 vs tvOS 26 SDK Audit (Public APIs Only)

Inspected locally against `AppleTVOS27.2.sdk` (Xcode 27.2, Build `27B52`) across `CoreAudioTypes`, `AudioToolbox`, `AVFAudio`, `AVFoundation`, `CoreAudio`, and `CoreMedia`:

- **No public tvOS 27 bitstream passthrough API exists.**
  - New tvOS 27 audio APIs are limited to asynchronous session activation (`AVAudioSession.activate(options:completionHandler:)`, `deactivate(options:completionHandler:)`), deactivation/interruption/resumption context notifications (`didBecomeActiveNotification`, `didBecomeInactiveNotification`, `resumptionRecommendationNotification`), `AVAudioNode.installAudioTap`, `AVReadOnlyAudioPCMBuffer` / `AVReadOnlyAudioCompressedBuffer`, MIDI 2.0 `connectMIDI`, `kAudioUnitType_HeadTrackingBinauralRenderer` (`'auht'`), `kReverbRoomType_OutdoorGeneral`, and `CMClockImplementsGetPreferredStartTimePattern`.
  - New tvOS 26 audio APIs include `AVAudioContentSource_Passthrough` (`AVAudioSettings.h`), `AVEncoderDynamicRangeControlConfigurationKey`, `AVEncoderASPFrequencyKey`, and Bluetooth microphone port extensions. Despite community speculation, `AVAudioContentSource_Passthrough` is an `AVAudioConverter` DRC/loudness encoder constant — **not** an HDMI bitstream passthrough switch.
- **macOS HAL APIs are unavailable on tvOS:**
  - `CoreAudio/AudioHardware.h` (`AudioObjectGetPropertyData`, `kAudioDevicePropertyHogMode`, `kAudioStreamPropertyAvailablePhysicalFormats`, `kAudioStreamPropertyPhysicalFormat`) does not exist in `AppleTVOS27.2.sdk`.
  - `kAudioUnitSubType_HALOutput` (`'ahal'`) and `kAudioUnitSubType_DefaultOutput` (`'def '`) are `#if !TARGET_OS_IPHONE` (macOS-only) in `AUComponent.h` and return `nil` from `AudioComponentFindNext` on tvOS.
- **Public tvOS output APIs available for probing:**
  1. `AVSampleBufferAudioRenderer` + `AVSampleBufferRenderSynchronizer`
  2. `AudioQueue` (`AudioQueueNewOutput`, `AudioQueueNewOutputWithDispatchQueue`, `kAudioQueueProperty_StreamDescription`, `kAudioQueueProperty_MagicCookie`, `kAudioQueueProperty_ChannelLayout`) — public on tvOS 9.0+.
  3. `AudioUnit` (`kAudioUnitSubType_RemoteIO` = `'rioc'`, `AudioOutputUnitStart/Stop`) — public on tvOS 9.0+.
  - *Note:* Internal symbols such as `_AudioQueueGetPassThroughFormats`, `_AQMEGetDeviceStreamFormats`, and `_AQMESetDeviceStreamFormat` appear in `AudioToolbox.tbd` but are **not** declared in any public header and are strictly off-limits.

### 1.2 Existing AetherEngine Audio Architecture Findings

Audited across `SoftwareEAC3Passthrough.swift`, `AudioOutput.swift`, `AudioSampleBuffers.swift`, `SoftwareAudioProducerFactory.swift`, `SoftwareAtmosRoute.swift`, `AtmosOutputActivator.swift`, `AudioRouteDescription.swift`, `SpatialAudioBridge.swift`, and `HLSVideoEngine+AudioRoute.swift`:

- **Session & channel routing:** `AVAudioSession` uses `.playback` / `.moviePlayback` / `.longFormAudio` with `setSupportsMultichannelContent(true)`. `setPreferredSampleRate` is **never** called in production AetherEngine today. Channel preference uses `RendererChannelPreference` (`wanted > 6 ? [wanted, 6] : [wanted]`) and restores launch baseline (`0`) on teardown.
- **32-channel & Dolby MAT HDMI route behavior:**
  - On tvOS 27 with Dolby Atmos enabled, HDMI sinks advertise `maximumOutputNumberOfChannels = 32` while a Dolby MAT carrier may report `outputNumberOfChannels = 2` alongside `renderingMode = .dolbyAtmos` (AE#520, PR #740).
  - `AtmosOutputActivator` loops `Resources/silent-atmos.mp4` in an `AVQueuePlayer` to keep HDMI sinks in MAT mode for 12/16-ch LPCM (`Atmos_7_1_4` / `Atmos_9_1_6`) and APAC output; releasing the player completely (`player = nil`) was required on tvOS 27.3 (#1081) because an idle player kept HDMI stuck in its 32-channel layout across subsequent 5.1 titles.
- **Compressed E-AC-3 JOC on tvOS 27 (`SoftwareEAC3AtmosDecoder.swift`):** A prior Apple TV 4K HDMI observation reported silence when compressed `ec-3` with its `dec3` magic cookie was submitted to `AVSampleBufferAudioRenderer`, even though the renderer reported `.rendering` without error. AetherEngine retains `SoftwareEAC3AtmosDecoder` (`ec+3` → 24-bit 7.1.4/9.1.6 LPCM) as its software decode path. Treat the device observation as historical and do not infer HDMI format from renderer state.
- **FFmpeg `spdif` muxer status:** `Vendor/FFmpegBuild` compiles with `--disable-muxers --enable-muxer=mp4 --enable-muxer=mov --enable-muxer=hls` — `spdifenc` is **not** compiled into `AetherLibavformat`. Therefore this probe implements a zero-dependency Swift IEC 61937 + Dolby MAT 2.0 packetizer verified byte-for-byte against FFmpeg `spdifenc.c`.

### 1.3 Reference Implementations & Industry Context

- **`mpv-player/mpv#18783` (Apple Silicon macOS CoreAudio HDMI):** Documented compressed CoreAudio physical stream FourCCs (`flags = 0x4C`, 2ch, 16-bit, `bpf = 4`):
  - `'cac3'` (`kAudioFormat60958AC3`): 48 kHz, `bpp = 6144`, `fpp = 1536` (AC-3 / DTS)
  - `'cec3'`: 192 kHz, `bpp = 24576`, `fpp = 6144` (E-AC-3)
  - `'cc+3'` / `'cd+3'`: 192 kHz, `bpp = 24576`, `fpp = 6144` (E-AC-3 + Dolby Atmos JOC)
  - `'mtct'` / `'mtc+'`: 768 kHz, `bpp = 61440`, `fpp = 15360` (Dolby TrueHD / MAT 2.0 / Atmos HBR, 24.576 Mbps)
- **FFmpeg `libavformat/spdifenc.c`:** Defines exact IEC 61937-3/-5/-9 framing, `Pd` units (bits for AC-3/DTS I-III; bytes for E-AC-3, DTS-IV aligned to `(len & 0xF) == 0x8`, and TrueHD MAT `61424`), DTS-IV `dtshd_start_code` + overflow core fallback, and TrueHD MAT 2.0 (`61440` B period, `mat_start_code` @ 0, `mat_middle_code` @ 30708, `mat_end_code` @ 61408, AU spacing `2560` B / 40 samples).
- **Unverified Native Player community report (Dec 16, 2026; `r/NativePlayer` `1ymln7c`):** Claims public-API bitstream passthrough of several codecs on tvOS 27. This probe has not reproduced or verified that report; it is context only.

---

## 2. Phase 2.5 Safe Build and Test

The probe is isolated from production AetherEngine and `tvosApp` playback. Phase 2.5 validates packetization and software-side guards; it does not attempt to prove HDMI output.

### 2.1 macOS Packetizer Tests

Run from this directory. These tests exercise framing and optional FFmpeg parity; they do not play audio:

```bash
swift test
```

### 2.2 tvOS Test Target Build

This compiles the device test target without running it or connecting to hardware:

```bash
xcodebuild build-for-testing \
  -project Device/HDMIBitstreamProbe.xcodeproj \
  -scheme HDMIBitstreamProbe \
  -destination 'generic/platform=tvOS' \
  CODE_SIGNING_ALLOWED=NO
```

### 2.3 Simulator Suite

To execute the device test target on a simulator, use a tvOS Simulator destination. The guided diagnostic is silent-only and requests five seconds per step. With no HDMI route, the run guard must report skips before discovery or playback; those skips are not successful hardware tests.

```bash
xcodebuild test \
  -project Device/HDMIBitstreamProbe.xcodeproj \
  -scheme HDMIBitstreamProbe \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation) (at 1080p)' \
  CODE_SIGNING_ALLOWED=NO
```

### 2.4 Physical Apple TV Run — Silent Guided Test

The guided test uses `audibleTone: false`, bundled silent fixtures only, and five seconds per active step. The Apple TV must be awake and on an HDMI route. The HDMI run guard skips playback on a non-HDMI route or after a route/session failure. TrueHD/DTS `'mtc+'` submission remains blocked. An external AVR/analyzer is needed only to confirm wire output; software status alone cannot establish physical confirmation.

Run only the guided silent test on the intended Apple TV, with the correct Xcode team configured:

```bash
cd Vendor/AetherEngine/Probes/HDMIBitstreamProbe
xcodebuild test \
  -project Device/HDMIBitstreamProbe.xcodeproj \
  -scheme HDMIBitstreamProbe \
  -derivedDataPath /private/tmp/hdmibitstreamprobe-derived-org.example.hdmiprobe \
  -destination 'platform=tvOS,id=REPLACE_WITH_APPLE_TV_UDID' \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=REPLACE_WITH_TEAM_ID \
  PROBE_BUNDLE_PREFIX=org.example.hdmiprobe \
  -only-testing:HDMIBitstreamProbeTests/HDMIBitstreamDeviceProbeTests/testSilentGuidedHDMIProbe
```

### 2.5 Experimental AVR Test (Explicit Opt-In — TrueHD & DTS Research)

The probe separates safe automated/baseline testing from intentional TrueHD & DTS AVR passthrough research:

| Test Mode | `'mtc+'` | Purpose | Entry Point |
|---|---|---|---|
| **Automated diagnostics** | **Blocked** | Safe regression testing | `xcodebuild test -scheme HDMIBitstreamProbe` (skips `ExperimentalAVRDeviceTest`) |
| **Standard guided test** | **Blocked** | Baseline HDMI capabilities | **Start Guided HDMI Baseline** button / `testSilentGuidedHDMIProbe` |
| **Experimental AVR test** | **Explicit opt-in** | TrueHD (`mtct`, `mtc+`) and DTS / DTS-HD passthrough research | **Test TrueHD & DTS Passthrough** button (opt-in toggle + low-volume warning) or `-scheme HDMIBitstreamProbeExperimentalAVR` |

Experimental AVR test safeguards:
- **HDMI-only enforcement** + explicit low-volume and risk opt-in.
- **Separate isolated experiments:** TrueHD `mtct` (768 kHz), TrueHD `mtc+` (768 kHz), TrueHD `mtc+` (48 kHz), DTS Core `cac3` (48 kHz), and DTS-HD MA / DTS:X `mtc+` (768 kHz).
- **Immediate stop, zero automatic retries** on automatic flush (`AVSampleBufferAudioRendererWasFlushedAutomatically`), renderer failure, or media-services reset (`mediaServicesWereReset`).
- **Pre-step atomic checkpointing** to `Library/Caches/HDMIBitstreamProbe/hdmi-experimental-avr-checkpoint.json` (restored automatically on app launch so results survive a crash or reset).
- **Genuine Blu-ray fixture detection:** Inspects TrueHD major sync (`0xF8726FBA`) and DTS ExSS (`0x64582025`) headers in `Documents/Samples/` or `Library/Caches/HDMIBitstreamProbe/Samples/` and transparently tags bundled core fallbacks.

```bash
cd Vendor/AetherEngine/Probes/HDMIBitstreamProbe
xcodebuild test \
  -project Device/HDMIBitstreamProbe.xcodeproj \
  -scheme HDMIBitstreamProbeExperimentalAVR \
  -derivedDataPath /private/tmp/hdmibitstreamprobe-derived-org.example.hdmiprobe \
  -destination 'platform=tvOS,id=REPLACE_WITH_APPLE_TV_UDID' \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=REPLACE_WITH_TEAM_ID \
  PROBE_BUNDLE_PREFIX=org.example.hdmiprobe
```

---

## 3. Phase 2.5 Results and Historical Investigation

### 3.1 Current Verification and Physical-Route Software Results (2026-12-17)

- `swift test`: **13/13 passed**. Generic tvOS `build-for-testing` succeeded. The tvOS 27.0 Simulator device-test class passed **8/8**; its `Speaker` route caused discovery and guided playback to skip before submitting packets.
- The single guided silent test passed on Apple TV 4K (3rd gen, `stua`; tvOS 27.2.1, build `24K157`). Its route snapshot was `HDMIOutput[ch=32]`, 48 kHz, 32 maximum/output channels, `renderingMode=notApplicable`, about 80 ms output latency and 20 ms I/O buffer. This describes the reported route only.
- Discovery rejected the compressed carriers `'cac3'`, `'cec3'`, `'cc+3'`, and `'mtct'`: AudioQueue returned `'fmt?'`; `AVSampleBufferAudioRenderer` failed its one-packet submission with `-11800` and underlying `'fmt?'`; RemoteIO format setting returned `noErr` but `AudioUnitInitialize` returned `'fmt?'`. The SBR discovery row for `'mtct'` was therefore a one-packet failure. The `'mtc+'` SBR path was explicitly blocked; no `'mtc+'` playback was submitted.
- The one-packet raw decoder-control SBR discovery rows for `'ac-3'` and `'ec-3'` reported `renderer=rendering` but `syncTime=0.000s`. In the five-second guided run, those raw decoder-control steps advanced for 168 packets to 4.852 s (`ac-3`) and 4.868 s (`ec-3`). That is sustained **local software** progress, not HDMI bitstream evidence.
- Guided carrier steps `'cac3'`, `'cec3'`, and `'cc+3'` each ended after one packet with `renderer=failed`; their reported clocks were approximately 1.47 ms, 2.24 ms, and 2.40 ms. The TrueHD and DTS `'mtc+'` steps were skipped by the safety gate.
- The report left AVR confirmation **unknown**. Every step had `hardwareAVRVerified=false`, and no external AVR observation was entered. These results establish no wire format or receiver decode.
- **Controlled Experimental AVR Suite on `stua` (Apple TV 4K 3rd gen, tvOS 27.2.1, `HDMIBitstreamProbeExperimentalAVR`, bundled silent fixtures):** All 5 isolated experiments executed with **zero `mediaserverd` resets** (`haltedDueToMediaServicesReset=false`, `msrv=false` on every step) and persisted cleanly to `Library/Caches/HDMIBitstreamProbe/hdmi-experimental-avr-checkpoint.json`:
  - `truehd_mtct_768k`: `stopped_on_renderer_failure` (`pkts=1`, `t=0.002s`, `flush=0`, `-11800` / `1718449215 ('fmt?')`)
  - `truehd_mtcplus_768k`: `stopped_on_automatic_flush` (`pkts=25`, `t=0.018s`, `flush=1`, `msrv=false`) — stopping immediately on automatic flush without resubmission prevented the earlier `-16156` / `'msrv'` reset.
  - `truehd_mtcplus_48k`: accepted `25` packets with `flush=0`, `err=none`, `t=0.000s` (`softwarePlaybackSucceeded=false`, now tagged `completed_clock_stalled`).
  - `dts_core_cac3_48k`: `stopped_on_renderer_failure` (`pkts=1`, `t=0.003s`, `flush=0`, `-11800` / `1718449215 ('fmt?')`)
  - `dtshd_mtcplus_768k`: accepted `47` packets with `flush=0`, `err=none`, `t=0.000s` (`softwarePlaybackSucceeded=false`, now tagged `completed_clock_stalled`).
  - AVR confirmation remains `unknown` (requires physical TrueHD/DTS:X AVR or HDMI analyzer).

### 3.2 Historical Investigation Notes (Not Hardware Verification)

The table below records earlier runs of the pre-Phase-2.5 suite. Treat it as historical; use the commands in Section 2 for the current safe checks.

| Suite / Environment | Result | Key Observations |
|---|---|---|
| `swift test` (macOS 27.2, arm64e) | **7/7 passed** | Byte-for-byte parity with `/opt/homebrew/bin/ffmpeg -f spdif` confirmed for AC-3, DTS Core, E-AC-3, E-AC-3 Atmos JOC, and TrueHD MAT 2.0 (`61,440` B). DTS-HD Type IV 768 kHz framing and 192 kHz bitrate-overflow core fallback verified. |
| `xcodebuild build-for-testing` (`generic/platform=tvOS`, `AppleTVOS27.2.sdk`) | **Succeeded** | Zero macOS-only API leaks; clean Swift 6 compilation on tvOS arm64. |
| `xcodebuild test` (tvOS 27.2 Simulator) | **7/7 passed** | Confirmed `RemoteIO` (`'rioc'`) available; `HALOutput` (`'ahal'`) & `DefaultOutput` (`'def '`) unavailable. `AVAudioSession.setPreferredSampleRate(96_000)` succeeded (`actual=96000`). On simulator `Speaker` route (no HDMI EDID), all IEC 61937 FourCCs (`'cac3'`, `'cec3'`, `'cc+3'`, `'cd+3'`, `'mtct'`, `'mtc+'`, `'aes3'`) returned `1718449215 ('fmt?')` across `AudioQueue`, `AVSampleBufferAudioRenderer` (`AVFoundationErrorDomain:-11800` underlying `'fmt?'`), and `RemoteIO` (`AudioUnitInitialize`). |
| **Historical Apple TV 4K / Samsung S95B observation (reported before Phase 2.5)** | **Not independently reproduced** | Notes reported an HDMI route and API-specific outcomes, including an `AVSampleBufferAudioRenderer` acceptance/progress observation for `'mtc+'`. This is an unverified software observation only: it does not show what crossed HDMI, prove decoder lock, identify a framework handler, or justify an AVR-format claim. The `mtc+` reproducer is quarantined after a media service reset; current tests must block it. |

### 3.3 Documented Failed / Dead-End / Trap Approaches

1. **`AVAudioContentSource_Passthrough` (tvOS 26+):** Encoder DRC/loudness metadata enum for `AVAudioConverter`, not a playback bitstream passthrough API.
2. **macOS CoreAudio HAL / `AUHAL` (`AudioHardware.h`, `kAudioUnitSubType_HALOutput`, `kAudioDevicePropertyHogMode`):** Completely absent from `AppleTVOS27.2.sdk` and unavailable at runtime on tvOS.
3. **Uninitialized `RemoteIO` `AudioUnitSetProperty(kAudioUnitProperty_StreamFormat)` false positive:** On tvOS, `AudioUnitSetProperty` returns `0 (noErr)` for arbitrary compressed FourCCs (even `'mlpa'` / `'dts '`) prior to `AudioUnitInitialize`, which then rejects unsupported formats with `1718449215 ('fmt?')`. Always validate via `AudioUnitInitialize` and read back the hardware ASBD.
4. **Private `AudioToolbox` symbols (`_AudioQueueGetPassThroughFormats`, `_AQME*`):** Visible in `.tbd` exports but not public SDK headers; excluded under public-API-only policy.
5. **Direct compressed `ec-3` + `dec3` on `AVSampleBufferAudioRenderer` (tvOS 27):** A previous AetherEngine device observation reportedly produced silence while the renderer was `.rendering`. It is a historical observation, not a general result. This is why renderer state and packet submission are reported separately from any physical AVR confirmation.
6. **Assuming `Vendor/FFmpegBuild` includes `spdifenc`:** `AetherLibavformat` is built with `--disable-muxers` (only `mp4`, `mov`, `hls`), so production passthrough must either use a self-contained Swift/C IEC 61937 + MAT 2.0 packetizer (as built in this probe) or add `--enable-muxer=spdif` to `Vendor/FFmpegBuild/build.sh`.
7. **`AVAudioSession.RouteSharingPolicy.longFormAudio` AirPlay hijack on tvOS 27.2.1:** Measured on physical Apple TV 4K (`stua`): `.longFormAudio` redirected the route to `AirPlay[ch=2]` (`44.1 kHz`, `2000 ms` latency), whereas `.default` stayed on `HDMIOutput[ch=32]` (`48 kHz`, `80 ms` latency). In all HDMI modes (`.default` and `.moviePlayback`, `supportsMultichannelContent` true/false), `setPreferredSampleRate(192_000)` remained `48000 Hz`, `setPreferredOutputNumberOfChannels(2)` remained `32 ch`, and `AudioQueue` returned `'fmt?'` for all IEC 61937 FourCCs.
8. **Quarantined `'mtc+'` reset observation:** A prior run reportedly correlated continuous `'mtc+'` submission after an automatic renderer flush with a `mediaserverd` reset (`-16156` / `'msrv'`). This correlation does not establish which component handled the format, why the reset occurred, whether a valid payload was accepted, or what was emitted on HDMI. Do not reproduce this sequence. The old event is not evidence of passthrough and does not support testing against another receiver.

---

## 4. Proposed Phase 3 Production Integration Architecture (Post-Hardware Verification)

> **Gate:** Implement only after `HDMIBitstreamProbe` confirms genuine AVR format lock for target codecs on physical Apple TV 4K hardware.

```
Demuxed Audio Packet (AC-3 / E-AC-3 / TrueHD / DTS / DTS-HD / DTS:X)
        │
        ▼
┌───────────────────────────────────────────────────────────────────┐
│  BitstreamEligibilityGate (tvOS + experimental opt-in flag)       │
│  Checks:                                                          │
│   • Feature flag enabled (default: false)                         │
│   • Route is HDMIOutput only (reject AirPods/AirPlay/HomePod)     │
│   • AudioShaping inactive & AudioProcessingDSP inactive           │
│   • Playback rate == 1.0 & no audio tap requiring PCM             │
│   • Codec + sample rate verified supported on active HDMI route   │
└───────────────┬───────────────────────────────────┬───────────────┘
                │ Eligible                          │ Not eligible / error
                ▼                                   ▼
┌──────────────────────────────────┐  ┌──────────────────────────────────────┐
│  HDMIBitstreamOutputBackend      │  │ Existing AetherEngine Pipeline       │
│  • IEC61937Packetizer (zero-copy │  │ • AudioDecoder (LPCM)                │
│    AC-3 / E-AC-3 / DTS / DTS-HD  │  │ • SoftwareEAC3AtmosDecoder           │
│    / TrueHD MAT 2.0 framing)     │  │ • SpatialAudioBridge (PCM bed / APAC)│
│  • Verified public sink          │  │ • AtmosOutputActivator               │
│    (AudioQueue / RemoteIO / SBR  │  └──────────────────────────────────────┘
│     selected by Phase 2 result)  │
│  • Unity gain, no DSP, no SRC    │
│  • Clock bridge to video sync    │
│  • Flush/epoch guard on seek     │
│  • Route/interruption observer   │
│    → seamless reload to fallback │
└──────────────────────────────────┘
```

### Key Integration Touchpoints in `Vendor/AetherEngine`

1. **Opt-in configuration (`LoadOptions`):** Add `experimentalHDMIBitstreamPassthrough: Bool = false` (disabled by default) and `bitstreamAllowedCodecs: Set<BitstreamCodec>` so each codec can be enabled independently after hardware confirmation.
2. **Routing decision (`SoftwareAtmosRoute` & `SoftwareAudioProducerFactory`):** Add `.hdmiBitstream(BitstreamCodec)` route case evaluated **before** `.pcmBed` / `.apac` / `.decodedEAC3JOC` / `.pcm`, gated strictly on:
   - `route.outputs.allSatisfy { $0.portType == .HDMI }` (AirPods, Bluetooth, AirPlay/HomePod stay on spatial audio / APAC / binaural paths)
   - `!audioShaping.isActive && audioProcessing == .off`
   - `playbackRate == 1.0`
   - `AVAudioSession` negotiated format/sample-rate check passing without error.
3. **A/V synchronization & seeking:**
   - Maintain a monotonic sample-time clock (`AudioQueueDeviceGetCurrentTime` or `AVSampleBufferRenderSynchronizer` depending on the verified Phase 2 sink) driving the video `AVSampleBufferDisplayLayer` timebase, honoring `AudioDelayPolicy` (`±2.0 s` audio-only timestamp offset) and `AudioOutput`'s epoch guard (`DEC-106`).
   - On seek or track switch: pause sink, flush/reset `IEC61937Packetizer` state (clearing partial E-AC-3 / TrueHD MAT 2.0 buffers), drop pre-flush packets via epoch increment, and wait for the next clean sync frame / TrueHD major sync before resuming.
4. **Automatic runtime fallback:**
   - Observe `AVAudioSession.routeChangeNotification`, `interruptionNotification`, `renderingModeChangeNotification`, and backend error/underrun thresholds (mirroring `SoftwareSpatialAudioFailureRecoveryGate`).
   - On any route disconnect (e.g., switching to AirPods/HomePod), format rejection (`'fmt?'`), or sustained underrun/error, seamlessly `reloadAtCurrentPosition` with bitstream disabled for that route so playback falls back immediately to PCM / APAC / Dolby MAT without stalling.
