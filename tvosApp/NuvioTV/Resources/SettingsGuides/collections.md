# Collections

Where: Settings › Layout & Discovery › Collections (Manage). A collection groups catalogs into folders on Home: one row of folder cards (Netflix, Disney+, Marvel, Action…), and each folder opens its own titles, from your add-ons, TMDB, Trakt lists or MDBList lists. Collections are the way to get streaming-service or studio rows on Home.

Collections are per profile. Signed in to a Nuvio account, each profile's collections sync with it, the same as Nuvio on Android TV: collections made there appear here for the same profile, and the other way round.

## Start from a template

![Settings › Layout › Collections › Templates](images/layout-discovery-collections-templates.jpg)

[Templates](setting:=Templates) (Collection Templates): "Choose a ready-made collection, customize it if you want, then add it to Home."
- **Streaming Services**: Netflix, Disney+, Prime Video, Apple TV+, Max, Hulu, Paramount+, Peacock, Crunchyroll, with their logos. Each folder lists that service's movies and series from TMDB.
- **Studios & Franchises**: production houses and cinematic universes (A24, HBO, Pixar, Marvel, DC…).
- **Discover by Genre**: popular movies and series by genre.
- **Asian Film & Series**: Korean, Chinese and Japanese dramas and Asian cinema.
Choose **Customize** to change it before adding it. The TMDB folders need TMDB turned on with a key (Settings › Integrations › Metadata Providers › TMDB).

## Make your own

![Settings › Layout › Collections › New Collection](images/layout-discovery-collections-new-collection.jpg)

1. [New Collection](setting:tvos_settings_new_collection), give it a **Collection name**.

![Settings › Layout › Collections › Edit Collection › Add folder](images/layout-discovery-collections-edit-collection-add-folder.jpg)

2. [Add folder](setting:tvos_settings_add_folder) for each card on Home. A folder has a **Folder title**, a picture (**Image URL**, or an emoji: **Type or pick an emoji**), and optionally a **GIF / animated image URL** ([Play focus GIF](setting:tvos_settings_play_focus_gif) shows it when the card is focused), a **Custom hero backdrop URL**, **Custom hero video URL** and **Custom title logo URL**. [Hide title](setting:tvos_settings_hide_title) leaves the folder's name off its card. **TV App card** sets the size of the folder's card on Home in the TV App layout (Same as tile shape, Poster, Landscape, Small landscape or Featured). That choice stays on this Apple TV, so other devices keep the tile shape.
3. Fill each folder with sources (each becomes a tab inside the folder):
   - [Add Catalog](setting:tvos_settings_add_catalog): any catalog of your installed add-ons (Movie, Series, Anime).
   - [Add TMDB Source](setting:tvos_settings_add_tmdb_source): a TMDB list, collection, company (studio), network, or a discover query with your own filters (genre, year, rating…). Needs the **Numeric TMDB id** for a list, collection or company.
   - [Add Trakt List](setting:tvos_settings_add_trakt_list): a public Trakt list by its numeric list id (e.g. 123456).
   - [Add MDBList](setting:tvos_settings_add_mdblist): a public MDBList list by URL, username/slug or list ID, with **Media type** and **Sort by**.
4. **Create** (or **Save**).

## Collection options
In Edit Collection:

![Settings › Layout › Collections › Edit Collection › Pin above catalogs](images/layout-discovery-collections-edit-collection-pin-above-catalogs.jpg)

- [Pin above catalogs](setting:tvos_settings_pin_above_catalogs) (off): shows the collection above the normal Home rows (marked PINNED in the list).
- [Focus glow](setting:tvos_settings_focus_glow) (on): a soft glow around focused folder cards.
- [Show All tab](setting:tvos_settings_show_all_tab) (on): an All tab across the folder's tabs.
- **View mode**: how an opened folder looks: **Tabs** (a grid with a tab per source), **Rows** (a row per source) or **Follow layout** (like your Home layout).
- [Show focused-title hero](setting:tvos_settings_show_focused_hero) (on): the focused title's backdrop, logo and details above the rows.

![Settings › Layout › Collections › Collection pages in sidebar](images/layout-discovery-collections-collections-collection-pages-in-sidebar.jpg)

In the Collections list, for each collection: its Home switch shows or hides it on Home. [Collection pages in sidebar](setting:collection_home_sidebar_title) gives each folder a page of its own in the sidebar, using your Home layout; while it's on, the view options above follow Home and can't be changed ("Turn off collection pages in sidebar to change these options").

The order of collections among the other Home rows is set in Home Catalogs (Catalog Order).

## Import and export

![Settings › Layout › Collections › Export](images/layout-discovery-collections-export.jpg)

- [Export](setting:tvos_settings_export) saves your collections on this Apple TV as a JSON file (nuvio-collections.json), the same format as Android.
- [Import](setting:action_import) (Import Collections): **Reload export file** reads the file saved by Export on this Apple TV; **Fetch URL** downloads a collections JSON from a link.
- Without a Nuvio account, collections from Nuvio on Android TV or another Apple TV come over as a file: host the JSON (or use the site's link) and **Fetch URL**. Community sites such as Kaptain's Collection (kaptain.stream) and Xperience (xperience-app.com) build collections in a browser and give a file or link to import.

## Other kinds of collections
- **Plex Personal Collections**: your Plex collections as rows on Home (Settings › Integrations › Plex › Personal Collections; see the media servers guide).

![Settings › Integrations › TMDB › Modules › Collections](images/integrations-tmdb-modules-collections.jpg)

- **Movie collections (franchises) on a movie's page**: TMDB's [Collections](setting:settings_tmdb_module_collections) module (Settings › Integrations › Metadata Providers › TMDB) shows the other films of the same collection in release order.

## Problems
- **"No titles found in this folder"**: its sources returned nothing. Check the TMDB key (TMDB folders), that the add-on of an add-on catalog is still installed, and that a Trakt or MDBList list is public.
- **"TMDB collection not found" / "Missing TMDB collection ID"**: the TMDB id is wrong or missing; use the number from the TMDB page's address.
- **"No add-on catalogs available"**: install an add-on with catalogs first.
- **Can't change a collection's view options**: Collection pages in sidebar is on; those pages follow your Home layout.
- **Imported collections are empty**: their folders may use add-ons you don't have installed; install them, or replace those sources.
