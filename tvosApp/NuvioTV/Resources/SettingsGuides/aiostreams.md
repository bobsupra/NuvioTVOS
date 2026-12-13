# AIOStreams in Nuvio

AIOStreams puts many stream add-ons (Torrentio, Comet, MediaFusion, debrid stores, Usenet indexers and more) together into one add-on, with one set of filters, one sort order and one look for every stream. Nuvio on Apple TV can use it in two ways:

- **Built into Nuvio**: the original, unmodified AIOStreams runs on the Apple TV itself (Settings › Integrations › AIOStreams, the card under Plugins). Nothing to host. You configure it from a computer or phone on the same network.
- **A hosted AIOStreams**: an instance on the web (a public one, ElfHosted, or your own server), added to Nuvio as an ordinary add-on.

## Why built in is better
- **One address for everything**: searches, debrid calls, NZB downloads and Usenet downloads all come from your home connection, as with a program at home. Indexers that punish a search from one address and an NZB download from another, or that block data-centre addresses, see nothing unusual. Users got indexer warnings with public instances, not with the built-in one. More in the usenet guide (Why running it on the Apple TV is better).
- **No limits of a shared instance**: no rate limits, up to 1000 add-ons in one configuration (public instances: often 15), regex filters and filters synced from a link allowed, so full templates such as Tamtaro's work.
- **Your keys stay on the Apple TV** (and in your Nuvio account only with Save to Nuvio Account).
- **Nothing to pay for or keep running**, and no public instance that goes down or turns Usenet off.

## Built into Nuvio

### What you need first
- A computer or phone with a web browser, on the same network as the Apple TV.
- Optional: the API key of your debrid service (TorBox, Real-Debrid, AllDebrid, Premiumize…), a TMDB API key, and for Usenet a provider and indexer keys (see Usenet through AIOStreams). Without debrid, P2P add-ons still work.

### Steps

![Settings › Integrations › AIOStreams › Start AIOStreams](images/integrations-aiostreams-start-aiostreams.jpg)

1. On the Apple TV, open Settings › Integrations › AIOStreams (the card under Plugins) and select [Start AIOStreams](setting:tvos_settings_aiostreams_start_title). The first start downloads AIOStreams' official image and unpacks it, which takes a while. The status then reads **Running**. Turn on [Start with Nuvio](setting:tvos_settings_aiostreams_auto_start_title) so it is ready whenever Nuvio runs.
2. The window shows the address of the **configuration page** and a QR code: `http://<the Apple TV's address>:8767/stremio/configure`. Open it in a browser on the computer, or scan the QR code with a phone. It is a configuration page, not an add-on address. It opens only while the AIOStreams window is open on the Apple TV.
3. On the configuration page (AIOStreams 2.39 and newer group the menu on the left into Sources, Streams, AIOStreams app, Install and Manage; older versions have one list):
   - **Services** (Sources): enter your debrid API key (the cogwheel on the service's row) and your TMDB key (Metadata). For Usenet add **NNTP**, see below.
   - **Addons** (Sources): in the **Marketplace** tab, add what you want: Torrentio, Comet, MediaFusion, StremThru Torz, Newznab for Usenet indexers… The **Nuvio plugins** card makes Nuvio's own plugins available inside AIOStreams: turn on Through AIOStreams in each plugin's settings first (see the plugins guide).
   - **Filters**, **Results** (sort order, duplicates, limits) and **Formatter** (Streams) are optional; the defaults work. Older versions: Filters, Sorting, Formatter, Deduplicator under Filters.
   - Create the configuration: **Install › Stremio** (older versions: **Save & Install**): under Create Configuration enter a **password** twice and select **Create**. Keep the password and the UUID AIOStreams shows; you need them to edit the configuration later. Later changes: **Save changes** at the top of the page.
4. Back on the Apple TV, Nuvio notices the saved configuration and adds the AIOStreams add-on by itself ("Addon added"). There is no add-on link to copy and nothing to install in Stremio. [Use the AIOStreams Addon](setting:tvos_settings_aiostreams_use_addon_title) turns it on or off.
5. Open a movie or an episode: AIOStreams' streams are in the stream list next to your other add-ons.

To change the configuration later, open the AIOStreams window on the Apple TV again, open the configuration page and sign in with the UUID and password.

### Usenet through AIOStreams (NNTP)
Nuvio plays AIOStreams' Usenet results itself, with its own Usenet player, from your provider. AIOStreams only searches the indexers.

![Settings › Integrations › Usenet › Add Server](images/integrations-usenet-add-server.jpg)

1. **Provider in Nuvio**: Settings › Integrations › Usenet › [Add Server](setting:usenet_add_server), then [Tune](setting:usenet_tune) (see the usenet guide).
2. **NNTP service in AIOStreams**: Services › add **NNTP** (called **Stremio NNTP** before AIOStreams 2.39). Enter the same provider: host, port (563), SSL on, username, password, connections (as many as the plan allows; the default 5 is slow for 4K). AIOStreams needs at least one server here, and sends it with each Usenet stream.
3. **In Nuvio turn on** [Always Use My Servers](setting:usenet_prefer_own_title) (Settings › Integrations › Usenet): Nuvio then downloads with your own servers, connections and Tune result instead of the server AIOStreams sends. With it off, the server from AIOStreams is used first, with its connection count.
4. **Indexers**: Addons › Marketplace › **Newznab**, once for each indexer: pick it in **Newznab URL** (NZBgeek, altHUB, DrunkenSlug, NinjaCentral, NZBFinder, DOGnzb… or Custom with the full API address ending in `/api`) and enter its **API Key**. In the add-on's advanced options set **Services** to NNTP only, so AIOStreams doesn't try TorBox or another service with these results. **Search Mode** Auto (Both searches twice and uses twice the API hits). Leave **AIOStreams Proxy Auth** empty: it isn't needed, the search and the NZB download already come from the same address (your Apple TV).
5. Save. Usenet results are tagged **UN** (**SN** before 2.39) and play through Nuvio Usenet.
- **Usenet Direct, NimeToDex NZB** and other add-ons or plugins that give NZB links work too: as a Stremio add-on by its address, or a plugin through the Nuvio plugins card.
- **Tamtaro's template**: in its Services step tick your Usenet service (NNTP / Stremio NNTP) under Usenet.
- **Other Usenet services in AIOStreams**: TorBox (Pro plan) downloads the release on TorBox's servers and plays it from there; **NzbDAV, AltMount, StremThru Newz** work when you run them on your own server the Apple TV can reach; **Easynews** plays straight from Easynews. The **AIOStreams** service (AIOStreams' own Usenet engine) does not work inside Nuvio: use NNTP instead.

### Nuvio plugins in AIOStreams (Usenet Direct and others)
Nuvio's own plugins (Usenet Direct, NimeToDex NZB, scrapers…) can be AIOStreams add-ons too, so AIOStreams filters, sorts and formats their streams with everything else. Three switches, in this order:

![Settings › Integrations › Plugins › Use Plugins](images/integrations-plugins-plugins-use-plugins.jpg)

1. **In Nuvio**: Settings › Integrations › Plugins › [Use Plugins](setting:tvos_settings_plugins_enabled) on. This is the master switch: with it off no plugin runs, and the Nuvio plugins card in AIOStreams stays empty. Add the plugin's repository there (Repository URL) and turn the provider on.
2. **In the plugin: its Settings › Through AIOStreams** on (Settings › Integrations › Plugins › the provider). Fill in its own settings too (Usenet Direct: the indexer API keys) and **Verify**.
3. **In AIOStreams' configuration page: Addons › Marketplace › Nuvio plugins**, add the card once and save. It makes one add-on per plugin set Through AIOStreams, with the plugin's name (timeout 20 s by default: raise it for slow plugins).
Then, while AIOStreams runs with its add-on on, those plugins show only inside AIOStreams' results, not twice.

**Usenet from a plugin through AIOStreams** (Usenet Direct, NimeToDex NZB): the plugin's NZB links pass through AIOStreams as Usenet streams and Nuvio plays them with your own provider from Settings › Integrations › Usenet. For this route you don't need Newznab add-ons in AIOStreams: the plugin searches the indexers itself. Two ways to get Usenet into AIOStreams, side by side:

| | Newznab add-ons in AIOStreams | Usenet Direct plugin through the card |
|---|---|---|
| Who searches the indexers | AIOStreams | the plugin |
| Indexer keys entered in | AIOStreams (Newznab, once per indexer) | the plugin's Settings in Nuvio |
| NNTP service in AIOStreams | needed | not needed |
| Priorities to save API limits | no | yes (see the usenet-direct guide) |
| Provider (Eweka, Newshosting…) | Settings › Integrations › Usenet in Nuvio, both ways | |

### Settings in the AIOStreams window

![Settings › Integrations › AIOStreams › Start AIOStreams](images/integrations-aiostreams-start-aiostreams.jpg)

- [Start AIOStreams](setting:tvos_settings_aiostreams_start_title): starts it (shown while it isn't running). The first start downloads and unpacks AIOStreams; it then runs until Nuvio is closed.
- [Start with Nuvio](setting:tvos_settings_aiostreams_auto_start_title): runs AIOStreams whenever Nuvio runs. Otherwise select Start AIOStreams after each start of Nuvio.
- [Use the AIOStreams Addon](setting:tvos_settings_aiostreams_use_addon_title): its streams and catalogs next to your add-ons, on this Apple TV only. Before a configuration is saved it reads "Save a configuration on the page and Nuvio adds the addon".
- [Keep the configuration page address](setting:tvos_settings_aiostreams_keep_address_title): the address and QR code stay the same while the Apple TV keeps its network address, so a bookmark keeps working (a fixed address for the Apple TV in the router keeps it so). Off: a new address each time.
- Version: [Check for updates](setting:tvos_settings_check_updates) looks for a newer AIOStreams; [Update AIOStreams](setting:tvos_settings_aiostreams_update_title) installs it while the current one keeps running, and it takes over at the next start of Nuvio. [Use the previous version](setting:tvos_settings_aiostreams_previous_version_title) goes back to the one before, from the next start. Updates happen only when you ask, never by themselves.
- [Source](setting:tvos_settings_aiostreams_source_title): where AIOStreams is installed from: AIOStreams' official image (default), another image or tag, or the address of a package (aio.tar.gz); from the next start. [Restore the default source](setting:tvos_settings_aiostreams_restore_source_title) goes back to the official image.
- [Save to Nuvio Account](setting:tvos_settings_aiostreams_save_account_title): keeps these settings and the configuration with its password in this profile of the Nuvio account, so a reinstall or another Apple TV gets them back. Each Apple TV still runs its own AIOStreams.
- [Anime searches](setting:tvos_settings_aiostreams_anime_searches_title) (with the AniList integration): which ids Nuvio sends AIOStreams for an anime (the AniList id, the IMDb/Kitsu id, or both).
- [Node.js memory limit](setting:tvos_settings_aiostreams_memory_limit_title) (By Apple TV, or a fixed 1024, 768 or 512 MB): how far AIOStreams' memory may grow before Node.js frees it, from the next start. tvOS closes Nuvio when Nuvio and AIOStreams together pass its limit. By Apple TV uses half of what tvOS still allows Nuvio when AIOStreams starts (384–1024 MB).
- [Detailed AIOStreams log](setting:tvos_settings_aiostreams_detailed_log_title): every request in the log, not only warnings and errors (from the next start). The window also shows the status, start times, memory and the log, and **Last run**: how the previous run ended.
- [Test Node.js only](setting:tvos_settings_aiostreams_test_node_title): runs a short Node.js test without AIOStreams (memory, WebAssembly, files, network). Close and reopen Nuvio afterwards to start AIOStreams.

### Load on the Apple TV
- **Memory**: AIOStreams uses roughly 200 MB after its start, around 300 MB after the first searches and up to about 400 MB while it updates its anime databases. The AIOStreams window shows the current memory.
- **Processor**: AIOStreams works while streams are searched (a few seconds) and at its start; while a video plays it is idle, apart from an occasional data update. Picture and sound processing in the player (Dolby Vision, upscaling, height channels) doesn't compete with it.
- On an Apple TV 4K (3rd generation) even large configurations such as Tamtaro's run fine. On older or smaller models, or if Nuvio closes during searches: Node.js memory limit 768 or 512 MB, fewer add-ons, Detailed AIOStreams log off.
- The first search after AIOStreams starts is the slowest; Nuvio warms AIOStreams up after each start and after more than a minute on the Home screen.

### Templates (for example Tamtaro's)
AIOStreams 2.39 and newer: on **Home**, the templates' **Import a template** button › Import from URL. Older versions: **Save & Install** › **Import Template**. Paste the template's link (Tamtaro's: `https://git.tamtaro.de/complete.json`), follow its steps (services, options, keys, languages; pick the formatter style made for Apple TV if there is one) and save. A full template replaces the whole configuration; a partial one changes only its part (filters, formatter). The built-in AIOStreams allows the regex filters and synced filters these templates need.

### Reinstall, another Apple TV

![Settings › Integrations › AIOStreams › Save to Nuvio Account](images/integrations-aiostreams-save-to-nuvio-account.jpg)

- With [Save to Nuvio Account](setting:tvos_settings_aiostreams_save_account_title) on, a reinstalled Nuvio (or another Apple TV) signed in to the same account and profile gets the settings and the configuration back; AIOStreams installs itself again and the add-on reappears.
- Without it, the configuration is gone with the app: import a backup you exported on the configuration page (Manage › Configuration), or set it up again (a template makes it quick). Turn the switch on before a reinstall (for example before the signing certificate expires).
- If tvOS clears AIOStreams' data, Nuvio restores the configuration from its own backup on the Apple TV.

### Problems
- **The first search after a start is slow**: that's normal, the next ones are faster. Start with Nuvio gets AIOStreams ready before you search.
- **"Started, but not answering"** or **"Node.js stopped"**: close Nuvio completely (press the TV button twice and swipe Nuvio up) and open it again. AIOStreams can only restart together with Nuvio.
- **No AIOStreams streams**: check that Use the AIOStreams Addon is on, that the configuration has add-ons (Addons › Installed / My Addons), and that the debrid key is valid.
- **No Usenet results**: the NNTP service is missing in Services, the Newznab add-on's Services don't include NNTP, or the indexer key or its daily limit is the problem (the indexer's website shows the API hits used).
- **Usenet results show but don't play**: the provider login is wrong, or no provider is set in the NNTP service or in Settings › Integrations › Usenet.

![Settings › Integrations › Usenet › Always Use My Servers](images/integrations-usenet-always-use-my-servers.jpg)

- **Usenet is slow through AIOStreams but fast with Usenet Direct**: AIOStreams' server came with few connections; turn on [Always Use My Servers](setting:usenet_prefer_own_title) in Settings › Integrations › Usenet.
- **Nuvio closes while searching**: a very large configuration may need more memory than the Apple TV allows. Try a lower Node.js memory limit or fewer add-ons.
- **The configuration page doesn't open**: the AIOStreams window must be open on the Apple TV, and the computer on the same network.
- **After an AIOStreams update the page looks different**: AIOStreams 2.39 regrouped the page (Services, Addons, Filters, Results, Formatter, Playback, Install, Manage). Every setting is still there.

## A hosted AIOStreams
1. Open the instance's configuration page in a browser (an address ending in `/stremio/configure`) and configure it the same way.
2. Copy the add-on's link (it ends in `manifest.json`) from **Install › Stremio** (older versions: **Save & Install** › **Install** › **Copy URL**).

![Settings › Integrations › Add-ons › Add-on URL](images/integrations-add-ons-add-ons-add-on-url.jpg)

3. On the Apple TV: Settings › Integrations › Add-ons › [Add-on URL](setting:tvos_settings_add_on_url), enter the link (an iPhone near the Apple TV offers to type for it, so you can paste) and add it. **Add-on Name** is optional.

![Settings › Playback › Source Filters & Sorting › Preserve Addon Results & Order](images/playback-source-filters-sorting-preserve-addon-results-order.jpg)

4. Optional: Settings › Playback › Source Filters & Sorting › [Preserve Addon Results & Order](setting:tvos_settings_preserve_addon_order) shows AIOStreams' results in its own order, without Nuvio's filtering.
With a public instance and Usenet, the search comes from the instance's address and the NZB download from yours; see Why built in is better.
