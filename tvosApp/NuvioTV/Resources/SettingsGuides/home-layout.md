# Home, details and discovery (Layout & Discovery)

Where: Settings › Layout & Discovery. How Home, the details page, search and Continue Watching look and behave, which catalogs show and in which order, and collections.

## Home Layout

![Settings › Layout › Home Layout › Layout](images/layout-discovery-home-layout-layout.jpg)

- [Layout](setting:tvos_layout_layout) (default Default; choices Compact, Default, Poster Grid, TV App): Default and Compact show catalogs as rows under a hero that follows the focused title; Poster Grid opens on a slideshow hero and shows each catalog as a poster grid; TV App opens on a full-screen hero above one row per catalog, like the Apple TV app's Home.
- [Page Appearance](setting:tvos_layout_tv_app_page) (default Light; choices Light, Dark, System; TV App only): the page under TV App's rows. Light is the Apple TV app's light page, Dark is Nuvio's own background, and System follows tvOS's appearance.
- [Grid Rows](setting:tvos_layout_grid_rows) (default 3, 1–10, Poster Grid only): rows of posters per catalog.
- [Grid Items Per Row](setting:tvos_layout_grid_items_per_row) (default 7; 4–20, or See All to page through the whole catalog; Poster Grid only).
- [Hero Section](setting:tvos_layout_hero) (on): featured artwork above the rows. [Fullscreen Hero Backdrop](setting:layout_fullscreen_hero_backdrop) (on): the hero backdrop fills the screen.
- [Hero Ratings](setting:tvos_layout_hero_ratings) (on): ratings in the hero, from the providers turned on in Rating Providers & Order (see the metadata guide).
- [Ambient Mode](setting:layout_ambient_mode) (off): after a minute without the remote on Home, a slideshow of backdrops from your catalogs. The Apple TV screensaver still starts at its usual time.
- [Continue Watching Labels](setting:tvos_layout_continue_labels) (default always): when episode, time-left and next-up labels appear on cards.
- [Poster Labels](setting:tvos_layout_poster_labels) (off): titles under poster cards.
- [Catalog Quality Badges](setting:tvos_layout_catalog_quality_badges) (off): a compact quality strip (such as 4K · BLU-RAY · HDR) in the hero and details metadata rows. Uses loaded stream results and local library files (Plex, SMB, Downloads); falls back to explicit title metadata for 4K/HD and hides unverified Blu-ray/Digital labels when no stream source is loaded.
- [Catalog Add-on Names](setting:tvos_layout_catalog_addon_names) (on): the add-on's name beside each catalog's title.
- [Landscape Posters](setting:layout_landscape_posters) (off): landscape cards instead of portrait in the Default layout.

## Focused Poster

![Settings › Layout › Focused Poster › Expand Focused Poster to Backdrop](images/layout-discovery-focused-poster-expand-focused-poster-to-backdrop.jpg)

- [Expand Focused Poster to Backdrop](setting:tvos_settings_expand_focused_poster_to_backdrop) (on): a focused poster grows into a backdrop card after a moment.
- [Backdrop Expand Delay](setting:tvos_settings_backdrop_expand_delay) (default 3 s, 0–10): how long before it grows.

## Continue Watching
Selecting a Continue Watching card resumes it; an episode that has not aired yet opens its details page instead. [On Select](setting:layout_cw_click_action) changes what a press opens. Hold Select on the card for more: **Go to details** (the details page instead of the streams), **Play manually** (choose the stream), **Start from beginning**, **Remove**.

![Settings › Layout › Continue Watching › Continue Watching Row](images/layout-discovery-continue-watching-continue-watching-row.jpg)

- [Continue Watching Row](setting:tvos_settings_continue_watching_row) (on): shows the row on Home.
- [Landscape Cards](setting:layout_cw_landscape) (off): wide cards in the row.
- [Sort Order](setting:layout_cw_sort_mode) (default Default; choices Default, Streaming Style, Separate Upcoming Row): Separate Upcoming Row moves episodes not out yet into a row of their own.
- [On Select](setting:layout_cw_click_action) (default Details for Upcoming Only; choices Open Stream, Open Details, Details for Upcoming Only): what pressing a card opens. Open Stream resumes every card, an episode not out yet too; Open Details always opens the details page; Details for Upcoming Only opens it just for episodes not out yet and resumes the rest.
- [Up Next From Furthest Episode](setting:tvos_layout_up_next_furthest) (on): the next episode after the furthest one watched. Turn it off for rewatches, to follow the most recently watched episode.
- [Show Premieres in Continue Watching](setting:layout_show_premieres_in_cw) (on) shows the first episode (S1E1) of an unwatched series saved in your Library for seven days after release. With Show Unaired Next Up on, premieres also appear up to seven days early. Dismissing a premiere keeps the series in your Library.
- [Show Unaired Next Up](setting:tvos_layout_show_unaired) (on): keeps upcoming episodes in the row with their air date.
- **Episode Ratings**: an episode's own rating instead of the series' on in-progress and upcoming titles.
- [Blur Next Up Artwork](setting:settings_continue_watching_blur_next_up_title) (off): blurs thumbnails of episodes not started yet.
- [Dissolve Removed Cards](setting:layout_dissolve_removed_cards) (off): a card dissolves into particles when removed from Continue Watching.
Which service fills Continue Watching (Nuvio Sync, Trakt, Simkl, MDBList, WeTrakr) is chosen in Settings › Integrations › Continue Watching & Scrobbling (see the trackers guide).

## Cards on Home

![Settings › Integrations › Anime Integrations › AniList › Home and Search › Find on AniList](images/integrations-anime-integrations-anilist-home-and-search-find-on-anilist.jpg)

Hold Select on a catalog card (not Continue Watching) for: **Go to details**, **Mark as watched** / **Mark as unwatched**, **Add to library** (or **Remove**), **Refresh Catalog** (reload that row now), and for anime [Find on AniList](setting:settings_anilist_find_in_menu), [Find on MyAnimeList](setting:settings_mal_find_in_menu), [Find on Kitsu](setting:settings_kitsu_find_in_menu). A card can show **Watched** or "Watched 3 times", and **Shuffle On** on a series playing in shuffle.

## Calendar

![Settings › Layout › Calendar › Today Row](images/layout-discovery-calendar-today-row.jpg)

- [Today Row](setting:settings_calendar_today_row) (on): a Home row with the episodes, anime and movies that come out today for the titles you follow in the calendar. Uses TMDB (needs TMDB turned on with a key). The calendar itself is in the calendar guide.

## Live TV

![Settings › Layout › Live TV › Show Live TV on Home](images/layout-discovery-live-tv-show-live-tv-on-home.jpg)

- [Show Live TV on Home](setting:iptv_show_home_row;group=nav_live_tv) (on, only with Live TV set up): favourite and recent channels and portal VOD rows on Home.

## Voice Search

![Settings › Layout & Discovery › Voice Search › All Commands](images/layout-discovery-voice-search-all-commands.jpg)

Press the remote's microphone button briefly, then hold it and speak English: a title, "play Shrek", "calendar", "subtitle settings". More in the Voice Control guide.
- [All Commands](setting:tvos_voice_commands): find what you can say, by a word like "movie".
- [Custom Commands](setting:tvos_voice_shortcuts): phrases of your own that open a catalog, a setting, a title or a screen.
- [What You Can Say](setting:tvos_voice_mode): **Search and commands**, or **Search only**.
- [Several Titles with One Name](setting:tvos_voice_same_name): **Best known** opens the most popular one, **Choose in Search** shows the results.

## Discovery

![Settings › Layout › Discovery › Search Style](images/layout-discovery-discovery-search-style.jpg)

- [Search Style](setting:tvos_layout_search_style) (default Netflix; choices Netflix, Classic, Native, Grid): Netflix uses the tvOS keyboard with a title list beside the posters; Classic the system keyboard over a full-width grid; Native the one-row linear keyboard; Grid the side-by-side multi-row keyboard.
- [Prefer Add-on Artwork in Search](setting:layout_prefer_addon_artwork_in_search) (on): keeps the add-ons' own artwork instead of Cinemeta or TMDB posters.
- [Discover Entry](setting:tvos_layout_discover_entry) (default Search; choices Search, Sidebar, Off): where Discover appears — inside Search, as its own Sidebar tab, or hidden.
- [Hide Unreleased Content](setting:tvos_layout_hide_unreleased) (off): hides titles before their release date.
- [Show Full Release Dates](setting:tvos_layout_full_dates) (on): exact dates where the metadata has them.

## Details Page

![Settings › Layout › Details Page › Action Buttons Below Info](images/layout-discovery-details-page-action-buttons-below-info.jpg)

- [Action Buttons Below Info](setting:tvos_settings_details_actions_below_info) (off): the Play and action buttons under the information and synopsis.
- [Focused Button Title](setting:tvos_settings_details_focused_button_title): only the focused action button is white and shows its title; the others show their icon.
- [Show Poster](setting:tvos_settings_details_poster) (off): the poster beside the information.
- [IMDb Parental Guide](setting:tvos_settings_details_parental_guide) (off): IMDb's content advisories (violence, profanity, nudity, alcohol and drugs).

![Settings › Layout › Details Sections › Reset](images/layout-discovery-details-sections-details-sections-reset.jpg)

- **Details Sections** (Manage): turn on or off and reorder the sections (Cast, More Like This, Episodes…). [Reset](setting:action_reset;group=tvos_settings_details_sections) restores the default order and visibility.

## Episode Spoilers

![Settings › Layout › Episode Spoilers › Blur Unwatched Episodes](images/layout-discovery-episode-spoilers-blur-unwatched-episodes.jpg)

- [Blur Unwatched Episodes](setting:settings_meta_blur_unwatched_episodes), [Hide Unwatched Descriptions](setting:tvos_settings_hide_unwatched_descriptions), [Hide Unwatched Titles](setting:tvos_settings_hide_unwatched_titles) (all off): hide spoilers of episodes not watched yet (titles become episode numbers).
- [Reveal Next Episode](setting:tvos_settings_reveal_next_episode) (off): shows the next episode's details once the one before it is watched.

## Home Catalogs
Where: Settings › Layout & Discovery › Home Catalogs (Manage). Every catalog row from your add-ons and integrations.
- Each catalog can be moved, hidden or renamed in the list.
- A Plex collection pinned to Home can get its own title: [Rename Row](setting:=Rename%20Row) ("Custom title on Home"); the arrow back restores Plex's name.

![Settings › Layout › Home Catalogs › Refresh All Catalogs](images/layout-discovery-home-catalogs-home-catalogs-refresh-all-catalogs.jpg)

- [Refresh All Catalogs](setting:settings_refresh_all_catalogs_now): reloads every catalog now.
- [Auto-Refresh Catalogs](setting:settings_catalog_auto_refresh) (default 30 Minutes; choices Disabled, 15 Minutes, 30 Minutes, 1 Hour, Always): reloads catalogs after a while away when you come back to Home.
- [Catalog Order](setting:tvos_settings_catalog_order_mode) (choices Custom Order, Addon Order): Addon Order follows each add-on's own order; Custom Order keeps your arrangement.
- [Show Add-on Catalogs](setting:home_addon_catalogs_visible) (on): off leaves your add-ons' catalog rows out of Home. Continue Watching, your media server rows and your collections stay, and the catalogs' own settings in this list are kept.
- "No rows recorded yet" or "No catalogs recorded yet": open Home once so Nuvio sees the catalogs.

## Collections
Where: Settings › Layout & Discovery › Collections (Manage). A collection is a folder card on Home that holds catalogs (tabs) from add-ons, TMDB, Trakt lists or MDBList lists. Step by step, with import, sync and problems, in the collections guide.

![Settings › Layout › Collections › New Collection](images/layout-discovery-collections-new-collection.jpg)

- [New Collection](setting:tvos_settings_new_collection): creates one. [Templates](setting:=Templates) (Collection Templates): ready-made collections you can adjust, then add to Home: **Streaming Services** (Netflix, Disney+, Prime Video, Apple TV+, Max, Hulu, Paramount+, Peacock, Crunchyroll, with their logos), **Studios & Franchises** (A24, HBO, Pixar, Marvel, DC…), **Discover by Genre** and **Asian Film & Series**. This is how to get Netflix/Disney-style rows on Home. [Import](setting:action_import) and [Export](setting:tvos_settings_export): share collections as a file or URL; community sites such as Kaptain's Collection (kaptain.stream) and Xperience (xperience-app.com) build collections in a browser and give a file or link to import here.
- For each collection: [Home](setting:nav_home) shows it on Home; [Collection pages in sidebar](setting:collection_home_sidebar_title) gives each folder a page in the sidebar with your Home layout.

![Settings › Layout › Collections › Edit Collection › Pin above catalogs](images/layout-discovery-collections-edit-collection-pin-above-catalogs.jpg)

- In a collection's editor (Edit Collection): its name; [Pin above catalogs](setting:tvos_settings_pin_above_catalogs) (off) puts it above the normal Home rows; [Focus glow](setting:tvos_settings_focus_glow) (on) a soft glow around focused folder cards; [Show All tab](setting:tvos_settings_show_all_tab) (on) an All tab across the folder's tabs; [Show focused-title hero](setting:tvos_settings_show_focused_hero) (on) the focused title's backdrop and details above the rows; [Add folder](setting:tvos_settings_add_folder) adds a folder.
- In a folder: [Play focus GIF](setting:tvos_settings_play_focus_gif) shows the folder's GIF when focused; [Hide title](setting:tvos_settings_hide_title) hides the folder name on its card; [Add Catalog](setting:tvos_settings_add_catalog), [Add TMDB Source](setting:tvos_settings_add_tmdb_source), [Add Trakt List](setting:tvos_settings_add_trakt_list), [Add MDBList](setting:tvos_settings_add_mdblist) add tabs.

## Problems
- **A catalog is missing on Home**: check it isn't hidden in Home Catalogs, then Refresh All Catalogs. A catalog comes from an add-on: if the add-on was removed or its link changed, the catalog goes too.
- **Home shows old items**: Refresh All Catalogs, or set Auto-Refresh Catalogs shorter.
