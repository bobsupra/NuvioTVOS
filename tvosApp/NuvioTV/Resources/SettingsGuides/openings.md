# Themeprint: Openings, Endings and Credits

Where: Settings › Playback › Chapters & Skip › [Themeprint](setting:tvos_settings_themeprint). One window has it all: how it works, the switches for TV shows and for movies, and sharing. There is nothing to set up.

**Themeprint** is what Nuvio finds by itself in the very file you play, even when nobody has marked it:
- **In episodes and anime movies** it knows the opening and the ending by the sound of the song. When nothing tells an episode's ending, it finds the closing credits by the picture.
- **In movies**, anime movies too, it finds the closing credits by the picture, with the scenes between them and after them.

**The main advantage: the times fit the very file you play.** Nuvio doesn't rely on a time somebody wrote down for another release. It looks for the song or the credits in your file, so the Skip button is where they really are, whichever release you have.

**It works for anime and for ordinary series.** The difference is only where the first fingerprint comes from:
- **Anime** have theirs ready in the database, so it works from the first episode.
- **Ordinary series** have no such collection anywhere we know of. Nuvio learns the opening from the episodes you watch, and with [sharing](setting:tvos_settings_themeprint) on it passes it on, so the next viewer has it from the first episode. Until then the times come from IntroDB, if it has them. Which time goes first is under "Anime and ordinary series" below.

![Settings › Playback › Chapters & Skip › Themeprint](images/playback-chapters-skip-themeprint.jpg)

## The window

![The Themeprint window: TV shows and anime, movies, and sharing](images/themeprint.jpg)

| Switch | At first | What it does |
|---|---|---|
| [Openings and Endings by Sound](setting:tvos_settings_opening_by_sound) | On | Listens to the episode while it plays and finds the opening and the ending |
| [Look Through the Whole File](setting:tvos_settings_opening_ahead) | Off | Finds them right after the start, over a second connection |
| [Credits and Scenes Between Them by Picture](setting:tvos_settings_credits_by_picture) | On | Looks at pictures of the movie's end and finds the credits |
| [Look Right After the Start](setting:tvos_settings_credits_ahead) | Off | Looks half a minute after the start. Off, it looks only 25 minutes before the movie ends |
| [Offer to Mark by Hand](setting:tvos_settings_offer_marking) | On | Shows a button in the place of Skip when nobody knows the opening, the ending or the credits, see "Mark it by hand" |
| **Share Anonymously**, **Share with GitHub**, **Don't Share** | Anonymously, once you have seen the window | Whether others get what your Apple TV found, and how |

Nuvio shows the window by itself once: on Home, or after the first episode or movie in which it found something.

## What you get
- **Skip Intro** and **Skip Ending** in episodes and anime movies that had no button before, and **Skip Credits** or **Skip to Post-Credits** in movies.
- Automatic skipping works with them as well: [Intro / Opening](setting:auto_skip_intro) and [Outro / Ending](setting:auto_skip_outro) (both off). An opening only two episodes have told so far gets just the button: they can share a scene too, so nothing is skipped by itself until a third episode has it.
- So do the colors on the timeline: [Opening & Ending on the Timeline](setting:tvos_settings_timeline_segments) (off).
- By voice: "skip intro", "skip credits", "go to the opening" to hear it after all, even after it was skipped, and "skip to the post-credits scene".

## How it works

![The same opening in two releases of one episode: a time written down for one is off in the other, the song is found in both](images/openings-how-it-works.png)

Releases of the same episode often start differently: a studio logo, a recap, a few seconds of black. A time somebody wrote down for one of them is then off in another. The song is the same in all of them, so Nuvio looks for the song:
1. You play an episode. If Nuvio knows this very file already, because you played it before or another viewer shared it, the opening and the ending are marked right away. Another viewer's times are still checked by the sound.
2. If not, it gets the fingerprints of this anime's songs: one small file, usually about 50 KB.
3. While you watch, the Apple TV compares the episode's sound with them, up to a minute and a half ahead of the picture, and minutes ahead when more of the file is downloaded. The button is usually ready long before the song begins.
4. The times it finds are remembered. The next time you play the file, they are there from the start.

**A fingerprint** is a short description of how a song sounds: which of its tones stand out, and when. Nuvio makes and compares it with a program of its own. The song can't be played back from it. The comparing happens on your Apple TV, and nothing you play is recorded.

## What it knows
| What you watch | Where the fingerprint comes from | Works from |
|---|---|---|
| Anime | Nuvio's database: over 5,000 anime with over 14,000 openings and endings | The first episode |
| Anime that isn't in the database yet, such as a new season | AnimeThemes.moe: Nuvio downloads the short song once, makes the fingerprint itself and deletes the song | The first episode |
| Anime movies | The same database: over 400 movies | The first time |
| Another series somebody shared | Nuvio's database | The first episode |
| A new season of a series whose opening is known from another season | The same database, or your own Apple TV | The first episode, if the season kept the opening |
| Any other series, and an anime so new that AnimeThemes has no song yet | Your own Apple TV learns the opening from the episodes you watch | The second or third episode |

- **Openings** are looked for in the first 15 minutes.
- **Endings** are looked for in the last 8 minutes of an episode and the last 15 of a movie. An anime's ending has a fingerprint, an ordinary series' music is learned from the episodes you watch. Where no song, no chapter and nobody else tells the ending, the picture does, see "Episodes: the ending by the sound and the picture".
- Specials (season 0), trailers and live TV are left out. Other movies have no song to know: their credits are found by the picture, see "Movies: closing credits by the picture".
- **In an anime movie both work together.** The song gives the opening and, while nothing better is known, the ending. Once the credits are found by the picture, the button goes to their end, and a scene after them still plays.
- An anime is found by its number at AniList, Kitsu, AniDB or MyAnimeList, which most anime catalogs give. The database knows all four, so nothing has to be converted. With an IMDb number Nuvio looks the anime up in its own tables.

### How it learns an opening
- When two episodes of a season share the same music for at least 30 seconds, Nuvio takes it for the opening. Often that already helps during the second episode, otherwise from the third on.
- **A third episode confirms it.** Two episodes can share another scene as well, such as a recap or a flashback. The button is there from the second episode, but the opening is shared with others only after a third one had the same music too.
- An episode with a marked opening teaches it right away. No third one is needed then.
- **The middle may change.** Some title sequences are a few seconds longer or shorter from episode to episode, with the same music before and after. Nuvio knows the opening by both parts and puts the end of the button right as soon as it hears the second one, up to 15 seconds earlier or later.
- Every season is learned on its own, because the opening often changes. The order you watch in doesn't matter.
- **A season nobody knows yet** is first compared with the openings of the other seasons, the nearest ones first. The button comes a few seconds after the opening begins in the loaded sound, usually before you see it. If the season has a new opening, or a new recording of the old one, two of its episodes tell it as above.
  - **It may be shorter in the new season.** So until Nuvio has heard where it ends, a skip goes only as far as the song was heard, and never into the story. When little of the video is loaded, one press skips it in a few steps. It isn't skipped by itself until then.
  - **It may be longer in the new season.** The first episode can't tell, so its button ends where the opening ended before. The second one compares both episodes and puts the end right, for the rest of the season as well. The opening is shared with others only after that.

## See what's in the database
[The database's page](https://david325345.github.io/nuvio-openings/) shows every anime Nuvio knows with its poster, its openings and endings, and which episodes somebody has already checked in Nuvio. Search for a title or a song to see whether yours is there.

![Scan the code with your phone, or open the address on a computer](images/openings-database-qr.png)

## Which time is used
What you marked by hand always goes first, then what another viewer marked by hand in the very same file. After those several sources can know the opening. Nuvio takes the first of these that has it:
1. **Plex's markers**, when you play from Plex: measured on that very file.
2. **The file's own chapters**, when one is named like an opening or an ending ("OP", "Opening", "Intro", "Ending"). In some files the chapter of an episode's ending stands a few cards after the first one. Nuvio looks at a few pictures before it, and when the credits have begun on black by then, **Skip Ending** starts with the first card. With sharing on, the database gets that time too, and nobody else with the same file has to look.
3. **The sound**, recognized in this very file: now, or when you played it before.
4. **Another viewer's times** for the very same file, shared with a GitHub account.
5. **Another viewer's times** for the very same file, shared without an account.
6. **IntroDB**: times people entered. They fit when your file starts the same way as theirs.
7. **Anime Skip**, when it's on: times people entered at anime-skip.com, for the parts IntroDB has none for.
8. A guess from the season's other episodes.

So a time from another viewer or from IntroDB is there from the start, and when Nuvio hears the song somewhere else, it moves the button there by itself. That needs a fingerprint of the song. In a series without one, or when the episode plays another song, the marked time stays until you say it's wrong.

### Anime and ordinary series
The order above is the same for everything. But an ordinary series has no fingerprint at first, so in practice it looks like this:

| | Anime | Ordinary series |
|---|---|---|
| **The first episode** | The sound: the fingerprint is ready | Another viewer's times or fingerprint if somebody shared them, otherwise IntroDB |
| **The second episode** | The sound | The same. If nobody has a time, the opening the first two episodes share |
| **From the third episode on** | The sound | The sound, once Nuvio has learned the opening; IntroDB where it hasn't |
| **The ending** | The sound; the picture if no song is known | The file's chapters, another viewer's times or IntroDB; if none of them has it, the music of the season's other endings, then the picture |

- **IntroDB comes last, but it isn't switched off.** Its time is there from the start of the episode, and it stays until Nuvio hears the song somewhere else in this very file.
- **Two episodes aren't enough to overrule IntroDB.** When the music that only two episodes share is somewhere else than IntroDB says, IntroDB's time stays. A third episode with the same music decides.
- **The file's own chapters go before all of it**, in anime and in ordinary series alike.
- **The order can't be changed in Settings**, and there is no separate switch for anime. To use only chapters and IntroDB, turn [Openings and Endings by Sound](setting:tvos_settings_opening_by_sound) off; that goes for anime as well, and no openings are shared then.

### Recaps and previews
These have no song of their own, so the sound of other episodes can't tell them. A recap comes from the file's chapters, from Plex, from IntroDB or from another viewer, the preview of the next episode only from the chapters:
- A chapter named "Recap", "Previously on", "Last Time" or the same in another language gives you **Skip Recap**. With [Recap](setting:auto_skip_recap) on, it's skipped by itself.
- With sharing on, where a recap is and its fingerprint go to the database. Whoever plays another file of the same episode with the same audio gets **Skip Recap** too, even when that file has no chapters: Nuvio finds the recap there by its sound.
- A chapter named "Preview", "Next Episode", "Next Time" or the same in another language gives you **Skip Preview**. There is only the button: nothing skips a preview by itself.
- By voice: "skip recap" and "skip preview".

## Movies: closing credits by the picture

![The Themeprint window: Credits and Scenes Between Them by Picture](images/themeprint-credits-by-picture.jpg)

[Credits and Scenes Between Them by Picture](setting:tvos_settings_credits_by_picture), on by default. A movie's credits have no song Nuvio could know, so it looks at them instead.
1. If you played this file before, or another viewer shared its credits, the times are there from the start and nothing is looked for.
2. If not, Nuvio waits until about 25 minutes of the movie are left and it has played for half a minute without a jump. Then it reads single pictures of the movie's end over a second connection, usually 20 to 100 MB, and finds the rows of names in them. All of it happens on your Apple TV.
3. The **Skip Credits** button is there when the credits begin. A scene between the credits or after them isn't skipped: the button ends where it begins, and comes back when the credits go on.

- **It works the Apple TV harder**, usually for a minute or so, with some files longer. Playback goes first: a jump stops the search, and it goes on where it was.
- **It can look sooner.** Turn on [Look Right After the Start](setting:tvos_settings_credits_ahead) and Nuvio looks half a minute after the start already, so the credits are on the timeline early.
- **It never starts when memory is short**, and it stops when memory runs low. The movie plays on as if nothing happened.
- **There is only the button.** Nothing skips these credits by itself, not even with [End Credits](setting:auto_skip_movie_credits) on.
- **Which time goes first in a movie**: what the picture showed, then chapters, Plex and IntroDB. Those are used until Nuvio has found the credits, when it finds none, and when you turn this off.
- **The start can be a few seconds off**, because only some pictures of a file can be read by themselves. Credits written into the last scene, or in letters that can't be read, may be found late or not at all.
- It works for movies of 40 minutes and more that play in Nuvio's own player, AetherEngine.

## Episodes: the ending by the sound and the picture
Nobody has fingerprints of ordinary series' endings. When neither the database, the file's chapters nor IntroDB tells where an episode ends, Nuvio finds it by itself:
1. **The sound goes first.** Some series play the same music under every ending. Nuvio learns it from an episode whose ending is known, and in the season's next one it only listens to a few seconds around the place where the credits should begin. That takes a moment and hardly any memory.
2. **Then the picture.** Many series end with another song every time, and the first episode has nothing to compare with. There Nuvio looks for the closing credits just like in a movie. When three episodes in a row ended with different music, the sound isn't asked any more.

This is what happens while you watch:
1. It looks when about 20 minutes of the episode are left, in a short episode after its first half, and after half a minute without a jump. With [Look Through the Whole File](setting:tvos_settings_opening_ahead) on, it looks right after the start.
2. **Skip Ending** comes when the credits begin, together with **Next Episode**. A scene between the credits isn't skipped, there it says **Skip Credits**.
3. When the episode is over, the time goes to the database with the opening, if you share. The next viewer of the same file has it from the start.

- **There is only the button.** Nothing skips an ending found this way by itself, not even with [Outro / Ending](setting:auto_skip_outro) on.
- As soon as something better tells the ending, such as the song of an anime, that time is used.
- It belongs to [Openings and Endings by Sound](setting:tvos_settings_opening_by_sound): with that off, episodes aren't looked at either. The switch for movies doesn't change it.
- **Ending Doesn't Fit** on an ending the sound told: Nuvio forgets this season's endings and looks at the picture instead.
- It works for episodes of 10 minutes and more that play in Nuvio's own player, AetherEngine. The picture is never looked at when memory is short.

## How far ahead it listens
As far as your Apple TV has downloaded the video. So how early the button is ready depends on what you play:

| What you play | How far ahead |
|---|---|
| A video you played before, or another viewer shared | Everything, from the start |
| An ordinary link | Up to about 100 seconds with the larger choices of [Buffer Profile](setting:tvos_settings_buffer_profile), about 16 seconds with the smallest |
| A link with [Hybrid Disk Cache](setting:tvos_settings_hybrid_disk_cache) on | As far as the disk cache has got, up to 10 minutes |
| Usenet | As far as its read-ahead has got: with [Read Ahead on Disk](setting:usenet_disk_read_ahead_title) on, often the whole episode after a while |
| A video in Downloads | At least as far as an ordinary link. It is read from the disk |
| Any of them in MPVKit ([Player Engine](setting:tvos_settings_player_engine)) | As far as MPVKit has loaded: half a minute from the disk or the disk cache, minutes from a link |

It doesn't matter whether the Apple TV has a hardware decoder for the video. Nothing more is downloaded for it: Nuvio listens to what is loaded anyway. The button is there as soon as the song is recognized. Nuvio then hears the opening to its end, in case it is longer or shorter in this episode, and stops.

Resuming in the middle of an opening works too: the button appears after a few seconds of the song.

### Look Through the Whole File

![The Themeprint window: Look Through the Whole File](images/themeprint-look-through-the-whole-file.jpg)

[Look Through the Whole File](setting:tvos_settings_opening_ahead) (off) finds the opening and the ending of an ordinary link sooner, often within the first minute. Nuvio then doesn't wait until the song is loaded: it reads a few seconds of sound here and there in the file, until it hears the song.
- **It needs a fingerprint**, so it helps with anime, with series somebody shared, and from the second or third episode of the others.
- **It opens a second connection** to the file, just like [Previews Beyond the Buffer](setting:tvos_settings_seeking_preview_beyond_buffer), and only while enough of the video is loaded. If the service refuses it, Nuvio stops trying.
- **It downloads a bit more**: about 10 MB for each place in a 1080p episode, usually a few places.
- **When it's off**, Nuvio reads ahead like this only while you have paused.

Leave it off if your service allows only one connection at a time, or if you pay for the data. Torrents and HLS streams are never read this way, and neither is anything in MPVKit.

## When the button is in the wrong place
Tell Nuvio, and it looks for the right one. While the Skip button is on the screen:
1. Hold it. Under the button it says **Hold if it doesn't fit** when **Themeprint** is on; holding works without it too.
2. Choose the red **Opening Doesn't Fit** there. For an ending it is **Ending Doesn't Fit**, for a movie's credits and the scenes between them **Credits Don't Fit**, for a recap or a preview **Doesn't Fit**.

![The Skip button held in the player, with the red Opening Doesn't Fit and Mark by Hand next to it](images/openings-hold-skip.jpg)

The same is in the player under **•••** › **Speed** › **Options**, also when the button is gone. There you take it back too: press the row with the check mark once more. A recap or a preview has no row there and comes back the next time you play the file.

![Options in the player, with the red rows Opening Doesn't Fit and Ending Doesn't Fit, and Mark by Hand](images/openings-does-not-fit.jpg)

What happens after **Doesn't Fit** (to put the time right yourself, choose **Mark by Hand**, see below):
- The wrong time is gone, and Nuvio won't use it for this file again.
- If another source has a time, that one is used, and you can refuse it in the same way. If there is none, the row has a check mark.
- Nuvio goes through the sound it has heard so far and goes on listening. In a series without a fingerprint, two episodes of the season tell the opening together, once it's over.
- What it finds is remembered for this file, and with sharing on it's sent as a correction.
- With sharing on, the wrong time goes to the database as well, with what told it and where you were in the video, and is listed on the Themeprint website. That way the mistake can be made again and put right. A movie's goes at once, an episode's when it is over, so one you take back before that isn't sent.
- Credits found by the picture aren't looked for again until Nuvio learns to look better. With sharing on, the database marks the time as wrong, so nobody else gets it.

By voice: "the opening doesn't fit", "the ending is wrong", "the credits don't fit".

Pressed by mistake? While the row has a check mark, press it again and everything you refused in this episode is back.

To see which source supplied the time (Sound, Picture, Shared, You, By Hand, Chapters, Plex, IntroDB, AnimeSkip), turn on [Show Skip Source](setting:tvos_settings_show_skip_source) in Settings › Advanced › Diagnostics. It adds the source label to the Skip button and shows the time range and source under **Opening Doesn't Fit**, **Ending Doesn't Fit** and **Credits Don't Fit**.

## Mark it by hand
When nobody knows the opening, the recap, the ending or the credits, or the time is off, set it yourself. You see the video's own pictures while you do it, so it takes a few presses.

![Marking an ending: the picture, the time line, the pictures around it and the three steps](images/openings-mark-by-hand.jpg)

There are three ways to it:
- **Mark Opening or Recap**, **Mark Ending** or **Mark Credits** in the place of the Skip button. It comes by itself when Nuvio has stopped looking and found nothing, with the player's controls. To do without it, turn [Offer to Mark by Hand](setting:tvos_settings_offer_marking) off.
- Hold the **Skip** button and choose **Mark by Hand**.
- **•••** › **Speed** › **Options** › **Mark by Hand**, at any time.

Then:
1. Choose **Recap**, **Opening**, **Ending** or **Scene in the Ending**; in a movie **Credits** or **Scene in the Credits**.
2. Press left and right until you are near the beginning. Hold them to go faster, press up for bigger jumps: 20 or 30 seconds, 1 or 5 minutes.
3. Press down until the jump is **1 s** and find the exact second.
4. Press OK. The same again for the end. An ending mostly goes to the end of the episode: press OK right away then.
5. **Try It** plays the place and jumps like Skip would. **Save** keeps it, **Change** goes back.

- **The video waits while you mark**, and goes on where it was. Back always returns one step.
- **A scene between the credits**: mark the ending or the credits first, then **Scene in the Ending** or **Scene in the Credits**. Skip then stops before the scene and comes back after it.
- **It belongs to this very file**, and it goes before everything else Nuvio knows. Automatic skipping goes by it as well.
- **The next episodes find it by themselves.** Nuvio learns the opening's music from what you marked, and an ending's when no scene is in it. In a movie there is nothing to learn, and no other episode has the same recap.
- **A recap helps other files of the same episode.** With sharing on, how it sounds is sent when you leave the episode, and Nuvio finds it by that in another release.
- **With sharing on, it is sent at once**, and whoever plays the same file has it from the start. The Themeprint website lists it under **Marked by hand**. A time that was there before and was wrong is sent as one that doesn't fit.
- **To take it back**, open **Mark by Hand** again and choose **Remove My Times**. What Nuvio found is used again, and the database forgets yours.
- **No opening at all?** Choose **This Episode Has No Opening** there, and Nuvio stops offering to mark one in that episode. When you know that no episode has one, **This Season Has No Opening** says it for the whole season. With sharing on, it stops for everybody once two viewers have said the same. Nothing else changes: when an opening turns up after all, Skip comes as always. The same button takes it back.
- **Another viewer's mark is wrong?** **Doesn't Fit** works for it like for any other time.
- It works in Nuvio's own player, AetherEngine, for videos longer than 5 minutes, not for live TV.

By voice: "mark the opening", "mark the recap", "mark the credits by hand", "mark by hand", "remove my times".

## Share what your Apple TV found

![The Themeprint window: Share Anonymously, Share with GitHub, Don't Share](images/themeprint-sharing.jpg)

**Please share, whoever you are.** Every opening and every movie's credits in the database are there because somebody's Nuvio found it and passed it on. It costs you nothing, you don't have to do anything for it, and the next person who plays the same file has the Skip button right from the start. The more of us share, the better it works for everyone, you included.

Sharing in [Themeprint](setting:tvos_settings_themeprint) sends what your Apple TV found to Nuvio's [public database on GitHub](https://github.com/david325345/nuvio-openings), where every Nuvio can use it. **Nothing is sent before Nuvio has shown you that window**, once on Home or after the first episode or movie in which it found something. From then on sharing is on, without an account, unless you choose **Don't Share** there. You can change it at any time.

### How it helps everybody
In short:
1. Somebody plays a file nobody has shared yet. Nuvio looks for the opening and the ending as it plays.
2. When they leave the episode, Nuvio sends the times together with what tells the file: its size, length, languages and the hash of its name. The song's fingerprint goes with them if the database has none. The file itself is never sent, nor its sound.
3. Whoever plays the same file after that sees both right away.
4. Whoever plays another file of that episode starts at step 1, and then that file is known as well.

What that brings:
- **The same file**: whoever plays it after you has the button right from the start, without waiting for the sound.
- **Another file of the same episode**: the opening's fingerprint you sent finds the song there too, wherever it is. A recap's does the same, for that one episode.
- **The next episodes**: one fingerprint is enough for the whole season, as long as the opening stays the same. It is tried in the other seasons too.
- **Series that aren't anime**: nobody has their openings ready. The first viewer who shares one saves the others from learning it. It's sent once three episodes had the same music, so a scene that only two of them share doesn't get to the others. One known from another season is sent once a second episode has confirmed where it ends.

You don't have to do anything for it. You watch, and Nuvio sends what is new.

### Two ways to share
| | With a GitHub account (recommended) | Without an account |
|---|---|---|
| **What you need** | A GitHub account, which is free | Nothing |
| **Whom Nuvio believes** | These times first | These after them; the sound still checks them |
| **What others see** | The name of your GitHub account next to what you sent | Nobody's name |
| **Which way it goes** | Straight to GitHub | Through an inbox at Cloudflare, usually within a few hours |

**The GitHub account is the better way**, because everybody can see that a time comes from somebody. If you don't have an account, or don't want to use it for any reason, share without one: it helps just as well.

- **Share Anonymously** shares without an account. That's all.
- **Share with GitHub** opens a window with a QR code and a short code:
  1. Scan the QR code with your phone, or open **github.com/login/device** on a computer.
  2. Sign in to GitHub there and enter the code from the TV.
  3. Allow the app **Nuvio Openings** (**Authorize**). The code on the TV closes by itself, and the window shows **Signed in to GitHub as** with your name.
- **Don't Share** sends nothing. You can change your mind at any time in Settings.

![The sign-in window with the QR code, the code to enter and the address](images/openings-sign-in.jpg)

To change from one way to the other, open **Themeprint** and choose the other one. The check mark shows the way you share now.

From then on just watch. Nuvio sends what the database doesn't have yet when an episode ends or you leave it. If it can't be sent right then, Nuvio tries again after a later episode. Each profile chooses on its own.

### What is sent
| Sent | Why |
|---|---|
| The show, season and episode, with their numbers at IMDb, TMDB, TheTVDB, MyAnimeList, AniList, AniDB and Kitsu | To find the episode again |
| The file's size and length, and the languages of its audio and subtitles | To tell the same file from another release |
| The file's name as a hash | To tell the same file when an add-on doesn't say its exact size |
| Where the opening, the ending and the recap are, and what told it | So the button is right for the others |
| Where the closing credits are that the picture showed, or that there are none; for a movie also its number at IMDb and TMDB | So nobody else has to look for them |
| The times you marked by hand, or that you took them back | So the others have them from the start |
| That an episode or a season has no opening, if you said so | So the others aren't asked for one |
| That a shared time doesn't fit, if you said so and no other was found | So the others stop getting it |
| A time you said doesn't fit: the wrong start and end, what told it, where in the video you were and the player's engine. For credits found by the picture also the text Nuvio read in the pictures of the end | So the mistake can be made again and put right |
| The fingerprint of an opening or ending the database doesn't have | So it's recognized in other releases and episodes |
| The fingerprint of an episode's recap the database doesn't have | So it's recognized in other releases of that episode |
| Nuvio's version and the language of the audio you played | A dub can have a different opening |

**All of this is public**: with a GitHub account under the account's name, without one under no name at all. Nuvio may only write to that one database. It can do nothing else with your GitHub account.

### Who can see what
| Nobody can read | Anybody can see |
|---|---|
| The file's name: it's sent only as a hash, a row of 64 letters and digits it can't be turned back from | The name of your GitHub account, if you share with one |
| Where the file comes from: no link, add-on, service or key is sent | Which show and episode somebody sent something about, and when |
| Your Nuvio profile, your history, and what you watch without finding anything new | The file's size, length and languages |

The hash is there to recognize a file, not to hide it from somebody who has it: whoever has a file with the very same name gets the same hash.

GitHub shows an account's name, not yours: it can be any name you choose. If you don't want it next to an episode, share without an account.

**Without an account** something is kept so that false entries can be found and removed, if somebody ever sends them on purpose. It stays in the private inbox and is never published:
- **A random number** your Nuvio made for this. It has nothing to do with your Apple TV, your Apple Account or your Nuvio profile. The inbox keeps only a hash of it. With it the inbox can tell that two entries came from the same Nuvio, but not whose it is. Turn sharing off and the number is gone; turned on again, you get another one.
- **Your IP address as a hash** made with a secret key, for about 90 days. The address itself isn't written down.

In the public database two episodes you sent can't be connected with each other.

### Other releases of the same episode
Every episode comes in several releases, and the database keeps the times of each one on its own.
- **How a release is told**: by its size and length. If the size isn't known, by the name's hash, the length and the audio languages.
- **When yours isn't there**: the times of the other releases aren't used for it, because they could be off. Nuvio finds the opening by its sound instead: the fingerprint is the same for all releases.
- **What is sent then**: the times for your release, as a new record next to the others. Nothing is overwritten, and there is room for thousands of releases of a show.
- **A dub with its own song**: the original's fingerprint doesn't fit it. Two episodes in the same language teach Nuvio the dub's song, and its fingerprint is sent too. Each language has its own place in the database, up to four openings a season.
- **A release that runs a little faster** (25 instead of 24 pictures a second, common on European discs): the song is still recognized, but the end can be a few seconds off.

### Corrections, and when two viewers disagree
Each account has one vote for each file, and so has each Nuvio that shares without one. The two kinds are kept apart and never change each other's times.
- When two disagree about the times, nobody's are used until a third one decides. So one mistake can't spoil the button for everyone.
- **Opening Doesn't Fit** and **Credits Don't Fit** are votes as well. If Nuvio then finds the right place, that is sent as a correction. If it doesn't, it sends that the shared time is wrong, so the others stop getting it too.

### Turn it off
Choose **Don't Share** in **Themeprint**: Nuvio signs out of GitHub, forgets its random number and throws away what is waiting to be sent. What was sent already stays public. To take Nuvio's permission back at GitHub too, open github.com › **Settings** › **Applications**.

## Privacy without sharing
With sharing off, nothing about you or your files is sent. Nuvio only downloads a list of anime numbers and the show's file from GitHub and, when the show isn't there, the songs from AnimeThemes.moe. Like any website, those two see your IP address and which show's file was asked for. Turn off [Openings and Endings by Sound](setting:tvos_settings_opening_by_sound) and [Credits and Scenes Between Them by Picture](setting:tvos_settings_credits_by_picture) too, and neither is asked; sharing stops with them.

## Problems
- **The button came after the song had begun**: too little of the video was loaded ahead, or you jumped right before the opening. The next time you play the file, it's there from the start. A larger [Buffer Profile](setting:tvos_settings_buffer_profile) helps, and so does [Look Through the Whole File](setting:tvos_settings_opening_ahead).
- **No button in an anime**: the episode may use another version of the song or talk over it, the opening may be too new for AnimeThemes, or the add-on's numbers may point to another season.
- **No button in another series**: Nuvio needs two episodes of the season first, unless another season had the same opening. Openings under 30 seconds or with different music every time can't be learned.
- **No button at all**: it doesn't work in an external player, or while a Plex, Jellyfin or Emby server converts the video.
- **The button is in the wrong place**: the time most likely comes from IntroDB and was made for another release. Hold the button and choose **Opening Doesn't Fit**, see "When the button is in the wrong place".
- **There is no Opening Doesn't Fit in Options**: this episode has no opening marked, or [Openings and Endings by Sound](setting:tvos_settings_opening_by_sound) is off. Holding the Skip button works either way.
- **No Skip Ending in an episode**: with nothing else to go by, Nuvio needs the last 20 minutes and about a minute of calm playback to find the credits. Credits written over the last scene may not be found.
- **No Skip Credits in a movie**: the search starts when 25 minutes are left, needs about half a minute of calm playback, then a minute or so. With little free memory it doesn't start. Jumping right to the end leaves it no time; the next time you play the file, the credits are there if they were found.
- **Skip Credits came early or late, or a scene was skipped**: hold the button and choose **Credits Don't Fit**, see "When the button is in the wrong place".
- **"Nothing is sent from this Apple TV"**: the sign-in at GitHub has ended, or you chose how to share on another Apple TV only. Choose it in **Themeprint** here too.
- **"The code has expired"**: the code works for 15 minutes. Choose **Retry** for a new one.
- **"GitHub isn't answering"**: check the internet connection and choose **Retry**.
- **What you shared isn't in the database**: with a GitHub account it takes a few minutes, without one usually a few hours. Times that didn't match another viewer's wait for a third one, and an opening your Apple TV learned by itself is sent only after a third episode had it too.
- **There is no Skip Preview**: the file has no chapter named like one. Many releases don't.

## Thanks
The anime openings and endings, and everything known about them, come from [AnimeThemes.moe](https://animethemes.moe), a community that has collected them for years.
