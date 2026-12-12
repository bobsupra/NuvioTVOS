# Debrid services and P2P torrents

Where: Settings › Integrations › Debrid and P2P BitTorrent.

## Debrid
A debrid service (Real-Debrid, TorBox, Premiumize) downloads torrents on its servers and gives a direct link, so torrent streams start fast without sharing anything from your Apple TV. Most stream add-ons and AIOStreams also take a debrid key in their own configuration; the accounts here are Nuvio's own.
- [Real-Debrid](setting:tvos_settings_real_debrid): scan the QR code and approve on real-debrid.com.
- [TorBox](setting:tvos_settings_torbox): link the account in the browser.
- [Premiumize](setting:tvos_settings_premiumize): enter the API key.
- [Cloud library](setting:debrid_cloud_library) (on): browse and play files already in your connected accounts.
- [Resolve playable links](setting:debrid_enable_title) (on): asks a connected service for a playable link when a result needs one; this may add the item to that service.
- [Resolve with](setting:debrid_resolve_with) (with more than one account): which account resolves links.

## P2P BitTorrent
Plays raw torrents (Torrentio, TPB+ and similar add-ons without debrid) directly on the Apple TV, without a server or debrid.
- [P2P Torrent Streaming](setting:tvos_settings_p2p_enabled_title): turns it on.
- [Hide Swarm Stats](setting:tvos_settings_p2p_hide_stats_title): hides the peer and seed counts and speeds while buffering and playing.
- [Cache Storage Limit](setting:tvos_settings_p2p_cache_limit_title) (2–40 GB): storage for buffered torrent pieces. [Clear Torrent Cache](setting:tvos_settings_p2p_clear_cache_title) deletes them.

## Problems
- **Torrent streams don't start**: without debrid, turn on P2P Torrent Streaming; a torrent with few seeds may be slow or never start.
- **"Cached Only"** hides uncached torrents: see Playback › Source Filters & Sorting.
- P2P shares pieces with other people while you watch; debrid doesn't.
