# AI features and API keys

Some Nuvio features use an AI with your own API key: AI Subtitles (live translation), Surprise Me's AI suggestions and For You rows, and the Settings Assistant. Keys stay in this Apple TV's Keychain and never sync. Requests use your provider's quota.

## Getting a key
- **Gemini** (Google): create a free key in Google AI Studio (aistudio.google.com › Get API key). The free tier is enough for occasional use; each model has its own daily limit, shown in AI Studio (Flash-Lite models allow the most requests).
- **DeepSeek**: a key from platform.deepseek.com (paid, prepaid credit).
- **OpenRouter**: a key from openrouter.ai (many models; most are paid per use).
- **AI/ML API**: a key from aimlapi.com/app/keys (OpenAI-compatible API; offers Qwen 3.8 Flash, GPT Mini, and Claude Haiku 5.5).
Typing a long key with the remote is slow: an iPhone near the Apple TV offers to type for it, so you can paste the key.

## AI Subtitles
Where: Settings › Integrations › AI Subtitles › AI Subtitle Translation. Translates the subtitle you're watching, line by line, while you watch; the original stays on screen until each translation is ready.

![Settings › Integrations › AI Subtitle Translation › AI Provider › Provider](images/integrations-ai-subtitle-translation-ai-provider-provider.jpg)

- [Provider](setting:settings_ai_subtitles_provider) (Gemini or OpenRouter), the provider's API key, and [Gemini Model](setting:settings_ai_subtitles_gemini_model) (fast, affordable Gemini and Gemma models) or [OpenRouter Model](setting:settings_ai_subtitles_openrouter_model).
- [Enable AI Translation](setting:settings_ai_subtitles_enable) (off): when off, no subtitle text leaves this Apple TV.
- [Translate To](setting:settings_ai_subtitles_translate_to) (default Preferred Subtitle, the first of your preferred subtitle languages, or a language).
- [Auto-select Mode](setting:settings_ai_subtitles_auto_select) (on): starts translating by itself on compatible playback.
- [Strip Hearing-impaired Annotations](setting:settings_ai_subtitles_strip_annotations) (on): leaves sound and music annotations out of the translation.

## Surprise Me
Where: Settings › Integrations › Surprise Me. A tab that suggests movies and series you haven't seen, chosen for your taste, learned from this profile's history, library and Continue Watching.

![Settings › Integrations › Surprise Me › Tab › Show Surprise Me](images/integrations-surprise-me-tab-show-surprise-me.jpg)

- [Show Surprise Me](setting:surprise_me_show_tab): adds the tab to the sidebar or top bar (asks first).
- Where suggestions come from: [Suggest](setting:surprise_me_content) (All, Movies, Series): with All, more of what you watch most.
- [Learn from connected trackers](setting:surprise_me_use_trackers) (on): refreshes Trakt, Simkl, MDBList and WeTrakr history when the tab opens, at most every 30 minutes.
- [Find titles on TMDB](setting:surprise_me_use_tmdb) (on; needs TMDB with a key): adds TMDB's recommendations and well-rated titles in your favourite genres, not only your Home catalogs.
- AI (optional): [AI Provider](setting:surprise_me_ai_provider;group=surprise_me_group_ai) (Off, Gemini, DeepSeek, OpenRouter, AI/ML API), the API key (Surprise Me falls back to the Gemini or OpenRouter key saved for AI Subtitles) and [Model](setting:surprise_me_ai_model;group=surprise_me_group_ai). The AI learns your taste from your whole history, chooses among the titles found and suggests others, each with a reason. Its own suggestions are checked on TMDB, so nothing that doesn't exist or that you've watched is shown.
- For You rows (need an AI provider with a key and TMDB): [Movies for you](setting:ai_catalog_movies_toggle), [Series for you](setting:ai_catalog_series_toggle), [Anime movies for you](setting:ai_catalog_anime_movies_toggle), [Anime series for you](setting:ai_catalog_anime_series_toggle) add rows at the top of Home, up to 30 titles each, refreshed once a day or after 10 new titles. [Refresh now](setting:ai_catalog_refresh) rebuilds them.
- What's sent to the provider: titles and years of what you watched, saved and are watching (up to 200), your genre shares and how you reacted to suggestions.

## Settings Assistant

![Settings › Integrations › Settings Assistant › AI › AI Provider](images/integrations-settings-assistant-ai-ai-provider.jpg)

Where: Settings › Integrations › Settings Assistant. Answers a question typed in the Settings search ("how do I set up AIOStreams?") after you select Ask AI, from the list of Nuvio's settings and these guides, and lists the settings it names. [AI Provider](setting:surprise_me_ai_provider;page=settingsAssistant), the key (shared with Surprise Me for the same provider) and [Model](setting:surprise_me_ai_model;page=settingsAssistant); [Update Guides](setting:settings_assistant_update_guides) downloads the guides again. With [Guides in Search](setting:settings_assistant_guides_in_search) off, the Settings search finds settings only (for the whole Apple TV); Ask AI still uses the guides. The provider gets your question, the settings' names and descriptions (not their values) and the guides.

Set it up (recommended: Gemini, free):
1. Get a free Gemini key in Google AI Studio (aistudio.google.com › Get API key).
2. In the Settings search, without AI set up, the first row is **Search with AI**: select it to go straight to Settings Assistant's [AI Provider](setting:surprise_me_ai_provider;page=settingsAssistant). Or open Settings › Integrations › Settings Assistant.
3. [AI Provider](setting:surprise_me_ai_provider;page=settingsAssistant): Gemini, then enter the key (an iPhone near the Apple TV offers to type it) and keep the default [Model](setting:surprise_me_ai_model;page=settingsAssistant).
4. Back in the search, type a question and select **Ask AI**: the answer and the settings it names appear above the results. Without AI the search still finds settings and the guides, by words.

## Problems
- **"The AI provider rejected the key"**: the key is wrong, deleted, or for another provider. Enter it again.
- **"The AI provider's limit is reached"**: wait (free tiers reset daily), or choose another model or provider.
- **No translation**: Enable AI Translation must be on with a key; the subtitle must be a text subtitle.
