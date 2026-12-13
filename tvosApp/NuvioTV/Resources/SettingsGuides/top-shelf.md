# Top Shelf (Apple TV Home Screen)

Where: Settings › Layout & Discovery › Top Shelf. What the Apple TV Home Screen shows above the apps when Nuvio is in the top row of the Dock.

## Settings

![Settings › Layout › Top Shelf › Home Screen Cards](images/layout-discovery-top-shelf-home-screen-cards.jpg)

- [Home Screen Cards](setting:tvos_settings_topshelf_enabled): turns Nuvio's Top Shelf on.
- [Style](setting:tvos_settings_topshelf_style): a full-screen carousel (with details or with action buttons), featured cards, or rows of cards or posters.
- [Trailers](setting:tvos_settings_topshelf_trailers) (carousel only): staying on a title plays its trailer in the best quality available.
- [Episode & Time Labels](setting:tvos_settings_topshelf_episode_labels): episode and time-left labels on the artwork.
- [Continue Watching](setting:home_continue_watching), [Today](setting:tvos_settings_topshelf_today), [Library](setting:nav_library): which content is shown. The chips below add Home catalogs too.
- [Up Next in Continue Watching](setting:tvos_settings_topshelf_merge_up_next): Up Next titles as one row, in Home's order. [Shuffle Up Next](setting:tvos_settings_topshelf_shuffle_up_next) shuffles them to show different titles.

![Settings › Integrations › Continue Watching & Scrobbling › Continue Watching Source](images/integrations-continue-watching-scrobbling-continue-watching-source.jpg)

- **Source Settings** ("Configure account in Integration settings"): only a hint, not a setting. What Continue Watching and Library show comes from [Continue Watching Source](setting:trakt_continue_watching_source_title) and [Library Source](setting:trakt_library_source_dialog_title;group=tvos_settings_watch_progress_title), in Settings › Integrations › Continue Watching & Scrobbling (see the trackers guide). No tracker account is needed: with Nuvio Sync and the Nuvio Library, Top Shelf uses your Nuvio library and progress.
- **Background Refresh**: when tvOS last let Nuvio refresh the shelf in the background ("Not yet" until it has).

## Requirements and problems
- **Top Shelf is empty or stopped working**: check Settings › Advanced › Diagnostics › Top Shelf. **OK**: turn on Home Screen Cards, choose content that has items (Continue Watching needs something in progress, Library needs titles in the library), open Nuvio's Home once, go back to the Apple TV Home Screen and highlight Nuvio in the top row. If it still stays empty, restart the Apple TV (Settings › System › Restart): tvOS sometimes keeps an old empty shelf. **Unavailable**: see What's Missing below.
- Nuvio must be in the top row of the Apple TV Dock (hold Select on the app and move it up).

![Settings › Advanced › Diagnostics › Top Shelf](images/advanced-diagnostics-top-shelf.jpg)

- A sideloaded Nuvio needs its Top Shelf extension installed and signed with an App Group shared with the app. When something is wrong, Settings shows [Top Shelf](setting:tvos_settings_topshelf_status) and **What's Missing** with the reason (also in Settings › Advanced › Diagnostics): the installer left the extension out, the app has no App Group, or the extension's profile doesn't allow the app's group. Sign and install the app again with its extension and an App Group in your signing tool.
- **Home Catalogs** shows "no catalogs" until Home was opened once.
