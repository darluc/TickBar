import Foundation

@MainActor
final class ETFBasketHistoryService {
    let archiver: ETFBasketHistoryArchiver
    let cloudSync: ETFBasketHistoryCloudSync
    private let settingsRepo: SettingsRepository

    init(settingsRepo: SettingsRepository,
         archiver: ETFBasketHistoryArchiver,
         cloudSync: ETFBasketHistoryCloudSync) {
        self.settingsRepo = settingsRepo
        self.archiver = archiver
        self.cloudSync = cloudSync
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

    func pullFromCloudIfNeeded() async {
        guard preferences.cloudSyncEnabled else { return }
        await cloudSync.pullMissingDays()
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
            Task { await pullFromCloudIfNeeded() }
        }
    }

    func setRetentionDays(_ days: Int) throws {
        try settingsRepo.setEtfBasketHistoryRetentionDays(days)
    }

    func clearLocalHistory() async throws {
        try await archiver.deleteAllLocal()
    }

    func clearCloudHistory() throws {
        try cloudSync.deleteCloudArchive()
    }
}
