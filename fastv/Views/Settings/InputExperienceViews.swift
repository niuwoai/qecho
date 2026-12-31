import AppKit
import SwiftUI
import AVFoundation

enum HistorySettingsTab: String, CaseIterable, Identifiable {
    case text
    case corrections
    case audio

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .text: "experience.history.text"
        case .corrections: "qecho.history.corrections"
        case .audio: "experience.audio.title"
        }
    }
}

struct HistoryEvaluationSettingsView: View {
    let tab: HistorySettingsTab

    var body: some View {
        switch tab {
        case .text: VoiceInputTab(initialSubtab: .stats)
        case .corrections:
            Form { AIProcessingActivitySection() }.settingsFormStyle()
        case .audio: EvaluationLibraryView()
        }
    }
}

struct PrivacyStorageSettingsView: View {
    @ObservedObject private var workflow = InputExperiencePreferences.shared
    @ObservedObject private var store = InputMethodSettingsStore.shared
    var body: some View {
        Form {
            AudioRetentionSection()
            ReviewSharingSection()
            Section {
                PerformanceReportSettings(preferences: workflow)
            }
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
            Section {
                Toggle("qecho.developer", isOn: $workflow.developerMode)
                Text("qecho.developer.hint").font(.caption).foregroundStyle(.secondary)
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
                    try await downloader.downloadModel(variant)
                }
                ready = await SpeechTranscriptionModel.shared.preload()
                UserPreferences.shared.isModelDownloaded = ready
                if !ready { error = NSLocalizedString("experience.model.failed", comment: "") }
            } catch is CancellationError { return }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct AITriggerSection: View {
    var onManageProviders: (() -> Void)? = nil
    @ObservedObject private var preferences = InputExperiencePreferences.shared
    @ObservedObject private var userPreferences = UserPreferences.shared

    @State private var isEditingCustomModel = false
    @State private var customModelDraft = ""
    @State private var isFetchingModels = false
    @State private var modelFetchError: String?

    private static let customModelTag = "__fastv_custom_model__"

    private var activeProfile: AIServiceProfile? {
        userPreferences.getDefaultProfile()
    }

    var body: some View {
        Section {
            Picker("experience.ai.trigger", selection: $preferences.aiTrigger) {
                ForEach(VoiceAITrigger.allCases) { trigger in
                    Text(NSLocalizedString(trigger.titleKey, comment: "")).tag(trigger)
                }
            }.pickerStyle(.segmented)
            Text("experience.ai.hint").font(.caption).foregroundStyle(.secondary)
            if !preferences.developerMode {
                if preferences.aiTrigger != .off {
                    Toggle("qecho.structured", isOn: $preferences.structuredCorrection)
                }
                Text("qecho.correction.privacy").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if preferences.aiTrigger != .off {
                voiceCorrectionServiceRows
                Toggle("experience.ai.context", isOn: $preferences.allowReferenceContext)
                Text("experience.ai.privacy").font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            if preferences.developerMode { Text("experience.ai.title") }
            else { Text("qecho.correction") }
        }
    }

    @ViewBuilder
    private var voiceCorrectionServiceRows: some View {
        if userPreferences.aiServiceProfiles.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("experience.ai.provider.empty")
                    .font(.caption)
                    .foregroundStyle(.orange)
                if let onManageProviders {
                    Button("experience.ai.provider.manage") {
                        onManageProviders()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                } else {
                    NavigationLink("experience.ai.provider") {
                        AIProviderManagementView()
                    }
                }
            }
        } else if let profile = activeProfile {
            // 1. 选择用于语音转录校正的 AI Provider
            LabeledContent("experience.ai.provider.select") {
                HStack(spacing: 8) {
                    Picker(
                        "experience.ai.provider.select",
                        selection: Binding(
                            get: { profile.id },
                            set: { newID in
                                guard let target = userPreferences.getProfile(id: newID) else { return }
                                userPreferences.setDefaultProfile(target)
                                isEditingCustomModel = false
                                customModelDraft = target.defaultModel
                                modelFetchError = nil
                            }
                        )
                    ) {
                        ForEach(userPreferences.aiServiceProfiles) { item in
                            Text(providerDisplayLabel(item)).tag(item.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)

                    if let onManageProviders {
                        Button("experience.ai.provider.manage") {
                            onManageProviders()
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    } else {
                        NavigationLink("experience.ai.provider.manage") {
                            AIProviderManagementView()
                        }
                        .font(.caption)
                    }
                }
            }

            // 2. 选择该 Provider 下用于语音转录校正的模型
            let candidates = profile.selectableModels
            LabeledContent("experience.ai.model.select") {
                HStack(spacing: 8) {
                    if !candidates.isEmpty && !isEditingCustomModel {
                        Picker(
                            "experience.ai.model.select",
                            selection: Binding(
                                get: {
                                    let current = profile.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
                                    return candidates.contains(current) ? current : (candidates.first ?? Self.customModelTag)
                                },
                                set: { newValue in
                                    if newValue == Self.customModelTag {
                                        customModelDraft = profile.defaultModel
                                        isEditingCustomModel = true
                                    } else {
                                        updateModel(newValue, for: profile)
                                    }
                                }
                            )
                        ) {
                            ForEach(candidates, id: \.self) { model in
                                Text(model).tag(model)
                            }
                            Divider()
                            Text("experience.ai.model.custom").tag(Self.customModelTag)
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260)
                    } else {
                        HStack(spacing: 6) {
                            TextField(
                                "experience.ai.model.customPlaceholder",
                                text: $customModelDraft
                            )
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 210)
                            .onAppear {
                                if customModelDraft.isEmpty {
                                    customModelDraft = profile.defaultModel
                                }
                            }
                            .onSubmit {
                                commitCustomModel(for: profile)
                            }

                            Button("experience.ai.model.apply") {
                                commitCustomModel(for: profile)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(customModelDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            if !candidates.isEmpty {
                                Button {
                                    isEditingCustomModel = false
                                    customModelDraft = profile.defaultModel
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Button {
                        refreshModels(for: profile)
                    } label: {
                        if isFetchingModels {
                            ProgressView()
                                .scaleEffect(0.6)
                                .frame(width: 14, height: 14)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption)
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(isFetchingModels || profile.effectiveEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help(NSLocalizedString("experience.ai.model.refreshHelp", comment: ""))
                }
            }

            if let modelFetchError {
                Text(modelFetchError)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if let warning = incompleteConfigHint(for: profile) {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func providerDisplayLabel(_ profile: AIServiceProfile) -> String {
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let proto = profile.protocolType.displayName
        if name.isEmpty { return proto }
        if name.caseInsensitiveCompare(proto) == .orderedSame { return name }
        return "\(name) · \(proto)"
    }

    private func updateModel(_ model: String, for profile: AIServiceProfile) {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = profile
        updated.defaultModel = trimmed
        if !updated.availableModels.isEmpty && !updated.availableModels.contains(trimmed) {
            updated.availableModels.insert(trimmed, at: 0)
        }
        userPreferences.saveProfile(updated)
    }

    private func commitCustomModel(for profile: AIServiceProfile) {
        let trimmed = customModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateModel(trimmed, for: profile)
        isEditingCustomModel = false
    }

    private func incompleteConfigHint(for profile: AIServiceProfile) -> String? {
        if profile.effectiveEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return NSLocalizedString("experience.ai.provider.missingEndpoint", comment: "")
        }
        if profile.protocolType.requiresAPIKey && profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return NSLocalizedString("experience.ai.provider.missingKey", comment: "")
        }
        if profile.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return NSLocalizedString("experience.ai.provider.missingModel", comment: "")
        }
        return nil
    }

    private func refreshModels(for profile: AIServiceProfile) {
        let endpoint = profile.effectiveEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !endpoint.isEmpty else { return }
        isFetchingModels = true
        modelFetchError = nil
        let targetID = profile.id
        let protocolType = profile.protocolType
        let apiKey = profile.apiKey

        Task {
            do {
                let fetched: [String]
                if protocolType == .ollama {
                    let details = try await OllamaService.shared.fetchModelsWithDetails(
                        endpoint: endpoint,
                        apiToken: apiKey.isEmpty ? nil : apiKey
                    )
                    fetched = details.map(\.name)
                } else if protocolType == .magpie {
                    fetched = try await OllamaService.shared.fetchOpenAICompatibleModels(
                        endpoint: endpoint,
                        apiToken: apiKey.isEmpty ? nil : apiKey
                    )
                } else {
                    let kind = ProviderProtocolKind(protocolType: protocolType) ?? .chat
                    fetched = try await AIVendorProbeService.shared.fetchModels(
                        baseURL: endpoint,
                        apiKey: apiKey,
                        kind: kind
                    )
                }

                await MainActor.run {
                    isFetchingModels = false
                    guard var latest = userPreferences.getProfile(id: targetID) else { return }
                    if !fetched.isEmpty {
                        latest.availableModels = fetched
                        if latest.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            latest.defaultModel = fetched[0]
                        }
                        userPreferences.saveProfile(latest)
                        isEditingCustomModel = false
                    }
                }
            } catch {
                await MainActor.run {
                    isFetchingModels = false
                    modelFetchError = error.localizedDescription
                }
            }
        }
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
    var onManageProviders: (() -> Void)? = nil
    @ObservedObject private var preferences = UserPreferences.shared
    @ObservedObject private var workflow = InputExperiencePreferences.shared
    @ObservedObject private var context = ContextProfileManager.shared
    @State private var testText = ""
    @State private var testResult = ""
    @State private var testing = false
    var body: some View {
        Form {
            AITriggerSection(onManageProviders: onManageProviders)
            if workflow.developerMode && workflow.aiTrigger != .off {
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
            }
            if workflow.developerMode { AIVocabularySection() }
            if workflow.developerMode && workflow.aiTrigger != .off {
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
            let start = Date()
            do {
                let outcome = try await config.optimizeWithOutcome(input)
                let duration = Date().timeIntervalSince(start)
                AIProcessingHistoryManager.shared.add(
                    originalText: input,
                    processedText: outcome.text,
                    status: outcome.didFallback ? .fallback : .succeeded,
                    kind: .test,
                    serviceName: config.serviceName,
                    model: config.model,
                    durationSeconds: duration,
                    errorMessage: outcome.fallbackReason
                )
                testResult = "\(config.serviceName) · \(config.model) · \(String(format: "%.2f s", duration))\n\(outcome.text)"
            } catch {
                let duration = Date().timeIntervalSince(start)
                AIProcessingHistoryManager.shared.add(
                    originalText: input,
                    processedText: input,
                    status: .failed,
                    kind: .test,
                    serviceName: config.serviceName,
                    model: config.model,
                    durationSeconds: duration,
                    errorMessage: error.localizedDescription
                )
                testResult = error.localizedDescription
            }
        }
    }
}

private struct AIProcessingActivitySection: View {
    @ObservedObject private var history = AIProcessingHistoryManager.shared
    @State private var filter: ActivityFilter = .all
    @State private var confirmClear = false
    @State private var copiedRecordID: UUID?

    private enum ActivityFilter: String, CaseIterable, Identifiable {
        case all
        case succeeded
        case issue

        var id: Self { self }

        var titleKey: LocalizedStringKey {
            switch self {
            case .all: "experience.ai.activity.filter.all"
            case .succeeded: "experience.ai.activity.filter.succeeded"
            case .issue: "experience.ai.activity.filter.issue"
            }
        }
    }

    private var filteredRecords: [AIProcessingHistoryRecord] {
        switch filter {
        case .all:
            return history.records
        case .succeeded:
            return history.records.filter { $0.status == .succeeded }
        case .issue:
            return history.records.filter { $0.status != .succeeded }
        }
    }

    var body: some View {
        Section {
            if history.totalCount > 0 {
                summaryBar
            }

            if history.records.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("experience.ai.activity.empty", systemImage: "text.badge.star")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("experience.ai.activity.emptyHint")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
            } else if filteredRecords.isEmpty {
                Text("experience.ai.activity.filterEmpty")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(filteredRecords) { record in
                    AIProcessingRecordRow(
                        record: record,
                        isCopied: copiedRecordID == record.id,
                        onCopy: { copyProcessedText(record) },
                        onDelete: { history.remove(record) }
                    )
                }
            }

            if history.hasMoreRecords {
                let remaining = max(0, history.totalCount - history.records.count)
                HStack {
                    Spacer()
                    Button {
                        history.loadMore()
                    } label: {
                        Text(String(format: NSLocalizedString("experience.ai.activity.loadMore", comment: ""), remaining))
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("experience.ai.activity")
        }
        .confirmationDialog("experience.ai.activity.clearConfirm", isPresented: $confirmClear) {
            Button("experience.ai.activity.clear", role: .destructive) {
                history.clear()
                filter = .all
            }
        }
    }

    private var summaryBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                statPill(
                    title: String(format: NSLocalizedString("experience.ai.activity.stats.total", comment: ""), history.totalCount),
                    color: .secondary
                )
                statPill(
                    title: String(format: NSLocalizedString("experience.ai.activity.stats.succeeded", comment: ""), history.succeededCount),
                    color: .green
                )
                if history.fallbackCount > 0 {
                    statPill(
                        title: String(format: NSLocalizedString("experience.ai.activity.stats.fallback", comment: ""), history.fallbackCount),
                        color: .orange
                    )
                }
                if history.failedCount > 0 {
                    statPill(
                        title: String(format: NSLocalizedString("experience.ai.activity.stats.failed", comment: ""), history.failedCount),
                        color: .red
                    )
                }
                if let avg = history.averageDurationSeconds {
                    Text(String(format: NSLocalizedString("experience.ai.activity.stats.avgDuration", comment: ""), avg))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button("experience.ai.activity.clear", role: .destructive) {
                    confirmClear = true
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .foregroundStyle(.red)
            }

            if history.fallbackCount > 0 || history.failedCount > 0 {
                Picker("experience.ai.activity.filter", selection: $filter) {
                    ForEach(ActivityFilter.allCases) { item in
                        Text(item.titleKey).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 240)
            }
        }
        .padding(.vertical, 2)
    }

    private func statPill(title: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func copyProcessedText(_ record: AIProcessingHistoryRecord) {
        let textToCopy = record.processedText.isEmpty ? record.originalText : record.processedText
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(textToCopy, forType: .string)
        copiedRecordID = record.id
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if copiedRecordID == record.id {
                copiedRecordID = nil
            }
        }
    }
}

private struct AIProcessingRecordRow: View {
    let record: AIProcessingHistoryRecord
    let isCopied: Bool
    let onCopy: () -> Void
    let onDelete: () -> Void

    private var statusInfo: (titleKey: String, icon: String, color: Color) {
        switch record.status {
        case .succeeded:
            if record.kind == .rewrite {
                return ("experience.ai.activity.status.rewritten", "checkmark.circle.fill", .green)
            }
            if record.didModifyText {
                return ("experience.ai.activity.status.optimized", "checkmark.circle.fill", .green)
            }
            return ("experience.ai.activity.status.unchanged", "equal.circle.fill", .blue)
        case .fallback:
            return ("experience.ai.activity.status.fallback", "exclamationmark.shield.fill", .orange)
        case .failed:
            return ("experience.ai.activity.status.failed", "xmark.circle.fill", .red)
        }
    }

    private var processedTint: Color {
        switch record.status {
        case .succeeded:
            return record.didModifyText ? Color.accentColor.opacity(0.06) : Color.primary.opacity(0.03)
        case .fallback:
            return Color.orange.opacity(0.07)
        case .failed:
            return Color.red.opacity(0.07)
        }
    }

    private var processedBorder: Color {
        switch record.status {
        case .succeeded:
            return record.didModifyText ? Color.accentColor.opacity(0.22) : Color(nsColor: .separatorColor)
        case .fallback:
            return Color.orange.opacity(0.32)
        case .failed:
            return Color.red.opacity(0.32)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow

            if let instruction = record.instruction,
               !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("experience.ai.activity.instruction")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(instruction)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                }
            }

            HStack(alignment: .top, spacing: 10) {
                textBox(
                    titleKey: "experience.ai.activity.original",
                    text: record.originalText,
                    emptyFallbackKey: "experience.evaluation.emptyText",
                    background: Color.primary.opacity(0.035),
                    border: Color(nsColor: .separatorColor)
                )

                Image(systemName: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 26)
                    .accessibilityHidden(true)

                textBox(
                    titleKey: "experience.ai.activity.processed",
                    text: record.processedText,
                    emptyFallbackKey: record.kind == .rewrite && record.status == .succeeded
                        ? "experience.ai.activity.deleted"
                        : "experience.evaluation.emptyText",
                    background: processedTint,
                    border: processedBorder
                )
            }

            if let errorMessage = record.errorMessage,
               !errorMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: record.status == .fallback ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                        .font(.caption)
                        .foregroundStyle(record.status == .fallback ? .orange : .red)
                        .padding(.top, 1)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(record.status == .fallback ? .orange : .red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: statusInfo.icon)
                    .font(.caption2)
                Text(NSLocalizedString(statusInfo.titleKey, comment: ""))
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(statusInfo.color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(statusInfo.color.opacity(0.12), in: Capsule())

            Text(NSLocalizedString(record.kind.localizationKey, comment: ""))
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.06), in: Capsule())

            let serviceSummary = [record.serviceName, record.model]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            if InputExperiencePreferences.shared.developerMode && !serviceSummary.isEmpty {
                Text(serviceSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let duration = record.durationSeconds {
                Text(String(format: "%.2fs", duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 4)

            Text(record.timestamp, format: .dateTime.month().day().hour().minute().second())
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)

            Button(action: onCopy) {
                if isCopied {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Image(systemName: "doc.on.doc")
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help(Text("experience.ai.activity.copyProcessed"))

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help(Text("delete"))
        }
    }

    private func textBox(
        titleKey: LocalizedStringKey,
        text: String,
        emptyFallbackKey: LocalizedStringKey,
        background: Color,
        border: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(titleKey)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(String(format: NSLocalizedString("experience.ai.activity.charCount", comment: ""), text.count))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            if text.isEmpty {
                Text(emptyFallbackKey)
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(text)
                    .font(.callout)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(border, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

private struct EvaluationLibraryView: View {
    @ObservedObject private var archive = VoiceEvaluationArchive.shared
    @State private var selected: UUID?
    @State private var showingReports = false

    private var recordsByDay: [(key: Date, value: [VoiceEvaluationRecord])] {
        let days = Dictionary(grouping: archive.records) { Calendar.current.startOfDay(for: $0.date) }
        return days.sorted { $0.key > $1.key }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Spacer()
                Button("voiceShare.history") { showingReports = true }
                    .sheet(isPresented: $showingReports) { ReviewReceiptList() }
            }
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
