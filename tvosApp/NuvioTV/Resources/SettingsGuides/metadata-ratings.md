# Metadata and ratings: TMDB and MDBList

Where: Settings › Integrations › Metadata Providers. Optional API keys for richer details, translations, artwork and rating badges.

## TMDB
TMDB Setup:

![Settings › Integrations › TMDB › TMDB Setup › TMDB API Key](images/integrations-tmdb-tmdb-setup-tmdb-api-key.jpg)

1. Create an API key at themoviedb.org/settings/api (free) and enter [TMDB API Key](setting:settings_tmdb_api_key) (or set it in Nuvio on another device: it syncs with your account).
2. Turn on [Enable TMDB](setting:settings_tmdb_enable).
- Localization: [Language](setting:settings_tmdb_preferred_language), the language of titles and descriptions from TMDB.
- Modules (which TMDB data is used): [Home Screen Enrichment](setting:settings_tmdb_module_home_enrichment) (off; translations and artwork on Home catalogs too), [Trailers](setting:settings_tmdb_module_trailers), [Artwork](setting:settings_tmdb_module_artwork), [Basic Info](setting:settings_tmdb_module_basic_info) (description, genres, rating), [Details](setting:settings_tmdb_module_details) (runtime, status, country, language), [Credits](setting:settings_tmdb_module_credits), [Productions](setting:settings_tmdb_module_production_companies), [Networks](setting:settings_tmdb_module_networks), [Episodes](setting:settings_tmdb_module_episodes) (titles, overviews, thumbnails), [Season Posters](setting:settings_tmdb_module_season_posters), [More Like This](setting:settings_tmdb_module_more_like_this;group=settings_tmdb_section_modules), [Collections](setting:settings_tmdb_module_collections) (movie collections in release order). All on except Home Screen Enrichment.
TMDB is also needed for the Calendar's Today row, Surprise Me's TMDB titles and the For You rows.

### What TMDB is used for
TMDB is optional, but many parts of Nuvio need it:

![Settings › Integrations › TMDB › Modules › Details](images/integrations-tmdb-modules-details.jpg)

- [Details](setting:settings_tmdb_module_details): translated titles and descriptions, logos and backdrops, cast with photos (and their pages), trailers, episode titles and pictures, season posters.
- **On a title's page**: Collections (a film's franchise in release order), More Like This, and the Production and Network rows to browse a studio's or channel's titles.

![Settings › Integrations › Surprise Me › Surprise Me](images/integrations-surprise-me-surprise-me.jpg)

- **Calendar** (all of it, and Home's Today row), **collection templates** (Streaming Services, Studios & Franchises, genres), [Surprise Me](setting:nav_surprise_me)'s TMDB titles and the **For You** rows.
- **Ids**: a `tmdb:` title from an add-on is turned into its IMDb id, so stream add-ons and Cinemeta know it.
Without TMDB, Nuvio shows what Cinemeta and your add-ons give (English, names without photos).


## MDBList ratings and badges
Where: Metadata Providers › MDBList Ratings & Badges (API Key).
MDBList Setup:

![Settings › Integrations › MDBList Ratings & Badges (API Key) › MDBList Setup › MDBList API Key](images/integrations-mdblist-ratings-badges-api-key-mdblist-setup-mdblist-api-key.jpg)

1. Create a free API key at mdblist.com/preferences and enter [MDBList API Key](setting:settings_mdblist_api_key) (optional when an MDBList account is connected; it syncs with your Nuvio account).
2. Turn on [Enable MDBList Ratings](setting:settings_mdblist_enable_ratings): ratings from IMDb, TMDB, Rotten Tomatoes and more.
- **Rating Providers & Order**: which rating badges show on Details, episodes and the hero, and in which order (also AniList, MAL and Kitsu scores and ratings add-ons provide).
- **Add-on Custom Icons**: image URLs to replace the icons of ratings that come from add-ons.

## Problems
- **Cast shows initials instead of photos** (or no cast at all): the photos come from TMDB. Enter the TMDB API Key, turn on Enable TMDB and keep the Credits module on. Without TMDB, Cinemeta gives only the names.
- **Only the IMDb rating** (or none, or "No rating providers found"): Enable MDBList Ratings with a valid key, and turn on providers in Rating Providers & Order. The free key has a daily limit.
- **Details in the wrong language**: set TMDB's Language and keep Basic Info on; for Home rows turn on Home Screen Enrichment.
