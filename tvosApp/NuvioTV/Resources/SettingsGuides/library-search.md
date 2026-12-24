# Library, Search, Discover and Recap

## Library
Where: Library in the sidebar. Three tabs:
- **Saved**: the titles you added with **Add to library** (the "+" on a details page). With Library Source set to Trakt or Simkl it's that tracker's list (see the trackers guide). "Your library is empty" until you add something.

![Settings › Integrations › Debrid › Cloud library](images/integrations-debrid-cloud-library.jpg)

- **Cloud**: the files already in your debrid accounts (TorBox, Premiumize), to play them directly, even ones no add-on lists. Needs the account connected and [Cloud library](setting:debrid_cloud_library) on (Settings › Integrations › Debrid). "No cloud account connected" otherwise.
- **Servers**: the titles synced from your own servers (Plex, Jellyfin, Emby, SMB), by library. The tab shows only when a server has synced titles.

Filters along the top:
- Saved: **Sort** (Date Added, Title, Year), **Group** (None, Type), **Content** (All, Movies, Series), **Status** (All, Watching, Plan to Watch, On Hold, Completed, Dropped), **Genre**, **Source**. Hold Select on a saved item to change its watch status.
- Servers: **Sort** (Title, Newest), the server or library (**Select provider**), **Movies** or **Series** (**Select type**).
"No matching titles": "Try changing or clearing your filters."

## Year Recap
Open **Watch Recap** in Settings › Account & Profiles for your year in review in slides:
- **Total watch time** across movies, episodes and Live TV.
- **#1 Series of the Year** and **#1 Movie of the Year**, with how many shows, episodes and movies you watched.
- **Your Top Genres**, **Live TV & Broadcasts** (top channels, categories and programmes).
- **Your Watching Rhythm**: **Active Days**, **Best Streak**, **Peak Month**, **Peak Hour**, and **Month by Month**.
- A **Summary Card** at the end.
It builds itself from what you watch in Nuvio on this profile; "No 2026 watch history logged yet" until you've watched something. Live TV is counted from the time Recap's Live TV logging started ("Logging active"). The soundtrack can be muted.

## Search

![Settings › Layout › Discovery › Search Style](images/layout-discovery-discovery-search-style.jpg)

Where: Search in the sidebar. Type at least 2 characters; "Recent searches" lists what you looked for (**Clear** empties it). Or say it: press the remote's microphone button briefly, then hold it and speak ("Shrek", "search for Naruto"); see the Voice Control guide.
Results come from:
- your catalog add-ons that can search (Cinemeta and others),

![Settings › Integrations › Anime Integrations › AniList › Home and Search › Search AniList](images/integrations-anime-integrations-anilist-home-and-search-search-anilist.jpg)

- AniList, MyAnimeList and Kitsu when their integrations and their search are on ([Search AniList](setting:settings_anilist_search), [Search MAL](setting:settings_mal_search), [Search Kitsu](setting:settings_kitsu_search); [Hide Cinemeta Duplicates](setting:settings_anilist_hide_duplicates) leaves out Cinemeta's copy of an anime AniList also found),
- a mark on each card shows where it's from.
Settings › Layout & Discovery › Discovery: [Search Style](setting:tvos_layout_search_style) (Netflix, Classic, Native, Grid: which keyboard and layout) and [Prefer Add-on Artwork in Search](setting:layout_prefer_addon_artwork_in_search) (the add-ons' own posters instead of Cinemeta's or TMDB's).

## Discover

![Settings › Layout › Discovery › Discover Entry](images/layout-discovery-discovery-discover-entry.jpg)

In Search before you type or as its own Sidebar tab (Settings › Layout & Discovery › Discovery › [Discover Entry](setting:tvos_layout_discover_entry): Search, Sidebar, or Off). Browse a catalog by type and genre: **Popular**, **All Genres** or a genre, from your catalog add-ons; the grid loads more as you scroll. When set to Sidebar, Discover gets its own tab right after Search and Search simply asks you to type ("Enter at least 2 characters"). With Discover off, Search asks you to type ("Discover is disabled. Enter at least 2 characters").

## Surprise Me

![Settings › Integrations › Surprise Me › Tab › Show Surprise Me](images/integrations-surprise-me-tab-show-surprise-me.jpg)

A tab (turn it on with [Show Surprise Me](setting:surprise_me_show_tab) in Settings › Integrations › Surprise Me) with one suggestion at a time of something you haven't watched: "Because you watch …" once you've watched or saved a few titles, well-rated picks until then. **View** opens it, **Another one** picks again. Its settings, TMDB titles, the optional AI and the For You rows are in the AI guide.

## Problems
- **Search finds nothing**: you need a catalog add-on that can search (Cinemeta does). Anime: turn on the AniList, MAL or Kitsu search.

![Settings › Integrations › Anime Integrations › AniList › Home and Search › Hide Cinemeta Duplicates](images/integrations-anime-integrations-anilist-home-and-search-hide-cinemeta-duplicates.jpg)

- **The same anime twice in search**: turn on [Hide Cinemeta Duplicates](setting:settings_anilist_hide_duplicates) (AniList).
- **Cloud tab empty**: connect TorBox or Premiumize and turn on Cloud library; only playable files are listed ("No playable cloud files match the current filters").
- **No Servers tab**: no server has synced titles yet; set one up and sync (see the media servers guide).
- **Recap shows nothing**: it only counts what's watched in Nuvio on this profile this year.
