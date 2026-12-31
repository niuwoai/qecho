import SwiftUI

struct ReviewSwitch: View {
    @Binding var enabled: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $enabled) {
                Label("voiceShare.title", systemImage: "waveform.badge.magnifyingglass")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            Text("voiceShare.disclosure")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ReviewUpgradeSheet: View {
    @ObservedObject var sharing: ReviewSharing
    @State private var enabled = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ReviewSwitch(enabled: $enabled)
            HStack {
                Button("voiceShare.decline") { finish(false) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(enabled ? "voiceShare.accept" : "voiceShare.skip") { finish(enabled) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(26).frame(width: 450)
    }

    private func finish(_ decision: Bool) {
        if sharing.choice == nil { sharing.set(decision) }
        dismiss()
    }
}

struct ReviewSharingSection: View {
    @ObservedObject private var sharing = ReviewSharing.shared
    @State private var showingHistory = false
    var body: some View {
        Section {
            ReviewSwitch(enabled: Binding(get: { sharing.choice == true }, set: sharing.set))
            Button("voiceShare.history") { showingHistory = true }
                .sheet(isPresented: $showingHistory) { ReviewReceiptList() }
        }
    }
}

struct ReviewReceiptList: View {
    @ObservedObject private var sharing = ReviewSharing.shared
    @Environment(\.dismiss) private var dismiss
    @State private var busy: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("voiceShare.history").font(.title2.bold())
            List(sharing.reports) { report in
                HStack {
                    Text(report.date, format: .dateTime.year().month().day().hour().minute())
                    if !report.confirmed { Text("voiceShare.pending").foregroundStyle(.secondary) }
                    Spacer()
                    Button("voiceShare.withdraw", role: .destructive) {
                        busy = report.id
                        sharing.failed = false
                        Task { await sharing.withdraw(report); busy = nil }
                    }
                    .disabled(busy != nil || sharing.activeID == report.id)
                }.padding(.vertical, 5)
            }
            .overlay { if sharing.reports.isEmpty { Text("voiceShare.empty").foregroundStyle(.secondary) } }
            if sharing.failed { Text("voiceShare.failed").foregroundStyle(.secondary) }
            HStack { Spacer(); Button("voiceShare.done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(22).frame(width: 490, height: 380)
    }
}
