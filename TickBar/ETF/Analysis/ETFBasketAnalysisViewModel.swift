import AppKit
import Combine
import SwiftUI

@MainActor
final class ETFBasketAnalysisViewModel: ObservableObject {
    enum AnalysisTab: String, CaseIterable, Identifiable {
        case microscope
        case multiDay
        case heatmap
        var id: String { rawValue }
    }

    enum IntradayChartMode: String, CaseIterable, Identifiable {
        case composition
        case directional
        var id: String { rawValue }
    }

    struct HeatmapSelection: Equatable {
        let day: String
        let bucket: Int
    }

    let container: DependencyContainer
    let holdingsMonitor: HoldingsMonitor

    @Published var selectedTab: AnalysisTab = .microscope
    @Published var selectedDay = "" {
        didSet {
            if oldValue != selectedDay { cachedSingleDayReport = nil }
        }
    }
    @Published var pinnedSlot: Int?
    @Published var hoverSlot: Int?
    @Published var intradayMode: IntradayChartMode = .composition
    @Published var multiDayLimit = 30 {
        didSet {
            if oldValue != multiDayLimit { cachedMultiDayReport = nil }
        }
    }
    @Published var shareAlignment: ETFBasketMultiDayReport.ShareAlignment = .nextDay {
        didSet {
            if oldValue != shareAlignment { cachedMultiDayReport = nil }
        }
    }
    @Published var overlayDays: Set<String> = [] {
        didSet {
            if oldValue != overlayDays { cachedMultiDayReport = nil }
        }
    }
    @Published var includeBaselineInOverlay = true
    @Published var overlayMetric: ETFBasketMultiDayReport.OverlayMetric = .largeCumulative {
        didSet {
            if oldValue != overlayMetric { cachedMultiDayReport = nil }
        }
    }
    @Published var heatmapMetric: ETFBasketHeatmapReport.Metric = .largeAmount
    @Published var selectedCell: HeatmapSelection?
    @Published var hoverCell: HeatmapSelection?

    @Published private(set) var archives: [ETFBasketSessionArchive] = []
    @Published private(set) var sessions: [ETFBasketAnalysisSession] = []
    @Published private(set) var historyEnabled = false
    @Published private(set) var loadingArchives = false

    private var sessionsRevision: UInt64 = 0
    private var snapshotsRevision: UInt64 = 0
    private var cachedSingleDayReport: (sessionsRev: UInt64, day: String, report: ETFBasketSingleDayReport)?
    private var cachedMultiDayReport: (
        sessionsRev: UInt64,
        snapshotsRev: UInt64,
        alignment: ETFBasketMultiDayReport.ShareAlignment,
        overlayDays: Set<String>,
        overlayMetric: ETFBasketMultiDayReport.OverlayMetric,
        limit: Int,
        report: ETFBasketMultiDayReport
    )?
    private var cachedHeatmapReport: (sessionsRev: UInt64, report: ETFBasketHeatmapReport)?

    private var cancellables = Set<AnyCancellable>()
    private var historyObserver: NSObjectProtocol?

    init(container: DependencyContainer, initialDay: String? = nil) {
        self.container = container
        self.holdingsMonitor = HoldingsMonitor()
        self.historyEnabled = container.etfBasketHistory.preferences.isEnabled
        if let initialDay, !initialDay.isEmpty {
            self.selectedDay = initialDay
        }

        container.etfMonitor.board.$display
            .receive(on: RunLoop.main)
            .sink { [weak self] display in
                self?.rebuildSessions(live: display)
            }
            .store(in: &cancellables)

        holdingsMonitor.$snapshots
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.snapshotsRevision &+= 1
                self?.cachedMultiDayReport = nil
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        historyObserver = NotificationCenter.default.addObserver(
            forName: .tickbarETFBasketHistoryDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.reloadArchives()
            }
        }

        rebuildSessions(live: container.etfMonitor.board.display)
    }

    deinit {
        if let historyObserver {
            NotificationCenter.default.removeObserver(historyObserver)
        }
    }

    var activeSession: ETFBasketAnalysisSession? {
        if let match = sessions.first(where: { $0.day == selectedDay }) {
            return match
        }
        return sessions.first
    }

    var activeSlot: Int? {
        hoverSlot ?? pinnedSlot
    }

    var singleDayReport: ETFBasketSingleDayReport? {
        guard let session = activeSession else { return nil }
        if let cached = cachedSingleDayReport,
           cached.sessionsRev == sessionsRevision,
           cached.day == session.day {
            return cached.report
        }
        let report = ETFBasketAnalysisEngine.analyzeSingleDay(session: session)
        cachedSingleDayReport = (sessionsRevision, session.day, report)
        return report
    }

    var multiDayReport: ETFBasketMultiDayReport {
        let snapshots = holdingsMonitor.snapshots
        if let cached = cachedMultiDayReport,
           cached.sessionsRev == sessionsRevision,
           cached.snapshotsRev == snapshotsRevision,
           cached.alignment == shareAlignment,
           cached.overlayDays == overlayDays,
           cached.overlayMetric == overlayMetric,
           cached.limit == multiDayLimit {
            return cached.report
        }
        let report = ETFBasketAnalysisEngine.analyzeMultiDay(
            sessions: sessions,
            shareSnapshots: snapshots,
            alignment: shareAlignment,
            overlayDays: overlayDays,
            overlayMetric: overlayMetric,
            limit: multiDayLimit
        )
        cachedMultiDayReport = (sessionsRevision, snapshotsRevision, shareAlignment, overlayDays, overlayMetric, multiDayLimit, report)
        return report
    }

    var heatmapReport: ETFBasketHeatmapReport {
        if let cached = cachedHeatmapReport, cached.sessionsRev == sessionsRevision {
            return cached.report
        }
        let report = ETFBasketAnalysisEngine.analyzeHeatmap(sessions: sessions, limit: 20)
        cachedHeatmapReport = (sessionsRevision, report)
        return report
    }

    func setHoverSlot(_ slot: Int?) {
        if hoverSlot != slot { hoverSlot = slot }
    }

    func setHoverCell(_ cell: HeatmapSelection?) {
        if hoverCell != cell { hoverCell = cell }
    }

    var isRefreshing: Bool {
        container.etfMonitor.status.refreshing || holdingsMonitor.loading || loadingArchives
    }

    func start() async {
        historyEnabled = container.etfBasketHistory.preferences.isEnabled
        await reloadArchives()
        await holdingsMonitor.load()
        if container.etfBasketHistory.preferences.cloudSyncEnabled {
            await container.etfBasketHistory.syncWithCloudIfNeeded()
            await reloadArchives()
        }
        if container.etfMonitor.board.display.isEmpty {
            await container.etfMonitor.refreshIfNeeded()
        }
    }

    func refreshAll() async {
        historyEnabled = container.etfBasketHistory.preferences.isEnabled
        await container.etfMonitor.refresh()
        if container.etfBasketHistory.preferences.cloudSyncEnabled {
            await container.etfBasketHistory.syncWithCloudIfNeeded()
        }
        await reloadArchives()
        await holdingsMonitor.refresh()
    }

    func reloadArchives() async {
        loadingArchives = true
        let loaded = await container.etfBasketHistory.loadAllArchives()
        loadingArchives = false
        archives = loaded
        historyEnabled = container.etfBasketHistory.preferences.isEnabled
        rebuildSessions(live: container.etfMonitor.board.display)
    }

    func enableHistoryArchiving() {
        try? container.etfBasketHistory.setEnabled(true)
        historyEnabled = container.etfBasketHistory.preferences.isEnabled
    }

    func applyInitialDay(_ day: String?) {
        guard let day, !day.isEmpty else { return }
        if sessions.contains(where: { $0.day == day }) {
            selectedDay = day
            pinnedSlot = nil
            selectedTab = .microscope
        }
    }

    func toggleOverlayDay(_ day: String) {
        if overlayDays.contains(day) {
            if overlayDays.count > 1 {
                overlayDays.remove(day)
            }
        } else if overlayDays.count < 4 {
            overlayDays.insert(day)
        } else if let first = overlayDays.sorted().first {
            overlayDays.remove(first)
            overlayDays.insert(day)
        }
    }

    func jumpToMicroscope(day: String, slot: Int? = nil) {
        selectedDay = day
        pinnedSlot = slot
        hoverSlot = nil
        selectedTab = .microscope
    }

    func setSessionsForTesting(_ testSessions: [ETFBasketAnalysisSession]) {
        sessions = testSessions
        sessionsRevision &+= 1
        cachedSingleDayReport = nil
        cachedMultiDayReport = nil
        cachedHeatmapReport = nil
        if selectedDay.isEmpty || !testSessions.contains(where: { $0.day == selectedDay }) {
            selectedDay = testSessions.first?.day ?? ""
            pinnedSlot = nil
        }
        let validDays = Set(testSessions.map(\.day))
        overlayDays = overlayDays.intersection(validDays)
        if overlayDays.isEmpty {
            overlayDays = Set(testSessions.prefix(3).map(\.day))
        }
    }

    private func rebuildSessions(live: ETFDisplay) {
        let merged = ETFBasketAnalysisSession.mergeSessions(live: live, archives: archives)
        if sessions != merged {
            sessions = merged
            sessionsRevision &+= 1
            cachedSingleDayReport = nil
            cachedMultiDayReport = nil
            cachedHeatmapReport = nil
        }

        if selectedDay.isEmpty || !merged.contains(where: { $0.day == selectedDay }) {
            selectedDay = merged.first?.day ?? ""
            pinnedSlot = nil
        }

        let validDays = Set(merged.map(\.day))
        overlayDays = overlayDays.intersection(validDays)
        if overlayDays.isEmpty {
            overlayDays = Set(merged.prefix(3).map(\.day))
        }
    }
}

/// Manages the standalone ETF Basket Behavioral Analysis window.
@MainActor
final class ETFBasketAnalysisWindowController: NSObject, NSWindowDelegate {
    static let shared = ETFBasketAnalysisWindowController()

    private var window: NSWindow?
    private var viewModel: ETFBasketAnalysisViewModel?
    private weak var etfMonitor: ETFMonitor?
    private let defaultSize = NSSize(width: 920, height: 700)

    func show(container: DependencyContainer, initialDay: String? = nil) {
        if let window, let viewModel {
            viewModel.applyInitialDay(initialDay)
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
            container.etfMonitor.setVisible(.analysis, true)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let vm = ETFBasketAnalysisViewModel(container: container, initialDay: initialDay)
        let root = ETFBasketAnalysisPanel(vm: vm)
            .environmentObject(container.etfMonitor)
            .environmentObject(container.tickerPrefs)
            .environment(\.container, container)

        let hosting = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: hosting)
        window.title = L("etf.analysis.title")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.setContentSize(defaultSize)
        window.minSize = NSSize(width: 760, height: 560)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        self.window = window
        self.viewModel = vm
        self.etfMonitor = container.etfMonitor

        window.makeKeyAndOrderFront(nil)
        container.etfMonitor.setVisible(.analysis, true)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        etfMonitor?.setVisible(.analysis, false)
        window = nil
        viewModel = nil
        etfMonitor = nil
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        etfMonitor?.setVisible(
            .analysis,
            window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        )
    }

    func windowDidMiniaturize(_ notification: Notification) {
        etfMonitor?.setVisible(.analysis, false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        etfMonitor?.setVisible(.analysis, true)
    }
}
