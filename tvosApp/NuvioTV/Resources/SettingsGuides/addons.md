# Stremio add-ons

Nuvio gets its catalogs, streams and subtitles from Stremio add-ons and from plugins. Where: Settings › Integrations › Add-ons (the Manage button on its card).

## Add a Stremio add-on
1. Get the add-on's install link from its website. It ends in `manifest.json` or starts with `stremio://`. If the add-on has a configuration page (debrid key, languages, quality), configure it there first: the link then holds your choices.

![Settings › Integrations › Add-ons › Add-on URL](images/integrations-add-ons-add-ons-add-on-url.jpg)

2. On the Apple TV: Settings › Integrations › Add-ons › [Add-on URL](setting:tvos_settings_add_on_url), enter the link and add it. An iPhone near the Apple TV offers to type for it, so you can paste the link there. [Add-on Name (Optional)](setting:tvos_settings_add_on_name_optional) gives it your own title (e.g. AIOStreams 4K).
3. Add-ons sync with your Nuvio account, so other devices signed in to the same profile get them too. [Refresh Add-ons](setting:tvos_settings_refresh_addons) reloads them from the account without clearing caches.
No phone or computer at hand? [Install Add-on via Browser](setting:tvos_settings_addon_install_browser_title) opens the add-on's configuration page on the TV itself, and its Install button adds the add-on to Nuvio; an installed add-on with a gear (**Configure**) opens its page again to change its settings. See the add-on setup browser guide.
In the list, each add-on can be turned on or off, moved up or down (the order matters for catalogs and sorting), renamed ([Rename Add-on](setting:tvos_settings_rename_addon)) and removed. A profile set to use the primary profile's add-ons shows **Using Primary Profile Add-ons** and can't change them.


## What an add-on does
An add-on can give any of four things, as its manifest says:
- **Catalogs**: rows of titles for Home, Discover and Search (Cinemeta's Popular and Top Rated, an anime add-on's Airing, a list add-on's lists).
- **Details (meta)**: a title's description, cast, seasons and episodes.
- **Streams**: the links you play.
- **Subtitles**.
A catalog add-on (for example Cinemeta) fills Home and the search; a stream add-on gives the streams when you open a title. You need at least one of each.

## Catalogs, details and ids
Every title has an id, and its form says where it's from: `tt1234567` (IMDb, Cinemeta), `tmdb:603`, `kitsu:1376`, `mal:21`, `anilist:21`, or an add-on's own prefix. An add-on's manifest lists the types (movie, series, anime, tv…) and id prefixes it handles, and Nuvio only asks an add-on for titles it handles.
- Details come from your metadata add-ons in their order (the first one that answers wins; for a series, one with episodes), then Cinemeta. AniList, MyAnimeList and Kitsu titles come straight from those sites when their integrations are on. A `tmdb:` or `simkl:` id is turned into the IMDb id (with TMDB set up) so Cinemeta and the stream add-ons know it. TMDB then fills in translations, artwork and more (TMDB settings).
- **Streams** are asked by the title's IMDb id when it has one (`tt…`, plus `:season:episode` for an episode), because that's what most stream add-ons know. An add-on that puts its own prefix in front of an IMDb id ("cotonet:tt16418808") is understood too. Anime ids are converted for add-ons that don't know them (see the anime guide).
- **"No compatible add-ons"** in the stream list means none of your stream add-ons handles this title's type or id: for example only an IMDb-only add-on for a Kitsu title with conversion off, or a type (tv, channel) none of them offers.

The order of add-ons matters: it's the order of their catalogs (with Catalog Order: Addon Order), of the details' sources, and of the add-on pills in the stream list.

## Plugins and CloudStream
Plugins (JavaScript providers) and CloudStream extensions run on the Apple TV itself: see the plugins guide, also for using plugins through AIOStreams.

## Many add-ons at once
AIOStreams puts many stream add-ons into one, with shared filters and sorting. It can run inside Nuvio on the Apple TV: see the AIOStreams guide.

## Where the streams come from

![Settings › Playback › Source Filters & Sorting › Preserve Addon Results & Order](images/playback-source-filters-sorting-preserve-addon-results-order.jpg)

- Settings › Playback › Source Filters & Sorting decides how Nuvio filters and orders the streams. [Preserve Addon Results & Order](setting:tvos_settings_preserve_addon_order) keeps each add-on's own results and order (good with AIOStreams).
- Settings › Layout & Discovery › Stream List changes how the stream list looks.

## Problems
- **"No addons installed"**: add a catalog add-on and a stream add-on.
- **An add-on returns nothing**: open its configuration page again (its gear in the list, or its website), check its keys, install the new link if it changed, then Refresh Add-ons.
- **An add-on's link doesn't work**: the link must be the add-on's manifest (`…/manifest.json`), not its website or its configuration page.
