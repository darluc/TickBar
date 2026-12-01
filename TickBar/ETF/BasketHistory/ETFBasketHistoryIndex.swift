import Foundation

struct ETFBasketHistoryIndexEntry: Codable, Equatable, Sendable {
    let sessionDay: String
    let fileName: String
    let byteCount: Int
    let coverageRatio: Double
    let finalizedAt: Date
    let cloudSyncedAt: Date?
}

struct ETFBasketHistoryIndex: Codable, Equatable, Sendable {
    static let fileName = "index.json"
    var schemaVersion: Int
    var days: [ETFBasketHistoryIndexEntry]

    init(schemaVersion: Int = 1, days: [ETFBasketHistoryIndexEntry] = []) {
        self.schemaVersion = schemaVersion
        self.days = days
    }

    mutating func upsert(_ entry: ETFBasketHistoryIndexEntry) {
        if let i = days.firstIndex(where: { $0.sessionDay == entry.sessionDay }) {
            days[i] = entry
        } else {
            days.append(entry)
        }
        days.sort { $0.sessionDay < $1.sessionDay }
    }

    mutating func remove(days removed: Set<String>) {
        days.removeAll { removed.contains($0.sessionDay) }
    }
}
