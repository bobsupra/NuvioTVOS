# Using the player

What you can do while something plays: the remote, the panels, subtitles, audio, picture, gestures and diagnostics. The player's default settings (engine, skip, Up Next, buttons) are in Settings › Playback (see the playback guide); subtitle defaults in the subtitles guide.

## The remote
With the controls hidden:
- **Click or tap left / right**: jump back / forward. **Hold left / right**: rewind / fast-forward.
- **Click Up**, or swipe up or down: shows the controls. Swipe down opens InSight instead when InSight is on.
- **Select**, **Play/Pause**: pause and play.
- Tap in the middle (or at the top or bottom): a quick look at where you are, for 4 seconds, without opening the controls.
With **Gestures** on, more gestures do more (see below).

## Controls and panels
The control bar has the timeline (with "Ends at" the time it ends), and buttons for **Subtitles**, **Audio**, **Playback Speed** and **Playback Engine**, plus, depending on what plays:
- **Episodes** (series): the season's episodes; choose one to play it. With Shuffle on, episodes play in random order ("None repeats until every episode has played"); **Turn Off Shuffle** goes back to order.
- **Sources**: the same stream list as before playback, to switch to another stream. Playback continues from the same position.
- **Next Episode** near the end (Up Next, with Auto-Play when it's on in Settings › Playback; "Auto-Play cancelled" if you stop it).
- Live TV: **Previous Channel**, **Next Channel**, **Live Channels**, **Multiview** (see the Live TV guide).
- Skip buttons for intros, recaps, endings, previews of the next episode, credits and post-credits scenes when Nuvio knows them (Plex markers, IntroDB, the file's chapters, the sound of the song, or pictures of a movie's end; see the guide Themeprint: Openings, Endings and Credits).

## InSight (swipe down)

![Settings › Playback › InSight Sections › Enable InSight](images/playback-insight-sections-insight-sections-enable-insight.jpg)

With [Enable InSight](setting:tvos_settings_enable_insight) on (Settings › Playback › InSight Sections), a swipe down during playback opens the InSight panel instead of the controls. Its tabs (turn them off or reorder them in InSight Sections):
- **Scene**: who and what is on screen now: the actors (choose one for their movies and series) and the song playing (**Open in Music**).
- **Chapters**: the file's chapters, with the opening and ending marked; choose one to jump there.
- **AutoSubSync**: **Sync Now** compares an add-on subtitle's timing with the subtitles inside the video (MKV or MP4) and switches to a synced copy; **Sync by Audio** listens to the speech and follows it (AetherEngine only, with optional automatic fallback and alternative testing; it can also hear Japanese, Korean and other speech, see Sync by Non-English Audio in the subtitles guide). Shows what was heard, the delay found and the result.
- **Info**: details about what's playing.
- **Up Next**: the next episode, **Play Next Episode** or **Not Yet**.
- **Watch Party**: the room, when you're in one.

## Picture in Picture

![Settings › Playback › Player Buttons](images/playback-player-buttons.jpg)

With the **Picture in Picture** button on (Settings › Playback › **Player Buttons**), the video keeps playing in a small window while you browse.

## When it ends

![Settings › Playback › Playback Behavior › Auto-Play Next Episode](images/playback-playback-behavior-auto-play-next-episode.jpg)

- A series: **Next Episode** with a countdown when [Auto-Play Next Episode](setting:tvos_settings_auto_play_next_episode) is on (Settings › Playback); "Not Yet" or Back cancels it ("Auto-Play cancelled").
- A movie or a series' last episode: with [Post-Play Recommendations](setting:tvos_settings_post_play_recommendations) on, "Recommended for You" / "Because you watched …" with a trailer preview, and **Play**, **Details**, **Select Stream Manually** or **Close**.

## The player's settings
Tabs: **Titles**, **Subtitles**, **Audio**, **Speed**, **Picture**, **Gestures**, and **Options**.

### Titles
For a disc image (ISO, Blu-ray folder): the disc's titles, to pick the main film or an extra.

### Subtitles
- Tracks: **Built-In** (in the file), **External Subtitles** and add-on subtitles ("Fetching add-on subtitles…"), **AI Subtitle Translation** and generated subtitles when they're set up.
- **Secondary Subtitle**: a second language at the same time, with its own position.
- **Delay**: move the subtitles earlier or later.
- **AutoSubSync**: times an add-on subtitle to the video ("In sync", "Not synced", **Sync Subtitle**).

![Settings › Subtitle Style › Position › Vertical Position](images/subtitle-style-position-vertical-position.jpg)

- Style: **Font Size**, [Vertical Position](setting:tvos_settings_vertical_position), [Font](setting:subtitle_font) (including **Your Fonts**, uploaded ones), [Bold](setting:subtitle_bold), **Position** (Top or Bottom), [Text Opacity](setting:subtitle_style_text_opacity), [Outline](setting:subtitle_outline), [Outline Thickness](setting:subtitle_outline_width), [Background](setting:subtitle_background), [Background Opacity](setting:subtitle_background_opacity), [Text Color](setting:subtitle_style_text_color), [Background Color](setting:subtitle_background_color).
- Presets: **Save as Preset** keeps a style; rename or delete it later. Presets are shared with Settings › Subtitles.

### Audio
- The file's audio tracks.
- **Audio Adjustments**: **Enhance Dialogue** (your profile keeps the level you pick), **Loudness Target** (Night Listening −20 LUFS, Quiet Source Boost −16 LUFS, Cinema / Standard −24 LUFS), **Reduce Loud Sounds**, **Audio Delay** (−3 to +3 s), **Persist between sessions**, **Remember per audio device** (saves separate delays for HDMI TV, AVR, AirPlay, and AirPods/Bluetooth and switches automatically when the output route changes), **Amplification** (PCM, 0 to 10 dB; not with Aether), **Audio Output**. Volume itself: Siri Remote ± or hold the TV button.
- **Secondary Audio** (Audio from Another Source…): plays the audio track of another stream of the same title, automatically synced with the video you're watching. Use it for a dub or a commentary that only another release has. **Re-sync Secondary Audio Here**, **Change Secondary Audio Source…**, **Remove Secondary Audio**.

### Speed
Playback speed.

### Picture
How the video fills the screen: **Fit** (whole frame, black bars), **Auto Crop** (zooms past black bars painted into the video), **Fill** (crops the edges), **Zoom** (a little, to reduce black bars), **Stretch**.

### Playback Engine

![Settings › Playback › Player & Audio/Video › Player Engine](images/playback-player-audio-video-player-engine.jpg)

**AetherEngine** ("Native & hardware decode", with Dolby Vision and HDR, and the only one with Audio and Video Processing) or **MPVKit** ("Compatibility player") for a file the first one plays badly. The default is [Player Engine](setting:tvos_settings_player_engine) in Settings › Playback (Auto tries AetherEngine and falls back to MPVKit once).

### Gestures
Extra Siri Remote touchpad gestures for the player, off until you turn them on here (per profile). The ready-made ones keep clear of what the player already does:
- Long swipe right / left: **Next chapter** / **Previous chapter**.
- Swipe and back right: **Skip intro / outro**. Swipe and back left: **Jump −30 s**.
- Swipe and back up: **Subtitles on / off**. Swipe and back down: **Next audio track**.
- Touch and hold in the middle: **Open chapters**.
- Circle clockwise: **Next episode**.
**Expert mode** lets you change them, give other actions (Jump +30 s, Play / pause, Playback speed…) a gesture, draw your own shapes ("Draw a shape on the touchpad three times, the same way each time") and tune the **Sensitivity**. **Gesture overview** shows every gesture and what it does now. With the controls hidden, a gesture with an action replaces what the player would do; with the controls shown, it does it on top.

### Options
[Show loading status](setting:playback_show_loading_status), **Seeking Preview**, **Playback Debug Overlay**, and **Export diagnostics**: scan the QR code with a phone on the same network to download a report of recent playback events, with credentials and tokens removed. Send it with a bug report.

## Problems
- **A file won't play or stutters**: switch to the other engine in Playback Engine (MPVKit), or another stream (Sources). For Plex, the Convert stream.
- **Black bars**: Picture › Auto Crop or Zoom.
- **Subtitles out of sync**: **Delay**, or AutoSubSync for add-on subtitles.
- **Dialogue too quiet, effects too loud**: Enhance Dialogue, a Loudness Target, or Reduce Loud Sounds.
- **A gesture does something unexpected**: turn Gestures off, or check Gesture overview to see what it's bound to.
- **Asked for logs**: Options › Export diagnostics.
