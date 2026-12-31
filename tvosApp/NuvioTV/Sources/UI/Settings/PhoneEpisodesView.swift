import SwiftUI

/// Leads there from Settings, while a phone asks for new episodes.
struct PhoneEpisodesRow: View {
    let accentColor: Color

    @ObservedObject private var notices = PhoneNotices.shared
    @State private var isShown = false

    var body: some View {
        if EpisodeNoticeChoices.isOffered {
            SettingsActionRow(
                title: L10n.string("phone_episodes", fallback: "Episode Alerts"),
                subtitle: L10n.string("phone_episodes_row_subtitle", fallback: "Which series your phone hears about when they have a new episode"),
                value: "", accentColor: accentColor
            ) { isShown = true }
                .fullScreenCover(isPresented: $isShown) { PhoneEpisodesView(accentColor: accentColor) }
        }
    }
}

/// The series whose new episodes the phones hear about, each with its switch (`EpisodeNoticeChoices`).
struct PhoneEpisodesView: View {
    let accentColor: Color

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var calendar = CalendarViewModel.shared
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @State private var series: [EpisodeNoticeChoices.Series] = []

    var body: some View {
        ZStack {
            Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text(L10n.string("phone_episodes", fallback: "Episode Alerts"))
                        .font(.appFont(size: 36, weight: .bold))
                        .foregroundColor(.white)
                    Text(L10n.string(
                        "phone_episodes_subtitle",
                        fallback: "Your phone hears about new episodes of these series: what you watch and what you added to the calendar"
                    ))
                    .font(.appFont(size: 20, weight: .medium))
                    .foregroundColor(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)

                    if series.isEmpty {
                        SettingsActionRow(
                            title: L10n.string("phone_episodes_none", fallback: "No series in the calendar yet"), subtitle: "", value: "", accentColor: accentColor
                        ) { dismiss() }
                    } else {
                        SettingsToggleRow(
                            title: L10n.string("phone_episodes_all", fallback: "All Series"),
                            subtitle: L10n.format("phone_episodes_count", fallback: "%1$d of %2$d on", series.filter(\.isOn).count, series.count),
                            isOn: Binding(get: { series.allSatisfy(\.isOn) }, set: { set($0, series.map(\.id)) }), accentColor: accentColor
                        )
                        section(L10n.string("phone_episodes_ahead", fallback: "New Episodes Ahead"), series.filter { $0.next != nil })
                        section(L10n.string("phone_episodes_others", fallback: "Other Series"), series.filter { $0.next == nil })
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 60)
            }
        }
        .onAppear {
            series = EpisodeNoticeChoices.all()
            calendar.loadIfNeeded(maxAge: 3 * 3600)
        }
        // The next episodes are known once the calendar has loaded.
        .onChange(of: calendar.isRefreshing) { _, _ in series = EpisodeNoticeChoices.all() }
        .onReceive(NotificationCenter.default.publisher(for: EpisodeNoticeChoices.changed)) { _ in series = EpisodeNoticeChoices.all() }
        .onExitCommand { dismiss() }
    }

    @ViewBuilder private func section(_ title: String, _ series: [EpisodeNoticeChoices.Series]) -> some View {
        if !series.isEmpty {
            Text(title)
                .font(.appFont(size: 28, weight: .bold))
                .foregroundColor(.white)
                .padding(.top, 24)
            ForEach(series) { one in
                SettingsToggleRow(
                    title: one.name,
                    subtitle: one.next.map { L10n.format("phone_episodes_next", fallback: "Next episode %@", $0.startDate(in: .current).formatted(date: .abbreviated, time: .omitted)) }
                        ?? L10n.string("phone_episodes_no_next", fallback: "No new episode announced"),
                    isOn: Binding(get: { one.isOn }, set: { set($0, [one.id]) }), accentColor: accentColor
                )
            }
        }
    }

    private func set(_ isOn: Bool, _ ids: [String]) {
        let ids = Set(ids), items = series.filter { ids.contains($0.id) }.map(\.item)
        for index in series.indices where ids.contains(series[index].id) { series[index].isOn = isOn }
        Task { await EpisodeNoticeChoices.set(isOn, for: items) }
    }
}
