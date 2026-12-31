import SwiftUI

struct InstallationSwitch: View {
    @Binding var enabled: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $enabled) {
                Label("usage.title", systemImage: "chart.bar")
                    .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch)
            Text("usage.description").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct InstallationSettings: View {
    @ObservedObject private var stats = InstallationStats.shared
    @State private var confirm = false

    var body: some View {
        Section {
            InstallationSwitch(enabled: Binding(get: { stats.choice == true }, set: stats.set))
                .disabled(stats.deleting || stats.retiring)
            HStack {
                Button("usage.delete", role: .destructive) { confirm = true }
                    .disabled(stats.deleting || !stats.canDelete)
                if stats.deleting { ProgressView().controlSize(.small) }
                else if stats.failed { Text("usage.retry").font(.caption) }
            }
        }
        .alert("usage.delete", isPresented: $confirm) {
            Button("usage.delete", role: .destructive) { Task { await stats.delete() } }
            Button("cancel", role: .cancel) {}
        } message: { Text("usage.eraseHint") }
    }
}

struct InstallationUpgradeSheet: View {
    @State private var usageEnabled = true
    @ObservedObject private var stats = InstallationStats.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if stats.choice == nil { InstallationSwitch(enabled: $usageEnabled) }
            HStack {
                Button("usage.decline") { finish(false) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("usage.confirm") { finish(true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(26).frame(width: 450)
    }

    private func finish(_ confirm: Bool) {
        if stats.choice == nil { stats.set(confirm && usageEnabled) }
        dismiss()
    }
}
