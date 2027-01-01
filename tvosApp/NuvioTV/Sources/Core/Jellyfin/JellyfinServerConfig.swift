import Foundation

/// Which MediaBrowser-family server a configured entry talks to.
/// Existing configs persisted before Emby support decode as `.jellyfin`.
enum JellyfinServerKind: String, Codable, CaseIterable, Equatable, Sendable {
    case jellyfin
    case emby

    var displayName: String {
        switch self {
        case .jellyfin: return "Jellyfin"
        case .emby: return "Emby"
        }
    }

    var addonID: String {
        switch self {
        case .jellyfin: return "local.jellyfin"
        case .emby: return "local.emby"
        }
    }

    var defaultAuthKind: JellyfinAuthKind {
        switch self {
        case .jellyfin: return .apiKey
        case .emby: return .login
        }
    }
}

/// How a configured Jellyfin or Emby server authenticates. Distinct from the
/// resulting access token (which never lives here, see
/// `JellyfinCredentialStore`): this is the persisted, `Codable` choice.
enum JellyfinAuthKind: String, Codable, CaseIterable, Equatable {
    /// A key generated in Jellyfin's dashboard — no password ever typed on
    /// the Apple TV keyboard, and the token never expires from this side.
    case apiKey
    /// Username + password, exchanged once for an access token via
    /// `AuthenticateByName`.
    case login

    var title: String {
        switch self {
        case .apiKey: return L10n.string("jellyfin_auth_api_key", fallback: "API Key")
        case .login: return L10n.string("jellyfin_auth_login", fallback: "Sign In")
        }
    }
}

/// One configured Jellyfin server, as saved in Settings → Integrations →
/// Jellyfin. The API key / password never lives here — see
/// `JellyfinCredentialStore`.
struct JellyfinServerConfig: Codable, Identifiable, Equatable {
    let id: String
    var displayName: String
    /// e.g. `"http://192.168.1.10:8096"` — scheme and port included, no
    /// trailing slash.
    var baseURLString: String
    var serverKind: JellyfinServerKind
    var authKind: JellyfinAuthKind
    var username: String
    /// Internal user id, captured from `AuthenticateByName`'s response
    /// (login mode) or from `/Users/Me` / `/Users` (API-key mode). Needed by
    /// almost every other endpoint.
    var userId: String
    /// Libraries ("Views") selected for syncing, from the library-selection
    /// sheet.
    var selectedLibraryIDs: [String]
    /// Wall-clock of the last successfully completed sync, for the "synced 2h
    /// ago" row subtitle. `nil` before the first sync.
    var lastSyncDate: Date?
    /// Matched-title count from the last completed sync.
    var lastSyncTitleCount: Int?
    /// Whether to refresh selected libraries automatically in the background
    /// on cold launch, profile switch, and return to foreground.
    var syncAutomatically: Bool

    init(
        id: String = UUID().uuidString,
        displayName: String,
        baseURLString: String,
        serverKind: JellyfinServerKind = .jellyfin,
        authKind: JellyfinAuthKind = .apiKey,
        username: String = "",
        userId: String = "",
        selectedLibraryIDs: [String] = [],
        lastSyncDate: Date? = nil,
        lastSyncTitleCount: Int? = nil,
        syncAutomatically: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.baseURLString = baseURLString
        self.serverKind = serverKind
        self.authKind = authKind
        self.username = username
        self.userId = userId
        self.selectedLibraryIDs = selectedLibraryIDs
        self.lastSyncDate = lastSyncDate
        self.lastSyncTitleCount = lastSyncTitleCount
        self.syncAutomatically = syncAutomatically
    }

    enum CodingKeys: String, CodingKey {
        case id, displayName, baseURLString, serverKind, authKind, username, userId, selectedLibraryIDs, lastSyncDate, lastSyncTitleCount, syncAutomatically
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        baseURLString = try container.decode(String.self, forKey: .baseURLString)
        serverKind = try container.decodeIfPresent(JellyfinServerKind.self, forKey: .serverKind) ?? .jellyfin
        authKind = try container.decode(JellyfinAuthKind.self, forKey: .authKind)
        username = try container.decode(String.self, forKey: .username)
        userId = try container.decode(String.self, forKey: .userId)
        selectedLibraryIDs = try container.decode([String].self, forKey: .selectedLibraryIDs)
        lastSyncDate = try container.decodeIfPresent(Date.self, forKey: .lastSyncDate)
        lastSyncTitleCount = try container.decodeIfPresent(Int.self, forKey: .lastSyncTitleCount)
        syncAutomatically = try container.decodeIfPresent(Bool.self, forKey: .syncAutomatically) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(baseURLString, forKey: .baseURLString)
        try container.encode(serverKind, forKey: .serverKind)
        try container.encode(authKind, forKey: .authKind)
        try container.encode(username, forKey: .username)
        try container.encode(userId, forKey: .userId)
        try container.encode(selectedLibraryIDs, forKey: .selectedLibraryIDs)
        try container.encodeIfPresent(lastSyncDate, forKey: .lastSyncDate)
        try container.encodeIfPresent(lastSyncTitleCount, forKey: .lastSyncTitleCount)
        try container.encode(syncAutomatically, forKey: .syncAutomatically)
    }

    var baseURL: URL? {
        URL(string: baseURLString)
    }

    /// This server with the sync state of `here`, this Apple TV's own copy. Without one, it has not
    /// synced here. With no library picked, the date stays: it says they were unpicked.
    func keepingSyncState(of here: JellyfinServerConfig?) -> JellyfinServerConfig {
        var kept = self
        kept.lastSyncDate = here?.lastSyncDate ?? (selectedLibraryIDs.isEmpty ? lastSyncDate : nil)
        kept.lastSyncTitleCount = here?.lastSyncTitleCount
        return kept
    }

    /// Label shown alongside the host in a server row ("API Key", "raul", …).
    var authSummary: String {
        switch authKind {
        case .apiKey: return authKind.title
        case .login: return username.isEmpty ? authKind.title : username
        }
    }
}
