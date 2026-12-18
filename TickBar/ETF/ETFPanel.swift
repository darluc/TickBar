import SwiftUI

struct ETFPanel: View, Equatable {
    @ObservedObject var board: ETFBoard
    @Environment(\.container) private var container
    @EnvironmentObject var prefs: TickerPreferences
    @State private var showHoldings = false
    @StateObject private var holdingsMonitor = HoldingsMonitor()

    /// The parent re-renders on every status flip; the panel only cares about its own data.
    static func == (a: Self, b: Self) -> Bool { a.board === b.board }

    var body: some View {
        VStack(spacing: 0) {
            ETFHeader(day: board.display.day, covered: board.display.quoteCount) {
                guard let container else { return }
                ETFBasketAnalysisWindowController.shared.show(container: container)
            }
            Picker("", selection: $showHoldings) {
                Text(L("holdings.tab.market")).tag(false)
                Text(L("holdings.tab.observe")).tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 12)
            if showHoldings {
                HoldingsPanel(model: holdingsMonitor)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        ETFContent(
                            display: board.display,
                            scheme: prefs.colorScheme,
                            onScrollToTop: {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    proxy.scrollTo("etf-content-top", anchor: .top)
                                }
                            }
                        )
                        .padding(12)
                        .id("etf-content-top")
                    }
                }
            }
        }
    }
}

private struct ETFHeader: View {
    @EnvironmentObject var monitor: ETFMonitor
    let day: String
    let covered: Int
    let onOpenAnalysis: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("etf.title", comment: "宽基 ETF 资金监控")).font(.system(size: 16, weight: .semibold))
                if !day.isEmpty {
                    Text("\(day) · \(covered)/\(ETFDescriptor.basket.count)")
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 2)
            HStack(spacing: 8) {
                Button(action: onOpenAnalysis) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("etf.analysis.open"))

                Button(action: monitor.togglePause) {
                    Image(systemName: monitor.paused ? "play.fill" : "pause.fill")
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(monitor.paused ? L("etf.resume", comment: "恢复自动刷新") : L("etf.pause", comment: "暂停自动刷新"))
            }
        }.padding(.horizontal, 12).padding(.vertical, 8)
    }
}

struct ETFContent: View {
    let display: ETFDisplay
    let scheme: TickerColorScheme
    var onScrollToTop: (() -> Void)? = nil
    @State private var selectedCode: String?
    @State private var showMethodNote = false

    init(
        display: ETFDisplay,
        scheme: TickerColorScheme,
        initialSelectedCode: String? = nil,
        onScrollToTop: (() -> Void)? = nil
    ) {
        self.display = display
        self.scheme = scheme
        self.onScrollToTop = onScrollToTop
        _selectedCode = State(initialValue: initialSelectedCode)
    }

    private var activeItem: ETFItemDisplay? {
        selectedCode.flatMap { display.items[$0] }
    }

    private var activeBars: [Double] { activeItem?.bars ?? display.bars }
    private var activeCumulative: [Double] { activeItem?.cumulative ?? display.cumulative }
    private var activeLargeBars: [Double?] { activeItem?.largeBars ?? display.largeBars }
    private var activeLargeCumulative: [Double?] { activeItem?.largeCumulative ?? display.largeCumulative }
    private var activePrevious: ETFCurve? { activeItem != nil ? activeItem?.previous : display.previous }
    private var activePreviousDay: String { activeItem?.previousDay ?? display.previousDay }
    private var activeAverage: ETFCurve? { activeItem != nil ? activeItem?.average : display.average }
    private var activeAverageDays: Int { activeItem?.averageDays ?? display.averageDays }
    private var activePreviousMinute: [Double] { activeItem?.previousMinute ?? display.previousMinute }
    private var activeAverageMinute: [Double] { activeItem?.averageMinute ?? display.averageMinute }
    private var activePaceAverage: Double? { activeItem != nil ? activeItem?.paceAverage : display.paceAverage }
    private var activePacePrevious: Double? { activeItem != nil ? activeItem?.pacePrevious : display.pacePrevious }
    private var activeVolumeBands: ETFBasketVolumeClassification? {
        activeItem != nil ? activeItem?.volumeBands : display.volumeBands
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if display.isEmpty {
                Text(L("etf.empty", comment: "暂无数据，联网后自动加载"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                scopeBar
                cards
                if let bands = activeVolumeBands {
                    volumeBandsRow(bands)
                } else if activeItem == nil && display.minuteCount > 0 {
                    volumeBandsUnavailableRow
                }
                if activeItem == nil && (display.quoteCount < ETFDescriptor.basket.count || display.minuteCount < ETFDescriptor.basket.count) {
                    Text(String(format: L("etf.partial", comment: "数据不完整：行情 %d/20，分时 %d/20"),
                                display.quoteCount, display.minuteCount))
                        .font(.system(size: 10)).foregroundStyle(.orange)
                }
                heading(L("etf.section.minutes", comment: "分钟成交额"))
                if activeBars.isEmpty { empty } else {
                    minuteChartSection
                }
                if !display.index.isEmpty {
                    heading(L("etf.section.index", comment: "上证综指"))
                    ETFLineChart(series: [.minutes(display.index, color: SemanticColors.pulseBrandCyan)], fit: true) {
                        String(format: "%.0f", $0)
                    }
                    .equatable().frame(height: 75)
                    .chartAccessibility(L("etf.section.index", comment: "上证综指"),
                                        value: String(format: "%.2f", display.index.last.flatMap { $0 } ?? 0))
                }
                heading(L("etf.section.cumulative", comment: "累计成交额"))
                cumulative
                rankingHeader
                ranking
            }
        }
    }

    private var scopeBar: some View {
        HStack(spacing: 6) {
            Menu {
                Button {
                    selectedCode = nil
                } label: {
                    HStack {
                        Text(L("etf.scope.allBasket"))
                        if activeItem == nil { Image(systemName: "checkmark") }
                    }
                }
                Divider()
                ForEach(scopeMenuEntries, id: \.code) { entry in
                    Button {
                        selectedCode = entry.code
                    } label: {
                        HStack {
                            Text("\(entry.name) (\(entry.code))  \(entry.amountText)")
                            if selectedCode == entry.code { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(activeItem.map { "\($0.name)  \($0.code)" } ?? L("etf.scope.allBasket"))
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            if let item = activeItem {
                Button {
                    selectedCode = nil
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 8, weight: .semibold))
                        Text(L("etf.scope.backToBasket"))
                            .font(.system(size: 9.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    if item.changeText != "—" {
                        Text(item.changeText)
                            .foregroundStyle(SemanticColors.directional(item.change, scheme: scheme))
                    }
                    if item.shareText != "—" {
                        Text("\(L("etf.col.share")) \(item.shareText)")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 9.5, design: .monospaced))
                .monospacedDigit()
                .lineLimit(1)
            } else {
                Spacer(minLength: 4)
            }
        }
    }

    private var scopeMenuEntries: [(code: String, name: String, amountText: String)] {
        if !display.rows.isEmpty {
            let ranked = display.rows.map { ($0.code, $0.name, $0.amountText) }
            let seen = Set(display.rows.map(\.code))
            let extra = ETFDescriptor.basket.compactMap { etf -> (String, String, String)? in
                guard !seen.contains(etf.code), let item = display.items[etf.code] else { return nil }
                return (etf.code, etf.name, String(format: "%.2f", item.total / 1e8))
            }
            return ranked + extra
        }
        return ETFDescriptor.basket.compactMap { etf in
            guard let item = display.items[etf.code] else { return nil }
            return (etf.code, etf.name, String(format: "%.2f", item.total / 1e8))
        }
    }

    private var rankingHeader: some View {
        HStack {
            heading(L("etf.section.ranking", comment: "成交额排名"))
            Spacer()
            Text(L("etf.ranking.drillHint"))
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold))
    }
    private var empty: some View {
        Text(L("etf.empty", comment: "暂无数据，联网后自动加载"))
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 70)
    }

    private var minuteChartSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            ETFMinuteChart(bars: activeBars, largeBars: activeLargeBars,
                           cumulative: activeCumulative, overlays: minuteOverlays)
                .equatable()
            minuteLegend
        }
    }

    private var minuteLegend: some View {
        Group {
            if activePreviousMinute.isEmpty && activeAverageMinute.isEmpty
                && activePrevious == nil && activeAverage == nil {
                Text(L("etf.minutes.baselineLoading", comment: "对比曲线加载后显示昨日与均值"))
                    .font(.system(size: 9)).foregroundStyle(.tertiary)
            } else {
                HStack(spacing: 10) {
                    legend(L("etf.legend.todayOther", comment: "其余成交"), SemanticColors.pulseBrandBlue)
                    if activeLargeBars.contains(where: { $0 != nil }) {
                        legend(L("volume.band.0"), ETFVolumeChartColors.large)
                    }
                    if !activePreviousMinute.isEmpty {
                        legend(String(activePreviousDay.dropFirst(5)), .orange)
                    }
                    if !activeAverageMinute.isEmpty {
                        legend(String(format: L("etf.legend.average", comment: "%d 日均值"), activeAverageDays), .gray)
                    }
                }
            }
        }
    }

    private var minuteOverlays: [ETFSeries] {
        var series: [ETFSeries] = []
        if let avg = ETFSeries.denseMinutes(activeAverageMinute, color: .gray, dashed: true) { series.append(avg) }
        if let prev = ETFSeries.denseMinutes(activePreviousMinute, color: .orange, dashed: true) { series.append(prev) }
        return series
    }

    // MARK: Cards

    private var cards: some View {
        HStack(spacing: 8) {
            if let item = activeItem {
                let hasData = item.hasQuote || !item.bars.isEmpty
                card(L("etf.card.singleTurnover"),
                     hasData ? String(format: "%.2f", item.total / 1e8) : "—",
                     unit: L("etf.unit", comment: "亿元"),
                     caption: "\(item.code) · \(display.day)")
            } else {
                let complete = display.quoteCount == ETFDescriptor.basket.count
                card(complete ? L("etf.card.turnover", comment: "篮子成交额") : L("etf.card.covered", comment: "已覆盖标的成交额"),
                     display.quoteCount == 0 ? "—" : String(format: "%.2f", display.total / 1e8),
                     unit: L("etf.unit", comment: "亿元"), caption: display.day)
            }
            paceCard
        }
    }

    private var paceCard: some View {
        let reference = activePaceAverage != nil
        let main = reference ? activePaceAverage : activePacePrevious
        let title = reference
            ? String(format: L("etf.card.paceAverage", comment: "较 %d 日均值"), activeAverageDays)
            : L("etf.card.pacePrevious", comment: "较前一交易日")
        let caption = reference && activePacePrevious != nil
            ? String(format: L("etf.card.paceCaption", comment: "同时刻 · 较 %@ %@"), String(activePreviousDay.dropFirst(5)), Self.percent(activePacePrevious))
            : L("etf.card.paceHint", comment: "同时刻累计成交额")
        return card(title, Self.percent(main), unit: "", caption: caption)
    }

    private static func percent(_ ratio: Double?) -> String {
        ratio.map { String(format: "%+.1f%%", $0 * 100) } ?? "—"
    }

    private func card(_ title: String, _ value: String, unit: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 10)).foregroundStyle(.secondary)
            (Text(value).font(.system(size: 21, weight: .semibold, design: .rounded))
                + Text(unit.isEmpty ? "" : " \(unit)").font(.system(size: 11)).foregroundColor(.secondary))
                .monospacedDigit()
            Text(caption).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
    }

    private var volumeBandsUnavailableRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("etf.volume.title")).font(.system(size: 10)).foregroundStyle(.secondary)
            Text(L("etf.volume.unavailable"))
                .font(.system(size: 10)).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
    }

    private func volumeBandsRow(_ bands: ETFBasketVolumeClassification) -> some View {
        let caption = bands.inconsistentMinutes > 0
            ? String(format: L("etf.volume.caption.gaps"), bands.coverage * 100, bands.inconsistentMinutes)
            : String(format: L("etf.volume.caption"), bands.coverage * 100)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("etf.volume.title")).font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                Text(caption).font(.system(size: 9)).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                ForEach(StockVolumeBand.allCases, id: \.rawValue) { band in
                    volumeBandTile(band: band, yuan: bands.amounts[band.rawValue])
                }
            }
            methodNote
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
    }

    private var methodNote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { showMethodNote.toggle() }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: showMethodNote ? "chevron.down" : "chevron.right")
                        .font(.system(size: 7, weight: .semibold))
                    Text(L("etf.volume.methodToggle"))
                        .font(.system(size: 9))
                }
                .foregroundStyle(.tertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showMethodNote {
                Text(L("volume.method"))
                    .font(.system(size: 8)).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func volumeBandTile(band: StockVolumeBand, yuan: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Circle().fill(Self.bandColor(band.rawValue)).frame(width: 6, height: 6)
                Text(band.title).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(String(format: "%.2f", yuan / 1e8) + " " + L("etf.unit"))
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func bandColor(_ index: Int) -> Color {
        switch index {
        case StockVolumeBand.large.rawValue: return ETFVolumeChartColors.large      // green
        case StockVolumeBand.medium.rawValue: return Color(red: 235 / 255, green: 104 / 255, blue: 52 / 255) // orange
        default: return ETFVolumeChartColors.other                                  // blue, same as chart "other turnover"
        }
    }

    // MARK: Cumulative

    private var cumulative: some View {
        var series: [ETFSeries] = []
        if let average = activeAverage { series.append(.curve(average, color: .gray, dashed: true)) }
        if let previous = activePrevious { series.append(.curve(previous, color: .orange)) }
        if var large = ETFSeries.optionals(activeLargeCumulative, color: ETFVolumeChartColors.large) {
            large.lineWidth = 2
            series.append(large)
        }
        series.append(.minutes(activeCumulative.map { Optional.some($0) }, color: SemanticColors.pulseBrandBlue))
        let cumPeak = max(
            activeCumulative.last ?? 0,
            activePrevious?.values.max() ?? 0,
            activeAverage?.values.max() ?? 0,
            activeLargeCumulative.compactMap { $0 }.max() ?? 0,
            1
        )
        return VStack(alignment: .leading, spacing: 6) {
            ETFLineChart(series: series, fit: false) { ETFAxisFormat.yi($0, peakYuan: cumPeak) }
                .equatable().frame(height: 155)
                .chartAccessibility(L("etf.section.cumulative", comment: "累计成交额"),
                                    value: String(format: "%.2f %@", (activeCumulative.last ?? 0) / 1e8, L("etf.unit", comment: "亿元")))
            HStack(spacing: 10) {
                legend(L("etf.legend.today", comment: "今日"), SemanticColors.pulseBrandBlue)
                if activeLargeCumulative.contains(where: { $0 != nil }) {
                    legend(L("volume.band.0"), ETFVolumeChartColors.large)
                }
                if activePrevious != nil { legend(String(activePreviousDay.dropFirst(5)), .orange) }
                if activeAverage != nil {
                    legend(String(format: L("etf.legend.average", comment: "%d 日均值"), activeAverageDays), .gray)
                }
            }
        }
    }

    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(color).frame(width: 10, height: 3)
            Text(title).font(.system(size: 9)).foregroundStyle(.secondary)
        }
    }

    // MARK: Ranking

    private var ranking: some View {
        VStack(spacing: 3) {
            HStack {
                Text(L("etf.col.etf", comment: "ETF")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L("etf.col.amount", comment: "成交额")).frame(width: 68, alignment: .trailing)
                Text(L("etf.col.share", comment: "占比")).frame(width: 50, alignment: .trailing)
                Text(L("etf.col.change", comment: "涨跌幅")).frame(width: 56, alignment: .trailing)
            }.font(.system(size: 9)).foregroundStyle(.secondary)
            ForEach(display.rows) { row in
                let isSelected = selectedCode == row.code
                Button {
                    if isSelected {
                        selectedCode = nil
                    } else {
                        selectedCode = row.code
                        onScrollToTop?()
                    }
                } label: {
                    ETFRankingRow(row: row, scheme: scheme, isSelected: isSelected).equatable()
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct ETFRankingRow: View, Equatable {
    let row: ETFDisplay.Row
    let scheme: TickerColorScheme
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).font(.system(size: 10, weight: .medium)).lineLimit(1)
                Text(row.code).font(.system(size: 8, design: .monospaced)).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(row.amountText).frame(width: 68, alignment: .trailing)
            Text(row.shareText).frame(width: 50, alignment: .trailing)
            Text(row.changeText)
                .foregroundStyle(SemanticColors.directional(row.change, scheme: scheme))
                .frame(width: 56, alignment: .trailing)
        }
        .font(.system(size: 10, design: .monospaced)).monospacedDigit().padding(.vertical, 5).padding(.horizontal, 4)
        .background(alignment: .leading) {
            RoundedRectangle(cornerRadius: 4)
                .fill(SemanticColors.pulseBrandBlue.opacity(isSelected ? 0.14 : 0.07))
                .scaleEffect(x: isSelected ? 1.0 : max(row.fraction, 0.001), anchor: .leading)
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(SemanticColors.pulseBrandBlue.opacity(0.55), lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
    }
}
