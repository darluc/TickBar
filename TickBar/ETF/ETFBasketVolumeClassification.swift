import Foundation

/// Basket-level turnover split by `StockVolumeBand`, using today's trade-detail snapshot.
/// Reconciles each minute's detail volume to the minute series; sums amounts in CNY.
struct ETFBasketVolumeClassification: Codable, Equatable, Sendable {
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

    struct ClassificationResult: Sendable {
        let bands: ETFBasketVolumeClassification
        let large: [Double?]
        let medium: [Double?]
        let small: [Double?]
        let largeBuy: [Double?]
        let largeSell: [Double?]
        let netBuy: [Double?]
    }

    private struct SlotAcc {
        var detailTurnover: Double = 0
        var tradeCount: Int = 0
        var large: Double = 0
        var medium: Double = 0
        var small: Double = 0
        var largeBuy: Double = 0
        var mediumBuy: Double = 0
        var smallBuy: Double = 0
        var largeSell: Double = 0
        var mediumSell: Double = 0
        var smallSell: Double = 0
    }

    private struct OutSlot {
        var covered = false
        var large: Double = 0
        var medium: Double = 0
        var small: Double = 0
        var largeBuy: Double = 0
        var largeSell: Double = 0
        var netBuy: Double = 0
    }

    /// Single-pass flat-array classification across all 20 basket ETFs.
    /// Computes basket summary (`basketThroughSlot`) and per-minute band + directional arrays
    /// (`minuteThroughSlot`) in one pass without `Dictionary(grouping:)` allocations.
    static func classifyAll(
        minutes: [String: ETFMinuteSeries],
        trades: [String: [StockVolumeTrade]],
        day: String,
        basketThroughSlot: Int,
        minuteThroughSlot: Int
    ) -> ClassificationResult {
        classifySeries(
            seriesList: ETFDescriptor.basket.compactMap { etf in
                guard let series = minutes[etf.code], series.day == day else { return nil }
                return (series, trades[etf.code] ?? [])
            },
            basketThroughSlot: basketThroughSlot,
            minuteThroughSlot: minuteThroughSlot
        )
    }

    /// Reconciles and classifies a single ETF's trade details against its minute series.
    static func classifySingle(
        series: ETFMinuteSeries,
        trades: [StockVolumeTrade],
        basketThroughSlot: Int,
        minuteThroughSlot: Int
    ) -> ClassificationResult {
        classifySeries(
            seriesList: [(series, trades)],
            basketThroughSlot: basketThroughSlot,
            minuteThroughSlot: minuteThroughSlot
        )
    }

    private static func classifySeries(
        seriesList: [(ETFMinuteSeries, [StockVolumeTrade])],
        basketThroughSlot: Int,
        minuteThroughSlot: Int
    ) -> ClassificationResult {
        let maxThrough = max(basketThroughSlot, minuteThroughSlot)
        guard maxThrough >= 0 else {
            return ClassificationResult(
                bands: ETFBasketVolumeClassification(),
                large: [], medium: [], small: [],
                largeBuy: [], largeSell: [], netBuy: []
            )
        }

        let minuteCount = max(0, minuteThroughSlot + 1)
        var out = ETFBasketVolumeClassification()
        var outSlots = [OutSlot](repeating: OutSlot(), count: minuteCount)

        let accCount = maxThrough + 1
        var acc = [SlotAcc](repeating: SlotAcc(), count: accCount)

        outSlots.withUnsafeMutableBufferPointer { outBuf in
            acc.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                let outPtr = outBuf.baseAddress
                for (series, codeTrades) in seriesList {
                    if !codeTrades.isEmpty {
                        codeTrades.withUnsafeBufferPointer { tBuf in
                            guard var tp = tBuf.baseAddress else { return }
                            let end = tp + tBuf.count
                            while tp < end {
                                let s = tp.pointee.slot
                                if s >= 0 && s < accCount {
                                    let amt = tp.pointee.estimatedAmount
                                    let side = tp.pointee.side
                                    ptr[s].detailTurnover += amt
                                    ptr[s].tradeCount += 1
                                    if amt >= 1_000_000 {
                                        ptr[s].large += amt
                                        if side == 2 { ptr[s].largeBuy += amt }
                                        else if side == 1 { ptr[s].largeSell += amt }
                                    } else if amt >= 100_000 {
                                        ptr[s].medium += amt
                                        if side == 2 { ptr[s].mediumBuy += amt }
                                        else if side == 1 { ptr[s].mediumSell += amt }
                                    } else {
                                        ptr[s].small += amt
                                        if side == 2 { ptr[s].smallBuy += amt }
                                        else if side == 1 { ptr[s].smallSell += amt }
                                    }
                                }
                                tp += 1
                            }
                        }
                    }

                    let limit = min(maxThrough, series.amount.count - 1)
                    if limit >= 0 {
                        for slot in 0...limit {
                            let slotAcc = ptr[slot]
                            if slotAcc.tradeCount > 0 { ptr[slot] = SlotAcc() }
                            guard let total = series.amount[slot], total > 0 else { continue }
                            if slot <= basketThroughSlot {
                                out.referenceTurnover += total
                            }
                            guard slotAcc.tradeCount > 0, slotAcc.detailTurnover > 0,
                                  matches(slotAcc.detailTurnover, total) else {
                                if slot <= basketThroughSlot && slotAcc.tradeCount > 0 {
                                    out.inconsistentMinutes += 1
                                }
                                continue
                            }
                            if slot <= basketThroughSlot {
                                out.coveredTurnover += total
                                out.amounts[0] += slotAcc.large
                                out.amounts[1] += slotAcc.medium
                                out.amounts[2] += slotAcc.small
                                out.buyAmounts[0] += slotAcc.largeBuy
                                out.buyAmounts[1] += slotAcc.mediumBuy
                                out.buyAmounts[2] += slotAcc.smallBuy
                                out.sellAmounts[0] += slotAcc.largeSell
                                out.sellAmounts[1] += slotAcc.mediumSell
                                out.sellAmounts[2] += slotAcc.smallSell
                            }
                            if slot <= minuteThroughSlot, let outPtr {
                                outPtr[slot].covered = true
                                outPtr[slot].large += slotAcc.large
                                outPtr[slot].medium += slotAcc.medium
                                outPtr[slot].small += slotAcc.small
                                outPtr[slot].largeBuy += slotAcc.largeBuy
                                outPtr[slot].largeSell += slotAcc.largeSell
                                let slotNet = (slotAcc.largeBuy + slotAcc.mediumBuy + slotAcc.smallBuy)
                                    - (slotAcc.largeSell + slotAcc.mediumSell + slotAcc.smallSell)
                                outPtr[slot].netBuy += slotNet
                            }
                        }
                    }
                    if limit + 1 < accCount {
                        for slot in (limit + 1)..<accCount where ptr[slot].tradeCount > 0 {
                            ptr[slot] = SlotAcc()
                        }
                    }
                }
            }
        }

        var large = [Double?](repeating: nil, count: minuteCount)
        var medium = [Double?](repeating: nil, count: minuteCount)
        var small = [Double?](repeating: nil, count: minuteCount)
        var largeBuy = [Double?](repeating: nil, count: minuteCount)
        var largeSell = [Double?](repeating: nil, count: minuteCount)
        var netBuy = [Double?](repeating: nil, count: minuteCount)
        for i in 0..<minuteCount where outSlots[i].covered {
            let s = outSlots[i]
            large[i] = s.large
            medium[i] = s.medium
            small[i] = s.small
            largeBuy[i] = s.largeBuy
            largeSell[i] = s.largeSell
            netBuy[i] = s.netBuy
        }

        return ClassificationResult(
            bands: out,
            large: large,
            medium: medium,
            small: small,
            largeBuy: largeBuy,
            largeSell: largeSell,
            netBuy: netBuy
        )
    }

    static func aggregate(minutes: [String: ETFMinuteSeries], trades: [String: [StockVolumeTrade]],
                          day: String, throughSlot: Int) -> ETFBasketVolumeClassification {
        classifyAll(minutes: minutes, trades: trades, day: day,
                    basketThroughSlot: throughSlot, minuteThroughSlot: -1).bands
    }

    /// Per-minute basket band amounts (yuan); `nil` when the minute is not detail-reconciled.
    static func minuteBandAmounts(minutes: [String: ETFMinuteSeries], trades: [String: [StockVolumeTrade]],
                                  day: String, throughSlot: Int)
    -> (large: [Double?], medium: [Double?], small: [Double?]) {
        let res = classifyAll(minutes: minutes, trades: trades, day: day,
                              basketThroughSlot: -1, minuteThroughSlot: throughSlot)
        return (res.large, res.medium, res.small)
    }

    /// Per-minute basket directional flows (yuan); `nil` when the minute is not detail-reconciled.
    static func minuteDirectionalAmounts(minutes: [String: ETFMinuteSeries], trades: [String: [StockVolumeTrade]],
                                         day: String, throughSlot: Int)
    -> (largeBuy: [Double?], largeSell: [Double?], netBuy: [Double?]) {
        let res = classifyAll(minutes: minutes, trades: trades, day: day,
                              basketThroughSlot: -1, minuteThroughSlot: throughSlot)
        return (res.largeBuy, res.largeSell, res.netBuy)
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
