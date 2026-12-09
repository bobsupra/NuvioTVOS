import SwiftUI

/// The people matching the query, as a row above the titles of the All filter. Shows only
/// people with a profile photo, and nothing at all while loading, without a TMDB key, on a
/// failed request or with no match, so a title search looks as it did.
struct SearchPeopleRow: View {
    let query: String
    /// Whether the row shows people, so the search styles let Up from their first
    /// result row land here instead of sending it to the filters.
    var onAvailabilityChange: (Bool) -> Void = { _ in }
    /// A card took focus (the search styles collapse their keyboard then).
    var onCardFocus: () -> Void = {}
    /// Up from a card: the row is the results' top, so the search style moves on to its filters.
    var onMoveUp: () -> Void = {}
    let onSelect: (TmdbPersonMetadata) -> Void

    static let maxPeople = 12

    @State private var people: [TmdbPersonMetadata] = []
    @State private var lastFocusedPersonID: String?
    @FocusState private var focusedPersonID: String?
    @Environment(\.isEnabled) private var isEnabled

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Group {
            if !people.isEmpty {
                row
            }
        }
        .task(id: trimmedQuery) { await load(trimmedQuery) }
        .onChange(of: people.isEmpty) { _, isEmpty in onAvailabilityChange(!isEmpty) }
        .onAppear { onAvailabilityChange(!people.isEmpty) }
        .onDisappear { onAvailabilityChange(false) }
        // Back from a person's page: the search screen was disabled under it.
        .onChange(of: isEnabled) { _, enabled in
            guard enabled, let lastFocusedPersonID,
                  people.contains(where: { $0.id == lastFocusedPersonID }) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                focusedPersonID = lastFocusedPersonID
            }
        }
    }

    private var row: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("search_type_people", fallback: "People"))
                .font(.system(size: 26, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
                .padding(.horizontal, 8)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 36) {
                    ForEach(people) { person in
                        TvDetailsPersonCard(
                            person: person,
                            externalFocus: $focusedPersonID,
                            onSelect: { onSelect(person) },
                            onFocus: {
                                lastFocusedPersonID = person.id
                                onCardFocus()
                            }
                        )
                        .onMoveCommand { direction in
                            if direction == .up { onMoveUp() }
                        }
                    }
                }
                // Room for the focused card's scale and shadow.
                .padding(.horizontal, 20)
                .padding(.vertical, 20)
            }
            .scrollClipDisabledIfAvailable()
        }
        .padding(.bottom, 8)
        .focusSection()
    }

    private func load(_ query: String) async {
        guard !query.isEmpty else {
            people = []
            return
        }
        // Waits out typing, as the title search does.
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled else { return }
        let found = (try? await PersonSearchService.search(query)) ?? []
        guard !Task.isCancelled else { return }
        people = Self.rowPeople(from: found)
    }

    /// People worth a row in a title search: those with a photo, most notable first.
    static func rowPeople(from people: [TmdbPersonMetadata]) -> [TmdbPersonMetadata] {
        Array(people.filter { !($0.profileURL ?? "").isEmpty }.prefix(maxPeople))
    }
}
