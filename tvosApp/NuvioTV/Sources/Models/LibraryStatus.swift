import Foundation

/// Library watch-status buckets wire-compatible with Android's `TrackingListStatus`
/// and Supabase `sync_pull_library` / `sync_push_library` payloads.
public enum LibraryListStatus: String, CaseIterable, Codable, Identifiable, Sendable {
    case watching = "watching"
    case planToWatch = "plantowatch"
    case onHold = "hold"
    case completed = "completed"
    case dropped = "dropped"

    public var id: String { rawValue }

    public static func fromWireValue(_ value: String?) -> LibraryListStatus? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return allCases.first { $0.rawValue.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    public func supports(contentType: String) -> Bool {
        let normalized = contentType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch self {
        case .watching, .onHold:
            return normalized == "series" || normalized == "tv" || normalized == "anime"
        case .planToWatch, .completed, .dropped:
            return normalized == "movie" || normalized == "series" || normalized == "tv" || normalized == "anime"
        }
    }

    public static func available(for contentType: String) -> [LibraryListStatus] {
        allCases.filter { $0.supports(contentType: contentType) }
    }

    public var localizedTitle: String {
        switch self {
        case .watching:
            return L10n.string("library_status_watching", fallback: "Watching")
        case .planToWatch:
            return L10n.string("library_status_plan_to_watch", fallback: "Plan to Watch")
        case .onHold:
            return L10n.string("library_status_on_hold", fallback: "On Hold")
        case .completed:
            return L10n.string("library_status_completed", fallback: "Completed")
        case .dropped:
            return L10n.string("library_status_dropped", fallback: "Dropped")
        }
    }

    public var symbolName: String {
        switch self {
        case .watching: return "play.circle"
        case .planToWatch: return "bookmark"
        case .onHold: return "pause.circle"
        case .completed: return "checkmark.circle"
        case .dropped: return "xmark.circle"
        }
    }
}

/// Pure status derivation rules mirroring Android's `LibraryStatusRules.kt`.
enum LibraryStatusAutomation {
    static func suggestedStatus(
        contentType: String,
        currentStatus: LibraryListStatus?,
        statusUpdatedAt: Date?,
        lastCompletedAt: Date?,
        lastInProgressAt: Date?,
        isSeriesFullyWatched: Bool
    ) -> (status: LibraryListStatus, updatedAt: Date)? {
        let normalizedType = contentType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isMovie = normalizedType == "movie"
        let isSeries = normalizedType == "series" || normalizedType == "tv" || normalizedType == "anime"
        guard isMovie || isSeries else { return nil }

        let completedTime = lastCompletedAt?.timeIntervalSince1970 ?? 0
        let inProgressTime = lastInProgressAt?.timeIntervalSince1970 ?? 0
        let lastActivity = max(completedTime, inProgressTime)
        guard lastActivity > 0 else { return nil }

        let target: LibraryListStatus?
        if isMovie {
            target = completedTime >= inProgressTime ? .completed : nil
        } else if isSeriesFullyWatched {
            target = .completed
        } else {
            target = .watching
        }
        guard let target else { return nil }

        let effectiveCurrent = currentStatus ?? .planToWatch
        guard target != effectiveCurrent else { return nil }

        let existingTimestamp = statusUpdatedAt?.timeIntervalSince1970 ?? 0
        if lastActivity > existingTimestamp {
            return (target, Date(timeIntervalSince1970: lastActivity))
        }
        if lastActivity == existingTimestamp,
           effectiveCurrent == .watching,
           target == .completed {
            return (target, Date(timeIntervalSince1970: lastActivity + 0.001))
        }
        return nil
    }
}
