<div align="center">

  <img src="https://github.com/tapframe/NuvioTV/blob/main/assets/brand/app_logo_wordmark.png" alt="Nuvio" width="300" />
  <br />
  <br />

  <h1>Nuvio TV for tvOS</h1>

  <p>
    A modern Apple TV media player for browsing catalogs and playing user-configured sources.
    <br />
    SwiftUI tvOS shell - catalog browsing - AetherEngine / MPVKit playback
  </p>

  <p>
    <a href="https://discord.gg/2YnNr2xmnJ"><img src="https://img.shields.io/badge/Discord-Join%20the%20community-5865F2?logo=discord&logoColor=white&style=for-the-badge" alt="Join the NuvioTVOS Discord" /></a>
    <a href="https://bobsupra.github.io/NuvioTVOS/"><img src="https://img.shields.io/badge/NuvioTVOS%20Guide-1C1C1E?logo=appletv&logoColor=white&style=for-the-badge" alt="NuvioTVOS Guide" /></a>
  </p>

  <p>
    <a href="https://github.com/bobsupra/NuvioTVOS/graphs/contributors">
      <img src="https://img.shields.io/github/contributors/bobsupra/NuvioTVOS?style=for-the-badge&color=44CC11" alt="Contributors" />
    </a>
    <a href="https://github.com/bobsupra/NuvioTVOS/forks">
      <img src="https://img.shields.io/github/forks/bobsupra/NuvioTVOS?style=for-the-badge&color=0A84FF" alt="Forks" />
    </a>
    <a href="https://github.com/bobsupra/NuvioTVOS/stargazers">
      <img src="https://img.shields.io/github/stars/bobsupra/NuvioTVOS?style=for-the-badge&color=0A84FF" alt="Stars" />
    </a>
    <a href="https://github.com/bobsupra/NuvioTVOS/issues">
      <img src="https://img.shields.io/github/issues/bobsupra/NuvioTVOS?style=for-the-badge&color=E5C100" alt="Open issues" />
    </a>
    <a href="https://github.com/bobsupra/NuvioTVOS/releases">
      <img src="https://img.shields.io/github/downloads/bobsupra/NuvioTVOS/total?style=for-the-badge&label=Total%20downloads&color=F47732" alt="Total downloads" />
    </a>
  </p>

</div>


Download the latest Apple TV `.ipa` from [Releases](https://github.com/bobsupra/NuvioTVOS/releases), then sideload it with Xcode, Apple Configurator, or your preferred tool. See the release notes for known issues.

> **Guide:** [NuvioTVOS Guide](https://bobsupra.github.io/NuvioTVOS/) — searchable setup docs, [Sideloading on Apple TV](https://bobsupra.github.io/NuvioTVOS/#/g/sideloading) (Windows, Linux, and macOS with Top Shelf), and every setting explained.

> **AltStore / SideStore / Feather Source:** Add `https://raw.githubusercontent.com/bobsupra/NuvioTVOS/main/apps.json` · [Add to AltStore](altstore://source?url=https://raw.githubusercontent.com/bobsupra/NuvioTVOS/main/apps.json) · [Add to SideStore](sidestore://source?url=https://raw.githubusercontent.com/bobsupra/NuvioTVOS/main/apps.json) · [Install with BeamIPA (macOS & Windows)](https://beamipa.app/install?repo=bobsupra/NuvioTVOS)

> **New beta alerts:** [Manage notifications](https://github.com/bobsupra/NuvioTVOS/subscription) → choose **Custom → Releases**.

## Latest tvOS Beta

<!-- BEGIN LATEST_BETA -->
**tvOS Beta 3.6.1** is the latest tvOS release.

[Quick download (.ipa)](https://github.com/bobsupra/NuvioTVOS/releases/download/tvos-beta-3.6.1/NuvioTV-3.6.1-unsigned-release.ipa) · [Read the release notes](https://github.com/bobsupra/NuvioTVOS/releases/tag/tvos-beta-3.6.1) · [Manage notifications](https://github.com/bobsupra/NuvioTVOS/subscription) → choose **Custom → Releases** · [Report a bug or suggest an idea](https://github.com/bobsupra/NuvioTVOS/issues/new/choose)
<!-- END LATEST_BETA -->

The IPA requires a compatible tvOS development or sideloading signing workflow before installation.

### New in Beta 3.6.1

- **Recognize Openings & Endings by Sound (#1071):** On-device ShazamKit matching for 14,600+ anime songs and learned TV intros/outros so Skip buttons fit every release with zero extra bandwidth, plus anime **filler** and **recap** tags/auto-skip.
- **Downloads, NAS (WebDAV) & Live TV Recording (#1051):** Background `URLSession` downloads (direct, plugin/AIOStreams, and cached RD/PM/TorBox torrents), optional WebDAV NAS offloading, dedicated **Downloads** tab with progress indicators, and TV guide recording.
- **Voice Search, Browser & Desktop Settings (#995, #971, #650):** Hold the Siri Remote mic button for voice search and commands, configure add-ons or open `atvloadly` in the built-in browser, and try the optional grouped **Desktop Settings Layout**.
- **AetherEngine 7.86+, FFmpegBuild 4.2.2 & Audio:** Default `7.1.4` Atmos/DTS:X spatial layout, **DTS-HD + Compressed** preset, **Decode DTS:X**, **Anime4K Line Art** options, Fast VOD Start read-ahead fix (#1069), MPV bridge fix (#1068), and non-English **Sync by Audio** (#987, #1008).
- **IPTV, Calendar, Streams & Stability:** IPTV Source Load Status tab and faster XMLTV parsing (#1038), Calendar crash & TMDB-reduction overhaul (#1009), Usenet season-pack file matching (#981), 200 MB poster cache cap (#1059), Discover sidebar tab, and 403 localized strings across all 38 languages.

### Built-in Player

Nuvio's free built-in **AetherEngine** is the default in Auto mode. **MPVKit** is the one-way fallback, and either engine can be selected in Settings.

- **Playback:** Native tvOS and Siri Remote controls, precise seeking and resume, saved audio and subtitle tracks, audio delay, frame-rate and dynamic-range matching, direct HTTPS and HLS streams, and custom HTTP headers.
- **Video:** HDR10, HDR10+, HLG, Dolby Vision P5/P8, experimental full Dolby Vision P7 FEL, and optional MetalFX upscaling of sub-1080p SDR toward the display's resolution, with VideoToolbox/Neural Engine super-resolution when supported on compatible devices running tvOS 27.1+.
- **Audio:** Dolby Atmos passthrough (E-AC3+JOC), channel fold-down, night-mode compression, and up to +12 dB dialogue lift with peak limiting. The optional lossless audio bridge converts supported non-streamable surround audio (TrueHD, DTS-HD MA, Opus) to up to 7.1-channel LPCM (24-bit for lossless sources; lossy inputs may be 16-bit) for compatible AVRs and eARC soundbars. When disabled, multichannel audio is bridged to Dolby Digital Plus with up to 5.1 channels for ARC compatibility.
- **Subtitles and seeking:** Embedded and add-on text/PGS subtitles, authored ASS/SSA through AetherEngine's custom renderer, and thumbnail previews while scrubbing. Optional Seekr storyboards provide extra preview frames when configured. MPVKit handles separate audio/video URLs, audio amplification, and complex ASS/SSA typesetting.

For supported 48 kHz TrueHD Atmos and DTS:X VOD, **Settings → Playback → Player → Atmos & DTS:X Spatial Audio (Beta)** opts into a fixed 9.1.6 render on tvOS 26+. It is off by default. The engine delivers 24-bit PCM to the system for HDMI and AirPods Spatial Audio, or lossy APAC for AirPlay; this is not TrueHD or DTS-HD bitstream passthrough. See [the spatial audio notes](docs/truehd-spatial-audio.md) for supported sources and fallback behavior.

### Supported Media Servers & Sources

[Plex](https://plex.tv) · [Jellyfin](https://jellyfin.org) · Live TV (IPTV / M3U) · SMB (NAS / Network Shares) · [Usenet (NNTP)](https://en.wikipedia.org/wiki/Usenet) · [AIOStreams](https://github.com/Viren070/AIOStreams) · [Stremio Add-ons](https://stremio.com)

### Supported Tracking Services

[Trakt](https://trakt.tv) · [Simkl](https://simkl.com) · [AniList](https://anilist.co) · [MyAnimeList](https://myanimelist.net) · [WeTrakr](https://wetrakr.com) · [MDBList](https://mdblist.com)

### Notes

- Content availability depends on your configured sources and their upstream services.
- The Apple TV Simulator cannot play AV1.

## About

This project began with the Nuvio mobile app as its foundation. Since then, the tvOS version has grown into one of the best user-configured media players for Apple TV: a native SwiftUI app with catalog browsing, profiles, search, library and watchlist features, and playback controls designed for the Siri Remote.

The shared mobile code remains in [composeApp](./composeApp), alongside the iOS app in [iosApp](./iosApp). Active tvOS development happens in [tvosApp/NuvioTV](./tvosApp/NuvioTV).

## Current tvOS App

Native SwiftUI Apple TV app with configurable catalogs; profile-scoped Nuvio libraries, Plex servers, Jellyfin libraries, and SMB shares; Calendar and follows; and Watch Party. Top Shelf supports configurable content in carousel, landscape, and poster layouts. Optional Seekr seek previews show frames near the playhead. Playback uses AetherEngine, with MPVKit for demanding cases; the app also supports native Usenet/NNTP playback. See the [tvOS source](./tvosApp/NuvioTV) and [Tuist project](./tvosApp/Project.swift).

## Contributing

Contributions are welcome; see [CONTRIBUTING.md](./CONTRIBUTING.md).

## Development

Requires macOS, Xcode with an Apple TV simulator runtime, tvOS 18 or later, [mise](https://mise.jdx.dev) (tool version pinned in `mise.toml`), [Tuist](https://tuist.dev), and network access. The Xcode project is generated from [tvosApp/Project.swift](./tvosApp/Project.swift).

Clone with submodules and generate the workspace:

```bash
git clone --recurse-submodules <repository-url> NuvioTVOS
cd NuvioTVOS
mise install
(cd tvosApp && tuist generate)
```

With an Apple TV simulator booted, run `./scripts/run-mobile.sh tvos s` or build the `NuvioTV` scheme in Xcode.

## Configuration & Tests

Login is optional during development; the default Nuvio backend is configured for QR and email login. Unit tests are in [NuvioTVTests](./tvosApp/NuvioTVTests) and run with `scripts/test-tvos.sh`; UI tests use the separate `NuvioTV-UI` scheme. See the [UI validation notes](./tvosApp/NuvioTVUITests/README.md).

## Built With

- SwiftUI and UIKit focus/input bridging for tvOS
- AetherEngine and MPVKit playback engines
- Configurable catalog, source, and subtitle APIs
- Kotlin Multiplatform / Compose Multiplatform code from the original mobile app

## Legal & DMCA

Nuvio functions solely as a client-side interface for browsing metadata and playing media provided by user-configured sources. It is intended for content the user owns or is otherwise authorized to access.

Nuvio is not affiliated with any third-party extensions, catalogs, sources, or content providers. It does not host, store, or distribute any media content.

For comprehensive legal information, including the full disclaimer, third-party extension policy, and DMCA/Copyright information, visit the [Legal & Disclaimer Page](https://nuvioapp.space/legal).
