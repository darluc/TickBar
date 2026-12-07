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
    @Published var selectedDay = ""
    @Published var pinnedSlot: Int?
    @Published var hoverSlot: Int?
    @Published var intradayMode: IntradayChartMode = .composition
    @Published var multiDayLimit = 30
    @Published var shareAlignment: ETFBasketMultiDayReport.ShareAlignment = .nextDay
    @Published var overlayDays: Set<String> = []
    @Published var includeBaselineInOverlay = true
    @Published var overlayMetric: ETFBasketMultiDayReport.OverlayMetric = .largeCumulative
    @Published var heatmapMetric: ETFBasketHeatmapReport.Metric = .largeAmount
    @Published var selectedCell: HeatmapSelection?
    @Published var hoverCell: HeatmapSelection?

    @Published private(set) var archives: [ETFBasketSessionArchive] = []
    @Published private(set) var sessions: [ETFBasketAnalysisSession] = []
    @Published private(set) var historyEnabled = false
    @Published private(set) var loadingArchives = false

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
        return ETFBasketAnalysisEngine.analyzeSingleDay(session: session)
    }

    var multiDayReport: ETFBasketMultiDayReport {
        ETFBasketAnalysisEngine.analyzeMultiDay(
            sessions: sessions,
            shareSnapshots: holdingsMonitor.snapshots,
            alignment: shareAlignment,
            overlayDays: overlayDays,
            overlayMetric: overlayMetric,
            limit: multiDayLimit
        )
    }

    var heatmapReport: ETFBasketHeatmapReport {
        ETFBasketAnalysisEngine.analyzeHeatmap(sessions: sessions, limit: 20)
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
            await container.etfMonitor.refresh()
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

    private func rebuildSessions(live: ETFDisplay) {
        let merged = ETFBasketAnalysisSession.mergeSessions(live: live, archives: archives)
        sessions = merged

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
