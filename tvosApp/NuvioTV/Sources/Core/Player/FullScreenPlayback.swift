import Combine
import Foundation

/// Whether the player fills the screen. Work that only matters outside of it can wait until it
/// closes: the TV often goes black then for a moment, while it changes its refresh rate back.
@MainActor
final class FullScreenPlayback: ObservableObject {
    static let shared = FullScreenPlayback()

    @Published private(set) var isOpen = false

    func update(isOpen: Bool) {
        if isOpen != self.isOpen { self.isOpen = isOpen }
    }
}
