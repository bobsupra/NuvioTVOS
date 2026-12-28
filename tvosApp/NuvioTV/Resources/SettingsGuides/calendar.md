# Calendar

Where: Calendar in the navigation (Settings › Appearance › Sidebar › [Calendar](setting:nav_calendar), on by default). A month view of the episodes, anime and movies that come out for the titles you follow, with exact air times. Home's [Today Row](setting:settings_calendar_today_row) (Settings › Layout & Discovery › Calendar) shows today's part of it on Home.

The calendar needs TMDB: turn on [Enable TMDB](setting:settings_tmdb_enable) and add your [TMDB API Key](setting:settings_tmdb_api_key) in Settings › Integrations › Metadata Providers › TMDB. Without it the calendar says so and offers **Settings**.

## What's in it
- **Series you watch, automatically**: a series you've watched or have in Continue Watching is followed by itself ("Automatically followed while watched or in progress"). Continue Watching follows your selected progress source (Nuvio Sync, Trakt, Simkl…).
- **Manual follows**: anything you add with **Add to calendar**, including movies and shows you haven't started. They stay until you remove them. Each profile has its own, and they stay on this Apple TV (they aren't synced).
- Titles in your library (saved, not watched) aren't followed on their own: add them with Add to calendar. A series is followed once you start watching it.

The calendar only reads: it never changes your follows on trackers, your watched state or sync.

## Using it
![Calendar: the month, the chosen day's list beside it, and the buttons above, numbered as in the table](images/calendar.jpg)

The buttons above the month:

| Button | What it does |
|---|---|
| 1. Arrows left and right | **Previous month** and **Next month**, from last month to two months ahead. |
| 2. Three lines in a circle | **Show in the calendar**: which titles to show, and the options below. The circle is filled while only some titles are shown. "Updated …" there says when the calendar was last loaded. |
| 3. Two frames with a plus | **Add to calendar**. |
| 4. Crossed-out eye | Titles that couldn't be placed, with the reason. It's there only when there are some. |
| 5. Round arrow | **Refresh**: loads everything again. It turns into an hourglass while a newer calendar loads. |

- The calendar opens on today. Move to a day and the list on the right goes to it. "+4" means four more titles: stay on the day for a moment and it grows to show more of them.
- Select the day to go to its list, and Back to return to the month. An entry shows the episode ("S2E5" and its name), its broadcast time, and whether it's a **Series premiere**, **Season premiere**, **Mid-season finale** or **Season finale**. Movies show their release kind: **In theaters**, **Digital release** or **Blu-ray / DVD** (dates for your Apple TV's region; a digital or disc date it doesn't have comes from the US).
- Select an entry to open the title at that episode (an AniList entry opens the AniList title, where your progress is).
- By voice, in English: "what's on tomorrow" or "premieres next month" opens the calendar there from anywhere in Nuvio. See the Voice Control and Voice Commands guides.

**When it loads:** the last calendar shows at once, and a newer one loads behind it when it's over half an hour old, on a new day, or when what you follow changes. It asks TMDB only for titles that may have changed: shows with an episode around these days every few hours, others once a day, ended shows and older movies once a week.

## Show in the calendar (options)
Under the button with three lines, kept per profile. The first five choose what to show: **Everything**, **Premieres & finales**, **Series** (without anime), **Anime** or **Movies**. Below them are switches, each with **On** or **Off** beside it:
- **Hide spoilers** (off): hides the name and picture of episodes you haven't watched.
- **Check availability** (on): when you stay on a day, looks for what is already out (not cinema releases) in your own libraries (network share, Jellyfin, Emby, Plex), then asks your stream add-ons and your plugins. What is found shows **Available**. **Watched** shows either way.
- **Exact air times (TVmaze)** (on): moves episodes of regular series to the local day they air and adds the broadcast time. TMDB only has the date in the show's own country, so an evening US episode would otherwise land a day early in Europe. Streaming drops TVmaze has no time for keep TMDB's date. With a [Simkl Client ID](setting:tvos_settings_simkl_client_id_title) set (Settings › Integrations › Simkl; no sign-in needed), Simkl's public calendar adds the times TVmaze and AniList don't have, mostly for streaming services, from last month to a month ahead; the switch then reads **Exact air times (TVmaze, Simkl)**. The end of the list on the right says which of the two the month's times come from.
- **Anime from AniList** (on; there only with [Enable AniList](setting:settings_anilist_enable) on): anime straight from AniList's broadcast schedule, with AniList's titles, covers, episode numbers and exact times. It adds the AniList, MyAnimeList and Kitsu titles Nuvio follows with their later seasons and, when you're logged in to AniList, your Watching list.
- **Premieres from Planning** (on; there only when you're logged in to AniList and Anime from AniList is on): the first episodes of the anime on your AniList Planning list too.

Anime keep AniList's broadcast times either way, so they're shown on your local day, not the Japanese date TMDB uses.

## Add and remove
**Add to calendar** has four lists:
- **Anime**: **Today** (from AniList's schedule, with the times) or **This season**.
- **Series**: **Today** or **Airing now** (the next two weeks).
- **Movies**: coming to cinemas in your region.
- **In calendar**: what you follow now, and when it's on next.

Apart from In calendar and today's anime, a list holds up to 100 titles from TMDB, not everything. A series that isn't in any of them is followed once you start watching it.

**To add:** select the posters you want, then **Add** at the top, or press Play/Pause. **Hold** a poster to add it right away. **Select all** takes the whole list except what you follow already. A title without a TMDB or IMDb id can't be added ("No TMDB or IMDb id").

**To remove:** open **In calendar**, select the posters and then **Remove** at the top (**Select all** takes every manual follow). **Hold** a poster to remove it right away. Watched or in-progress series stay: they're followed automatically for as long as they're watched or in progress.

## Today on Home

![Settings › Layout › Calendar › Today Row](images/layout-discovery-calendar-today-row.jpg)

Settings › Layout & Discovery › Calendar › [Today Row](setting:settings_calendar_today_row): one card per title that comes out today (series, anime and movies), in airing order, with the broadcast time or "AIRING TODAY". Cinema releases are left out (you can't watch them at home). With **Hide spoilers** on in the calendar, episode names and pictures are left out too. The Top Shelf can show the same titles: [Today](setting:tvos_settings_topshelf_today) in Settings › Layout & Discovery › Top Shelf.

## Problems

![Settings › Integrations › TMDB › TMDB Setup › TMDB API Key](images/integrations-tmdb-tmdb-setup-tmdb-api-key.jpg)

- **"The calendar uses TMDB"**: turn on TMDB and add your API key. **"TMDB rejected the API key"**: check [TMDB API Key](setting:settings_tmdb_api_key) in Settings › Integrations › Metadata Providers › TMDB.
- **"No followed titles air this month"**: nothing you follow comes out this month, or only some titles are shown (the circle with three lines is filled): choose **Everything**. Otherwise add titles with Add to calendar, or check the next month.
- **A title is missing**: select the crossed-out eye above the month. **Not shown in the calendar** lists the titles that couldn't be placed with the reason, such as **No TMDB match** (the title has no id TMDB knows).
- **"The calendar couldn't reach TMDB"**: there's no internet connection, or TMDB is down. With a calendar loaded before, that one stays on screen; a title TMDB didn't answer for keeps its last known dates and is asked again after a few minutes.
- **An episode is a day off**: turn on **Exact air times**. A streaming drop without a broadcast time keeps TMDB's date; a Simkl Client ID adds many of them.
- **Anime missing**: turn on [Enable AniList](setting:settings_anilist_enable) in Settings and **Anime from AniList** in the calendar; your Watching list also needs you to log in to AniList. Or add it from **Add to calendar** › **Anime** › **This season**.
- **A movie I added doesn't show**: movies appear on their release dates (cinema, digital, disc) for your region; one with no date in TMDB has nothing to show yet.
