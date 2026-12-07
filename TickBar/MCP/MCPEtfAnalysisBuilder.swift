import Foundation

struct MCPEtfAnalysisResponse: Codable, Sendable {
    struct RegimeWindowSummary: Codable, Sendable {
        let window: String
        let elapsedMinutes: Int
        let totalTurnoverYuan: Double
        let largeTurnoverYuan: Double
        let largeWithinRatio: Double
        let shareOfDayLarge: Double
        let intensityVsDayMean: Double
        let largeNetBuyYuan: Double?
    }

    struct PulseClusterSummary: Codable, Sendable {
        let startTime: String
        let endTime: String
        let peakTime: String
        let durationMinutes: Int
        let totalTurnoverYuan: Double
        let largeTurnoverYuan: Double
        let largeRatio: Double
        let largeNetBuyYuan: Double?
        let intensityMultiple: Double
        let indexDelta: Double?
    }

    struct SingleDaySummary: Codable, Sendable {
        let sessionDay: String
        let isLive: Bool
        let throughMinuteSlot: Int
        let throughTimeLabel: String
        let coverageRatio: Double
        let totalTurnoverYuan: Double
        let largeTurnoverYuan: Double
        let mediumTurnoverYuan: Double
        let smallTurnoverYuan: Double
        let largeShareOfClassified: Double?
        let hasDirectionalData: Bool
        let largeActiveBuyYuan: Double?
        let largeActiveSellYuan: Double?
        let largeNetBuyYuan: Double?
        let peakLargeTime: String?
        let peakLargeYuan: Double?
        let regimePattern: String
        let regimeWindows: [RegimeWindowSummary]
        let pulseClusters: [PulseClusterSummary]
    }

    struct MultiDayRow: Codable, Sendable {
        let day: String
        let isLive: Bool
        let totalTurnoverYuan: Double
        let largeTurnoverYuan: Double
        let mediumTurnoverYuan: Double
        let smallTurnoverYuan: Double
        let largeRatio: Double?
        let largeNetBuyYuan: Double?
        let coverageRatio: Double
        let matchedShareDay: String?
        let previousShareDay: String?
        let shareDeltaYiShares: Double?
        let shareDeltaPercent: Double?
        let pairedETFCount: Int
        let flowRegime: String
    }

    struct MultiDaySummary: Codable, Sendable {
        let shareAlignment: String
        let medianLargeTurnoverYuan: Double
        let medianShareDeltaYiShares: Double?
        let rows: [MultiDayRow]
    }

    struct HabitBucketSummary: Codable, Sendable {
        let bucket: Int
        let timeRange: String
        let meanLargeYuan: Double
        let meanLargeRatio: Double?
        let meanLargeNetBuyYuan: Double?
    }

    struct HeatmapCell: Codable, Sendable {
        let bucket: Int
        let timeRange: String
        let hasData: Bool
        let reconciledMinutes: Int
        let totalTurnoverYuan: Double
        let largeTurnoverYuan: Double
        let mediumTurnoverYuan: Double
        let smallTurnoverYuan: Double
        let largeRatio: Double?
        let largeNetBuyYuan: Double?
    }

    struct HeatmapDayRow: Codable, Sendable {
        let day: String
        let isLive: Bool
        let cells: [HeatmapCell]
    }

    let historyEnabled: Bool
    let availableSessionDays: [String]
    let selectedSessionDay: String?
    let singleDay: SingleDaySummary?
    let multiDay: MultiDaySummary
    let intradayHabit5m: [HabitBucketSummary]
    let heatmapRows: [HeatmapDayRow]?
}

enum MCPEtfAnalysisBuilder {
    static func build(
        sessions: [ETFBasketAnalysisSession],
        shareSnapshots: [ETFShareSnapshot],
        historyEnabled: Bool,
        selectedDay: String? = nil,
        daysLimit: Int = 14,
        alignment: ETFBasketMultiDayReport.ShareAlignment = .nextDay,
        includeHeatmapCells: Bool = false
    ) -> MCPEtfAnalysisResponse {
        let sortedSessions = sessions.sorted { $0.day > $1.day }
        let clampedLimit = min(max(daysLimit, 1), 30)
        let targetSession: ETFBasketAnalysisSession? = {
            if let selectedDay, !selectedDay.isEmpty {
                return sortedSessions.first { $0.day == selectedDay }
            }
            return sortedSessions.first
        }()

        let singleDay: MCPEtfAnalysisResponse.SingleDaySummary? = targetSession.map { session in
            let report = ETFBasketAnalysisEngine.analyzeSingleDay(session: session)
            let windows = report.regimeSlices.map { slice in
                MCPEtfAnalysisResponse.RegimeWindowSummary(
                    window: slice.window.rawValue,
                    elapsedMinutes: slice.elapsedSlots,
                    totalTurnoverYuan: slice.totalYuan,
                    largeTurnoverYuan: slice.largeYuan,
                    largeWithinRatio: slice.largeWithinRatio,
                    shareOfDayLarge: slice.shareOfDayLarge,
                    intensityVsDayMean: slice.intensityVsDayMean,
                    largeNetBuyYuan: slice.largeNetBuyYuan
                )
            }
            let pulses = report.pulses.map { pulse in
                MCPEtfAnalysisResponse.PulseClusterSummary(
                    startTime: ETFTime.label(slot: pulse.startSlot),
                    endTime: ETFTime.label(slot: pulse.endSlot),
                    peakTime: ETFTime.label(slot: pulse.peakSlot),
                    durationMinutes: pulse.durationMinutes,
                    totalTurnoverYuan: pulse.totalYuan,
                    largeTurnoverYuan: pulse.largeYuan,
                    largeRatio: pulse.largeRatio,
                    largeNetBuyYuan: pulse.largeNetBuyYuan,
                    intensityMultiple: pulse.intensityMultiple,
                    indexDelta: pulse.indexDelta
                )
            }
            return MCPEtfAnalysisResponse.SingleDaySummary(
                sessionDay: session.day,
                isLive: session.isLive,
                throughMinuteSlot: session.throughSlot,
                throughTimeLabel: session.throughSlot >= 0 ? ETFTime.label(slot: session.throughSlot) : "",
                coverageRatio: session.coverageRatio,
                totalTurnoverYuan: report.totalYi * 1e8,
                largeTurnoverYuan: report.largeYi * 1e8,
                mediumTurnoverYuan: report.mediumYi * 1e8,
                smallTurnoverYuan: report.smallYi * 1e8,
                largeShareOfClassified: report.largeShareOfCovered,
                hasDirectionalData: report.hasDirectionalData,
                largeActiveBuyYuan: report.largeBuyYi.map { $0 * 1e8 },
                largeActiveSellYuan: report.largeSellYi.map { $0 * 1e8 },
                largeNetBuyYuan: report.largeNetBuyYi.map { $0 * 1e8 },
                peakLargeTime: report.peakLargeSlot.map { ETFTime.label(slot: $0) },
                peakLargeYuan: report.peakLargeYi.map { $0 * 1e8 },
                regimePattern: report.pattern.rawValue,
                regimeWindows: windows,
                pulseClusters: pulses
            )
        }

        let multiReport = ETFBasketAnalysisEngine.analyzeMultiDay(
            sessions: sortedSessions,
            shareSnapshots: shareSnapshots,
            alignment: alignment,
            limit: clampedLimit
        )
        let multiRows = multiReport.rows.map { row in
            MCPEtfAnalysisResponse.MultiDayRow(
                day: row.day,
                isLive: row.isLive,
                totalTurnoverYuan: row.totalYi * 1e8,
                largeTurnoverYuan: row.largeYi * 1e8,
                mediumTurnoverYuan: row.mediumYi * 1e8,
                smallTurnoverYuan: row.smallYi * 1e8,
                largeRatio: row.largeRatio,
                largeNetBuyYuan: row.largeNetBuyYi.map { $0 * 1e8 },
                coverageRatio: row.coverageRatio,
                matchedShareDay: row.matchedShareDay,
                previousShareDay: row.previousShareDay,
                shareDeltaYiShares: row.shareDeltaYi,
                shareDeltaPercent: row.shareDeltaPercent,
                pairedETFCount: row.pairedETFCount,
                flowRegime: row.regime.rawValue
            )
        }
        let multiSummary = MCPEtfAnalysisResponse.MultiDaySummary(
            shareAlignment: alignment.rawValue,
            medianLargeTurnoverYuan: multiReport.medianLargeYi * 1e8,
            medianShareDeltaYiShares: multiReport.medianShareDeltaYi,
            rows: multiRows
        )

        let heatmapReport = ETFBasketAnalysisEngine.analyzeHeatmap(sessions: sortedSessions, limit: clampedLimit)
        let habitBuckets = (0..<ETFBasketAnalysisEngine.bucketCount).map { bucket in
            MCPEtfAnalysisResponse.HabitBucketSummary(
                bucket: bucket,
                timeRange: ETFBasketAnalysisEngine.bucketLabel(bucket),
                meanLargeYuan: heatmapReport.marginalMeanLarge[bucket],
                meanLargeRatio: heatmapReport.marginalMeanRatio[bucket],
                meanLargeNetBuyYuan: heatmapReport.marginalMeanNetBuy[bucket]
            )
        }
        let heatmapRows: [MCPEtfAnalysisResponse.HeatmapDayRow]? = includeHeatmapCells
            ? heatmapReport.rows.map { row in
                MCPEtfAnalysisResponse.HeatmapDayRow(
                    day: row.day,
                    isLive: row.isLive,
                    cells: row.cells.map { cell in
                        MCPEtfAnalysisResponse.HeatmapCell(
                            bucket: cell.bucket,
                            timeRange: ETFBasketAnalysisEngine.bucketLabel(cell.bucket),
                            hasData: cell.hasData,
                            reconciledMinutes: cell.reconciledMinutes,
                            totalTurnoverYuan: cell.totalYuan,
                            largeTurnoverYuan: cell.largeYuan,
                            mediumTurnoverYuan: cell.mediumYuan,
                            smallTurnoverYuan: cell.smallYuan,
                            largeRatio: cell.largeRatio,
                            largeNetBuyYuan: cell.largeNetBuyYuan
                        )
                    }
                )
            }
            : nil

        return MCPEtfAnalysisResponse(
            historyEnabled: historyEnabled,
            availableSessionDays: sortedSessions.map(\.day),
            selectedSessionDay: targetSession?.day,
            singleDay: singleDay,
            multiDay: multiSummary,
            intradayHabit5m: habitBuckets,
            heatmapRows: heatmapRows
        )
    }
}
