import SwiftUI

// MARK: - Panel kind

enum PlayerSidePanel: Equatable {
    case episodes
    case sources
}

// MARK: - Chrome

/// Right-anchored in-player side sheet (episodes / sources).
struct PlayerSidePanelChrome<Content: View>: View {
    let title: String
    var onExit: () -> Void = {}
    @ViewBuilder var content: Content

    private let panelCornerRadius: CGFloat = 34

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
            .frame(width: 640, alignment: .topLeading)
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
    var trailing: String?
    var selected: Bool = false
    var isFocused: Bool = false
    /// Formatter emoji in the title and subtitle become system symbols, as in the stream list
    /// (Settings > Layout > Stream List > Symbols Instead of Emoji).
    var symbols: Bool = false

    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw

    private var rowCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16)
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                StreamSymbolText.text(title, symbols: symbols)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(isFocused ? .black : .white)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    StreamSymbolText.text(subtitle, symbols: symbols)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(isFocused ? .black.opacity(0.55) : .white.opacity(0.55))
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            if let trailing, !trailing.isEmpty {
                Text(trailing)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(isFocused ? .black.opacity(0.7) : .white.opacity(0.75))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(isFocused ? Color.black.opacity(0.08) : Color.white.opacity(0.12))
                    )
                    .fixedSize()
            }
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(isFocused ? .black : .white)
            }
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
    @State private var completedLedgerEpisodeKeysByContentID: [String: Set<String>] = [:]
    @State private var hasCachedCompletedLedgerEvidence = false

    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw
    @AppStorage(SettingsKey.blurUnwatchedEpisodes) private var blurUnwatchedEpisodes = false
    @AppStorage(SettingsKey.hideUnwatchedEpisodeTitles) private var hideUnwatchedEpisodeTitles = false
    @AppStorage(SettingsKey.revealNextEpisodeSpoilers) private var revealNextEpisodeSpoilers = false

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
        PlayerSidePanelChrome(title: "Episodes", onExit: { viewModel.closeSidePanel() }) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if viewModel.isShufflingEpisodes {
                            shuffleOnContent
                        } else if episodes.isEmpty {
                            Button {} label: {
                                PlayerPanelRow(
                                    title: "Episodes unavailable",
                                    subtitle: "No episode list for this session.",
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
        if refreshCompletedLedgerEvidence || !hasCachedCompletedLedgerEvidence {
            let latestEvidence = EpisodeSpoilerPolicy.completedLedgerEpisodeKeysByContentID()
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
            return
        }
        let guide = viewModel.spoilerEpisodeGuide
        let snapshot = WatchedStore.currentSnapshot()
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
        let isWatched = viewModel.isEpisodeWatched(episode)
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
                Text("S\(episode.season) E\(episode.episode)")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isFocused ? .black.opacity(0.55) : .white.opacity(0.55))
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
    @ObservedObject var viewModel: PlayerViewModel
    @FocusState private var focusedID: String?
    @State private var visibleSourceLimit: Int = 20
    @State private var didSeedSourceFocus = false
    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw
    @AppStorage(SettingsKey.streamListSymbolIcons) private var streamListSymbolIcons = false

    private var rowCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 18)
    }

    private var targetSourceId: String? {
        if let current = viewModel.availableSources.first(where: { viewModel.isCurrentSource($0) }) {
            return current.id
        }
        return viewModel.availableSources.first?.id
    }

    private var sourcesToShow: [NuvioStream] {
        Array(viewModel.availableSources.prefix(visibleSourceLimit))
    }

    private func loadMoreSources() {
        guard visibleSourceLimit < viewModel.availableSources.count else { return }
        visibleSourceLimit = min(visibleSourceLimit + 20, viewModel.availableSources.count)
    }

    private func ensureTargetSourceVisible() {
        if let target = targetSourceId,
           let index = viewModel.availableSources.firstIndex(where: { $0.id == target }) {
            if index >= visibleSourceLimit {
                visibleSourceLimit = max(visibleSourceLimit, index + 10)
            }
        }
    }

    var body: some View {
        let totalCount = viewModel.availableSources.count
        let displayedCount = sourcesToShow.count
        let hasMore = totalCount > displayedCount

        PlayerSidePanelChrome(title: "Sources", onExit: { viewModel.closeSidePanel() }) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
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
                        } else if viewModel.availableSources.isEmpty {
                            Button {} label: {
                                PlayerPanelRow(
                                    title: L10n.string("player_no_sources_found", fallback: "No sources found"),
                                    subtitle: L10n.string("player_no_sources_found_subtitle", fallback: "None of your stream add-ons returned a link."),
                                    isFocused: focusedID == "empty"
                                )
                            }
                            .buttonStyle(PosterCardButtonStyle())
                            .focusEffectDisabledIfAvailable()
                            .focused($focusedID, equals: "empty")
                            .id("empty")
                        } else {
                            ForEach(sourcesToShow, id: \.id) { stream in
                                let selected = viewModel.isCurrentSource(stream)
                                Button {
                                    viewModel.selectSource(stream)
                                } label: {
                                    PlayerPanelRow(
                                        title: stream.panelTitle,
                                        subtitle: stream.panelSubtitle,
                                        trailing: stream.panelResolutionLabel,
                                        selected: selected,
                                        isFocused: focusedID == stream.id,
                                        symbols: streamListSymbolIcons
                                    )
                                }
                                .buttonStyle(PosterCardButtonStyle())
                                .focusEffectDisabledIfAvailable()
                                .focused($focusedID, equals: stream.id)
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
                    .padding(.horizontal, 10)
                    .padding(.vertical, 12)
                }
                .focusSection()
                .onAppear {
                    didSeedSourceFocus = false
                    viewModel.loadSourcesIfNeeded()
                    if sourcesToShow.isEmpty && viewModel.isLoadingSources {
                        focusedID = "loading"
                    }
                    seedSourceFocus(proxy: proxy)
                }
                .onChange(of: viewModel.availableSources.map(\.id)) { _, sourceIDs in
                    guard !sourceIDs.isEmpty else { return }
                    seedSourceFocus(proxy: proxy)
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

// MARK: - Stream display helpers

private extension NuvioStream {
    var panelTitle: String {
        let raw = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let raw, !raw.isEmpty { return raw }
        if let filename, !filename.isEmpty { return filename }
        return "Stream"
    }

    var panelSubtitle: String {
        var parts: [String] = []
        if debridCacheStatusUnavailable == true {
            parts.append(L10n.string(
                "debrid_cache_status_unavailable",
                fallback: "Cache status unavailable"
            ))
        }
        if let addonName, !addonName.isEmpty { parts.append(addonName) }
        if let description, !description.isEmpty,
           description.caseInsensitiveCompare(panelTitle) != .orderedSame {
            parts.append(description)
        }
        if isDebridResolvable { parts.append("Debrid") }
        return parts.joined(separator: " · ")
    }

    var panelResolutionLabel: String? {
        let blob = [name, description, filename].compactMap { $0 }.joined(separator: " ").lowercased()
        if blob.contains("2160") || blob.contains("4k") || blob.contains("uhd") { return "4K" }
        if blob.contains("1080") { return "1080p" }
        if blob.contains("720") { return "720p" }
        if blob.contains("480") { return "480p" }
        return nil
    }
}
