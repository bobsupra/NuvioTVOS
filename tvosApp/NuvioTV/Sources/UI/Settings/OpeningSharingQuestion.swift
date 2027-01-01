import SwiftUI

/// Shows the window about sharing once: on Home after updating, or else after the player closes when
/// Nuvio has found something. Sharing is on from then unless it is turned off there.
struct OpeningSharingQuestion: ViewModifier {
    let isPlaying: Bool
    var isReadyForUpdatePrompt = false

    private enum Prompt: String, Identifiable {
        case update
        case afterMatch
        var id: String { rawValue }
    }

    @State private var activePrompt: Prompt?

    func body(content: Content) -> some View {
        content
            .task(id: isReadyForUpdatePrompt) {
                guard isReadyForUpdatePrompt, activePrompt == nil,
                      (try? await Task.sleep(for: .milliseconds(1200))) != nil,
                      OpeningShare.shouldAskOnUpdate(profile: ProfileSettings.activeProfileScope, settings: ProfileSettings.current) else { return }
                ProfileSettings.current.set(true, forKey: SettingsKey.askedToShareOpeningsOnUpdate)
                activePrompt = .update
            }
            .task(id: isPlaying) {
                // The screen behind the player takes the focus first.
                guard !isPlaying, activePrompt == nil, OpeningShare.hasFound,
                      (try? await Task.sleep(for: .seconds(1))) != nil,
                      OpeningShare.shouldAsk(profile: ProfileSettings.activeProfileScope, settings: ProfileSettings.current) else { return }
                activePrompt = .afterMatch
            }
            .sheet(item: $activePrompt, onDismiss: { OpeningShare.windowClosed(for: ProfileSettings.activeProfileScope) }) { prompt in
                ThemeprintSheet(question: prompt == .afterMatch ? .afterMatch : .afterUpdate)
            }
    }
}
