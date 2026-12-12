# Stream list and badges

Where: Settings › Layout & Discovery › Stream List (Manage). How the list of sources looks when you open a movie or an episode, with a live preview of the changes. Which streams are shown and in which order is set in Playback (see the streams guide).

## Text and cards
- [Text Size](setting:tvos_settings_text_size) (default 100 %; 50 % to 150 %): everything in the list.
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
- [Hide File Size](setting:tvos_settings_stream_list_hide_file_size), [Hide Add-on Name](setting:tvos_settings_stream_list_hide_addon_name), [Hide Stream Title](setting:tvos_settings_stream_list_hide_title), [Hide Description](setting:tvos_settings_stream_list_hide_description) (all off): leave those parts out of the cards.
- [Symbols Instead of Emoji](setting:tvos_settings_stream_list_symbol_icons) (off): system symbols instead of the emoji add-ons put in their details.
- [Expand Focused Card (Experimental)](setting:tvos_settings_stream_list_expand_focused) (off): the focused stream shows its whole name and description.
- [Reset to Defaults](setting:tvos_settings_stream_list_reset): the list as it was, add-on logo off.

## Badges (Manage Badges)
Badges are small images on a stream card for its qualities (4K, HDR, Dolby Vision, Atmos, release group, streaming service…), from badge packs. Where: Stream List › [Manage Badges](setting:tvos_settings_manage_badges).
- [Add Badge Pack](setting:tvos_settings_manage_badges_add_pack): the link to a badge pack, from its author. Several packs can be added; each can be turned on or off.
- [Nuvio Badges](setting:tvos_settings_nuvio_badges): draws quality badges with the official Dolby, DTS, HDR10+ and Blu-ray marks and streaming service logos instead of the pack's images.
- [Badge Placement](setting:tvos_settings_badge_placement) (Top or Bottom): badges and file size above or below the details.
- [Badge Size](setting:tvos_settings_stream_list_badge_size) (Small, Default, Large), [Badge Spacing](setting:tvos_settings_manage_badges_spacing) (Tight, Default, Loose).
- [Badges per Card](setting:tvos_settings_manage_badges_per_card) (at most 3, 4, 5, 6, 8, 10, or All): the last groups' badges give way first.
- [Add-on Logo](setting:tvos_settings_addon_logo): the source add-on's logo beside each stream.
- Groups: a pack's badges come in groups (resolution, HDR, audio…), shown on the card in the order of the list. Select a group to open it: [Show This Group](setting:tvos_settings_manage_badges_show_group) turns the whole group on or off, each badge can be turned on or off, [Reset Group](setting:tvos_settings_manage_badges_reset_group) turns it back on with all its badges in the pack's order. Hold Select on a group for more: Move (Up and Down move it, Select drops it), Move to Top, Move to Bottom.

## Problems
- **No badges**: add a badge pack (or turn on Nuvio Badges) and check that its groups are on. Badges match what the add-on writes about a stream; an add-on that writes little gets few badges. AIOStreams in Nuvio sends its own reading of each release, so its streams get badges even with a short description.
- **The list is cut off or too small**: try List Width Wide or Full, List Height Tall, a smaller Card Size or Text Size.
