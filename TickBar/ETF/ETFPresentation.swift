import Foundation

/// Everything the panel draws, prepared off the main actor. It has a fixed upper size
/// (≤ 241 minutes, 49 curve points, 20 rows) and is cheap to compare, so an unchanged
/// refresh publishes nothing and views never rescan data.
struct ETFDisplay: Equatable, Sendable {
    struct Row: Codable, Equatable, Sendable, Identifiable {
        let code: String
        let name: String
        let amountText: String
        let shareText: String
        let changeText: String
        let change: Double
        let amountYuan: Double
        let shareOfBasket: Double?
        let changePercent: Double?
        /// Bar length relative to the largest row.
        let fraction: Double
        var id: String { code }
    }

    var day = ""
    var updated: Date?
    var quoteCount = 0
    var minuteCount = 0
    var total = 0.0
    var rows: [Row] = []
    /// Basket turnover per minute slot and its running sum, for slots 0...liveSlot.
    var bars: [Double] = []
    var cumulative: [Double] = []
    var index: [Double?] = []
    var previous: ETFCurve?
    var previousDay = ""
    var average: ETFCurve?
    var averageDays = 0
    /// Per-minute basket turnover from five-minute history (same length as a full session).
    var previousMinute: [Double] = []
    var averageMinute: [Double] = []
    /// Today's running turnover relative to the 20-day average / previous day at the same minute.
    var paceAverage: Double?
    var pacePrevious: Double?
    /// Basket turnover by large / medium / small record size (yuan), from reconciled trade details.
    var volumeBands: ETFBasketVolumeClassification?
    /// Per-minute large-record turnover (yuan); empty slots mean no reconciled detail for that minute.
    var largeBars: [Double?] = []
    var largeCumulative: [Double?] = []
    var mediumBars: [Double?] = []
    var smallBars: [Double?] = []
    var largeBuyBars: [Double?] = []
    var largeSellBars: [Double?] = []
    var totalNetBuyBars: [Double?] = []
    /// Per-ETF live curves and baseline comparisons keyed by ETF code.
    var items: [String: ETFItemDisplay] = [:]

    var isEmpty: Bool { day.isEmpty }
    var liveSlot: Int { bars.count - 1 }

    static func build(quotes: [ETFQuote], minutes: [String: ETFMinuteSeries],
                      baseline: ETFBaseline?, trades: [String: [StockVolumeTrade]] = [:]) -> ETFDisplay {
        var out = ETFDisplay()
        let basket = ETFDescriptor.names
        let live = quotes.filter { $0.code != ETFDescriptor.indexCode }.map { ETFTime.day($0.timestamp) }
            + minutes.filter { $0.key != ETFDescriptor.indexCode }.values.map(\.day)
        guard let day = live.max() else { return out }
        out.day = day

        let current = quotes.filter { basket[$0.code] != nil && ETFTime.day($0.timestamp) == day }
            .sorted { $0.amount == $1.amount ? $0.code < $1.code : $0.amount > $1.amount }
        out.quoteCount = current.count
        out.total = current.reduce(0) { $0 + $1.amount }
        out.updated = current.map(\.timestamp).max()
        let largest = max(current.first?.amount ?? 1, 1)
        out.rows = current.map { q in
            Row(code: q.code, name: basket[q.code] ?? q.code,
                amountText: String(format: "%.2f", q.amount / 1e8),
                shareText: out.total > 0 ? String(format: "%.1f%%", q.amount / out.total * 100) : "—",
                changeText: q.changePercent.map { String(format: "%+.2f%%", $0) } ?? "—",
                change: q.changePercent ?? 0,
                amountYuan: q.amount,
                shareOfBasket: out.total > 0 ? q.amount / out.total : nil,
                changePercent: q.changePercent,
                fraction: q.amount / largest)
        }

        let covered = ETFDescriptor.basket.map(\.code).compactMap { code in
            minutes[code].flatMap { $0.day == day ? (code, $0) : nil }
        }
        out.minuteCount = covered.count
        // A failed request may leave a cached series behind the others. Do not advance
        // past it and silently count its missing minutes as zero.
        let edge = covered.map { $0.1.lastSlot }.min() ?? -1
        if edge >= 0 {
            var bars = [Double](repeating: 0, count: edge + 1)
            for (_, series) in covered {
                for slot in 0...edge { bars[slot] += series.amount[slot] ?? 0 }
            }
            var sum = 0.0
            out.bars = bars
            out.cumulative = bars.map { sum += $0; return sum }
        }
        if let series = minutes[ETFDescriptor.indexCode], series.day == day, series.lastSlot >= 0 {
            out.index = Array(series.close[0...series.lastSlot])
        }

        let rowByCode = Dictionary(uniqueKeysWithValues: out.rows.map { ($0.code, $0) })
        for etf in ETFDescriptor.basket {
            let row = rowByCode[etf.code]
            let series = minutes[etf.code].flatMap { $0.day == day && $0.lastSlot >= 0 ? $0 : nil }
            guard row != nil || series != nil else { continue }
            var item = ETFItemDisplay(code: etf.code, name: etf.name)
            if let row {
                item.hasQuote = true
                item.total = row.amountYuan
                item.shareText = row.shareText
                item.changeText = row.changeText
                item.change = row.change
            }
            if let series {
                let last = series.lastSlot
                let itemBars = (0...last).map { series.amount[$0] ?? 0 }
                var sum = 0.0
                item.bars = itemBars
                item.cumulative = itemBars.map { sum += $0; return sum }
                if !item.hasQuote {
                    item.total = item.cumulative.last ?? 0
                }
                if let codeTrades = trades[etf.code], !codeTrades.isEmpty {
                    let through = last == ETFTime.lastSlot ? last : last - 1
                    let classified = ETFBasketVolumeClassification.classifySingle(
                        series: series,
                        trades: codeTrades,
                        basketThroughSlot: through,
                        minuteThroughSlot: last
                    )
                    if classified.bands.hasData { item.volumeBands = classified.bands }
                    if itemBars.count == classified.large.count, classified.large.contains(where: { $0 != nil }) {
                        item.largeBars = classified.large
                        var running = 0.0
                        item.largeCumulative = classified.large.map { value in
                            guard let value else { return nil }
                            running += value
                            return running
                        }
                    }
                }
            }
            out.items[etf.code] = item
        }

        if !trades.isEmpty, out.liveSlot >= 0 {
            let through = out.liveSlot == ETFTime.lastSlot ? out.liveSlot : out.liveSlot - 1
            let largeThrough = out.bars.count - 1
            let classified = ETFBasketVolumeClassification.classifyAll(
                minutes: minutes,
                trades: trades,
                day: day,
                basketThroughSlot: through,
                minuteThroughSlot: largeThrough
            )
            if classified.bands.hasData { out.volumeBands = classified.bands }
            if out.bars.count == classified.large.count, classified.large.contains(where: { $0 != nil }) {
                out.largeBars = classified.large
                out.mediumBars = classified.medium
                out.smallBars = classified.small
                var running = 0.0
                out.largeCumulative = classified.large.map { value in
                    guard let value else { return nil }
                    running += value
                    return running
                }
            }
            if out.bars.count == classified.netBuy.count, classified.netBuy.contains(where: { $0 != nil }) {
                out.largeBuyBars = classified.largeBuy
                out.largeSellBars = classified.largeSell
                out.totalNetBuyBars = classified.netBuy
            }
        }

        out.applyBaseline(baseline)
        return out
    }

    mutating func applyBaseline(_ baseline: ETFBaseline?) {
        guard let baseline, baseline.liveDay == day else { return }
        let filled = baseline.fillingMinuteSeriesIfNeeded()
        previous = filled.previous
        previousDay = filled.previousDay
        average = filled.average
        averageDays = filled.averageDays
        previousMinute = filled.previousMinute
        averageMinute = filled.averageMinute ?? []
        if let now = cumulative.last, liveSlot >= 0 {
            func pace(_ curve: ETFCurve?) -> Double? {
                guard let reference = curve?.value(at: liveSlot), reference > 0 else { return nil }
                return now / reference - 1
            }
            paceAverage = pace(baseline.average)
            pacePrevious = pace(baseline.previous)
        }
        for code in items.keys {
            items[code]?.applyBaseline(baseline.items[code])
        }
    }
}

/// Live intraday curves, bands, and comparison baselines for a single basket ETF.
struct ETFItemDisplay: Codable, Equatable, Sendable {
    var code = ""
    var name = ""
    var total = 0.0
    var hasQuote = false
    var shareText = "—"
    var changeText = "—"
    var change = 0.0
    var bars: [Double] = []
    var cumulative: [Double] = []
    var previous: ETFCurve?
    var previousDay = ""
    var average: ETFCurve?
    var averageDays = 0
    var previousMinute: [Double] = []
    var averageMinute: [Double] = []
    var paceAverage: Double?
    var pacePrevious: Double?
    var volumeBands: ETFBasketVolumeClassification?
    var largeBars: [Double?] = []
    var largeCumulative: [Double?] = []

    var liveSlot: Int { bars.count - 1 }

    mutating func applyBaseline(_ itemBaseline: ETFItemBaseline?) {
        guard let itemBaseline else { return }
        previous = itemBaseline.previous
        previousDay = itemBaseline.previousDay
        average = itemBaseline.average
        averageDays = itemBaseline.averageDays
        previousMinute = ETFBaseline.minuteTurnover(fromCurve: itemBaseline.previous)
        averageMinute = itemBaseline.average.map(ETFBaseline.minuteTurnover(fromCurve:)) ?? []
        if let now = cumulative.last, liveSlot >= 0 {
            func pace(_ curve: ETFCurve?) -> Double? {
                guard let reference = curve?.value(at: liveSlot), reference > 0 else { return nil }
                return now / reference - 1
            }
            paceAverage = pace(itemBaseline.average)
            pacePrevious = pace(itemBaseline.previous)
        }
    }
}

/// Previous-session and multi-day average cumulative curves for one ETF.
struct ETFItemBaseline: Equatable, Sendable, Codable {
    let previousDay: String
    let previous: ETFCurve
    let average: ETFCurve?
    let averageDays: Int
}

/// Comparison curves built once per trading day from five-minute bars.
struct ETFBaseline: Equatable, Sendable, Codable {
    static let averageWindow = 20
    static let minimumAverageDays = 3

    let liveDay: String
    let previousDay: String
    let previous: ETFCurve
    let average: ETFCurve?
    let averageDays: Int
    let previousMinute: [Double]
    let averageMinute: [Double]?
    let items: [String: ETFItemBaseline]
    /// Distinguishes current-schema caches (even if empty) from legacy files lacking `items`.
    let hasItemBaselinesKey: Bool

    static func == (lhs: ETFBaseline, rhs: ETFBaseline) -> Bool {
        lhs.liveDay == rhs.liveDay
            && lhs.previousDay == rhs.previousDay
            && lhs.previous == rhs.previous
            && lhs.average == rhs.average
            && lhs.averageDays == rhs.averageDays
            && lhs.previousMinute == rhs.previousMinute
            && lhs.averageMinute == rhs.averageMinute
            && lhs.items == rhs.items
    }

    enum CodingKeys: String, CodingKey {
        case liveDay, previousDay, previous, average, averageDays, previousMinute, averageMinute, items
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        liveDay = try c.decode(String.self, forKey: .liveDay)
        previousDay = try c.decode(String.self, forKey: .previousDay)
        previous = try c.decode(ETFCurve.self, forKey: .previous)
        average = try c.decodeIfPresent(ETFCurve.self, forKey: .average)
        averageDays = try c.decode(Int.self, forKey: .averageDays)
        previousMinute = try c.decodeIfPresent([Double].self, forKey: .previousMinute) ?? []
        averageMinute = try c.decodeIfPresent([Double].self, forKey: .averageMinute)
        hasItemBaselinesKey = c.contains(.items)
        items = try c.decodeIfPresent([String: ETFItemBaseline].self, forKey: .items) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(liveDay, forKey: .liveDay)
        try c.encode(previousDay, forKey: .previousDay)
        try c.encode(previous, forKey: .previous)
        try c.encodeIfPresent(average, forKey: .average)
        try c.encode(averageDays, forKey: .averageDays)
        try c.encode(previousMinute, forKey: .previousMinute)
        try c.encodeIfPresent(averageMinute, forKey: .averageMinute)
        try c.encode(items, forKey: .items)
    }

    init(liveDay: String, previousDay: String, previous: ETFCurve, average: ETFCurve?,
         averageDays: Int, previousMinute: [Double] = [], averageMinute: [Double]? = nil,
         items: [String: ETFItemBaseline] = [:], hasItemBaselinesKey: Bool = true) {
        self.liveDay = liveDay
        self.previousDay = previousDay
        self.previous = previous
        self.average = average
        self.averageDays = averageDays
        self.previousMinute = previousMinute
        self.averageMinute = averageMinute
        self.items = items
        self.hasItemBaselinesKey = hasItemBaselinesKey
    }

    /// Splits each five-minute bar evenly across its five minute slots (bar close label at slot (k+1)*5).
    static func minuteTurnover(fromFiveMinuteBars bars: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: ETFTime.slotCount)
        let limit = min(bars.count, ETFTime.barsPerDay)
        for k in 0..<limit {
            let slice = bars[k] / 5
            let start = k * 5
            for j in 0..<5 where start + j < out.count { out[start + j] = slice }
        }
        return out
    }

    static func minuteTurnover(fromCurve curve: ETFCurve) -> [Double] {
        guard curve.values.count >= 2 else { return [] }
        let perBar = (0..<curve.values.count - 1).map { curve.values[$0 + 1] - curve.values[$0] }
        return minuteTurnover(fromFiveMinuteBars: perBar)
    }

    /// Older `etf-baseline.json` files only stored cumulative curves; derive minute overlays from them.
    func fillingMinuteSeriesIfNeeded() -> ETFBaseline {
        var prevMin = previousMinute
        var avgMin = averageMinute
        if prevMin.isEmpty {
            prevMin = Self.minuteTurnover(fromCurve: previous)
        }
        if avgMin == nil || avgMin?.isEmpty == true, let average {
            let derived = Self.minuteTurnover(fromCurve: average)
            if !derived.isEmpty { avgMin = derived }
        }
        guard prevMin != previousMinute || avgMin != averageMinute else { return self }
        return ETFBaseline(liveDay: liveDay, previousDay: previousDay, previous: previous,
                           average: average, averageDays: averageDays,
                           previousMinute: prevMin, averageMinute: avgMin,
                           items: items, hasItemBaselinesKey: hasItemBaselinesKey)
    }
    /// `bars`: code → day → 48 five-minute turnover values. A day counts only when all 20 ETFs
    /// have every bar, so the curves are never under-counted.
    static func build(bars: [String: [String: [Double?]]], liveDay: String) -> ETFBaseline? {
        let codes = ETFDescriptor.basket.map(\.code)
        guard codes.allSatisfy({ bars[$0] != nil }) else { return nil }
        let candidates = Set(bars.values.flatMap { $0.keys }).filter { $0 < liveDay }.sorted()
        var sessions: [(day: String, perBar: [Double], cumulative: [Double])] = []
        for day in candidates {
            var basket = [Double](repeating: 0, count: ETFTime.barsPerDay)
            var complete = true
            for code in codes {
                guard let values = bars[code]?[day], values.count == ETFTime.barsPerDay, !values.contains(where: { $0 == nil }) else {
                    complete = false
                    break
                }
                for k in 0..<ETFTime.barsPerDay { basket[k] += values[k] ?? 0 }
            }
            guard complete else { continue }
            var sum = 0.0
            sessions.append((day, basket, basket.map { sum += $0; return sum }))
        }
        guard let last = sessions.last else { return nil }
        let slots = [0] + (1...ETFTime.barsPerDay).map { $0 * 5 }
        let window = sessions.suffix(averageWindow)
        var average: ETFCurve?
        var averageMinute: [Double]?
        if window.count >= minimumAverageDays {
            let meanBar = (0..<ETFTime.barsPerDay).map { k in
                window.reduce(0.0) { $0 + $1.perBar[k] } / Double(window.count)
            }
            var cumulativeMean = 0.0
            let meanCumulative = meanBar.map { cumulativeMean += $0; return cumulativeMean }
            average = ETFCurve(slots: slots, values: [0] + meanCumulative)
            averageMinute = minuteTurnover(fromFiveMinuteBars: meanBar)
        }
        let previousMinute = minuteTurnover(fromFiveMinuteBars: last.perBar)

        var itemBaselines: [String: ETFItemBaseline] = [:]
        for code in codes {
            let dayMap = bars[code] ?? [:]
            var itemSessions: [(day: String, perBar: [Double], cumulative: [Double])] = []
            for day in dayMap.keys.filter({ $0 < liveDay }).sorted() {
                guard let values = dayMap[day], values.count == ETFTime.barsPerDay,
                      !values.contains(where: { $0 == nil }) else { continue }
                let perBar = values.map { $0 ?? 0 }
                var sum = 0.0
                itemSessions.append((day, perBar, perBar.map { sum += $0; return sum }))
            }
            guard let itemLast = itemSessions.last else { continue }
            let itemWindow = itemSessions.suffix(averageWindow)
            var itemAvg: ETFCurve?
            if itemWindow.count >= minimumAverageDays {
                let meanBar = (0..<ETFTime.barsPerDay).map { k in
                    itemWindow.reduce(0.0) { $0 + $1.perBar[k] } / Double(itemWindow.count)
                }
                var cumulativeMean = 0.0
                let meanCumulative = meanBar.map { cumulativeMean += $0; return cumulativeMean }
                itemAvg = ETFCurve(slots: slots, values: [0] + meanCumulative)
            }
            itemBaselines[code] = ETFItemBaseline(
                previousDay: itemLast.day,
                previous: ETFCurve(slots: slots, values: [0] + itemLast.cumulative),
                average: itemAvg,
                averageDays: itemWindow.count
            )
        }

        return ETFBaseline(liveDay: liveDay, previousDay: last.day,
                           previous: ETFCurve(slots: slots, values: [0] + last.cumulative),
                           average: average, averageDays: window.count,
                           previousMinute: previousMinute, averageMinute: averageMinute,
                           items: itemBaselines, hasItemBaselinesKey: true)
    }
}

/// Serial owner of the live data. All parsing and aggregation happens here, never on the
/// main actor. Only the current day's comparison curves are written to disk; everything
/// else is bounded to one day of minutes in memory.
actor ETFWorker: ETFRefreshing {
    private let service: ETFService
    private let fallback: TencentETFService
    private let historyFallback: SinaETFHistoryService
    private let baselineCache: ETFBaselineCache
    private let volumeDetails: ETFVolumeDetailsService
    private let historyArchiver: ETFBasketHistoryArchiver?
    private var trades: [String: [StockVolumeTrade]] = [:]
    private var detailCaches: [String: StockVolumeDetailCache] = [:]
    private var detailRefreshSlot: [String: Int] = [:]
    private var tradesDay = ""
    private var reconciledAtClose = Set<String>()
    private var quotes: [ETFQuote] = []
    private var minutes: [String: ETFMinuteSeries] = [:]
    private var bars: [String: [String: [Double?]]] = [:]
    private var barsDay = ""
    private var baseline: ETFBaseline?
    private var baselineRetryDay = ""
    private var baselineRetryAfter = Date.distantPast

    init(service: ETFService = ETFService(), fallback: TencentETFService = TencentETFService(),
         historyFallback: SinaETFHistoryService = SinaETFHistoryService(),
         baselineCache: ETFBaselineCache = ETFBaselineCache(),
         volumeDetails: ETFVolumeDetailsService? = nil,
         historyArchiver: ETFBasketHistoryArchiver? = nil) {
        self.service = service
        self.fallback = fallback
        self.historyFallback = historyFallback
        self.baselineCache = baselineCache
        self.volumeDetails = volumeDetails ?? ETFVolumeDetailsService(gate: ETFRequestGate(spacing: 0.3))
        self.historyArchiver = historyArchiver
    }

    func refresh() async -> ETFOutcome {
        await refresh(fullDetails: false)
    }

    func refresh(fullDetails: Bool) async -> ETFOutcome {
        var outcome = ETFOutcome()
        let service = service
        let fallback = fallback
        let cachedMinutes = minutes
        let cachedQuotes = quotes
        let targets = ETFDescriptor.basket.map { ($0.code, $0.secid) } + [(ETFDescriptor.indexCode, ETFDescriptor.indexSecid)]

        async let quoteResult = etfAttempt(source: "East Money", operation: "quotes") { try await service.quotes() }
        let minuteResults = await concurrently(targets, limit: 6) { target -> (String, ETFMinuteSeries?, Bool) in
            if let value = await etfAttempt(source: "East Money", operation: "minutes \(target.0)", {
                try await service.minutes(secid: target.1)
            }), let merged = Self.mergeMinutes(cachedMinutes[target.0], value) {
                return (target.0, merged, false)
            }
            // The realtime trends host is more aggressively throttled than the history host;
            // its 1-minute bars keep the chart alive without adding another provider.
            if let value = await etfAttempt(source: "East Money bars", operation: "minutes \(target.0)", {
                try await service.minuteBars(secid: target.1)
            }), let merged = Self.mergeMinutes(cachedMinutes[target.0], value) {
                return (target.0, merged, true)
            }
            if let value = await etfAttempt(source: "Tencent", operation: "minutes \(target.0)", {
                try await fallback.minutes(code: target.0)
            }), let merged = Self.mergeMinutes(cachedMinutes[target.0], value) {
                return (target.0, merged, true)
            }
            return (target.0, nil, false)
        }
        let fetched = await quoteResult ?? []
        guard !Task.isCancelled else { return outcome }
        let fetchedQuotes = Dictionary(fetched.map { ($0.code, $0) }, uniquingKeysWith: { a, b in
            a.timestamp >= b.timestamp ? a : b
        })
        // Use a median of the current basket and each symbol's quote time, rather
        // than wall-clock time or a single outlier, to detect a stalled feed.
        let days = minuteResults.filter { $0.0 != ETFDescriptor.indexCode }.compactMap { $0.1?.day }
        let counts = Dictionary(days.map { ($0, 1) }, uniquingKeysWith: +)
        let referenceDay = counts.max { a, b in a.value == b.value ? a.key < b.key : a.value < b.value }?.key
        let slots = minuteResults.compactMap { code, series, _ -> Int? in
            guard code != ETFDescriptor.indexCode, let series, series.day == referenceDay else { return nil }
            return series.lastSlot
        }.sorted()
        let referenceSlot = slots.count >= 5 ? slots[slots.count / 2] : nil
        func stalled(_ code: String, _ series: ETFMinuteSeries) -> Bool {
            if let referenceDay, let referenceSlot, Self.isStale(series, day: referenceDay, slot: referenceSlot) { return true }
            if let quote = fetchedQuotes[code], let slot = Self.quoteSlot(quote.timestamp) {
                return Self.isStale(series, day: ETFTime.day(quote.timestamp), slot: slot)
            }
            return false
        }
        let stale = minuteResults.filter { code, series, _ in
            guard code != ETFDescriptor.indexCode, let series else { return false }
            return stalled(code, series)
        }
        let recovered = await concurrently(stale, limit: 6) { entry -> (String, ETFMinuteSeries?, Bool) in
            guard !entry.2, let existing = entry.1 else { return entry }
            if let secid = ETFDescriptor.basket.first(where: { $0.code == entry.0 })?.secid,
               let value = await etfAttempt(source: "East Money bars", operation: "stale minutes \(entry.0)", {
                   try await service.minuteBars(secid: secid)
               }), let merged = Self.mergeMinutes(existing, value),
               merged.day > existing.day || merged.lastSlot > existing.lastSlot {
                return (entry.0, merged, true)
            }
            guard let value = await etfAttempt(source: "Tencent", operation: "stale minutes \(entry.0)", {
                try await fallback.minutes(code: entry.0)
            }), let merged = Self.mergeMinutes(existing, value),
                  merged.day > existing.day || merged.lastSlot > existing.lastSlot else { return entry }
            return (entry.0, merged, true)
        }
        let recoveredByCode = Dictionary(uniqueKeysWithValues: recovered.map { ($0.0, $0) })
        var nextMinutes = cachedMinutes
        for result in minuteResults {
            let (code, series, usedFallback) = recoveredByCode[result.0] ?? result
            if let series {
                nextMinutes[code] = series
                if usedFallback && code != ETFDescriptor.indexCode { outcome.fallbackMinutes += 1 }
                if code != ETFDescriptor.indexCode, stalled(code, series) { outcome.failedMinutes += 1 }
            } else if code != ETFDescriptor.indexCode { outcome.failedMinutes += 1 }
        }

        guard !Task.isCancelled else { return outcome }
        let oldQuotes = Dictionary(cachedQuotes.map { ($0.code, $0) }, uniquingKeysWith: { a, b in a.timestamp >= b.timestamp ? a : b })
        let minuteDay = ETFDescriptor.basket.compactMap { nextMinutes[$0.code]?.day }.max()
        func usableQuote(_ quote: ETFQuote) -> Bool {
            (oldQuotes[quote.code].map { quote.timestamp >= $0.timestamp } ?? true) &&
                (minuteDay.map { ETFTime.day(quote.timestamp) >= $0 } ?? true)
        }
        let usable = fetched.filter(usableQuote)
        let primaryCodes = Set(usable.map(\.code))
        let missing = targets.map(\.0).filter { !primaryCodes.contains($0) }
        var replacement: [ETFQuote] = []
        if !missing.isEmpty {
            replacement = await etfAttempt(source: "Tencent", operation: "quotes") {
                try await fallback.quotes(codes: missing)
            } ?? []
            replacement = replacement.filter(usableQuote)
        }
        let available = primaryCodes.union(replacement.map(\.code))
        outcome.fallbackQuotes = !replacement.isEmpty
        outcome.quotesFailed = ETFDescriptor.basket.contains { !available.contains($0.code) }
        guard !Task.isCancelled else { return outcome }
        quotes = Self.mergeQuotes(cachedQuotes, usable + replacement)
        minutes = nextMinutes

        let displayDay = ETFDescriptor.basket.compactMap { nextMinutes[$0.code]?.day }.max()
        if let displayDay {
            if tradesDay != displayDay {
                trades = [:]
                detailCaches = [:]
                detailRefreshSlot = [:]
                reconciledAtClose.removeAll()
                tradesDay = displayDay
            }
            let candidates = ETFDescriptor.basket.filter { etf in
                guard let series = nextMinutes[etf.code], series.day == displayDay, series.lastSlot >= 0 else { return false }
                if fullDetails && series.lastSlot == ETFTime.lastSlot {
                    return !reconciledAtClose.contains(etf.code) || cachedMinutes[etf.code]?.amount != series.amount
                }
                if detailCaches[etf.code] == nil { return true }
                return series.lastSlot > (detailRefreshSlot[etf.code] ?? -1)
            }
            let neverLoaded = candidates.filter { detailCaches[$0.code] == nil }
            let behind = candidates
                .filter { detailCaches[$0.code] != nil }
                .sorted { (detailRefreshSlot[$0.code] ?? -1) < (detailRefreshSlot[$1.code] ?? -1) }
            let toFetch: [ETFDescriptor]
            if fullDetails {
                toFetch = neverLoaded + behind
            } else if !neverLoaded.isEmpty {
                toFetch = Array((neverLoaded + behind).prefix(10))
            } else {
                toFetch = Array(behind.prefix(Self.incrementalDetailBatch))
            }
            if !toFetch.isEmpty {
                let cacheSnapshot = detailCaches
                let minutesForDetails = nextMinutes
                let volumeSvc = volumeDetails
                let fetched = await concurrently(toFetch, limit: 3) { etf -> (String, StockVolumeDetailCache?, [StockVolumeTrade]?, Int?) in
                    let slot = minutesForDetails[etf.code]?.lastSlot
                    let cached = cacheSnapshot[etf.code] ?? StockVolumeDetailCache()
                    let snapshot = await etfAttempt(source: "East Money", operation: "details \(etf.code)") {
                        try await volumeSvc.details(code: etf.code, secid: etf.secid, cache: cached)
                    }
                    guard let snapshot else { return (etf.code, nil, nil, slot) }
                    return (etf.code, snapshot.cache, snapshot.trades, slot)
                }
                guard !Task.isCancelled else { return outcome }
                for (code, updatedCache, value, slot) in fetched {
                    if let value, !value.isEmpty {
                        if let updatedCache, !updatedCache.isEmpty { detailCaches[code] = updatedCache }
                        trades[code] = value
                        if let slot { detailRefreshSlot[code] = slot }
                    } else if detailCaches[code] == nil, trades[code] == nil {
                        outcome.failedVolumeDetails += 1
                    }
                }
            }
        }

        if let displayDay, baseline?.liveDay != displayDay, let historyArchiver,
           let archived = await historyArchiver.session(day: displayDay)?.baseline {
            baseline = archived
        }
        let normalizedBaseline: ETFBaseline? = {
            guard let baseline else { return nil }
            let filled = baseline.fillingMinuteSeriesIfNeeded()
            if filled != baseline {
                self.baseline = filled
                baselineCache.save(filled)
            }
            return filled
        }()

        let display = ETFDisplay.build(quotes: quotes, minutes: minutes, baseline: normalizedBaseline,
                                       trades: tradesDay == displayDay ? trades : [:])
        if display.liveSlot == ETFTime.lastSlot {
            reconciledAtClose = Set(display.items.values.compactMap { item in
                item.volumeBands?.coverage == 1 ? item.code : nil
            })
        }
        outcome.baselineMissing = !display.isEmpty && display.previous == nil
        outcome.display = display
        outcome.rateLimited = await service.gate.isCoolingDown()
        if let historyArchiver {
            await historyArchiver.maybeFinalize(
                display: display,
                minutes: minutes,
                trades: tradesDay == displayDay ? trades : [:],
                baseline: normalizedBaseline
            )
        }
        return outcome
    }

    /// After the first full basket load, at most this many ETFs refresh trade details per minute tick.
    private static let incrementalDetailBatch = 6

    private static func quoteSlot(_ date: Date) -> Int? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let components = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = components.hour, let minute = components.minute else { return nil }
        return ETFTime.slot(hour: hour, minute: minute)
    }

    /// Five slots tolerate normal provider delays without letting a stalled series freeze the basket.
    static func isStale(_ series: ETFMinuteSeries, day: String, slot: Int) -> Bool {
        series.day < day || (series.day == day && series.lastSlot + 5 < slot)
    }

    /// Keep newer per-symbol quotes when the server returns a partial or delayed batch.
    static func mergeQuotes(_ cached: [ETFQuote], _ incoming: [ETFQuote]) -> [ETFQuote] {
        var merged = Dictionary(cached.map { ($0.code, $0) }, uniquingKeysWith: { a, b in
            a.timestamp >= b.timestamp ? a : b
        })
        for quote in incoming where merged[quote.code].map({ quote.timestamp >= $0.timestamp }) ?? true {
            merged[quote.code] = quote
        }
        return Array(merged.values)
    }

    /// Reject older or truncated responses; fill gaps from the existing same-day series.
    /// Values present in a current response still replace old values, allowing corrections.
    /// A kline fallback merges the opening auction into slot 0, so its missing slot 1 is never
    /// filled from a trends series — that would count the first minute twice.
    static func mergeMinutes(_ cached: ETFMinuteSeries?, _ incoming: ETFMinuteSeries) -> ETFMinuteSeries? {
        guard let cached else { return incoming }
        if incoming.day < cached.day { return nil }
        if incoming.day > cached.day { return incoming }
        guard incoming.lastSlot >= cached.lastSlot else { return nil }
        var merged = incoming
        for slot in 0..<min(merged.amount.count, cached.amount.count) {
            guard merged.amount[slot] == nil else { continue }
            if incoming.combinesOpeningMinute && slot <= 1 { continue }
            merged.amount[slot] = cached.amount[slot]
            merged.close[slot] = cached.close[slot]
        }
        return merged
    }

    func prepareBaseline(for day: String) async -> ETFBaseline? {
        if let existing = baseline, existing.liveDay == day {
            let filled = existing.fillingMinuteSeriesIfNeeded()
            baseline = filled
            return filled
        }
        // Reuse today's curves after a restart or upgrade instead of refetching them.
        if let cached = baselineCache.load(day: day) {
            let filled = cached.fillingMinuteSeriesIfNeeded()
            baseline = filled
            if filled != cached { baselineCache.save(filled) }
            return filled
        }
        if baselineRetryDay == day && Date() < baselineRetryAfter { return nil }
        await loadBaseline(for: day)
        guard !Task.isCancelled else { return nil }
        if let baseline, baseline.liveDay == day {
            baselineCache.save(baseline)
        } else {
            baselineRetryDay = day
            baselineRetryAfter = Date().addingTimeInterval(300)
        }
        return baseline?.liveDay == day ? baseline : nil
    }

    private func loadBaseline(for day: String) async {
        if barsDay != day { bars = [:]; barsDay = day }
        let service = service
        let historyFallback = historyFallback
        let missing = ETFDescriptor.basket.filter { bars[$0.code] == nil }
        let fetched = await concurrently(missing, limit: 6) { etf -> (String, [String: [Double?]]?) in
            let primary = await etfAttempt(source: "East Money", operation: "history \(etf.code)") {
                try await service.bars(secid: etf.secid)
            }
            if let primary { return (etf.code, primary) }
            // East Money blocks the whole history host under load; Sina serves the same
            // bar-close-labelled 5-minute turnover, so one source failing does not blank the curves.
            let value = await etfAttempt(source: "Sina", operation: "history \(etf.code)") {
                try await historyFallback.bars(code: etf.code)
            }
            return (etf.code, value)
        }
        guard !Task.isCancelled, barsDay == day else { return }
        for (code, days) in fetched { if let days { bars[code] = days } }
        baseline = ETFBaseline.build(bars: bars, liveDay: day)
        // Incomplete data must be fetched again, otherwise one partial response blocks recovery all day.
        if baseline != nil || bars.count == ETFDescriptor.basket.count { bars = [:] }
    }
}

struct ETFOutcome: Sendable {
    var display = ETFDisplay()
    var quotesFailed = false
    var failedMinutes = 0
    var baselineMissing = false
    var fallbackQuotes = false
    /// Minute series served by a non-primary source (East Money history bars or Tencent).
    var fallbackMinutes = 0
    var failedVolumeDetails = 0
    /// The realtime gate is cooling down after throttling or repeated transport failures;
    /// automatic polling should back off.
    var rateLimited = false
}

protocol ETFRefreshing: Sendable {
    func refresh() async -> ETFOutcome
    func refresh(fullDetails: Bool) async -> ETFOutcome
    func prepareBaseline(for day: String) async -> ETFBaseline?
}

extension ETFRefreshing {
    func refresh(fullDetails: Bool) async -> ETFOutcome { await refresh() }
    func prepareBaseline(for day: String) async -> ETFBaseline? { nil }
}

/// Runs `work` over `items` with at most `limit` in flight.
private func concurrently<Item: Sendable, Result: Sendable>(
    _ items: [Item], limit: Int, _ work: @escaping @Sendable (Item) async -> Result
) async -> [Result] {
    await withTaskGroup(of: Result.self) { group in
        var iterator = items.makeIterator()
        var results: [Result] = []
        for _ in 0..<limit {
            guard let item = iterator.next() else { break }
            group.addTask { await work(item) }
        }
        while let result = await group.next() {
            results.append(result)
            if let item = iterator.next() { group.addTask { await work(item) } }
        }
        return results
    }
}
