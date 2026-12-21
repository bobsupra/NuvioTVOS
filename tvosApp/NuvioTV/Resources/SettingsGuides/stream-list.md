# Stream list and badges

Where: Settings › Layout & Discovery › Stream List (Manage). How the list of sources looks when you open a movie or an episode, with a live preview of the changes. Which streams are shown and in which order is set in Playback (see the streams guide).

## Text and cards

![Settings › Layout & Discovery › Stream List › Text Size](images/layout-discovery-stream-list-text-size.jpg)

- [Text Size](setting:tvos_settings_stream_list_text_size) (default 100 %; 50 % to 150 %): everything in the list.

![Settings › Layout › Stream List › Title Size](images/layout-discovery-stream-list-title-size.jpg)

- [Title Size](setting:tvos_settings_stream_list_title_size) (default Default; choices Match Details, Small, Default, Large): the stream's title.
- [Title Weight](setting:tvos_settings_stream_list_title_weight) (choices Regular, Medium, Semibold, Default).
- [Details Size](setting:tvos_settings_stream_list_detail_size) (choices Small, Default, Large): the file name and details beside the name.
- [Card Size](setting:tvos_settings_stream_list_card_size) (choices Compact, Default, Large): Compact fits more streams on screen.
- [Spacing](setting:tvos_settings_stream_list_spacing) (choices Tight, Default, Loose): space between the lines of a card.
- [List Width](setting:tvos_settings_stream_list_width) (choices Default, Wide, Full): Wide narrows the summary beside the list, Full leaves it out.
- [List Height](setting:tvos_settings_stream_list_height) (choices Default, Tall, Full): Tall and Full use more of the screen.
- [Episode Info Above the List](setting:tvos_settings_stream_list_episode_header) (on; with Full width): the title's logo and the episode between the add-on filters and the first stream.
- [Name Lines](setting:tvos_settings_stream_list_name_lines) (2, or All): lines of the stream's name before it's cut.
- [Description Lines](setting:tvos_settings_stream_list_description_lines) (3, 6, 10, or All): lines of the file name and details.

## What's shown

![Settings › Layout › Stream List › Hide File Size](images/layout-discovery-stream-list-hide-file-size.jpg)

- [Hide File Size](setting:tvos_settings_stream_list_hide_file_size), [Hide Add-on Name](setting:tvos_settings_stream_list_hide_addon_name), [Hide Stream Title](setting:tvos_settings_stream_list_hide_title), [Hide Description](setting:tvos_settings_stream_list_hide_description) (all off): leave those parts out of the cards.
- [Symbols Instead of Emoji](setting:tvos_settings_stream_list_symbol_icons) (off): system symbols instead of the emoji add-ons put in their details.
- [Show Result Counts](setting:tvos_settings_stream_list_filter_counts) (on): the add-on filters above the list show how many streams each add-on returned, e.g. "Torrentio (393)", and All the total. An add-on still loading shows "…" without a number. Off, the filters show the names alone.
- [Expand Focused Card (Experimental)](setting:tvos_settings_stream_list_expand_focused) (off): the focused stream shows its whole name and description.
- [Reset to Defaults](setting:tvos_settings_stream_list_reset): the list as it was, add-on logo off.

## Badges (Manage Badges)

![Settings › Layout › Stream List › Manage Badges](images/layout-discovery-stream-list-manage-badges.jpg)

Badges are small marks on a stream card for its qualities: 4K, HDR, Dolby Vision, Atmos, DTS, the release group, the streaming service a WEB release came from… Where: Stream List › [Manage Badges](setting:tvos_settings_manage_badges) ("Add badge packs and pick their badges").

### Where badges come from
Nuvio reads each stream's name, description and file name, as the add-on wrote them, and shows a badge for what it finds. There are two kinds:
- **Badge packs**: sets of images made by the community, the same packs Nuvio on Android TV uses. Each badge in a pack has a pattern (what text it matches, e.g. "DV" or "Dolby Vision") and an image; badges are sorted into groups (resolution, HDR, audio, source…).

![Settings › Layout › Stream List › Manage Badges › Nuvio Badges](images/layout-discovery-stream-list-manage-badges-nuvio-badges.jpg)

- [Nuvio Badges](setting:tvos_settings_nuvio_badges): badges drawn by Nuvio itself, no images to download: the official Dolby, DTS, HDR10+ and Blu-ray marks, 4K Ultra HD and HEVC marks, and the logo of the streaming service of a WEB release (as named in "Show.S01E01.1080p.NF.WEB-DL"). Dolby Vision gets "FEL" or "MEL" when the release names its layer; formats without an official mark (Dolby Digital, AAC, FLAC, Opus, PCM, IMAX, 3D) are plain labels. Order: resolution, video range, audio, channels, source, codec, bit depth, edition.

Only what the add-on writes can be found: an add-on that writes little gets few badges. AIOStreams in Nuvio sends its own reading of each release, so its streams get badges even with a short description.

### Settings

![Settings › Layout › Stream List › Manage Badges › Add Badge Pack](images/layout-discovery-stream-list-manage-badges-add-badge-pack.jpg)

- [Add Badge Pack](setting:tvos_settings_manage_badges_add_pack): the link to a pack's JSON, from its author. Several packs can be added; each can be turned on or off. A newly added pack comes on beside the ones already on (with its groups off when another pack is on, so you choose what you want from it).
- [Nuvio Badges](setting:tvos_settings_nuvio_badges): Nuvio's own badges instead of the packs' images.
- [Badge Placement](setting:tvos_settings_badge_placement) (Top or Bottom): badges and file size above or below the details.
- [Badge Size](setting:tvos_settings_stream_list_badge_size) (Small, Default, Large), [Badge Spacing](setting:tvos_settings_manage_badges_spacing) (Tight, Default, Loose).
- [Badges per Card](setting:tvos_settings_manage_badges_per_card) (at most 3, 4, 5, 6, 8, 10, or All): the last groups' badges give way first.
- [Add-on Logo](setting:tvos_settings_addon_logo): the source add-on's logo beside each stream.

### Groups
A pack's badges come in groups, and the groups' order is the badges' order on a card. Each pack row shows how many groups and badges it has ("4 of 6 groups on · 52 badges").

![Settings › Layout › Stream List › Manage Badges › Groups › Show This Group](images/layout-discovery-stream-list-manage-badges-groups-show-this-group.jpg)

- Select a group to open it: [Show This Group](setting:tvos_settings_manage_badges_show_group) turns the whole group on or off ("Off leaves all its badges out"), each badge can be turned on or off, [Reset Group](setting:tvos_settings_manage_badges_reset_group) turns it back on with all its badges in the pack's order.
- Hold Select on a group for more: Move (Up and Down move it, Select drops it), Move to Top, Move to Bottom.
- Mixing packs: turn several packs on and pick groups from each, e.g. resolution from one pack and audio from another.

### Sync
The packs you added sync with your Nuvio account to Nuvio on your other devices. Which groups and badges are on, and their order, are kept per profile on this Apple TV.

## Problems
- **No badges**: add a badge pack (or turn on Nuvio Badges) and check that the pack and its groups are on. Badges match what the add-on writes about a stream; an add-on that writes little gets few badges.
- **A new pack shows nothing**: its groups start off when another pack is on. Open the pack and turn on the groups you want.

![Settings › Layout › Stream List › Manage Badges › Badges per Card](images/layout-discovery-stream-list-manage-badges-badges-per-card.jpg)

- **Too many badges, cards get tall**: lower [Badges per Card](setting:tvos_settings_manage_badges_per_card), turn off groups you don't need, or choose a smaller [Badge Size](setting:tvos_settings_stream_list_badge_size).
- **The wrong badge shows**: the pack's pattern matched something in the description. Turn that badge off in its group, or use [Nuvio Badges](setting:tvos_settings_nuvio_badges).
- **The list is cut off or too small**: try List Width Wide or Full, List Height Tall, a smaller Card Size or Text Size.
- **Is an add-on working?**: with [Show Result Counts](setting:tvos_settings_stream_list_filter_counts) on, an add-on whose filter reads (0) returned no streams for this title. If it reads (0) for titles it should have, check the add-on's configuration, or that its server is running when you host it yourself.
