import Foundation

/// Unified session representation combining live `ETFDisplay` and archived `ETFBasketSessionArchive`.
struct ETFBasketAnalysisSession: Equatable, Identifiable, Sendable {
    let day: String
    let isLive: Bool
    let throughSlot: Int
    let dayTotal: Double
    let bandTotals: [Double]
    let bandBuyTotals: [Double]?
    let bandSellTotals: [Double]?
    let coverageRatio: Double
    let minuteTotal: [Double?]
    let minuteLarge: [Double?]
    let minuteMedium: [Double?]
    let minuteSmall: [Double?]
    let minuteLargeBuy: [Double?]
    let minuteLargeSell: [Double?]
    let minuteNetBuy: [Double?]
    let indexClose: [Double?]

    var id: String { day }

    var hasDirectionalData: Bool {
        if let buy = bandBuyTotals, buy.contains(where: { $0 > 0 }) { return true }
        if let sell = bandSellTotals, sell.contains(where: { $0 > 0 }) { return true }
        return minuteLargeBuy.contains(where: { $0 != nil }) || minuteLargeSell.contains(where: { $0 != nil })
    }

    static func fromLive(display: ETFDisplay) -> ETFBasketAnalysisSession? {
        guard !display.isEmpty, display.liveSlot >= 0 else { return nil }
        let count = min(display.bars.count, display.liveSlot + 1)
        guard count > 0 else { return nil }
        let throughSlot = count - 1

        func pad(_ source: [Double?]) -> [Double?] {
            if source.count >= count { return Array(source.prefix(count)) }
            return source + [Double?](repeating: nil, count: count - source.count)
        }

        let totalSlice = Array(display.bars.prefix(count)).map { Optional.some($0) }
        let largeSlice = pad(display.largeBars)
        let mediumSlice = pad(display.mediumBars)
        let smallSlice = pad(display.smallBars)
        let largeBuySlice = pad(display.largeBuyBars)
        let largeSellSlice = pad(display.largeSellBars)
        let netBuySlice = pad(display.totalNetBuyBars)
        let indexSlice = pad(display.index)

        let bandTotals: [Double] = {
            if let bands = display.volumeBands, bands.hasData {
                return bands.amounts
            }
            return [
                largeSlice.compactMap { $0 }.reduce(0, +),
                mediumSlice.compactMap { $0 }.reduce(0, +),
                smallSlice.compactMap { $0 }.reduce(0, +)
            ]
        }()

        let bandBuyTotals: [Double]? = {
            if let bands = display.volumeBands, bands.hasDirectionalData {
                return bands.buyAmounts
            }
            let lb = largeBuySlice.compactMap { $0 }.reduce(0, +)
            return lb > 0 ? [lb, 0, 0] : nil
        }()

        let bandSellTotals: [Double]? = {
            if let bands = display.volumeBands, bands.hasDirectionalData {
                return bands.sellAmounts
            }
            let ls = largeSellSlice.compactMap { $0 }.reduce(0, +)
            return ls > 0 ? [ls, 0, 0] : nil
        }()

        let coverageRatio: Double = {
            if let bands = display.volumeBands, bands.hasData {
                return bands.coverage
            }
            var ref = 0.0
            var cov = 0.0
            for slot in 0..<count {
                let total = totalSlice[slot] ?? 0
                guard total > 0 else { continue }
                ref += total
                if largeSlice[slot] != nil { cov += total }
            }
            return ref > 0 ? cov / ref : 0
        }()

        return ETFBasketAnalysisSession(
            day: display.day,
            isLive: true,
            throughSlot: throughSlot,
            dayTotal: display.total,
            bandTotals: bandTotals,
            bandBuyTotals: bandBuyTotals,
            bandSellTotals: bandSellTotals,
            coverageRatio: coverageRatio,
            minuteTotal: totalSlice,
            minuteLarge: largeSlice,
            minuteMedium: mediumSlice,
            minuteSmall: smallSlice,
            minuteLargeBuy: largeBuySlice,
            minuteLargeSell: largeSellSlice,
            minuteNetBuy: netBuySlice,
            indexClose: indexSlice
        )
    }

    static func fromArchive(_ archive: ETFBasketSessionArchive) -> ETFBasketAnalysisSession {
        let count = archive.minuteTotal.count
        let throughSlot = count - 1

        func pad(_ source: [Double?]?) -> [Double?] {
            guard let source else { return [Double?](repeating: nil, count: count) }
            if source.count >= count { return Array(source.prefix(count)) }
            return source + [Double?](repeating: nil, count: count - source.count)
        }

        return ETFBasketAnalysisSession(
            day: archive.sessionDay,
            isLive: false,
            throughSlot: throughSlot,
            dayTotal: archive.dayTotal,
            bandTotals: archive.bandTotals.count == 3 ? archive.bandTotals : [0, 0, 0],
            bandBuyTotals: archive.bandBuyTotals,
            bandSellTotals: archive.bandSellTotals,
            coverageRatio: archive.coverageRatio,
            minuteTotal: archive.minuteTotal,
            minuteLarge: pad(archive.minuteLarge),
            minuteMedium: pad(archive.minuteMedium),
            minuteSmall: pad(archive.minuteSmall),
            minuteLargeBuy: pad(archive.minuteLargeBuy),
            minuteLargeSell: pad(archive.minuteLargeSell),
            minuteNetBuy: pad(archive.minuteNetBuy),
            indexClose: pad(archive.indexClose)
        )
    }

    /// Merges live session with archived sessions, sorted newest day first.
    static func mergeSessions(live: ETFDisplay, archives: [ETFBasketSessionArchive]) -> [ETFBasketAnalysisSession] {
        var byDay: [String: ETFBasketAnalysisSession] = [:]
        for archive in archives {
            byDay[archive.sessionDay] = fromArchive(archive)
        }
        if let liveSession = fromLive(display: live) {
            if let existing = byDay[liveSession.day] {
                let preferLive = liveSession.throughSlot < ETFTime.lastSlot
                    || existing.throughSlot < ETFTime.lastSlot
                    || liveSession.coverageRatio >= existing.coverageRatio
                if preferLive {
                    byDay[liveSession.day] = liveSession
                } else if !existing.indexClose.contains(where: { $0 != nil }),
                          liveSession.indexClose.contains(where: { $0 != nil }) {
                    let paddedIndex = liveSession.indexClose.prefix(existing.minuteTotal.count)
                    let filledIndex = Array(paddedIndex)
                        + [Double?](repeating: nil, count: max(0, existing.minuteTotal.count - paddedIndex.count))
                    byDay[liveSession.day] = ETFBasketAnalysisSession(
                        day: existing.day,
                        isLive: existing.isLive,
                        throughSlot: existing.throughSlot,
                        dayTotal: existing.dayTotal,
                        bandTotals: existing.bandTotals,
                        bandBuyTotals: existing.bandBuyTotals,
                        bandSellTotals: existing.bandSellTotals,
                        coverageRatio: existing.coverageRatio,
                        minuteTotal: existing.minuteTotal,
                        minuteLarge: existing.minuteLarge,
                        minuteMedium: existing.minuteMedium,
                        minuteSmall: existing.minuteSmall,
                        minuteLargeBuy: existing.minuteLargeBuy,
                        minuteLargeSell: existing.minuteLargeSell,
                        minuteNetBuy: existing.minuteNetBuy,
                        indexClose: filledIndex
                    )
                }
            } else {
                byDay[liveSession.day] = liveSession
            }
        }
        return byDay.values.sorted { $0.day > $1.day }
    }
}

// MARK: - Single-Day Microscope Report (Scheme 1 + Scheme 4)

struct ETFBasketSingleDayReport: Equatable, Sendable {
    struct PulseCluster: Equatable, Identifiable, Sendable {
        let startSlot: Int
        let endSlot: Int
        let peakSlot: Int
        let durationMinutes: Int
        let totalYuan: Double
        let largeYuan: Double
        let largeRatio: Double
        let largeNetBuyYuan: Double?
        let intensityMultiple: Double
        let indexDelta: Double?

        var id: Int { startSlot }

        var timeRangeText: String {
            startSlot == endSlot ? ETFTime.label(slot: startSlot) : "\(ETFTime.label(slot: startSlot))–\(ETFTime.label(slot: endSlot))"
        }
    }

    enum RegimeWindow: String, CaseIterable, Identifiable, Sendable {
        case opening
        case morningMid
        case afternoonOpen
        case afternoonMid
        case closing

        var id: String { rawValue }

        var slotRange: ClosedRange<Int> {
            switch self {
            case .opening: return 0...30
            case .morningMid: return 31...120
            case .afternoonOpen: return 121...150
            case .afternoonMid: return 151...210
            case .closing: return 211...240
            }
        }
    }

    struct RegimeSlice: Equatable, Identifiable, Sendable {
        let window: RegimeWindow
        let elapsedSlots: Int
        let totalYuan: Double
        let largeYuan: Double
        let largeWithinRatio: Double
        let shareOfDayLarge: Double
        let largePerMinute: Double
        let intensityVsDayMean: Double
        let largeNetBuyYuan: Double?

        var id: String { window.rawValue }
    }

    enum RegimePattern: String, Equatable, Sendable {
        case tailRaid
        case openingSupport
        case afternoonIgnition
        case middayBurst
        case balanced
    }

    let session: ETFBasketAnalysisSession
    let totalYi: Double
    let largeYi: Double
    let mediumYi: Double
    let smallYi: Double
    let largeShareOfCovered: Double?
    let hasDirectionalData: Bool
    let largeBuyYi: Double?
    let largeSellYi: Double?
    let largeNetBuyYi: Double?
    let peakLargeSlot: Int?
    let peakLargeYi: Double?
    let largeRatio: [Double?]
    let rolling5mLarge: [Double]
    let largeNetBuy: [Double?]
    let cumulativeLarge: [Double]
    let cumulativeLargeNetBuy: [Double?]
    let pulses: [PulseCluster]
    let regimeSlices: [RegimeSlice]
    let pattern: RegimePattern
}

// MARK: - Multi-Day Trend & Share Cross-Validation Report (Scheme 2 + Scheme 4)

struct ETFBasketMultiDayReport: Equatable, Sendable {
    enum ShareAlignment: String, CaseIterable, Identifiable, Sendable {
        case nextDay
        case sameDay
        var id: String { rawValue }
    }

    enum FlowRegime: String, Equatable, Sendable {
        case netAccumulation
        case intradayChurn
        case netDistribution
        case quietInflow
        case quietOutflow
        case quietWait
        case unpaired
    }

    enum OverlayMetric: String, CaseIterable, Identifiable, Sendable {
        case largeCumulative
        case totalCumulative
        case largeNetBuyCumulative
        var id: String { rawValue }
    }

    struct DayRow: Equatable, Identifiable, Sendable {
        let day: String
        let isLive: Bool
        let totalYi: Double
        let largeYi: Double
        let mediumYi: Double
        let smallYi: Double
        let largeRatio: Double?
        let largeNetBuyYi: Double?
        let coverageRatio: Double
        let matchedShareDay: String?
        let previousShareDay: String?
        let shareDeltaYi: Double?
        let shareDeltaPercent: Double?
        let pairedETFCount: Int
        let regime: FlowRegime

        var id: String { day }
    }

    struct OverlaySeries: Equatable, Identifiable, Sendable {
        let day: String
        let isLive: Bool
        let values: [Double?]
        var id: String { day }
    }

    let rows: [DayRow]
    let medianLargeYi: Double
    let medianShareDeltaYi: Double?
    let overlaySeries: [OverlaySeries]
}

// MARK: - Multi-Day Intraday Heatmap Report (Scheme 3 + Scheme 4)

struct ETFBasketHeatmapReport: Equatable, Sendable {
    enum Metric: String, CaseIterable, Identifiable, Sendable {
        case largeAmount
        case largeRatio
        case largeNetBuy
        var id: String { rawValue }
    }

    struct Cell: Equatable, Sendable {
        let day: String
        let bucket: Int
        let hasData: Bool
        let reconciledMinutes: Int
        let totalYuan: Double
        let largeYuan: Double
        let mediumYuan: Double
        let smallYuan: Double
        let largeRatio: Double?
        let largeNetBuyYuan: Double?
    }

    struct Row: Equatable, Identifiable, Sendable {
        let day: String
        let isLive: Bool
        let cells: [Cell]
        var id: String { day }
    }

    struct MinuteDetail: Equatable, Identifiable, Sendable {
        let slot: Int
        let totalYuan: Double?
        let largeYuan: Double?
        let mediumYuan: Double?
        let smallYuan: Double?
        let largeRatio: Double?
        let largeNetBuyYuan: Double?
        var id: Int { slot }
    }

    let rows: [Row]
    let marginalMeanLarge: [Double]
    let peakMarginalLarge: Double
    let marginalMeanRatio: [Double?]
    let peakMarginalRatio: Double
    let marginalMeanNetBuy: [Double?]
    let maxAbsMarginalNetBuy: Double
    let p95LargeYuan: Double
    let maxAbsNetBuyYuan: Double
}

// MARK: - Engine Implementation

enum ETFBasketAnalysisEngine {
    static let bucketCount = 48

    static func analyzeSingleDay(session: ETFBasketAnalysisSession) -> ETFBasketSingleDayReport {
        let count = session.minuteTotal.count
        let largeTotalYuan = session.bandTotals.count > 0 ? session.bandTotals[0] : 0
        let mediumTotalYuan = session.bandTotals.count > 1 ? session.bandTotals[1] : 0
        let smallTotalYuan = session.bandTotals.count > 2 ? session.bandTotals[2] : 0
        let coveredBandSum = largeTotalYuan + mediumTotalYuan + smallTotalYuan
        let largeShareOfCovered = coveredBandSum > 0 ? largeTotalYuan / coveredBandSum : nil

        var largeRatio = [Double?](repeating: nil, count: count)
        var rolling5mLarge = [Double](repeating: 0, count: count)
        var largeNetBuy = [Double?](repeating: nil, count: count)
        var cumulativeLarge = [Double](repeating: 0, count: count)
        var cumulativeLargeNetBuy = [Double?](repeating: nil, count: count)

        var runningLarge = 0.0
        var runningNetBuy = 0.0
        var sawDirectional = false
        var peakSlot: Int?
        var peakVal = 0.0
        var positiveLargeSamples: [Double] = []

        for slot in 0..<count {
            let total = session.minuteTotal[slot]
            let large = session.minuteLarge[slot]
            if let total, total > 0, let large {
                largeRatio[slot] = min(max(large / total, 0), 1)
            }
            if let large {
                runningLarge += large
                if large > 0 {
                    positiveLargeSamples.append(large)
                    if large > peakVal {
                        peakVal = large
                        peakSlot = slot
                    }
                }
            }
            cumulativeLarge[slot] = runningLarge

            let lower = slot <= 120 ? max(0, slot - 4) : max(121, slot - 4)
            var rolling = 0.0
            for k in lower...slot {
                rolling += session.minuteLarge[k] ?? 0
            }
            rolling5mLarge[slot] = rolling

            if let buy = session.minuteLargeBuy[slot], let sell = session.minuteLargeSell[slot] {
                let net = buy - sell
                largeNetBuy[slot] = net
                runningNetBuy += net
                sawDirectional = true
            }
            cumulativeLargeNetBuy[slot] = sawDirectional ? runningNetBuy : nil
        }

        let medianLarge = max(median(positiveLargeSamples) ?? 0, 5_000_000)
        let activeThreshold = max(medianLarge * 2.2, 20_000_000)
        var activeSlots: [Int] = []
        for slot in 0..<count {
            guard let l = session.minuteLarge[slot], l >= activeThreshold else { continue }
            let ratio = largeRatio[slot] ?? 0
            if ratio >= 0.45 || l >= medianLarge * 3.5 {
                activeSlots.append(slot)
            }
        }

        var rawGroups: [[Int]] = []
        for slot in activeSlots {
            if var lastGroup = rawGroups.last, let prev = lastGroup.last,
               slot - prev <= 2, !(prev <= 120 && slot >= 121) {
                lastGroup.append(slot)
                rawGroups[rawGroups.count - 1] = lastGroup
            } else {
                rawGroups.append([slot])
            }
        }

        var pulses: [ETFBasketSingleDayReport.PulseCluster] = rawGroups.compactMap { group in
            guard let start = group.first, let end = group.last else { return nil }
            var totalSum = 0.0
            var largeSum = 0.0
            var netSum = 0.0
            var hasNet = false
            var clusterPeakSlot = start
            var clusterPeakLarge = -1.0
            for slot in start...end {
                totalSum += session.minuteTotal[slot] ?? 0
                let l = session.minuteLarge[slot] ?? 0
                largeSum += l
                if l > clusterPeakLarge {
                    clusterPeakLarge = l
                    clusterPeakSlot = slot
                }
                if let nb = largeNetBuy[slot] {
                    netSum += nb
                    hasNet = true
                }
            }
            let duration = end - start + 1
            let idxWindowStart = max(0, start - 1)
            let idxValues = (idxWindowStart...end).compactMap { slot -> Double? in
                slot < session.indexClose.count ? session.indexClose[slot] : nil
            }
            let idxDelta = idxValues.count >= 2 ? (idxValues.last! - idxValues.first!) : nil
            return ETFBasketSingleDayReport.PulseCluster(
                startSlot: start,
                endSlot: end,
                peakSlot: clusterPeakSlot,
                durationMinutes: duration,
                totalYuan: totalSum,
                largeYuan: largeSum,
                largeRatio: totalSum > 0 ? largeSum / totalSum : 0,
                largeNetBuyYuan: hasNet ? netSum : nil,
                intensityMultiple: (largeSum / Double(duration)) / max(medianLarge, 1),
                indexDelta: idxDelta
            )
        }
        pulses.sort { $0.largeYuan == $1.largeYuan ? $0.startSlot < $1.startSlot : $0.largeYuan > $1.largeYuan }
        if pulses.count > 8 { pulses = Array(pulses.prefix(8)) }

        // 5 Intraday Regime Windows
        let observedSlotCount = (0..<count).filter { (session.minuteTotal[$0] ?? 0) > 0 }.count
        let totalObservedLarge = (0..<count).reduce(0.0) { $0 + (session.minuteLarge[$1] ?? 0) }
        let dayMeanPerMinute = observedSlotCount > 0 ? totalObservedLarge / Double(observedSlotCount) : 0

        let slices: [ETFBasketSingleDayReport.RegimeSlice] = ETFBasketSingleDayReport.RegimeWindow.allCases.map { window in
            var elapsed = 0
            var totalSum = 0.0
            var largeSum = 0.0
            var netSum = 0.0
            var hasNet = false
            for slot in window.slotRange where slot < count {
                let t = session.minuteTotal[slot] ?? 0
                if t > 0 { elapsed += 1 }
                totalSum += t
                largeSum += session.minuteLarge[slot] ?? 0
                if let nb = largeNetBuy[slot] {
                    netSum += nb
                    hasNet = true
                }
            }
            let perMin = elapsed > 0 ? largeSum / Double(elapsed) : 0
            return ETFBasketSingleDayReport.RegimeSlice(
                window: window,
                elapsedSlots: elapsed,
                totalYuan: totalSum,
                largeYuan: largeSum,
                largeWithinRatio: totalSum > 0 ? largeSum / totalSum : 0,
                shareOfDayLarge: totalObservedLarge > 0 ? largeSum / totalObservedLarge : 0,
                largePerMinute: perMin,
                intensityVsDayMean: dayMeanPerMinute > 0 ? perMin / dayMeanPerMinute : 0,
                largeNetBuyYuan: hasNet ? netSum : nil
            )
        }

        let pattern: ETFBasketSingleDayReport.RegimePattern = {
            let byWin = Dictionary(uniqueKeysWithValues: slices.map { ($0.window, $0) })
            if let closing = byWin[.closing], closing.intensityVsDayMean >= 1.55, closing.shareOfDayLarge >= 0.26 {
                return .tailRaid
            }
            if let opening = byWin[.opening], opening.intensityVsDayMean >= 1.55, opening.shareOfDayLarge >= 0.26 {
                return .openingSupport
            }
            if let afternoon = byWin[.afternoonOpen], afternoon.intensityVsDayMean >= 1.55, afternoon.shareOfDayLarge >= 0.20 {
                return .afternoonIgnition
            }
            if let top = pulses.first, totalObservedLarge > 0, top.largeYuan >= totalObservedLarge * 0.18 {
                return .middayBurst
            }
            return .balanced
        }()

        let largeBuyYuan: Double? = {
            if let buy = session.bandBuyTotals, session.hasDirectionalData { return buy[0] }
            return sawDirectional ? session.minuteLargeBuy.compactMap { $0 }.reduce(0, +) : nil
        }()
        let largeSellYuan: Double? = {
            if let sell = session.bandSellTotals, session.hasDirectionalData { return sell[0] }
            return sawDirectional ? session.minuteLargeSell.compactMap { $0 }.reduce(0, +) : nil
        }()
        let largeNetYuan: Double? = {
            if let b = largeBuyYuan, let s = largeSellYuan { return b - s }
            return nil
        }()

        return ETFBasketSingleDayReport(
            session: session,
            totalYi: session.dayTotal / 1e8,
            largeYi: largeTotalYuan / 1e8,
            mediumYi: mediumTotalYuan / 1e8,
            smallYi: smallTotalYuan / 1e8,
            largeShareOfCovered: largeShareOfCovered,
            hasDirectionalData: session.hasDirectionalData,
            largeBuyYi: largeBuyYuan.map { $0 / 1e8 },
            largeSellYi: largeSellYuan.map { $0 / 1e8 },
            largeNetBuyYi: largeNetYuan.map { $0 / 1e8 },
            peakLargeSlot: peakSlot,
            peakLargeYi: peakSlot != nil ? peakVal / 1e8 : nil,
            largeRatio: largeRatio,
            rolling5mLarge: rolling5mLarge,
            largeNetBuy: largeNetBuy,
            cumulativeLarge: cumulativeLarge,
            cumulativeLargeNetBuy: cumulativeLargeNetBuy,
            pulses: pulses,
            regimeSlices: slices,
            pattern: pattern
        )
    }

    static func analyzeMultiDay(
        sessions: [ETFBasketAnalysisSession],
        shareSnapshots: [ETFShareSnapshot],
        alignment: ETFBasketMultiDayReport.ShareAlignment = .nextDay,
        overlayDays: Set<String> = [],
        overlayMetric: ETFBasketMultiDayReport.OverlayMetric = .largeCumulative,
        limit: Int = 30
    ) -> ETFBasketMultiDayReport {
        let sortedSessions = Array(sessions.sorted { $0.day > $1.day }.prefix(limit))
        let allSessionDaysAsc = sessions.map(\.day).sorted()
        let shareDeltas = pairedShareDeltasByDay(snapshots: shareSnapshots)

        let rawLargeList = sortedSessions.map { ($0.bandTotals.first ?? 0) / 1e8 }.filter { $0 > 0 }
        let medianLargeYi = median(rawLargeList) ?? 0

        var matchedDeltas: [Double] = []
        var rows: [ETFBasketMultiDayReport.DayRow] = []

        for session in sortedSessions {
            let l = (session.bandTotals.count > 0 ? session.bandTotals[0] : 0) / 1e8
            let m = (session.bandTotals.count > 1 ? session.bandTotals[1] : 0) / 1e8
            let s = (session.bandTotals.count > 2 ? session.bandTotals[2] : 0) / 1e8
            let coveredSum = l + m + s
            let largeRatio = coveredSum > 0 ? l / coveredSum : nil

            let netBuyYi: Double? = {
                if let buy = session.bandBuyTotals, let sell = session.bandSellTotals,
                   buy.count > 0, sell.count > 0, session.hasDirectionalData {
                    return (buy[0] - sell[0]) / 1e8
                }
                return nil
            }()

            let matchedShareDay: String? = {
                switch alignment {
                case .sameDay:
                    return shareDeltas[session.day] != nil ? session.day : nil
                case .nextDay:
                    let nextSessionDay = allSessionDaysAsc.first { $0 > session.day }
                    let candidateDays = shareDeltas.keys.sorted()
                    return candidateDays.first { snapDay in
                        snapDay > session.day && (nextSessionDay.map { snapDay <= $0 } ?? true)
                    }
                }
            }()

            let shareDelta = matchedShareDay.flatMap { shareDeltas[$0] }
            if let d = shareDelta?.deltaYi { matchedDeltas.append(d) }

            let highLarge = (medianLargeYi > 0 && l >= medianLargeYi * 1.15) || (largeRatio ?? 0) >= 0.38
            let shareThresholdYi = 0.5
            let regime: ETFBasketMultiDayReport.FlowRegime = {
                guard let d = shareDelta?.deltaYi else { return .unpaired }
                if highLarge {
                    if d >= shareThresholdYi { return .netAccumulation }
                    if d <= -shareThresholdYi { return .netDistribution }
                    return .intradayChurn
                } else {
                    if d >= shareThresholdYi { return .quietInflow }
                    if d <= -shareThresholdYi { return .quietOutflow }
                    return .quietWait
                }
            }()

            rows.append(ETFBasketMultiDayReport.DayRow(
                day: session.day,
                isLive: session.isLive,
                totalYi: session.dayTotal / 1e8,
                largeYi: l,
                mediumYi: m,
                smallYi: s,
                largeRatio: largeRatio,
                largeNetBuyYi: netBuyYi,
                coverageRatio: session.coverageRatio,
                matchedShareDay: matchedShareDay,
                previousShareDay: shareDelta?.previousDay,
                shareDeltaYi: shareDelta?.deltaYi,
                shareDeltaPercent: shareDelta?.deltaPercent,
                pairedETFCount: shareDelta?.pairedCount ?? 0,
                regime: regime
            ))
        }

        let targetOverlayDays = overlayDays.isEmpty
            ? Set(sortedSessions.prefix(3).map(\.day))
            : overlayDays

        let overlaySeries: [ETFBasketMultiDayReport.OverlaySeries] = sortedSessions
            .filter { targetOverlayDays.contains($0.day) }
            .map { session in
                let values = cumulativeCurve(session: session, metric: overlayMetric)
                return ETFBasketMultiDayReport.OverlaySeries(day: session.day, isLive: session.isLive, values: values)
            }

        return ETFBasketMultiDayReport(
            rows: rows,
            medianLargeYi: medianLargeYi,
            medianShareDeltaYi: median(matchedDeltas),
            overlaySeries: overlaySeries
        )
    }

    static func analyzeHeatmap(sessions: [ETFBasketAnalysisSession], limit: Int = 20) -> ETFBasketHeatmapReport {
        let targetSessions = Array(sessions.sorted { $0.day > $1.day }.prefix(limit))
        var rows: [ETFBasketHeatmapReport.Row] = []
        var bucketSums = [Double](repeating: 0, count: bucketCount)
        var bucketCounts = [Int](repeating: 0, count: bucketCount)
        var bucketRatioSums = [Double](repeating: 0, count: bucketCount)
        var bucketRatioCounts = [Int](repeating: 0, count: bucketCount)
        var bucketNetSums = [Double](repeating: 0, count: bucketCount)
        var bucketNetCounts = [Int](repeating: 0, count: bucketCount)
        var positiveLargeCells: [Double] = []
        var maxAbsNet = 0.0

        for session in targetSessions {
            var cells: [ETFBasketHeatmapReport.Cell] = []
            cells.reserveCapacity(bucketCount)

            for bucket in 0..<bucketCount {
                let slots = bucketSlots(bucket)
                var hasData = false
                var reconciled = 0
                var total = 0.0
                var large = 0.0
                var medium = 0.0
                var small = 0.0
                var netBuy = 0.0
                var hasDir = false

                for slot in slots where slot <= session.throughSlot && slot < session.minuteTotal.count {
                    hasData = true
                    total += session.minuteTotal[slot] ?? 0
                    if let l = session.minuteLarge[slot] {
                        reconciled += 1
                        large += l
                        medium += session.minuteMedium[slot] ?? 0
                        small += session.minuteSmall[slot] ?? 0
                    }
                    if let b = session.minuteLargeBuy[slot], let s = session.minuteLargeSell[slot] {
                        netBuy += (b - s)
                        hasDir = true
                    }
                }

                let ratio = (reconciled > 0 && total > 0) ? large / total : nil
                if hasData && reconciled > 0 {
                    bucketSums[bucket] += large
                    bucketCounts[bucket] += 1
                    if large > 0 { positiveLargeCells.append(large) }
                    if let ratio {
                        bucketRatioSums[bucket] += ratio
                        bucketRatioCounts[bucket] += 1
                    }
                    if hasDir {
                        bucketNetSums[bucket] += netBuy
                        bucketNetCounts[bucket] += 1
                        maxAbsNet = max(maxAbsNet, abs(netBuy))
                    }
                }

                cells.append(ETFBasketHeatmapReport.Cell(
                    day: session.day,
                    bucket: bucket,
                    hasData: hasData && reconciled > 0,
                    reconciledMinutes: reconciled,
                    totalYuan: total,
                    largeYuan: large,
                    mediumYuan: medium,
                    smallYuan: small,
                    largeRatio: ratio,
                    largeNetBuyYuan: hasDir ? netBuy : nil
                ))
            }

            rows.append(ETFBasketHeatmapReport.Row(day: session.day, isLive: session.isLive, cells: cells))
        }

        let marginalMeanLarge = (0..<bucketCount).map { idx in
            bucketCounts[idx] > 0 ? bucketSums[idx] / Double(bucketCounts[idx]) : 0
        }
        let marginalMeanRatio: [Double?] = (0..<bucketCount).map { idx in
            bucketRatioCounts[idx] > 0 ? bucketRatioSums[idx] / Double(bucketRatioCounts[idx]) : nil
        }
        let marginalMeanNetBuy: [Double?] = (0..<bucketCount).map { idx in
            bucketNetCounts[idx] > 0 ? bucketNetSums[idx] / Double(bucketNetCounts[idx]) : nil
        }
        let sortedLarge = positiveLargeCells.sorted()
        let p95: Double = {
            guard !sortedLarge.isEmpty else { return 1 }
            let idx = min(sortedLarge.count - 1, Int(Double(sortedLarge.count - 1) * 0.95))
            return max(sortedLarge[idx], 1)
        }()

        return ETFBasketHeatmapReport(
            rows: rows,
            marginalMeanLarge: marginalMeanLarge,
            peakMarginalLarge: max(marginalMeanLarge.max() ?? 0, 1),
            marginalMeanRatio: marginalMeanRatio,
            peakMarginalRatio: max(marginalMeanRatio.compactMap { $0 }.max() ?? 0, 0.01),
            marginalMeanNetBuy: marginalMeanNetBuy,
            maxAbsMarginalNetBuy: max(marginalMeanNetBuy.compactMap { $0 }.map(abs).max() ?? 0, 1),
            p95LargeYuan: p95,
            maxAbsNetBuyYuan: max(maxAbsNet, 1)
        )
    }

    static func bucketSlots(_ bucket: Int) -> ClosedRange<Int> {
        if bucket == 0 { return 0...5 }
        if bucket < 24 {
            let start = bucket * 5 + 1
            return start...(start + 4)
        }
        let start = (bucket - 24) * 5 + 121
        return start...(start + 4)
    }

    static func bucketLabel(_ bucket: Int) -> String {
        let range = bucketSlots(bucket)
        return "\(ETFTime.label(slot: range.lowerBound))–\(ETFTime.label(slot: range.upperBound))"
    }

    static func drillDownMinutes(session: ETFBasketAnalysisSession, bucket: Int) -> [ETFBasketHeatmapReport.MinuteDetail] {
        bucketSlots(bucket).map { slot in
            guard slot < session.minuteTotal.count else {
                return ETFBasketHeatmapReport.MinuteDetail(
                    slot: slot, totalYuan: nil, largeYuan: nil, mediumYuan: nil, smallYuan: nil,
                    largeRatio: nil, largeNetBuyYuan: nil
                )
            }
            let total = session.minuteTotal[slot]
            let large = session.minuteLarge[slot]
            let ratio = (total ?? 0) > 0 ? large.map { $0 / total! } : nil
            let netBuy: Double? = {
                if let b = session.minuteLargeBuy[slot], let s = session.minuteLargeSell[slot] { return b - s }
                return nil
            }()
            return ETFBasketHeatmapReport.MinuteDetail(
                slot: slot,
                totalYuan: total,
                largeYuan: large,
                mediumYuan: session.minuteMedium[slot],
                smallYuan: session.minuteSmall[slot],
                largeRatio: ratio,
                largeNetBuyYuan: netBuy
            )
        }
    }

    // MARK: - Private Helpers

    private struct ShareDayDelta {
        let previousDay: String
        let deltaYi: Double
        let deltaPercent: Double?
        let pairedCount: Int
    }

    private static func pairedShareDeltasByDay(snapshots: [ETFShareSnapshot]) -> [String: ShareDayDelta] {
        let basketCodes = Set(ETFDescriptor.basket.map(\.code))
        let filtered = snapshots.filter { basketCodes.contains($0.code) }
        let byDay = Dictionary(grouping: filtered, by: \.observedDay)
        let daysAsc = byDay.keys.sorted()
        guard daysAsc.count >= 2 else { return [:] }

        var result: [String: ShareDayDelta] = [:]
        for idx in 1..<daysAsc.count {
            let currentDay = daysAsc[idx]
            let prevDay = daysAsc[idx - 1]
            let currentMap = Dictionary(uniqueKeysWithValues: (byDay[currentDay] ?? []).map { ($0.code, $0.shares) })
            let prevMap = Dictionary(uniqueKeysWithValues: (byDay[prevDay] ?? []).map { ($0.code, $0.shares) })

            var sumCurr = 0.0
            var sumPrev = 0.0
            var paired = 0
            for code in basketCodes {
                if let c = currentMap[code], let p = prevMap[code] {
                    sumCurr += c
                    sumPrev += p
                    paired += 1
                }
            }
            guard paired >= 15 else { continue }
            let deltaYi = (sumCurr - sumPrev) / 1e8
            let pct = sumPrev > 0 ? ((sumCurr - sumPrev) / sumPrev) * 100 : nil
            result[currentDay] = ShareDayDelta(previousDay: prevDay, deltaYi: deltaYi, deltaPercent: pct, pairedCount: paired)
        }
        return result
    }

    private static func cumulativeCurve(
        session: ETFBasketAnalysisSession,
        metric: ETFBasketMultiDayReport.OverlayMetric
    ) -> [Double?] {
        let count = session.minuteTotal.count
        var result = [Double?](repeating: nil, count: count)
        var running = 0.0
        var started = false

        for slot in 0..<count {
            switch metric {
            case .totalCumulative:
                if let total = session.minuteTotal[slot] {
                    running += total
                    result[slot] = running
                }
            case .largeCumulative:
                if let large = session.minuteLarge[slot] {
                    running += large
                    started = true
                }
                result[slot] = started ? running : nil
            case .largeNetBuyCumulative:
                if let buy = session.minuteLargeBuy[slot], let sell = session.minuteLargeSell[slot] {
                    running += (buy - sell)
                    started = true
                }
                result[slot] = started ? running : nil
            }
        }
        return result
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }
}
