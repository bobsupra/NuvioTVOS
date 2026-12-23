import Foundation

/// Finds a catalog or a folder by the name that was said.
enum VoiceCatalog {
    /// "Popular - Movies" is said as "popular movies", "movies popular" or "popular movie".
    static func words(_ name: String) -> [String] {
        VoiceTitle.key(name).split(separator: " ")
            .map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : String($0) }
            .filter { !["the", "and", "a"].contains($0) }.sorted()
    }

    /// - Parameter names: every name each catalog goes by.
    /// - Parameter loosely: also one whose name has all the words and more, or is a letter off.
    static func pick(_ said: String, among names: [[String]], loosely: Bool) -> Int? {
        let wanted = words(said)
        guard !wanted.isEmpty else { return nil }
        if let exact = names.firstIndex(where: { $0.contains { words($0) == wanted } }) { return exact }
        guard loosely else { return nil }
        let set = Set(wanted)
        return names.firstIndex { $0.contains { set.isSubset(of: words($0)) } }
            ?? names.firstIndex { $0.contains { VoiceTitle.isClose(VoiceTitle.key($0), VoiceTitle.key(said)) } }
    }
}
