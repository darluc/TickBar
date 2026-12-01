import Foundation

/// Local basket history files + index.
actor ETFBasketHistoryStore {
    private let fm = FileManager.default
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
        let root = try ETFBasketHistoryPaths.localRoot()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let base = try ETFBasketHistoryPaths.localBase()
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
    }

    func loadIndex() throws -> ETFBasketHistoryIndex {
        let url = try indexURL()
        guard fm.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return ETFBasketHistoryIndex()
        }
        return try decoder.decode(ETFBasketHistoryIndex.self, from: data)
    }

    func saveIndex(_ index: ETFBasketHistoryIndex) throws {
        try ensureDirectories()
        let url = try indexURL()
        let data = try encoder.encode(index)
        try data.write(to: url, options: .atomic)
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
        return entry
    }

    func load(day: String) throws -> ETFBasketSessionArchive {
        let index = try loadIndex()
        guard let row = index.days.first(where: { $0.sessionDay == day }) else {
            throw ETFBasketHistoryError.dayNotFound
        }
        let url = try dayURL(row.fileName)
        let data = try Data(contentsOf: url)
        return try ETFBasketHistoryCompression.decompress(data)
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
            if let row = index.days.first(where: { $0.sessionDay == day }) {
                let url = try dayURL(row.fileName)
                try? fm.removeItem(at: url)
            }
        }
        index.days.removeAll { removing.contains($0.sessionDay) }
        try saveIndex(index)
    }

    func deleteAllLocal() throws {
        let root = try ETFBasketHistoryPaths.localBase()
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

    private func indexURL() throws -> URL {
        try ETFBasketHistoryPaths.localBase().appendingPathComponent(ETFBasketHistoryIndex.fileName)
    }

    private func dayURL(_ fileName: String) throws -> URL {
        try ETFBasketHistoryPaths.localRoot().appendingPathComponent(fileName)
    }
}
