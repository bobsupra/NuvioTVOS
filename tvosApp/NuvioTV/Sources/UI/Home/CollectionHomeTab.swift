import SwiftUI
import UIKit

/// The top-right collection identity shown over the rows. Ground truth is
/// `CollectionFolderBrowseView.folderIdentityBadge`; this is the one shared copy
/// used by that browser, the sidebar tab and the folder overlay so all three
/// match exactly. When a `titleLogoUrl` wordmark exists it is shown alone;
/// otherwise the emoji (or a folder glyph) and the folder title.
struct CollectionIdentityBadge: View {
    let folder: TVCollectionFolderItem

    var body: some View {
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
}

/// Shared engine wrapper for collection Home. Both the sidebar tab and the
/// folder overlay render `TVHomeView(collectionHome:)` over a
/// `CollectionHomeModel`; this type owns the model, the activation lifecycle,
/// the partial-failure retry bar and the identity badge, so the rows, card
/// strips and vertical scroll are literally the same code as Home — no
/// reimplementation. The two entry points differ only in a few flags.
struct CollectionHomeContainer: View {
    let destination: CollectionHomeDestination
    let catalogRevision: UInt
    let isActive: Bool
    let isFullScreenOverlayPresented: Bool
    let isDetailsOrPlayerOverlayPresented: Bool
    let isVisibleCardMenuPresented: Bool
    let detailsDidDisappearGeneration: UInt
    /// Settling delay before the heavy Home tree mounts: the tab waits for the
    /// TabView transition to finish, the overlay (0) mounts immediately.
    let activationDelayNanos: UInt64
    /// The tab releases its catalogs whenever it is deselected; the overlay
    /// keeps them across a Details/Player round trip and releases on dismiss.
    let releasesWhenInactive: Bool
    let onNavigateToDetails: (String, String) -> Void
    let onPlayTitle: (String, String) -> Void
    let onLongPressCard: (NuvioMeta) -> Void
    /// Drilling into a subfolder card. The transient-tab path pushes another
    /// browsing tab; the sidebar tab leaves it unset (no-op).
    let onOpenCollectionFolder: (TVCollectionFolderItem, String) -> Void
    /// Set for the overlay: a Menu/Back press dismisses it. Nil for the tab,
    /// which keeps Home's multi-step back.
    let onBack: (() -> Void)?
    /// Terminal back for a sidebar collection tab: return to Home when Home's
    /// internal back chain is exhausted, instead of the app exit guard.
    let onReturnToHome: (() -> Void)?

    @StateObject private var model: CollectionHomeModel
    @State private var focusedFailureActionID: String?
    @State private var isSettledActive: Bool
    @State private var settleTask: Task<Void, Never>?

    init(
        destination: CollectionHomeDestination,
        catalogRevision: UInt,
        isActive: Bool,
        isFullScreenOverlayPresented: Bool,
        isDetailsOrPlayerOverlayPresented: Bool,
        isVisibleCardMenuPresented: Bool,
        detailsDidDisappearGeneration: UInt,
        activationDelayNanos: UInt64,
        releasesWhenInactive: Bool,
        onNavigateToDetails: @escaping (String, String) -> Void,
        onPlayTitle: @escaping (String, String) -> Void,
        onLongPressCard: @escaping (NuvioMeta) -> Void,
        onOpenCollectionFolder: @escaping (TVCollectionFolderItem, String) -> Void = { _, _ in },
        onBack: (() -> Void)?,
        onReturnToHome: (() -> Void)? = nil
    ) {
        self.destination = destination
        self.catalogRevision = catalogRevision
        self.isActive = isActive
        self.isFullScreenOverlayPresented = isFullScreenOverlayPresented
        self.isDetailsOrPlayerOverlayPresented = isDetailsOrPlayerOverlayPresented
        self.isVisibleCardMenuPresented = isVisibleCardMenuPresented
        self.detailsDidDisappearGeneration = detailsDidDisappearGeneration
        self.activationDelayNanos = activationDelayNanos
        self.releasesWhenInactive = releasesWhenInactive
        self.onNavigateToDetails = onNavigateToDetails
        self.onPlayTitle = onPlayTitle
        self.onLongPressCard = onLongPressCard
        self.onOpenCollectionFolder = onOpenCollectionFolder
        self.onBack = onBack
        self.onReturnToHome = onReturnToHome
        _model = StateObject(wrappedValue: CollectionHomeModel(
            destination: destination, repository: CinemetaCatalogRepository()
        ))
        // The overlay mounts immediately; the tab settles after its transition.
        _isSettledActive = State(initialValue: activationDelayNanos == 0 && isActive)
    }

    var body: some View {
        Group {
            if isSettledActive {
                home
            } else {
                Color.clear
            }
        }
        .onAppear {
            if isActive { scheduleActivation() }
        }
        .onChange(of: isActive) { _, active in
            if active { scheduleActivation() } else { deactivate() }
        }
        .onChange(of: model.failures.map(\.id)) { _, failureIDs in
            if let focusedFailureActionID, !failureIDs.contains(focusedFailureActionID) {
                self.focusedFailureActionID = nil
            }
        }
        .onDisappear { teardown() }
    }

    private var hasPartialFailures: Bool {
        !model.failures.isEmpty && model.store.sections.contains(where: \.hasContent)
    }

    private var home: some View {
        TVHomeView(
            store: model.store,
            repository: CinemetaCatalogRepository(),
            isActive: isActive && isSettledActive,
            isFullScreenOverlayPresented: isFullScreenOverlayPresented,
            isDetailsOrPlayerOverlayPresented: isDetailsOrPlayerOverlayPresented,
            isVisibleCardMenuPresented: isVisibleCardMenuPresented,
            isExternalRetryFocusActive: focusedFailureActionID != nil,
            detailsDidDisappearGeneration: detailsDidDisappearGeneration,
            contentIdentity: TVHomeContentIdentity(
                profileId: destination.id.profileID,
                catalogRevision: catalogRevision,
                collectionScope: destination.id.key
            ),
            collectionsRevision: 0,
            onNavigateToDetails: onNavigateToDetails,
            onPlayTitle: onPlayTitle,
            onOpenCollectionFolder: onOpenCollectionFolder,
            onResumePlayback: { _ in },
            collectionHome: model,
            onLongPressCard: onLongPressCard,
            onCollectionExitCommand: onBack,
            onReturnToHome: onReturnToHome
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            if hasPartialFailures {
                failureActions
            }
        }
        .overlay(alignment: .topTrailing) {
            if !isFullScreenOverlayPresented {
                CollectionIdentityBadge(folder: destination.folder)
                    // Match CollectionFolderBrowseView.folderIdentityBadge
                    // (.top 64, .trailing = CollectionFolderLayout.horizontalPadding 128);
                    // nudge down when the failure retry bar is shown.
                    .padding(.top, hasPartialFailures ? 158 : 64)
                    .padding(.trailing, 128)
                    // CFBV anchors the badge to the true screen edge via a full-bleed
                    // ZStack (ignoresSafeArea). TVHomeView keeps its content inside the
                    // tvOS safe area, so without this the overlay topTrailing lands ~60/80pt
                    // inset — shifting the badge down/in. Expand to screen edges to match.
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        // Nil onBack (the tab) installs no handler, keeping Home's own back.
        .onExitCommand(perform: onBack)
    }

    private var failureActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                ForEach(model.failures) { failure in
                    Button {
                        model.retry(rowID: failure.id)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle")
                            Text(failure.title).lineLimit(1)
                            Text(L10n.string("catalog_load_failed", fallback: "Catalog failed"))
                                .foregroundStyle(.secondary)
                            if model.retryingRows.contains(failure.id) {
                                ProgressView()
                            } else {
                                Label(L10n.string("action_retry", fallback: "Retry"), systemImage: "arrow.clockwise")
                            }
                        }
                        .font(.system(size: 18, weight: .medium))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .modifier(GlassOrMaterialBackground(shape: Capsule()))
                    }
                    .buttonStyle(PosterCardButtonStyle(onNativeFocusChange: { isFocused in
                        if isFocused {
                            focusedFailureActionID = failure.id
                        } else if focusedFailureActionID == failure.id {
                            focusedFailureActionID = nil
                        }
                    }))
                    // Keep the native focus target mounted while retrying;
                    // the model coalesces repeated presses for the same row.
                }
            }
            .padding(.horizontal, 48)
            .padding(.vertical, 12)
        }
        .focusSection()
    }

    private func scheduleActivation() {
        settleTask?.cancel()
        guard !isSettledActive else { return }
        if activationDelayNanos == 0 {
            isSettledActive = true
            return
        }
        settleTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: activationDelayNanos)
            } catch {
                return
            }
            guard !Task.isCancelled, isActive else { return }
            isSettledActive = true
        }
    }

    private func deactivate() {
        settleTask?.cancel()
        settleTask = nil
        // The overlay keeps its loaded rows so a Details/Player round trip
        // returns to exactly what the user left; only the tab tears down.
        guard releasesWhenInactive else { return }
        isSettledActive = false
        model.releaseCatalogs()
        focusedFailureActionID = nil
    }

    private func teardown() {
        settleTask?.cancel()
        settleTask = nil
        model.releaseCatalogs()
        focusedFailureActionID = nil
        if releasesWhenInactive {
            isSettledActive = false
        }
    }
}

/// A real TabView destination. Details/player use the existing root overlays,
/// leaving this tab selected so Back returns to the same platform and focus.
/// A thin adapter over `CollectionHomeContainer`.
struct CollectionHomeTab: View {
    let destination: CollectionHomeDestination
    let catalogRevision: UInt
    let isActive: Bool
    let isFullScreenOverlayPresented: Bool
    let isDetailsOrPlayerOverlayPresented: Bool
    let isVisibleCardMenuPresented: Bool
    let detailsDidDisappearGeneration: UInt
    let onNavigateToDetails: (String, String) -> Void
    let onPlayTitle: (String, String) -> Void
    let onLongPressCard: (NuvioMeta) -> Void
    let onReturnToHome: () -> Void

    init(
        destination: CollectionHomeDestination,
        catalogRevision: UInt,
        isActive: Bool,
        isFullScreenOverlayPresented: Bool,
        isDetailsOrPlayerOverlayPresented: Bool,
        isVisibleCardMenuPresented: Bool,
        detailsDidDisappearGeneration: UInt,
        collectionArtwork: UIImage? = nil,
        onNavigateToDetails: @escaping (String, String) -> Void,
        onPlayTitle: @escaping (String, String) -> Void,
        onLongPressCard: @escaping (NuvioMeta) -> Void,
        onReturnToHome: @escaping () -> Void
    ) {
        self.destination = destination
        self.catalogRevision = catalogRevision
        self.isActive = isActive
        self.isFullScreenOverlayPresented = isFullScreenOverlayPresented
        self.isDetailsOrPlayerOverlayPresented = isDetailsOrPlayerOverlayPresented
        self.isVisibleCardMenuPresented = isVisibleCardMenuPresented
        self.detailsDidDisappearGeneration = detailsDidDisappearGeneration
        // `collectionArtwork` is accepted for call-site compatibility (it still
        // drives the sidebar tab-item icon); the identity badge now matches
        // CollectionFolderBrowseView and uses the folder's own titleLogoUrl.
        _ = collectionArtwork
        self.onNavigateToDetails = onNavigateToDetails
        self.onPlayTitle = onPlayTitle
        self.onLongPressCard = onLongPressCard
        self.onReturnToHome = onReturnToHome
    }

    var body: some View {
        CollectionHomeContainer(
            destination: destination,
            catalogRevision: catalogRevision,
            isActive: isActive,
            isFullScreenOverlayPresented: isFullScreenOverlayPresented,
            isDetailsOrPlayerOverlayPresented: isDetailsOrPlayerOverlayPresented,
            isVisibleCardMenuPresented: isVisibleCardMenuPresented,
            detailsDidDisappearGeneration: detailsDidDisappearGeneration,
            activationDelayNanos: 200_000_000,
            releasesWhenInactive: true,
            onNavigateToDetails: onNavigateToDetails,
            onPlayTitle: onPlayTitle,
            onLongPressCard: onLongPressCard,
            onBack: nil,
            onReturnToHome: onReturnToHome
        )
    }
}

/// Native tabItem needs a concrete UIImage. Prepare local circular artwork
/// first, then replace it with the configured logo/cover when available.
@MainActor
final class CollectionSidebarArtwork: ObservableObject {
    @Published private(set) var images: [CollectionHomeID: UIImage] = [:]
    private var loadedInputs: [CollectionHomeID: Input] = [:]
    private var loadedURLs: [CollectionHomeID: String] = [:]

    private struct Input: Equatable {
        let urls: [String]
        let emoji: String?
        let genre: Genre?
        let serviceIcon: CollectionServiceIcon?

        init(folder: TVCollectionFolderItem) {
            var seen = Set<String>()
            serviceIcon = CollectionServiceIcon.configured(folder: folder)
            let configuredURLs = [folder.preferredTitleLogoURLString, folder.coverImageUrl].compactMap { raw -> String? in
                guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let url = URL(string: value),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      url.host != nil, seen.insert(value).inserted else { return nil }
                return value
            }
            urls = serviceIcon?.imageURLs ?? configuredURLs
            let value = folder.coverEmoji?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            emoji = value.isEmpty ? nil : String(value.prefix(8))
            // Match source IDs and the template's original emoji, not its
            // editable/localized title. A user-chosen emoji remains authoritative.
            let movieGenres = folder.sources.first {
                $0.normalizedProvider == "tmdb"
                    && $0.tmdbSourceType?.uppercased() == "DISCOVER"
                    && $0.mediaType?.lowercased() == "movie"
            }?.filters?.withGenres
            genre = movieGenres.flatMap { key in
                Genre.allCases.first { $0.rawValue == key && $0.emoji == value }
            }
        }
    }

    /// Local images for the twelve Discover by Genre template folders. No
    /// remote icon service or changes to the saved collection JSON are needed.
    private enum Genre: String, CaseIterable {
        case action = "28|12", animation = "16", comedy = "35", crime = "80"
        case documentary = "99", drama = "18", family = "10751", horror = "27"
        case mystery = "9648|53", romance = "10749", fantasy = "878|14", history = "10752|36"

        var emoji: String {
            switch self {
            case .action: return "💥"
            case .animation: return "🎨"
            case .comedy: return "😂"
            case .crime: return "🕵️"
            case .documentary: return "🎥"
            case .drama: return "🎭"
            case .family: return "👨‍👩‍👧‍👦"
            case .horror: return "👻"
            case .mystery: return "🔎"
            case .romance: return "❤️"
            case .fantasy: return "🚀"
            case .history: return "⚔️"
            }
        }

        var symbol: String {
            switch self {
            case .action: return "bolt.fill"
            case .animation: return "paintpalette.fill"
            case .comedy: return "face.smiling.fill"
            case .crime: return "magnifyingglass"
            case .documentary: return "video.fill"
            case .drama: return "theatermasks.fill"
            case .family: return "person.3.fill"
            case .horror: return "moon.stars.fill"
            case .mystery: return "eye.fill"
            case .romance: return "heart.fill"
            case .fantasy: return "sparkles"
            case .history: return "shield.lefthalf.filled"
            }
        }

        var color: UIColor {
            let rgb: UInt32
            switch self {
            case .action: rgb = 0xBC4028
            case .animation: rgb = 0x9450BD
            case .comedy: rgb = 0xA66B13
            case .crime: rgb = 0x3C638A
            case .documentary: rgb = 0x237B70
            case .drama: rgb = 0x94436C
            case .family: rgb = 0x377D45
            case .horror: rgb = 0x5E477D
            case .mystery: rgb = 0x385B82
            case .romance: rgb = 0xB73D60
            case .fantasy: rgb = 0x4B50AB
            case .history: rgb = 0x81633E
            }
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }

    func load(_ destinations: [CollectionHomeDestination]) async {
        let wanted = Set(destinations.map(\.id))
        images = images.filter { wanted.contains($0.key) }
        loadedInputs = loadedInputs.filter { wanted.contains($0.key) }
        loadedURLs = loadedURLs.filter { wanted.contains($0.key) }
        let inputs = destinations.map { ($0.id, Input(folder: $0.folder)) }

        // Genre, emoji and generic images must not wait behind a slow logo URL.
        for (id, input) in inputs where loadedInputs[id] != input {
            guard !Task.isCancelled else { return }
            loadedInputs[id] = input
            loadedURLs[id] = nil
            images[id] = Self.render(input: input)
        }
        for (id, input) in inputs {
            guard !Task.isCancelled else { return }
            if loadedURLs[id] != nil { continue }
            for value in input.urls {
                guard let url = URL(string: value) else { continue }
                let original = await PosterArtworkCache.shared.image(for: url, maxPixelSize: 160)
                guard !Task.isCancelled, loadedInputs[id] == input else { return }
                guard let original else { continue }
                images[id] = Self.render(input: input, artwork: original, sourceURL: value)
                loadedURLs[id] = value
                break
            }
        }
    }

    private static func render(input: Input, artwork: UIImage? = nil, sourceURL: String? = nil) -> UIImage {
        if let artwork {
            return CollectionIconRenderer.render(artwork, style: input.serviceIcon, sourceURL: sourceURL)
        }
        let bounds = CGRect(x: 0, y: 0, width: 40, height: 40)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 4
        format.opaque = false
        return UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
            let circle = UIBezierPath(ovalIn: bounds)
            let background = input.genre?.color ?? UIColor(white: 0.18, alpha: 1)
            background.setFill()
            circle.fill()
            context.cgContext.saveGState()
            circle.addClip()
            if input.genre == nil, let emoji = input.emoji {
                let text = emoji as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 23)]
                let size = text.size(withAttributes: attributes)
                let scale = min(1, min(30 / max(1, size.width), 30 / max(1, size.height)))
                context.cgContext.translateBy(x: 20 - size.width * scale / 2,
                                             y: 20 - size.height * scale / 2)
                context.cgContext.scaleBy(x: scale, y: scale)
                text.draw(at: .zero, withAttributes: attributes)
            } else {
                let configuration = UIImage.SymbolConfiguration(pointSize: 23, weight: .semibold)
                if let symbol = UIImage(systemName: input.genre?.symbol ?? "folder.fill",
                                        withConfiguration: configuration) {
                    drawFitted(symbol.withTintColor(.white, renderingMode: .alwaysOriginal),
                               in: bounds.insetBy(dx: 9, dy: 9))
                }
            }
            context.cgContext.restoreGState()
            UIColor.white.withAlphaComponent(0.12).setStroke()
            UIBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
    }

    private static func drawFitted(_ image: UIImage, in rect: CGRect) {
        let scale = min(rect.width / max(1, image.size.width), rect.height / max(1, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                              width: size.width, height: size.height))
    }
}
