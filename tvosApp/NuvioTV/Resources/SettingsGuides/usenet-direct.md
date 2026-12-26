# Usenet Direct (plugin)

Usenet Direct is a Nuvio plugin that searches Usenet **indexers** (NZBGeek, altHUB, Usenet-Crawler, DogNZB, NinjaCentral, DrunkenSlug and up to 10 custom indexers, NZBHydra2 and Prowlarr included) for the movie, episode or anime you open, and gives Nuvio Usenet streams (NZB links). Nuvio then plays them with **your own provider** from Settings › Integrations › Usenet. Everything runs on the Apple TV: the search, the NZB download and the video download all come from your home address, and your API keys go only to the indexers themselves. It runs on Apple TV only.

Usenet Direct finds releases; it doesn't download them. The provider (Eweka, Newshosting…) is always set in Settings › Integrations › Usenet, never in the plugin. See the usenet guide for how the two halves fit, and why running on the Apple TV is safer for your indexer account.

## What you need first

![Settings › Integrations › Usenet › Add Server](images/integrations-usenet-add-server.jpg)

- A Usenet provider, added in Settings › Integrations › Usenet › [Add Server](setting:usenet_add_server) (see the usenet guide).
- The API key of at least one indexer: on the indexer's website, in your profile (NZBGeek: nzbgeek.info › Profile; altHUB: althub.co.za › Profile; Usenet-Crawler: usenet-crawler.com › Profile; DogNZB: dognzb.cr › Profile; NinjaCentral and DrunkenSlug: Profile). Another Newznab indexer (NZBFinder…), NZBHydra2 or Prowlarr goes in a custom indexer.

## Install

1. Settings › Integrations › Usenet: select [Usenet Direct](setting:usenet_direct_title). A window shows the address of the plugin's repository, already filled in. **Change Address** is there in case the plugin has moved; otherwise leave it.
2. Select **Install**. Nuvio adds the repository and turns [Use Plugins](setting:tvos_settings_plugins_enabled) on.
3. The plugin's settings open. Enter the API key of at least one indexer, select **Verify**, then **Save**.
4. Typing keys with the Siri Remote is slow: [Set Up from a Computer](setting:tvos_settings_plugins_web_setup) (Settings › Integrations › Plugins) shows an address and a QR code. Open it in a browser on a computer or phone on the same network to enter the keys, run a test search and read the log. It works only while that screen is open on the Apple TV.

Later the same row opens the plugin's settings. It says **Turn On** when plugins, or Usenet Direct, are turned off. To update or remove the plugin, go to Settings › Integrations › Plugins, where it is listed with the others.

### By its address

![Settings › Integrations › Plugins › Use Plugins](images/integrations-plugins-plugins-use-plugins.jpg)

1. Settings › Integrations › Plugins: turn on [Use Plugins](setting:tvos_settings_plugins_enabled).
2. [Repository URL](setting:tvos_settings_plugin_repository_url): enter `https://raw.githubusercontent.com/david325345/nuvio-plugins/main/manifest.json` and add it. The repository list syncs with your Nuvio account, so adding it on nuvio.tv works too.
3. Usenet Direct appears under Providers. Open it, then its **Settings**.

## Settings
- **NZBGeek / altHUB / Usenet-Crawler / DogNZB / NinjaCentral / DrunkenSlug API key**: the key of each indexer you have. Every indexer with a key is searched.
- **Custom indexers** (0–10, default 1): how many custom indexers the settings show. Older Nuvio versions show the new fields after you save and open the settings again.
- **Custom indexer N — name / API URL / API key**: any other Newznab indexer. The API URL is the full address of its API, usually ending in `/api`, for example NZBFinder `https://nzbfinder.ws/api` (the indexer's API or profile page shows it). NZBHydra2: `http://<computer>:5076/api` with Hydra's API key. Prowlarr: one indexer's address, `http://<computer>:9696/1/api` (the number is the indexer's id in Prowlarr), with Prowlarr's API key.
- **<indexer> — priority** (1 — always; 2 — only if priority 1 finds too little; 3 — only if 1 and 2 find too little): indexers with the same priority are searched together. Default 1 for all: everything at once.
- **Try the next priority when fewer results than** (1 = nothing found, 3, 5, 10): when priority 1 found fewer usable streams (after the filters below) than this, priority 2 is asked; priority 3 only after 2. An error, a timeout or a used-up daily limit counts as nothing found.
- **Highest resolution** (2160p, 1080p, 720p) and **Include SD** (off).
- **Results per indexer** (10, 20, 30, 50; default 20).
- **Max movie size (GB)**, **Max episode size (GB)**: blank for no limit. Useful against 60–80 GB remuxes on a slower line. Season packs are not limited: Nuvio downloads only the episode from them.
- **Season packs** (on): also searches the whole season and offers its packs. See Season packs below.
- **Search by title when the id finds nothing** (on): one more request by the title and year when the id search finds nothing or the indexer can't search by id.
- **Order** (Standard): how the streams are sorted. See Order below.
- **Preferred language first** (Czech/Slovak; or German, French, Spanish, Italian, Polish, Hungarian, Dutch, Portuguese, Russian, Japanese, No preference): releases with this audio go first, then releases with its subtitles. If you turned off Czech/Slovak first in an older version, this starts on No preference.
- **Hide CAM/TS** (on): leaves out cinema recordings.
- **CZ/SK subtitles from Titulky.com** (off): see below.
- **Indexer statistics** (on): see Statistics below.
- **Verify**: checks each key with the indexer (and the Titulky.com service when it is on) and shows ✓ or ✕ with the reason, plus each indexer's priority.

## Statistics
**Statistics** at the top of the plugin's settings opens a window that shows how each indexer with a key answered, today or in the last 30 days: how many requests Usenet Direct sent it, how many came back with results (green), empty (gray) or failed (red), how many releases they brought and how long an answer took on average. It also shows the last problem with its time, a pause the indexer is in, and how much of the daily limit is used, when the indexer reports it (NZBGeek doesn't).

The window has three looks, and Nuvio remembers the one you pick:
- **Overview**: totals of all indexers and a chart of the last 30 days. Move to the chart and press left or right to go through the days.
- **Cards**: one card per indexer.
- **Rows**: one row per indexer, so they are easy to compare.

Good to know:
- Only searches sent to the indexer count, one for each page of results. Results kept from an earlier search don't, so opening the same movie again adds nothing.
- An empty answer isn't an error: the indexer just doesn't have the title.
- The plugin only searches, so it can't tell which streams played. Nuvio downloads the video from your provider.
- The plugin counts and keeps the numbers for 30 days, then deletes the oldest day. They stay on this Apple TV and are never sent anywhere. Turning **Indexer statistics** off hides them, and the next search deletes them.

## Priorities: saving free API limits
Free indexer tiers allow few searches a day. Give the indexer you want used first priority 1 and the others 2 or 3: they are asked only when priority 1 finds too little. Example: altHUB 1, DrunkenSlug (custom) 2, Try the next priority when fewer results than 3. The plugin's log then shows `P1: altHUB 0 → P2: DrunkenSlug 7`, and `P2: — (DrunkenSlug)` when priority 2 wasn't needed.

## How it searches
- Movies by IMDb id; series by IMDb id where the indexer supports it, otherwise by TVDB or TVmaze id.
- When the id finds nothing, or the indexer can't search by id, one more request by title (and year for movies, season and episode for series). Only releases that start with that title and year or season are kept, so other titles with the same words are left out. Turn off Search by title when the id finds nothing to save that request on free tiers.
- Anime: Nuvio asks the plugin by the IMDb id with TheTVDB's season and episode, which it converts from AniList, MyAnimeList and Kitsu ids with its own offline tables while [Convert IDs for Other Add-ons](setting:settings_anilist_convert_ids;group=settings_anilist_setup_title) is on (the default; see the anime guide). Releases named only with an episode number (`Show - 05`) are not found.
- Results are kept for an hour (empty ones 15 minutes), season packs 6 hours: opening the same movie or episode again doesn't use an API hit.
- When an indexer says its daily limit is used up, it is skipped until midnight UTC, also after Nuvio restarts. When an indexer reports that the last allowed request was just used, it is skipped right away instead of spending one more request on an error. When it only says too many requests at once (HTTP 429, common with NZBHydra2 and Prowlarr), it is paused for as long as it asks, at most 15 minutes.
- With more than one indexer, each indexer's streams show as soon as it answers; the sorted list replaces them when all are done. A release that several indexers have (same name and size) shows once, from the first indexer by priority.
- Filtered out: passworded releases, releases of another movie or episode, sizes over the limits, CAM/TS, resolutions over the highest one.

## Season packs
Beside the episode, Usenet Direct searches the whole season once (one more request per season and indexer, kept for 6 hours, so the next episodes don't ask again). A pack of the season (`S04`, `Season 4`) or of several seasons (`S01-S08`) is offered with `📦 pack` on its card, and Nuvio Usenet downloads and plays only the episode's file from it, not the whole pack. A single episode goes before a pack of the same resolution and source. Some packs have scrambled file names: then Nuvio says The episode wasn't found in this pack; choose another stream. Turn off Season packs to skip that request.

## Order
**Preferred language first** always goes first. Then:
- **Standard**: resolution, source (remux, Blu-ray, WEB…) and size, as before.
- **Balanced**: quality tiers (4K remux first, then 4K Blu-ray, 1080p remux, 4K WEB…), release groups known for good encodes (from TRaSH Guides) first, and sizes near 30 GB for a movie and 5 GB for an episode.
- **Best quality**: remux and the best encodes first, whatever the size.
- **Smaller files**: 1080p WEB first, then 4K WEB, HEVC and AV1 preferred, sizes near 12 GB and 2 GB.
- **1080p SDR**: 720p–1080p without HDR or Dolby Vision first, for TVs that don't do HDR.

Balanced, Best quality, Smaller files and 1080p SDR are the presets of Nuvio on Android TV. They leave out heavily compressed groups (YIFY, YTS…) and labelled upscales while at least 5 other streams are left, and show at most a few streams of one resolution and source at the top, so the list starts with a choice.

## The stream card
The name reads `UD · <indexer>` with the resolution (and 🇨🇿 for CZ/SK audio, `📦 pack` for a season pack). Through NZBHydra2 or Prowlarr it shows the indexer behind the result: `UD · NZBgeek (Hydra)`. The description has the release name, the source, codec and HDR, the release group, audio and subtitle languages, size, age and the number of grabs.

## CZ/SK subtitles from Titulky.com
Optional, off by default. After the search, one request with the IMDb id and the release names (no keys, nothing about you) asks the Titulky.com add-on which releases already have Czech or Slovak subtitles there: `👑 🇨🇿` means subtitles made for the same release group and source, `🇨🇿🇸🇰` for the same source. Marked releases move up in the CZ/SK order. The list waits at most 1 second for the answer. The service allows 30 requests a minute per address; over that, the marks pause for a moment.

## Through AIOStreams
To have AIOStreams (built into Nuvio) filter, sort and format Usenet Direct's streams with the rest:
1. In the plugin's settings turn on **Through AIOStreams**.
2. On AIOStreams' configuration page add the **Nuvio plugins** card (once) and save.
The streams are then shown only inside AIOStreams' results, not twice. The Titulky.com mark is also in the `indexer` field, which AIOStreams' Preferred expressions and formatter can use. See the plugins and aiostreams guides.

## Usenet Direct as a hosted add-on
Usenet Direct also exists as a Stremio add-on that runs on a server and is set up on its `/configure` page. Then the search and the NZB download come from that server's address and the keys are kept in the add-on's configuration on that server. The plugin keeps everything on your Apple TV, which is why the plugin is the recommended way in Nuvio. Don't use both at once with the same indexer keys: it doubles the API hits.

## Problems
- **No Usenet Direct streams**: select Verify. ✕ next to an indexer: a wrong key, an expired account or a used-up daily limit. All ✓: the indexers have nothing for this title, or the filters removed it (highest resolution, size limits, Hide CAM/TS). The log on the Set Up from a Computer page shows each indexer's count and how it searched (`[tvdbid]`, `[imdbid → title]`, `+ season` for season packs).
- **No streams for an anime**: the log says the anime id wasn't converted: keep Convert IDs for Other Add-ons on; if it is on, turn on the title's source in Settings › Integrations › Anime Integrations (Kitsu for the Kitsu add-on's titles). Or Nuvio couldn't place the episode, or the releases are named only with an episode number.
- **"The episode wasn't found in this pack."**: the season pack has scrambled file names. Choose another stream, or turn off Season packs.
- **Streams are there but don't play**: no provider is set in Settings › Integrations › Usenet. Usenet Direct gives only the NZB; Nuvio needs your provider to download the video.
- **An indexer is skipped**: its daily limit was used up; it is asked again after midnight UTC. `Too many requests (paused for … s)`: it asked for a pause (HTTP 429); it is asked again after it.

![Settings › Integrations › Usenet › Check Availability on Usenet](images/integrations-usenet-check-availability-on-usenet.jpg)

- **Too many API hits used**: use priorities, and keep [Check Availability on Usenet](setting:usenet_auto_check_title) (Settings › Integrations › Usenet) Off or low: each check downloads an NZB.
- **Not in AIOStreams' results**: Through AIOStreams is on, but the Nuvio plugins card isn't in AIOStreams' configuration; add it and save. Until AIOStreams asks for the plugins, and whenever AIOStreams isn't running, Nuvio shows the plugin's streams directly.
- **A slow start on big releases**: normal for 30–60 GB files (15–20 s); see Starting time in the usenet guide.
