# Nuvio guides on the web

The guides Nuvio shows in the Settings search (`tvosApp/NuvioTV/Resources/SettingsGuides`),
as a web page, with their pictures and optional AI answers using the visitor's own key
(Gemini or OpenRouter). The key stays in the visitor's browser and goes only to their AI
provider. No server, no analytics.

- `index.html`: the whole page.
- `vendor/`: marked 15.0.12 and DOMPurify 3.2.6 (their licenses beside them).
- `images/`: the guides' pictures (`![caption](images/name.jpg)` in a guide), 1920 wide,
  the setting in a gold frame. Nuvio downloads them from here when a chapter shows one;
  they aren't in the app. `voice-remote.png` is an animated PNG: Nuvio plays it, and its first
  frame says everything by itself.
- `images/zoom/`: the part of each picture around the frame, shown when a setting's name
  is selected on the page.
- `images/index.json`: which picture shows which setting (the setting's link in the guides).

`.github/workflows/settings-guides-pages.yml` publishes this folder with GitHub Pages after
every change on `main`, with the guides and `SettingsSearchIndex.json` next to it.
