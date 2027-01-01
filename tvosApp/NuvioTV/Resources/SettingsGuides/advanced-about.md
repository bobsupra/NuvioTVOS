# Advanced, diagnostics, updates and About

## Advanced
Where: Settings › Advanced.

![Settings › Advanced › Navigation › Fast Horizontal Navigation](images/advanced-navigation-fast-horizontal-navigation.jpg)

- [Fast Horizontal Navigation](setting:advanced_fast_horizontal_navigation) (off): moves through long poster rows faster.
- Diagnostics:
  - [Playback Issue Reports](setting:tvos_settings_playback_issue_reports) (off): keeps diagnostic snapshots after failed playback attempts.
  - [Persistent Playback History](setting:tvos_settings_persistent_playback_history) (off): saves recent playback actions on this Apple TV for troubleshooting; nothing is uploaded. **View / Export Diagnostic History**: look at, delete or download it (to send to the developers).
  - [Playback Debug Overlay](setting:tvos_settings_playback_debug_overlay) (off): live engine, pipeline, codec, HDR, resolution, frame rate, audio, buffered reader runway (`Runway`) and the Usenet speed while playing.
  - [Show Skip Source](setting:tvos_settings_show_skip_source) (off): shows where the times of Skip Intro, Skip Ending and Skip Credits came from (Sound, Picture, Shared, Chapters, Plex, IntroDB, AnimeSkip) on the Skip button and in Gear › Speed › Options.
  - [Focus Highlighter](setting:tvos_settings_focus_highlighter) (off): extra focus outlines, for layout debugging.
  - Account Sync, Add-on Sync, Watch Progress Sync, Continue Watching Row and Last Trailer: status of syncing and of the last trailer, for troubleshooting.
  - **Top Shelf**: shown when the Top Shelf extension isn't signed right (see the Top Shelf guide).
- [Clear Cache](setting:settings_clear_cache): keeps your settings and logins, wipes cached posters, catalog order and rows, then pulls fresh data from your account. Try it when Home shows stale or broken rows.
- [Reset Settings](setting:tvos_settings_reset_settings): restores the core settings to their defaults.

## About
Where: Settings › About.
- **App Version**, **Latest Version**: the installed version and the newest release.

![Settings › About › NuvioTV › Check for Updates](images/about-nuviotv-check-for-updates.jpg)

- **Check for Updates**: looks on GitHub for a newer NuvioTV release. [Check Now](setting:release_update_check_now) checks right away; [Release Details](setting:release_update_details) shows the release notes and a QR code to download it.
- When a new version is out, Nuvio says so ("NuvioTV 1.x is available") and previews its **What's New** headings: **View Release** shows the full changelog beside a QR code to open the release page on your phone (download the tvOS build and install it with your sideloading tool), **Skip This Version** stops asking about that version, **Don't Show Again** stops asking. Nuvio doesn't update itself; the atvloadly section below can install it for you.
- **Engine Core**, **Playback Stack**, **Catalog Protocol**: what Nuvio is built on.
- Announcements: [Check for Announcements](setting:announcements_check_toggle) (notices from the maintainers), **Message Status**, [Read Message](setting:announcement_read_message).
- Open Source: [Licenses & Attributions](setting:about_licenses_attributions), the open-source components and data providers.

## Sideload Updates (atvloadly)
Where: Settings › About › Sideload Updates. For a sideloaded Nuvio: atvloadly is a self-hosted signing server on your network that installs apps on the Apple TV.

![Settings › About › Sideload Updates › atvloadly › Use atvloadly](images/about-sideload-updates-atvloadly-use-atvloadly.jpg)

- [Use atvloadly](setting:atvloadly_use): shows Install on the update notice and installs from Check Now.
- [Server](setting:atvloadly_server): the address of your atvloadly.
- [Install Updates Automatically](setting:atvloadly_auto_install) (off): installs a new version from the Home screen after a 10-second countdown, never during playback; Nuvio closes while it updates.
- [Apple TV](setting:atvloadly_device): which Apple TV's NuvioTV to update, when atvloadly has several. [Status](setting:atvloadly_status): the last check and install.

## Problems
- **Update not offered**: Check for Updates must be on; a sideloaded build updates only through your signing tool or atvloadly.
- **Stale or broken Home rows**: Clear Cache.
- **Reporting a playback problem**: turn on Playback Issue Reports and Persistent Playback History, reproduce it, then export the history from View / Export Diagnostic History.
