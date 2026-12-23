import AppIntents

/// The remote's microphone button pressed briefly while Nuvio is open: tvOS listens and hands
/// the words over. A button held at once is Siri's own and never gets here.
struct SearchNuvioIntent: ShowInAppSearchResultsIntent {
    static let title: LocalizedStringResource = "Search Videos"
    static let searchScopes: [StringSearchScope] = [.freeformVideo, .general, .movies, .tv]
    @Parameter(title: "Search", requestValueDialog: "What would you like to watch?") var criteria: StringSearchCriteria

    @MainActor func perform() async throws -> some IntentResult {
        VoiceInbox.shared.receive(criteria.term)
        return .result()
    }
}
