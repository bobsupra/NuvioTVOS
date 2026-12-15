# tvOS & SwiftUI Best Practices for NuvioTVOS

## Focus Engine & Navigation Lifecycle

- **Native Button Styles over Gestures**:
  - Always implement interactive cards (posters, folders, catalog items) using native `Button(action: ...)` with `PosterCardButtonStyle()`.
  - Avoid `.contentShape() + .focusable() + .onTapGesture()` on cards, as it bypasses the tvOS focus engine and prevents reliable `.onChange(of: isFocused)` transitions.

- **Overlay Transitions & Deferred Preparation**:
  - When opening full-screen overlays (Details, Collection Folder, Cloud Library, Browse), set `focusWork.defersOverlayPreparation = true` and track `pendingOverlayRestoreCardID` to avoid premature focus locking before transition completion.
  - Implement `.onDisappear` on all modal/browse views to increment dismissal counters (`detailsDidDisappearGeneration &+= 1`), ensuring Home receives the unmount signal and unfreezes focus.

- **Focus Lock Safety & Fallbacks**:
  - Keep overlay focus safety unlock timeouts short ($\le$ 0.5s, never 3.0s) to prevent Apple TV remote input from freezing if a callback is missed.
  - In `HomeView.onChange(of: focusedCardID)`, directly complete focus restoration when the target card gains focus.

## View Hierarchy & Performance

- **Focus Windowed Layouts & Home Invariant**:
  - Always use `VStack` with Focus Windowing (`focusedRowIndex ± 2` mounting real rows and `Color.clear.frame` for off-screen rows) for Home catalog rows and Home Grid inside `ScrollView(.vertical)`. This prevents tvOS focus engine drops and scroll jitter while keeping memory low.
  - Maintain stable element identities (`id`) in `VStack` and `LazyHStack` to prevent focus jumping to the top of the row during re-renders.
  - Avoid heavy computations inside view body properties; offload to ViewModels on background actors.

- **Playback & Engine Integration**:
  - Keep `AetherEngine` and AVPlayer lifecycle handshakes responsive on main thread; ensure demux/mux operations remain on background dispatch queues.

## Settings Search & Guides

Whenever adding, renaming, moving, or removing a setting in `tvosApp/NuvioTV/Sources/UI/Settings/SettingsView.swift`:

- Add or update synonyms in `KEYWORDS` (and `SUBTITLE_OVERRIDES` if the row subtitle is computed via a helper) in `scripts/generate_settings_search_index.py`.
- Regenerate `tvosApp/NuvioTV/Resources/SettingsSearchIndex.json` by running `python3 scripts/generate_settings_search_index.py` (and verify with `--check`).
- Document the setting in the relevant guide(s) under `tvosApp/NuvioTV/Resources/SettingsGuides/*.md` using `[Setting Title](setting:<key>)` links and add discovery keywords to `tvosApp/NuvioTV/Resources/SettingsGuides/index.json` so both Settings Search and the Settings Assistant can find and explain it.
- Verify with `python3 scripts/link_settings_guides.py --check` and run `SettingsSearchIndexTests`, `SettingsGuidesTests`, and `SettingsAssistantTests`.
