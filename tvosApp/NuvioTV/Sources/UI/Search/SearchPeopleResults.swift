import SwiftUI

/// The search screen's People filter: TMDB people matching the query, as the round cast
/// cards of Details. Shared by every search style; a card opens `PersonBrowseView`.
struct SearchPeopleResults: View {
    let query: String
    /// The search screen's own result focus, so a person is put back like a title after
    /// their page closes. Cards take `SearchPeopleRow.focusID(for:)` in it.
    var focus: FocusState<String?>.Binding? = nil
    /// A card took focus (the search styles collapse their keyboard then).
    var onCardFocus: () -> Void = {}
    let onSelect: (TmdbPersonMetadata) -> Void

    private enum Phase: Equatable {
        case loading
        case loaded([TmdbPersonMetadata])
        case noApiKey
        case failed
    }

    @State private var phase: Phase = .loading
    /// The query `phase` belongs to, so typing forward keeps the last people on screen.
    @State private var loadedQuery = ""
    @State private var lastFocusedPersonID: String?
    @FocusState private var focusedPersonID: String?
    @Environment(\.isEnabled) private var isEnabled

    private static let columnSpacing: CGFloat = 36

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        content
            .task(id: trimmedQuery) { await load(trimmedQuery) }
            // Back from a person's page: the search screen was disabled under it, and focus
            // would otherwise fall back to the keyboard.
            .onChange(of: isEnabled) { _, enabled in
                guard focus == nil, enabled, let lastFocusedPersonID else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    focusedPersonID = lastFocusedPersonID
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            centered {
                ProgressView()
                    .scaleEffect(1.6)
                    .tint(.white)
            }
        case .noApiKey:
            centered {
                message(
                    icon: "person.crop.circle.badge.exclamationmark",
                    title: L10n.string("search_people_no_api_key", fallback: "People search needs a TMDB API key"),
                    subtitle: L10n.string(
                        "search_people_no_api_key_subtitle",
                        fallback: "Add your key in Settings → Integrations → TMDB."
                    )
                )
            }
        case .failed:
            centered {
                message(
                    icon: "wifi.exclamationmark",
                    title: L10n.string(
                        "search_error_network",
                        fallback: "Couldn’t complete search. Check your connection and try again."
                    )
                )
            }
        case .loaded(let people) where people.isEmpty:
            centered {
                message(
                    icon: "person.crop.circle.badge.questionmark",
                    title: L10n.format("search_people_empty", fallback: "No people found for “%@”", loadedQuery)
                )
            }
        case .loaded(let people):
            grid(people)
        }
    }

    private func grid(_ people: [TmdbPersonMetadata]) -> some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(
                    .adaptive(minimum: TvDetailsPersonCard.width, maximum: TvDetailsPersonCard.width),
                    spacing: Self.columnSpacing,
                    alignment: .top
                )],
                alignment: .leading,
                spacing: 40
            ) {
                ForEach(people) { person in
                    TvDetailsPersonCard(
                        person: person,
                        externalFocus: focus ?? $focusedPersonID,
                        focusID: focus == nil ? nil : SearchPeopleRow.focusID(for: person),
                        onSelect: { onSelect(person) },
                        onFocus: {
                            lastFocusedPersonID = person.id
                            onCardFocus()
                        }
                    )
                }
            }
            // Room for the focused card's scale and shadow.
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 60)
        }
        .scrollClipDisabledIfAvailable()
        .focusSection()
    }

    private func load(_ query: String) async {
        guard !query.isEmpty else {
            phase = .loaded([])
            loadedQuery = ""
            return
        }
        // Waits out typing, as the title search does.
        if case .loaded = phase, !loadedQuery.isEmpty {
            try? await Task.sleep(nanoseconds: 350_000_000)
        } else {
            phase = .loading
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        guard !Task.isCancelled else { return }
        do {
            let people = try await PersonSearchService.search(query)
            guard !Task.isCancelled else { return }
            loadedQuery = query
            phase = .loaded(people)
        } catch PersonSearchService.Failure.noApiKey {
            phase = .noApiKey
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed
        }
    }

    private func centered<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack {
            Spacer(minLength: 40)
            content()
            Spacer(minLength: 40)
        }
        .frame(maxWidth: .infinity)
    }

    private func message(icon: String, title: String, subtitle: String? = nil) -> some View {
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
        .padding(.horizontal, 40)
    }
}
