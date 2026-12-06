import SwiftUI

/// Right-anchored translucent mini-guide for switching Live TV channels,
/// browsing Favorites/Recents, or manually picking grouped backup feeds
/// without leaving fullscreen playback.
struct PlayerLiveChannelsPanel: View {
    enum FilterTab: String, CaseIterable, Identifiable {
        case all
        case favorites
        case recent
        case backups

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return L10n.string("action_all", fallback: "All")
            case .favorites: return L10n.string("iptv_nav_favorites", fallback: "Favorites")
            case .recent: return L10n.string("iptv_nav_recent", fallback: "Recent")
            case .backups: return L10n.string("iptv_backup_feeds_tab", fallback: "Backups")
            }
        }
    }

    @ObservedObject var viewModel: PlayerViewModel
    @ObservedObject private var bridge = IPTVLivePlaybackBridge.shared
    @State private var selectedTab: FilterTab = .all
    @State private var now = Date()
    @FocusState private var focusedRowID: String?

    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw

    private var rowCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16)
    }

    private var currentChannel: IPTVBaseChannel? {
        bridge.currentChannel
    }

    private var availableTabs: [FilterTab] {
        var tabs: [FilterTab] = [.all, .favorites, .recent]
        if let current = currentChannel, !current.backups.isEmpty {
            tabs.append(.backups)
        }
        return tabs
    }

    private var displayedChannels: [IPTVBaseChannel] {
        switch selectedTab {
        case .all:
            return bridge.channels
        case .favorites:
            let favs = bridge.favoriteChannelIDs
            return bridge.channels.filter { favs.contains($0.id) }
        case .recent:
            let byID = Dictionary(uniqueKeysWithValues: bridge.channels.map { ($0.id, $0) })
            return bridge.recentChannelIDs.compactMap { byID[$0] }
        case .backups:
            return []
        }
    }

    var body: some View {
        PlayerSidePanelChrome(
            title: L10n.string("iptv_player_channels_title", fallback: "Live Channels"),
            width: 680,
            onExit: { viewModel.closeSidePanel() }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    ForEach(availableTabs) { tab in
                        let isSelected = selectedTab == tab
                        Button {
                            selectedTab = tab
                        } label: {
                            Text(tab.title)
                                .font(.system(size: 18, weight: isSelected ? .bold : .medium))
                                .foregroundColor(isSelected ? .black : .white.opacity(0.88))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? Color.white : Color.white.opacity(0.10))
                                )
                                .overlay(IPTVFocusOutline(
                                    shape: Capsule(),
                                    color: isSelected ? Color.black.opacity(0.8) : nil
                                ))
                        }
                        .buttonStyle(PosterCardButtonStyle())
                    }
                }
                .focusSection()

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 10) {
                            if selectedTab == .backups, let current = currentChannel {
                                backupRow(
                                    id: "backup:0",
                                    name: current.name,
                                    sourceName: current.sourceName,
                                    channel: current,
                                    backupIndex: 0,
                                    isActive: bridge.currentBackupIndex == 0
                                )
                                ForEach(Array(current.backups.enumerated()), id: \.element.id) { idx, backup in
                                    let backupChannel = IPTVBaseChannel(
                                        id: backup.id,
                                        sourceID: backup.sourceID,
                                        sourceName: backup.sourceName,
                                        rawChannelID: backup.rawChannelID,
                                        name: backup.name,
                                        logoURL: backup.logoURL,
                                        group: current.group,
                                        category: current.category,
                                        guideID: backup.guideID,
                                        brandColorIndex: IPTVBaseChannel.colorIndex(for: backup.name),
                                        logoText: String(backup.name.prefix(3)).uppercased(),
                                        streamURL: backup.streamURL
                                    )
                                    backupRow(
                                        id: "backup:\(idx + 1)",
                                        name: backup.name,
                                        sourceName: backup.sourceName,
                                        channel: backupChannel,
                                        backupIndex: idx + 1,
                                        isActive: bridge.currentBackupIndex == idx + 1
                                    )
                                }
                            } else if displayedChannels.isEmpty {
                                Text(emptyStateMessage)
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.6))
                                    .frame(maxWidth: .infinity, minHeight: 140)
                            } else {
                                ForEach(Array(displayedChannels.enumerated()), id: \.element.id) { index, channel in
                                    channelRow(index: index, channel: channel)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .focusSection()
                    .onAppear {
                        now = Date()
                        if let currentID = bridge.currentChannelID {
                            focusedRowID = currentID
                            DispatchQueue.main.async {
                                proxy.scrollTo(currentID, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    private var emptyStateMessage: String {
        switch selectedTab {
        case .favorites: return L10n.string("iptv_empty_favorites", fallback: "No favorite channels")
        case .recent: return L10n.string("iptv_empty_recent", fallback: "No recently watched channels")
        default: return L10n.string("iptv_no_channels", fallback: "No channels available")
        }
    }

    private func channelRow(index: Int, channel: IPTVBaseChannel) -> some View {
        let isCurrent = bridge.currentChannelID == channel.id
        let isFocused = focusedRowID == channel.id
        let programmes = bridge.programmes(for: channel)
        let currentProgramme = programmes.isEmpty ? nil : IPTVChannelGuideLookup.currentProgramme(in: programmes, at: now)

        return Button {
            viewModel.switchLiveChannel(to: channel, backupIndex: 0)
            viewModel.closeSidePanel()
        } label: {
            HStack(spacing: 14) {
                Text("\(index + 1)")
                    .font(.system(size: 16, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(isFocused ? Color.black.opacity(0.55) : Color.white.opacity(0.5))
                    .frame(width: 34, alignment: .trailing)

                IPTVChannelBadgeView(channel: channel, size: CGSize(width: 48, height: 48))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(channel.name)
                            .font(.system(size: 21, weight: .bold))
                            .foregroundStyle(isFocused ? .black : .white)
                            .lineLimit(1)

                        if !channel.backups.isEmpty {
                            Text("+\(channel.backups.count)")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(isFocused ? .black.opacity(0.7) : .white.opacity(0.75))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(isFocused ? Color.black.opacity(0.12) : Color.white.opacity(0.14)))
                        }
                    }

                    if let programme = currentProgramme {
                        Text(programme.title)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(isFocused ? Color.black.opacity(0.65) : Color.white.opacity(0.65))
                            .lineLimit(1)

                        let total = programme.end.timeIntervalSince(programme.start)
                        if total > 0 {
                            let progress = min(max(now.timeIntervalSince(programme.start) / total, 0), 1)
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(isFocused ? Color.black.opacity(0.14) : Color.white.opacity(0.14))
                                Capsule()
                                    .fill(isFocused ? Color(red: 0.45, green: 0.20, blue: 0.85) : Color(red: 0.72, green: 0.48, blue: 1.0))
                                    .scaleEffect(x: CGFloat(progress), y: 1, anchor: .leading)
                            }
                            .frame(height: 3)
                            .clipShape(Capsule())
                        }
                    } else if !channel.sourceName.isEmpty {
                        Text(channel.sourceName)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(isFocused ? Color.black.opacity(0.55) : Color.white.opacity(0.5))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if isCurrent {
                    Image(systemName: "waveform")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(isFocused ? Color(red: 0.45, green: 0.20, blue: 0.85) : Color(red: 0.78, green: 0.56, blue: 1.0))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                    .fill(isFocused ? Color.white : (isCurrent ? Color(red: 0.65, green: 0.35, blue: 0.95).opacity(0.20) : Color.white.opacity(0.07)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                    .strokeBorder(isCurrent && !isFocused ? Color(red: 0.72, green: 0.48, blue: 1.0) : .clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedRowID, equals: channel.id)
        .id(channel.id)
    }

    private func backupRow(
        id: String,
        name: String,
        sourceName: String,
        channel: IPTVBaseChannel,
        backupIndex: Int,
        isActive: Bool
    ) -> some View {
        let isFocused = focusedRowID == id
        return Button {
            guard let targetChannel = currentChannel else { return }
            viewModel.switchLiveChannel(to: targetChannel, backupIndex: backupIndex)
            viewModel.closeSidePanel()
        } label: {
            HStack(spacing: 14) {
                IPTVChannelBadgeView(channel: channel, size: CGSize(width: 44, height: 44))
                VStack(alignment: .leading, spacing: 3) {
                    Text(name)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(isFocused ? .black : .white)
                        .lineLimit(1)
                    Text(backupIndex == 0
                        ? "\(L10n.string("iptv_primary_feed", fallback: "Primary")) · \(sourceName)"
                        : "\(L10n.string("iptv_backup_feed", fallback: "Backup")) · \(sourceName)")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(isFocused ? Color.black.opacity(0.65) : Color.white.opacity(0.65))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(isFocused ? Color(red: 0.45, green: 0.20, blue: 0.85) : Color(red: 0.78, green: 0.56, blue: 1.0))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.08))
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedRowID, equals: id)
        .id(id)
    }
}
