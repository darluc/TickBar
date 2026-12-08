import SwiftUI

enum AnalysisChartPalette {
    static let large = ETFVolumeChartColors.large
    static let medium = Color(red: 235 / 255, green: 104 / 255, blue: 52 / 255)
    static let small = SemanticColors.pulseBrandBlue.opacity(0.65)
    static let unknown = Color.secondary.opacity(0.28)
    static let indexLine = SemanticColors.pulseBrandCyan
    static let rollingLine = Color(red: 235 / 255, green: 104 / 255, blue: 52 / 255)

    static let overlayColors: [Color] = [
        SemanticColors.pulseBrandBlue,
        ETFVolumeChartColors.large,
        Color(red: 235 / 255, green: 104 / 255, blue: 52 / 255),
        Color(red: 158 / 255, green: 92 / 255, blue: 235 / 255)
    ]
}

struct AnalysisTimePlot {
    static let gutter: CGFloat = 46
    static let top: CGFloat = 6
    static let axis: CGFloat = 14

    let size: CGSize
    var width: CGFloat { max(size.width - Self.gutter, 1) }
    var height: CGFloat { max(size.height - Self.axis - Self.top, 1) }
    var slotWidth: CGFloat { width / CGFloat(ETFTime.slotCount) }

    func x(_ slot: Int) -> CGFloat {
        Self.gutter + slotWidth * (CGFloat(slot) + 0.5)
    }

    func y(_ fraction: Double) -> CGFloat {
        Self.top + height * CGFloat(1 - min(max(fraction, 0), 1))
    }

    func slot(atX x: CGFloat) -> Int {
        min(max(Int(((x - Self.gutter) / slotWidth).rounded(.down)), 0), ETFTime.lastSlot)
    }

    func drawAxes(_ context: inout GraphicsContext, low: Double, high: Double, zeroLineFraction: Double? = nil, format: (Double) -> String) {
        let grid = Color.secondary.opacity(0.14)
        var lines = Path()
        for (slot, label) in ETFTime.axis {
            let x = self.x(slot)
            lines.move(to: CGPoint(x: x, y: Self.top))
            lines.addLine(to: CGPoint(x: x, y: Self.top + height))
            let anchor: UnitPoint = slot == 0 ? .topLeading : (slot == ETFTime.lastSlot ? .topTrailing : .top)
            let at = CGPoint(
                x: slot == 0 ? Self.gutter : (slot == ETFTime.lastSlot ? size.width : x),
                y: Self.top + height + 2
            )
            context.draw(
                context.resolve(Text(label).font(.system(size: 8.5, design: .monospaced)).foregroundColor(.secondary)),
                at: at,
                anchor: anchor
            )
        }
        for fraction in [0.0, 0.5, 1.0] {
            let y = self.y(fraction)
            lines.move(to: CGPoint(x: Self.gutter, y: y))
            lines.addLine(to: CGPoint(x: size.width, y: y))
            let label = context.resolve(
                Text(format(low + (high - low) * fraction))
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundColor(.secondary)
            )
            context.draw(label, at: CGPoint(x: Self.gutter - 4, y: y), anchor: .trailing)
        }
        context.stroke(lines, with: .color(grid), lineWidth: 0.5)

        if let zeroLineFraction {
            let zy = self.y(zeroLineFraction)
            var zeroPath = Path()
            zeroPath.move(to: CGPoint(x: Self.gutter, y: zy))
            zeroPath.addLine(to: CGPoint(x: size.width, y: zy))
            context.stroke(zeroPath, with: .color(.secondary.opacity(0.45)), lineWidth: 0.9)
        }
    }

    func drawCrosshair(_ context: inout GraphicsContext, slot: Int?, pinned: Bool) {
        guard let slot else { return }
        let x = self.x(slot)
        var path = Path()
        path.move(to: CGPoint(x: x, y: Self.top))
        path.addLine(to: CGPoint(x: x, y: Self.top + height))
        context.stroke(
            path,
            with: .color(pinned ? SemanticColors.pulseBrandBlue.opacity(0.85) : .primary.opacity(0.45)),
            style: StrokeStyle(lineWidth: pinned ? 1.2 : 1, dash: pinned ? [] : [3, 2])
        )
    }
}

// MARK: - Tab 1 Main Intraday Canvas

struct AnalysisIntradayMainCanvas: View {
    let report: ETFBasketSingleDayReport
    let mode: ETFBasketAnalysisViewModel.IntradayChartMode
    let scheme: TickerColorScheme
    let activeSlot: Int?
    let isPinned: Bool
    let onHoverSlot: (Int?) -> Void
    let onTapSlot: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack {
                AnalysisIntradayMainBaseCanvas(report: report, mode: mode, scheme: scheme)
                    .equatable()
                AnalysisCrosshairOverlay(slot: activeSlot, pinned: isPinned)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let plot = AnalysisTimePlot(size: geo.size)
                    onHoverSlot(plot.slot(atX: point.x))
                case .ended:
                    onHoverSlot(nil)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        let plot = AnalysisTimePlot(size: geo.size)
                        onTapSlot(plot.slot(atX: value.location.x))
                    }
            )
        }
    }
}

private struct AnalysisCrosshairOverlay: View {
    let slot: Int?
    let pinned: Bool

    var body: some View {
        Canvas { context, size in
            let plot = AnalysisTimePlot(size: size)
            plot.drawCrosshair(&context, slot: slot, pinned: pinned)
        }
    }
}

private struct AnalysisIntradayMainBaseCanvas: View, Equatable {
    let report: ETFBasketSingleDayReport
    let mode: ETFBasketAnalysisViewModel.IntradayChartMode
    let scheme: TickerColorScheme

    var body: some View {
        Canvas { context, size in
            let plot = AnalysisTimePlot(size: size)
            let session = report.session
            let count = session.minuteTotal.count

            // Pulse cluster highlight bands
            for cluster in report.pulses {
                let x0 = plot.x(cluster.startSlot) - plot.slotWidth / 2
                let x1 = plot.x(cluster.endSlot) + plot.slotWidth / 2
                let bandRect = CGRect(
                    x: x0,
                    y: AnalysisTimePlot.top,
                    width: max(x1 - x0, plot.slotWidth),
                    height: plot.height
                )
                context.fill(Path(bandRect), with: .color(AnalysisChartPalette.large.opacity(0.11)))
            }

            let barW = max(plot.slotWidth - 0.6, 0.9)

            switch mode {
            case .composition:
                let peak = max(session.minuteTotal.compactMap { $0 }.max() ?? 0, 1)
                plot.drawAxes(&context, low: 0, high: peak) { val in
                    String(format: "%.2f", val / 1e8)
                }

                var largePath = Path()
                var mediumPath = Path()
                var smallPath = Path()
                var unknownPath = Path()

                for slot in 0..<count {
                    guard let total = session.minuteTotal[slot], total > 0 else { continue }
                    let x = plot.x(slot) - barW / 2
                    if let l = session.minuteLarge[slot] {
                        let m = session.minuteMedium[slot] ?? 0
                        let s = session.minuteSmall[slot] ?? 0
                        let classified = l + m + s
                        var sum = 0.0
                        if l > 0 {
                            let y0 = plot.y(sum / peak)
                            sum += l
                            let y1 = plot.y(sum / peak)
                            largePath.addRect(CGRect(x: x, y: y1, width: barW, height: max(y0 - y1, 0.5)))
                        }
                        if m > 0 {
                            let y0 = plot.y(sum / peak)
                            sum += m
                            let y1 = plot.y(sum / peak)
                            mediumPath.addRect(CGRect(x: x, y: y1, width: barW, height: max(y0 - y1, 0.5)))
                        }
                        if s > 0 {
                            let y0 = plot.y(sum / peak)
                            sum += s
                            let y1 = plot.y(sum / peak)
                            smallPath.addRect(CGRect(x: x, y: y1, width: barW, height: max(y0 - y1, 0.5)))
                        }
                        if total > classified + 1 {
                            let y0 = plot.y(sum / peak)
                            let y1 = plot.y(total / peak)
                            unknownPath.addRect(CGRect(x: x, y: y1, width: barW, height: max(y0 - y1, 0.5)))
                        }
                    } else {
                        let y0 = plot.y(0)
                        let y1 = plot.y(total / peak)
                        unknownPath.addRect(CGRect(x: x, y: y1, width: barW, height: max(y0 - y1, 0.5)))
                    }
                }

                context.fill(largePath, with: .color(AnalysisChartPalette.large))
                context.fill(mediumPath, with: .color(AnalysisChartPalette.medium))
                context.fill(smallPath, with: .color(AnalysisChartPalette.small))
                context.fill(unknownPath, with: .color(AnalysisChartPalette.unknown))

                // Overlay 000001 Index close scaled to its intraday range
                let validIndex = session.indexClose.compactMap { $0 }
                if validIndex.count >= 2, let lo = validIndex.min(), let hi = validIndex.max() {
                    let span = max(hi - lo, 0.01)
                    var idxPath = Path()
                    var open = false
                    for (slot, val) in session.indexClose.enumerated() {
                        guard let val else { open = false; continue }
                        let frac = 0.08 + ((val - lo) / span) * 0.84
                        let pt = CGPoint(x: plot.x(slot), y: plot.y(frac))
                        if open { idxPath.addLine(to: pt) } else { idxPath.move(to: pt); open = true }
                    }
                    context.stroke(
                        idxPath,
                        with: .color(AnalysisChartPalette.indexLine),
                        style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
                    )
                }

            case .directional:
                let maxAbsNet = max(report.largeNetBuy.compactMap { $0.map(abs) }.max() ?? 0, 1e6)
                plot.drawAxes(&context, low: -maxAbsNet, high: maxAbsNet, zeroLineFraction: 0.5) { val in
                    val == 0 ? "0" : String(format: "%+.2f", val / 1e8)
                }

                let upColor = SemanticColors.up(scheme: scheme)
                let downColor = SemanticColors.down(scheme: scheme)
                var posPath = Path()
                var negPath = Path()
                let zeroY = plot.y(0.5)

                for (slot, net) in report.largeNetBuy.enumerated() {
                    guard let net, net != 0 else { continue }
                    let x = plot.x(slot) - barW / 2
                    let frac = 0.5 + (net / (2 * maxAbsNet))
                    let targetY = plot.y(frac)
                    if net > 0 {
                        posPath.addRect(CGRect(x: x, y: targetY, width: barW, height: max(zeroY - targetY, 0.8)))
                    } else {
                        negPath.addRect(CGRect(x: x, y: zeroY, width: barW, height: max(targetY - zeroY, 0.8)))
                    }
                }
                context.fill(posPath, with: .color(upColor.opacity(0.85)))
                context.fill(negPath, with: .color(downColor.opacity(0.85)))

                // Overlay cumulative large net buy line scaled to its own range
                let cumValues = report.cumulativeLargeNetBuy.compactMap { $0 }
                if cumValues.count >= 2 {
                    let cumExtent = max(cumValues.map(abs).max() ?? 0, 1)
                    var cumPath = Path()
                    var open = false
                    for (slot, val) in report.cumulativeLargeNetBuy.enumerated() {
                        guard let val else { open = false; continue }
                        let frac = 0.5 + (val / (2.2 * cumExtent))
                        let pt = CGPoint(x: plot.x(slot), y: plot.y(frac))
                        if open { cumPath.addLine(to: pt) } else { cumPath.move(to: pt); open = true }
                    }
                    context.stroke(
                        cumPath,
                        with: .color(AnalysisChartPalette.indexLine),
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
                    )
                }
            }
        }
    }
}

// MARK: - Tab 1 Lower Ratio & Rolling Intensity Canvas

struct AnalysisIntradayRatioCanvas: View {
    let report: ETFBasketSingleDayReport
    let activeSlot: Int?
    let isPinned: Bool
    let onHoverSlot: (Int?) -> Void
    let onTapSlot: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack {
                AnalysisIntradayRatioBaseCanvas(report: report)
                    .equatable()
                AnalysisCrosshairOverlay(slot: activeSlot, pinned: isPinned)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let plot = AnalysisTimePlot(size: geo.size)
                    onHoverSlot(plot.slot(atX: point.x))
                case .ended:
                    onHoverSlot(nil)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        let plot = AnalysisTimePlot(size: geo.size)
                        onTapSlot(plot.slot(atX: value.location.x))
                    }
            )
        }
    }
}

private struct AnalysisIntradayRatioBaseCanvas: View, Equatable {
    let report: ETFBasketSingleDayReport

    var body: some View {
        Canvas { context, size in
            let plot = AnalysisTimePlot(size: size)
            plot.drawAxes(&context, low: 0, high: 1, zeroLineFraction: 0.5) { val in
                String(format: "%.0f%%", val * 100)
            }

            // Large % line + soft area fill
            var linePath = Path()
            var areaPath = Path()
            var open = false
            var segmentStartX: CGFloat = 0
            var lastX: CGFloat = 0

            for (slot, ratio) in report.largeRatio.enumerated() {
                guard let ratio else {
                    if open {
                        areaPath.addLine(to: CGPoint(x: lastX, y: plot.y(0)))
                        areaPath.addLine(to: CGPoint(x: segmentStartX, y: plot.y(0)))
                        areaPath.closeSubpath()
                        open = false
                    }
                    continue
                }
                let pt = CGPoint(x: plot.x(slot), y: plot.y(ratio))
                if open {
                    linePath.addLine(to: pt)
                    areaPath.addLine(to: pt)
                } else {
                    linePath.move(to: pt)
                    areaPath.move(to: pt)
                    segmentStartX = pt.x
                    open = true
                }
                lastX = pt.x
            }
            if open {
                areaPath.addLine(to: CGPoint(x: lastX, y: plot.y(0)))
                areaPath.addLine(to: CGPoint(x: segmentStartX, y: plot.y(0)))
                areaPath.closeSubpath()
            }
            context.fill(areaPath, with: .color(AnalysisChartPalette.large.opacity(0.16)))
            context.stroke(
                linePath,
                with: .color(AnalysisChartPalette.large),
                style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round)
            )

            // 5-min rolling Large intensity normalized by its peak
            let rollPeak = max(report.rolling5mLarge.max() ?? 0, 1)
            if report.rolling5mLarge.count >= 2 {
                var rollPath = Path()
                var rOpen = false
                for (slot, value) in report.rolling5mLarge.enumerated() {
                    if slot == 121 { rOpen = false } // break across lunch
                    let pt = CGPoint(x: plot.x(slot), y: plot.y(value / rollPeak * 0.92))
                    if rOpen { rollPath.addLine(to: pt) } else { rollPath.move(to: pt); rOpen = true }
                }
                context.stroke(
                    rollPath,
                    with: .color(AnalysisChartPalette.rollingLine),
                    style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round, dash: [3, 2])
                )
            }
        }
    }
}

// MARK: - Tab 2 Multi-Day Trend Stacked Bars + Large% Canvas

struct AnalysisMultiDayBarsCanvas: View {
    let rowsAsc: [ETFBasketMultiDayReport.DayRow]
    let hoveredDay: String?
    let onHoverDay: (String?) -> Void
    let onTapDay: (String) -> Void

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                let gutter: CGFloat = 44
                let bottomAxis: CGFloat = 16
                let topPad: CGFloat = 6
                let plotW = max(size.width - gutter, 1)
                let plotH = max(size.height - bottomAxis - topPad, 1)

                let peak = max(rowsAsc.map { max($0.totalYi, $0.largeYi + $0.mediumYi + $0.smallYi) }.max() ?? 1, 0.1)

                // Horizontal grid lines
                var grid = Path()
                for frac in [0.0, 0.5, 1.0] {
                    let y = topPad + plotH * CGFloat(1 - frac)
                    grid.move(to: CGPoint(x: gutter, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                    context.draw(
                        context.resolve(
                            Text(String(format: "%.0f", peak * frac))
                                .font(.system(size: 8.5, design: .monospaced))
                                .foregroundColor(.secondary)
                        ),
                        at: CGPoint(x: gutter - 4, y: y),
                        anchor: .trailing
                    )
                }
                context.stroke(grid, with: .color(.secondary.opacity(0.14)), lineWidth: 0.5)

                guard !rowsAsc.isEmpty else { return }
                let colW = plotW / CGFloat(rowsAsc.count)
                let barW = min(max(colW * 0.58, 6), 34)
                let labelEvery = max(1, rowsAsc.count / 7)

                var largePath = Path()
                var mediumPath = Path()
                var smallPath = Path()
                var ratioPath = Path()
                var ratioOpen = false

                for (index, row) in rowsAsc.enumerated() {
                    let cx = gutter + colW * (CGFloat(index) + 0.5)
                    let x = cx - barW / 2

                    if hoveredDay == row.day {
                        let highlightRect = CGRect(x: gutter + colW * CGFloat(index), y: topPad, width: colW, height: plotH)
                        context.fill(Path(highlightRect), with: .color(Color.primary.opacity(0.05)))
                    }

                    func yVal(_ yi: Double) -> CGFloat {
                        topPad + plotH * CGFloat(1 - min(max(yi / peak, 0), 1))
                    }

                    var sum = 0.0
                    if row.largeYi > 0 {
                        let y0 = yVal(sum)
                        sum += row.largeYi
                        let y1 = yVal(sum)
                        largePath.addRect(CGRect(x: x, y: y1, width: barW, height: max(y0 - y1, 1)))
                    }
                    if row.mediumYi > 0 {
                        let y0 = yVal(sum)
                        sum += row.mediumYi
                        let y1 = yVal(sum)
                        mediumPath.addRect(CGRect(x: x, y: y1, width: barW, height: max(y0 - y1, 1)))
                    }
                    if row.smallYi > 0 {
                        let y0 = yVal(sum)
                        sum += row.smallYi
                        let y1 = yVal(sum)
                        smallPath.addRect(CGRect(x: x, y: y1, width: barW, height: max(y0 - y1, 1)))
                    }

                    if let ratio = row.largeRatio {
                        let ry = topPad + plotH * CGFloat(1 - min(max(ratio, 0), 1))
                        let pt = CGPoint(x: cx, y: ry)
                        if ratioOpen { ratioPath.addLine(to: pt) } else { ratioPath.move(to: pt); ratioOpen = true }
                    } else {
                        ratioOpen = false
                    }

                    if index % labelEvery == 0 || index == rowsAsc.count - 1 {
                        let short = row.day.count >= 10 ? String(row.day.dropFirst(5)) : row.day
                        context.draw(
                            context.resolve(
                                Text(short)
                                    .font(.system(size: 8.5, design: .monospaced))
                                    .foregroundColor(.secondary)
                            ),
                            at: CGPoint(x: cx, y: topPad + plotH + 2),
                            anchor: .top
                        )
                    }
                }

                context.fill(largePath, with: .color(AnalysisChartPalette.large))
                context.fill(mediumPath, with: .color(AnalysisChartPalette.medium))
                context.fill(smallPath, with: .color(AnalysisChartPalette.small))
                context.stroke(
                    ratioPath,
                    with: .color(AnalysisChartPalette.indexLine),
                    style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
                )
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    onHoverDay(dayAt(x: point.x, width: geo.size.width))
                case .ended:
                    onHoverDay(nil)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        if let day = dayAt(x: value.location.x, width: geo.size.width) {
                            onTapDay(day)
                        }
                    }
            )
        }
    }

    private func dayAt(x: CGFloat, width: CGFloat) -> String? {
        let gutter: CGFloat = 44
        guard !rowsAsc.isEmpty, x >= gutter else { return nil }
        let plotW = max(width - gutter, 1)
        let idx = min(max(Int(((x - gutter) / plotW) * CGFloat(rowsAsc.count)), 0), rowsAsc.count - 1)
        return rowsAsc[idx].day
    }
}

// MARK: - Tab 2 Multi-Session Intraday Overlay Canvas

struct AnalysisSessionOverlayCanvas: View {
    let seriesList: [ETFBasketMultiDayReport.OverlaySeries]
    let metric: ETFBasketMultiDayReport.OverlayMetric
    let baselineCurve: ETFCurve?
    let colorForDay: [String: Color]
    let hoverSlot: Int?
    let onHoverSlot: (Int?) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack {
                AnalysisSessionOverlayBaseCanvas(
                    seriesList: seriesList,
                    metric: metric,
                    baselineCurve: baselineCurve,
                    colorForDay: colorForDay
                )
                .equatable()
                AnalysisCrosshairOverlay(slot: hoverSlot, pinned: false)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let plot = AnalysisTimePlot(size: geo.size)
                    onHoverSlot(plot.slot(atX: point.x))
                case .ended:
                    onHoverSlot(nil)
                }
            }
        }
    }
}

private struct AnalysisSessionOverlayBaseCanvas: View, Equatable {
    let seriesList: [ETFBasketMultiDayReport.OverlaySeries]
    let metric: ETFBasketMultiDayReport.OverlayMetric
    let baselineCurve: ETFCurve?
    let colorForDay: [String: Color]

    var body: some View {
        Canvas { context, size in
            let plot = AnalysisTimePlot(size: size)
            var allValues = seriesList.flatMap { $0.values.compactMap { $0 } }
            if let baselineCurve {
                allValues.append(contentsOf: baselineCurve.values)
            }

            let isDiverging = metric == .largeNetBuyCumulative
            let low: Double
            let high: Double
            let zeroFrac: Double?
            if isDiverging {
                let extent = max(allValues.map(abs).max() ?? 0, 1e6)
                low = -extent
                high = extent
                zeroFrac = 0.5
            } else {
                low = 0
                high = max(allValues.max() ?? 0, 1e6)
                zeroFrac = nil
            }

            plot.drawAxes(&context, low: low, high: high, zeroLineFraction: zeroFrac) { val in
                isDiverging ? (val == 0 ? "0" : String(format: "%+.1f", val / 1e8)) : String(format: "%.0f", val / 1e8)
            }

            let span = max(high - low, 1)

            if let baselineCurve, !isDiverging {
                var bPath = Path()
                var open = false
                for (slot, val) in zip(baselineCurve.slots, baselineCurve.values) {
                    let frac = (val - low) / span
                    let pt = CGPoint(x: plot.x(slot), y: plot.y(frac))
                    if open { bPath.addLine(to: pt) } else { bPath.move(to: pt); open = true }
                }
                context.stroke(
                    bPath,
                    with: .color(.secondary.opacity(0.65)),
                    style: StrokeStyle(lineWidth: 1.3, dash: [4, 3])
                )
            }

            for series in seriesList {
                let color = colorForDay[series.day] ?? SemanticColors.pulseBrandBlue
                var path = Path()
                var open = false
                for (slot, val) in series.values.enumerated() {
                    guard let val else { open = false; continue }
                    let pt = CGPoint(x: plot.x(slot), y: plot.y((val - low) / span))
                    if open { path.addLine(to: pt) } else { path.move(to: pt); open = true }
                }
                context.stroke(
                    path,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: series.isLive ? 2.1 : 1.5, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }
}

// MARK: - Tab 3 Heatmap & Marginal Habit Canvases

struct AnalysisMarginalHabitBar: View {
    let report: ETFBasketHeatmapReport
    let metric: ETFBasketHeatmapReport.Metric
    let scheme: TickerColorScheme

    var body: some View {
        Canvas { context, size in
            let gutter: CGFloat = 62
            let plotW = max(size.width - gutter, 1)
            let cellW = plotW / CGFloat(ETFBasketAnalysisEngine.bucketCount)

            context.draw(
                context.resolve(Text(L("etf.analysis.heatmap.marginal")).font(.system(size: 8.5)).foregroundColor(.secondary)),
                at: CGPoint(x: gutter - 6, y: size.height / 2),
                anchor: .trailing
            )

            switch metric {
            case .largeAmount:
                let peak = max(report.peakMarginalLarge, 1)
                for bucket in 0..<ETFBasketAnalysisEngine.bucketCount {
                    let frac = min(max(report.marginalMeanLarge[bucket] / peak, 0), 1)
                    let h = max(size.height * CGFloat(frac), frac > 0 ? 2 : 0)
                    let rect = CGRect(
                        x: gutter + CGFloat(bucket) * cellW + 0.5,
                        y: size.height - h,
                        width: max(cellW - 1.5, 1),
                        height: h
                    )
                    context.fill(Path(rect), with: .color(AnalysisChartPalette.large.opacity(0.25 + 0.7 * frac)))
                }
            case .largeRatio:
                let peak = max(report.peakMarginalRatio, 0.01)
                for bucket in 0..<ETFBasketAnalysisEngine.bucketCount {
                    guard let ratio = report.marginalMeanRatio[bucket] else { continue }
                    let frac = min(max(ratio / peak, 0), 1)
                    let h = max(size.height * CGFloat(frac), frac > 0 ? 2 : 0)
                    let rect = CGRect(
                        x: gutter + CGFloat(bucket) * cellW + 0.5,
                        y: size.height - h,
                        width: max(cellW - 1.5, 1),
                        height: h
                    )
                    context.fill(Path(rect), with: .color(SemanticColors.pulseBrandBlue.opacity(0.25 + 0.7 * frac)))
                }
            case .largeNetBuy:
                let midY = size.height / 2
                var zeroLine = Path()
                zeroLine.move(to: CGPoint(x: gutter, y: midY))
                zeroLine.addLine(to: CGPoint(x: size.width, y: midY))
                context.stroke(zeroLine, with: .color(.secondary.opacity(0.25)), lineWidth: 0.7)

                let maxAbs = max(report.maxAbsMarginalNetBuy, 1)
                for bucket in 0..<ETFBasketAnalysisEngine.bucketCount {
                    guard let net = report.marginalMeanNetBuy[bucket] else { continue }
                    let frac = min(max(abs(net) / maxAbs, 0), 1)
                    let halfH = max(midY * CGFloat(frac), frac > 0 ? 1.5 : 0)
                    let y = net >= 0 ? (midY - halfH) : midY
                    let color = net >= 0 ? SemanticColors.up(scheme: scheme) : SemanticColors.down(scheme: scheme)
                    let rect = CGRect(
                        x: gutter + CGFloat(bucket) * cellW + 0.5,
                        y: y,
                        width: max(cellW - 1.5, 1),
                        height: halfH
                    )
                    context.fill(Path(rect), with: .color(color.opacity(0.28 + 0.67 * frac)))
                }
            }

            let lunchX = gutter + CGFloat(24) * cellW
            var divider = Path()
            divider.move(to: CGPoint(x: lunchX, y: 0))
            divider.addLine(to: CGPoint(x: lunchX, y: size.height))
            context.stroke(divider, with: .color(.secondary.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
        }
    }
}

struct AnalysisHeatmapCanvas: View {
    let report: ETFBasketHeatmapReport
    let metric: ETFBasketHeatmapReport.Metric
    let scheme: TickerColorScheme
    let selectedCell: ETFBasketAnalysisViewModel.HeatmapSelection?
    let hoveredCell: ETFBasketAnalysisViewModel.HeatmapSelection?
    let onHoverCell: (ETFBasketAnalysisViewModel.HeatmapSelection?) -> Void
    let onTapCell: (ETFBasketAnalysisViewModel.HeatmapSelection) -> Void

    private static let gutter: CGFloat = 62
    private static let axisH: CGFloat = 16

    var body: some View {
        GeometryReader { geo in
            ZStack {
                AnalysisHeatmapBaseCanvas(report: report, metric: metric, scheme: scheme)
                    .equatable()
                AnalysisHeatmapSelectionOverlay(
                    rows: report.rows,
                    selectedCell: selectedCell,
                    hoveredCell: hoveredCell
                )
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt):
                    onHoverCell(cellAt(pt, size: geo.size))
                case .ended:
                    onHoverCell(nil)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        if let cell = cellAt(value.location, size: geo.size) {
                            onTapCell(cell)
                        }
                    }
            )
        }
    }

    private func cellAt(_ point: CGPoint, size: CGSize) -> ETFBasketAnalysisViewModel.HeatmapSelection? {
        guard !report.rows.isEmpty, point.x >= Self.gutter else { return nil }
        let plotW = max(size.width - Self.gutter, 1)
        let plotH = max(size.height - Self.axisH, 1)
        guard point.y >= 0, point.y < plotH else { return nil }
        let bucket = min(max(Int(((point.x - Self.gutter) / plotW) * CGFloat(ETFBasketAnalysisEngine.bucketCount)), 0), ETFBasketAnalysisEngine.bucketCount - 1)
        let rowIdx = min(max(Int((point.y / plotH) * CGFloat(report.rows.count)), 0), report.rows.count - 1)
        return ETFBasketAnalysisViewModel.HeatmapSelection(day: report.rows[rowIdx].day, bucket: bucket)
    }
}

private struct AnalysisHeatmapSelectionOverlay: View {
    let rows: [ETFBasketHeatmapReport.Row]
    let selectedCell: ETFBasketAnalysisViewModel.HeatmapSelection?
    let hoveredCell: ETFBasketAnalysisViewModel.HeatmapSelection?

    private static let gutter: CGFloat = 62
    private static let axisH: CGFloat = 16

    var body: some View {
        Canvas { context, size in
            let rowCount = max(rows.count, 1)
            let plotW = max(size.width - Self.gutter, 1)
            let plotH = max(size.height - Self.axisH, 1)
            let cellW = plotW / CGFloat(ETFBasketAnalysisEngine.bucketCount)
            let cellH = plotH / CGFloat(rowCount)

            func drawSelection(_ sel: ETFBasketAnalysisViewModel.HeatmapSelection, color: Color, lineWidth: CGFloat) {
                guard let rowIdx = rows.firstIndex(where: { $0.day == sel.day }) else { return }
                let x = Self.gutter + CGFloat(sel.bucket) * cellW
                let y = CGFloat(rowIdx) * cellH
                let rect = CGRect(
                    x: x + 0.6,
                    y: y + 0.8,
                    width: max(cellW - 1.2, 1),
                    height: max(cellH - 1.6, 1)
                )
                context.stroke(Path(rect), with: .color(color), lineWidth: lineWidth)
            }

            if let hoveredCell, hoveredCell != selectedCell {
                drawSelection(hoveredCell, color: .primary.opacity(0.6), lineWidth: 1)
            }
            if let selectedCell {
                drawSelection(selectedCell, color: .primary, lineWidth: 1.5)
            }
        }
    }
}

private struct AnalysisHeatmapBaseCanvas: View, Equatable {
    let report: ETFBasketHeatmapReport
    let metric: ETFBasketHeatmapReport.Metric
    let scheme: TickerColorScheme

    private static let gutter: CGFloat = 62
    private static let axisH: CGFloat = 16

    var body: some View {
        Canvas { context, size in
            let rowCount = max(report.rows.count, 1)
            let plotW = max(size.width - Self.gutter, 1)
            let plotH = max(size.height - Self.axisH, 1)
            let cellW = plotW / CGFloat(ETFBasketAnalysisEngine.bucketCount)
            let cellH = plotH / CGFloat(rowCount)

            for (rowIdx, row) in report.rows.enumerated() {
                let y = CGFloat(rowIdx) * cellH
                let shortDay = row.day.count >= 10 ? String(row.day.dropFirst(5)) : row.day
                let dayLabel = row.isLive ? "\(shortDay)●" : shortDay
                context.draw(
                    context.resolve(
                        Text(dayLabel)
                            .font(.system(size: 8.5, weight: row.isLive ? .semibold : .regular, design: .monospaced))
                            .foregroundColor(row.isLive ? SemanticColors.pulseBrandBlue : .secondary)
                    ),
                    at: CGPoint(x: Self.gutter - 6, y: y + cellH / 2),
                    anchor: .trailing
                )

                for cell in row.cells {
                    let x = Self.gutter + CGFloat(cell.bucket) * cellW
                    let rect = CGRect(
                        x: x + 0.6,
                        y: y + 0.8,
                        width: max(cellW - 1.2, 1),
                        height: max(cellH - 1.6, 1)
                    )
                    context.fill(Path(rect), with: .color(cellColor(for: cell)))
                }
            }

            // Lunch break divider between bucket 23 (11:30) and 24 (13:01)
            let lunchX = Self.gutter + CGFloat(24) * cellW
            var lunchLine = Path()
            lunchLine.move(to: CGPoint(x: lunchX, y: 0))
            lunchLine.addLine(to: CGPoint(x: lunchX, y: plotH))
            context.stroke(lunchLine, with: .color(.secondary.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))

            // Time axis labels
            let ticks: [(Int, String, UnitPoint)] = [
                (0, "09:30", .topLeading),
                (12, "10:30", .top),
                (24, "13:01", .top),
                (36, "14:00", .top),
                (47, "15:00", .topTrailing)
            ]
            for (bucket, label, anchor) in ticks {
                let tx: CGFloat = {
                    if bucket == 0 { return Self.gutter }
                    if bucket == 47 { return size.width }
                    return Self.gutter + (CGFloat(bucket) + 0.5) * cellW
                }()
                context.draw(
                    context.resolve(Text(label).font(.system(size: 8.5, design: .monospaced)).foregroundColor(.secondary)),
                    at: CGPoint(x: tx, y: plotH + 2),
                    anchor: anchor
                )
            }
        }
    }

    private func cellColor(for cell: ETFBasketHeatmapReport.Cell) -> Color {
        guard cell.hasData else { return Color.primary.opacity(0.03) }
        switch metric {
        case .largeAmount:
            let intensity = min(max(cell.largeYuan / report.p95LargeYuan, 0), 1)
            return AnalysisChartPalette.large.opacity(0.08 + 0.84 * intensity)
        case .largeRatio:
            let ratio = cell.largeRatio ?? 0
            let norm = min(max(ratio / 0.70, 0), 1)
            return SemanticColors.pulseBrandBlue.opacity(0.08 + 0.84 * norm)
        case .largeNetBuy:
            guard let net = cell.largeNetBuyYuan else { return Color.primary.opacity(0.04) }
            let intensity = min(max(abs(net) / report.maxAbsNetBuyYuan, 0), 1)
            let base = net >= 0 ? SemanticColors.up(scheme: scheme) : SemanticColors.down(scheme: scheme)
            return base.opacity(0.10 + 0.80 * intensity)
        }
    }
}
