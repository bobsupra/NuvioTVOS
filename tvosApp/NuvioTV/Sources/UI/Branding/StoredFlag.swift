import Combine
import Foundation

/// A stored on/off setting for a view high in the hierarchy, which publishes only when that
/// setting changes. `@AppStorage` invalidates its view on every UserDefaults write, whatever
/// the key, so on the app's root it redrew everything each time anything was saved (five times
/// in the first second of a series' Details on an Apple TV 4K, 2nd generation).
@MainActor
final class StoredFlag: ObservableObject {
    @Published private(set) var value: Bool

    private let key: String
    private let defaultValue: Bool
    private let defaults: UserDefaults
    private var observer: NSObjectProtocol?

    init(_ key: String, default defaultValue: Bool = false, defaults: UserDefaults = .standard) {
        self.key = key
        self.defaultValue = defaultValue
        self.defaults = defaults
        value = Self.read(key, defaultValue, defaults)
        // UserDefaults writes can hold a store lock; this Task hops to MainActor without blocking the posting thread.
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// Reads the setting again; publishes only when it changed.
    func refresh() {
        let current = Self.read(key, defaultValue, defaults)
        if current != value { value = current }
    }

    private static func read(_ key: String, _ defaultValue: Bool, _ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) == nil ? defaultValue : defaults.bool(forKey: key)
    }
}
