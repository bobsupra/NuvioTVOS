# Calendar

Where: Calendar in the navigation (Settings › Appearance › Sidebar › [Calendar](setting:nav_calendar), on by default). A month view of the episodes, anime and movies that come out for the titles you follow, with exact air times. Home's [Today Row](setting:settings_calendar_today_row) (Settings › Layout & Discovery › Calendar) shows today's part of it on Home.

The calendar needs TMDB: turn on [Enable TMDB](setting:settings_tmdb_enable) and add your [TMDB API Key](setting:settings_tmdb_api_key) in Settings › Integrations › Metadata Providers › TMDB. Without it the calendar says so and offers **Settings**.

## What's in it
- **Series you watch, automatically**: a series you've watched or have in Continue Watching is followed by itself ("Automatically followed while watched or in progress"). Continue Watching follows your selected progress source (Nuvio Sync, Trakt, Simkl…).
- **Manual follows**: anything you add with **Add to calendar**, including movies and shows you haven't started. Manual follows stay until you remove them.
- Titles in your library (saved, not watched) aren't followed on their own: add them with Add to calendar.

The calendar only reads: it never changes your follows on trackers, your watched state or sync.

## Using it
- **Previous month** / **Next month**, **Today** jumps back. **Refresh** loads everything again ("Updated …" says when the calendar last did). By itself the calendar asks TMDB only for titles that may have changed: shows with an episode around these days every few hours, others once a day, ended shows and older movies once a week.
- A day shows its posters; choose it to see what comes out that day: the episode (Episode 5, "S2E5"), its broadcast time, and whether it's a **Series premiere**, **Season premiere**, **Mid-season finale** or **Season finale**. Movies show their release kind: **In theaters**, **Digital release** or **Blu-ray / DVD** (dates for your Apple TV's region; a digital or disc date it doesn't have comes from the US).
- Choose an entry to open the title (an AniList entry opens the AniList title, where your progress is).
- The filter in the header: **Everything**, **Premieres & finales**, **Series**, **Anime**, **Movies**.

## Show in the calendar (options)
In the calendar's header; kept per profile:
- **Hide spoilers**: hides the name and picture of episodes you haven't watched.
- **Check availability**: for things already out (not cinema releases), looks in your own libraries (network share, Jellyfin, Emby, Plex) and asks your stream add-ons, then your plugins, whether they have them, so the day shows **Available** (or **Watched**, **Checking…**).
- **Exact air times (TVmaze)**: moves episodes of regular series to the local day they air and adds the broadcast time. TMDB only has the date in the show's own country, so an evening US episode would otherwise land a day early in Europe. Streaming drops TVmaze has no time for keep TMDB's date. With a [Simkl Client ID](setting:tvos_settings_simkl_client_id_title) set (Settings › Integrations › Simkl; no sign-in needed), Simkl's public calendar adds the times TVmaze and AniList don't have, mostly for streaming services, from last month to a month ahead. Both are credited under the list of days.
- **Anime from AniList** (only with AniList switched on in Settings): anime straight from AniList's broadcast schedule, with AniList's titles, covers, episode numbers and exact times. It adds the anime you follow through AniList (your Watching list, and the titles Nuvio follows) with their later seasons.
- **Premieres from Planning** (with Anime from AniList): the first episodes of the anime on your AniList Planning list too.

Anime keep AniList's broadcast times either way, so they're shown on your local day, not the Japanese date TMDB uses.

## Add and remove
**Add to calendar** opens lists to pick from:
- **Anime today** and **Anime this season** (from AniList's schedule),
- **Series today** and **Series airing now**,
- **Upcoming movies**,
- **In calendar**: what you follow now.
Select titles and **Add**. A title without a TMDB or IMDb id can't be added ("No TMDB or IMDb id").

**Remove from calendar** removes manual follows (**Select all** for all of them). Watched or in-progress series stay: they're followed automatically for as long as they're watched or in progress.

## Today on Home

![Settings › Layout › Calendar › Today Row](images/layout-discovery-calendar-today-row.jpg)

Settings › Layout & Discovery › Calendar › [Today Row](setting:settings_calendar_today_row): one card per title that comes out today (series, anime and movies), in airing order, with the broadcast time or "AIRING TODAY". Cinema releases are left out (you can't watch them at home). With spoilers hidden, episode names and pictures are left out too.

## Problems

![Settings › Integrations › TMDB › TMDB Setup › TMDB API Key](images/integrations-tmdb-tmdb-setup-tmdb-api-key.jpg)

- **"The calendar uses TMDB"**: turn on TMDB and add your API key. **"TMDB rejected the API key"**: check [TMDB API Key](setting:settings_tmdb_api_key) in Settings › Integrations › Metadata Providers › TMDB.
- **"No followed titles air this month"**: nothing you follow comes out this month. Add titles with Add to calendar, or check the next month.
- **"%d not shown"**: some followed titles couldn't be placed. Choose it to see **Not shown in the calendar** with the reason, such as **No TMDB match** (the title has no id TMDB knows).
- **"The calendar couldn't reach TMDB"**: there's no internet connection, or TMDB is down. With a calendar loaded before, that one stays on screen; a title TMDB didn't answer for keeps its last known dates and is asked again after a few minutes.
- **An episode is a day off**: turn on **Exact air times**. A streaming drop without a broadcast time keeps TMDB's date; a Simkl Client ID adds many of them.
- **Anime missing**: turn on **Anime from AniList** (needs AniList connected), or add it from **Anime this season**.
- **A movie I added doesn't show**: movies appear on their release dates (cinema, digital, disc) for your region; one with no date in TMDB has nothing to show yet.
