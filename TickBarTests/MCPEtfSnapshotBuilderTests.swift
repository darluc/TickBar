import XCTest
@testable import TickBar

final class MCPEtfSnapshotBuilderTests: XCTestCase {
    @MainActor
    func testBuildsTurnoverHistoryAndTradeSizeBands() {
        var display = ETFDisplay()
        display.day = "2026-03-20"
        display.quoteCount = 20
        display.minuteCount = 18
        display.total = 3_000_000_000
        display.bars = [0, 0, 0]
        display.cumulative = [0, 500_000_000, 3_000_000_000]
        display.previousDay = "2026-03-19"
        display.averageDays = 10
        display.previous = ETFCurve(slots: [0, 2], values: [0, 2_000_000_000])
        display.average = ETFCurve(slots: [0, 2], values: [0, 2_500_000_000])
        display.pacePrevious = 3_000_000_000 / 2_000_000_000 - 1
        display.paceAverage = 3_000_000_000 / 2_500_000_000 - 1
        display.volumeBands = ETFBasketVolumeClassification(
            amounts: [1_000_000, 50_000_000, 200_000],
            coveredTurnover: 800_000_000,
            referenceTurnover: 1_000_000_000,
            inconsistentMinutes: 1
        )

        let snap = MCPEtfSnapshotBuilder.build(
            display: display,
            paused: false,
            refreshing: false,
            panelVisible: false,
            market: "open",
            statusText: "ok",
            warning: false,
            lastSuccessfulRefresh: nil
        )

        XCTAssertEqual(snap.turnoverStatistics.totalTurnoverYuan, 3_000_000_000)
        XCTAssertEqual(snap.turnoverStatistics.liveMinuteSlot, 2)
        XCTAssertEqual(snap.historicalComparison.referencePreviousYuan!, 2_000_000_000, accuracy: 1)
        XCTAssertEqual(snap.historicalComparison.referenceAverageYuan!, 2_500_000_000, accuracy: 1)
        XCTAssertNotNil(snap.tradeSizeBands)
        XCTAssertEqual(snap.tradeSizeBands?.hasDirectionalBreakdown, false)
        XCTAssertEqual(snap.tradeSizeBands?.large.turnoverYuan, 1_000_000)
        XCTAssertNil(snap.tradeSizeBands?.large.activeBuyYuan)
        XCTAssertNil(snap.tradeSizeBands?.large.activeSellYuan)
        XCTAssertNil(snap.tradeSizeBands?.large.netBuyYuan)
        XCTAssertEqual(snap.tradeSizeBands?.small.turnoverYuan, 200_000)
    }

    @MainActor
    func testBuildsDirectionalTradeSizeBandsWhenPresent() {
        var display = ETFDisplay()
        display.day = "2026-12-07"
        display.quoteCount = 20
        display.minuteCount = 20
        display.total = 1_000_000_000
        display.bars = [100_000_000]
        display.cumulative = [100_000_000]
        display.volumeBands = ETFBasketVolumeClassification(
            amounts: [500_000_000, 300_000_000, 200_000_000],
            buyAmounts: [320_000_000, 160_000_000, 90_000_000],
            sellAmounts: [180_000_000, 140_000_000, 110_000_000],
            coveredTurnover: 1_000_000_000,
            referenceTurnover: 1_000_000_000,
            inconsistentMinutes: 0
        )

        let snap = MCPEtfSnapshotBuilder.build(
            display: display,
            paused: false,
            refreshing: false,
            panelVisible: false,
            market: "open",
            statusText: "ok",
            warning: false,
            lastSuccessfulRefresh: nil
        )

        XCTAssertEqual(snap.tradeSizeBands?.hasDirectionalBreakdown, true)
        XCTAssertEqual(snap.tradeSizeBands?.large.activeBuyYuan, 320_000_000)
        XCTAssertEqual(snap.tradeSizeBands?.large.activeSellYuan, 180_000_000)
        XCTAssertEqual(snap.tradeSizeBands?.large.netBuyYuan, 140_000_000)
        XCTAssertEqual(snap.tradeSizeBands?.small.netBuyYuan, -20_000_000)
    }

    func testMCPEtfAnalysisBuilderAndDispatcherToolDiscovery() async throws {
        let count = ETFTime.slotCount
        var total = [Double?](repeating: 10_000_000, count: count)
        var large = [Double?](repeating: 4_000_000, count: count)
        var buy = [Double?](repeating: 2_500_000, count: count)
        var sell = [Double?](repeating: 1_500_000, count: count)
        for s in 215...225 {
            total[s] = 40_000_000
            large[s] = 30_000_000
            buy[s] = 22_000_000
            sell[s] = 8_000_000
        }
        let session = ETFBasketAnalysisSession(
            day: "2026-12-07",
            isLive: true,
            throughSlot: ETFTime.lastSlot,
            dayTotal: total.compactMap { $0 }.reduce(0, +),
            bandTotals: [large.compactMap { $0 }.reduce(0, +), 1_000_000_000, 500_000_000],
            bandBuyTotals: [buy.compactMap { $0 }.reduce(0, +), 500_000_000, 250_000_000],
            bandSellTotals: [sell.compactMap { $0 }.reduce(0, +), 500_000_000, 250_000_000],
            coverageRatio: 0.95,
            minuteTotal: total,
            minuteLarge: large,
            minuteMedium: [Double?](repeating: 4_000_000, count: count),
            minuteSmall: [Double?](repeating: 2_000_000, count: count),
            minuteLargeBuy: buy,
            minuteLargeSell: sell,
            minuteNetBuy: [Double?](repeating: nil, count: count),
            indexClose: [Double?](repeating: nil, count: count)
        )

        let compact = MCPEtfAnalysisBuilder.build(
            sessions: [session],
            shareSnapshots: [],
            historyEnabled: true,
            includeHeatmapCells: false
        )
        XCTAssertEqual(compact.selectedSessionDay, "2026-12-07")
        XCTAssertEqual(compact.singleDay?.hasDirectionalData, true)
        XCTAssertEqual(compact.singleDay?.regimePattern, "tailRaid")
        XCTAssertEqual(compact.intradayHabit5m.count, 48)
        XCTAssertNil(compact.heatmapRows)

        let withMatrix = MCPEtfAnalysisBuilder.build(
            sessions: [session],
            shareSnapshots: [],
            historyEnabled: true,
            includeHeatmapCells: true
        )
        XCTAssertEqual(withMatrix.heatmapRows?.count, 1)
        XCTAssertEqual(withMatrix.heatmapRows?.first?.cells.count, 48)

        // Verify dispatcher lists get_etf_basket_analysis
        let dispatcher = TickBarMCPDispatcher()
        let tools = await MainActor.run {
            TickBarMCPTools(quoteBroker: MCPQuoteBroker(orchestrator: ProviderOrchestrator(
                providers: [:],
                preferences: [:],
                extendedProviders: [],
                extendedPreference: .defaults
            )))
        }
        let reqData = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let (status, resData) = await dispatcher.handle(body: reqData, tools: tools)
        XCTAssertEqual(status, 200)
        let json = try JSONSerialization.jsonObject(with: resData) as? [String: Any]
        let result = json?["result"] as? [String: Any]
        let listedTools = (result?["tools"] as? [[String: Any]]) ?? []
        let names = Set(listedTools.compactMap { $0["name"] as? String })
        XCTAssertTrue(names.contains("get_etf_basket_analysis"))
    }
}
