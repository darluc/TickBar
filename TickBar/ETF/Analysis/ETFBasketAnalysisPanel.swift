import AppKit
import SwiftUI

struct ETFBasketAnalysisPanel: View {
    @ObservedObject var vm: ETFBasketAnalysisViewModel
    @EnvironmentObject var etfMonitor: ETFMonitor
    @EnvironmentObject var prefs: TickerPreferences

    var body: some View {
        ZStack {
            AnalysisGlassBackground()
                .ignoresSafeArea()

            VStack(spacing: 0) {
                header
                Divider().opacity(0.35)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !vm.historyEnabled {
                            enableHistoryBanner
                        }
                        if vm.sessions.isEmpty {
                            emptyState
                        } else {
                            switch vm.selectedTab {
                            case .microscope:
                                MicroscopeTabView(vm: vm, scheme: prefs.colorScheme)
                            case .multiDay:
                                MultiDayTabView(vm: vm, scheme: prefs.colorScheme)
                            case .heatmap:
                                HeatmapTabView(vm: vm, scheme: prefs.colorScheme)
                            }
                        }
                    }
                    .padding(14)
                }
                Divider().opacity(0.35)
                footer
            }
        }
        .frame(minWidth: 760, minHeight: 560)
        .task { await vm.start() }
    }

    // MARK: Header & Footer

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Text(L("etf.analysis.title"))
                    .font(.system(size: 14, weight: .semibold))
                if let active = vm.activeSession {
                    Text(active.day)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                    if active.isLive {
                        Text(L("etf.analysis.liveBadge"))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(SemanticColors.pulseBrandBlue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(SemanticColors.pulseBrandBlue.opacity(0.14), in: Capsule())
                    }
                }
            }

            Spacer(minLength: 8)

            Picker("", selection: $vm.selectedTab) {
                Text(L("etf.analysis.tab.microscope")).tag(ETFBasketAnalysisViewModel.AnalysisTab.microscope)
                Text(L("etf.analysis.tab.multiDay")).tag(ETFBasketAnalysisViewModel.AnalysisTab.multiDay)
                Text(L("etf.analysis.tab.heatmap")).tag(ETFBasketAnalysisViewModel.AnalysisTab.heatmap)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                toolButton(
                    systemName: etfMonitor.paused ? "play.fill" : "pause",
                    active: etfMonitor.paused,
                    help: L(etfMonitor.paused ? "etf.resume" : "etf.pause")
                ) {
                    etfMonitor.togglePause()
                }
                toolButton(
                    systemName: "arrow.clockwise",
                    active: false,
                    help: L("menu.refresh"),
                    disabled: vm.isRefreshing
                ) {
                    Task { await vm.refreshAll() }
                }
            }
        }
        .padding(.leading, 76)
        .padding(.trailing, 14)
        .padding(.top, 10)
        .padding(.bottom, 9)
    }

    private func toolButton(
        systemName: String,
        active: Bool,
        help: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                .foregroundColor(active ? SemanticColors.pulseBrandBlue : .secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
                .opacity(disabled ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    private var enableHistoryBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 12))
                .foregroundColor(SemanticColors.pulseBrandBlue)
            Text(L("etf.analysis.historyOffBanner"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(L("etf.analysis.enableHistory")) {
                vm.enableHistoryArchiving()
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(SemanticColors.pulseBrandBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            if vm.isRefreshing {
                ProgressView()
                    .controlSize(.small)
                Text(L("etf.status.loading"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Text(L("etf.empty"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 280)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(etfMonitor.status.warning ? .orange : (etfMonitor.paused ? .secondary : Color(red: 0.04, green: 0.66, blue: 0.35)))
                .frame(width: 5, height: 5)
            Text(etfMonitor.status.text.isEmpty ? L("etf.status.waiting") : etfMonitor.status.text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Text(String(format: L("etf.analysis.footerSessions"), vm.sessions.count))
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.secondary)
            if vm.isRefreshing {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.65)
            } else if let updated = etfMonitor.status.updated {
                Text("· " + updated.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary.opacity(0.7))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

// MARK: - Tab 1: Single-Day Microscope

private struct MicroscopeTabView: View {
    @ObservedObject var vm: ETFBasketAnalysisViewModel
    let scheme: TickerColorScheme

    var body: some View {
        if let report = vm.singleDayReport {
            VStack(alignment: .leading, spacing: 12) {
                toolbar(report)
                kpiRow(report)
                chartCard(report)
                pulsesCard(report)
                regimeCard(report)
            }
        }
    }

    private func toolbar(_ report: ETFBasketSingleDayReport) -> some View {
        HStack(spacing: 8) {
            Picker(L("etf.history.session"), selection: $vm.selectedDay) {
                ForEach(vm.sessions) { session in
                    Text(session.isLive ? "\(session.day) · \(L("etf.analysis.liveBadge"))" : session.day)
                        .tag(session.day)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            .fixedSize()

            Text(String(format: L("etf.analysis.coverageBadge"), report.session.coverageRatio * 100))
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.05), in: Capsule())

            if let slot = vm.pinnedSlot {
                Button {
                    vm.pinnedSlot = nil
                } label: {
                    HStack(spacing: 4) {
                        Text(String(format: L("etf.analysis.pinnedAt"), ETFTime.label(slot: slot)))
                        Image(systemName: "xmark.circle.fill")
                    }
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(SemanticColors.pulseBrandBlue)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(SemanticColors.pulseBrandBlue.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Spacer()

            Picker("", selection: $vm.intradayMode) {
                Text(L("etf.analysis.mode.composition")).tag(ETFBasketAnalysisViewModel.IntradayChartMode.composition)
                Text(L("etf.analysis.mode.directional")).tag(ETFBasketAnalysisViewModel.IntradayChartMode.directional)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        }
    }

    private func kpiRow(_ report: ETFBasketSingleDayReport) -> some View {
        HStack(spacing: 8) {
            kpiCard(
                title: L("etf.analysis.kpi.total"),
                value: String(format: "%.2f", report.totalYi),
                unit: L("etf.unit"),
                caption: report.session.day,
                valueColor: .primary
            )
            kpiCard(
                title: L("etf.analysis.kpi.large"),
                value: String(format: "%.2f", report.largeYi),
                unit: L("etf.unit"),
                caption: report.largeShareOfCovered.map { String(format: L("etf.analysis.kpi.largeShare"), $0 * 100) } ?? "—",
                valueColor: AnalysisChartPalette.large
            )
            let netText: String = {
                guard let net = report.largeNetBuyYi else { return "—" }
                return String(format: "%+.2f", net)
            }()
            let netColor: Color = {
                guard let net = report.largeNetBuyYi else { return .secondary }
                return SemanticColors.directional(net, scheme: scheme)
            }()
            let netCaption: String = {
                if let b = report.largeBuyYi, let s = report.largeSellYi {
                    return String(format: L("etf.analysis.kpi.buySell"), b, s)
                }
                return L("etf.analysis.kpi.directionalUnavailable")
            }()
            kpiCard(
                title: L("etf.analysis.kpi.largeNetBuy"),
                value: netText,
                unit: report.largeNetBuyYi == nil ? "" : L("etf.unit"),
                caption: netCaption,
                valueColor: netColor
            )
            kpiCard(
                title: L("etf.analysis.kpi.pattern"),
                value: patternTitle(report.pattern),
                unit: "",
                caption: report.peakLargeSlot.map {
                    String(format: L("etf.analysis.kpi.peakMinute"), ETFTime.label(slot: $0), report.peakLargeYi ?? 0)
                } ?? "—",
                valueColor: SemanticColors.pulseBrandBlue,
                compactValue: true
            )
        }
    }

    private func kpiCard(
        title: String,
        value: String,
        unit: String,
        caption: String,
        valueColor: Color,
        compactValue: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            (Text(value)
                .font(.system(size: compactValue ? 15 : 19, weight: .semibold, design: .rounded))
                .foregroundColor(valueColor)
             + Text(unit.isEmpty ? "" : " \(unit)")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary))
                .monospacedDigit()
                .lineLimit(1)
            Text(caption)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func chartCard(_ report: ETFBasketSingleDayReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if vm.intradayMode == .composition {
                    legendDot(L("volume.band.0"), AnalysisChartPalette.large)
                    legendDot(L("volume.band.1"), AnalysisChartPalette.medium)
                    legendDot(L("volume.band.2"), AnalysisChartPalette.small)
                    legendDot(L("etf.analysis.legend.unreconciled"), AnalysisChartPalette.unknown)
                    if report.session.indexClose.contains(where: { $0 != nil }) {
                        legendLine(L("etf.section.index"), AnalysisChartPalette.indexLine, dashed: false)
                    }
                } else {
                    legendDot(L("etf.analysis.legend.largeNetPos"), SemanticColors.up(scheme: scheme))
                    legendDot(L("etf.analysis.legend.largeNetNeg"), SemanticColors.down(scheme: scheme))
                    legendLine(L("etf.analysis.legend.cumLargeNet"), AnalysisChartPalette.indexLine, dashed: false)
                }
                Spacer()
                Text(L("etf.analysis.clickToPinHint"))
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            }

            if vm.intradayMode == .directional && !report.hasDirectionalData {
                Text(L("etf.analysis.directionalMissingHint"))
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .padding(.vertical, 4)
            }

            AnalysisIntradayMainCanvas(
                report: report,
                mode: vm.intradayMode,
                scheme: scheme,
                activeSlot: vm.activeSlot,
                isPinned: vm.hoverSlot == nil && vm.pinnedSlot != nil,
                onHoverSlot: { vm.setHoverSlot($0) },
                onTapSlot: { slot in
                    vm.pinnedSlot = (vm.pinnedSlot == slot) ? nil : slot
                }
            )
            .frame(height: 190)

            HStack(spacing: 12) {
                legendLine(L("etf.analysis.legend.largeRatio"), AnalysisChartPalette.large, dashed: false)
                legendLine(L("etf.analysis.legend.rolling5m"), AnalysisChartPalette.rollingLine, dashed: true)
                Spacer()
            }

            AnalysisIntradayRatioCanvas(
                report: report,
                activeSlot: vm.activeSlot,
                isPinned: vm.hoverSlot == nil && vm.pinnedSlot != nil,
                onHoverSlot: { vm.setHoverSlot($0) },
                onTapSlot: { slot in
                    vm.pinnedSlot = (vm.pinnedSlot == slot) ? nil : slot
                }
            )
            .frame(height: 92)

            minuteReadoutBar(report)
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func minuteReadoutBar(_ report: ETFBasketSingleDayReport) -> some View {
        let session = report.session
        let slot = min(max(vm.activeSlot ?? session.throughSlot, 0), max(session.minuteTotal.count - 1, 0))
        return Group {
            if slot < session.minuteTotal.count {
                let total = session.minuteTotal[slot]
                let large = session.minuteLarge[slot]
                let ratio = slot < report.largeRatio.count ? report.largeRatio[slot] : nil
                let rolling = slot < report.rolling5mLarge.count ? report.rolling5mLarge[slot] : 0
                let net = slot < report.largeNetBuy.count ? report.largeNetBuy[slot] : nil
                let idx = slot < session.indexClose.count ? session.indexClose[slot] : nil

                HStack(spacing: 12) {
                    Text(ETFTime.label(slot: slot))
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    Text("\(L("etf.analysis.readout.total")) \(fmtYi(total))")
                    Text("\(L("volume.band.0")) \(fmtYi(large))\(ratio.map { String(format: " (%.0f%%)", $0 * 100) } ?? "")")
                        .foregroundColor(AnalysisChartPalette.large)
                    Text("\(L("etf.analysis.readout.rolling5m")) \(fmtYi(rolling))")
                    if let net {
                        Text("\(L("etf.analysis.readout.netBuy")) \(String(format: "%+.2f", net / 1e8))\(L("etf.unit"))")
                            .foregroundColor(SemanticColors.directional(net, scheme: scheme))
                    }
                    if let idx {
                        Text("\(L("etf.section.index")) \(String(format: "%.2f", idx))")
                            .foregroundColor(AnalysisChartPalette.indexLine)
                    }
                    Spacer()
                }
                .font(.system(size: 10, design: .monospaced))
                .monospacedDigit()
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
    }

    private func pulsesCard(_ report: ETFBasketSingleDayReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("etf.analysis.pulses.title"))
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Text(L("etf.analysis.pulses.hint"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }

            if report.pulses.isEmpty {
                Text(L("etf.analysis.pulses.empty"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 8)], spacing: 8) {
                    ForEach(report.pulses) { pulse in
                        let selected = vm.pinnedSlot.map { ($0 >= pulse.startSlot && $0 <= pulse.endSlot) } ?? false
                        Button {
                            vm.pinnedSlot = (vm.pinnedSlot == pulse.peakSlot) ? nil : pulse.peakSlot
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(pulse.timeRangeText)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    Text(String(format: L("etf.analysis.pulses.duration"), pulse.durationMinutes))
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(String(format: "%.1f×", pulse.intensityMultiple))
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .foregroundColor(AnalysisChartPalette.large)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(AnalysisChartPalette.large.opacity(0.15), in: Capsule())
                                }
                                HStack(spacing: 8) {
                                    Text(String(format: "%.2f %@ (%.0f%%)", pulse.largeYuan / 1e8, L("etf.unit"), pulse.largeRatio * 100))
                                        .font(.system(size: 10, design: .monospaced))
                                    if let net = pulse.largeNetBuyYuan {
                                        Text(String(format: "%+.2f", net / 1e8))
                                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                                            .foregroundColor(SemanticColors.directional(net, scheme: scheme))
                                    }
                                    Spacer()
                                    if let idxDelta = pulse.indexDelta {
                                        Text(String(format: "000001 %+.1f", idxDelta))
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundColor(SemanticColors.directional(idxDelta, scheme: scheme))
                                    }
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(selected ? SemanticColors.pulseBrandBlue.opacity(0.11) : Color.primary.opacity(0.03))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(selected ? SemanticColors.pulseBrandBlue.opacity(0.45) : Color.clear, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func regimeCard(_ report: ETFBasketSingleDayReport) -> some View {
        let maxIntensity = max(report.regimeSlices.map(\.intensityVsDayMean).max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("etf.analysis.regime.title"))
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Text(patternTitle(report.pattern))
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(SemanticColors.pulseBrandBlue)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(SemanticColors.pulseBrandBlue.opacity(0.14), in: Capsule())
            }

            HStack(spacing: 6) {
                Text(L("etf.analysis.regime.col.window")).frame(width: 145, alignment: .leading)
                Text(L("etf.analysis.regime.col.large")).frame(width: 72, alignment: .trailing)
                Text(L("etf.analysis.regime.col.withinRatio")).frame(width: 68, alignment: .trailing)
                Text(L("etf.analysis.regime.col.dayShare")).frame(width: 68, alignment: .trailing)
                Text(L("etf.analysis.regime.col.intensity")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L("etf.analysis.regime.col.netBuy")).frame(width: 76, alignment: .trailing)
            }
            .font(.system(size: 9.5))
            .foregroundStyle(.secondary)

            ForEach(report.regimeSlices) { slice in
                HStack(spacing: 6) {
                    Text(windowTitle(slice.window))
                        .font(.system(size: 10, weight: .medium))
                        .frame(width: 145, alignment: .leading)
                    Text(String(format: "%.2f", slice.largeYuan / 1e8))
                        .frame(width: 72, alignment: .trailing)
                    Text(slice.elapsedSlots > 0 ? String(format: "%.1f%%", slice.largeWithinRatio * 100) : "—")
                        .frame(width: 68, alignment: .trailing)
                    Text(slice.elapsedSlots > 0 ? String(format: "%.1f%%", slice.shareOfDayLarge * 100) : "—")
                        .frame(width: 68, alignment: .trailing)
                    HStack(spacing: 5) {
                        GeometryReader { geo in
                            Capsule()
                                .fill(slice.intensityVsDayMean >= 1.3 ? AnalysisChartPalette.large : SemanticColors.pulseBrandBlue.opacity(0.65))
                                .frame(width: max(geo.size.width * CGFloat(slice.intensityVsDayMean / maxIntensity), 2), height: 5)
                                .frame(maxHeight: .infinity, alignment: .center)
                        }
                        .frame(height: 12)
                        Text(slice.elapsedSlots > 0 ? String(format: "%.2f×", slice.intensityVsDayMean) : "—")
                            .frame(width: 38, alignment: .trailing)
                    }
                    .frame(maxWidth: .infinity)
                    Group {
                        if let net = slice.largeNetBuyYuan {
                            Text(String(format: "%+.2f", net / 1e8))
                                .foregroundColor(SemanticColors.directional(net, scheme: scheme))
                        } else {
                            Text("—").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 76, alignment: .trailing)
                }
                .font(.system(size: 10, design: .monospaced))
                .monospacedDigit()
                .padding(.vertical, 2)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func windowTitle(_ window: ETFBasketSingleDayReport.RegimeWindow) -> String {
        L("etf.analysis.window.\(window.rawValue)")
    }

    private func patternTitle(_ pattern: ETFBasketSingleDayReport.RegimePattern) -> String {
        L("etf.analysis.pattern.\(pattern.rawValue)")
    }

    private func fmtYi(_ yuan: Double?) -> String {
        guard let yuan else { return "—" }
        return String(format: "%.2f%@", yuan / 1e8, L("etf.unit"))
    }
}

// MARK: - Tab 2: Multi-Day Trend & Share Cross-Validation

private struct MultiDayTabView: View {
    @ObservedObject var vm: ETFBasketAnalysisViewModel
    let scheme: TickerColorScheme
    @State private var hoveredDay: String?
    @State private var hoverOverlaySlot: Int?

    var body: some View {
        let report = vm.multiDayReport
        VStack(alignment: .leading, spacing: 12) {
            controlsBar(report)
            multiDayTrendCard(report)
            crossValidationCard(report)
            overlayComparisonCard(report)
        }
    }

    private func controlsBar(_ report: ETFBasketMultiDayReport) -> some View {
        HStack(spacing: 10) {
            Picker(L("etf.analysis.multi.window"), selection: $vm.multiDayLimit) {
                Text(String(format: L("etf.analysis.multi.daysCount"), 7)).tag(7)
                Text(String(format: L("etf.analysis.multi.daysCount"), 14)).tag(14)
                Text(String(format: L("etf.analysis.multi.daysCount"), 30)).tag(30)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .fixedSize()

            Spacer()

            Text(L("etf.analysis.multi.alignLabel"))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Picker("", selection: $vm.shareAlignment) {
                Text(L("etf.analysis.multi.alignNextDay")).tag(ETFBasketMultiDayReport.ShareAlignment.nextDay)
                Text(L("etf.analysis.multi.alignSameDay")).tag(ETFBasketMultiDayReport.ShareAlignment.sameDay)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        }
    }

    private func multiDayTrendCard(_ report: ETFBasketMultiDayReport) -> some View {
        let rowsAsc = Array(report.rows.reversed())
        let activeRow = hoveredDay.flatMap { day in report.rows.first(where: { $0.day == day }) } ?? report.rows.first
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(L("etf.analysis.multi.trendTitle"))
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                legendDot(L("volume.band.0"), AnalysisChartPalette.large)
                legendDot(L("volume.band.1"), AnalysisChartPalette.medium)
                legendDot(L("volume.band.2"), AnalysisChartPalette.small)
                legendLine(L("etf.analysis.legend.largeRatio"), AnalysisChartPalette.indexLine, dashed: false)
            }

            AnalysisMultiDayBarsCanvas(
                rowsAsc: rowsAsc,
                hoveredDay: hoveredDay,
                onHoverDay: { day in if hoveredDay != day { hoveredDay = day } },
                onTapDay: { vm.jumpToMicroscope(day: $0) }
            )
            .frame(height: 160)

            if let row = activeRow {
                HStack(spacing: 12) {
                    Text(row.day)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    Text("\(L("etf.analysis.readout.total")) \(String(format: "%.2f", row.totalYi))\(L("etf.unit"))")
                    Text("\(L("volume.band.0")) \(String(format: "%.2f", row.largeYi))\(L("etf.unit"))")
                        .foregroundColor(AnalysisChartPalette.large)
                    if let ratio = row.largeRatio {
                        Text(String(format: "%.1f%%", ratio * 100))
                            .foregroundColor(AnalysisChartPalette.indexLine)
                    }
                    if let delta = row.shareDeltaYi {
                        Text(String(format: "%@ %+.2f%@", L("etf.analysis.multi.shareDelta"), delta, L("holdings.unit.yiShares")))
                            .foregroundColor(SemanticColors.directional(delta, scheme: scheme))
                    }
                    Spacer()
                    Text(L("etf.analysis.multi.clickRowHint"))
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
                .font(.system(size: 10, design: .monospaced))
                .monospacedDigit()
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func crossValidationCard(_ report: ETFBasketMultiDayReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("etf.analysis.multi.crossTitle"))
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Text(String(format: L("etf.analysis.multi.medianLarge"), report.medianLargeYi))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Text(L("etf.analysis.multi.col.day")).frame(width: 82, alignment: .leading)
                Text(L("etf.analysis.multi.col.total")).frame(width: 68, alignment: .trailing)
                Text(L("etf.analysis.multi.col.large")).frame(width: 108, alignment: .trailing)
                Text(L("etf.analysis.multi.col.netBuy")).frame(width: 72, alignment: .trailing)
                Text(L("etf.analysis.multi.col.shareDelta")).frame(width: 112, alignment: .trailing)
                Text(L("etf.analysis.multi.col.regime")).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.system(size: 9.5))
            .foregroundStyle(.secondary)

            ForEach(report.rows) { row in
                Button {
                    vm.jumpToMicroscope(day: row.day)
                } label: {
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Text(row.day)
                            if row.isLive {
                                Circle().fill(SemanticColors.pulseBrandBlue).frame(width: 5, height: 5)
                            }
                        }
                        .frame(width: 82, alignment: .leading)

                        Text(String(format: "%.2f", row.totalYi))
                            .frame(width: 68, alignment: .trailing)

                        let ratioStr = row.largeRatio.map { String(format: " (%.0f%%)", $0 * 100) } ?? ""
                        Text("\(String(format: "%.2f", row.largeYi))\(ratioStr)")
                            .foregroundColor(AnalysisChartPalette.large)
                            .frame(width: 108, alignment: .trailing)

                        Group {
                            if let net = row.largeNetBuyYi {
                                Text(String(format: "%+.2f", net))
                                    .foregroundColor(SemanticColors.directional(net, scheme: scheme))
                            } else {
                                Text("—").foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 72, alignment: .trailing)

                        Group {
                            if let d = row.shareDeltaYi {
                                let pct = row.shareDeltaPercent.map { String(format: " (%+.2f%%)", $0) } ?? ""
                                Text("\(String(format: "%+.2f", d))\(pct)")
                                    .foregroundColor(SemanticColors.directional(d, scheme: scheme))
                            } else {
                                Text("—").foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 112, alignment: .trailing)

                        regimeBadge(row.regime)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .monospacedDigit()
                    .padding(.vertical, 4)
                    .padding(.horizontal, 4)
                    .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func regimeBadge(_ regime: ETFBasketMultiDayReport.FlowRegime) -> some View {
        let color: Color = {
            switch regime {
            case .netAccumulation, .quietInflow: return SemanticColors.up(scheme: scheme)
            case .netDistribution, .quietOutflow: return SemanticColors.down(scheme: scheme)
            case .intradayChurn: return .orange
            case .quietWait, .unpaired: return .secondary
            }
        }()
        return Text(L("etf.analysis.flow.\(regime.rawValue)"))
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.28), lineWidth: 0.8))
    }

    private func overlayComparisonCard(_ report: ETFBasketMultiDayReport) -> some View {
        let sortedSelected = report.overlaySeries.map(\.day)
        var colorMap: [String: Color] = [:]
        for (idx, day) in sortedSelected.enumerated() {
            colorMap[day] = AnalysisChartPalette.overlayColors[idx % AnalysisChartPalette.overlayColors.count]
        }

        let baselineCurve: ETFCurve? = {
            guard vm.includeBaselineInOverlay, vm.overlayMetric == .totalCumulative else { return nil }
            return vm.container.etfMonitor.board.display.average
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L("etf.analysis.overlay.title"))
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Picker("", selection: $vm.overlayMetric) {
                    Text(L("etf.analysis.overlay.large")).tag(ETFBasketMultiDayReport.OverlayMetric.largeCumulative)
                    Text(L("etf.analysis.overlay.total")).tag(ETFBasketMultiDayReport.OverlayMetric.totalCumulative)
                    Text(L("etf.analysis.overlay.netBuy")).tag(ETFBasketMultiDayReport.OverlayMetric.largeNetBuyCumulative)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                if vm.overlayMetric == .totalCumulative && vm.container.etfMonitor.board.display.average != nil {
                    Toggle(L("etf.analysis.overlay.baseline"), isOn: $vm.includeBaselineInOverlay)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .font(.system(size: 10))
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(vm.sessions.prefix(12)) { session in
                        let selected = vm.overlayDays.contains(session.day)
                        let color = colorMap[session.day] ?? .secondary
                        Button {
                            vm.toggleOverlayDay(session.day)
                        } label: {
                            HStack(spacing: 4) {
                                Circle().fill(selected ? color : Color.secondary.opacity(0.3)).frame(width: 6, height: 6)
                                Text(session.day.count >= 10 ? String(session.day.dropFirst(5)) : session.day)
                                    .font(.system(size: 10, weight: selected ? .semibold : .regular, design: .monospaced))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(selected ? color.opacity(0.14) : Color.primary.opacity(0.04), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            AnalysisSessionOverlayCanvas(
                seriesList: report.overlaySeries,
                metric: vm.overlayMetric,
                baselineCurve: baselineCurve,
                colorForDay: colorMap,
                hoverSlot: hoverOverlaySlot,
                onHoverSlot: { slot in if hoverOverlaySlot != slot { hoverOverlaySlot = slot } }
            )
            .frame(height: 155)

            if let slot = hoverOverlaySlot, !report.overlaySeries.isEmpty {
                HStack(spacing: 12) {
                    Text(ETFTime.label(slot: slot))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                    ForEach(report.overlaySeries) { series in
                        let val = slot < series.values.count ? series.values[slot] : nil
                        let color = colorMap[series.day] ?? .primary
                        let short = series.day.count >= 10 ? String(series.day.dropFirst(5)) : series.day
                        Text("\(short): " + (val.map { String(format: "%.2f%@", $0 / 1e8, L("etf.unit")) } ?? "—"))
                            .foregroundColor(color)
                    }
                    Spacer()
                }
                .font(.system(size: 10, design: .monospaced))
                .monospacedDigit()
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

// MARK: - Tab 3: Intraday Heatmap Matrix

private struct HeatmapTabView: View {
    @ObservedObject var vm: ETFBasketAnalysisViewModel
    let scheme: TickerColorScheme

    var body: some View {
        let report = vm.heatmapReport
        VStack(alignment: .leading, spacing: 12) {
            heatmapCard(report)
            drillDownCard(report)
        }
    }

    private func heatmapCard(_ report: ETFBasketHeatmapReport) -> some View {
        let rowCount = max(report.rows.count, 1)
        let canvasHeight = CGFloat(rowCount) * 20 + 20
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(L("etf.analysis.heatmap.title"))
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Picker("", selection: $vm.heatmapMetric) {
                    Text(L("etf.analysis.heatmap.largeAmount")).tag(ETFBasketHeatmapReport.Metric.largeAmount)
                    Text(L("etf.analysis.heatmap.largeRatio")).tag(ETFBasketHeatmapReport.Metric.largeRatio)
                    Text(L("etf.analysis.heatmap.largeNetBuy")).tag(ETFBasketHeatmapReport.Metric.largeNetBuy)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }

            AnalysisMarginalHabitBar(report: report, metric: vm.heatmapMetric, scheme: scheme)
                .frame(height: 36)

            AnalysisHeatmapCanvas(
                report: report,
                metric: vm.heatmapMetric,
                scheme: scheme,
                selectedCell: vm.selectedCell,
                hoveredCell: vm.hoverCell,
                onHoverCell: { vm.setHoverCell($0) },
                onTapCell: { vm.selectedCell = $0 }
            )
            .frame(height: min(max(canvasHeight, 120), 420))

            HStack {
                Text(L("etf.analysis.heatmap.hint"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                Spacer()
                heatmapScaleLegend
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var heatmapScaleLegend: some View {
        HStack(spacing: 4) {
            switch vm.heatmapMetric {
            case .largeAmount:
                Text(L("etf.analysis.heatmap.low")).font(.system(size: 9)).foregroundStyle(.secondary)
                ForEach([0.1, 0.35, 0.65, 0.92], id: \.self) { alpha in
                    RoundedRectangle(cornerRadius: 2).fill(AnalysisChartPalette.large.opacity(alpha)).frame(width: 10, height: 10)
                }
                Text(L("etf.analysis.heatmap.high")).font(.system(size: 9)).foregroundStyle(.secondary)
            case .largeRatio:
                Text("0%").font(.system(size: 9)).foregroundStyle(.secondary)
                ForEach([0.1, 0.35, 0.65, 0.92], id: \.self) { alpha in
                    RoundedRectangle(cornerRadius: 2).fill(SemanticColors.pulseBrandBlue.opacity(alpha)).frame(width: 10, height: 10)
                }
                Text("70%+").font(.system(size: 9)).foregroundStyle(.secondary)
            case .largeNetBuy:
                Text(L("etf.analysis.heatmap.sell")).font(.system(size: 9)).foregroundStyle(.secondary)
                RoundedRectangle(cornerRadius: 2).fill(SemanticColors.down(scheme: scheme).opacity(0.85)).frame(width: 10, height: 10)
                RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.08)).frame(width: 10, height: 10)
                RoundedRectangle(cornerRadius: 2).fill(SemanticColors.up(scheme: scheme).opacity(0.85)).frame(width: 10, height: 10)
                Text(L("etf.analysis.heatmap.buy")).font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
    }

    private func drillDownCard(_ report: ETFBasketHeatmapReport) -> some View {
        let target = vm.selectedCell ?? vm.hoverCell
        return VStack(alignment: .leading, spacing: 8) {
            if let target,
               let session = vm.sessions.first(where: { $0.day == target.day }),
               let row = report.rows.first(where: { $0.day == target.day }),
               target.bucket < row.cells.count {
                let cell = row.cells[target.bucket]
                let minutes = ETFBasketAnalysisEngine.drillDownMinutes(session: session, bucket: target.bucket)
                let bucketLabel = ETFBasketAnalysisEngine.bucketLabel(target.bucket)

                HStack {
                    Text("\(target.day) · \(bucketLabel)")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    if cell.hasData {
                        Text("\(L("etf.analysis.readout.total")) \(String(format: "%.2f", cell.totalYuan / 1e8))\(L("etf.unit")) · \(L("volume.band.0")) \(String(format: "%.2f", cell.largeYuan / 1e8))\(L("etf.unit"))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(AnalysisChartPalette.large)
                    }
                    Spacer()
                    Button(L("etf.analysis.heatmap.openMicroscope")) {
                        let slot = ETFBasketAnalysisEngine.bucketSlots(target.bucket).lowerBound
                        vm.jumpToMicroscope(day: target.day, slot: slot)
                    }
                    .controlSize(.small)
                }

                ForEach(minutes) { m in
                    HStack(spacing: 8) {
                        Text(ETFTime.label(slot: m.slot)).frame(width: 48, alignment: .leading)
                        Text(m.totalYuan.map { String(format: "%.2f", $0 / 1e8) } ?? "—").frame(width: 68, alignment: .trailing)
                        Text(m.largeYuan.map { String(format: "%.2f", $0 / 1e8) } ?? "—")
                            .foregroundColor(AnalysisChartPalette.large)
                            .frame(width: 68, alignment: .trailing)
                        Text(m.largeRatio.map { String(format: "%.1f%%", $0 * 100) } ?? "—").frame(width: 56, alignment: .trailing)
                        Group {
                            if let net = m.largeNetBuyYuan {
                                Text(String(format: "%+.2f", net / 1e8))
                                    .foregroundColor(SemanticColors.directional(net, scheme: scheme))
                            } else {
                                Text("—").foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 72, alignment: .trailing)
                        Spacer()
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .monospacedDigit()
                }
            } else {
                Text(L("etf.analysis.heatmap.selectPrompt"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

// MARK: - Shared Helpers

private func legendDot(_ title: String, _ color: Color) -> some View {
    HStack(spacing: 4) {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
        Text(title).font(.system(size: 9.5)).foregroundStyle(.secondary)
    }
}

private func legendLine(_ title: String, _ color: Color, dashed: Bool) -> some View {
    HStack(spacing: 4) {
        if dashed {
            HStack(spacing: 2) {
                Capsule().fill(color).frame(width: 4, height: 2)
                Capsule().fill(color).frame(width: 4, height: 2)
            }
        } else {
            Capsule().fill(color).frame(width: 10, height: 2.5)
        }
        Text(title).font(.system(size: 9.5)).foregroundStyle(.secondary)
    }
}

private struct AnalysisGlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
