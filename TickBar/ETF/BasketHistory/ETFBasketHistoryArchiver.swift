import Foundation

actor ETFBasketHistoryArchiver {
    private let store: ETFBasketHistoryStore
    private let cloudSync: ETFBasketHistoryCloudSync?
    private let preferences: () -> ETFBasketHistoryPreferences

    init(store: ETFBasketHistoryStore = ETFBasketHistoryStore(),
         cloudSync: ETFBasketHistoryCloudSync? = nil,
         preferences: @escaping @Sendable () -> ETFBasketHistoryPreferences) {
        self.store = store
        self.cloudSync = cloudSync
        self.preferences = preferences
    }

    func maybeFinalize(display: ETFDisplay, minutes: [String: ETFMinuteSeries], trades: [String: [StockVolumeTrade]],
                       baseline: ETFBaseline? = nil) async {
        guard preferences().isEnabled else { return }
        guard !display.isEmpty, display.quoteCount >= ETFDescriptor.basket.count,
              display.minuteCount >= ETFDescriptor.basket.count else { return }
        let day = display.day
        guard display.liveSlot >= ETFTime.lastSlot else { return }
        let through = ETFTime.lastSlot
        guard var archive = ETFBasketSessionArchive.build(
            minutes: minutes, trades: trades, day: day, throughSlot: through, dayTotal: display.total
        ) else { return }

        do {
            archive.capture(display)
            if baseline?.liveDay == day { archive.baseline = baseline }
            guard try await store.saveImprovement(archive) else { return }
            NotificationCenter.default.post(name: .tickbarETFBasketHistoryDidChange, object: nil)
            let retention = preferences().retentionDays
            try await store.prune(keepingLast: retention)
            if let cloudSync { await cloudSync.pushFinalizedDay(day) }
        } catch {
            Log.db.error("etf basket history finalize failed: \(String(describing: error), privacy: .public)")
        }
    }

    func attachBaseline(_ baseline: ETFBaseline) async {
        guard preferences().isEnabled, var archive = try? await store.load(day: baseline.liveDay),
              archive.hasPanel else { return }
        archive.baseline = baseline
        if (try? await store.saveImprovement(archive)) == true {
            await cloudSync?.pushFinalizedDay(baseline.liveDay)
        }
    }

    func session(day: String) async -> ETFBasketSessionArchive? {
        guard preferences().isEnabled else { return nil }
        return try? await store.load(day: day)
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
        (try? await store.loadAll()) ?? []
    }

    func deleteAllLocal() async throws {
        try await store.deleteAllLocal()
    }
}
