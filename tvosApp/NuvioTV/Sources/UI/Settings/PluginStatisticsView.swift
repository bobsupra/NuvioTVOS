import SwiftUI

enum PluginStatisticsText {
    /// "Today: 71 requests · 44 with results · 14 empty · 13 failed"
    static func line(_ count: PluginStatistics.Count, prefix: String = "") -> String {
        var parts = [requests(count.requests), "\(number(count.ok)) with results"]
        if count.empty > 0 { parts.append("\(number(count.empty)) empty") }
        if count.failed > 0 { parts.append("\(number(count.failed)) failed") }
        return prefix + parts.joined(separator: " · ")
    }

    static func requests(_ count: Int) -> String { "\(number(count)) \(count == 1 ? "request" : "requests")" }
    static func releases(_ count: Int) -> String { "\(number(count)) \(count == 1 ? "release" : "releases")" }
    static func number(_ value: Int) -> String { value.formatted(.number) }

    static func time(_ milliseconds: Int?) -> String? {
        guard let milliseconds else { return nil }
        return milliseconds < 1_000 ? "\(milliseconds) ms" : (Double(milliseconds) / 1_000).formatted(.number.precision(.fractionLength(1))) + " s"
    }

    static func day(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? "Today" : date.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// A plugin's settings → Statistics: how its sources answered (`PluginStatistics`), in one of three
/// looks. The numbers are the plugin's; nothing is counted or kept here.
struct PluginStatisticsView: View {
    enum Look: String, CaseIterable {
        case overview, cards, rows

        var title: String {
            switch self {
            case .overview: return "Overview"
            case .cards: return "Cards"
            case .rows: return "Rows"
            }
        }
    }

    let name: String
    let sources: [PluginStatistics]

    @SettingsDismiss private var dismiss
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    /// The look that was open last.
    @AppStorage("plugin_statistics_look") private var look = Look.overview.rawValue
    @State private var wholeMonth = false

    var body: some View {
        ZStack {
            Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("\(name) Statistics")
                            .font(.system(size: 36, weight: .bold))
                            .foregroundColor(.white)
                        Text("Counted by the plugin and kept only on this Apple TV, for \(PluginStatistics.dayCount) days")
                            .font(.appFont(size: 20, weight: .medium))
                            .foregroundColor(.white.opacity(0.62))
                    }
                    HStack(spacing: 14) {
                        ForEach(Look.allCases, id: \.self) { item in
                            StatisticsChip(title: item.title, isOn: look == item.rawValue) { look = item.rawValue }
                        }
                        Spacer(minLength: 40)
                        StatisticsChip(title: "Today", isOn: !wholeMonth) { wholeMonth = false }
                        StatisticsChip(title: "Last \(PluginStatistics.dayCount) Days", isOn: wholeMonth) { wholeMonth = true }
                    }
                    .focusSection()
                    StatisticsLegend(hasLimit: sources.contains { $0.limit != nil })
                    switch Look(rawValue: look) ?? .overview {
                    case .overview: overview
                    case .cards: cards
                    case .rows: rows
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 60)
            }
        }
        .onExitCommand { dismiss() }
        .phoneSettingsInstead {
            Color.clear.phoneSettingsHead("\(name) Statistics", "Counted by the plugin and kept only on this Apple TV, for \(PluginStatistics.dayCount) days")
            VStack {
                StatisticsChip(title: "Today", isOn: !wholeMonth) { wholeMonth = false }
                StatisticsChip(title: "Last \(PluginStatistics.dayCount) Days", isOn: wholeMonth) { wholeMonth = true }
            }
            .phoneSettingsPicks("")
            ForEach(sources.indices, id: \.self) { index in
                let source = sources[index], count = count(source)
                Color.clear.phoneSettingsNote(
                    source.name,
                    [
                        PluginStatisticsText.requests(count.requests), PluginStatisticsText.releases(count.items), count.failed == 0 ? nil : "\(count.failed) failed",
                        PluginStatisticsText.time(count.averageMilliseconds),
                    ].compactMap { $0 }.joined(separator: " · ")
                )
            }
        }
    }

    private func count(_ source: PluginStatistics) -> PluginStatistics.Count {
        let days = source.lastDays()
        return wholeMonth ? PluginStatistics.total(days) : days.last?.count ?? PluginStatistics.Count()
    }

    // MARK: Looks

    @ViewBuilder
    private var overview: some View {
        let total = sources.map(count).reduce(PluginStatistics.Count(), +)
        HStack(spacing: 20) {
            StatisticsTile(title: "Requests", value: PluginStatisticsText.number(total.requests))
            StatisticsTile(
                title: "With Results",
                value: total.requests == 0 ? "–" : (Double(total.ok) / Double(total.requests)).formatted(.percent.precision(.fractionLength(0))),
                color: StatisticsColor.ok
            )
            StatisticsTile(title: "Failed", value: PluginStatisticsText.number(total.failed), color: StatisticsColor.failed)
            StatisticsTile(title: "Releases", value: PluginStatisticsText.number(total.items))
            StatisticsTile(title: "Average Answer", value: PluginStatisticsText.time(total.averageMilliseconds) ?? "–")
        }
        StatisticsDays(days: PluginStatistics.lastDays(sources))
        rows
    }

    private var cards: some View {
        VStack(spacing: 24) {
            ForEach(Array(stride(from: 0, to: sources.count, by: 3)), id: \.self) { first in
                HStack(alignment: .top, spacing: 24) {
                    ForEach(first..<(first + 3), id: \.self) { index in
                        if index < sources.count {
                            card(sources[index])
                        } else {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
                // Cards next to each other are as tall as the tallest one.
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .focusSection()
    }

    private func card(_ source: PluginStatistics) -> some View {
        let count = count(source)
        return StatisticsPanel(fillsHeight: true) {
            HStack(spacing: 12) {
                Text(source.name).font(.appFont(size: 26, weight: .bold)).foregroundColor(.white).lineLimit(1)
                Spacer(minLength: 8)
                StatisticsState(source: source)
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(PluginStatisticsText.number(count.requests)).font(.appFont(size: 46, weight: .bold)).foregroundColor(.white).monospacedDigit()
                Text(count.requests == 1 ? "request" : "requests").font(.appFont(size: 20, weight: .medium)).foregroundColor(.white.opacity(0.62))
                Spacer(minLength: 8)
                if let time = PluginStatisticsText.time(count.averageMilliseconds) {
                    Text(time).font(.appFont(size: 20, weight: .medium)).foregroundColor(.white.opacity(0.62)).monospacedDigit()
                }
            }
            StatisticsBar(count: count)
            StatisticsNumbers(count: count)
            StatisticsExtras(source: source)
        }
    }

    private var rows: some View {
        let most = max(sources.map { count($0).requests }.max() ?? 0, 1)
        return VStack(spacing: 14) {
            ForEach(sources.indices, id: \.self) { index in
                let source = sources[index], count = count(source)
                StatisticsPanel {
                    HStack(spacing: 16) {
                        Text(source.name).font(.appFont(size: 24, weight: .bold)).foregroundColor(.white).lineLimit(1)
                        StatisticsState(source: source)
                        Spacer(minLength: 20)
                        Text(
                            [PluginStatisticsText.requests(count.requests), PluginStatisticsText.releases(count.items), PluginStatisticsText.time(count.averageMilliseconds)]
                                .compactMap { $0 }.joined(separator: " · ")
                        )
                        .font(.appFont(size: 20, weight: .medium)).foregroundColor(.white.opacity(0.7)).monospacedDigit().lineLimit(1)
                    }
                    // As long as its share of the busiest one, so they compare at a glance.
                    StatisticsBar(count: count, share: Double(count.requests) / Double(most))
                    HStack(alignment: .top, spacing: 40) {
                        StatisticsNumbers(count: count, showsReleases: false)
                        StatisticsExtras(source: source)
                    }
                }
            }
        }
    }
}

// MARK: - Parts

private enum StatisticsColor {
    static let ok = Color(hex: "0AAC23")
    static let empty = Color(hex: "8A8A8A")
    static let failed = Color(hex: "E5484D")
    static let limit = Color(hex: "338CED")
    static let warning = Color(hex: "FBB315")
}

private struct StatisticsChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.appFont(size: 20, weight: .semibold))
                .foregroundColor(isFocused ? .black : .white.opacity(isOn ? 1 : 0.72))
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(Capsule().fill(isFocused ? Color.white : Color.white.opacity(isOn ? 0.26 : 0.08)))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .focusEffectDisabledIfAvailable()
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .phoneSetting { .init(kind: .chip, title: title, isOn: isOn, act: { _ in action() }) }
    }
}

/// A card that takes focus only so that the page scrolls to it.
private struct StatisticsPanel<Content: View>: View {
    var fillsHeight = false
    @ViewBuilder let content: Content
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
            .modifier(StatisticsPanelBackground(isFocused: isFocused))
            .accessibilityElement(children: .combine)
            .focusable()
            .focused($isFocused)
            .focusEffectDisabledIfAvailable()
    }
}

private struct StatisticsPanelBackground: ViewModifier {
    var isFocused = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white.opacity(isFocused ? 0.12 : 0.06)))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(isFocused ? AppFocusOutline.color : Color.white.opacity(0.1), lineWidth: isFocused ? AppFocusOutline.width : 1)
            )
    }
}

private struct StatisticsLegend: View {
    let hasLimit: Bool

    var body: some View {
        HStack(spacing: 28) {
            item("With results", StatisticsColor.ok)
            item("Empty", StatisticsColor.empty)
            item("Failed", StatisticsColor.failed)
            if hasLimit { item("Daily limit used", StatisticsColor.limit) }
        }
        .font(.appFont(size: 19, weight: .medium))
        .foregroundColor(.white.opacity(0.7))
    }

    private func item(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 4).fill(color).frame(width: 16, height: 16)
            Text(title)
        }
    }
}

private struct StatisticsTile: View {
    let title: String
    let value: String
    var color: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                if let color { RoundedRectangle(cornerRadius: 4).fill(color).frame(width: 14, height: 14) }
                Text(title).font(.appFont(size: 19, weight: .medium)).foregroundColor(.white.opacity(0.62))
            }
            Text(value).font(.appFont(size: 40, weight: .bold)).foregroundColor(.white).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(StatisticsPanelBackground())
        .accessibilityElement(children: .combine)
    }
}

/// How it is now, never by the color alone.
private struct StatisticsState: View {
    let source: PluginStatistics

    var body: some View {
        if !source.stateText.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 16, weight: .bold))
                Text(source.stateText).font(.appFont(size: 18, weight: .semibold)).lineLimit(1)
            }
            .foregroundColor(color)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Capsule().fill(color.opacity(0.16)))
            .fixedSize()
        }
    }

    private var symbol: String {
        switch source.state {
        case .ok: return "checkmark"
        case .warning: return "exclamationmark.triangle"
        case .error: return "xmark"
        case .idle: return "minus"
        }
    }

    private var color: Color {
        switch source.state {
        case .ok: return Color(hex: "7BE08A")
        case .warning: return Color(hex: "FBCF6A")
        case .error: return Color(hex: "FF9D9D")
        case .idle: return .white.opacity(0.62)
        }
    }
}

/// With results, empty and failed side by side, `share` of the width in all.
private struct StatisticsBar: View {
    let count: PluginStatistics.Count
    var share = 1.0

    var body: some View {
        GeometryReader { space in
            let parts = [(count.ok, StatisticsColor.ok), (count.empty, StatisticsColor.empty), (count.failed, StatisticsColor.failed)].filter { $0.0 > 0 }
            let width = max(space.size.width * share, 24) - CGFloat(max(parts.count - 1, 0)) * 3
            HStack(spacing: 3) {
                if parts.isEmpty {
                    RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.1)).frame(width: space.size.width)
                }
                ForEach(parts.indices, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 4)
                        .fill(parts[index].1)
                        .frame(width: max(width * CGFloat(parts[index].0) / CGFloat(count.requests), 5))
                }
            }
        }
        .frame(height: 16)
        .accessibilityHidden(true)
    }
}

private struct StatisticsNumbers: View {
    let count: PluginStatistics.Count
    var showsReleases = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(PluginStatisticsText.number(count.ok)) with results · \(PluginStatisticsText.number(count.empty)) empty · \(PluginStatisticsText.number(count.failed)) failed")
            if showsReleases { Text(PluginStatisticsText.releases(count.items)).foregroundColor(.white.opacity(0.62)) }
        }
        .font(.appFont(size: 20, weight: .medium))
        .foregroundColor(.white.opacity(0.85))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

/// Today's limit and the last problem, when there is one.
private struct StatisticsExtras: View {
    let source: PluginStatistics

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let limit = source.limit {
                HStack(spacing: 14) {
                    GeometryReader { space in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.14))
                            Capsule()
                                .fill(limit.share >= 0.9 ? StatisticsColor.warning : StatisticsColor.limit)
                                .frame(width: max(space.size.width * limit.share, 8))
                        }
                    }
                    .frame(height: 8)
                    Text("\(PluginStatisticsText.number(limit.used)) of \(PluginStatisticsText.number(limit.max)) today")
                        .font(.appFont(size: 19, weight: .medium))
                        .foregroundColor(.white.opacity(0.7))
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            if let problem = source.problem {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.circle").font(.system(size: 17, weight: .semibold))
                    Text(problem).fixedSize(horizontal: false, vertical: true)
                }
                .font(.appFont(size: 19, weight: .medium))
                // Over by now when it works again.
                .foregroundColor(source.state == .ok ? .white.opacity(0.5) : Color(hex: "FF9D9D"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Requests by day. In focus, left and right go through the days.
private struct StatisticsDays: View {
    let days: [PluginStatistics.Day]
    @FocusState private var isFocused: Bool
    @State private var chosen: Int?

    private static let height: CGFloat = 200

    var body: some View {
        let most = max(days.map(\.count.requests).max() ?? 0, 1)
        let selected = isFocused ? min(chosen ?? days.count - 1, days.count - 1) : nil
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Requests by Day").font(.appFont(size: 24, weight: .bold)).foregroundColor(.white)
                Spacer(minLength: 20)
                Text(selected.map { PluginStatisticsText.line(days[$0].count, prefix: PluginStatisticsText.day(days[$0].date) + " · ") } ?? "Most in a day: \(PluginStatisticsText.number(days.map(\.count.requests).max() ?? 0))")
                    .font(.appFont(size: 20, weight: .medium)).foregroundColor(.white.opacity(0.7)).monospacedDigit()
            }
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(days.indices, id: \.self) { index in
                    column(days[index].count, most: most)
                        .opacity(selected == nil || selected == index ? 1 : 0.4)
                }
            }
            .frame(height: Self.height, alignment: .bottom)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.22)).frame(height: 1).offset(y: 3) }
            HStack {
                Text(days.first.map { PluginStatisticsText.day($0.date) } ?? "")
                Spacer()
                Text("Today")
            }
            .font(.appFont(size: 18, weight: .medium)).foregroundColor(.white.opacity(0.62))
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .modifier(StatisticsPanelBackground(isFocused: isFocused))
        .focusable()
        .focused($isFocused)
        .focusEffectDisabledIfAvailable()
        .onMoveCommand { direction in
            let now = chosen ?? days.count - 1
            switch direction {
            case .left: chosen = max(now - 1, 0)
            case .right: chosen = min(now + 1, days.count - 1)
            default: break
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Requests by day, the last \(days.count) days")
        .accessibilityValue(PluginStatisticsText.line(PluginStatistics.total(days)))
    }

    private func column(_ count: PluginStatistics.Count, most: Int) -> some View {
        let parts = [(count.failed, StatisticsColor.failed), (count.empty, StatisticsColor.empty), (count.ok, StatisticsColor.ok)].filter { $0.0 > 0 }
        return VStack(spacing: 2) {
            ForEach(parts.indices, id: \.self) { index in
                RoundedRectangle(cornerRadius: 4)
                    .fill(parts[index].1)
                    .frame(height: max((Self.height - 8) * CGFloat(parts[index].0) / CGFloat(most), 3))
            }
        }
        .frame(maxWidth: .infinity)
    }
}
