import SwiftUI
import AVFoundation

enum HistorySettingsTab: String, CaseIterable, Identifiable {
    case text
    case audio

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .text: "experience.history.text"
        case .audio: "experience.audio.title"
        }
    }
}

struct HistoryEvaluationSettingsView: View {
    let tab: HistorySettingsTab

    var body: some View {
        switch tab {
        case .text: VoiceInputTab(initialSubtab: .stats)
        case .audio: EvaluationLibraryView()
        }
    }
}

struct PrivacyStorageSettingsView: View {
    @ObservedObject private var store = InputMethodSettingsStore.shared
    var body: some View {
        Form {
            AudioRetentionSection()
            Section("experience.privacy.learning") {
                Toggle("experience.privacy.recordCandidates", isOn: Binding(
                    get: { store.settings.recordsCandidateUsage },
                    set: { store.setCandidateUsageRecording($0) }))
                Text("experience.privacy.learningHint").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                NavigationLink("experience.privacy.other") { DataOtherSettingsTab() }
                NavigationLink("experience.onboarding.restart") { OnboardingView() }
            }
        }.settingsFormStyle()
        // 输入法菜单可能已改过方案；进入本页以磁盘为准，避免旧快照覆盖。
        .task { store.reload() }
    }
}

struct InputChoiceSection: View {
    @ObservedObject private var store = InputMethodSettingsStore.shared
    var body: some View {
        Section {
            Picker("experience.input.scheme", selection: Binding(get: { store.settings.schema }, set: { store.setSchema($0) })) {
                ForEach(IMESchema.allCases, id: \.self) { schema in
                    Text(NSLocalizedString(schema.displayNameKey, comment: "")).tag(schema)
                }
            }.pickerStyle(.segmented)
            Picker("experience.input.ranking", selection: Binding(get: { store.settings.enableUserDict }, set: { store.setUserDictEnabled($0) })) {
                Text("experience.input.fixed").tag(false)
                Text("experience.input.dynamic").tag(true)
            }.pickerStyle(.segmented)
            Text("experience.input.rankingHint").font(.caption).foregroundStyle(.secondary)
        } header: { Text("experience.input.title") }
    }
}

struct SpeechModelSettingsView: View {
    @AppStorage("preferredSpeechModel") private var selectedModel = SpeechModelVariant.preferred.rawValue
    @State private var error: String?
    @State private var ready = false
    @State private var checking = false
    @ObservedObject private var downloader = ModelDownloader.shared
    @ObservedObject private var voice = VoiceInputService.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("experience.voice.model", selection: $selectedModel) {
                ForEach(SpeechModelVariant.allCases, id: \.rawValue) { variant in
                    Text("\(variant.displayName) · \(ByteCountFormatter.string(fromByteCount: variant.expectedByteSize, countStyle: .file))")
                        .tag(variant.rawValue)
                }
            }.disabled(downloader.isDownloading || voice.isRecording || checking)
            Text("experience.onboarding.voiceHint").font(.caption).foregroundStyle(.secondary)
            if downloader.isDownloading {
                ProgressView(value: downloader.downloadProgress)
                Text(downloader.downloadStatus).font(.caption)
                Button("experience.download.cancel", role: .cancel) { downloader.cancelDownload() }
            } else {
                Button("experience.model.downloadVerify") { downloadOrVerify() }
                    .disabled(checking || voice.isRecording)
            }
            if checking { ProgressView() }
            if ready { Label("experience.model.ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .onChange(of: selectedModel) { _, _ in ready = false }
    }

    private func downloadOrVerify() {
        guard let variant = SpeechModelVariant(rawValue: selectedModel) else { return }
        checking = true
        ready = false
        error = nil
        Task {
            defer { checking = false }
            do {
                if !SpeechModelLocator.isInstalled(variant) {
                    try await downloader.downloadModel(baseURL: variant.officialDownloadURL) { _, _, _ in }
                }
                ready = await SpeechTranscriptionModel.shared.preload()
                UserPreferences.shared.isModelDownloaded = ready
                if !ready { error = NSLocalizedString("experience.model.failed", comment: "") }
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct AITriggerSection: View {
    @ObservedObject private var preferences = InputExperiencePreferences.shared
    var body: some View {
        Section {
            Picker("experience.ai.trigger", selection: $preferences.aiTrigger) {
                ForEach(VoiceAITrigger.allCases) { trigger in
                    Text(NSLocalizedString(trigger.titleKey, comment: "")).tag(trigger)
                }
            }.pickerStyle(.segmented)
            Text("experience.ai.hint").font(.caption).foregroundStyle(.secondary)
            if preferences.aiTrigger != .off {
                NavigationLink("experience.ai.services") { AIServiceManagementView() }
                NavigationLink("experience.ai.binding") { AIScenarioMappingView() }
                Toggle("experience.ai.context", isOn: $preferences.allowReferenceContext)
                Text("experience.ai.privacy").font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("experience.ai.title") }
    }
}

struct AudioRetentionSection: View {
    @ObservedObject private var preferences = InputExperiencePreferences.shared
    @ObservedObject private var archive = VoiceEvaluationArchive.shared
    @State private var confirmClear = false
    var body: some View {
        Section {
            Toggle("experience.audio.save", isOn: $preferences.retainAudio)
            Text("experience.audio.privacy").font(.caption).foregroundStyle(.secondary)
            if preferences.retainAudio {
                Picker("experience.audio.policy", selection: $preferences.retention) {
                    ForEach(AudioRetentionPolicy.allCases) { policy in
                        Text(NSLocalizedString(policy.titleKey, comment: "")).tag(policy)
                    }
                }
                Text("experience.audio.limitHint").font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("experience.audio.usage") {
                Text("\(archive.records.count) · \(ByteCountFormatter.string(fromByteCount: archive.records.reduce(0) { $0 + $1.audioBytes }, countStyle: .file))")
            }
            Button("experience.audio.clear", role: .destructive) { confirmClear = true }
                .disabled(archive.records.isEmpty)
            if let error = archive.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
        } header: { Text("experience.audio.title") }
        .task { await archive.refresh() }
        .onChange(of: preferences.retention) { _, _ in Task { await archive.trim() } }
        .confirmationDialog("experience.audio.clearConfirm", isPresented: $confirmClear) {
            Button("experience.audio.clear", role: .destructive) { Task { await archive.clear() } }
        }
    }
}

struct AITextProcessingView: View {
    @ObservedObject private var preferences = UserPreferences.shared
    @ObservedObject private var workflow = InputExperiencePreferences.shared
    @ObservedObject private var context = ContextProfileManager.shared
    @State private var testText = ""
    @State private var testResult = ""
    @State private var testing = false
    var body: some View {
        Form {
            AITriggerSection()
            if workflow.aiTrigger != .off {
                Section("experience.ai.prompt") {
                    HStack {
                        Spacer()
                        Button("ai.system.prompt.reset") {
                            preferences.aiSystemPrompt = UserPreferences.defaultAISystemPrompt
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help(Text("ai.system.prompt.reset.help"))
                    }
                    TextEditor(text: $preferences.aiSystemPrompt)
                        .font(.callout)
                        .frame(minHeight: 108)
                        .accessibilityLabel(Text("experience.ai.prompt"))
                    Toggle("experience.ai.rules", isOn: $context.enablePowerMode)
                    NavigationLink("experience.ai.editRules") { ContextProfileEditorView() }
                    Text("experience.ai.rulesHint").font(.caption).foregroundStyle(.secondary)
                    Toggle("experience.ai.rewrite", isOn: $preferences.enableAIContextualRewrite)
                }
                Section("experience.ai.test") {
                    TextField("experience.ai.testPlaceholder", text: $testText, axis: .vertical)
                        .lineLimit(2...5)
                    Button("experience.ai.runTest") { runTest() }
                        .disabled(testing || testText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if testing { ProgressView() }
                    if !testResult.isEmpty { Text(testResult).textSelection(.enabled) }
                }
            }
        }.settingsFormStyle()
    }

    private func runTest() {
        guard let config = VoiceAIConfiguration.resolve() else {
            testResult = NSLocalizedString("experience.ai.unconfigured", comment: ""); return
        }
        testing = true
        let input = testText
        Task {
            defer { testing = false }
            do {
                let start = Date()
                let output = try await config.optimize(input)
                testResult = "\(config.profile.name) · \(config.model) · \(String(format: "%.2f s", Date().timeIntervalSince(start)))\n\(output)"
            } catch { testResult = error.localizedDescription }
        }
    }
}

private struct EvaluationLibraryView: View {
    @ObservedObject private var archive = VoiceEvaluationArchive.shared
    @State private var selected: UUID?

    private var recordsByDay: [(key: Date, value: [VoiceEvaluationRecord])] {
        let days = Dictionary(grouping: archive.records) { Calendar.current.startOfDay(for: $0.date) }
        return days.sorted { $0.key > $1.key }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if archive.records.isEmpty {
                ContentUnavailableView("experience.evaluation.noRecordings", systemImage: "waveform")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            } else {
                Text("experience.evaluation.hint")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 0) {
                    recordings
                        .frame(width: 210)
                    Divider()
                    if let record = archive.records.first(where: { $0.id == selected }) {
                        EvaluationDetailView(record: record)
                            .id(record.id)
                    } else {
                        ContentUnavailableView("experience.evaluation.select", systemImage: "waveform")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }

            if let error = archive.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(.horizontal, SettingsLayout.gutter)
        .padding(.top, 16)
        .padding(.bottom, 24)
        .task {
            await archive.refresh()
            if selected == nil { selected = archive.records.first?.id }
        }
        .onChange(of: archive.records.map(\.id)) { oldIDs, newIDs in
            if oldIDs.isEmpty || selected.map({ !newIDs.contains($0) }) == true {
                selected = newIDs.first
            }
        }
    }

    private var recordings: some View {
        List(selection: $selected) {
            ForEach(recordsByDay, id: \.key) { day in
                Section {
                    ForEach(day.value) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            if record.rawText.isEmpty {
                                Text("experience.evaluation.emptyText")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(record.rawText)
                                    .lineLimit(2)
                            }
                            HStack(spacing: 6) {
                                Text(record.date, format: .dateTime.hour().minute().second())
                                Text("·")
                                Text(Measurement(value: record.duration, unit: UnitDuration.seconds),
                                     format: .measurement(width: .abbreviated, usage: .asProvided,
                                                          numberFormatStyle: .number.precision(.fractionLength(1))))
                            }
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                        .tag(record.id)
                    }
                } header: {
                    Text(day.key, format: .dateTime.year().month().day())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .accessibilityLabel(Text("experience.audio.title"))
    }
}

private struct EvaluationDetailView: View {
    let record: VoiceEvaluationRecord
    @State private var reference = ""
    @State private var player: AVAudioPlayer?
    @State private var confirmDelete = false
    @State private var errorRate: Double?
    @State private var evaluating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            playbackHeader
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    transcript("experience.evaluation.raw", text: record.rawText)
                    transcript("experience.evaluation.corrected", text: record.correctedText)
                    transcript("experience.evaluation.final", text: record.finalText)
                    referenceEditor
                    Button("experience.evaluation.delete", role: .destructive) { confirmDelete = true }
                        .foregroundStyle(.red)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { reference = record.referenceText }
        .onChange(of: reference) { _, _ in errorRate = nil }
        .onDisappear { player?.stop() }
        .confirmationDialog("experience.evaluation.deleteConfirm", isPresented: $confirmDelete) {
            Button("experience.evaluation.delete", role: .destructive) {
                player?.stop()
                Task { await VoiceEvaluationArchive.shared.remove(record.id) }
            }
        }
    }

    private var playbackHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                metadata.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                playbackControls
            }
            VStack(alignment: .leading, spacing: 10) {
                metadata
                playbackControls
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.date, format: .dateTime.month().day().hour().minute().second())
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            let duration = Measurement(value: record.duration, unit: UnitDuration.seconds)
            Text("\(record.model) · \(record.language) · \(duration, format: .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private var playbackControls: some View {
        HStack(spacing: 6) {
            Button {
                do {
                    player?.stop()
                    player = try AVAudioPlayer(contentsOf: VoiceEvaluationArchive.shared.audioURL(record))
                    player?.play()
                } catch {
                    VoiceEvaluationArchive.shared.errorMessage = error.localizedDescription
                }
            } label: {
                Label("experience.evaluation.play", systemImage: "play.fill")
            }
            Button {
                player?.stop()
            } label: {
                Label("experience.evaluation.stop", systemImage: "stop.fill")
            }
        }
        .buttonStyle(.bordered)
        .fixedSize()
    }

    private func transcript(_ title: LocalizedStringKey, text: String) -> some View {
        GroupBox {
            Group {
                if text.isEmpty {
                    Text("experience.evaluation.emptyText").foregroundStyle(.secondary)
                } else {
                    Text(text)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        } label: {
            Text(title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
        }
    }

    private var referenceEditor: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $reference)
                    .font(.callout)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 104)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                    .accessibilityLabel(Text("experience.evaluation.reference"))

                HStack(spacing: 10) {
                    Button("experience.evaluation.saveReference") { saveReference() }
                        .disabled(evaluating)
                    if evaluating { ProgressView().controlSize(.small) }
                    if let rate = errorRate {
                        Text("CER: \(rate.formatted(.percent.precision(.fractionLength(1))))")
                            .monospacedDigit()
                    }
                }
            }
            .padding(.top, 4)
        } label: {
            Text("experience.evaluation.reference").font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func saveReference() {
        var updated = record
        updated.referenceText = reference
        evaluating = true
        let raw = record.rawText
        let expected = reference
        Task {
            await VoiceEvaluationArchive.shared.update(updated)
            let rate = await Task.detached(priority: .utility) {
                VoiceEvaluationMetrics.characterErrorRate(recognized: raw, reference: expected)
            }.value
            if reference == expected { errorRate = rate }
            evaluating = false
        }
    }
}
