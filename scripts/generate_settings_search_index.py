#!/usr/bin/env python3
"""Builds the list Search in Settings searches (`SettingsSearchIndex.json`) from `SettingsView.swift`.

Run it after adding, removing or moving a setting:

    python3 scripts/generate_settings_search_index.py

`SettingsSearchIndexTests` fails while the list doesn't match the source. `--check` only
compares, without writing.

What it reads, from the source alone:
- every settings row whose title is `L10n.string("key", fallback: "...")`: its title and
  description keys, its kind, and the group (`SettingsGroup`) it sits in;
- where the row's view lives: one of the 8 category pages, a section shown in one of them,
  or a page those open (`PAGES` below: the sheet or full-screen page and the flag that
  presents it);
- for a switch bound to `@AppStorage(SettingsKey...)` with a literal default, its key and
  default, so results can show it On or Off. A switch can be flipped from the results only
  when nothing in its view reacts to it (`.onChange`) and nothing else enables it;
- the grouped Settings page (`SettingsLeaf`) and section the row is placed on, from the
  `.settingsLeaf` tag on the row or the `.settingsPlaces` tag on its group, from
  `SettingsPageOnly(leaf:)` on a view drawn on one page only, or from the page that draws the
  row's view whole (`if leaf == .addons` in `SettingsView.leafContent` or `.groupedPane`). A row on a page
  Settings opens takes the page and section of what opens that page;
- the settings of an editor opened for one item (a server, a collection; `EDITORS` below):
  a search lands on the row that adds one (or on the list) and says to open one.

A title chosen by a condition (`cond ? L10n.string(a) : L10n.string(b)`) is read as `b`, the
one shown in the usual state (not signed in, the built-in key). Titles made with
`L10n.format` (one per item) and items' own names aren't settings and stay out.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "tvosApp/NuvioTV/Sources/UI/Settings/SettingsView.swift"
OUTPUT = ROOT / "tvosApp/NuvioTV/Resources/SettingsSearchIndex.json"

# The view each Settings category shows.
CATEGORIES = {
    "AccountSettingsView": "Account & Profiles",
    "AppearanceSettingsView": "Appearance",
    "LayoutDiscoverySettingsView": "Layout & Discovery",
    "IntegrationSettingsView": "Integrations",
    "PlaybackSettingsView": "Playback",
    "SubtitleStyleSettingsView": "Subtitle Style",
    "AdvancedSettingsView": "Advanced",
    "AboutSettingsView": "About",
}

# Pages a search can open: (view that presents it, its presenting flag) -> page id.
# The page id must be a case of `SettingsSearchPage`, and the presenter must carry
# `.settingsSearchPage(.<id>, isPresented: $<flag>)`. Pages left out (sign-in flows,
# one server's or one plugin's editor) aren't searched. Former sheets that grouped Settings
# draws as pages of their own, such as Add-ons, are found on those pages instead.
PAGES = {
    ("AppearanceSettingsView", "showingCustomPosterSettings"): "customPosters",
    ("AppearanceSettingsView", "showingCardDepthSettings"): "cardDepth",
    ("LayoutDiscoverySettingsView", "showingStreamListEditor"): "streamList",
    ("StreamListStyleEditor", "showingBadgeManager"): "streamBadges",
    ("IntegrationSettingsView", "showingTraktSettings"): "trakt",
    ("IntegrationSettingsView", "showingSimklSettings"): "simkl",
    ("IntegrationSettingsView", "showingMdbListSettings"): "mdbListAccount",
    ("IntegrationSettingsView", "showingWeTrakrSettings"): "weTrakr",
    ("IntegrationSettingsView", "showingTmdbOptions"): "tmdb",
    ("IntegrationSettingsView", "showingAniListOptions"): "animeIntegrations",
    ("AnimeIntegrationsSheet", "showingAniList"): "aniList",
    ("AnimeIntegrationsSheet", "showingMAL"): "mal",
    ("AnimeIntegrationsSheet", "showingKitsu"): "kitsu",
    ("IntegrationSettingsView", "showingMdbListOptions"): "mdbList",
    ("IntegrationSettingsView", "showingSettingsAssistant"): "settingsAssistant",
    ("SubtitleStyleEditor", "showingCustomFonts"): "customFonts",
    ("SubtitleStyleEditor", "showingPresetsSheet"): "subtitlePresets",
    ("AboutSettingsView", "showingSideloadUpdates"): "sideloadUpdates",
    ("UsenetSettingsSection", "showingUsenetSettings"): "usenetSettings",
    ("PlaybackSettingsView", "showingThemeprint"): "themeprint",
}

# Editors of one item (a server, a collection, a badge group), opened from a list: their
# settings are found, and the search lands on `opener` (the row that adds one, by title
# key) or, without one, on the page, saying the setting is in each item's own editor.
# `name` is the editor's title, for the result's path.
EDITORS = {
    "UsenetServerEditSheet": {"name": ("usenet_edit_server", "Edit Server"), "opener": "usenet_add_server"},
    "SMBServerEditSheet": {"name": ("smb_edit_server", "Edit Server"), "opener": "smb_add_server"},
    "JellyfinServerEditSheet": {"name": ("jellyfin_edit_server", "Edit Server"), "opener": "jellyfin_add_server"},
    "CollectionEditorSheet": {"name": ("tvos_settings_edit_collection", "Edit Collection"), "opener": "tvos_settings_new_collection"},
    "StreamBadgeGroupEditor": {"name": ("tvos_settings_manage_badges_groups_title", "Groups"), "opener": None},
}

# Titles of pages opened from a card of their own rather than a settings row.
PAGE_TITLES = {
    "trakt": (None, "Trakt"),
    "simkl": (None, "Simkl"),
    "mdbListAccount": (None, "MDBList"),
    "weTrakr": (None, "WeTrakr"),
}

# Synonyms, abbreviations, and related terms not present in visible row/group text.
# Keyed by `(title key, group key)` when shared across `SECTION_GROUPS`, or by title
# localization key (`titleText` when `title` is None).
KEYWORDS: dict[str | tuple[str, str], list[str]] = {
    # Live TV / IPTV
    "nav_live_tv": ["iptv", "livetv", "m3u", "m3u8", "xtream", "stalker", "epg", "xmltv", "tv guide", "live channels"],
    "iptv_show_home_row": ["iptv", "livetv", "m3u", "m3u8", "xtream", "stalker", "epg", "portal", "vod", "channels"],
    # Account & Profiles
    "profile_pin_title": ["passcode", "password", "parental", "security"],
    "tvos_account_icloud_sync": ["backup", "restore"],
    # Appearance
    "appearance_amoled_mode": ["oled", "dark mode", "theme", "pure black"],
    # AutoSubSync / Audio Sync
    "tvos_settings_subtitle_autosync": ["autosync", "subtitle sync", "auto sub sync", "timing", "delay", "mkv", "mp4"],
    "tvos_settings_subtitle_autosync_tolerance": ["autosync", "subtitle sync", "threshold", "timing", "ms"],
    "tvos_settings_subtitle_autosync_audio_fallback": ["audio sync", "autosync", "subtitle sync", "fallback", "aether", "alternatives", "waveform"],
    "appearance_amoled_surfaces_mode": ["oled", "dark mode", "theme"],
    "tvos_appearance_app_background": ["theme", "dark mode", "wallpaper"],
    "tvos_appearance_focus_outline": ["accent", "highlight", "border"],
    "appearance_language": ["locale", "translation", "translations"],
    "appearance_font": ["typeface", "typography"],
    "settings_top_navigation": ["tabs", "tab bar", "menu"],
    "phone_remote": ["remote control", "iphone", "android", "telefon", "ovladač"],
    "phone_remote_qr": ["qr", "iphone", "android", "connect", "telefon"],
    "phone_episodes": ["notification", "notifications", "new episode", "iphone", "ipad", "calendar", "upozornění"],
    "phone_remote_forget": ["reset", "disconnect", "remove phone", "new code", "telefon"],
    "nav_downloads": ["offline", "downloading", "download to", "save to", "record tv", "dvr", "pvr", "webdav", "free space", "stahování", "stažené", "nahrávání", "nahrávky"],
    "settings_nuvio_rail": ["rail", "dock", "navigation"],
    "settings_desktop_layout": ["desktop", "grouped", "groups", "pages", "flat", "classic", "categories", "settings layout"],
    "tvos_settings_custom_poster_url": ["rpdb", "top posters", "pictorium", "artwork"],
    "tvos_settings_card_depth_title": ["liquid glass", "glass", "card depth", "edge glow", "sheen", "subtle", "balanced", "bold"],
    "tvos_settings_nuvio_branding": ["launch screen", "splash", "logo"],
    "tvos_settings_seasonal_effects": ["christmas", "santa", "hat", "snow", "holiday", "winter", "festive"],
    "tvos_settings_app_icon": ["liquid glass", "arctic blue", "emerald", "rose gold", "copper", "graphite", "nuviotvos", "home screen icon"],
    "tvos_settings_double_back_to_exit": ["quit", "exit app", "confirm exit"],
    # Layout & Discovery
    "tvos_layout_layout": ["home screen", "poster grid", "default", "grid view", "modern", "compact", "tv app", "apple tv"],
    "tvos_layout_hero": ["banner", "featured"],
    "layout_ambient_mode": ["screensaver", "idle", "slideshow"],
    # Voice Search
    "tvos_voice": ["voice control", "voice commands", "talk", "hlasové ovládání", "hlasové povely", "mikrofon"],
    "tvos_voice_commands": ["voice control", "siri", "microphone", "dictation", "speak", "talk", "phrases", "hlasové ovládání", "hlasové povely", "mikrofon"],
    "tvos_voice_shortcuts": ["voice control", "siri", "microphone", "speak", "talk", "shortcuts", "hlasové ovládání", "vlastní povely", "mikrofon"],
    "tvos_voice_mode": ["voice control", "siri", "microphone", "dictation", "speak", "talk", "hlasové ovládání", "mikrofon"],
    "tvos_voice_same_name": ["voice control", "siri", "hlasové ovládání"],
    "tvos_layout_search_style": ["keyboard", "netflix", "classic", "native", "grid"],
    "tvos_layout_discover_entry": ["discover", "sidebar", "tab", "navigation", "search", "catalogs", "browse"],
    "tvos_settings_topshelf_group": ["apple tv home", "dock", "shelf"],
    "tvos_settings_topshelf_enabled": ["top shelf", "apple tv home", "dock", "shelf"],
    "tmdb_collections_title": ["folders", "groups", "import", "export"],
    "tvos_settings_stream_list": ["sources", "links", "picker", "badges"],
    "tvos_settings_nuvio_badges": ["hdr", "4k", "quality"],
    "tvos_layout_catalog_quality_badges": ["4k", "hd", "bd", "blu-ray", "bluray", "remux", "digital", "hdr", "resolution", "source", "format", "quality", "badge", "badges", "hero", "details", "catalog"],
    "tvos_settings_details_parental_guide": ["age rating", "content warning", "advisory", "kids"],
    "tvos_settings_episode_spoilers": ["blur", "unwatched"],
    "layout_show_premieres_in_cw": ["series premiere", "pilot", "first episode", "s1e1", "new series", "library", "next up", "cw"],
    "layout_dissolve_removed_cards": ["particles", "animation", "remove animation", "perish"],
    "home_addon_catalogs_visible": ["hide addons", "hide add-ons", "local only", "libraries only", "only my libraries", "addon catalogs"],
    # Integrations
    ("jellyfin_add_server", "jellyfin_group_title"): ["jellyfin", "media server", "self-hosted"],
    ("jellyfin_add_server", "emby_group_title"): ["emby", "media server", "self-hosted"],
    "jellyfin_add_server": ["jellyfin", "emby", "media server", "self-hosted"],
    ("jellyfin_show_on_home", "jellyfin_group_title"): ["jellyfin", "home row", "hide row"],
    ("jellyfin_show_on_home", "emby_group_title"): ["emby", "home row", "hide row"],
    "smb_group_title": ["samba", "cifs", "network share", "lan"],
    "smb_add_server": ["smb", "samba", "cifs", "nas", "network share", "lan"],
    "usenet_group_title": ["nzb", "newsgroups", "sabnzbd", "nzbget"],
    "usenet_add_server": ["usenet", "nzb", "newsgroups", "sabnzbd", "nzbget"],
    "usenet_more_settings": ["usenet", "nzb", "newsgroups", "buffering", "speed limit", "fallback", "cache"],
    "usenet_disk_read_ahead_title": ["usenet", "nzb", "cache", "buffer"],
    "usenet_disk_read_ahead_size_title": ["usenet", "nzb", "cache"],
    "usenet_disk_read_ahead_custom_title": ["usenet", "nzb", "cache"],
    "tvos_settings_p2p_title": ["torrent", "torrents", "magnet", "dht", "seed", "peer"],
    "tvos_settings_p2p_enabled_title": ["torrent", "torrents", "magnet", "dht", "p2p"],
    "tvos_integrations_debrid": ["real-debrid", "realdebrid", "rd", "torbox", "premiumize", "cached"],
    "tvos_settings_real_debrid": ["realdebrid", "rd", "debrid"],
    "tvos_settings_plugins": ["javascript", "js", "scrapers", "extensions", "cloudstream", "cs3"],
    "cs3_settings_title": ["cs3", "extensions", "scrapers", "plugins"],
    "cs3_settings_runtime": ["cs3", "cloudstream"],
    "cs3_settings_log": ["cs3", "cloudstream"],
    "tvos_settings_add_ons": ["stremio", "addons", "manifest"],
    "AIOStreams": ["aio", "node", "nodejs", "stremio", "addons"],
    "settings_ai_subtitles_title": ["translate", "translation", "gemini", "openrouter", "llm"],
    "settings_ai_subtitles_action_title": ["translate", "translation", "gemini", "openrouter", "llm"],
    "settings_anime_integrations": ["anilist", "mal", "myanimelist", "kitsu"],
    "settings_anime_filler_tags": ["filler", "canon", "badge", "tag", "anime", "episodes"],
    "settings_anime_skip_filler": ["skip filler", "filler", "auto skip", "canon", "anime", "next episode"],
    "settings_anime_recap_tags": ["recap", "summary", "badge", "tag", "anime", "episodes"],
    "settings_anime_skip_recap": ["skip recap", "recap", "auto skip", "summary", "anime", "next episode"],
    "tvos_settings_tracking_addon_playback_heartbeat": ["playback heartbeat", "heartbeat", "tracking", "reelsignal", "keepalive", "resend", "30s"],
    "settings_mal_enable": ["mal", "anime"],
    "settings_tmdb_title": ["themoviedb", "metadata", "api key"],
    "settings_mdblist_ratings_title": ["imdb", "rotten tomatoes", "metacritic", "letterboxd", "trakt", "scores"],
    "nav_surprise_me": ["recommendations", "discover", "random", "for you"],
    "surprise_me_ai_provider": ["gemini", "deepseek", "openrouter", "aimlapi", "ai/ml", "ai/ml api", "llm"],
    "settings_assistant_guides_in_search": ["guides", "how-to", "help", "tutorial", "offline"],
    # Playback
    "player_show_downloads": ["download progress", "recording progress", "pause screen", "průběh stahování"],
    "tvos_settings_player_engine": ["aether", "aetherengine", "mpv", "mpvkit", "avplayer", "decoder", "video player"],
    "tvos_settings_external_player": ["infuse", "vlc", "outplayer", "senplayer"],
    "tvos_settings_external_player_scope": ["movies only", "series only", "content type"],
    "tvos_settings_promote_last_played_source": ["promote", "source order", "keep order"],
    "tvos_settings_frame_rate_matching": ["fps", "hz", "24p", "refresh rate", "judder", "afr", "match content"],
    "tvos_settings_audio_video_processing": ["hdr", "tone mapping", "loudness", "binaural", "atmos", "dts", "earc", "bitstream", "passthrough", "deinterlace"],
    "tvos_settings_truehd_spatial_audio": ["truehd", "atmos", "dtsx", "dts", "surround", "lpcm", "earc", "5.1", "7.1"],
    "tvos_settings_hdmi_bitstream_passthrough": ["spdif", "iec 61937", "iec61937", "bitstream", "passthrough", "ac3", "eac3", "dts", "dts-hd", "truehd", "sonos", "q990c", "denon", "sony", "avr", "receiver", "soundbar", "navigation clicks", "static"],
    "tvos_settings_hdmi_bitstream_dtshd_hbr": ["dts", "dts-hd", "dtsx", "dts:x", "hbr", "high bit rate", "8-channel", "192 khz", "bitstream", "passthrough", "samsung", "q990", "q990c", "q990d", "q990f", "denon", "sony"],
    "tvos_settings_hdmi_bitstream_decode_dtsx": ["dts", "dts:x", "dtsx", "decode", "stereo", "fallback", "core", "denon", "x1700h", "sony", "str-dh790", "dropout", "bitstream", "passthrough"],
    "tvos_settings_binaural_audio": ["airpods", "bluetooth", "hrtf", "headphones"],
    "tvos_settings_loudness_normalizer": ["volume", "night mode", "reduce loud sounds", "lufs", "ebu"],
    "tvos_settings_hdr10_tone_mapping": ["hdr", "nits", "brightness", "bt2390"],
    "tvos_settings_upscale_scaler": ["anime4k", "metalfx", "lanczos", "4k", "sharpen"],
    "tvos_settings_upscale_ewa_lanczos": ["ewa", "lanczos", "4-tap", "radial", "upscaling", "sharpen", "aliasing", "stair stepping"],
    "tvos_settings_upscale_lineart_mode": ["anime4k", "anime", "line art", "mode a", "mode b", "mode c", "restore", "denoise", "upscale only"],
    "tvos_settings_upscale_lineart_size": ["anime4k", "anime", "line art", "network size", "small", "medium", "large", "gpu"],
    "tvos_settings_progressive_deinterlacing": ["decomb", "bwdecomb", "bwdif", "1080i", "480i", "iptv", "interlaced", "weave", "deinterlace"],
    "tvos_settings_sw_path_hw_decode": ["videotoolbox", "hwdec", "hevc", "h264", "av1"],
    "tvos_settings_ass_ssa_override": ["libass", "styled subtitles", "anime subtitles"],
    "tvos_settings_generated_subtitles": ["speech", "speech to text", "stt", "whisper", "transcribe", "auto captions", "aetherengine"],
    "tvos_settings_generated_subtitles_model": [
        "parakeet", "ultra", "110m", "accuracy", "stt", "whisper", "transcribe", "aetherengine"
    ],
    "tvos_settings_insight_sections": ["x-ray", "xray", "cast", "actors", "trivia"],
    "tvos_playback_player_buttons": ["transport controls", "osd", "pip", "picture in picture", "speed"],
    "tvos_settings_chapters_skip": ["skip intro", "skip credits", "introdb", "aniskip"],
    "auto_skip_intro": ["skip intro", "introdb", "aniskip"],
    "tvos_settings_opening_ahead": ["skip intro", "skip opening", "skip ending", "second connection", "find ahead", "themeprint", "dopředu", "druhé spojení"],
    "tvos_settings_opening_by_sound": ["skip intro", "skip opening", "skip ending", "fingerprint", "animethemes", "shazam", "themeprint", "recognize openings", "anime movies", "podle zvuku", "znělka", "anime filmy"],
    "tvos_settings_themeprint": [
        "skip intro", "skip credits", "skip opening", "skip ending", "post-credits", "scene after the credits", "fingerprint", "share", "sharing", "share openings", "share credits",
        "don't share", "database", "github", "anonymous", "account", "sdílení", "sdílet", "databáze", "anonymně", "znělky", "titulky",
    ],
    "tvos_settings_credits_ahead": ["skip credits", "end credits", "movie credits", "second connection", "find ahead", "25 minutes", "themeprint", "dopředu", "25 minut"],
    "tvos_settings_credits_by_picture": ["skip credits", "end credits", "closing credits", "film", "movie credits", "post-credits", "scene after the credits", "memory", "themeprint", "závěrečné titulky", "potitulková scéna", "scéna po titulcích", "podle obrazu"],
    "auto_skip_movie_credits": ["skip credits"],
    "tvos_settings_offer_marking": ["mark opening", "mark ending", "mark credits", "by hand", "manually", "set the opening", "themeprint", "not found", "označit", "ručně"],
    "tvos_settings_auto_play_next_episode": ["binge", "up next"],
    "tvos_settings_still_watching_prompt": ["binge", "idle", "sleep", "auto pause", "countdown"],
    "settings_essential_mode_title": ["simple", "basic", "advanced", "beginner", "minimal", "mode"],
    "experience_mode_switch_to_advanced": ["essential", "advanced", "full", "restore", "mode", "show all"],
    "settings_phone_setup_title": ["qr", "backup", "export", "import", "json", "phone", "addons", "template", "templates", "debrid template", "stream template"],
    "usenet_auto_fallback_title": ["fallback", "retry", "next nzb", "missing", "backup"],
    "player_show_finish_time": ["ends at", "end time", "finish time"],
    "player_show_parental_guide": ["tmdb", "imdb", "parental rating", "parental guide", "content warning", "advisory", "age rating"],
    "tvos_playback_preferred_subtitle": ["captions", "cc"],
    "tvos_playback_preferred_secondary_audio": ["dub", "secondary language", "backup audio"],
    "tvos_playback_prioritize_secondary_audio_language": ["dub", "secondary language", "secondary source"],
    "tvos_settings_simkl_upgrade_oauth2": ["simkl", "oauth", "oauth2", "v1", "migrate", "token"],
    "tvos_settings_buffer_profile": ["cache", "network", "preload", "stutter"],
    "tvos_settings_fast_vod_start": ["vod", "quick start", "fast start", "seek", "cues", "mkv", "prefetch", "segment", "aetherengine"],
    # Subtitle Style
    "subtitle_style_presets": ["closed captions", "cc", "apple tv"],
    "subtitle_custom_fonts": ["ttf", "otf", "ttc", "typeface"],
    "tvos_settings_text_size": ["font size", "subtitle size", "caption size"],
    # Advanced & About
    "tvos_settings_playback_debug_overlay": ["stats", "hud", "nerd stats", "bitrate", "codec", "telemetry", "runway"],
    "tvos_settings_show_skip_source": ["skip intro", "skip ending", "introdb", "chapters", "opening", "sound", "provider", "source", "debug"],
    "release_update_details": ["changelog", "release notes", "what's new"],
    "settings_clear_cache": ["storage", "reset cache"],
    "sideload_updates_title": ["ota", "ipa", "sideload", "atvloadly"],
    "atvloadly": ["ota", "ipa", "sideload", "update"],
    "about_licenses_attributions": ["open source", "credits", "legal"],
}

# Rows whose subtitle in SettingsView.swift is built through a helper variable rather than inline.
SUBTITLE_OVERRIDES: dict[str, tuple[str, str]] = {
    "tvos_settings_generated_subtitles": (
        "tvos_settings_generated_subtitles_subtitle",
        "On-device English speech-to-text subtitles for English audio when no English dialogue track exists (~230 MB–630 MB download on first use, AetherEngine only).",
    ),
    "tvos_settings_tracking_addon_playback_heartbeat": (
        "tvos_settings_tracking_addon_playback_heartbeat_subtitle",
        "Resend playback state every 30 seconds for an add-on so external trackers can recover after restarting",
    ),
}

# Row views searched, and their kind in the list. All take `title:` first, except the
# feature card (`featureName:`), whose Manage row is the one that takes the focus, and the
# rows in `ANY_LABEL_ROWS`. An info row (a version, a status) isn't focusable: a search lands
# on its group.
ROWS = {
    "SettingsToggleRow": "toggle",
    "SettingsMarkingRow": "toggle",
    "SettingsOptionRow": "option",
    "SettingsChoiceRow": "choice",
    "SettingsStepperRow": "stepper",
    "SettingsTextFieldRow": "text",
    "SettingsNativeTextFieldRow": "text",
    "SettingsActionRow": "action",
    "SettingsGroupPageRow": "action",
    "SettingsFeatureSummaryCard": "feature",
    "SettingsAppIconRow": "option",
    "SubtitleColorRow": "option",
    "TopShelfChipButton": "toggle",
    "CollectionsGlassButton": "action",
    "SMBRowButton": "action",
    "SettingsInfoRow": "info",
    # StreamListStyleEditor's helper for its size rows.
    "stepRow": "option",
}
ANY_LABEL_ROWS = {"SettingsAppIconRow"}

# A section shown more than once with a group title of its own each time: its rows are
# listed once per group.
SECTION_GROUPS = {
    "JellyfinSettingsSection": [("jellyfin_group_title", "Jellyfin"), ("emby_group_title", "Emby")],
}

# A dialog's own buttons (Cancel, Save, Done…), not settings.
IGNORED_TITLES = {"action_cancel", "action_save", "action_done", "tvos_settings_remove", "tvos_settings_edit",
                  "tvos_settings_plugins_web_setup_done"}
GROUP = "SettingsGroup"

STRING = r'"(?:[^"\\\n]|\\.)*"'
L10N = re.compile(r'L10n\.string\(\s*"([^"]+)"\s*,\s*fallback:\s*(' + STRING + r')\s*\)')


def unquote(literal: str) -> str:
    """The text of a one-line Swift string literal (no interpolation)."""
    body = literal[1:-1]
    return re.sub(r'\\(.)', lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1)), body)


def mask(source: str) -> str:
    """The source with comments and string literals blanked (offsets kept), for matching
    braces and parentheses."""
    out = list(source)
    i, n = 0, len(source)

    def blank(a: int, b: int) -> None:
        for k in range(a, b):
            if out[k] != "\n":
                out[k] = " "

    while i < n:
        c = source[i]
        if source.startswith("//", i):
            j = source.find("\n", i)
            j = n if j < 0 else j
            blank(i, j)
            i = j
        elif source.startswith("/*", i):
            j = source.find("*/", i + 2)
            j = n if j < 0 else j + 2
            blank(i, j)
            i = j
        elif source.startswith('"""', i):
            j = source.find('"""', i + 3)
            j = n if j < 0 else j + 3
            blank(i + 1, j - 1)
            i = j
        elif c == '"':
            j = skip_string(source, i)
            blank(i + 1, j - 1)
            i = j
        else:
            i += 1
    return "".join(out)


def skip_string(source: str, i: int) -> int:
    """End (exclusive) of the one-line string literal starting at `i`, interpolations included."""
    j = i + 1
    n = len(source)
    while j < n:
        c = source[j]
        if c == "\\" and j + 1 < n and source[j + 1] == "(":
            depth = 0
            k = j + 1
            while k < n:
                if source[k] == '"':
                    k = skip_string(source, k)
                    continue
                if source[k] == "(":
                    depth += 1
                elif source[k] == ")":
                    depth -= 1
                    if depth == 0:
                        break
                k += 1
            j = k + 1
        elif c == "\\":
            j += 2
        elif c == '"':
            return j + 1
        elif c == "\n":
            return j
        else:
            j += 1
    return n


def match_close(masked: str, start: int) -> int:
    """Index of the bracket closing the one at `start`."""
    pairs = {"(": ")", "{": "}", "[": "]"}
    opener = masked[start]
    closer = pairs[opener]
    depth = 0
    for k in range(start, len(masked)):
        ch = masked[k]
        if ch == opener:
            depth += 1
        elif ch == closer:
            depth -= 1
            if depth == 0:
                return k
    raise ValueError(f"unbalanced {opener} at {start}")


@dataclass
class Call:
    name: str
    start: int          # the name
    args: tuple         # (open paren, close paren)
    closure: tuple | None  # trailing closure braces, if any

    @property
    def end(self) -> int:
        return (self.closure or self.args)[1]


def trailing_closure(masked: str, after: int) -> tuple | None:
    k = after + 1
    while k < len(masked) and masked[k] in " \t":
        k += 1
    if k < len(masked) and masked[k] == "{":
        return (k, match_close(masked, k))
    return None


def calls_of(masked: str, names: set[str], lo: int = 0, hi: int | None = None, modifiers: bool = False) -> list[Call]:
    """Calls of `names` (views, or `.modifier(...)`s with `modifiers`)."""
    hi = len(masked) if hi is None else hi
    found = []
    before = r'(?<=\.)' if modifiers else r'(?<![A-Za-z0-9_.])'
    pattern = re.compile(before + '(' + "|".join(sorted(names)) + r')\(')
    for m in pattern.finditer(masked, lo, hi):
        paren = m.end() - 1
        close = match_close(masked, paren)
        found.append(Call(m.group(1), m.start(), (paren, close), trailing_closure(masked, close)))
    return found


# A section is a literal, nil, or a `static let` of the view (`Self.section`).
SECTION = r'(nil|' + STRING + r'|Self\.[A-Za-z0-9_]+)'
LEAF_TAG = re.compile(r'\(\s*\.([A-Za-z0-9_]+)\s*,\s*section:\s*' + SECTION + r'\s*\)')
PLACE = re.compile(r'SettingsPlace\(\s*\.([A-Za-z0-9_]+)\s*,\s*' + SECTION + r'\s*\)')
PAGE_ONLY = re.compile(r'\(\s*SettingsPageOnly\(\s*leaf:\s*\.([A-Za-z0-9_]+)\s*\)\s*\)')


def match_open(masked: str, close: int) -> int:
    """The bracket that opens the one at `close`, found going backwards; -1 if none."""
    openers = {")": "(", "]": "[", "}": "{"}
    expected = []
    for k in range(close, -1, -1):
        ch = masked[k]
        if ch in openers:
            expected.append(openers[ch])
        elif ch in "([{":
            if not expected or expected[-1] != ch:
                return -1
            expected.pop()
            if not expected:
                return k
    return -1


def tagged_views(source: str, masked: str, structs: dict[str, Struct]) -> list[tuple[int, int, list[tuple[str, str | None]]]]:
    """Views a `.settingsLeaf`, `.settingsPlaces` or `.modifier(SettingsPageOnly(leaf:))`
    places in grouped Settings: (start, end, [(`SettingsLeaf` case, section)]). The view is a
    row, a group or any other view the modifier chain ends on."""
    views = []
    for m in re.finditer(r'\.(settingsLeaf|settingsPlaces|modifier)\(', masked):
        open_ = m.end() - 1
        text = source[open_: match_close(masked, open_) + 1]
        if m.group(1) == "modifier":
            page = PAGE_ONLY.match(text)
            places = [(page.group(1), None)] if page else []
        else:
            found = [LEAF_TAG.match(text)] if m.group(1) == "settingsLeaf" else list(PLACE.finditer(text))
            places = []
            for x in filter(None, found):
                section = x.group(2)
                if section.startswith("Self."):
                    owner = innermost(structs, m.start())
                    value = owner and re.search(r'\bstatic let ' + section[5:] + r'\s*=\s*(' + STRING + ')',
                                                source[owner.body[0]: owner.body[1]])
                    if not value:
                        continue
                    section = value.group(1)
                places.append((x.group(1), None if section == "nil" else unquote(section)))
        # Back along the modifier chain to the start of the view it modifies.
        k, start = m.start() - 1, None
        while k >= 0:
            while k >= 0 and masked[k] in " \t\n":
                k -= 1
            if k >= 0 and masked[k] in ")]}":
                k = match_open(masked, k) - 1
                continue
            j = k
            while j >= 0 and (masked[j].isalnum() or masked[j] == "_"):
                j -= 1
            if j == k:
                break
            p = j
            while p >= 0 and masked[p] in " \t\n":
                p -= 1
            if p >= 0 and masked[p] == ".":
                k = p - 1
                continue
            start = j + 1
            break
        if places and start is not None:
            views.append((start, m.start(), places))
    return views


@dataclass
class Struct:
    name: str
    body: tuple  # braces
    app_storage: dict = field(default_factory=dict)  # var -> (SettingsKey name, default literal)


def structs_of(source: str, masked: str) -> dict[str, Struct]:
    found = {}
    for m in re.finditer(r'^\s*(?:private |fileprivate )?(?:final )?(?:struct|class) ([A-Za-z0-9_]+)[^{\n]*\{', masked, re.M):
        brace = m.end() - 1
        found.setdefault(m.group(1), Struct(m.group(1), (brace, match_close(masked, brace))))
    storage = re.compile(r'@AppStorage\(SettingsKey\.([A-Za-z0-9_]+)\)\s+(?:private\s+)?var\s+([A-Za-z0-9_]+)\s*(?::\s*[A-Za-z]+\s*)?=\s*([^\n]+)')
    for s in found.values():
        for m in storage.finditer(source, *s.body):
            s.app_storage[m.group(2)] = (m.group(1), m.group(3).strip())
    return found


def innermost(structs: dict[str, Struct], pos: int) -> Struct | None:
    best = None
    for s in structs.values():
        a, b = s.body
        if a < pos < b and (best is None or a > best.body[0]):
            best = s
    return best


def whole_page_views(masked: str, structs: dict[str, Struct]) -> list[tuple[int, int, str]]:
    """Pages grouped Settings fills with one view drawn whole, as `if leaf == .addons {
    AddonsSettingsSection(...) }` in `SettingsView.leafContent` or `.groupedPane`: (start, end, page) of each
    branch."""
    view = structs.get("SettingsView")
    if not view:
        return []
    branches = []
    for pane in re.compile(r'\b(?:var groupedPane: some View|func leafContent\(_ leaf: SettingsLeaf\) -> some View) \{').finditer(masked, *view.body):
        lo, hi = pane.end() - 1, match_close(masked, pane.end() - 1)
        for m in re.compile(r'\bif leaf == \.([A-Za-z0-9_]+)\s*\{').finditer(masked, lo, hi):
            brace = m.end() - 1
            branches.append((brace, match_close(masked, brace), m.group(1)))
    return branches


def page_categories(source: str, masked: str) -> dict[str, str]:
    """The category of each grouped Settings page (`SettingsLeaf`): the first of the category
    views it draws (`sources`), or, for a page that draws none, that of the page it's listed on
    (`children`, `children(in:)`)."""
    def body(pattern: str, within: tuple | None = None) -> tuple | None:
        m = re.compile(pattern, re.M).search(masked, *(within or (0, len(masked))))
        return (m.end() - 1, match_close(masked, m.end() - 1)) if m else None

    def cases(braces: tuple | None) -> list[tuple[list[str], list[str]]]:
        """`case .a, .b: return [.c, .d]` in a switch: ([a, b], [c, d])."""
        if braces is None:
            return []
        dots = re.compile(r'\.([A-Za-z0-9_]+)')
        return [(dots.findall(pattern), dots.findall(items)) for pattern, items in
                re.findall(r'\bcase ([^:\n]+):\s*return \[([^\]\n]*)\]', source[braces[0]: braces[1]])]

    enum = body(r'^enum SettingsCategory\b[^{\n]*\{')
    titles = dict(re.findall(r'\bcase ([A-Za-z0-9_]+) = (' + STRING + ')', source[enum[0]: enum[1]])) if enum else {}
    leaf = body(r'^enum SettingsLeaf\b[^{\n]*\{')
    if leaf is None:
        return {}
    sources = {page: items for pages, items in cases(body(r'\bvar sources: \[SettingsCategory\] \{', leaf))
               for page in pages}
    above: dict[str, str] = {}
    for pages, items in cases(body(r'\bvar children: \[SettingsLeaf\] \{', leaf)) + \
            cases(body(r'\bfunc children\(in section: String\?\) -> \[SettingsLeaf\] \{', leaf)):
        for child in items:
            above.setdefault(child, pages[0])

    def category(page: str, seen: frozenset = frozenset()) -> str | None:
        if sources.get(page):
            first = sources[page][0]
            return unquote(titles[first]) if first in titles else None
        if page in above and page not in seen:
            return category(above[page], seen | {page})
        return None

    return {page: found for page in set(sources) | set(above) if (found := category(page))}


def settings_keys(source: str) -> dict[str, str]:
    m = re.search(r'^enum SettingsKey \{', source, re.M)
    body = source[m.end(): match_close(mask(source), m.end() - 1)]
    return dict(re.findall(r'static let ([A-Za-z0-9_]+)\s*=\s*"([^"]+)"', body))


def arg(text: str, label: str) -> tuple[str | None, str] | None:
    """`label: L10n.string("key", fallback: "...")`, or `label: "..."` (not translated, so
    no key), as a whole argument in `text` (a call's arguments)."""
    head = r'(?:^|[,(\s])' + label + r':\s*'
    tail = r'\s*(?=,|\)|$)'
    m = re.search(head + r'L10n\.string\(\s*"([^"]+)"\s*,\s*fallback:\s*(' + STRING + r')\s*\)' + tail, text, re.S)
    if m:
        return m.group(1), unquote(m.group(2))
    # `cond ? L10n.string(a) : L10n.string(b)`: b, the usual state.
    m = re.search(head + r'[^,()?\n]+\?\s*L10n\.string\(\s*"[^"]+"\s*,\s*fallback:\s*' + STRING + r'\s*\)\s*:\s*'
                  r'L10n\.string\(\s*"([^"]+)"\s*,\s*fallback:\s*(' + STRING + r')\s*\)' + tail, text, re.S)
    if m:
        return m.group(1), unquote(m.group(2))
    m = re.search(head + '(' + STRING + ')' + tail, text, re.S)
    if m and "\\(" not in m.group(1):
        return None, unquote(m.group(1))
    return None


def first_label(text: str) -> str | None:
    m = re.match(r'\(\s*([A-Za-z_][A-Za-z0-9_]*)\s*:', text)
    return m.group(1) if m else None


def build(source: str) -> dict:
    masked = mask(source)
    structs = structs_of(source, masked)
    keys = settings_keys(source)

    # Where each view is used: inline in another view, or presented by one of its flags.
    presentations = []  # (presenter, flag, (lo, hi) of the presented closure)
    for c in calls_of(masked, {"sheet", "fullScreenCover", "settingsSheet", "settingsCover"}, modifiers=True):
        if c.closure is None:
            continue
        # A sheet shown for an item (one server, one plugin) has no flag: it isn't searched.
        flag = re.match(r'\(\s*isPresented:\s*\$([A-Za-z0-9_]+)', source[c.args[0]: c.args[1] + 1])
        owner = innermost(structs, c.start)
        if owner:
            presentations.append((owner.name, flag.group(1) if flag else None, c.closure))

    names = set(structs)
    uses: dict[str, list] = {}  # view -> [(user view, page id or None, presented?)]
    for c in calls_of(masked, names):
        owner = innermost(structs, c.start)
        if owner is None or owner.name == c.name:
            continue
        presented = [p for p in presentations if p[0] == owner.name and p[2][0] < c.start < p[2][1]]
        if presented:
            presenter, flag, _ = presented[0]
            uses.setdefault(c.name, []).append((owner.name, PAGES.get((presenter, flag)), True, flag))
        else:
            uses.setdefault(c.name, []).append((owner.name, None, False, None))

    # Where each view lives: (category, [page ids]), shortest path wins.
    location: dict[str, tuple[str, list[str]]] = {name: (cat, []) for name, cat in CATEGORIES.items()}
    # A view a grouped Settings page draws whole lives on that page, in the page's category.
    whole_pages = whole_page_views(masked, structs)
    categories = page_categories(source, masked)
    for lo, hi, page in whole_pages:
        for c in calls_of(masked, names, lo, hi):
            if page in categories:
                location.setdefault(c.name, (categories[page], []))
    changed = True
    while changed:
        changed = False
        for view, users in uses.items():
            for user, page, presented, _ in users:
                if user not in location:
                    continue
                if presented and page is None:
                    continue
                category, pages = location[user]
                candidate = (category, pages + [page] if presented else pages)
                if view not in location or len(candidate[1]) < len(location[view][1]):
                    location[view] = candidate
                    changed = True

    # Editors of one item live where the view that presents them does; views shown inside
    # an editor are part of it.
    editor_of: dict[str, str] = {}
    for editor in EDITORS:
        for user, page, presented, _ in uses.get(editor, []):
            if presented and user in location and editor not in location:
                location[editor] = location[user]
                editor_of[editor] = editor
    changed = True
    while changed:
        changed = False
        for view, users in uses.items():
            for user, _, presented, _ in users:
                if user in editor_of and not presented and view not in location:
                    location[view] = location[user]
                    editor_of[view] = editor_of[user]
                    changed = True

    # The row that opens each page, for its title in a result's path.
    openers: dict[str, dict] = {}

    entries, excluded, seen = [], [], set()
    groups = calls_of(masked, {GROUP})
    tagged = tagged_views(source, masked, structs) + [(lo, hi, [(page, None)]) for lo, hi, page in whole_pages]
    # Rows a view draws only while it's a sheet (`if !asPage`), never on its page.
    sheet_only = [(m.end() - 1, match_close(masked, m.end() - 1)) for m in re.finditer(r'\bif !asPage\s*\{', masked)]
    # Where each view is drawn in another one, not presented: (where it's called, that view).
    drawn_in: dict[str, list[tuple[int, Struct]]] = {}
    for c in calls_of(masked, names):
        owner = innermost(structs, c.start)
        if owner is None or owner.name == c.name:
            continue
        if not any(p[0] == owner.name and p[2][0] < c.start < p[2][1] for p in presentations):
            drawn_in.setdefault(c.name, []).append((c.start, owner))

    def place_at(pos: int, owner: Struct, seen: frozenset = frozenset()) -> tuple[str, str | None] | None:
        """The page section of the innermost tagged view around `pos` in `owner`'s view, or, with
        nothing tagged around it there, of where `owner` itself is drawn."""
        around = [t for t in tagged if t[0] <= pos <= t[1] and innermost(structs, t[0]) is owner]
        if around:
            return max(around)[2][0]
        for site, user in drawn_in.get(owner.name, []):
            if user.name not in seen:
                place = place_at(site, user, seen | {owner.name})
                if place:
                    return place
        return None

    def add_row(c, kind, title, subtitle, group_title, owner, where, text):
        entry = {
            "kind": kind,
            "title": title[0], "titleText": title[1],
            "category": where[0],
            "pages": where[1],
        }
        if subtitle:
            entry["subtitle"], entry["subtitleText"] = subtitle
        if group_title:
            entry["group"], entry["groupText"] = group_title
        entry["_place"] = place_at(c.start, owner)
        if owner.name in editor_of:
            name = EDITORS[editor_of[owner.name]]["name"]
            entry["editor"] = {"title": name[0], "titleText": name[1]}
            entry["_opener"] = EDITORS[editor_of[owner.name]]["opener"]
        keywords = (
            KEYWORDS.get((title[0] or title[1], group_title[0] or group_title[1]))
            if group_title else None
        ) or KEYWORDS.get(title[0] or title[1])
        if keywords:
            entry["keywords"] = keywords

        call_text = source[c.args[0]: c.end + 1]
        for (presenter, flag), page in PAGES.items():
            if owner.name == presenter and re.search(r'\b' + flag + r'\s*=\s*true\b', call_text):
                openers.setdefault(page, {"title": title[0], "titleText": title[1], "kind": kind})

        binding = re.search(r'\b(isOn|selection):\s*\$([A-Za-z0-9_]+)\s*(?=,|\))', text)
        if binding and binding.group(2) in owner.app_storage:
            key_name, default = owner.app_storage[binding.group(2)]
            key = keys.get(key_name)
            if key and kind == "toggle" and default in ("true", "false"):
                entry["valueKey"], entry["valueDefault"] = key, default == "true"
                reacts = re.search(r'\.onChange\(of:[^{]*\b' + binding.group(2) + r'\b', source[owner.body[0]: owner.body[1]])
                gated = re.search(r'\b(enabled|isAvailable):', text)
                entry["quickToggle"] = not reacts and not gated
            elif key and kind in ("option", "choice") and re.fullmatch(STRING, default) \
                    and not re.search(r'\boptionLabels?:', text):
                entry["valueKey"], entry["valueDefault"] = key, unquote(default)

        # The grouped page too: each tracker's account page draws the same rows, Sync Now and
        # Disconnect among them, which differ only by the page they are on.
        ident = (entry["title"] or entry["titleText"], entry.get("group"), tuple(entry["pages"]), entry["category"],
                 entry.get("editor", {}).get("title"), entry["_place"])
        if ident in seen:
            return
        seen.add(ident)
        entries.append(entry)

    for c in calls_of(masked, set(ROWS)):
        text = source[c.args[0]: c.args[1] + 1]
        kind = ROWS[c.name]
        label = "featureName" if kind == "feature" else "title"
        if first_label(text) != label and c.name not in ANY_LABEL_ROWS:
            continue
        title = arg(text, label)
        if title is None:
            continue
        owner = innermost(structs, c.start)
        where = location.get(owner.name) if owner else None
        if where is None or title[0] in IGNORED_TITLES or any(a < c.start < b for a, b in sheet_only):
            if title[0]:
                excluded.append(title[0])
            continue
        subtitle = arg(text, "actionSubtitle" if kind == "feature" else "subtitle")
        if subtitle is None and title[0] in SUBTITLE_OVERRIDES:
            subtitle = SUBTITLE_OVERRIDES[title[0]]
        group = None
        for g in groups:
            if g.closure and g.closure[0] < c.start < g.closure[1] and innermost(structs, g.start) is owner:
                if group is None or g.closure[0] > group.closure[0]:
                    group = g
        group_title = arg(source[group.args[0]: group.args[1] + 1], "title") if group else None
        group_titles = [group_title]
        if group and group_title is None and owner.name in SECTION_GROUPS:
            group_titles = SECTION_GROUPS[owner.name]

        for group_title in group_titles:
            add_row(c, kind, title, subtitle, group_title, owner, where, text)

    # Groups themselves, so a search can land on a whole group.
    group_entries = []
    for g in groups:
        owner = innermost(structs, g.start)
        title = arg(source[g.args[0]: g.args[1] + 1], "title")
        if owner is None:
            continue
        if title is None:
            group_entries += [(g, owner, t) for t in SECTION_GROUPS.get(owner.name, [])]
        else:
            group_entries.append((g, owner, title))
    for g, owner, title in group_entries:
        where = location.get(owner.name)
        if where is None:
            if title[0]:
                excluded.append(title[0])
            continue
        entry = {"kind": "group", "title": title[0], "titleText": title[1],
                 "category": where[0], "pages": where[1]}
        subtitle = arg(source[g.args[0]: g.args[1] + 1], "subtitle")
        if subtitle:
            entry["subtitle"], entry["subtitleText"] = subtitle
        if owner.name in editor_of:
            name = EDITORS[editor_of[owner.name]]["name"]
            entry["editor"] = {"title": name[0], "titleText": name[1]}
            entry["_opener"] = EDITORS[editor_of[owner.name]]["opener"]
        entry["_place"] = place_at(g.start, owner)
        keywords = (
            KEYWORDS.get((title[0] or title[1], group_title[0] or group_title[1]))
            if group_title else None
        ) or KEYWORDS.get(title[0] or title[1])
        if keywords:
            entry["keywords"] = keywords
        ident = (entry["title"], "group", tuple(entry["pages"]), entry["category"], entry.get("editor", {}).get("title"))
        if ident not in seen:
            seen.add(ident)
            entries.append(entry)

    # An editor's settings land on the row that adds an item, where there is one: once for
    # each such row (a section shown twice has two). They take that row's page and section.
    listed = []
    for entry in entries:
        opener = entry.pop("_opener", None)
        found = [e for e in entries if opener and e.get("title") == opener and "editor" not in e
                 and e["category"] == entry["category"] and e["pages"] == entry["pages"]]
        if not found:
            listed.append(entry)
        for row in found:
            listed.append(dict(entry, _place=row.get("_place"),
                               focus={k: row[k] for k in ("title", "titleText", "group", "groupText") if k in row}))
    entries[:] = listed

    # The page section of what opens each page (a row or a card that sets its flag): a row on
    # that page is reached from there.
    opener_places: dict[str, tuple[str, str | None]] = {}
    for (presenter, flag), page in PAGES.items():
        view = structs.get(presenter)
        if view is None:
            continue
        for m in re.finditer(r'\b' + flag + r'\s*=\s*true\b', masked[view.body[0]: view.body[1]]):
            place = place_at(view.body[0] + m.start(), view)
            if place:
                opener_places.setdefault(page, place)
                break
    for entry in entries:
        place = entry.pop("_place")
        if entry["pages"]:
            place = opener_places.get(entry["pages"][0])
        if place:
            entry["leaf"] = place[0]
            if place[1] is not None:
                entry["section"] = place[1]

    missing_presenters = [f"{p}.{flag} -> {page}" for (p, flag), page in PAGES.items()
                          if not re.search(r'\.settingsSearchPage\(\s*\.' + page + r'\s*,\s*isPresented:\s*\$' + flag + r'\b', source)]
    for page, (key, text) in PAGE_TITLES.items():
        openers.setdefault(page, {"title": key, "titleText": text, "kind": "card"})
    unknown_pages = [page for page in PAGES.values() if page not in openers]
    return {
        "entries": entries,
        "pages": {page: openers[page] for page in sorted(set(PAGES.values())) if page in openers},
        "excluded": sorted(set(excluded)),
        "_problems": {"missingPresenters": missing_presenters, "pagesWithoutOpener": unknown_pages},
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="compare only; exit 1 when out of date")
    args = parser.parse_args()

    result = build(SOURCE.read_text(encoding="utf-8"))
    problems = result.pop("_problems")
    for kind, items in problems.items():
        for item in items:
            print(f"warning: {kind}: {item}", file=sys.stderr)
    text = json.dumps(result, ensure_ascii=False, indent=1, sort_keys=True) + "\n"
    if args.check:
        current = OUTPUT.read_text(encoding="utf-8") if OUTPUT.exists() else ""
        if current != text:
            print(f"{OUTPUT.relative_to(ROOT)} is out of date: run {Path(__file__).relative_to(ROOT)}", file=sys.stderr)
            return 1
        return 0
    OUTPUT.write_text(text, encoding="utf-8")
    print(f"{len(result['entries'])} entries, {len(result['excluded'])} titles left out -> {OUTPUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
