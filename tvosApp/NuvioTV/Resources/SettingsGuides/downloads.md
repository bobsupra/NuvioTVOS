# Downloads and recordings

Where: Downloads in the navigation (Settings › Appearance › Sidebar › [Downloads](setting:nav_downloads), on by default). Movies, episodes and TV programs saved on the Apple TV, to watch later without waiting for a source.

tvOS does the downloading, not Nuvio. So a download goes on when you close Nuvio, open another app or put the Apple TV to sleep. **Usenet and torrents over P2P are the exception:** tvOS can't fetch those, so Nuvio does it itself, at full speed only while it is open (below).

**Not a place to keep things for years:** tvOS may delete the files by itself when the Apple TV runs out of space and Nuvio is closed. What should stay, save to a NAS (below).

## Download a movie or an episode
1. Open the title and its list of sources.
2. **Hold** Select on a source.
3. Choose **Download**, or **Download to NAS** when you have set one up. The line above them says how it goes while the Apple TV sleeps:
   - **Goes on in sleep, saved to the Apple TV or NAS**: direct links and torrents from debrid. You can put the Apple TV to sleep right away.
   - **Downloads in parts while the Apple TV sleeps**: Usenet and P2P. Better leave Nuvio open (below).

![A source's menu with Download and Download to NAS](images/downloads-menu.jpg)

Each episode is downloaded on its own; there's no button for a whole season. The file is saved as it is, with the audio tracks and subtitles inside it.

### What can be downloaded
| Source | Download | With Nuvio closed or the Apple TV asleep |
|---|---|---|
| Direct links from add-ons and plugins, also those of an add-on with its own debrid key | Yes | Goes on |
| Sources from the built-in AIOStreams | Yes | Goes on when a real link is behind them, otherwise only while Nuvio is open |
| Torrents your debrid service has ready (Real-Debrid, Premiumize or TorBox set up in Nuvio) | Yes | Goes on |
| Torrents over P2P, with P2P turned on in Nuvio | Yes | **In parts** (below) |
| Usenet | Yes | **In parts** (below) |
| HLS playlists (.m3u8) | No | |

With both debrid and P2P set up, a torrent comes from debrid, and over P2P only when the service doesn't have it ready.

When a source can't be downloaded, its menu says why, such as **No Download: HLS** or **No Download: Torrent (needs debrid or P2P)**. How to set up either is in the guide Debrid services and P2P torrents.

### Usenet and P2P: best with Nuvio open
The menu of such a source says **Downloads in parts while the Apple TV sleeps**, and in Downloads it has the label **In parts while asleep**.

![A Usenet source's menu: Downloads in parts while the Apple TV sleeps](images/downloads-in-app.jpg)

| Nuvio and the Apple TV | What the download does |
|---|---|
| Nuvio is open | Runs at full speed. You can look around in Nuvio or play something meanwhile. |
| Nuvio is closed, or the Apple TV sleeps | Runs **in parts**: it stops, tvOS wakes Nuvio from time to time for a moment, and another part comes. |
| You open Nuvio again | **Goes on from the same place**, there's nothing to press. |

**How big the parts are:** tvOS decides when it wakes Nuvio and for how long, and nobody can set it. In a test on an Apple TV 4K it was twice in 45 minutes, for about a minute each time. How much comes in such a minute depends on your line and provider: about 1.5 GB at 25 MB/s, about 120 MB at 2 MB/s.

- **For tonight:** leave Nuvio open until the download is done.
- **For tomorrow:** start it, put the Apple TV to sleep and look in the morning. It may be done, or only further on.
- P2P gets less out of such a moment: it has to connect to people first.
- Leave Nuvio with the TV button. If you swipe it away in the app switcher, tvOS may not wake it until you open it again.
- tvOS Settings › General › Background App Refresh has to be on.
- When you need it done while the Apple TV sleeps, pick a direct link or a torrent your debrid service has ready. Those go on all the time.

Also good to know:
- Only the video is saved. Subtitle files posted beside a Usenet release are not.
- P2P shares pieces with other people while it downloads, as it does while you watch.
- One Usenet download and one P2P download run at a time. The others wait for their turn.
- While you play something from Usenet, Usenet downloads wait, so the film has all the connections of your account. The same goes for P2P.
- The Apple TV may fall asleep in the middle of a long download: see tvOS Settings › General › Sleep After.

## The Downloads screen
![Downloads: the buttons at the top and what the rows show, numbered as in the table](images/downloads.jpg)

| Number | What it is |
|---|---|
| 1. NAS | Where downloads can be saved besides the Apple TV. |
| 2. Speed Limit | How fast downloads may be, all of them together (below). |
| 3. Show progress in the corner | Turns the progress at the top right on or off, in all of Nuvio. |
| 4. Progress | What is running now: how many, how far and how fast. |
| 5. Circle with a dot | A TV program that is being recorded. |
| 6. Clock | A TV program that will be recorded later. |
| 7. Arrow down | A download on its way. The label **In parts while asleep** marks Usenet and P2P. |
| 8. Play | It's here. **NAS** in the line below the name means the file is on the NAS. |

- Select a finished download to play it. Your position is kept, as with any other title.
- Select one on its way to **Pause** it or to **Stop and Delete** it. **Resume** goes on from the same place when the server allows it.
- **Hold** Select on any row for all its choices, such as **Save to NAS** and **Delete Download**.
- The line under Downloads says how much is downloaded, running downloads included, and how much space is free.

All profiles on the Apple TV share one list.

### In a title's sources
![A downloaded title: the Downloads filter and the menu of the saved file](images/downloads-title.jpg)

A title you have downloaded gets a **Downloads** filter in its list of sources (1), with the file **On this Apple TV** or on the NAS. Select it to play, or hold Select for its menu (2).

### Limit the speed
Select **Speed Limit** at the top of Downloads and pick from 20 to 1 MB/s, or **No Limit**. Use it when a download takes the whole line and streaming or other devices at home suffer.

![Downloads: the speed limit's choices](images/downloads-limit.jpg)

- The limit is for all downloads together: two running at 10 MB/s get 5 MB/s each.
- It applies at once, also to downloads on their way, and stays in force with Nuvio closed. For Usenet at night pick **No Limit**, so that the short moments are used.
- 1 MB/s is 8 Mbit/s, the unit internet providers use.
- P2P, recordings and what is sent to a NAS aren't limited. To slow a P2P download down, pause it.

## The progress in the corner
![The progress in the corner with its menu open](images/downloads-corner.jpg)

Press Up from the first row on Home, or from the buttons on a title's page, until the progress turns white. Select opens its menu: **Pause**, **Stop and Delete**, **Open Downloads**. With several downloads there is **Pause All**, and a menu for each. Back leaves the corner.

With the [Top Navigation Bar](setting:settings_top_navigation) on, Up from Home goes to the bar; the progress is to the right of it.

In the player the progress shows only while the video is paused, below the clock. Turn it off in Settings › Playback › Playback Behavior › [Show downloads while paused](setting:player_show_downloads).

![Settings › Playback › Playback Behavior › Show downloads while paused](images/playback-playback-behavior-show-downloads-while-paused.jpg)

## Save to a NAS
Downloads can go to a NAS or a computer at home over **WebDAV**. A shared folder over SMB (Samba) isn't enough: tvOS can only send files on by itself, with Nuvio closed, over web addresses.

1. Turn on WebDAV on the NAS and make a folder for the files. On a Synology it's the package WebDAV Server, usually port 5005.
2. In Nuvio, open **Downloads** and select **NAS** at the top.
3. Fill in the **Folder Address** (address, port and a folder that exists), and the **Username** and **Password** of the NAS.
4. Select **Check and Save**. Nuvio checks that it can write there, and says what is wrong when it can't.

![Save Downloads to a NAS: the folder's address, name and password](images/downloads-nas.jpg)

- **Name**: what the menus call it, such as "Download to Synology". Empty means NAS.
- **Delete From the Apple TV Afterwards**: deletes the copy on the Apple TV, only once the NAS has the whole file.
- A file always comes to the Apple TV first and is then sent on, so there has to be room for it. The sending may start a minute or more after the download ends.
- Nothing on the NAS is overwritten: a second file of the same name gets "(2)".
- **Remove from List** leaves the file on the NAS.
- An http:// address sends the password unencrypted. Use it only in your home network. An https:// address needs a trusted certificate.

## Record TV programs (IPTV)
Needs [Live TV](setting:nav_live_tv) with a TV guide (see the guide Live TV). Nuvio can be closed and the Apple TV can sleep while it records.

### Record what is on, or something later
1. Open **Live TV** › **TV guide**.
2. Go to a program, now or later, and **hold** Select.
3. Choose **Record**, or **Record to NAS**.

![The TV guide with Record and Record to NAS on a later program](images/downloads-record.jpg)

Selecting a later program without holding opens its card, which has **Record** too.

A red dot marks the programs that are being recorded or will be. In Downloads they have the purple label **IPTV**.

![Red dots on a program being recorded and on one planned for later](images/downloads-record-marks.jpg)

**To cancel or stop:** hold Select on the program again. **Don't Record** cancels one that hasn't begun. **Stop Recording** ends one that has, and keeps what is recorded.

### How it's recorded
- **Channel with catch-up** (a small clock beside its name): when the provider offers the program as one file, Nuvio downloads it from the archive about 5 minutes after it ends. That's the more reliable way: nothing is missing, even if you choose Record in the middle. A program that is already over can be saved this way too.
- **Channel without catch-up**: recorded live, from 1 minute before the start to 2 minutes after the end. A program that is on already is recorded from now on, without its beginning.

### Limits
- **Channels sent as HLS** (.m3u8) can't be recorded. Xtream Codes channels usually can.
- **Stalker portals and add-on channels** can be recorded only while the program is on, because their links work only for a short time.
- **The provider's limit of connections**: a recording takes one. If your account allows only one, you can't watch another channel meanwhile, and watching may stop the recording.
- **A program that is moved** in the TV guide isn't followed: the recording keeps the original time.
- **Space**: an HD channel takes about 3.6 GB an hour. Nuvio refuses a recording that wouldn't fit.
- **If the connection drops**, Nuvio joins the parts; what was sent meanwhile is missing.

## By voice
In English, from anywhere in Nuvio: "open downloads", "pause downloads", "resume downloads", "cancel downloads", "download Shrek". See the guide Voice Commands.

## On the Phone
With [Phone Remote](setting:phone_remote) on, the phone shows how far the downloads are and can pause, resume, cancel or delete them. See the guide Phone Remote.

## Problems
- **No Download in the menu, or a gray "No Download"**: that source can't be downloaded; see the table above. Pick another one.
- **"The server refused the link"** or **"The link did not return a video file"**: the link is no longer valid. Open the title and download it again.
- **"Your debrid service doesn't have this torrent ready"**: pick another source. Downloads work only with torrents the service already has.
- **A Usenet or P2P download stands still**: with Nuvio open, one of each kind runs at a time, and the line below its name says what it waits for. While the Apple TV sleeps it comes in parts, with long breaks between them.
- **"Nobody is sharing this torrent now"**: nothing came for 10 minutes. Pick a source with more people sharing it.
- **"Not enough free space on the Apple TV"**: delete something in Downloads. Downloads on their way and planned recordings count too.
- **"Deleted by the Apple TV to free up space"**: tvOS needed the room. Download it again, or save it to a NAS next time.
- **Downloads stopped after closing Nuvio**: leave Nuvio with the TV button. Swiping it away in the app switcher can end its downloads. Open Nuvio and choose **Try again**.
- **"WebDAV isn't turned on at this address"** or **"The folder isn't on the NAS"**: check the port and the folder in the NAS's own settings.
- **"The NAS wants another kind of sign-in"**: allow Basic authentication for WebDAV on the NAS.
- **"Nothing came from the channel"** or **"The provider refused it"**: often too many connections at once. Stop playing the provider's channels elsewhere.
- **The Downloads section is gone**: turn on [Downloads](setting:nav_downloads) in Settings › Appearance › Sidebar. While something is downloading, the corner opens it too.

![Settings › Appearance › Sidebar › Downloads](images/appearance-sidebar-downloads.jpg)
