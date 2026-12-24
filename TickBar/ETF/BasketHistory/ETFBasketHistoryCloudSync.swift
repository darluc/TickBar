import Foundation

protocol ETFBasketCloudKeyValueStoring: AnyObject, Sendable {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
    func allKeys() -> [String]
    @discardableResult
    func synchronize() -> Bool
}

final class UbiquitousETFBasketKeyValueStore: ETFBasketCloudKeyValueStoring, @unchecked Sendable {
    private let store = NSUbiquitousKeyValueStore.default

    func data(forKey key: String) -> Data? {
        store.data(forKey: key)
    }

    func set(_ data: Data?, forKey key: String) {
        if let data {
            store.set(data, forKey: key)
        } else {
            store.removeObject(forKey: key)
        }
    }

    func allKeys() -> [String] {
        Array(store.dictionaryRepresentation.keys)
    }

    func synchronize() -> Bool {
        store.synchronize()
    }
}

final class InMemoryETFBasketKeyValueStore: ETFBasketCloudKeyValueStoring, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()

    func data(forKey key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    func set(_ data: Data?, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        if let data {
            values[key] = data
        } else {
            values.removeValue(forKey: key)
        }
    }

    func allKeys() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(values.keys)
    }

    func synchronize() -> Bool { true }
}

/// Syncs finalized daily basket archives across Macs via iCloud Key-Value Store (per-day keys).
actor ETFBasketHistoryCloudSync {
    static let dayKeyPrefix = "tickbar.etf.basket.v1.day."
    static let maxCloudDays = 90
    /// Leave ample headroom inside KVS's 1 MB quota so watchlist sync is never impacted.
    static let maxCloudBytes = 700 * 1024

    private let store: ETFBasketHistoryStore
    private let kvStore: ETFBasketCloudKeyValueStoring
    private let preferences: () -> ETFBasketHistoryPreferences
    private let accountAvailable: () -> Bool
    private let keyValueEntitlement: () -> Bool
    private let maxCloudDays: Int
    private let maxCloudBytes: Int

    init(
        store: ETFBasketHistoryStore = ETFBasketHistoryStore(),
        kvStore: ETFBasketCloudKeyValueStoring = UbiquitousETFBasketKeyValueStore(),
        preferences: @escaping @Sendable () -> ETFBasketHistoryPreferences,
        accountAvailable: @escaping @Sendable () -> Bool = {
            FileManager.default.ubiquityIdentityToken != nil
        },
        keyValueEntitlement: @escaping @Sendable () -> Bool = {
            WatchlistCloudSyncService.hasUbiquityKeyValueStoreEntitlement
        },
        maxCloudDays: Int = ETFBasketHistoryCloudSync.maxCloudDays,
        maxCloudBytes: Int = ETFBasketHistoryCloudSync.maxCloudBytes
    ) {
        self.store = store
        self.kvStore = kvStore
        self.preferences = preferences
        self.accountAvailable = accountAvailable
        self.keyValueEntitlement = keyValueEntitlement
        self.maxCloudDays = maxCloudDays
        self.maxCloudBytes = maxCloudBytes
    }

    static func dayKey(_ day: String) -> String {
        dayKeyPrefix + day
    }

    static func sessionDay(fromKey key: String) -> String? {
        guard key.hasPrefix(dayKeyPrefix) else { return nil }
        let suffix = String(key.dropFirst(dayKeyPrefix.count))
        let bytes = Array(suffix.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return nil }
        for (index, byte) in bytes.enumerated() where index != 4 && index != 7 {
            guard (48...57).contains(byte) else { return nil }
        }
        return suffix
    }

    private(set) var lastCheck: Date?
    private(set) var lastCheckFailed = false
    private(set) var lastImportedDay: String?

    func pushFinalizedDay(_ day: String) async {
        _ = await syncNow()
    }

    /// Two-way union merge between local disk archives and iCloud KVS.
    /// Returns `true` if the local store was updated from iCloud.
    @discardableResult
    func syncNow() async -> Bool {
        guard preferences().canUseCloud(accountAvailable: accountAvailable(),
                                        keyValueEntitlement: keyValueEntitlement()) else { return false }

        lastCheck = Date()
        lastCheckFailed = !kvStore.synchronize()
        let now = Date()
        var didImportLocal = false

        do {
            var remoteValid: [String: (blob: Data, archive: ETFBasketSessionArchive)] = [:]
            let remoteDays = Set(kvStore.allKeys().compactMap(Self.sessionDay(fromKey:))).sorted()

            // 1. Pull any missing or higher-coverage remote days into local store.
            for day in remoteDays {
                let key = Self.dayKey(day)
                guard let blob = kvStore.data(forKey: key),
                      let archive = try? ETFBasketHistoryCompression.decompress(blob),
                      archive.sessionDay == day else { continue }
                remoteValid[day] = (blob, archive)

                let local = try? await store.load(day: day)
                if local.map({ archive.improves($0) }) ?? true {
                    try await store.importCompressedDay(sessionDay: day, blob: blob, archive: archive, syncedAt: now)
                    lastImportedDay = day
                    didImportLocal = true
                }
            }

            if didImportLocal {
                try await store.prune(keepingLast: preferences().retentionDays)
            }

            // 2. Push local-only or higher-coverage local days and enforce cloud quota caps.
            let localIndex = try await store.loadIndex()
            let localByDay = Dictionary(uniqueKeysWithValues: localIndex.days.map { ($0.sessionDay, $0) })
            let candidateDays = Set(localByDay.keys).union(remoteValid.keys).sorted(by: >)
            let maxKeepDays = min(preferences().retentionDays, maxCloudDays)

            var keptDays = Set<String>()
            var usedBytes = 0
            var didMutateCloud = false
            var pendingMarks: [String] = []

            for day in candidateDays {
                guard keptDays.count < maxKeepDays else { break }
                let key = Self.dayKey(day)

                let remote = remoteValid[day]
                let local = try? await store.load(day: day)
                guard var chosen = local ?? remote?.archive else { continue }
                if let remote, !chosen.improves(remote.archive) { chosen = remote.archive }
                if day != candidateDays.first {
                    chosen.items = nil
                    chosen.rows = nil
                    chosen.baseline = nil
                    if let remote, !remote.archive.hasPanel, !chosen.improves(remote.archive) {
                        chosen = remote.archive
                    }
                }
                let needsUpload = remote?.archive != chosen
                let blob: Data
                if let remote, !needsUpload {
                    blob = remote.blob
                } else if chosen == local, let entry = localByDay[day] {
                    blob = try await store.dayBlob(for: entry)
                } else {
                    blob = try ETFBasketHistoryCompression.compress(chosen)
                }
                let itemBytes = key.utf8.count + blob.count
                if usedBytes + itemBytes > maxCloudBytes {
                    if keptDays.isEmpty { lastCheckFailed = true; return didImportLocal }
                    break
                }

                usedBytes += itemBytes
                keptDays.insert(day)

                if needsUpload {
                    kvStore.set(blob, forKey: key)
                    didMutateCloud = true
                }
                if let localEntry = localByDay[day], localEntry.cloudSyncedAt == nil {
                    pendingMarks.append(day)
                }
            }

            for key in kvStore.allKeys() where key.hasPrefix(Self.dayKeyPrefix) {
                let keep = Self.sessionDay(fromKey: key).map { keptDays.contains($0) } ?? false
                if !keep {
                    kvStore.set(nil, forKey: key)
                    didMutateCloud = true
                }
            }

            if didMutateCloud {
                lastCheckFailed = !kvStore.synchronize() || lastCheckFailed
            }
            if !lastCheckFailed {
                for day in pendingMarks { try await store.markCloudSynced(day: day, at: now) }
            }
        } catch {
            lastCheckFailed = true
            Log.db.error("etf basket history iCloud sync failed: \(String(describing: error), privacy: .public)")
        }

        return didImportLocal
    }

    func clearCloudArchive() async throws {
        for key in kvStore.allKeys() where key.hasPrefix(Self.dayKeyPrefix) {
            kvStore.set(nil, forKey: key)
        }
        _ = kvStore.synchronize()
        try await store.clearCloudSyncedMarks()
    }
}
