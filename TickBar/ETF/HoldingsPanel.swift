import SwiftUI

@MainActor
private final class HoldingsPresentationCache: ObservableObject {
    private var key: (snapshots: [ETFShareSnapshot], premiums: [String: Double], baseline: String, sort: ETFHoldingsPresentation.SortOrder)?
    private var cached: ETFHoldingsPresentation?

    func presentation(
        snapshots: [ETFShareSnapshot],
        premiums: [String: Double],
        baseline: String,
        sort: ETFHoldingsPresentation.SortOrder
    ) -> ETFHoldingsPresentation {
        if let cached, let key,
           key.baseline == baseline,
           key.sort == sort,
           key.snapshots == snapshots,
           key.premiums == premiums {
            return cached
        }
        let built = ETFHoldingsPresentation.build(
            snapshots: snapshots,
            premiumPercentByCode: premiums,
            selectedBaselineDay: baseline,
            sort: sort
        )
        key = (snapshots, premiums, baseline, sort)
        cached = built
        return built
    }
}

/// ETF share snapshots and day-over-day delta panel.
/// Per-stock disclosed holdings live in the stock analysis window.
struct HoldingsPanel: View {
    @ObservedObject var model: HoldingsMonitor
    @EnvironmentObject var prefs: TickerPreferences

    @State private var sortOrder: ETFHoldingsPresentation.SortOrder = .defaultOrder
    @State private var selectedBaselineDay = ""
    @State private var expandedCodes: Set<String> = []
    @State private var showNotes = false
    @StateObject private var presentationCache = HoldingsPresentationCache()

    init(model: HoldingsMonitor) {
        self.model = model
    }

    var body: some View {
        let presentation = presentationCache.presentation(
            snapshots: model.snapshots,
            premiums: model.premiumPercentByCode,
            baseline: selectedBaselineDay,
            sort: sortOrder
        )

        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                headerRow
                if model.etfError {
                    errorBanner
                }
                if model.snapshots.isEmpty {
                    emptyState
                } else {
                    summaryCards(presentation)
                    sectionHeader
                    rowsTable(presentation)
                    footerNotes
                }
            }
            .padding(12)
        }
        .task { await model.load() }
    }

    // MARK: Header & Status

    private var headerRow: some View {
        HStack(spacing: 6) {
            Text(L("holdings.title"))
                .font(.system(size: 12, weight: .semibold))
            if let updated = model.updated {
                Text("· " + String(format: L("holdings.updated"), updated.formatted(date: .abbreviated, time: .shortened)))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if model.loading {
                ProgressView().controlSize(.mini)
            }
            Button {
                Task { await model.refresh() }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 9.5, weight: .medium))
                    Text(L("holdings.refresh"))
                        .font(.system(size: 10, weight: .medium))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(model.loading)
        }
    }

    private var errorBanner: some View {
        HStack(spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
            Text(L("holdings.etfError"))
                .font(.system(size: 10))
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var emptyState: some View {
        Group {
            if model.loading {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Text(L("etf.empty"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
    }

    // MARK: Summary KPI Cards

    private func summaryCards(_ presentation: ETFHoldingsPresentation) -> some View {
        HStack(spacing: 8) {
            totalSharesCard(presentation)
            netDeltaCard(presentation)
        }
    }

    private func totalSharesCard(_ presentation: ETFHoldingsPresentation) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L("holdings.card.totalShares"))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            (Text(String(format: "%.2f", presentation.totalSharesYi))
                .font(.system(size: 21, weight: .semibold, design: .rounded))
             + Text(" " + L("holdings.unit.yiShares"))
                .font(.system(size: 11))
                .foregroundColor(.secondary))
                .monospacedDigit()
            let caption = presentation.latestDay.map {
                "\($0) · \(presentation.coveredCount)/\(ETFDescriptor.basket.count)"
            } ?? "—"
            Text(caption)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func netDeltaCard(_ presentation: ETFHoldingsPresentation) -> some View {
        let dirColor = color(for: presentation.netDirection)
        let isDirectional = presentation.netDirection == .up || presentation.netDirection == .down

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(L("holdings.card.netDelta"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if presentation.priorDays.count > 1, let effective = presentation.effectiveBaselineDay {
                    Menu {
                        Button {
                            selectedBaselineDay = ""
                        } label: {
                            HStack {
                                Text(L("holdings.vsAutoLatest"))
                                if selectedBaselineDay.isEmpty { Image(systemName: "checkmark") }
                            }
                        }
                        Divider()
                        ForEach(presentation.priorDays, id: \.self) { day in
                            Button {
                                selectedBaselineDay = day
                            } label: {
                                HStack {
                                    Text(day)
                                    if selectedBaselineDay == day { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(String(format: L("holdings.vsDayShort"), shortDay(effective)))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 7.5, weight: .semibold))
                        }
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                } else if let base = presentation.effectiveBaselineDay {
                    Text(String(format: L("holdings.vsDayShort"), shortDay(base)))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            if let netDeltaYi = presentation.netDeltaYi {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    let formatted = presentation.netDirection == .flat
                        ? "0.00"
                        : String(format: "%+.2f", netDeltaYi)
                    (Text(formatted)
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .foregroundColor(dirColor)
                     + Text(" " + L("holdings.unit.yiShares"))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary))
                        .monospacedDigit()
                        .lineLimit(1)

                    if let pct = presentation.netDeltaPercent {
                        Text(String(format: "%+.2f%%", pct))
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(dirColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(dirColor.opacity(0.15), in: Capsule())
                    }
                }
            } else {
                Text("—")
                    .font(.system(size: 21, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            if presentation.pairedCount > 0 {
                VStack(alignment: .leading, spacing: 3) {
                    breadthBar(
                        up: presentation.increasedCount,
                        flat: presentation.unchangedCount,
                        down: presentation.decreasedCount
                    )
                    Text(String(format: L("holdings.breadthSummary"),
                                presentation.increasedCount,
                                presentation.decreasedCount,
                                presentation.unchangedCount))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            } else {
                Text(L("holdings.firstSnapshotHint"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isDirectional ? dirColor.opacity(0.08) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isDirectional ? dirColor.opacity(0.25) : Color.clear, lineWidth: 1)
        )
    }

    private func breadthBar(up: Int, flat: Int, down: Int) -> some View {
        let total = max(up + flat + down, 1)
        let upColor = SemanticColors.up(scheme: prefs.colorScheme)
        let downColor = SemanticColors.down(scheme: prefs.colorScheme)
        return GeometryReader { geo in
            HStack(spacing: 1) {
                if up > 0 {
                    Rectangle().fill(upColor)
                        .frame(width: max(geo.size.width * CGFloat(up) / CGFloat(total), 2))
                }
                if flat > 0 {
                    Rectangle().fill(Color.secondary.opacity(0.28))
                        .frame(width: max(geo.size.width * CGFloat(flat) / CGFloat(total), 2))
                }
                if down > 0 {
                    Rectangle().fill(downColor)
                        .frame(width: max(geo.size.width * CGFloat(down) / CGFloat(total), 2))
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 4)
    }

    // MARK: Section Header

    private var sectionHeader: some View {
        HStack(spacing: 6) {
            Text(L("holdings.etfs"))
                .font(.system(size: 12, weight: .semibold))
            Spacer()
        }
        .padding(.top, 2)
    }

    private func sortableColumnHeader(
        title: String,
        column: ETFHoldingsPresentation.SortColumn,
        width: CGFloat? = nil,
        alignment: Alignment = .trailing,
        help: String? = nil
    ) -> some View {
        let isActive = sortOrder.column == column
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                if sortOrder.column == column {
                    sortOrder.ascending.toggle()
                } else {
                    sortOrder = ETFHoldingsPresentation.SortOrder(column: column, ascending: false, deltaStyle: .magnitude)
                }
            }
        } label: {
            HStack(spacing: 2) {
                Text(title)
                    .lineLimit(1)
                if isActive {
                    Image(systemName: sortOrder.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 7.5, weight: .bold))
                }
            }
            .foregroundStyle(isActive ? Color.primary : Color.secondary)
            .font(.system(size: 9.5, weight: isActive ? .semibold : .regular))
            .frame(width: width, alignment: alignment)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help ?? L("holdings.sort.toggleHint"))
    }

    private func sortableDeltaColumnHeader(width: CGFloat) -> some View {
        let isActive = sortOrder.column == .delta
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                if sortOrder.column == .delta {
                    sortOrder.ascending.toggle()
                } else {
                    sortOrder = ETFHoldingsPresentation.SortOrder(
                        column: .delta,
                        ascending: false,
                        deltaStyle: .magnitude
                    )
                }
            }
        } label: {
            HStack(spacing: 2) {
                Text(L("holdings.col.delta"))
                    .lineLimit(1)
                if isActive {
                    Image(systemName: sortOrder.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 7.5, weight: .bold))
                }
            }
            .foregroundStyle(isActive ? Color.primary : Color.secondary)
            .font(.system(size: 9.5, weight: isActive ? .semibold : .regular))
            .frame(width: width, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("holdings.sort.deltaHint"))
        .contextMenu {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    sortOrder = ETFHoldingsPresentation.SortOrder(
                        column: .delta,
                        ascending: sortOrder.column == .delta ? sortOrder.ascending : false,
                        deltaStyle: .magnitude
                    )
                }
            } label: {
                if sortOrder.column == .delta, sortOrder.deltaStyle == .magnitude {
                    Label(L("holdings.sort.magnitude"), systemImage: "checkmark")
                } else {
                    Text(L("holdings.sort.magnitude"))
                }
            }
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    sortOrder = ETFHoldingsPresentation.SortOrder(
                        column: .delta,
                        ascending: sortOrder.column == .delta ? sortOrder.ascending : false,
                        deltaStyle: .netInflow
                    )
                }
            } label: {
                if sortOrder.column == .delta, sortOrder.deltaStyle == .netInflow {
                    Label(L("holdings.sort.net"), systemImage: "checkmark")
                } else {
                    Text(L("holdings.sort.net"))
                }
            }
        }
    }

    // MARK: ETF Rows Table

    private func rowsTable(_ presentation: ETFHoldingsPresentation) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                Text(L("holdings.col.etf"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                sortableColumnHeader(title: L("holdings.col.shares"), column: .shares, width: 84)
                sortableColumnHeader(
                    title: L("holdings.col.premium"),
                    column: .premium,
                    width: 56,
                    help: L("holdings.premiumHint")
                )
                sortableDeltaColumnHeader(width: 130)
            }
            .padding(.horizontal, 6)

            ForEach(presentation.rows) { row in
                ETFHoldingsRowView(
                    row: row,
                    scheme: prefs.colorScheme,
                    useDeltaBar: presentation.hasAnyMeaningfulDelta,
                    isExpanded: expandedCodes.contains(row.code),
                    onToggleExpand: {
                        guard row.history.count >= 2 else { return }
                        withAnimation(.easeInOut(duration: 0.16)) {
                            if expandedCodes.contains(row.code) {
                                expandedCodes.remove(row.code)
                            } else {
                                expandedCodes.insert(row.code)
                            }
                        }
                    }
                )
            }
        }
    }

    // MARK: Footer Notes

    private var footerNotes: some View {
        VStack(alignment: .leading, spacing: 5) {
            Divider().opacity(0.35)
            Text(L("holdings.etfShortHint"))
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showNotes.toggle()
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: showNotes ? "chevron.down" : "chevron.right")
                        .font(.system(size: 7.5, weight: .semibold))
                    Text(L("holdings.notesToggle"))
                        .font(.system(size: 9.5))
                }
                .foregroundStyle(.tertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showNotes {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("holdings.etfHint"))
                    Text(L("holdings.premiumHint"))
                    Text(L("holdings.disclaimer"))
                    Text(L("holdings.etfOwnersUnavailable"))
                }
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 2)
    }

    // MARK: Helpers

    private func shortDay(_ day: String) -> String {
        day.count >= 10 ? String(day.dropFirst(5)) : day
    }

    private func color(for direction: ETFHoldingsPresentation.DeltaDirection) -> Color {
        switch direction {
        case .up: return SemanticColors.up(scheme: prefs.colorScheme)
        case .down: return SemanticColors.down(scheme: prefs.colorScheme)
        case .flat: return .primary
        case .unavailable: return .secondary
        }
    }
}

private struct ETFHoldingsRowView: View {
    let row: ETFHoldingsPresentation.Row
    let scheme: TickerColorScheme
    let useDeltaBar: Bool
    let isExpanded: Bool
    let onToggleExpand: () -> Void

    private var dirColor: Color {
        switch row.direction {
        case .up: return SemanticColors.up(scheme: scheme)
        case .down: return SemanticColors.down(scheme: scheme)
        case .flat, .unavailable: return .secondary
        }
    }

    private var isMover: Bool {
        row.direction == .up || row.direction == .down
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Capsule()
                    .fill(isMover ? dirColor : Color.secondary.opacity(0.22))
                    .frame(width: 3, height: 22)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4) {
                        Text(row.name)
                            .font(.system(size: 10.5, weight: isMover ? .semibold : .medium))
                            .lineLimit(1)
                        if row.history.count >= 2 {
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 7.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    HStack(spacing: 4) {
                        Text(row.code)
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if row.usesCustomDayPair, let latestDay = row.latestDay {
                            let basePart = row.previousDay.map { " vs \(shortDay($0))" } ?? ""
                            Text("(\(shortDay(latestDay))\(basePart))")
                                .font(.system(size: 8, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Group {
                    if let sharesYi = row.sharesYi {
                        Text(String(format: "%.2f", sharesYi))
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 10.5, design: .monospaced))
                .monospacedDigit()
                .frame(width: 84, alignment: .trailing)

                premiumColumn
                    .frame(width: 56, alignment: .trailing)
                    .help(L("holdings.premiumHint"))

                deltaColumn
                    .frame(width: 130, alignment: .trailing)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onToggleExpand()
            }

            if isExpanded && row.history.count >= 2 {
                historyDrawer
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background { rowBackground }
        .help(rowHelpText)
    }

    @ViewBuilder
    private var premiumColumn: some View {
        if let premium = row.premiumPercent {
            let color: Color = {
                if premium > 0.005 { return SemanticColors.up(scheme: scheme) }
                if premium < -0.005 { return SemanticColors.down(scheme: scheme) }
                return .secondary
            }()
            Text(String(format: "%+.2f%%", premium))
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(color)
                .monospacedDigit()
                .lineLimit(1)
        } else {
            Text("—")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var deltaColumn: some View {
        switch row.direction {
        case .up, .down:
            if let deltaYi = row.deltaYi {
                let arrow = row.direction == .up ? "▲" : "▼"
                HStack(spacing: 5) {
                    if let pct = row.deltaPercent {
                        Text(String(format: "%+.2f%%", pct))
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(dirColor)
                            .lineLimit(1)
                    }
                    Text("\(arrow) " + String(format: L("holdings.deltaBadge"), deltaYi))
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundColor(dirColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(dirColor.opacity(0.15))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(dirColor.opacity(0.32), lineWidth: 0.8)
                        )
                        .lineLimit(1)
                }
                .monospacedDigit()
            }
        case .flat:
            HStack(spacing: 5) {
                Text("0.00%")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary.opacity(0.6))
                Text(L("holdings.deltaFlatBadge"))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
            }
            .monospacedDigit()
        case .unavailable:
            Text(L("holdings.noBaselineShort"))
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary.opacity(0.6))
        }
    }

    @ViewBuilder
    private var rowBackground: some View {
        if useDeltaBar {
            if row.deltaFraction > 0 {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(dirColor.opacity(0.085))
                    .scaleEffect(x: max(row.deltaFraction, 0.02), anchor: .trailing)
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.015))
            }
        } else if row.sharesFraction > 0 {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(SemanticColors.pulseBrandBlue.opacity(0.06))
                .scaleEffect(x: max(row.sharesFraction, 0.02), anchor: .leading)
        }
    }

    private var historyDrawer: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(row.history) { point in
                HStack(spacing: 6) {
                    Text(point.day)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .leading)
                    GeometryReader { geo in
                        Capsule()
                            .fill(SemanticColors.pulseBrandBlue.opacity(0.65))
                            .frame(width: max(geo.size.width * CGFloat(point.fractionOfMax), 2), height: 4)
                            .frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(height: 12)
                    Text(String(format: "%.2f", point.sharesYi))
                        .font(.system(size: 9, design: .monospaced))
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                    Group {
                        if let stepDelta = point.stepDeltaYi {
                            let stepColor: Color = {
                                switch point.stepDirection {
                                case .up: return SemanticColors.up(scheme: scheme)
                                case .down: return SemanticColors.down(scheme: scheme)
                                case .flat, .unavailable: return .secondary
                                }
                            }()
                            Text(point.stepDirection == .flat ? "0.00" : String(format: "%+.2f", stepDelta))
                                .foregroundColor(stepColor)
                        } else {
                            Text("—").foregroundStyle(.tertiary)
                        }
                    }
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .frame(width: 52, alignment: .trailing)
                }
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 2)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private var rowHelpText: String {
        guard let sharesYi = row.sharesYi else { return "\(row.name) (\(row.code))" }
        let sharesText = String(format: L("holdings.etfShares"), sharesYi)
        if let deltaYi = row.deltaYi, let prevDay = row.previousDay {
            return "\(row.name) (\(row.code)) · \(sharesText) · " + String(format: L("holdings.etfDifference"), prevDay, deltaYi)
        }
        if let latestDay = row.latestDay {
            return "\(row.name) (\(row.code)) · \(latestDay) · \(sharesText)"
        }
        return "\(row.name) (\(row.code))"
    }

    private func shortDay(_ day: String) -> String {
        day.count >= 10 ? String(day.dropFirst(5)) : day
    }
}
