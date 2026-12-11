import XCTest
@testable import TickBar

final class HoldingsTests: XCTestCase {
    private static func batch(_ snapshots: [ETFShareSnapshot], premiums: [String: Double] = [:]) -> ETFHoldingsBatch {
        ETFHoldingsBatch(snapshots: snapshots, premiumPercentByCode: premiums)
    }

    func testStockRecordsKeepPeriodAndFilterHolders() throws {
        let data = Data("""
        {"success":true,"result":{"data":[
          {"HOLDER_NAME":"其他股东","END_DATE":"2026-09-30 00:00:00","NOTICE_DATE":"2026-10-30 00:00:00","HOLD_NUM":10,"FREE_HOLDNUM_RATIO":1},
          {"HOLDER_NAME":"中央汇金资产管理有限责任公司","END_DATE":"2026-06-30 00:00:00","NOTICE_DATE":"2026-08-30 00:00:00","HOLD_NUM":"25000","FREE_HOLDNUM_RATIO":"2.5"},
          {"HOLDER_NAME":"全国社保基金一零一组合","END_DATE":"2026-03-31 00:00:00","NOTICE_DATE":null,"HOLD_NUM":null,"FREE_HOLDNUM_RATIO":null}
        ]}}
        """.utf8)
        let result = try HoldingsService.parseStock(data, code: "600000", name: "测试")
        XCTAssertEqual(result.latestPeriod, "2026-09-30 00:00:00")
        XCTAssertEqual(result.holdings.count, 2)
        XCTAssertEqual(result.holdings[0].shares, 25000)
        XCTAssertEqual(result.holdings[0].percent, 2.5)
        XCTAssertNil(result.holdings[1].shares)
    }

    func testETFShareSnapshotsRejectMissingAndUnknownValues() throws {
        let data = Data(#"{"data":{"diff":[{"f12":"510300","f38":46342387712},{"f12":"510050","f38":"-"},{"f12":"999999","f38":1}]}}"#.utf8)
        let result = try HoldingsService.parseETFShares(data, day: "2026-11-16")
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.code, "510300")
        XCTAssertEqual(result.first?.observedDay, "2026-11-16")
        XCTAssertEqual(result.first?.shares, 46342387712)
    }

    func testETFBasketParsesPremiumVersusIOPV() throws {
        let data = Data(#"{"data":{"diff":[{"f12":"510300","f38":100,"f2":4.1,"f441":4.0},{"f12":"510050","f38":50,"f2":3.0,"f441":3.03}]}}"#.utf8)
        let batch = try HoldingsService.parseETFBasket(data, day: "2026-12-08")
        XCTAssertEqual(batch.snapshots.count, 2)
        XCTAssertEqual(batch.premiumPercentByCode["510300"] ?? 0, 2.5, accuracy: 0.001)
        XCTAssertEqual(batch.premiumPercentByCode["510050"] ?? 0, -0.9901, accuracy: 0.01)
    }

    func testPremiumPercentRejectsInvalidInputs() {
        XCTAssertNil(HoldingsService.premiumPercent(market: 0, iopv: 1))
        XCTAssertNil(HoldingsService.premiumPercent(market: 1, iopv: 0))
    }

    func testFailureIsNotAnEmptyHolding() {
        let data = Data(#"{"success":false,"result":null}"#.utf8)
        XCTAssertThrowsError(try HoldingsService.parseStock(data, code: "600000", name: "测试"))
    }

    @MainActor
    func testStockHoldingsMonitorLoadsOnceAndRefreshesOnDemand() async {
        var calls = 0
        let monitor = StockHoldingsMonitor(code: "600000", name: "测试", cacheURL: nil) { code, name in
            calls += 1
            return StockHoldingResult(code: code, name: name, latestPeriod: "2026-09-30 00:00:00", holdings: [])
        }
        await monitor.load()
        await monitor.load()
        XCTAssertEqual(calls, 1, "opening the panel must not refetch disclosed holdings")
        XCTAssertEqual(monitor.result?.code, "600000")
        XCTAssertNotNil(monitor.result?.fetchedAt)
        XCTAssertNil(monitor.error)
        await monitor.refresh()
        XCTAssertEqual(calls, 2)
        XCTAssertFalse(monitor.loading)
    }

    @MainActor
    func testStockHoldingsCacheSkipsFreshRequests() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cacheURL = directory.appendingPathComponent("holdings.json")
        var calls = 0
        let fetch: (String, String) async throws -> StockHoldingResult = { code, name in
            calls += 1
            return StockHoldingResult(code: code, name: name, latestPeriod: "2026-09-30 00:00:00", holdings: [])
        }

        let first = StockHoldingsMonitor(code: "600000", name: "测试", cacheURL: cacheURL, fetch: fetch)
        await first.load()
        XCTAssertEqual(calls, 1)

        let second = StockHoldingsMonitor(code: "600000", name: "测试", cacheURL: cacheURL, fetch: fetch)
        await second.load()
        XCTAssertEqual(calls, 1, "a fresh cache must avoid another request")
        XCTAssertEqual(second.result?.code, "600000")

        await second.refresh()
        XCTAssertEqual(calls, 2, "manual refresh must bypass the cache")
    }

    func testPresentationAggregatesMultiDayBasketSummaryAndFractions() {
        let basket = Array(ETFDescriptor.basket.prefix(4))
        let snapshots: [ETFShareSnapshot] = [
            // Day 1 (baseline)
            ETFShareSnapshot(code: "510310", observedDay: "2026-11-27", shares: 100e8),
            ETFShareSnapshot(code: "510300", observedDay: "2026-11-27", shares: 400e8),
            ETFShareSnapshot(code: "159919", observedDay: "2026-11-27", shares: 200e8),
            ETFShareSnapshot(code: "563360", observedDay: "2026-11-27", shares: 50e8),
            // Day 2 (latest): +10, -25, +0.002 (flat), +0 (flat)
            ETFShareSnapshot(code: "510310", observedDay: "2026-11-30", shares: 110e8),
            ETFShareSnapshot(code: "510300", observedDay: "2026-11-30", shares: 375e8),
            ETFShareSnapshot(code: "159919", observedDay: "2026-11-30", shares: 200.002e8),
            ETFShareSnapshot(code: "563360", observedDay: "2026-11-30", shares: 50e8)
        ]

        let presentation = ETFHoldingsPresentation.build(snapshots: snapshots, basket: basket)
        XCTAssertEqual(presentation.latestDay, "2026-11-30")
        XCTAssertEqual(presentation.effectiveBaselineDay, "2026-11-27")
        XCTAssertEqual(presentation.priorDays, ["2026-11-27"])
        XCTAssertEqual(presentation.coveredCount, 4)
        XCTAssertEqual(presentation.pairedCount, 4)
        XCTAssertEqual(presentation.totalSharesYi, 735.002, accuracy: 0.001)
        XCTAssertEqual(presentation.netDeltaYi ?? 0, -14.998, accuracy: 0.001)
        XCTAssertEqual(presentation.netDeltaPercent ?? 0, (-14.998 / 750.0) * 100, accuracy: 0.001)
        XCTAssertEqual(presentation.netDirection, .down)
        XCTAssertEqual(presentation.increasedCount, 1)
        XCTAssertEqual(presentation.decreasedCount, 1)
        XCTAssertEqual(presentation.unchangedCount, 2)
        XCTAssertTrue(presentation.hasAnyMeaningfulDelta)

        // Default: delta magnitude — movers by |Δ| desc, then flats by shares desc
        XCTAssertEqual(presentation.rows.map(\.code), ["510300", "510310", "159919", "563360"])
        XCTAssertEqual(presentation.rows[0].deltaFraction, 1.0, accuracy: 0.0001)
        XCTAssertEqual(presentation.rows[1].deltaFraction, 10.0 / 25.0, accuracy: 0.0001)
        XCTAssertEqual(presentation.rows[2].deltaFraction, 0.0, accuracy: 0.0001)
        XCTAssertEqual(presentation.rows[2].direction, .flat)
    }

    func testPresentationSortModes() {
        let basket = Array(ETFDescriptor.basket.prefix(4))
        let snapshots: [ETFShareSnapshot] = [
            ETFShareSnapshot(code: "510310", observedDay: "2026-11-27", shares: 100e8),
            ETFShareSnapshot(code: "510300", observedDay: "2026-11-27", shares: 400e8),
            ETFShareSnapshot(code: "159919", observedDay: "2026-11-27", shares: 200e8),
            ETFShareSnapshot(code: "563360", observedDay: "2026-11-27", shares: 50e8),
            ETFShareSnapshot(code: "510310", observedDay: "2026-11-30", shares: 112e8), // +12
            ETFShareSnapshot(code: "510300", observedDay: "2026-11-30", shares: 375e8), // -25
            ETFShareSnapshot(code: "159919", observedDay: "2026-11-30", shares: 200e8)  // 0; 563360 missing on latest
        ]

        let byInflow = ETFHoldingsPresentation.build(
            snapshots: snapshots,
            basket: basket,
            sort: ETFHoldingsPresentation.SortOrder(column: .delta, ascending: false, deltaStyle: .netInflow)
        )
        XCTAssertEqual(byInflow.rows.map(\.code), ["510310", "159919", "510300", "563360"])

        let byMagnitude = ETFHoldingsPresentation.build(
            snapshots: snapshots,
            basket: basket,
            sort: ETFHoldingsPresentation.SortOrder(column: .delta, ascending: false, deltaStyle: .magnitude)
        )
        XCTAssertEqual(byMagnitude.rows.map(\.code), ["510300", "510310", "159919", "563360"])

        let byShares = ETFHoldingsPresentation.build(
            snapshots: snapshots,
            basket: basket,
            sort: ETFHoldingsPresentation.SortOrder(column: .shares, ascending: false)
        )
        XCTAssertEqual(byShares.rows.map(\.code), ["510300", "159919", "510310", "563360"])

        let deltaAscending = ETFHoldingsPresentation.build(
            snapshots: snapshots,
            basket: basket,
            sort: ETFHoldingsPresentation.SortOrder(column: .delta, ascending: true, deltaStyle: .magnitude)
        )
        XCTAssertEqual(deltaAscending.rows.first?.code, "563360")
        XCTAssertEqual(deltaAscending.rows.last?.code, "510300")
    }

    func testPresentationThresholdBoundaryPreventsFalseDirection() {
        XCTAssertEqual(ETFHoldingsPresentation.classify(nil), .unavailable)
        XCTAssertEqual(ETFHoldingsPresentation.classify(0.0049), .flat)
        XCTAssertEqual(ETFHoldingsPresentation.classify(-0.0049), .flat)
        XCTAssertEqual(ETFHoldingsPresentation.classify(0.005), .up)
        XCTAssertEqual(ETFHoldingsPresentation.classify(-0.005), .down)
    }

    func testPresentationExplicitBaselineDayAndPartialCoverage() {
        let basket = Array(ETFDescriptor.basket.prefix(3))
        let snapshots: [ETFShareSnapshot] = [
            // Day 1 (Friday)
            ETFShareSnapshot(code: "510310", observedDay: "2026-11-27", shares: 100e8),
            ETFShareSnapshot(code: "510300", observedDay: "2026-11-27", shares: 400e8),
            ETFShareSnapshot(code: "159919", observedDay: "2026-11-27", shares: 200e8),
            // Day 2 (Saturday - identical shares to Friday)
            ETFShareSnapshot(code: "510310", observedDay: "2026-11-28", shares: 108e8),
            ETFShareSnapshot(code: "510300", observedDay: "2026-11-28", shares: 400e8),
            // 159919 missing on 2026-11-28
            // Day 3 (Monday)
            ETFShareSnapshot(code: "510310", observedDay: "2026-11-30", shares: 108e8),
            ETFShareSnapshot(code: "510300", observedDay: "2026-11-30", shares: 420e8)
            // 159919 missing on 2026-11-30
        ]

        // Default compares 2026-11-30 vs 2026-11-28: 510310 flat, 510300 +20, 159919 excluded from pairedCount
        let auto = ETFHoldingsPresentation.build(snapshots: snapshots, basket: basket)
        XCTAssertEqual(auto.effectiveBaselineDay, "2026-11-28")
        XCTAssertEqual(auto.coveredCount, 2)
        XCTAssertEqual(auto.pairedCount, 2)
        XCTAssertEqual(auto.netDeltaYi ?? 0, 20.0, accuracy: 0.001)
        let row159919 = auto.rows.first { $0.code == "159919" }
        XCTAssertEqual(row159919?.latestDay, "2026-11-27")
        XCTAssertTrue(row159919?.usesCustomDayPair == true)

        // Explicit baseline 2026-11-27 shows +8 for 510310 and +20 for 510300; 159919 has no 2026-11-30 snapshot
        let explicit = ETFHoldingsPresentation.build(snapshots: snapshots, basket: basket, selectedBaselineDay: "2026-11-27")
        XCTAssertEqual(explicit.effectiveBaselineDay, "2026-11-27")
        XCTAssertEqual(explicit.netDeltaYi ?? 0, 28.0, accuracy: 0.001)
        XCTAssertEqual(explicit.rows.first { $0.code == "510310" }?.deltaYi ?? 0, 8.0, accuracy: 0.001)
        XCTAssertNil(explicit.rows.first { $0.code == "159919" }?.sharesYi)
    }

    func testPresentationFirstDaySingleSnapshotSortsByTotalShares() {
        let snapshots: [ETFShareSnapshot] = [
            ETFShareSnapshot(code: "510310", observedDay: "2026-11-30", shares: 120e8),
            ETFShareSnapshot(code: "510300", observedDay: "2026-11-30", shares: 450e8)
        ]

        let presentation = ETFHoldingsPresentation.build(snapshots: snapshots)
        XCTAssertEqual(presentation.rows.count, ETFDescriptor.basket.count)
        XCTAssertNil(presentation.netDeltaYi)
        XCTAssertEqual(presentation.netDirection, .unavailable)
        XCTAssertFalse(presentation.hasAnyMeaningfulDelta)
        XCTAssertEqual(presentation.rows[0].code, "510300")
        XCTAssertEqual(presentation.rows[1].code, "510310")
        XCTAssertEqual(presentation.rows[0].sharesFraction, 1.0, accuracy: 0.0001)
    }

    @MainActor
    func testHoldingsMonitorAccumulatesDaysPersistsAndFlagsPartialErrors() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cacheURL = directory.appendingPathComponent("disclosed-holdings.json")

        let day1 = Date(timeIntervalSince1970: 1_796_000_000) // 2026-11-30 in UTC/CST
        let day2 = day1.addingTimeInterval(86_400)
        var currentNow = day1

        let monitor1 = HoldingsMonitor(cacheURL: cacheURL, now: { currentNow }) { day in
            Self.batch([ETFShareSnapshot(code: "510300", observedDay: day, shares: 400e8)])
        }
        await monitor1.load()
        XCTAssertEqual(monitor1.snapshots.count, 1)
        XCTAssertTrue(monitor1.etfError, "fewer than 20 basket ETFs should mark etfError")

        // Same day reload still fetches once to refresh IOPV premium, but not a second share snapshot write
        var reloadedCalls = 0
        let monitor1Reload = HoldingsMonitor(cacheURL: cacheURL, now: { currentNow }) { day in
            reloadedCalls += 1
            return Self.batch([ETFShareSnapshot(code: "510300", observedDay: day, shares: 405e8)])
        }
        await monitor1Reload.load()
        XCTAssertEqual(reloadedCalls, 1)
        XCTAssertEqual(monitor1Reload.snapshots.count, 1)

        // Next day loads fresh snapshots alongside cached day1 and updates full basket without error
        currentNow = day2
        let monitor2 = HoldingsMonitor(cacheURL: cacheURL, now: { currentNow }) { day in
            Self.batch(ETFDescriptor.basket.map { ETFShareSnapshot(code: $0.code, observedDay: day, shares: 410e8) })
        }
        await monitor2.load()
        XCTAssertFalse(monitor2.etfError)
        XCTAssertEqual(Set(monitor2.snapshots.map(\.observedDay)).count, 2)
        XCTAssertEqual(monitor2.snapshots.filter { $0.code == "510300" }.count, 2)
    }
}
