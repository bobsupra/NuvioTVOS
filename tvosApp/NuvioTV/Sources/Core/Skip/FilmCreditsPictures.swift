import Foundation
import os

/// One film's pictures as the rule sees them, and the limits of looking at them. A search that begins again after a
/// jump asks for the same ones, and none is read twice.
final class FilmCreditsPictures: @unchecked Sendable {
    let film: String, duration: Double
    private let lock = NSLock()
    private var looks: [Double: CreditsPicture] = [:]
    private var bytesBetween: Int64 = 0
    private var isShort = false

    init(film: String, duration: Double) { (self.film, self.duration) = (film, duration) }

    var count: Int { lock.withLock { looks.count } }

    /// Memory may be free again.
    func begin() { lock.withLock { isShort = false } }

    /// The picture at exactly this time, or nil when that would load too much for one film: everything from the
    /// keyframe before it is needed. A film without an index would need even more.
    func between(at second: Double, in stills: CreditsStills) async -> CreditsPicture? {
        guard lock.withLock({ bytesBetween < FilmCredits.mostBytesBetween }), !stills.isWithoutIndex else { return nil }
        return await look(at: second, in: stills, isExact: true)
    }

    func look(at second: Double, in stills: CreditsStills, isExact: Bool = false) async -> CreditsPicture? {
        // An exact one is another picture than the keyframe near the same second.
        let place = isExact ? -second : second
        if let known = lock.withLock({ looks[place] }) { return known }
        // Playback comes first, however long that takes.
        while await !stills.mayRead() {
            guard !Task.isCancelled else { return nil }
            try? await Task.sleep(for: .seconds(1))
        }
        // Nothing more is had then, and the search gives up by itself.
        guard hasMemory() else { return nil }
        let before = stills.bytes
        guard let (image, seconds) = await stills.picture(at: second, isExact: isExact) else { return nil }
        var picture = CreditsPicture.read(image, at: seconds ?? second)
        picture.isNearby = stills.isWithoutIndex
        let seen = picture
        lock.withLock {
            looks[place] = seen
            if isExact { bytesBetween += stills.bytes - before }
        }
        return picture
    }

    /// All the rule saw, for whoever looks into credits that don't fit: rows of [time, exact, near, rows, pieces, top, dark,
    /// flat, text] as JSON, compressed (raw deflate) and in Base64. Of very long credits only what is near `place`.
    func summary(near place: Double) -> String? { Self.summary(of: lock.withLock { looks }, near: place) }

    /// Asked for by a time below zero, a picture is an exact one.
    static func summary(of looks: [Double: CreditsPicture], near place: Double, atMost most: Int = 45_000) -> String? {
        let all = looks.sorted { $0.value.time < $1.value.time }
        guard !all.isEmpty else { return nil }
        let round = { (value: Double) in (value * 1000).rounded() / 1000 }
        for reach in [Double.infinity, 900, 300, 60] {
            let rows: [[Any]] = all.filter { abs($0.value.time - place) <= reach }.map { asked, one in
                [round(one.time), asked < 0 ? 1 : 0, one.isNearby ? 1 : 0, one.rows, one.count, round(one.top), round(one.dark), round(one.flat), one.text]
            }
            guard !rows.isEmpty, let json = try? JSONSerialization.data(withJSONObject: rows, options: .withoutEscapingSlashes),
                  let small = try? (json as NSData).compressed(using: .zlib) as Data else { return nil }
            let text = small.base64EncodedString()
            if text.count <= most { return text }
        }
        return nil
    }

    private func hasMemory() -> Bool {
        let free = Self.freeMemory
        return lock.withLock {
            if free < FilmCredits.memoryToStop { isShort = true }
            return !isShort
        }
    }

    /// MB this app may still take. The simulator has no such limit.
    static var freeMemory: Int {
        #if targetEnvironment(simulator)
        4000
        #else
        Int(os_proc_available_memory() / 1_048_576)
        #endif
    }
}

/// What was found in the files played here, and what the viewer said doesn't fit, for the next time they are played.
/// In Caches: whatever tvOS throws away is found again.
struct FilmCreditsStore: Codable {
    struct Entry: Codable, Equatable {
        var film: String
        var duration: Double
        var found: SharedCredits?
        var refused: SharedCredits?
        /// The chapter that tells an episode's ending.
        var chapter: FilmCredits.Chapter?
    }

    static let maxFilms = 200
    /// The last ones come last.
    private(set) var entries: [Entry] = []

    static var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("FilmCredits.plist")
    }

    static func load(from file: URL = file) -> FilmCreditsStore {
        (try? Data(contentsOf: file)).flatMap { try? PropertyListDecoder().decode(FilmCreditsStore.self, from: $0) } ?? FilmCreditsStore()
    }

    /// Another cut or another release of the film has another length.
    func entry(film: String, duration: Double) -> Entry? {
        entries.last { $0.film == film && abs($0.duration - duration) <= 1 }
    }

    static func change(film: String, duration: Double, in file: URL = file, _ change: (inout Entry) -> Void) {
        var store = load(from: file)
        var entry = store.entry(film: film, duration: duration) ?? Entry(film: film, duration: duration)
        change(&entry)
        store.entries.removeAll { $0.film == film && abs($0.duration - duration) <= 1 }
        if entry.found != nil || entry.refused != nil || entry.chapter != nil { store.entries.append(entry) }
        store.entries = Array(store.entries.suffix(maxFilms))
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? encoder.encode(store).write(to: file, options: .atomic)
    }
}
