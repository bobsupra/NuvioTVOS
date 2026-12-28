import SwiftUI

/// Dedicated Sports Hub showing live game scorecards, upcoming schedules across
/// major leagues matched to configured Live TV channels/add-ons, plus live
/// sports detected directly from EPG listings.
struct IPTVSportsHubView: View {
    let profileID: String
    let channels: [IPTVBaseChannel]
    let epgSportsChannels: [IPTVBaseChannel]
    let guideByChannel: [String: [IPTVProgramme]]
    let guideNow: Date
    let cardSurfaceFill: Color
    let isActive: Bool
    let focusRequestID: UUID
    let sportsPreferences: IPTVSportsPreferences
    let onUpdateSportsPreferences: (IPTVSportsPreferences) -> Void
    let onOpenSettings: () -> Void
    let onTuneChannel: (IPTVBaseChannel) -> Void
    let onExitToSidebar: () -> Void

    @State private var selectedLeague: IPTVSportsLeague = .all
    @State private var liveOnlyFilter = false
    @State private var matchedEvents: [IPTVSportsMatchedEvent] = []
    @State private var isLoading = false
    @State private var selectedDetailEvent: IPTVSportsMatchedEvent?
    @State private var showingCustomizeSheet = false
    @State private var pdcDartsAPIKeyVersion = 0
    @State private var lastOpenedEventID: String?
    @State private var pendingTuneChannel: IPTVBaseChannel?
    @State private var pendingOpenSettingsAfterDetailDismiss = false
    @FocusState private var liveOnlyFocused: Bool
    @FocusState private var customizeFocused: Bool
    @FocusState private var focusedEventID: String?
    @FocusState private var focusedEPGChannelID: String?
    @State private var pendingInitialFocus = false

    private let startTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    private let upcomingDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()

    private func formattedUpcomingTime(for date: Date) -> String {
        let timeText = startTimeFormatter.string(from: date)
        if abs(date.timeIntervalSince(guideNow)) < 20 * 3600 {
            return timeText
        }
        return "\(upcomingDateFormatter.string(from: date)) · \(timeText)"
    }

    private var filteredMatchedEvents: [IPTVSportsMatchedEvent] {
        matchedEvents.filter { item in
            guard sportsPreferences.isEnabled(item.event.league) else { return false }
            if selectedLeague != .all && item.event.league != selectedLeague { return false }
            if liveOnlyFilter && item.event.state != .live { return false }
            return item.event.state != .final
        }
    }

    private var liveMatchedEvents: [IPTVSportsMatchedEvent] {
        filteredMatchedEvents.filter { $0.event.state == .live }
    }

    private var upcomingMatchedEvents: [IPTVSportsMatchedEvent] {
        filteredMatchedEvents.filter { $0.event.state == .upcoming }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerRow
                .focusSection()

            if !sportsPreferences.filterBarLeagues.isEmpty {
                leagueFilterBar
                    .focusSection()
            }

            ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        if isLoading && matchedEvents.isEmpty {
                            HStack(spacing: 12) {
                                ProgressView()
                                Text(L10n.string("iptv_sports_loading", fallback: "Loading live scores & matchups…"))
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.72))
                            }
                            .padding(.vertical, 24)
                        }

                        if !liveMatchedEvents.isEmpty {
                            sectionHeader(
                                L10n.string("iptv_sports_live_now", fallback: "Live Games"),
                                count: liveMatchedEvents.count
                            )
                            eventGrid(liveMatchedEvents)
                        }

                        if !upcomingMatchedEvents.isEmpty {
                            sectionHeader(
                                L10n.string("iptv_sports_upcoming", fallback: "Upcoming Games"),
                                count: upcomingMatchedEvents.count
                            )
                            eventGrid(Array(upcomingMatchedEvents.prefix(24)))
                        }

                        if !epgSportsChannels.isEmpty && (selectedLeague == .all || !liveOnlyFilter) {
                            sectionHeader(
                                L10n.string("iptv_sports_channels_on_now", fallback: "On Your Sports Channels Now"),
                                count: epgSportsChannels.count
                            )
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 16) {
                                    ForEach(epgSportsChannels) { channel in
                                        epgSportsChannelCard(channel)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }

                        if sportsPreferences.enabledRankedLeagues.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                Text(L10n.string(
                                    "iptv_sports_all_disabled",
                                    fallback: "All sports leagues are disabled. Choose Customize to turn them back on."
                                ))
                                .font(.system(size: 21, weight: .medium))
                                .foregroundStyle(.white.opacity(0.72))

                                Button {
                                    showingCustomizeSheet = true
                                } label: {
                                    Label(
                                        L10n.string("iptv_sports_customize", fallback: "Customize"),
                                        systemImage: "slider.horizontal.3"
                                    )
                                    .font(.system(size: 19, weight: .semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 12)
                                    .background(Capsule().fill(Color.white.opacity(0.14)))
                                    .overlay(IPTVFocusOutline(shape: Capsule()))
                                }
                                .buttonStyle(PosterCardButtonStyle())
                            }
                            .padding(.vertical, 24)
                        } else if !isLoading && liveMatchedEvents.isEmpty && upcomingMatchedEvents.isEmpty && epgSportsChannels.isEmpty {
                            Text(L10n.string("iptv_empty_sports_now", fallback: "No live sports matchups found right now."))
                                .font(.system(size: 21, weight: .medium))
                                .foregroundStyle(.white.opacity(0.62))
                                .padding(.vertical, 36)
                        }
                    }
                    .padding(.top, 6)
                    .padding(.bottom, 48)
                }
                .ignoresSafeArea(.container, edges: .bottom)
                .focusSection()
        }
        .onExitCommand {
            onExitToSidebar()
        }
        .onChange(of: sportsPreferences, initial: true) { _, prefs in
            if !prefs.filterBarLeagues.contains(selectedLeague) {
                selectedLeague = prefs.filterBarLeagues.first ?? .all
            }
        }
        .onChange(of: focusRequestID, initial: true) { _, requestID in
            pendingInitialFocus = true
            focusEntryItem(requestID: requestID)
        }
        .onChange(of: isLoading) { _, loading in
            guard !loading, pendingInitialFocus else { return }
            focusEntryItem(requestID: focusRequestID)
        }
        .task(id: "\(isActive)|\(profileID)|\(pdcDartsAPIKeyVersion)|\(channels.count)|\(guideByChannel.count)|\(sportsPreferences.enabledRankedLeagues.map(\.rawValue).joined(separator: ","))") {
            guard isActive else { return }
            await loadAndMatch(forceRefresh: false)
        }
        .fullScreenCover(item: $selectedDetailEvent, onDismiss: handleDetailDismiss) { eventItem in
            IPTVSportsEventDetailView(
                matched: eventItem,
                allChannels: channels,
                guideByChannel: guideByChannel,
                guideNow: guideNow,
                cardSurfaceFill: cardSurfaceFill,
                startTimeFormatter: startTimeFormatter,
                onPlayChannel: { channel in
                    pendingTuneChannel = channel
                    selectedDetailEvent = nil
                },
                onOpenSettings: {
                    pendingOpenSettingsAfterDetailDismiss = true
                    selectedDetailEvent = nil
                },
                onDismiss: {
                    selectedDetailEvent = nil
                }
            )
            .modifier(IPTVSportsClearPresentationBackground())
        }
        .fullScreenCover(isPresented: $showingCustomizeSheet, onDismiss: {
            Task { @MainActor in
                await Task.yield()
                customizeFocused = true
            }
        }) {
            IPTVSportsCustomizeSheet(
                profileID: profileID,
                sportsPreferences: sportsPreferences,
                cardSurfaceFill: cardSurfaceFill,
                onUpdatePreferences: onUpdateSportsPreferences,
                onPDCDartsAPIKeyChanged: {
                    Task {
                        await IPTVSportsHubService.shared.invalidateCache(for: .pdcDarts)
                        await MainActor.run {
                            pdcDartsAPIKeyVersion &+= 1
                        }
                    }
                },
                onDismiss: {
                    showingCustomizeSheet = false
                }
            )
            .modifier(IPTVSportsClearPresentationBackground())
        }
    }

    private var headerRow: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string("iptv_sports_hub_title", fallback: "Sports Hub"))
                    .font(.system(size: 36, weight: .bold))
                    .foregroundStyle(.white)
                Text(L10n.format(
                    "iptv_sports_hub_subtitle",
                    fallback: "%d live matchups · matched to %d channels",
                    liveMatchedEvents.count,
                    channels.count
                ))
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
            }

            Spacer()

            Button {
                liveOnlyFilter.toggle()
            } label: {
                Label(
                    L10n.string("iptv_sports_live_only", fallback: "Live Only"),
                    systemImage: liveOnlyFilter ? "dot.radiowaves.left.and.right" : "circle"
                )
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(liveOnlyFilter ? .black : .white)
                .padding(.horizontal, 22)
                .padding(.vertical, 11)
                .background(Capsule().fill(liveOnlyFilter ? Color.white : Color.white.opacity(0.14)))
                .overlay(IPTVFocusOutline(shape: Capsule(), color: liveOnlyFilter ? .black.opacity(0.8) : nil))
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused($liveOnlyFocused)

            Button {
                showingCustomizeSheet = true
            } label: {
                Label(
                    L10n.string("iptv_sports_customize", fallback: "Customize"),
                    systemImage: "slider.horizontal.3"
                )
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 11)
                .background(Capsule().fill(Color.white.opacity(0.14)))
                .overlay(IPTVFocusOutline(shape: Capsule()))
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused($customizeFocused)

            Button {
                Task { await loadAndMatch(forceRefresh: true) }
            } label: {
                Label(L10n.string("action_refresh", fallback: "Refresh"), systemImage: "arrow.clockwise")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 11)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
                    .overlay(IPTVFocusOutline(shape: Capsule()))
            }
            .buttonStyle(PosterCardButtonStyle())
            .disabled(isLoading)
        }
    }

    private var leagueFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(sportsPreferences.filterBarLeagues) { league in
                    let isSelected = selectedLeague == league
                    Button {
                        selectedLeague = league
                    } label: {
                        Text(league.displayName)
                            .font(.system(size: 20, weight: isSelected ? .bold : .medium))
                            .foregroundColor(isSelected ? .black : .white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(isSelected ? Color.white : Color.white.opacity(0.14)))
                            .overlay(IPTVFocusOutline(shape: Capsule(), color: isSelected ? .black.opacity(0.8) : nil))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                }
            }
            .padding(.vertical, 2)
        }
        .frame(height: 56)
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(.white)
            Text("\(count)")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.16)))
        }
    }

    private func eventGrid(_ items: [IPTVSportsMatchedEvent]) -> some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 20),
                GridItem(.flexible(), spacing: 20)
            ],
            spacing: 20
        ) {
            ForEach(items) { item in
                eventCard(item)
            }
        }
    }

    private func eventCard(_ item: IPTVSportsMatchedEvent) -> some View {
        let event = item.event
        let isLive = event.state == .live
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let topMatch = item.channelMatches.first
        let isHeadToHead = !event.awayTeam.isEmpty
        let hasScores = (event.awayScore?.isEmpty == false) || (event.homeScore?.isEmpty == false)

        return Button {
            handleEventTap(item)
        } label: {
            ZStack {
                if let artworkURL = event.artworkURL {
                    promotionalCardBackdrop(url: artworkURL, event: event)

                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0.62), location: 0.0),
                            .init(color: Color.black.opacity(0.08), location: 0.36),
                            .init(color: Color.black.opacity(0.32), location: 0.62),
                            .init(color: Color.black.opacity(0.88), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else if isHeadToHead {
                    let splitColors = IPTVSportsTeamColorResolver.resolveSplitColors(
                        awayPrimaryHex: event.awayColorHex,
                        awayAlternateHex: event.awayAlternateColorHex,
                        homePrimaryHex: event.homeColorHex,
                        homeAlternateHex: event.homeAlternateColorHex,
                        league: event.league
                    )
                    HStack(spacing: 0) {
                        Rectangle()
                            .fill(Self.splitPanelGradient(for: splitColors.away))
                        Rectangle()
                            .fill(Self.splitPanelGradient(for: splitColors.home))
                    }

                    HStack(spacing: 0) {
                        teamColumn(
                            logoURL: event.awayLogoURL,
                            abbrev: event.awayAbbrev,
                            fullName: event.awayTeam,
                            score: event.awayScore,
                            hasScores: hasScores,
                            isCombatPortrait: event.league.isCombat
                        )
                        teamColumn(
                            logoURL: event.homeLogoURL,
                            abbrev: event.homeAbbrev,
                            fullName: event.homeTeam,
                            score: event.homeScore,
                            hasScores: hasScores,
                            isCombatPortrait: event.league.isCombat
                        )
                    }

                    Text("VS")
                        .font(.system(size: 18, weight: .heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(
                            Capsule()
                                .fill(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.82))
                        )
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(0.28), lineWidth: 1.5)
                        )
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                        .offset(y: hasScores ? -14 : -4)
                } else {
                    Rectangle()
                        .fill(Self.leaguePosterGradient(for: event.league))

                    VStack(spacing: 14) {
                        matchupTeamLogo(url: event.homeLogoURL, abbrev: event.homeAbbrev, hasScores: false, isCombatPortrait: event.league.isCombat)
                        Text(event.name)
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                            .shadow(color: .black.opacity(0.30), radius: 3, y: 1)
                    }
                    .padding(.top, 46)
                    .padding(.bottom, 42)
                }

                VStack(spacing: 6) {
                    cardStatusOverlay(event: event, isLive: isLive)
                        .padding(.top, 14)
                    Spacer()
                    if event.artworkURL != nil {
                        Text(event.name)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 22)
                            .shadow(color: .black.opacity(0.55), radius: 4, y: 1)
                    }
                    cardFooterOverlay(item: item, topMatch: topMatch)
                        .padding(.bottom, 13)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 316)
            .clipShape(shape)
            .overlay(
                shape.stroke(
                    item.hasConfidentMatch
                        ? Color(red: 0.30, green: 0.88, blue: 0.56).opacity(0.70)
                        : Color.white.opacity(0.14),
                    lineWidth: item.hasConfidentMatch ? 1.5 : 1
                )
            )
            .overlay(IPTVFocusOutline(shape: shape))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedEventID, equals: item.id)
        .onChange(of: focusedEventID) { _, newValue in
            if newValue == item.id { pendingInitialFocus = false }
        }
    }

    @ViewBuilder
    private func cardStatusOverlay(event: IPTVSportsEvent, isLive: Bool) -> some View {
        if isLive {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(red: 0.96, green: 0.28, blue: 0.36))
                    .frame(width: 11, height: 11)
                Text(IPTVSportsCardFormatting.liveStatusText(event.statusText))
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .shadow(color: .black.opacity(0.38), radius: 3, y: 1)
        } else {
            Text(formattedUpcomingTime(for: event.startDate).uppercased())
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .shadow(color: .black.opacity(0.38), radius: 3, y: 1)
        }
    }

    private func cardFooterOverlay(item: IPTVSportsMatchedEvent, topMatch: IPTVSportsChannelMatch?) -> some View {
        HStack(spacing: 6) {
            if topMatch != nil {
                Image(systemName: item.hasConfidentMatch ? "checkmark.seal.fill" : "play.tv.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(
                        item.hasConfidentMatch
                            ? Color(red: 0.42, green: 0.95, blue: 0.65)
                            : Color(red: 0.68, green: 0.88, blue: 1.0)
                    )
            }
            Text(IPTVSportsCardFormatting.footerText(
                league: item.event.league,
                broadcast: item.event.broadcasts.first,
                matchedChannelName: topMatch?.channel.name,
                extraChannelCount: max(0, item.matchedChannels.count - 1)
            ))
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.white.opacity(0.92))
            .lineLimit(1)
            .minimumScaleFactor(0.78)
        }
        .padding(.horizontal, 20)
        .shadow(color: .black.opacity(0.42), radius: 3, y: 1)
    }

    private func promotionalCardBackdrop(url: URL, event: IPTVSportsEvent) -> some View {
        GeometryReader { proxy in
            ZStack {
                Self.leaguePosterGradient(for: event.league)

                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
    }

    private func teamColumn(
        logoURL: URL?,
        abbrev: String,
        fullName: String,
        score: String?,
        hasScores: Bool,
        isCombatPortrait: Bool = false
    ) -> some View {
        VStack(spacing: 0) {
            matchupTeamLogo(
                url: logoURL,
                abbrev: abbrev,
                hasScores: hasScores,
                isCombatPortrait: isCombatPortrait
            )

            Spacer().frame(height: hasScores ? 8 : (isCombatPortrait ? 10 : 14))

            Text(fullName.isEmpty ? abbrev : fullName)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
                .shadow(color: .black.opacity(0.28), radius: 3, y: 1)

            if hasScores {
                Spacer().frame(height: 4)

                Text((score?.isEmpty == false ? score : nil) ?? "-")
                    .font(.system(size: 52, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            }
        }
        .padding(.top, isCombatPortrait && !hasScores ? 38 : 46)
        .padding(.bottom, 42)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func matchupTeamLogo(
        url: URL?,
        abbrev: String,
        hasScores: Bool,
        isCombatPortrait: Bool = false
    ) -> some View {
        let width: CGFloat = isCombatPortrait ? 148 : (hasScores ? 120 : 132)
        let height: CGFloat = isCombatPortrait ? 132 : (hasScores ? 104 : 114)
        let fallbackText = String((abbrev.isEmpty ? "TV" : abbrev).prefix(4)).uppercased()

        if let url {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    if isCombatPortrait {
                        image
                            .resizable()
                            .scaledToFit()
                            .mask(
                                LinearGradient(
                                    stops: [
                                        .init(color: .white, location: 0.0),
                                        .init(color: .white, location: 0.78),
                                        .init(color: .clear, location: 1.0)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .shadow(color: .black.opacity(0.45), radius: 10, x: 0, y: 4)
                    } else {
                        image
                            .resizable()
                            .scaledToFit()
                            .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 4)
                    }
                default:
                    monogramBadge(text: fallbackText)
                }
            }
            .frame(width: width, height: height)
        } else {
            monogramBadge(text: fallbackText)
                .frame(width: width, height: height)
        }
    }

    private func monogramBadge(text: String) -> some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.14))
                .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 1))
            Text(text)
                .font(.system(size: 26, weight: .heavy, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
        }
        .frame(width: 92, height: 92)
    }

    static func splitPanelGradient(for rgb: IPTVSportsTeamColorResolver.RGBColor) -> LinearGradient {
        let (h, s, b) = IPTVSportsTeamColorResolver.rgbToHSB(rgb)
        let topRGB = IPTVSportsTeamColorResolver.hsbToRGB(h: h, s: s, b: min(1.0, b * 1.04))
        let bottomRGB = IPTVSportsTeamColorResolver.hsbToRGB(h: h, s: s, b: max(0.0, b * 0.86))
        return LinearGradient(
            colors: [
                Color(red: topRGB.red, green: topRGB.green, blue: topRGB.blue),
                Color(red: bottomRGB.red, green: bottomRGB.green, blue: bottomRGB.blue)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static func leaguePosterGradient(for league: IPTVSportsLeague) -> LinearGradient {
        let colors: [Color]
        switch league {
        case .nba:
            colors = [Color(red: 0.54, green: 0.22, blue: 0.14).opacity(0.88), Color(red: 0.16, green: 0.20, blue: 0.44).opacity(0.94)]
        case .nfl:
            colors = [Color(red: 0.14, green: 0.38, blue: 0.24).opacity(0.88), Color(red: 0.11, green: 0.18, blue: 0.34).opacity(0.94)]
        case .nhl:
            colors = [Color(red: 0.14, green: 0.36, blue: 0.54).opacity(0.88), Color(red: 0.11, green: 0.15, blue: 0.28).opacity(0.94)]
        case .mlb:
            colors = [Color(red: 0.48, green: 0.14, blue: 0.22).opacity(0.88), Color(red: 0.13, green: 0.18, blue: 0.38).opacity(0.94)]
        case .premierLeague:
            colors = [Color(red: 0.38, green: 0.13, blue: 0.56).opacity(0.90), Color(red: 0.17, green: 0.12, blue: 0.34).opacity(0.94)]
        case .championsLeague:
            colors = [Color(red: 0.13, green: 0.24, blue: 0.60).opacity(0.90), Color(red: 0.10, green: 0.12, blue: 0.32).opacity(0.94)]
        case .laLiga:
            colors = [Color(red: 0.58, green: 0.24, blue: 0.14).opacity(0.88), Color(red: 0.24, green: 0.12, blue: 0.20).opacity(0.94)]
        case .serieA:
            colors = [Color(red: 0.12, green: 0.38, blue: 0.64).opacity(0.88), Color(red: 0.12, green: 0.16, blue: 0.34).opacity(0.94)]
        case .bundesliga:
            colors = [Color(red: 0.58, green: 0.12, blue: 0.18).opacity(0.88), Color(red: 0.18, green: 0.12, blue: 0.20).opacity(0.94)]
        case .mls:
            colors = [Color(red: 0.12, green: 0.42, blue: 0.40).opacity(0.88), Color(red: 0.12, green: 0.16, blue: 0.30).opacity(0.94)]
        case .superLig:
            colors = [Color(red: 0.60, green: 0.12, blue: 0.16).opacity(0.88), Color(red: 0.22, green: 0.10, blue: 0.16).opacity(0.95)]
        case .saudiProLeague:
            colors = [Color(red: 0.10, green: 0.44, blue: 0.26).opacity(0.88), Color(red: 0.08, green: 0.18, blue: 0.20).opacity(0.95)]
        case .ufc:
            colors = [Color(red: 0.54, green: 0.12, blue: 0.14).opacity(0.90), Color(red: 0.16, green: 0.11, blue: 0.16).opacity(0.95)]
        case .boxing:
            colors = [Color(red: 0.54, green: 0.12, blue: 0.20).opacity(0.90), Color(red: 0.16, green: 0.16, blue: 0.32).opacity(0.95)]
        case .f1:
            colors = [Color(red: 0.60, green: 0.14, blue: 0.16).opacity(0.88), Color(red: 0.18, green: 0.14, blue: 0.22).opacity(0.95)]
        case .pdcDarts:
            colors = [Color(red: 0.10, green: 0.42, blue: 0.24).opacity(0.90), Color(red: 0.24, green: 0.12, blue: 0.14).opacity(0.95)]
        case .all:
            colors = [Color(red: 0.22, green: 0.20, blue: 0.42).opacity(0.88), Color(red: 0.12, green: 0.14, blue: 0.24).opacity(0.94)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private func epgSportsChannelCard(_ channel: IPTVBaseChannel) -> some View {
        let title = channel.guideLookupKeys()
            .lazy
            .compactMap { guideByChannel[$0] }
            .first(where: { !$0.isEmpty })
            .flatMap { IPTVChannelGuideLookup.currentProgramme(in: $0, at: guideNow)?.title }
            ?? channel.name
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        return Button {
            onTuneChannel(channel)
        } label: {
            HStack(spacing: 16) {
                IPTVChannelBadgeView(channel: channel, size: CGSize(width: 64, height: 64))
                VStack(alignment: .leading, spacing: 5) {
                    Text(channel.name)
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(title)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(2)
                }
            }
            .padding(16)
            .frame(width: 410, alignment: .leading)
            .background(
                shape.fill(
                    LinearGradient(
                        colors: [
                            channel.brandColor.opacity(0.32),
                            Color(red: 0.14, green: 0.16, blue: 0.24).opacity(0.92)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            )
            .overlay(shape.stroke(Color.white.opacity(0.18), lineWidth: 1))
            .overlay(IPTVFocusOutline(shape: shape))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedEPGChannelID, equals: channel.id)
        .onChange(of: focusedEPGChannelID) { _, newValue in
            if newValue == channel.id { pendingInitialFocus = false }
        }
    }

    private func focusEntryItem(requestID: UUID) {
        Task { @MainActor in
            await Task.yield()
            await Task.yield()
            guard isActive, selectedDetailEvent == nil, !showingCustomizeSheet, focusRequestID == requestID else { return }
            if let firstEventID = (liveMatchedEvents.first ?? upcomingMatchedEvents.first)?.id {
                pendingInitialFocus = false
                focusedEventID = firstEventID
            } else if let firstEPGID = epgSportsChannels.first?.id {
                pendingInitialFocus = false
                focusedEPGChannelID = firstEPGID
            } else {
                liveOnlyFocused = true
            }
        }
    }

    private func handleEventTap(_ item: IPTVSportsMatchedEvent) {
        lastOpenedEventID = item.id
        selectedDetailEvent = item
    }

    private func handleDetailDismiss() {
        if let channel = pendingTuneChannel {
            pendingTuneChannel = nil
            onTuneChannel(channel)
        } else if pendingOpenSettingsAfterDetailDismiss {
            pendingOpenSettingsAfterDetailDismiss = false
            onOpenSettings()
        } else if let targetID = lastOpenedEventID {
            Task { @MainActor in
                await Task.yield()
                focusedEventID = targetID
            }
        }
    }

    private func loadAndMatch(forceRefresh: Bool) async {
        let currentPreferences = sportsPreferences
        let enabledLeagues = currentPreferences.enabledRankedLeagues
        guard !enabledLeagues.isEmpty else {
            matchedEvents = []
            return
        }
        isLoading = true
        defer { isLoading = false }
        let pdcDartsAPIKey = IPTVPDCDartsAPIKeyStore.load(profileID: profileID)
        let events = await IPTVSportsHubService.shared.fetchEvents(
            for: enabledLeagues,
            pdcDartsAPIKey: pdcDartsAPIKey,
            forceRefresh: forceRefresh
        )
        let currentChannels = channels
        let currentGuide = guideByChannel
        let currentNow = guideNow
        let sorted = await Task.detached(priority: .userInitiated) {
            let matched = IPTVSportsChannelMatcher.match(
                events: events,
                channels: currentChannels,
                guideByChannel: currentGuide,
                now: currentNow
            )
            return IPTVSportsChannelMatcher.sortMatchedEvents(matched, preferences: currentPreferences)
        }.value
        matchedEvents = sorted
    }
}

private struct IPTVSportsEventDetailView: View {
    enum DetailTab: String, CaseIterable, Hashable {
        case sources = "Sources"
        case formation = "Formation"
        case stats = "Stats"
        case playByPlay = "Play-by-play"
    }

    enum DetailFocus: Hashable {
        case tab(DetailTab)
        case source(String)
        case findChannel
        case searchSuggestion(String)
        case searchClose
        case openSettings
        case statRow(String)
        case playRow(String)
        case formationPlayer(String)
    }

    let matched: IPTVSportsMatchedEvent
    let allChannels: [IPTVBaseChannel]
    let guideByChannel: [String: [IPTVProgramme]]
    let guideNow: Date
    let cardSurfaceFill: Color
    let startTimeFormatter: DateFormatter
    let onPlayChannel: (IPTVBaseChannel) -> Void
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    @State private var selectedTab: DetailTab = .sources
    @State private var summary: IPTVSportsGameSummary?
    @State private var isLoadingSummary = false
    @State private var isFindingChannel = false
    @State private var channelSearchQuery = ""
    @FocusState private var focusedTarget: DetailFocus?

    private var event: IPTVSportsEvent { matched.event }

    private var awayScore: String? {
        summary?.liveAwayScore ?? event.awayScore
    }

    private var homeScore: String? {
        summary?.liveHomeScore ?? event.homeScore
    }

    private var hasScores: Bool {
        (awayScore?.isEmpty == false) || (homeScore?.isEmpty == false)
    }

    private var bannerStatusText: String {
        let raw = summary?.liveStatusText ?? event.statusText
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch event.state {
        case .live:
            if trimmed.isEmpty { return "Live" }
            return trimmed
                .replacingOccurrences(of: " - ", with: " · ")
                .replacingOccurrences(of: " – ", with: " · ")
        case .upcoming:
            return startTimeFormatter.string(from: event.startDate)
        case .final:
            return trimmed.isEmpty ? "Final" : trimmed
        }
    }

    private var searchSuggestions: [String] {
        var candidates: [String] = []
        candidates.append(contentsOf: event.broadcasts)
        for team in [event.awayTeam, event.homeTeam] where !team.isEmpty {
            if let lastWord = team.split(whereSeparator: { $0.isWhitespace }).last, lastWord.count >= 3 {
                candidates.append(String(lastWord))
            }
        }
        candidates.append(event.league.displayName)

        var seen = Set<String>()
        var result: [String] = []
        for candidate in candidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
        }
        return Array(result.prefix(6))
    }

    private var searchedChannels: [IPTVBaseChannel] {
        IPTVSportsChannelMatcher.searchChannels(
            query: channelSearchQuery,
            in: allChannels,
            guideByChannel: guideByChannel,
            now: guideNow,
            limit: 40
        )
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.62)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 22) {
                heroBanner

                tabPillsRow
                    .focusSection()

                tabBody
                    .focusSection()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(34)
            .frame(width: 1120, height: 780, alignment: .topLeading)
            .clipShape(AppPanelStyle.shape())
            .modifier(IPTVSportsPanelGlassBackground(cardSurfaceFill: cardSurfaceFill))
            .overlay(
                AppPanelStyle.shape()
                    .strokeBorder(Color.white.opacity(0.20), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 28, y: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onAppear {
            Task { @MainActor in
                await Task.yield()
                await Task.yield()
                if let firstChannel = matched.channelMatches.first?.channel {
                    focusedTarget = .source(firstChannel.id)
                } else if !allChannels.isEmpty {
                    focusedTarget = .findChannel
                } else {
                    focusedTarget = .tab(.sources)
                }
            }
        }
        .task(id: matched.id) {
            isLoadingSummary = true
            let loaded = await IPTVSportsHubService.shared.fetchGameSummary(for: event)
            if !Task.isCancelled {
                summary = loaded
                isLoadingSummary = false
            }
        }
        .onExitCommand {
            if isFindingChannel {
                isFindingChannel = false
                focusedTarget = .findChannel
            } else {
                onDismiss()
            }
        }
    }

    private var heroBanner: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let isHeadToHead = !event.awayTeam.isEmpty

        return ZStack {
            if let artworkURL = event.artworkURL {
                GeometryReader { proxy in
                    ZStack {
                        IPTVSportsHubView.leaguePosterGradient(for: event.league)
                        AsyncImage(url: artworkURL) { phase in
                            if case .success(let image) = phase {
                                image
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: proxy.size.width, height: proxy.size.height)
                                    .clipped()
                            }
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                }

                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.84), location: 0.0),
                        .init(color: Color.black.opacity(0.56), location: 0.45),
                        .init(color: Color.black.opacity(0.22), location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )

                HStack(spacing: 20) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(event.league.displayName.uppercased())
                            .font(.system(size: 14, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.white.opacity(0.16)))

                        Text(event.name)
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .shadow(color: .black.opacity(0.55), radius: 4, y: 1)

                        statusCapsule
                    }
                    Spacer()
                }
                .padding(.horizontal, 28)
            } else if isHeadToHead {
                let splitColors = IPTVSportsTeamColorResolver.resolveSplitColors(
                    awayPrimaryHex: event.awayColorHex,
                    awayAlternateHex: event.awayAlternateColorHex,
                    homePrimaryHex: event.homeColorHex,
                    homeAlternateHex: event.homeAlternateColorHex,
                    league: event.league
                )
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(IPTVSportsHubView.splitPanelGradient(for: splitColors.away))
                    Rectangle()
                        .fill(IPTVSportsHubView.splitPanelGradient(for: splitColors.home))
                }

                HStack(spacing: 0) {
                    HStack(spacing: 14) {
                        VStack(spacing: 6) {
                            detailTeamLogo(url: event.awayLogoURL, abbrev: event.awayAbbrev)
                            Text(event.awayTeam.isEmpty ? event.awayAbbrev : event.awayTeam)
                                .font(.system(size: 23, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                                .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
                        }
                        .frame(maxWidth: .infinity)

                        if hasScores {
                            Text((awayScore?.isEmpty == false ? awayScore : nil) ?? "-")
                                .font(.system(size: 58, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .shadow(color: .black.opacity(0.26), radius: 4, y: 2)
                                .padding(.trailing, 76)
                        }
                    }
                    .padding(.leading, 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    HStack(spacing: 14) {
                        if hasScores {
                            Text((homeScore?.isEmpty == false ? homeScore : nil) ?? "-")
                                .font(.system(size: 58, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .shadow(color: .black.opacity(0.26), radius: 4, y: 2)
                                .padding(.leading, 76)
                        }

                        VStack(spacing: 6) {
                            detailTeamLogo(url: event.homeLogoURL, abbrev: event.homeAbbrev)
                            Text(event.homeTeam.isEmpty ? event.homeAbbrev : event.homeTeam)
                                .font(.system(size: 23, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                                .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(.trailing, 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                statusCapsule
            } else {
                Rectangle()
                    .fill(IPTVSportsHubView.leaguePosterGradient(for: event.league))

                HStack(spacing: 20) {
                    detailTeamLogo(url: event.homeLogoURL, abbrev: event.homeAbbrev)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(event.name)
                            .font(.system(size: 27, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        statusCapsule
                    }
                    Spacer()
                }
                .padding(.horizontal, 28)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 188)
        .clipShape(shape)
        .overlay(
            shape.stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
    }

    private var statusCapsule: some View {
        HStack(spacing: 8) {
            if event.state == .live {
                Circle()
                    .fill(Color(red: 0.96, green: 0.28, blue: 0.36))
                    .frame(width: 10, height: 10)
            }
            Text(bannerStatusText)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(
            Capsule()
                .fill(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.84))
        )
        .overlay(
            Capsule()
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.32), radius: 6, y: 2)
    }

    @ViewBuilder
    private func detailTeamLogo(url: URL?, abbrev: String) -> some View {
        let fallbackText = String((abbrev.isEmpty ? "TV" : abbrev).prefix(4)).uppercased()
        if let url {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 4)
                default:
                    detailMonogramBadge(text: fallbackText)
                }
            }
            .frame(width: 104, height: 88)
        } else {
            detailMonogramBadge(text: fallbackText)
                .frame(width: 104, height: 88)
        }
    }

    private func detailMonogramBadge(text: String) -> some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.14))
                .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 1))
            Text(text)
                .font(.system(size: 24, weight: .heavy, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
        }
        .frame(width: 76, height: 76)
    }

    private var availableTabs: [DetailTab] {
        event.league.isSoccer
            ? [.sources, .formation, .stats, .playByPlay]
            : [.sources, .stats, .playByPlay]
    }

    private var tabPillsRow: some View {
        HStack(spacing: 12) {
            ForEach(availableTabs, id: \.self) { tab in
                let isSelected = selectedTab == tab
                Button {
                    selectedTab = tab
                    if tab != .sources {
                        isFindingChannel = false
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 20, weight: isSelected ? .bold : .medium))
                        .foregroundStyle(isSelected ? Color.black : Color.white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 10)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.white : Color.white.opacity(0.12))
                        )
                        .overlay(IPTVFocusOutline(shape: Capsule()))
                }
                .buttonStyle(PosterCardButtonStyle())
                .focused($focusedTarget, equals: .tab(tab))
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var tabBody: some View {
        switch selectedTab {
        case .sources:
            sourcesTabBody
        case .formation:
            formationTabBody
        case .stats:
            statsTabBody
        case .playByPlay:
            playByPlayTabBody
        }
    }

    @ViewBuilder
    private var sourcesTabBody: some View {
        if isFindingChannel {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.65))
                        TextField("Search channels…", text: $channelSearchQuery)
                            .font(.system(size: 22, weight: .medium))
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.white.opacity(0.09))
                    )

                    Button {
                        isFindingChannel = false
                        focusedTarget = .findChannel
                    } label: {
                        Text(L10n.string("action_done", fallback: "Done"))
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 14)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                            .overlay(IPTVFocusOutline(shape: Capsule()))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focused($focusedTarget, equals: .searchClose)
                }

                if !searchSuggestions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 10) {
                            ForEach(searchSuggestions, id: \.self) { term in
                                let isActiveTerm = channelSearchQuery.caseInsensitiveCompare(term) == .orderedSame
                                Button {
                                    channelSearchQuery = isActiveTerm ? "" : term
                                } label: {
                                    Text(term)
                                        .font(.system(size: 18, weight: isActiveTerm ? .bold : .medium))
                                        .foregroundStyle(isActiveTerm ? .black : .white)
                                        .padding(.horizontal, 18)
                                        .padding(.vertical, 9)
                                        .background(
                                            Capsule()
                                                .fill(isActiveTerm ? Color.white : Color.white.opacity(0.12))
                                        )
                                        .overlay(IPTVFocusOutline(shape: Capsule()))
                                }
                                .buttonStyle(PosterCardButtonStyle())
                                .focused($focusedTarget, equals: .searchSuggestion(term))
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(height: 50)
                }

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if searchedChannels.isEmpty {
                            Text(L10n.format("tvos_sports_no_matching_channels", fallback: "No matching channels found for \"%@\".", channelSearchQuery))
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(.white.opacity(0.65))
                                .padding(.vertical, 20)
                        } else {
                            ForEach(searchedChannels) { channel in
                                sourceChannelCard(
                                    channel: channel,
                                    subtitle: channelSubtitle(for: channel),
                                    focusID: "search:\(channel.id)"
                                )
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if matched.channelMatches.isEmpty {
                        HStack(spacing: 14) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.7))
                            Text(
                                event.broadcasts.first.map {
                                    L10n.format("tvos_sports_broadcast_unmatched", fallback: "Broadcast on %@ · No matched channel in your Live TV sources.", $0)
                                } ?? L10n.string("tvos_sports_no_matched_channels", fallback: "No matched Live TV channels found.")
                            )
                            .font(.system(size: 21, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))
                            Spacer()
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 22)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color.white.opacity(0.06))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(Color.white.opacity(0.10), lineWidth: 1)
                        )
                    } else {
                        ForEach(matched.channelMatches) { match in
                            sourceChannelCard(
                                channel: match.channel,
                                subtitle: matchedSourceSubtitle(match),
                                focusID: match.channel.id
                            )
                        }
                    }

                    if !allChannels.isEmpty {
                        Button {
                            channelSearchQuery = event.broadcasts.first ?? ""
                            isFindingChannel = true
                            Task { @MainActor in
                                await Task.yield()
                                if let first = searchedChannels.first {
                                    focusedTarget = .source("search:\(first.id)")
                                } else {
                                    focusedTarget = .searchClose
                                }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 20, weight: .semibold))
                                Text(L10n.string("tvos_sports_find_channel", fallback: "Find channel"))
                                    .font(.system(size: 22, weight: .medium))
                            }
                            .foregroundStyle(.white.opacity(0.90))
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                            .background(
                                Capsule()
                                    .fill(Color.white.opacity(0.06))
                            )
                            .overlay(IPTVFocusOutline(shape: Capsule()))
                        }
                        .buttonStyle(PosterCardButtonStyle())
                        .focused($focusedTarget, equals: .findChannel)
                    } else {
                        Button {
                            onOpenSettings()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "plus.circle")
                                    .font(.system(size: 20, weight: .semibold))
                                Text(L10n.string("tvos_sports_add_source", fallback: "Add Live TV Source"))
                                    .font(.system(size: 22, weight: .medium))
                            }
                            .foregroundStyle(.white.opacity(0.90))
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                            .background(
                                Capsule()
                                    .fill(Color.white.opacity(0.10))
                            )
                            .overlay(IPTVFocusOutline(shape: Capsule()))
                        }
                        .buttonStyle(PosterCardButtonStyle())
                        .focused($focusedTarget, equals: .openSettings)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func sourceChannelCard(channel: IPTVBaseChannel, subtitle: String, focusID: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return Button {
            onPlayChannel(channel)
        } label: {
            HStack(spacing: 18) {
                if channel.logoURL != nil {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white)
                        IPTVChannelBadgeView(channel: channel, size: CGSize(width: 54, height: 54))
                    }
                    .frame(width: 62, height: 62)
                } else {
                    IPTVChannelBadgeView(channel: channel, size: CGSize(width: 62, height: 62))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.name)
                        .font(.system(size: 23, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }

                Spacer()

                HStack(spacing: 9) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 17, weight: .bold))
                    Text(L10n.string("action_play", fallback: "Play"))
                        .font(.system(size: 21, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.trailing, 8)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 15)
            .background(
                shape.fill(Color.white.opacity(0.08))
            )
            .overlay(
                shape.stroke(Color.white.opacity(0.10), lineWidth: 1)
            )
            .overlay(IPTVFocusOutline(shape: shape))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedTarget, equals: .source(focusID))
    }

    private func matchedSourceSubtitle(_ match: IPTVSportsChannelMatch) -> String {
        var details: [String] = []
        if !match.channel.sourceName.isEmpty {
            details.append(match.channel.sourceName)
        }
        if let programme = match.matchedProgrammeTitle, !programme.isEmpty {
            details.append(programme)
        }
        return details.isEmpty ? "Live TV" : "Live TV · \(details.joined(separator: " • "))"
    }

    private func channelSubtitle(for channel: IPTVBaseChannel) -> String {
        let currentTitle = channel.guideLookupKeys()
            .lazy
            .compactMap { guideByChannel[$0] }
            .first(where: { !$0.isEmpty })
            .flatMap { IPTVChannelGuideLookup.currentProgramme(in: $0, at: guideNow)?.title }
        var parts: [String] = ["Live TV"]
        if !channel.sourceName.isEmpty {
            parts.append(channel.sourceName)
        }
        if let currentTitle, !currentTitle.isEmpty {
            parts.append(currentTitle)
        }
        return parts.joined(separator: " · ")
    }

    private var statsTabBody: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let stats = summary?.stats ?? []

        return VStack(spacing: 0) {
            if !event.awayAbbrev.isEmpty || !event.homeAbbrev.isEmpty {
                GeometryReader { proxy in
                    let sideWidth = proxy.size.width * 0.28
                    let midWidth = proxy.size.width * 0.44
                    HStack(spacing: 0) {
                        Text(event.awayAbbrev.isEmpty ? "AWAY" : event.awayAbbrev)
                            .frame(width: sideWidth, alignment: .center)
                        Spacer()
                            .frame(width: midWidth)
                        Text(event.homeAbbrev.isEmpty ? "HOME" : event.homeAbbrev)
                            .frame(width: sideWidth, alignment: .center)
                    }
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 54)

                Rectangle()
                    .fill(Color.white.opacity(0.12))
                    .frame(height: 1)
                    .padding(.horizontal, 20)
            }

            if isLoadingSummary && summary == nil {
                VStack(spacing: 14) {
                    ProgressView()
                    Text(L10n.string("tvos_sports_loading_stats", fallback: "Loading game stats…"))
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if stats.isEmpty {
                Text(L10n.string("tvos_sports_stats_empty", fallback: "Team stats will appear once the game is underway."))
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(32)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(stats.enumerated()), id: \.element.id) { index, row in
                            statComparisonRow(row, showDivider: index < stats.count - 1)
                        }
                    }
                }
            }
        }
        .background(
            shape.fill(Color.white.opacity(0.075))
        )
        .overlay(
            shape.stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
        .clipShape(shape)
    }

    private func statComparisonRow(_ row: IPTVSportsStatRow, showDivider: Bool) -> some View {
        let isFocused = focusedTarget == .statRow(row.id)
        return Button {} label: {
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    let sideWidth = proxy.size.width * 0.28
                    let midWidth = proxy.size.width * 0.44
                    HStack(spacing: 0) {
                        Text(row.awayValue)
                            .font(.system(size: 26, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(width: sideWidth, alignment: .center)

                        Text(row.label)
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(.white.opacity(0.84))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(width: midWidth, alignment: .center)

                        Text(row.homeValue)
                            .font(.system(size: 26, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(width: sideWidth, alignment: .center)
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 54)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isFocused ? Color.white.opacity(0.10) : Color.clear)
                        .padding(.horizontal, 10)
                )

                if showDivider {
                    Rectangle()
                        .fill(Color.white.opacity(0.09))
                        .frame(height: 1)
                        .padding(.horizontal, 20)
                }
            }
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedTarget, equals: .statRow(row.id))
    }

    private var playByPlayTabBody: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let plays = summary?.plays ?? []

        return Group {
            if isLoadingSummary && summary == nil {
                VStack(spacing: 14) {
                    ProgressView()
                    Text(L10n.string("tvos_sports_loading_plays", fallback: "Loading play-by-play…"))
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if plays.isEmpty {
                Text(L10n.string("tvos_sports_plays_empty", fallback: "Play-by-play will appear once the game is underway."))
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(32)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(plays.enumerated()), id: \.element.id) { index, play in
                            playByPlayRow(play, showDivider: index < plays.count - 1)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .background(
            shape.fill(Color.white.opacity(0.075))
        )
        .overlay(
            shape.stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
        .clipShape(shape)
    }

    private func playByPlayRow(_ play: IPTVSportsPlayItem, showDivider: Bool) -> some View {
        let isFocused = focusedTarget == .playRow(play.id)
        let timeBadge = [play.period, play.clock]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        return Button {} label: {
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 18) {
                    HStack(spacing: 8) {
                        if play.isScoringPlay {
                            Circle()
                                .fill(Color(red: 0.34, green: 0.90, blue: 0.56))
                                .frame(width: 9, height: 9)
                        }
                        Text(timeBadge.isEmpty ? "Play" : timeBadge)
                            .font(.system(size: 18, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(play.isScoringPlay ? Color(red: 0.56, green: 0.96, blue: 0.72) : .white.opacity(0.74))
                            .lineLimit(1)
                    }
                    .frame(width: 170, alignment: .leading)

                    Text(play.text)
                        .font(.system(size: 20, weight: play.isScoringPlay ? .semibold : .regular))
                        .foregroundStyle(.white)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let away = play.awayScore, let home = play.homeScore {
                        Text("\(away) - \(home)")
                            .font(.system(size: 21, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(minWidth: 86, alignment: .trailing)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isFocused ? Color.white.opacity(0.10) : Color.clear)
                        .padding(.horizontal, 10)
                )

                if showDivider {
                    Rectangle()
                        .fill(Color.white.opacity(0.09))
                        .frame(height: 1)
                        .padding(.horizontal, 20)
                }
            }
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedTarget, equals: .playRow(play.id))
    }

    private var focusedFormationPlayerSummary: String? {
        guard case .formationPlayer(let focusID) = focusedTarget else { return nil }
        let candidates: [(side: String, player: IPTVSportsFormationPlayer)] =
            (summary?.awayFormation?.starters ?? []).map { ("away", $0) }
            + (summary?.awayFormation?.substitutes ?? []).map { ("away", $0) }
            + (summary?.homeFormation?.starters ?? []).map { ("home", $0) }
            + (summary?.homeFormation?.substitutes ?? []).map { ("home", $0) }

        guard let matchedPlayer = candidates.first(where: {
            focusID == "pitch:\($0.side):\($0.player.id)"
                || focusID == "list:sub:\($0.side):\($0.player.id)"
                || focusID == "list:xi:\($0.side):\($0.player.id)"
        })?.player else {
            return nil
        }

        var parts: [String] = []
        let numberPrefix = matchedPlayer.jersey.isEmpty ? "" : "#\(matchedPlayer.jersey) "
        parts.append("\(numberPrefix)\(matchedPlayer.displayName)")
        if !matchedPlayer.positionName.isEmpty {
            parts.append(matchedPlayer.positionName)
        }
        parts.append(contentsOf: matchedPlayer.statHighlights)
        if matchedPlayer.yellowCards > 0 {
            parts.append("Yellow card")
        }
        if matchedPlayer.redCards > 0 {
            parts.append("Red card")
        }
        return parts.joined(separator: " · ")
    }

    private var formationTabBody: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let awayFormation = summary?.awayFormation
        let homeFormation = summary?.homeFormation

        return Group {
            if isLoadingSummary && summary == nil {
                VStack(spacing: 14) {
                    ProgressView()
                    Text(L10n.string("tvos_sports_loading_formation", fallback: "Loading lineups & formations…"))
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if awayFormation == nil && homeFormation == nil {
                Text(L10n.string("tvos_sports_formation_empty", fallback: "Lineups and formations will appear once announced before kickoff."))
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(32)
            } else {
                let splitColors = IPTVSportsTeamColorResolver.resolveSplitColors(
                    awayPrimaryHex: event.awayColorHex,
                    awayAlternateHex: event.awayAlternateColorHex,
                    homePrimaryHex: event.homeColorHex,
                    homeAlternateHex: event.homeAlternateColorHex,
                    league: event.league
                )
                let awayColor = Color(red: splitColors.away.red, green: splitColors.away.green, blue: splitColors.away.blue)
                let homeColor = Color(red: splitColors.home.red, green: splitColors.home.green, blue: splitColors.home.blue)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        formationHeaderBar(
                            awayFormation: awayFormation,
                            homeFormation: homeFormation,
                            awayColor: awayColor,
                            homeColor: homeColor
                        )
                        .padding(.horizontal, 16)
                        .padding(.top, 12)

                        soccerPitchView(
                            awayFormation: awayFormation,
                            homeFormation: homeFormation,
                            awayColor: awayColor,
                            homeColor: homeColor
                        )
                        .frame(height: 364)
                        .padding(.horizontal, 14)
                        .focusSection()

                        if (awayFormation?.substitutes.isEmpty == false) || (homeFormation?.substitutes.isEmpty == false) {
                            formationSquadSection(
                                title: L10n.string("tvos_sports_substitutes", fallback: "Substitutes"),
                                awayPlayers: awayFormation?.substitutes ?? [],
                                homePlayers: homeFormation?.substitutes ?? [],
                                awayColor: awayColor,
                                homeColor: homeColor,
                                prefix: "sub"
                            )
                            .padding(.horizontal, 14)
                        }

                        if (awayFormation?.starters.isEmpty == false) || (homeFormation?.starters.isEmpty == false) {
                            formationSquadSection(
                                title: L10n.string("tvos_sports_starting_xi", fallback: "Starting XI"),
                                awayPlayers: awayFormation?.starters ?? [],
                                homePlayers: homeFormation?.starters ?? [],
                                awayColor: awayColor,
                                homeColor: homeColor,
                                prefix: "xi"
                            )
                            .padding(.horizontal, 14)
                            .padding(.bottom, 16)
                        }
                    }
                }
            }
        }
        .background(
            shape.fill(Color.white.opacity(0.075))
        )
        .overlay(
            shape.stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
        .clipShape(shape)
    }

    private func formationHeaderBar(
        awayFormation: IPTVSportsTeamFormation?,
        homeFormation: IPTVSportsTeamFormation?,
        awayColor: Color,
        homeColor: Color
    ) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Text(event.awayAbbrev.isEmpty ? (awayFormation?.teamAbbrev ?? event.awayTeam) : event.awayAbbrev)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if let formationText = awayFormation?.formation, !formationText.isEmpty {
                    Text(formationText)
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(awayColor.opacity(0.85)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.24), lineWidth: 1))
                }
            }

            Spacer(minLength: 8)

            Text(focusedFormationPlayerSummary ?? L10n.string("tvos_sports_starting_xi", fallback: "Starting XI"))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(focusedFormationPlayerSummary == nil ? 0.62 : 0.92))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(Color.white.opacity(focusedFormationPlayerSummary == nil ? 0.06 : 0.14))
                )

            Spacer(minLength: 8)

            HStack(spacing: 10) {
                if let formationText = homeFormation?.formation, !formationText.isEmpty {
                    Text(formationText)
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(homeColor.opacity(0.85)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.24), lineWidth: 1))
                }

                Text(event.homeAbbrev.isEmpty ? (homeFormation?.teamAbbrev ?? event.homeTeam) : event.homeAbbrev)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
        }
        .frame(height: 36)
    }

    private func soccerPitchView(
        awayFormation: IPTVSportsTeamFormation?,
        homeFormation: IPTVSportsTeamFormation?,
        awayColor: Color,
        homeColor: Color
    ) -> some View {
        let pitchShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let halfW = w * 0.5
            let verticalPad: CGFloat = 28
            let usableH = max(1, h - verticalPad * 2)

            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.07, green: 0.25, blue: 0.14),
                        Color(red: 0.05, green: 0.19, blue: 0.11)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Alternating mowed pitch stripes
                HStack(spacing: 0) {
                    ForEach(0..<10, id: \.self) { index in
                        Rectangle()
                            .fill(index.isMultiple(of: 2) ? Color.white.opacity(0.025) : Color.clear)
                    }
                }

                // Pitch markings
                Canvas { context, size in
                    let lineColor = Color.white.opacity(0.24)
                    let strokeStyle = StrokeStyle(lineWidth: 1.5)
                    let inset: CGFloat = 10
                    let fieldRect = CGRect(
                        x: inset,
                        y: inset,
                        width: max(0, size.width - inset * 2),
                        height: max(0, size.height - inset * 2)
                    )
                    context.stroke(Path(roundedRect: fieldRect, cornerRadius: 8), with: .color(lineColor), style: strokeStyle)

                    // Halfway line
                    var halfLine = Path()
                    halfLine.move(to: CGPoint(x: size.width / 2, y: fieldRect.minY))
                    halfLine.addLine(to: CGPoint(x: size.width / 2, y: fieldRect.maxY))
                    context.stroke(halfLine, with: .color(lineColor), style: strokeStyle)

                    // Center circle & spot
                    let centerRadius = min(size.height * 0.14, 46)
                    let centerCircle = Path(ellipseIn: CGRect(
                        x: size.width / 2 - centerRadius,
                        y: size.height / 2 - centerRadius,
                        width: centerRadius * 2,
                        height: centerRadius * 2
                    ))
                    context.stroke(centerCircle, with: .color(lineColor), style: strokeStyle)
                    context.fill(Path(ellipseIn: CGRect(x: size.width / 2 - 3, y: size.height / 2 - 3, width: 6, height: 6)), with: .color(lineColor))

                    // Penalty boxes & 6-yard boxes (left and right)
                    let penW = fieldRect.width * 0.14
                    let penH = fieldRect.height * 0.54
                    let goalW = fieldRect.width * 0.052
                    let goalH = fieldRect.height * 0.26

                    let leftPen = CGRect(x: fieldRect.minX, y: size.height / 2 - penH / 2, width: penW, height: penH)
                    let rightPen = CGRect(x: fieldRect.maxX - penW, y: size.height / 2 - penH / 2, width: penW, height: penH)
                    let leftGoal = CGRect(x: fieldRect.minX, y: size.height / 2 - goalH / 2, width: goalW, height: goalH)
                    let rightGoal = CGRect(x: fieldRect.maxX - goalW, y: size.height / 2 - goalH / 2, width: goalW, height: goalH)

                    context.stroke(Path(leftPen), with: .color(lineColor), style: strokeStyle)
                    context.stroke(Path(rightPen), with: .color(lineColor), style: strokeStyle)
                    context.stroke(Path(leftGoal), with: .color(lineColor), style: strokeStyle)
                    context.stroke(Path(rightGoal), with: .color(lineColor), style: strokeStyle)

                    // Penalty arcs
                    var leftArc = Path()
                    leftArc.addArc(
                        center: CGPoint(x: fieldRect.minX + penW * 0.68, y: size.height / 2),
                        radius: centerRadius * 0.85,
                        startAngle: .degrees(-52),
                        endAngle: .degrees(52),
                        clockwise: false
                    )
                    context.stroke(leftArc, with: .color(lineColor), style: strokeStyle)

                    var rightArc = Path()
                    rightArc.addArc(
                        center: CGPoint(x: fieldRect.maxX - penW * 0.68, y: size.height / 2),
                        radius: centerRadius * 0.85,
                        startAngle: .degrees(128),
                        endAngle: .degrees(232),
                        clockwise: false
                    )
                    context.stroke(rightArc, with: .color(lineColor), style: strokeStyle)
                }

                // Away team starters (left half, attacking right)
                if let awayStarters = awayFormation?.starters {
                    ForEach(awayStarters) { player in
                        let px = 16 + (halfW - 26) * player.pitchX
                        let py = verticalPad + usableH * player.pitchY
                        pitchPlayerNode(
                            player: player,
                            kitColor: awayColor,
                            focusID: "pitch:away:\(player.id)"
                        )
                        .position(x: px, y: py)
                    }
                }

                // Home team starters (right half, attacking left; lateral wings mirrored)
                if let homeStarters = homeFormation?.starters {
                    ForEach(homeStarters) { player in
                        let px = w - (16 + (halfW - 26) * player.pitchX)
                        let py = verticalPad + usableH * (1.0 - player.pitchY)
                        pitchPlayerNode(
                            player: player,
                            kitColor: homeColor,
                            focusID: "pitch:home:\(player.id)"
                        )
                        .position(x: px, y: py)
                    }
                }
            }
            .clipShape(pitchShape)
            .overlay(pitchShape.stroke(Color.white.opacity(0.16), lineWidth: 1))
        }
    }

    private func pitchPlayerNode(
        player: IPTVSportsFormationPlayer,
        kitColor: Color,
        focusID: String
    ) -> some View {
        let isFocused = focusedTarget == .formationPlayer(focusID)
        return Button {} label: {
            VStack(spacing: 3) {
                ZStack {
                    Circle()
                        .fill(kitColor)
                        .frame(width: 34, height: 34)
                        .overlay(
                            Circle()
                                .stroke(isFocused ? Color.white : Color.white.opacity(0.75), lineWidth: isFocused ? 2.5 : 1.5)
                        )
                        .shadow(color: isFocused ? Color.white.opacity(0.45) : Color.black.opacity(0.45), radius: isFocused ? 8 : 3, y: 1)

                    Text(player.jersey.isEmpty ? player.positionAbbrev : player.jersey)
                        .font(.system(size: 14, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)

                    // Goal badge (top-left)
                    if player.goalCount > 0 {
                        Circle()
                            .fill(Color(red: 0.25, green: 0.88, blue: 0.48))
                            .frame(width: 11, height: 11)
                            .overlay(Circle().stroke(Color.black.opacity(0.7), lineWidth: 1))
                            .offset(x: -13, y: -12)
                    }

                    // Card badge (top-right)
                    if player.redCards > 0 || player.yellowCards > 0 {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(player.redCards > 0 ? Color(red: 0.96, green: 0.24, blue: 0.28) : Color(red: 0.98, green: 0.82, blue: 0.16))
                            .frame(width: 7, height: 10)
                            .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).stroke(Color.black.opacity(0.65), lineWidth: 0.8))
                            .offset(x: 13, y: -12)
                    }

                    // Subbed out badge (bottom-right)
                    if player.subbedOut {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().stroke(Color.black.opacity(0.7), lineWidth: 1))
                            .offset(x: 13, y: 12)
                    }
                }

                Text(player.shortName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(Color.black.opacity(isFocused ? 0.86 : 0.56))
                    )
                    .overlay(
                        Capsule()
                            .stroke(isFocused ? Color.white.opacity(0.9) : Color.clear, lineWidth: 1)
                    )
                    .frame(maxWidth: 94)
            }
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedTarget, equals: .formationPlayer(focusID))
    }

    private func formationSquadSection(
        title: String,
        awayPlayers: [IPTVSportsFormationPlayer],
        homePlayers: [IPTVSportsFormationPlayer],
        awayColor: Color,
        homeColor: Color,
        prefix: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white.opacity(0.78))
                .padding(.horizontal, 6)

            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 8) {
                    ForEach(awayPlayers) { player in
                        formationSquadRow(
                            player: player,
                            kitColor: awayColor,
                            focusID: "list:\(prefix):away:\(player.id)"
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)

                VStack(spacing: 8) {
                    ForEach(homePlayers) { player in
                        formationSquadRow(
                            player: player,
                            kitColor: homeColor,
                            focusID: "list:\(prefix):home:\(player.id)"
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }

    private func formationSquadRow(
        player: IPTVSportsFormationPlayer,
        kitColor: Color,
        focusID: String
    ) -> some View {
        let isFocused = focusedTarget == .formationPlayer(focusID)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        return Button {} label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(kitColor.opacity(0.88))
                        .frame(width: 30, height: 30)
                        .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
                    Text(player.jersey.isEmpty ? "-" : player.jersey)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(player.displayName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if !player.positionAbbrev.isEmpty {
                        Text(player.positionAbbrev)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.58))
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    if player.goalCount > 0 {
                        Text(player.goalCount > 1 ? "⚽️ ×\(player.goalCount)" : "⚽️")
                            .font(.system(size: 13, weight: .bold))
                    }
                    if player.assistCount > 0 {
                        Text("A\(player.assistCount > 1 ? "×\(player.assistCount)" : "")")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.white.opacity(0.16)))
                    }
                    if player.yellowCards > 0 {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Color(red: 0.98, green: 0.82, blue: 0.16))
                            .frame(width: 9, height: 13)
                    }
                    if player.redCards > 0 {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Color(red: 0.96, green: 0.24, blue: 0.28))
                            .frame(width: 9, height: 13)
                    }
                    if player.subbedIn {
                        Text("↑ \(player.subClock ?? "IN")")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color(red: 0.45, green: 0.94, blue: 0.62))
                    } else if player.subbedOut {
                        Text("↓ \(player.subClock ?? "OUT")")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color.orange)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                shape.fill(Color.white.opacity(isFocused ? 0.14 : 0.06))
            )
            .overlay(IPTVFocusOutline(shape: shape))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedTarget, equals: .formationPlayer(focusID))
    }
}

private struct IPTVSportsCustomizeSheet: View {
    enum CustomizeFocus: Hashable {
        case done
        case reset
        case toggle(IPTVSportsLeague)
    }

    let profileID: String
    let sportsPreferences: IPTVSportsPreferences
    let cardSurfaceFill: Color
    let onUpdatePreferences: (IPTVSportsPreferences) -> Void
    let onPDCDartsAPIKeyChanged: () -> Void
    let onDismiss: () -> Void

    @FocusState private var focusedTarget: CustomizeFocus?
    @State private var hasSavedDartsAPIKey = false
    @State private var dartsAPIKeyDraft = ""
    @State private var isValidatingDartsAPIKey = false
    @State private var dartsAPIKeyMessage: String?
    @State private var dartsAPIKeyMessageIsError = false

    var body: some View {
        let enabledLeagues = sportsPreferences.enabledRankedLeagues
        let displayOrder = sportsPreferences.settingsDisplayOrder

        ZStack {
            Color.black.opacity(0.62)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.string("iptv_sports_settings_title", fallback: "Sports Hub"))
                            .font(.system(size: 32, weight: .bold))
                            .foregroundStyle(.white)
                        Text(L10n.string(
                            "iptv_sports_settings_subtitle",
                            fallback: "Disable sports you don't watch and rank your favorites from most to least watched."
                        ))
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    if sportsPreferences != .defaults {
                        Button {
                            onUpdatePreferences(.defaults)
                        } label: {
                            Text(L10n.string("iptv_sports_reset", fallback: "Reset sports order"))
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 11)
                                .background(Capsule().fill(Color.white.opacity(0.14)))
                                .overlay(IPTVFocusOutline(shape: Capsule()))
                        }
                        .buttonStyle(PosterCardButtonStyle())
                        .focused($focusedTarget, equals: .reset)
                    }

                    Button(action: onDismiss) {
                        Text(L10n.string("action_done", fallback: "Done"))
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 11)
                            .background(Capsule().fill(Color.white))
                            .overlay(IPTVFocusOutline(shape: Capsule()))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focused($focusedTarget, equals: .done)
                }

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 12) {
                        ForEach(displayOrder, id: \.self) { league in
                            let rankIndex = enabledLeagues.firstIndex(of: league)
                            customizeRow(
                                league: league,
                                rankNumber: rankIndex.map { $0 + 1 },
                                canMoveUp: rankIndex.map { $0 > 0 } ?? false,
                                canMoveDown: rankIndex.map { $0 < enabledLeagues.count - 1 } ?? false
                            )
                        }

                        pdcDartsAPIKeySection
                            .padding(.top, 10)
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(34)
            .frame(width: 960, height: 780, alignment: .topLeading)
            .clipShape(AppPanelStyle.shape())
            .modifier(IPTVSportsPanelGlassBackground(cardSurfaceFill: cardSurfaceFill))
            .overlay(
                AppPanelStyle.shape()
                    .strokeBorder(Color.white.opacity(0.20), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 28, y: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onAppear {
            hasSavedDartsAPIKey = IPTVPDCDartsAPIKeyStore.load(profileID: profileID) != nil
            Task { @MainActor in
                await Task.yield()
                await Task.yield()
                if let first = displayOrder.first {
                    focusedTarget = .toggle(first)
                } else {
                    focusedTarget = .done
                }
            }
        }
        .onExitCommand(perform: onDismiss)
    }

    private var pdcDartsAPIKeySection: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let accentColor = AppFocusOutline.color
        let trimmedDraft = dartsAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("iptv_sports_darts_api_title", fallback: "PDC Darts Live Scores API Key (Optional)"))
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(L10n.string(
                        "iptv_sports_darts_api_subtitle",
                        fallback: "Add your own TheSportsDB v2 API key to enable live scores for PDC Darts. Stored securely in Keychain for this profile."
                    ))
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 16)

                Text(hasSavedDartsAPIKey
                    ? L10n.string("settings_fusion_badge_url_active", fallback: "Active")
                    : L10n.string("iptv_sports_darts_api_not_set", fallback: "Optional"))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(hasSavedDartsAPIKey ? accentColor : .white.opacity(0.5))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
            }

            HStack(spacing: 14) {
                SecureField(
                    L10n.string("iptv_sports_darts_api_placeholder", fallback: "TheSportsDB v2 API key"),
                    text: $dartsAPIKeyDraft
                )
                .font(.system(size: 19, weight: .medium))
                .textContentType(.password)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white.opacity(0.09))
                )

                Button {
                    saveDartsAPIKey()
                } label: {
                    HStack(spacing: 8) {
                        if isValidatingDartsAPIKey {
                            ProgressView()
                                .scaleEffect(0.75)
                        }
                        Text(L10n.string("action_save", fallback: "Save"))
                            .font(.system(size: 18, weight: .bold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(Color.white))
                    .overlay(IPTVFocusOutline(shape: Capsule()))
                }
                .buttonStyle(PosterCardButtonStyle())
                .disabled(trimmedDraft.isEmpty || isValidatingDartsAPIKey)
                .opacity((trimmedDraft.isEmpty || isValidatingDartsAPIKey) ? 0.5 : 1)

                if hasSavedDartsAPIKey {
                    Button {
                        removeDartsAPIKey()
                    } label: {
                        Text(L10n.string("action_remove", fallback: "Remove"))
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                            .overlay(IPTVFocusOutline(shape: Capsule()))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .disabled(isValidatingDartsAPIKey)
                }
            }

            if let dartsAPIKeyMessage {
                Text(dartsAPIKeyMessage)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(dartsAPIKeyMessageIsError ? Color(red: 1.0, green: 0.45, blue: 0.45) : accentColor)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .background(Color.white.opacity(0.07), in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
    }

    private func saveDartsAPIKey() {
        let trimmed = dartsAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isValidatingDartsAPIKey else { return }
        isValidatingDartsAPIKey = true
        dartsAPIKeyMessage = nil

        Task {
            let result = await IPTVSportsHubService.shared.validateTheSportsDBV2APIKey(trimmed)
            await MainActor.run {
                isValidatingDartsAPIKey = false
                switch result {
                case .valid:
                    IPTVPDCDartsAPIKeyStore.save(trimmed, profileID: profileID)
                    hasSavedDartsAPIKey = true
                    dartsAPIKeyDraft = ""
                    dartsAPIKeyMessageIsError = false
                    dartsAPIKeyMessage = L10n.string(
                        "iptv_sports_darts_api_saved",
                        fallback: "API key verified and saved. Live scores are enabled."
                    )
                    onPDCDartsAPIKeyChanged()
                case .invalidKey:
                    dartsAPIKeyMessageIsError = true
                    dartsAPIKeyMessage = L10n.string(
                        "iptv_sports_darts_api_invalid",
                        fallback: "Invalid API key. Check your TheSportsDB v2 key and try again."
                    )
                case .networkError:
                    IPTVPDCDartsAPIKeyStore.save(trimmed, profileID: profileID)
                    hasSavedDartsAPIKey = true
                    dartsAPIKeyDraft = ""
                    dartsAPIKeyMessageIsError = false
                    dartsAPIKeyMessage = L10n.string(
                        "iptv_sports_darts_api_saved_offline",
                        fallback: "Saved. Could not verify right now — check your connection."
                    )
                    onPDCDartsAPIKeyChanged()
                }
            }
        }
    }

    private func removeDartsAPIKey() {
        IPTVPDCDartsAPIKeyStore.remove(profileID: profileID)
        hasSavedDartsAPIKey = false
        dartsAPIKeyDraft = ""
        dartsAPIKeyMessageIsError = false
        dartsAPIKeyMessage = L10n.string(
            "iptv_sports_darts_api_removed",
            fallback: "API key removed. Using the free PDC Darts schedule."
        )
        onPDCDartsAPIKeyChanged()
    }

    private func customizeRow(
        league: IPTVSportsLeague,
        rankNumber: Int?,
        canMoveUp: Bool,
        canMoveDown: Bool
    ) -> some View {
        let isEnabled = rankNumber != nil
        let isRowFocused = focusedTarget == .toggle(league)
        let accentColor = AppFocusOutline.color
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

        return HStack(spacing: 14) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    let updated = IPTVSportsPreferencesStore.toggling(league, in: sportsPreferences)
                    onUpdatePreferences(updated)
                }
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: "sportscourt.fill")
                        .font(.system(size: 24))
                        .foregroundColor(isEnabled ? accentColor : .white.opacity(0.4))
                        .frame(width: 44, height: 44)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(league.displayName)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundColor(isEnabled ? .white : .white.opacity(0.88))
                                .lineLimit(1)
                            if isEnabled {
                                Text(L10n.string("settings_fusion_badge_url_active", fallback: "Active"))
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(accentColor)
                            }
                        }

                        Text(rankNumber.map { "#\($0)" } ?? L10n.string("iptv_source_disabled", fallback: "Disabled"))
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white.opacity(isEnabled ? 0.6 : 0.38))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 20)

                    Text(isEnabled
                        ? L10n.string("settings_fusion_badge_url_active", fallback: "Active")
                        : L10n.string("iptv_source_disabled", fallback: "Disabled"))
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(isEnabled ? accentColor : .white.opacity(0.42))
                        .lineLimit(1)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(minHeight: 74)
                .background(Color.white.opacity(0.07), in: shape)
                .overlay(
                    shape.strokeBorder(
                        isRowFocused ? AppFocusOutline.color : Color.white.opacity(0.10),
                        lineWidth: isRowFocused ? AppFocusOutline.width : 1
                    )
                )
                .animation(.easeOut(duration: 0.18), value: isRowFocused)
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused($focusedTarget, equals: .toggle(league))
            .focusEffectDisabledIfAvailable()

            IPTVCircleActionButton(
                systemImage: "chevron.up",
                disabled: !canMoveUp,
                accessibilityLabelText: L10n.string("iptv_move_up", fallback: "Move up")
            ) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    let updated = IPTVSportsPreferencesStore.moving(league, delta: -1, in: sportsPreferences)
                    onUpdatePreferences(updated)
                }
            }

            IPTVCircleActionButton(
                systemImage: "chevron.down",
                disabled: !canMoveDown,
                accessibilityLabelText: L10n.string("iptv_move_down", fallback: "Move down")
            ) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    let updated = IPTVSportsPreferencesStore.moving(league, delta: 1, in: sportsPreferences)
                    onUpdatePreferences(updated)
                }
            }
        }
    }
}

struct IPTVCircleActionButton: View {
    let systemImage: String
    let disabled: Bool
    let accessibilityLabelText: String
    let action: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(focused ? .black : .white.opacity(0.8))
                .frame(width: 52, height: 52)
                .background(focused ? Color.white : Color.white.opacity(0.1))
                .clipShape(Circle())
                .opacity(disabled ? 0.35 : 1)
                .scaleEffect(focused && !disabled ? 1.08 : 1)
        }
        .buttonStyle(PosterCardButtonStyle())
        .disabled(disabled)
        .focused($focused)
        .focusEffectDisabledIfAvailable()
        .animation(.easeOut(duration: 0.12), value: focused)
        .accessibilityLabel(accessibilityLabelText)
    }
}

private struct IPTVSportsClearPresentationBackground: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(tvOS)
        if #available(tvOS 16.4, *) {
            content.presentationBackground(.clear)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct IPTVSportsPanelGlassBackground: ViewModifier {
    let cardSurfaceFill: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = AppPanelStyle.shape()
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            content
                .environment(\.onGlassPanel, true)
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(shape.fill(cardSurfaceFill))
                .background(.ultraThinMaterial, in: shape)
        }
    }
}
