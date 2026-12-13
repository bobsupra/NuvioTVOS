# Plugins, plugins through AIOStreams, and CloudStream

Where: Settings › Integrations › Plugins (the Manage button on its card). Plugins are providers written in JavaScript, the same as Nuvio's plugins on Android. They run on the Apple TV itself: no server needed. They can give streams, subtitles, catalogs, metadata, search and ratings, and Usenet streams for Nuvio's own Usenet player.

## Add plugins
1. Get the repository link from the plugin's author: a `manifest.json` link, a GitHub link (a `blob` link is turned into a raw one by itself) or a short code from Nuvio on Android.

![Settings › Integrations › Plugins › Repository URL](images/integrations-plugins-plugins-repository-url.jpg)

2. Settings › Integrations › Plugins › [Repository URL](setting:tvos_settings_plugin_repository_url): enter it and add it. An iPhone near the Apple TV offers to type for it, so you can paste.
3. Turn on [Use Plugins](setting:tvos_settings_plugins_enabled) (one switch for all plugins). Its providers appear under the repository; each can be turned on or off.
The repository list syncs with your Nuvio account (also with Nuvio on Android and nuvio.tv).

## Each provider
Select a provider for its buttons:
- **Settings**: the provider's own form (API keys, logins, options), with **Save** and, when the plugin has it, **Verify** to check the key or login. Saved on this Apple TV for the active profile, unless Save to Nuvio Account is on.
- **Test**: one search for a sample movie or episode: the streams and subtitles it found, the time and its log lines.
- **Logs**: the provider's latest output (keys hidden).
- **Through AIOStreams** (off): see below.

## Repository settings

![Settings › Integrations › Plugins › Update Repository](images/integrations-plugins-update-repository.jpg)

- [Update Repository](setting:tvos_settings_plugin_update): download its newest version now. [Update Automatically](setting:tvos_settings_plugins_auto_update): at most once a day, when Nuvio starts.
- [Developer Mode](setting:tvos_settings_plugin_developer_mode) (per repository): downloads the providers' code again before every search, so changes show without updating.
- [Providers](setting:tvos_settings_plugin_providers): with many providers, the list folds; select to show them all.
- [Save to Nuvio Account](setting:tvos_settings_plugins_sync): the providers' settings, API keys and passwords included, kept in this profile of the Nuvio account, so a reinstall or another Apple TV gets them back once the repositories are back. Turning it off removes them from the account.

![Settings › Integrations › Plugins › Set Up from a Computer › Keep the Same Address](images/integrations-plugins-set-up-from-a-computer-keep-the-same-address.jpg)

- [Set Up from a Computer](setting:tvos_settings_plugins_web_setup): a page (QR code and address) for all of the above in a browser on the same network: add repositories, fill in settings, test providers, read logs. [Keep the Same Address](setting:tvos_settings_plugins_web_setup_keep) (bookmark it; give the Apple TV a fixed IP in the router), [New Address](setting:tvos_settings_plugins_web_setup_new_address), [Try Again](setting:tvos_settings_plugins_web_setup_retry).

## Where plugin results appear
- Streams: each provider is a group in the stream list next to the add-ons; debrid, torrent, Usenet and subtitle links behave like add-on streams. Plugins written for Apple TV show their streams while they search.
- Subtitles: in the player's subtitle list next to subtitle add-ons; Preferred Subtitle picks them too.
- Catalogs, details, search and ratings: a plugin that offers them works like an add-on on this Apple TV; its rows can be ordered and hidden in Home Catalogs, its ratings appear in Rating Providers & Order.
- Limits: 60 seconds per search, at most 10 plugins at once.

## Plugins through AIOStreams
With AIOStreams running inside Nuvio, a plugin can be one of AIOStreams' add-ons, so AIOStreams filters, sorts and formats its streams with everything else, and it's shown only there, not twice.
1. Set up AIOStreams in Nuvio (see the AIOStreams guide) and turn on Use Plugins.
2. In each plugin's settings (Settings › Integrations › Plugins › the provider › Settings), turn on **Through AIOStreams**.
3. On AIOStreams' configuration page (open it from the AIOStreams window on the Apple TV), go to **Addons** › **Marketplace**, add the **Nuvio plugins** card once and save. It makes one add-on per plugin set Through AIOStreams, with the plugin's name; the usual add-on options apply (timeout, default 20 s; resources; types).
4. Save the configuration. While AIOStreams runs with its add-on on, Nuvio leaves those plugins' own streams, subtitles, catalogs and details out; their ratings stay in Nuvio (AIOStreams has none).
Notes:
- Results come through AIOStreams when the plugin has finished searching (not while it searches).
- Usenet streams from plugins (Usenet Direct, NimeToDex NZB…) come through AIOStreams and play with Nuvio's Usenet servers. Usenet Direct has its own guide (usenet-direct).
- Without AIOStreams, or with Through AIOStreams off, the plugin shows directly again. Turning off Use Plugins also empties the Nuvio plugins card.

## CloudStream plugins
CloudStream extensions (made for the CloudStream app on Android) also run on the Apple TV.

![Settings › Integrations › Plugins › Repository URL](images/integrations-plugins-plugins-repository-url.jpg)

1. Add a CloudStream repository (repo.json or plugins.json) in [Repository URL](setting:tvos_settings_plugin_repository_url), like a plugin repository.
2. [CloudStream Support](setting:cs3_settings_runtime): a one-time download of about 40 MB (the Java runtime and the engine that run CloudStream extensions). Its state reads Not downloaded, Downloading, Installing, Ready, or Ready · running with the memory used. **Remove** deletes it at the next start of Nuvio.
3. Turn on an extension: Nuvio downloads it and converts it for Apple TV once for each version (up to a few minutes for big ones); Nuvio waits until it's done (**Cancel and Turn Off** stops it).
4. The extension gives streams for any title, and its own catalogs, search and details.

How a CloudStream extension finds a title:
- **Its own titles** (from its catalogs or search, `cs3:` ids, marked with the extension's logo or first letter): opened and played the extension's way.
- **Any other title** (from Cinemeta, TMDB…), as Nuvio on Android does: an extension built on TMDB (StreamPlay and similar) loads it by its TMDB id; any other extension is searched by the title's name (in the extension's language, the original one and TMDB's alternative titles), and the best match by name, year and type is used.
- **Anime sites** (Animasu, AnimeIndo, Anoboy…) number their pages like AniList (one page per season or cour, episodes from 1): the episode is looked up by its AniList entry first (the offline tables), then by TMDB's names and numbering.
- Its catalogs (the extension's main-page sections, and its search) are rows like an add-on's: order or hide them in Layout & Discovery › Home Catalogs. A section that takes over 30 s is skipped (a bot check can add up to 25 s).
- An extension's own settings open from its row; after a change it loads again and uses them from its next search. A setting that is a web page can't be shown on Apple TV. Some extensions have no settings.
- [CloudStream Log](setting:cs3_settings_log): what the extensions, the engine and its browser did (also at /cs3 of the setup page on a computer).

## Problems
- **A plugin gives nothing**: Use Plugins on and the provider on; open its Settings (many need a key or login, then Verify), run Test and read Logs.
- **A plugin shows twice (directly and in AIOStreams)**: turn on Through AIOStreams for it and add the Nuvio plugins card in AIOStreams; the direct group goes away while AIOStreams runs.
- **No plugin streams through AIOStreams**: check the Nuvio plugins card is in AIOStreams' Addons › Installed, the plugin is set Through AIOStreams, and its timeout in the card is long enough for slow plugins.
- **A CloudStream extension won't turn on**: CloudStream Support must be Ready; the first conversion takes minutes; read the CloudStream Log.
- **A CloudStream extension finds the wrong title or nothing**: for titles that aren't its own it searches by name; open the title from the extension's own catalog or search instead.
- **CloudStream rows are empty or slow**: a section that needs more than 30 s (or a bot check) is skipped; some sites block requests from some countries.
- **Plugins through AIOStreams don't show at all**: check all three switches: Use Plugins (Nuvio), Through AIOStreams (the plugin), the Nuvio plugins card (AIOStreams). CloudStream extensions don't go through AIOStreams; they always show directly.
