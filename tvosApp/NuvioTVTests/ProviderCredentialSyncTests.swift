import XCTest
@testable import NuvioTV

final class ProviderCredentialSyncTests: XCTestCase {
    private var store: UserDefaults!
    private var suiteName: String!
    private var profileScope: String!
    private var keychain: MemoryProviderCredentialKeychain!
    private var profileIDs: [String] = []

    override func setUp() {
        super.setUp()
        suiteName = "ProviderCredentialSyncTests.\(UUID().uuidString)"
        store = UserDefaults(suiteName: suiteName)
        profileScope = "ProviderCredentialSyncTests.\(UUID().uuidString)"
        keychain = MemoryProviderCredentialKeychain()
    }

    override func tearDown() {
        store.removePersistentDomain(forName: suiteName)
        for profileID in (profileIDs + [profileScope]).compactMap({ $0 }) {
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
            TraktKeychainStorage.shared.setClientID(nil, for: profileID)
            TraktKeychainStorage.shared.setClientSecret(nil, for: profileID)
            TraktKeychainStorage.shared.setRedirectURI(nil, for: profileID)
            for key in ProviderCredentialStore.keys {
                let account = "\(profileID):\(key)"
                _ = SystemProviderCredentialKeychain.shared.delete(
                    service: ProviderCredentialStore.service,
                    account: account
                )
                UserDefaults.standard.removeObject(forKey: "nuvio.tv.security.providerCredentialDeletionPending.\(account)")
                UserDefaults.standard.removeObject(forKey: "nuvio.tv.security.providerCredentialExplicitlyCleared.\(account)")
            }
        }
        store = nil
        profileScope = nil
        keychain = nil
        super.tearDown()
    }

    private func row(_ provider: String, _ credential: [String: Any]) -> [String: Any] {
        ["provider": provider, "credential_json": credential, "updated_at": "2026-11-21T20:00:00Z"]
    }

    private func credential(_ key: String) -> String? {
        ProviderCredentialStore.string(
            forKey: key,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        )
    }

    private func apply(_ rows: [[String: Any]]) -> [ProviderCredentialSync.Provider] {
        ProviderCredentialSync.apply(
            rows: rows,
            to: store,
            profileScope: profileScope,
            keychain: keychain
        )
    }

    func testPullAppliesNonEmptyKeysTrimmedToKeychain() {
        let rows = [row("mdblist", ["api_key": "  mdb-key \n"]), row("TMDB", ["api_key": "tmdb-key"])]
        let changed = apply(rows)

        XCTAssertEqual(Set(changed), [.mdblist, .tmdb])
        XCTAssertEqual(credential(SettingsKey.mdbListApiKey), "mdb-key")
        XCTAssertEqual(credential(SettingsKey.tmdbApiKey), "tmdb-key")
        XCTAssertNil(store.object(forKey: SettingsKey.mdbListApiKey))
        XCTAssertNil(store.object(forKey: SettingsKey.tmdbApiKey))
    }

    func testPullNeverClearsALocalKey() {
        store.set("local-tmdb", forKey: SettingsKey.tmdbApiKey)
        store.set("local-mdb", forKey: SettingsKey.mdbListApiKey)
        let rows = [row("tmdb", ["api_key": ""]), row("mdblist", [:])]

        XCTAssertTrue(apply(rows).isEmpty)
        XCTAssertEqual(credential(SettingsKey.tmdbApiKey), "local-tmdb")
        XCTAssertEqual(credential(SettingsKey.mdbListApiKey), "local-mdb")
    }

    func testPullIgnoresOtherProvidersAndReportsNoChangeForSameKey() {
        XCTAssertTrue(ProviderCredentialStore.set(
            "same",
            forKey: SettingsKey.mdbListApiKey,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ))
        let rows = [row("mdblist", ["api_key": "same"]), row("introdb", ["api_key": "x"]), row("animeskip", ["client_id": "y"])]

        XCTAssertTrue(apply(rows).isEmpty)
        XCTAssertNil(credential(SettingsKey.tmdbApiKey))
    }

    func testPushKeepsOtherRowsAndReplacesOnlyTheProvider() {
        let rows = [
            row("debrid:torbox", ["api_key": "tb"]),
            row("mdblist", ["api_key": "old"]),
            row("animeskip", ["client_id": "as"])
        ]
        let pushed = ProviderCredentialSync.pushRows(merging: .mdblist, value: "new", into: rows)
        XCTAssertEqual(pushed.count, 3)
        XCTAssertEqual(pushed.compactMap { $0["provider"] as? String }, ["debrid:torbox", "mdblist", "animeskip"])
        XCTAssertEqual((pushed[0]["credential_json"] as? [String: String])?["api_key"], "tb")
        XCTAssertEqual((pushed[1]["credential_json"] as? [String: String])?["api_key"], "new")
        XCTAssertEqual((pushed[2]["credential_json"] as? [String: String])?["client_id"], "as")
        XCTAssertNil(pushed[0]["updated_at"], "only provider and credential_json are sent")
    }

    func testPushAddsTheProviderWhenTheAccountHasNoRow() {
        let pushed = ProviderCredentialSync.pushRows(merging: .tmdb, value: "k", into: [row("mdblist", ["api_key": "m"])])
        XCTAssertEqual(pushed.compactMap { $0["provider"] as? String }, ["mdblist", "tmdb"])
        XCTAssertEqual((pushed[1]["credential_json"] as? [String: String])?["api_key"], "k")
    }

    func testDebridKeyFillsAnEmptySlotAndSelectsTheService() {
        let changed = apply([row("debrid:torbox", ["api_key": "tb-key"])])
        XCTAssertEqual(changed, [.torbox])
        XCTAssertEqual(credential(SettingsKey.torboxAccessToken), "tb-key")
        XCTAssertEqual(store.string(forKey: SettingsKey.debridProvider), DebridProviderKind.torbox.rawValue)
        XCTAssertEqual(credential(SettingsKey.debridApiKey), "tb-key")
        XCTAssertNil(store.object(forKey: SettingsKey.debridApiKey))
    }

    func testDebridKeyNeverReplacesThisAppleTVsToken() {
        store.set("device-token", forKey: SettingsKey.realDebridAccessToken)
        store.set(DebridProviderKind.realDebrid.rawValue, forKey: SettingsKey.debridProvider)

        let changed = apply([row("debrid:realdebrid", ["api_key": "account-key"])])
        XCTAssertTrue(changed.isEmpty)
        XCTAssertEqual(credential(SettingsKey.realDebridAccessToken), "device-token")
    }

    func testDebridKeyKeepsAnExistingServiceChoice() {
        store.set(DebridProviderKind.realDebrid.rawValue, forKey: SettingsKey.debridProvider)
        store.set("rd", forKey: SettingsKey.realDebridAccessToken)

        _ = apply([row("debrid:premiumize", ["api_key": "pm"])])
        XCTAssertEqual(credential(SettingsKey.premiumizeAccessToken), "pm")
        XCTAssertEqual(store.string(forKey: SettingsKey.debridProvider), DebridProviderKind.realDebrid.rawValue)
    }

    func testDebridKeysAreNeverPushed() {
        XCTAssertFalse(ProviderCredentialSync.Provider.torbox.isPushed)
        XCTAssertFalse(ProviderCredentialSync.Provider.realDebrid.isPushed)
        XCTAssertTrue(ProviderCredentialSync.Provider.mdblist.isPushed)
        XCTAssertTrue(ProviderCredentialSync.Provider.traktClientID.isPushed)
        XCTAssertTrue(ProviderCredentialSync.Provider.traktClientSecret.isPushed)
        XCTAssertTrue(ProviderCredentialSync.Provider.traktRedirectURI.isPushed)
        XCTAssertTrue(ProviderCredentialSync.Provider.simklClientID.isPushed)
    }

    func testPullAppliesTraktAndSimklCredentialsTrimmedWhileKeepingThemDeviceLocal() {
        let rows = [
            row("TRAKT", [
                "client_id": "  trakt-id \n",
                "client_secret": "  trakt-secret ",
                "redirect_uri": "  \(TraktConfig.defaultRedirectURI)  "
            ]),
            row("simkl", ["client_id": "  simkl-id\t"])
        ]

        let changed = apply(rows)

        XCTAssertEqual(Set(changed), [.traktClientID, .traktClientSecret, .traktRedirectURI, .simklClientID])
        XCTAssertEqual(store.string(forKey: SettingsKey.traktClientID), "trakt-id")
        XCTAssertEqual(store.string(forKey: SettingsKey.traktClientSecret), "trakt-secret")
        XCTAssertEqual(store.string(forKey: SettingsKey.traktRedirectURI), TraktConfig.defaultRedirectURI)
        XCTAssertEqual(store.string(forKey: SettingsKey.simklClientID), "simkl-id")
        XCTAssertNil(keychain.value(for: SettingsKey.traktClientID, profileScope: profileScope))
        XCTAssertNil(keychain.value(for: SettingsKey.simklClientID, profileScope: profileScope))
        XCTAssertTrue(SettingsKey.deviceLocal.contains(SettingsKey.traktClientID))
        XCTAssertTrue(SettingsKey.deviceLocal.contains(SettingsKey.traktClientSecret))
        XCTAssertTrue(SettingsKey.deviceLocal.contains(SettingsKey.traktRedirectURI))
        XCTAssertTrue(SettingsKey.deviceLocal.contains(SettingsKey.simklClientID))
    }

    func testPullNeverClearsLocalTraktOrSimklCredentials() {
        store.set("local-trakt-id", forKey: SettingsKey.traktClientID)
        store.set("local-trakt-secret", forKey: SettingsKey.traktClientSecret)
        store.set(TraktConfig.legacyRedirectURI, forKey: SettingsKey.traktRedirectURI)
        store.set("local-simkl-id", forKey: SettingsKey.simklClientID)
        let rows = [
            row("trakt", ["client_id": "   ", "client_secret": "", "redirect_uri": ""]),
            row("simkl", [:])
        ]

        XCTAssertTrue(apply(rows).isEmpty)
        XCTAssertEqual(store.string(forKey: SettingsKey.traktClientID), "local-trakt-id")
        XCTAssertEqual(store.string(forKey: SettingsKey.traktClientSecret), "local-trakt-secret")
        XCTAssertEqual(store.string(forKey: SettingsKey.traktRedirectURI), TraktConfig.legacyRedirectURI)
        XCTAssertEqual(store.string(forKey: SettingsKey.simklClientID), "local-simkl-id")
    }

    func testLocalValueDoesNotInferUnsetTraktRedirectURI() {
        store.set("pkce-id", forKey: SettingsKey.traktClientID)
        XCTAssertEqual(
            ProviderCredentialSync.localValue(for: .traktClientID, in: store, profileScope: profileScope, keychain: keychain),
            "pkce-id"
        )
        XCTAssertEqual(
            ProviderCredentialSync.localValue(for: .traktRedirectURI, in: store, profileScope: profileScope, keychain: keychain),
            ""
        )
    }

    func testPushMergesTraktFieldWithoutDroppingSiblingFieldsOrOtherRows() {
        let rows = [
            row("mdblist", ["api_key": "mdb"]),
            row("TRAKT", [
                "client_id": "existing-id",
                "redirect_uri": TraktConfig.defaultRedirectURI,
                "access_token": "kept-token"
            ]),
            row("animeskip", ["client_id": "as"])
        ]

        let pushed = ProviderCredentialSync.pushRows(merging: .traktClientSecret, value: "new-secret", into: rows)

        XCTAssertEqual(pushed.compactMap { $0["provider"] as? String }, ["mdblist", "trakt", "animeskip"])
        let trakt = pushed[1]["credential_json"] as? [String: String]
        XCTAssertEqual(trakt?["client_id"], "existing-id")
        XCTAssertEqual(trakt?["client_secret"], "new-secret")
        XCTAssertEqual(trakt?["redirect_uri"], TraktConfig.defaultRedirectURI)
        XCTAssertEqual(trakt?["access_token"], "kept-token")
        XCTAssertEqual((pushed[0]["credential_json"] as? [String: String])?["api_key"], "mdb")
        XCTAssertEqual((pushed[2]["credential_json"] as? [String: String])?["client_id"], "as")
    }

    func testPushBatchMergesMultipleTraktFieldsAndAddsSimklRow() {
        let pushed = ProviderCredentialSync.pushRows(
            merging: [
                .traktClientID: "new-trakt-id",
                .traktRedirectURI: TraktConfig.defaultRedirectURI,
                .simklClientID: "new-simkl-id"
            ],
            into: [row("tmdb", ["api_key": "t"])]
        )

        XCTAssertEqual(pushed.compactMap { $0["provider"] as? String }, ["tmdb", "simkl", "trakt"])
        XCTAssertEqual((pushed[1]["credential_json"] as? [String: String])?["client_id"], "new-simkl-id")
        let trakt = pushed[2]["credential_json"] as? [String: String]
        XCTAssertEqual(trakt?["client_id"], "new-trakt-id")
        XCTAssertEqual(trakt?["redirect_uri"], TraktConfig.defaultRedirectURI)
        XCTAssertNil(trakt?["client_secret"])
    }

    func testTraktAndSimklStayExcludedFromGenericSyncAndNewProfiles() {
        let keys = [
            SettingsKey.traktClientID,
            SettingsKey.traktClientSecret,
            SettingsKey.traktRedirectURI,
            SettingsKey.simklClientID
        ]
        let profileID = "tracker-credential-sync-\(UUID().uuidString)"
        profileIDs.append(profileID)
        let profileDefaults = ProfileSettings.store(for: profileID)
        for key in keys {
            profileDefaults.set("local-\(key)", forKey: key)
            store.set("source-\(key)", forKey: key)
        }

        let client = NuvioAPIClient()
        let exported = client.exportSettings(localProfileId: profileID)
        let remote = Dictionary(uniqueKeysWithValues: keys.map {
            ($0, ["type": "string", "value": "remote-\($0)"] as [String: Any])
        })
        client.importSettings(remote, localProfileId: profileID)
        for key in keys {
            XCTAssertNil(exported[key])
            XCTAssertEqual(profileDefaults.string(forKey: key), "local-\(key)")
        }

        let seededID = "tracker-credential-seed-\(UUID().uuidString)"
        profileIDs.append(seededID)
        ProfileSettings.seedNewProfile(seededID, copyingFrom: store)
        let destination = ProfileSettings.store(for: seededID)
        for key in keys {
            XCTAssertNil(destination.object(forKey: key))
        }
    }

    func testPullWithSystemKeychainPersistsTraktCredentialsToTraktKeychain() throws {
        guard TraktKeychainStorage.shared.setClientID("keychain-seed", for: profileScope) else {
            throw XCTSkip("The test host cannot seed durable Trakt Keychain credentials.")
        }
        TraktKeychainStorage.shared.setClientID(nil, for: profileScope)

        store.set(profileScope, forKey: "nuvio.tv.profile.settings.profileID")
        let changed = ProviderCredentialSync.apply(
            rows: [
                row("trakt", [
                    "client_id": "kc-trakt-id",
                    "client_secret": "kc-trakt-secret",
                    "redirect_uri": TraktConfig.defaultRedirectURI
                ])
            ],
            to: store,
            profileScope: profileScope
        )

        XCTAssertEqual(Set(changed), [.traktClientID, .traktClientSecret, .traktRedirectURI])
        XCTAssertEqual(TraktKeychainStorage.shared.clientID(for: profileScope), "kc-trakt-id")
        XCTAssertEqual(TraktKeychainStorage.shared.clientSecret(for: profileScope), "kc-trakt-secret")
        XCTAssertEqual(TraktKeychainStorage.shared.redirectURI(for: profileScope), TraktConfig.defaultRedirectURI)

        // Removing the defaults mirror still resolves the durable Keychain value via localValue.
        store.removeObject(forKey: SettingsKey.traktClientID)
        store.removeObject(forKey: SettingsKey.traktClientSecret)
        store.removeObject(forKey: SettingsKey.traktRedirectURI)
        XCTAssertEqual(ProviderCredentialSync.localValue(for: .traktClientID, in: store, profileScope: profileScope), "kc-trakt-id")
        XCTAssertEqual(ProviderCredentialSync.localValue(for: .traktClientSecret, in: store, profileScope: profileScope), "kc-trakt-secret")
        XCTAssertEqual(ProviderCredentialSync.localValue(for: .traktRedirectURI, in: store, profileScope: profileScope), TraktConfig.defaultRedirectURI)
    }

    func testLegacyCredentialMigratesAndRemovesMirrorAfterKeychainWrite() {
        store.set("legacy-tmdb", forKey: SettingsKey.tmdbApiKey)

        XCTAssertEqual(credential(SettingsKey.tmdbApiKey), "legacy-tmdb")
        XCTAssertEqual(keychain.value(for: SettingsKey.tmdbApiKey, profileScope: profileScope), "legacy-tmdb")
        XCTAssertNil(store.object(forKey: SettingsKey.tmdbApiKey))
    }

    func testExistingKeychainCredentialWinsOverLegacyMirror() {
        keychain.put("secure-tmdb", for: SettingsKey.tmdbApiKey, profileScope: profileScope)
        store.set("stale-mirror", forKey: SettingsKey.tmdbApiKey)

        XCTAssertEqual(credential(SettingsKey.tmdbApiKey), "secure-tmdb")
        XCTAssertNil(store.object(forKey: SettingsKey.tmdbApiKey))
    }

    func testFailedMigrationKeepsLegacyCredentialReadable() {
        store.set("legacy-mdb", forKey: SettingsKey.mdbListApiKey)
        keychain.failWrites = true

        XCTAssertEqual(credential(SettingsKey.mdbListApiKey), "legacy-mdb")
        XCTAssertEqual(store.string(forKey: SettingsKey.mdbListApiKey), "legacy-mdb")
        XCTAssertNil(keychain.value(for: SettingsKey.mdbListApiKey, profileScope: profileScope))
    }

    func testFailedUpdateKeepsPreviousDurableCredential() {
        keychain.put("previous", for: SettingsKey.tmdbApiKey, profileScope: profileScope)
        keychain.failWrites = true

        XCTAssertFalse(ProviderCredentialStore.set(
            "replacement",
            forKey: SettingsKey.tmdbApiKey,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ))
        XCTAssertEqual(credential(SettingsKey.tmdbApiKey), "previous")
        XCTAssertNil(store.object(forKey: SettingsKey.tmdbApiKey))
    }

    func testNewCredentialWritesOnlyToKeychain() {
        XCTAssertTrue(ProviderCredentialStore.set(
            "new-seekr-key",
            forKey: SettingsKey.seekrApiKey,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ))

        XCTAssertNil(store.object(forKey: SettingsKey.seekrApiKey))
        XCTAssertEqual(credential(SettingsKey.seekrApiKey), "new-seekr-key")
    }

    func testCredentialValuesAreSeparatedByProfileScope() {
        XCTAssertTrue(ProviderCredentialStore.set(
            "profile-one",
            forKey: SettingsKey.tmdbApiKey,
            in: store,
            profileScope: "profile-one",
            keychain: keychain
        ))
        XCTAssertTrue(ProviderCredentialStore.set(
            "profile-two",
            forKey: SettingsKey.tmdbApiKey,
            in: store,
            profileScope: "profile-two",
            keychain: keychain
        ))

        XCTAssertEqual(ProviderCredentialStore.string(forKey: SettingsKey.tmdbApiKey, in: store, profileScope: "profile-one", keychain: keychain), "profile-one")
        XCTAssertEqual(ProviderCredentialStore.string(forKey: SettingsKey.tmdbApiKey, in: store, profileScope: "profile-two", keychain: keychain), "profile-two")
    }

    func testLegacyFeatureDoesNotOverwriteExistingOrUnreadableCredential() {
        keychain.put("current", for: SettingsKey.tmdbApiKey, profileScope: profileScope)
        XCTAssertFalse(ProviderCredentialStore.adoptLegacyValueIfMissing(
            "old-feature-value",
            forKey: SettingsKey.tmdbApiKey,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ))
        XCTAssertEqual(credential(SettingsKey.tmdbApiKey), "current")

        keychain.failReads = true
        XCTAssertFalse(ProviderCredentialStore.adoptLegacyValueIfMissing(
            "remote-value",
            forKey: SettingsKey.tmdbApiKey,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ))
        XCTAssertEqual(keychain.value(for: SettingsKey.tmdbApiKey, profileScope: profileScope), "current")
    }

    func testLegacyFeatureCredentialIsAdoptedOnlyForAnEmptyProfile() {
        XCTAssertTrue(ProviderCredentialStore.adoptLegacyValueIfMissing(
            "old-feature-value",
            forKey: SettingsKey.tmdbApiKey,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ))

        XCTAssertEqual(credential(SettingsKey.tmdbApiKey), "old-feature-value")
        XCTAssertNil(store.object(forKey: SettingsKey.tmdbApiKey))
    }

    func testKeychainReadFailureDoesNotApplyRemoteCredential() {
        keychain.failReads = true

        XCTAssertTrue(apply([row("tmdb", ["api_key": "account-key"])]).isEmpty)
        XCTAssertNil(keychain.value(for: SettingsKey.tmdbApiKey, profileScope: profileScope))
        XCTAssertNil(store.object(forKey: SettingsKey.tmdbApiKey))
    }

    func testExplicitClearBlocksStaleLegacyFeatureCredential() {
        XCTAssertTrue(ProviderCredentialStore.set(
            nil,
            forKey: SettingsKey.tmdbApiKey,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ))

        XCTAssertFalse(ProviderCredentialStore.adoptLegacyValueIfMissing(
            "stale-feature-value",
            forKey: SettingsKey.tmdbApiKey,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ))
        XCTAssertNil(credential(SettingsKey.tmdbApiKey))
    }

    func testProviderCredentialRPCStillAppliesAfterLocalClear() {
        XCTAssertTrue(ProviderCredentialStore.set(
            nil,
            forKey: SettingsKey.tmdbApiKey,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ))

        XCTAssertEqual(apply([row("tmdb", ["api_key": "account-key"])]), [.tmdb])
        XCTAssertEqual(credential(SettingsKey.tmdbApiKey), "account-key")
    }

    func testGenericNuvioSettingsExportAndImportExcludeCredentials() {
        let profileID = "provider-credential-generic-sync-\(UUID().uuidString)"
        profileIDs.append(profileID)
        let profileDefaults = ProfileSettings.store(for: profileID)
        for key in ProviderCredentialStore.keys {
            profileDefaults.set("local-\(key)", forKey: key)
        }

        let client = NuvioAPIClient()
        let exported = client.exportSettings(localProfileId: profileID)
        let remote = Dictionary(uniqueKeysWithValues: ProviderCredentialStore.keys.map {
            ($0, ["type": "string", "value": "remote-\($0)"] as [String: Any])
        })
        client.importSettings(remote, localProfileId: profileID)

        for key in ProviderCredentialStore.keys {
            XCTAssertNil(exported[key])
            XCTAssertEqual(profileDefaults.string(forKey: key), "local-\(key)")
        }
    }

    func testNewProfileDoesNotCopyProviderCredentials() {
        let profileID = "provider-credential-seed-\(UUID().uuidString)"
        profileIDs.append(profileID)
        for key in ProviderCredentialStore.keys {
            store.set("source-\(key)", forKey: key)
        }

        ProfileSettings.seedNewProfile(profileID, copyingFrom: store)
        let destination = ProfileSettings.store(for: profileID)

        for key in ProviderCredentialStore.keys {
            XCTAssertNil(destination.object(forKey: key), "\(key) must not cross profile boundaries")
        }
    }

    func testMissingCredentialIsNegativeCachedWithoutCachingTransientFailures() {
        XCTAssertNil(credential(SettingsKey.mdbListApiKey))
        XCTAssertEqual(keychain.readCount, 1)

        // Repeated reads on an unconfigured key avoid extra Keychain IPC.
        XCTAssertNil(credential(SettingsKey.mdbListApiKey))
        XCTAssertEqual(keychain.readCount, 1)

        // Writing a credential clears the negative cache.
        XCTAssertTrue(ProviderCredentialStore.set(
            "mdb-live-key",
            forKey: SettingsKey.mdbListApiKey,
            in: store,
            profileScope: profileScope,
            keychain: keychain
        ))
        XCTAssertEqual(credential(SettingsKey.mdbListApiKey), "mdb-live-key")

        // A transient Keychain read failure must never be negative-cached.
        keychain.failReads = true
        XCTAssertNil(credential(SettingsKey.tmdbApiKey))
        let readsAfterFailure = keychain.readCount
        keychain.failReads = false
        keychain.put("recovered-tmdb", for: SettingsKey.tmdbApiKey, profileScope: profileScope)
        XCTAssertEqual(credential(SettingsKey.tmdbApiKey), "recovered-tmdb")
        XCTAssertEqual(keychain.readCount, readsAfterFailure + 1)
    }
}

private final class MemoryProviderCredentialKeychain: ProviderCredentialKeychain {
    private var entries: [String: String] = [:]
    var readCount = 0
    var failReads = false
    var failWrites = false
    var failDeletes = false

    func read(service: String, account: String) -> ProviderCredentialKeychainRead {
        readCount += 1
        guard !failReads else { return .failed }
        guard let value = entries[entry(service: service, account: account)] else { return .missing }
        return .value(value)
    }

    func write(_ value: String, service: String, account: String) -> Bool {
        guard !failWrites else { return false }
        entries[entry(service: service, account: account)] = value
        return true
    }

    func delete(service: String, account: String) -> Bool {
        guard !failDeletes else { return false }
        entries.removeValue(forKey: entry(service: service, account: account))
        return true
    }

    func put(_ value: String, for key: String, profileScope: String) {
        entries[entry(service: ProviderCredentialStore.service, account: "\(profileScope):\(key)")] = value
    }

    func value(for key: String, profileScope: String) -> String? {
        entries[entry(service: ProviderCredentialStore.service, account: "\(profileScope):\(key)")]
    }

    private func entry(service: String, account: String) -> String {
        "\(service)|\(account)"
    }
}
