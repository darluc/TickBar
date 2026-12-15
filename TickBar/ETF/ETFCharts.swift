import SwiftUI

extension View {
    /// Canvas content is invisible to VoiceOver; describe each chart by its title and latest value.
    func chartAccessibility(_ label: String, value: String) -> some View {
        accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityValue(value)
    }
}

/// Canvas-drawn charts. Each draws in a single pass with no per-mark views, so redrawing
/// 241 minutes costs a fraction of a millisecond and nothing scales with interaction.
private struct ETFPlot {
    static let gutter: CGFloat = 32
    static let axis: CGFloat = 12
    static let top: CGFloat = 5

    let size: CGSize
    var width: CGFloat { max(size.width - Self.gutter, 1) }
    var height: CGFloat { max(size.height - Self.axis - Self.top, 1) }
    var slotWidth: CGFloat { width / CGFloat(ETFTime.slotCount) }

    /// Horizontal centre of a minute slot.
    func x(_ slot: Int) -> CGFloat { Self.gutter + slotWidth * (CGFloat(slot) + 0.5) }
    func y(_ fraction: Double) -> CGFloat { Self.top + height * CGFloat(1 - fraction) }
    func slot(atX x: CGFloat) -> Int {
        min(max(Int(((x - Self.gutter) / slotWidth).rounded(.down)), 0), ETFTime.lastSlot)
    }

    /// Time labels, vertical grid lines, and three horizontal guides with value labels.
    func drawAxes(_ context: inout GraphicsContext, low: Double, high: Double, format: (Double) -> String) {
        let grid = Color.secondary.opacity(0.14)
        var lines = Path()
        for (slot, label) in ETFTime.axis {
            let x = self.x(slot)
            lines.move(to: CGPoint(x: x, y: Self.top))
            lines.addLine(to: CGPoint(x: x, y: Self.top + height))
            let anchor: UnitPoint = slot == 0 ? .topLeading : (slot == ETFTime.lastSlot ? .topTrailing : .top)
            let at = CGPoint(x: slot == 0 ? Self.gutter : (slot == ETFTime.lastSlot ? size.width : x), y: Self.top + height + 1)
            context.draw(context.resolve(Text(label).font(.system(size: 8)).foregroundColor(.secondary)), at: at, anchor: anchor)
        }
        for fraction in [0.0, 0.5, 1.0] {
            let y = self.y(fraction)
            lines.move(to: CGPoint(x: Self.gutter, y: y))
            lines.addLine(to: CGPoint(x: size.width, y: y))
            let label = context.resolve(Text(format(low + (high - low) * fraction)).font(.system(size: 8)).foregroundColor(.secondary))
            context.draw(label, at: CGPoint(x: Self.gutter - 4, y: y), anchor: .trailing)
        }
        context.stroke(lines, with: .color(grid), lineWidth: 0.5)
    }
}

/// One bar per minute slot.
struct ETFBarChart: View, Equatable {
    let values: [Double]
    let color: Color
    let format: (Double) -> String

    static func == (a: Self, b: Self) -> Bool { a.values == b.values && a.color == b.color }

    var body: some View {
        Canvas { context, size in
            let plot = ETFPlot(size: size)
            let peak = max(values.max() ?? 0, 1)
            plot.drawAxes(&context, low: 0, high: peak, format: format)
            var bars = Path()
            for (slot, value) in values.enumerated() where value > 0 {
                let top = plot.y(value / peak)
                bars.addRect(CGRect(x: plot.x(slot) - plot.slotWidth / 2, y: top,
                                    width: max(plot.slotWidth - 0.6, 0.8), height: plot.y(0) - top))
            }
            context.fill(bars, with: .color(color))
        }
    }
}

enum ETFVolumeChartColors {
    /// Large-record slice; kept away from `pulseBrandBlue` and legend orange (previous day).
    static let large = Color(red: 27 / 255, green: 175 / 255, blue: 122 / 255)
    static let other = SemanticColors.pulseBrandBlue
    static let otherBarOpacity: Double = 0.45
}

/// Bars plus dashed comparison lines on one shared Y scale (from zero).
struct ETFCumulativeMinuteChart: View, Equatable {
    let bars: [Double]
    let largeBars: [Double?]
    let overlays: [ETFSeries]
    let format: (Double) -> String

    static func == (a: Self, b: Self) -> Bool {
        a.bars == b.bars && a.largeBars == b.largeBars && a.overlays == b.overlays
    }

    var body: some View {
        Canvas { context, size in
            let plot = ETFPlot(size: size)
            let overlayValues = overlays.flatMap { zip($0.slots, $0.values).compactMap { s, v in s < bars.count ? v : nil } }
            let peak = max(bars.max() ?? 0, overlayValues.max() ?? 0, 1)
            plot.drawAxes(&context, low: 0, high: peak, format: format)
            var barPath = Path()
            var largePath = Path()
            for (slot, value) in bars.enumerated() where value > 0 {
                let x = plot.x(slot) - plot.slotWidth / 2
                let w = max(plot.slotWidth - 0.6, 0.8)
                let baseY = plot.y(0)
                let topY = plot.y(value / peak)
                let large = slot < largeBars.count ? (largeBars[slot] ?? 0) : 0
                let largeClamped = min(max(large, 0), value)
                if largeClamped > 0, largeBars[slot] != nil {
                    let splitY = plot.y(largeClamped / peak)
                    largePath.addRect(CGRect(x: x, y: splitY, width: w, height: baseY - splitY))
                    if value > largeClamped {
                        barPath.addRect(CGRect(x: x, y: topY, width: w, height: splitY - topY))
                    }
                } else {
                    barPath.addRect(CGRect(x: x, y: topY, width: w, height: baseY - topY))
                }
            }
            context.fill(barPath, with: .color(ETFVolumeChartColors.other.opacity(ETFVolumeChartColors.otherBarOpacity)))
            context.fill(largePath, with: .color(ETFVolumeChartColors.large))
            for line in overlays {
                var path = Path()
                var open = false
                for (slot, value) in zip(line.slots, line.values) {
                    guard let value, slot < bars.count else { open = false; continue }
                    let point = CGPoint(x: plot.x(slot), y: plot.y(value / peak))
                    if open { path.addLine(to: point) } else { path.move(to: point); open = true }
                }
                context.stroke(path, with: .color(line.color),
                               style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round,
                                                  dash: line.dashed ? [4, 3] : []))
            }
        }
    }
}

struct ETFSeries: Equatable {
    let slots: [Int]
    let values: [Double?]
    let color: Color
    var dashed = false
    var lineWidth: CGFloat = 1.5

    /// Value `i` sits at minute slot `i`.
    static func minutes(_ values: [Double?], color: Color) -> ETFSeries {
        ETFSeries(slots: Array(0..<values.count), values: values, color: color)
    }
    static func curve(_ curve: ETFCurve, color: Color, dashed: Bool = false) -> ETFSeries {
        ETFSeries(slots: curve.slots, values: curve.values.map { Optional.some($0) }, color: color, dashed: dashed)
    }

    /// Dense per-minute values (no interpolation).
    static func denseMinutes(_ values: [Double], color: Color, dashed: Bool = false) -> ETFSeries? {
        guard !values.isEmpty else { return nil }
        return ETFSeries(slots: Array(0..<values.count), values: values.map { Optional.some($0) }, color: color, dashed: dashed)
    }

    static func optionals(_ values: [Double?], color: Color, dashed: Bool = false) -> ETFSeries? {
        guard !values.isEmpty, values.contains(where: { $0 != nil }) else { return nil }
        return ETFSeries(slots: Array(0..<values.count), values: values, color: color, dashed: dashed)
    }
}

/// Lines over the shared session axis. `fit` scales to the data range instead of from zero.
struct ETFLineChart: View, Equatable {
    let series: [ETFSeries]
    let fit: Bool
    let format: (Double) -> String

    static func == (a: Self, b: Self) -> Bool { a.series == b.series && a.fit == b.fit }

    var body: some View {
        Canvas { context, size in
            let plot = ETFPlot(size: size)
            let all = series.flatMap(\.values).compactMap { $0 }
            var low = fit ? (all.min() ?? 0) : 0
            var high = all.max() ?? 1
            if high - low < 1e-9 { high = low + 1 }
            if fit { let pad = (high - low) * 0.08; low -= pad; high += pad }
            plot.drawAxes(&context, low: low, high: high, format: format)
            for line in series {
                var path = Path()
                var open = false
                for (slot, value) in zip(line.slots, line.values) {
                    guard let value else { open = false; continue }
                    let point = CGPoint(x: plot.x(slot), y: plot.y((value - low) / (high - low)))
                    if open { path.addLine(to: point) } else { path.move(to: point); open = true }
                }
                context.stroke(path, with: .color(line.color),
                               style: StrokeStyle(lineWidth: line.dashed ? 1.3 : line.lineWidth, lineCap: .round, lineJoin: .round,
                                                  dash: line.dashed ? [4, 3] : []))
            }
        }
    }
}

enum ETFAxisFormat {
    static func yi(_ yuan: Double, peakYuan: Double) -> String {
        let yi = yuan / 1e8
        if abs(yi) < 1e-9 { return "0" }
        let peakYi = abs(peakYuan) / 1e8
        if peakYi >= 100 { return String(format: "%.0f", yi) }
        if peakYi >= 10 { return String(format: "%.1f", yi) }
        if peakYi >= 0.1 { return String(format: "%.2f", yi) }
        return String(format: "%.3f", yi)
    }
}

/// Minute bars with optional comparison lines.
struct ETFMinuteChart: View, Equatable {
    let bars: [Double]
    let largeBars: [Double?]
    let cumulative: [Double]
    let overlays: [ETFSeries]

    init(bars: [Double], largeBars: [Double?] = [], cumulative: [Double], overlays: [ETFSeries] = []) {
        self.bars = bars
        self.largeBars = largeBars
        self.cumulative = cumulative
        self.overlays = overlays
    }

    static func == (a: Self, b: Self) -> Bool {
        a.bars == b.bars && a.largeBars == b.largeBars && a.overlays == b.overlays
    }

    private var scalePeak: Double {
        var peak = bars.max() ?? 0
        for line in overlays {
            for (slot, value) in zip(line.slots, line.values) where slot < bars.count {
                if let value, value > peak { peak = value }
            }
        }
        return max(peak, 1)
    }

    var body: some View {
        let peak = scalePeak
        ETFCumulativeMinuteChart(bars: bars, largeBars: largeBars, overlays: overlays) {
            ETFAxisFormat.yi($0, peakYuan: peak)
        }
            .equatable()
            .frame(height: 125)
            .chartAccessibility(L("etf.section.minutes", comment: "分钟成交额"),
                                value: String(format: "%.2f %@", (cumulative.last ?? 0) / 1e8, L("etf.unit", comment: "亿元")))
    }
}
