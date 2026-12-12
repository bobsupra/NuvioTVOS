# Home, details and discovery (Layout & Discovery)

Where: Settings › Layout & Discovery. How Home, the details page, search and Continue Watching look and behave, which catalogs show and in which order, and collections.

## Home Layout
- [Layout](setting:tvos_layout_layout) (default Modern; choices Modern, Grid View, Compact): Modern and Compact show catalogs as rows; Grid View shows each catalog as a poster grid.
- [Grid Rows](setting:tvos_layout_grid_rows) (default 3, 1–10, Grid View only): rows of posters per catalog.
- [Grid Items Per Row](setting:tvos_layout_grid_items_per_row) (default 7; 4–20, or See All to page through the whole catalog; Grid View only).
- [Hero Section](setting:tvos_layout_hero) (on): featured artwork above the rows. [Fullscreen Hero Backdrop](setting:layout_fullscreen_hero_backdrop) (on): the hero backdrop fills the screen.
- [Hero Ratings](setting:tvos_layout_hero_ratings) (on): ratings in the hero, from the providers turned on in Rating Providers & Order (see the metadata guide).
- [Ambient Mode](setting:layout_ambient_mode) (off): after a minute without the remote on Home, a slideshow of backdrops from your catalogs. The Apple TV screensaver still starts at its usual time.
- [Continue Watching Labels](setting:tvos_layout_continue_labels) (default always): when episode, time-left and next-up labels appear on cards.
- [Poster Labels](setting:tvos_layout_poster_labels) (off): titles under poster cards.
- [Catalog Add-on Names](setting:tvos_layout_catalog_addon_names) (on): the add-on's name beside each catalog's title.
- [Landscape Posters](setting:layout_landscape_posters) (off): landscape cards instead of portrait in the Modern layout.

## Focused Poster
- [Expand Focused Poster to Backdrop](setting:tvos_settings_expand_focused_poster_to_backdrop) (on): a focused poster grows into a backdrop card after a moment.
- [Backdrop Expand Delay](setting:tvos_settings_backdrop_expand_delay) (default 3 s, 0–10): how long before it grows.

## Continue Watching
Selecting a Continue Watching card resumes it. Hold Select on the card for more: **Go to details** (the details page instead of the streams), **Play manually** (choose the stream), **Start from beginning**, **Remove**. There is no setting that makes a plain press open the details page.
- [Continue Watching Row](setting:tvos_settings_continue_watching_row) (on): shows the row on Home.
- [Landscape Cards](setting:layout_cw_landscape) (off): wide cards in the row.
- [Sort Order](setting:layout_cw_sort_mode) (default Default; choices Default, Streaming Style, Separate Upcoming Row): Separate Upcoming Row moves episodes not out yet into a row of their own.
- [Up Next From Furthest Episode](setting:tvos_layout_up_next_furthest) (on): the next episode after the furthest one watched. Turn it off for rewatches, to follow the most recently watched episode.
- [Show Unaired Next Up](setting:tvos_layout_show_unaired) (on): keeps upcoming episodes in the row with their air date.
- [Episode Ratings](setting:tvos_layout_episode_ratings): an episode's own rating instead of the series' on in-progress and upcoming titles.
- [Blur Next Up Artwork](setting:settings_continue_watching_blur_next_up_title) (off): blurs thumbnails of episodes not started yet.
Which service fills Continue Watching (Nuvio Sync, Trakt, Simkl, MDBList, WeTrakr) is chosen in Settings › Integrations › Continue Watching & Scrobbling (see the trackers guide).

## Calendar
- [Today Row](setting:settings_calendar_today_row) (on): a Home row with episodes, anime and movies from your library that come out today. Uses TMDB (needs TMDB turned on with a key).

## Live TV
- [Show Live TV on Home](setting:iptv_show_home_row;group=nav_live_tv) (on, only with Live TV set up): favourite and recent channels and portal VOD rows on Home.

## Discovery
- [Search Style](setting:tvos_layout_search_style) (default Netflix; choices Netflix, Classic, Native, Grid): Netflix uses the tvOS keyboard with a title list beside the posters; Classic the system keyboard over a full-width grid; Native the one-row linear keyboard; Grid the side-by-side multi-row keyboard.
- [Prefer Add-on Artwork in Search](setting:layout_prefer_addon_artwork_in_search) (on): keeps the add-ons' own artwork instead of Cinemeta or TMDB posters.
- [Discover Entry](setting:tvos_layout_discover_entry) (default Search; choices Search, Off): where Discover appears.
- [Hide Unreleased Content](setting:tvos_layout_hide_unreleased) (off): hides titles before their release date.
- [Show Full Release Dates](setting:tvos_layout_full_dates) (on): exact dates where the metadata has them.

## Details Page
- [Action Buttons Below Info](setting:tvos_settings_details_actions_below_info) (off): the Play and action buttons under the information and synopsis.
- [Focused Button Title](setting:tvos_settings_details_focused_button_title): only the focused action button is white and shows its title; the others show their icon.
- [Show Poster](setting:tvos_settings_details_poster) (off): the poster beside the information.
- [IMDb Parental Guide](setting:tvos_settings_details_parental_guide) (off): IMDb's content advisories (violence, profanity, nudity, alcohol and drugs).
- [Details Sections](setting:tvos_settings_details_sections) (Manage): turn on or off and reorder the sections (Cast, More Like This, Episodes…). [Reset](setting:action_reset;group=tvos_settings_details_sections) restores the default order and visibility.

## Episode Spoilers
- [Blur Unwatched Episodes](setting:settings_meta_blur_unwatched_episodes), [Hide Unwatched Descriptions](setting:tvos_settings_hide_unwatched_descriptions), [Hide Unwatched Titles](setting:tvos_settings_hide_unwatched_titles) (all off): hide spoilers of episodes not watched yet (titles become episode numbers).
- [Reveal Next Episode](setting:tvos_settings_reveal_next_episode) (off): shows the next episode's details once the one before it is watched.

## Home Catalogs
Where: Settings › Layout & Discovery › Home Catalogs (Manage). Every catalog row from your add-ons and integrations.
- Each catalog can be moved, hidden or renamed in the list.
- [Refresh All Catalogs](setting:settings_refresh_all_catalogs_now): reloads every catalog now.
- [Auto-Refresh Catalogs](setting:settings_catalog_auto_refresh) (default 30 Minutes; choices Disabled, 15 Minutes, 30 Minutes, 1 Hour, Always): reloads catalogs after a while away when you come back to Home.
- [Catalog Order](setting:tvos_settings_catalog_order_mode) (choices Custom Order, Addon Order): Addon Order follows each add-on's own order; Custom Order keeps your arrangement.
- "No rows recorded yet" or "No catalogs recorded yet": open Home once so Nuvio sees the catalogs.

## Collections
Where: Settings › Layout & Discovery › Collections (Manage). A collection is a folder card on Home that holds catalogs (tabs) from add-ons, TMDB, Trakt lists or MDBList lists.
- [New Collection](setting:tvos_settings_new_collection): creates one. [Templates](setting:=Templates) (Collection Templates): ready-made collections you can adjust, then add to Home: **Streaming Services** (Netflix, Disney+, Prime Video, Apple TV+, Max, Hulu, Paramount+, Peacock, Crunchyroll, with their logos), **Studios & Franchises** (A24, HBO, Pixar, Marvel, DC…), **Discover by Genre** and **Asian Film & Series**. This is how to get Netflix/Disney-style rows on Home. [Import](setting:action_import) and [Export](setting:tvos_settings_export): share collections as a file or URL; community sites such as Kaptain's Collection (kaptain.stream) and Xperience (xperience-app.com) build collections in a browser and give a file or link to import here.
- For each collection: [Home](setting:nav_home) shows it on Home; [Collection pages in sidebar](setting:collection_home_sidebar_title) gives each folder a page in the sidebar with your Home layout.
- In a collection's editor (Edit Collection): its name; [Pin above catalogs](setting:tvos_settings_pin_above_catalogs) (off) puts it above the normal Home rows; [Focus glow](setting:tvos_settings_focus_glow) (on) a soft glow around focused folder cards; [Show All tab](setting:tvos_settings_show_all_tab) (on) an All tab across the folder's tabs; [Show focused-title hero](setting:tvos_settings_show_focused_hero) (on) the focused title's backdrop and details above the rows; [Add folder](setting:tvos_settings_add_folder) adds a folder.
- In a folder: [Play focus GIF](setting:tvos_settings_play_focus_gif) shows the folder's GIF when focused; [Hide title](setting:tvos_settings_hide_title) hides the folder name on its card; [Add Catalog](setting:tvos_settings_add_catalog), [Add TMDB Source](setting:tvos_settings_add_tmdb_source), [Add Trakt List](setting:tvos_settings_add_trakt_list), [Add MDBList](setting:tvos_settings_add_mdblist) add tabs.

## Problems
- **A catalog is missing on Home**: check it isn't hidden in Home Catalogs, then Refresh All Catalogs. A catalog comes from an add-on: if the add-on was removed or its link changed, the catalog goes too.
- **Home shows old items**: Refresh All Catalogs, or set Auto-Refresh Catalogs shorter.
