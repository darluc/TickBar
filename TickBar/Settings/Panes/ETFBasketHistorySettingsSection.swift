import SwiftUI

struct ETFBasketHistorySettingsSection: View {
    let container: DependencyContainer
    @State private var enabled = false
    @State private var cloudSync = false
    @State private var retention = 90
    @State private var iCloudBlocked = false

    var body: some View {
        Section(header: Text(L("settings.etfBasketHistory.section")).font(.headline)) {
            Toggle(L("settings.etfBasketHistory.enabled"), isOn: $enabled)
                .onChange(of: enabled) { on in
                    do {
                        try container.etfBasketHistory.setEnabled(on)
                        if !on { cloudSync = false }
                    } catch {
                        enabled = container.settingsRepo.etfBasketHistoryEnabled
                    }
                }
            Text(L("settings.etfBasketHistory.enabled.hint"))
                .font(.caption)
                .foregroundColor(.secondary)

            if enabled {
                Toggle(L("settings.etfBasketHistory.cloud"), isOn: $cloudSync)
                    .disabled(iCloudBlocked)
                    .onChange(of: cloudSync) { on in
                        do { try container.etfBasketHistory.setCloudSync(on) }
                        catch { cloudSync = container.settingsRepo.etfBasketHistoryCloudSyncEnabled }
                    }
                Text(L("settings.etfBasketHistory.cloud.hint"))
                    .font(.caption)
                    .foregroundColor(.secondary)

                Picker(L("settings.etfBasketHistory.retention"), selection: $retention) {
                    Text("30").tag(30)
                    Text("90").tag(90)
                    Text("180").tag(180)
                    Text("365").tag(365)
                }
                .onChange(of: retention) { days in
                    try? container.etfBasketHistory.setRetentionDays(days)
                }

                Button(L("settings.etfBasketHistory.clearLocal")) {
                    Task { try? await container.etfBasketHistory.clearLocalHistory() }
                }

                if cloudSync {
                    Button(L("settings.etfBasketHistory.clearCloud")) {
                        try? container.etfBasketHistory.clearCloudHistory()
                    }
                }
            }

            if iCloudBlocked && enabled {
                Text(L("icloud.watchlist.error.unavailable"))
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
        .onAppear {
            enabled = container.settingsRepo.etfBasketHistoryEnabled
            cloudSync = container.settingsRepo.etfBasketHistoryCloudSyncEnabled
            retention = container.settingsRepo.etfBasketHistoryRetentionDays
            iCloudBlocked = FileManager.default.ubiquityIdentityToken == nil
        }
    }
}
