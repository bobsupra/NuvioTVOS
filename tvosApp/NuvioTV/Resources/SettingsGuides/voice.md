# Voice Control
Say what you want instead of typing: "Shrek", "play Fargo season 2 episode 3", "what's on tomorrow", "subtitle settings". Works with the remote's microphone button, in English.
Where: Settings › Layout & Discovery › Voice Search.

## Speak to Nuvio

![Hold the button at once: the Apple TV's own Siri. Press it briefly first, then hold it and speak: Nuvio](images/voice-remote.png)

The microphone button is on the right side of the newer Siri Remote, and on the front of the older one. How you press it decides who listens:
1. Open Nuvio.
2. Press the microphone button **briefly** and let go. The Apple TV's search window opens.
3. **Hold** the same button and say what you want.
4. Let go. The words go to Nuvio, which shows at the top of the screen what it heard and what it did.

**Holding the button at once**, without the brief press, talks to the Apple TV's own Siri: it searches in all your apps, not in Nuvio.

Speaking to Nuvio works on every screen of Nuvio, during a video too.

## What It Needs
- **Siri** and **Dictation** turned on in the Apple TV's own Settings › General. Without them the brief press does nothing or asks to turn them on.
- **English**: set Siri's language to English there. Nuvio understands only English for now, whatever language Nuvio itself is in.
- A remote with a microphone button, or the Apple TV Remote in the iPhone's Control Center.

**No microphone button, or another language?** Turn on [Phone Remote](setting:phone_remote) and speak into your phone. It works without Siri, and the most common commands are understood in Czech too. See the Phone Remote guide.

## A Title Alone
Say only the name: "Naruto". Search shows the results, and when it's clear which title you mean, its page opens over them. Press Back to return to the results.
- "Shrek **movie**" looks only among movies, "Fargo **series**" only among series.
- "**search for** Naruto" stays on the results.
- "**open** Naruto" goes straight to the page.

**Names in another language:** your catalogs may show titles in your own language, but say the English name. "Godfather" finds "Kmotr" and "Home Alone" finds "Sám doma".

## Play at Once
"Play Shrek" starts the movie from the best stream, without the list of streams, even when you choose streams by hand otherwise. A series plays the episode you're at, and what you've started goes on where you stopped. Say "from the beginning" to start again.
When there is nothing Nuvio can play by itself, the list of streams stays open for you to choose.

## The First, the Latest, the Second
- "**The first** Shrek", "**the second** Shrek", "Shrek 2", "**the latest** Shrek": the movie of that number, or the newest one already out.
- "Batman **1989**": the movie from that year.
- "Fargo **season 2 episode 3**", "**the latest episode** of The Simpsons", "**a random episode** of Friends".
- "LOTR", "GOT", "AOT": common short names.
All of them work alone, and with "play" in front they play at once.

## Several Titles with One Name
"Fargo" is a movie and a series. [Several Titles with One Name](setting:tvos_voice_same_name) decides:
- **Best known** (as it comes): opens the most popular one. One you're watching comes first.
- **Choose in Search**: shows the results and lets you choose.
When two are about equally known, Nuvio always lets you choose. Adding "movie", "series" or the year settles it.

## During a Video
"Pause", "next episode", "skip intro", "go back 10 seconds", "go to 45 minutes", "turn on subtitles", "try another source", "double speed" and more work without leaving the video. Any other command ends the video first, saves where you were and does what you said: "search for Naruto" closes the video and shows the results.

## All Commands

![Settings › Layout & Discovery › Voice Search › All Commands](images/voice-all-commands.jpg)

[All Commands](setting:tvos_voice_commands) lists everything you can say, in Nuvio on your TV. Write a word into **Find a Command**, for example "movie", and it shows every command about movies; the buttons below it choose a chapter. Select a command to try it.
You can also say "**what can I say**", or "what can I say about subtitles".
The same list is in the Voice Commands guide.

## Your Own Commands

![Settings › Layout & Discovery › Voice Search › Custom Commands](images/layout-discovery-voice-search-custom-commands.jpg)

1. Open [Custom Commands](setting:tvos_voice_shortcuts) and select **Add a Command**.
2. **When I Say**: a phrase of your own, "movie night". Two words or more are heard best.
3. **Nuvio Should**: open a catalog, a setting or a title, play a title, search, continue watching or open a screen.
4. Choose which one, then **Save**.
Your commands come before everything Nuvio understands by itself.

## Only Search
Set [What You Can Say](setting:tvos_voice_mode) to **Search only** and everything you say is searched for, with no commands. "Settings" then finds a title of that name.

## Problems
- **Siri answers instead of Nuvio**: the button was held at once. Press it briefly, wait for the search window, then hold it.
- **Nothing happens after the brief press**: turn on Siri and Dictation in the Apple TV's Settings › General.
- **It heard something else**: Nuvio shows what it heard at the top of the screen. Say the whole name, or add "movie" or the year.
- **It opened another title**: say "movie" or "series" or the year with it, or set [Several Titles with One Name](setting:tvos_voice_same_name) to **Choose in Search**.
- **"No catalog called … on Home"**: only catalogs, folders and rows shown on your Home screen can be opened by voice.
- **Changing a setting**: Nuvio opens the setting, it never changes one by voice.
