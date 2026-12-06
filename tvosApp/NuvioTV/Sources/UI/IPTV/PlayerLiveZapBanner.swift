import SwiftUI

/// Translucent top-centered channel zapping / backup-switch HUD shown briefly
/// inside fullscreen `PlayerView` when switching channels or failing over.
struct PlayerLiveZapBanner: View {
    let channel: IPTVBaseChannel
    let badgeText: String?
    let programmes: [IPTVProgramme]

    private var now: Date { Date() }

    private var currentProgramme: IPTVProgramme? {
        IPTVChannelGuideLookup.currentProgramme(in: programmes, at: now)
    }

    private var nextProgramme: IPTVProgramme? {
        IPTVChannelGuideLookup.upcomingProgrammes(in: programmes, at: now, limit: 1).first
    }

    private var progress: CGFloat? {
        guard let currentProgramme else { return nil }
        let total = currentProgramme.end.timeIntervalSince(currentProgramme.start)
        guard total > 0 else { return nil }
        return CGFloat(min(max(now.timeIntervalSince(currentProgramme.start) / total, 0), 1))
    }

    var body: some View {
        VStack {
            HStack(spacing: 18) {
                IPTVChannelBadgeView(channel: channel, size: CGSize(width: 64, height: 64))

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text(channel.name)
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        if let badgeText, !badgeText.isEmpty {
                            Text(badgeText)
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color(red: 0.65, green: 0.35, blue: 0.95).opacity(0.65)))
                        } else if !channel.sourceName.isEmpty {
                            Text(channel.sourceName)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.75))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.white.opacity(0.14)))
                        }
                    }

                    if let current = currentProgramme {
                        Text(current.title)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(1)

                        if let progress {
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.16))
                                Capsule()
                                    .fill(Color(red: 0.72, green: 0.48, blue: 1.0))
                                    .scaleEffect(x: progress, y: 1, anchor: .leading)
                            }
                            .frame(width: 340, height: 4)
                            .clipShape(Capsule())
                        }
                    } else {
                        Text(L10n.string("iptv_live_badge", fallback: "Live"))
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white.opacity(0.72))
                    }

                    if let next = nextProgramme {
                        Text("\(L10n.string("iptv_up_next", fallback: "Up next")): \(next.title)")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .frame(maxWidth: 680)
            .background {
                AppPanelStyle.shape(AppPanelStyle.compactCornerRadius)
                    .fill(Color.black.opacity(0.45))
                    .glassRoundedRect(cornerRadius: AppPanelStyle.compactCornerRadius)
            }
            .overlay(
                AppPanelStyle.shape(AppPanelStyle.compactCornerRadius)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
            .padding(.top, 46)

            Spacer()
        }
        .allowsHitTesting(false)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
