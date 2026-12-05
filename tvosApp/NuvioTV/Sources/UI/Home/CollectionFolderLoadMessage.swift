import SwiftUI

/// What a folder shows when its titles didn't load, or it has none: the message and a Retry
/// button. The button gives focus somewhere to be once the loading anchor goes, so Back
/// reaches the folder's `onExitCommand`. Without it nothing on the screen could take focus,
/// Back did nothing, and only relaunching Nuvio left the folder.
struct CollectionFolderLoadMessage: View {
    let message: String
    var fontSize: CGFloat = 22
    var fontWeight: Font.Weight = .regular
    var minHeight: CGFloat? = nil
    /// Takes focus as it appears. Off where something else on the screen can hold it, such as
    /// a grid's source tabs.
    var takesFocus = true
    var retryFocus: FocusState<Bool>.Binding
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 28) {
            Text(message)
                .font(.system(size: fontSize, weight: fontWeight))
                .foregroundColor(.white.opacity(0.7))
                .multilineTextAlignment(.center)
            Button(action: onRetry) {
                Label(L10n.string("action_retry", fallback: "Retry"), systemImage: "arrow.clockwise")
            }
            .focused(retryFocus)
        }
        .frame(maxWidth: .infinity, minHeight: minHeight)
        .onAppear {
            guard takesFocus else { return }
            DispatchQueue.main.async { retryFocus.wrappedValue = true }
        }
    }
}
