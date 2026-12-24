import AppKit
import Combine
import Foundation

/// Where the ETF panel can be on screen. Polling runs only while one of them shows it.
enum ETFSurface: Hashable {
    case popover, pinned, analysis
}

/// Footer/header state. Kept apart from the chart data so a status flip never redraws charts.
struct ETFStatus: Equatable {
    var text = ""
    var warning = false
    var updated: Date?
    var refreshing = false
}

/// Holds the prepared display data. Only a refresh that changed something publishes here.
@MainActor
final class ETFBoard: ObservableObject {
    @Published fileprivate(set) var display = ETFDisplay()
}

@MainActor
final class ETFMonitor: ObservableObject {
    static let defaultBackgroundInterval: TimeInterval = 30 * 60

    private enum RefreshMode {
        case manual
        case foreground
        case background
    }

    @Published var selectedPage = UserDefaults.standard.bool(forKey: "etfPanelSelected") {
        didSet {
            UserDefaults.standard.set(selectedPage, forKey: "etfPanelSelected")
            reconcile()
        }
    }
    @Published private(set) var paused = false
    @Published private(set) var status = ETFStatus()
    let board = ETFBoard()

    private let history: ETFBasketHistoryService?
    private let clock: MarketClock
    private var lastCloseCheck: String?
    private let worker: ETFRefreshing
    private let marketStatus: () -> MarketStatus
    private let interval: TimeInterval
    private let backgroundInterval: TimeInterval
    private let now: () -> Date
    private var surfaces = Set<ETFSurface>()
    private var loop: Task<Void, Never>?
    private var backgroundLoop: Task<Void, Never>?
    private var backgroundSleepTask: Task<Void, Never>?
    private var baselineTask: Task<Void, Never>?
    private var baselineDay = ""
    private var baselineFailureDay = ""
    private var refreshing = false
    private var lastSuccess: Date?
    private var lastBackgroundAttempt: Date?
    private var sleeping = false
    private var offline = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var problems: [String] = []
    private var fallbackStatus = ""
    /// Grows while the provider keeps rate limiting, so the panel stops retrying every minute.
    private var backoff: TimeInterval = 0
    private var lastMCPRefreshAttempt: Date?

    init(worker: ETFRefreshing = ETFWorker(), clock: MarketClock = MarketClock(),
         history: ETFBasketHistoryService? = nil,
         interval: TimeInterval = 60,
         backgroundInterval: TimeInterval = ETFMonitor.defaultBackgroundInterval,
         now: @escaping () -> Date = Date.init,
         marketStatus: (() -> MarketStatus)? = nil) {
        self.worker = worker
        self.clock = clock
        self.history = history
        self.marketStatus = marketStatus ?? { clock.status(.a) }
        self.interval = interval
        self.backgroundInterval = backgroundInterval
        self.now = now
        history?.onImport = { [weak self] in
            _ = await self?.restoreClosedSession()
        }
    }

    deinit {
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        loop?.cancel()
        backgroundLoop?.cancel()
        backgroundSleepTask?.cancel()
        baselineTask?.cancel()
    }

    var isPolling: Bool { loop != nil }
    var isBackgroundPolling: Bool { backgroundLoop != nil }

    /// Delay before the next automatic refresh; tests use it to verify backoff.
    var pollDelay: TimeInterval { max(interval, backoff) }

    /// Delay before the next background refresh while A-share market is open.
    var backgroundPollDelay: TimeInterval { max(backgroundInterval, backoff) }

    /// Called by the popover and pinned-window controllers, mirroring `QuoteRefresher.setPopoverOpen`.
    func setVisible(_ surface: ETFSurface, _ visible: Bool) {
        if visible { surfaces.insert(surface) } else { surfaces.remove(surface) }
        if visible { publishStatus() }
        reconcile()
    }

    func setOffline(_ value: Bool) {
        let wasOffline = offline
        offline = value
        if wasOffline && !value && backgroundLoop != nil {
            wakeBackgroundLoop()
        }
    }

    func startBackgroundPolling() {
        registerWorkspaceObserversIfNeeded()
        guard backgroundLoop == nil else { return }
        backgroundLoop = Task { [weak self] in
            guard let self else { return }
            await self.runBackground()
        }
    }

    func stopBackgroundPolling() {
        backgroundLoop?.cancel()
        backgroundLoop = nil
        backgroundSleepTask?.cancel()
        backgroundSleepTask = nil
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    func togglePause() {
        paused.toggle()
        if paused {
            baselineTask?.cancel()
            baselineTask = nil
            baselineDay = ""
        }
        publishStatus()
        if !paused {
            if loop != nil {
                Task { await refresh(mode: .foreground) }
            } else if backgroundLoop != nil {
                wakeBackgroundLoop()
            }
        }
    }

    private func registerWorkspaceObserversIfNeeded() {
        guard workspaceObservers.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(nc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.sleeping = true
            }
        })
        workspaceObservers.append(nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.sleeping = false
                await self?.history?.syncWithCloudIfNeeded()
                self?.wakeBackgroundLoop()
            }
        })
    }

    private func wakeBackgroundLoop() {
        backgroundSleepTask?.cancel()
    }

    private var isPanelVisible: Bool {
        surfaces.contains(.analysis) || (selectedPage && !surfaces.isEmpty)
    }

    /// Polling exists only while the ETF page is on screen; hiding it cancels in-flight requests.
    private func reconcile() {
        if isPanelVisible {
            guard loop == nil else { return }
            backoff = 0
            loop = Task { await self.run() }
        } else {
            loop?.cancel()
            loop = nil
            baselineTask?.cancel()
            baselineTask = nil
            baselineDay = ""
        }
    }

    private func run() async {
        // A refresh cancelled by the previous hide may still be unwinding.
        while refreshing && !Task.isCancelled { try? await Task.sleep(nanoseconds: 50_000_000) }
        if !paused, lastSuccess.map({ now().timeIntervalSince($0) > 20 }) ?? true {
            await refresh(mode: .foreground)
        }
        if !paused { resumeBaselineIfNeeded() }
        while !Task.isCancelled {
            do { try await Task.sleep(nanoseconds: UInt64(pollDelay * 1_000_000_000)) } catch { return }
            if !paused && marketStatus() == .open { await refresh(mode: .foreground) }
            else {
                if !paused { resumeBaselineIfNeeded() }
                publishStatus()
            }
        }
    }

    private func runBackground() async {
        let idleCheck = min(30.0, max(backgroundInterval, 0.01))
        while !Task.isCancelled {
            if !paused, !sleeping, !offline, !refreshing, history?.preferences.isEnabled == true,
               let check = Self.closeCheck(at: now(), clock: clock), check != lastCloseCheck {
                lastCloseCheck = check
                await refresh(mode: .background)
            } else if shouldRunBackgroundRefreshNow() {
                lastBackgroundAttempt = now()
                await refresh(mode: .background)
                if Task.isCancelled { return }
            }

            let sleepSeconds = nextBackgroundSleep(idleCheck: idleCheck)
            let sleepTask = Task<Void, Never> {
                try? await Task.sleep(nanoseconds: UInt64(max(sleepSeconds, 0.01) * 1_000_000_000))
            }
            backgroundSleepTask = sleepTask
            await sleepTask.value
            backgroundSleepTask = nil
        }
    }

    private func lastBackgroundAnchor() -> Date? {
        [lastSuccess, lastBackgroundAttempt].compactMap { $0 }.max()
    }

    private func shouldRunBackgroundRefreshNow() -> Bool {
        guard !paused, !sleeping, !offline, !isPanelVisible, !refreshing else { return false }
        guard marketStatus() == .open else { return false }
        guard let anchor = lastBackgroundAnchor() else { return true }
        return now().timeIntervalSince(anchor) >= backgroundPollDelay
    }

    private func nextBackgroundSleep(idleCheck: TimeInterval) -> TimeInterval {
        guard !paused, !sleeping, !offline, !isPanelVisible, marketStatus() == .open else {
            return idleCheck
        }
        if refreshing {
            return min(1.0, idleCheck)
        }
        guard let anchor = lastBackgroundAnchor() else {
            return idleCheck
        }
        let elapsed = max(0, now().timeIntervalSince(anchor))
        return min(idleCheck, max(backgroundPollDelay - elapsed, 0.01))
    }

    static func closeCheck(at date: Date, clock: MarketClock) -> String? {
        let calendar = MarketClock.gregorianCalendar(for: Market.a.timeZone)
        let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        guard let checkpoint = [905, 915, 930].last(where: { minute >= $0 }),
              let morning = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: date),
              clock.status(.a, at: morning) == .open else { return nil }
        return "\(ETFTime.day(date))-\(checkpoint)"
    }

    private func closedDay() -> String? {
        guard history?.preferences.isEnabled == true, marketStatus() == .closed else { return nil }
        let calendar = MarketClock.gregorianCalendar(for: Market.a.timeZone)
        let date = now()
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: date),
                  let close = calendar.date(bySettingHour: 15, minute: 0, second: 0, of: day),
                  close <= date, clock.status(.a, at: close) == .open else { continue }
            return ETFTime.day(day)
        }
        return nil
    }

    private func restoreClosedSession() async -> Bool {
        guard let day = closedDay(), let archive = await history?.archiver.session(day: day), archive.hasPanel,
              !Task.isCancelled, day == closedDay() else { return false }
        let display = archive.toDisplay()
        let coverage = archive.coverageRatio
        if board.display.isEmpty || board.display.day < day ||
            (board.display.day == day && coverage >= (board.display.volumeBands?.coverage ?? 0)) {
            board.display = display
            problems = []
            fallbackStatus = ""
            publishStatus()
        }
        return coverage >= 0.99 && display.items.values.allSatisfy { $0.volumeBands != nil }
    }

    func refreshIfNeeded() async { await refresh(mode: .foreground) }
    func refresh() async { await refresh(mode: .manual) }

    private func refresh(mode: RefreshMode) async {
        guard !refreshing else { return }
        refreshing = true
        publishStatus()
        let closing = closedDay() != nil
        if closing && mode != .manual {
            await history?.syncWithCloudIfNeeded()
            let complete = await restoreClosedSession()
            if complete || Task.isCancelled || paused || offline || sleeping {
                refreshing = false
                publishStatus()
                if complete && !paused && !offline && !sleeping && !Task.isCancelled { resumeBaselineIfNeeded() }
                return
            }
        }
        let outcome = await worker.refresh(fullDetails: mode == .background || closing)
        refreshing = false
        // A cancelled run (panel closed mid-request) holds partial results; drop them.
        guard !Task.isCancelled else {
            publishStatus()
            return
        }
        // Repeated throttling or transport failures lengthen polling up to 10 minutes;
        // one healthy round (including a manual refresh) restores the normal interval.
        backoff = outcome.rateLimited ? min(max(backoff * 2, 60), 600) : 0
        let current = board.display
        let next = outcome.display
        // Keep the last complete session visible while a new day's basket is incomplete.
        let incompleteRollover = !current.isEmpty && next.day > current.day &&
            (next.quoteCount < ETFDescriptor.basket.count || next.minuteCount < ETFDescriptor.basket.count)
        let keepArchive = closing && !current.isEmpty && (next.day < current.day ||
            (next.day == current.day && (next.liveSlot < current.liveSlot ||
                (next.volumeBands?.coverage ?? 0) < (current.volumeBands?.coverage ?? 0))))
        if !keepArchive && !incompleteRollover && next != current { board.display = next }
        if outcome.reachedServer { lastSuccess = now() }
        problems = outcome.problems
        if incompleteRollover { problems.append(L("etf.error.rollover", comment: "新交易日数据不完整，保留上一交易日")) }
        if board.display.previous != nil { baselineFailureDay = "" }
        if !baselineFailureDay.isEmpty, baselineFailureDay == board.display.day, board.display.previous == nil {
            problems.append(L("etf.error.baseline", comment: "对比曲线暂不可用"))
        }
        fallbackStatus = outcome.fallbackQuotes || outcome.fallbackMinutes > 0
            ? String(format: L("etf.status.fallback"), outcome.fallbackMinutes) : ""
        publishStatus()
        let shouldStartBaseline: Bool
        switch mode {
        case .manual:
            shouldStartBaseline = true
        case .foreground:
            shouldStartBaseline = !paused && isPanelVisible
        case .background:
            shouldStartBaseline = !paused && isBackgroundPolling && (marketStatus() == .open || closing)
        }
        if !incompleteRollover, outcome.baselineMissing, shouldStartBaseline {
            resumeBaselineIfNeeded()
        }
    }

    private func resumeBaselineIfNeeded() {
        let display = board.display
        guard !display.isEmpty, display.previous == nil else { return }
        startBaseline(for: display.day)
    }

    private func startBaseline(for day: String) {
        if baselineTask != nil && baselineDay == day { return }
        baselineTask?.cancel()
        baselineDay = day
        baselineTask = Task { [weak self, worker] in
            let result = await worker.prepareBaseline(for: day)
            guard let self, !Task.isCancelled, self.baselineDay == day else { return }
            self.baselineTask = nil
            self.baselineDay = ""
            guard self.board.display.day == day else { return }
            if let result {
                var display = self.board.display
                display.applyBaseline(result)
                if display != self.board.display { self.board.display = display }
                self.baselineFailureDay = ""
                await self.history?.archiver.attachBaseline(result)
                self.problems.removeAll { $0 == L("etf.error.baseline", comment: "对比曲线暂不可用") }
            } else {
                // Only report missing curves once an attempt has actually failed; before
                // that the baseline is still loading, not unavailable.
                self.baselineFailureDay = day
                let message = L("etf.error.baseline", comment: "对比曲线暂不可用")
                if !self.problems.contains(message) { self.problems.append(message) }
            }
            self.publishStatus()
        }
    }

    private func publishStatus() {
        var next = ETFStatus(updated: lastSuccess, refreshing: refreshing)
        let display = board.display
        if paused {
            next.text = L("etf.status.paused", comment: "已暂停自动刷新")
        } else if refreshing {
            next.text = L("etf.status.loading", comment: "更新中…")
        } else if !problems.isEmpty {
            next.text = problems.joined(separator: "；")
            next.warning = true
        } else if display.isEmpty {
            next.text = L("etf.status.waiting", comment: "等待加载")
        } else if display.day != ETFTime.day(now()) {
            next.text = String(format: L("etf.status.lastSession", comment: "最近交易日 %@"), display.day)
        } else {
            switch marketStatus() {
            case .open: next.text = L("etf.status.live", comment: "实时 · 每分钟更新")
            case .lunchBreak: next.text = L("etf.status.lunch", comment: "午间休市")
            case .closed: next.text = L("etf.status.closed", comment: "已收盘")
            }
        }
        if !fallbackStatus.isEmpty { next.text += " · " + fallbackStatus }
        if next != status { status = next }
    }

    // MARK: - MCP

    var mcpPanelVisible: Bool { isPanelVisible }

    var mcpLastSuccessfulRefresh: Date? { lastSuccess }

    func mcpMarketStatus() -> String {
        switch marketStatus() {
        case .open: return "open"
        case .lunchBreak: return "lunchBreak"
        case .closed: return "closed"
        }
    }

    /// Refresh on demand for MCP when the panel is hidden but a client needs a first snapshot.
    func prepareForMCPSnapshot() async {
        if paused || refreshing { return }
        if mcpPanelVisible { return }
        let needsData = board.display.isEmpty
        let stale = lastSuccess.map { now().timeIntervalSince($0) > pollDelay } ?? true
        let duringSession = marketStatus() == .open
        guard needsData || (duringSession && stale) else { return }
        guard canAttemptMCPRefresh() else { return }
        lastMCPRefreshAttempt = now()
        await refresh()
    }

    private func canAttemptMCPRefresh() -> Bool {
        guard let last = lastMCPRefreshAttempt else { return true }
        return now().timeIntervalSince(last) >= pollDelay
    }
}

extension ETFOutcome {
    /// False only when every request failed, e.g. offline: the old data is simply kept.
    var reachedServer: Bool { !quotesFailed || failedMinutes < ETFDescriptor.basket.count }

    var problems: [String] {
        var list: [String] = []
        if quotesFailed { list.append(L("etf.error.quotes", comment: "行情获取失败，保留已有数据")) }
        if failedMinutes > 0 { list.append(String(format: L("etf.error.minutes", comment: "%d 只分时获取失败"), failedMinutes)) }
        if failedVolumeDetails > 0 {
            list.append(String(format: L("etf.error.volumeDetails"), failedVolumeDetails))
        }
        return list
    }
}
