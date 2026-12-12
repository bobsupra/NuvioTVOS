# Streams: choosing, sorting and filtering

Where: Settings › Playback › Smart Stream Selection and Source Filters & Sorting. Which streams the source list shows, in which order, and whether Nuvio picks one by itself. How the list looks is in the stream list guide.

## Smart Stream Selection
- [Auto Select Stream](setting:tvos_settings_auto_select_stream) (off): skips the source list and plays the best link. Hold Play on a details page to pick by hand anyway.
- [Use Top Result](setting:tvos_settings_use_top_result) (off): with auto-select, take the first stream in the list's order. Off: when quality is tied, prefer a stream with a subtitle in your language.
- [Reuse Last Link](setting:tvos_settings_reuse_last_link) (off): plays the last working stream of the same movie or episode again while it's still valid. [Last Link Cache](setting:tvos_settings_last_link_cache) (1 Hour to 7 Days): how long it's kept.
- [Prefer Same Source / Binge Group](setting:tvos_settings_prefer_binge_group): across consecutive episodes and Continue Watching, plays streams from the same release group, add-on and resolution.
- [Remember Last Source Focus](setting:tvos_settings_remember_last_source_focus) (off): when picking by hand, the focus starts on the source played last (doesn't play it).
- [Background Pre-fetch](setting:tvos_settings_background_prefetch) (on): on a details page, sources are fetched and the best stream resolved ahead, for instant playback.
- [Match Subtitle Language](setting:tvos_settings_match_subtitle_language) (on): turns on the subtitle track in your Preferred Subtitle language in the player; with Auto Select Stream also prefers links that have it.

## Source Filters & Sorting
- [Stream Sort](setting:tvos_settings_stream_sort) (default Quality; choices Quality, Size, Name, Nuvio Recommended): Quality merges all add-ons and ranks by 4K, 1080p…
- [Nuvio Recommended](setting:stream_sort_recommended) (off): ranks sources by what add-ons report about them. Their data may be incomplete; it doesn't guarantee quality.
- [Cached Only](setting:tvos_settings_cached_only) (off): prefers debrid-cached links in auto-select and in the list's filter.
- [Prefer Hardware Decoded Streams](setting:tvos_settings_prefer_hardware_codecs) (on): for 4K, HEVC and H.264 before AV1. AV1 is decoded in software on most Apple TVs (high CPU load, heat) and loses native Dolby Vision and HDR.
- [Prefer AV1 Sources](setting:tvos_settings_prefer_av1_sources): AV1 first, only on an Apple TV that decodes AV1 in hardware; elsewhere it has no effect.
- [Preserve Addon Results & Order](setting:tvos_settings_preserve_addon_order) (off): shows the add-ons' results as they come, without Nuvio's filtering or reordering. Good with AIOStreams or other pre-filtered setups.

## Common tasks
- Play without choosing: Auto Select Stream on, Background Pre-fetch on; for series also Prefer Same Source / Binge Group.
- Keep AIOStreams' own sorting: Preserve Addon Results & Order on.
- Debrid only: Cached Only on, so uncached torrents don't start downloading.

## Problems
- **"No cached streams found" or no streams in one profile while another profile has them**: Cached Only is on in this profile (settings are per profile). Turn it off here, or select **All cache** in the empty list to see the rest for now.
- **Wrong stream auto-plays**: turn on Use Top Result and order the add-ons, or turn off Auto Select Stream and pick by hand (or hold Play).
- **4K stutters or the Apple TV gets hot**: keep Prefer Hardware Decoded Streams on and avoid AV1 streams.
