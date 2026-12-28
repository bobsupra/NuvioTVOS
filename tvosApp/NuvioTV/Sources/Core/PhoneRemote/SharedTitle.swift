import Foundation

/// A film or a series from a link somebody pasted into the phone: its page on IMDb or TMDB.
enum SharedTitle: Equatable {
    case imdb(String)
    case tmdb(Int, isSeries: Bool)

    /// The link may stand in a sentence, as apps share it: "The Matrix (1999) https://…".
    init?(_ text: String) {
        if let match = text.firstMatch(of: #/(?i)imdb\.com/(?:[a-z-]+/)*title/(tt\d{7,10})(?!\d)/#) {
            self = .imdb(match.1.lowercased())
        } else if let match = text.firstMatch(of: #/(?i)themoviedb\.org/(movie|tv)/(\d{1,9})(?!\d)/#), let id = Int(match.2) {
            self = .tmdb(id, isSeries: match.1.lowercased() == "tv")
        } else if text.wholeMatch(of: #/tt\d{7,10}/#) != nil {
            self = .imdb(text)
        } else {
            return nil
        }
    }

    /// What Nuvio opens it as; nil when it isn't a film or a series, but an episode for example.
    func found() async -> (id: String, type: String)? {
        switch self {
        case .imdb(let id):
            return await VoiceEnglishTitles.type(of: id).map { (id, $0) }
        case .tmdb(let id, let isSeries):
            let type = isSeries ? "series" : "movie"
            if let imdb = await CinemetaCatalogRepository.resolveImdbFromTmdb(tmdbId: id, type: type) { return (imdb, type) }
            // Only TMDB itself knows the rest.
            let isOn = ProfileSettings.current.bool(forKey: SettingsKey.tmdbEnabled) && TmdbDetailsService.currentApiKey != nil
            return isOn ? ("tmdb:\(id)", type) : nil
        }
    }

    /// Shown on the phone when nothing was found.
    var missing: String {
        switch self {
        case .imdb: "Nuvio couldn’t find this title. The link has to lead to a film or a series."
        case .tmdb: "Nuvio couldn’t find this title. Try its link from IMDb, or turn on TMDB in Settings › Integrations."
        }
    }
}
