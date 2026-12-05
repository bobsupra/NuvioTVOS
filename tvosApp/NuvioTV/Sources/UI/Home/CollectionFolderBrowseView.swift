//
//  CollectionFolderBrowseView.swift
//  NuvioTV
//
//  Created for NuvioTVOS modularization.
//

import SwiftUI
import Foundation

/// One catalog strip inside Rows view mode (Android `RowsContent`).
struct CollectionFolderCatalogRow: Identifiable {
    let id: String
    let source: NuvioCollectionSource
    var items: [NuvioMeta]
    var nextSkip: Int
    var hasMore: Bool
    var isLoadingMore: Bool = false
}

private struct CollectionFolderSourceLoad {
    let index: Int
    let source: NuvioCollectionSource
    let page: CatalogPage?
    let errorMessage: String?
}

private enum CollectionFolderLayout {
    /// Gutter inside the horizontal safe area, matching Library's grid
    /// (pageInset 49 + the grid's own 12 = 61pt). The view respects the safe area
    /// (no horizontal `ignoresSafeArea`), so `.adaptive` sees the real pane width
    /// and reflows columns to fit — baking the safe area in here while ignoring it
    /// is what let the grid bleed past the pane and run columns off-screen.
    static let horizontalPadding: CGFloat = 61
}

/// Full-screen folder browser. Honors collection `viewMode`:
/// - **Tabs** (`TABBED_GRID`): poster grid (optional source tabs + All).
/// - **Rows** / **Follow layout**: Home-style horizontal catalog rows per source.
struct CollectionFolderBrowseView: View {
    let folder: TVCollectionFolderItem
    let collectionTitle: String
    let repository: CatalogRepository
    let onSelect: (NuvioMeta) -> Void
    let onLongPress: (NuvioMeta) -> Void
    let onBack: () -> Void

    @State private var items: [NuvioMeta] = []
    @State private var catalogRows: [CollectionFolderCatalogRow] = []
    @State private var installedAddonCatalogs: [AddonCatalogOption] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var selectedTabIndex = 0
    @FocusState private var focusedItemID: String?
    @FocusState private var isLoadingFocusActive: Bool
    /// The Retry button of a folder whose titles didn't load, or that has none.
    @FocusState private var isRetryFocused: Bool
    /// Retry loads the folder again by moving this on (the load task restarts with it).
    @State private var loadGeneration = 0
    @State private var lastFocusedItemID: String?
    @State private var focusRestoreGeneration = 0
    @State private var backgroundEnrichmentTasks: [Task<Void, Never>] = []
    @Environment(\.isEnabled) private var isEnabled
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = "Modern"
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @Environment(\.cardAppearance) private var cardAppearanceEnv
    private var cardSizeScale: CGFloat { cardAppearanceEnv.sizeScale }

    private let pageSize = 40

    private var heading: String {
        if collectionTitle.caseInsensitiveCompare(folder.title) == .orderedSame {
            return collectionTitle
        }
        return "\(collectionTitle) • \(folder.title)"
    }

    /// Tab labels for Tabs mode: optional "All" + one tab per source.
    private var tabLabels: [String] {
        guard folder.sources.count > 1 else { return [] }
        var labels: [String] = []
        if folder.showAllTab {
            labels.append("All")
        }
        for source in folder.sources {
            labels.append(sourceLabel(source))
        }
        return labels
    }

    private var displayedGridItems: [NuvioMeta] {
        guard !tabLabels.isEmpty else { return items }
        if folder.showAllTab, selectedTabIndex == 0 {
            return items
        }
        let sourceIndex = folder.showAllTab ? selectedTabIndex - 1 : selectedTabIndex
        guard folder.sources.indices.contains(sourceIndex) else { return items }
        let source = folder.sources[sourceIndex]
        // Items were loaded per-source into catalogRows when multi-source.
        if let row = catalogRows.first(where: { $0.id == Self.sourceKey(source) }) {
            return row.items
        }
        return []
    }

    private var columns: [GridItem] {
        // Pane-aware, exactly like Library: `.adaptive` fits as many fixed-width
        // columns as the *current* content pane allows (the sidebar-adaptive pane
        // is narrower when the sidebar is expanded), so larger cards reflow into
        // fewer columns and nothing runs past the visible width. A fixed column
        // count can't do this — it assumes one pane width and overflows a narrower one.
        let width = CollectionFolderGridMetrics.scaledWidth(cardSizeScale)
        return [GridItem(
            .adaptive(minimum: width, maximum: width),
            spacing: CollectionFolderGridMetrics.posterGap,
            alignment: .top
        )]
    }

    var body: some View {
        gridBrowser
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onExitCommand(perform: onBack)
        .onAppear {
            TVHomeDebugTrace.log("collectionFolder.appear id=\(folder.id) title=\(collectionTitle)")
            requestLoadingFocusIfNeeded()
        }
        .onDisappear {
            TVHomeDebugTrace.log("collectionFolder.disappear id=\(folder.id)")
            backgroundEnrichmentTasks.forEach { $0.cancel() }
            backgroundEnrichmentTasks.removeAll()
        }
        .task(id: loadGeneration) {
            async let addonCatalogNames: Void = loadAddonCatalogNames()
            await load()
            await addonCatalogNames
        }
        .onChange(of: focusedItemID) { _, newValue in
            if let newValue { lastFocusedItemID = newValue }
        }
        .onChange(of: isLoading) { _, loading in
            if loading {
                requestLoadingFocusIfNeeded()
            } else {
                isLoadingFocusActive = false
            }
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled {
                focusRestoreGeneration &+= 1
                if let focusedItemID { lastFocusedItemID = focusedItemID }
            } else if let target = lastFocusedItemID {
                let generation = focusRestoreGeneration
                DispatchQueue.main.async {
                    guard focusRestoreGeneration == generation else { return }
                    focusedItemID = target
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    guard focusRestoreGeneration == generation else { return }
                    focusedItemID = target
                }
            }
        }
    }

    private var gridBrowser: some View {
        ZStack {
            Color.nuvioBackground(amoled: amoled, body: bodyColor)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 20) {
                header

                if !tabLabels.isEmpty {
                    tabBar
                }

                if isLoading {
                    Spacer()
                    ProgressView()
                        .scaleEffect(1.6)
                        .tint(.white)
                        .frame(maxWidth: .infinity)
                        .overlay { loadingFocusAnchor }
                    Spacer()
                } else if let errorMessage {
                    Spacer()
                    CollectionFolderLoadMessage(
                        message: errorMessage,
                        retryFocus: $isRetryFocused,
                        onRetry: retryLoad
                    )
                    Spacer()
                } else if displayedGridItems.isEmpty {
                    Spacer()
                    CollectionFolderLoadMessage(
                        message: L10n.string("collection_folder_empty", fallback: "No titles found in this folder"),
                        takesFocus: tabLabels.isEmpty,
                        retryFocus: $isRetryFocused,
                        onRetry: retryLoad
                    )
                    Spacer()
                } else {
                    gridContent
                }
            }
        }
    }

    /// Keep focus inside the full-screen collection while its network request
    /// is pending, so Menu reaches this view's `onExitCommand` instead of the
    /// Apple TV shell.
    private var loadingFocusAnchor: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .focusable(true)
            .focused($isLoadingFocusActive)
    }

    /// Loads the folder again, from a failed or empty load.
    private func retryLoad() {
        loadGeneration &+= 1
    }

    private func requestLoadingFocusIfNeeded() {
        guard isLoading else { return }
        DispatchQueue.main.async {
            guard isLoading else { return }
            isLoadingFocusActive = true
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 6) {
                Text(heading)
                    .font(.appFont(size: 42, weight: .bold))
                    .foregroundColor(.white)
                Text(subtitleLine)
                    .font(.appFont(size: 20, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))
            }
            Spacer()
        }
        .padding(.horizontal, CollectionFolderLayout.horizontalPadding)
        .padding(.top, 48)
    }

    private var subtitleLine: String {
        let count = folder.sources.count
        let catalogs = count == 1 ? "1 catalog" : "\(count) catalogs"
        return catalogs
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(Array(tabLabels.enumerated()), id: \.offset) { index, label in
                    CollectionFolderTabButton(
                        label: label,
                        isSelected: selectedTabIndex == index
                    ) {
                        selectedTabIndex = index
                    }
                }
            }
            .padding(.horizontal, CollectionFolderLayout.horizontalPadding)
            .padding(.vertical, 8)
        }
        .scrollClipDisabledIfAvailable()
        .focusSection()
    }

    private var gridContent: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: CollectionFolderGridMetrics.posterGap) {
                ForEach(displayedGridItems) { item in
                    CollectionFolderResultCard(
                        meta: item,
                        externalFocus: $focusedItemID,
                        onLongPress: { onLongPress(item) }
                    ) {
                        onSelect(item)
                    }
                    .onAppear {
                        loadMoreGridIfNeeded(currentItem: item)
                    }
                }
            }
            .padding(.top, 16)
            .padding(.horizontal, CollectionFolderLayout.horizontalPadding)

            if isGridLoadingMore {
                ProgressView()
                    .tint(.white)
                    .padding(.vertical, 28)
                    .frame(maxWidth: .infinity)
            }

            Color.clear.frame(height: 60)
        }
        .focusSection()
        .defaultFocusIfAvailable($focusedItemID, firstFocusID)
        .id(selectedTabIndex)
    }

    private var firstFocusID: String? {
        return displayedGridItems.first?.id
    }

    @MainActor
    private func load() async {
        isLoading = true
        errorMessage = nil
        selectedTabIndex = 0

        let sources = folder.sources
        if sources.isEmpty {
            items = []
            catalogRows = []
            errorMessage = "This folder has no sources."
            isLoading = false
            return
        }

        // Load all sources concurrently without blocking the main actor.
        var sourceRows = Array<CollectionFolderCatalogRow?>(repeating: nil, count: sources.count)
        var firstFailureMessage: String?
        var didPublishFirstContent = false

        await withTaskGroup(of: CollectionFolderSourceLoad.self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask { [repository] in
                    do {
                        let page = try await CollectionSourceResolver(repository: repository)
                            .browse(source)
                        return CollectionFolderSourceLoad(
                            index: index,
                            source: source,
                            page: page,
                            errorMessage: nil
                        )
                    } catch {
                        return CollectionFolderSourceLoad(
                            index: index,
                            source: source,
                            page: nil,
                            errorMessage: error.localizedDescription
                        )
                    }
                }
            }

            for await result in group {
                let index = result.index
                let source = result.source
                guard let page = result.page else {
                    if firstFailureMessage == nil {
                        firstFailureMessage = result.errorMessage
                    }
                    continue
                }
                let pagination = CollectionHomeModel.calculatePagination(
                    page: page,
                    source: source,
                    requestedCursor: 0,
                    pageSize: pageSize
                )
                let rawBatch = pagination.displayItems
                var sourceIds = Set<String>()
                let resolved = rawBatch.filter { sourceIds.insert($0.id).inserted }
                let row = CollectionFolderCatalogRow(
                    id: Self.sourceKey(source),
                    source: source,
                    items: resolved,
                    nextSkip: pagination.nextCursor,
                    hasMore: pagination.hasMore
                )
                sourceRows[index] = row

                // Progressive publish: As soon as a row with items arrives,
                // update catalogRows and items so the user immediately sees titles.
                let currentRows = sourceRows.compactMap { $0 }
                catalogRows = currentRows
                var seen = Set<String>()
                var combinedItems: [NuvioMeta] = []
                for r in currentRows {
                    for meta in r.items where seen.insert(meta.id).inserted {
                        combinedItems.append(meta)
                    }
                }
                items = combinedItems

                if !didPublishFirstContent && !combinedItems.isEmpty {
                    didPublishFirstContent = true
                    isLoading = false
                    if focusedItemID == nil {
                        focusedItemID = firstFocusID
                    }
                }

                // If TMDB enrichment is enabled and source is an add-on, enrich visible items in background
                if TmdbDetailsService.useHomeEnrichment,
                   source.normalizedProvider == "addon" {
                    enrichInitialSliceInBackground(rowId: row.id, items: Array(resolved.prefix(12)))
                }
            }
        }

        // Finalize rows once all tasks complete
        let finalRows = sourceRows.compactMap { $0 }
        catalogRows = finalRows
        var seen = Set<String>()
        var combinedItems: [NuvioMeta] = []
        for r in finalRows {
            for meta in r.items where seen.insert(meta.id).inserted {
                combinedItems.append(meta)
            }
        }
        items = combinedItems

        if items.isEmpty, let firstFailureMessage {
            errorMessage = firstFailureMessage
        }
        isLoading = false

        // Re-arm focus once the catalog has been inserted into the view hierarchy
        if focusedItemID == nil {
            await Task.yield()
            focusedItemID = firstFocusID
        }
    }

    @MainActor
    private func loadAddonCatalogNames() async {
        guard !Task.isCancelled else { return }
        let needsAddonCatalogNames = folder.sources.contains {
            $0.normalizedProvider == "addon"
                && ($0.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard needsAddonCatalogNames else {
            installedAddonCatalogs = []
            return
        }

        let catalogs = await CinemetaCatalogRepository().availableAddonCatalogs()
        guard !Task.isCancelled else { return }
        installedAddonCatalogs = catalogs
    }

    private var isGridLoadingMore: Bool {
        if folder.showAllTab, !tabLabels.isEmpty, selectedTabIndex == 0 {
            return catalogRows.contains(where: \.isLoadingMore)
        }
        guard let rowId = selectedGridRowId else { return false }
        return catalogRows.first(where: { $0.id == rowId })?.isLoadingMore == true
    }

    private var selectedGridRowId: String? {
        guard !tabLabels.isEmpty else { return catalogRows.first?.id }
        if folder.showAllTab, selectedTabIndex == 0 { return nil }
        let sourceIndex = folder.showAllTab ? selectedTabIndex - 1 : selectedTabIndex
        guard folder.sources.indices.contains(sourceIndex) else { return nil }
        return Self.sourceKey(folder.sources[sourceIndex])
    }

    private func loadMoreGridIfNeeded(currentItem: NuvioMeta) {
        guard displayedGridItems.suffix(8).contains(where: { $0.id == currentItem.id }) else { return }

        if folder.showAllTab, !tabLabels.isEmpty, selectedTabIndex == 0 {
            for row in catalogRows where row.hasMore && !row.isLoadingMore {
                loadMoreSource(rowId: row.id)
            }
        } else if let rowId = selectedGridRowId {
            loadMoreSource(rowId: rowId)
        }
    }

    private func loadMoreSource(rowId: String) {
        guard let rowIndex = catalogRows.firstIndex(where: { $0.id == rowId }),
              catalogRows[rowIndex].hasMore,
              !catalogRows[rowIndex].isLoadingMore else { return }

        let source = catalogRows[rowIndex].source
        let requestedSkip = catalogRows[rowIndex].nextSkip
        catalogRows[rowIndex].isLoadingMore = true

        Task { @MainActor in
            do {
                let page = try await CollectionSourceResolver(repository: repository)
                    .browse(source, cursor: requestedSkip)
                guard let latestIndex = catalogRows.firstIndex(where: { $0.id == rowId }) else { return }

                let pagination = CollectionHomeModel.calculatePagination(
                    page: page,
                    source: source,
                    requestedCursor: requestedSkip,
                    pageSize: pageSize
                )
                let rawBatch = pagination.displayItems
                var existingRowIds = Set(catalogRows[latestIndex].items.map(\.id))
                let newItems = rawBatch.filter { existingRowIds.insert($0.id).inserted }
                catalogRows[latestIndex].items.append(contentsOf: newItems)
                catalogRows[latestIndex].nextSkip = pagination.nextCursor
                catalogRows[latestIndex].hasMore = pagination.hasMore
                catalogRows[latestIndex].isLoadingMore = false

                var existingAllIds = Set(items.map(\.id))
                items.append(contentsOf: newItems.filter { existingAllIds.insert($0.id).inserted })

                if TmdbDetailsService.useHomeEnrichment,
                   source.normalizedProvider == "addon" {
                    enrichInitialSliceInBackground(rowId: rowId, items: Array(newItems.prefix(12)))
                }
            } catch {
                guard let latestIndex = catalogRows.firstIndex(where: { $0.id == rowId }) else { return }
                catalogRows[latestIndex].isLoadingMore = false
            }
        }
    }

    private func enrichInitialSliceInBackground(rowId: String, items toEnrich: [NuvioMeta]) {
        guard !toEnrich.isEmpty else { return }
        let task = Task { @MainActor in
            let enriched = await TmdbDetailsService.localizedMetadata(for: toEnrich)
            guard !Task.isCancelled else { return }
            let byId = Dictionary(uniqueKeysWithValues: enriched.map { ($0.id, $0) })
            if let rowIndex = catalogRows.firstIndex(where: { $0.id == rowId }) {
                catalogRows[rowIndex].items = catalogRows[rowIndex].items.map { byId[$0.id] ?? $0 }
            }
            items = items.map { byId[$0.id] ?? $0 }
        }
        backgroundEnrichmentTasks.append(task)
    }

    private static func sourceKey(_ source: NuvioCollectionSource) -> String {
        source.routeKey
    }

    private func sourceLabel(_ source: NuvioCollectionSource) -> String {
        CollectionSourceResolver.label(for: source, installedCatalogs: installedAddonCatalogs)
    }
}

/// Pill tab button for CollectionFolderBrowseView (Grid view mode).
/// Displays a clear focus outline (theme accent color) when navigated to,
/// and highlights selected tabs.
private struct CollectionFolderTabButton: View {
    let label: String
    let isSelected: Bool
    let action: () -> Void

    @FocusState private var isFocused: Bool
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(textColor)
                .padding(.horizontal, 22)
                .frame(height: 48)
                .background(
                    backgroundColor,
                    in: Capsule(style: .continuous)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            isFocused ? AppFocusOutline.color : .clear,
                            lineWidth: focusHighlighter ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width
                        )
                )
                .shadow(
                    color: .black.opacity(isFocused ? 0.45 : 0.0),
                    radius: isFocused ? 12 : 0
                )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($isFocused)
        .focusEffectDisabledIfAvailable()
        .scaleEffect(isFocused ? 1.08 : 1.0)
        .animation(
            smoothFocus
                ? (AppleTVCapability.current.supportsLiquidGlass
                    ? .spring(response: 0.28, dampingFraction: 0.75)
                    : .easeOut(duration: 0.12))
                : .easeOut(duration: 0.12),
            value: isFocused
        )
        .animation(.easeOut(duration: 0.12), value: isSelected)
    }

    private var textColor: Color {
        if isFocused {
            return .black
        }
        return isSelected ? .black : .white.opacity(0.85)
    }

    private var backgroundColor: Color {
        if isFocused {
            return .white
        }
        return isSelected ? Color.white : Color.white.opacity(0.12)
    }
}

/// Poster card chrome matching Search / Library grids (Tabs view mode).
struct CollectionFolderResultCard: View {
    let meta: NuvioMeta
    var externalFocus: FocusState<String?>.Binding? = nil
    var isWatched: Bool? = nil
    var onLongPress: (() -> Void)? = nil
    let action: () -> Void

    @FocusState private var focused: Bool
    @Environment(\.cardAppearance) private var cardAppearance
    private var posterLabels: Bool { cardAppearance.posterLabels }
    private var smoothFocus: Bool { cardAppearance.smoothFocus }
    private var focusHighlighter: Bool { cardAppearance.focusHighlighter }
    private var cardCornerRadiusSetting: String { cardAppearance.cardCornerRadius }
    private var cardSizeScale: CGFloat { cardAppearance.sizeScale }
    private var liquidGlassCards: Bool { cardAppearance.liquidGlassCards }
    private var customPosterURLPattern: String { cardAppearance.customPosterURLPattern }
    private var customPosterEnabledScreens: String { cardAppearance.customPosterEnabledScreens }

    private var customPosterArtworkURL: String? {
        CustomPosterURLResolver.resolve(
            pattern: customPosterURLPattern,
            meta: meta,
            screen: .collections,
            enabledScreens: customPosterEnabledScreens,
            shape: "poster"
        )
    }

    private var cardCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                CachedPosterArtwork(
                    urlString: customPosterArtworkURL ?? meta.posterUrl,
                    fallbackURLString: customPosterArtworkURL == nil ? nil : meta.posterUrl,
                    width: CollectionFolderGridMetrics.scaledWidth(cardSizeScale),
                    height: CollectionFolderGridMetrics.scaledHeight(cardSizeScale),
                    maximumWidth: CollectionFolderGridMetrics.scaledWidth(cardSizeScale)
                ) {
                    ZStack {
                        Rectangle().fill(Color.white.opacity(0.07))
                        Image(systemName: meta.type == "series" ? "tv" : "film")
                            .font(.system(size: 40))
                            .foregroundColor(.white.opacity(0.25))
                    }
                }
                .frame(
                    width: CollectionFolderGridMetrics.scaledWidth(cardSizeScale),
                    height: CollectionFolderGridMetrics.scaledHeight(cardSizeScale)
                )
                .clipShape(shape)
                .modifier(
                    LiquidGlassCardModifier(
                        cornerRadius: cardCornerRadius,
                        isFocused: focused,
                        isEnabled: liquidGlassCards,
                        coveredByArtwork: true
                    )
                )
                // Settings → Poster Card Style → Card depth effect.
                .modifier(CardDepthEffect(style: cardAppearance.cardDepth, surface: .posters, shape: shape))
                .overlay(alignment: .topTrailing) {
                    WatchedCheckmarkBadge(meta: meta)
                }
                .overlay(
                    shape.stroke(
                        focused ? AppFocusOutline.color : .clear,
                        lineWidth: focusHighlighter ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width
                    )
                )
                // Only the focused card casts a shadow (see PosterCard).
                .shadow(
                    color: .black.opacity(focused ? 0.5 : 0),
                    radius: focused ? 16 : 0
                )

                if posterLabels {
                    VStack(alignment: .leading, spacing: 3) {
                        MarqueeText(meta.name, size: 20, weight: .semibold,
                                    color: focused ? .white : .white.opacity(0.78), isActive: focused)
                        Text(subtitle)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white.opacity(0.45))
                            .lineLimit(1)
                    }
                    .frame(width: CollectionFolderGridMetrics.scaledWidth(cardSizeScale), alignment: .leading)
                }
            }
            .scaleEffect(focused ? 1.06 : 1.0)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: meta.id))
        .focusEffectDisabledIfAvailable()
        .titleActionsContextMenu(
            meta: meta,
            onOpenDetails: action
        )
        .animation(
            smoothFocus
                ? (AppleTVCapability.current.supportsLiquidGlass
                    ? .spring(response: 0.28, dampingFraction: 0.75)
                    : .easeOut(duration: 0.12))
                : nil,
            value: focused
        )
        .zIndex(focused ? 1 : 0)
    }

    private var subtitle: String {
        var parts: [String] = [meta.type == "series" ? "Series" : "Movie"]
        if let year = meta.year { parts.append(String(year)) }
        if let rating = meta.rating, rating > 0 { parts.append(String(format: "★ %.1f", rating)) }
        return parts.joined(separator: "  ·  ")
    }
}
