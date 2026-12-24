import Foundation

extension Notification.Name {
    static let tickbarETFBasketHistoryDidChange = Notification.Name("tickbar.etfBasketHistoryDidChange")
}

@MainActor
final class ETFBasketHistoryService {
    let archiver: ETFBasketHistoryArchiver
    let cloudSync: ETFBasketHistoryCloudSync
    private let settingsRepo: SettingsRepository
    var onImport: (() async -> Void)?
    private var externalObserver: NSObjectProtocol?

    init(settingsRepo: SettingsRepository,
         archiver: ETFBasketHistoryArchiver,
         cloudSync: ETFBasketHistoryCloudSync) {
        self.settingsRepo = settingsRepo
        self.archiver = archiver
        self.cloudSync = cloudSync
    }

    deinit {
        if let externalObserver {
            NotificationCenter.default.removeObserver(externalObserver)
        }
    }

    static func make(settingsRepo: SettingsRepository) -> ETFBasketHistoryService {
        let prefs = { ETFBasketHistoryPreferences(settingsRepo: settingsRepo) }
        let store = ETFBasketHistoryStore()
        let cloud = ETFBasketHistoryCloudSync(store: store, preferences: prefs)
        let archiver = ETFBasketHistoryArchiver(store: store, cloudSync: cloud, preferences: prefs)
        return ETFBasketHistoryService(settingsRepo: settingsRepo, archiver: archiver, cloudSync: cloud)
    }

    var preferences: ETFBasketHistoryPreferences {
        ETFBasketHistoryPreferences(settingsRepo: settingsRepo)
    }

    func availableDays() async -> [String] {
        await archiver.availableDays()
    }

    func loadDisplay(day: String) async -> ETFDisplay? {
        await archiver.loadHistoricalDisplay(day: day)
    }

    func loadAllArchives() async -> [ETFBasketSessionArchive] {
        await archiver.loadAllArchives()
    }

    func startCloudObservation() {
        stopCloudObservation()
        externalObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.syncWithCloudIfNeeded()
            }
        }
    }

    func stopCloudObservation() {
        if let externalObserver {
            NotificationCenter.default.removeObserver(externalObserver)
            self.externalObserver = nil
        }
    }

    func syncWithCloudIfNeeded() async {
        guard preferences.cloudSyncEnabled else { return }
        let changed = await cloudSync.syncNow()
        if changed {
            await onImport?()
            NotificationCenter.default.post(name: .tickbarETFBasketHistoryDidChange, object: nil)
        }
    }

    func setEnabled(_ on: Bool) throws {
        try settingsRepo.setEtfBasketHistoryEnabled(on)
        if !on {
            try settingsRepo.setEtfBasketHistoryCloudSyncEnabled(false)
        }
    }

    func setCloudSync(_ on: Bool) throws {
        guard preferences.isEnabled else {
            try settingsRepo.setEtfBasketHistoryCloudSyncEnabled(false)
            return
        }
        try settingsRepo.setEtfBasketHistoryCloudSyncEnabled(on)
        if on {
            Task { await syncWithCloudIfNeeded() }
        }
    }

    func setRetentionDays(_ days: Int) throws {
        try settingsRepo.setEtfBasketHistoryRetentionDays(days)
    }

    func clearLocalHistory() async throws {
        try await archiver.deleteAllLocal()
    }

    func clearCloudHistory() async throws {
        try await cloudSync.clearCloudArchive()
    }
}
