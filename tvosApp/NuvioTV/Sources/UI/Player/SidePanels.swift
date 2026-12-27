import SwiftUI

// MARK: - Panel kind

enum PlayerSidePanel: Equatable {
    case episodes
    case sources
    case secondaryAudioSources
    case liveChannels
}

// MARK: - Chrome

/// Right-anchored in-player side sheet (episodes / sources).
struct PlayerSidePanelChrome<Content: View>: View {
    let title: String
    var width: CGFloat = 640
    var onExit: () -> Void = {}
    @ViewBuilder var content: Content

    private let panelCornerRadius: CGFloat = AppPanelStyle.outerCornerRadius

    var body: some View {
        HStack(spacing: 0) {
            // Nothing is drawn beside the panel: any scrim here is laid out
            // inside the safe area (the chrome only ignores the trailing edge),
            // so it renders as a dimmed rectangle with visible seams at the
            // screen's left and bottom instead of a full-bleed wash.
            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 20) {
                Text(title)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)

                content
                    .frame(maxHeight: .infinity)
            }
            .padding(28)
            .frame(width: width, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: panelCornerRadius, style: .continuous)
                    .fill(Color.black.opacity(0.22))
                    .glassRoundedRect(cornerRadius: panelCornerRadius)
            }
            .overlay {
                RoundedRectangle(cornerRadius: panelCornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.4), radius: 28, x: -8, y: 0)
            .padding(.vertical, 32)
            .padding(.trailing, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(edges: .trailing)
        .transition(.move(edge: .trailing).combined(with: .opacity))
        .onExitCommand(perform: onExit)
    }
}

// MARK: - Row

struct PlayerPanelRow: View {
    let title: String
    var subtitle: String?
    var isFocused: Bool = false

    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw

    private var rowCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16)
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(isFocused ? .black : .white)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(isFocused ? .black.opacity(0.55) : .white.opacity(0.55))
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                .fill(isFocused ? Color.white : Color.white.opacity(0.07))
        )
        .scaleEffect(isFocused ? 1.02 : 1)
        .animation(.easeOut(duration: 0.14), value: isFocused)
    }
}

// MARK: - Episodes

struct PlayerEpisodesPanel: View {
    @ObservedObject var viewModel: PlayerViewModel
    @FocusState private var focusedID: String?
    @State private var revealableNextEpisodeKey: String?
    @State private var strictWatchedEpisodeKeys: Set<String> = []
    @State private var watchedEpisodeKeys: Set<String> = []
    @State private var completedLedgerEpisodeKeysByContentID: [String: Set<String>] = [:]
    @State private var hasCachedCompletedLedgerEvidence = false

    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw
    @AppStorage(SettingsKey.blurUnwatchedEpisodes) private var blurUnwatchedEpisodes = false
    @AppStorage(SettingsKey.hideUnwatchedEpisodeTitles) private var hideUnwatchedEpisodeTitles = false
    @AppStorage(SettingsKey.revealNextEpisodeSpoilers) private var revealNextEpisodeSpoilers = false
    @AppStorage(SettingsKey.animeFillerTags) private var showFillerTags = true
    @AppStorage(SettingsKey.animeRecapTags) private var showRecapTags = true

    private var rowCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 18)
    }

    private var thumbCornerRadius: CGFloat {
        max(4, AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16) * 0.6)
    }

    private var episodes: [NuvioVideo] {
        viewModel.panelEpisodes
    }

    private var targetEpisodeId: String? {
        viewModel.panelCurrentEpisodeId ?? episodes.first?.id
    }

    var body: some View {
        let revealableKey = self.revealableNextEpisodeKey
        PlayerSidePanelChrome(title: L10n.string("settings_meta_episodes", fallback: "Episodes"), onExit: { viewModel.closeSidePanel() }) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if viewModel.isShufflingEpisodes {
                            shuffleOnContent
                        } else if episodes.isEmpty {
                            Button {} label: {
                                PlayerPanelRow(
                                    title: L10n.string("player_episodes_unavailable", fallback: "Episodes unavailable"),
                                    subtitle: L10n.string("player_episodes_unavailable_subtitle", fallback: "No episode list for this session."),
                                    isFocused: focusedID == "empty"
                                )
                            }
                            .buttonStyle(PosterCardButtonStyle())
                            .focusEffectDisabledIfAvailable()
                            .focused($focusedID, equals: "empty")
                            .id("empty")
                        } else {
                            ForEach(episodes) { episode in
                                let isCurrent = episode.id == viewModel.panelCurrentEpisodeId
                                Button {
                                    viewModel.selectEpisode(episode)
                                } label: {
                                    episodeRow(
                                        episode,
                                        isCurrent: isCurrent,
                                        isFocused: focusedID == episode.id,
                                        isRevealableNextEpisode: revealableKey
                                            == EpisodeSpoilerPolicy.episodeKey(for: episode)
                                    )
                                }
                                .buttonStyle(PosterCardButtonStyle())
                                .focusEffectDisabledIfAvailable()
                                .focused($focusedID, equals: episode.id)
                                .id(episode.id)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 12)
                }
                .focusSection()
                .onAppear {
                    viewModel.refreshAnimeFillerEpisodesIfNeeded()
                    if viewModel.isShufflingEpisodes {
                        DispatchQueue.main.async { focusedID = Self.shuffleOffID }
                    } else {
                        scrollToTarget(proxy: proxy)
                    }
                }
                .onChange(of: viewModel.shuffleRevision) { _, _ in
                    // Shuffle just turned off: show the episodes in order.
                    scrollToTarget(proxy: proxy)
                }
            }
        }
        .onAppear {
            refreshSpoilerEvidence()
        }
        .onChange(of: revealNextEpisodeSpoilers) { _, _ in
            refreshSpoilerEvidence()
        }
        .onChange(of: viewModel.panelCurrentEpisodeId) { _, _ in
            refreshSpoilerEvidence()
        }
        .onChange(of: viewModel.panelEpisodes.count) { _, _ in
            // The guide can come after the panel opened.
            refreshSpoilerEvidence()
        }
        .onReceive(NotificationCenter.default.publisher(for: WatchedStore.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshSpoilerEvidence()
        }
        .onReceive(NotificationCenter.default.publisher(for: WatchProgressLedger.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshSpoilerEvidence(refreshCompletedLedgerEvidence: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: AniListAccount.changedNotification).receive(on: RunLoop.main)) { _ in
            refreshSpoilerEvidence()
        }
    }

    private static let shuffleOffID = "shuffle_off"

    /// While the series plays in shuffle, the panel says so instead of listing
    /// the episodes in order, and offers to go back to playing in order.
    @ViewBuilder
    private var shuffleOnContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(
                L10n.string("player_shuffle_on", fallback: "Shuffle On"),
                systemImage: "shuffle"
            )
            .font(.system(size: 26, weight: .bold))
            .foregroundColor(.white)
            Text(L10n.string(
                "player_shuffle_on_subtitle",
                fallback: "Episodes play in random order. None repeats until every episode has played."
            ))
            .font(.system(size: 20))
            .foregroundColor(.white.opacity(0.7))
            if let next = viewModel.nextEpisode {
                Text(L10n.format(
                    "player_shuffle_up_next",
                    fallback: "Up next: S%1$d E%2$d",
                    next.season,
                    next.episode
                ))
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.bottom, 6)

        Button {
            viewModel.turnOffShuffle()
        } label: {
            PlayerPanelRow(
                title: L10n.string("player_shuffle_turn_off", fallback: "Turn Off Shuffle"),
                subtitle: L10n.string(
                    "player_shuffle_turn_off_subtitle",
                    fallback: "Play the following episodes in order and show the episode list"
                ),
                isFocused: focusedID == Self.shuffleOffID
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focusEffectDisabledIfAvailable()
        .focused($focusedID, equals: Self.shuffleOffID)
        .id(Self.shuffleOffID)
    }

    private func refreshSpoilerEvidence(refreshCompletedLedgerEvidence: Bool = false) {
        var ledgerEvidenceChanged = false
        if refreshCompletedLedgerEvidence || !hasCachedCompletedLedgerEvidence
            || !EpisodeSpoilerPolicy.completedLedgerEvidence(completedLedgerEpisodeKeysByContentID, isFor: viewModel.activeMeta) {
            let latestEvidence = EpisodeSpoilerPolicy.completedLedgerEpisodeKeysByContentID(for: viewModel.activeMeta)
            ledgerEvidenceChanged = !hasCachedCompletedLedgerEvidence
                || latestEvidence != completedLedgerEpisodeKeysByContentID
            completedLedgerEpisodeKeysByContentID = latestEvidence
            hasCachedCompletedLedgerEvidence = true
        }
        if refreshCompletedLedgerEvidence && hasCachedCompletedLedgerEvidence && !ledgerEvidenceChanged {
            return
        }
        guard let meta = viewModel.activeMeta,
              meta.isSeries else {
            revealableNextEpisodeKey = nil
            strictWatchedEpisodeKeys = []
            watchedEpisodeKeys = []
            return
        }
        let guide = viewModel.spoilerEpisodeGuide
        let snapshot = WatchedStore.currentSnapshot()
        watchedEpisodeKeys = viewModel.watchedPanelEpisodeKeys(in: snapshot)
        let watchedKeys = EpisodeSpoilerPolicy.watchedEpisodeKeys(
            for: meta,
            in: guide,
            snapshot: snapshot,
            completedLedgerKeysByContentID: completedLedgerEpisodeKeysByContentID
        )
        strictWatchedEpisodeKeys = watchedKeys
        revealableNextEpisodeKey = revealNextEpisodeSpoilers
            ? EpisodeSpoilerPolicy.revealableNextEpisodeKey(
                in: guide,
                watchedEpisodeKeys: watchedKeys
            )
            : nil
    }

    private func scrollToTarget(proxy: ScrollViewProxy) {
        guard let target = targetEpisodeId else { return }
        DispatchQueue.main.async {
            focusedID = target
            proxy.scrollTo(target, anchor: .center)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            focusedID = target
            withAnimation(.easeInOut(duration: 0.15)) {
                proxy.scrollTo(target, anchor: .center)
            }
        }
    }

    private func episodeRow(
        _ episode: NuvioVideo,
        isCurrent: Bool,
        isFocused: Bool,
        isRevealableNextEpisode: Bool
    ) -> some View {
        let isWatched = watchedEpisodeKeys.contains("\(episode.season):\(episode.episode)")
            || strictWatchedEpisodeKeys.contains(EpisodeSpoilerPolicy.episodeKey(for: episode))
        let isSpoilerExempt = revealNextEpisodeSpoilers && isRevealableNextEpisode
        let shouldBlur = blurUnwatchedEpisodes && !isWatched && !isCurrent && !isSpoilerExempt
        let shouldHideTitle = hideUnwatchedEpisodeTitles && !isWatched && !isCurrent && !isSpoilerExempt
        let displayTitle = shouldHideTitle
            ? L10n.format("calendar_episode_number", fallback: "Episode %d", episode.episode)
            : episode.title

        return HStack(spacing: 16) {
            ZStack {
                Color.white.opacity(0.08)
                if let thumb = episode.thumbnail, let url = URL(string: thumb) {
                    AsyncImage(url: url) { image in
                        image.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: {
                        Image(systemName: "play.rectangle")
                            .foregroundStyle(.white.opacity(0.35))
                    }
                } else {
                    Image(systemName: "play.rectangle")
                        .foregroundStyle(.white.opacity(0.35))
                }
            }
            .frame(width: 150, height: 84)
            .scaleEffect(shouldBlur ? 1.08 : 1.0)
            .blur(radius: shouldBlur ? 14 : 0)
            .clipShape(RoundedRectangle(cornerRadius: thumbCornerRadius, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("S\(episode.season) E\(episode.episode)")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(isFocused ? .black.opacity(0.55) : .white.opacity(0.55))

                    if showFillerTags && viewModel.isEpisodeFiller(episode) {
                        Text(L10n.string("details_episode_filler", fallback: "FILLER"))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background {
                                Capsule()
                                    .fill(Color(red: 0.85, green: 0.47, blue: 0.02).opacity(isFocused ? 0.92 : 0.36))
                            }
                    }

                    if showRecapTags && viewModel.isEpisodeRecap(episode) {
                        Text(L10n.string("details_episode_recap", fallback: "RECAP"))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background {
                                Capsule()
                                    .fill(Color(red: 0.23, green: 0.51, blue: 0.96).opacity(isFocused ? 0.92 : 0.36))
                            }
                    }
                }
                Text(displayTitle)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(isFocused ? .black : .white)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if isCurrent {
                    Text(L10n.string("player_now_playing", fallback: "Now Playing"))
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(isFocused ? .black.opacity(0.65) : .white.opacity(0.75))
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 4)
            if isCurrent {
                Image(systemName: "checkmark")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(isFocused ? .black : .white)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                .fill(isFocused ? Color.white : Color.white.opacity(0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                .strokeBorder(isCurrent && !isFocused ? Color.white.opacity(0.35) : .clear, lineWidth: 2)
        )
        .scaleEffect(isFocused ? 1.02 : 1)
        .animation(.easeOut(duration: 0.14), value: isFocused)
    }
}

// MARK: - Sources

struct PlayerSourcesPanel: View {
    enum Mode: Equatable {
        case primaryVideo
        case secondaryAudio
    }

    @ObservedObject var viewModel: PlayerViewModel
    var mode: Mode = .primaryVideo
    @FocusState private var focusedID: String?
    @State private var visibleSourceLimit: Int = 20
    @State private var didSeedSourceFocus = false
    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw
    @AppStorage(SettingsKey.prioritizeSecondaryAudioLanguage) private var prioritizeSecondaryAudioLanguage = true
    @AppStorage(SettingsKey.secondaryAudioLanguage) private var secondaryAudioLanguageSetting = SubtitleLanguagePreferences.secondaryAudioDefaultOption
    @AppStorage(SettingsKey.audioLanguage) private var preferredAudioLanguageSetting = "System"
    @State private var cachedSecondaryRanking = ExternalAudioSourceRanker.RankedResult(
        streams: [],
        exactMatchCount: 0,
        multiMatchCount: 0
    )
    /// The sources use the stream list's own cards, so its style and badges apply here too
    /// (Settings > Layout > Stream List).
    @StateObject private var cards = PlayerSourceCards()

    /// Wide enough for the stream list's cards, add-on logo included.
    private static let panelWidth: CGFloat = 900
    private static let sortToggleID = "secondary-sort-toggle"

    private var rowCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 18)
    }

    private var secondaryRankingSignature: String {
        let isSecondary = mode == .secondaryAudio
        guard isSecondary else { return "primary" }
        let ids = viewModel.availableSources.map(\.id).joined(separator: "|")
        let currentSourceID = viewModel.availableSources.first(where: { viewModel.isCurrentSource($0) })?.id ?? ""
        return "\(prioritizeSecondaryAudioLanguage)|\(secondaryAudioLanguageSetting)|\(preferredAudioLanguageSetting)|\(currentSourceID)|\(ids)"
    }

    private var candidateSources: [NuvioStream] {
        if mode == .secondaryAudio {
            if cachedSecondaryRanking.streams.isEmpty && !viewModel.availableSources.isEmpty {
                return viewModel.availableSources.filter { !viewModel.isCurrentSource($0) }
            }
            return cachedSecondaryRanking.streams
        }
        return viewModel.availableSources
    }

    private var targetSourceId: String? {
        let candidates = candidateSources
        if mode == .secondaryAudio {
            if let current = candidates.first(where: { viewModel.isCurrentExternalAudioSource($0) }) {
                return current.id
            }
            return candidates.first?.id
        }
        if let current = candidates.first(where: { viewModel.isCurrentSource($0) }) {
            return current.id
        }
        return candidates.first?.id
    }

    private var sourcesToShow: [NuvioStream] {
        Array(candidateSources.prefix(visibleSourceLimit))
    }

    private func loadMoreSources() {
        let count = candidateSources.count
        guard visibleSourceLimit < count else { return }
        visibleSourceLimit = min(visibleSourceLimit + 20, count)
    }

    private func ensureTargetSourceVisible() {
        if let target = targetSourceId,
           let index = candidateSources.firstIndex(where: { $0.id == target }) {
            if index >= visibleSourceLimit {
                visibleSourceLimit = max(visibleSourceLimit, index + 10)
            }
        }
    }

    private func recomputeSecondarySources(resetVisibleLimit: Bool = false) {
        guard mode == .secondaryAudio else {
            cachedSecondaryRanking = ExternalAudioSourceRanker.RankedResult(
                streams: [],
                exactMatchCount: 0,
                multiMatchCount: 0
            )
            return
        }
        let filtered = viewModel.availableSources.filter { !viewModel.isCurrentSource($0) }
        cachedSecondaryRanking = ExternalAudioSourceRanker.rank(
            filtered,
            preferredLanguage: viewModel.resolvedPreferredSecondaryAudioLanguage,
            prioritizeLanguage: prioritizeSecondaryAudioLanguage
        )
        if resetVisibleLimit {
            visibleSourceLimit = 20
        }
    }

    @ViewBuilder
    private var secondarySortOrderBar: some View {
        let resolvedLanguage = viewModel.resolvedPreferredSecondaryAudioLanguage
        let isFocused = focusedID == Self.sortToggleID
        let orderTitle: String = {
            if prioritizeSecondaryAudioLanguage, let resolvedLanguage {
                return "Order: \(resolvedLanguage) First"
            }
            return "Order: Video Quality"
        }()
        let statusSubtitle: String = {
            if prioritizeSecondaryAudioLanguage, let resolvedLanguage {
                if cachedSecondaryRanking.exactMatchCount > 0 {
                    return "\(cachedSecondaryRanking.exactMatchCount) matched"
                }
                if cachedSecondaryRanking.multiMatchCount > 0 {
                    return "\(cachedSecondaryRanking.multiMatchCount) multi-audio"
                }
                return "No \(resolvedLanguage) tag found (quality order)"
            }
            if resolvedLanguage == nil {
                return L10n.string("player_set_preferred_audio_hint", fallback: "Set Preferred Audio in Settings to rank by language")
            }
            return "Ranked by video quality"
        }()
        let trailingHint: String = {
            guard let resolvedLanguage else { return "" }
            if prioritizeSecondaryAudioLanguage {
                return "Switch to Quality"
            }
            return "Switch to \(resolvedLanguage) First"
        }()

        Button {
            prioritizeSecondaryAudioLanguage.toggle()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: prioritizeSecondaryAudioLanguage && resolvedLanguage != nil ? "line.3.horizontal.decrease.circle.fill" : "arrow.up.arrow.down.circle")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(isFocused ? .black : .white.opacity(0.85))
                VStack(alignment: .leading, spacing: 2) {
                    Text(orderTitle)
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(isFocused ? .black : .white)
                        .lineLimit(1)
                    Text(statusSubtitle)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(isFocused ? .black.opacity(0.72) : .white.opacity(0.6))
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                if !trailingHint.isEmpty {
                    Text(trailingHint)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(isFocused ? .black.opacity(0.75) : .white.opacity(0.72))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.08))
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focusEffectDisabledIfAvailable()
        .focused($focusedID, equals: Self.sortToggleID)
        .id(Self.sortToggleID)
        .disabled(resolvedLanguage == nil)
    }

    var body: some View {
        let totalCount = candidateSources.count
        let displayedCount = sourcesToShow.count
        let hasMore = totalCount > displayedCount
        let panelTitle = mode == .secondaryAudio
            ? L10n.string("player_secondary_audio_panel_title", fallback: "Secondary Audio")
            : L10n.string("player_sources_panel_title", fallback: "Sources")

        PlayerSidePanelChrome(title: panelTitle, width: Self.panelWidth, onExit: { viewModel.closeSidePanel() }) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: cards.style.metrics.cardSpacing) {
                        if mode == .secondaryAudio {
                            Text(L10n.string(
                                "player_secondary_audio_panel_subtitle",
                                fallback: "Choose another source to play its audio track automatically synced with the current video."
                            ))
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(.white.opacity(0.65))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.bottom, 2)
                            secondarySortOrderBar
                                .padding(.bottom, 4)
                        }
                        if viewModel.isLoadingSources && sourcesToShow.isEmpty {
                            Button {} label: {
                                HStack(spacing: 14) {
                                    ProgressView()
                                        .progressViewStyle(.circular)
                                        .tint(focusedID == "loading" ? .black : .white)
                                    Text(L10n.string("player_searching_sources", fallback: "Searching sources…"))
                                        .font(.system(size: 22, weight: .medium))
                                        .foregroundStyle(focusedID == "loading" ? .black : .white.opacity(0.8))
                                }
                                .padding(.horizontal, 22)
                                .padding(.vertical, 16)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                                        .fill(focusedID == "loading" ? Color.white : Color.white.opacity(0.07))
                                )
                            }
                            .buttonStyle(PosterCardButtonStyle())
                            .focusEffectDisabledIfAvailable()
                            .focused($focusedID, equals: "loading")
                            .id("loading")
                        } else if candidateSources.isEmpty {
                            Button {} label: {
                                PlayerPanelRow(
                                    title: mode == .secondaryAudio
                                        ? "No alternate sources found"
                                        : L10n.string("player_no_sources_found", fallback: "No sources found"),
                                    subtitle: mode == .secondaryAudio
                                        ? "Another source is needed to pull a secondary audio track."
                                        : L10n.string("player_no_sources_found_subtitle", fallback: "None of your stream add-ons returned a link."),
                                    isFocused: focusedID == "empty"
                                )
                            }
                            .buttonStyle(PosterCardButtonStyle())
                            .focusEffectDisabledIfAvailable()
                            .focused($focusedID, equals: "empty")
                            .id("empty")
                        } else {
                            ForEach(sourcesToShow, id: \.id) { stream in
                                // The same card as the stream list on the Details page.
                                TvStreamCard(
                                    stream: stream,
                                    presentation: cards.presentation(for: stream),
                                    style: cards.style,
                                    focusID: stream.id,
                                    isPlaying: mode == .secondaryAudio
                                        ? viewModel.isCurrentExternalAudioSource(stream)
                                        : viewModel.isCurrentSource(stream),
                                    externalFocus: $focusedID,
                                    action: {
                                        if mode == .secondaryAudio {
                                            viewModel.attachExternalAudioSource(stream)
                                        } else {
                                            viewModel.selectSource(stream)
                                        }
                                    }
                                )
                                .equatable()
                                .id(stream.id)
                                .onAppear {
                                    if let index = sourcesToShow.firstIndex(where: { $0.id == stream.id }),
                                       index >= sourcesToShow.count - 4,
                                       hasMore {
                                        loadMoreSources()
                                    }
                                }
                            }

                            if hasMore {
                                HStack(spacing: 12) {
                                    ProgressView()
                                        .progressViewStyle(.circular)
                                        .tint(.white)
                                    Text(L10n.format("details_showing_sources_format", fallback: "Showing %1$d of %2$d sources…", displayedCount, totalCount))
                                        .font(.system(size: 20, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.6))
                                }
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 8)
                                .onAppear {
                                    loadMoreSources()
                                }
                            } else if viewModel.isLoadingSources {
                                HStack(spacing: 14) {
                                    ProgressView()
                                        .progressViewStyle(.circular)
                                        .tint(.white)
                                    Text(L10n.string("player_searching_sources", fallback: "Searching sources…"))
                                        .font(.system(size: 22, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.8))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 12)
                            }
                        }
                    }
                    // Room for the focused card's 1.025 scale and 4-point outline,
                    // which the scroll view would otherwise clip at the sides.
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .focusSection()
                // The badges of the cards being shown, matched off the main thread.
                .task(id: sourcesToShow) { await cards.match(sourcesToShow, around: targetSourceId) }
                .onAppear {
                    didSeedSourceFocus = false
                    recomputeSecondarySources(resetVisibleLimit: false)
                    viewModel.loadSourcesIfNeeded()
                    if sourcesToShow.isEmpty && viewModel.isLoadingSources {
                        focusedID = "loading"
                    }
                    seedSourceFocus(proxy: proxy)
                }
                .onChange(of: secondaryRankingSignature) { oldValue, newValue in
                    guard mode == .secondaryAudio else { return }
                    let oldPrefix = oldValue.split(separator: "|", maxSplits: 1).first
                    let newPrefix = newValue.split(separator: "|", maxSplits: 1).first
                    let toggledSortOrder = oldPrefix != newPrefix
                    recomputeSecondarySources(resetVisibleLimit: toggledSortOrder)
                    if !didSeedSourceFocus && focusedID != Self.sortToggleID {
                        seedSourceFocus(proxy: proxy)
                    }
                }
                .onChange(of: viewModel.availableSources.map(\.id)) { _, sourceIDs in
                    guard !sourceIDs.isEmpty else { return }
                    if mode == .secondaryAudio {
                        recomputeSecondarySources(resetVisibleLimit: false)
                        if !didSeedSourceFocus && focusedID != Self.sortToggleID {
                            seedSourceFocus(proxy: proxy)
                        }
                    } else {
                        seedSourceFocus(proxy: proxy)
                    }
                }
            }
        }
    }

    private func seedSourceFocus(proxy: ScrollViewProxy) {
        ensureTargetSourceVisible()
        guard targetSourceId != nil else { return }
        didSeedSourceFocus = true
        scrollToTarget(proxy: proxy)
    }

    private func scrollToTarget(proxy: ScrollViewProxy) {
        guard let target = targetSourceId else { return }
        DispatchQueue.main.async {
            focusedID = target
            proxy.scrollTo(target, anchor: .center)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard let target = targetSourceId else { return }
            focusedID = target
            withAnimation(.easeInOut(duration: 0.15)) {
                proxy.scrollTo(target, anchor: .center)
            }
        }
    }
}

/// The Sources panel's cards. The stream list's style and badge settings are read once, when
/// the panel opens. The badges of the cards being shown are matched off the main thread, as on
/// the Details page, and a card is matched again when its stream changes.
@MainActor
private final class PlayerSourceCards: ObservableObject {
    let style = StreamListStyle.current()
    let badgeSettings = StreamBadgeSettingsStore.snapshot
    @Published private var matched: [String: Match] = [:]

    private struct Match {
        let stream: NuvioStream
        let presentation: TvStreamCardPresentation
    }

    /// The card's badges once they are matched for this stream, and none until then.
    func presentation(for stream: NuvioStream) -> TvStreamCardPresentation {
        if let match = matched[stream.id], match.stream == stream { return match.presentation }
        return TvStreamCardPresentation(pending: badgeSettings)
    }

    /// The panel opens on the playing card, so the cards around `focusID` are matched first.
    /// As on the Details page, the cards go in batches, so the ones on screen get their badges,
    /// and their final height, soonest.
    func match(_ streams: [NuvioStream], around focusID: String?) async {
        var missing = streams.enumerated().filter { matched[$0.element.id]?.stream != $0.element }
        guard !missing.isEmpty else { return }
        if let target = focusID.flatMap({ id in streams.firstIndex(where: { $0.id == id }) }) {
            let window = (target - 2)..<(target + 4)
            missing.sort { lhs, rhs in
                (window.contains(lhs.offset) ? 0 : 1, lhs.offset) < (window.contains(rhs.offset) ? 0 : 1, rhs.offset)
            }
        }
        let ordered = missing.map(\.element)
        var start = 0
        var batchSize = 6
        while start < ordered.count {
            let batch = Array(ordered[start..<min(start + batchSize, ordered.count)])
            let built = await TvStreamCardPresentationBuilder.shared.build(
                streams: batch,
                rowFocusIDs: batch.map(\.id),
                settings: badgeSettings
            )
            guard !Task.isCancelled else { return }
            var next = matched
            for stream in batch {
                if let presentation = built[stream.id] {
                    next[stream.id] = Match(stream: stream, presentation: presentation)
                }
            }
            matched = next
            start += batchSize
            batchSize = 16
        }
    }
}
