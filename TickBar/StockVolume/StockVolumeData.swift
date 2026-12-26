import Foundation

/// These are sizes of public trade-detail records, which may combine several executions.
/// Amounts are estimates (last price × hands × 100), not original order amounts.
enum StockVolumeBand: Int, CaseIterable, Sendable {
    case large, medium, small

    static func classify(amount: Double) -> Self {
        if amount >= 1_000_000 { return .large }
        if amount >= 100_000 { return .medium }
        return .small
    }

    var title: String { L("volume.band.\(rawValue)") }
    var threshold: String { L("volume.threshold.\(rawValue)") }
}

struct StockVolumeTrade: Equatable, Sendable {
    let slot: Int
    let hands: Double
    let estimatedAmount: Double
    let side: Int // East Money: 1 = sell, 2 = buy, 4 = neutral.
    var band: StockVolumeBand { .classify(amount: estimatedAmount) }
}

enum StockVolumeQuality: String, Codable, Sendable {
    case exact, partial, estimated, unknown

    var title: String { L("volume.quality.\(rawValue)") }
}

struct StockVolumeMinute: Codable, Equatable, Identifiable, Sendable {
    let slot: Int
    let total: Double
    var classified = [Double](repeating: 0, count: 3)
    var buyAmounts = [Double](repeating: 0, count: 3)
    var sellAmounts = [Double](repeating: 0, count: 3)
    var neutralAmounts = [Double](repeating: 0, count: 3)
    var quality: StockVolumeQuality = .exact
    var buyAmount: Double { buyAmounts.reduce(0, +) }
    var sellAmount: Double { sellAmounts.reduce(0, +) }
    var netAmounts: [Double]? {
        missing == 0 ? zip(buyAmounts, sellAmounts).map { $0.0 - $0.1 } : nil
    }
    /// Positive and negative categories stack separately, even when their combined net is zero.
    var netExtent: Double {
        guard let netAmounts else { return 0 }
        return max(netAmounts.filter { $0 > 0 }.reduce(0, +),
                   -netAmounts.filter { $0 < 0 }.reduce(0, +))
    }
    var id: Int { slot }
    var covered: Double { classified.reduce(0, +) }
    /// Scaled estimates can leave sub-hand float noise; only a real residual is unknown.
    var missing: Double {
        let residual = total - covered
        return residual > 0.01 ? residual : 0
    }
    /// A missing minute has no known net amount; reconciled neutral-only volume has net zero.
    var netAmount: Double? { missing == 0 ? buyAmount - sellAmount : nil }
}

struct StockVolumeSummary: Codable, Equatable, Sendable {
    var hands: Double = 0
    var buy: Double = 0
    var sell: Double = 0
    var neutral: Double = 0
    var net: Double { buy - sell }
}

enum StockVolumeSource: String, Codable, Sendable {
    case eastMoney, tencent, sina, unavailable
    var title: String { L("volume.source.\(rawValue)") }
}

struct StockVolumeDisplay: Codable, Equatable, Sendable {
    let day: String
    let minuteSource: StockVolumeSource
    let detailSource: StockVolumeSource
    let throughSlot: Int
    let minutes: [StockVolumeMinute]
    let summaries: [StockVolumeSummary]
    var detailWarning: String?
    var total: Double { minutes.reduce(0) { $0 + $1.total } }
    var covered: Double { summaries.reduce(0) { $0 + $1.hands } }
    var coverage: Double { total > 0 ? covered / total : 0 }
    var partialMinutes: Int { minutes.reduce(0) { $0 + ($1.quality == .partial ? 1 : 0) } }
    var estimatedMinutes: Int { minutes.reduce(0) { $0 + ($1.quality == .estimated ? 1 : 0) } }
    var inconsistentMinutes: Int { minutes.reduce(0) { $0 + ($1.quality == .unknown ? 1 : 0) } }

    /// Completed minutes are published with a confidence: exact (including a small rounding
    /// tolerance), partial (observed records with an explicit unknown remainder when the detail
    /// feed only covers part of the minute), estimated (a small over-count scaled down or a
    /// composition borrowed from a reconciled 3-minute window), or unknown. Observed records are
    /// never discarded; data is never invented for a minute that cannot be validated by its own
    /// or a neighbouring window.
    static func build(day: String, reference: [Int: Double], trades: [StockVolumeTrade],
                      minuteSource: StockVolumeSource = .eastMoney, detailSource: StockVolumeSource = .eastMoney) throws -> Self {
        guard let lastReference = reference.keys.max(), let lastTrade = trades.map(\.slot).max() else {
            throw StockVolumeError.noTrades
        }
        let last = min(lastReference, lastTrade)
        let through = last == ETFTime.lastSlot ? last : last - 1
        guard through >= 0 else { throw StockVolumeError.noTrades }
        var grouped = [[StockVolumeTrade]](repeating: [], count: through + 1)
        for trade in trades where trade.slot >= 0 && trade.slot <= through {
            grouped[trade.slot].append(trade)
        }
        var minutes: [StockVolumeMinute] = []
        minutes.reserveCapacity(min(reference.count, through + 1))
        var deferred: [Int] = []
        for slot in 0...through {
            guard let total = reference[slot] else { continue }
            let records = grouped[slot]
            var detailTotal = 0.0
            for t in records { detailTotal += t.hands }
            var minute = StockVolumeMinute(slot: slot, total: total)
            let tolerance = max(2, total * 0.001)
            if detailTotal == 0, total == 0 {
                minute.quality = .exact
            } else if detailTotal > 0, abs(detailTotal - total) <= tolerance {
                classify(records, into: &minute, scale: total / detailTotal)
                minute.quality = .exact
            } else if total > 0, detailTotal > total, detailTotal <= total * 1.02 {
                classify(records, into: &minute, scale: total / detailTotal)
                minute.quality = .estimated
            } else if total > 0, detailTotal > 0, detailTotal < total {
                // The observed records are authoritative for themselves; the remainder is
                // reported as unknown instead of being scaled away.
                classify(records, into: &minute, scale: 1)
                minute.quality = .partial
            } else {
                minute.quality = .unknown
                deferred.append(minutes.count)
            }
            minutes.append(minute)
        }
        guard !minutes.isEmpty else { throw StockVolumeError.noTrades }
        estimateFromWindows(&minutes, deferred: deferred, reference: reference, grouped: grouped, through: through)
        var summaries = [StockVolumeSummary](repeating: .init(), count: StockVolumeBand.allCases.count)
        for minute in minutes {
            for index in summaries.indices {
                summaries[index].hands += minute.classified[index]
                summaries[index].buy += minute.buyAmounts[index]
                summaries[index].sell += minute.sellAmounts[index]
                summaries[index].neutral += minute.neutralAmounts[index]
            }
        }
        return Self(day: day, minuteSource: minuteSource, detailSource: detailSource,
                    throughSlot: through, minutes: minutes, summaries: summaries)
    }

    /// Scales the observed composition to the reference total. Only used within the rounding
    /// tolerance or a small over-count, never to fabricate missing records.
    private static func classify(_ records: [StockVolumeTrade], into minute: inout StockVolumeMinute, scale: Double) {
        guard scale.isFinite, scale > 0 else { return }
        for trade in records {
            let index = trade.band.rawValue
            minute.classified[index] += trade.hands * scale
            if trade.side == 2 {
                minute.buyAmounts[index] += trade.estimatedAmount * scale
            } else if trade.side == 1 {
                minute.sellAmounts[index] += trade.estimatedAmount * scale
            } else {
                minute.neutralAmounts[index] += trade.estimatedAmount * scale
            }
        }
    }

    /// A minute with too few records can borrow the composition of a 3-minute window when the
    /// window as a whole reconciles. This repairs boundary attribution without inventing volume.
    private static func estimateFromWindows(_ minutes: inout [StockVolumeMinute], deferred: [Int],
                                            reference: [Int: Double], grouped: [[StockVolumeTrade]],
                                            through: Int) {
        for index in deferred {
            let slot = minutes[index].slot
            let total = minutes[index].total
            let lower = max(0, slot - 1)
            let upper = min(through, slot + 1)
            var windowTotal = 0.0
            var windowDetail = 0.0
            var hands = [Double](repeating: 0, count: 3)
            var buy = hands, sell = hands, neutral = hands
            for candidate in lower...upper {
                guard let value = reference[candidate] else { continue }
                windowTotal += value
                for trade in grouped[candidate] {
                    windowDetail += trade.hands
                    let band = trade.band.rawValue
                    hands[band] += trade.hands
                    if trade.side == 2 { buy[band] += trade.estimatedAmount }
                    else if trade.side == 1 { sell[band] += trade.estimatedAmount }
                    else { neutral[band] += trade.estimatedAmount }
                }
            }
            let tolerance = max(2, windowTotal * 0.01)
            guard windowTotal > 0, windowDetail > 0,
                  abs(windowDetail - windowTotal) <= tolerance else { continue }
            let scale = total / windowDetail
            guard scale.isFinite, scale >= 0 else { continue }
            var minute = minutes[index]
            minute.classified = hands.map { $0 * scale }
            minute.buyAmounts = buy.map { $0 * scale }
            minute.sellAmounts = sell.map { $0 * scale }
            minute.neutralAmounts = neutral.map { $0 * scale }
            minute.quality = .estimated
            minutes[index] = minute
        }
    }

    /// Fills minutes a newer snapshot could not reconcile with the last complete ones.
    /// Within one trading day the visible range and classified coverage only move forward;
    /// a slower, truncated or fallback snapshot never removes earlier results.
    static func merging(previous: StockVolumeDisplay?, _ incoming: StockVolumeDisplay) -> StockVolumeDisplay {
        guard let previous else { return incoming }
        if incoming.day < previous.day { return previous }
        if incoming.day > previous.day { return incoming }
        let new = Dictionary(incoming.minutes.map { ($0.slot, $0) }, uniquingKeysWith: { first, _ in first })
        let old = Dictionary(previous.minutes.map { ($0.slot, $0) }, uniquingKeysWith: { first, _ in first })
        let through = max(previous.throughSlot, incoming.throughSlot)
        var minutes: [StockVolumeMinute] = []
        minutes.reserveCapacity(max(new.count, old.count))
        for slot in 0...through {
            let candidate = new[slot]
            let fallback = old[slot]
            let chosen: StockVolumeMinute?
            if let candidate, candidate.missing == 0 {
                chosen = candidate
            } else if let fallback, fallback.missing == 0 || fallback.covered > (candidate?.covered ?? 0) {
                chosen = fallback
            } else {
                chosen = candidate ?? fallback
            }
            if let chosen { minutes.append(chosen) }
        }
        guard !minutes.isEmpty else { return incoming }
        var summaries = [StockVolumeSummary](repeating: .init(), count: StockVolumeBand.allCases.count)
        for minute in minutes {
            for index in summaries.indices {
                summaries[index].hands += minute.classified[index]
                summaries[index].buy += minute.buyAmounts[index]
                summaries[index].sell += minute.sellAmounts[index]
                summaries[index].neutral += minute.neutralAmounts[index]
            }
        }
        return Self(day: incoming.day, minuteSource: incoming.minuteSource, detailSource: incoming.detailSource,
                    throughSlot: through, minutes: minutes, summaries: summaries, detailWarning: incoming.detailWarning)
    }
}

enum StockVolumeError: LocalizedError {
    case unsupported, invalidResponse, noTrades, dateMismatch
    var errorDescription: String? {
        switch self {
        case .unsupported: return L("volume.unsupported")
        case .invalidResponse: return L("volume.invalidResponse")
        case .noTrades: return L("volume.noTrades")
        case .dateMismatch: return L("volume.dateMismatch")
        }
    }
}

protocol StockVolumeFetching: Sendable {
    /// `forceDetails` bypasses the "minute series did not advance" cache and is used by manual refresh.
    func fetch(symbol: SymbolID, forceDetails: Bool) async throws -> StockVolumeDisplay
}

extension StockVolumeFetching {
    func fetch(symbol: SymbolID) async throws -> StockVolumeDisplay {
        try await fetch(symbol: symbol, forceDetails: true)
    }
}

struct StockVolumeMinuteSnapshot: Sendable {
    let day: String
    let volumes: [Int: Double]
    let source: StockVolumeSource
    var lastSlot: Int { volumes.keys.max() ?? -1 }
}

struct StockVolumeDetailSnapshot: Sendable {
    /// East Money has no date field; Tencent supplies one for validation.
    let day: String?
    let trades: [StockVolumeTrade]
    /// East Money rows for next-round merging; empty for Tencent.
    let rows: [String]
    let source: StockVolumeSource
}

/// Incremental cache of deduplicated East Money detail rows and their parsed trades.
/// Avoids O(N) re-hashing and re-parsing of all prior ticks on every incremental refresh.
struct StockVolumeDetailCache: Sendable {
    private(set) var rows: [String] = []
    private var seen: Set<String> = []
    private(set) var trades: [StockVolumeTrade] = []

    var isEmpty: Bool { rows.isEmpty }

    mutating func merge(incoming: [String]) {
        if rows.isEmpty {
            rows.reserveCapacity(incoming.count)
            seen.reserveCapacity(incoming.count)
            trades.reserveCapacity(incoming.count)
        }
        for row in incoming where seen.insert(row).inserted {
            rows.append(row)
            if let trade = StockVolumeService.parseSingleDetailRow(row) {
                trades.append(trade)
            }
        }
    }
}

/// The two data legs kept separate so the worker can reuse cached rows and skip a details
/// request when the minute series has not advanced.
protocol StockVolumeSnapshotFetching: Sendable {
    func minutes(symbol: SymbolID) async throws -> StockVolumeMinuteSnapshot
    func details(symbol: SymbolID, cachedRows: [String]) async throws -> StockVolumeDetailSnapshot
}

struct StockFeedFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Independent per-leg cooldowns. A cooling provider remains a last resort if all alternatives fail.
actor StockFeedRoute {
    private var retryAt: [StockVolumeSource: Date] = [:]

    func order(_ sources: [StockVolumeSource], now: Date = Date()) -> [StockVolumeSource] {
        let ready = sources.filter { (retryAt[$0] ?? .distantPast) <= now }
        return ready + sources.filter { !ready.contains($0) }
    }

    func record(_ source: StockVolumeSource, failed: Bool, now: Date = Date()) {
        retryAt[source] = failed ? now.addingTimeInterval(300) : nil
    }
}

struct StockVolumeService: StockVolumeFetching, StockVolumeSnapshotFetching {
    let http: HTTPClient
    let gate: ETFRequestGate
    private let tencent: TencentStockVolumeService
    private let minuteRoute = StockFeedRoute()
    private let detailRoute = StockFeedRoute()
    init(http: HTTPClient = HTTPClient(defaultHeaders: ["Referer": "https://quote.eastmoney.com/"]),
         gate: ETFRequestGate = ETFRequestGate()) {
        self.http = http
        self.gate = gate
        self.tencent = TencentStockVolumeService(http: http)
    }

    /// A-share individual stocks only; exclude indices and funds sharing the same market tag.
    static func supports(_ symbol: SymbolID) -> Bool {
        guard symbol.market == .a, symbol.code.count == 6, symbol.code.allSatisfy(\.isNumber) else { return false }
        return ["600", "601", "603", "605", "688", "689", "000", "001", "002", "003", "300", "301"]
            .contains { symbol.code.hasPrefix($0) }
    }

    private func request(path: String, query: [String: String]) async throws -> Data {
        var url = URLComponents(string: "https://push2.eastmoney.com/api/qt/stock/\(path)/get")!
        url.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return try await Self.retrying {
            try await etfRequest(gate: self.gate) {
                try await self.http.fetchData(url: url.url!, timeout: 15)
            }
        }
    }

    /// One retry for transient failures; 429 and invalid data fall through to Tencent at once.
    private static func retrying<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch {
            guard !Task.isCancelled, isTransient(error) else { throw error }
            try await Task.sleep(nanoseconds: UInt64.random(in: 300_000_000...700_000_000))
            return try await operation()
        }
    }

    private static func isTransient(_ error: Error) -> Bool {
        guard let http = error as? HTTPError else { return false }
        switch http {
        case .transport: return true
        case .badStatus(let status): return status >= 500 && status != 501
        case .rateLimited, .decoding: return false
        }
    }

    func fetch(symbol: SymbolID, forceDetails: Bool) async throws -> StockVolumeDisplay {
        async let minuteLeg = minutes(symbol: symbol)
        async let detailLeg = details(symbol: symbol, cachedRows: [])
        return try Self.build(minutes: try await minuteLeg, details: try await detailLeg)
    }

    private func routed<Value>(_ route: StockFeedRoute, sources: [StockVolumeSource], label: String,
                               fetch: (StockVolumeSource) async throws -> Value) async throws -> Value {
        var failures: [String] = []
        for source in await route.order(sources) {
            try Task.checkCancellation()
            do {
                let result = try await fetch(source)
                await route.record(source, failed: false)
                return result
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                await route.record(source, failed: true)
                let reason = (error as? HTTPError)?.description ?? error.localizedDescription
                failures.append("\(source.title) \(reason)")
            }
        }
        throw StockFeedFailure(message: label + " · " + failures.joined(separator: " / "))
    }

    func minutes(symbol: SymbolID) async throws -> StockVolumeMinuteSnapshot {
        guard Self.supports(symbol), let secid = SymbolEncoder.eastMoney(symbol),
              let code = SymbolEncoder.tencent(symbol) else { throw StockVolumeError.unsupported }
        return try await routed(minuteRoute, sources: [.eastMoney, .tencent, .sina], label: L("volume.minutesFeed")) { source in
            let reference: (day: String, volumes: [Int: Double])
            switch source {
            case .eastMoney:
                let data = try await request(path: "trends2", query: [
                    "secid": secid, "fields1": "f1,f2,f3,f4,f5,f6,f7",
                    "fields2": "f51,f52,f53,f54,f55,f56,f57,f58", "ndays": "1", "iscr": "0"
                ])
                reference = try Self.parseMinutes(data, code: symbol.code)
            case .tencent:
                reference = try await tencent.fetchMinutes(symbol: code)
            case .sina:
                let url = URL(string: "https://quotes.sina.cn/cn/api/json_v2.php/CN_MarketDataService.getKLineData?symbol=\(code)&scale=1&ma=no&datalen=241")!
                let data = try await http.fetchData(url: url, headers: ["Referer": "https://finance.sina.com.cn/"], timeout: 15)
                reference = try Self.parseSinaMinutes(data)
            case .unavailable: throw StockVolumeError.unsupported
            }
            return StockVolumeMinuteSnapshot(day: reference.day, volumes: reference.volumes, source: source)
        }
    }

    static func parseSinaMinutes(_ data: Data) throws -> (day: String, volumes: [Int: Double]) {
        struct Bar: Decodable { let day: String; let volume: String }
        var day = ""
        var volumes: [Int: Double] = [:]
        for bar in try JSONDecoder().decode([Bar].self, from: data) {
            guard bar.day.hasSuffix(":00"), let time = ETFTime.parse(bar.day.dropLast(3)),
                  let shares = Double(bar.volume), shares.isFinite, shares >= 0 else { continue }
            if time.day > day { day = String(time.day); volumes.removeAll() }
            if time.day == day { volumes[time.slot] = shares / 100 }
        }
        guard !volumes.isEmpty else { throw StockVolumeError.noTrades }
        return (day, volumes)
    }

    func details(symbol: SymbolID, cachedRows: [String]) async throws -> StockVolumeDetailSnapshot {
        var cache = StockVolumeDetailCache()
        if !cachedRows.isEmpty {
            cache.merge(incoming: cachedRows)
        }
        return try await details(symbol: symbol, cache: &cache)
    }

    func details(symbol: SymbolID, cache: inout StockVolumeDetailCache) async throws -> StockVolumeDetailSnapshot {
        guard Self.supports(symbol), let secid = SymbolEncoder.eastMoney(symbol) else {
            throw StockVolumeError.unsupported
        }
        return try await routed(detailRoute, sources: [.eastMoney, .tencent], label: L("volume.detailsFeed")) { source in
            if source == .tencent {
                guard let code = SymbolEncoder.tencent(symbol) else { throw StockVolumeError.unsupported }
                let snapshot = try await tencent.fetchDetails(symbol: code)
                guard !snapshot.trades.isEmpty else { throw StockVolumeError.noTrades }
                return StockVolumeDetailSnapshot(day: snapshot.day, trades: snapshot.trades, rows: [], source: source)
            }
            let data = try await request(path: "details", query: [
                "secid": secid, "fields1": "f1,f2,f3,f4,f5",
                "fields2": "f51,f52,f53,f54,f55", "pos": "-100000", "iscca": "1"
            ])
            let incoming = try Self.extractDetailRows(data, code: symbol.code)
            cache.merge(incoming: incoming)
            guard !cache.trades.isEmpty else { throw StockVolumeError.noTrades }
            return StockVolumeDetailSnapshot(day: nil, trades: cache.trades, rows: cache.rows, source: .eastMoney)
        }
    }

    static func build(minutes: StockVolumeMinuteSnapshot,
                      details: StockVolumeDetailSnapshot) throws -> StockVolumeDisplay {
        if let day = details.day, day != minutes.day { throw StockVolumeError.dateMismatch }
        return try StockVolumeDisplay.build(day: minutes.day, reference: minutes.volumes, trades: details.trades,
                                            minuteSource: minutes.source, detailSource: details.source)
    }

    private struct Envelope: Decodable {
        struct Body: Decodable {
            let code: String
            let trends: [String]?
            let details: [String]?
        }
        let data: Body?
    }

    static func parseMinutes(_ data: Data, code: String) throws -> (day: String, volumes: [Int: Double]) {
        guard let body = try JSONDecoder().decode(Envelope.self, from: data).data,
              body.code == code, let rows = body.trends else { throw StockVolumeError.invalidResponse }
        var day = ""
        var volumes: [Int: Double] = [:]
        for row in rows {
            let f = row.split(separator: ",", omittingEmptySubsequences: false)
            guard f.count >= 6, let time = ETFTime.parse(f[0]),
                  let volume = Double(f[5]), volume.isFinite, volume >= 0 else { continue }
            let rowDay = String(time.day)
            if rowDay > day { day = rowDay; volumes = [:] }
            if rowDay == day { volumes[time.slot] = volume }
        }
        guard !day.isEmpty, !volumes.isEmpty else { throw StockVolumeError.noTrades }
        return (day, volumes)
    }

    static func parseDetails(_ data: Data, code: String) throws -> [StockVolumeTrade] {
        try parseDetailRows(extractDetailRows(data, code: code), code: code)
    }

    static func extractDetailRows(_ data: Data, code: String) throws -> [String] {
        guard let body = try JSONDecoder().decode(Envelope.self, from: data).data,
              body.code == code, let rows = body.details else { throw StockVolumeError.invalidResponse }
        return rows
    }

    static func mergeDetailRows(_ cached: [String], _ incoming: [String]) -> [String] {
        var seen = Set<String>()
        var merged: [String] = []
        merged.reserveCapacity(cached.count + incoming.count)
        for row in cached {
            if seen.insert(row).inserted { merged.append(row) }
        }
        for row in incoming {
            if seen.insert(row).inserted { merged.append(row) }
        }
        return merged
    }

    static func parseDetailRows(_ rows: [String], code: String) throws -> [StockVolumeTrade] {
        // Repeated rows in a snapshot must not inflate volume.
        var seen = Set<String>()
        seen.reserveCapacity(rows.count)
        var trades: [StockVolumeTrade] = []
        trades.reserveCapacity(rows.count)
        for row in rows {
            guard seen.insert(row).inserted else { continue }
            if let trade = parseSingleDetailRow(row) {
                trades.append(trade)
            }
        }
        return trades
    }

    /// Zero-allocation UTF-8 scan of a single `"HH:mm:ss,price,hands,count,side"` detail row.
    static func parseSingleDetailRow(_ row: String) -> StockVolumeTrade? {
        let utf8 = row.utf8
        var idx = utf8.startIndex
        let end = utf8.endIndex

        func nextComma(from start: String.UTF8View.Index) -> String.UTF8View.Index? {
            var cur = start
            while cur < end {
                if utf8[cur] == 44 { return cur } // ','
                cur = utf8.index(after: cur)
            }
            return nil
        }

        guard let c1 = nextComma(from: idx) else { return nil }
        let timeSub = row[idx..<c1]
        guard let slot = detailSlot(timeSub) else { return nil }

        idx = utf8.index(after: c1)
        guard let c2 = nextComma(from: idx) else { return nil }
        let priceSub = row[idx..<c2]

        idx = utf8.index(after: c2)
        guard let c3 = nextComma(from: idx) else { return nil }
        let handsSub = row[idx..<c3]

        idx = utf8.index(after: c3)
        guard let c4 = nextComma(from: idx) else { return nil }

        let sideStart = utf8.index(after: c4)
        let sideEnd = nextComma(from: sideStart) ?? end
        let sideSub = row[sideStart..<sideEnd]

        let side: Int
        if sideSub.utf8.count == 1 {
            switch sideSub.utf8.first! {
            case 49: side = 1 // '1'
            case 50: side = 2 // '2'
            case 52: side = 4 // '4'
            default: return nil
            }
        } else if let parsedSide = Int(sideSub), [1, 2, 4].contains(parsedSide) {
            side = parsedSide
        } else {
            return nil
        }

        guard let price = Double(priceSub), price.isFinite, price > 0 else { return nil }
        let hands: Double
        if let fastHands = fastPositiveIntDouble(handsSub.utf8) {
            hands = fastHands
        } else {
            guard let parsedHands = Double(handsSub), parsedHands.isFinite, parsedHands > 0 else { return nil }
            hands = parsedHands
        }
        let amount = price * hands * 100
        guard amount.isFinite else { return nil }
        return StockVolumeTrade(slot: slot, hands: hands, estimatedAmount: amount, side: side)
    }

    private static func fastPositiveIntDouble(_ bytes: Substring.UTF8View) -> Double? {
        let count = bytes.count
        guard count > 0, count <= 15 else { return nil }
        var acc: UInt64 = 0
        for b in bytes {
            let d = b &- 48
            guard d <= 9 else { return nil }
            acc = acc &* 10 &+ UInt64(d)
        }
        return acc > 0 ? Double(acc) : nil
    }

    /// The minute API labels by interval end; 09:30:00 belongs to 09:31. Actual opening
    /// auction trades at 09:25 belong to 09:30. Earlier indicative auction quotes are excluded.
    static func detailSlot(_ time: Substring) -> Int? {
        let u = time.utf8
        guard u.count == 8 else { return nil }
        let parsed: (h: Int, m: Int, s: Int)? = u.withContiguousStorageIfAvailable { b in
            guard b[2] == 58, b[5] == 58 else { return nil }
            let h1 = b[0] &- 48, h2 = b[1] &- 48
            let m1 = b[3] &- 48, m2 = b[4] &- 48
            let s1 = b[6] &- 48, s2 = b[7] &- 48
            guard h1 <= 9, h2 <= 9, m1 <= 9, m2 <= 9, s1 <= 9, s2 <= 9 else { return nil }
            return (Int(h1) * 10 + Int(h2), Int(m1) * 10 + Int(m2), Int(s1) * 10 + Int(s2))
        } ?? {
            var cur = u.startIndex
            func nextByte() -> UInt8 {
                let v = u[cur]
                cur = u.index(after: cur)
                return v
            }
            let b0 = nextByte(), b1 = nextByte(), b2 = nextByte()
            let b3 = nextByte(), b4 = nextByte(), b5 = nextByte()
            let b6 = nextByte(), b7 = nextByte()
            guard b2 == 58, b5 == 58 else { return nil }
            let h1 = b0 &- 48, h2 = b1 &- 48
            let m1 = b3 &- 48, m2 = b4 &- 48
            let s1 = b6 &- 48, s2 = b7 &- 48
            guard h1 <= 9, h2 <= 9, m1 <= 9, m2 <= 9, s1 <= 9, s2 <= 9 else { return nil }
            return (Int(h1) * 10 + Int(h2), Int(m1) * 10 + Int(m2), Int(s1) * 10 + Int(s2))
        }()
        guard let (h, m, s) = parsed,
              (0...23).contains(h), (0...59).contains(m), (0...59).contains(s) else { return nil }
        let minute = h * 60 + m
        if minute == 565 { return 0 }
        if (570..<690).contains(minute) { return ETFTime.slot(minuteOfDay: minute + 1) }
        if minute == 690 && s == 0 { return 120 }
        if (780..<900).contains(minute) { return ETFTime.slot(minuteOfDay: minute + 1) }
        if minute == 900 && s == 0 { return 240 }
        return nil
    }
}

/// Serial owner of the live snapshot. Results are merged per trading day so a slow, truncated
/// or fallback snapshot never removes minutes a previous round already reconciled. Detail rows
/// are kept for the same day so East Money's rolling `pos` window cannot drop earlier trades.
actor StockVolumeWorker: StockVolumeFetching {
    private let service: any StockVolumeSnapshotFetching
    private var day = ""
    private var symbol: SymbolID?
    private var detailCache = StockVolumeDetailCache()
    private var detailSlot = -1
    private var latest: StockVolumeDisplay?

    private struct CachedSession: Codable {
        let code: String
        let savedAt: Date
        let display: StockVolumeDisplay
    }

    private let cacheDirectory: URL?

    init(service: any StockVolumeSnapshotFetching = StockVolumeService(),
         cacheDirectory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TickBar/StockVolume/v1", isDirectory: true)) {
        self.service = service
        self.cacheDirectory = cacheDirectory
    }

    private func cacheURL(_ symbol: SymbolID) -> URL? {
        guard StockVolumeService.supports(symbol) else { return nil }
        return cacheDirectory?.appendingPathComponent(symbol.code + ".json")
    }

    func restore(_ symbol: SymbolID) -> StockVolumeDisplay? {
        guard latest == nil, let url = cacheURL(symbol), let data = try? Data(contentsOf: url),
              let cached = try? JSONDecoder().decode(CachedSession.self, from: data),
              cached.code == symbol.code, cached.savedAt <= Date(),
              cached.savedAt.timeIntervalSince1970 > 0 else { return nil }
        let value = cached.display
        guard value.summaries.count == 3, !value.minutes.isEmpty,
              (0...ETFTime.lastSlot).contains(value.throughSlot),
              value.minutes.allSatisfy({ (0...value.throughSlot).contains($0.slot) && $0.classified.count == 3 &&
                  $0.buyAmounts.count == 3 && $0.sellAmounts.count == 3 && $0.neutralAmounts.count == 3 }) else { return nil }
        day = value.day
        self.symbol = symbol
        latest = value
        return value
    }

    func fetch(symbol: SymbolID, forceDetails: Bool) async throws -> StockVolumeDisplay {
        let previous = latest
        let result = try await fetchLive(symbol: symbol, forceDetails: forceDetails)
        try Task.checkCancellation()
        if previous != result, let directory = cacheDirectory, let url = cacheURL(symbol),
           let data = try? JSONEncoder().encode(CachedSession(code: symbol.code, savedAt: Date(), display: result)) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
        return result
    }

    private func fetchLive(symbol: SymbolID, forceDetails: Bool) async throws -> StockVolumeDisplay {
        if latest == nil {
            let service = self.service
            async let detailLeg = service.details(symbol: symbol, cachedRows: [])
            let minutes = try await service.minutes(symbol: symbol)
            do {
                return try publish(minutes: minutes, details: try await detailLeg, symbol: symbol)
            } catch {
                return try publishMinutes(minutes, symbol: symbol, error: error)
            }
        }
        let minutes = try await service.minutes(symbol: symbol)
        if self.symbol == symbol && minutes.day < day { throw StockVolumeError.dateMismatch }
        if day != minutes.day || self.symbol != symbol { reset(minutes: minutes, symbol: symbol) }
        if !forceDetails, let latest, detailSlot >= minutes.lastSlot { return latest }
        do {
            let details: StockVolumeDetailSnapshot
            if let realService = service as? StockVolumeService {
                var nextCache = detailCache
                details = try await realService.details(symbol: symbol, cache: &nextCache)
                if details.source == .eastMoney { detailCache = nextCache }
            } else {
                details = try await service.details(symbol: symbol, cachedRows: detailCache.rows)
            }
            return try publish(minutes: minutes, details: details, symbol: symbol)
        } catch {
            return try publishMinutes(minutes, symbol: symbol, error: error)
        }
    }

    private func publishMinutes(_ snapshot: StockVolumeMinuteSnapshot, symbol: SymbolID, error: Error) throws -> StockVolumeDisplay {
        try Task.checkCancellation()
        if error is CancellationError { throw error }
        let through = snapshot.lastSlot == ETFTime.lastSlot ? snapshot.lastSlot : snapshot.lastSlot - 1
        guard through >= 0 else { throw error }
        let minutes = (0...through).compactMap { slot -> StockVolumeMinute? in
            guard let total = snapshot.volumes[slot] else { return nil }
            return StockVolumeMinute(slot: slot, total: total, quality: .unknown)
        }
        guard !minutes.isEmpty else { throw error }
        if self.symbol != symbol || day != snapshot.day { reset(minutes: snapshot, symbol: symbol) }
        detailSlot = -1 // Retry even if the reference minute has not advanced.
        let incoming = StockVolumeDisplay(day: snapshot.day, minuteSource: snapshot.source, detailSource: .unavailable,
                                          throughSlot: through, minutes: minutes,
                                          summaries: Array(repeating: StockVolumeSummary(), count: 3),
                                          detailWarning: error.localizedDescription)
        let merged = StockVolumeDisplay.merging(previous: latest, incoming)
        latest = merged
        return merged
    }

    private func reset(minutes: StockVolumeMinuteSnapshot, symbol: SymbolID) {
        day = minutes.day
        self.symbol = symbol
        detailCache = StockVolumeDetailCache()
        detailSlot = -1
        latest = nil
    }

    private func publish(minutes: StockVolumeMinuteSnapshot, details: StockVolumeDetailSnapshot,
                         symbol: SymbolID) throws -> StockVolumeDisplay {
        if day != minutes.day || self.symbol != symbol { reset(minutes: minutes, symbol: symbol) }
        let incoming = try StockVolumeService.build(minutes: minutes, details: details)
        if details.source == .eastMoney, detailCache.rows.count != details.rows.count {
            var updated = StockVolumeDetailCache()
            updated.merge(incoming: details.rows)
            detailCache = updated
        }
        detailSlot = minutes.lastSlot
        let merged = StockVolumeDisplay.merging(previous: latest, incoming)
        latest = merged
        return merged
    }
}
