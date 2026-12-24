import Foundation

/// Local basket history files + index.
actor ETFBasketHistoryStore {
    private struct CachedArchive {
        let byteCount: Int
        let finalizedAt: Date
        let coverageRatio: Double
        let archive: ETFBasketSessionArchive
    }

    private let fm = FileManager.default
    private let baseDirectory: URL?
    private var cachedIndex: ETFBasketHistoryIndex?
    private var archiveCache: [String: CachedArchive] = [:]

    init(baseDirectory: URL? = nil) {
        self.baseDirectory = baseDirectory
    }

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func ensureDirectories() throws {
        let root = try resolvedLocalRoot()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let base = try resolvedLocalBase()
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
    }

    func loadIndex() throws -> ETFBasketHistoryIndex {
        if let cachedIndex {
            return cachedIndex
        }
        let url = try indexURL()
        guard fm.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            let empty = ETFBasketHistoryIndex()
            cachedIndex = empty
            return empty
        }
        let decoded = try decoder.decode(ETFBasketHistoryIndex.self, from: data)
        cachedIndex = decoded
        return decoded
    }

    func saveIndex(_ index: ETFBasketHistoryIndex) throws {
        try ensureDirectories()
        let url = try indexURL()
        let data = try encoder.encode(index)
        try data.write(to: url, options: .atomic)
        cachedIndex = index
    }

    func saveImprovement(_ candidate: ETFBasketSessionArchive) throws -> Bool {
        var archive = candidate
        if let old = try? load(day: candidate.sessionDay) {
            if archive.baseline == nil { archive.baseline = old.baseline }
            guard archive.improves(old) else { return false }
        }
        _ = try save(archive)
        return true
    }

    func save(_ archive: ETFBasketSessionArchive) throws -> ETFBasketHistoryIndexEntry {
        try ensureDirectories()
        let fileName = ETFBasketHistoryPaths.dayFileName(archive.sessionDay)
        let url = try dayURL(fileName)
        let blob = try ETFBasketHistoryCompression.compress(archive)
        try blob.write(to: url, options: .atomic)
        let entry = ETFBasketHistoryIndexEntry(
            sessionDay: archive.sessionDay,
            fileName: fileName,
            byteCount: blob.count,
            coverageRatio: archive.coverageRatio,
            finalizedAt: archive.finalizedAt,
            cloudSyncedAt: nil
        )
        var index = try loadIndex()
        index.upsert(entry)
        try saveIndex(index)
        archiveCache[archive.sessionDay] = CachedArchive(
            byteCount: entry.byteCount,
            finalizedAt: entry.finalizedAt,
            coverageRatio: entry.coverageRatio,
            archive: archive
        )
        return entry
    }

    func importCompressedDay(sessionDay: String, blob: Data, archive: ETFBasketSessionArchive, syncedAt: Date) throws {
        if let old = try? load(day: sessionDay), !archive.improves(old) { return }
        try ensureDirectories()
        let fileName = ETFBasketHistoryPaths.dayFileName(sessionDay)
        let url = try dayURL(fileName)
        try blob.write(to: url, options: .atomic)
        let entry = ETFBasketHistoryIndexEntry(
            sessionDay: sessionDay,
            fileName: fileName,
            byteCount: blob.count,
            coverageRatio: archive.coverageRatio,
            finalizedAt: archive.finalizedAt,
            cloudSyncedAt: syncedAt
        )
        var index = try loadIndex()
        index.upsert(entry)
        try saveIndex(index)
        archiveCache[sessionDay] = CachedArchive(
            byteCount: entry.byteCount,
            finalizedAt: entry.finalizedAt,
            coverageRatio: entry.coverageRatio,
            archive: archive
        )
    }

    func load(day: String) throws -> ETFBasketSessionArchive {
        let index = try loadIndex()
        guard let row = index.days.first(where: { $0.sessionDay == day }) else {
            throw ETFBasketHistoryError.dayNotFound
        }
        if let cached = archiveCache[day],
           cached.byteCount == row.byteCount,
           cached.finalizedAt == row.finalizedAt,
           cached.coverageRatio == row.coverageRatio {
            return cached.archive
        }
        let url = try dayURL(row.fileName)
        let data = try Data(contentsOf: url)
        let archive = try ETFBasketHistoryCompression.decompress(data)
        archiveCache[day] = CachedArchive(
            byteCount: row.byteCount,
            finalizedAt: row.finalizedAt,
            coverageRatio: row.coverageRatio,
            archive: archive
        )
        return archive
    }

    func loadAll() async throws -> [ETFBasketSessionArchive] {
        let index = try loadIndex()
        let sortedRows = index.days.sorted { $0.sessionDay < $1.sessionDay }
        guard !sortedRows.isEmpty else { return [] }

        var resultsByDay: [String: ETFBasketSessionArchive] = [:]
        resultsByDay.reserveCapacity(sortedRows.count)
        var missing: [(entry: ETFBasketHistoryIndexEntry, url: URL)] = []

        for row in sortedRows {
            if let cached = archiveCache[row.sessionDay],
               cached.byteCount == row.byteCount,
               cached.finalizedAt == row.finalizedAt,
               cached.coverageRatio == row.coverageRatio {
                resultsByDay[row.sessionDay] = cached.archive
            } else {
                missing.append((row, try dayURL(row.fileName)))
            }
        }

        if !missing.isEmpty {
            let decodedPairs = await withTaskGroup(of: (ETFBasketHistoryIndexEntry, ETFBasketSessionArchive)?.self) { group in
                for item in missing {
                    group.addTask {
                        guard let data = try? Data(contentsOf: item.url),
                              let archive = try? ETFBasketHistoryCompression.decompress(data) else {
                            return nil
                        }
                        return (item.entry, archive)
                    }
                }
                var loaded: [(ETFBasketHistoryIndexEntry, ETFBasketSessionArchive)] = []
                for await pair in group {
                    if let pair { loaded.append(pair) }
                }
                return loaded
            }
            for (row, archive) in decodedPairs {
                archiveCache[row.sessionDay] = CachedArchive(
                    byteCount: row.byteCount,
                    finalizedAt: row.finalizedAt,
                    coverageRatio: row.coverageRatio,
                    archive: archive
                )
                resultsByDay[row.sessionDay] = archive
            }
        }

        return sortedRows.compactMap { resultsByDay[$0.sessionDay] }
    }

    func dayBlob(for entry: ETFBasketHistoryIndexEntry) throws -> Data {
        let url = try dayURL(entry.fileName)
        return try Data(contentsOf: url)
    }

    func listedDays() throws -> [String] {
        try loadIndex().days.map(\.sessionDay)
    }

    func prune(keepingLast count: Int) throws {
        guard count > 0 else { return }
        var index = try loadIndex()
        guard index.days.count > count else { return }
        let drop = index.days.count - count
        let removing = Set(index.days.prefix(drop).map(\.sessionDay))
        for day in removing {
            archiveCache.removeValue(forKey: day)
            if let row = index.days.first(where: { $0.sessionDay == day }) {
                let url = try dayURL(row.fileName)
                try? fm.removeItem(at: url)
            }
        }
        index.days.removeAll { removing.contains($0.sessionDay) }
        try saveIndex(index)
    }

    func deleteAllLocal() throws {
        archiveCache.removeAll()
        cachedIndex = nil
        let root = try resolvedLocalBase()
        if fm.fileExists(atPath: root.path) {
            try fm.removeItem(at: root)
        }
        try ensureDirectories()
        try saveIndex(ETFBasketHistoryIndex())
    }

    func dayFileURL(for entry: ETFBasketHistoryIndexEntry) throws -> URL {
        try dayURL(entry.fileName)
    }

    func markCloudSynced(day: String, at date: Date) throws {
        var index = try loadIndex()
        guard let i = index.days.firstIndex(where: { $0.sessionDay == day }) else { return }
        let old = index.days[i]
        index.days[i] = ETFBasketHistoryIndexEntry(
            sessionDay: old.sessionDay,
            fileName: old.fileName,
            byteCount: old.byteCount,
            coverageRatio: old.coverageRatio,
            finalizedAt: old.finalizedAt,
            cloudSyncedAt: date
        )
        try saveIndex(index)
    }

    func clearCloudSyncedMarks() throws {
        var index = try loadIndex()
        guard index.days.contains(where: { $0.cloudSyncedAt != nil }) else { return }
        index.days = index.days.map { old in
            ETFBasketHistoryIndexEntry(
                sessionDay: old.sessionDay,
                fileName: old.fileName,
                byteCount: old.byteCount,
                coverageRatio: old.coverageRatio,
                finalizedAt: old.finalizedAt,
                cloudSyncedAt: nil
            )
        }
        try saveIndex(index)
    }

    private func resolvedLocalBase() throws -> URL {
        if let baseDirectory { return baseDirectory }
        return try ETFBasketHistoryPaths.localBase()
    }

    private func resolvedLocalRoot() throws -> URL {
        try resolvedLocalBase().appendingPathComponent("days", isDirectory: true)
    }

    private func indexURL() throws -> URL {
        try resolvedLocalBase().appendingPathComponent(ETFBasketHistoryIndex.fileName)
    }

    private func dayURL(_ fileName: String) throws -> URL {
        try resolvedLocalRoot().appendingPathComponent(fileName)
    }
}
