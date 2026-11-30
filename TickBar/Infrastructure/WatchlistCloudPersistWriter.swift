import Foundation

/// Debounced background persist for watchlist KVS; keeps UI mutations off `synchronize()`.
actor WatchlistCloudPersistWriter {
    private let store: WatchlistCloudKeyValueStoring
    private let encoder: JSONEncoder
    private let debounceNanoseconds: UInt64
    private var debounceTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var latestPending: WatchlistCloudSnapshot?

    init(
        store: WatchlistCloudKeyValueStoring,
        encoder: JSONEncoder,
        debounceNanoseconds: UInt64 = 500_000_000
    ) {
        self.store = store
        self.encoder = encoder
        self.debounceNanoseconds = debounceNanoseconds
    }

    func schedule(_ snapshot: WatchlistCloudSnapshot) {
        latestPending = snapshot
        generation += 1
        let gen = generation
        debounceTask?.cancel()
        if debounceNanoseconds == 0 {
            debounceTask = Task { await writeIfCurrent(snapshot, gen: gen) }
            return
        }
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: debounceNanoseconds)
            guard !Task.isCancelled else { return }
            await writeIfCurrent(snapshot, gen: gen)
        }
    }

    func flushLatest() async {
        debounceTask?.cancel()
        guard let snap = latestPending else { return }
        generation += 1
        await write(snap)
        latestPending = nil
    }

    private func writeIfCurrent(_ snapshot: WatchlistCloudSnapshot, gen: UInt64) async {
        guard gen == generation else { return }
        await write(snapshot)
        if gen == generation {
            latestPending = nil
        }
    }

    private func write(_ snapshot: WatchlistCloudSnapshot) async {
        var snap = snapshot
        snap.schemaVersion = WatchlistCloudSnapshot.schemaVersion
        snap.updatedAt = Date()
        do {
            let data = try encoder.encode(snap)
            store.set(data, forKey: WatchlistCloudSnapshot.snapshotKey)
            guard store.synchronize() else {
                Log.db.error("watchlist iCloud synchronize returned false")
                return
            }
        } catch {
            Log.db.error("watchlist iCloud encode failed: \(String(describing: error), privacy: .public)")
        }
    }
}
