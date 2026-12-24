import XCTest
@testable import TickBar

final class ETFBasketHistoryTests: XCTestCase {
    func testMinuteBandAmountsSplitsLargeMediumSmall() {
        let code = ETFDescriptor.basket[0].code
        var minuteSeries = ETFMinuteSeries(day: "2026-11-06", amount: [Double?](repeating: nil, count: ETFTime.slotCount),
                                           close: [Double?](repeating: nil, count: ETFTime.slotCount))
        minuteSeries.amount[0] = 1_150_000
        let minutes = Dictionary(uniqueKeysWithValues: ETFDescriptor.basket.map { etf in
            (etf.code, etf.code == code ? minuteSeries : ETFMinuteSeries(day: "2026-11-06",
                amount: [Double?](repeating: nil, count: ETFTime.slotCount),
                close: [Double?](repeating: nil, count: ETFTime.slotCount)))
        })
        let trades: [String: [StockVolumeTrade]] = [
            code: [
                StockVolumeTrade(slot: 0, hands: 1, estimatedAmount: 1_000_000, side: 2),
                StockVolumeTrade(slot: 0, hands: 1, estimatedAmount: 100_000, side: 2),
                StockVolumeTrade(slot: 0, hands: 1, estimatedAmount: 50_000, side: 2)
            ]
        ]
        let bands = ETFBasketVolumeClassification.minuteBandAmounts(minutes: minutes, trades: trades,
                                                                    day: "2026-11-06", throughSlot: 0)
        XCTAssertEqual(bands.large[0], 1_000_000)
        XCTAssertEqual(bands.medium[0], 100_000)
        XCTAssertEqual(bands.small[0], 50_000)
    }

    func testArchiveRoundTripCompression() throws {
        let archive = ETFBasketSessionArchive(
            sessionDay: "2026-11-06",
            minuteTotal: [1000.0, 2000.0],
            minuteLarge: [800.0, 500.0],
            minuteMedium: [100.0, 1000.0],
            minuteSmall: [100.0, 500.0],
            dayTotal: 3_000,
            bandTotals: [1_300, 1_100, 600],
            classification: {
                var c = ETFBasketVolumeClassification()
                c.amounts = [1_300, 1_100, 600]
                c.referenceTurnover = 3_000
                c.coveredTurnover = 3_000
                return c
            }()
        )
        let blob = try ETFBasketHistoryCompression.compress(archive)
        let decoded = try ETFBasketHistoryCompression.decompress(blob)
        XCTAssertEqual(decoded.sessionDay, archive.sessionDay)
        XCTAssertEqual(decoded.bandTotals, archive.bandTotals)
        XCTAssertEqual(decoded.minuteLarge, archive.minuteLarge)
    }

    func testHistoryEnabledDefaultsFalse() throws {
        let path = NSTemporaryDirectory() + "tbh-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let db = try Database(path: path)
        let repo = SettingsRepository(dbPool: db.dbPool)
        XCTAssertFalse(repo.etfBasketHistoryEnabled)
        XCTAssertFalse(repo.etfBasketHistoryCloudSyncEnabled)
        XCTAssertEqual(repo.etfBasketHistoryRetentionDays, 90)
    }

    private func makeArchive(day: String, dayTotal: Double, coverageRatio: Double = 1.0) -> ETFBasketSessionArchive {
        var c = ETFBasketVolumeClassification()
        c.amounts = [dayTotal * 0.4, dayTotal * 0.35, dayTotal * 0.25]
        c.referenceTurnover = dayTotal
        c.coveredTurnover = dayTotal * coverageRatio
        return ETFBasketSessionArchive(
            sessionDay: day,
            minuteTotal: [dayTotal * 0.4, dayTotal * 0.6],
            minuteLarge: [dayTotal * 0.2, dayTotal * 0.2],
            minuteMedium: [dayTotal * 0.1, dayTotal * 0.25],
            minuteSmall: [dayTotal * 0.1, dayTotal * 0.15],
            dayTotal: dayTotal,
            bandTotals: c.amounts,
            classification: c
        )
    }

    private func makeCloudSyncPair() throws -> (
        tempDir: URL,
        repo: SettingsRepository,
        kvStore: InMemoryETFBasketKeyValueStore,
        storeA: ETFBasketHistoryStore,
        storeB: ETFBasketHistoryStore,
        syncA: ETFBasketHistoryCloudSync,
        syncB: ETFBasketHistoryCloudSync
    ) {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("tbh-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let db = try Database(path: tempDir.appendingPathComponent("settings.sqlite").path)
        let repo = SettingsRepository(dbPool: db.dbPool)
        try repo.setEtfBasketHistoryEnabled(true)
        try repo.setEtfBasketHistoryCloudSyncEnabled(true)

        let kvStore = InMemoryETFBasketKeyValueStore()
        let storeA = ETFBasketHistoryStore(baseDirectory: tempDir.appendingPathComponent("macA"))
        let storeB = ETFBasketHistoryStore(baseDirectory: tempDir.appendingPathComponent("macB"))
        let prefs: @Sendable () -> ETFBasketHistoryPreferences = { ETFBasketHistoryPreferences(settingsRepo: repo) }
        let syncA = ETFBasketHistoryCloudSync(
            store: storeA,
            kvStore: kvStore,
            preferences: prefs,
            accountAvailable: { true },
            keyValueEntitlement: { true }
        )
        let syncB = ETFBasketHistoryCloudSync(
            store: storeB,
            kvStore: kvStore,
            preferences: prefs,
            accountAvailable: { true },
            keyValueEntitlement: { true }
        )
        return (tempDir, repo, kvStore, storeA, storeB, syncA, syncB)
    }

    func testTwoMacUnionSyncMergesDistinctDays() async throws {
        let env = try makeCloudSyncPair()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        let archiveDec01 = makeArchive(day: "2026-12-01", dayTotal: 1_000_000)
        let archiveDec02 = makeArchive(day: "2026-12-02", dayTotal: 2_000_000)
        _ = try await env.storeB.save(archiveDec01)
        _ = try await env.storeA.save(archiveDec02)

        // Mac A pushes 12-02, Mac B pushes 12-01 and pulls 12-02, then Mac A pulls 12-01.
        let importedA1 = await env.syncA.syncNow()
        XCTAssertFalse(importedA1)

        let importedB = await env.syncB.syncNow()
        XCTAssertTrue(importedB)
        let daysB = try await env.storeB.listedDays()
        XCTAssertEqual(daysB, ["2026-12-01", "2026-12-02"])

        let importedA2 = await env.syncA.syncNow()
        XCTAssertTrue(importedA2)
        let daysA = try await env.storeA.listedDays()
        XCTAssertEqual(daysA, ["2026-12-01", "2026-12-02"])

        let loadedA01 = try await env.storeA.load(day: "2026-12-01")
        let loadedB02 = try await env.storeB.load(day: "2026-12-02")
        XCTAssertEqual(loadedA01.dayTotal, 1_000_000)
        XCTAssertEqual(loadedB02.dayTotal, 2_000_000)
    }

    func testHigherCoverageReplacesLowerCoverageAcrossMachines() async throws {
        let env = try makeCloudSyncPair()
        defer { try? FileManager.default.removeItem(at: env.tempDir) }

        _ = try await env.storeA.save(makeArchive(day: "2026-12-02", dayTotal: 2_000_000, coverageRatio: 0.65))
        _ = try await env.storeB.save(makeArchive(day: "2026-12-02", dayTotal: 2_000_000, coverageRatio: 0.98))

        _ = await env.syncA.syncNow()
        let importedB = await env.syncB.syncNow()
        XCTAssertFalse(importedB, "Mac B already has higher coverage and must not overwrite with lower remote")

        let importedA = await env.syncA.syncNow()
        XCTAssertTrue(importedA, "Mac A should upgrade to Mac B's higher coverage")
        let upgradedA = try await env.storeA.load(day: "2026-12-02")
        XCTAssertEqual(upgradedA.coverageRatio, 0.98, accuracy: 0.0001)
    }

    func testCloudQuotaPrunesOldestDaysAndClearPreservesWatchlistKey() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("tbh-quota-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let db = try Database(path: tempDir.appendingPathComponent("settings.sqlite").path)
        let repo = SettingsRepository(dbPool: db.dbPool)
        try repo.setEtfBasketHistoryEnabled(true)
        try repo.setEtfBasketHistoryCloudSyncEnabled(true)

        let kvStore = InMemoryETFBasketKeyValueStore()
        let watchlistData = Data("{\"items\":[]}".utf8)
        kvStore.set(watchlistData, forKey: WatchlistCloudSnapshot.snapshotKey)

        let store = ETFBasketHistoryStore(baseDirectory: tempDir.appendingPathComponent("mac"))
        _ = try await store.save(makeArchive(day: "2026-11-30", dayTotal: 1_000_000))
        _ = try await store.save(makeArchive(day: "2026-12-01", dayTotal: 1_100_000))
        _ = try await store.save(makeArchive(day: "2026-12-02", dayTotal: 1_200_000))

        let sync = ETFBasketHistoryCloudSync(
            store: store,
            kvStore: kvStore,
            preferences: { ETFBasketHistoryPreferences(settingsRepo: repo) },
            accountAvailable: { true },
            keyValueEntitlement: { true },
            maxCloudDays: 2,
            maxCloudBytes: 700 * 1024
        )
        _ = await sync.syncNow()

        let cloudDayKeys = kvStore.allKeys().compactMap(ETFBasketHistoryCloudSync.sessionDay(fromKey:)).sorted()
        XCTAssertEqual(cloudDayKeys, ["2026-12-01", "2026-12-02"], "oldest day must be pruned from KVS when exceeding maxCloudDays")
        XCTAssertEqual(kvStore.data(forKey: WatchlistCloudSnapshot.snapshotKey), watchlistData)

        try await sync.clearCloudArchive()
        XCTAssertTrue(kvStore.allKeys().compactMap(ETFBasketHistoryCloudSync.sessionDay(fromKey:)).isEmpty)
        XCTAssertEqual(kvStore.data(forKey: WatchlistCloudSnapshot.snapshotKey), watchlistData, "clearing basket cloud history must never touch watchlist KVS key")
    }

    private actor CountingWorker: ETFRefreshing {
        private(set) var calls = 0
        func refresh() async -> ETFOutcome {
            calls += 1
            return ETFOutcome()
        }
    }

    @MainActor
    func testClosedSessionImprovesAndRestoresOnSecondMacWithoutFetching() async throws {
        let pair = try makeCloudSyncPair()
        defer { try? FileManager.default.removeItem(at: pair.tempDir) }
        let prefs: @Sendable () -> ETFBasketHistoryPreferences = { ETFBasketHistoryPreferences(settingsRepo: pair.repo) }
        let source = ETFBasketHistoryArchiver(store: pair.storeA, cloudSync: pair.syncA, preferences: prefs)
        let target = ETFBasketHistoryArchiver(store: pair.storeB, cloudSync: pair.syncB, preferences: prefs)
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-06T10:00:00Z"))
        let day = ETFTime.day(date)
        let quotes = ETFDescriptor.basket.map { ETFQuote(code: $0.code, amount: 24100, changePercent: 1, timestamp: date) }
        let series = ETFMinuteSeries(day: day, amount: Array(repeating: 100, count: 241), close: Array(repeating: 1, count: 241))
        let minutes = Dictionary(uniqueKeysWithValues: quotes.map { ($0.code, series) })
        let trades = Dictionary(uniqueKeysWithValues: quotes.map { quote in
            (quote.code, (0...240).map { StockVolumeTrade(slot: $0, hands: 1, estimatedAmount: 100, side: 2) })
        })
        let partial = ETFDisplay.build(quotes: quotes, minutes: minutes, baseline: nil)
        await source.maybeFinalize(display: partial, minutes: minutes, trades: [:])
        await pair.syncB.syncNow()
        let first = try await pair.storeB.load(day: day)
        XCTAssertEqual(first.coverageRatio, 0)
        let full = ETFDisplay.build(quotes: quotes, minutes: minutes, baseline: nil, trades: trades)
        await source.maybeFinalize(display: full, minutes: minutes, trades: trades)
        let curve = ETFCurve(slots: [0, 240], values: [0, 24100])
        let item = ETFItemBaseline(previousDay: "2026-11-05", previous: curve, average: curve, averageDays: 20)
        let baseline = ETFBaseline(liveDay: day, previousDay: item.previousDay, previous: curve, average: curve,
                                   averageDays: 20, items: minutes.mapValues { _ in item })
        await source.attachBaseline(baseline)
        await source.maybeFinalize(display: partial, minutes: minutes, trades: [:])
        let history = ETFBasketHistoryService(settingsRepo: pair.repo, archiver: target, cloudSync: pair.syncB)
        let worker = CountingWorker()
        let monitor = ETFMonitor(worker: worker, history: history, now: { date }, marketStatus: { .closed })
        await monitor.refreshIfNeeded()
        let restored = monitor.board.display
        XCTAssertEqual(restored.volumeBands?.coverage, 1)
        XCTAssertEqual(restored.rows, full.rows)
        XCTAssertEqual(restored.items[quotes[0].code]?.cumulative, full.items[quotes[0].code]?.cumulative)
        XCTAssertEqual(restored.items[quotes[0].code]?.averageDays, 20)
        let automatic = await worker.calls
        XCTAssertEqual(automatic, 0)
        await monitor.refresh()
        let manual = await worker.calls
        XCTAssertEqual(manual, 1)
        XCTAssertEqual(monitor.board.display.day, day)

        _ = try await pair.storeA.save(makeArchive(day: "2026-11-09", dayTotal: 2000))
        await pair.syncA.syncNow()
        let key = ETFBasketHistoryCloudSync.dayKey(day)
        let compact = try ETFBasketHistoryCompression.decompress(XCTUnwrap(pair.kvStore.data(forKey: key)))
        XCTAssertNil(compact.items)
        XCTAssertNil(compact.baseline)
        XCTAssertEqual(compact.coverageRatio, 1)
        await pair.syncB.syncNow()
        let retained = try await pair.storeB.load(day: day)
        XCTAssertTrue(retained.hasPanel)
        XCTAssertEqual(retained.baseline?.averageDays, 20)
    }

    @MainActor
    func testCloseChecksUseShanghaiTradingDaysAndCatchUpOncePerWindow() throws {
        let clock = MarketClock()
        func check(_ stamp: String) throws -> String? {
            ETFMonitor.closeCheck(at: try XCTUnwrap(ISO8601DateFormatter().date(from: stamp)), clock: clock)
        }
        XCTAssertNil(try check("2026-11-06T07:04:00Z"))
        XCTAssertEqual(try check("2026-11-06T07:05:00Z"), "2026-11-06-905")
        XCTAssertEqual(try check("2026-11-06T07:15:00Z"), "2026-11-06-915")
        XCTAssertEqual(try check("2026-11-06T11:30:00Z"), "2026-11-06-930")
        XCTAssertNil(try check("2026-11-07T11:30:00Z"))
    }
}
