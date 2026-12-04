import SwiftUI

struct AboutPane: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 84, height: 84)
            VStack(spacing: 4) {
                Text("TickBar").font(.system(size: 22, weight: .bold))
                Text(AppVersion.displayShort).foregroundColor(.secondary).font(.system(size: 12))
            }
            Text(L("about.tagline", comment: ""))
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
                .padding(.horizontal, 40)
            Button(action: { updater.checkForUpdates() }) {
                HStack(spacing: 6) {
                    if updater.isChecking {
                        ProgressView().controlSize(.small)
                        Text(L("update.checking", comment: ""))
                    } else {
                        Text(L("menu.checkForUpdates", comment: ""))
                    }
                }
            }
            .disabled(updater.isChecking)
            .padding(.top, 6)
            HStack(spacing: 16) {
                Link("Website", destination: URL(string: "https://stock.zvz.im/")!)
                Link("GitHub", destination: URL(string: "https://github.com/darluc/TickBar")!)
                Link(L("about.reportIssue", comment: ""), destination: URL(string: "https://github.com/darluc/TickBar/issues")!)
            }
            .font(.system(size: 11))
            Spacer()
            Text("© 2026 TickBar contributors · MIT")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 40)
    }
}
