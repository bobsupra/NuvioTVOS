import Foundation

enum VoicePlayerAction: Equatable {
    enum Panel { case subtitles, audio, speed, episodes, sources }

    /// Stop ends the video; close ends what is open over it first.
    case pause, play, stop, close, nextEpisode, previousEpisode, skipIntro, restart, nextChapter, previousChapter
    /// To where the opening or the ending starts, to watch it: also after it was skipped.
    case watch(PlaybackChapters.Kind)
    /// To the scene between or after the credits.
    case scene
    /// The time of the opening, the ending or the credits is wrong.
    case refuse(PlaybackChapters.Kind)
    /// Sets the times by hand: of the opening, the ending or a scene in it, or first asks which.
    case mark(SkipMarking.What?), removeMarks
    /// The player's own panel: subtitles, audio and speed, the episodes or the sources.
    case open(Panel)
    case faster, slower, normalSpeed, speed(Double)
    /// About the video, but nothing the player does: "mute". It goes on.
    case unknown
    case subtitles(Bool)
    /// Nil is the skip length from Settings.
    case skip(seconds: Double?, forward: Bool)
    case seek(seconds: Double)
}

/// What words spoken to the remote's microphone ask for: a template or, when none fits, a search
/// for the words as they are. English only.
enum VoiceCommand: Equatable {
    /// "Search for Naruto": the results.
    case search(VoiceTitleRequest)
    /// "Naruto", "Shrek movie": the results, and over them the title's page when one is clearly meant.
    case name(VoiceTitleRequest)
    case play(VoiceTitleRequest)
    /// "Open Naruto": its page. A catalog on Home comes before a title.
    case title(VoiceTitleRequest)
    /// "The Popular Movies catalog": a row or a folder on Home.
    case catalog(String)
    /// What to find in Settings ("" opens Settings), then the words with less taken off, as many
    /// settings begin with a command word ("Enable Kitsu", "Check Now", "Search").
    case settings([String], VoiceTitleRequest?)
    case open(Place)
    /// "What's on tomorrow": a day in the calendar.
    case calendar(VoiceCalendarRequest)
    case resume
    case player(VoicePlayerAction)
    /// "Play it" on a title's page: that title.
    case playThis
    /// "Season 2 episode 5" during a series or on its page.
    case playEpisode(VoiceTitleRequest.Episode)
    /// "Pause the download", during a video too: it goes on.
    case downloads(Downloads)
    /// "Download Inception": its sources, to choose the file. nil is the title on screen.
    case download(VoiceTitleRequest?)
    /// "What can I say about movies": the list of commands, those with the words when some follow.
    case commands(String)
    /// "Go back": closes what is open.
    case back
    /// "Never mind".
    case nothing

    enum Place: String { case home, search, library, calendar, liveTV, surprise, party, downloads }
    enum Downloads: Equatable { case pause, resume, stop }

    // MARK: Words

    private static let appNames = ["nuvio tv", "nuvio test", "nuvio"]
    private static let politeStarts = [
        "please", "hey", "ok", "okay", "can you", "could you", "would you", "can i", "could i", "i want you to",
        "i want to", "i wanna", "i would like to", "id like to", "i like to", "i need to", "lets", "let us", "let me", "just",
    ]
    private static let politeEnds = ["please", "for me", "right now", "now"]
    private static let openWords = [
        "open up", "open", "go back to", "go back", "go to", "go", "show me", "show", "take me to", "bring me to", "bring up", "pull up",
        "navigate to", "switch to", "jump to", "display", "launch", "view", "see",
    ]
    private static let playWords = [
        "start playing", "start watching", "continue playing", "continue watching", "continue with", "continue", "resume watching",
        "resume playing", "resume", "keep watching", "play me", "play", "watch", "stream", "put on", "start",
    ]
    private static let searchWords = [
        "search for", "search", "find me", "find", "look for", "look up", "where can i watch", "where can i find", "do you have", "is there",
    ]
    private static let resumePhrases: Set<String> = [
        "continue watching", "resume watching", "keep watching", "continue", "resume", "keep playing", "continue playing", "resume playing",
        "resume playback", "continue playback", "continue where i left off", "resume where i left off", "pick up where i left off",
        "play where i left off", "start where i left off", "carry on", "carry on watching", "play the last one", "play the last title",
        "what was i watching", "continue my show", "continue my movie", "continue the show", "continue the movie", "continue the series",
        "resume my show", "resume my movie", "resume the show", "resume the movie", "play", "next episode", "play next episode",
        "play the next episode", "watch the next episode",
    ]
    private static let backPhrases: Set<String> = [
        "go back", "back", "take me back", "close this", "close it", "close this page", "close the page", "go back one", "previous page", "previous screen",
    ]
    /// Only with a page open: "Close" and "Exit" are films as well.
    private static let closePhrases: Set<String> = ["close", "exit", "leave", "quit"]
    private static let playThisPhrases: Set<String> = Set(
        ["play", "watch", "start", "start playing", "start watching", "resume"].flatMap { verb in
            ["", " it", " this", " this one", " that", " the movie", " the film", " the series", " the show", " this movie", " this film", " this series", " this show", " the episode", " this episode"].map { verb + $0 }
        }
    ).union(["continue", "next episode", "play next episode", "play the next episode", "watch the next episode"]).subtracting(["watch"])
    private static let nothingPhrases: Set<String> = ["never mind", "nevermind", "cancel", "cancel that", "forget it", "forget that", "thank you", "thanks"]
    /// No title said, only that there should be one.
    private static let surprisePhrases: Set<String> = Set(
        ["play", "watch", "show me", "find me", "find", "pick", "put on", "start", "choose", "suggest", "recommend"].flatMap { verb in
            ["something", "something random", "something good", "something new", "something to watch", "anything", "a movie", "a film", "a show", "a series", "a tv show",
             "a random movie", "a random film", "a random show", "a random series", "a random title", "random", "some movie", "an anime", "a random anime"].map { "\(verb) \($0)" }
        }
    ).union(["", "a "].flatMap { a in ["movie", "film", "show", "series", "title", "anime"].map { "\(a)random \($0)" } })
        .union(["random", "what should i watch", "what to watch", "what can i watch", "what should we watch"])
    private static let commandsPhrases: Set<String> = [
        "what can i say", "what can i ask", "what can i do", "what can you do", "voice help", "commands", "voice commands", "all commands", "all voice commands", "list of commands",
        "what are the commands", "what are the voice commands", "which commands are there", "what commands are there",
    ]
    /// Pages of Settings: "open add-ons" is no title.
    private static let settingsPages: Set<String> = [
        "appearance", "layout", "integrations", "playback", "subtitle style", "advanced", "about", "account", "add-ons", "addons", "add ons", "plugins", "plug-ins",
        "home layout", "whats new", "debrid", "voice search", "custom commands",
    ]
    private static let places: [String: Place] = [
        "home": .home, "main": .home, "start": .home, "nuvio": .home,
        "search": .search, "search for": .search,
        "library": .library, "my library": .library, "the library": .library, "watchlist": .library, "my watchlist": .library,
        "watch list": .library, "my watch list": .library, "my list": .library, "saved": .library, "my saved titles": .library,
        "calendar": .calendar, "the calendar": .calendar, "my calendar": .calendar, "schedule": .calendar, "upcoming": .calendar,
        "upcoming episodes": .calendar, "upcoming shows": .calendar, "new episodes": .calendar,
        "live tv": .liveTV, "live television": .liveTV, "tv channels": .liveTV, "channels": .liveTV, "iptv": .liveTV, "tv guide": .liveTV,
        "downloads": .downloads, "download": .downloads, "my downloads": .downloads, "the downloads": .downloads, "download list": .downloads, "downloaded": .downloads,
        "downloaded movies": .downloads, "whats downloaded": .downloads, "what is downloaded": .downloads, "what have i downloaded": .downloads,
        "recordings": .downloads, "my recordings": .downloads, "delete downloads": .downloads, "delete my downloads": .downloads,
        "surprise me": .surprise, "surprise": .surprise, "watch party": .party, "the watch party": .party,
        "what is in my library": .library, "whats in my library": .library, "whats on my watchlist": .library, "whats on my watch list": .library, "whats on my list": .library,
    ]
    private static let downloadsNames = Set(["", "the ", "my ", "all ", "all the ", "all my ", "this ", "that "].flatMap { start in ["download", "downloads", "downloading"].map { start + $0 } })
    private static let downloadsVerbs: [(Downloads, [String])] = [
        (.pause, ["pause", "hold", "suspend"]),
        (.resume, ["resume", "continue", "continue with", "unpause", "restart", "start"]),
        (.stop, ["stop", "cancel", "abort", "end"]),
    ]
    private static let downloadWords = ["start downloading", "downloading", "download"]
    private static let downloadThisPhrases: Set<String> = Set(downloadWords.flatMap { verb in
        ["", " it", " this", " this one", " that", " the movie", " the film", " this movie", " this film", " the episode", " this episode"].map { verb + $0 }
    })
    private static let placeEnds = ["screen", "page", "tab", "menu"]

    private static let airingEnds = [
        "air", "airing", "on", "on tv", "come out", "coming out", "out", "be out", "be on", "be released", "released", "start", "starting", "premiere", "come back", "coming back",
        "return", "returning", "continue",
    ]

    private static let catalogWords = ["catalog", "catalogue", "catalogs", "row", "folder", "collection", "category", "list"]

    private static let settingsWords: Set<String> = ["settings", "setting", "preferences", "preference"]
    /// Verbs that mean a setting with no word "settings" said.
    private static let settingsVerbs = ["change", "adjust", "configure", "customize", "set up", "setup", "enable", "disable", "activate", "deactivate"]
    private static let switchVerbs = ["turn", "switch"]
    /// Words around the thing to find: "where is the … in the … menu".
    private static let settingsStarts: [String] = openWords + settingsVerbs + searchWords + [
        "edit", "check", "turn on", "turn off", "turn", "switch on", "switch off", "where is", "where are", "where", "what is", "what are",
        "how do i", "how to", "the", "my", "a", "all", "nuvio", "app", "for", "of", "about", "on", "in", "to", "and", "called", "named", "menu", "page", "screen",
        "section", "me",
    ]
    private static let settingsEnds = [
        "in the", "in my", "in nuvio", "in", "on", "of", "for", "the", "my", "menu", "page", "screen", "section", "tab", "option", "options", "please", "and",
    ]

    // MARK: Reading

    /// "Hey, movie night please" → "movie night".
    static func withoutPoliteness(_ heard: String) -> String {
        withoutApp(VoiceWords(heard)).dropping(starts: politeStarts).dropping(ends: politeEnds).text
    }

    /// - Parameters:
    ///   - onlySearch: no templates, everything is searched for.
    ///   - inPlayer: a video is on screen, so "pause" and "next episode" are about it.
    ///   - onPage: a page is open over the tabs, which "close" is about.
    ///   - onTitle: it is a title's page, which "play it" is about.
    ///   - onCalendar: the calendar is on screen, so "tomorrow" alone is a day in it.
    ///   - today: the day that "tomorrow" follows.
    init(
        heard: String, onlySearch: Bool = false, inPlayer: Bool = false,
        onPage: Bool = false, onTitle: Bool = false, onCalendar: Bool = false, today: CalendarDay = CalendarDay(date: Date())
    ) {
        let said = Self.withoutApp(VoiceWords(heard))
        guard !onlySearch else { self = .search(VoiceTitleRequest(title: said.text)); return }

        let words = said.dropping(starts: Self.politeStarts).dropping(ends: Self.politeEnds)
        for (action, verbs) in Self.downloadsVerbs {
            if let rest = words.after(verbs), Self.downloadsNames.contains(rest.plain) { self = .downloads(action); return }
        }
        if inPlayer || onTitle, Self.downloadThisPhrases.contains(words.plain) { self = .download(nil); return }
        if inPlayer, let action = VoicePlayerAction(words) { self = .player(action); return }
        if Self.nothingPhrases.contains(words.plain) || Self.nothingPhrases.contains(said.plain) { self = .nothing; return }
        if Self.backPhrases.contains(words.plain) || (onPage && Self.closePhrases.contains(words.plain)) { self = .back; return }
        if onTitle, Self.playThisPhrases.contains(words.plain) { self = .playThis; return }
        if inPlayer || onTitle, let episode = VoiceTitleRequest.episodeAlone(words.dropping(starts: Self.playWords + Self.openWords)) {
            self = .playEpisode(episode)
            return
        }
        if Self.resumePhrases.contains(words.plain) { self = .resume; return }
        if Self.surprisePhrases.contains(words.plain) { self = .open(.surprise); return }

        let target = words.dropping(starts: Self.openWords).dropping(starts: ["the"])
        if let place = Self.places[target.plain] ?? Self.places[target.dropping(ends: Self.placeEnds).plain] {
            self = .open(place)
            return
        }
        // "Watch TV", "start a watch party".
        if ["tv", "television", "live tv", "live television"].contains(target.plain), target != words || target.count > 1 { self = .open(.liveTV); return }
        if let rest = words.after(["watch", "play", "start", "put on"]), ["tv", "television", "live tv", "live television"].contains(rest.plain) { self = .open(.liveTV); return }
        if let rest = words.after(["start", "join", "create", "host", "open", "make", "begin"]), ["a watch party", "the watch party", "watch party"].contains(rest.plain) {
            self = .open(.party)
            return
        }
        if let day = VoiceCalendarRequest(words, onCalendar: onCalendar, today: today) { self = .calendar(day); return }
        // "When does One Piece air": its page has the date.
        if let title = words.after(["when is the next episode of", "when is the new episode of", "when does the next episode of", "when is the next"])
            ?? words.after(["when does", "when is", "when will", "when do", "when are"])?.before(Self.airingEnds) {
            self = .title(VoiceTitleRequest(title.dropping(ends: Self.airingEnds), saidWhole: said))
            return
        }
        if Self.commandsPhrases.contains(target.plain) { self = .commands(""); return }
        if let rest = target.after(Self.commandsPhrases.flatMap { ["\($0) about", "\($0) for", "\($0) with"] }) { self = .commands(rest.text); return }
        if words.after(Self.openWords) != nil, let page = [target, target.dropping(ends: Self.placeEnds)].first(where: { Self.settingsPages.contains($0.plain) }) {
            self = .settings([page.text], VoiceTitleRequest(title: said.text))
            return
        }
        // "How do I change the subtitle size".
        let asked = words.after(["how do i", "how can i", "how do you", "how to", "where do i", "where can i"])
        if let settings = Self.settings(asked.map { Self.isSettingVerb($0) ? $0 : words } ?? words, said: said) { self = settings; return }
        // "Open the Netflix folder", "Popular Movies catalog"; "the catalog Popular Movies".
        if let name = target.before(Self.catalogWords.flatMap { [$0, "the \($0)"] })
            ?? target.after(Self.catalogWords.flatMap { [$0, "\($0) called", "\($0) named"] }),
           words.after(Self.playWords) == nil {
            self = .catalog(name.text)
            return
        }
        if let rest = words.after(["restart", "replay", "rewatch", "start over"]) {
            var request = VoiceTitleRequest(rest, saidWhole: said)
            request.isFromBeginning = true
            self = .play(request)
            return
        }
        if let rest = words.after(["shuffle", "play random episodes of", "play random"]) {
            var request = VoiceTitleRequest(rest, saidWhole: said)
            request.kind = .series
            request.episode = .random
            self = .play(request)
            return
        }
        if let rest = words.after(Self.downloadWords) { self = .download(VoiceTitleRequest(rest, saidWhole: said)); return }
        if let rest = words.after(Self.playWords) { self = .play(VoiceTitleRequest(rest, saidWhole: said)); return }
        if let rest = words.after(Self.openWords) { self = .title(VoiceTitleRequest(rest, saidWhole: said)); return }
        if let rest = words.after(Self.searchWords) { self = .search(VoiceTitleRequest(rest, saidWhole: said)); return }
        self = .name(VoiceTitleRequest(said, saidWhole: said, isAlone: true))
    }

    private static func isSettingVerb(_ words: VoiceWords) -> Bool {
        words.after(settingsVerbs) != nil || words.plains.first.map(switchVerbs.contains) == true
    }

    /// "Settings", "subtitles settings", "settings for usenet", "find audio delay in settings",
    /// "change the subtitle size", "turn trailers off".
    private static func settings(_ words: VoiceWords, said: VoiceWords) -> VoiceCommand? {
        let whole = VoiceTitleRequest(title: said.text)
        if let index = words.plains.firstIndex(where: settingsWords.contains) {
            // "Play Setting Sun" is a title; "play back settings" is Settings › Playback.
            let last = words.dropping(ends: placeEnds).plains.last.map(settingsWords.contains) == true
            if !last, words.after(playWords) != nil { return nil }
            let before = words.prefix(index), after = words.suffix(words.count - index - 1)
            let about = before.dropping(starts: settingsStarts, keepsLast: false).dropping(ends: settingsEnds, keepsLast: false)
                + after.dropping(starts: settingsStarts, keepsLast: false).dropping(ends: settingsEnds, keepsLast: false)
            var queries = [about.text]
            // "Find iCloud Settings Sync in settings" has the word twice, "Check Now" ends politely.
            for words in [said, words] {
                for index in words.plains.indices where settingsWords.contains(words.plains[index]) {
                    for part in [words.prefix(index), words.suffix(words.count - index - 1)] {
                        for name in part.stripped(starts: settingsStarts, ends: settingsEnds) where !queries.contains(name.text) { queries.append(name.text) }
                    }
                }
            }
            return .settings(queries, about.count > 0 ? whole : nil)
        }
        if let first = words.plains.first, switchVerbs.contains(first), words.count > 2 {
            let rest = words.suffix(words.count - 1)
            for side in ["on", "off"] {
                if rest.plains.first == side { return .settings([rest.suffix(rest.count - 1).dropping(starts: ["the", "my"]).text], whole) }
                if rest.plains.last == side { return .settings([rest.prefix(rest.count - 1).dropping(starts: ["the", "my"]).text], whole) }
            }
            return nil
        }
        if let rest = words.after(settingsVerbs) {
            // "Change the subtitle language to Czech": the setting ends where the value begins.
            let end = rest.plains.firstIndex(of: "to") ?? rest.count
            let about = rest.prefix(max(end, 1)).dropping(starts: ["the", "my"])
            return .settings([about.text] + [rest.text, words.text].filter { $0 != about.text }, whole)
        }
        return nil
    }

    /// Drops "in Nuvio TV" at the end and "Nuvio TV for" at the start, which Siri leaves in
    /// ("Search Nuvio TV for Naruto" arrives as "nuvio tv for naruto").
    private static func withoutApp(_ words: VoiceWords) -> VoiceWords {
        words.after(appNames.flatMap { ["\($0) for", "search \($0) for", "search in \($0) for"] })
            ?? words.before(appNames.flatMap { ["in \($0)", "on \($0)", "with \($0)", "using \($0)"] })
            ?? words
    }
}

// MARK: - The player

extension VoicePlayerAction {
    private static let things = ["", " it", " this", " that", " video", " the video", " movie", " the movie", " episode", " the episode", " show", " the show", " playback"]
    private static func phrases(_ verbs: [String]) -> Set<String> { Set(verbs.flatMap { verb in things.map { verb + $0 } }) }

    private static let pauses = phrases(["pause"])
    private static let plays = phrases(["play", "start", "go", "resume", "continue", "unpause", "keep playing", "continue playing", "resume playing", "keep watching", "continue watching"])
    private static let closes: Set<String> = ["close", "close it", "close this", "exit", "go back", "back", "cancel", "never mind", "nevermind", "close the panel", "close the menu"]
    private static let stops = phrases(["stop", "stop playing", "stop watching", "close", "exit", "quit", "end", "leave", "turn off"])
    private static let nexts: Set<String> = [
        "next", "next episode", "the next episode", "play next", "play next episode", "play the next episode", "play the next one", "next one",
        "skip to next episode", "skip to the next episode", "go to next episode", "go to the next episode", "skip episode", "skip this episode", "start the next episode",
        "watch the next episode",
    ]
    private static let previouses: Set<String> = Set(
        ["", "play ", "watch ", "go to ", "go back to ", "start "].flatMap { verb in ["previous episode", "last episode", "episode before"].flatMap { ["\(verb)\($0)", "\(verb)the \($0)"] } }
    )
    private static let intros: Set<String> = Set(["intro", "opening", "recap", "preview", "credits", "outro", "ending", "introduction", "op", "song", "opening song", "opening credits", "end credits"]
        .flatMap { ["skip \($0)", "skip the \($0)"] }).union(["skip this", "skip this part", "skip it"])
    private static let songs: [(PlaybackChapters.Kind, Set<String>)] = [
        (.opening, ["intro", "opening", "introduction", "op", "opening song", "opening credits", "opening theme"]),
        (.ending, ["outro", "ending", "credits", "end credits", "ending song", "ending theme", "closing credits"]),
    ]
    private static let scenes: Set<String> = Set(["post credits", "post credit", "after credits", "after credit", "mid credits", "mid credit", "end credits", "end credit"].map { "\($0) scene" })
        .union(["post credits", "scene after the credits", "scene after credits", "scene in the credits", "scene between the credits", "scenes between the credits", "scene during the credits"])
    private static let askingForScene = ["is there a", "is there any", "are there any", "does it have a"]
    private static let misfits = ["doesnt fit", "dont fit", "does not fit", "do not fit", "doesnt match", "dont match", "does not match", "do not match", "is wrong", "are wrong", "is not right", "are not right",
                                  "is in the wrong place", "are in the wrong place"]
    private static let marking = ["mark", "set", "adjust", "correct"]
    private static let byHand = ["by hand", "manually", "myself"]
    private static let markedScenes: Set<String> = ["scene", "scene in the credits", "scene in the ending", "scene between the credits", "scene after the credits", "post credits scene"]
    private static let markedRecaps: Set<String> = ["recap", "summary", "previously on", "last time"]
    private static let unmarks: Set<String> = Set(["remove", "delete", "clear"].flatMap { ["\($0) my times", "\($0) my marks", "\($0) the times i set"] })
    private static let watching = ["go to", "go back to", "back to", "skip to", "skip back to", "skip ahead to", "jump to", "jump back to", "rewind to", "fast forward to",
                                   "play", "watch", "show", "show me", "replay", "dont skip", "do not skip", "i want to watch", "i want to see", "let me watch", "let me see"]
    private static let panels: [(Panel, Set<String>)] = [
        (.episodes, ["episodes", "the episodes", "episode list", "the episode list", "list of episodes", "all episodes", "other episodes"]),
        (.sources, ["sources", "the sources", "source", "the source", "streams", "the streams", "stream", "the stream", "other sources", "another source", "another stream", "a different source"]),
        (.subtitles, ["subtitles", "the subtitles", "subtitle", "captions", "the subtitle language", "subtitle language", "subtitle settings", "the subtitle settings", "options", "the options",
                      "player settings", "the player settings", "video settings"]),
        (.audio, ["audio", "the audio", "audio track", "the audio track", "audio tracks", "audio language", "the audio language", "the language", "language", "audio settings", "the audio settings"]),
        (.speed, ["speed", "the speed", "playback speed", "the playback speed"]),
    ]
    private static let panelVerbs = ["open", "show", "show me", "change", "choose", "select", "switch", "pick", "try", "find", "go to"]
    private static let unknowns: Set<String> = [
        "mute", "unmute", "mute it", "volume", "volume up", "volume down", "turn up the volume", "turn down the volume", "turn the volume up", "turn the volume down", "louder", "quieter",
        "make it louder", "make it quieter", "turn it up", "turn it down", "what is this", "who is this", "who is that", "who is in this", "whats this", "full screen", "fullscreen",
    ]
    private static let restarts: Set<String> = [
        "restart", "restart it", "restart the video", "restart the movie", "restart the episode", "start over", "start again", "start it over", "start from the beginning",
        "play from the beginning", "play from the start", "from the beginning", "go to the beginning", "go to the start", "go back to the beginning", "go back to the start",
        "rewind to the beginning", "rewind to the start", "skip to the beginning", "skip to the start", "jump to the beginning", "jump to the start", "back to the beginning", "back to the start",
        "go to 0", "go to zero", "replay", "replay it", "replay this", "play it again", "play again", "play this again", "watch it again", "watch again", "again", "repeat", "repeat it",
    ]

    /// "mark the opening", "set the credits by hand", "mark by hand". With another verb than "mark" only by hand.
    private static func mark(_ words: VoiceWords) -> VoicePlayerAction? {
        let plain = words.plain
        if byHand.contains(where: { plain == "mark \($0)" || plain == "mark it \($0)" || plain == "mark this \($0)" }) { return .mark(nil) }
        let isByHand = words.before(byHand) != nil
        guard isByHand || plain.hasPrefix("mark "), let rest = words.after(marking)?.dropping(ends: byHand).dropping(starts: ["the", "a"]).plain.replacingOccurrences(of: "-", with: " ") else { return nil }
        if markedScenes.contains(rest) { return .mark(.scene) }
        if markedRecaps.contains(rest) { return .mark(.recap) }
        return songs.first { $0.1.contains(rest) }.map { .mark($0.0 == .opening ? .opening : .ending) }
    }

    init?(_ words: VoiceWords) {
        let plain = words.plain
        if Self.restarts.contains(plain) { self = .restart; return }
        if Self.nexts.contains(plain) { self = .nextEpisode; return }
        if Self.previouses.contains(plain) { self = .previousEpisode; return }
        if Self.intros.contains(plain) { self = .skipIntro; return }
        if let song = words.after(Self.watching)?.dropping(starts: ["the"]).plain,
           let kind = Self.songs.first(where: { $0.1.contains(song) })?.0 { self = .watch(kind); return }
        if Self.scenes.contains(words.dropping(starts: Self.watching + Self.askingForScene + ["the"]).plain.replacingOccurrences(of: "-", with: " ")) { self = .scene; return }
        if let wrong = (words.before(Self.misfits) ?? words.after(["wrong", "thats the wrong", "that is the wrong"]))?.dropping(starts: ["the"]).plain,
           let kind = Self.songs.first(where: { $0.1.contains(wrong) })?.0 { self = .refuse(kind); return }
        if Self.unmarks.contains(plain) { self = .removeMarks; return }
        if let mark = Self.mark(words) { self = mark; return }
        if Self.pauses.contains(plain) { self = .pause; return }
        if Self.plays.contains(plain) { self = .play; return }
        if Self.closes.contains(plain) { self = .close; return }
        if Self.stops.contains(plain) { self = .stop; return }
        if ["next chapter", "skip chapter", "skip this chapter", "skip to the next chapter", "go to the next chapter"].contains(plain) { self = .nextChapter; return }
        if ["previous chapter", "last chapter", "go to the previous chapter", "go back a chapter"].contains(plain) { self = .previousChapter; return }
        for (word, on) in [("on", true), ("off", false)] {
            if ["turn \(word)", "switch \(word)"].flatMap({ ["\($0) subtitles", "\($0) the subtitles", "\($0) captions"] }).contains(plain)
                || ["turn", "switch"].flatMap({ ["\($0) subtitles \(word)", "\($0) the subtitles \(word)", "\($0) captions \(word)"] }).contains(plain)
                || ["subtitles \(word)", "captions \(word)"].contains(plain) { self = .subtitles(on); return }
        }
        if ["show subtitles", "show the subtitles", "enable subtitles", "show captions"].contains(plain) { self = .subtitles(true); return }
        if ["hide subtitles", "hide the subtitles", "disable subtitles", "no subtitles", "hide captions"].contains(plain) { self = .subtitles(false); return }

        for (panel, names) in Self.panels where names.contains(plain) || words.after(Self.panelVerbs).map({ names.contains($0.plain) }) == true {
            self = .open(panel)
            return
        }
        if Self.unknowns.contains(plain) { self = .unknown; return }
        switch plain {
        case "faster", "speed up", "speed it up", "play faster", "play it faster": self = .faster; return
        case "slower", "slow down", "slow it down", "play slower", "play it slower": self = .slower; return
        case "normal speed", "play at normal speed", "regular speed", "back to normal speed", "go back to normal speed": self = .normalSpeed; return
        default: break
        }
        // "Double speed", "play at 1.5 speed", "2x", "set the speed to two".
        let rate = words.dropping(starts: ["play", "watch", "it", "at", "set", "change", "the", "speed", "playback speed", "to"])
        let factor = rate.dropping(ends: ["speed", "times", "x"]).plain
        if rate != words && words.plains.contains("speed") || rate.before(["speed", "times", "x"]) != nil || (rate.count == 1 && factor.hasSuffix("x")),
           let value = ["double": 2, "half": 0.5, "one and a half": 1.5, "one and a quarter": 1.25][factor]
            ?? VoiceNumber.value(factor.hasSuffix("x") ? String(factor.dropLast()) : factor), value >= 0.25, value <= 4 {
            self = .speed(value)
            return
        }
        // "What did he say?"
        if words.count <= 6, words.plains.first == "what", words.plains.last == "say" { self = .skip(seconds: nil, forward: false); return }

        if let rest = words.after(["go to", "jump to", "skip to", "seek to", "move to", "go back to", "rewind to", "fast forward to", "skip back to", "skip ahead to", "skip forward to",
                                   "jump back to", "jump ahead to", "go forward to", "back to", "forward to", "start at", "start from", "play from"]),
           let seconds = VoiceNumber.seconds(rest.plains) {
            self = .seek(seconds: seconds)
            return
        }
        let ways: [(Bool, [String])] = [
            (false, ["skip back", "skip backward", "skip backwards", "go back", "go backward", "go backwards", "jump back", "jump backward", "jump backwards",
                     "move back", "seek back", "fast backward", "rewind", "back"]),
            (true, ["fast forward", "skip forward", "skip forwards", "skip ahead", "go forward", "go forwards", "go ahead", "jump forward", "jump forwards",
                    "jump ahead", "move forward", "seek forward", "forward", "skip"]),
        ]
        for (forward, starts) in ways {
            if starts.contains(plain) { self = .skip(seconds: nil, forward: forward); return }
            guard let rest = words.after(starts) else { continue }
            let amount = rest.dropping(starts: ["by", "the", "another", "about"])
            if ["a bit", "a little", "a little bit", "a few seconds", "bit", "little"].contains(amount.plain) { self = .skip(seconds: nil, forward: forward); return }
            if let seconds = VoiceNumber.seconds(amount.plains) { self = .skip(seconds: seconds, forward: forward); return }
        }
        // "Skip 30 seconds back", "5 minutes ahead".
        for (forward, ends) in [(false, ["back", "backward", "backwards"]), (true, ["forward", "forwards", "ahead", "further"])] {
            guard let rest = words.before(ends), let seconds = VoiceNumber.seconds(rest.dropping(starts: ["skip", "go", "jump", "move", "seek", "by"]).plains) else { continue }
            self = .skip(seconds: seconds, forward: forward)
            return
        }
        return nil
    }
}

/// Numbers and lengths of time as dictation writes them: "90", "ninety", "a minute and a half".
enum VoiceNumber {
    private static let words: [String: Double] = [
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11,
        "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20,
        "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90, "half": 0.5,
    ]
    private static let units: [String: Double] = [
        "s": 1, "sec": 1, "secs": 1, "second": 1, "seconds": 1, "m": 60, "min": 60, "mins": 60, "minute": 60, "minutes": 60,
        "h": 3600, "hr": 3600, "hour": 3600, "hours": 3600,
    ]

    /// `Double` reads "infinity", "nan" and "1e30" too: only what an `Int` holds is a number here.
    static func value(_ word: String) -> Double? { Double(word).flatMap(held) ?? words[word] }
    private static func held(_ number: Double) -> Double? { Int(exactly: number.rounded()) != nil ? number : nil }

    /// Seconds in "90 seconds", "1 minute 30 seconds", "five minutes", "1:30"; a bare number is seconds.
    static func seconds(_ said: [String]) -> Double? {
        guard !said.isEmpty else { return nil }
        if said.count == 1, said[0].contains(":") {
            let parts = said[0].split(separator: ":").map { Double($0) }
            guard parts.count > 1, !parts.contains(where: { $0 == nil }) else { return nil }
            let total = parts.reduce(0) { $0 * 60 + ($1 ?? 0) }
            return total >= 0 ? held(total) : nil
        }
        var total = 0.0, number: Double?, lastUnit: Double?
        var words = said.flatMap { $0.split(separator: "-").map(String.init) }
        // "Minute twenty" is where it is, not how long.
        if words.count == 2, let unit = units[words[0]], let value = value(words[1]), value >= 1 { return held(value * unit) }
        if words.first == "the" { words.removeFirst() }
        for word in words {
            if word == "and" || word == "of" { continue }
            if let unit = units[word] {
                total += (number ?? 1) * unit
                number = nil
                lastUnit = unit
            } else if word == "half" {
                // "Two and a half minutes"; "a minute and a half" is half of what was just counted.
                if number == nil, let lastUnit { total += lastUnit / 2 } else { number = (number ?? 0) + 0.5 }
            } else if word == "a" || word == "an" {
                continue
            } else if let value = value(word) {
                // "Twenty five" adds up.
                number = (number ?? 0) + value
            } else {
                return nil
            }
        }
        // "One hour twenty" ends with minutes, "two minutes ten" with seconds. Half alone is no time.
        if let number {
            guard number >= 1 else { return nil }
            total += number * (lastUnit == 3600 ? 60 : 1)
        }
        return total > 0 ? held(total) : nil
    }
}

// MARK: - Words

/// Spoken words as they were written down, with a plain form of each to compare.
struct VoiceWords: Equatable {
    private(set) var originals: [String]
    private(set) var plains: [String]

    init(_ text: String) {
        originals = text.split(whereSeparator: \.isWhitespace).map(String.init)
        plains = originals.map(Self.plain)
        // A lone dash or full stop is no word.
        let kept = plains.indices.filter { !plains[$0].isEmpty }
        originals = kept.map { originals[$0] }
        plains = kept.map { plains[$0] }
    }

    private init(originals: [String], plains: [String]) {
        self.originals = originals
        self.plains = plains
    }

    var count: Int { plains.count }
    var plain: String { plains.joined(separator: " ") }
    /// As it was written, without punctuation around it.
    var text: String { originals.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:\"“”")) }

    static func == (lhs: VoiceWords, rhs: VoiceWords) -> Bool { lhs.plains == rhs.plains }
    static func + (lhs: VoiceWords, rhs: VoiceWords) -> VoiceWords {
        VoiceWords(originals: lhs.originals + rhs.originals, plains: lhs.plains + rhs.plains)
    }

    func prefix(_ count: Int) -> VoiceWords { VoiceWords(originals: Array(originals.prefix(count)), plains: Array(plains.prefix(count))) }
    func suffix(_ count: Int) -> VoiceWords { VoiceWords(originals: Array(originals.suffix(count)), plains: Array(plains.suffix(count))) }

    /// The words after the longest of `starts`; nil when none starts them or nothing follows.
    func after(_ starts: [String]) -> VoiceWords? { cut(starts, atEnd: false, keepsLast: true) }
    /// The words before the longest of `ends`.
    func before(_ ends: [String]) -> VoiceWords? { cut(ends, atEnd: true, keepsLast: true) }

    /// Without any of `starts`, again and again.
    func dropping(starts: [String], keepsLast: Bool = true) -> VoiceWords {
        var words = self
        while let rest = words.cut(starts, atEnd: false, keepsLast: keepsLast) { words = rest }
        return words
    }

    func dropping(ends: [String], keepsLast: Bool = true) -> VoiceWords {
        var words = self
        while let rest = words.cut(ends, atEnd: true, keepsLast: keepsLast) { words = rest }
        return words
    }

    /// Every stage of taking `starts` and `ends` off one by one, the most complete first.
    func stripped(starts: [String], ends: [String]) -> [VoiceWords] {
        var stages: [VoiceWords] = []
        var front: VoiceWords? = self
        while let words = front, words.count > 0 {
            var back: VoiceWords? = words
            while let part = back, part.count > 0 {
                stages.append(part)
                back = part.cut(ends, atEnd: true, keepsLast: true)
            }
            front = words.cut(starts, atEnd: false, keepsLast: true)
        }
        return stages.sorted { $0.count > $1.count }
    }

    private func cut(_ phrases: [String], atEnd: Bool, keepsLast: Bool) -> VoiceWords? {
        var best = 0
        for phrase in phrases {
            let parts = phrase.split(separator: " ").map(String.init)
            guard parts.count > best, keepsLast ? count > parts.count : count >= parts.count,
                  Array(atEnd ? plains.suffix(parts.count) : plains.prefix(parts.count)) == parts else { continue }
            best = parts.count
        }
        guard best > 0 else { return nil }
        return atEnd ? prefix(count - best) : suffix(count - best)
    }

    private static func plain(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted.subtracting(CharacterSet(charactersIn: "&+")))
    }
}
