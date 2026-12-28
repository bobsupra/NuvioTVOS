# Usenet in Nuvio

Nuvio plays Usenet (NZB) releases directly on the Apple TV with your own Usenet provider. No download program, no debrid service and no server of your own are needed. Where: Settings › Integrations › Usenet.

## How Usenet works: two halves
Every Usenet setup has two separate parts, set in different places:

| | What it is | Examples | Where it is set in Nuvio |
|---|---|---|---|
| **Provider** (NNTP server) | The paid server the video is downloaded from, article by article | Eweka, Newshosting, Frugal Usenet, Easynews, UsenetExpress | Settings › Integrations › Usenet › [Add Server](setting:usenet_add_server) (or the NNTP service in AIOStreams) |
| **Indexer** | A search site that finds releases and gives out NZB files (a list of the articles that make a release) | NZBGeek, altHUB, DrunkenSlug, NinjaCentral, DogNZB | In whatever searches: the Usenet Direct plugin's settings, or a Newznab add-on in AIOStreams |

![Settings › Integrations › Usenet › Add Server](images/integrations-usenet-add-server.jpg)

An indexer alone plays nothing, and a provider alone finds nothing: you need both. **Usenet Direct is an indexer search** (it finds NZBs); the **provider** is always entered in Settings › Integrations › Usenet › [Add Server](setting:usenet_add_server) (or in AIOStreams' NNTP service). Providers on the same backbone share the same storage; a second provider on a different backbone helps when articles are missing on the first.

## Three ways to get Usenet streams
| | Search runs on | NZB downloaded by | Video downloaded by | Keys stored |
|---|---|---|---|---|
| **Usenet Direct plugin** (see the usenet-direct guide) | Your Apple TV | Your Apple TV | Your Apple TV | On the Apple TV |
| **AIOStreams built into Nuvio** with Newznab add-ons and the NNTP service (see the aiostreams guide) | Your Apple TV | Your Apple TV | Your Apple TV | On the Apple TV |
| **A hosted add-on or a public AIOStreams instance** | Their server | Their server or your Apple TV | Your Apple TV | On their server |

The first two run entirely on the Apple TV. Both work well; which one is a matter of taste: Usenet Direct is quicker to set up and has CZ/SK sorting and Titulky.com marks, AIOStreams has more indexers, filters, sorting and a formatter, and puts Usenet together with debrid and torrents in one list.

## Why running it on the Apple TV is better (one address)
Everything an indexer and a provider see comes from **one address: your home internet connection**.
- **Search and NZB download from the same address.** Some indexers treat a search from one address and the NZB download (grab) from another as a breach of their rules and send a warning or block the account. With a public AIOStreams or a public Newznab add-on, the search comes from a server in a data centre, the grab from your home: that is the mismatch. Users who got a warning got it with a public instance. AIOStreams inside Nuvio and the Usenet Direct plugin search, grab and download from your home address only, as a normal Usenet download program at home would.
- **No shared server address.** A public instance sends the searches of thousands of users from one data-centre address. Indexers rate-limit such addresses, put them behind Cloudflare checks or block data-centre ranges outright. Your home address carries only your own requests.
- **Your own limits only.** Per-address limits (for example the Titulky.com API's 30 requests a minute) and an indexer's API limits are used by you alone.
- **Keys stay home.** Your indexer API keys and provider password are stored on the Apple TV (and in your Nuvio account only if you turn on Save to Nuvio Account). With a hosted service they are part of the add-on's link or configuration on someone else's server.
- **Nothing to host or pay for**, and nothing stops working when a public instance goes down or blocks Usenet.
Always check your indexer's rules: some forbid streaming tools whatever the address.

## What you need first
- An account with a Usenet provider: its server address, port, your username and password, and how many connections your plan allows.
- An account (API key) with at least one Usenet indexer, for Usenet Direct or AIOStreams. Free tiers have small daily limits (API hits and NZB downloads); see Limits below.

## Steps: add your provider

![Settings › Integrations › Usenet › Add Server](images/integrations-usenet-add-server.jpg)

1. Settings › Integrations › Usenet › [Add Server](setting:usenet_add_server).

![Settings › Integrations › Usenet › Edit Server › Connection › Name](images/integrations-edit-server-connection-name-3.jpg)

2. Connection: [Name](setting:smb_display_name;group=smb_connection;page=;editor=usenet_edit_server), [Host](setting:smb_host;group=smb_connection;page=;editor=usenet_edit_server) (e.g. news.eweka.nl), [SSL / TLS](setting:usenet_ssl) (on; encrypted, port 563 by default), [Port](setting:smb_port;group=smb_connection;page=;editor=usenet_edit_server) (blank for the default: 563 with SSL, 119 without).
3. Authentication: [Username](setting:smb_username;group=smb_authentication;page=;editor=usenet_edit_server) and [Password](setting:smb_password;group=smb_authentication;page=;editor=usenet_edit_server) (stored on this Apple TV).
4. [Connections](setting:usenet_connections) (up to 100, at most what your plan allows): a good start is one per 10 Mbit/s of your internet line: 20 for 200 Mbit/s, 50 for 500 Mbit/s. More only helps until the line is full.
5. [Priority](setting:usenet_priority): 1 is asked first. Servers with the same priority share the downloading; a lower one is a backup for articles the others lack (a block account). [Use This Server](setting:usenet_enabled) turns a server on or off.
6. Run [Tune](setting:usenet_tune) on the server's row (below).
7. Add something that searches: the Usenet Direct plugin ([Usenet Direct](setting:usenet_direct_title) on the same page installs it) or AIOStreams with Newznab add-ons and the NNTP service.
8. Open a movie or an episode: Usenet streams are in the stream list. Select one to play.

## Tune

![Settings › Integrations › Usenet › Tune (on a server's row)](images/integrations-tune.jpg)

[Tune](setting:usenet_tune) (on a server's row) finds how many connections your plan accepts, then measures which port and how many connections download fastest, with a public test file. It takes a minute or two and uses data; **Apply** saves the result.

## Servers from an add-on

![Settings › Integrations › Usenet › Always Use My Servers](images/integrations-usenet-always-use-my-servers.jpg)

An add-on can send its own servers with each stream (AIOStreams' NNTP service does: the servers entered there, with their connection count, 5 by default). Nuvio then uses the add-on's servers first and yours as the fallback; the same server (host and username) is used once, with the add-on's settings. [Always Use My Servers](setting:usenet_prefer_own_title) ignores the add-on's servers and uses only yours, with your connections, priorities and Tune result. Turn it on when the same provider is in AIOStreams and in Nuvio.

## Settings (Settings › Integrations › Usenet › [More Settings](setting:usenet_more_settings))

![Settings › Integrations › Usenet › Performance Profile](images/integrations-usenet-performance-profile.jpg)

- [Performance Profile](setting:usenet_profile_title) (default Balanced; Low Memory 32 MB, Balanced 64 MB, High Throughput 128 MB): memory for buffered articles and how far ahead to read.
- [Read Ahead on Disk](setting:usenet_disk_read_ahead_title) (on): downloads ahead of playback into the Apple TV's cache, so skipping forward doesn't wait and a slow line builds a buffer; kept until playback ends. Off: memory only.
- [Disk Read-Ahead Size](setting:usenet_disk_read_ahead_size_title) (default 1 GB; 512 MB, 1, 2, 4, 8 GB or Custom): 2 GB is about 6 minutes of a 1080p Blu-ray remux. [Custom Size (GB)](setting:usenet_disk_read_ahead_custom_title): 0.25 to 64 GB. It grows only while more than 1 GB of the Apple TV is free (**Free on This Apple TV** shows how much).
- [Speed Limit](setting:usenet_speed_limit_title) (default no limit; 200, 100, 50 or 25 Mbit/s): caps downloads while playing so buffering doesn't fill your line. 1080p needs about 5–10 Mbit/s, a 4K remux up to 80.
- [Requests per Connection](setting:usenet_pipeline_title) (default 1; 2 or 4): asks each connection for several articles at once. Helps with few connections or a distant server.
- [Check Availability on Usenet](setting:usenet_auto_check_title) (default Off; first 3, 5, 10 or All): when the stream list opens, those Usenet streams are checked on your servers and each card shows the result. Each check downloads the NZB, which counts against the indexer's download limit.
- [Played Releases First](setting:usenet_played_first_title): releases that played on your servers lately come first among their add-on's streams; incomplete ones always go last.
- [Automatic Usenet Fallback](setting:usenet_auto_fallback_title) (off): when an NZB fails during preparation or playback, tries up to 5 following Usenet sources in displayed order.
- [Always Use My Servers](setting:usenet_prefer_own_title): see Servers from an add-on.
- [Save to Nuvio Account](setting:usenet_sync_title): keeps the servers and their passwords in this profile of the Nuvio account, so a reinstall or another Apple TV gets them back. Turning it off removes them from the account.

## What plays
- Plain video files (mkv, mp4, avi, ts, m2ts), also split into .001, .002…
- Stored (uncompressed) RAR sets, RAR4 and RAR5, also with obfuscated (random) names.
- Stored 7z archives, also in volumes.
- Password-protected RAR and 7z when the NZB carries the password.
- Blu-ray and DVD disc images (.iso, .img) and Blu-ray folders (BDMV): they play as a disc, with the main title, chapters and track languages. For an episode, a disc plays only when its name is that episode.
- Subtitle files posted with the video (.srt, .ass, .ssa, .vtt, .sub) are offered in the player with the stream's subtitles.
- Releases can also be downloaded to watch later: hold Select on the source and choose **Download**. It runs while Nuvio is open; while the Apple TV sleeps it comes in parts (see the guide Downloads and recordings).

Not playable: zip archives, files compressed inside their archive, and passworded releases whose NZB has no password. Pick another release.

## Starting time
A Usenet stream starts in a few seconds; a big release (a 30–60 GB remux) can take 15–20 seconds. Before playing, Nuvio downloads the NZB from the indexer, reads the release's first articles to find the video (inside RAR or 7z volumes, or behind random names), and the player then reads the file's start and end (its index) before the first picture. Ways to make it quicker:

![Settings › Integrations › Usenet › Tune (on a server's row)](images/integrations-tune.jpg)

- Run [Tune](setting:usenet_tune), and use as many connections as the plan allows.
- [Requests per Connection](setting:usenet_pipeline_title) 2 or 4 when the server is far away.
- Choose a smaller release (a WEB-DL instead of a remux) when you don't need the remux.
- The second start of the same release is quicker: Nuvio keeps used NZBs for 14 days and remembers where the player read.
- While an episode plays, Nuvio already gets a Usenet stream of the next episode ready (NZB, file and release check), so the next episode starts at once.
- Connections to the first server open while the stream list is shown.
Once it plays, a remux needs no more than the line gives: with Read Ahead on Disk on, it buffers ahead.

## Limits of indexers
- Indexers count **API hits** (searches) and **grabs** (NZB downloads) per day. Free tiers allow few of each.

![Settings › Integrations › Usenet › Check Availability on Usenet](images/integrations-usenet-check-availability-on-usenet.jpg)

- A search is a hit, playing a stream is a grab, and [Check Availability on Usenet](setting:usenet_auto_check_title) is one grab per checked stream. With a free tier keep it Off or at 3.
- When an indexer refuses an NZB with "too many requests" (HTTP 429), Nuvio doesn't ask it again until the time it gives (5 minutes, at most a day).
- Limits reset at a time each indexer sets (often midnight UTC).

## Problems
- **"Add a Usenet server in Settings → Usenet"**: no provider is set and the add-on sent none. Add your provider (Usenet Direct never sends one).
- **"Your Usenet server rejected the login"**: check the username and password, and that the plan is active.
- **"Couldn't download the NZB (HTTP …)"**: the indexer refused the NZB: a used-up daily limit (429), a wrong API key (401/403) or a removed release (404).
- **"The release is incomplete on your Usenet servers"** or **"Parts of this release are missing"**: the release was taken down on your provider's backbone. Pick another stream (another indexer's copy may be complete), add a provider on a different backbone, or turn on Check Availability on Usenet so incomplete ones are marked.
- **"packed in an archive that can't be streamed"** or **"compressed inside its archive"**: that release can't be streamed. Pick another one.
- **"The release is password protected"** / **"The password in the NZB doesn't open this release"**: the NZB has no password, or a wrong one. Pick another release.
- **"The episode wasn't found in this pack"**: a season pack without that episode's file. Pick another stream.
- **No Usenet streams at all**: the plugin or the AIOStreams add-ons have no valid indexer key, or the indexer's daily limit is used up; Verify in the plugin settings tells which.
- **Buffering**: run Tune, use more connections (within your plan), keep Read Ahead on Disk on, or pick a smaller file. The Playback Debug Overlay (Settings › Advanced) shows the Usenet speed: if it doesn't rise with more connections, go back down.
- **Servers gone after a reinstall**: turn on Save to Nuvio Account (before the reinstall) so they come back with the account.
