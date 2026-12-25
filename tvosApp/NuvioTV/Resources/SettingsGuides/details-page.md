# The details page

Where: choose any title. The page of a movie or a series: what you can do with it and what it shows. Its look and the order of its sections are set in Settings › Layout & Discovery › Details Page.

## Buttons

![Settings › Playback › Smart Stream Selection › Auto Select Stream](images/playback-smart-stream-selection-auto-select-stream.jpg)

- **Play**: starts playback or opens the source list. With [Auto Select Stream](setting:tvos_settings_auto_select_stream) on (Settings › Playback) it plays the best link at once; hold Select on Play to choose a source by hand. For a series it plays the episode you're on (the next one to watch, or where you stopped).
- **Shuffle** (series): plays a random episode, then keeps Up Next random. **Shuffle On** turns it off again.
- **Watch Party**: starts a Watch Party room for this title (see the Watch Party guide).
- **Add to library** / **In library**: saves the title to your library or removes it. Which library depends on Library Source (Nuvio's own, or Trakt's or Simkl's lists; see the trackers guide).
- **Mark as watched** / **Mark as unwatched**: the whole title.
- **Rate**: your 1–10 rating on the trackers you're logged in to that rate titles: Trakt, Simkl, MDBList, WeTrakr, AniList, MyAnimeList, Kitsu.
- **Trailer**: plays the trailer when there is one.
- AniList, MAL and Kitsu buttons (anime, when you're logged in and the button is on in their settings): your list status beside Play. Change the status, score, favourite or remove the title from your list.

## Episodes (series)
- Season pills choose the season; "Watched 5/12 episodes" shows how far you are.
- An episode card shows its picture, number, name and description. With episode spoilers hidden (Layout & Discovery › Episode Spoilers) unwatched descriptions read "Description hidden to avoid spoilers".
- Hold Select on an episode: **Choose Source Manually**, **Mark as watched** / **Mark as unwatched**, **Mark up to this point as watched**, **Mark season as watched** / **Mark season as unwatched**.
- Choosing an episode plays it (or opens its sources), the same way Play does.

## Sections
Below the buttons, in the order set in Layout & Discovery › Details Page:
- **Ratings**: IMDb's from the title itself, more (TMDB, Rotten Tomatoes…) from MDBList and ratings add-ons, and the anime sites' scores, in the order of Rating Providers & Order (see the metadata guide).
- **Parental Guide**: IMDb's parental guide advisories (violence, profanity, nudity…) as small pills, when IMDb Parental Guide is on in Layout & Discovery › Details Page.
- **Cast & Crew** ("Director and Cast", "Creator and Cast"): choose a person to open their page with their other titles. Cast photos come from TMDB when TMDB is set up. In an AniList anime the cast are characters, which open their voice actor's AniList page.
- **Trailer**: trailers and clips, with audio and subtitle choices.
- **Top Comments**: Trakt's comments, with spoilers hidden until you select them ("Spoiler — select to read"). Needs Trakt connected.

![Settings › Integrations › TMDB › Modules › Collections](images/integrations-tmdb-modules-collections.jpg)

- **Related** (anime: AniList's related entries, such as sequels, prequels and side stories), [Collections](setting:settings_tmdb_module_collections) (the other films of the same collection, in release order), [More Like This](setting:settings_tmdb_module_more_like_this) (TMDB's, Trakt's or Simkl's recommendations).
- **Network** and **Production**: choose a TV network or studio to browse its titles.

![Settings › Integrations › Anime Integrations › AniList › AniList Reviews](images/integrations-anime-integrations-anilist-anilist-anilist-reviews.jpg)

- [AniList Reviews](setting:settings_anilist_reviews), [MAL Reviews](setting:settings_mal_reviews) for anime.

Which of these show depends on your integrations: TMDB (cast photos, collections, More Like This, production), MDBList (ratings), Trakt (comments), the anime sites (reviews, anime ratings).

## Problems

![Settings › Playback › Smart Stream Selection › Auto Select Stream](images/playback-smart-stream-selection-auto-select-stream.jpg)

- **Play always opens the source list**: [Auto Select Stream](setting:tvos_settings_auto_select_stream) is off (Settings › Playback › Smart Stream Selection).
- **Play plays a stream I don't want**: hold Select on Play to choose, or turn off Auto Select Stream.

![Settings › Integrations › TMDB › TMDB Setup › Enable TMDB](images/integrations-tmdb-tmdb-setup-enable-tmdb.jpg)

- **No cast photos, no Collections or More Like This**: turn on [Enable TMDB](setting:settings_tmdb_enable), add your [TMDB API Key](setting:settings_tmdb_api_key) and turn on its modules (Settings › Integrations › Metadata Providers › TMDB).

![Settings › Integrations › MDBList Ratings & Badges (API Key) › MDBList Setup › MDBList API Key](images/integrations-mdblist-ratings-badges-api-key-mdblist-setup-mdblist-api-key.jpg)

- **Only the IMDb rating, or none**: add an [MDBList API Key](setting:settings_mdblist_api_key) (Settings › Integrations › Metadata Providers › MDBList Ratings & Badges).
- **No comments**: connect Trakt.
