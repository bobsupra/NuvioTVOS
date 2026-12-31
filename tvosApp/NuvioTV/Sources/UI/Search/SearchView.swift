import SwiftUI
import UIKit

/// Same poster geometry as the See All catalog and Grid Home. Seven columns fit
/// only because of `pageInset` — the old 80pt inset left room for six.
private enum SearchGridMetrics: ScalablePosterMetrics {
    static let posterWidth: CGFloat = 210
    static let posterHeight: CGFloat = 315
    static let posterGap: CGFloat = 28
    static let columnCount: CGFloat = 7
    /// Width of the seven visible cards, from the first card's leading edge to
    /// the last card's trailing edge. Header controls use this too so their
    /// right edge lands directly above the last card.
    static let cardRowWidth = posterWidth * columnCount + posterGap * (columnCount - 1)
    static let gridContentInset: CGFloat = 12
    /// Leading/trailing inset for the whole screen. With the grid's own 12pt
    /// (which keeps a focused card's 1.06 scale from clipping) this is the 61pt
    /// gutter (141pt from screen edge with safe area) to center the 7-column grid symmetrically.
    static let pageInset: CGFloat = 49
}

struct SearchView: View {
    @StateObject private var viewModel: SearchViewModel
    let showDiscover: Bool
    let discoverInSidebar: Bool
    let isFullScreenOverlayPresented: Bool
    let detailsDidDisappearGeneration: UInt
    let isActive: Bool
    let onContentClick: (String, String) -> Void
    var onPersonClick: ((TmdbPersonMetadata) -> Void)? = nil
    var onLongPress: ((NuvioMeta) -> Void)? = nil
    @Environment(\.cardAppearance) private var cardAppearance
    private var cardSizeScale: CGFloat { cardAppearance.sizeScale }

    @FocusState private var searchBarFocused: Bool
    @FocusState private var focusedResultID: String?
    @FocusState private var clearRecentFocused: Bool
    /// Last card focused in the results grid, kept so returning from details
    /// (which steals focus and nils `focusedResultID`) restores that card
    /// instead of snapping back to the first result.
    @State private var lastFocusedResultID: String?
    @State private var shouldRestoreResultFocus = false
    /// Debounced arming of the restore flag: a rapid vertical move blips
    /// `focusedResultID` to nil while the next lazy cell materializes, and
    /// arming instantly on that blip bounces focus back to the previous card.
    @State private var restoreArmTask: Task<Void, Never>?
    /// Card to actively re-focus once the Details overlay dismisses; captured
    /// when the tab view gets disabled (overlay up), consumed on re-enable.
    @State private var overlayRestoreResultID: String?
    @State private var overlayRestoreGeneration = 0
    @State private var overlayRestorePresentationID = 0
    @State private var overlayRestoreStartedForPresentationID: Int?
    @State private var discoverOverlayTransitionActive = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var searchTextInputActive = false
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.hideUnreleased) private var hideUnreleased = false

    init(
        viewModel: SearchViewModel,
        showDiscover: Bool = true,
        discoverInSidebar: Bool = false,
        isFullScreenOverlayPresented: Bool = false,
        detailsDidDisappearGeneration: UInt = 0,
        isActive: Bool = true,
        onContentClick: @escaping (String, String) -> Void,
        onPersonClick: ((TmdbPersonMetadata) -> Void)? = nil,
        onLongPress: ((NuvioMeta) -> Void)? = nil
    ) {
        _viewModel = StateObject(wrappedValue: viewModel)
        self.showDiscover = showDiscover
        self.discoverInSidebar = discoverInSidebar
        self.isFullScreenOverlayPresented = isFullScreenOverlayPresented
        self.detailsDidDisappearGeneration = detailsDidDisappearGeneration
        self.isActive = isActive
        self.onContentClick = onContentClick
        self.onPersonClick = onPersonClick
        self.onLongPress = onLongPress
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 24) {
                header
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(overlayRestoreResultID != nil || discoverOverlayTransitionActive)
                    .zIndex(1)

                if viewModel.hasQuery {
                    typeFilter
                        .frame(width: SearchGridMetrics.cardRowWidth, alignment: .leading)
                        .padding(.horizontal, SearchGridMetrics.gridContentInset)
                        .disabled(overlayRestoreResultID != nil)
                        .zIndex(1)
                    resultsContainer
                        .zIndex(0)
                } else {
                    if !viewModel.recentSearches.isEmpty {
                        recentRow
                            .disabled(discoverOverlayTransitionActive)
                    }
                    if showDiscover {
                        DiscoverSection(
                            onContentClick: onContentClick,
                            onLongPress: onLongPress,
                            isFullScreenOverlayPresented: isFullScreenOverlayPresented,
                            detailsDidDisappearGeneration: detailsDidDisappearGeneration,
                            isActive: isActive,
                            parentTransitionActive: $discoverOverlayTransitionActive
                        )
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    } else {
                        centeredState {
                            messageState(
                                icon: "rectangle.grid.2x2",
                                title: discoverInSidebar
                                    ? L10n.string(
                                        "search_start_subtitle",
                                        fallback: "Enter at least 2 characters"
                                    )
                                    : L10n.string(
                                        "search_start_subtitle_no_discover",
                                        fallback: "Discover is disabled. Enter at least 2 characters"
                                    )
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, SearchGridMetrics.pageInset)
            .padding(.top, 56)
            // Let the results viewport use the space below tvOS's bottom safe
            // area instead of leaving a black bar at the screen edge.
            .ignoresSafeArea(.container, edges: .bottom)
        }
        .onAppear {
            viewModel.reloadRecent()
        }
        .onChange(of: focusedResultID) { _, newValue in
            if let newValue {
                restoreArmTask?.cancel()
                lastFocusedResultID = newValue
                viewModel.order.focusMoved(to: newValue)
                shouldRestoreResultFocus = false
                // Restoration complete -- lift the focus restriction.
                if isEnabled, newValue == overlayRestoreResultID { overlayRestoreResultID = nil }
            } else if lastFocusedResultID != nil {
                scheduleRestoreArm()
            }
        }
        // Overlay dismissal re-places focus geometrically without consulting
        // `defaultFocus`. While `overlayRestoreResultID` is set every other
        // card is unfocusable, so the engine can only land back on the saved
        // card -- no scroll-to-top flash. See TVHomeView for the full story.
        .onChange(of: isEnabled) { _, enabled in
            if !enabled {
                overlayRestoreGeneration &+= 1
                overlayRestoreResultID = focusedResultID ?? lastFocusedResultID
            } else if !isFullScreenOverlayPresented, let target = overlayRestoreResultID {
                restoreOverlayFocus(to: target, generation: overlayRestoreGeneration)
            }
        }
        .onChange(of: isFullScreenOverlayPresented) { wasPresented, presented in
            if presented {
                overlayRestorePresentationID &+= 1
                overlayRestoreStartedForPresentationID = nil
                restoreArmTask?.cancel()
                if isActive, viewModel.hasQuery, overlayRestoreResultID == nil {
                    overlayRestoreResultID = focusedResultID ?? lastFocusedResultID
                }
            } else if wasPresented {
                retryOverlayRestoreAfterReturn()
            }
        }
        .onChange(of: detailsDidDisappearGeneration) { _, _ in
            guard !isFullScreenOverlayPresented else { return }
            retryOverlayRestoreAfterReturn()
        }
    }

    /// Arms the restore flag only after focus has stayed off the cards long
    /// enough that the nil is a real departure (menu/tab) instead of the
    /// one-frame blip of a rapid vertical move between lazy cells.
    private func scheduleRestoreArm() {
        guard lastFocusedResultID != nil, focusedResultID == nil else { return }
        restoreArmTask?.cancel()
        restoreArmTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, focusedResultID == nil else { return }
            shouldRestoreResultFocus = true
        }
    }

    private func retryOverlayRestoreAfterReturn() {
        guard isActive,
              isEnabled,
              !isFullScreenOverlayPresented,
              let target = overlayRestoreResultID,
              overlayRestoreStartedForPresentationID != overlayRestorePresentationID else { return }
        overlayRestoreStartedForPresentationID = overlayRestorePresentationID
        overlayRestoreGeneration &+= 1
        restoreOverlayFocus(to: target, generation: overlayRestoreGeneration)
    }

    private func restoreOverlayFocus(to target: String, generation: Int) {
        restoreArmTask?.cancel()
        shouldRestoreResultFocus = false
        focusedResultID = target
        for delay in [0.06, 0.18, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if overlayRestoreGeneration == generation, overlayRestoreResultID == target {
                    focusedResultID = target
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            if overlayRestoreGeneration == generation, overlayRestoreResultID == target {
                if focusedResultID != target {
                    focusedResultID = target
                }
                overlayRestoreResultID = nil
            }
        }
    }

    // MARK: - Header + glass search bar

    private var header: some View {
        searchBar
    }

    private var searchBar: some View {
        ZStack(alignment: .leading) {
            HiddenSearchTextField(
                text: $viewModel.searchText,
                isEditing: $searchTextInputActive,
                onSubmit: {
                    viewModel.performSearch(query: viewModel.searchText)
                }
            )
            .frame(width: 1, height: 1)
            .offset(x: -4_000)
            .allowsHitTesting(false)

            Button {
                searchBarFocused = true
                searchTextInputActive = true
            } label: {
                Color.clear
                    .frame(maxWidth: .infinity, minHeight: 72)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused($searchBarFocused)
            .focusEffectDisabledIfAvailable()

            // Glass overlay: magnifier + typed text / placeholder + clear.
            HStack(spacing: 18) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundColor(.white.opacity(0.7))

                Text(
                    viewModel.searchText.isEmpty
                        ? L10n.string("search_placeholder", fallback: "Search movies & series")
                        : viewModel.searchText
                )
                    .font(.system(size: 30, weight: .regular))
                    .foregroundColor(viewModel.searchText.isEmpty ? .white.opacity(0.45) : .white)
                    .lineLimit(1)
                    .allowsHitTesting(false)

                Spacer(minLength: 0)

                if viewModel.hasQuery {
                    Button {
                        viewModel.clear()
                        searchBarFocused = true
                        searchTextInputActive = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 30))
                            .foregroundColor(.white.opacity(0.55))
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focusEffectDisabledIfAvailable()
                }
            }
        }
        .padding(.horizontal, 34)
        .frame(height: 72)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(GlassCapsule(focused: searchBarFocused || searchTextInputActive))
    }

    // MARK: - Type filter

    private var typeFilter: some View {
        GlassControlsContainer(spacing: 8) {
            HStack(spacing: 16) {
                ForEach(viewModel.availableTypes) { type in
                    GlassChip(title: type.title, isSelected: viewModel.selectedType == type) {
                        viewModel.setType(type)
                    }
                }

                Spacer()

                if isShowingInlineLoading {
                    ProgressView()
                        .scaleEffect(0.85)
                        .tint(.white.opacity(0.6))
                }

                if currentResultCount > 0 {
                    Text(resultsCountLabel)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                }
            }
        }
    }

    // MARK: - Results / states

    private var visibleResults: [NuvioMeta] {
        guard hideUnreleased else { return viewModel.results }
        return viewModel.results.filter { !ContentReleasePolicy.isUnreleased($0) }
    }

    private var shouldShowStrongPeopleRow: Bool {
        viewModel.selectedType == .all && !viewModel.strongPeopleResults.isEmpty
    }

    private var currentResultCount: Int {
        viewModel.selectedType == .people ? viewModel.peopleResults.count : visibleResults.count
    }

    private var isShowingInlineLoading: Bool {
        viewModel.selectedType == .people
            ? (viewModel.isLoadingPeople && !viewModel.peopleResults.isEmpty)
            : (viewModel.isLoading && !visibleResults.isEmpty)
    }

    private var isShowingBlockingLoading: Bool {
        if viewModel.selectedType == .people {
            return viewModel.isLoadingPeople && viewModel.peopleResults.isEmpty
        }
        return viewModel.isLoading && visibleResults.isEmpty && !shouldShowStrongPeopleRow
    }

    @ViewBuilder
    private var resultsContainer: some View {
        if viewModel.selectedType == .people {
            peopleResultsContainer
        } else if isShowingBlockingLoading {
            centeredState {
                ProgressView()
                    .scaleEffect(1.6)
                    .tint(.white)
            }
        } else if let error = viewModel.error, visibleResults.isEmpty, !shouldShowStrongPeopleRow {
            centeredState {
                messageState(icon: "wifi.exclamationmark", title: error)
            }
        } else if visibleResults.isEmpty, !shouldShowStrongPeopleRow {
            let reason = viewModel.emptyStateReason ?? .noResults
            centeredState {
                messageState(
                    icon: reason.icon,
                    title: reason.title,
                    subtitle: reason.subtitle(for: viewModel.searchText)
                )
            }
        } else {
            resultsGrid
        }
    }

    @ViewBuilder
    private var peopleResultsContainer: some View {
        if isShowingBlockingLoading {
            centeredState {
                ProgressView()
                    .scaleEffect(1.6)
                    .tint(.white)
            }
        } else if viewModel.peopleResults.isEmpty {
            centeredState {
                messageState(
                    icon: "person.2.slash",
                    title: L10n.string("search_people_empty_title", fallback: "No people found"),
                    subtitle: L10n.format(
                        "search_people_empty_subtitle",
                        fallback: "No actors or crew matched “%@”.",
                        viewModel.searchText
                    )
                )
            }
        } else {
            ScrollView {
                SearchPeopleGrid(
                    people: viewModel.peopleResults,
                    externalFocus: $focusedResultID,
                    overlayRestoreID: overlayRestoreResultID,
                    onSelect: handlePersonClick
                )
                .padding(.top, 16)
                .padding(.horizontal, SearchGridMetrics.gridContentInset)
                .background(TVTopBarScrollAnchor())
            }
            .focusSection()
            .defaultFocusIfAvailable($focusedResultID, defaultPersonFocusID)
        }
    }

    private func handlePersonClick(_ person: TmdbPersonMetadata) {
        let focusID = SearchPersonCard.focusID(for: person)
        overlayRestoreResultID = focusID
        lastFocusedResultID = focusID
        viewModel.commitCurrentSearch()
        onPersonClick?(person)
    }

    private var resultsCountLabel: String {
        let count = currentResultCount
        if count == 1 {
            return L10n.format("tvos_search_result_count_one", fallback: "%d result", count)
        }
        return L10n.format("tvos_search_result_count_other", fallback: "%d results", count)
    }

    private var resultsGrid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if shouldShowStrongPeopleRow {
                    SearchPeopleRow(
                        people: viewModel.strongPeopleResults,
                        externalFocus: $focusedResultID,
                        overlayRestoreID: overlayRestoreResultID,
                        onSelect: handlePersonClick
                    )
                    .padding(.top, 8)
                }

                if !visibleResults.isEmpty {
                    LazyVGrid(columns: gridColumns, alignment: .center, spacing: SearchGridMetrics.posterGap) {
                        ForEach(visibleResults) { item in
                            PosterGridCard(
                                meta: item,
                                width: SearchGridMetrics.scaledWidth(cardSizeScale),
                                height: SearchGridMetrics.scaledHeight(cardSizeScale),
                                externalFocus: $focusedResultID,
                                retainFocusAppearance: overlayRestoreResultID == item.id,
                                onLongPress: onLongPress.map { cb in { cb(item) } },
                                forceShowLabels: true
                            ) {
                                overlayRestoreResultID = item.id
                                lastFocusedResultID = item.id
                                viewModel.commitCurrentSearch()
                                onContentClick(item.id, item.type)
                            }
                            .disabled(overlayRestoreResultID != nil && overlayRestoreResultID != item.id)
                        }
                    }
                    .padding(.top, shouldShowStrongPeopleRow ? 0 : 16)
                    .padding(.horizontal, SearchGridMetrics.gridContentInset)
                }
            }
            .background(TVTopBarScrollAnchor())
        }
        .focusSection()
        .defaultFocusIfAvailable($focusedResultID, defaultResultFocusID)
    }

    /// Card the grid should focus when it (re)gains focus: the card the user
    /// left on when armed and still present in the results, else the first one.
    private var defaultResultFocusID: String? {
        if shouldRestoreResultFocus,
           let saved = lastFocusedResultID,
           visibleResults.contains(where: { $0.id == saved })
               || (shouldShowStrongPeopleRow && viewModel.strongPeopleResults.contains(where: { SearchPersonCard.focusID(for: $0) == saved })) {
            return saved
        }
        if shouldShowStrongPeopleRow, let firstPerson = viewModel.strongPeopleResults.first {
            return SearchPersonCard.focusID(for: firstPerson)
        }
        return visibleResults.first?.id
    }

    private var defaultPersonFocusID: String? {
        if shouldRestoreResultFocus,
           let saved = lastFocusedResultID,
           viewModel.peopleResults.contains(where: { SearchPersonCard.focusID(for: $0) == saved }) {
            return saved
        }
        return viewModel.peopleResults.first.map(SearchPersonCard.focusID(for:))
    }

    private var gridColumns: [GridItem] {
        let width = SearchGridMetrics.scaledWidth(cardSizeScale)
        return [GridItem(
            .adaptive(minimum: width, maximum: width),
            spacing: SearchGridMetrics.posterGap,
            alignment: .top
        )]
    }

    // MARK: Recent searches (shown above Discover when idle)

    private var recentRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.string("search_recent_title", fallback: "Recent searches"))
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.white.opacity(0.8))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                GlassControlsContainer(spacing: 6) {
                    HStack(spacing: 12) {
                        ForEach(viewModel.recentSearches, id: \.self) { term in
                            GlassChip(title: term, isSelected: false, leadingSystemImage: "clock.arrow.circlepath") {
                                viewModel.applyRecent(term)
                            }
                        }

                        Button { viewModel.clearRecent() } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "trash")
                                Text(L10n.string("action_clear", fallback: "Clear"))
                            }
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(clearRecentFocused ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 22)
                            .frame(height: 50)
                            .modifier(GlassChipBackground(filled: clearRecentFocused))
                        }
                        .buttonStyle(PosterCardButtonStyle())
                        .focused($clearRecentFocused)
                        .focusEffectDisabledIfAvailable()
                        .scaleEffect(clearRecentFocused ? 1.06 : 1.0)
                        .animation(.easeOut(duration: 0.14), value: clearRecentFocused)
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 4)
                    .padding(.trailing, 80)
                }
            }
            .scrollClipDisabledIfAvailable()
        }
    }

    private func centeredState<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack {
            Spacer(minLength: 40)
            content()
            Spacer(minLength: 40)
        }
        .frame(maxWidth: .infinity)
    }

    private func messageState(icon: String, title: String, subtitle: String? = nil) -> some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 64, weight: .light))
                .foregroundColor(.white.opacity(0.4))
            Text(title)
                .font(.system(size: 28, weight: .semibold))
                .foregroundColor(.white.opacity(0.8))
                .multilineTextAlignment(.center)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 22))
                    .foregroundColor(.white.opacity(0.5))
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: 700)
    }
}

// MARK: - Result card

// MARK: - Hidden text input

// Internal (not private) so `NetflixSearchView` can reuse the same hidden
// text field to fall back to tvOS's system keyboard for Siri dictation.
struct HiddenSearchTextField: UIViewRepresentable {
    @Binding var text: String
    @Binding var isEditing: Bool
    var onSubmit: (() -> Void)? = nil

    func makeUIView(context: Context) -> HiddenSearchUITextField {
        let textField = HiddenSearchUITextField(frame: .zero)
        textField.delegate = context.coordinator
        textField.backgroundColor = .clear
        textField.textColor = .clear
        textField.tintColor = .clear
        textField.returnKeyType = .search
        textField.keyboardAppearance = .dark
        textField.autocorrectionType = .no
        textField.addTarget(
            context.coordinator,
            action: #selector(Coordinator.textDidChange(_:)),
            for: .editingChanged
        )
        return textField
    }

    func updateUIView(_ uiView: HiddenSearchUITextField, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }

        if isEditing && !uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.becomeFirstResponder()
            }
        } else if !isEditing && uiView.isFirstResponder {
            DispatchQueue.main.async {
                if uiView.isFirstResponder {
                    uiView.resignFirstResponder()
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, isEditing: $isEditing, onSubmit: onSubmit)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        private let text: Binding<String>
        private let isEditing: Binding<Bool>
        private let onSubmit: (() -> Void)?

        init(text: Binding<String>, isEditing: Binding<Bool>, onSubmit: (() -> Void)? = nil) {
            self.text = text
            self.isEditing = isEditing
            self.onSubmit = onSubmit
        }

        @objc func textDidChange(_ sender: UITextField) {
            text.wrappedValue = sender.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            isEditing.wrappedValue = false
            textField.resignFirstResponder()
            onSubmit?()
            return true
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            isEditing.wrappedValue = false
        }
    }
}

final class HiddenSearchUITextField: UITextField {
    override var canBecomeFocused: Bool { false }
}

// MARK: - People results

struct SearchPeopleRow: View {
    let people: [TmdbPersonMetadata]
    var externalFocus: FocusState<String?>.Binding? = nil
    var overlayRestoreID: String? = nil
    var onMove: ((Int, MoveCommandDirection) -> Void)? = nil
    let onSelect: (TmdbPersonMetadata) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.string("search_type_people", fallback: "People"))
                .font(.system(size: 22, weight: .semibold))
                .foregroundColor(.white.opacity(0.75))
                .padding(.horizontal, 12)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 24) {
                    ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                        let focusID = SearchPersonCard.focusID(for: person)
                        SearchPersonCard(
                            person: person,
                            compact: true,
                            externalFocus: externalFocus,
                            retainFocusAppearance: overlayRestoreID == focusID,
                            onMove: onMove.map { handler in { direction in handler(index, direction) } },
                            onSelect: { onSelect(person) }
                        )
                        .disabled(overlayRestoreID != nil && overlayRestoreID != focusID)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .scrollClipDisabledIfAvailable()
        }
    }
}

struct SearchPeopleGrid: View {
    let people: [TmdbPersonMetadata]
    var columnCount: Int? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    var overlayRestoreID: String? = nil
    var onMove: ((Int, Int, MoveCommandDirection) -> Void)? = nil
    let onSelect: (TmdbPersonMetadata) -> Void

    private let cardWidth: CGFloat = 210
    private let spacing: CGFloat = 28

    private var columns: [GridItem] {
        if let columnCount {
            return Array(
                repeating: GridItem(.fixed(cardWidth), spacing: spacing, alignment: .top),
                count: max(1, columnCount)
            )
        }
        return [GridItem(.adaptive(minimum: cardWidth, maximum: cardWidth), spacing: spacing, alignment: .top)]
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .center, spacing: 32) {
            ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                let focusID = SearchPersonCard.focusID(for: person)
                SearchPersonCard(
                    person: person,
                    compact: false,
                    externalFocus: externalFocus,
                    retainFocusAppearance: overlayRestoreID == focusID,
                    onMove: onMove.map { handler in { direction in handler(index, columnCount ?? 7, direction) } },
                    onSelect: { onSelect(person) }
                )
                .disabled(overlayRestoreID != nil && overlayRestoreID != focusID)
            }
        }
    }
}

struct SearchPersonCard: View {
    let person: TmdbPersonMetadata
    let compact: Bool
    var externalFocus: FocusState<String?>.Binding? = nil
    var retainFocusAppearance = false
    var onMove: ((MoveCommandDirection) -> Void)? = nil
    let onSelect: () -> Void

    @FocusState private var isFocused: Bool
    @State private var profileImage: UIImage?
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false

    static func focusID(for person: TmdbPersonMetadata) -> String {
        "person:\(person.id)"
    }

    private var focusID: String { Self.focusID(for: person) }
    private var avatarSize: CGFloat { compact ? 108 : 172 }
    private var cardWidth: CGFloat { compact ? 156 : 210 }
    private var nameSize: CGFloat { compact ? 20 : 22 }
    private var roleSize: CGFloat { compact ? 17 : 19 }
    private var showsFocusedAppearance: Bool {
        isFocused || retainFocusAppearance || externalFocus?.wrappedValue == focusID
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: compact ? 10 : 14) {
                Circle()
                    .fill(showsFocusedAppearance ? Color.white : Color.white.opacity(0.12))
                    .frame(width: avatarSize, height: avatarSize)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(showsFocusedAppearance ? 0.0 : 0.22), lineWidth: 1)
                    )
                    .overlay {
                        if let profileImage {
                            Image(uiImage: profileImage)
                                .resizable()
                                .scaledToFill()
                                .frame(width: avatarSize, height: avatarSize)
                                .clipShape(Circle())
                        } else {
                            Text(initials)
                                .font(.system(size: compact ? 30 : 42, weight: .medium))
                                .foregroundColor(showsFocusedAppearance ? .black : .white.opacity(0.9))
                        }
                    }
                    .overlay {
                        if showsFocusedAppearance {
                            Circle()
                                .stroke(
                                    AppFocusOutline.color,
                                    lineWidth: focusHighlighter ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width
                                )
                        }
                    }
                    .shadow(
                        color: Color.black.opacity(showsFocusedAppearance ? 0.55 : 0),
                        radius: showsFocusedAppearance ? 14 : 0,
                        y: showsFocusedAppearance ? 4 : 0
                    )

                Text(person.name)
                    .font(.system(size: nameSize, weight: showsFocusedAppearance ? .semibold : .medium))
                    .foregroundColor(showsFocusedAppearance ? .white : .white.opacity(0.85))
                    .lineLimit(1)
                    .frame(width: cardWidth)

                if let role = person.displayRole {
                    Text(role)
                        .font(.system(size: roleSize, weight: .regular))
                        .foregroundColor(.white.opacity(showsFocusedAppearance ? 0.8 : 0.5))
                        .lineLimit(1)
                        .frame(width: cardWidth)
                }
            }
            .frame(width: cardWidth)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: focusID))
        .focusEffectDisabledIfAvailable()
        .scaleEffect(showsFocusedAppearance ? 1.06 : 1.0)
        .animation(.easeOut(duration: 0.14), value: showsFocusedAppearance)
        .modifier(OptionalMoveCommandHandler(handler: onMove))
        .task(id: person.profileURL) {
            await loadProfileImage()
        }
    }

    private var initials: String {
        let words = person.name
            .split(separator: " ")
            .prefix(2)
            .compactMap { $0.first }
        let value = String(words).uppercased()
        return value.isEmpty ? "?" : value
    }

    private func loadProfileImage() async {
        guard profileImage == nil,
              let raw = person.profileURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw) else { return }
        let cacheKey = url as NSURL
        if let cached = await PersonProfileImageCache.shared.image(for: cacheKey) {
            profileImage = cached
            return
        }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              !Task.isCancelled else {
            return
        }
        let maxPixel = Int((avatarSize * 2).rounded(.up))
        let image = await Task.detached(priority: .userInitiated) {
            Self.downsampled(from: data, maxPixelSize: CGFloat(maxPixel))
        }.value
        guard let image, !Task.isCancelled else { return }
        await PersonProfileImageCache.shared.insert(image, for: cacheKey)
        profileImage = image
    }

    nonisolated private static func downsampled(from data: Data, maxPixelSize: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - Glass components

struct GlassChip: View {
    let title: String
    let isSelected: Bool
    var leadingSystemImage: String? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    var focusValue: String = ""
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let leadingSystemImage {
                    Image(systemName: leadingSystemImage)
                        .font(.system(size: 20, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 24, weight: .semibold))
            }
            .foregroundColor(isSelected || focused ? .black : .white.opacity(0.85))
            .padding(.horizontal, 30)
            .frame(height: 60)
            .modifier(GlassChipBackground(filled: isSelected || focused))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: focusValue))
        .focusEffectDisabledIfAvailable()
        .scaleEffect(focused ? 1.06 : 1.0)
        .animation(.easeOut(duration: 0.14), value: focused)
    }
}

/// Liquid Glass capsule for the search bar, with a material fallback for tvOS < 26.
struct GlassCapsule: ViewModifier {
    let focused: Bool

    @Environment(\.onGlassPanel) private var onGlassPanel

    func body(content: Content) -> some View {
        glassed(content)
            .overlay(
                Capsule().stroke(
                    focused ? AppFocusOutline.color : Color.white.opacity(0.18),
                    lineWidth: focused ? AppFocusOutline.width : 1
                )
            )
            .scaleEffect(focused ? 1.012 : 1.0)
            .animation(.easeOut(duration: 0.18), value: focused)
    }

    @ViewBuilder
    private func glassed(_ content: Content) -> some View {
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass, !onGlassPanel {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content.background(.ultraThinMaterial, in: Capsule())
        }
    }
}

/// Full-width rounded-rectangle glass field for Search (Netflix-style), with a
/// material fallback for tvOS < 26.
struct GlassSearchBar: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        glassed(content)
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(
                        focused ? AppFocusOutline.color : Color.white.opacity(0.18),
                        lineWidth: focused ? AppFocusOutline.width : 1
                    )
            )
            .scaleEffect(focused ? 1.008 : 1.0)
            .animation(.easeOut(duration: 0.18), value: focused)
    }

    @ViewBuilder
    private func glassed(_ content: Content) -> some View {
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }
}

struct GlassChipBackground: ViewModifier {
    let filled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if filled {
            content.background(Color.white, in: Capsule())
        } else if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content.background(.ultraThinMaterial, in: Capsule())
        }
    }
}

extension View {
    /// Disables the system's default tvOS focus highlight (the bloated light
    /// "lift" card) so custom focus styling isn't drawn over. No-op below tvOS 17.
    @ViewBuilder
    func focusEffectDisabledIfAvailable() -> some View {
        if #available(tvOS 17.0, *) {
            focusEffectDisabled()
        } else {
            self
        }
    }

    /// Lets focused content (which scales up 1.06) spill outside the scroll
    /// view's bounds instead of being clipped. No-op below tvOS 17.
    @ViewBuilder
    func scrollClipDisabledIfAvailable() -> some View {
        if #available(tvOS 17.0, *) {
            scrollClipDisabled()
        } else {
            self
        }
    }
}
