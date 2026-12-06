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

    private enum PickerFocusTarget: Hashable {
        case close
        case channel(String)
    }

    @State private var selectedLeague: IPTVSportsLeague = .all
    @State private var liveOnlyFilter = false
    @State private var matchedEvents: [IPTVSportsMatchedEvent] = []
    @State private var isLoading = false
    @State private var channelPickerEvent: IPTVSportsMatchedEvent?
    @State private var statusBannerMessage: String?
    @FocusState private var liveOnlyFocused: Bool
    @FocusState private var focusedEventID: String?
    @FocusState private var focusedEPGChannelID: String?
    @FocusState private var focusedPickerTarget: PickerFocusTarget?
    @Namespace private var pickerFocusScope
    @State private var pendingInitialFocus = false

    private let startTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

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
        ZStack {
            VStack(alignment: .leading, spacing: 14) {
                headerRow
                    .focusSection()

                if !sportsPreferences.filterBarLeagues.isEmpty {
                    leagueFilterBar
                        .focusSection()
                }

                if let statusBannerMessage {
                    Text(statusBannerMessage)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.orange)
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
                    .padding(.vertical, 6)
                }
                .focusSection()
            }
            .disabled(channelPickerEvent != nil)
            .onExitCommand {
                if channelPickerEvent != nil {
                    channelPickerEvent = nil
                } else {
                    onExitToSidebar()
                }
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

            if let eventItem = channelPickerEvent {
                matchedChannelPickerOverlay(eventItem)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.string("iptv_sports_hub_title", fallback: "Sports Hub"))
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(.white)
                Text(L10n.format(
                    "iptv_sports_hub_subtitle",
                    fallback: "%d live matchups · matched to %d channels",
                    liveMatchedEvents.count,
                    channels.count
                ))
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
            }

            Spacer()

            Button {
                liveOnlyFilter.toggle()
            } label: {
                Label(
                    L10n.string("iptv_sports_live_only", fallback: "Live Only"),
                    systemImage: liveOnlyFilter ? "dot.radiowaves.left.and.right" : "circle"
                )
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(liveOnlyFilter ? .black : .white)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Capsule().fill(liveOnlyFilter ? Color.white : Color.white.opacity(0.11)))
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
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Capsule().fill(Color.white.opacity(0.11)))
                .overlay(IPTVFocusOutline(shape: Capsule()))
            }
            .buttonStyle(PosterCardButtonStyle())

            Button {
                Task { await loadAndMatch(forceRefresh: true) }
            } label: {
                Label(L10n.string("action_refresh", fallback: "Refresh"), systemImage: "arrow.clockwise")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.white.opacity(0.11)))
                    .overlay(IPTVFocusOutline(shape: Capsule()))
            }
            .buttonStyle(PosterCardButtonStyle())
            .disabled(isLoading)
        }
    }

    private var leagueFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(sportsPreferences.filterBarLeagues) { league in
                    let isSelected = selectedLeague == league
                    Button {
                        selectedLeague = league
                    } label: {
                        Text(league.displayName)
                            .font(.system(size: 18, weight: isSelected ? .bold : .medium))
                            .foregroundColor(isSelected ? .black : .white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(isSelected ? Color.white : Color.white.opacity(0.11)))
                            .overlay(IPTVFocusOutline(shape: Capsule(), color: isSelected ? .black.opacity(0.8) : nil))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                }
            }
            .padding(.vertical, 2)
        }
        .frame(height: 50)
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(.white)
            Text("\(count)")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white.opacity(0.7))
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.12)))
        }
    }

    private func eventGrid(_ items: [IPTVSportsMatchedEvent]) -> some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 16),
                GridItem(.flexible(), spacing: 16),
                GridItem(.flexible(), spacing: 16)
            ],
            spacing: 16
        ) {
            ForEach(items) { item in
                eventCard(item)
            }
        }
    }

    private func eventCard(_ item: IPTVSportsMatchedEvent) -> some View {
        let event = item.event
        let isLive = event.state == .live
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        return Button {
            handleEventTap(item)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(event.league.displayName)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.12)))

                    Spacer()

                    if isLive {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 8, height: 8)
                            Text(event.statusText.isEmpty ? "LIVE" : event.statusText)
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.red.opacity(0.28)))
                    } else {
                        Text(startTimeFormatter.string(from: event.startDate))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                }

                if !event.awayTeam.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        scoreLine(team: event.awayAbbrev, fullName: event.awayTeam, score: event.awayScore)
                        scoreLine(team: event.homeAbbrev, fullName: event.homeTeam, score: event.homeScore)
                    }
                } else {
                    Text(event.name)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    if let firstMatch = item.matchedChannels.first {
                        Image(systemName: "play.tv.fill")
                            .font(.system(size: 14, weight: .bold))
                        Text(item.matchedChannels.count > 1
                            ? "\(firstMatch.name) +\(item.matchedChannels.count - 1)"
                            : firstMatch.name)
                            .lineLimit(1)
                    } else if let broadcast = event.broadcasts.first {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 13))
                        Text(broadcast)
                            .lineLimit(1)
                    } else {
                        Text(L10n.string("iptv_sports_no_channel", fallback: "No matching channel"))
                    }
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(item.matchedChannels.isEmpty ? Color.white.opacity(0.5) : Color(red: 0.78, green: 0.56, blue: 1.0))
            }
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 196, alignment: .topLeading)
            .background(shape.fill(cardSurfaceFill))
            .overlay(shape.stroke(Color.white.opacity(0.10), lineWidth: 1))
            .overlay(IPTVFocusOutline(shape: shape))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedEventID, equals: item.id)
        .onChange(of: focusedEventID) { _, newValue in
            if newValue == item.id { pendingInitialFocus = false }
        }
    }

    private func scoreLine(team: String, fullName: String, score: String?) -> some View {
        HStack {
            Text(fullName.isEmpty ? team : fullName)
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer()
            if let score, !score.isEmpty {
                Text(score)
                    .font(.system(size: 21, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
        }
    }

    private func epgSportsChannelCard(_ channel: IPTVBaseChannel) -> some View {
        let title = channel.guideLookupKeys()
            .lazy
            .compactMap { guideByChannel[$0] }
            .first(where: { !$0.isEmpty })
            .flatMap { IPTVChannelGuideLookup.currentProgramme(in: $0, at: guideNow)?.title }
            ?? channel.name
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return Button {
            onTuneChannel(channel)
        } label: {
            HStack(spacing: 14) {
                IPTVChannelBadgeView(channel: channel, size: CGSize(width: 56, height: 56))
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.name)
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(2)
                }
            }
            .padding(14)
            .frame(width: 360, alignment: .leading)
            .background(shape.fill(cardSurfaceFill))
            .overlay(shape.stroke(Color.white.opacity(0.10), lineWidth: 1))
            .overlay(IPTVFocusOutline(shape: shape))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedEPGChannelID, equals: channel.id)
        .onChange(of: focusedEPGChannelID) { _, newValue in
            if newValue == channel.id { pendingInitialFocus = false }
        }
    }

    private func matchedChannelPickerOverlay(_ matched: IPTVSportsMatchedEvent) -> some View {
        ZStack {
            Color.black.opacity(0.72).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(matched.event.name)
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(.white)
                        Text(L10n.string("iptv_sports_pick_channel", fallback: "Choose a channel to watch"))
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    Spacer()
                    Button {
                        channelPickerEvent = nil
                    } label: {
                        Text(L10n.string("action_close", fallback: "Close"))
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color.white.opacity(0.12)))
                            .overlay(IPTVFocusOutline(shape: Capsule()))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focused($focusedPickerTarget, equals: .close)
                }

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 10) {
                        ForEach(matched.matchedChannels) { channel in
                            Button {
                                channelPickerEvent = nil
                                onTuneChannel(channel)
                            } label: {
                                HStack(spacing: 14) {
                                    IPTVChannelBadgeView(channel: channel, size: CGSize(width: 48, height: 48))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(channel.name)
                                            .font(.system(size: 20, weight: .bold))
                                            .foregroundStyle(.white)
                                        if !channel.sourceName.isEmpty {
                                            Text(channel.sourceName)
                                                .font(.system(size: 15, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.6))
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 18))
                                        .foregroundStyle(Color(red: 0.78, green: 0.56, blue: 1.0))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.08)))
                                .overlay(IPTVFocusOutline(shape: RoundedRectangle(cornerRadius: 14)))
                            }
                            .buttonStyle(PosterCardButtonStyle())
                            .focused($focusedPickerTarget, equals: .channel(channel.id))
                        }
                    }
                }
            }
            .padding(32)
            .frame(maxWidth: 760, maxHeight: 620)
            .background(
                AppPanelStyle.shape()
                    .fill(cardSurfaceFill)
                    .glassRoundedRect(cornerRadius: AppPanelStyle.outerCornerRadius)
            )
            .overlay(
                AppPanelStyle.shape()
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            )
        }
        .focusScope(pickerFocusScope)
        .onAppear {
            let firstChannelID = matched.matchedChannels.first?.id
            Task { @MainActor in
                await Task.yield()
                await Task.yield()
                guard channelPickerEvent?.id == matched.id else { return }
                if let firstChannelID {
                    focusedPickerTarget = .channel(firstChannelID)
                } else {
                    focusedPickerTarget = .close
                }
            }
        }
    }

    private func focusEntryItem(requestID: UUID) {
        Task { @MainActor in
            await Task.yield()
            await Task.yield()
            guard isActive, channelPickerEvent == nil, focusRequestID == requestID else { return }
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
        if item.matchedChannels.count == 1, let single = item.matchedChannels.first {
            statusBannerMessage = nil
            onTuneChannel(single)
        } else if item.matchedChannels.count > 1 {
            statusBannerMessage = nil
            channelPickerEvent = item
        } else {
            statusBannerMessage = L10n.string(
                "iptv_sports_no_match_toast",
                fallback: "No matching channel found in your current Live TV sources."
            )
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
