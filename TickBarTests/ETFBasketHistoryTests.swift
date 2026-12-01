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
}
