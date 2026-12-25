# Streams: choosing, sorting and filtering

Where: Settings › Playback › Smart Stream Selection and Source Filters & Sorting. Which streams the source list shows, in which order, and whether Nuvio picks one by itself. How the list looks (text, cards, badges) is in the stream list guide.

## The source list

![Settings › Playback › Smart Stream Selection › Auto Select Stream](images/playback-smart-stream-selection-auto-select-stream.jpg)

Choosing Play on a movie or an episode (or an episode in the list) opens its source list, unless [Auto Select Stream](setting:tvos_settings_auto_select_stream) plays one by itself. Hold Select on the Play button of the details page to get the list anyway.

Along the top:
- **Refresh sources** (the round arrow): asks the add-ons again.
- **All** and one pill per add-on (in your add-ons' order; "…" while it's still loading). A pill shows only that add-on's streams. Your own servers have pills too: **Local (SMB)**, **Jellyfin**, **Emby**, **Plex**.
- **Sort streams by** (the round filter button, with a dot when something other than Quality is chosen): **Quality**, **Size**, **Name**, [Nuvio Recommended](setting:stream_sort_recommended), and **Cached only** / **All cache** for debrid streams. This changes the list for now; the defaults are in Source Filters & Sorting below.

The list fills as the add-ons answer ("Showing 12 of 40 sources…", "Checking more add-ons…"); you can pick a stream before all of them have answered.

### Nuvio Recommended
With Nuvio Recommended the list starts with picks above the rest:
- **Last played**: the source you played this title or episode from last time, when it's still in the list (with [Move Last Played Source to Top](setting:tvos_settings_promote_last_played_source) off, it stays in the list below).
- **Best overall** ("Best overall so far" while add-ons are still answering), then **Best 4K**, **Best 1080p**… one card per resolution.
- "Among available results from all add-ons", or from the add-on whose pill is selected.
- The ranking is "Based on reported resolution, HDR, release, audio, codec, availability and size": what the add-ons write about each stream. Nuvio never opens a link to test it (that would add torrents to your debrid account or use indexer quota), so it's only as good as the add-ons' information.
- **⚡ Fast** / **🐢 Slow**: from the seeders a torrent add-on reports, compared with what the resolution needs. A slow top pick gives way to the best one that keeps up.

### A stream card
Each card shows the stream's name, the add-on and its details (file name, size, quality), with badges when you've set them up (see the stream list guide). It can also show:
- **Now Playing**: the stream playing right now (in the player's Sources panel).
- **Last played**: the stream this title was last played from.
- Usenet streams: whether the release is complete on your Usenet servers ("Available on your Usenet servers", "Mostly available…", "Checking on your Usenet servers…"; see the Usenet guide).

![Settings › Playback › Player & Audio/Video › External Player](images/playback-player-audio-video-external-player.jpg)

Hold Select on a card for **Download** (see the guide Downloads and recordings) and for **Play with**: play this one stream in another player app (Nuvio, Infuse, VLC, Outplayer, nPlayer, SenPlayer, VidHub, Native Player). Apps not installed on the Apple TV are greyed out. To always use another player, set [External Player](setting:tvos_settings_external_player) in Settings › Playback.

### While playing
The player's **Sources** panel shows the same list with the same cards, so you can switch to another stream without leaving playback. The position is kept.

### Messages in the list
- **"No cached streams found"** / "Cached Only is hiding available streams. Switch to All cache to view them.": Cached Only is on; choose **All cache**.
- **"No streams from …"**: that add-on found nothing for this title.
- **"No stream add-ons configured"** / "Enable a stream add-on in Settings.": no add-on that gives streams is installed or on.
- **"No compatible add-ons"** / "Installed add-ons do not support this title.": your add-ons don't handle this kind of title (anime-only add-ons, a type or id they don't support).
- **"… failed"**: that add-on didn't answer or returned an error; the others still show.
- **P2P Torrent Streaming / Enable P2P**: a torrent without debrid needs P2P turned on; Nuvio asks first, because peers can see your IP address.

## Smart Stream Selection

![Settings › Playback › Smart Stream Selection › Auto Select Stream](images/playback-smart-stream-selection-auto-select-stream.jpg)

- [Auto Select Stream](setting:tvos_settings_auto_select_stream) (off): skips the source list and plays the best link. Hold Select on Play on a details page to pick by hand anyway.
- [Use Top Result](setting:tvos_settings_use_top_result) (off): with auto-select, take the first stream in the list's order. Off: when quality is tied, prefer a stream with a subtitle in your language.
- [Reuse Last Link](setting:tvos_settings_reuse_last_link) (off): plays the last working stream of the same movie or episode again while it's still valid. [Last Link Cache](setting:tvos_settings_last_link_cache) (1 Hour to 7 Days): how long it's kept.
- **Prefer Same Source / Binge Group**: across consecutive episodes and Continue Watching, plays streams from the same release group, add-on and resolution.
- [Remember Last Source Focus](setting:tvos_settings_remember_last_source_focus) (off): when picking by hand, the focus starts on the source played last (doesn't play it).
- [Move Last Played Source to Top](setting:tvos_settings_promote_last_played_source) (on): the source played last leads the source list. Off: it stays where your sort and add-on order put it, still marked **Last played**.
- [Background Pre-fetch](setting:tvos_settings_background_prefetch) (on): on a details page, sources are fetched and the best stream resolved ahead, for instant playback.
- [Match Subtitle Language](setting:tvos_settings_match_subtitle_language) (on): turns on the subtitle track in your Preferred Subtitle language in the player; with Auto Select Stream also prefers links that have it.

## Source Filters & Sorting

![Settings › Playback › Source Filters & Sorting › Stream Sort](images/playback-source-filters-sorting-stream-sort.jpg)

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
- **Wrong stream auto-plays**: turn on Use Top Result and order the add-ons, or turn off Auto Select Stream and pick by hand (or hold Select on Play).
- **4K stutters or the Apple TV gets hot**: keep Prefer Hardware Decoded Streams on and avoid AV1 streams.
