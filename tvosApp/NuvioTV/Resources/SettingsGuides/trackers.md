# Trackers: Trakt, Simkl, MDBList, WeTrakr

Where: Settings › Integrations. A tracker keeps your watch history, progress and lists in an online service. Nuvio can send what you watch to several at once (scrobbling) and take Continue Watching, the library and recommendations from one of them. Each profile connects its own accounts.

## Continue Watching & Scrobbling

![Settings › Integrations › Continue Watching & Scrobbling › Continue Watching Source](images/integrations-continue-watching-scrobbling-continue-watching-source.jpg)

- [Continue Watching Source](setting:trakt_continue_watching_source_title) (Nuvio Sync or a connected tracker): which service drives Resume and Continue Watching on Home.
- [Nuvio Sync](setting:tvos_settings_nuvio_sync_scrobble): when another source is chosen, also keep saving progress and watched episodes in Nuvio's own sync.
- [Trakt Scrobble](setting:tvos_settings_trakt_scrobble;group=tvos_settings_watch_progress_title), [Simkl Scrobble](setting:tvos_settings_simkl_scrobble;group=tvos_settings_watch_progress_title), [MDBList Scrobble](setting:tvos_settings_mdblist_scrobble;group=tvos_settings_watch_progress_title), [WeTrakr Scrobble](setting:tvos_settings_wetrakr_scrobble;group=tvos_settings_watch_progress_title): send playback progress and watched updates to that service (each needs the account connected).
- [Library Source](setting:trakt_library_source_dialog_title;group=tvos_settings_watch_progress_title): which library the "+" on a title saves to, and which library you see (Nuvio Library or a tracker's lists).

![Settings › Integrations › Watch Progress › WeTrakr Scrobble](images/integrations-continue-watching-scrobbling-wetrakr-scrobble.jpg)

## Trakt

![Settings › Integrations › Trakt › Trakt Client ID](images/integrations-trakt-trakt-client-id.jpg)

1. Create an API app at trakt.tv/oauth/applications and enter [Trakt Client ID](setting:tvos_settings_trakt_client_id) (and [Trakt Redirect URI](setting:tvos_settings_trakt_redirect_uri) exactly as registered; [Trakt Client Secret (optional)](setting:tvos_settings_trakt_client_secret_optional) only for older apps, new ones use PKCE without a secret). These sync with your Nuvio account.
2. [Connect with Trakt](setting:tvos_settings_connect_with_trakt): scan the QR code or enter the code at trakt.tv/activate.

![Settings › Integrations › Trakt › Watch Stats › Sync Now](images/integrations-trakt-watch-stats-sync-now.jpg)

3. **Trakt Settings** opens the account page: Account (**Username**, **Auth Protocol**, **Token Status**), Watch Stats ([Sync Now](setting:tvos_settings_sync_now;group=tvos_settings_watch_stats;leaf=traktManage) refreshes progress, account and stats), Account Login ([Disconnect](setting:debrid_disconnect;group=account_login;leaf=traktManage)).
Trakt Features:
- [Scrobble Playback](setting:tvos_settings_trakt_scrobble): playback progress and watched updates to Trakt.
- [Library Source](setting:trakt_library_source_dialog_title), **Watch Progress**: use Trakt's lists and progress in Nuvio.
- [Comments](setting:trakt_comments_dialog_title) (on or off): Trakt reviews on details pages.
- [More Like This](setting:tmdb_more_like_this_title): where details pages take recommendations from (Trakt or TMDB).
- [Continue Watching Window](setting:trakt_continue_watching_window) (14, 30, 60, 90, 180, 365 days or all): how far back Trakt activity appears in Continue Watching.

## Simkl

![Settings › Integrations › Simkl › Simkl Client ID](images/integrations-simkl-simkl-client-id.jpg)

1. Create an API app at simkl.com/settings/developer with the **Simkl Redirect URI** shown, and enter [Simkl Client ID](setting:tvos_settings_simkl_client_id_title) (syncs with your Nuvio account). The ID alone, without connecting, already adds air times to the calendar (see the calendar guide).

![Settings › Integrations › Simkl › Watch Stats › Sync Now](images/integrations-simkl-watch-stats-sync-now.jpg)

2. Connect with the QR code and PIN at simkl.com/pin. **Simkl Account** opens the account page: Account (**Username**, **Plan**, **Account ID**, **Auth Protocol**, **V1 Client ID** for accounts connected the old way), Watch Stats ([Sync Now](setting:tvos_settings_sync_now;group=tvos_settings_watch_stats;leaf=simklManage)), Account Login ([Disconnect](setting:debrid_disconnect;group=account_login;leaf=simklManage), and [Upgrade to OAuth 2.0](setting:tvos_settings_simkl_upgrade_oauth2) to reconnect an old-style connection with the QR flow).
Simkl Features: [Scrobble Playback](setting:tvos_settings_simkl_scrobble), [Library Source](setting:trakt_library_source_dialog_title) (Plan to Watch as your library), **Watch Progress**, [More Like This](setting:settings_tmdb_module_more_like_this), [Plan to Watch on Home](setting:tvos_settings_simkl_plan_to_watch_home) (off; Plan to Watch movies and series as Home rows).
Transfers (copy, nothing is deleted in Simkl): Transfer Watch History ([Transfer to Simkl](setting:tvos_settings_simkl_transfer_to_simkl)), Transfer Library ([Transfer to Simkl Plan to Watch](setting:tvos_settings_simkl_transfer_to_plan_to_watch)), Transfer Continue Watching ([Transfer Progress to Simkl](setting:tvos_settings_simkl_transfer_progress_to_simkl), unfinished positions); each from Nuvio Sync/Nuvio Library or a connected Trakt account.

## MDBList (Watch Progress & Scrobble)

![Settings › Integrations › MDBList › Watch Stats › Sync Now](images/integrations-mdblist-watch-stats-sync-now.jpg)

Connect the account, then **MDBList Account** opens it: Account (**Username**, **Display Name**, **Account ID**, **Auth Protocol**), Watch Stats ([Sync Now](setting:tvos_settings_sync_now;group=tvos_settings_watch_stats;leaf=mdbManage)), Account Login ([Disconnect](setting:debrid_disconnect;group=account_login;leaf=mdbManage)). MDBList Features: [Scrobble Playback](setting:tvos_settings_mdblist_scrobble), [Library Source](setting:trakt_library_source_dialog_title) (MDBList collection and watchlist), **Watch Progress**. MDBList ratings and badges are set separately (see the metadata guide).

## WeTrakr
**WeTrakr Client ID (Optional)**: leave it blank to use Nuvio's built-in key, or enter your own app key. Connect at the **WeTrakr Activation URL** shown.

**WeTrakr Account** opens the account page with Username, Display Name, Plan, Account ID and Auth Protocol.

![Settings › Integrations › WeTrakr › WeTrakr Account](images/integrations-wetrakr-account.jpg)

![Settings › Integrations › WeTrakr › Watch Stats › Sync Now](images/integrations-wetrakr-watch-stats-sync-now.jpg)

[Sync Now](setting:tvos_settings_sync_now;group=tvos_settings_watch_stats;leaf=wetrakrManage) refreshes account and watch statistics.

![Settings › Integrations › WeTrakr › WeTrakr Features › WeTrakr Scrobble](images/integrations-wetrakr-wetrakr-features-scrobble-playback.jpg)

- [WeTrakr Scrobble](setting:tvos_settings_wetrakr_scrobble) sends playback updates to WeTrakr when another service handles watch progress.

![Settings › Integrations › WeTrakr › WeTrakr Features › Library Source](images/integrations-wetrakr-wetrakr-features-library-source.jpg)

- [Library Source](setting:trakt_library_source_dialog_title) uses WeTrakr tracking lists as the library.

![Settings › Integrations › WeTrakr › WeTrakr Features › Watch Progress](images/integrations-wetrakr-wetrakr-features-watch-progress.jpg)

- **Watch Progress** uses WeTrakr for resume and Continue Watching.

![Settings › Integrations › WeTrakr › Account Login › Disconnect](images/integrations-wetrakr-account-login-disconnect.jpg)

[Disconnect](setting:debrid_disconnect;group=account_login;leaf=wetrakrManage) disconnects the account.

## Tracking Add-ons

![Settings › Integrations › Tracking Add-ons › Manage Tracking Add-ons](images/integrations-tracking-add-ons-manage-tracking-add-ons.jpg)

**Manage Tracking Add-ons**: Stremio add-ons that can follow what you watch for a tracking service (they declare it in their manifest). Turning one on shares your playback and library activity with it. For add-ons that declare playback tracking and are turned on, you can also enable [Playback Heartbeat](setting:tvos_settings_tracking_addon_playback_heartbeat) (off by default, per add-on) to resend the current playing or paused state every 30 seconds so external trackers such as ReelSignal can recover after restarting. Heartbeats stop automatically when playback ends, the player is dismissed, the app enters the background (unless Picture in Picture is active), or the add-on is disabled. The page also lists Couldn't check (add-ons whose manifest couldn't be read; select one to check again).

## Problems
- **Continue Watching shows nothing from Trakt**: Continue Watching Source must be Trakt, the account connected, and the Continue Watching Window long enough; then Sync Now.
- **Login stuck on "Waiting for approval"**: finish approving on the service's website, or resume the login from the same row.
- **"Enter your Trakt Client ID first"**: the Client ID from your Trakt API app is required before connecting.
