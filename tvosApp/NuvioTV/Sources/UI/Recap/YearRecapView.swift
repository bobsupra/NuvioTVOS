import SwiftUI

struct YearRecapView: View {
    let accentColor: Color
    let initialYear: Int?
    let profileId: String?

    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue

    @State private var selectedYear: Int
    @State private var data: YearRecapData?
    @State private var isLoading = true
    @State private var currentSlideIndex = 0
    @State private var slideRevealed = false
    @State private var ambientPulse = false
    @State private var slideSoundtracks: [String: RecapSoundtrackTrack] = [:]
    @State private var soundtrackTask: Task<Void, Never>?
    @StateObject private var audioPlayer = RecapAudioPlayer()
    @FocusState private var focusedControl: NavControl?

    private enum NavControl: Hashable {
        case year(Int)
        case mute
        case previous
        case next
        case done
    }

    private enum SlideKind: String, Identifiable {
        case overview
        case series
        case movies
        case genres
        case liveTV
        case cadence
        case summary

        var id: String { rawValue }
    }

    init(
        accentColor: Color = AppFocusOutline.color,
        initialYear: Int? = nil,
        profileId: String? = nil
    ) {
        self.accentColor = accentColor
        self.initialYear = initialYear
        self.profileId = profileId
        _selectedYear = State(initialValue: initialYear ?? YearRecapBuilder.defaultTargetYear())
    }

    private var slides: [SlideKind] {
        guard let data else { return [.overview] }
        if data.isEmpty {
            return [.overview, .liveTV]
        }
        var result: [SlideKind] = [.overview]
        if data.uniqueSeriesCount > 0 { result.append(.series) }
        if data.uniqueMoviesCount > 0 { result.append(.movies) }
        if !data.topGenres.isEmpty { result.append(.genres) }
        result.append(.liveTV)
        result.append(.cadence)
        result.append(.summary)
        return result
    }

    private var activeSlide: SlideKind {
        guard !slides.isEmpty else { return .overview }
        let clamped = max(0, min(currentSlideIndex, slides.count - 1))
        return slides[clamped]
    }

    private var slideThemeColor: Color {
        switch activeSlide {
        case .overview: return Color(red: 0.35, green: 0.45, blue: 1.0)
        case .series: return Color(red: 0.72, green: 0.32, blue: 0.96)
        case .movies: return Color(red: 0.96, green: 0.42, blue: 0.30)
        case .genres: return Color(red: 0.14, green: 0.78, blue: 0.62)
        case .liveTV: return Color(red: 0.98, green: 0.65, blue: 0.16)
        case .cadence: return Color(red: 0.25, green: 0.72, blue: 0.98)
        case .summary: return accentColor == .white ? Color(red: 0.40, green: 0.56, blue: 1.0) : accentColor
        }
    }

    var body: some View {
        ZStack {
            Color.nuvioBackground(amoled: amoled, body: bodyColor)
                .ignoresSafeArea()

            backdropAtmosphere
                .ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, 72)
                    .padding(.top, 42)

                Spacer(minLength: 20)

                Group {
                    if isLoading {
                        loadingView
                    } else if let data {
                        slideContent(for: activeSlide, data: data)
                            .id("\(data.year)-\(activeSlide.id)")
                            .transition(.asymmetric(
                                insertion: .opacity.combined(with: .scale(scale: 0.97)).combined(with: .move(edge: .trailing)),
                                removal: .opacity.combined(with: .scale(scale: 0.97)).combined(with: .move(edge: .leading))
                            ))
                    }
                }
                .padding(.horizontal, 72)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Spacer(minLength: 18)

                footerControls
                    .padding(.horizontal, 72)
                    .padding(.bottom, 42)
            }
        }
        .onExitCommand { closeRecap() }
        .task(id: selectedYear) {
            await loadRecap(for: selectedYear)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 3.4).repeatForever(autoreverses: true)) {
                ambientPulse = true
            }
            DispatchQueue.main.async {
                focusedControl = .next
            }
        }
        .onDisappear {
            soundtrackTask?.cancel()
            soundtrackTask = nil
            audioPlayer.stop()
        }
    }

    // MARK: - Atmosphere & Chrome

    private var backdropAtmosphere: some View {
        ZStack {
            if let backdropURL = activeBackdropURL {
                CachedPosterArtwork(
                    urlString: backdropURL,
                    width: 1920,
                    height: 1080,
                    maximumWidth: 960
                ) {
                    Color.clear
                }
                .aspectRatio(contentMode: .fill)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .blur(radius: 64)
                .scaleEffect(ambientPulse ? 1.07 : 1.0)
                .opacity(0.24)
            }

            RadialGradient(
                colors: [
                    slideThemeColor.opacity(ambientPulse ? 0.38 : 0.26),
                    slideThemeColor.opacity(0.08),
                    Color.black.opacity(0.84)
                ],
                center: ambientPulse ? .topTrailing : .center,
                startRadius: 80,
                endRadius: 1200
            )
        }
        .animation(.easeInOut(duration: 0.5), value: activeSlide)
    }

    private var activeBackdropURL: String? {
        guard let data else { return nil }
        switch activeSlide {
        case .series:
            return data.topSeries.first?.backgroundUrl ?? data.topSeries.first?.posterUrl ?? data.heroBackdropURLs.first
        case .movies:
            return data.topMovies.first?.backgroundUrl ?? data.topMovies.first?.posterUrl ?? data.heroBackdropURLs.first
        default:
            return data.heroBackdropURLs.first
        }
    }

    private var headerBar: some View {
        VStack(spacing: 18) {
            // Story progress pills
            HStack(spacing: 10) {
                ForEach(Array(slides.enumerated()), id: \.element.id) { index, _ in
                    Capsule()
                        .fill(index <= currentSlideIndex ? Color.white : Color.white.opacity(0.22))
                        .frame(height: index == currentSlideIndex ? 6 : 5)
                        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: currentSlideIndex)
                }
            }

            HStack(spacing: 16) {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles.tv.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(slideThemeColor)
                        .symbolEffect(.pulse, value: activeSlide)
                    Text(String(format: L10n.string("recap_header_title", fallback: "%d Watch Recap"), selectedYear))
                        .font(.system(size: 30, weight: .bold))
                        .foregroundColor(.white)
                }

                Spacer()

                if audioPlayer.currentTrack != nil || !slideSoundtracks.isEmpty {
                    RecapPillButton(
                        title: audioPlayer.isMuted
                            ? L10n.string("recap_sound_muted", fallback: "Muted")
                            : L10n.string("recap_sound_on", fallback: "Soundtrack"),
                        systemImage: audioPlayer.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        isSelected: false,
                        isFocused: focusedControl == .mute,
                        accentColor: slideThemeColor
                    ) {
                        audioPlayer.toggleMute()
                    }
                    .focused($focusedControl, equals: .mute)
                }

                if let years = data?.availableYears, years.count > 1 {
                    HStack(spacing: 10) {
                        ForEach(years, id: \.self) { year in
                            RecapPillButton(
                                title: String(year),
                                isSelected: year == selectedYear,
                                isFocused: focusedControl == .year(year),
                                accentColor: slideThemeColor
                            ) {
                                if year != selectedYear {
                                    currentSlideIndex = 0
                                    selectedYear = year
                                }
                            }
                            .focused($focusedControl, equals: .year(year))
                        }
                    }
                }

                RecapPillButton(
                    title: L10n.string("action_done", fallback: "Done"),
                    isSelected: false,
                    isFocused: focusedControl == .done,
                    accentColor: slideThemeColor
                ) {
                    closeRecap()
                }
                .focused($focusedControl, equals: .done)
            }
        }
    }

    private var footerControls: some View {
        HStack(spacing: 18) {
            Text("\(min(currentSlideIndex + 1, slides.count)) / \(max(1, slides.count))")
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(.white.opacity(0.55))

            if let track = slideSoundtracks[activeSlide.id] ?? audioPlayer.currentTrack {
                RecapSoundtrackBanner(
                    track: track,
                    isPlaying: audioPlayer.isPlaying && !audioPlayer.isMuted,
                    accentColor: slideThemeColor
                )
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            Spacer()

            if currentSlideIndex > 0 {
                RecapPillButton(
                    title: L10n.string("recap_nav_previous", fallback: "Previous"),
                    systemImage: "chevron.left",
                    isSelected: false,
                    isFocused: focusedControl == .previous,
                    accentColor: slideThemeColor
                ) {
                    stepSlide(by: -1)
                }
                .focused($focusedControl, equals: .previous)
            }

            if currentSlideIndex < slides.count - 1 {
                RecapPillButton(
                    title: L10n.string("recap_nav_next", fallback: "Next"),
                    systemImage: "chevron.right",
                    trailingIcon: true,
                    isSelected: true,
                    isFocused: focusedControl == .next,
                    accentColor: slideThemeColor
                ) {
                    stepSlide(by: 1)
                }
                .focused($focusedControl, equals: .next)
            } else {
                RecapPillButton(
                    title: L10n.string("recap_nav_finish", fallback: "Finish"),
                    systemImage: "checkmark",
                    trailingIcon: true,
                    isSelected: true,
                    isFocused: focusedControl == .done,
                    accentColor: slideThemeColor
                ) {
                    closeRecap()
                }
                .focused($focusedControl, equals: .done)
            }
        }
    }

    private var loadingView: some View {
        VStack(spacing: 20) {
            ProgressView()
                .scaleEffect(1.4)
            Text(L10n.string("recap_loading", fallback: "Building your watch recap…"))
                .font(.system(size: 26, weight: .medium))
                .foregroundColor(.white.opacity(0.72))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Slides

    @ViewBuilder
    private func slideContent(for slide: SlideKind, data: YearRecapData) -> some View {
        switch slide {
        case .overview:
            overviewSlide(data)
        case .series:
            seriesSlide(data)
        case .movies:
            moviesSlide(data)
        case .genres:
            genresSlide(data)
        case .liveTV:
            liveTVSlide(data)
        case .cadence:
            cadenceSlide(data)
        case .summary:
            summarySlide(data)
        }
    }

    private func overviewSlide(_ data: YearRecapData) -> some View {
        HStack(spacing: 48) {
            VStack(alignment: .leading, spacing: 24) {
                Text(String(format: L10n.string("recap_year_badge", fallback: "%d WRAPPED"), data.year))
                    .font(.system(size: 20, weight: .heavy))
                    .tracking(2.5)
                    .foregroundColor(slideThemeColor)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(slideThemeColor.opacity(0.18), in: Capsule())
                    .opacity(slideRevealed ? 1 : 0)
                    .offset(y: slideRevealed ? 0 : 14)
                    .animation(.spring(response: 0.45, dampingFraction: 0.85), value: slideRevealed)

                if data.isEmpty {
                    Text(L10n.string("recap_empty_headline", fallback: "No 2026 watch history logged yet"))
                        .font(.system(size: 56, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(3)

                    Text(L10n.string(
                        "recap_empty_subtitle",
                        fallback: "Watch movies, series, or Live TV channels in Nuvio and your personalized year-in-review will build automatically."
                    ))
                        .font(.system(size: 26, weight: .regular))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(maxWidth: 820, alignment: .leading)
                } else {
                    let targetMinutes = max(1, Double(Int((data.totalWatchSeconds / 60).rounded())))
                    RecapAnimatedMinutesText(totalMinutes: slideRevealed ? targetMinutes : 0)
                        .font(.system(size: 74, weight: .heavy))
                        .foregroundColor(.white)
                        .minimumScaleFactor(0.75)
                        .lineLimit(2)
                        .animation(.easeOut(duration: 0.9), value: slideRevealed)

                    Text(L10n.string(
                        "recap_overview_subtitle",
                        fallback: "spent watching movies, series, and live broadcasts across your screen."
                    ))
                        .font(.system(size: 28, weight: .medium))
                        .foregroundColor(.white.opacity(0.74))
                        .frame(maxWidth: 760, alignment: .leading)
                        .opacity(slideRevealed ? 1 : 0)
                        .offset(y: slideRevealed ? 0 : 18)
                        .animation(.easeOut(duration: 0.5).delay(0.12), value: slideRevealed)

                    HStack(spacing: 20) {
                        RecapStatTile(
                            title: L10n.string("recap_movies_label", fallback: "Movies"),
                            primaryValue: "\(data.moviesWatchedCount)",
                            secondaryValue: Self.formatDuration(data.movieWatchSeconds),
                            symbolName: "film.fill",
                            tint: Color(red: 0.96, green: 0.42, blue: 0.30)
                        )
                        .opacity(slideRevealed ? 1 : 0)
                        .offset(y: slideRevealed ? 0 : 24)
                        .animation(.spring(response: 0.5, dampingFraction: 0.82).delay(0.18), value: slideRevealed)

                        RecapStatTile(
                            title: L10n.string("recap_series_label", fallback: "Episodes"),
                            primaryValue: "\(data.episodesWatchedCount)",
                            secondaryValue: Self.formatDuration(data.seriesWatchSeconds),
                            symbolName: "tv.fill",
                            tint: Color(red: 0.72, green: 0.32, blue: 0.96)
                        )
                        .opacity(slideRevealed ? 1 : 0)
                        .offset(y: slideRevealed ? 0 : 24)
                        .animation(.spring(response: 0.5, dampingFraction: 0.82).delay(0.25), value: slideRevealed)

                        RecapStatTile(
                            title: L10n.string("recap_livetv_label", fallback: "Live TV"),
                            primaryValue: data.hasLiveTVActivity
                                ? L10n.format("recap_live_channels_short", fallback: "%d ch", data.uniqueLiveChannelsCount)
                                : L10n.string("recap_ready", fallback: "Ready"),
                            secondaryValue: data.hasLiveTVActivity
                                ? Self.formatDuration(data.liveTVWatchSeconds)
                                : L10n.string("recap_livetv_ready_short", fallback: "Logging active"),
                            symbolName: "dot.radiowaves.left.and.right",
                            tint: Color(red: 0.98, green: 0.65, blue: 0.16)
                        )
                        .opacity(slideRevealed ? 1 : 0)
                        .offset(y: slideRevealed ? 0 : 24)
                        .animation(.spring(response: 0.5, dampingFraction: 0.82).delay(0.32), value: slideRevealed)
                    }
                    .padding(.top, 10)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !data.heroPosters.isEmpty {
                posterCollage(posters: data.heroPosters)
                    .frame(width: 500)
            }
        }
    }

    private func seriesSlide(_ data: YearRecapData) -> some View {
        HStack(spacing: 48) {
            if let top = data.topSeries.first {
                VStack(alignment: .leading, spacing: 18) {
                    Text(L10n.string("recap_top_series_kicker", fallback: "#1 SERIES OF THE YEAR"))
                        .font(.system(size: 19, weight: .heavy))
                        .tracking(2.0)
                        .foregroundColor(slideThemeColor)

                    HStack(spacing: 26) {
                        recapPoster(
                            url: top.posterUrl,
                            fallbackURL: top.fallbackPosterUrl,
                            width: 220,
                            height: 330,
                            fallbackSymbol: "tv"
                        )
                        .scaleEffect(slideRevealed ? 1.0 : 0.92)
                        .animation(.spring(response: 0.55, dampingFraction: 0.78).delay(0.08), value: slideRevealed)

                        VStack(alignment: .leading, spacing: 12) {
                            Text(top.title)
                                .font(.system(size: 42, weight: .bold))
                                .foregroundColor(.white)
                                .lineLimit(3)

                            Text(
                                top.episodesWatched == 1
                                    ? L10n.format("recap_top_series_one_episode", fallback: "1 episode · %@", Self.formatDuration(top.watchSeconds))
                                    : L10n.format("recap_top_series_many_episodes", fallback: "%1$d episodes · %2$@", top.episodesWatched, Self.formatDuration(top.watchSeconds))
                            )
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundColor(.white.opacity(0.82))

                            if let year = top.year {
                                Text(String(year))
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundColor(.white.opacity(0.55))
                            }
                        }
                    }
                    .padding(28)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .opacity(slideRevealed ? 1 : 0)
                    .offset(x: slideRevealed ? 0 : -24)
                    .animation(.spring(response: 0.52, dampingFraction: 0.82), value: slideRevealed)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 16) {
                Text(String(
                    format: L10n.string("recap_series_totals", fallback: "%d shows · %d episodes watched"),
                    data.uniqueSeriesCount,
                    data.episodesWatchedCount
                ))
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.white.opacity(0.72))

                ForEach(Array(data.topSeries.enumerated()), id: \.element.id) { idx, series in
                    RecapRankRow(
                        rank: idx + 1,
                        title: series.title,
                        detail: L10n.format("recap_series_row_detail", fallback: "%1$d eps · %2$@", series.episodesWatched, Self.formatDuration(series.watchSeconds)),
                        posterUrl: series.posterUrl,
                        fallbackPosterUrl: series.fallbackPosterUrl,
                        fallbackSymbol: "tv",
                        accentColor: slideThemeColor
                    )
                    .opacity(slideRevealed ? 1 : 0)
                    .offset(x: slideRevealed ? 0 : 28)
                    .animation(.spring(response: 0.48, dampingFraction: 0.84).delay(Double(idx) * 0.07), value: slideRevealed)
                }
            }
            .frame(width: 660, alignment: .leading)
        }
    }

    private func moviesSlide(_ data: YearRecapData) -> some View {
        HStack(spacing: 48) {
            if let top = data.topMovies.first {
                VStack(alignment: .leading, spacing: 18) {
                    Text(L10n.string("recap_top_movie_kicker", fallback: "#1 MOVIE OF THE YEAR"))
                        .font(.system(size: 19, weight: .heavy))
                        .tracking(2.0)
                        .foregroundColor(slideThemeColor)

                    HStack(spacing: 26) {
                        recapPoster(
                            url: top.posterUrl,
                            fallbackURL: top.fallbackPosterUrl,
                            width: 220,
                            height: 330,
                            fallbackSymbol: "film"
                        )
                        .scaleEffect(slideRevealed ? 1.0 : 0.92)
                        .animation(.spring(response: 0.55, dampingFraction: 0.78).delay(0.08), value: slideRevealed)

                        VStack(alignment: .leading, spacing: 12) {
                            Text(top.title)
                                .font(.system(size: 42, weight: .bold))
                                .foregroundColor(.white)
                                .lineLimit(3)

                            Text("\(top.watchCount)x · \(Self.formatDuration(top.watchSeconds))")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundColor(.white.opacity(0.82))

                            if let avgYear = data.averageReleaseYear {
                                Text(String(
                                    format: L10n.string("recap_avg_release_year", fallback: "Average release year: %d"),
                                    avgYear
                                ))
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundColor(.white.opacity(0.60))
                            }
                        }
                    }
                    .padding(28)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .opacity(slideRevealed ? 1 : 0)
                    .offset(x: slideRevealed ? 0 : -24)
                    .animation(.spring(response: 0.52, dampingFraction: 0.82), value: slideRevealed)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 16) {
                Text(String(
                    format: L10n.string("recap_movie_totals", fallback: "%d movies watched · %@"),
                    data.moviesWatchedCount,
                    Self.formatDuration(data.movieWatchSeconds)
                ))
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.white.opacity(0.72))

                ForEach(Array(data.topMovies.enumerated()), id: \.element.id) { idx, movie in
                    RecapRankRow(
                        rank: idx + 1,
                        title: movie.title,
                        detail: "\(movie.watchCount)x · \(Self.formatDuration(movie.watchSeconds))",
                        posterUrl: movie.posterUrl,
                        fallbackPosterUrl: movie.fallbackPosterUrl,
                        fallbackSymbol: "film",
                        accentColor: slideThemeColor
                    )
                    .opacity(slideRevealed ? 1 : 0)
                    .offset(x: slideRevealed ? 0 : 28)
                    .animation(.spring(response: 0.48, dampingFraction: 0.84).delay(Double(idx) * 0.07), value: slideRevealed)
                }
            }
            .frame(width: 660, alignment: .leading)
        }
    }

    private func genresSlide(_ data: YearRecapData) -> some View {
        VStack(alignment: .leading, spacing: 26) {
            Text(L10n.string("recap_genres_kicker", fallback: "YOUR TOP GENRES"))
                .font(.system(size: 20, weight: .heavy))
                .tracking(2.0)
                .foregroundColor(slideThemeColor)

            if let topGenre = data.topGenres.first {
                Text(String(
                    format: L10n.string("recap_genres_headline", fallback: "%@ led your year at %d%% of your watch time"),
                    topGenre.name,
                    Int((topGenre.share * 100).rounded())
                ))
                    .font(.system(size: 46, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .opacity(slideRevealed ? 1 : 0)
                    .offset(y: slideRevealed ? 0 : 14)
                    .animation(.easeOut(duration: 0.4), value: slideRevealed)
            }

            VStack(spacing: 16) {
                ForEach(Array(data.topGenres.enumerated()), id: \.element.id) { idx, genre in
                    HStack(spacing: 20) {
                        Text("\(idx + 1)")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundColor(.white.opacity(0.55))
                            .frame(width: 34, alignment: .leading)

                        Text(genre.name)
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 240, alignment: .leading)

                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.white.opacity(0.10))
                                Capsule()
                                    .fill(slideThemeColor.opacity(max(0.35, 1.0 - Double(idx) * 0.12)))
                                    .frame(width: slideRevealed ? max(18, proxy.size.width * CGFloat(genre.share)) : 12)
                                    .animation(.spring(response: 0.65, dampingFraction: 0.82).delay(0.1 + Double(idx) * 0.08), value: slideRevealed)
                            }
                        }
                        .frame(height: 22)

                        Text("\(Int((genre.share * 100).rounded()))% · \(Self.formatDuration(genre.watchSeconds))")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundColor(.white.opacity(0.75))
                            .frame(width: 250, alignment: .trailing)
                    }
                    .padding(.vertical, 6)
                    .opacity(slideRevealed ? 1 : 0)
                    .animation(.easeOut(duration: 0.35).delay(Double(idx) * 0.06), value: slideRevealed)
                }
            }
            .padding(28)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
    }

    private func liveTVSlide(_ data: YearRecapData) -> some View {
        VStack(alignment: .leading, spacing: 26) {
            Text(L10n.string("recap_livetv_kicker", fallback: "LIVE TV & BROADCASTS"))
                .font(.system(size: 20, weight: .heavy))
                .tracking(2.0)
                .foregroundColor(slideThemeColor)

            if !data.hasLiveTVActivity {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 18) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 46, weight: .semibold))
                            .foregroundColor(slideThemeColor)
                            .symbolEffect(.variableColor.iterative, value: slideRevealed)
                        Text(L10n.string("recap_livetv_empty_title", fallback: "Live TV session logging is now active"))
                            .font(.system(size: 44, weight: .bold))
                            .foregroundColor(.white)
                    }

                    Text(L10n.string(
                        "recap_livetv_empty_detail",
                        fallback: "Previously, Nuvio only remembered your 32 most recent channels without durations. From now on, every Live TV channel, category (Sports, News, Entertainment), and EPG programme you watch is logged automatically for your recap."
                    ))
                        .font(.system(size: 26, weight: .regular))
                        .foregroundColor(.white.opacity(0.78))
                        .frame(maxWidth: 1050, alignment: .leading)
                }
                .padding(36)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .opacity(slideRevealed ? 1 : 0)
                .scaleEffect(slideRevealed ? 1 : 0.96)
                .animation(.spring(response: 0.5, dampingFraction: 0.84), value: slideRevealed)
            } else {
                HStack(alignment: .top, spacing: 40) {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(String(
                            format: L10n.string("recap_livetv_summary", fallback: "%@ across %d channels"),
                            Self.formatDuration(data.liveTVWatchSeconds),
                            data.uniqueLiveChannelsCount
                        ))
                            .font(.system(size: 38, weight: .bold))
                            .foregroundColor(.white)

                        ForEach(Array(data.topLiveChannels.enumerated()), id: \.element.id) { idx, channel in
                            RecapRankRow(
                                rank: idx + 1,
                                title: channel.name,
                                detail: [
                                    channel.group,
                                    channel.topProgrammeTitle,
                                    Self.formatDuration(channel.watchSeconds)
                                ].compactMap { $0 }.joined(separator: " · "),
                                posterUrl: channel.logoUrl,
                                fallbackPosterUrl: nil,
                                isSquareArtwork: true,
                                fallbackSymbol: "tv",
                                accentColor: slideThemeColor
                            )
                            .opacity(slideRevealed ? 1 : 0)
                            .offset(x: slideRevealed ? 0 : -24)
                            .animation(.spring(response: 0.48, dampingFraction: 0.84).delay(Double(idx) * 0.07), value: slideRevealed)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 18) {
                        if !data.topLiveCategories.isEmpty {
                            Text(L10n.string("recap_livetv_categories", fallback: "TOP CATEGORIES"))
                                .font(.system(size: 18, weight: .heavy))
                                .tracking(1.8)
                                .foregroundColor(.white.opacity(0.65))

                            ForEach(data.topLiveCategories) { category in
                                HStack {
                                    Text(category.name)
                                        .font(.system(size: 22, weight: .semibold))
                                        .foregroundColor(.white)
                                    Spacer()
                                    Text("\(Int((category.share * 100).rounded()))% · \(Self.formatDuration(category.watchSeconds))")
                                        .font(.system(size: 20, weight: .medium))
                                        .foregroundColor(.white.opacity(0.72))
                                }
                                .padding(.vertical, 4)
                            }
                        }

                        if !data.topLiveProgrammes.isEmpty {
                            Text(L10n.string("recap_livetv_programmes", fallback: "TOP BROADCASTS"))
                                .font(.system(size: 18, weight: .heavy))
                                .tracking(1.8)
                                .foregroundColor(.white.opacity(0.65))
                                .padding(.top, 10)

                            ForEach(data.topLiveProgrammes.prefix(3)) { programme in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(programme.title)
                                        .font(.system(size: 21, weight: .semibold))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    Text("\(programme.channelName) · \(Self.formatDuration(programme.watchSeconds))")
                                        .font(.system(size: 18, weight: .medium))
                                        .foregroundColor(.white.opacity(0.65))
                                }
                            }
                        }
                    }
                    .padding(28)
                    .frame(width: 560, alignment: .leading)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .opacity(slideRevealed ? 1 : 0)
                    .offset(x: slideRevealed ? 0 : 24)
                    .animation(.spring(response: 0.52, dampingFraction: 0.84).delay(0.1), value: slideRevealed)
                }
            }
        }
    }

    private func cadenceSlide(_ data: YearRecapData) -> some View {
        HStack(spacing: 42) {
            VStack(alignment: .leading, spacing: 20) {
                Text(L10n.string("recap_cadence_kicker", fallback: "YOUR WATCHING RHYTHM"))
                    .font(.system(size: 19, weight: .heavy))
                    .tracking(2.0)
                    .foregroundColor(slideThemeColor)

                HStack(spacing: 16) {
                    Image(systemName: data.viewingPersona.symbolName)
                        .font(.system(size: 40, weight: .bold))
                        .foregroundColor(slideThemeColor)
                        .symbolEffect(.bounce, value: slideRevealed)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(data.viewingPersona.badgeTitle)
                            .font(.system(size: 38, weight: .heavy))
                            .foregroundColor(.white)
                        Text(data.viewingPersona.headline)
                            .font(.system(size: 22, weight: .medium))
                            .foregroundColor(.white.opacity(0.75))
                    }
                }
                .opacity(slideRevealed ? 1 : 0)
                .offset(y: slideRevealed ? 0 : 14)
                .animation(.spring(response: 0.48, dampingFraction: 0.84), value: slideRevealed)

                Text(data.viewingPersona.detail)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundColor(.white.opacity(0.72))

                HStack(spacing: 18) {
                    RecapMiniMetric(
                        label: L10n.string("recap_active_days", fallback: "Active Days"),
                        value: "\(data.activeDaysCount)"
                    )
                    RecapMiniMetric(
                        label: L10n.string("recap_longest_streak", fallback: "Best Streak"),
                        value: L10n.format("recap_days_short", fallback: "%dd", data.longestStreakDays)
                    )
                    if let peak = data.peakMonth {
                        RecapMiniMetric(
                            label: L10n.string("recap_peak_month", fallback: "Peak Month"),
                            value: peak.shortLabel
                        )
                    }
                    if let peakHour = data.peakHour {
                        RecapMiniMetric(
                            label: L10n.string("recap_peak_hour", fallback: "Peak Hour"),
                            value: Self.formatHour(peakHour)
                        )
                    }
                }
                .opacity(slideRevealed ? 1 : 0)
                .offset(y: slideRevealed ? 0 : 18)
                .animation(.spring(response: 0.5, dampingFraction: 0.84).delay(0.14), value: slideRevealed)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            monthlyChart(data.monthlyBreakdown)
                .frame(width: 720, height: 380)
        }
    }

    private func monthlyChart(_ months: [RecapMonthStat]) -> some View {
        let maxTotal = max(1.0, months.map(\.totalSeconds).max() ?? 1.0)
        return VStack(alignment: .leading, spacing: 16) {
            Text(L10n.string("recap_monthly_breakdown", fallback: "MONTH BY MONTH"))
                .font(.system(size: 18, weight: .heavy))
                .tracking(1.8)
                .foregroundColor(.white.opacity(0.65))

            HStack(alignment: .bottom, spacing: 14) {
                ForEach(Array(months.enumerated()), id: \.element.id) { idx, month in
                    let heightRatio = CGFloat(month.totalSeconds / maxTotal)
                    let targetHeight = max(8, 230 * heightRatio)
                    VStack(spacing: 8) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(month.totalSeconds > 0 ? slideThemeColor : Color.white.opacity(0.10))
                            .frame(height: slideRevealed ? targetHeight : 6)
                            .animation(.spring(response: 0.6, dampingFraction: 0.78).delay(0.08 + Double(idx) * 0.035), value: slideRevealed)
                        Text(month.shortLabel)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white.opacity(0.68))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 270)
        }
        .padding(28)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private func summarySlide(_ data: YearRecapData) -> some View {
        VStack(alignment: .leading, spacing: 26) {
            Text(String(format: L10n.string("recap_summary_kicker", fallback: "%d SUMMARY CARD"), data.year))
                .font(.system(size: 20, weight: .heavy))
                .tracking(2.0)
                .foregroundColor(slideThemeColor)

            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 18) {
                    Text(Self.formatDuration(data.totalWatchSeconds))
                        .font(.system(size: 54, weight: .heavy))
                        .foregroundColor(.white)
                    Text(L10n.string("recap_total_watch_time", fallback: "Total Watch Time"))
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.white.opacity(0.68))

                    Divider().background(Color.white.opacity(0.16))

                    summaryLine(
                        label: L10n.string("recap_summary_persona", fallback: "Viewing Style"),
                        value: data.viewingPersona.badgeTitle
                    )
                    summaryLine(
                        label: L10n.string("recap_summary_totals", fallback: "Watched"),
                        value: L10n.format(
                            "recap_summary_totals_value",
                            fallback: "%1$d movies · %2$d eps · %3$d live ch",
                            data.moviesWatchedCount,
                            data.episodesWatchedCount,
                            data.uniqueLiveChannelsCount
                        )
                    )
                    if let peak = data.peakMonth {
                        summaryLine(
                            label: L10n.string("recap_peak_month", fallback: "Peak Month"),
                            value: "\(peak.fullLabel) (\(Self.formatDuration(peak.totalSeconds)))"
                        )
                    }
                }
                .padding(32)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .opacity(slideRevealed ? 1 : 0)
                .offset(y: slideRevealed ? 0 : 20)
                .animation(.spring(response: 0.52, dampingFraction: 0.82), value: slideRevealed)

                VStack(alignment: .leading, spacing: 18) {
                    if data.topSeries.first != nil || data.topMovies.first != nil {
                        HStack(spacing: 16) {
                            if let topSeries = data.topSeries.first {
                                recapPoster(
                                    url: topSeries.posterUrl,
                                    fallbackURL: topSeries.fallbackPosterUrl,
                                    width: 100,
                                    height: 150,
                                    fallbackSymbol: "tv"
                                )
                            }
                            if let topMovie = data.topMovies.first {
                                recapPoster(
                                    url: topMovie.posterUrl,
                                    fallbackURL: topMovie.fallbackPosterUrl,
                                    width: 100,
                                    height: 150,
                                    fallbackSymbol: "film"
                                )
                            }
                        }
                    }
                    if let topSeries = data.topSeries.first {
                        summaryLine(
                            label: L10n.string("recap_summary_top_series", fallback: "Top Series"),
                            value: L10n.format("recap_summary_series_value", fallback: "%1$@ (%2$d eps)", topSeries.title, topSeries.episodesWatched)
                        )
                    }
                    if let topMovie = data.topMovies.first {
                        summaryLine(
                            label: L10n.string("recap_summary_top_movie", fallback: "Top Movie"),
                            value: topMovie.title
                        )
                    }
                    if let topGenre = data.topGenres.first {
                        summaryLine(
                            label: L10n.string("recap_summary_top_genre", fallback: "Top Genre"),
                            value: "\(topGenre.name) (\(Int((topGenre.share * 100).rounded()))%)"
                        )
                    }
                    if let topChannel = data.topLiveChannels.first {
                        summaryLine(
                            label: L10n.string("recap_summary_top_channel", fallback: "Top Live Channel"),
                            value: "\(topChannel.name) (\(Self.formatDuration(topChannel.watchSeconds)))"
                        )
                    }
                }
                .padding(32)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .opacity(slideRevealed ? 1 : 0)
                .offset(y: slideRevealed ? 0 : 20)
                .animation(.spring(response: 0.52, dampingFraction: 0.82).delay(0.1), value: slideRevealed)
            }
        }
    }

    // MARK: - Helpers & Subviews

    private func summaryLine(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(.system(size: 16, weight: .bold))
                .tracking(1.4)
                .foregroundColor(.white.opacity(0.54))
            Text(value)
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(2)
        }
    }

    private func posterCollage(posters: [RecapPosterArtwork]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible(), spacing: 18)], spacing: 18) {
            ForEach(Array(posters.enumerated()), id: \.element.id) { idx, item in
                recapPoster(
                    url: item.posterUrl,
                    fallbackURL: item.fallbackPosterUrl,
                    width: 230,
                    height: 320,
                    fallbackSymbol: "film"
                )
                .scaleEffect(slideRevealed ? 1.0 : 0.88)
                .opacity(slideRevealed ? 1 : 0)
                .animation(.spring(response: 0.55, dampingFraction: 0.78).delay(0.08 * Double(idx)), value: slideRevealed)
            }
        }
    }

    private func recapPoster(
        url: String?,
        fallbackURL: String? = nil,
        width: CGFloat,
        height: CGFloat,
        fallbackSymbol: String
    ) -> some View {
        CachedPosterArtwork(
            urlString: url,
            fallbackURLString: fallbackURL,
            width: width,
            height: height,
            maximumWidth: width
        ) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                Image(systemName: fallbackSymbol)
                    .font(.system(size: 40))
                    .foregroundColor(.white.opacity(0.32))
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func stepSlide(by delta: Int) {
        guard !slides.isEmpty else { return }
        let target = max(0, min(currentSlideIndex + delta, slides.count - 1))
        slideRevealed = false
        withAnimation(.easeInOut(duration: 0.28)) {
            currentSlideIndex = target
        }
        triggerSlideEntrance()
        playSoundtrackForActiveSlide()
        DispatchQueue.main.async {
            focusedControl = target < slides.count - 1 ? .next : .done
        }
    }

    private func triggerSlideEntrance() {
        slideRevealed = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            slideRevealed = true
        }
    }

    private func playSoundtrackForActiveSlide() {
        let track = slideSoundtracks[activeSlide.id]
        audioPlayer.play(track: track)
    }

    private func closeRecap() {
        soundtrackTask?.cancel()
        soundtrackTask = nil
        audioPlayer.stop()
        dismiss()
    }

    private func loadRecap(for year: Int) async {
        isLoading = true
        slideRevealed = false
        soundtrackTask?.cancel()
        audioPlayer.stop()
        slideSoundtracks = [:]

        let result = await YearRecapBuilder.load(year: year, profileId: profileId)
        guard !Task.isCancelled else { return }
        data = result
        currentSlideIndex = 0
        isLoading = false
        triggerSlideEntrance()
        DispatchQueue.main.async {
            focusedControl = slides.count > 1 ? .next : .done
        }

        if !result.isEmpty {
            soundtrackTask = Task {
                let resolved = await RecapSoundtrackService.shared.resolveSoundtracks(for: result)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.slideSoundtracks = resolved
                    self.playSoundtrackForActiveSlide()
                }
            }
        }
    }

    static func formatDuration(_ seconds: Double) -> String {
        let totalMinutes = max(0, Int((seconds / 60).rounded()))
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if hours > 0 {
            return L10n.format("recap_duration_hours_minutes", fallback: "%1$dh %2$dm", hours, mins)
        }
        return L10n.format("recap_duration_minutes", fallback: "%dm", mins)
    }

    static func formatHour(_ hour: Int) -> String {
        let normalized = ((hour % 24) + 24) % 24
        var calendar = Calendar(identifier: .gregorian)
        let locale = L10n.activeLocale
        calendar.locale = locale
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 1
        comps.day = 1
        comps.hour = normalized
        if let date = calendar.date(from: comps) {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = locale
            formatter.setLocalizedDateFormatFromTemplate("j")
            return formatter.string(from: date)
        }
        if normalized == 0 { return "12 AM" }
        if normalized < 12 { return "\(normalized) AM" }
        if normalized == 12 { return "12 PM" }
        return "\(normalized - 12) PM"
    }
}

private struct RecapAnimatedMinutesText: View, Animatable {
    var totalMinutes: Double

    var animatableData: Double {
        get { totalMinutes }
        set { totalMinutes = newValue }
    }

    var body: some View {
        let rounded = max(1, Int(totalMinutes.rounded()))
        let hours = rounded / 60
        let mins = rounded % 60
        if hours > 0 {
            Text(L10n.format("recap_animated_hours_minutes", fallback: "%1$d hrs %2$d mins", hours, mins))
        } else {
            Text(L10n.format("recap_animated_minutes", fallback: "%d mins", mins))
        }
    }
}

private struct RecapSoundtrackBanner: View {
    let track: RecapSoundtrackTrack
    let isPlaying: Bool
    let accentColor: Color

    var body: some View {
        HStack(spacing: 12) {
            CachedPosterArtwork(
                urlString: track.artworkURL?.absoluteString,
                width: 44,
                height: 44,
                maximumWidth: 44
            ) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.12))
                    Image(systemName: "music.note")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white.opacity(0.7))
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            RecapEqualizerBars(isPlaying: isPlaying, tint: accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.trackTitle)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text("\(track.artist) · \(track.sourceTitle)")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.white.opacity(0.68))
                    .lineLimit(1)
            }
            .frame(maxWidth: 420, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.09), in: Capsule())
    }
}

private struct RecapEqualizerBars: View {
    let isPlaying: Bool
    let tint: Color

    @State private var phase = false

    private let heightsA: [CGFloat] = [8, 20, 12, 18]
    private let heightsB: [CGFloat] = [20, 10, 22, 9]

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(0..<4, id: \.self) { idx in
                Capsule()
                    .fill(tint)
                    .frame(width: 4, height: isPlaying ? (phase ? heightsB[idx] : heightsA[idx]) : 6)
                    .animation(
                        isPlaying
                            ? .easeInOut(duration: 0.42 + Double(idx) * 0.08).repeatForever(autoreverses: true)
                            : .easeOut(duration: 0.2),
                        value: phase
                    )
            }
        }
        .frame(width: 24, height: 22, alignment: .bottom)
        .onAppear {
            phase = true
        }
    }
}

private struct RecapPillButton: View {
    let title: String
    var systemImage: String? = nil
    var trailingIcon = false
    let isSelected: Bool
    let isFocused: Bool
    let accentColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let systemImage, !trailingIcon {
                    Image(systemName: systemImage)
                        .font(.system(size: 20, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 22, weight: .semibold))
                if let systemImage, trailingIcon {
                    Image(systemName: systemImage)
                        .font(.system(size: 20, weight: .semibold))
                }
            }
            .foregroundColor(isFocused || isSelected ? .black : .white)
            .padding(.horizontal, 24)
            .frame(height: 54)
            .background(
                Capsule()
                    .fill(isFocused ? Color.white : (isSelected ? accentColor : Color.white.opacity(0.14)))
            )
            .overlay(
                Capsule()
                    .strokeBorder(isFocused ? AppFocusOutline.color : .clear, lineWidth: isFocused ? AppFocusOutline.width : 0)
            )
            .scaleEffect(isFocused ? 1.05 : 1.0)
            .animation(.easeOut(duration: 0.14), value: isFocused)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focusEffectDisabledIfAvailable()
    }
}

private struct RecapStatTile: View {
    let title: String
    let primaryValue: String
    let secondaryValue: String
    let symbolName: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: symbolName)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(tint)
                Text(title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.white.opacity(0.72))
            }
            Text(primaryValue)
                .font(.system(size: 38, weight: .heavy))
                .foregroundColor(.white)
            Text(secondaryValue)
                .font(.system(size: 19, weight: .medium))
                .foregroundColor(.white.opacity(0.65))
        }
        .padding(22)
        .frame(minWidth: 200, alignment: .leading)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

private struct RecapRankRow: View {
    let rank: Int
    let title: String
    let detail: String
    var posterUrl: String? = nil
    var fallbackPosterUrl: String? = nil
    var isSquareArtwork = false
    var fallbackSymbol: String = "film"
    let accentColor: Color

    var body: some View {
        let thumbWidth: CGFloat = isSquareArtwork ? 54 : 46
        let thumbHeight: CGFloat = isSquareArtwork ? 54 : 68

        HStack(spacing: 16) {
            Text("#\(rank)")
                .font(.system(size: 24, weight: .heavy))
                .foregroundColor(rank == 1 ? accentColor : .white.opacity(0.55))
                .frame(width: 44, alignment: .leading)

            CachedPosterArtwork(
                urlString: posterUrl,
                fallbackURLString: fallbackPosterUrl,
                width: thumbWidth,
                height: thumbHeight,
                maximumWidth: thumbWidth
            ) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                    Image(systemName: fallbackSymbol)
                        .font(.system(size: 18))
                        .foregroundColor(.white.opacity(0.35))
                }
            }
            .frame(width: thumbWidth, height: thumbHeight)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 25, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 19, weight: .medium))
                        .foregroundColor(.white.opacity(0.65))
                        .lineLimit(1)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct RecapMiniMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(.system(size: 14, weight: .bold))
                .tracking(1.2)
                .foregroundColor(.white.opacity(0.55))
            Text(value)
                .font(.system(size: 28, weight: .bold))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
