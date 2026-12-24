# Anime: AniList, MyAnimeList and Kitsu

Where: Settings › Integrations › Metadata Providers › Anime Integrations. Anime catalogs, search, details and ratings straight from AniList, MyAnimeList (MAL) or Kitsu, your lists from those sites on Home, and episodes you watch written back to them. Each service is opened from Services. Their answers are kept for a while (rows 6 hours, airing titles an hour, finished ones a week).

- Episodes (work with AniList, MyAnimeList and Kitsu off): [Filler Episode Tags](setting:settings_anime_filler_tags) (on; shows a Filler badge on anime filler episodes in Details and the player, read from MyAnimeList via Tenrai), [Skip Filler Episodes](setting:settings_anime_skip_filler) (off; automatically skips anime filler episodes when advancing to the next episode or shuffling), [Recap Episode Tags](setting:settings_anime_recap_tags) (on; shows a Recap badge on anime recap episodes in Details and the player), [Skip Recap Episodes](setting:settings_anime_skip_recap) (off; automatically skips anime recap episodes when advancing to the next episode or shuffling).

## AniList

![Settings › Integrations › Anime Integrations › AniList › Enable AniList](images/integrations-anime-integrations-anilist-anilist-enable-anilist.jpg)

- [Enable AniList](setting:settings_anilist_enable) (off): AniList catalogs, search and details.
- [AniList Score](setting:settings_anilist_score): AniList's average score beside other ratings, also for anime from Cinemeta; works with AniList off. Order it in Rating Providers & Order.
- [AniList Reviews](setting:settings_anilist_reviews): AniList's reviews in an anime's details, whichever catalog it's from; works with AniList off.
- [Convert IDs for Other Add-ons](setting:settings_anilist_convert_ids;group=settings_anilist_setup_title) (on): add-ons that don't know AniList ids are asked with kitsu:ID:episode, or the IMDb id with TheTVDB's season and episode. An episode that can't be placed isn't asked by IMDb.
- Add-ons and Offline Tables: [Offline Tables](setting:settings_anilist_offline_tables) are the id mapping tables kept on the Apple TV for that conversion.
- Titles: [Title Language](setting:settings_anilist_title_language;group=settings_anilist_section_titles) (Romaji, English, Native), [Seasons](setting:settings_anilist_seasons;group=settings_anilist_section_titles) (One Title: one series with a tab per AniList entry; Each Entry: every season on its own; progress is kept per choice), [Episode Titles and Pictures](setting:settings_anilist_episode_details;group=settings_anilist_section_titles) (on; from api.ani.zip with artwork from TheTVDB, TMDB or Metahub), [Adult Titles](setting:settings_anilist_adult;group=settings_anilist_section_titles) (off).
- Home and Search: [AniList Catalogs](setting:settings_anilist_catalogs) (which AniList rows are on Home: overviews, formats, genres, tags, countries, sources, studios, your lists; order them in Layout & Discovery › Home Catalogs), [Search AniList](setting:settings_anilist_search) (on), [Hide Cinemeta Duplicates](setting:settings_anilist_hide_duplicates) (off), [Find on AniList](setting:settings_anilist_find_in_menu) (on; in a card's long-press menu, opens a Cinemeta, TMDB or MAL anime as its AniList title).

![Settings › Integrations › Anime Integrations › Kitsu › Account › Log In](images/integrations-anime-integrations-kitsu-account-log-in.jpg)

- Account: log in with [Client ID](setting:settings_anilist_client_id;group=) (create a client at anilist.co › Settings › Developer with the **Redirect URL** shown) and [Log In](setting:settings_anilist_log_in), from this Apple TV or **From Your Phone** (on the same Wi-Fi), or [Or Paste the Token](setting:settings_anilist_token_paste) from a client whose Redirect URL is https://anilist.co/api/v2/oauth/pin. Then: [Write Watched Episodes](setting:settings_anilist_scrobble;group=) (on; after an episode is watched to the end or marked, progress only goes forward), [Also Anime from Cinemeta](setting:settings_anilist_scrobble_cinemeta) (on; anime watched from Cinemeta are written too, found on AniList by their TMDB/IMDb id and air date, never by name), ["+" in Details Adds as](setting:settings_anilist_plus_status) (Planning, Watching or Nothing), [AniList Button in Details](setting:settings_anilist_details_button) (on; your list status beside Play: change it, score, favourite or remove).
- Status: [AniList](setting:settings_anilist_status), [Home Rows](setting:settings_anilist_status_home), [Search](setting:settings_anilist_status_search), [Reviews](setting:settings_anilist_status_reviews), [Your List](setting:settings_anilist_status_account), [Test Connection](setting:settings_anilist_test;group=settings_anilist_section_status;page=animeIntegrations%3EaniList) show the last answers; [Clear Saved Answers](setting:settings_anilist_clear_cache;group=settings_anilist_section_cache) asks AniList again for everything.

## MyAnimeList

![Settings › Integrations › Anime Integrations › MyAnimeList › Enable MyAnimeList](images/integrations-anime-integrations-myanimelist-myanimelist-enable-myanimelist.jpg)

- [Enable MyAnimeList](setting:settings_mal_enable) (off): MAL catalogs, lists and scores.
- MyAnimeList Titles: [MAL Titles](setting:settings_mal_titles) (on; MAL's own seasons, episodes, cast and recommendations, add-ons with the mal prefix asked with mal:ID:episode; off opens them as AniList titles), [Search MAL](setting:settings_mal_search), [Find on MyAnimeList](setting:settings_mal_find_in_menu), [Convert IDs for Other Add-ons](setting:settings_anilist_convert_ids;group=settings_mal_section_titles) (shared with AniList), [Title Language](setting:settings_anilist_title_language;group=settings_mal_section_titles), [Seasons](setting:settings_anilist_seasons;group=settings_mal_section_titles), [Episode Titles and Pictures](setting:settings_anilist_episode_details;group=settings_mal_section_titles) (shared with AniList).
- Ratings (work with MyAnimeList off): [Series Score from MAL](setting:settings_mal_series_score) (MAL's own score instead of MDBList's copy), [MAL Episode Ratings](setting:settings_mal_episode_ratings) (each episode's MAL score on episode cards), [MAL Reviews](setting:settings_mal_reviews).
- Home: [MAL Catalogs](setting:settings_mal_catalogs) (top lists, seasons, airing days, genres, themes, studios, sources, dubs, streaming services, your lists), [Adult Titles](setting:settings_anilist_adult;group=settings_mal_section_home) (off).
- Account: [Client ID](setting:settings_anilist_client_id;group=settings_anilist_section_account) (myanimelist.net/apiconfig › Create ID, App Type "other", with the **App Redirect URL** shown), log in on this Apple TV or **From Your Phone**. Then [Write Watched Episodes](setting:settings_anilist_scrobble;group=settings_anilist_section_account), ["+" in Details Adds as](setting:settings_mal_plus_status) (Plan to Watch, Watching or Nothing), [MAL Button in Details](setting:settings_mal_details_button).
- Status: [Last Title or Search](setting:settings_mal_status_titles;group=settings_anilist_section_status;page=animeIntegrations%3Emal), [Tenrai and MAL API](setting:settings_mal_status_service), [Test Connection](setting:settings_anilist_test;group=settings_anilist_section_status;page=animeIntegrations%3Emal), [Clear Saved Answers](setting:settings_anilist_clear_cache;group=settings_anilist_section_status;page=animeIntegrations%3Emal). MAL data comes through Tenrai or MAL's own API.

## Kitsu

![Settings › Integrations › Anime Integrations › Kitsu › Enable Kitsu](images/integrations-anime-integrations-kitsu-kitsu-enable-kitsu.jpg)

- [Enable Kitsu](setting:settings_kitsu_enable) (off): Kitsu catalogs, search and titles (kitsu:ID).
- [Kitsu Score](setting:settings_kitsu_score): Kitsu's score beside other ratings, also for anime from Cinemeta, AniList and MAL; works with Kitsu off.
- Kitsu Titles: [Kitsu Catalogs](setting:settings_kitsu_catalogs) (trending, airing, popular, top rated, seasons, types, genres, your lists), [Search Kitsu](setting:settings_kitsu_search), [Convert IDs for Other Add-ons](setting:settings_anilist_convert_ids;group=settings_kitsu_section_titles), [Find on Kitsu](setting:settings_kitsu_find_in_menu), [Title Language](setting:settings_anilist_title_language;group=settings_kitsu_section_titles), [Seasons](setting:settings_anilist_seasons;group=settings_kitsu_section_titles), [Episode Titles and Pictures](setting:settings_anilist_episode_details;group=settings_kitsu_section_titles) (shared with AniList), [Adult Titles](setting:settings_anilist_adult;group=settings_kitsu_section_titles) (off).
- Account: [Email or Name](setting:settings_kitsu_user) and [Password](setting:settings_kitsu_password) (used once to log in, never kept), [Log In](setting:settings_kitsu_log_in). Then [Write Watched Episodes](setting:settings_kitsu_scrobble) (Watching, and Completed after the last episode) and [Kitsu Button in Details](setting:settings_kitsu_details_button).
- Status: [Last Title or Search](setting:settings_mal_status_titles;group=settings_anilist_section_status;page=animeIntegrations%3Ekitsu), [Kitsu](setting:settings_kitsu_status_service), [Test Connection](setting:settings_anilist_test;group=settings_anilist_section_status;page=animeIntegrations%3Ekitsu), [Clear Saved Answers](setting:settings_anilist_clear_cache;group=settings_anilist_section_status;page=animeIntegrations%3Ekitsu).

## Where an anime title comes from

![Settings › Integrations › Anime Integrations › MyAnimeList › MyAnimeList Titles › Find on MyAnimeList](images/integrations-anime-integrations-myanimelist-myanimelist-titles-find-on-myanimelist.jpg)

The same show can reach you in several ways, each with its own id:
- **Cinemeta** (IMDb, `tt1234567`): the usual Stremio catalog. Anime are series with IMDb's (Cinemeta's) seasons, where several cours are often one long season.

![Settings › Integrations › Anime Integrations › AniList › Status › AniList](images/integrations-anime-integrations-anilist-status-anilist.jpg)

- [AniList](setting:settings_anilist_status) (`anilist:ID`), [MyAnimeList](setting:=MyAnimeList) (`mal:ID`), [Kitsu](setting:settings_kitsu_status_service) (`kitsu:ID`): with their integrations on, their titles open with their own data, built by one engine: seasons as the site has them (each season or cour its own entry), episode titles and pictures from ani.zip, and your list status.

![Settings › Integrations › Metadata Providers › TMDB](images/integrations-metadata-providers-tmdb.jpg)

- [TMDB](setting:settings_tmdb_title) (`tmdb:ID`) and other add-ons' own ids.
A card in Search and on Home carries a small mark of the site it's from. [Find on AniList](setting:settings_anilist_find_in_menu), [Find on MyAnimeList](setting:settings_mal_find_in_menu) and [Find on Kitsu](setting:settings_kitsu_find_in_menu) (hold Select on a card) open a Cinemeta or TMDB anime as the AniList or MAL title it maps to (a series by its first season, the whole show with One Title), an AniList title as its MAL one and the other way round. It only offers titles the offline tables know; nothing is looked up by name.

## How add-ons are asked (ids)

![Settings › Integrations › Anime Integrations › Kitsu › Kitsu Titles › Convert IDs for Other Add-ons](images/integrations-anime-integrations-kitsu-kitsu-titles-convert-ids-for-other-add-ons.jpg)

A stream add-on is only asked for ids it says it knows (its manifest's id prefixes: `tt`, `kitsu:`, `mal:`, `anilist:`, `anidb:`, `tmdb:`…). Most stream add-ons know only IMDb ids, some (Anime Kitsu, anime add-ons) only anime ids. [Convert IDs for Other Add-ons](setting:settings_anilist_convert_ids;group=settings_kitsu_section_titles) (on) bridges the two:

An AniList (or MAL, or Kitsu) episode is asked as, best first:
1. `kitsu:ID:episode`, `mal:ID:episode`, `anidb:ID:episode`: these sites keep a separate entry per season like AniList, so the episode number stays the same.
2. `tt…:season:episode`: IMDb with Cinemeta's numbering, the one most Stremio add-ons go by.
3. `tmdb:ID:season:episode`: TMDB with TheTVDB's numbering.
Each add-on gets the first of these it accepts. A MyAnimeList title is asked through the AniList entry its MAL entry maps to, then that entry's converted ids.

**Plugins** (Settings › Integrations › Plugins) take only IMDb and TMDB ids, so they are asked by the `tt…:season:episode` id. That holds also for a `kitsu:`, `mal:` or `anilist:` title from another add-on (the Kitsu add-on's catalogs) whose integration is off: Nuvio then downloads the offline tables for the plugins alone. This is mainly for Usenet Direct, which searches Usenet indexers by IMDb id. With Convert IDs for Other Add-ons off, plugins get the title's own id.

The other way, a **Cinemeta anime episode** (`tt…:season:episode`) is also asked from add-ons that only take anime ids, as `anilist:`, `kitsu:`, `mal:` or `anidb:` with that entry's own episode number. So anime-only add-ons give streams for Cinemeta anime too.

AIOStreams running in Nuvio decides this with its own setting.

### How an episode is placed
Turning an AniList episode into IMDb's season and episode is the hard part (cours, split seasons, absolute numbering, specials). Nuvio tries, in order:

![Settings › Integrations › Anime Integrations › AniList › Add-ons and Offline Tables › Offline Tables](images/integrations-anime-integrations-anilist-add-ons-and-offline-tables-offline-tables.jpg)

1. The **offline tables** on the Apple TV (no request): Fribb's anime-lists (each AniList entry's MAL, AniDB, Kitsu, IMDb, TMDB and TheTVDB ids, with its TheTVDB season and episode offset) and anibridge (which TheTVDB season and episode each AniList episode is, cours, absolute numbering and specials included). Both come straight from GitHub and are refreshed weekly (AniList › Add-ons and Offline Tables › [Offline Tables](setting:settings_anilist_offline_tables) shows them).
2. **ani.zip** online for what the tables don't know.
3. A season too new for any table takes the IMDb id of the season before it and starts where Cinemeta has an episode released within three days of the season's start on AniList.
4. Last, the episode's air day against Cinemeta's episode list.
Where Cinemeta numbers an episode differently from TheTVDB (IMDb runs several cours as one season: TheTVDB's S2E13 can be Cinemeta's S1E25), Cinemeta's numbering is used, as add-ons expect it.

An episode nothing can place is not asked by IMDb at all: streams of another episode would be worse than none. Add-ons that take anime ids still get it.

### Progress back to AniList, MAL and Kitsu

![Settings › Integrations › Anime Integrations › AniList › Also Anime from Cinemeta](images/integrations-anime-integrations-anilist-also-anime-from-cinemeta.jpg)

Watching an AniList, MAL or Kitsu title writes its own entry. With [Also Anime from Cinemeta](setting:settings_anilist_scrobble_cinemeta) (AniList), anime watched from Cinemeta are found on AniList too: the offline tables first, then arm-server turns the TMDB or IMDb id into the AniList entries of the show, newer seasons through AniList's sequels, and the episode by its air date (the same on IMDb, TMDB and AniList whatever their numbering), else TheTVDB's numbers. Titles are never matched by name, and an episode that matches two ways is left alone.

## Seasons: One Title or Each Entry

![Settings › Integrations › Anime Integrations › AniList › Titles › Seasons](images/integrations-anime-integrations-anilist-titles-seasons.jpg)

AniList, MAL and Kitsu keep every season (and often every cour) as a separate entry. [Seasons](setting:settings_anilist_seasons;group=settings_anilist_section_titles) (AniList's; MAL and Kitsu have the same):
- **One Title**: one series with a tab per entry, like Cinemeta's seasons. Easier to browse.
- **Each Entry**: every entry on its own, as on the site.
Progress is kept per choice, so switching later shows the other view's progress.

## Anime in the calendar
The calendar can show anime straight from AniList's broadcast schedule at the exact time (Anime from AniList, Premieres from Planning), and **Add to calendar** › **Anime** lists what airs today and this season. See the calendar guide.

## Common tasks
- Anime rows from AniList on Home: Enable AniList, then choose rows in AniList Catalogs and order them in Home Catalogs.
- Your AniList "Watching" list on Home and episodes marked automatically: log in to AniList, keep Write Watched Episodes on, add your list in AniList Catalogs.
- Streams for AniList titles from add-ons that only know IMDb or Kitsu: keep Convert IDs for Other Add-ons on.

## Problems
- **No streams for an AniList anime**: the add-ons may not know its ids; keep Convert IDs for Other Add-ons on. A special or an episode that can't be placed may only be found by add-ons that support anilist, kitsu or mal ids.
- **Streams for the wrong episode** (an IMDb add-on): the season's numbering differs between IMDb and TheTVDB. Open the title from Cinemeta instead, or use an add-on that takes anime ids (Kitsu, AniList).
- **A brand-new season has no streams for a day or two**: the tables don't know it yet and Cinemeta hasn't listed its episodes; it's placed once Cinemeta has an episode near its start date.
- **"No compatible add-ons"**: none of your stream add-ons takes this kind of id. Keep Convert IDs for Other Add-ons on, or add an anime add-on.
- **Old data**: Clear Saved Answers.
- **Login fails**: the Redirect URL in your AniList or MAL client must be exactly the one Nuvio shows; the address changes with the Apple TV's network address (Nuvio shows "Address Changed").
