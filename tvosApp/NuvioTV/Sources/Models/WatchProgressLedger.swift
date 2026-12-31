import Foundation

@inline(__always)
private func ledgerLog(_ message: @autoclosure () -> String) {
    #if DEBUG
    print(message())
    #endif
}

/// One synced watch-progress row, exactly as Nuvio Sync stores it.
///
/// Deliberately carries no metadata and no display state. The phone app keeps
/// the same shape (`WatchProgressEntry` minus its local-only presentation
/// fields), and the wire format in `sync_pull_watch_progress` is a direct
/// mapping of these properties.
struct WatchProgressRecord: Codable, Equatable, Identifiable, Sendable {
    var id: String { progressKey }

    /// Server row identity: `id` for movies, `id_s{season}e{episode}` for
    /// episodes. Matches `progressKeyForEntry` in the phone app so both
    /// platforms upsert the same row instead of forking parallel ones.
    let progressKey: String
    let contentId: String
    /// Normalised to `movie` / `series`.
    let contentType: String
    /// `id` for movies, `id:{season}:{episode}` for episodes.
    let videoId: String
    let season: Int?
    let episode: Int?
    /// Seconds watched.
    let position: Double
    /// Seconds of runtime, or `0` when the writer never learned it. The phone
    /// stores duration-less rows (it falls back to an explicit percentage), so
    /// they arrive here and must survive — discarding them is what used to make
    /// recently-watched titles vanish from this device.
    let duration: Double
    let lastWatchedAt: Date
    /// Written on this Apple TV and not yet confirmed by a push. A pending row
    /// outranks anything the server sends back, so a pull that races a local
    /// save cannot roll playback backwards.
    var isPendingPush: Bool

    init(
        progressKey: String,
        contentId: String,
        contentType: String,
        videoId: String,
        season: Int?,
        episode: Int?,
        position: Double,
        duration: Double,
        lastWatchedAt: Date,
        isPendingPush: Bool = false
    ) {
        self.progressKey = progressKey
        self.contentId = contentId
        self.contentType = contentType
        self.videoId = videoId
        self.season = season
        self.episode = episode
        self.position = position
        self.duration = duration
        self.lastWatchedAt = lastWatchedAt
        self.isPendingPush = isPendingPush
    }

    var isEpisode: Bool { season != nil && episode != nil }

    var isSeries: Bool { WatchProgressLedger.isSeriesType(contentType) }
}

/// Durable, per-profile store of raw watch progress.
///
/// This is the source of truth for what the account has watched.
/// `ContinueWatchingStore` is a *derived* view over it: rows that cannot be
/// rendered yet (metadata still unresolved, add-ons not loaded) stay here and
/// are retried, instead of being dropped during the sync pull.
enum WatchProgressLedger {
    static let changedNotification = Notification.Name("nuvio.tv.watchProgress.ledger.changed")

    private static let knownRegressionFixtureIDs: Set<String> = [
        "tt-playback-completion",
        "tt-resume-rewind",
        "series-completion",
        "series-inferred"
    ]
    private static let fixtureCleanupArchiveBaseKey = "nuvio.tv.watchProgress.fixtureCleanup.v1"
    static let fixtureCleanupArchiveDirectoryName = "WatchProgressFixtureCleanup"

    private struct FixtureCleanupArchive: Codable, Equatable {
        var recordsByKey: [String: WatchProgressRecord] = [:]
        var pendingKeys: Set<String> = []
    }

    /// Matches only synthetic records emitted by the known progress regressions.
    /// The dismissal-race fixture is dynamic, so its suffix must be a canonical UUID.
    static func isKnownRegressionFixture(contentId: String) -> Bool {
        if knownRegressionFixtureIDs.contains(contentId) { return true }
        let prefix = "tt-dismiss-race-"
        guard contentId.hasPrefix(prefix) else { return false }
        let uuidText = String(contentId.dropFirst(prefix.count))
        guard let uuid = UUID(uuidString: uuidText) else { return false }
        return uuid.uuidString.caseInsensitiveCompare(uuidText) == .orderedSame
    }

    /// Archives classified fixture rows before a sync pull filters or removes them.
    /// Callers pass only remote keys as pending; the retained records also cover
    /// local-only rows, so successful server cleanup remains inspectable without
    /// being retried on every pull.
    @discardableResult
    static func backupKnownRegressionFixtures(
        _ records: [WatchProgressRecord],
        pendingKeys requestedPendingKeys: Set<String>? = nil,
        profileId: String? = nil
    ) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard var archive = fixtureCleanupArchiveLocked(profileId: profileId) else { return false }

        let fixtures = records.filter { isKnownRegressionFixture(contentId: $0.contentId) }
        guard !fixtures.isEmpty else { return true }
        for record in fixtures {
            if let existing = archive.recordsByKey[record.progressKey],
               existing.lastWatchedAt > record.lastWatchedAt {
                // Keep the newer archived payload while still scheduling the key
                // for deletion if it reappeared in a remote snapshot.
            } else {
                archive.recordsByKey[record.progressKey] = record
            }
        }
        let archivedKeys = Set(fixtures.map(\.progressKey))
        let pendingKeys = requestedPendingKeys ?? archivedKeys
        for key in pendingKeys.intersection(archivedKeys) {
            archive.pendingKeys.insert(key)
        }
        return persistFixtureCleanupArchiveLocked(archive, profileId: profileId)
    }

    static func knownRegressionFixtureCleanupRecords(profileId: String? = nil) -> [WatchProgressRecord] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let archive = fixtureCleanupArchiveLocked(profileId: profileId) else { return [] }
        return archive.recordsByKey.values.sorted { $0.progressKey < $1.progressKey }
    }

    static func pendingKnownRegressionFixtureCleanupKeys(profileId: String? = nil) -> [String] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let archive = fixtureCleanupArchiveLocked(profileId: profileId) else { return [] }
        return archive.pendingKeys.sorted()
    }

    /// Clears only the retry markers after the remote delete succeeds. The
    /// archived rows remain available for inspection and recovery.
    @discardableResult
    static func completeKnownRegressionFixtureCleanup(keys: [String], profileId: String? = nil) -> Bool {
        guard !keys.isEmpty else { return true }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard var archive = fixtureCleanupArchiveLocked(profileId: profileId) else { return false }
        archive.pendingKeys.subtract(keys)
        return persistFixtureCleanupArchiveLocked(archive, profileId: profileId)
    }

    static func fixtureCleanupArchiveStorageKey(profileId: String?) -> String {
        let id = profileId ?? activeProfileId ?? ""
        return "\(fixtureCleanupArchiveBaseKey).\(id.isEmpty ? "default" : id)"
    }

    private static func fixtureCleanupArchiveLocked(profileId: String?) -> FixtureCleanupArchive? {
        guard let data = LargePayloadStore.read(
            key: fixtureCleanupArchiveStorageKey(profileId: profileId),
            directory: fixtureCleanupArchiveDirectoryName
        ) else {
            return FixtureCleanupArchive()
        }
        guard var archive = try? JSONDecoder().decode(FixtureCleanupArchive.self, from: data) else {
            ledgerLog("[WatchProgressLedger] fixture cleanup archive decode failed; cleanup will be deferred")
            return nil
        }
        var classifiedRecords: [String: WatchProgressRecord] = [:]
        for (key, record) in archive.recordsByKey
        where key == record.progressKey && isKnownRegressionFixture(contentId: record.contentId) {
            classifiedRecords[key] = record
        }
        archive.recordsByKey = classifiedRecords
        archive.pendingKeys.formIntersection(Set(archive.recordsByKey.keys))
        return archive
    }

    private static func persistFixtureCleanupArchiveLocked(
        _ archive: FixtureCleanupArchive,
        profileId: String?
    ) -> Bool {
        guard let data = try? JSONEncoder().encode(archive) else { return false }
        let key = fixtureCleanupArchiveStorageKey(profileId: profileId)
        guard LargePayloadStore.write(data, key: key, directory: fixtureCleanupArchiveDirectoryName),
              LargePayloadStore.read(key: key, directory: fixtureCleanupArchiveDirectoryName) == data else {
            return false
        }
        return true
    }

    private static let baseKey = "nuvio.tv.watchProgress.ledger.v1"
    /// Guards the one-time movie re-push recovery, per profile.
    private static let movieRepushFlagKey = "nuvio.tv.watchProgress.ledger.movieRepush.v1"
    private static let storageDirectoryName = "WatchProgressLedger"
    /// Generous: rows are ~150 bytes with no metadata attached. The ledger now
    /// lives in a file rather than preferences, so this bounds unchecked growth
    /// rather than the tvOS preferences limit.
    private static let maxRecords = 2000

    /// Matches the phone's `CompletionThresholdFraction`. Both platforms must
    /// agree or a title reappears on one device after the other retires it.
    static let completionFraction = 0.90

    /// Minimum playback duration in seconds required before persisting progress or clearing dismissals.
    static let minimumTrackableSeconds: Double = 10.0

    private(set) static var activeProfileId: String?

    /// Decoded rows for `cachedKey`. Playback saves progress every few seconds,
    /// and each one would otherwise decode and re-encode the whole ledger.
    private static var cachedRecords: [WatchProgressRecord]?
    private static var cachedKey: String?
    private static let cacheLock = NSRecursiveLock()
    /// Every access to the ledger file, so a write made off the main thread never lands after a
    /// later write or a removal, and a read never comes before it.
    private static let diskWrites = DispatchQueue(label: "nuvio.watchProgressLedger.writes", qos: .utility)

    /// Waits for the writes made off the main thread.
    static func waitForPendingWrites() {
        diskWrites.sync {}
    }

    static func setActiveProfile(_ profileId: String?) {
        cacheLock.lock()
        activeProfileId = profileId
        invalidateCache()
        cacheLock.unlock()
        postChangedNotification()
    }

    private static func postChangedNotification() {
        if ProgressAnnouncements.holds(changedNotification) { return }
        if Thread.isMainThread {
            NotificationCenter.default.post(name: changedNotification, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: changedNotification, object: nil)
            }
        }
    }

    private static func invalidateCache() {
        cacheLock.lock()
        cachedRecords = nil
        cachedKey = nil
        cacheLock.unlock()
    }

    private static var storageKey: String {
        storageKey(for: activeProfileId)
    }

    private static func storageKey(for profileId: String?) -> String {
        guard let id = profileId ?? activeProfileId, !id.isEmpty else { return baseKey }
        return "\(baseKey).\(id)"
    }

    /// Shared by the recovery and by ``eraseProfile(_:)``: the two must agree on
    /// the key or an erase silently fails to clear the flag it is aiming at.
    private static func repushFlagKey(for profileId: String?) -> String {
        let id = profileId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "\(movieRepushFlagKey).\(id.isEmpty ? "default" : id)"
    }

    // MARK: - Storage

    static func records(profileId: String? = nil) -> [WatchProgressRecord] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return recordsLocked(profileId: profileId)
    }

    private static func recordsLocked(profileId: String? = nil) -> [WatchProgressRecord] {
        let key = storageKey(for: profileId)
        if cachedKey == key, let cachedRecords {
            return cachedRecords
        }
        guard let data = storedData(forKey: key) else {
            if profileId == nil || profileId == activeProfileId {
                cachedRecords = []
                cachedKey = key
            }
            return []
        }
        guard let decoded = try? JSONDecoder().decode([WatchProgressRecord].self, from: data) else {
            diskWrites.sync { LargePayloadStore.remove(key: key, directory: storageDirectoryName) }
            if profileId == nil || profileId == activeProfileId {
                cachedRecords = []
                cachedKey = key
            }
            return []
        }
        if profileId == nil || profileId == activeProfileId {
            cachedRecords = decoded
            cachedKey = key
        }
        return decoded
    }

    /// File first, then the preferences key older builds wrote. A legacy payload
    /// is moved across on first read so it stops counting against the tvOS
    /// preferences budget — see ``LargePayloadStore``.
    private static func storedData(forKey key: String) -> Data? {
        diskWrites.sync {
            if let data = LargePayloadStore.read(key: key, directory: storageDirectoryName) {
                return data
            }
            guard let legacy = UserDefaults.standard.data(forKey: key) else { return nil }
            if LargePayloadStore.write(legacy, key: key, directory: storageDirectoryName) {
                UserDefaults.standard.removeObject(forKey: key)
            }
            return legacy
        }
    }

    static func record(forKey key: String, profileId: String? = nil) -> WatchProgressRecord? {
        records(profileId: profileId).first { $0.progressKey == key }
    }

    static func record(contentId: String, season: Int?, episode: Int?, profileId: String? = nil) -> WatchProgressRecord? {
        record(forKey: progressKey(contentId: contentId, season: season, episode: episode), profileId: profileId)
    }

    static func candidateRecord(
        for meta: NuvioMeta,
        season: Int? = nil,
        episode: Int? = nil,
        profileId: String? = nil
    ) -> WatchProgressRecord? {
        let allRecords = records(profileId: profileId)
        let candidates = Set(LastPlaybackStreamStore.candidateKeys(for: meta.id, meta: meta))
        let matchingRecords = allRecords.filter { record in
            let recordCandidates = LastPlaybackStreamStore.candidateKeys(for: record.contentId)
            guard !candidates.isDisjoint(with: recordCandidates) else { return false }
            if meta.isSeries {
                if let season, let episode {
                    return record.season == season && record.episode == episode
                }
                return true
            } else {
                return (record.season == nil || record.season == 0) && (record.episode == nil || record.episode == 0)
            }
        }
        return matchingRecords.max(by: { $0.lastWatchedAt < $1.lastWatchedAt })
    }

    static func candidateRecord(
        contentId: String,
        season: Int? = nil,
        episode: Int? = nil,
        profileId: String? = nil
    ) -> WatchProgressRecord? {
        let allRecords = records(profileId: profileId)
        let candidates = Set(LastPlaybackStreamStore.candidateKeys(for: contentId))
        let matchingRecords = allRecords.filter { record in
            let recordCandidates = LastPlaybackStreamStore.candidateKeys(for: record.contentId)
            guard !candidates.isDisjoint(with: recordCandidates) else { return false }
            if let season, let episode {
                return record.season == season && record.episode == episode
            } else {
                return (record.season == nil || record.season == 0) && (record.episode == nil || record.episode == 0)
            }
        }
        return matchingRecords.max(by: { $0.lastWatchedAt < $1.lastWatchedAt })
    }

    /// Newest row for a title, regardless of which episode it belongs to.
    static func latestRecord(contentId: String, profileId: String? = nil) -> WatchProgressRecord? {
        records(profileId: profileId)
            .filter { $0.contentId == contentId }
            .max { $0.lastWatchedAt < $1.lastWatchedAt }
    }

    @discardableResult
    static func upsert(_ record: WatchProgressRecord, profileId: String? = nil) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        var current = recordsLocked(profileId: profileId).filter { $0.progressKey != record.progressKey }
        current.append(record)
        ledgerLog("[WatchProgressLedger] upsert: key=\(record.progressKey), id=\(record.contentId), S\(record.season.map(String.init) ?? "nil")E\(record.episode.map(String.init) ?? "nil"), pos=\(record.position)/\(record.duration), isPendingPush=\(record.isPendingPush), totalRecords=\(current.count)")
        return persistLocked(current, profileId: profileId)
    }

    @discardableResult
    static func remove(keys: [String], profileId: String? = nil) -> Bool {
        guard !keys.isEmpty else { return true }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let removing = Set(keys)
        let current = recordsLocked(profileId: profileId)
        let remaining = current.filter { !removing.contains($0.progressKey) }
        guard remaining.count != current.count else { return true }
        ledgerLog("[WatchProgressLedger] remove: keys=\(keys), remainingRecords=\(remaining.count)")
        return persistLocked(remaining, profileId: profileId)
    }

    /// Retires every row for a title — used when the user clears a card or the
    /// title is marked watched outright.
    @discardableResult
    static func removeContent(id: String, profileId: String? = nil) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let remaining = recordsLocked(profileId: profileId).filter { $0.contentId != id }
        ledgerLog("[WatchProgressLedger] removeContent: id=\(id), remainingRecords=\(remaining.count)")
        return persistLocked(remaining, profileId: profileId)
    }

    /// Applies a server snapshot without ever discarding a row.
    ///
    /// Rows are merged by `progressKey` and the newer `lastWatchedAt` wins. A
    /// local row awaiting a push only survives while it is genuinely the fresher
    /// of the two — mirroring `shouldPreserveLocalWatchProgressEntry` in the
    /// phone app. Preserving a pending row unconditionally would let stale local
    /// history (a backfill from an older install, say) overwrite progress the
    /// user has since made on their phone.
    @discardableResult
    static func mergeRemote(_ remote: [WatchProgressRecord], profileId: String? = nil) -> Bool {
        guard !remote.isEmpty else { return true }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let mergedResult = Array(merged(remote, into: recordsLocked(profileId: profileId)).values)
        ledgerLog("[WatchProgressLedger] mergeRemote: received \(remote.count) remote records -> total \(mergedResult.count) records")
        return persistLocked(mergedResult, profileId: profileId)
    }

    /// Applies an account snapshot as authoritative, deletions included.
    ///
    /// `sync_pull_watch_progress` returns the profile's entire current state, so
    /// a row removed on another device is expressed only as an *absence* — there
    /// is no delete flag to act on. ``mergeRemote(_:)`` unions and therefore can
    /// never represent that, which left a title deleted on the phone sitting in
    /// Continue Watching on this Apple TV forever.
    ///
    /// Absence only means deletion for rows the server is known to have seen. A
    /// row still awaiting its push, or written while this pull was in flight, is
    /// missing for a reason that is not a deletion and is kept.
    ///
    /// Returns the keys actually dropped so the caller can clear the *rendered*
    /// list too: emptying the ledger makes ``ContinueWatchingBuilder/rebuild``
    /// bail before it replaces the derived rows, which would otherwise strand
    /// the card for the title that was just deleted.
    static func reconcileRemote(
        _ remote: [WatchProgressRecord],
        syncStartedAt: Date,
        profileId: String? = nil
    ) -> (saved: Bool, removedKeys: [String], didChange: Bool) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let current = recordsLocked(profileId: profileId)
        let byKey = merged(remote, into: current)
        let remoteKeys = Set(remote.map(\.progressKey))

        var survivors: [WatchProgressRecord] = []
        var removedKeys: [String] = []
        for record in byKey.values {
            if remoteKeys.contains(record.progressKey)
                || record.isPendingPush
                || record.lastWatchedAt > syncStartedAt {
                survivors.append(record)
            } else {
                removedKeys.append(record.progressKey)
                ledgerLog("[WatchProgressLedger] reconcileRemote: DROPPING record \(record.progressKey) (contentId=\(record.contentId), pos=\(record.position)/\(record.duration)) - not in remoteKeys, isPendingPush=\(record.isPendingPush), lastWatchedAt=\(record.lastWatchedAt) <= syncStartedAt=\(syncStartedAt)")
            }
        }

        ledgerLog("[WatchProgressLedger] reconcileRemote: remote=\(remote.count), local=\(current.count), survivors=\(survivors.count), removed=\(removedKeys.count)")

        // A refresh that did not change the merged ledger (the common case on
        // a background pull of an account that has been quiet) must not
        // re-encode and rewrite the whole 500+ row payload on disk. Compare
        // value-by-value under each key: `survivors` comes from a dictionary
        // so its order is unspecified, while `records()` is in stored file
        // order, and a same-key new row must still persist.
        let currentByKey = Dictionary(
            current.map { ($0.progressKey, $0) },
            uniquingKeysWith: { _, newer in newer }
        )
        let survivorByKey = Dictionary(
            survivors.map { ($0.progressKey, $0) },
            uniquingKeysWith: { _, newer in newer }
        )
        if currentByKey == survivorByKey {
            return (true, removedKeys, false)
        }
        return (persistLocked(survivors, profileId: profileId), removedKeys, true)
    }

    /// Remote rows layered onto local ones by `progressKey`, newer wins. A local
    /// row still awaiting its push outranks an older server copy so a pull that
    /// races a save cannot roll playback backwards.
    private static func merged(
        _ remote: [WatchProgressRecord],
        into current: [WatchProgressRecord]
    ) -> [String: WatchProgressRecord] {
        var byKey: [String: WatchProgressRecord] = [:]
        for record in current {
            byKey[record.progressKey] = record
        }
        for record in remote {
            guard let existing = byKey[record.progressKey] else {
                byKey[record.progressKey] = record
                continue
            }
            if existing.isPendingPush, existing.lastWatchedAt > record.lastWatchedAt {
                continue
            }
            if record.lastWatchedAt >= existing.lastWatchedAt {
                byKey[record.progressKey] = record
            }
        }
        return byKey
    }

    /// Acknowledge only the exact snapshots sent by a completed upload. Compare
    /// and persist under the same lock so a concurrent save stays pending.
    static func markPushed(records pushedRecords: [WatchProgressRecord], profileId: String? = nil) {
        guard !pushedRecords.isEmpty else { return }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let pushedByKey = Dictionary(
            pushedRecords.map { ($0.progressKey, $0) },
            uniquingKeysWith: { _, last in last }
        )
        var changed = false
        let updated = recordsLocked(profileId: profileId).map { current -> WatchProgressRecord in
            guard current.isPendingPush,
                  let pushed = pushedByKey[current.progressKey],
                  current == pushed else { return current }
            changed = true
            var copy = current
            copy.isPendingPush = false
            return copy
        }
        guard changed else { return }
        _ = persistLocked(updated, profileId: profileId)
    }

    /// Clears the pending flag after a push confirms those rows reached the
    /// server, so a later pull is allowed to update them again.
    /// Legacy key-only helper: network acknowledgements must use the records
    /// overload so edits made during an upload cannot be acknowledged by key.
    static func markPushed(keys: [String], profileId: String? = nil) {
        guard !keys.isEmpty else { return }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let pushed = Set(keys)
        var changed = false
        let updated = recordsLocked(profileId: profileId).map { record -> WatchProgressRecord in
            guard pushed.contains(record.progressKey), record.isPendingPush else { return record }
            changed = true
            var copy = record
            copy.isPendingPush = false
            return copy
        }
        guard changed else { return }
        ledgerLog("[WatchProgressLedger] markPushed: cleared isPendingPush for \(keys.count) keys: \(keys)")
        _ = persistLocked(updated, profileId: profileId)
    }

    /// Seeds the ledger from a previously rendered Continue Watching list.
    ///
    /// Builds before the ledger existed kept only the derived list, so an
    /// upgrading user (or one who never signed in to Nuvio Sync) would otherwise
    /// start with no raw rows at all. Runs once per profile — afterwards the
    /// ledger is authoritative and this must not overwrite it.
    static func backfillIfEmpty(from items: [ContinueWatchingItem], profileId: String? = nil) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard !items.isEmpty, recordsLocked(profileId: profileId).isEmpty else { return }
        let seeded = items.compactMap { item -> WatchProgressRecord? in
            // Next Up cards are presentation, not playback; the finished episode
            // that produced them is what belongs in a ledger.
            guard !item.isUpNextEntry else { return nil }
            return WatchProgressRecord(
                progressKey: progressKey(
                    contentId: item.meta.id,
                    season: item.season,
                    episode: item.episode
                ),
                contentId: item.meta.id,
                contentType: item.meta.isSeries ? "series" : "movie",
                videoId: videoId(
                    contentId: item.meta.id,
                    season: item.season,
                    episode: item.episode
                ),
                season: item.season,
                episode: item.episode,
                position: item.position,
                duration: item.duration,
                lastWatchedAt: item.lastWatchedAt,
                // Not known to be on the server yet; a push will settle it.
                isPendingPush: true
            )
        }
        guard !seeded.isEmpty else { return }
        _ = persist(seeded)
    }

    /// One-time recovery for movie progress the backend silently discarded.
    ///
    /// Movies were pushed with explicit null `season`/`episode`, which the RPC
    /// rejected while accepting the episode rows sent alongside them. The push
    /// cleared each row's pending flag on HTTP success regardless, so those rows
    /// are marked synced and would never be retried — a corrected payload alone
    /// leaves every movie already watched on this device stranded.
    ///
    /// Scoped to movies deliberately. Re-flagging everything would also re-upload
    /// rows another device legitimately deleted, and progress has no tombstones
    /// to tell "the server dropped it" from "someone removed it". Episode rows
    /// demonstrably synced, so they are left alone.
    static func repushMoviesOnceIfNeeded() {
        let flagKey = repushFlagKey(for: activeProfileId)
        guard !UserDefaults.standard.bool(forKey: flagKey) else { return }

        let current = records()
        // Nothing loaded yet — this runs during profile activation, which can
        // land before the ledger is populated. Consuming the flag here would
        // spend the one recovery on an empty store and strand the rows that
        // arrive moments later.
        guard !current.isEmpty else { return }

        var changed = false
        let updated = current.map { record -> WatchProgressRecord in
            guard !record.isEpisode, !record.isPendingPush else { return record }
            changed = true
            var copy = record
            copy.isPendingPush = true
            return copy
        }
        if changed {
            guard persist(updated) else { return }
        }
        UserDefaults.standard.set(true, forKey: flagKey)
    }

    /// Scoped counterpart to ``eraseAllProfiles()`` — see
    /// ``WatchedStore/eraseProfile(_:)``.
    static func eraseProfile(_ profileId: String) {
        let key = profileId.isEmpty ? baseKey : "\(baseKey).\(profileId)"
        UserDefaults.standard.removeObject(forKey: key)
        diskWrites.sync { LargePayloadStore.remove(key: key, directory: storageDirectoryName) }
        // The one-shot repush flag is part of this profile's state, and
        // ``eraseAllProfiles()`` clears it by prefix. Leaving it behind means a
        // profile erased and rebuilt has already spent its recovery — which for
        // a test suite silently disables what the next run is asserting.
        UserDefaults.standard.removeObject(forKey: repushFlagKey(for: profileId))
        LargePayloadStore.remove(
            key: fixtureCleanupArchiveStorageKey(profileId: profileId),
            directory: fixtureCleanupArchiveDirectoryName
        )
        invalidateCache()
        postChangedNotification()
    }

    static func eraseAllProfiles() {
        let defaults = UserDefaults.standard
        defaults.dictionaryRepresentation().keys
            .filter {
                $0.hasPrefix(baseKey)
                    || $0.hasPrefix(movieRepushFlagKey)
            }
            .forEach { defaults.removeObject(forKey: $0) }
        diskWrites.sync { LargePayloadStore.removeDirectory(storageDirectoryName) }
        LargePayloadStore.removeDirectory(fixtureCleanupArchiveDirectoryName)
        invalidateCache()
        postChangedNotification()
    }

    @discardableResult
    private static func persist(_ records: [WatchProgressRecord], profileId: String? = nil) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return persistLocked(records, profileId: profileId)
    }

    @discardableResult
    private static func persistLocked(_ records: [WatchProgressRecord], profileId: String? = nil) -> Bool {
        // Keep the newest rows when trimming; the oldest are the least likely to
        // be needed for either Continue Watching or a resume lookup.
        let trimmed = Array(
            records
                .sorted { $0.lastWatchedAt > $1.lastWatchedAt }
                .prefix(maxRecords)
        )
        let key = storageKey(for: profileId)
        if ProgressAnnouncements.areHeld {
            // The player's periodic save: up to `maxRecords` rows, encoded and written off the
            // main thread. The queue is serial, so the writes land in the order they were made.
            if profileId == nil || profileId == activeProfileId {
                cachedRecords = trimmed
                cachedKey = key
            }
            let directory = storageDirectoryName
            diskWrites.async {
                guard let data = try? JSONEncoder().encode(trimmed) else { return }
                _ = LargePayloadStore.write(data, key: key, directory: directory)
            }
            postChangedNotification()
            return true
        }
        guard let data = try? JSONEncoder().encode(trimmed) else { return false }
        let directory = storageDirectoryName
        guard diskWrites.sync(execute: { LargePayloadStore.write(data, key: key, directory: directory) }) else {
            // No preferences fallback: the ledger shares its budget with every
            // other key in the plist, and an oversized write aborts the process.
            // Callers treat `false` as "not persisted" and keep the row pending.
            return false
        }
        // Left behind by a build that stored the ledger in preferences.
        if UserDefaults.standard.object(forKey: key) != nil {
            UserDefaults.standard.removeObject(forKey: key)
        }
        if profileId == nil || profileId == activeProfileId {
            cachedRecords = trimmed
            cachedKey = key
        }
        postChangedNotification()
        return true
    }

    // MARK: - Rules
    //
    // These mirror `WatchingPolicies.kt` / `SeriesContinuity.kt` in the phone
    // app so both platforms agree on what is still "in progress".

    static func isSeriesType(_ type: String) -> Bool {
        NuvioMeta.isSeriesType(type)
    }

    static func progressKey(contentId: String, season: Int?, episode: Int?) -> String {
        guard let season, let episode else { return contentId }
        return "\(contentId)_s\(season)e\(episode)"
    }

    static func videoId(contentId: String, season: Int?, episode: Int?) -> String {
        guard let season, let episode else { return contentId }
        return "\(contentId):\(season):\(episode)"
    }

    /// An unknown runtime is never "complete" — the phone treats those rows as
    /// resumable, and treating them as finished here is what silently removed
    /// synced movies from this device.
    static func isComplete(_ record: WatchProgressRecord) -> Bool {
        guard record.duration > 0 else { return false }
        return (record.position / record.duration) >= completionFraction
    }

    static func hasStarted(_ record: WatchProgressRecord) -> Bool {
        record.position > 0
    }

    /// Rows that should appear as real resume progress, newest first and at most
    /// one per series. Mirrors `continueWatchingProgressEntries`.
    static func continueWatchingCandidates() -> [WatchProgressRecord] {
        let allRecords = records()
        // Pick the latest raw episode for each series before filtering out
        // completions and watched rows. Otherwise a newer completed episode
        // can expose an older partial episode as if it were still the resume
        // point. A later playback save for an earlier episode still wins here,
        // which preserves intentional rewatches.
        var seenSeries: Set<String> = []
        let latestEpisodeBySeries = allRecords
            .filter(\.isEpisode)
            .sorted { $0.lastWatchedAt > $1.lastWatchedAt }
            .filter { seenSeries.insert($0.contentId).inserted }
        let latestEpisodeKeys = Set(latestEpisodeBySeries.map(\.progressKey))
        // One snapshot for all records: getting it looks up every connected service.
        let watched = WatchedStore.currentSnapshot()
        let inProgress = allRecords.filter { record in
            guard !record.isEpisode || latestEpisodeKeys.contains(record.progressKey) else {
                return false
            }
            guard hasStarted(record) else {
                ledgerLog("[WatchProgressLedger] continueWatchingCandidates: rejected \(record.progressKey) - hasStarted=false (pos=\(record.position))")
                return false
            }
            guard !isComplete(record) else {
                ledgerLog("[WatchProgressLedger] continueWatchingCandidates: rejected \(record.progressKey) - isComplete=true (pos=\(record.position)/\(record.duration))")
                return false
            }
            // An episode or movie already marked watched in WatchedStore has been completed
            // and should not be offered as an in-progress resume row.
            if record.isEpisode, let season = record.season, let episode = record.episode {
                if let watchedAt = watched.watchedAt(metaId: record.contentId, season: season, episode: episode),
                   watchedAt >= record.lastWatchedAt {
                    ledgerLog("[WatchProgressLedger] continueWatchingCandidates: rejected episode \(record.progressKey) - already in WatchedStore")
                    return false
                }
            } else if !record.isEpisode {
                if let watchedAt = watched.watchedAt(metaId: record.contentId),
                   watchedAt >= record.lastWatchedAt {
                    ledgerLog("[WatchProgressLedger] continueWatchingCandidates: rejected movie \(record.progressKey) - already in WatchedStore")
                    return false
                }
            }
            return true
        }
        let episodes = inProgress.filter(\.isEpisode)
        let others = inProgress.filter { !$0.isEpisode }

        let result = (others + episodes).sorted { $0.lastWatchedAt > $1.lastWatchedAt }
        ledgerLog("[WatchProgressLedger] continueWatchingCandidates: from \(allRecords.count) ledger records -> \(result.count) candidates: \(result.map(\.progressKey))")
        return result
    }

    /// Finished episodes that should seed a "Next Up" suggestion, newest first
    /// and at most one per series. Mirrors `buildHomeNextUpSeedCandidates`.
    static func upNextSeeds(
        preferFurthestEpisode: Bool = UpNextEpisodeSelectionPolicy.prefersFurthestEpisode
    ) -> [WatchProgressRecord] {
        let watched = WatchedStore.currentSnapshot()
        let completedEpisodes = records()
            .filter { $0.isEpisode && $0.isSeries && ($0.season ?? 0) > 0 }
            .filter { record in
                if isComplete(record) { return true }
                if let season = record.season, let episode = record.episode,
                   let watchedAt = watched.watchedAt(
                       metaId: record.contentId,
                       season: season,
                       episode: episode
                   ),
                   watchedAt >= record.lastWatchedAt {
                    return true
                }
                return false
            }

        var selectedBySeries: [String: WatchProgressRecord] = [:]
        for candidate in completedEpisodes {
            guard let current = selectedBySeries[candidate.contentId] else {
                selectedBySeries[candidate.contentId] = candidate
                continue
            }
            if UpNextEpisodeSelectionPolicy.prefers(
                candidateSeason: candidate.season ?? 0,
                candidateEpisode: candidate.episode ?? 0,
                candidateWatchedAt: candidate.lastWatchedAt,
                over: current.season ?? 0,
                currentEpisode: current.episode ?? 0,
                currentWatchedAt: current.lastWatchedAt,
                preferFurthestEpisode: preferFurthestEpisode
            ) {
                selectedBySeries[candidate.contentId] = candidate
            }
        }
        let result = selectedBySeries.values.sorted { $0.lastWatchedAt > $1.lastWatchedAt }
        ledgerLog("[WatchProgressLedger] upNextSeeds: found \(result.count) seeds: \(result.map(\.progressKey))")
        return result
    }
}

/// Holds back the progress change notifications while the player saves its position.
///
/// While a title plays, the player saves its position every 10 seconds, so a crash or a power cut
/// loses little. Nothing anyone looks at changes then: Home, Details and the Calendar are under
/// the player. Announced, each of these saves woke them all on the main thread, where they
/// rescanned the ledger and the watched history; the ledger itself was encoded and written there
/// too. On an Apple TV that held the main thread for 0.1 to 0.2 s every 10 seconds, and the libass
/// subtitles, which reach the screen through it, stood still for that long.
///
/// Inside `holding` (or between `beginHolding` and `endHolding`), the ledger is written off the main thread and its change notification, and
/// Continue Watching's, are owed instead of posted. `releaseOwed` posts each once. The player calls
/// it after any save of its own (pausing, stopping, leaving, backgrounding, the end of a title),
/// and those save anyway. The Top Shelf's Continue Watching feed is owed in the same way,
/// for five minutes at most.
enum ProgressAnnouncements {
    /// Main thread only, both.
    private static var heldDepth = 0
    private static var owed: [Notification.Name] = []

    static func holding<T>(_ body: () -> T) -> T {
        beginHolding()
        defer { endHolding() }
        return body()
    }

    /// `holding`, for a stretch of code with no early exit; each call is paired with `endHolding`.
    static func beginHolding() {
        dispatchPrecondition(condition: .onQueue(.main))
        heldDepth += 1
    }

    static func endHolding() {
        dispatchPrecondition(condition: .onQueue(.main))
        heldDepth = max(0, heldDepth - 1)
    }

    /// Whether a change made now, on this thread, goes unannounced.
    static var areHeld: Bool {
        Thread.isMainThread && heldDepth > 0
    }

    /// True when `name` is not to be posted now, and it is then owed.
    static func holds(_ name: Notification.Name) -> Bool {
        guard areHeld else { return false }
        if !owed.contains(name) { owed.append(name) }
        return true
    }

    /// Posts what `holding` kept back, each once.
    static func releaseOwed() {
        dispatchPrecondition(condition: .onQueue(.main))
        ContinueWatchingStore.writeOwedTopShelfFeed()
        guard heldDepth == 0, !owed.isEmpty else { return }
        let names = owed
        owed.removeAll()
        for name in names {
            NotificationCenter.default.post(name: name, object: nil)
        }
    }
}
