import SwiftUI

/// Settings → Voice Search → Custom Commands.
struct VoiceShortcutsView: View {
    let accentColor: Color

    @SettingsDismiss private var dismiss
    @Environment(\.resetFocus) private var resetFocus
    @Namespace private var page
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @State private var shortcuts = VoiceShortcut.all()
    /// The command being made or changed.
    @State private var draft: VoiceShortcut?

    private struct Choice: Identifiable {
        let id: String
        let title: String
        let detail: String
    }

    private static let actionNames: [(VoiceShortcut.Action, String)] = [
        (.catalog, "Open a catalog"), (.setting, "Open a setting"), (.openTitle, "Open a title"), (.playTitle, "Play a title"),
        (.search, "Search"), (.resume, "Continue watching"), (.screen, "Open a screen"),
    ]
    private static let screens = ["home": "Home", "search": "Search", "library": "Library", "calendar": "Calendar", "liveTV": "Live TV", "downloads": "Downloads", "settings": "Settings"]
    private static let screenOrder = ["home", "search", "library", "calendar", "liveTV", "downloads", "settings"]

    var body: some View {
        ZStack {
            Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Custom Commands")
                            .font(.system(size: 36, weight: .bold))
                            .foregroundColor(.white)
                        Text("A phrase of your own and what it does. It comes before everything Nuvio understands by itself. Choose English words, as Siri hears English")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundColor(.white.opacity(0.62))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .phoneSettingsHead("Custom Commands", "A phrase of your own and what it does. It comes before everything Nuvio understands by itself")
                    if draft == nil { list } else { VStack(alignment: .leading, spacing: 24) { editor }.phoneSettingsWindow { draft = nil } }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 60)
            }
        }
        .focusScope(page)
        // The row that was selected is gone with the other page: start on this one's first.
        .onChange(of: draft?.id) { _, _ in
            DispatchQueue.main.async { resetFocus(in: page) }
        }
        .onExitCommand { if draft == nil { dismiss() } else { draft = nil } }
    }

    // MARK: The list

    private var list: some View {
        SettingsGroup(title: "Your Commands", subtitle: shortcuts.isEmpty ? "None yet" : "Select one to change or delete it") {
            ForEach(shortcuts) { shortcut in
                SettingsActionRow(title: "“\(shortcut.phrase)”", subtitle: summary(shortcut), value: "", accentColor: accentColor) { draft = shortcut }
            }
            SettingsActionRow(title: "Add a Command", subtitle: "Type or dictate a phrase, then choose what it does", value: "", accentColor: accentColor) {
                draft = VoiceShortcut()
            }
        }
    }

    private func summary(_ shortcut: VoiceShortcut) -> String {
        let action = Self.actionNames.first { $0.0 == shortcut.action }?.1 ?? ""
        return shortcut.action == .resume ? action : "\(action): \(shortcut.target)"
    }

    // MARK: One command

    private var edited: Binding<VoiceShortcut> {
        Binding(get: { draft ?? VoiceShortcut() }, set: { if draft != nil { draft = $0 } })
    }

    private var actionName: Binding<String> {
        Binding(
            get: { Self.actionNames.first { $0.0 == edited.wrappedValue.action }?.1 ?? "" },
            set: { name in
                guard let action = Self.actionNames.first(where: { $0.1 == name })?.0, action != draft?.action else { return }
                draft?.action = action
                draft?.target = ""
                draft?.targetID = nil
            }
        )
    }

    @ViewBuilder private var editor: some View {
        let shortcut = edited.wrappedValue
        SettingsGroup(title: "Command", subtitle: "") {
            SettingsTextFieldRow(title: "When I Say", subtitle: "Two words or more are heard best", placeholder: "movie night", text: edited.phrase, fieldWidth: 460)
            SettingsOptionRow(
                title: "Nuvio Should", subtitle: "Select to go through what it can do", selection: actionName,
                options: Self.actionNames.map(\.1), accentColor: accentColor, optionLabel: { $0 }
            )
            switch shortcut.action {
            case .openTitle, .playTitle:
                SettingsTextFieldRow(title: "Title", subtitle: "A film or a series", placeholder: "Breaking Bad", text: edited.target, fieldWidth: 460)
            case .search:
                SettingsTextFieldRow(title: "Search For", subtitle: "The words to look for", placeholder: "christmas", text: edited.target, fieldWidth: 460)
            case .setting:
                SettingsTextFieldRow(title: "Setting", subtitle: "Type a part of its name, then choose it below", placeholder: "subtitles", text: edited.target, fieldWidth: 460)
            case .catalog, .screen, .resume:
                EmptyView()
            }
        }
        if !choices.isEmpty {
            SettingsGroup(title: "Choose", subtitle: shortcut.targetID == nil ? "Nothing chosen yet" : "Chosen: \(shortcut.target)") {
                ForEach(choices) { choice in
                    SettingsActionRow(title: choice.title, subtitle: choice.detail, value: choice.id == shortcut.targetID ? "✓" : "", accentColor: accentColor) {
                        draft?.target = choice.title
                        draft?.targetID = choice.id
                    }
                }
            }
        }
        // Of two with one phrase, only the first would ever be done.
        let isTaken = shortcuts.contains { $0.id != shortcut.id && VoiceTitle.key($0.phrase) == VoiceTitle.key(shortcut.phrase) }
        SettingsGroup(
            title: "Done",
            subtitle: isTaken ? "Another command already has this phrase" : shortcut.isComplete ? "" : "Fill in the phrase and what it does first"
        ) {
            if shortcut.isComplete, !isTaken {
                SettingsActionRow(title: "Save", subtitle: "“\(shortcut.phrase)” → \(summary(shortcut))", value: "", accentColor: accentColor) { save(shortcut) }
            }
            if shortcuts.contains(where: { $0.id == shortcut.id }) {
                SettingsActionRow(title: "Delete", subtitle: "The phrase does again what Nuvio understands by itself", value: "", accentColor: accentColor) {
                    store(shortcuts.filter { $0.id != shortcut.id })
                }
            }
            SettingsActionRow(title: "Cancel", subtitle: "", value: "", accentColor: accentColor) { draft = nil }
        }
    }

    private var choices: [Choice] {
        guard let draft else { return [] }
        switch draft.action {
        case .catalog:
            let folders = CollectionsStore.collections().flatMap { collection in
                collection.folders.map {
                    Choice(id: VoiceShortcut.folderID(collection: collection.id, folder: $0.id), title: $0.title, detail: "Folder in \(collection.title)")
                }
            }
            let rows = TVHomeCatalogOrder.snapshotRows()
                .filter { !$0.id.hasPrefix(TVHomeSection.collectionIdPrefix) }
                .map { Choice(id: $0.id, title: $0.title, detail: [$0.contentType, $0.addonName].compactMap { $0 }.joined(separator: " · ")) }
            return rows + folders
        case .setting:
            guard !draft.target.isEmpty else { return [] }
            return (VoiceSettingsSearch.answer([draft.target])?.results ?? []).prefix(12).map {
                Choice(id: $0.entry.id, title: $0.entry.localizedTitle, detail: $0.path.joined(separator: " › "))
            }
        case .screen:
            return Self.screenOrder.map { Choice(id: $0, title: Self.screens[$0] ?? $0, detail: "") }
        case .openTitle, .playTitle, .search, .resume:
            return []
        }
    }

    private func save(_ shortcut: VoiceShortcut) {
        var saved = shortcut
        saved.phrase = saved.phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        var all = shortcuts
        if let index = all.firstIndex(where: { $0.id == saved.id }) { all[index] = saved } else { all.append(saved) }
        store(all)
    }

    private func store(_ all: [VoiceShortcut]) {
        shortcuts = all
        VoiceShortcut.save(all)
        draft = nil
    }
}
