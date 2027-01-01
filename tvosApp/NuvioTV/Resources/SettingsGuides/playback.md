# Player and playback

Where: Settings › Playback. The player, what happens around playback (next episode, trailers, skipping), seek previews and the player's buttons. Stream choice and sorting are in the streams guide; audio and subtitle languages in the subtitles guide; audio and video processing in its own guide.

## Player & Audio/Video

![Settings › Playback › Player & Audio/Video › Player Engine](images/playback-player-audio-video-player-engine.jpg)

- [Player Engine](setting:tvos_settings_player_engine) (default Auto; choices Auto, AetherEngine, MPVKit): Auto plays with AetherEngine and falls back to MPVKit once if a file won't play. Force one when a file plays badly in the other. Audio and video processing works only with AetherEngine.
- [External Player](setting:tvos_settings_external_player) (default Nuvio (Built-in); choices Infuse, Native Player, nPlayer, Outplayer, SenPlayer, VidHub, VLC): hands streams to another installed player app. Native Player needs version 1.1.3 or later.
- [Use External Player For](setting:tvos_settings_external_player_scope) (default All Content; choices All Content, Movies Only, Series Only): which titles go to the External Player. Everything else, Live TV included, plays in Nuvio's built-in player. **Play with** on a single stream still opens the player you pick.
- [Forward Subtitles Externally](setting:tvos_settings_forward_subtitles_externally) (on): sends your preferred add-on subtitles to Infuse or VLC with the stream.
- [Frame Rate Matching](setting:tvos_settings_frame_rate_matching) (default Always; choices Off, On start/stop, Always): switches the TV's refresh rate to the video's. Apple TV's own Settings › Video and Audio › Match Content › Match Frame Rate must be on too.
- [Buffer Profile](setting:tvos_settings_buffer_profile) (default Auto; choices Auto, Conservative, Medium, Large, Max, Ultra): how much of the stream is kept ahead. AetherEngine stores stream segments on disk, MPVKit caches packets on disk. Larger helps unstable connections and big files.
- **Audio & Video Processing**: opens the processing settings (see the audio and video processing guide).
- [Generated Subtitles (English)](setting:tvos_settings_generated_subtitles) (off): on-device English speech-to-text subtitles for English audio when the file has no English dialogue track (AetherEngine only; ~230 MB–630 MB download on first use). Choose Standard (110M) or High Accuracy (Ultra) in [Generated Subtitles Model](setting:tvos_settings_generated_subtitles_model) (saved per device).

## Playback Behavior

![Settings › Playback › Playback Behavior › Auto-Play Next Episode](images/playback-playback-behavior-auto-play-next-episode.jpg)

- [Auto-Play Next Episode](setting:tvos_settings_auto_play_next_episode) (on): plays the next episode when one ends; the Next Episode prompt can cancel it.
- [Still Watching Prompt](setting:tvos_settings_still_watching_prompt) (off): pauses after 3 consecutive auto-played episodes with a 60-second countdown asking whether to continue watching or exit.
- [Post-Play Recommendations](setting:tvos_settings_post_play_recommendations) (on): at the end of a movie or series, recommendations with trailer previews and quick play.
- [Show current time](setting:player_show_current_time) (on): the Apple TV's clock in the player while paused.
- [Show estimated finish time](setting:player_show_finish_time) (on): when the video will end, in the controls.
- [Show downloads while paused](setting:player_show_downloads) (on): the progress of running downloads in the corner of the player while paused.
- [Show loading status](setting:playback_show_loading_status) (on): step-by-step progress while the player starts.
- [Show parental guide](setting:player_show_parental_guide): content advisories (violence, profanity, nudity, alcohol & drugs) when playback starts, from IMDb's parental guide.
- [Shuffle for all series](setting:details_shuffle_all_series) (off): the Shuffle button normally shows only on shows with stand-alone episodes (sitcoms); on shows it on every series.

## Chapters & Skip

![Settings › Playback › Chapters & Skip › Opening & Ending on the Timeline](images/playback-chapters-skip-opening-ending-on-the-timeline.jpg)

- [Opening & Ending on the Timeline](setting:tvos_settings_timeline_segments) (off): colors the opening and ending on the timeline. [Opening Color](setting:tvos_settings_timeline_opening_color) and [Ending Color](setting:tvos_settings_timeline_ending_color): their colors (also their badges in Chapters).
- Automatic skipping (all off): [Intro / Opening](setting:auto_skip_intro), [Recap](setting:auto_skip_recap), [Outro / Ending](setting:auto_skip_outro), [End Credits](setting:auto_skip_movie_credits) (keeps post-credits scenes). They skip only where Nuvio knows the segment; without that data nothing is skipped.
- [Themeprint](setting:tvos_settings_themeprint): one window for everything Nuvio finds by itself, with the reasons and the switches. See the guide Themeprint: Openings, Endings and Credits.
  - [Openings and Endings by Sound](setting:tvos_settings_opening_by_sound) (on): finds the opening and the ending by their music when nobody has marked them.
  - [Look Through the Whole File](setting:tvos_settings_opening_ahead) (off): finds them sooner, by reading a few seconds of sound here and there in the file over a second connection.
  - [Credits and Scenes Between Them by Picture](setting:tvos_settings_credits_by_picture) (on): finds a movie's closing credits by looking at its end, and the scenes between and after them. It works the Apple TV harder for a few minutes and never starts when memory is short.
  - [Look Right After the Start](setting:tvos_settings_credits_ahead) (off): finds them half a minute after the start. Off, Nuvio looks only when about 25 minutes of the movie are left.
  - Sharing sends what your Apple TV found to a public database on GitHub, so others can skip right away. Nothing is sent before Nuvio has shown you this window once; from then on it's on, without an account, unless you choose Don't Share. Please leave it on.

### How Nuvio Knows the Opening and the Credits
The Skip button, automatic skipping, the colors on the timeline and "skip intro" or "skip credits" by voice all use the same times: Plex's markers, the file's chapters, IntroDB, the sound of the song itself, and pictures of a movie's end. Which one goes first, how the sound is recognized and how to share what your Apple TV found are in the guide Themeprint: Openings, Endings and Credits.

## Trailers & Previews

![Settings › Playback › Trailers & Previews › Autoplay Trailers](images/playback-trailers-previews-autoplay-trailers.jpg)

- [Autoplay Trailers](setting:tvos_settings_autoplay_trailers) (on): previews start after the focus settles on a card. [Trailer Delay](setting:tvos_settings_trailer_delay) (default 7 s, 0–15).
- [Background Trailers](setting:tvos_settings_background_trailers) (on): trailers in the background of details pages.
- [Focus Preview Sound](setting:tvos_settings_focus_preview_sound) (off): sound for focused-card trailers. [Detail Trailer Sound](setting:tvos_settings_detail_trailer_sound): sound for details, post-play and the Grid hero trailers.
- [Trailer Source](setting:tvos_settings_trailer_source) (default Auto; also Trailerio only, add-on trailers only, YouTube only): Auto prefers trailers the add-ons give, then Trailerio, IMDb or YouTube by language.
- [Trailer Language](setting:tvos_settings_trailer_language) (default Auto; App Language or a language): independent of the TMDB language. Auto uses English when TMDB trailers are off.

## Seeking Previews

![Settings › Playback › Seeking Previews › Seeking Preview](images/playback-seeking-previews-seeking-preview.jpg)

- [Seeking Preview](setting:tvos_settings_seeking_preview) (on): thumbnails while scrubbing.
- [Previews Beyond the Buffer](setting:tvos_settings_seeking_preview_beyond_buffer) (off): also loads thumbnails from the server during playback over a second connection while the buffer is healthy. Off: only while paused.
- [Use Seekr](setting:tvos_settings_seekr_enabled) (off) with [Seekr API Key](setting:tvos_settings_seekr_api_key): ready-made thumbnails for movies and series from seekr.tv (key from seekr.tv/join).

## Player Buttons

![Settings › Playback › Player Buttons › Transport Controls › Reset](images/playback-player-buttons-transport-controls-reset.jpg)

Where: Playback › Player Buttons (Manage), Transport Controls. Turn on or off and order the buttons in the player: PiP, Episodes, Sources, Subtitles, Audio, Speed and Engine Switch. [Reset](setting:action_reset;group=tvos_settings_player_transport_controls) restores the default.

## InSight

![Settings › Playback › InSight Sections › Enable InSight](images/playback-insight-sections-insight-sections-enable-insight.jpg)

Where: Playback › InSight Sections (Manage). The InSight panel opens during playback with tabs: Chapters, AutoSubSync, Info, Scene (what's on screen), Up Next, Watch Party. [Enable InSight](setting:tvos_settings_enable_insight) allows the panel; the tabs can be turned off and reordered. [Reset](setting:action_reset;group=tvos_settings_insight_sections) restores the default order and turns InSight on.

## Problems
- **A file won't play or stutters**: try the other Player Engine, a larger Buffer Profile, or another stream. 4K AV1 can be heavy for older Apple TVs (see Prefer Hardware Decoded Streams in the streams guide).
- **The TV doesn't switch frame rate**: turn on Match Content › Match Frame Rate in the Apple TV's settings and keep Frame Rate Matching on.
- **Thumbnails missing while playing**: previews load from the buffer; turn on Previews Beyond the Buffer, or pause to load them.
