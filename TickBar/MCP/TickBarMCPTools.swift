import Foundation

@MainActor
final class TickBarMCPTools {
    private weak var container: DependencyContainer?
    private let quoteBroker: MCPQuoteBroker
    private let holdingsMonitor: HoldingsMonitor

    init(quoteBroker: MCPQuoteBroker, holdingsMonitor: HoldingsMonitor? = nil) {
        self.quoteBroker = quoteBroker
        self.holdingsMonitor = holdingsMonitor ?? HoldingsMonitor()
    }

    func bind(_ container: DependencyContainer) {
        self.container = container
    }

    func getStockQuotes(arguments: [String: Any]) async throws -> String {
        guard let marketRaw = arguments["market"] as? String,
              let market = Market(rawValue: marketRaw.lowercased()) else {
            throw TickBarMCPError.invalidArgument("market must be one of: a, hk, us, kr")
        }
        guard market != .crypto else {
            throw TickBarMCPError.invalidArgument("crypto is not supported by this tool")
        }
        let codes: [String]
        if let list = arguments["codes"] as? [String] {
            codes = list
        } else if let list = arguments["codes"] as? [Any] {
            codes = list.compactMap { $0 as? String }
        } else {
            throw TickBarMCPError.invalidArgument("codes must be an array of strings")
        }
        guard !codes.isEmpty else {
            throw TickBarMCPError.invalidArgument("codes must not be empty")
        }

        guard let container else {
            throw TickBarMCPError.internalFailure("TickBar is not ready")
        }
        let refresher = container.refresher
        let response = await quoteBroker.fetch(
            market: market,
            codes: codes,
            seedQuotes: refresher.quotes,
            seedRetrievedAt: refresher.lastUpdated
        )
        return try Self.encode(response)
    }

    func getEtfSnapshot() async throws -> String {
        guard let container else {
            throw TickBarMCPError.internalFailure("TickBar is not ready")
        }
        await container.etfMonitor.prepareForMCPSnapshot()
        let response = MCPEtfSnapshotBuilder.build(monitor: container.etfMonitor)
        return try Self.encode(response)
    }

    func getEtfBasketHistoryDays() async throws -> String {
        guard let container else { throw TickBarMCPError.internalFailure("TickBar is not ready") }
        guard container.etfBasketHistory.preferences.isEnabled else {
            return try Self.encode(MCPEtfHistoryDaysResponse(enabled: false, days: []))
        }
        let days = await container.etfBasketHistory.availableDays()
        return try Self.encode(MCPEtfHistoryDaysResponse(enabled: true, days: days))
    }

    func getEtfBasketHistorySession(arguments: [String: Any]) async throws -> String {
        guard let container else { throw TickBarMCPError.internalFailure("TickBar is not ready") }
        guard let day = arguments["sessionDay"] as? String, !day.isEmpty else {
            throw TickBarMCPError.invalidArgument("sessionDay is required")
        }
        guard container.etfBasketHistory.preferences.isEnabled else {
            throw TickBarMCPError.invalidArgument("ETF basket history is disabled in settings")
        }
        guard let display = await container.etfBasketHistory.loadDisplay(day: day) else {
            throw TickBarMCPError.invalidArgument("no archive for \(day)")
        }
        return try Self.encode(MCPEtfSnapshotBuilder.build(
            display: display,
            paused: container.etfMonitor.paused,
            refreshing: false,
            panelVisible: container.etfMonitor.mcpPanelVisible,
            market: container.etfMonitor.mcpMarketStatus(),
            statusText: L("etf.history.archived"),
            warning: false,
            lastSuccessfulRefresh: nil
        ))
    }

    func getEtfBasketAnalysis(arguments: [String: Any]) async throws -> String {
        guard let container else { throw TickBarMCPError.internalFailure("TickBar is not ready") }

        let requestedDay = (arguments["sessionDay"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionDay = (requestedDay?.isEmpty == false) ? requestedDay : nil

        let rawDaysLimit = (arguments["daysLimit"] as? NSNumber)?.intValue ?? 14
        let daysLimit = min(max(rawDaysLimit, 1), 30)

        let alignment: ETFBasketMultiDayReport.ShareAlignment
        if let rawAlign = arguments["shareAlignment"] as? String, !rawAlign.isEmpty {
            guard let parsed = ETFBasketMultiDayReport.ShareAlignment(rawValue: rawAlign) else {
                throw TickBarMCPError.invalidArgument("shareAlignment must be nextDay or sameDay")
            }
            alignment = parsed
        } else {
            alignment = .nextDay
        }

        let includeHeatmapCells = (arguments["includeHeatmapCells"] as? Bool) ?? false

        await container.etfMonitor.prepareForMCPSnapshot()
        let historyEnabled = container.etfBasketHistory.preferences.isEnabled
        let archives = historyEnabled ? await container.etfBasketHistory.loadAllArchives() : []
        let sessions = ETFBasketAnalysisSession.mergeSessions(
            live: container.etfMonitor.board.display,
            archives: archives
        )

        if let sessionDay, !sessions.contains(where: { $0.day == sessionDay }) {
            throw TickBarMCPError.invalidArgument("no live or archived session for \(sessionDay)")
        }

        await holdingsMonitor.load()

        let response = MCPEtfAnalysisBuilder.build(
            sessions: sessions,
            shareSnapshots: holdingsMonitor.snapshots,
            historyEnabled: historyEnabled,
            selectedDay: sessionDay,
            daysLimit: daysLimit,
            alignment: alignment,
            includeHeatmapCells: includeHeatmapCells
        )
        return try Self.encode(response)
    }

    private static func encode<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        guard let text = String(data: data, encoding: .utf8) else {
            throw TickBarMCPError.internalFailure("encoding failed")
        }
        return text
    }
}

private struct MCPEtfHistoryDaysResponse: Encodable {
    let enabled: Bool
    let days: [String]
}

enum TickBarMCPError: Error, LocalizedError {
    case invalidArgument(String)
    case internalFailure(String)

    var errorDescription: String? {
        switch self {
        case .invalidArgument(let message): return message
        case .internalFailure(let message): return message
        }
    }
}
