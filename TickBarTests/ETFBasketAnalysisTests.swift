import XCTest
@testable import TickBar

final class ETFBasketAnalysisTests: XCTestCase {
    func testDirectionalClassificationAndArchiveBackwardCompatibility() throws {
        let code = ETFDescriptor.basket[0].code
        var minuteSeries = ETFMinuteSeries(
            day: "2026-12-07",
            amount: [Double?](repeating: nil, count: ETFTime.slotCount),
            close: [Double?](repeating: nil, count: ETFTime.slotCount)
        )
        minuteSeries.amount[0] = 2_600_000
        minuteSeries.amount[1] = 1_500_000

        var indexSeries = ETFMinuteSeries(
            day: "2026-12-07",
            amount: [Double?](repeating: nil, count: ETFTime.slotCount),
            close: [Double?](repeating: nil, count: ETFTime.slotCount)
        )
        indexSeries.close[0] = 3300.0
        indexSeries.close[1] = 3305.5

        var minutes: [String: ETFMinuteSeries] = [ETFDescriptor.indexCode: indexSeries]
        for etf in ETFDescriptor.basket {
            minutes[etf.code] = etf.code == code
                ? minuteSeries
                : ETFMinuteSeries(
                    day: "2026-12-07",
                    amount: [Double?](repeating: nil, count: ETFTime.slotCount),
                    close: [Double?](repeating: nil, count: ETFTime.slotCount)
                )
        }

        let trades: [String: [StockVolumeTrade]] = [
            code: [
                StockVolumeTrade(slot: 0, hands: 1, estimatedAmount: 1_500_000, side: 2), // large buy
                StockVolumeTrade(slot: 0, hands: 1, estimatedAmount: 1_000_000, side: 1), // large sell
                StockVolumeTrade(slot: 0, hands: 1, estimatedAmount: 100_000, side: 2),   // medium buy
                StockVolumeTrade(slot: 1, hands: 1, estimatedAmount: 1_200_000, side: 2), // large buy
                StockVolumeTrade(slot: 1, hands: 1, estimatedAmount: 300_000, side: 4)    // medium neutral
            ]
        ]

        let bands = ETFBasketVolumeClassification.aggregate(minutes: minutes, trades: trades, day: "2026-12-07", throughSlot: 1)
        XCTAssertEqual(bands.buyAmounts[0], 2_700_000)
        XCTAssertEqual(bands.sellAmounts[0], 1_000_000)
        XCTAssertEqual(bands.largeNetBuy, 1_700_000)

        let archive = try XCTUnwrap(
            ETFBasketSessionArchive.build(minutes: minutes, trades: trades, day: "2026-12-07", throughSlot: 1, dayTotal: 4_100_000)
        )
        let blob = try ETFBasketHistoryCompression.compress(archive)
        let decoded = try ETFBasketHistoryCompression.decompress(blob)
        XCTAssertEqual(decoded.minuteLargeBuy ?? [], [1_500_000, 1_200_000])
        XCTAssertEqual(decoded.minuteLargeSell ?? [], [1_000_000, 0.0])
        XCTAssertEqual(decoded.indexClose ?? [], [3300.0, 3305.5])

        // Legacy v1 JSON without optional directional / index fields must still decode cleanly
        let legacyJSON = Data("""
        {
          "schemaVersion": 1,
          "sessionDay": "2026-12-01",
          "minuteTotal": [1000.0, 2000.0],
          "minuteLarge": [600.0, 1200.0],
          "minuteMedium": [300.0, 500.0],
          "minuteSmall": [100.0, 300.0],
          "dayTotal": 3000.0,
          "bandTotals": [1800.0, 800.0, 400.0],
          "referenceTurnover": 3000.0,
          "coveredTurnover": 3000.0,
          "coverageRatio": 1.0,
          "inconsistentMinutes": 0,
          "finalizedAt": "2026-12-01T07:05:00Z"
        }
        """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let legacy = try decoder.decode(ETFBasketSessionArchive.self, from: legacyJSON)
        XCTAssertNil(legacy.minuteLargeBuy)
        XCTAssertNil(legacy.bandBuyTotals)
        XCTAssertNil(legacy.indexClose)
    }

    func testSingleDayPulseDetectionLunchBoundaryAndRegimeClassification() {
        let count = ETFTime.slotCount
        var total = [Double?](repeating: 20_000_000, count: count)
        var large = [Double?](repeating: 5_000_000, count: count)
        var medium = [Double?](repeating: 10_000_000, count: count)
        var small = [Double?](repeating: 5_000_000, count: count)
        var largeBuy = [Double?](repeating: 2_500_000, count: count)
        var largeSell = [Double?](repeating: 2_500_000, count: count)
        var index = [Double?](repeating: 3300.0, count: count)

        // Lunch boundary check: slots 119..122 active, must stay split across 120 (11:30) and 121 (13:01)
        for s in 119...122 {
            total[s] = 80_000_000
            large[s] = 55_000_000
            medium[s] = 15_000_000
            small[s] = 10_000_000
            largeBuy[s] = 45_000_000
            largeSell[s] = 10_000_000
        }

        // Closing tail raid (slots 225...235) dominating day large share
        for s in 225...235 {
            total[s] = 150_000_000
            large[s] = 120_000_000
            medium[s] = 20_000_000
            small[s] = 10_000_000
            largeBuy[s] = 100_000_000
            largeSell[s] = 20_000_000
            index[s] = 3300.0 + Double(s - 224) * 1.5
        }

        let session = ETFBasketAnalysisSession(
            day: "2026-12-07",
            isLive: false,
            throughSlot: ETFTime.lastSlot,
            dayTotal: total.compactMap { $0 }.reduce(0, +),
            bandTotals: [
                large.compactMap { $0 }.reduce(0, +),
                medium.compactMap { $0 }.reduce(0, +),
                small.compactMap { $0 }.reduce(0, +)
            ],
            bandBuyTotals: [largeBuy.compactMap { $0 }.reduce(0, +), 0, 0],
            bandSellTotals: [largeSell.compactMap { $0 }.reduce(0, +), 0, 0],
            coverageRatio: 1.0,
            minuteTotal: total,
            minuteLarge: large,
            minuteMedium: medium,
            minuteSmall: small,
            minuteLargeBuy: largeBuy,
            minuteLargeSell: largeSell,
            minuteNetBuy: [Double?](repeating: nil, count: count),
            indexClose: index
        )

        let report = ETFBasketAnalysisEngine.analyzeSingleDay(session: session)
        XCTAssertEqual(report.pattern, .tailRaid)
        XCTAssertTrue(report.hasDirectionalData)
        XCTAssertGreaterThan(report.largeNetBuyYi ?? 0, 0)

        // Ensure no pulse spans across slot 120 -> 121
        for pulse in report.pulses {
            XCTAssertFalse(pulse.startSlot <= 120 && pulse.endSlot >= 121, "pulse cluster must not bridge lunch break")
        }
        let closingPulse = report.pulses.first { $0.startSlot == 225 }
        XCTAssertEqual(closingPulse?.endSlot, 235)
        XCTAssertEqual(closingPulse?.durationMinutes, 11)
        XCTAssertGreaterThan(closingPulse?.indexDelta ?? 0, 0)
    }

    func testMultiDayCrossValidationAlignmentAndFlowRegimes() {
        func makeSession(day: String, largeYi: Double, totalYi: Double) -> ETFBasketAnalysisSession {
            let l = largeYi * 1e8
            let rest = max(totalYi - largeYi, 0) * 1e8
            return ETFBasketAnalysisSession(
                day: day,
                isLive: false,
                throughSlot: 1,
                dayTotal: totalYi * 1e8,
                bandTotals: [l, rest * 0.5, rest * 0.5],
                bandBuyTotals: [l * 0.65, 0, 0],
                bandSellTotals: [l * 0.35, 0, 0],
                coverageRatio: 1.0,
                minuteTotal: [totalYi * 0.5e8, totalYi * 0.5e8],
                minuteLarge: [l * 0.5, l * 0.5],
                minuteMedium: [rest * 0.25, rest * 0.25],
                minuteSmall: [rest * 0.25, rest * 0.25],
                minuteLargeBuy: [l * 0.325, l * 0.325],
                minuteLargeSell: [l * 0.175, l * 0.175],
                minuteNetBuy: [nil, nil],
                indexClose: [nil, nil]
            )
        }

        let sessions = [
            makeSession(day: "2026-12-01", largeYi: 100, totalYi: 200), // high large -> matched with 12-02 snapshot (+5 亿份) -> accumulation
            makeSession(day: "2026-12-02", largeYi: 120, totalYi: 230), // high large -> matched with 12-03 snapshot (0 亿份) -> churn
            makeSession(day: "2026-12-03", largeYi: 40, totalYi: 140),  // low large -> matched with 12-04 snapshot (-2 亿份) -> quietOutflow
            makeSession(day: "2026-12-04", largeYi: 35, totalYi: 120)   // low large -> matched with 12-05 snapshot (+0.1 亿份) -> quietWait
        ]

        var snapshots: [ETFShareSnapshot] = []
        let perETFPerDay: [(String, Double)] = [
            ("2026-12-01", 10.0e8),
            ("2026-12-02", 10.25e8), // +0.25 * 20 = +5.0 亿份
            ("2026-12-03", 10.25e8), // 0 亿份
            ("2026-12-04", 10.15e8), // -0.1 * 20 = -2.0 亿份
            ("2026-12-05", 10.155e8) // +0.005 * 20 = +0.1 亿份
        ]
        for (day, perETF) in perETFPerDay {
            for etf in ETFDescriptor.basket {
                snapshots.append(ETFShareSnapshot(code: etf.code, observedDay: day, shares: perETF))
            }
        }

        let nextDayReport = ETFBasketAnalysisEngine.analyzeMultiDay(
            sessions: sessions,
            shareSnapshots: snapshots,
            alignment: .nextDay
        )
        let byDay = Dictionary(uniqueKeysWithValues: nextDayReport.rows.map { ($0.day, $0) })
        XCTAssertEqual(byDay["2026-12-01"]?.matchedShareDay, "2026-12-02")
        XCTAssertEqual(byDay["2026-12-01"]?.regime, .netAccumulation)
        XCTAssertEqual(byDay["2026-12-02"]?.regime, .intradayChurn)
        XCTAssertEqual(byDay["2026-12-03"]?.regime, .quietOutflow)
        XCTAssertEqual(byDay["2026-12-04"]?.regime, .quietWait)

        let sameDayReport = ETFBasketAnalysisEngine.analyzeMultiDay(
            sessions: sessions,
            shareSnapshots: snapshots,
            alignment: .sameDay
        )
        let sameByDay = Dictionary(uniqueKeysWithValues: sameDayReport.rows.map { ($0.day, $0) })
        XCTAssertEqual(sameByDay["2026-12-01"]?.regime, .unpaired)
        XCTAssertEqual(sameByDay["2026-12-02"]?.matchedShareDay, "2026-12-02")
        XCTAssertEqual(sameByDay["2026-12-02"]?.regime, .netAccumulation)
    }

    func testHeatmapBucketMappingAndDrillDown() {
        XCTAssertEqual(ETFBasketAnalysisEngine.bucketSlots(0), 0...5)
        XCTAssertEqual(ETFBasketAnalysisEngine.bucketSlots(23), 116...120)
        XCTAssertEqual(ETFBasketAnalysisEngine.bucketSlots(24), 121...125)
        XCTAssertEqual(ETFBasketAnalysisEngine.bucketSlots(47), 236...240)

        var total = [Double?](repeating: 10_000_000, count: ETFTime.slotCount)
        var large = [Double?](repeating: 2_000_000, count: ETFTime.slotCount)
        var medium = [Double?](repeating: 5_000_000, count: ETFTime.slotCount)
        var small = [Double?](repeating: 3_000_000, count: ETFTime.slotCount)
        for s in 121...125 {
            total[s] = 40_000_000
            large[s] = 30_000_000
        }

        let session = ETFBasketAnalysisSession(
            day: "2026-12-07",
            isLive: false,
            throughSlot: ETFTime.lastSlot,
            dayTotal: total.compactMap { $0 }.reduce(0, +),
            bandTotals: [large.compactMap { $0 }.reduce(0, +), medium.compactMap { $0 }.reduce(0, +), small.compactMap { $0 }.reduce(0, +)],
            bandBuyTotals: nil,
            bandSellTotals: nil,
            coverageRatio: 1.0,
            minuteTotal: total,
            minuteLarge: large,
            minuteMedium: medium,
            minuteSmall: small,
            minuteLargeBuy: [Double?](repeating: nil, count: ETFTime.slotCount),
            minuteLargeSell: [Double?](repeating: nil, count: ETFTime.slotCount),
            minuteNetBuy: [Double?](repeating: nil, count: ETFTime.slotCount),
            indexClose: [Double?](repeating: nil, count: ETFTime.slotCount)
        )

        let heatmap = ETFBasketAnalysisEngine.analyzeHeatmap(sessions: [session])
        XCTAssertEqual(heatmap.rows.count, 1)
        XCTAssertEqual(heatmap.rows[0].cells.count, 48)
        let bucket24 = heatmap.rows[0].cells[24]
        XCTAssertEqual(bucket24.largeYuan, 150_000_000)
        XCTAssertEqual(bucket24.largeRatio ?? 0, 0.75, accuracy: 0.0001)

        let drill = ETFBasketAnalysisEngine.drillDownMinutes(session: session, bucket: 24)
        XCTAssertEqual(drill.map(\.slot), [121, 122, 123, 124, 125])
        XCTAssertEqual(drill[0].largeYuan, 30_000_000)
    }

    func testHeatmapMarginalMetricsExcludeNilDirectionAndUnelapsedBuckets() {
        func makeSession(day: String, throughSlot: Int, buy24: Double?, sell24: Double?, largeVal: Double, totalVal: Double) -> ETFBasketAnalysisSession {
            let count = throughSlot + 1
            var total = [Double?](repeating: totalVal, count: count)
            var large = [Double?](repeating: largeVal, count: count)
            let medium = [Double?](repeating: totalVal - largeVal, count: count)
            let small = [Double?](repeating: 0, count: count)
            var largeBuy = [Double?](repeating: nil, count: count)
            var largeSell = [Double?](repeating: nil, count: count)
            if let buy24, let sell24 {
                for s in 121...min(125, throughSlot) {
                    largeBuy[s] = buy24
                    largeSell[s] = sell24
                }
            }
            if count > 125 {
                total[125] = totalVal
                large[125] = largeVal
            }
            return ETFBasketAnalysisSession(
                day: day,
                isLive: false,
                throughSlot: throughSlot,
                dayTotal: total.compactMap { $0 }.reduce(0, +),
                bandTotals: [large.compactMap { $0 }.reduce(0, +), medium.compactMap { $0 }.reduce(0, +), 0],
                bandBuyTotals: nil,
                bandSellTotals: nil,
                coverageRatio: 1.0,
                minuteTotal: total,
                minuteLarge: large,
                minuteMedium: medium,
                minuteSmall: small,
                minuteLargeBuy: largeBuy,
                minuteLargeSell: largeSell,
                minuteNetBuy: [Double?](repeating: nil, count: count),
                indexClose: [Double?](repeating: nil, count: count)
            )
        }

        // Legacy session without directional data (full day)
        let legacy = makeSession(day: "2026-12-04", throughSlot: ETFTime.lastSlot, buy24: nil, sell24: nil, largeVal: 20_000_000, totalVal: 100_000_000)
        // Directional session ending at slot 130 (bucket 24 covered; bucket 30 unelapsed for this session, though covered in legacy)
        let dirFull = makeSession(day: "2026-12-07", throughSlot: ETFTime.lastSlot, buy24: 40_000_000, sell24: 10_000_000, largeVal: 60_000_000, totalVal: 100_000_000)

        let report = ETFBasketAnalysisEngine.analyzeHeatmap(sessions: [dirFull, legacy])
        // Bucket 24 ratio mean = (0.20 + 0.60) / 2 = 0.40
        XCTAssertEqual(report.marginalMeanRatio[24] ?? -1, 0.40, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(report.peakMarginalRatio, 0.40)

        // Bucket 24 directional mean must NOT be diluted by legacy session's nil direction:
        // Only dirFull contributes: (40M - 10M) * 5 slots = 150M
        XCTAssertEqual(report.marginalMeanNetBuy[24] ?? 0, 150_000_000, accuracy: 1)
        XCTAssertEqual(report.maxAbsMarginalNetBuy, 150_000_000, accuracy: 1)

        // Bucket 10 has no directional data in either session -> remains nil
        XCTAssertNil(report.marginalMeanNetBuy[10])
    }

    @MainActor
    func testAnalysisSurfaceKeepsETFMonitorPollingWhenPopoverCloses() async {
        final class StubWorker: ETFRefreshing, @unchecked Sendable {
            func refresh() async -> ETFOutcome { ETFOutcome() }
        }
        let monitor = ETFMonitor(worker: StubWorker(), interval: 0.05, marketStatus: { .open })
        monitor.selectedPage = false
        monitor.setVisible(.analysis, true)
        XCTAssertTrue(monitor.isPolling, "analysis window must keep live polling even when watchlist tab is active")
        monitor.setVisible(.analysis, false)
        XCTAssertFalse(monitor.isPolling)
    }
}
