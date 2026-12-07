import Foundation

actor ETFBasketHistoryArchiver {
    private let store: ETFBasketHistoryStore
    private let cloudSync: ETFBasketHistoryCloudSync?
    private let preferences: () -> ETFBasketHistoryPreferences
    private var finalizedDays = Set<String>()

    init(store: ETFBasketHistoryStore = ETFBasketHistoryStore(),
         cloudSync: ETFBasketHistoryCloudSync? = nil,
         preferences: @escaping @Sendable () -> ETFBasketHistoryPreferences) {
        self.store = store
        self.cloudSync = cloudSync
        self.preferences = preferences
    }

    func maybeFinalize(display: ETFDisplay, minutes: [String: ETFMinuteSeries], trades: [String: [StockVolumeTrade]]) {
        guard preferences().isEnabled else { return }
        guard !display.isEmpty, display.quoteCount >= ETFDescriptor.basket.count,
              display.minuteCount >= ETFDescriptor.basket.count else { return }
        let day = display.day
        guard !finalizedDays.contains(day) else { return }

        let isFullSession = display.liveSlot >= ETFTime.lastSlot
        let today = ETFTime.day(Date())
        let closed = day < today || isFullSession
        guard closed else { return }

        Task { await self.finalize(display: display, minutes: minutes, trades: trades, day: day) }
    }

    private func finalize(display: ETFDisplay, minutes: [String: ETFMinuteSeries],
                          trades: [String: [StockVolumeTrade]], day: String) async {
        do {
            if (try? await store.load(day: day)) != nil {
                finalizedDays.insert(day)
                return
            }
        } catch {}

        let through = ETFTime.lastSlot
        guard let archive = ETFBasketSessionArchive.build(
            minutes: minutes, trades: trades, day: day, throughSlot: through, dayTotal: display.total
        ) else { return }

        do {
            _ = try await store.save(archive)
            finalizedDays.insert(day)
            let retention = preferences().retentionDays
            try await store.prune(keepingLast: retention)
            if let cloudSync { await cloudSync.pushFinalizedDay(day) }
        } catch {
            Log.db.error("etf basket history finalize failed: \(String(describing: error), privacy: .public)")
        }
    }

    func loadHistoricalDisplay(day: String) async -> ETFDisplay? {
        guard preferences().isEnabled else { return nil }
        guard let archive = try? await store.load(day: day) else { return nil }
        return archive.toDisplay()
    }

    func availableDays() async -> [String] {
        guard preferences().isEnabled else { return [] }
        return (try? await store.listedDays()) ?? []
    }

    func loadAllArchives() async -> [ETFBasketSessionArchive] {
        let days = (try? await store.listedDays()) ?? []
        var archives: [ETFBasketSessionArchive] = []
        for day in days.sorted() {
            if let archive = try? await store.load(day: day) {
                archives.append(archive)
            }
        }
        return archives
    }

    func deleteAllLocal() async throws {
        try await store.deleteAllLocal()
        finalizedDays.removeAll()
    }
}
