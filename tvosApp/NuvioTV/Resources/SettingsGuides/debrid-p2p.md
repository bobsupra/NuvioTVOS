# Debrid services and P2P torrents

Where: Settings › Integrations › Debrid and P2P BitTorrent.

## Debrid
A debrid service (Real-Debrid, TorBox, Premiumize) downloads torrents on its servers and gives a direct link, so torrent streams start fast without sharing anything from your Apple TV. Most stream add-ons and AIOStreams also take a debrid key in their own configuration; the accounts here are Nuvio's own.

![Settings › Integrations › Debrid › Real-Debrid](images/integrations-debrid-real-debrid.jpg)

- [Real-Debrid](setting:tvos_settings_real_debrid): scan the QR code and approve on real-debrid.com.
- [TorBox](setting:tvos_settings_torbox): link the account in the browser.
- [Premiumize](setting:tvos_settings_premiumize): enter the API key.
- [Cloud library](setting:debrid_cloud_library) (on): browse and play files already in your connected accounts (TorBox, Premiumize), in Library › Cloud (see the library guide).
- [Resolve playable links](setting:debrid_enable_title) (on): asks a connected service for a playable link when a result needs one; this may add the item to that service.
- [Resolve with](setting:debrid_resolve_with) appears when [Resolve playable links](setting:debrid_enable_title) is on and at least two providers are connected. Choose which provider resolves links.

![Settings › Integrations › Debrid › Resolve with](images/integrations-debrid-resolve-with.jpg)

### How Nuvio uses your debrid account
There are two ways debrid gets into your streams:
- **Through an add-on or AIOStreams with your key** (Torrentio, Comet, MediaFusion configured with your debrid key): the add-on gives ready links itself; Nuvio's own debrid account isn't used for those.

![Settings › Integrations › Debrid › Resolve playable links](images/integrations-debrid-resolve-playable-links.jpg)

- **Through Nuvio's own account** (the accounts here): for torrent streams an add-on gives without debrid (just the torrent), Nuvio asks your debrid service which ones are already cached there. Cached ones show as instant with the service's mark ("1080p TB Instant", RD for Real-Debrid, PM for Premiumize); uncached ones are left out while [Resolve playable links](setting:debrid_enable_title) is on. When you play one, Nuvio adds it to your account and plays the direct link (for a season pack, the right episode's file).
So with Nuvio's account you can use simple torrent add-ons without putting your key into each of them. AllDebrid and Debrid-Link work only through add-ons that take their key, not as Nuvio's own account.

[Cloud library](setting:debrid_cloud_library) shows what's already in your TorBox or Premiumize account in Library › Cloud (see the library guide). You can also customize how debrid streams are formatted (**Debrid Stream Templates** with live preview) from your phone via Settings › Account › [Set Up From Phone (QR)](setting:settings_phone_setup_title).

## P2P BitTorrent
Plays raw torrents (Torrentio, TPB+ and similar add-ons without debrid) directly on the Apple TV, without a server or debrid.

![Settings › Integrations › P2P BitTorrent › P2P Torrent Streaming](images/integrations-p2p-bittorrent-p2p-torrent-streaming.jpg)

- [P2P Torrent Streaming](setting:tvos_settings_p2p_enabled_title): turns it on.
- [Hide Swarm Stats](setting:tvos_settings_p2p_hide_stats_title): hides the peer and seed counts and speeds while buffering and playing.
- [Cache Storage Limit](setting:tvos_settings_p2p_cache_limit_title) (2–40 GB): storage for buffered torrent pieces. [Clear Torrent Cache](setting:tvos_settings_p2p_clear_cache_title) deletes them.

Torrents can also be downloaded to watch later: hold Select on the source and choose **Download**. Through debrid the download goes on with Nuvio closed; over P2P it runs while Nuvio is open, and while the Apple TV sleeps it comes in parts (see the guide Downloads and recordings).

## Problems
- **Torrent streams don't start**: without debrid, turn on P2P Torrent Streaming; a torrent with few seeds may be slow or never start.
- **"Cached Only"** hides uncached torrents: see Playback › Source Filters & Sorting.
- P2P shares pieces with other people while you watch; debrid doesn't.
- **A debrid stream won't start**: the torrent isn't on the service's servers yet; pick an instant one, or wait while the service downloads it.
- **The service rejects the key**: link the account again (Real-Debrid QR, TorBox browser link, Premiumize key).
- **Streams of an add-on with its own debrid key behave differently**: those links come from the add-on, not from Nuvio's account; fix the key in the add-on's configuration.
