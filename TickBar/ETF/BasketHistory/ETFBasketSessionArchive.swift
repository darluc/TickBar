import Foundation

/// One finalized trading day of basket turnover with large / medium / small minute bands.
struct ETFBasketSessionArchive: Codable, Equatable, Sendable {
    static let schemaVersion = 1

    // Optional so existing TBH1 archives remain readable. Only the latest cloud day keeps these.
    var rows: [ETFDisplay.Row]?
    var items: [String: ETFItemDisplay]?
    var baseline: ETFBaseline?

    var hasPanel: Bool {
        guard let items, let rows, rows.count == ETFDescriptor.basket.count,
              Set(rows.map(\.code)) == Set(ETFDescriptor.names.keys) else { return false }
        return ETFDescriptor.basket.allSatisfy { items[$0.code]?.liveSlot == ETFTime.lastSlot }
    }

    func improves(_ old: Self) -> Bool {
        if coverageRatio != old.coverageRatio { return coverageRatio > old.coverageRatio }
        if hasPanel != old.hasPanel { return hasPanel }
        return (baseline?.items.count ?? -1) > (old.baseline?.items.count ?? -1)
    }

    mutating func capture(_ display: ETFDisplay) {
        rows = display.rows
        items = display.items.mapValues { item in
            var copy = ETFItemDisplay(code: item.code, name: item.name)
            copy.hasQuote = item.hasQuote
            copy.total = item.total
            copy.shareText = item.shareText
            copy.changeText = item.changeText
            copy.change = item.change
            copy.bars = item.bars
            copy.largeBars = item.largeBars
            copy.volumeBands = item.volumeBands
            return copy
        }
    }

    let schemaVersion: Int
    let sessionDay: String
    /// Indexed by `ETFTime` slot; nil when that minute has no basket turnover row.
    let minuteTotal: [Double?]
    let minuteLarge: [Double?]
    let minuteMedium: [Double?]
    let minuteSmall: [Double?]
    let dayTotal: Double
    let bandTotals: [Double]
    let referenceTurnover: Double
    let coveredTurnover: Double
    let coverageRatio: Double
    let inconsistentMinutes: Int
    let finalizedAt: Date
    /// Optional v1+ extensions (nil on older archives; decoded safely via `decodeIfPresent`).
    let minuteLargeBuy: [Double?]?
    let minuteLargeSell: [Double?]?
    let minuteNetBuy: [Double?]?
    let bandBuyTotals: [Double]?
    let bandSellTotals: [Double]?
    let indexClose: [Double?]?

    init(sessionDay: String, minuteTotal: [Double?], minuteLarge: [Double?], minuteMedium: [Double?],
         minuteSmall: [Double?], dayTotal: Double, bandTotals: [Double], classification: ETFBasketVolumeClassification,
         finalizedAt: Date = Date(),
         minuteLargeBuy: [Double?]? = nil,
         minuteLargeSell: [Double?]? = nil,
         minuteNetBuy: [Double?]? = nil,
         bandBuyTotals: [Double]? = nil,
         bandSellTotals: [Double]? = nil,
         indexClose: [Double?]? = nil) {
        self.schemaVersion = Self.schemaVersion
        self.sessionDay = sessionDay
        self.minuteTotal = minuteTotal
        self.minuteLarge = minuteLarge
        self.minuteMedium = minuteMedium
        self.minuteSmall = minuteSmall
        self.dayTotal = dayTotal
        self.bandTotals = bandTotals
        self.referenceTurnover = classification.referenceTurnover
        self.coveredTurnover = classification.coveredTurnover
        self.coverageRatio = classification.coverage
        self.inconsistentMinutes = classification.inconsistentMinutes
        self.finalizedAt = finalizedAt
        self.minuteLargeBuy = minuteLargeBuy
        self.minuteLargeSell = minuteLargeSell
        self.minuteNetBuy = minuteNetBuy
        self.bandBuyTotals = bandBuyTotals
        self.bandSellTotals = bandSellTotals
        self.indexClose = indexClose
    }

    static func build(minutes: [String: ETFMinuteSeries], trades: [String: [StockVolumeTrade]],
                      day: String, throughSlot: Int, dayTotal: Double) -> ETFBasketSessionArchive? {
        guard throughSlot >= 0 else { return nil }
        let bars = basketMinuteTotals(minutes: minutes, day: day, throughSlot: throughSlot)
        guard !bars.isEmpty else { return nil }
        let classified = ETFBasketVolumeClassification.classifyAll(
            minutes: minutes,
            trades: trades,
            day: day,
            basketThroughSlot: throughSlot,
            minuteThroughSlot: throughSlot
        )
        guard classified.large.count == bars.count else { return nil }
        let hasDir = classified.netBuy.contains { $0 != nil }
        let indexSeries = minutes[ETFDescriptor.indexCode].flatMap { series -> [Double?]? in
            guard series.day == day else { return nil }
            let slice = Array(series.close.prefix(throughSlot + 1))
            return slice.contains { $0 != nil } ? slice : nil
        }

        return ETFBasketSessionArchive(
            sessionDay: day,
            minuteTotal: bars.map { Optional.some($0) },
            minuteLarge: classified.large,
            minuteMedium: classified.medium,
            minuteSmall: classified.small,
            dayTotal: dayTotal,
            bandTotals: classified.bands.amounts,
            classification: classified.bands,
            finalizedAt: Date(),
            minuteLargeBuy: hasDir ? classified.largeBuy : nil,
            minuteLargeSell: hasDir ? classified.largeSell : nil,
            minuteNetBuy: hasDir ? classified.netBuy : nil,
            bandBuyTotals: classified.bands.hasDirectionalData ? classified.bands.buyAmounts : nil,
            bandSellTotals: classified.bands.hasDirectionalData ? classified.bands.sellAmounts : nil,
            indexClose: indexSeries
        )
    }

    private static func basketMinuteTotals(minutes: [String: ETFMinuteSeries], day: String, throughSlot: Int) -> [Double] {
        let covered = ETFDescriptor.basket.map(\.code).compactMap { code -> (String, ETFMinuteSeries)? in
            minutes[code].flatMap { $0.day == day ? (code, $0) : nil }
        }
        guard !covered.isEmpty else { return [] }
        var out = [Double](repeating: 0, count: throughSlot + 1)
        for (_, series) in covered {
            for slot in 0...throughSlot { out[slot] += series.amount[slot] ?? 0 }
        }
        return out
    }

    func toDisplay() -> ETFDisplay {
        var out = ETFDisplay()
        out.day = sessionDay
        out.quoteCount = ETFDescriptor.basket.count
        out.minuteCount = ETFDescriptor.basket.count
        out.total = dayTotal
        out.updated = finalizedAt
        out.bars = (0..<minuteTotal.count).map { minuteTotal[$0] ?? 0 }
        var sum = 0.0
        out.cumulative = out.bars.map { sum += $0; return sum }
        var bands = ETFBasketVolumeClassification()
        bands.amounts = bandTotals
        if let bandBuyTotals, bandBuyTotals.count == 3 { bands.buyAmounts = bandBuyTotals }
        if let bandSellTotals, bandSellTotals.count == 3 { bands.sellAmounts = bandSellTotals }
        bands.referenceTurnover = referenceTurnover
        bands.coveredTurnover = coveredTurnover
        bands.inconsistentMinutes = inconsistentMinutes
        if bands.hasData { out.volumeBands = bands }
        if minuteLarge.contains(where: { $0 != nil }) {
            out.largeBars = minuteLarge
            var running = 0.0
            out.largeCumulative = minuteLarge.map { value in
                guard let value else { return nil }
                running += value
                return running
            }
        }
        if minuteMedium.contains(where: { $0 != nil }) { out.mediumBars = minuteMedium }
        if minuteSmall.contains(where: { $0 != nil }) { out.smallBars = minuteSmall }
        if let minuteLargeBuy { out.largeBuyBars = minuteLargeBuy }
        if let minuteLargeSell { out.largeSellBars = minuteLargeSell }
        if let minuteNetBuy { out.totalNetBuyBars = minuteNetBuy }
        if let indexClose { out.index = indexClose }
        out.rows = rows ?? []
        out.items = items?.mapValues { item in
            var result = item
            var total = 0.0, large = 0.0
            result.cumulative = item.bars.map { total += $0; return total }
            result.largeCumulative = item.largeBars.map { value in
                guard let value else { return nil }
                large += value
                return large
            }
            return result
        } ?? [:]
        out.applyBaseline(baseline)
        return out
    }
}
