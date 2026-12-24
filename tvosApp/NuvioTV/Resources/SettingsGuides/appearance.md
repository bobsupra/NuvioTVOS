# Appearance

Where: Settings › Appearance. How Nuvio looks: cards, sidebar, colors, font, language, app icon and custom poster artwork.

## Experience & Setup

- [Essential Mode](setting:settings_essential_mode_title) (off): matches Android TV's streamlined mode—hides layout extras (leaving Home Layout), Plugins in Integrations, detailed Playback tuning, and Advanced diagnostics/cache/reset tools. Advanced stays visible with [Switch to Advanced Mode](setting:experience_mode_switch_to_advanced), or turn it off here anytime.
- [Set Up From Phone (QR)](setting:settings_phone_setup_title): opens a temporary local-network QR page to download or restore a secret-free JSON settings backup, add Stremio add-on URLs, and edit Debrid Stream Templates with live preview from your phone keyboard.

## Card & Poster Style

![Settings › Appearance › Card & Poster Style › Card Size](images/appearance-card-poster-style-card-size.jpg)

- [Card Size](setting:settings_poster_card_size) (default Standard; choices Compact, Dense, Standard, Balanced, Comfort, Large): scales posters and cards on Home, Search, Library and Discover. Smaller fits more titles per row.
- [Corner Radius](setting:settings_poster_card_radius) (default Classic 16 pt; choices Sharp 0 pt, Subtle 8 pt, Classic 16 pt, Rounded 22 pt, Pill 28 pt): the corners of the cards.
- [Liquid Glass Cards](setting:tvos_liquid_glass_cards) (on by default): the Apple TV frosted glass effect, reflections and translucent materials on portrait, landscape and episode cards. Turn it off for flat cards (slightly lighter on older Apple TVs).

## Sidebar

![Settings › Appearance › Sidebar › Top Navigation Bar](images/appearance-sidebar-top-navigation-bar.jpg)

- [Top Navigation Bar](setting:settings_top_navigation) (off by default): the Apple TV top tab bar instead of the sidebar.
- [Calendar](setting:nav_calendar) (on): shows the Calendar section (the episodes, anime and movies coming out for the titles you follow; see the calendar guide).
- [Downloads](setting:nav_downloads) (on): shows the Downloads section (films, episodes and TV recordings saved on this Apple TV). When hidden, the progress in the corner still opens it.
- [Watch Party](setting:nav_watch_party) (on): shows Watch Party in the sidebar.
- [Live TV](setting:nav_live_tv) (off): shows Live TV in the navigation. [Show Live TV Row on Home](setting:iptv_show_home_row;group=settings_sidebar_tabs) (on, only with Live TV set up) pins favourite and recent channels on Home.
  To set up Live TV (IPTV): turn on Live TV here, open Live TV in the navigation and add a source: an **M3U playlist** (its URL), **Xtream Codes** or a **Stalker Portal** (address and login), or import channels from an installed add-on that has Live TV. With Xtream Codes or a Stalker portal, the portal's Movies and Series can be browsed too. Everything about it is in the Live TV guide.
- [Press Back Twice to Exit](setting:tvos_settings_double_back_to_exit) (off): when Back would leave Nuvio, the first press shows a reminder and a second press within 3 seconds leaves.

## Styling

![Settings › Appearance › Nuvio Android TV Styling › Nuvio Icon Sidebar](images/appearance-nuvio-android-tv-styling-nuvio-icon-sidebar.jpg)

- [Nuvio Icon Sidebar](setting:settings_nuvio_rail) (off): a slim icon rail like Nuvio on Android TV, desktop and mobile, instead of the Apple TV sidebar. Collection pages aren't listed in it.
- [Desktop Settings Layout](setting:settings_desktop_layout) (off): group Settings into You, Look, Media, Services and System pages with desktop section headings instead of the flat category list. Kept on this Apple TV only.
- [Nuvio Branding](setting:tvos_settings_nuvio_branding) (off): the Nuvio launch banner, sign-in and profile loading screens as on Android TV. Kept on this Apple TV only.
- [Seasonal Effects](setting:tvos_settings_seasonal_effects) (on by default): adds a Christmas hat to the Nuvio logo and Home Screen app icon and light snow on Home from 1 December to 6 January. Respects Reduce Motion and reverts when turned off. Kept on this Apple TV only.
- [App Icon](setting:tvos_settings_app_icon): the icon of Nuvio on the Apple TV Home Screen, with Nuvio Branding on or off; select one of the eight icons in the row (Original, Arctic Blue, Emerald, Rose Gold, Copper, Graphite, Liquid Glass, or NuvioTVOS, the app's own icon).

## Focus Outline
The accent color of focused cards and controls (White, Sky, Emerald, Rose, Amber, Violet): select one of the swatches.

## App Background

![Settings › Appearance › App Background › AMOLED Mode](images/appearance-app-background-amoled-mode.jpg)

The color behind every screen (Charcoal by default; Black, Midnight, Forest, Plum, Slate, Wine, Ocean, Indigo, Crimson, Rust, Teal). [AMOLED Mode](setting:appearance_amoled_mode) (off) forces pure black, overriding the color. [AMOLED Surfaces](setting:appearance_amoled_surfaces_mode) (off, with AMOLED Mode) also flattens card and row surfaces to black.

## Font and Language

![Settings › Appearance › Font and Language › App Font](images/appearance-font-and-language-app-font.jpg)

- [App Font](setting:appearance_font) (default Inter; choices Inter, System, Rounded): the typeface of the whole app.
- [App Language](setting:appearance_language): overrides the Apple TV's language for Nuvio. Nuvio is translated into many languages; texts not translated yet appear in English.

## Custom Poster URL
Where: Settings › Appearance › Custom Poster URL (Manage). Replaces add-on and provider posters with images from a poster service such as RPDB, Top Posters or Pictorium.

![Settings › Appearance › Custom Poster URL › Poster URL › Custom Poster URL](images/appearance-custom-poster-url-poster-url-custom-poster-url.jpg)

- [Custom Poster URL](setting:tvos_settings_custom_poster_url;group=tvos_settings_poster_url_title): the URL template from the service. It may use placeholders: {id}, {id_type}, {typed_id}, {type}, {shape} and ID types ({imdb_id}, {tmdb_id}, {tvdb_id}…). Most services give the full template on their website, with your key in it.
- [Clear Custom Poster URL](setting:tvos_settings_clear_custom_poster_url): removes it and returns to the provider's artwork.
- **Where to Apply**: a switch for each screen (Home, Search, Library and so on) that uses the custom posters.

## Problems
- **Custom posters don't show**: check the template on the service's website (the key in it, the right placeholders) and that the screen is on in Where to Apply. A title without the ID the template uses keeps its normal poster.
