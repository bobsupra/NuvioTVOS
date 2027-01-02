import SwiftUI

/// Everything that can be said: the tables of the Voice Commands guide, so both always agree and a
/// newer guide brings its commands along.
struct VoiceCommandList {
    struct Command: Identifiable {
        let id: Int
        /// "play Shrek", "watch Shrek".
        let phrases: [String]
        let does: String
        fileprivate let words: [String]
    }

    struct Chapter: Identifiable {
        var id: String { title }
        let title: String
        let note: String?
        var commands: [Command]
    }

    static let guideID = "voice-commands"
    /// These are about what is on screen, so they can't be tried from the list.
    static let videoChapter = "While a Video Plays"
    static let pageChapter = "On the Page of a Movie or a Series"

    let chapters: [Chapter]

    init(_ guide: SettingsGuide?) {
        chapters = (guide?.chapters ?? []).compactMap { chapter in
            let commands = chapter.blocks.compactMap { block -> Command? in
                guard block.kind == .tableRow(isHeader: false), block.cells.count == 2 else { return nil }
                let said = SettingsGuideParser.plain(block.cells[0]), does = SettingsGuideParser.plain(block.cells[1])
                let phrases = said.matches(of: /"([^"]+)"/).map { String($0.1) }
                return Command(id: block.id, phrases: phrases, does: does, words: Self.words("\(said) \(does)"))
            }
            let note = chapter.blocks.first { $0.kind == .paragraph }.map { SettingsGuideParser.plain($0.text) }
            return commands.isEmpty ? nil : Chapter(title: chapter.title, note: note, commands: commands)
        }
    }

    /// "Movies" finds "movie".
    private static func words(_ text: String) -> [String] {
        VoiceTitle.key(text).split(separator: " ").map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : String($0) }
    }

    /// The commands with every word of `filter` in what is said or what it does; a whole chapter
    /// when that is its name ("calendar"), or when only its name has the words.
    func chapters(matching filter: String, in title: String? = nil) -> [Chapter] {
        let wanted = Self.words(filter)
        func hasAll(_ words: [String]) -> Bool { wanted.allSatisfy { word in words.contains { $0.hasPrefix(word) } } }
        return chapters.compactMap { chapter in
            guard title == nil || chapter.title == title else { return nil }
            let name = Self.words(chapter.title)
            if name == wanted { return chapter }
            var found = chapter
            found.commands.removeAll { !hasAll($0.words) }
            return !found.commands.isEmpty ? found : hasAll(name) ? chapter : nil
        }
    }
}

/// Settings → Voice Search → All Commands, and what "what can I say" opens.
struct VoiceCommandsView: View {
    @State var filter = ""

    @SettingsDismiss private var dismiss
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @ObservedObject private var library = SettingsGuideLibrary.shared
    @State private var chapter: String?

    var body: some View {
        let list = VoiceCommandList(library.guide(id: VoiceCommandList.guideID))
        let shown = list.chapters(matching: filter, in: chapter)
        ZStack {
            Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()
            ScrollView {
                SettingsLazyVStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Voice Commands")
                            .phoneSettingsHead("Voice Commands", "Press the microphone button briefly, then hold it and say one of these in English. Select a command to try it")
                            .font(.system(size: 36, weight: .bold))
                            .foregroundColor(.white)
                        Text("Press the microphone button briefly, then hold it and say one of these in English. Select a command to try it")
                            .font(.appFont(size: 20, weight: .medium))
                            .foregroundColor(.white.opacity(0.62))
                    }
                    SettingsTextFieldRow(
                        title: "Find a Command", subtitle: "A word it has or is about", placeholder: "movie, subtitles, episode…",
                        text: $filter, fieldWidth: 460
                    )
                    .padding(.top, 10)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            VoiceChip(title: "All", isOn: chapter == nil) { chapter = nil }
                            ForEach(list.chapters) { item in
                                VoiceChip(title: item.title, isOn: chapter == item.title) { chapter = item.title }
                            }
                        }
                        .padding(.vertical, 12)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                    .phoneSettingsPicks("")
                    if shown.isEmpty {
                        Text(list.chapters.isEmpty ? "Loading…" : "No command has “\(filter)”. A title said alone is searched for")
                            .phoneSettingsNote(list.chapters.isEmpty ? "Loading…" : "No command has “\(filter)”. A title said alone is searched for")
                            .font(.appFont(size: 22, weight: .medium))
                            .foregroundColor(.white.opacity(0.62))
                            .padding(.top, 20)
                    }
                    ForEach(shown) { chapter in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(chapter.title).font(.appFont(size: 26, weight: .bold)).foregroundColor(.white)
                            if let note = chapter.note {
                                Text(note).font(.appFont(size: 19, weight: .medium)).foregroundColor(.white.opacity(0.62))
                            }
                        }
                        .padding(.top, 22)
                        .phoneSetting { .init(kind: .heading, title: chapter.title, subtitle: chapter.note ?? "") }
                        ForEach(chapter.commands) { command in
                            VoiceCommandRow(command: command) { attempt(command, of: chapter) }
                        }
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 60)
            }
        }
        .modifier(VoiceNote())
        .onAppear { library.load() }
        .onExitCommand { dismiss() }
    }

    private func attempt(_ command: VoiceCommandList.Command, of chapter: VoiceCommandList.Chapter) {
        guard let phrase = command.phrases.first else { return }
        switch chapter.title {
        case VoiceCommandList.videoChapter: VoiceInbox.shared.show("Say “\(phrase)” while a video plays")
        case VoiceCommandList.pageChapter: VoiceInbox.shared.show("Say “\(phrase)” on the page of a movie or a series")
        default: VoiceInbox.shared.receive(phrase)
        }
    }
}

private struct VoiceChip: View {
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
        .phoneSetting { .init(kind: .chip, title: title, isOn: isOn, act: { _ in action() }) }
    }
}

private struct VoiceCommandRow: View {
    let command: VoiceCommandList.Command
    let action: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 36) {
                Text(command.phrases.map { "“\($0)”" }.joined(separator: "  "))
                    .font(.appFont(size: 23, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(command.does)
                    .font(.appFont(size: 21, weight: .medium))
                    .foregroundColor(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white.opacity(isFocused ? 0.16 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(isFocused ? AppFocusOutline.color : Color.white.opacity(0.1), lineWidth: isFocused ? AppFocusOutline.width : 1))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .focusEffectDisabledIfAvailable()
        .phoneSettingsAction(command.phrases.map { "“\($0)”" }.joined(separator: "  "), command.does, act: action)
        .phoneSettingsOnTelevision()
    }
}
