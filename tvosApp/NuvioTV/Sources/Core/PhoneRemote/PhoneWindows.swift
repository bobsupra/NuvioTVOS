import SwiftUI

/// What a window over Settings asks before it does something.
struct SettingsAnswer {
    let title: String
    var role: ButtonRole?
    var act: () -> Void = {}

    static func cancel(_ act: @escaping () -> Void = {}) -> Self {
        .init(title: L10n.string("action_cancel", fallback: "Cancel"), role: .cancel, act: act)
    }
}

/// Closes the window it is in, like `@Environment(\.dismiss)`. A window the phone has open isn't one of the television's.
@propertyWrapper
struct SettingsDismiss: DynamicProperty {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.phoneWindowClose) private var close

    var wrappedValue: () -> Void {
        if let close { return close.act }
        return { dismiss() }
    }
}

private struct PhoneWindowClose { let act: () -> Void }
private struct PhoneWindowCloseKey: EnvironmentKey { static let defaultValue: PhoneWindowClose? = nil }

private extension EnvironmentValues {
    var phoneWindowClose: PhoneWindowClose? {
        get { self[PhoneWindowCloseKey.self] }
        set { self[PhoneWindowCloseKey.self] = newValue }
    }
}

extension View {
    /// `sheet`, which for a phone is a page of its own instead: its rows are laid out of sight, beside those of the page it was opened from.
    func settingsSheet<Inside: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Inside) -> some View {
        modifier(SettingsWindow(isPresented: isPresented, isCover: false, onDismiss: onDismiss, inside: content))
    }

    func settingsSheet<Item: Identifiable, Inside: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Inside) -> some View {
        modifier(SettingsItemWindow(item: item, isCover: false, onDismiss: onDismiss, inside: content))
    }

    /// `fullScreenCover`, for a phone the same as `settingsSheet`.
    func settingsCover<Inside: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Inside) -> some View {
        modifier(SettingsWindow(isPresented: isPresented, isCover: true, onDismiss: onDismiss, inside: content))
    }

    func settingsCover<Item: Identifiable, Inside: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Inside) -> some View {
        modifier(SettingsItemWindow(item: item, isCover: true, onDismiss: onDismiss, inside: content))
    }

    /// `confirmationDialog` or `alert`, which the phone shows over its page.
    func settingsQuestion(_ title: String, _ message: String? = nil, isAlert: Bool = false, isPresented: Binding<Bool>, answers: [SettingsAnswer]) -> some View {
        modifier(SettingsQuestion(title: title, message: message, isAlert: isAlert, isPresented: isPresented, answers: answers))
    }

    /// What takes the place of a window's rows for a while: for the phone a window over them.
    func phoneSettingsWindow(close: @escaping () -> Void) -> some View { modifier(PhoneSettingsWindow(close: close)) }

    /// A title over the rows, for the phone the one of the page.
    func phoneSettingsHead(_ title: String, _ subtitle: String = "") -> some View {
        phoneSetting { .init(kind: .head, title: title, subtitle: subtitle) }
    }

    /// A heading for the rows after it, as far as the next one.
    func phoneSettingsHeading(_ title: String) -> some View { phoneSetting { .init(kind: .heading, title: title) } }

    /// A plain line of text.
    func phoneSettingsNote(_ title: String, _ subtitle: String = "") -> some View { phoneSetting { .init(kind: .note, title: title, subtitle: subtitle) } }

    func phoneSettingsAction(_ title: String, _ subtitle: String = "", symbol: String? = nil, act: @escaping () -> Void) -> some View {
        phoneSetting { .init(kind: .action, title: title, subtitle: subtitle, symbol: symbol, act: { _ in act() }) }
    }

    /// A row with buttons of its own, which the phone has in the row's menu.
    /// - Parameter move: Nil where the order can't be changed.
    func phoneSettingsRow(
        _ title: String, _ subtitle: String = "", value: String = "", isOn: Bool? = nil, asset: String? = nil, picture: URL? = nil,
        buttons: [SettingsAnswer], canMoveUp: Bool? = nil, canMoveDown: Bool? = nil, move: @escaping (_ up: Bool) -> Void = { _ in }, act: @escaping () -> Void
    ) -> some View {
        phoneSetting {
            .init(
                kind: isOn == nil ? .action : .toggle, title: title, subtitle: subtitle, value: value, isOn: isOn ?? false, asset: asset, picture: picture,
                canMoveUp: canMoveUp, canMoveDown: canMoveDown,
                more: buttons.enumerated().map { .init(id: "button\($0)", name: $1.title, isRed: $1.role == .destructive) },
                act: { way in
                    if let button = buttons.indices.first(where: { way == "button\($0)" }) { return buttons[button].act() }
                    if way == "up" || way == "down" { move(way == "up") } else { act() }
                }
            )
        }
    }

    /// A page on the web, which opens in the phone's own browser.
    /// - Parameter isCode: the television shows its QR code, and so does the phone: another device may be the one to open it.
    func phoneSettingsLink(_ title: String, _ subtitle: String = "", to url: URL?, isCode: Bool = false) -> some View {
        phoneSetting { .init(kind: .page, title: title, subtitle: subtitle, isEnabled: url != nil, link: url, isLinkAsCode: isCode) }
    }

    /// A code to be typed in on a page, which the phone can open by itself.
    func phoneSettingsCode(_ code: String, link: String) -> some View {
        phoneSetting { .init(kind: .code, title: "", value: code, link: URL(string: link)) }
    }

    /// - Parameter onCommit: what Done on the television's keyboard does.
    func phoneSettingsField(
        _ title: String, _ subtitle: String = "", text: Binding<String>, hint: String = "", isSecret: Bool = false, keys: PhoneSetting.Field.Keys = .text, onCommit: @escaping () -> Void = {}
    ) -> some View {
        phoneSetting {
            .init(
                kind: .text, title: title, subtitle: subtitle, value: text.wrappedValue.isEmpty ? hint : isSecret ? "••••••" : text.wrappedValue,
                field: .init(text: text.wrappedValue, hint: hint, isSecret: isSecret, keys: keys),
                act: { way in
                    guard let written = PhoneSetting.Field.written(way) else { return }
                    text.wrappedValue = written
                    onCommit()
                }
            )
        }
    }

    /// The chips inside are the options of one row, which has this name.
    func phoneSettingsPicks(_ title: String, _ subtitle: String = "") -> some View {
        transformPreference(PhoneSettingsKey.self) { rows in
            let chips = rows.filter { $0.kind == .chip }
            guard !chips.isEmpty else { return rows.insert(PhoneSetting(kind: .note, title: title, subtitle: subtitle), at: 0) }
            rows = [.picks(chips, title, subtitle)] + rows.filter { $0.kind != .chip }
        }
    }

    /// The name of what is inside: of its chips, of its only text, or of all its rows.
    func phoneSettingsLabel(_ title: String) -> some View {
        transformPreference(PhoneSettingsKey.self) { rows in
            let chips = rows.filter { $0.kind == .chip }
            if !chips.isEmpty {
                rows = [.picks(chips, title)] + rows.filter { $0.kind != .chip }
            } else if rows.count == 1, [.text, .picks].contains(rows[0].kind) {
                rows[0].title = title
            } else if !rows.isEmpty {
                rows = [PhoneSetting(kind: .group, title: title, children: rows)]
            }
        }
    }

    /// For the phone a single row, which opens those inside as a window.
    func phoneSettingsFolded(_ title: String, _ subtitle: String = "", id: String = "") -> some View {
        modifier(PhoneSettingsFolded(title: title, subtitle: subtitle, id: id))
    }

    /// The lines inside are one box for the phone, which scrolls.
    /// - Parameter isLive: the newest line is the last one, and the box stays there.
    func phoneSettingsLog(_ lines: [String], isLive: Bool = false) -> some View {
        phoneSettingsInstead {
            if !lines.isEmpty {
                let some = isLive ? lines.suffix(PhoneSettings.mostLines) : lines.prefix(PhoneSettings.mostLines)
                Color.clear.phoneSetting { .init(kind: .log, title: "", value: some.joined(separator: "\n"), isOn: isLive) }
            }
        }
    }

    /// These rows, when a phone draws them, in place of what the television shows.
    func phoneSettingsInstead<Rows: View>(@ViewBuilder _ rows: @escaping () -> Rows) -> some View {
        modifier(PhoneSettingsInstead(rows: rows))
    }

    /// What is inside has nothing for a phone: a preview, or a button to close the window, which the phone has itself.
    func notForPhone() -> some View { modifier(NotForPhone()) }

    /// The rows inside do what they do on the television's screen.
    func phoneSettingsOnTelevision(_ way: PhoneSetting.Television = .does) -> some View {
        transformPreference(PhoneSettingsKey.self) { rows in for index in rows.indices { rows[index].television = way } }
    }
}

/// What a tracker has counted, which the television shows side by side.
struct PhoneWatchedNumbers: View {
    let movies: Int?, shows: Int?, episodes: Int?, hours: Int?
    let isLoading: Bool

    var body: some View {
        number(L10n.string("nav_movies", fallback: "Movies"), movies.map(String.init))
        number(L10n.string("trakt_stat_shows", fallback: "Shows"), shows.map(String.init))
        number(L10n.string("tmdb_episodes_title", fallback: "Episodes"), episodes.map(String.init))
        number(L10n.string("tvos_settings_hours", fallback: "Watched Hours"), hours.map { "\($0)h" })
    }

    private func number(_ title: String, _ value: String?) -> some View {
        Color.clear.phoneSetting { .init(kind: .info, title: title, value: value ?? (isLoading ? "..." : "-")) }
    }
}

private struct PhoneSettingsInstead<Rows: View>: ViewModifier {
    @Environment(\.phoneSettings) private var isForPhone
    let rows: () -> Rows

    func body(content: Content) -> some View {
        if isForPhone { VStack { rows() } } else { content }
    }
}

private struct PhoneSettingsFolded: ViewModifier {
    @Environment(\.phoneSettings) private var isForPhone
    let title: String
    let subtitle: String
    let id: String

    func body(content: Content) -> some View {
        if isForPhone { Folded(title: title, subtitle: subtitle, content: content).id(id) } else { content }
    }

    private struct Folded<Inside: View>: View {
        let title: String
        let subtitle: String
        let content: Inside
        @State private var isOpen = false

        var body: some View {
            Color.clear
                .phoneSetting { .init(kind: .action, title: title, subtitle: subtitle, act: { _ in isOpen = true }) }
                .settingsSheet(isPresented: $isOpen) { content }
        }
    }
}

private extension PhoneSetting {
    static func picks(_ chips: [PhoneSetting], _ title: String, _ subtitle: String = "") -> Self {
        .init(
            kind: .picks, title: title, subtitle: subtitle, options: chips.enumerated().map { .init(id: "\($0)", name: $1.title, isOn: $1.isOn) },
            isEnabled: chips.contains(where: \.isEnabled), act: { way in if let index = Int(way), chips.indices.contains(index) { chips[index].act("") } }
        )
    }
}

private struct NotForPhone: ViewModifier {
    @Environment(\.phoneSettings) private var isForPhone

    func body(content: Content) -> some View {
        if !isForPhone { content }
    }
}

private struct SettingsWindow<Inside: View>: ViewModifier {
    @Environment(\.phoneSettings) private var isForPhone
    @Binding var isPresented: Bool
    let isCover: Bool
    let onDismiss: (() -> Void)?
    let inside: () -> Inside

    func body(content: Content) -> some View {
        if isForPhone {
            ZStack {
                content
                if isPresented { PhoneWindow(close: { isPresented = false }, inside: inside) }
            }
            .onChange(of: isPresented) { _, isOpen in if !isOpen { onDismiss?() } }
        } else if isCover {
            content.fullScreenCover(isPresented: $isPresented, onDismiss: onDismiss, content: inside)
        } else {
            content.sheet(isPresented: $isPresented, onDismiss: onDismiss, content: inside)
        }
    }
}

private struct SettingsItemWindow<Item: Identifiable, Inside: View>: ViewModifier {
    @Environment(\.phoneSettings) private var isForPhone
    @Binding var item: Item?
    let isCover: Bool
    let onDismiss: (() -> Void)?
    let inside: (Item) -> Inside

    func body(content: Content) -> some View {
        if isForPhone {
            ZStack {
                content
                if let item { PhoneWindow(close: { self.item = nil }, inside: { inside(item) }).id(item.id) }
            }
            .onChange(of: item == nil) { _, isClosed in if isClosed { onDismiss?() } }
        } else if isCover {
            content.fullScreenCover(item: $item, onDismiss: onDismiss, content: inside)
        } else {
            content.sheet(item: $item, onDismiss: onDismiss, content: inside)
        }
    }
}

private struct PhoneWindow<Inside: View>: View {
    let close: () -> Void
    let inside: () -> Inside

    var body: some View {
        // As in the television's own: a window draws its sections in full, however the page under it does.
        VStack { inside() }
            .environment(\.phoneWindowClose, PhoneWindowClose(act: close))
            .environment(\.settingsGroupChromeHidden, false)
            .environment(\.settingsSheetAsPage, false)
            .environment(\.isEnabled, true)
            .transformPreference(PhoneSettingsKey.self) { rows in
                let head = rows.first { $0.kind == .head }
                rows = [PhoneSetting(kind: .window, title: head?.title ?? "", subtitle: head?.subtitle ?? "", children: rows, act: { _ in close() })]
            }
    }
}

private struct PhoneSettingsWindow: ViewModifier {
    @Environment(\.phoneSettings) private var isForPhone
    let close: () -> Void

    func body(content: Content) -> some View {
        if isForPhone { PhoneWindow(close: close) { content } } else { content }
    }
}

/// `LazyVStack`. Out of sight no row would ever come up, so for the phone it holds all of them.
struct SettingsLazyVStack<Rows: View>: View {
    @Environment(\.phoneSettings) private var isForPhone
    var alignment = HorizontalAlignment.center
    var spacing: CGFloat?
    @ViewBuilder let rows: Rows

    var body: some View {
        if isForPhone { VStack { rows } } else { LazyVStack(alignment: alignment, spacing: spacing) { rows } }
    }
}

private struct SettingsQuestion: ViewModifier {
    @Environment(\.phoneSettings) private var isForPhone
    let title: String
    let message: String?
    let isAlert: Bool
    @Binding var isPresented: Bool
    let answers: [SettingsAnswer]

    func body(content: Content) -> some View {
        if isForPhone {
            ZStack {
                content
                if isPresented {
                    Color.clear.environment(\.isEnabled, true).phoneSetting {
                        .init(
                            kind: .question, title: title, subtitle: message ?? "",
                            options: answers.enumerated().map { .init(id: "\($0)", name: $1.title, isRed: $1.role == .destructive, isCancel: $1.role == .cancel) },
                            act: { way in
                                isPresented = false
                                if let index = Int(way), answers.indices.contains(index) { answers[index].act() } else { answers.first { $0.role == .cancel }?.act() }
                            }
                        )
                    }
                }
            }
        } else if isAlert {
            content.alert(title, isPresented: $isPresented) { buttons } message: { if let message { Text(message) } }
        } else {
            content.confirmationDialog(title, isPresented: $isPresented, titleVisibility: title.isEmpty ? .hidden : .visible) { buttons } message: { if let message { Text(message) } }
        }
    }

    private var buttons: some View {
        ForEach(answers.indices, id: \.self) { index in Button(answers[index].title, role: answers[index].role, action: answers[index].act) }
    }
}
