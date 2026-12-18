# Media servers: SMB, Jellyfin, Emby, Plex

Where: Settings › Integrations. Play your own files from a NAS, a computer or a media server. Their titles show up in two places:
- **On Home**, as rows of their own (SMB titles as Local titles, Jellyfin, Emby and Plex libraries under their names).
- **In the stream list** of the same movie or episode, as a group of its own (**Local (SMB)**, **Jellyfin**, **Emby**, **Plex**) next to your add-ons' streams. So a title you own plays from your server even when you open it from a catalog, search or Continue Watching.

Everything here is per profile: each profile adds its own servers.

## SMB (NAS or computer shares)
For a NAS, a Windows PC or a Mac sharing folders on your network.

![Settings › Integrations › SMB › Add Server](images/integrations-smb-add-server.jpg)

1. [Add Server](setting:smb_add_server) (in the SMB group).

![Settings › Integrations › SMB › Edit Server › Connection › Name](images/integrations-edit-server-connection-name.jpg)

2. Connection: [Name](setting:smb_display_name;group=smb_connection;page=;editor=smb_edit_server) (shown in Settings and on Home), [Host](setting:smb_host;group=smb_connection;page=;editor=smb_edit_server) (e.g. 192.168.1.10 or nas.local), [Port](setting:smb_port;group=smb_connection;page=;editor=smb_edit_server) (blank for 445).
3. Authentication: [Sign-in Method](setting:smb_auth_mode;group=smb_authentication;page=;editor=smb_edit_server) (Anonymous, Guest, or Sign In with a user), [Username](setting:smb_username;group=smb_authentication;page=;editor=smb_edit_server), [Password](setting:smb_password;group=smb_authentication;page=;editor=smb_edit_server) (stored on this Apple TV), [Domain (optional)](setting:smb_domain).
4. [Max Folder Depth](setting:smb_max_depth) (1–12): how many folders deep the scan looks.
5. **Connect**, then choose the **Shares** to scan and **Start Scan**.

The scan reports **Matched Titles**, **Matched Episodes**, **Unmatched** files and **Skipped** ones. Each server can be edited, connected or disconnected and scanned again (**Scan**).

![Settings › Integrations › SMB › Test](images/integrations-smb-test.jpg)

[Test](setting:smb_test) checks whether the share can be reached. A successful check shows, for example, "Reachable · 12 ms".

![Settings › Integrations › SMB › Disconnect](images/integrations-smb-disconnect.jpg)

[Disconnect](setting:smb_disconnect) closes the connection to the server.

### How SMB files are matched
There's no media server to ask, so Nuvio reads the file names and looks each title up (Cinemeta, like search), then fills in the details from TMDB. Name your files the usual way:
- Movies: `Movie Name (2019).mkv` or `Movie.Name.2019.1080p.mkv`.
- Series: `Show Name S01E05.mkv`, in any folder layout (`Show Name/Season 1/…` works).
- Video files only: mkv, mp4, m4v, avi, mov, ts, m2ts, wmv, webm, iso. Files under 50 MB (samples, trailers) are skipped.
- A file whose name can't be read or matched confidently is listed as unmatched instead of being attached to the wrong title. Rename it and scan again.

## Jellyfin

![Settings › Integrations › Jellyfin › Add Server](images/integrations-jellyfin-add-server.jpg)

1. [Add Server](setting:jellyfin_add_server;group=jellyfin_group_title) in the Jellyfin group.

![Settings › Integrations › Jellyfin › Edit Server › Connection › Name](images/integrations-edit-server-connection-name-2.jpg)

2. Connection: [Name](setting:smb_display_name;group=smb_connection;page=;editor=jellyfin_edit_server;focus=jellyfin_group_title), [Server URL](setting:jellyfin_server_url;group=smb_connection;page=;editor=jellyfin_edit_server;focus=jellyfin_group_title) (e.g. http://192.168.1.10:8096).
3. Authentication: [Sign-in Method](setting:smb_auth_mode;group=smb_authentication;page=;editor=jellyfin_edit_server;focus=jellyfin_group_title): an [API Key](setting:jellyfin_api_key;group=smb_authentication;page=;editor=jellyfin_edit_server;focus=jellyfin_group_title) (Jellyfin Dashboard › API Keys) avoids typing a password with the remote, or [Username](setting:smb_username;group=smb_authentication;page=;editor=jellyfin_edit_server;focus=jellyfin_group_title) and [Password](setting:smb_password;group=smb_authentication;page=;editor=jellyfin_edit_server;focus=jellyfin_group_title).
4. Library Sync: choose the **Libraries** to sync and **Start Sync**. [Sync Automatically](setting:jellyfin_sync_automatically;group=jellyfin_sync_group_title;page=;editor=jellyfin_edit_server;focus=jellyfin_group_title) refreshes them when Nuvio starts and when you come back to it after a few hours.
5. [Show on Home](setting:jellyfin_show_on_home;group=jellyfin_group_title) (on): your Jellyfin and Emby libraries as rows on Home. One switch covers both, and their streams keep working when it's off.

Titles are matched by the IMDb and TMDB ids Jellyfin's own metadata gives them, so they join the same titles from your add-ons. Files play directly from the server (no conversion), so the Apple TV's player must handle the file itself, which it does for nearly everything.

## Emby

![Settings › Integrations › Emby › Add Server](images/integrations-emby-add-server.jpg)

The same as Jellyfin, in its own **Emby** group: [Add Server](setting:jellyfin_add_server;group=emby_group_title), the server's URL, and your Emby username and password or an API key. [Show on Home](setting:jellyfin_show_on_home;group=emby_group_title) (on) is shared with Jellyfin and toggles both servers' Home rows. Emby titles show on Home and in the stream list as Emby.

Jellyfin and Emby are read-only: Nuvio plays their files, but doesn't send your progress or watched state back to the server. Your progress is kept by Nuvio (and your trackers) as for any other stream.

## Plex

![Settings › Integrations › Plex › Sign In with Plex](images/integrations-plex-sign-in-with-plex.jpg)

1. [Sign In with Plex](setting:plex_sign_in): scan the QR code with your phone, or open plex.tv/link on any device, sign in (Google and Apple accounts work) and enter the code shown. **New Code** if it expired.
2. Nuvio finds the servers of your account, including ones **Shared with you**. Choose the libraries to sync (**Movies**, **TV Shows**).
![Settings › Integrations › Plex › Plex Home User](images/integrations-plex-plex-home-user.jpg)
3. [Plex Home User](setting:plex_home_user): watch as another member of your Plex Home, with their own access and progress. A protected user needs their **PIN** first. Switching re-syncs the libraries for that user.

![Settings › Integrations › Plex › Show on Home](images/integrations-plex-show-on-home.jpg)
4. [Show on Home](setting:plex_show_on_home) (on): your Plex libraries as rows on Home. Plex streams and Continue Watching keep working when it's off.

5. [Personal Collections](setting:plex_collections_title): add your Plex collections as rows on Home, rename them and set their order (also from each server's row).

![Settings › Integrations › Plex › Refresh Servers](images/integrations-plex-refresh-servers.jpg)
6. [Refresh Servers](setting:plex_refresh_servers): find servers added to your account since you signed in.

![Settings › Integrations › Plex › Sign In Again](images/integrations-plex-sign-in-again.jpg)
7. [Sign In Again](setting:plex_sign_in_again) appears when Plex stops accepting this Apple TV's sign-in; your servers and libraries are kept.

![Settings › Integrations › Plex › Sign Out](images/integrations-plex-sign-out.jpg)
8. [Sign Out](setting:plex_sign_out) removes the Plex servers and their titles from this profile.

### What Plex adds
- **Streams with Plex's own description**: each version as a headline (Plex · 4K Dolby Vision), then video, audio and subtitle tracks, size, bitrate, container and server, as Plex's apps show them.
- **Convert**: last in the Plex group, "Convert on server (1080p)" lets the server transcode the file. Use it only when the file itself won't play.
- **Resume in sync**: Plex's saved position is where playback starts, so a title started in another Plex app (or Infuse) continues here, and Nuvio reports play, pause, seek and stop back to Plex.
- **Continue Watching**: what Plex has in progress shows on Home's Continue Watching, one card per title. A card Plex added goes away when Plex no longer has the title in progress (finished, or not played for 16 weeks).
- **Watched state**: Plex's watched episodes show as watched in Nuvio, and marking something watched or unwatched in Nuvio tells Plex. It's kept apart from Nuvio's own history, so it never creates Trakt or Nuvio Sync history by itself.
- **Skip Intro and Skip Ending from Plex's markers**: Plex detects intros and credits in the exact file, so its markers win over IntroDB's or the chapters' segments of the same kind. Recaps and post-credits scenes still come from the other sources.

### Large libraries
A library too large to sync shows **Too large to sync** / **Found per Title**: it isn't copied to the Apple TV. When you open a title's streams, Nuvio asks the server for that title by name and keeps the results whose IMDb or TMDB id matches (or name and year when there's no id). Plex streams from it may appear a moment after the rest.

### Syncing
Plex syncs when Nuvio comes back to the foreground (at most every 15 minutes) and, when it's more than 5 minutes old, as a stream list opens. Libraries that couldn't sync keep the titles from their last sync (**Not Synced**).

## Only your libraries on Home
Home starts with your add-ons' catalog rows (Popular, Featured and so on) next to your server's rows. To see only what's on your servers:

1. Turn off [Show Add-on Catalogs](setting:home_addon_catalogs_visible) in Settings › Layout & Discovery › Home Catalogs.
2. Home keeps Continue Watching, Upcoming, Today, your SMB, Jellyfin, Emby and Plex rows, Live TV and your collections. With the hero on, it picks its titles from those rows.

Your add-ons stay installed: Search, Details and the stream list use them as before. Turn the switch back on and the catalog rows return in the order you had.

## Away from home
The Apple TV reaches the server over the network you give it. For SMB and Jellyfin/Emby that's normally your home network (an IP address or a .local name). For a server elsewhere, use an address that works from the Apple TV (a public URL, or a VPN on your router). Plex tries every address the server publishes; "No address for this server answered" means none of them was reachable.

## Problems
- **SMB server not found**: use the IP address instead of the name, check the port (445), and that the share allows Guest or your user. On a Mac, turn on File Sharing and the user's SMB access.

![Settings › Integrations › SMB › Edit Server › Scan › Max Folder Depth](images/integrations-edit-server-scan-max-folder-depth.jpg)

- **SMB files missing after a scan**: look at **Unmatched** and **Skipped**: rename unmatched files (title, year, S01E01), raise [Max Folder Depth](setting:smb_max_depth) for deep folder trees. Files under 50 MB are skipped on purpose.
- **Jellyfin/Emby login is slow to type**: use an API key.
- **"Invalid API key or credentials"**: create a new API key, or check the user's password. **"The Jellyfin server is limiting requests"**: wait the minutes it says.
- **New files don't show**: sync again: Jellyfin/Emby **Start Sync**, Plex [Refresh Servers](setting:plex_refresh_servers) or reopen Nuvio, SMB **Scan**.
- **A Jellyfin/Emby title shows on Home but not in a stream list**: its server metadata has no IMDb or TMDB id. Identify it on the server, then sync.
- **A Plex file won't play**: pick the **Convert** stream of the same title.
- **Plex Home user switch fails**: "That PIN isn't right for this user", or Plex didn't switch: enter the PIN before choosing the user.
- **Plex "Sign-in Expired"**: [Sign In Again](setting:plex_sign_in_again); nothing is lost.
