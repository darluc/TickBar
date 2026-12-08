import Foundation

/// East Money trade details for basket ETFs, with Tencent fallback when push2 is throttled.
struct ETFVolumeDetailsService: Sendable {
    let http: HTTPClient
    let gate: ETFRequestGate
    private let tencent: TencentStockVolumeService

    init(http: HTTPClient = HTTPClient(defaultHeaders: ["Referer": "https://quote.eastmoney.com/"]),
         gate: ETFRequestGate = ETFRequestGate()) {
        self.http = http
        self.gate = gate
        self.tencent = TencentStockVolumeService(http: http)
    }

    func detailRows(code: String, secid: String) async throws -> [String] {
        let data = try await fetch(secid: secid)
        return try StockVolumeService.extractDetailRows(data, code: code)
    }

    func details(code: String, secid: String) async throws -> [StockVolumeTrade] {
        try await details(code: code, secid: secid, merging: []).trades
    }

    /// Merges a new provider snapshot onto prior rows so a rolling window does not drop history.
    func details(code: String, secid: String, merging cachedRows: [String]) async throws -> (mergedRows: [String], trades: [StockVolumeTrade]) {
        var cache = StockVolumeDetailCache()
        if !cachedRows.isEmpty {
            cache.merge(incoming: cachedRows)
        }
        let result = try await details(code: code, secid: secid, cache: cache)
        return (result.cache?.rows ?? [], result.trades)
    }

    /// Incremental merge using a pre-populated `StockVolumeDetailCache`.
    /// Returns `nil` for `cache` when served via Tencent fallback.
    func details(code: String, secid: String, cache: StockVolumeDetailCache) async throws -> (cache: StockVolumeDetailCache?, trades: [StockVolumeTrade]) {
        do {
            let incoming = try await detailRows(code: code, secid: secid)
            var updated = cache
            updated.merge(incoming: incoming)
            guard !updated.trades.isEmpty else { throw StockVolumeError.noTrades }
            return (updated, updated.trades)
        } catch {
            try Task.checkCancellation()
            guard let symbol = SymbolEncoder.tencent(SymbolID(code: code, market: .a)) else { throw error }
            let snapshot = try await tencent.fetchDetails(symbol: symbol)
            guard !snapshot.trades.isEmpty else { throw StockVolumeError.noTrades }
            return (nil, snapshot.trades)
        }
    }

    private func fetch(secid: String) async throws -> Data {
        var url = URLComponents(string: "https://push2.eastmoney.com/api/qt/stock/details/get")!
        url.queryItems = [
            URLQueryItem(name: "secid", value: secid),
            URLQueryItem(name: "fields1", value: "f1,f2,f3,f4,f5"),
            URLQueryItem(name: "fields2", value: "f51,f52,f53,f54,f55"),
            URLQueryItem(name: "pos", value: "-100000"),
            URLQueryItem(name: "iscca", value: "1")
        ]
        return try await etfRequest(gate: gate) {
            try await http.fetchData(url: url.url!, timeout: 15)
        }
    }
}
