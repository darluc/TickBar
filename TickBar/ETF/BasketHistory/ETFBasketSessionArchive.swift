import Foundation

/// One finalized trading day of basket turnover with large / medium / small minute bands.
struct ETFBasketSessionArchive: Codable, Equatable, Sendable {
    static let schemaVersion = 1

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

    init(sessionDay: String, minuteTotal: [Double?], minuteLarge: [Double?], minuteMedium: [Double?],
         minuteSmall: [Double?], dayTotal: Double, bandTotals: [Double], classification: ETFBasketVolumeClassification,
         finalizedAt: Date = Date()) {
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
    }

    static func build(minutes: [String: ETFMinuteSeries], trades: [String: [StockVolumeTrade]],
                      day: String, throughSlot: Int, dayTotal: Double) -> ETFBasketSessionArchive? {
        guard throughSlot >= 0 else { return nil }
        let bars = basketMinuteTotals(minutes: minutes, day: day, throughSlot: throughSlot)
        guard !bars.isEmpty else { return nil }
        let bands = ETFBasketVolumeClassification.aggregate(minutes: minutes, trades: trades,
                                                            day: day, throughSlot: throughSlot)
        let triple = ETFBasketVolumeClassification.minuteBandAmounts(minutes: minutes, trades: trades,
                                                                       day: day, throughSlot: throughSlot)
        guard triple.large.count == bars.count else { return nil }
        return ETFBasketSessionArchive(
            sessionDay: day,
            minuteTotal: bars.map { Optional.some($0) },
            minuteLarge: triple.large,
            minuteMedium: triple.medium,
            minuteSmall: triple.small,
            dayTotal: dayTotal,
            bandTotals: bands.amounts,
            classification: bands,
            finalizedAt: Date()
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
        return out
    }
}
