import SwiftUI

struct PerformanceReportSettings: View {
    @ObservedObject var preferences: InputExperiencePreferences
    @ObservedObject private var watchdog = PerformanceWatchdog.shared
    @State private var confirmingDeletion = false
    @State private var deletionMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(LocalizedStringKey("settings.performance_reports"), isOn: $preferences.performanceReportsEnabled)
                .disabled(watchdog.isDeleting)
            Text(LocalizedStringKey("settings.performance_reports.help"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(LocalizedStringKey("settings.performance_reports.delete")) {
                    deletionMessage = nil
                    confirmingDeletion = true
                }
                .disabled(!watchdog.hasInstallID || watchdog.isDeleting)
                if watchdog.isDeleting {
                    ProgressView().controlSize(.small)
                } else if let deletionMessage {
                    Text(LocalizedStringKey(deletionMessage)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: preferences.performanceReportsEnabled) { _, enabled in
            if enabled { deletionMessage = nil }
        }
        .alert(LocalizedStringKey("settings.performance_reports.delete"), isPresented: $confirmingDeletion) {
            Button(LocalizedStringKey("settings.performance_reports.delete"), role: .destructive, action: deleteReports)
            Button(LocalizedStringKey("cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedStringKey("settings.performance_reports.delete.help"))
        }
    }

    private func deleteReports() {
        Task {
            do {
                try await watchdog.deleteReports()
                deletionMessage = "settings.performance_reports.delete.success"
            } catch {
                deletionMessage = "settings.performance_reports.delete.failure"
            }
        }
    }
}
