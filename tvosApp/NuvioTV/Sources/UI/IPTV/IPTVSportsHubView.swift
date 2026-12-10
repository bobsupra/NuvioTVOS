import SwiftUI

/// Dedicated Sports Hub showing live game scorecards, upcoming schedules across
/// major leagues matched to configured Live TV channels/add-ons, plus live
/// sports detected directly from EPG listings.
struct IPTVSportsHubView: View {
    let channels: [IPTVBaseChannel]
    let epgSportsChannels: [IPTVBaseChannel]
    let guideByChannel: [String: [IPTVProgramme]]
    let guideNow: Date
    let cardSurfaceFill: Color
    let isActive: Bool
    let focusRequestID: UUID
    let sportsPreferences: IPTVSportsPreferences
    let onOpenSettings: () -> Void
    let onTuneChannel: (IPTVBaseChannel) -> Void
    let onExitToSidebar: () -> Void

    @State private var selectedLeague: IPTVSportsLeague = .all
    @State private var liveOnlyFilter = false
    @State private var matchedEvents: [IPTVSportsMatchedEvent] = []
    @State private var isLoading = false
    @State private var selectedDetailEvent: IPTVSportsMatchedEvent?
    @State private var lastOpenedEventID: String?
    @State private var pendingTuneChannel: IPTVBaseChannel?
    @State private var pendingOpenSettingsAfterDetailDismiss = false
    @FocusState private var liveOnlyFocused: Bool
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
                                    fallback: "All sports leagues are disabled in Live TV Settings."
                                ))
                                .font(.system(size: 21, weight: .medium))
                                .foregroundStyle(.white.opacity(0.72))

                                Button(action: onOpenSettings) {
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
        .task(id: "\(isActive)|\(channels.count)|\(guideByChannel.count)|\(sportsPreferences.enabledRankedLeagues.map(\.rawValue).joined(separator: ","))") {
            guard isActive else { return }
            await loadAndMatch(forceRefresh: false)
        }
        .sheet(item: $selectedDetailEvent, onDismiss: handleDetailDismiss) { eventItem in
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
                onOpenSettings()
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
                if isHeadToHead {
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
                            hasScores: hasScores
                        )
                        teamColumn(
                            logoURL: event.homeLogoURL,
                            abbrev: event.homeAbbrev,
                            fullName: event.homeTeam,
                            score: event.homeScore,
                            hasScores: hasScores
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
                        matchupTeamLogo(url: event.homeLogoURL, abbrev: event.homeAbbrev, hasScores: false)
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

                VStack {
                    cardStatusOverlay(event: event, isLive: isLive)
                        .padding(.top, 14)
                    Spacer()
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

    private func teamColumn(
        logoURL: URL?,
        abbrev: String,
        fullName: String,
        score: String?,
        hasScores: Bool
    ) -> some View {
        VStack(spacing: 0) {
            matchupTeamLogo(url: logoURL, abbrev: abbrev, hasScores: hasScores)

            Spacer().frame(height: hasScores ? 8 : 14)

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
        .padding(.top, 46)
        .padding(.bottom, 42)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func matchupTeamLogo(url: URL?, abbrev: String, hasScores: Bool) -> some View {
        let width: CGFloat = hasScores ? 120 : 132
        let height: CGFloat = hasScores ? 104 : 114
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
        case .ufc:
            colors = [Color(red: 0.54, green: 0.12, blue: 0.14).opacity(0.90), Color(red: 0.16, green: 0.11, blue: 0.16).opacity(0.95)]
        case .f1:
            colors = [Color(red: 0.60, green: 0.14, blue: 0.16).opacity(0.88), Color(red: 0.18, green: 0.14, blue: 0.22).opacity(0.95)]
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
            guard isActive, selectedDetailEvent == nil, focusRequestID == requestID else { return }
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
        let events = await IPTVSportsHubService.shared.fetchEvents(for: enabledLeagues, forceRefresh: forceRefresh)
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
            if isHeadToHead {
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

    private var tabPillsRow: some View {
        HStack(spacing: 12) {
            ForEach(DetailTab.allCases, id: \.self) { tab in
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
