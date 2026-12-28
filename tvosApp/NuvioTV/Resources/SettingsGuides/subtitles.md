# Subtitles and audio languages

Languages: Settings › Playback › Audio & Subtitle Languages and AutoSubSync. Look: Settings › Subtitle Style. Translation with AI: see the AI guide.

## Audio & Subtitle Languages

![Settings › Playback › Audio & Subtitle Languages › Preferred Audio](images/playback-audio-subtitle-languages-preferred-audio.jpg)

- [Preferred Audio](setting:tvos_playback_preferred_audio): the audio language picked by default (System follows the Apple TV).
- [Preferred Secondary Audio](setting:tvos_playback_preferred_secondary_audio): the language preferred when choosing a second source. [Prioritize Audio Language in Secondary Sources](setting:tvos_playback_prioritize_secondary_audio_language) (on): sources in that language go first instead of sorting by video quality first.
- [Preferred Subtitle](setting:tvos_playback_preferred_subtitle): any number of languages, in order of priority. The first one found is turned on.
- [Forced Subtitles](setting:tvos_playback_forced_subtitles) (on): uses forced subtitles (signs, foreign dialogue) when a matching track exists.
- [Prefer External Subtitles](setting:tvos_playback_prefer_external_subtitles) (off): add-on subtitles before the file's own when both are in your language.
- [Preferred Subtitle Format](setting:tvos_playback_preferred_subtitle_format) (default Auto; Text, SRT, ASS, VTT, PGS): which format to take when several tracks match; falls back if it isn't there.
- [ASS/SSA Override](setting:tvos_settings_ass_ssa_override) (default Off; Strip, Scale, Force): Off keeps the subtitle's own styling and positions (anime signs). Strip turns dialogue into the app's style; Scale keeps the layout and adjusts size; Force applies the app's style everywhere.
- [Generated Subtitles (English)](setting:tvos_settings_generated_subtitles) (off): on-device English speech-to-text subtitles for English audio when no English dialogue track exists (AetherEngine only; ~230 MB–630 MB model download on first use).
- [Generated Subtitles Model](setting:tvos_settings_generated_subtitles_model) (default Standard (110M); choices Standard (110M), High Accuracy (Ultra)): Standard (~230 MB) is fastest and uses less memory; High Accuracy (Ultra, ~630 MB) reduces misheard words on Apple TV 4K. Saved per device.
- [Secondary Subtitle Position](setting:tvos_settings_secondary_subtitle_position) (default Auto; Top, Above Primary, Bottom, Stacked Above Primary): where a second subtitle track shows when two are on. Auto puts it at the bottom when the first is ASS signs and songs, and at the top when it's dialogue.

## AutoSubSync
Lines add-on subtitles up with the timing of the subtitles inside the video (MKV and MP4). Only the subtitle being played is checked; it switches to the synced copy within seconds, and a different intro or a cut scene gets a shift of its own. Works with debrid, Usenet and media servers.

![Settings › Playback › AutoSubSync › Use AutoSubSync](images/playback-autosubsync-use-autosubsync.jpg)

- [Use AutoSubSync](setting:tvos_settings_subtitle_autosync) (off).
- [AutoSubSync Tolerance](setting:tvos_settings_subtitle_autosync_tolerance) (0, 100, 200, 300 or 500 ms): corrections this small or smaller are ignored.
- [Sync by Audio Fallback](setting:tvos_settings_subtitle_autosync_audio_fallback) (off, AetherEngine only): when AutoSubSync has no reference or can't find a match, listens to speech automatically and tests same-language alternatives.
- [Sync by Non-English Audio](setting:tvos_settings_subtitle_autosync_cohere_speech) (off, AetherEngine only): **Sync by Audio** also hears the speech itself in Japanese, Korean, Chinese and 10 more languages. See Sync by Non-English Audio below.
- The original timing stays available in the player's subtitle settings; the InSight panel has an AutoSubSync tab.

## Sync by Non-English Audio
Where: Settings › Playback › AutoSubSync. **Sync by Audio** goes by when somebody speaks, which is usually right to about 0.3 s. With [Sync by Non-English Audio](setting:tvos_settings_subtitle_autosync_cohere_speech) on, it also hears where each line begins and ends, and gets closer, usually to 0.1–0.2 s. It helps most with anime and foreign films and series that have no subtitles inside the video to compare with.

![Settings › Playback › AutoSubSync › Sync by Non-English Audio](images/playback-autosubsync-sync-by-non-english-audio.jpg)

- **Audio it hears**: Arabic, Chinese, Dutch, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish and Vietnamese. It was tried on Japanese, Korean, Chinese, French, Spanish and German. English audio uses the Generated Subtitles model; other languages use the High Accuracy (Ultra) model if it knows them and is downloaded, or the voice only. Sync by Audio never runs two speech models together.
- **Subtitles**: in any language. Only the timing is compared; nothing is translated and no subtitles are made from the speech.
- **Everything runs on the Apple TV** and no audio leaves it.

Nuvio picks what hears the speech by itself; there is nothing to choose:

| What | Apple Speech | Cohere Nano |
| --- | --- | --- |
| Used | first, whenever the Apple TV has it | when Apple Speech is missing, doesn't know the language, can't be downloaded or keeps failing |
| Needs | tvOS 26 and an Apple TV that supports it | nothing more, but see the memory below |
| Languages | Chinese, French, German, Italian, Japanese, Korean, Portuguese, Spanish | all 13 |
| Download | by tvOS, one language at a time, about 10 s when measured | ~510 MB, once for all languages |

Both download the first time such audio is synced; until then the voice is used. An Apple TV 4K (3rd generation) keeps one Apple language per app, so changing to audio in another language downloads that one. Turning the setting off deletes Cohere Nano and lets Apple's language go.

Use it:
1. Turn [Sync by Non-English Audio](setting:tvos_settings_subtitle_autosync_cohere_speech) on.
2. Play a video with such audio and turn on an add-on subtitle.
3. In the player open InSight › AutoSubSync and select **Sync by Audio**. With Sync by Audio Fallback on, it starts by itself when AutoSubSync finds no match.
4. Keep watching. The voice may move the subtitle first; the speech then sets it exactly, usually after one to five minutes, depending on how much is said.

The tab shows **Apple Speech** or **Cohere Nano** with the language next to Engine, how many words were heard, and **Matched** when it is done. The model is then let go at once. If nothing matches in 10 minutes of audio (a subtitle for another cut or episode, very little speech), it is let go too and the voice goes on alone.

### Memory and older Apple TVs
Measured during playback on an Apple TV 4K (3rd generation, tvOS 27.3), the only Apple TV it was measured on:

| What | Apple Speech | Cohere Nano |
| --- | --- | --- |
| Memory while it listens | about 220 MB outside Nuvio, only while it works | about 240 MB of Nuvio's, at times over 400 MB |
| Lowest free memory for Nuvio while listening | 906 MB | 467 MB |
| Memory after a match or 10 minutes | nothing to give back | given back within a second |
| Half a minute of audio | about 2 s of work | about 3 s of work, 6 s at most |
| First match in the same Japanese episode | 2 min 2 s, +0.12 s | 2 min 14 s, +0.14 s |

The lowest free memory also depends on the video and on what else runs. tvOS gives one app about 2.1 GB at most.

- **Older Apple TVs**: Apple Speech was only tried on the 3rd generation. Older ones most likely lack it and use Cohere Nano. Apple TV 4K (1st and 2nd generation) have 3 GB of memory instead of 4 GB and Apple TV HD has 2 GB, with slower chips, and it wasn't tested on them. Matching can take longer, playback may stutter, or there may not be enough memory to use it at all. If that happens, turn the setting off; Sync by Audio still works by voice.
- **Not enough memory**: Cohere Nano loads only when Nuvio has at least 750 MB free. Either one is let go when less than 250 MB is left or tvOS warns about memory. The tab then shows **Low memory, voice only** and the subtitle is still timed by voice. This makes a crash much less likely, but can't rule it out.
- **To free memory**: close and reopen Nuvio, stop AIOStreams running on the Apple TV if you use it, then start **Sync by Audio** again.

## Subtitle Style
Where: Settings › Subtitle Style. The look of text subtitles. ASS subtitles keep their own styling unless ASS/SSA Override changes it.

![Settings › Subtitle Style › Text › Font](images/subtitle-style-text-font.jpg)

- Text: [Font](setting:subtitle_font) (default System; Rounded, Serif, Monospaced, Trebuchet MS, Helvetica Neue, Futura, Avenir Next, Georgia, Menlo, Courier New, and your custom fonts), [Text Size](setting:tvos_settings_text_size) (default 100 %, 5–220 %), [Bold](setting:subtitle_bold) (off), [Letter Spacing](setting:tvos_settings_letter_spacing) (default 0, −8 to 40), [Text Color](setting:subtitle_style_text_color) (default white), [Text Opacity](setting:subtitle_style_text_opacity) (default 100 %, 20–100 %).
- Position: [Screen Position](setting:subtitle_position) (Bottom or Top), [Vertical Position](setting:tvos_settings_vertical_position) (default 20; higher moves captions away from the edge), [Horizontal Margin](setting:tvos_settings_horizontal_margin) (default 25, 0–200).
- Outline: [Outline](setting:subtitle_outline) (on), [Outline Color](setting:subtitle_outline_color) (default black), [Outline Thickness](setting:subtitle_outline_width) (default 2, 1–6).
- Background: [Background](setting:subtitle_background) (off) draws a box behind the text, [Background Color](setting:subtitle_background_color) (default black), [Background Opacity](setting:subtitle_background_opacity) (default 65 %, 10–100 %).
- [Reset Defaults](setting:subtitle_reset_defaults): clears every value on the screen.

## Presets
Where: Subtitle Style › Presets (Manage). Six built-in styles (Classic, Outline Text, Large Text, Yellow on Black, Solid Black, Transparent Background) and your own.

![Settings › Subtitle Style › Presets › New Preset Name](images/subtitle-style-presets-presets-new-preset-name.jpg)

- Select a preset to load and edit it. [New Preset Name](setting:subtitle_style_preset_name) and [Save Current Style as New Preset](setting:subtitle_style_save_preset) create one from the current look; [Rename Style](setting:subtitle_style_rename_preset) renames one; presets can be moved and deleted.
- [Reset All Styles to Defaults](setting:subtitle_style_reset_all_presets): restores the six built-in styles.

## Custom Fonts
Where: Subtitle Style › Custom Fonts (in the Text group). Your own fonts for subtitles.

![Settings › Subtitle Style › Custom Fonts › Add Fonts › Keep the Same Address](images/subtitle-style-custom-fonts-add-fonts-keep-the-same-address.jpg)

- **Add Fonts**: open the page shown (address and QR code) on a phone or computer on the same network and send TTF, OTF or TTC files, or a ZIP with fonts. [Keep the Same Address](setting:subtitle_custom_fonts_keep_address) (on) lets you bookmark it; [New Address](setting:subtitle_custom_fonts_new_address) makes a new one (the old one stops working).
- [From a Link](setting:subtitle_custom_fonts_link): a font file or ZIP from the web, or a GitHub, Dropbox, Google Drive or Google Fonts link.
- **Your Fonts**: the fonts added; they appear in the Font list.

## Problems
- **Subtitle out of sync**: turn on AutoSubSync (for add-on subtitles), or shift it in the player's subtitle settings.
- **Subtitle a little off with Japanese, Korean or other non-English audio**: turn on [Sync by Non-English Audio](setting:tvos_settings_subtitle_autosync_cohere_speech) and start **Sync by Audio** in the player.
- **Sync by Audio shows "Low memory, voice only"**: see Memory and older Apple TVs above.
- **Anime signs in the wrong place or style**: keep ASS/SSA Override Off.
- **No subtitle turns on**: check Preferred Subtitle has your language and Match Subtitle Language is on (Playback › Smart Stream Selection).
