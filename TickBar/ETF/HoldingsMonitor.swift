import Combine
import Foundation

@MainActor
final class HoldingsMonitor: ObservableObject {
    @Published private(set) var snapshots: [ETFShareSnapshot] = []
    @Published private(set) var premiumPercentByCode: [String: Double] = [:]
    @Published private(set) var etfError = false
    @Published private(set) var loading = false
    @Published private(set) var updated: Date?

    private let cacheURL: URL?
    private let now: () -> Date
    private let fetch: (String) async throws -> ETFHoldingsBatch

    private struct Cache: Codable {
        var snapshots: [ETFShareSnapshot]?
        var updated: Date
    }

    init(
        cacheURL: URL? = (try? Database.defaultDirectory())?.appendingPathComponent("disclosed-holdings.json"),
        now: @escaping () -> Date = Date.init,
        fetch: @escaping (String) async throws -> ETFHoldingsBatch = { day in
            try await HoldingsService().etfBasket(day: day)
        }
    ) {
        self.cacheURL = cacheURL
        self.now = now
        self.fetch = fetch
    }

    func load() async {
        let currentDate = now()
        if snapshots.isEmpty, let url = cacheURL, let data = try? Data(contentsOf: url),
           let cache = try? JSONDecoder().decode(Cache.self, from: data) {
            snapshots = cache.snapshots ?? []
            updated = cache.updated
        }
        let needsShareRefresh = !snapshots.contains(where: { $0.observedDay == ETFTime.day(currentDate) })
            || (updated.map({ currentDate.timeIntervalSince($0) > 86400 }) ?? true)
        await refresh(updateShares: needsShareRefresh)
    }

    func refresh() async {
        await refresh(updateShares: true)
    }

    private func refresh(updateShares: Bool) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let currentDate = now()
        do {
            let batch = try await fetch(ETFTime.day(currentDate))
            premiumPercentByCode = batch.premiumPercentByCode
            if updateShares {
                let fresh = batch.snapshots
                let keys = Set(fresh.map(\.id))
                snapshots.removeAll { keys.contains($0.id) }
                snapshots.append(contentsOf: fresh)
                etfError = fresh.count < ETFDescriptor.basket.count
                updated = currentDate
                if let updated, let url = cacheURL,
                   let data = try? JSONEncoder().encode(Cache(snapshots: snapshots, updated: updated)) {
                    try? data.write(to: url, options: .atomic)
                }
            }
        } catch {
            if updateShares { etfError = true }
        }
    }
}

/// Pure presentation model for ETF share snapshots and day-over-day delta changes.
struct ETFHoldingsPresentation: Equatable {
    enum SortColumn: String, CaseIterable, Identifiable {
        case shares
        case premium
        case delta

        var id: String { rawValue }
    }

    struct SortOrder: Equatable, Sendable {
        var column: SortColumn = .delta
        var ascending: Bool = false
        /// Applies when `column == .delta`: magnitude (异动幅度) vs signed net change (净增减).
        var deltaStyle: DeltaSortStyle = .magnitude

        enum DeltaSortStyle: Equatable, Sendable {
            case magnitude
            case netInflow
        }

        static let defaultOrder = SortOrder(column: .delta, ascending: false, deltaStyle: .magnitude)
    }

    enum DeltaDirection: Equatable {
        case up
        case down
        case flat
        case unavailable
    }

    struct HistoryPoint: Equatable, Identifiable {
        let day: String
        let sharesYi: Double
        let stepDeltaYi: Double?
        let stepDirection: DeltaDirection
        let fractionOfMax: Double
        var id: String { day }
    }

    struct Row: Equatable, Identifiable {
        let code: String
        let name: String
        let latestDay: String?
        let previousDay: String?
        let sharesYi: Double?
        let deltaYi: Double?
        let deltaPercent: Double?
        let direction: DeltaDirection
        let deltaFraction: Double
        let sharesFraction: Double
        let usesCustomDayPair: Bool
        let history: [HistoryPoint]
        /// Versus IOPV at last refresh; positive = premium.
        let premiumPercent: Double?
        var id: String { code }
    }

    /// ~500k shares (1 creation unit) and the exact `%.2f` `0.01` rounding boundary in 亿份.
    static let thresholdYi = 0.005 - 1e-6

    let latestDay: String?
    let effectiveBaselineDay: String?
    let priorDays: [String]
    let coveredCount: Int
    let pairedCount: Int
    let totalSharesYi: Double
    let netDeltaYi: Double?
    let netDeltaPercent: Double?
    let netDirection: DeltaDirection
    let increasedCount: Int
    let decreasedCount: Int
    let unchangedCount: Int
    let hasAnyMeaningfulDelta: Bool
    let rows: [Row]

    static func classify(_ deltaYi: Double?) -> DeltaDirection {
        guard let deltaYi else { return .unavailable }
        if deltaYi >= thresholdYi { return .up }
        if deltaYi <= -thresholdYi { return .down }
        return .flat
    }

    static func build(
        snapshots: [ETFShareSnapshot],
        premiumPercentByCode: [String: Double] = [:],
        basket: [ETFDescriptor] = ETFDescriptor.basket,
        selectedBaselineDay: String = "",
        sort: SortOrder = .defaultOrder
    ) -> ETFHoldingsPresentation {
        let basketCodes = Set(basket.map(\.code))
        let allDays = Array(Set(snapshots.filter { basketCodes.contains($0.code) }.map(\.observedDay))).sorted(by: >)
        let latestDay = allDays.first
        let priorDays = Array(allDays.dropFirst())
        let effectiveBaselineDay: String? = {
            if !selectedBaselineDay.isEmpty, priorDays.contains(selectedBaselineDay) {
                return selectedBaselineDay
            }
            return priorDays.first
        }()
        let explicitBaseline = !selectedBaselineDay.isEmpty && priorDays.contains(selectedBaselineDay)

        let byCode = Dictionary(grouping: snapshots, by: \.code)
        let basketOrder = Dictionary(uniqueKeysWithValues: basket.enumerated().map { ($0.element.code, $0.offset) })

        struct RawRow {
            let descriptor: ETFDescriptor
            let latest: ETFShareSnapshot?
            let previous: ETFShareSnapshot?
            let sharesYi: Double?
            let deltaYi: Double?
            let deltaPercent: Double?
            let direction: DeltaDirection
            let usesCustomDayPair: Bool
            let history: [HistoryPoint]
        }

        var rawRows: [RawRow] = []
        var coveredSnapshots: [ETFShareSnapshot] = []
        var paired: [(latest: ETFShareSnapshot, previous: ETFShareSnapshot)] = []

        for etf in basket {
            let etfSnapshots = (byCode[etf.code] ?? []).sorted { $0.observedDay > $1.observedDay }

            let latest: ETFShareSnapshot?
            let previous: ETFShareSnapshot?
            if explicitBaseline, let targetLatestDay = latestDay, let targetBaselineDay = effectiveBaselineDay {
                latest = etfSnapshots.first(where: { $0.observedDay == targetLatestDay })
                previous = latest.flatMap { lat in
                    etfSnapshots.first(where: { $0.observedDay == targetBaselineDay && $0.observedDay < lat.observedDay })
                }
            } else {
                latest = etfSnapshots.first
                previous = latest.flatMap { lat in
                    if let baseDay = effectiveBaselineDay,
                       let match = etfSnapshots.first(where: { $0.observedDay == baseDay && $0.observedDay < lat.observedDay }) {
                        return match
                    }
                    return etfSnapshots.dropFirst().first
                }
            }

            if let latest, latest.observedDay == latestDay {
                coveredSnapshots.append(latest)
                if let previous, let effectiveBaselineDay, previous.observedDay == effectiveBaselineDay {
                    paired.append((latest, previous))
                }
            }

            let sharesYi = latest.map { $0.shares / 1e8 }
            let deltaYi: Double? = {
                guard let latest, let previous else { return nil }
                return (latest.shares - previous.shares) / 1e8
            }()
            let deltaPercent: Double? = {
                guard let latest, let previous, previous.shares > 0 else { return nil }
                return ((latest.shares - previous.shares) / previous.shares) * 100
            }()
            let direction = classify(deltaYi)
            let usesCustomDayPair: Bool = {
                guard let latest else { return false }
                if latest.observedDay != latestDay { return true }
                if let previous, let effectiveBaselineDay, previous.observedDay != effectiveBaselineDay { return true }
                return false
            }()

            let recent = Array(etfSnapshots.prefix(7))
            let maxHistorySharesYi = max(recent.map { $0.shares / 1e8 }.max() ?? 0, 1e-9)
            let history: [HistoryPoint] = recent.enumerated().map { index, snap in
                let currentYi = snap.shares / 1e8
                let olderSnap = (index + 1 < recent.count) ? recent[index + 1] : nil
                let stepDeltaYi = olderSnap.map { (snap.shares - $0.shares) / 1e8 }
                return HistoryPoint(
                    day: snap.observedDay,
                    sharesYi: currentYi,
                    stepDeltaYi: stepDeltaYi,
                    stepDirection: classify(stepDeltaYi),
                    fractionOfMax: currentYi / maxHistorySharesYi
                )
            }

            rawRows.append(RawRow(
                descriptor: etf,
                latest: latest,
                previous: previous,
                sharesYi: sharesYi,
                deltaYi: deltaYi,
                deltaPercent: deltaPercent,
                direction: direction,
                usesCustomDayPair: usesCustomDayPair,
                history: history
            ))
        }

        let maxAbsDeltaYi = rawRows
            .filter { $0.direction == .up || $0.direction == .down }
            .compactMap { $0.deltaYi.map(abs) }
            .max() ?? 0
        let maxSharesYi = rawRows.compactMap(\.sharesYi).max() ?? 0

        let builtRows = rawRows.map { raw in
            let deltaFraction: Double = {
                guard (raw.direction == .up || raw.direction == .down),
                      let deltaYi = raw.deltaYi, maxAbsDeltaYi > 0 else { return 0 }
                return min(max(abs(deltaYi) / maxAbsDeltaYi, 0), 1)
            }()
            let sharesFraction: Double = {
                guard let sharesYi = raw.sharesYi, maxSharesYi > 0 else { return 0 }
                return min(max(sharesYi / maxSharesYi, 0), 1)
            }()
            return Row(
                code: raw.descriptor.code,
                name: raw.descriptor.name,
                latestDay: raw.latest?.observedDay,
                previousDay: raw.previous?.observedDay,
                sharesYi: raw.sharesYi,
                deltaYi: raw.deltaYi,
                deltaPercent: raw.deltaPercent,
                direction: raw.direction,
                deltaFraction: deltaFraction,
                sharesFraction: sharesFraction,
                usesCustomDayPair: raw.usesCustomDayPair,
                history: raw.history,
                premiumPercent: premiumPercentByCode[raw.descriptor.code]
            )
        }

        let sortedRows = builtRows.sorted { lhs, rhs in
            compare(lhs, rhs, sort: sort, basketOrder: basketOrder)
        }

        let coveredCount = coveredSnapshots.count
        let totalSharesYi = coveredSnapshots.reduce(0) { $0 + $1.shares } / 1e8
        let pairedCount = paired.count

        let netDeltaYi: Double?
        let netDeltaPercent: Double?
        let netDirection: DeltaDirection
        var increasedCount = 0
        var decreasedCount = 0
        var unchangedCount = 0

        if pairedCount > 0 {
            let deltaSum = paired.reduce(0) { $0 + ($1.latest.shares - $1.previous.shares) } / 1e8
            let baseSum = paired.reduce(0) { $0 + $1.previous.shares }
            netDeltaYi = deltaSum
            netDeltaPercent = baseSum > 0 ? (deltaSum * 1e8 / baseSum) * 100 : nil
            netDirection = classify(deltaSum)

            for pair in paired {
                switch classify((pair.latest.shares - pair.previous.shares) / 1e8) {
                case .up: increasedCount += 1
                case .down: decreasedCount += 1
                case .flat, .unavailable: unchangedCount += 1
                }
            }
        } else {
            netDeltaYi = nil
            netDeltaPercent = nil
            netDirection = .unavailable
        }

        let hasAnyMeaningfulDelta = sortedRows.contains { $0.direction == .up || $0.direction == .down }

        return ETFHoldingsPresentation(
            latestDay: latestDay,
            effectiveBaselineDay: effectiveBaselineDay,
            priorDays: priorDays,
            coveredCount: coveredCount,
            pairedCount: pairedCount,
            totalSharesYi: totalSharesYi,
            netDeltaYi: netDeltaYi,
            netDeltaPercent: netDeltaPercent,
            netDirection: netDirection,
            increasedCount: increasedCount,
            decreasedCount: decreasedCount,
            unchangedCount: unchangedCount,
            hasAnyMeaningfulDelta: hasAnyMeaningfulDelta,
            rows: sortedRows
        )
    }

    private static func compare(
        _ lhs: Row,
        _ rhs: Row,
        sort: SortOrder,
        basketOrder: [String: Int]
    ) -> Bool {
        let ascending = sort.ascending

        func fallback(_ a: Row, _ b: Row, sharesDescending: Bool) -> Bool {
            let sa = a.sharesYi ?? -1
            let sb = b.sharesYi ?? -1
            if sa != sb { return sharesDescending ? sa > sb : sa < sb }
            let oa = basketOrder[a.code] ?? Int.max
            let ob = basketOrder[b.code] ?? Int.max
            if oa != ob { return oa < ob }
            return a.code < b.code
        }

        func compareOptional(lhsValue: Double?, rhsValue: Double?) -> Bool? {
            switch (lhsValue, rhsValue) {
            case let (la?, rb?):
                if la == rb { return nil }
                return ascending ? la < rb : la > rb
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return nil
            }
        }

        switch sort.column {
        case .shares:
            return fallback(lhs, rhs, sharesDescending: !ascending)

        case .premium:
            if let result = compareOptional(lhsValue: lhs.premiumPercent, rhsValue: rhs.premiumPercent) {
                return result
            }
            return fallback(lhs, rhs, sharesDescending: true)

        case .delta:
            switch sort.deltaStyle {
            case .magnitude:
                func rank(_ d: DeltaDirection) -> Int {
                    switch d {
                    case .up, .down: return 0
                    case .flat: return 1
                    case .unavailable: return 2
                    }
                }
                let ra = rank(lhs.direction)
                let rb = rank(rhs.direction)
                if ra != rb { return ascending ? ra > rb : ra < rb }
                if ra == 0, let da = lhs.deltaYi.map(abs), let db = rhs.deltaYi.map(abs), da != db {
                    return ascending ? da < db : da > db
                }
                return fallback(lhs, rhs, sharesDescending: true)

            case .netInflow:
                switch (lhs.deltaYi, rhs.deltaYi) {
                case let (da?, db?):
                    if da != db { return ascending ? da < db : da > db }
                    return fallback(lhs, rhs, sharesDescending: true)
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return fallback(lhs, rhs, sharesDescending: true)
                }
            }
        }
    }
}
