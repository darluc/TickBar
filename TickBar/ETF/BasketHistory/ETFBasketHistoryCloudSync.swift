import Foundation

/// Copies finalized day blobs + index into the iCloud ubiquity container.
actor ETFBasketHistoryCloudSync {
    private let store: ETFBasketHistoryStore
    private let preferences: () -> ETFBasketHistoryPreferences
    private let accountAvailable: () -> Bool
    private let fm = FileManager.default

    init(store: ETFBasketHistoryStore = ETFBasketHistoryStore(),
         preferences: @escaping @Sendable () -> ETFBasketHistoryPreferences,
         accountAvailable: @escaping @Sendable () -> Bool = {
        FileManager.default.ubiquityIdentityToken != nil
    }) {
        self.store = store
        self.preferences = preferences
        self.accountAvailable = accountAvailable
    }

    func pushFinalizedDay(_ day: String) async {
        guard preferences().canUseCloud(accountAvailable: accountAvailable(),
                                        keyValueEntitlement: true) else { return }
        guard let cloudBase = ETFBasketHistoryPaths.cloudRoot() else { return }
        do {
            try fm.createDirectory(at: cloudBase.appendingPathComponent("days", isDirectory: true),
                                   withIntermediateDirectories: true)
            let index = try await store.loadIndex()
            guard let entry = index.days.first(where: { $0.sessionDay == day }) else { return }
            let localFile = try await store.dayFileURL(for: entry)
            let cloudFile = cloudBase.appendingPathComponent("days", isDirectory: true).appendingPathComponent(entry.fileName)
            if fm.fileExists(atPath: cloudFile.path) {
                let attrs = try fm.attributesOfItem(atPath: cloudFile.path)
                if let cloudDate = attrs[.modificationDate] as? Date,
                   cloudDate >= entry.finalizedAt { return }
            }
            try fm.removeItemIfExists(at: cloudFile)
            try fm.copyItem(at: localFile, to: cloudFile)
            var remoteIndex = (try? loadCloudIndex(base: cloudBase)) ?? ETFBasketHistoryIndex()
            remoteIndex.upsert(entry)
            try saveCloudIndex(remoteIndex, base: cloudBase)
            try await store.markCloudSynced(day: day, at: Date())
        } catch {
            Log.db.error("etf basket history iCloud push failed: \(String(describing: error), privacy: .public)")
        }
    }

    func pullMissingDays() async {
        guard preferences().canUseCloud(accountAvailable: accountAvailable(),
                                        keyValueEntitlement: true) else { return }
        guard let cloudBase = ETFBasketHistoryPaths.cloudRoot() else { return }
        do {
            let remote = try loadCloudIndex(base: cloudBase)
            let local = try await store.loadIndex()
            let localDays = Set(local.days.map(\.sessionDay))
            for entry in remote.days where !localDays.contains(entry.sessionDay) {
                let cloudFile = cloudBase.appendingPathComponent("days", isDirectory: true).appendingPathComponent(entry.fileName)
                guard fm.fileExists(atPath: cloudFile.path) else { continue }
                let localRoot = try ETFBasketHistoryPaths.localRoot()
                try fm.createDirectory(at: localRoot, withIntermediateDirectories: true)
                let dest = localRoot.appendingPathComponent(entry.fileName)
                try fm.removeItemIfExists(at: dest)
                try fm.copyItem(at: cloudFile, to: dest)
                var next = try await store.loadIndex()
                next.upsert(entry)
                try await store.saveIndex(next)
            }
        } catch {
            Log.db.error("etf basket history iCloud pull failed: \(String(describing: error), privacy: .public)")
        }
    }

    nonisolated func deleteCloudArchive() throws {
        guard let cloudBase = ETFBasketHistoryPaths.cloudRoot() else { return }
        try fm.removeItemIfExists(at: cloudBase)
    }

    private func loadCloudIndex(base: URL) throws -> ETFBasketHistoryIndex {
        let url = base.appendingPathComponent(ETFBasketHistoryIndex.fileName)
        guard fm.fileExists(atPath: url.path) else { return ETFBasketHistoryIndex() }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ETFBasketHistoryIndex.self, from: data)
    }

    private func saveCloudIndex(_ index: ETFBasketHistoryIndex, base: URL) throws {
        let url = base.appendingPathComponent(ETFBasketHistoryIndex.fileName)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(index)
        try data.write(to: url, options: .atomic)
    }
}

private extension FileManager {
    func removeItemIfExists(at url: URL) throws {
        if fileExists(atPath: url.path) {
            try removeItem(at: url)
        }
    }
}
