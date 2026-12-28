import XCTest
import AppKit
import Combine
import GRDB
@testable import TickBar

final class PerformanceBenchmarkTests: XCTestCase {
    private func measureSeconds(iterations: Int = 1, _ block: () throws -> Void) rethrows -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            try block()
        }
        return CFAbsoluteTimeGetCurrent() - start
    }

    private func measureSecondsAsync(iterations: Int = 1, _ block: () async throws -> Void) async rethrows -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            try await block()
        }
        return CFAbsoluteTimeGetCurrent() - start
    }

    // MARK: - 1. Incremental Detail Row Parsing (20 ETFs x 4,800 rows + 20 new rows)

    func testIncrementalDetailParsingEquivalenceAndSpeedup() throws {
        var cachedRowsPerETF: [[String]] = []
        var incomingRowsPerETF: [[String]] = []
        for etfIdx in 0..<20 {
            var baseRows: [String] = []
            baseRows.reserveCapacity(4_800)
            let basePrice = 3.5 + Double(etfIdx) * 0.1
            for i in 0..<4_800 {
                let slotMinute = 570 + (i % 120)
                let h = slotMinute / 60
                let m = slotMinute % 60
                let s = (i * 7) % 60
                let side = (i % 3 == 0) ? 1 : 2
                let hands = 100 + (i % 400)
                let price = String(format: "%.3f", basePrice + Double(i % 20) * 0.001)
                baseRows.append(String(format: "%02d:%02d:%02d,%@,%d,3,%d", h, m, s, price, hands, side))
            }
            cachedRowsPerETF.append(baseRows)
            var incoming = Array(baseRows.suffix(200))
            incoming.append(String(format: "11:29:59,%.3f,500,1,2", basePrice))
            incomingRowsPerETF.append(incoming)
        }

        // Baseline: mergeDetailRows + parseDetailRows (full re-dedup + split)
        func baselineParse(_ cached: [String], _ incoming: [String]) -> [StockVolumeTrade] {
            var seen1 = Set<String>()
            var merged: [String] = []
            for r in cached where seen1.insert(r).inserted { merged.append(r) }
            for r in incoming where seen1.insert(r).inserted { merged.append(r) }
            var seen2 = Set<String>()
            return merged.compactMap { row in
                guard seen2.insert(row).inserted else { return nil }
                let f = row.split(separator: ",", omittingEmptySubsequences: false)
                guard f.count >= 5 else { return nil }
                let parts = f[0].split(separator: ":", omittingEmptySubsequences: false)
                guard f[0].count == 8, parts.count == 3,
                      let h = Int(parts[0]), let m = Int(parts[1]), let s = Int(parts[2]),
                      (0...23).contains(h), (0...59).contains(m), (0...59).contains(s) else { return nil }
                let minute = h * 60 + m
                let slot: Int?
                if minute == 565 { slot = 0 }
                else if (570..<690).contains(minute) { slot = ETFTime.slot(minuteOfDay: minute + 1) }
                else if minute == 690 && s == 0 { slot = 120 }
                else if (780..<900).contains(minute) { slot = ETFTime.slot(minuteOfDay: minute + 1) }
                else if minute == 900 && s == 0 { slot = 240 }
                else { slot = nil }
                guard let validSlot = slot,
                      let price = Double(f[1]), price.isFinite, price > 0,
                      let hands = Double(f[2]), hands.isFinite, hands > 0,
                      let side = Int(f[4]), [1, 2, 4].contains(side) else { return nil }
                return StockVolumeTrade(slot: validSlot, hands: hands, estimatedAmount: price * hands * 100, side: side)
            }
        }

        var caches = (0..<20).map { idx -> StockVolumeDetailCache in
            var c = StockVolumeDetailCache()
            c.merge(incoming: cachedRowsPerETF[idx])
            return c
        }

        // Verify exact equivalence against baseline
        for idx in 0..<20 {
            let expected = baselineParse(cachedRowsPerETF[idx], incomingRowsPerETF[idx])
            var updated = caches[idx]
            updated.merge(incoming: incomingRowsPerETF[idx])
            XCTAssertEqual(updated.trades, expected)
        }

        let baselineSec = measureSeconds(iterations: 5) {
            for idx in 0..<20 {
                _ = baselineParse(cachedRowsPerETF[idx], incomingRowsPerETF[idx])
            }
        }
        let optimizedSec = measureSeconds(iterations: 5) {
            for idx in 0..<20 {
                var c = caches[idx]
                c.merge(incoming: incomingRowsPerETF[idx])
                _ = c.trades
            }
        }
        let speedup = baselineSec / max(optimizedSec, 1e-9)
        print(String(format: "[Bench 1] Incremental detail parse (20x4800): baseline=%.2fms optimized=%.2fms speedup=%.1fx",
                     baselineSec * 1000, optimizedSec * 1000, speedup))
        XCTAssertGreaterThan(speedup, 20.0)
    }

    // MARK: - 2. 100k-Tick Basket Classification (20 ETFs x 5,000 trades)

    func testBasketClassificationEquivalenceAndSpeedup() throws {
        var minutes: [String: ETFMinuteSeries] = [:]
        var trades: [String: [StockVolumeTrade]] = [:]
        let day = "2026-12-07"

        for etf in ETFDescriptor.basket {
            var amt = [Double?](repeating: nil, count: ETFTime.slotCount)
            var cls = [Double?](repeating: nil, count: ETFTime.slotCount)
            var list: [StockVolumeTrade] = []
            list.reserveCapacity(5_000)
            for i in 0..<5_000 {
                let slot = i % ETFTime.slotCount
                let side = (i % 5 == 0) ? 1 : 2
                let est = (i % 7 == 0) ? 1_200_000.0 : ((i % 3 == 0) ? 200_000.0 : 40_000.0)
                list.append(StockVolumeTrade(slot: slot, hands: 100, estimatedAmount: est, side: side))
                amt[slot] = (amt[slot] ?? 0) + est
                cls[slot] = 3.5
            }
            minutes[etf.code] = ETFMinuteSeries(day: day, amount: amt, close: cls)
            trades[etf.code] = list
        }

        func baselineClassify() -> (ETFBasketVolumeClassification, [Double?], [Double?], [Double?], [Double?], [Double?], [Double?]) {
            let throughSlot = 240
            var out = ETFBasketVolumeClassification()
            var large = [Double?](repeating: nil, count: throughSlot + 1)
            var medium = [Double?](repeating: nil, count: throughSlot + 1)
            var small = [Double?](repeating: nil, count: throughSlot + 1)
            var largeBuy = [Double?](repeating: nil, count: throughSlot + 1)
            var largeSell = [Double?](repeating: nil, count: throughSlot + 1)
            var netBuy = [Double?](repeating: nil, count: throughSlot + 1)
            for code in Set(ETFDescriptor.basket.map(\.code)) {
                guard let series = minutes[code], series.day == day else { continue }
                let grouped = Dictionary(grouping: trades[code] ?? [], by: \.slot)
                for slot in 0...throughSlot {
                    guard let total = series.amount[slot], total > 0 else { continue }
                    out.referenceTurnover += total
                    let records = grouped[slot] ?? []
                    let dt = records.reduce(0) { $0 + $1.estimatedAmount }
                    guard !records.isEmpty, dt > 0, abs(dt - total) <= max(1, total * 1e-4) else { continue }
                    out.coveredTurnover += total
                    for trade in records {
                        out.amounts[trade.band.rawValue] += trade.estimatedAmount
                        if trade.side == 2 { out.buyAmounts[trade.band.rawValue] += trade.estimatedAmount }
                        else if trade.side == 1 { out.sellAmounts[trade.band.rawValue] += trade.estimatedAmount }
                    }
                }
            }
            for code in Set(ETFDescriptor.basket.map(\.code)) {
                guard let series = minutes[code], series.day == day else { continue }
                let grouped = Dictionary(grouping: trades[code] ?? [], by: \.slot)
                for slot in 0...throughSlot {
                    guard let total = series.amount[slot], total > 0 else { continue }
                    let records = grouped[slot] ?? []
                    let dt = records.reduce(0) { $0 + $1.estimatedAmount }
                    guard !records.isEmpty, dt > 0, abs(dt - total) <= max(1, total * 1e-4) else { continue }
                    var l = 0.0, m = 0.0, s = 0.0
                    for trade in records {
                        switch trade.band {
                        case .large: l += trade.estimatedAmount
                        case .medium: m += trade.estimatedAmount
                        case .small: s += trade.estimatedAmount
                        }
                    }
                    large[slot] = (large[slot] ?? 0) + l
                    medium[slot] = (medium[slot] ?? 0) + m
                    small[slot] = (small[slot] ?? 0) + s
                }
            }
            for code in Set(ETFDescriptor.basket.map(\.code)) {
                guard let series = minutes[code], series.day == day else { continue }
                let grouped = Dictionary(grouping: trades[code] ?? [], by: \.slot)
                for slot in 0...throughSlot {
                    guard let total = series.amount[slot], total > 0 else { continue }
                    let records = grouped[slot] ?? []
                    let dt = records.reduce(0) { $0 + $1.estimatedAmount }
                    guard !records.isEmpty, dt > 0, abs(dt - total) <= max(1, total * 1e-4) else { continue }
                    var lb = 0.0, ls = 0.0, net = 0.0
                    for trade in records {
                        if trade.side == 2 {
                            net += trade.estimatedAmount
                            if trade.band == .large { lb += trade.estimatedAmount }
                        } else if trade.side == 1 {
                            net -= trade.estimatedAmount
                            if trade.band == .large { ls += trade.estimatedAmount }
                        }
                    }
                    largeBuy[slot] = (largeBuy[slot] ?? 0) + lb
                    largeSell[slot] = (largeSell[slot] ?? 0) + ls
                    netBuy[slot] = (netBuy[slot] ?? 0) + net
                }
            }
            return (out, large, medium, small, largeBuy, largeSell, netBuy)
        }

        let base = baselineClassify()
        let opt = ETFBasketVolumeClassification.classifyAll(
            minutes: minutes, trades: trades, day: day, basketThroughSlot: 240, minuteThroughSlot: 240
        )
        XCTAssertEqual(opt.bands.referenceTurnover, base.0.referenceTurnover, accuracy: 1e-3)
        XCTAssertEqual(opt.bands.coveredTurnover, base.0.coveredTurnover, accuracy: 1e-3)
        XCTAssertEqual(opt.bands.amounts[0], base.0.amounts[0], accuracy: 1e-3)
        XCTAssertEqual(opt.bands.buyAmounts[0], base.0.buyAmounts[0], accuracy: 1e-3)
        XCTAssertEqual(opt.large[0] ?? -1, base.1[0] ?? -2, accuracy: 1e-3)
        XCTAssertEqual(opt.netBuy[0] ?? -1, base.6[0] ?? -2, accuracy: 1e-3)

        let baselineSec = measureSeconds(iterations: 3) { _ = baselineClassify() }
        let optimizedSec = measureSeconds(iterations: 3) {
            _ = ETFBasketVolumeClassification.classifyAll(
                minutes: minutes, trades: trades, day: day, basketThroughSlot: 240, minuteThroughSlot: 240
            )
        }
        let speedup = baselineSec / max(optimizedSec, 1e-9)
        print(String(format: "[Bench 2] 100k-tick classification: baseline=%.2fms optimized=%.2fms speedup=%.1fx",
                     baselineSec * 1000, optimizedSec * 1000, speedup))
        XCTAssertGreaterThan(speedup, 6.0)
    }

    // MARK: - 3. 60-Day ETFBasketHistoryStore Load All

    func testHistoryStoreLoadAllEquivalenceAndSpeedup() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("bench-hist-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ETFBasketHistoryStore(baseDirectory: tempDir)
        let cls = ETFBasketVolumeClassification()
        let arr = [Double?](repeating: 1_000_000, count: ETFTime.slotCount)
        for i in 1...60 {
            let day = String(format: "2026-10-%02d", i)
            let archive = ETFBasketSessionArchive(
                sessionDay: day, minuteTotal: arr, minuteLarge: arr, minuteMedium: arr, minuteSmall: arr,
                dayTotal: 241_000_000, bandTotals: [80_000_000, 80_000_000, 81_000_000], classification: cls
            )
            _ = try await store.save(archive)
        }

        // Baseline: per-day read of index.json + day file + LZFSE decompress
        let indexURL = tempDir.appendingPathComponent(ETFBasketHistoryIndex.fileName)
        let daysDir = tempDir.appendingPathComponent("days", isDirectory: true)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let baselineSec = try measureSeconds(iterations: 3) {
            let idxData = try Data(contentsOf: indexURL)
            let idx = try decoder.decode(ETFBasketHistoryIndex.self, from: idxData)
            var out: [ETFBasketSessionArchive] = []
            for entry in idx.days {
                let dIdxData = try Data(contentsOf: indexURL)
                _ = try decoder.decode(ETFBasketHistoryIndex.self, from: dIdxData)
                let blob = try Data(contentsOf: daysDir.appendingPathComponent(entry.fileName))
                out.append(try ETFBasketHistoryCompression.decompress(blob))
            }
            XCTAssertEqual(out.count, 60)
        }

        // Warm loadAll
        let firstLoad = try await store.loadAll()
        XCTAssertEqual(firstLoad.count, 60)
        let optimizedSec = try await measureSecondsAsync(iterations: 3) {
            let loaded = try await store.loadAll()
            XCTAssertEqual(loaded.count, 60)
        }
        let speedup = baselineSec / max(optimizedSec, 1e-9)
        print(String(format: "[Bench 3] 60-day history loadAll: baseline=%.2fms optimized=%.2fms speedup=%.1fx",
                     baselineSec * 1000, optimizedSec * 1000, speedup))
        XCTAssertGreaterThan(speedup, 30.0)
    }

    // MARK: - 4. Analysis Hover Sweep (240 slots)

    @MainActor
    func testAnalysisViewModelHoverSweepSpeedup() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("bench-vm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let db = try TickBar.Database(path: tempDir.appendingPathComponent("bench.sqlite").path)
        defer { try? db.dbPool.close() }
        let container = try DependencyContainer(database: db)
        let vm = ETFBasketAnalysisViewModel(container: container)

        var sessions: [ETFBasketAnalysisSession] = []
        let vals = [Double?](repeating: 20_000_000, count: ETFTime.slotCount)
        let dir = [Double?](repeating: 10_000_000, count: ETFTime.slotCount)
        for d in 1...20 {
            sessions.append(ETFBasketAnalysisSession(
                day: String(format: "2026-11-%02d", d),
                isLive: false,
                throughSlot: ETFTime.lastSlot,
                dayTotal: 4_820_000_000,
                bandTotals: [2_000_000_000, 1_820_000_000, 1_000_000_000],
                bandBuyTotals: [1_200_000_000, 0, 0],
                bandSellTotals: [800_000_000, 0, 0],
                coverageRatio: 1.0,
                minuteTotal: vals,
                minuteLarge: vals,
                minuteMedium: vals,
                minuteSmall: vals,
                minuteLargeBuy: dir,
                minuteLargeSell: dir,
                minuteNetBuy: dir,
                indexClose: vals
            ))
        }
        vm.setSessionsForTesting(sessions)

        let targetSession = sessions[0]
        XCTAssertEqual(vm.singleDayReport, ETFBasketAnalysisEngine.analyzeSingleDay(session: targetSession))
        XCTAssertEqual(vm.heatmapReport, ETFBasketAnalysisEngine.analyzeHeatmap(sessions: sessions, limit: 20))
        XCTAssertEqual(vm.heatmapReport.rows.count, 20)

        // Baseline: uncached recomputation on every hover tick (240 ticks)
        let baselineSec = measureSeconds {
            for _ in 0..<240 {
                _ = ETFBasketAnalysisEngine.analyzeSingleDay(session: targetSession)
                _ = ETFBasketAnalysisEngine.analyzeHeatmap(sessions: sessions, limit: 20)
            }
        }

        // Prime VM cache with 1 call, then sweep 240 hover slots
        _ = vm.singleDayReport
        _ = vm.heatmapReport
        let optimizedSec = measureSeconds {
            for slot in 0..<240 {
                vm.setHoverSlot(slot)
                _ = vm.singleDayReport
                _ = vm.heatmapReport
            }
        }
        let speedup = baselineSec / max(optimizedSec, 1e-9)
        print(String(format: "[Bench 4] 240-slot hover sweep: baseline=%.2fms optimized=%.2fms speedup=%.1fx",
                     baselineSec * 1000, optimizedSec * 1000, speedup))
        XCTAssertGreaterThan(speedup, 50.0)
    }

    // MARK: - 5. Menu Bar Ticker Image Compositing & Carousel Behavior

    @MainActor
    func testTickerViewFrameRenderSpeedupAndCarouselPreserveDwell() {
        let renderer = TickerRenderer(scheme: .east, showsQuoteCode: true, showsQuoteName: false)
        let sampleQuotes = (0..<6).map { i in
            TickerItem.quote(Quote(
                symbol: SymbolID(code: "AAPL\(i)", market: .us),
                name: "Apple \(i)",
                price: Decimal(225.50 + Double(i)),
                prevClose: Decimal(222.00),
                currency: .usd
            ))
        }
        let attr = renderer.render(items: sampleQuotes)
        let view = TickerView(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
        view.preferredTotalWidth = 280
        view.showsIcon = true
        view.setPaused(true)
        view.update(attributed: attr)

        let baselineSec = measureSeconds {
            for _ in 0..<120 {
                let img = view.defaultRenderImage()
                XCTAssertFalse(img.isTemplate)
            }
        }
        let optimizedSec = measureSeconds {
            for _ in 0..<120 {
                let img = view.renderImage()
                XCTAssertFalse(img.isTemplate)
                XCTAssertEqual(img.size.width, 280, accuracy: 0.1)
            }
        }
        let speedup = baselineSec / max(optimizedSec, 1e-9)
        print(String(format: "[Bench 5] 120-frame menu bar render: baseline=%.2fms optimized=%.2fms speedup=%.1fx",
                     baselineSec * 1000, optimizedSec * 1000, speedup))
        XCTAssertGreaterThan(speedup, 5.0)

        // Carousel pause & update sanity check
        let carousel = CarouselTickerView(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        carousel.dwell = 4
        carousel.update(items: [
            renderer.render(items: [sampleQuotes[0]]),
            renderer.render(items: [sampleQuotes[1]])
        ])
        carousel.setPaused(true)
        let cImg = carousel.renderImage()
        XCTAssertFalse(cImg.isTemplate)
        XCTAssertGreaterThan(cImg.size.width, 40)
        carousel.invalidateAnimation()
        view.invalidateAnimation()
    }

    // MARK: - 6. Hot-Path Repository Reads (Watchlist + Settings)

    func testRepositoryHotPathConsistencyAndSpeedup() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("bench-repo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let db = try TickBar.Database(path: tempDir.appendingPathComponent("repo.sqlite").path)
        defer { try? db.dbPool.close() }
        let settingsA = SettingsRepository(dbPool: db.dbPool)
        let settingsB = SettingsRepository(dbPool: db.dbPool)
        let watchlist = WatchlistRepository(dbPool: db.dbPool, settingsRepo: settingsA)

        try settingsA.set(SettingsRepository.Keys.quoteRefreshInterval, "5")
        XCTAssertEqual(settingsB.string(SettingsRepository.Keys.quoteRefreshInterval), "5")
        try settingsA.set(SettingsRepository.Keys.quoteRefreshInterval, "10")
        XCTAssertEqual(settingsB.string(SettingsRepository.Keys.quoteRefreshInterval), "10")

        for i in 0..<15 {
            try watchlist.upsert(WatchItem(symbol: SymbolID(code: "6000\(String(format: "%02d", i))", market: .a), name: "Stock \(i)", order: i))
        }
        XCTAssertEqual(try watchlist.all().count, 15)

        struct BenchWatchRow: Decodable, FetchableRecord {
            let id: String
            let code: String
            let market: String
            let name: String
            let order: Int
            let inTicker: Bool
            let createdAt: Date
            let watchlistId: String
        }

        // Baseline: direct SQLite queries + model decoding (4 watchlist + 10 settings per tick x 100 ticks)
        let baselineSec = try measureSeconds(iterations: 100) {
            for _ in 0..<4 {
                let rows = try db.dbPool.read {
                    try BenchWatchRow.fetchAll($0, sql: "SELECT * FROM watchItem ORDER BY \"order\" ASC, createdAt ASC")
                }
                XCTAssertEqual(rows.count, 15)
            }
            for _ in 0..<10 {
                _ = try db.dbPool.read { try String.fetchOne($0, sql: "SELECT value FROM appSetting WHERE key = ?", arguments: [SettingsRepository.Keys.quoteRefreshInterval]) }
            }
        }

        // Warm once
        _ = try watchlist.all()
        _ = settingsA.string(SettingsRepository.Keys.quoteRefreshInterval)

        let optimizedSec = try measureSeconds(iterations: 100) {
            for _ in 0..<4 {
                _ = try watchlist.all()
            }
            for _ in 0..<10 {
                _ = settingsA.string(SettingsRepository.Keys.quoteRefreshInterval)
            }
        }
        let speedup = baselineSec / max(optimizedSec, 1e-9)
        print(String(format: "[Bench 6] 100-tick repo reads: baseline=%.2fms optimized=%.2fms speedup=%.1fx",
                     baselineSec * 1000, optimizedSec * 1000, speedup))
        XCTAssertGreaterThan(speedup, 30.0)
    }

    // MARK: - 7. Cached Formatter & Zero-Alloc Time Parsing Equivalence and Speedup

    func testFormatterAndClockCachingEquivalenceAndSpeedup() {
        var nyCal = Calendar(identifier: .gregorian)
        nyCal.timeZone = Market.us.timeZone
        let sampleDate = nyCal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 10, minute: 30))!
        let value = Decimal(1234.56)
        let stamp = Substring("2026-12-07 10:15")
        let shanghaiZone = TimeZone(identifier: "Asia/Shanghai")!
        let posixLocale = Locale(identifier: "en_US_POSIX")

        func baselineFormatParseAndStatus() -> (String, String, Int, MarketStatus) {
            let nf = NumberFormatter()
            nf.minimumFractionDigits = 2
            nf.maximumFractionDigits = 2
            nf.groupingSeparator = ","
            nf.usesGroupingSeparator = true
            nf.numberStyle = .decimal
            let formatted = "$" + (nf.string(from: NSDecimalNumber(decimal: value)) ?? "\(value)")

            let df = DateFormatter()
            df.locale = posixLocale
            df.timeZone = shanghaiZone
            df.dateFormat = "yyyy-MM-dd HH:mm"
            var parsedDay = ""
            var parsedSlot = -1
            if let parsedDate = df.date(from: String(stamp)) {
                var shCal = Calendar(identifier: .gregorian)
                shCal.timeZone = shanghaiZone
                let dc = shCal.dateComponents([.year, .month, .day, .hour, .minute], from: parsedDate)
                parsedDay = String(format: "%04d-%02d-%02d", dc.year ?? 0, dc.month ?? 0, dc.day ?? 0)
                parsedSlot = ETFTime.slot(hour: dc.hour ?? 0, minute: dc.minute ?? 0) ?? -1
            }

            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = Market.us.timeZone
            let comps = cal.dateComponents([.weekday, .hour, .minute], from: sampleDate)
            let status: MarketStatus
            if comps.weekday == 1 || comps.weekday == 7 {
                status = .closed
            } else {
                let mins = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
                status = (570..<960).contains(mins) ? .open : .closed
            }
            return (formatted, parsedDay, parsedSlot, status)
        }

        let expected = baselineFormatParseAndStatus()
        let optParsed = ETFTime.parse(stamp)
        XCTAssertEqual(Currency.usd.format(value), expected.0)
        XCTAssertEqual(optParsed.map { String($0.day) }, expected.1)
        XCTAssertEqual(optParsed?.slot, expected.2)
        XCTAssertEqual(MarketClock.shared.status(.us, at: sampleDate), expected.3)

        let baselineSec = measureSeconds(iterations: 2_000) {
            _ = baselineFormatParseAndStatus()
        }
        let optimizedSec = measureSeconds(iterations: 2_000) {
            _ = Currency.usd.format(value)
            _ = ETFTime.parse(stamp)
            _ = MarketClock.shared.status(.us, at: sampleDate)
        }
        let speedup = baselineSec / max(optimizedSec, 1e-9)
        print(String(format: "[Bench 7] 2000x Formatter+Parse+Clock: baseline=%.2fms optimized=%.2fms speedup=%.1fx",
                     baselineSec * 1000, optimizedSec * 1000, speedup))
        // Hosted macOS runners vary widely; equivalence above is the gate, speedup only guards regressions.
        XCTAssertGreaterThan(speedup, 5.0)
    }

    // MARK: - 8. Sparkline Slot Isolation & Idle Zero Wakeups

    @MainActor
    func testSparklineSlotIsolationAndIdleZeroWakeups() {
        let store = SparklineStore()
        var symbols: [SymbolID] = []
        var legacyBroadcastInvalidations = 0
        var isolatedSlotInvalidations = 0
        var cancellables = Set<AnyCancellable>()

        for i in 0..<100 {
            let sym = SymbolID(code: "SYM\(i)", market: .us)
            symbols.append(sym)
            // Legacy pattern: 100 row views observing the singleton store's objectWillChange
            store.objectWillChange
                .sink { _ in legacyBroadcastInvalidations += 1 }
                .store(in: &cancellables)
            // Optimized pattern: each row subscribes only to its dedicated SparklineSymbolSlot
            store.slot(for: sym).objectWillChange
                .sink { _ in isolatedSlotInvalidations += 1 }
                .store(in: &cancellables)
        }

        for (i, sym) in symbols.enumerated() {
            let quote = Quote(
                symbol: sym,
                name: "Symbol \(i)",
                price: Decimal(101 + i),
                prevClose: Decimal(100 + i),
                currency: .usd,
                sparklineHistory: [100.0 + Double(i), 101.0 + Double(i)]
            )
            store.record(quote: quote)
        }

        let reduction = Double(legacyBroadcastInvalidations) / Double(max(isolatedSlotInvalidations, 1))
        print(String(format: "[Bench 8] 100-symbol Sparkline invalidations: legacy=%d isolated=%d reduction=%.1fx",
                     legacyBroadcastInvalidations, isolatedSlotInvalidations, reduction))
        XCTAssertEqual(isolatedSlotInvalidations, 100)
        XCTAssertGreaterThanOrEqual(legacyBroadcastInvalidations, 10_000)
        XCTAssertGreaterThanOrEqual(reduction, 100.0)

        // Idle wakeup check: paused TickerView & dwelling CarouselTickerView emit 0 frames
        let renderer = TickerRenderer(scheme: .east, showsQuoteCode: true, showsQuoteName: false)
        let attr = renderer.render(items: [
            .quote(Quote(symbol: symbols[0], name: "S0", price: Decimal(101), prevClose: Decimal(100), currency: .usd))
        ])

        var idleFrames = 0
        let ticker = TickerView(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        ticker.update(attributed: attr)
        ticker.setPaused(true)
        ticker.onContentChanged = { idleFrames += 1 }

        let carousel = CarouselTickerView(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        carousel.dwell = 4
        carousel.update(items: [attr, attr])
        carousel.onContentChanged = { idleFrames += 1 }

        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        XCTAssertEqual(idleFrames, 0)
        ticker.invalidateAnimation()
        carousel.invalidateAnimation()
    }
}
