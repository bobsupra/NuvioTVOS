import Foundation

/// A command of the viewer's own: a phrase and what it does.
struct VoiceShortcut: Codable, Identifiable, Equatable {
    enum Action: String, Codable, CaseIterable {
        case catalog, setting, openTitle, playTitle, search, resume, screen
    }

    var id = UUID()
    var phrase = ""
    var action: Action = .catalog
    /// The name of what it opens, as shown; for a title or a search, the words to look for.
    var target = ""
    /// A Home row, a folder ("folder:collection:folder"), a setting or a screen.
    var targetID: String?

    var isComplete: Bool {
        let hasPhrase = !VoiceTitle.key(phrase).isEmpty
        switch action {
        case .resume: return hasPhrase
        case .catalog, .setting, .screen: return hasPhrase && targetID != nil
        case .openTitle, .playTitle, .search: return hasPhrase && !target.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    static func folderID(collection: String, folder: String) -> String { "folder:\(collection):\(folder)" }

    // MARK: Stored for the profile

    static let key = "nuvio.tv.settings.voice.shortcuts"

    static func all(in settings: UserDefaults = ProfileSettings.current) -> [VoiceShortcut] {
        settings.data(forKey: key).flatMap { try? JSONDecoder().decode([VoiceShortcut].self, from: $0) } ?? []
    }

    static func save(_ shortcuts: [VoiceShortcut], in settings: UserDefaults = ProfileSettings.current) {
        settings.set(try? JSONEncoder().encode(shortcuts), forKey: key)
    }

    /// The command that was said: exactly, or a letter or two off in a longer phrase.
    static func matching(_ words: String, in shortcuts: [VoiceShortcut]) -> VoiceShortcut? {
        let complete = shortcuts.filter(\.isComplete)
        // "Movie night please" too, but first as it was said: the phrase may be a polite one itself.
        for said in [VoiceTitle.key(words), VoiceTitle.key(VoiceCommand.withoutPoliteness(words))] where !said.isEmpty {
            if let exact = complete.first(where: { VoiceTitle.key($0.phrase) == said }) { return exact }
            if let close = complete.first(where: { VoiceTitle.isClose(VoiceTitle.key($0.phrase), said) }) { return close }
        }
        return nil
    }
}
