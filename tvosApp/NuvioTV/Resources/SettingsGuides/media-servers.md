# Media servers: SMB, Jellyfin, Emby, Plex

Where: Settings › Integrations. Play your own files from a NAS, a computer or a media server, with their libraries as rows on Home.

## SMB (NAS or computer shares)
1. [Add Server](setting:smb_add_server) (in the SMB group).
2. Connection: [Name](setting:smb_display_name;group=smb_connection;page=;editor=smb_edit_server) (shown in Settings and on Home), [Host](setting:smb_host;group=smb_connection;page=;editor=smb_edit_server) (e.g. 192.168.1.10 or nas.local), [Port](setting:smb_port;group=smb_connection;page=;editor=smb_edit_server) (blank for 445).
3. Authentication: [Sign-in Method](setting:smb_auth_mode;group=smb_authentication;page=;editor=smb_edit_server) (anonymous, guest, or user and password), [Username](setting:smb_username;group=smb_authentication;page=;editor=smb_edit_server), [Password](setting:smb_password;group=smb_authentication;page=;editor=smb_edit_server) (stored on this Apple TV), [Domain (optional)](setting:smb_domain).
4. Scan: [Max Folder Depth](setting:smb_max_depth) (1–12): how deep Nuvio looks into folders.
5. Choose the shares to scan; Nuvio matches the files to titles (matched titles and episodes, unmatched files are reported).
Each server in the list can be edited, connected or disconnected, and tested (**Test**).

## Jellyfin and Emby
1. **Add Server** in the Jellyfin or Emby group.
2. Connection: **Name**, **Server URL** (e.g. http://192.168.1.10:8096).
3. Authentication: [Sign-in Method](setting:smb_auth_mode;group=smb_authentication;page=;editor=jellyfin_edit_server;focus=jellyfin_group_title); an [API Key](setting:jellyfin_api_key;group=smb_authentication;page=;editor=jellyfin_edit_server;focus=jellyfin_group_title) (Jellyfin: Dashboard › API Keys) avoids typing a password with the remote, or [Username](setting:smb_username;group=smb_authentication;page=;editor=jellyfin_edit_server;focus=jellyfin_group_title) and [Password](setting:smb_password;group=smb_authentication;page=;editor=jellyfin_edit_server;focus=jellyfin_group_title).
4. Library Sync: **Sync Automatically** refreshes the libraries when Nuvio starts and when you come back to it. Choose the libraries to sync.

## Plex
1. [Sign In with Plex](setting:plex_sign_in): link this Apple TV at plex.tv/link with the code shown.
2. [Plex Home User](setting:plex_home_user): watch as another member of your Plex Home, with their own progress (PIN if they have one).
3. [Refresh Servers](setting:plex_refresh_servers): find your servers again. [Show on Home](setting:plex_show_on_home) (on): your Plex libraries as rows on Home; Plex streams and Continue Watching keep working when it's off.
4. [Sign In Again](setting:plex_sign_in_again) appears when Plex stops accepting the sign-in; your servers and libraries are kept. [Sign Out](setting:plex_sign_out) removes the Plex servers and their titles from this profile.
Resume positions stay in sync with other Plex apps.

## Problems
- **SMB server not found**: use the IP address instead of the name, and check the share allows guest or your user.
- **Jellyfin/Emby login is slow to type**: use an API key.
- **New files don't show**: sync the library again (Jellyfin/Emby Sync Automatically, Plex Refresh Servers, SMB scan).
