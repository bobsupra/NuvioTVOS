import Foundation

/// Entry point for turning a torrent-only `NuvioStream` into a playable one.
/// Reads the user's configured provider + API key from the given settings store
/// and dispatches to the matching backend. Providers not yet implemented (or
/// "None") make this a no-op so playback falls back to the next stream.
struct DebridResolver {
    private let store: UserDefaults

    init(store: UserDefaults) {
        self.store = store
    }

    /// The provider currently selected in Settings → Integrations → Debrid.
    var selectedKind: DebridProviderKind {
        DebridProviderKind(settingsValue: store.string(forKey: SettingsKey.debridProvider))
    }

    /// Whether resolution is possible at all (the user enabled debrid link resolving,
    /// a provider with a backend is selected, and a key is present).
    var isEnabled: Bool {
        isChosen && !apiKey.isEmpty
    }

    /// Whether the user chose a provider with a backend, even if its key is missing here.
    var isChosen: Bool {
        let debridEnabled = store.object(forKey: SettingsKey.debridEnabled) as? Bool ?? true
        return debridEnabled && provider(for: selectedKind) != nil
    }

    /// What to tell a user whose chosen provider has no key here; nil otherwise.
    var missingKeyMessage: String? {
        isChosen && apiKey.isEmpty ? DebridResult.missingApiKey.failureMessage : nil
    }

    private var apiKey: String {
        DebridCredentials.token(for: selectedKind, store: store)
    }

    /// Resolves a torrent stream to a direct URL. Returns `nil` when the stream
    /// isn't a torrent, no provider is configured, or resolution fails — the
    /// caller should then move on to the next stream.
    func resolvedURL(for stream: NuvioStream, season: Int?, episode: Int?) async -> DebridResult? {
        guard stream.isDebridResolvable, let infoHash = stream.effectiveInfoHash else { return nil }
        guard let provider = provider(for: selectedKind) else { return nil }

        let request = DebridRequest(
            infoHash: infoHash,
            fileIdx: stream.effectiveFileIdx,
            sources: stream.sources,
            filename: stream.filename,
            season: season,
            episode: episode
        )
        return await provider.resolve(request, apiKey: apiKey)
    }

    /// Maps a provider kind to its implementation. Unimplemented kinds
    /// (AllDebrid, Debrid-Link) and None return `nil`.
    private func provider(for kind: DebridProviderKind) -> DebridProvider? {
        guard kind.hasResolver else { return nil }
        switch kind {
        case .realDebrid: return RealDebridResolver()
        case .premiumize: return PremiumizeResolver()
        case .torbox: return TorboxResolver()
        case .none, .allDebrid, .debridLink: return nil
        }
    }
}
