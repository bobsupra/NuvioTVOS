# Usenet Direct (plugin)

Usenet Direct is a Nuvio plugin that searches Usenet **indexers** (NZBGeek, altHUB, Usenet-Crawler, DogNZB and one custom indexer of your choice) for the movie or episode you open, and gives Nuvio Usenet streams (NZB links). Nuvio then plays them with **your own provider** from Settings › Integrations › Usenet. Everything runs on the Apple TV: the search, the NZB download and the video download all come from your home address, and your API keys go only to the indexers themselves. It runs on Apple TV only.

Usenet Direct finds releases; it doesn't download them. The provider (Eweka, Newshosting…) is always set in Settings › Integrations › Usenet, never in the plugin. See the usenet guide for how the two halves fit, and why running on the Apple TV is safer for your indexer account.

## What you need first

![Settings › Integrations › Usenet › Add Server](images/integrations-usenet-add-server.jpg)

- A Usenet provider, added in Settings › Integrations › Usenet › [Add Server](setting:usenet_add_server) (see the usenet guide).
- The API key of at least one indexer: on the indexer's website, in your profile (NZBGeek: nzbgeek.info › Profile; altHUB: althub.co.za › Profile; Usenet-Crawler: usenet-crawler.com › Profile; DogNZB: dognzb.cr › Profile). Another Newznab indexer (DrunkenSlug, NinjaCentral, NZBFinder…) goes in the custom indexer.

## Install

![Settings › Integrations › Plugins › Use Plugins](images/integrations-plugins-plugins-use-plugins.jpg)

1. Settings › Integrations › Plugins: turn on [Use Plugins](setting:tvos_settings_plugins_enabled).
2. [Repository URL](setting:tvos_settings_plugin_repository_url): enter `https://raw.githubusercontent.com/david325345/nuvio-plugins/main/manifest.json` and add it. The repository list syncs with your Nuvio account, so adding it on nuvio.tv works too.
3. Usenet Direct appears under Providers. Open it, then its **Settings**.
4. Typing keys with the Siri Remote is slow: [Set Up from a Computer](setting:tvos_settings_plugins_web_setup) (in Plugins) shows an address and a QR code. Open it in a browser on a computer or phone on the same network to enter the keys, run a test search and read the log. It works only while that screen is open on the Apple TV.

## Settings
- **NZBGeek / altHUB / Usenet-Crawler / DogNZB API key**: the key of each indexer you have. Every indexer with a key is searched.
- **Custom indexer — name / API URL / API key**: any other Newznab indexer. The API URL is the full address of its API, usually ending in `/api`: DrunkenSlug `https://drunkenslug.com/api`, NinjaCentral `https://ninjacentral.co.za/api`, NZBFinder `https://nzbfinder.ws/api` (the indexer's API or profile page shows it).
- **<indexer> — priority** (1 — always; 2 — only if priority 1 finds too little; 3 — only if 1 and 2 find too little): indexers with the same priority are searched together. Default 1 for all: everything at once.
- **Try the next priority when fewer results than** (1 = nothing found, 3, 5, 10): when priority 1 found fewer usable streams (after the filters below) than this, priority 2 is asked; priority 3 only after 2. An error, a timeout or a used-up daily limit counts as nothing found.
- **Highest resolution** (2160p, 1080p, 720p) and **Include SD** (off).
- **Results per indexer** (10, 20, 30, 50; default 20).
- **Max movie size (GB)**, **Max episode size (GB)**: blank for no limit. Useful against 60–80 GB remuxes on a slower line.
- **Czech/Slovak audio and subtitles first** (on): releases with CZ/SK dubbing or subtitles in their name go first.
- **Hide CAM/TS** (on): leaves out cinema recordings.
- **CZ/SK subtitles from Titulky.com** (off): see below.
- **Verify**: checks each key with the indexer (and the Titulky.com service when it is on) and shows ✓ or ✕ with the reason, plus each indexer's priority.

## Priorities: saving free API limits
Free indexer tiers allow few searches a day. Give the indexer you want used first priority 1 and the others 2 or 3: they are asked only when priority 1 finds too little. Example: altHUB 1, DrunkenSlug (custom) 2, Try the next priority when fewer results than 3. The plugin's log then shows `P1: altHUB 0 → P2: DrunkenSlug 7`, and `P2: — (DrunkenSlug)` when priority 2 wasn't needed.

## How it searches
- Movies by IMDb id; series by IMDb id where the indexer supports it, otherwise by TVDB or TVmaze id.
- Results are kept for an hour (empty ones 15 minutes): opening the same movie or episode again doesn't use an API hit.
- When an indexer says its daily limit is used up, it is skipped until midnight UTC, also after Nuvio restarts. When an indexer reports that the last allowed request was just used, it is skipped right away instead of spending one more request on an error.
- With more than one indexer, each indexer's streams show as soon as it answers; the sorted list replaces them when all are done.
- Filtered out: passworded releases, releases of another movie or episode, sizes over the limits, CAM/TS, resolutions over the highest one.
- Order: CZ/SK audio and subtitles first (when on), then resolution, source (remux, Blu-ray, WEB…) and size.

## The stream card
The name reads `UD · <indexer>` with the resolution (and 🇨🇿 for CZ/SK audio). The description has the release name, the source, codec and HDR, the release group, audio and subtitle languages, size, age and the number of grabs.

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
- **No Usenet Direct streams**: select Verify. ✕ next to an indexer: a wrong key, an expired account or a used-up daily limit. All ✓: the indexers have nothing for this title, or the filters removed it (highest resolution, size limits, Hide CAM/TS). The log on the Set Up from a Computer page shows each indexer's count.
- **Streams are there but don't play**: no provider is set in Settings › Integrations › Usenet. Usenet Direct gives only the NZB; Nuvio needs your provider to download the video.
- **An indexer is skipped**: its daily limit was used up; it is asked again after midnight UTC.

![Settings › Integrations › Usenet › Check Availability on Usenet](images/integrations-usenet-check-availability-on-usenet.jpg)

- **Too many API hits used**: use priorities, and keep [Check Availability on Usenet](setting:usenet_auto_check_title) (Settings › Integrations › Usenet) Off or low: each check downloads an NZB.
- **Not in AIOStreams' results**: Through AIOStreams is on, but the Nuvio plugins card isn't in AIOStreams' configuration; add it and save. Until AIOStreams asks for the plugins, and whenever AIOStreams isn't running, Nuvio shows the plugin's streams directly.
- **A slow start on big releases**: normal for 30–60 GB files (15–20 s); see Starting time in the usenet guide.
