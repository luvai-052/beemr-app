import SwiftUI

/// Beemr › Settings (⌘,). One short tab, nothing else.
struct SettingsView: View {
    var body: some View {
        TabView {
            CardSettingsView()
                .tabItem { Label("Cards", systemImage: "sdcard") }
        }
        .frame(width: 520)
        .tint(Theme.accent)
    }
}

private struct CardSettingsView: View {
    @Bindable private var s = OffloadSettings.shared

    var body: some View {
        Form {
            Section {
                Toggle("Offer to copy when a camera card is plugged in", isOn: $s.offerOnInsert)
                Toggle("Leave out camera proxy files", isOn: $s.skipProxies)
            }
            Section("Copy to") {
                folderRow("Videos", s.videosFolder) { s.videosFolder = $0 }
                folderRow("Photos", s.photosFolder) { s.photosFolder = $0 }
            }
            Section("Backup") {
                Toggle("Also copy every card to a backup drive", isOn: $s.backupOn)
                folderRow("Backup", s.backupFolder) { s.backupFolder = $0 }
            }
        }
        .formStyle(.grouped)
        .frame(height: 400)
    }

    private func folderRow(_ label: String, _ url: URL?, set: @escaping (URL) -> Void) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(url?.lastPathComponent ?? "Not chosen")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Button("Choose…") { if let u = OffloadView.pickFolder("Where should \(label.lowercased()) go?") { set(u) } }
        }
    }
}
