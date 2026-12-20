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
- The original timing stays available in the player's subtitle settings; the InSight panel has an AutoSubSync tab.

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
- **Anime signs in the wrong place or style**: keep ASS/SSA Override Off.
- **No subtitle turns on**: check Preferred Subtitle has your language and Match Subtitle Language is on (Playback › Smart Stream Selection).
