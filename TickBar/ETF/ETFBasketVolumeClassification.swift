import Foundation

/// Basket-level turnover split by `StockVolumeBand`, using today's trade-detail snapshot.
/// Reconciles each minute's detail volume to the minute series; sums amounts in CNY.
struct ETFBasketVolumeClassification: Equatable, Sendable {
    /// Amounts in yuan: large / medium / small.
    var amounts: [Double] = [0, 0, 0]
    /// Active buy (`side == 2`) and sell (`side == 1`) amounts in yuan: large / medium / small.
    var buyAmounts: [Double] = [0, 0, 0]
    var sellAmounts: [Double] = [0, 0, 0]
    /// Basket turnover covered by classified minutes (yuan).
    var coveredTurnover: Double = 0
    /// Total turnover in classified minutes from minute series (yuan).
    var referenceTurnover: Double = 0
    /// Minutes with detail present but volume mismatch.
    var inconsistentMinutes = 0

    var hasData: Bool { referenceTurnover > 0 }
    var largeNetBuy: Double { buyAmounts[0] - sellAmounts[0] }
    var totalNetBuy: Double { zip(buyAmounts, sellAmounts).reduce(0) { $0 + ($1.0 - $1.1) } }
    var hasDirectionalData: Bool { buyAmounts.contains { $0 > 0 } || sellAmounts.contains { $0 > 0 } }

    /// Coverage of turnover in the computed range.
    var coverage: Double {
        guard referenceTurnover > 0 else { return 0 }
        return coveredTurnover / referenceTurnover
    }

    static func aggregate(minutes: [String: ETFMinuteSeries], trades: [String: [StockVolumeTrade]],
                          day: String, throughSlot: Int) -> ETFBasketVolumeClassification {
        guard throughSlot >= 0 else { return ETFBasketVolumeClassification() }
        let codes = Set(ETFDescriptor.basket.map(\.code))
        var out = ETFBasketVolumeClassification()
        for code in codes {
            guard let series = minutes[code], series.day == day else { continue }
            let grouped = Dictionary(grouping: trades[code] ?? [], by: \.slot)
            for slot in 0...throughSlot {
                guard let total = series.amount[slot], total > 0 else { continue }
                out.referenceTurnover += total
                let records = grouped[slot] ?? []
                let detailTurnover = records.reduce(0) { $0 + $1.estimatedAmount }
                guard records.isEmpty == false, detailTurnover > 0,
                      Self.matches(detailTurnover, total) else {
                    if !records.isEmpty { out.inconsistentMinutes += 1 }
                    continue
                }
                out.coveredTurnover += total
                for trade in records {
                    let bandIndex = trade.band.rawValue
                    out.amounts[bandIndex] += trade.estimatedAmount
                    if trade.side == 2 {
                        out.buyAmounts[bandIndex] += trade.estimatedAmount
                    } else if trade.side == 1 {
                        out.sellAmounts[bandIndex] += trade.estimatedAmount
                    }
                }
            }
        }
        return out
    }

    /// Per-minute basket band amounts (yuan); `nil` when the minute is not detail-reconciled.
    static func minuteBandAmounts(minutes: [String: ETFMinuteSeries], trades: [String: [StockVolumeTrade]],
                                  day: String, throughSlot: Int)
    -> (large: [Double?], medium: [Double?], small: [Double?]) {
        guard throughSlot >= 0 else {
            return ([], [], [])
        }
        var large = [Double?](repeating: nil, count: throughSlot + 1)
        var medium = [Double?](repeating: nil, count: throughSlot + 1)
        var small = [Double?](repeating: nil, count: throughSlot + 1)
        for code in Set(ETFDescriptor.basket.map(\.code)) {
            guard let series = minutes[code], series.day == day else { continue }
            let grouped = Dictionary(grouping: trades[code] ?? [], by: \.slot)
            for slot in 0...throughSlot {
                guard let total = series.amount[slot], total > 0 else { continue }
                let records = grouped[slot] ?? []
                let detailTurnover = records.reduce(0) { $0 + $1.estimatedAmount }
                guard !records.isEmpty, detailTurnover > 0, matches(detailTurnover, total) else { continue }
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
        return (large, medium, small)
    }

    /// Per-minute basket directional flows (yuan); `nil` when the minute is not detail-reconciled.
    static func minuteDirectionalAmounts(minutes: [String: ETFMinuteSeries], trades: [String: [StockVolumeTrade]],
                                         day: String, throughSlot: Int)
    -> (largeBuy: [Double?], largeSell: [Double?], netBuy: [Double?]) {
        guard throughSlot >= 0 else {
            return ([], [], [])
        }
        var largeBuy = [Double?](repeating: nil, count: throughSlot + 1)
        var largeSell = [Double?](repeating: nil, count: throughSlot + 1)
        var netBuy = [Double?](repeating: nil, count: throughSlot + 1)
        for code in Set(ETFDescriptor.basket.map(\.code)) {
            guard let series = minutes[code], series.day == day else { continue }
            let grouped = Dictionary(grouping: trades[code] ?? [], by: \.slot)
            for slot in 0...throughSlot {
                guard let total = series.amount[slot], total > 0 else { continue }
                let records = grouped[slot] ?? []
                let detailTurnover = records.reduce(0) { $0 + $1.estimatedAmount }
                guard !records.isEmpty, detailTurnover > 0, matches(detailTurnover, total) else { continue }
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
        return (largeBuy, largeSell, netBuy)
    }

    /// Per-minute basket large-record turnover (yuan); `nil` when the minute is not detail-reconciled.
    static func minuteLargeAmounts(minutes: [String: ETFMinuteSeries], trades: [String: [StockVolumeTrade]],
                                   day: String, throughSlot: Int) -> [Double?] {
        minuteBandAmounts(minutes: minutes, trades: trades, day: day, throughSlot: throughSlot).large
    }

    private static func matches(_ detail: Double, _ reference: Double) -> Bool {
        abs(detail - reference) <= max(1, reference * 1e-4)
    }
}
