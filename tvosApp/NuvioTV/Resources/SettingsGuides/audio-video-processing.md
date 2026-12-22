# Audio and video processing

Where: Settings › Playback › Audio & Video Processing. AetherEngine only (MPVKit doesn't support these). Most settings apply from the next playback.

## Audio Processing

![Settings › Playback › Audio & Video Processing › Audio Processing › Atmos & DTS:X Spatial Audio (Beta)](images/playback-audio-video-processing-audio-processing-atmos-dts-x-spatial-audio-beta.jpg)

- [Atmos & DTS:X Spatial Audio (Beta)](setting:tvos_settings_truehd_spatial_audio) (default 7.1.4 on tvOS 26+, or Off / your speaker layout): renders TrueHD Atmos and DTS:X to your speakers. HDMI and other direct outputs get lossless 24-bit LPCM; AirPlay gets lossy APAC. Needs tvOS 26 or later.
- [Lossless Audio Bridge (eARC / AVR)](setting:tvos_settings_lossless_audio_bridge) (off): turns surround tracks the Apple TV can't pass through (TrueHD, DTS-HD MA, Opus) into 24-bit 7.1 LPCM for receivers and eARC soundbars. Off: 5.1 Dolby Digital Plus, which works over plain ARC.
- [HDMI Bitstream Passthrough (Experimental)](setting:tvos_settings_hdmi_bitstream_passthrough) (Off, Compressed, DTS-HD + Compressed, TrueHD + Compressed, Lossless): sends undecoded IEC 61937 bitstreams over HDMI. Requires tvOS Continuous Audio Connection **Off** and **Navigation Clicks Off** (Apple TV Settings › Video and Audio; UI clicks get mixed into raw LPCM bitstreams as loud static when seeking or opening the playback menu). Compressed passes AC-3, E-AC-3 Atmos and DTS core; DTS-HD + Compressed adds 2-ch DTS-HD without 8-ch TrueHD (ideal for Samsung Q990C, Denon, and Sony sinks); TrueHD + Compressed adds TrueHD without DTS-HD (ideal for Sonos soundbars); Lossless adds TrueHD, DTS-HD MA and DTS:X.
- [DTS-HD High Bit Rate (8-Channel)](setting:tvos_settings_hdmi_bitstream_dtshd_hbr) (shown when HDMI Bitstream Passthrough is Lossless; off by default): sends DTS-HD MA and DTS:X over 8-channel 192 kHz PCM (HDMI HBR) instead of stereo so high-bitrate DTS:X peaks fit whole. Helps Samsung Q990D/Q990F soundbars; plays as noise on Q990C, Sony, and Denon AVRs.
- [Decode DTS:X (Avoid Stereo Fallback)](setting:tvos_settings_hdmi_bitstream_decode_dtsx) (shown when HDMI Bitstream Passthrough isn't Off; off by default): decodes DTS:X losslessly instead of falling back to stereo DTS-HD or DTS core where peaks can drop out (useful on Denon AVR-X1700H and Sony STR-DH790). With 8-channel HBR enabled, DTS:X still passes through whole.
- [Preserve Subwoofer Bass in Stereo](setting:tvos_settings_preserve_subwoofer_bass) (off): when 5.1/7.1 is mixed down to stereo (soundbars, headphones, 2.1), folds the subwoofer channel in instead of dropping it.
- [Audio Loudness Normalizer (EBU R128)](setting:tvos_settings_loudness_normalizer) (off): lifts quiet audio and dialogue by up to 18 dB without distortion. [Loudness Target](setting:tvos_settings_loudness_target) (default Standard −24 LUFS; Night −20 LUFS for extra dialogue at low volume; Boost −16 LUFS for the most gain).
- [Binaural Headphone Audio (Experimental)](setting:tvos_settings_binaural_audio) (default Off; Headphones Only, Always On): renders 5.1, 7.1 and Atmos/DTS:X into binaural stereo for headphones. Headphones Only works with ordinary Bluetooth or wired headphones and leaves AirPods' own Spatial Audio alone.

## Choosing HDMI Bitstream Passthrough vs Spatial Audio

tvOS does not expose dedicated HDMI HBR compressed packets to apps, so [HDMI Bitstream Passthrough (Experimental)](setting:tvos_settings_hdmi_bitstream_passthrough) sends IEC 61937 bursts inside raw LPCM (2-channel for AC-3, E-AC-3 Atmos, DTS and 2-ch DTS-HD; 8-channel 192 kHz for TrueHD Atmos and [DTS-HD High Bit Rate (8-Channel)](setting:tvos_settings_hdmi_bitstream_dtshd_hbr)). Whether 8-channel bursts lock depends on your soundbar or AVR's HDMI receiver chip.

**Required Apple TV settings whenever Bitstream Passthrough is enabled:**
- Plug the Apple TV directly into the soundbar/AVR (or a TV with eARC set to Pass Through; many TVs cap eARC to 2 channels or 48 kHz).
- In Apple TV **Settings › Video and Audio**, turn **Off**: **Continuous Audio Connection**, **Navigation Clicks** (UI clicks mix into raw LPCM bitstreams as loud static), **Enhance Dialogue**, and **Reduce Loud Sounds**.

**Recommended setup by soundbar or AVR:**

| Status | Soundbar / AVR | Recommended Nuvio settings | Notes |
|---|---|---|---|
| **Working (8-ch)** | **Samsung HW-Q990D / HW-Q990F** (HDMI 2.1, direct) | `Lossless (+ TrueHD / DTS-HD)` + [DTS-HD High Bit Rate (8-Channel)](setting:tvos_settings_hdmi_bitstream_dtshd_hbr) **On** | Locks native TrueHD Atmos, DTS:X HBR, and DD+ Atmos. |
| **Working (8-ch, Dolby only)** | **Samsung HW-Q935GH** (direct) | `TrueHD + Compressed (No DTS-HD)` | Locks TrueHD Atmos, DD+ Atmos, and DD. Model has no DTS decoder, so DTS plays silent if passed through — use Bitstream **Off** if you play DTS. |
| **Working (8-ch, eARC)** | **LG S80TR** (LG OLED eARC Pass Through, WOW Orchestra Off) | `Lossless (+ TrueHD / DTS-HD)` | Locks TrueHD Atmos and E-AC-3 over eARC. |
| **Working (2-ch, eARC)** | **Sonos Arc / Beam** | `TrueHD + Compressed (No DTS-HD)` | Passes AC-3, E-AC-3 Atmos, and DTS core cleanly without DTS-HD. |
| **The rest (2-ch-only / unsupported 8-ch)** | **Samsung HW-Q990C** (HDMI 2.0), **Denon AVR-X1700H / X1800H**, **Sony STR-DH790**, or any sink where TrueHD plays as static / `Multichannel PCM` | **Best overall:** [HDMI Bitstream Passthrough (Experimental)](setting:tvos_settings_hdmi_bitstream_passthrough) **Off** + [Atmos & DTS:X Spatial Audio (Beta)](setting:tvos_settings_truehd_spatial_audio) **7.1.4** + [Lossless Audio Bridge (eARC / AVR)](setting:tvos_settings_lossless_audio_bridge) **On** | Full TrueHD Atmos & DTS:X height channels, lossless 24-bit 7.1 LPCM, no seek/UI quirks. Use `DTS-HD + Compressed (No TrueHD)` only if you specifically want native receiver decoding/badges for 2-ch AC-3, E-AC-3 Atmos, DTS, and DTS-HD MA 5.1 (TrueHD Atmos still decodes via Spatial Audio 7.1.4). |

**Why Bitstream Off + Spatial Audio 7.1.4 + Lossless Audio Bridge is better overall on 2-channel-only sinks (Q990C, Denon, Sony):**

| Format | Bitstream **Off** + Spatial 7.1.4 + Lossless Bridge | `DTS-HD + Compressed (No TrueHD)` |
|---|---|---|
| **TrueHD Atmos** | Full 7.1.4 heights via Spatial Audio (`DOLBY ATMOS`) | Same — decodes via Spatial Audio (`DOLBY ATMOS`) |
| **TrueHD 7.1 (non-Atmos)** | Lossless 24-bit 7.1 LPCM | Same — lossless 24-bit 7.1 LPCM |
| **E-AC-3 Atmos** | Native `ec-3` stream-copy (`DOLBY ATMOS`) | IEC 61937 bitstream (`DOLBY ATMOS`) |
| **DTS-HD MA 5.1 / DD / DTS** | Lossless 24-bit LPCM (shows `Multi Ch PCM`) | Native bitstream (shows `DTS-HD` / `DTS` / `Dolby Digital`) |
| **DTS:X (with heights)** | **Better** — full lossless bed + real height objects, no dropouts | High-bitrate peaks overflow 2-ch 192 kHz and drop to plain DTS core |
| **Start, seek & Apple TV UI** | **Better** — instant start/seek; works with Navigation Clicks & Continuous Audio on | Requires Continuous Audio Off + Navigation Clicks Off and ~0.7 s rate-switch delay |

## Video Processing

![Settings › Playback › Audio & Video Processing › Video Processing › Full Dolby Vision P7 FEL (Experimental)](images/playback-audio-video-processing-video-processing-full-dolby-vision-p7-fel-experimental.jpg)

- [Full Dolby Vision P7 FEL (Experimental)](setting:tvos_settings_prefer_dual_layer_dolby_vision): Profile 7 FEL (UHD Blu-ray rips) composed from both layers, pixel by pixel. Off: fast single-layer conversion on the hardware decoder.
- [Dual-Layer Route](setting:tvos_settings_dual_layer_route) (with the above; default Software Host): Software Host decodes both layers on CPU/Metal; AVPlayer Output composes over the hardware video output (less memory).
- [Dolby Vision FEL Dynamic Curves](setting:tvos_settings_folds_dolby_vision_fel) (on): folds the enhancement layer's brightness curves scene by scene into the Profile 8.1 metadata. Off: plain Profile 8.1 conversion, faster seeking on 4K remuxes.
- [Profile 7 as HDR10 Base Layer](setting:tvos_settings_profile7_hdr10_base_layer) (off): plays Profile 7 rips as their HDR10 base layer, keeping Dolby Vision for Profile 8.1, 8.4, 5 and 10.x.
- [Dolby Vision on HDR10 Displays](setting:tvos_settings_dv_on_hdr10_displays) (HDR10+ first, On, Off): what Dolby Vision titles do on a TV without Dolby Vision.
- [Upscaling Mode](setting:tvos_settings_upscale_scaler) (Auto (Content-Adaptive), Anime (Anime4K), MetalFX (Super Resolution), Off): Auto uses Anime4K for animation, MetalFX below 1080p and Lanczos-3 for 1080p SDR movies and shows.
- [EWA Lanczos Upscaling](setting:tvos_settings_upscale_ewa_lanczos) (Off (Standard Lanczos-3), Balanced (EWA Lanczos), Sharp (EWA Sharp), Sharpest (4-Tap); shown when Upscaling Mode isn't Off or Anime): uses radial EWA Lanczos filtering instead of standard Lanczos-3 when upscaling 720p or 1080p SDR video to 4K to smooth diagonal stair-stepping; automatically falls back to standard Lanczos-3 if GPU time runs high. Applies on the next playback.
- [Anime4K Mode](setting:tvos_settings_upscale_lineart_mode) (Mode A (Restore), Mode B (Restore Soft), Mode C (Upscale Denoise), Upscale Only; active when Upscaling Mode is Auto or Anime): chooses how Anime4K processes animation — Mode A restores blurry lines, Mode B is gentler for 720p, Mode C denoises clean sources, and Upscale Only keeps original grain and texture. Applies on the next playback.
- [Anime4K Network Size](setting:tvos_settings_upscale_lineart_size) (Small (S), Medium (M), Large (L); active when Upscaling Mode is Auto or Anime): chooses Anime4K network complexity (~2× GPU cost for Medium, ~4× for Large). Automatically steps down if frame time runs high. Applies on the next playback.
- [HDR10 Tone Mapping (BT.2390)](setting:tvos_settings_hdr10_tone_mapping) (Off, or the TV's peak brightness 300–1500 nits): maps bright HDR10 masters to what the TV can show and rewrites the HDR10 metadata so the TV doesn't dim the midtones. Needs tvOS 26 or later; skips Dolby Vision and HDR10+; uses the software output (E-AC-3 Atmos plays as a surround bed).
- [Progressive-Aware Deinterlacing](setting:tvos_settings_progressive_deinterlacing) (on): weaves progressive frames carried inside 1080i or 480i interlaced streams to keep full vertical detail on A14+ Apple TVs, while still deinterlacing true motion.
- [Hardware Decode on Software Path (Experimental)](setting:tvos_settings_sw_path_hw_decode) (off): hardware decoding of H.264 and HEVC when playback takes the software path (ASS styling, deinterlacing, color processing). Falls back to the CPU if unsupported.

## Disk Cache

![Settings › Playback › Audio & Video Processing › Disk Cache › Hybrid Disk Cache](images/playback-audio-video-processing-disk-cache-hybrid-disk-cache.jpg)

- [Fast VOD Start & Seeking](setting:tvos_settings_fast_vod_start) (on): starts and seeks remote VOD streams sooner using shorter segment cuts, prompt start once buffered faster than real time, larger MKV index prefetch, and bounded resume reads (AetherEngine only).
- [Hybrid Disk Cache](setting:tvos_settings_hybrid_disk_cache) (off): a three-tier stream cache on the Apple TV's storage (what's needed now, 10 minutes ahead, and the whole file in the background) for instant seeking and rewinding.
- [Disk Cache Limit](setting:tvos_settings_disk_cache_limit) (5, 10, 20, 30 or 50 GB): older titles are removed first. [Clear Video Cache](setting:tvos_settings_clear_video_cache) empties it.

## Problems
- **No sound or wrong channels on a receiver**: try Lossless Audio Bridge on (eARC/AVR) or off (ARC), and check the Apple TV's own audio format setting.
- **Loud static when seeking or opening the playback menu with HDMI Bitstream Passthrough**: turn **Navigation Clicks** off in Apple TV Settings › Video and Audio (tvOS mixes UI click sounds directly into the raw LPCM stream carrying the IEC 61937 bursts).
- **Dialogue too quiet**: Audio Loudness Normalizer on with Loudness Target Night.
- **Dolby Vision rip looks wrong or seeks slowly**: try Profile 7 as HDR10 Base Layer, or turn off Dolby Vision FEL Dynamic Curves.
