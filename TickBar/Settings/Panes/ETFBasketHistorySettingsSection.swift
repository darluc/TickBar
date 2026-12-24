import SwiftUI

struct ETFBasketHistorySettingsSection: View {
    private enum CloudBlockedReason {
        case none
        case notSignedIn
        case missingEntitlement
    }

    let container: DependencyContainer
    @State private var status = ""
    @State private var busy = false
    @State private var enabled = false
    @State private var cloudSync = false
    @State private var retention = 90
    @State private var cloudBlockedReason: CloudBlockedReason = .none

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
                    .disabled(cloudBlockedReason != .none)
                    .onChange(of: cloudSync) { on in
                        do { try container.etfBasketHistory.setCloudSync(on) }
                        catch { cloudSync = container.settingsRepo.etfBasketHistoryCloudSyncEnabled }
                    }
                Text(L("settings.etfBasketHistory.cloud.hint"))
                    .font(.caption)
                    .foregroundColor(.secondary)

                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
                HStack {
                    if cloudSync {
                        Button(L("settings.etfBasketHistory.sync")) {
                            perform { await container.etfBasketHistory.syncWithCloudIfNeeded() }
                        }
                        .disabled(cloudBlockedReason != .none)
                    }
                    Button(L("settings.etfBasketHistory.fetch")) {
                        perform { await container.etfMonitor.refresh() }
                    }
                    if busy { ProgressView().controlSize(.small) }
                }
                .disabled(busy)
                .task(id: cloudSync) { await updateStatus() }
                .onReceive(NotificationCenter.default.publisher(for: .tickbarETFBasketHistoryDidChange)) { _ in
                    Task { await updateStatus() }
                }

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
                    perform { try? await container.etfBasketHistory.clearLocalHistory() }
                }

                if cloudSync {
                    Button(L("settings.etfBasketHistory.clearCloud")) {
                        Task { try? await container.etfBasketHistory.clearCloudHistory() }
                    }
                }
            }

            if enabled && cloudBlockedReason == .notSignedIn {
                Text(L("icloud.watchlist.error.unavailable"))
                    .font(.caption)
                    .foregroundColor(.orange)
            } else if enabled && cloudBlockedReason == .missingEntitlement {
                Text(L("icloud.watchlist.error.missingEntitlement"))
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
        .onAppear {
            enabled = container.settingsRepo.etfBasketHistoryEnabled
            cloudSync = container.settingsRepo.etfBasketHistoryCloudSyncEnabled
            retention = container.settingsRepo.etfBasketHistoryRetentionDays
            refreshCloudBlockedReason()
        }
    }

    private func perform(_ action: @escaping () async -> Void) {
        busy = true
        Task {
            await action()
            await updateStatus()
            busy = false
        }
    }

    private func updateStatus() async {
        let history = container.etfBasketHistory
        var lines: [String] = []
        if let day = await history.availableDays().max(), let archive = await history.archiver.session(day: day) {
            lines.append(String(format: L("settings.etfBasketHistory.archive"), day, archive.coverageRatio * 100,
                                archive.finalizedAt.formatted(date: .abbreviated, time: .standard)))
        }
        if cloudSync, let check = await history.cloudSync.lastCheck {
            lines.append(String(format: L("settings.etfBasketHistory.check"), check.formatted(date: .abbreviated, time: .standard)))
            if await history.cloudSync.lastCheckFailed { lines.append(L("settings.etfBasketHistory.failed")) }
            if let imported = await history.cloudSync.lastImportedDay {
                lines.append(String(format: L("settings.etfBasketHistory.imported"), imported))
            }
        }
        status = lines.joined(separator: "\n")
    }

    private func refreshCloudBlockedReason() {
        if !WatchlistCloudSyncService.hasUbiquityKeyValueStoreEntitlement {
            cloudBlockedReason = .missingEntitlement
        } else if FileManager.default.ubiquityIdentityToken == nil {
            cloudBlockedReason = .notSignedIn
        } else {
            cloudBlockedReason = .none
        }
    }
}
