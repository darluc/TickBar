import Foundation
import GRDB
import os

private struct SettingRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "appSetting"
    var key: String
    var value: String
}

private final class SettingsCacheBox {
    let epochCell: SQLitePathEpoch.Cell
    let state = OSAllocatedUnfairLock<(entries: [String: String]?, epoch: UInt64)>(initialState: (nil, 0))

    init(epochCell: SQLitePathEpoch.Cell) {
        self.epochCell = epochCell
    }
}

/// Canonical DB path epoch tracker so out-of-band DB mutations (e.g. LegacyDataMigration)
/// invalidate in-memory repository caches on open DatabasePools.
enum SQLitePathEpoch {
    final class Cell: @unchecked Sendable {
        private let raw = OSAllocatedUnfairLock<UInt64>(initialState: 0)

        var current: UInt64 {
            raw.withLock { $0 }
        }

        @discardableResult
        func bump() -> UInt64 {
            raw.withLock { val in
                val &+= 1
                return val
            }
        }
    }

    private static let lock = NSLock()
    private static var cells: [String: Cell] = [:]
    private static var canonicalPaths: [String: String] = [:]

    static func cell(for path: String) -> Cell {
        lock.lock()
        let key: String
        if let existing = canonicalPaths[path] {
            key = existing
        } else {
            let resolved = URL(fileURLWithPath: path).standardizedFileURL.path
            canonicalPaths[path] = resolved
            key = resolved
        }
        if let existingCell = cells[key] {
            lock.unlock()
            return existingCell
        }
        let created = Cell()
        cells[key] = created
        lock.unlock()
        return created
    }

    static func current(for path: String) -> UInt64 {
        cell(for: path).current
    }

    @discardableResult
    static func bump(path: String) -> UInt64 {
        cell(for: path).bump()
    }
}

/// 简易 key-value 设置 + 类型化访问器。
struct SettingsRepository {
    let dbPool: DatabasePool
    private let box: SettingsCacheBox

    private static let cacheLock = NSLock()
    private static let cacheTable = NSMapTable<DatabasePool, SettingsCacheBox>.weakToStrongObjects()

    init(dbPool: DatabasePool) {
        self.dbPool = dbPool
        self.box = Self.sharedBox(for: dbPool)
    }

    private static func sharedBox(for dbPool: DatabasePool) -> SettingsCacheBox {
        cacheLock.lock()
        if let existing = cacheTable.object(forKey: dbPool) {
            cacheLock.unlock()
            return existing
        }
        let created = SettingsCacheBox(epochCell: SQLitePathEpoch.cell(for: dbPool.path))
        cacheTable.setObject(created, forKey: dbPool)
        cacheLock.unlock()
        return created
    }

    private func loadAllCached() throws -> [String: String] {
        let currentEpoch = box.epochCell.current
        if let hit = box.state.withLock({ state -> [String: String]? in
            guard let cached = state.entries, state.epoch == currentEpoch else { return nil }
            return cached
        }) {
            return hit
        }

        let loaded = try dbPool.read { db in
            try SettingRecord.fetchAll(db).reduce(into: [String: String]()) { acc, r in
                acc[r.key] = r.value
            }
        }
        let postEpoch = box.epochCell.current
        return box.state.withLock { state in
            if state.entries == nil || state.epoch != postEpoch {
                state.entries = loaded
                state.epoch = postEpoch
            }
            return state.entries ?? loaded
        }
    }

    func string(_ key: String) -> String? {
        let currentEpoch = box.epochCell.current
        let hit: (found: Bool, value: String?) = box.state.withLock { state in
            guard let cached = state.entries, state.epoch == currentEpoch else {
                return (false, nil)
            }
            return (true, cached[key])
        }
        if hit.found {
            return hit.value
        }

        return (try? loadAllCached())?[key]
    }

    func set(_ key: String, _ value: String) throws {
        try dbPool.write { db in
            try SettingRecord(key: key, value: value).save(db)
        }
        let nextEpoch = box.epochCell.bump()
        box.state.withLock { state in
            if state.entries != nil {
                state.entries?[key] = value
                state.epoch = nextEpoch
            }
        }
    }

    /// 导出/备份用:返回所有 key-value。
    func allEntries() throws -> [String: String] {
        try loadAllCached()
    }

    /// 批量写入(导入用)。
    func replaceAll(_ entries: [String: String]) throws {
        try dbPool.write { db in
            try db.execute(sql: "DELETE FROM appSetting")
            for (k, v) in entries {
                try SettingRecord(key: k, value: v).insert(db)
            }
        }
        let nextEpoch = box.epochCell.bump()
        box.state.withLock { state in
            state.entries = entries
            state.epoch = nextEpoch
        }
    }

    // MARK: 类型化访问器

    enum Keys {
        static let baseCurrency = "base_currency"
        static let colorScheme = "color_scheme"   // east / west / mono
        static let tickerSpeed = "ticker_speed"   // slow / medium / fast
        static let language = "language"          // auto / zh-Hans / en
        static let tickerTemplate = "ticker_template"
        static let pauseOnHover = "pause_on_hover"
        static let pauseWhenClosed = "pause_when_closed"
        static let maxTickerItems = "max_ticker_items"
        static let globalHotkeyEnabled = "global_hotkey_enabled"
        static let tickerShowTotalAssets = "ticker_show_total_assets"
        static let tickerShowTodayPnL = "ticker_show_today_pnl"
        static let tickerShowAllTimePnL = "ticker_show_alltime_pnl"
        static let tickerShowAppIcon = "ticker_show_app_icon"
        static let tickerShowQuoteCode = "ticker_show_quote_code"
        static let tickerShowQuoteName = "ticker_show_quote_name"
        static let tickerMenuBarWidth = "ticker_menu_bar_width"
        static let tickerScrollMenuBarWidth = "ticker_scroll_menu_bar_width"
        static let tickerCarouselMenuBarWidth = "ticker_carousel_menu_bar_width"
        static let tickerCompactMenuBarWidth = "ticker_compact_menu_bar_width"
        static let tickerScrollAutoWidth = "ticker_scroll_auto_width"
        static let tickerCarouselAutoWidth = "ticker_carousel_auto_width"
        static let tickerCompactAutoWidth = "ticker_compact_auto_width"
        static let hideOnScreenShare = "hide_on_screen_share"
        static let privacyManualHide = "privacy_manual_hide"
        static let tickerIndexIDs = "ticker_index_ids"
        static let fxRefreshInterval = "fx_refresh_interval"   // seconds; 0 = off
        static let quoteRefreshInterval = "quote_refresh_interval"  // seconds during open hours
        static let marketOverrideA = "market_override_a"
        static let marketOverrideHK = "market_override_hk"
        static let marketOverrideUS = "market_override_us"
        static let marketOverrideKR = "market_override_kr"
        static let marketOverrideCrypto = "market_override_crypto"
        static let pauseRefreshWhenClosed = "pause_refresh_when_closed"
        static let tickerDisplayMode = "ticker_display_mode"
        static let tickerMinimalMetric = "ticker_minimal_metric"
        static let tickerCarouselDwell = "ticker_carousel_dwell"
        static let tickerShowDirectionArrow = "ticker_show_direction_arrow"
        static let holdingPopoverMetric = "holding_popover_metric"
        static let proxyMode = "proxy_mode"            // off / system / manual
        static let proxyHost = "proxy_host"
        static let proxyPort = "proxy_port"
        static let mcpEnabled = "mcp_enabled"
        static let iCloudWatchlistSync = "icloud_watchlist_sync"
        static let etfBasketHistoryEnabled = "etf_basket_history_enabled"
        static let etfBasketHistoryCloudSync = "etf_basket_history_cloud_sync"
        static let etfBasketHistoryRetentionDays = "etf_basket_history_retention_days"

        /// 拼出市场对应的 override key,避免外部各自拼字符串
        static func marketOverride(_ market: Market) -> String {
            switch market {
            case .a:  return marketOverrideA
            case .hk: return marketOverrideHK
            case .us: return marketOverrideUS
            case .kr: return marketOverrideKR
            case .crypto: return marketOverrideCrypto
            }
        }
    }

    var mcpEnabled: Bool {
        string(Keys.mcpEnabled) == "1"
    }

    func setMCPEnabled(_ enabled: Bool) throws {
        try set(Keys.mcpEnabled, enabled ? "1" : "0")
    }

    var iCloudWatchlistSyncEnabled: Bool {
        string(Keys.iCloudWatchlistSync) == "1"
    }

    func setICloudWatchlistSyncEnabled(_ enabled: Bool) throws {
        try set(Keys.iCloudWatchlistSync, enabled ? "1" : "0")
    }

    var etfBasketHistoryEnabled: Bool {
        string(Keys.etfBasketHistoryEnabled) == "1"
    }

    func setEtfBasketHistoryEnabled(_ enabled: Bool) throws {
        try set(Keys.etfBasketHistoryEnabled, enabled ? "1" : "0")
    }

    var etfBasketHistoryCloudSyncEnabled: Bool {
        string(Keys.etfBasketHistoryCloudSync) == "1"
    }

    func setEtfBasketHistoryCloudSyncEnabled(_ enabled: Bool) throws {
        try set(Keys.etfBasketHistoryCloudSync, enabled ? "1" : "0")
    }

    var etfBasketHistoryRetentionDays: Int {
        if let s = string(Keys.etfBasketHistoryRetentionDays), let v = Int(s), (30...365).contains(v) { return v }
        return 90
    }

    func setEtfBasketHistoryRetentionDays(_ days: Int) throws {
        try set(Keys.etfBasketHistoryRetentionDays, "\(min(365, max(30, days)))")
    }

    /// FX 自动刷新间隔(秒)。0 = 关闭自动刷新。
    var fxRefreshInterval: Int {
        if let s = string(Keys.fxRefreshInterval), let v = Int(s), v >= 0 { return v }
        return 300
    }

    func setFXRefreshInterval(_ seconds: Int) throws {
        try set(Keys.fxRefreshInterval, "\(max(0, seconds))")
    }

    /// 开盘期间行情刷新间隔(秒)。popover 打开时无视此值固定 3s。
    var quoteRefreshInterval: Int {
        if let s = string(Keys.quoteRefreshInterval), let v = Int(s), v >= 3 { return v }
        return 5
    }

    func setQuoteRefreshInterval(_ seconds: Int) throws {
        try set(Keys.quoteRefreshInterval, "\(max(3, seconds))")
    }

    /// 代理模式。默认 system(跟随 macOS 系统代理)。
    var proxyMode: NetworkConfig.ProxyMode {
        if let s = string(Keys.proxyMode), let m = NetworkConfig.ProxyMode(rawValue: s) { return m }
        return .system
    }

    func setProxyMode(_ mode: NetworkConfig.ProxyMode) throws {
        try set(Keys.proxyMode, mode.rawValue)
    }

    var proxyHost: String { string(Keys.proxyHost) ?? "" }
    func setProxyHost(_ host: String) throws { try set(Keys.proxyHost, host) }

    var proxyPort: Int { Int(string(Keys.proxyPort) ?? "") ?? 7890 }
    func setProxyPort(_ port: Int) throws { try set(Keys.proxyPort, "\(max(1, port))") }

    /// 三个市场都休市时是否完全暂停自动刷新。默认 true(开)。
    var pauseRefreshWhenClosed: Bool {
        // 缺省 / 非法值都视为 true(默认开)
        let v = string(Keys.pauseRefreshWhenClosed)
        return v != "0"
    }

    func setPauseRefreshWhenClosed(_ enabled: Bool) throws {
        try set(Keys.pauseRefreshWhenClosed, enabled ? "1" : "0")
    }

    var baseCurrency: Currency {
        get {
            if let s = string(Keys.baseCurrency), let c = Currency(rawValue: s) { return c }
            return Currency(rawValue: Locale.current.currency?.identifier ?? "CNY") ?? .cny
        }
    }

    func setBaseCurrency(_ c: Currency) throws {
        try set(Keys.baseCurrency, c.rawValue)
    }

    var colorScheme: TickerColorScheme {
        if let s = string(Keys.colorScheme), let v = TickerColorScheme(rawValue: s) { return v }
        return .east
    }

    func setColorScheme(_ v: TickerColorScheme) throws {
        try set(Keys.colorScheme, v.rawValue)
    }
}

enum TickerColorScheme: String, Codable, CaseIterable {
    case east   // 涨红 跌绿
    case west   // 涨绿 跌红
    case mono   // 黑白
}

enum HoldingPopoverMetric: String, CaseIterable, Identifiable, Codable {
    case allTime = "all_time"
    case today = "today"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .allTime: return L("summary.allTime", comment: "")
        case .today: return L("summary.today", comment: "")
        }
    }
}
