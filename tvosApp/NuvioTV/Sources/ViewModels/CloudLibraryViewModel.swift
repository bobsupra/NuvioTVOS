import Foundation
import SwiftUI

/// Drives the Cloud Library screen: loads the user's saved cloud items and
/// resolves a chosen file into a playable URL.
@MainActor
final class CloudLibraryViewModel: ObservableObject {
    @Published private(set) var items: [CloudItem] = []
    @Published var selectedProviderId: String? = nil
    @Published var selectedType: CloudItemType? = nil
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published var playbackErrorMessage: String?
    /// `stableKey`+file id currently being resolved, so its row can show a spinner.
    @Published private(set) var resolvingKey: String?
    @Published var openItem: CloudItem?
    @Published var focusedKey: String?

    private let service: CloudLibraryService
    private let loadItems: () async throws -> [CloudItem]
    private var loadGeneration: UInt64 = 0
    private var resolveTask: Task<Void, Never>?
    private var resolutionGeneration: UInt64 = 0

    init(store: UserDefaults, loadItems: (() async throws -> [CloudItem])? = nil) {
        let service = CloudLibraryService(store: store)
        self.service = service
        self.loadItems = loadItems ?? { try await service.loadItems() }
    }

    var isAvailable: Bool { service.isAvailable }

    var availableProviders: [ConnectedCloudProvider] { service.connectedProviders }

    var availableTypes: [CloudItemType] {
        let matchingProviderItems = items.filter { item in
            selectedProviderId == nil || item.providerId == selectedProviderId
        }
        let types = Array(Set(matchingProviderItems.map(\.type))).sorted { $0.rawValue < $1.rawValue }
        return types.isEmpty ? CloudItemType.allCases : types
    }

    var filteredItems: [CloudItem] {
        items.filter { item in
            let matchesProvider = selectedProviderId == nil || item.providerId == selectedProviderId
            let matchesType = selectedType == nil || item.type == selectedType
            return matchesProvider && matchesType
        }
    }

    var providerName: String { service.providerName ?? "Cloud" }

    func load() async {
        guard !Task.isCancelled else { return }
        loadGeneration &+= 1
        let generation = loadGeneration
        isLoading = true
        errorMessage = nil
        defer {
            // An earlier completion cannot end a newer screen's loading state.
            if loadGeneration == generation { isLoading = false }
        }
        do {
            let loaded = try await loadItems()
            guard !Task.isCancelled, loadGeneration == generation else { return }
            items = loaded
            if items.isEmpty {
                errorMessage = L10n.string("cloud_library_empty_message", fallback: "No playable cloud files match the current filters.")
            }
        } catch is CancellationError {
            // Screen went away; ignore.
        } catch {
            guard !Task.isCancelled, loadGeneration == generation else { return }
            errorMessage = L10n.format("cloud_library_load_failed", fallback: "Couldn't load your %@ library.", providerName)
        }
    }

    /// Resolves a file to a URL and hands it back via `onResolved`. Sets an error
    /// message on failure. `key` scopes the in-flight spinner to one row.
    func play(item: CloudItem, file: CloudFile, onResolved: @escaping (URL, NuvioMeta) -> Void) {
        playSelection(item: item, file: file) { selection in
            onResolved(selection.url, selection.meta)
        }
    }

    func playSelection(item: CloudItem, file: CloudFile, onResolved: @escaping (CloudPlaybackSelection) -> Void) {
        let key = "\(item.stableKey):\(file.id)"
        guard resolvingKey == nil else { return }
        resolvingKey = key
        resolutionGeneration &+= 1
        let generation = resolutionGeneration
        resolveTask?.cancel()
        resolveTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.service.resolve(item: item, file: file)
            guard !Task.isCancelled, self.resolutionGeneration == generation else { return }
            self.resolvingKey = nil
            switch result {
            case let .success(url, filename, videoSize):
                onResolved(NuvioMeta.cloudSelection(
                    url: url,
                    itemName: item.name,
                    file: file,
                    resolvedFilename: filename,
                    resolvedVideoSize: videoSize
                ))
            case .missingCredentials:
                let msg = L10n.format("cloud_library_play_not_connected", fallback: "Add your %@ API key in Settings.", self.providerName)
                self.errorMessage = msg
                self.playbackErrorMessage = msg
            case .notPlayable:
                let msg = L10n.string("cloud_library_no_playable_files", fallback: "That file can't be played.")
                self.errorMessage = msg
                self.playbackErrorMessage = msg
            case let .failed(message):
                let msg = message ?? L10n.string("cloud_library_play_failed", fallback: "Couldn't get a link for that file.")
                self.errorMessage = msg
                self.playbackErrorMessage = msg
            }
        }
    }

    func cancelResolving() {
        resolutionGeneration &+= 1
        resolveTask?.cancel()
        resolveTask = nil
        resolvingKey = nil
    }

    func clearPlaybackError() {
        playbackErrorMessage = nil
    }
}
