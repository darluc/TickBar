import Foundation

/// Reads basket-history toggles; defaults keep the feature off.
struct ETFBasketHistoryPreferences: Sendable {
    let settingsRepo: SettingsRepository

    init(settingsRepo: SettingsRepository) {
        self.settingsRepo = settingsRepo
    }

    var isEnabled: Bool {
        settingsRepo.etfBasketHistoryEnabled
    }

    var cloudSyncEnabled: Bool {
        isEnabled && settingsRepo.etfBasketHistoryCloudSyncEnabled
    }

    var retentionDays: Int {
        settingsRepo.etfBasketHistoryRetentionDays
    }

    func canUseCloud(accountAvailable: Bool, keyValueEntitlement: Bool) -> Bool {
        cloudSyncEnabled && accountAvailable && keyValueEntitlement
    }
}
