# Live TV (IPTV)

Where: Live TV in the navigation. Turn it on first in Settings › Appearance › Sidebar › [Live TV](setting:nav_live_tv) (it's off by default). Everything else (sources, guide, channels) is set inside Live TV itself, on its **Settings** tab, not in Nuvio's Settings.

Live TV plays channels from your own IPTV provider or from a Live TV add-on, with a TV guide (EPG), catch-up, favourites, Multiview and a Sports Hub. Nuvio doesn't provide channels: you need a source.

## Sources you can add
Live TV › Settings › **Add new**. Choose the **Source type**:
- **M3U Playlist**: the playlist's URL (e.g. https://…/playlist.m3u). The playlist's own guide link (url-tvg / x-tvg-url) is used when it has one.
- **Xtream Codes**: **Server URL** (e.g. http://server.com:8080), **Username** and **Password** from your provider. Adds the provider's Movies and Series too.
- **Stalker Portal**: **Portal URL** and the **MAC address** your provider registered (e.g. 00:1A:79:…). Adds the portal's Movies and Series too.
- **Installed Add-on**: channels from a Stremio add-on that has Live TV (for example Pengu Play). Choose **Add channels from add-on**: each channel list of your installed add-ons becomes its own source. Install the add-on first in Settings › Integrations › Add-ons; **Refresh add-ons** looks again.

Give the source a **Source name** (e.g. My IPTV), then **Save & load source**. Logins are stored only on this Apple TV.

### Add a source from your phone
Typing a long URL with the remote is slow. Choose **Add from phone (QR)**: scan the QR code with your iPhone (or open the address shown in any browser on the same Wi-Fi network). Fill in the form on the phone (type, name, URL, login or MAC, transport, EPG URL, time offset, User-Agent) and send it; the Apple TV saves the source. The phone and the Apple TV must be on the same network.

### EPG & Playback Options (per source)
- **Custom EPG URL**: an XMLTV guide (also .xml.gz) to use instead of the source's own guide. Use it when the source has no guide or a poor one.
- **EPG time offset**: hours to move the guide by when programmes start too early or too late.
- **Match EPG by name**: links channels to the guide by their names when the playlist has no EPG IDs (tvg-id).
- **Stream transport** (Automatic, HLS, MPEG-TS): how Xtream-style streams are requested. Automatic uses MPEG-TS. Try HLS when channels buffer or won't start, MPEG-TS when HLS doesn't work.
- **Custom User-Agent**: some providers only answer to a particular player's User-Agent; enter the one they ask for.

### Several sources at once
**Configured sources** lists every source; each can be turned on or off, edited or deleted. Several sources (and add-on channel lists) can be on at the same time: their channels are shown together. **Refresh channels** loads the lists again.

## Lineup Preferences
Also on Live TV's Settings tab, for all sources together:
- **Group duplicate channels**: the same channel from several sources or in several qualities (HD, FHD, 4K, "backup"…) becomes one channel with backups. If the main link fails, Nuvio switches to a backup by itself; you can also pick one in the player (see below).
- **Channel sort order** (Default, A–Z, Z–A).

![Settings › Layout › Live TV › Show Live TV on Home](images/layout-discovery-live-tv-show-live-tv-on-home.jpg)

- [Show Live TV on Home](setting:iptv_show_home_row;group=nav_live_tv): favourite and recent channels (and portal Movies and Series) as rows on Home. The same switch is in Settings › Layout & Discovery.
- **Hidden channels**: what you hid; **Unhide all** brings them back.

## Watching
The Live TV screen has tabs along the top:
- **Search**: a channel or a programme by name.
- Live TV: channels with what's on now.
- **Movies**, **Series**: the portal's films and shows (Xtream Codes and Stalker only), with categories and search. Choose a title and it plays from the portal. **Customize Movie Categories** / **Customize Series Categories**: show, hide, reorder or rename the portal's categories.
- **Sports Hub** (see below).
- **TV guide**: the programme grid (Earlier, Now, Later). Choose a past programme on a channel with catch-up and **Watch Catch-Up**.
- **Channel list**, **Favorites**, **Categories**, **Recently watched**.
- **Settings**: sources and the preferences above.

Hold Select on a channel for **Add favorite** / **Remove favorite**, **Move up** / **Move down**, **Rename channel**, **Add to Multiview**, **Hide channel** / **Show channel**. Hold Select on a category to **Rename** it, move it, or hide it (**Show hidden** lists hidden ones).

### In the player
A live channel has its own buttons: **Previous Channel** and **Next Channel** (zap through the list; a banner shows the channel and what's on), **Live Channels** (the channel list, with each channel's **Primary** link and its **Backups**) and **Multiview**.

### Catch-up
Programmes that already aired can be watched again when the provider keeps an archive: Xtream Codes channels with tv_archive, and M3U channels with catchup attributes (catchup, catchup-days, catchup-source, tvg-rec). How many days back depends on the provider (7 when the playlist doesn't say). Open the **TV guide**, choose a past programme and **Watch Catch-Up**. "Catch-up replay is unavailable for this program" means the provider doesn't keep that one.

### Record
In the **TV guide**, hold Select on a program that is on or comes later and choose **Record**. It's saved in Downloads, also with Nuvio closed. What can be recorded and what can't is in the guide Downloads and recordings.

### The TV guide (EPG)
The guide is loaded for 6 hours back and 48 hours ahead and refreshed by itself before it runs out (at most every 30 minutes; after a failed load it waits 2, 5, 15, 30, then 60 minutes). Channels are matched to the guide by EPG ID, by name with **Match EPG by name**, and backups' IDs count too.

## Multiview
Watch up to 4 channels at once. Hold Select on a channel and **Add to Multiview**, or use the **Multiview** button in the player, then **Add More**.
- **Focus Layout** (one big, the rest small) or **Grid Layout**.
- On a tile: **Full Screen**, **Make Main** (it becomes the big tile, in Focus Layout), **Switch Source** (another link of the channel, when it has backups), **Remove**.
- Back asks whether to exit Multiview.

## Sports Hub
Live and upcoming games with scores, matched to your channels, so you can find where a game is on. Leagues: NFL, NBA, NHL, MLB, MLS, Premier League, Champions League (UCL), LaLiga, Serie A, Bundesliga, Süper Lig, Saudi Pro League, UFC, Boxing, F1, and PDC Darts.
- **Live Games**, **Upcoming Games**, **On Your Sports Channels Now**; **Live Only** narrows it down.
- A game shows the channel it's on in your sources; **Play** opens it, **Find channel** searches your channels. Team stats and play-by-play appear once the game is underway.
- **Customize** (inside Sports Hub): turn off the sports you don't watch and rank your favourites (**Reset sports order** puts them back). You can also add your own **TheSportsDB v2 API key** here to enable live scores for PDC Darts.
- "No matched channel in your Live TV sources": the broadcaster is known, but none of your channels has that name.

## Problems
- **"No IPTV source configured" / nothing in Live TV**: add a source on the Settings tab, or turn on a disabled one ("All IPTV sources are disabled").
- **"This channel has no stream available right now" / "Could not open this channel"**: the provider's link is down. Try a backup (Live Channels in the player), **Refresh channels**, or change **Stream transport** to HLS or MPEG-TS.
- **Channels buffer or stop**: try the other **Stream transport**; many providers allow only one or two streams at a time per account, so stop playback on other devices. In Multiview each tile is a stream of its own.
- **The provider only works in one particular app**: set its **Custom User-Agent**.
- **No guide**: "No TV guide is configured for this source": add a **Custom EPG URL**. "This source has no channels with an EPG ID": turn on **Match EPG by name**. "Some program guide feeds could not be loaded": **Retry**, or check the EPG URL.
- **Guide times are off by whole hours**: set **EPG time offset**.
- **Stalker portal won't log in**: the MAC address must be exactly the one your provider registered.
- **No Movies or Series tab content**: "Portal VOD not available for this source": only Xtream Codes and Stalker portals have them.
- **No Live TV add-on channels**: "None of your installed add-ons offer Live TV channels": install a Live TV add-on first, then **Refresh add-ons**.
- **Sports Hub finds no channels**: the hub matches by channel name; channels named differently by your provider may not match. Use **Find channel**.
