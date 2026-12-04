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
    /// Modern Home standard leading margin: 80pt safe area + 48pt rowLeading = 128pt.
    static let horizontalPadding: CGFloat = 128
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
    @State private var cachedCollectionMetadata: [String: NuvioMeta] = [:]
    @State private var collectionEnrichmentTask: Task<Void, Never>?
    @State private var backgroundEnrichmentTasks: [Task<Void, Never>] = []
    @State private var settledHeroMeta: NuvioMeta?
    /// The hero settle bookkeeping changes on every focus move and
    /// nothing draws it, so it lives in a reference holder (like Home's `TVHomeFocusWork`)
    /// and writing it does not redraw the folder; only `settledHeroMeta` is state.
    @State private var heroSettle = CollectionFolderHeroSettle()
    @State private var focusedRowID: String?
    @State private var verticalScrollRestoreGeneration = 0
    @Environment(\.isEnabled) private var isEnabled
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = "Modern"
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.fullscreenHeroBackdrop) private var fullscreenHeroBackdrop = true
    @AppStorage(SettingsKey.fastNavigation) private var fastNavigation = false
    @Environment(\.cardAppearance) private var cardAppearanceEnv
    private var cardSizeScale: CGFloat { cardAppearanceEnv.sizeScale }

    private let pageSize = 40

    private var usesRows: Bool {
        folder.viewMode.usesCatalogRows(homeLayout: homeLayout)
    }
    private var usesFocusedHero: Bool {
        folder.showsFocusedHero(homeLayout: homeLayout)
    }
    private var usesCinematicPresentation: Bool {
        guard usesRows else { return false }
        return ["STREAMING_SERVICE", "STUDIO_FRANCHISE"].contains(
            folder.presentationStyle?.uppercased() ?? ""
        )
    }
    /// A folder opened in Rows mode should retain Home-row behavior even when
    /// the top-level Home preference is Grid View. Compact remains compact;
    /// every other layout uses the normal portrait-to-landscape Home row.
    private var collectionRowLayoutMode: String {
        homeLayout == "Compact" ? "Compact" : "Modern"
    }

    private var heading: String {
        if collectionTitle.caseInsensitiveCompare(folder.title) == .orderedSame {
            return collectionTitle
        }
        return "\(collectionTitle) • \(folder.title)"
    }

    /// Tab labels for Tabs mode: optional "All" + one tab per source.
    private var tabLabels: [String] {
        guard !usesRows, folder.sources.count > 1 else { return [] }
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
        guard !usesRows else { return items }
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
        let width = CollectionFolderGridMetrics.scaledWidth(cardSizeScale)
        return [GridItem(
            .adaptive(minimum: width, maximum: width),
            spacing: CollectionFolderGridMetrics.posterGap,
            alignment: .top
        )]
    }

    var body: some View {
        Group {
            if usesFocusedHero {
                rowsHeroBrowser
            } else if usesCinematicPresentation {
                cinematicRowsBrowser
            } else {
                gridBrowser
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea(.container, edges: .horizontal)
        .onExitCommand(perform: onBack)
        .onAppear {
            TVHomeDebugTrace.log("collectionFolder.appear id=\(folder.id) title=\(collectionTitle)")
            requestLoadingFocusIfNeeded()
        }
        .onDisappear {
            TVHomeDebugTrace.log("collectionFolder.disappear id=\(folder.id)")
            heroSettle.task?.cancel()
            heroSettle.task = nil
            collectionEnrichmentTask?.cancel()
            collectionEnrichmentTask = nil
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
                if usesFocusedHero {
                    verticalScrollRestoreGeneration &+= 1
                }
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

    private var activeHeroMeta: NuvioMeta? {
        let raw = settledHeroMeta ?? catalogRows.first(where: { !$0.items.isEmpty })?.items.first
        return raw.map(mergedHeroMeta(for:))
    }

    private var activeHeroBackdropURL: String? {
        if let heroMeta = activeHeroMeta {
            return TVHomeView.preferredBackdropURL(for: heroMeta) ?? folder.preferredHeroBackdropURLString
        }
        return folder.preferredHeroBackdropURLString
    }

    private var lastFocusedRowID: String? {
        guard let lastFocusedItemID,
              let separator = lastFocusedItemID.firstIndex(of: "\u{1}") else {
            return nil
        }
        return String(lastFocusedItemID[..<separator])
    }

    private func mergedHeroMeta(for meta: NuvioMeta) -> NuvioMeta {
        let key = "\(meta.type.lowercased())\u{1f}\(meta.id)"
        if let cached = cachedCollectionMetadata[key] {
            return meta.fillingMissingHeroMetadata(from: cached)
        }
        return meta
    }

    private func latestRowItem(rowID: String, itemID: String) -> NuvioMeta? {
        catalogRows.first(where: { $0.id == rowID })?.items.first(where: { $0.id == itemID })
    }

    /// Home-style Rows browser with a pinned focused-title hero and backdrop
    /// matching Modern/Compact Home above the folder's catalog strips.
    private var rowsHeroBrowser: some View {
        let heroMeta = activeHeroMeta
        let heroHeight: CGFloat = homeLayout == "Compact" ? 390 : 500
        return ZStack(alignment: .topLeading) {
            HomeHeroBackdropView(
                url: activeHeroBackdropURL,
                alignment: heroMeta == nil ? .topTrailing : .center,
                fullscreenHeroBackdrop: fullscreenHeroBackdrop,
                homeLayout: homeLayout,
                amoled: amoled,
                bodyColor: bodyColor
            )
            .equatable()

            VStack(alignment: .leading, spacing: 0) {
                if let heroMeta {
                    TVHeroView(
                        meta: heroMeta,
                        leadingPadding: CollectionFolderLayout.horizontalPadding
                    ) {
                        onSelect(heroMeta)
                    }
                    .equatable()
                } else if usesCinematicPresentation || folder.preferredTitleLogoURLString != nil {
                    TVCollectionFolderHeroView(
                        folder: folder,
                        leadingPadding: CollectionFolderLayout.horizontalPadding
                    )
                    .equatable()
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Spacer(minLength: 0)
                        Text(heading)
                            .font(.appFont(size: 46, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                        Text(subtitleLine)
                            .font(.appFont(size: 20, weight: .medium))
                            .foregroundColor(.white.opacity(0.60))
                    }
                    .padding(.leading, CollectionFolderLayout.horizontalPadding)
                    .padding(.bottom, TVHomeLayout.heroBottomPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: heroHeight, alignment: .bottomLeading)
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
                } else if catalogRows.isEmpty {
                    Spacer()
                    CollectionFolderLoadMessage(
                        message: L10n.string("collection_folder_empty", fallback: "No titles found in this folder"),
                        retryFocus: $isRetryFocused,
                        onRetry: retryLoad
                    )
                    Spacer()
                } else {
                    rowsHeroScrollList
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if heroMeta != nil {
                folderIdentityBadge
                    .padding(.top, 64)
                    .padding(.trailing, CollectionFolderLayout.horizontalPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea(.container, edges: [.horizontal, .top, .bottom])
    }

    private var rowsHeroScrollList: some View {
        GeometryReader { proxy in
            ScrollViewReader { verticalScrollProxy in
                ScrollView(.vertical, showsIndicators: false) {
                    // ARCHITECTURAL INVARIANT: Always use LazyVStack for catalog browse rows. Do not revert to VStack.
                    LazyVStack(alignment: .leading, spacing: TVHomeLayout.sectionSpacing) {
                        ForEach(catalogRows) { row in
                            CollectionFolderHomeStyleRow(
                                id: row.id,
                                title: sourceLabel(row.source),
                                items: row.items,
                                isLoadingMore: row.isLoadingMore,
                                layoutMode: collectionRowLayoutMode,
                                showPosterLabels: posterLabels,
                                externalFocus: $focusedItemID,
                                onFocus: { item in
                                    handleRowCardFocus(rowID: row.id, item: item)
                                },
                                onApproachEnd: { item in
                                    loadMoreRowIfNeeded(rowId: row.id, currentItem: item)
                                },
                                onLongPress: onLongPress,
                                onSelect: onSelect
                            )
                            .equatable()
                            .id(row.id)
                        }

                        Color.clear
                            .frame(height: proxy.size.height + TVHomeLayout.finalRowScrollRunway)
                            .accessibilityHidden(true)
                    }
                    .padding(.top, TVHomeLayout.rowsTopPadding)
                    .padding(.bottom, 80)
                }
                .onChange(of: focusedRowID) { oldRowID, newRowID in
                    guard let newRowID, oldRowID != nil else { return }
                    let animation = fastNavigation
                        ? TVHomeLayout.fastVerticalScrollAnimation
                        : TVHomeLayout.verticalScrollAnimation
                    withAnimation(animation) {
                        verticalScrollProxy.scrollTo(newRowID, anchor: .top)
                    }
                }
                .onChange(of: verticalScrollRestoreGeneration) { _, _ in
                    guard let targetRowID = focusedRowID ?? lastFocusedRowID else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        verticalScrollProxy.scrollTo(targetRowID, anchor: .top)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .focusSection()
        .defaultFocusIfAvailable($focusedItemID, firstFocusID)
    }

    @ViewBuilder
    private var folderIdentityBadge: some View {
        if let logo = folder.preferredTitleLogoURLString,
           let url = URL(string: logo) {
            AsyncImage(url: url) { phase in
                if case .success(let image) = phase {
                    image
                        .resizable()
                        .scaledToFit()
                } else {
                    Text(folder.title)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: 180, maxHeight: 44, alignment: .trailing)
            .opacity(0.9)
        } else {
            HStack(spacing: 10) {
                Group {
                    if let emoji = folder.coverEmoji?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !emoji.isEmpty {
                        Text(emoji)
                            .font(.system(size: 22))
                    } else {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 18, weight: .semibold))
                    }
                }
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.12), in: Circle())
                .clipShape(Circle())
                .accessibilityHidden(true)

                Text(folder.title)
                    .font(.system(size: 24, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(.white.opacity(0.85))
            .frame(maxWidth: 360, alignment: .trailing)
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
                } else if usesRows {
                    rowsContent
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

    /// Rows-mode collections share the same cinematic identity treatment as
    /// network/company pages: full-bleed artwork, a large logo hero, then rails.
    private var cinematicRowsBrowser: some View {
        ZStack(alignment: .top) {
            cinematicBackdrop

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 34) {
                    cinematicHero

                    if isLoading {
                        ProgressView()
                            .scaleEffect(1.6)
                            .tint(.white)
                            .frame(maxWidth: .infinity, minHeight: 260)
                            .overlay { loadingFocusAnchor }
                    } else if let errorMessage {
                        CollectionFolderLoadMessage(
                            message: errorMessage,
                            fontSize: 28,
                            fontWeight: .medium,
                            minHeight: 260,
                            retryFocus: $isRetryFocused,
                            onRetry: retryLoad
                        )
                    } else if catalogRows.isEmpty {
                        CollectionFolderLoadMessage(
                            message: L10n.string("collection_folder_empty", fallback: "No titles found in this folder"),
                            fontSize: 28,
                            fontWeight: .medium,
                            minHeight: 260,
                            retryFocus: $isRetryFocused,
                            onRetry: retryLoad
                        )
                    } else {
                        ForEach(catalogRows) { row in
                            CollectionFolderHomeStyleRow(
                                id: row.id,
                                title: sourceLabel(row.source),
                                items: row.items,
                                isLoadingMore: row.isLoadingMore,
                                layoutMode: collectionRowLayoutMode,
                                cardSizeRaw: cardAppearanceEnv.cardSize,
                                showPosterLabels: posterLabels,
                                externalFocus: $focusedItemID,
                                onFocus: { item in
                                    enrichCollectionItemIfNeeded(item)
                                },
                                onApproachEnd: { item in
                                    loadMoreRowIfNeeded(rowId: row.id, currentItem: item)
                                },
                                onLongPress: onLongPress,
                                onSelect: onSelect
                            )
                        }
                    }
                }
                .padding(.bottom, 70)
            }
            .focusSection()
            .defaultFocusIfAvailable($focusedItemID, firstFocusID)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea(.container, edges: [.horizontal, .top])
    }

    private var cinematicBackdrop: some View {
        let backdropColor = Color.nuvioBackground(amoled: amoled, body: bodyColor)

        return ZStack {
            if let url = cinematicBackdropURL {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image
                            .resizable()
                            .scaledToFill()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            } else {
                backdropColor
            }

            GeometryReader { proxy in
                LinearGradient(
                    stops: [
                        .init(color: backdropColor.opacity(0.96), location: 0),
                        .init(color: backdropColor.opacity(0.86), location: 0.25),
                        .init(color: backdropColor.opacity(0.64), location: 0.50),
                        .init(color: backdropColor.opacity(0.34), location: 0.70),
                        .init(color: backdropColor.opacity(0.10), location: 0.88),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: proxy.size.width * 0.76)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }

            LinearGradient(
                colors: [.clear, backdropColor.opacity(0.74), backdropColor],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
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

    private var cinematicBackdropURL: URL? {
        let firstItem = catalogRows.lazy.flatMap { $0.items }.first
        for candidate in [folder.heroBackdropUrl, firstItem?.backgroundUrl, firstItem?.posterUrl] {
            let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !value.isEmpty, let url = URL(string: value) { return url }
        }
        return nil
    }

    private var cinematicHero: some View {
        HStack(alignment: .bottom, spacing: 50) {
            VStack(alignment: .leading, spacing: 12) {
                Text(cinematicCategoryLabel)
                    .font(.appFont(size: 32, weight: .medium))
                    .foregroundColor(.white.opacity(0.72))

                Text(folder.title)
                    .font(.appFont(size: 64, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(2)

                Text(L10n.format(
                    "collection_folder_catalog_summary",
                    fallback: "Movies and series • %d catalogs",
                    folder.sources.count
                ))
                    .font(.appFont(size: 28, weight: .regular))
                    .foregroundColor(.white.opacity(0.68))
            }

            Spacer(minLength: 20)

            if let logo = folder.preferredTitleLogoURLString ?? folder.coverImageUrl,
               let url = URL(string: logo) {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image
                            .resizable()
                            .scaledToFit()
                    } else {
                        Text(folder.title)
                            .font(.appFont(size: 30, weight: .semibold))
                            .foregroundColor(.white)
                    }
                }
                .frame(width: 520, height: 190)
            }
        }
        .padding(.horizontal, CollectionFolderLayout.horizontalPadding)
        .padding(.top, 72)
        .frame(maxWidth: .infinity, minHeight: 390, alignment: .bottomLeading)
    }

    private var cinematicCategoryLabel: String {
        folder.presentationStyle?.uppercased() == "STUDIO_FRANCHISE"
            ? "Studio & Franchise"
            : "Streaming Service"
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
        if usesRows {
            return "\(catalogs) · Rows"
        }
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

    /// Home-style vertical list of horizontal catalog strips.
    private var rowsContent: some View {
        Group {
            if catalogRows.isEmpty {
                Spacer()
                CollectionFolderLoadMessage(
                    message: L10n.string("collection_folder_empty", fallback: "No titles found in this folder"),
                    retryFocus: $isRetryFocused,
                    onRetry: retryLoad
                )
                Spacer()
            } else {
                ScrollView {
                    // ARCHITECTURAL INVARIANT: Always use LazyVStack for catalog browse rows. Do not revert to VStack.
                    LazyVStack(alignment: .leading, spacing: TVHomeLayout.sectionSpacing) {
                        ForEach(catalogRows) { row in
                            CollectionFolderHomeStyleRow(
                                id: row.id,
                                title: sourceLabel(row.source),
                                items: row.items,
                                isLoadingMore: row.isLoadingMore,
                                layoutMode: collectionRowLayoutMode,
                                cardSizeRaw: cardAppearanceEnv.cardSize,
                                showPosterLabels: posterLabels,
                                externalFocus: $focusedItemID,
                                onFocus: { item in
                                    enrichCollectionItemIfNeeded(item)
                                },
                                onApproachEnd: { item in
                                    loadMoreRowIfNeeded(rowId: row.id, currentItem: item)
                                },
                                onLongPress: onLongPress,
                                onSelect: onSelect
                            )
                            .equatable()
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 60)
                }
                .focusSection()
                .defaultFocusIfAvailable($focusedItemID, firstFocusID)
            }
        }
        .ignoresSafeArea(.container, edges: .horizontal)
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
        .ignoresSafeArea(.container, edges: .horizontal)
    }

    private var firstFocusID: String? {
        if usesRows {
            guard let row = catalogRows.first(where: { !$0.items.isEmpty }),
                  let item = row.items.first else {
                return nil
            }
            return "\(row.id)\u{1}\(item.id)"
        }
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
                let pagination = Self.calculatePagination(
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
                if usesRows {
                    catalogRows = currentRows.filter { !$0.items.isEmpty }
                } else {
                    catalogRows = currentRows
                }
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
                    if usesFocusedHero, settledHeroMeta == nil,
                       let firstRow = catalogRows.first(where: { !$0.items.isEmpty }),
                       let firstItem = firstRow.items.first {
                        focusedRowID = firstRow.id
                        let resolved = mergedHeroMeta(for: firstItem)
                        settledHeroMeta = resolved
                        enrichCollectionItemIfNeeded(resolved, debounceNanoseconds: 0)
                    }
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
        catalogRows = usesRows ? finalRows.filter { !$0.items.isEmpty } : finalRows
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
        guard !usesRows, !tabLabels.isEmpty else { return catalogRows.first?.id }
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

    private func loadMoreRowIfNeeded(rowId: String, currentItem: NuvioMeta) {
        guard let row = catalogRows.first(where: { $0.id == rowId }),
              row.items.suffix(8).contains(where: { $0.id == currentItem.id }) else { return }
        loadMoreSource(rowId: rowId)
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

                let pagination = Self.calculatePagination(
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
            if let current = settledHeroMeta, let updated = byId[current.id] {
                settledHeroMeta = updated
            }
        }
        backgroundEnrichmentTasks.append(task)
    }

    private func handleRowCardFocus(rowID: String, item: NuvioMeta) {
        let latestItem = latestRowItem(rowID: rowID, itemID: item.id) ?? item
        let cardKey = "\(rowID)\u{1}\(latestItem.id)"
        if focusedRowID != rowID {
            focusedRowID = rowID
        }

        let resolved = mergedHeroMeta(for: latestItem)
        if settledHeroMeta == nil {
            settledHeroMeta = resolved
            enrichCollectionItemIfNeeded(resolved, debounceNanoseconds: 0)
            return
        }

        heroSettle.pendingCardKey = cardKey
        heroSettle.task?.cancel()
        collectionEnrichmentTask?.cancel()

        if fastNavigation {
            settledHeroMeta = resolved
            enrichCollectionItemIfNeeded(resolved, debounceNanoseconds: 0)
            return
        }

        let settle = heroSettle
        settle.task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled, settle.pendingCardKey == cardKey else { return }
            let currentItem = latestRowItem(rowID: rowID, itemID: latestItem.id) ?? latestItem
            let currentResolved = mergedHeroMeta(for: currentItem)
            settledHeroMeta = currentResolved
            enrichCollectionItemIfNeeded(currentResolved, debounceNanoseconds: 0)
        }
    }

    /// Collections use the same focus-driven catalog enrichment as Home. This
    /// intentionally goes through the repository rather than TMDB, so a
    /// source-provided `/meta` logo still appears when TMDB is disabled.
    private func enrichCollectionItemIfNeeded(
        _ item: NuvioMeta,
        debounceNanoseconds: UInt64 = 250_000_000
    ) {
        guard item.needsHeroMetadataEnrichment else { return }
        let key = "\(item.type.lowercased())\u{1f}\(item.id)"

        if let fullMeta = cachedCollectionMetadata[key] {
            applyCollectionMetadata(fullMeta, to: item.id)
            return
        }

        // Focus moves quickly while the user browses with the remote. Do not
        // start one metadata request per card passed over; wait for focus to
        // settle and cancel the previous pending request.
        collectionEnrichmentTask?.cancel()
        collectionEnrichmentTask = Task { @MainActor in
            if debounceNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: debounceNanoseconds)
            }
            guard !Task.isCancelled,
                  let fullMeta = try? await repository.refreshMetadata(
                id: item.id,
                type: item.type
            ), !Task.isCancelled else {
                return
            }
            cachedCollectionMetadata[key] = fullMeta
            applyCollectionMetadata(fullMeta, to: item.id)
        }
    }

    private func applyCollectionMetadata(_ fullMeta: NuvioMeta, to itemID: String) {
        for rowIndex in catalogRows.indices {
            guard let itemIndex = catalogRows[rowIndex].items.firstIndex(where: { $0.id == itemID }) else {
                continue
            }
            let compact = catalogRows[rowIndex].items[itemIndex]
            catalogRows[rowIndex].items[itemIndex] = compact.fillingMissingHeroMetadata(from: fullMeta)
        }
        if let itemIndex = items.firstIndex(where: { $0.id == itemID }) {
            items[itemIndex] = items[itemIndex].fillingMissingHeroMetadata(from: fullMeta)
        }
        if let current = settledHeroMeta, current.id == itemID {
            settledHeroMeta = current.fillingMissingHeroMetadata(from: fullMeta)
        }
    }

    struct PaginationResult: Equatable {
        let displayItems: [NuvioMeta]
        let nextCursor: Int
        let hasMore: Bool
    }

    static func calculatePagination(
        page: CatalogPage,
        source: NuvioCollectionSource,
        requestedCursor: Int,
        pageSize: Int = 40
    ) -> PaginationResult {
        if source.normalizedProvider == "addon" {
            let consumedCount = min(page.items.count, pageSize)
            let displayItems = Array(page.items.prefix(pageSize))
            let nextCursor = requestedCursor + consumedCount
            let hasMore = !page.items.isEmpty && (page.hasMore || page.items.count > pageSize)
            return PaginationResult(
                displayItems: displayItems,
                nextCursor: nextCursor,
                hasMore: hasMore
            )
        } else {
            return PaginationResult(
                displayItems: page.items,
                nextCursor: page.nextSkip ?? requestedCursor,
                hasMore: !page.items.isEmpty && page.hasMore
            )
        }
    }

    private static func sourceKey(_ source: NuvioCollectionSource) -> String {
        source.routeKey
    }

    private func sourceLabel(_ source: NuvioCollectionSource) -> String {
        CollectionSourceResolver.label(for: source, installedCatalogs: installedAddonCatalogs)
    }
}

/// One Home-like catalog strip inside Rows mode.
/// Uses the same focus-driven strip offset + spring as `TVCatalogRow` (not
/// a native ScrollView), so left/right focus slides cards under the title.
private struct CollectionFolderHomeStyleRow: View {
    let id: String
    let title: String
    let items: [NuvioMeta]
    var isLoadingMore: Bool = false
    var layoutMode: String = "Modern"
    /// Passed in (not read from the environment) so the `.equatable()` wrapper invalidates the
    /// cached row — and its strip height — when the card-size setting changes live.
    var cardSizeRaw: String = AppCardStyle.defaultCardSizeRaw
    var showPosterLabels: Bool = false
    var externalFocus: FocusState<String?>.Binding? = nil
    let onFocus: (NuvioMeta) -> Void
    let onApproachEnd: (NuvioMeta) -> Void
    let onLongPress: (NuvioMeta) -> Void
    let onSelect: (NuvioMeta) -> Void

    /// Stable row id so composite card keys stay unique across strips.
    private var rowId: String { id }

    @State private var scrollIndex: Int = 0
    @State private var landscapeFocusedId: String?
    @State private var pendingLandscapeFocusedId: String?
    @State private var landscapeFocusTask: Task<Void, Never>?
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false
    @AppStorage(SettingsKey.fastNavigation) private var fastNavigation = false
    @AppStorage(SettingsKey.focusedPosterBackdropEnabled) private var focusedPosterBackdropEnabled = true
    @AppStorage(SettingsKey.focusedPosterBackdropDelay) private var focusedPosterBackdropDelay = 3
    @AppStorage(SettingsKey.landscapePosters) private var landscapePosters = false
    private var cardSizeScale: CGFloat { AppCardStyle.cardSizeScale(for: cardSizeRaw) }

    private var stripHeight: CGFloat {
        TVCollectionFolderCardLayout.stripHeight(layoutMode: layoutMode, scale: cardSizeScale, showsLabels: showPosterLabels)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geometry in
                let localLeading = max(
                    0,
                    CollectionFolderLayout.horizontalPadding
                        - geometry.frame(in: .global).minX
                )

                Text(title)
                    .font(.appFont(size: 30, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.leading, localLeading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .zIndex(1)
            }
            .frame(height: 36)

            cardStrip
                .zIndex(0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        .onDisappear {
            landscapeFocusTask?.cancel()
            landscapeFocusTask = nil
            pendingLandscapeFocusedId = nil
        }
        .onChange(of: focusedPosterBackdropEnabled) { _, enabled in
            guard !enabled else { return }
            pendingLandscapeFocusedId = nil
            landscapeFocusTask?.cancel()
            landscapeFocusTask = nil
            landscapeFocusedId = nil
        }
    }

    /// Horizontal scrolling strip matching Home's exact interactive spring animation.
    private var cardStrip: some View {
        // Read the scroll position outside the GeometryReader so the row's body
        // depends on it: a read that only happens inside the reader's content
        // closure did not re-render the strip when focus moved, so the strip
        // stayed put until something else (a page load) invalidated it.
        let currentScrollIndex = scrollIndex
        return GeometryReader { geometry in
            let edgeInset = max(0, geometry.frame(in: .global).minX)
            let stripWidth = geometry.size.width + edgeInset * 2
            let rowHomeLayout = layoutMode
            let rowPosterLabels = showPosterLabels
            let rowSmoothFocus = smoothFocus
            let rowFocusHighlighter = focusHighlighter
            let rowFastNavigation = fastNavigation
            let baseTileShape = items.first(where: { $0.tileShape != .poster })?.tileShape ?? .poster
            let rowTileShape = (baseTileShape == .poster && landscapePosters) ? .landscape : baseTileShape
            let posterCardWidth = TVCollectionFolderCardLayout.cardWidth(shape: rowTileShape, layoutMode: rowHomeLayout, scale: cardSizeScale)
            let rowCardSpacing: CGFloat = rowHomeLayout == "Compact" ? 22.0 : 28.0
            let rowStep = posterCardWidth + rowCardSpacing

            HStack(alignment: .top, spacing: rowCardSpacing) {
                ForEach(items) { item in
                    let cardKey = "\(rowId)\u{1}\(item.id)"
                    PosterCard(
                        meta: item,
                        customPosterScreen: .collections,
                        isLandscape: rowTileShape == .landscape || (rowHomeLayout == "Modern" && landscapeFocusedId == cardKey),
                        isAlwaysLandscape: rowTileShape == .landscape || item.tileShape == .landscape,
                        tileShape: item.tileShape != .poster ? item.tileShape : rowTileShape,
                        onFocus: { focused in
                            if let index = items.firstIndex(where: { $0.id == focused.id }) {
                                if scrollIndex != index {
                                    let updateScroll = { scrollIndex = index }
                                    if rowSmoothFocus && !rowFastNavigation {
                                        withAnimation(TVHomeLayout.scrollAnimation) {
                                            updateScroll()
                                        }
                                    } else {
                                        updateScroll()
                                    }
                                }
                            }
                            onFocus(focused)
                            scheduleLandscapeFocus(cardKey: cardKey)
                            onApproachEnd(focused)
                        },
                        onBlur: { blurred in
                            let key = "\(rowId)\u{1}\(blurred.id)"
                            clearLandscapeFocus(cardKey: key)
                        },
                        externalFocus: externalFocus,
                        externalFocusValue: cardKey,
                        onLongPress: onLongPress,
                        layoutMode: rowHomeLayout,
                        showPosterLabels: rowPosterLabels,
                        smoothFocusAnimations: rowSmoothFocus,
                        focusHighlighterEnabled: rowFocusHighlighter
                    ) {
                        onSelect(item)
                    }
                }

                if isLoadingMore {
                    ProgressView()
                        .tint(.white)
                        .frame(width: posterCardWidth, height: rowHomeLayout == "Compact" ? 255 : 315)
                }
            }
            .padding(.vertical, TVHomeLayout.stripVerticalPadding)
            // Keep the first/focused card at the physical screen X=128 anchor.
            // The final offset cancels any safe-area origin retained by the
            // overlay's parent, so this works in both coordinate spaces.
            .offset(x: CollectionFolderLayout.horizontalPadding - CGFloat(currentScrollIndex) * rowStep)
            .frame(
                width: stripWidth,
                height: stripHeight,
                alignment: .leading
            )
            .clipped()
            .offset(x: -edgeInset)
            .animation(
                TVHomeLayout.backdropRowAnimation(
                    expanding: landscapeFocusedId != nil,
                    smooth: rowSmoothFocus,
                    fast: rowFastNavigation
                ),
                value: landscapeFocusedId
            )
        }
        .frame(height: stripHeight)
    }

    /// Wait for the configured backdrop delay before expanding the settled
    /// portrait card, and cancel when focus moves away.
    private func scheduleLandscapeFocus(cardKey: String) {
        guard layoutMode == "Modern", focusedPosterBackdropEnabled else {
            pendingLandscapeFocusedId = nil
            landscapeFocusedId = nil
            landscapeFocusTask?.cancel()
            return
        }
        if pendingLandscapeFocusedId == cardKey && landscapeFocusedId == nil { return }
        if landscapeFocusedId == cardKey { return }

        pendingLandscapeFocusedId = cardKey
        landscapeFocusedId = nil
        landscapeFocusTask?.cancel()

        let targetKey = cardKey
        let delaySeconds = min(10, max(0, focusedPosterBackdropDelay))
        landscapeFocusTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds) * 1_000_000_000)
            guard !Task.isCancelled,
                  pendingLandscapeFocusedId == targetKey else { return }
            landscapeFocusedId = targetKey
        }
    }

    private func clearLandscapeFocus(cardKey: String) {
        if pendingLandscapeFocusedId == cardKey {
            pendingLandscapeFocusedId = nil
            landscapeFocusTask?.cancel()
        }
        if landscapeFocusedId == cardKey {
            landscapeFocusedId = nil
        }
    }
}

extension CollectionFolderHomeStyleRow: Equatable {
    static func == (lhs: CollectionFolderHomeStyleRow, rhs: CollectionFolderHomeStyleRow) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.items == rhs.items
            && lhs.isLoadingMore == rhs.isLoadingMore
            && lhs.layoutMode == rhs.layoutMode
            && lhs.cardSizeRaw == rhs.cardSizeRaw
            && lhs.showPosterLabels == rhs.showPosterLabels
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

/// `CollectionFolderBrowseView`'s pending hero card and its settle task.
/// A reference held in `@State`, so changing them does not invalidate the view.
@MainActor
final class CollectionFolderHeroSettle {
    var pendingCardKey: String?
    var task: Task<Void, Never>?
}
