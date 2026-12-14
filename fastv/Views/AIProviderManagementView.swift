//
//  AIProviderManagementView.swift
//  fastv
//
//  AI Provider 管理视图：参照 magpie 自定义供应商表单，提供四协议 tabs、端点可用性检查、
//  并发协议探测（Detect Protocols）、模型拉取与筛选勾选、逐模型测试（Test Models），
//  并保留 Ollama 本地模型下载与 Magpie 本地网关配置区。
//

import SwiftUI
import AppKit

/// AI Provider 管理主视图
struct AIProviderManagementView: View {
    var showsTitleHeader: Bool = true
    @ObservedObject var preferences = UserPreferences.shared
    @State private var selectedProfileID: UUID?
    @State private var editingProfile: AIServiceProfile?
    @State private var newProfilePresetProtocol: AIProtocolType?
    @State private var showEditSheet = false
    @State private var showDeleteAlert = false
    @State private var profileToDelete: AIServiceProfile?

    @State private var quickCheckResult: String?
    @State private var quickCheckSucceeded = false
    @State private var isQuickChecking = false

    private var selectedProfile: AIServiceProfile? {
        guard let id = selectedProfileID else { return nil }
        return preferences.aiServiceProfiles.first { $0.id == id }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 标题区（作为 SettingsView 一级页签时由外层 pageHeader 显示主标题，此处仅保留说明副标题）
            VStack(alignment: .leading, spacing: 4) {
                if showsTitleHeader {
                    Text(NSLocalizedString("experience.ai.provider", comment: "AI Provider 管理"))
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                Text(NSLocalizedString("ai.provider.subtitle", comment: ""))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, showsTitleHeader ? 24 : SettingsLayout.gutter)
            .padding(.top, showsTitleHeader ? 24 : 16)
            .padding(.bottom, showsTitleHeader ? 16 : 12)

            Divider()
                .padding(.horizontal, showsTitleHeader ? 24 : SettingsLayout.gutter)

            // Provider 列表
            if preferences.aiServiceProfiles.isEmpty {
                VStack(spacing: 16) {
                    Spacer()
                    ContentUnavailableView {
                        Label(NSLocalizedString("ai.service.empty.title", comment: ""), systemImage: "server.rack")
                            .font(.headline)
                        Text(NSLocalizedString("ai.service.empty.subtitle", comment: ""))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(preferences.aiServiceProfiles) { profile in
                        ProviderRowView(
                            profile: profile,
                            isSelected: selectedProfileID == profile.id,
                            onSelect: { selectedProfileID = profile.id },
                            onEdit: {
                                editingProfile = profile
                                newProfilePresetProtocol = nil
                                showEditSheet = true
                            },
                            onDelete: {
                                profileToDelete = profile
                                showDeleteAlert = true
                            },
                            onSetDefault: {
                                preferences.setDefaultProfile(profile)
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }

            Divider()
                .padding(.horizontal, 24)

            // 底部操作栏
            VStack(spacing: 12) {
                if let quickCheckResult {
                    HStack(spacing: 8) {
                        Image(systemName: quickCheckSucceeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(quickCheckSucceeded ? .green : .red)
                            .font(.caption)
                        Text(quickCheckResult)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                }

                HStack(spacing: 10) {
                    Button {
                        editingProfile = nil
                        newProfilePresetProtocol = nil
                        showEditSheet = true
                    } label: {
                        Label(NSLocalizedString("ai.provider.add", comment: ""), systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Menu {
                        Button {
                            editingProfile = nil
                            newProfilePresetProtocol = .ollama
                            showEditSheet = true
                        } label: {
                            Label(AIProtocolType.ollama.displayName, systemImage: AIProtocolType.ollama.iconName)
                        }
                        Button {
                            editingProfile = nil
                            newProfilePresetProtocol = .magpie
                            showEditSheet = true
                        } label: {
                            Label(AIProtocolType.magpie.displayName, systemImage: AIProtocolType.magpie.iconName)
                        }
                    } label: {
                        Label(NSLocalizedString("ai.provider.add.local", comment: ""), systemImage: "desktopcomputer")
                    }
                    .controlSize(.large)

                    if let profile = selectedProfile {
                        Button {
                            editingProfile = profile
                            newProfilePresetProtocol = nil
                            showEditSheet = true
                        } label: {
                            Label(NSLocalizedString("ai.common.edit", comment: ""), systemImage: "pencil")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)

                        Button {
                            runQuickCheck(for: profile)
                        } label: {
                            if isQuickChecking {
                                ProgressView()
                                    .scaleEffect(0.7)
                                    .frame(minWidth: 72)
                            } else {
                                Label(NSLocalizedString("ai.provider.check.endpoint", comment: ""), systemImage: "network")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(isQuickChecking)

                        Button {
                            let copy = AIServiceProfile(
                                id: UUID(),
                                name: profile.name + NSLocalizedString("ai.service.copy.suffix", comment: ""),
                                protocolType: profile.protocolType,
                                endpoint: profile.endpoint,
                                apiKey: profile.apiKey,
                                defaultModel: profile.defaultModel,
                                availableModels: profile.availableModels,
                                timeout: profile.timeout
                            )
                            preferences.saveProfile(copy)
                            selectedProfileID = copy.id
                        } label: {
                            Label(NSLocalizedString("ai.service.duplicate", comment: ""), systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }

                    Spacer()
                }
                .padding(.horizontal, 24)
            }
            .padding(.top, 14)
            .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showEditSheet, onDismiss: {
            editingProfile = nil
            newProfilePresetProtocol = nil
        }) {
            AIProviderEditSheet(
                profile: editingProfile,
                presetProtocol: newProfilePresetProtocol,
                onSave: { saved in
                    showEditSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        preferences.saveProfile(saved)
                        if saved.isDefault {
                            preferences.setDefaultProfile(saved)
                        }
                        selectedProfileID = saved.id
                    }
                },
                onCancel: {
                    showEditSheet = false
                }
            )
        }
        .alert(NSLocalizedString("ai.service.delete.confirm.title", comment: ""), isPresented: $showDeleteAlert) {
            Button(NSLocalizedString("ai.common.cancel", comment: ""), role: .cancel) {
                profileToDelete = nil
            }
            Button(NSLocalizedString("ai.common.delete", comment: ""), role: .destructive) {
                if let profile = profileToDelete {
                    preferences.deleteProfile(profile)
                    if selectedProfileID == profile.id {
                        selectedProfileID = preferences.getDefaultProfile()?.id
                    }
                    profileToDelete = nil
                }
            }
        } message: {
            if let profile = profileToDelete {
                Text(String(format: NSLocalizedString("ai.service.delete.confirm.message", comment: ""), profile.name))
            }
        }
        .onAppear {
            if selectedProfileID == nil {
                selectedProfileID = preferences.getDefaultProfile()?.id
            }
        }
    }

    private func runQuickCheck(for profile: AIServiceProfile) {
        isQuickChecking = true
        quickCheckResult = nil
        quickCheckSucceeded = false

        Task {
            if profile.protocolType == .ollama {
                do {
                    let ok = try await OllamaService.shared.testConnection(
                        endpoint: profile.effectiveEndpoint,
                        apiToken: profile.apiKey.isEmpty ? nil : profile.apiKey
                    )
                    await MainActor.run {
                        quickCheckSucceeded = ok
                        quickCheckResult = ok
                            ? NSLocalizedString("ai.service.test.success", comment: "")
                            : NSLocalizedString("ai.service.test.error.cannot_connect", comment: "")
                        isQuickChecking = false
                    }
                } catch {
                    await MainActor.run {
                        quickCheckSucceeded = false
                        quickCheckResult = error.localizedDescription
                        isQuickChecking = false
                    }
                }
                return
            }

            let kind = ProviderProtocolKind(protocolType: profile.protocolType) ?? .chat
            let result = await AIVendorProbeService.shared.checkEndpoint(
                baseURL: profile.effectiveEndpoint,
                apiKey: profile.apiKey,
                kind: kind
            )
            await MainActor.run {
                quickCheckSucceeded = (result.verdict == .ok)
                quickCheckResult = AIProviderFormatting.endpointSummary(for: result)
                isQuickChecking = false
            }
        }
    }
}

// MARK: - Provider 列表行

private struct ProviderRowView: View {
    let profile: AIServiceProfile
    let isSelected: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onSetDefault: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.4))
                        .frame(width: 20)

                    Image(systemName: profile.protocolType.iconName)
                        .font(.system(size: 18))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(profile.name)
                                .font(.headline)
                                .foregroundStyle(.primary)

                            if profile.isDefault {
                                Text(NSLocalizedString("ai.common.default", comment: "默认"))
                                    .font(.caption2)
                                    .fontWeight(.medium)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15))
                                    .foregroundStyle(Color.accentColor)
                                    .clipShape(Capsule())
                            }

                            Text(profile.protocolType.displayName)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12))
                                .foregroundStyle(.secondary)
                                .clipShape(Capsule())
                        }

                        HStack(spacing: 6) {
                            Text(profile.effectiveEndpoint)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            if !profile.defaultModel.isEmpty {
                                Text("·")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                Text(profile.defaultModel)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }

                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                if !profile.isDefault {
                    Button(action: onSetDefault) {
                        Image(systemName: "star")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(NSLocalizedString("ai.service.set_default", comment: ""))
                }

                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(NSLocalizedString("ai.common.edit", comment: ""))

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 13))
                        .foregroundStyle(.red.opacity(0.8))
                }
                .buttonStyle(.plain)
                .help(NSLocalizedString("ai.common.delete", comment: ""))
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Provider 新建 / 编辑表单（Magpie 风格）

struct AIProviderEditSheet: View {
    let profile: AIServiceProfile?
    let presetProtocol: AIProtocolType?
    let onSave: (AIServiceProfile) -> Void
    let onCancel: () -> Void

    @State private var name: String = ""
    /// 保存时的原始非标准协议（Ollama / Magpie / DashScope / MiniMax 等）；nil 表示走四协议标准 tab。
    @State private var legacyProtocol: AIProtocolType?
    @State private var protocolKind: ProviderProtocolKind = .chat
    @State private var endpoint: String = ""
    @State private var apiKey: String = ""
    @State private var isAPIKeyVisible: Bool = false
    @State private var defaultModel: String = ""
    @State private var timeout: Double = 30.0
    @State private var isDefault: Bool = false

    // 端点检查 / 协议探测状态（全程基于当前表单值，不写盘）
    @State private var isCheckingEndpoint = false
    @State private var endpointCheck: EndpointCheckResult?
    @State private var isDetectingProtocols = false
    @State private var protocolProbes: [ProtocolProbeResult] = []
    @State private var detectNotice: String?

    // 模型拉取 / 勾选 / 逐模型测试状态
    @State private var isFetchingModels = false
    @State private var fetchingError: String?
    @State private var fetchedModels: [String] = []
    @State private var pickedModels: Set<String> = []
    @State private var modelFilter: String = ""
    @State private var isTestingModels = false
    @State private var modelResults: [String: ModelProbeResult] = [:]
    @State private var modelTestSummary: String?

    // Ollama 专属状态（从旧页面平移保留）
    @State private var downloadedOllamaModels: [OllamaModelInfo] = []
    @State private var availableOllamaLibraryModels: [OllamaModelInfo] = []
    @State private var downloadingOllamaModel: String?
    @State private var ollamaDownloadProgress: (status: String, completed: Int64, total: Int64) = ("", 0, 0)

    // Magpie 专属端口输入（从旧页面平移保留）
    @State private var magpiePortText: String = "\(MagpieEndpointHelper.defaultPort)"

    private var effectiveProtocolType: AIProtocolType {
        legacyProtocol ?? protocolKind.protocolType
    }

    private var isOllama: Bool { effectiveProtocolType == .ollama }
    private var isMagpie: Bool { effectiveProtocolType == .magpie }
    private var isStandardFourTab: Bool { legacyProtocol == nil }

    private var filteredModels: [String] {
        let query = modelFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = fetchedModels
        guard !query.isEmpty else { return base }
        return base.filter { $0.lowercased().contains(query) }
    }

    private var modelsToTest: [String] {
        var list = fetchedModels.filter { pickedModels.contains($0) }
        let manual = defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !manual.isEmpty && !list.contains(manual) {
            list.insert(manual, at: 0)
        }
        return list
    }

    private var hasFailedModelTests: Bool {
        modelResults.values.contains { !$0.isOK }
    }

    private var canSave: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEndpoint = effectiveEndpointForRequest
        if trimmedName.isEmpty || trimmedEndpoint.isEmpty { return false }
        if effectiveProtocolType.requiresAPIKey && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        return true
    }

    private var effectiveEndpointForRequest: String {
        if !effectiveProtocolType.endpointEditable, let fixed = effectiveProtocolType.defaultEndpoint {
            return fixed
        }
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return effectiveProtocolType.defaultEndpoint ?? ""
    }

    var body: some View {
        NavigationStack {
            Form {
                basicInfoSection
                connectionAndProbeSection
                modelsSection
                timeoutSection
            }
            .formStyle(.grouped)
            .navigationTitle(
                profile == nil
                    ? NSLocalizedString("ai.provider.add.title", comment: "添加 AI Provider")
                    : NSLocalizedString("ai.provider.edit.title", comment: "编辑 AI Provider")
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("ai.common.cancel", comment: ""), action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(NSLocalizedString("ai.common.save", comment: ""), action: saveProfile)
                        .disabled(!canSave)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(minWidth: 640, minHeight: 580)
        .onAppear(perform: loadInitialState)
    }

    // MARK: - 1. 基本信息 & 协议选择

    @ViewBuilder
    private var basicInfoSection: some View {
        Section {
            TextField(
                NSLocalizedString("ai.service.name", comment: ""),
                text: $name,
                prompt: Text(NSLocalizedString("ai.provider.name.placeholder", comment: ""))
            )
            .textFieldStyle(.roundedBorder)

            if isStandardFourTab {
                VStack(alignment: .leading, spacing: 6) {
                    Text(NSLocalizedString("ai.service.protocol", comment: ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $protocolKind) {
                        ForEach(ProviderProtocolKind.allCases) { kind in
                            Text(NSLocalizedString(kind.titleKey, comment: "")).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .onChange(of: protocolKind) { oldKind, newKind in
                        guard oldKind != newKind else { return }
                        if !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            endpoint = AIVendorProbe.respellURL(endpoint, to: newKind)
                        }
                        endpointCheck = nil
                    }
                }
            } else if let legacy = legacyProtocol {
                HStack {
                    Label(legacy.displayName, systemImage: legacy.iconName)
                        .font(.subheadline)
                    Spacer()
                    if legacy != .ollama && legacy != .magpie {
                        Button(NSLocalizedString("ai.provider.legacy.switch_standard", comment: "")) {
                            legacyProtocol = nil
                            protocolKind = .chat
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                }
                if legacy != .ollama && legacy != .magpie {
                    Text(NSLocalizedString("ai.provider.legacy.notice", comment: ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(NSLocalizedString("ai.provider.set_default_toggle", comment: ""), isOn: $isDefault)
        } header: {
            Text(NSLocalizedString("ai.service.section.basic", comment: ""))
        }
    }

    // MARK: - 2. 连接配置、端点检查与四协议探测

    @ViewBuilder
    private var connectionAndProbeSection: some View {
        Section {
            if isMagpie {
                magpiePortField
            }

            // Base URL 输入框
            if effectiveProtocolType.endpointEditable {
                let placeholder = isStandardFourTab
                    ? NSLocalizedString(protocolKind.urlHintKey, comment: "")
                    : (effectiveProtocolType.defaultEndpoint ?? "https://api.example.com/v1")
                TextField(
                    NSLocalizedString("ai.service.endpoint", comment: ""),
                    text: $endpoint,
                    prompt: Text(placeholder)
                )
                .textFieldStyle(.roundedBorder)
                .onChange(of: endpoint) { _, newValue in
                    endpointCheck = nil
                    if isMagpie {
                        let extracted = "\(MagpieEndpointHelper.extractPort(from: newValue))"
                        if !magpiePortText.isEmpty && extracted != magpiePortText {
                            magpiePortText = extracted
                        }
                    }
                }
            } else {
                LabeledContent(NSLocalizedString("ai.service.endpoint", comment: "")) {
                    Text(effectiveEndpointForRequest)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }

            // API Key（Ollama 隐藏，Magpie 可选）
            if effectiveProtocolType.requiresAPIKey || isMagpie {
                apiKeyField
            }

            // 探测动作栏：检查端点 + 检测协议（非 Ollama 展示四协议探测）
            HStack(spacing: 10) {
                Button(action: runEndpointCheck) {
                    HStack(spacing: 6) {
                        if isCheckingEndpoint {
                            ProgressView().scaleEffect(0.65)
                        } else {
                            Image(systemName: "checkmark.shield")
                        }
                        Text(NSLocalizedString("ai.provider.check.endpoint", comment: ""))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isCheckingEndpoint || effectiveEndpointForRequest.isEmpty)

                if !isOllama {
                    Button(action: runDetectProtocols) {
                        HStack(spacing: 6) {
                            if isDetectingProtocols {
                                ProgressView().scaleEffect(0.65)
                            } else {
                                Image(systemName: "dot.radiowaves.left.and.right")
                            }
                            Text(NSLocalizedString("ai.provider.detect", comment: ""))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isDetectingProtocols || effectiveEndpointForRequest.isEmpty)
                }

                Spacer()
            }

            // 端点可用性检查结果
            if let check = endpointCheck {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: verdictIcon(check.verdict))
                        .foregroundStyle(verdictColor(check.verdict))
                        .font(.caption)
                    Text(AIProviderFormatting.endpointSummary(for: check))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 2)
            }

            // 四协议并发探测结果卡片
            if !protocolProbes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(protocolProbes) { probe in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: probe.isOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(probe.isOK ? .green : .red)
                                .font(.caption)
                            Text(NSLocalizedString(probe.kind.titleKey, comment: ""))
                                .font(.caption)
                                .fontWeight(.medium)
                                .frame(width: 120, alignment: .leading)
                            Text(probe.baseURL)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if probe.isOK {
                                Text(AIProviderFormatting.latency(probe.latencyMs))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.green)
                            } else {
                                let statusPrefix = probe.statusCode.map { "\($0) · " } ?? ""
                                Text(statusPrefix + (probe.errorMessage ?? ""))
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                                    .lineLimit(1)
                                    .help(statusPrefix + (probe.errorMessage ?? ""))
                            }
                        }
                    }

                    let working = protocolProbes.filter(\.isOK)
                    if !working.isEmpty {
                        HStack {
                            Button(NSLocalizedString("ai.provider.use.detected", comment: "")) {
                                applyDetectedProtocols(working)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            Spacer()
                        }
                        .padding(.top, 2)
                    } else if let detectNotice {
                        Text(detectNotice)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(10)
                .background(Color.secondary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            } else if let detectNotice {
                Text(detectNotice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text(NSLocalizedString("ai.service.section.connection", comment: ""))
        } footer: {
            connectionFooterText
        }
    }

    // MARK: - 3. 模型管理区（Ollama 本地下载 / 远端与 Magpie 拉取+勾选+逐模型测试）

    @ViewBuilder
    private var modelsSection: some View {
        Section {
            if isOllama {
                ollamaModelSection
            } else {
                remoteModelSection
            }
        } header: {
            Text(NSLocalizedString("ai.provider.section.models", comment: ""))
        }
    }

    @ViewBuilder
    private var remoteModelSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(
                NSLocalizedString("ai.model.default", comment: ""),
                text: $defaultModel,
                prompt: Text(NSLocalizedString("ai.model.default.prompt", comment: ""))
            )
            .textFieldStyle(.roundedBorder)

            // 获取模型 / 测试模型 按钮行
            HStack(spacing: 8) {
                Button(action: runFetchModels) {
                    HStack(spacing: 6) {
                        if isFetchingModels {
                            ProgressView().scaleEffect(0.65)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text(
                            isMagpie
                                ? NSLocalizedString("ai.magpie.fetch.models", comment: "")
                                : NSLocalizedString("ai.provider.fetch.models", comment: "")
                        )
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isFetchingModels || effectiveEndpointForRequest.isEmpty)

                Button(action: runTestModels) {
                    HStack(spacing: 6) {
                        if isTestingModels {
                            ProgressView().scaleEffect(0.65)
                        } else {
                            Image(systemName: "play.circle")
                        }
                        Text(NSLocalizedString("ai.provider.test.models", comment: ""))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isTestingModels || modelsToTest.isEmpty || effectiveEndpointForRequest.isEmpty)

                if hasFailedModelTests {
                    Button(NSLocalizedString("ai.provider.test.keep.working", comment: "")) {
                        keepWorkingModelsOnly()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Spacer()
            }

            if let fetchingError {
                Text(fetchingError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if let modelTestSummary {
                Text(modelTestSummary)
                    .font(.caption)
                    .foregroundStyle(hasFailedModelTests ? .orange : .green)
            }

            // 已拉取的模型列表（带过滤 + Pick all / Pick none + 勾选 + 状态点）
            if !fetchedModels.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        if fetchedModels.count > 12 {
                            TextField(
                                NSLocalizedString("ai.provider.models.filter", comment: ""),
                                text: $modelFilter
                            )
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                        }
                        Spacer()
                        Button(NSLocalizedString("ai.provider.models.pick_all", comment: "")) {
                            for m in filteredModels { pickedModels.insert(m) }
                        }
                        .buttonStyle(.link)
                        .font(.caption)

                        Button(NSLocalizedString("ai.provider.models.pick_none", comment: "")) {
                            for m in filteredModels { pickedModels.remove(m) }
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }

                    let visibleModels = Array(filteredModels.prefix(120))
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 150, maximum: 260), spacing: 8)],
                            alignment: .leading,
                            spacing: 8
                        ) {
                            ForEach(visibleModels, id: \.self) { model in
                                remoteModelChip(model)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(maxHeight: 190)
                }
            } else if !effectiveProtocolType.recommendedModels.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(NSLocalizedString("ai.model.recommended", comment: ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(effectiveProtocolType.recommendedModels, id: \.self) { model in
                                Button {
                                    defaultModel = model
                                    pickedModels.insert(model)
                                } label: {
                                    let selected = defaultModel == model
                                    Text(model)
                                        .font(.caption)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            Capsule().fill(selected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1))
                                        )
                                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func remoteModelChip(_ model: String) -> some View {
        let isDefaultModel = defaultModel == model
        let isPicked = pickedModels.contains(model)
        let testOutcome = modelResults[model]

        HStack(spacing: 6) {
            Button {
                if isPicked {
                    pickedModels.remove(model)
                } else {
                    pickedModels.insert(model)
                }
            } label: {
                Image(systemName: isPicked ? "checkmark.square.fill" : "square")
                    .font(.caption)
                    .foregroundStyle(isPicked ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)

            Button {
                defaultModel = model
                pickedModels.insert(model)
            } label: {
                HStack(spacing: 5) {
                    if let testOutcome {
                        Circle()
                            .fill(testOutcome.isOK ? Color.green : Color.red)
                            .frame(width: 7, height: 7)
                    }
                    Text(model)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(isDefaultModel ? Color.accentColor : Color.primary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isDefaultModel ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isDefaultModel ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1)
        )
        .help(modelChipTooltip(model: model, outcome: testOutcome))
    }

    private func modelChipTooltip(model: String, outcome: ModelProbeResult?) -> String {
        guard let outcome else { return model }
        let protoName = NSLocalizedString(outcome.kind.titleKey, comment: "")
        if outcome.isOK {
            return "\(model) · \(protoName) · \(AIProviderFormatting.latency(outcome.latencyMs))"
        }
        let codePart = outcome.statusCode.map { "HTTP \($0) · " } ?? ""
        return "\(model) · \(protoName) · \(codePart)\(outcome.errorMessage ?? "")"
    }

    // MARK: - 4. 超时配置

    @ViewBuilder
    private var timeoutSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(NSLocalizedString("ai.service.timeout", comment: ""))
                    Spacer()
                    Text(String(format: NSLocalizedString("ai.service.timeout.format", comment: "%.1f 秒"), timeout))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $timeout, in: 2.0...180.0, step: 0.5)
                if !isOllama {
                    Text(NSLocalizedString("ai.service.timeout.hint", comment: ""))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    // MARK: - 复用子组件：API Key / Magpie 端口 / Ollama 下载区

    @ViewBuilder
    private var apiKeyField: some View {
        let promptText = isMagpie
            ? NSLocalizedString("ai.magpie.apikey.optional", comment: "")
            : NSLocalizedString("ai.service.apikey.prompt", comment: "")
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Group {
                    if isAPIKeyVisible {
                        TextField(NSLocalizedString("ai.service.apikey", comment: ""), text: $apiKey, prompt: Text(promptText))
                            .autocorrectionDisabled()
                    } else {
                        SecureField(NSLocalizedString("ai.service.apikey", comment: ""), text: $apiKey, prompt: Text(promptText))
                    }
                }
                .textFieldStyle(.roundedBorder)

                Button {
                    isAPIKeyVisible.toggle()
                } label: {
                    Image(systemName: isAPIKeyVisible ? "eye.slash" : "eye")
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                }
                .buttonStyle(.plain)
                .help(isAPIKeyVisible ? NSLocalizedString("ai.service.apikey.hide", comment: "") : NSLocalizedString("ai.service.apikey.show", comment: ""))
            }

            if let apiKeyURL = effectiveProtocolType.apiKeyApplicationURL {
                Button {
                    openURL(apiKeyURL)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "link").font(.caption)
                        Text(NSLocalizedString("ai.service.apply_apikey", comment: "")).font(.caption)
                    }
                    .foregroundStyle(.blue)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var magpiePortField: some View {
        HStack(spacing: 8) {
            TextField(
                NSLocalizedString("ai.magpie.port", comment: ""),
                text: $magpiePortText,
                prompt: Text(verbatim: "\(MagpieEndpointHelper.defaultPort)")
            )
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 180)
            .onChange(of: magpiePortText) { _, newValue in
                let digitsOnly = newValue.filter(\.isNumber)
                if digitsOnly != newValue {
                    magpiePortText = digitsOnly
                    return
                }
                if let port = Int(digitsOnly), (1...65535).contains(port) {
                    let updated = MagpieEndpointHelper.replacingPort(in: endpoint, with: port)
                    if updated != endpoint {
                        endpoint = updated
                    }
                }
            }

            if magpiePortText != "\(MagpieEndpointHelper.defaultPort)" {
                Button(NSLocalizedString("ai.magpie.port.reset", comment: "")) {
                    magpiePortText = "\(MagpieEndpointHelper.defaultPort)"
                    endpoint = MagpieEndpointHelper.replacingPort(in: endpoint, with: MagpieEndpointHelper.defaultPort)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Spacer()

            Button {
                openURL(MagpieEndpointHelper.homepageURL)
            } label: {
                Label("getmagpie.ai", systemImage: "arrow.up.right.square")
                    .font(.caption)
            }
            .buttonStyle(.link)
        }
    }

    @ViewBuilder
    private var ollamaModelSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(
                NSLocalizedString("ai.model.name", comment: ""),
                text: $defaultModel,
                prompt: Text(NSLocalizedString("ai.model.example", comment: ""))
            )
            .textFieldStyle(.roundedBorder)

            Button(action: fetchOllamaModels) {
                HStack(spacing: 6) {
                    if isFetchingModels {
                        ProgressView().scaleEffect(0.65)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(NSLocalizedString("ai.fetch.models", comment: ""))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isFetchingModels || effectiveEndpointForRequest.isEmpty)
            .help(NSLocalizedString("ai.fetch.models.help", comment: ""))

            if let fetchingError {
                Text(fetchingError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if !downloadedOllamaModels.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(NSLocalizedString("ai.ollama.models.downloaded", comment: ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(downloadedOllamaModels) { model in
                                let isSelected = defaultModel == model.name
                                Button { defaultModel = model.name } label: {
                                    HStack(spacing: 4) {
                                        Text(model.name).font(.caption)
                                        Text("(\(model.formattedSize))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule().fill(isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1))
                                    )
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if !availableOllamaLibraryModels.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(NSLocalizedString("ai.ollama.models.available", comment: ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(availableOllamaLibraryModels) { model in
                                ollamaLibraryChip(model)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if let downloading = downloadingOllamaModel {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.7)
                    Text("\(downloading): \(ollamaDownloadProgress.status)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if ollamaDownloadProgress.total > 0 {
                        Text("\(formatBytes(ollamaDownloadProgress.completed)) / \(formatBytes(ollamaDownloadProgress.total))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func ollamaLibraryChip(_ model: OllamaModelInfo) -> some View {
        let isSelected = defaultModel == model.name
        let isDownloading = downloadingOllamaModel == model.name
        HStack(spacing: 4) {
            Button { defaultModel = model.name } label: {
                HStack(spacing: 4) {
                    Text(model.name).font(.caption)
                    if let param = model.parameterSize {
                        Text("(\(param))").font(.caption2).foregroundStyle(.tertiary)
                    }
                    Text("· \(model.formattedSize)").font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.08))
                )
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.plain)

            Button { pullOllamaModel(model.name) } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(isDownloading ? Color.secondary : Color.accentColor)
            }
            .buttonStyle(.plain)
            .disabled(isDownloading || downloadingOllamaModel != nil)
        }
    }

    @ViewBuilder
    private var connectionFooterText: some View {
        if effectiveProtocolType == .someIM {
            Text(NSLocalizedString("ai.service.footer.someim", comment: ""))
        } else if effectiveProtocolType == .gemini {
            Text(NSLocalizedString("ai.service.footer.gemini", comment: ""))
        } else if isMagpie {
            Text(NSLocalizedString("ai.service.footer.magpie", comment: ""))
        } else {
            Text(NSLocalizedString("ai.service.footer.default", comment: ""))
        }
    }

    // MARK: - 生命周期与动作

    private func loadInitialState() {
        if let profile {
            name = profile.name
            endpoint = profile.endpoint
            apiKey = profile.apiKey
            defaultModel = profile.defaultModel
            timeout = profile.timeout
            isDefault = profile.isDefault
            if !profile.availableModels.isEmpty {
                fetchedModels = profile.availableModels
                pickedModels = Set(profile.availableModels)
            }
            let trimmedDefault = profile.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedDefault.isEmpty {
                pickedModels.insert(trimmedDefault)
            }
            if let mapped = ProviderProtocolKind(protocolType: profile.protocolType) {
                legacyProtocol = nil
                protocolKind = mapped
            } else {
                legacyProtocol = profile.protocolType
                protocolKind = .chat
            }
            if profile.protocolType == .magpie {
                magpiePortText = "\(MagpieEndpointHelper.extractPort(from: profile.endpoint))"
                fetchMagpieOrRemoteModelsIfEmpty()
            } else if profile.protocolType == .ollama {
                fetchOllamaModels()
            }
        } else if let presetProtocol {
            name = presetProtocol.displayName
            endpoint = presetProtocol.defaultEndpoint ?? ""
            defaultModel = presetProtocol.recommendedModels.first ?? ""
            timeout = presetProtocol.defaultTimeout
            isDefault = UserPreferences.shared.aiServiceProfiles.isEmpty
            if let mapped = ProviderProtocolKind(protocolType: presetProtocol) {
                legacyProtocol = nil
                protocolKind = mapped
            } else {
                legacyProtocol = presetProtocol
                protocolKind = .chat
            }
            if presetProtocol == .magpie {
                magpiePortText = "\(MagpieEndpointHelper.defaultPort)"
            } else if presetProtocol == .ollama {
                fetchOllamaModels()
            }
        } else {
            legacyProtocol = nil
            protocolKind = .chat
            endpoint = ""
            timeout = AIProtocolType.openAI.defaultTimeout
            isDefault = UserPreferences.shared.aiServiceProfiles.isEmpty
        }
    }

    private func runEndpointCheck() {
        isCheckingEndpoint = true
        endpointCheck = nil
        let currentEndpoint = effectiveEndpointForRequest
        let currentKey = apiKey
        let kind = currentProbeKind

        Task {
            if isOllama {
                let start = CFAbsoluteTimeGetCurrent()
                do {
                    let ok = try await OllamaService.shared.testConnection(
                        endpoint: currentEndpoint,
                        apiToken: currentKey.isEmpty ? nil : currentKey
                    )
                    let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
                    await MainActor.run {
                        endpointCheck = EndpointCheckResult(
                            url: currentEndpoint,
                            verdict: ok ? .ok : .failed,
                            statusCode: ok ? 200 : nil,
                            latencyMs: ms,
                            message: ok ? nil : NSLocalizedString("ai.service.test.error.cannot_connect", comment: "")
                        )
                        isCheckingEndpoint = false
                    }
                } catch {
                    let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
                    await MainActor.run {
                        endpointCheck = EndpointCheckResult(
                            url: currentEndpoint,
                            verdict: .failed,
                            statusCode: nil,
                            latencyMs: ms,
                            message: error.localizedDescription
                        )
                        isCheckingEndpoint = false
                    }
                }
                return
            }

            let result = await AIVendorProbeService.shared.checkEndpoint(
                baseURL: currentEndpoint,
                apiKey: currentKey,
                kind: kind
            )
            await MainActor.run {
                endpointCheck = result
                isCheckingEndpoint = false
            }
        }
    }

    private func runDetectProtocols() {
        isDetectingProtocols = true
        protocolProbes = []
        detectNotice = nil
        let currentEndpoint = effectiveEndpointForRequest
        let currentKey = apiKey
        let explicit = defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let pool = Array(pickedModels).sorted() + fetchedModels

        Task {
            let results = await AIVendorProbeService.shared.detectProtocols(
                baseURL: currentEndpoint,
                apiKey: currentKey,
                explicitModel: explicit.isEmpty ? nil : explicit,
                candidateModels: pool
            )
            await MainActor.run {
                protocolProbes = results
                if !results.contains(where: \.isOK) {
                    detectNotice = NSLocalizedString("ai.provider.detect.none", comment: "")
                }
                isDetectingProtocols = false
            }
        }
    }

    private func applyDetectedProtocols(_ working: [ProtocolProbeResult]) {
        // 如果当前协议可用则保留当前，否则切到第一个可用协议
        let chosen = working.first(where: { $0.kind == protocolKind }) ?? working[0]
        if isStandardFourTab {
            protocolKind = chosen.kind
        }
        if effectiveProtocolType.endpointEditable {
            endpoint = chosen.baseURL
        }
        if defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let model = chosen.model {
            defaultModel = model
        }
    }

    private func runFetchModels() {
        isFetchingModels = true
        fetchingError = nil
        let currentEndpoint = effectiveEndpointForRequest
        let currentKey = apiKey
        let kind = currentProbeKind

        Task {
            do {
                let models: [String]
                if isMagpie {
                    models = try await OllamaService.shared.fetchOpenAICompatibleModels(
                        endpoint: currentEndpoint,
                        apiToken: currentKey.isEmpty ? nil : currentKey
                    )
                } else {
                    models = try await AIVendorProbeService.shared.fetchModels(
                        baseURL: currentEndpoint,
                        apiKey: currentKey,
                        kind: kind
                    )
                }
                await MainActor.run {
                    fetchedModels = models
                    // 合并保留已手输或原先勾选的模型
                    if !defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        pickedModels.insert(defaultModel.trimmingCharacters(in: .whitespacesAndNewlines))
                    } else if let first = models.first {
                        defaultModel = first
                        pickedModels.insert(first)
                    }
                    isFetchingModels = false
                }
            } catch {
                await MainActor.run {
                    fetchingError = error.localizedDescription
                    isFetchingModels = false
                }
            }
        }
    }

    private func fetchMagpieOrRemoteModelsIfEmpty() {
        guard fetchedModels.isEmpty else { return }
        runFetchModels()
    }

    private func runTestModels() {
        let targets = modelsToTest
        guard !targets.isEmpty else { return }
        isTestingModels = true
        modelTestSummary = nil
        let currentEndpoint = effectiveEndpointForRequest
        let currentKey = apiKey
        let kind = currentProbeKind

        Task {
            let results = await AIVendorProbeService.shared.testModels(
                models: targets,
                baseURL: currentEndpoint,
                apiKey: currentKey,
                kind: kind
            )
            await MainActor.run {
                for r in results {
                    modelResults[r.model] = r
                }
                let failedCount = results.filter { !$0.isOK }.count
                if failedCount == 0 {
                    modelTestSummary = String(
                        format: NSLocalizedString("ai.provider.test.summary.all_ok", comment: ""),
                        results.count
                    )
                } else {
                    modelTestSummary = String(
                        format: NSLocalizedString("ai.provider.test.summary", comment: ""),
                        failedCount,
                        results.count
                    )
                }
                isTestingModels = false
            }
        }
    }

    private func keepWorkingModelsOnly() {
        let failed = Set(modelResults.values.filter { !$0.isOK }.map(\.model))
        pickedModels.subtract(failed)
        if failed.contains(defaultModel),
           let firstOK = fetchedModels.first(where: { pickedModels.contains($0) }) ?? modelResults.values.first(where: \.isOK)?.model {
            defaultModel = firstOK
        }
    }

    private func fetchOllamaModels() {
        isFetchingModels = true
        fetchingError = nil
        let currentEndpoint = effectiveEndpointForRequest
        let currentKey = apiKey
        Task {
            do {
                let models = try await OllamaService.shared.fetchModelsWithDetails(
                    endpoint: currentEndpoint,
                    apiToken: currentKey.isEmpty ? nil : currentKey
                )
                let downloadedNames = Set(models.map { $0.name.lowercased() })
                let available = OllamaLibrary.availableModels(excludingDownloaded: downloadedNames)
                await MainActor.run {
                    downloadedOllamaModels = models
                    availableOllamaLibraryModels = available
                    isFetchingModels = false
                }
            } catch {
                await MainActor.run {
                    fetchingError = error.localizedDescription
                    isFetchingModels = false
                }
            }
        }
    }

    private func pullOllamaModel(_ model: String) {
        guard downloadingOllamaModel == nil else { return }
        downloadingOllamaModel = model
        ollamaDownloadProgress = ("", 0, 0)
        let currentEndpoint = effectiveEndpointForRequest
        let currentKey = apiKey
        Task {
            do {
                try await OllamaService.shared.pullModel(
                    endpoint: currentEndpoint,
                    model: model,
                    apiToken: currentKey.isEmpty ? nil : currentKey
                ) { status, completed, total in
                    ollamaDownloadProgress = (status, completed, total)
                }
                await MainActor.run {
                    downloadingOllamaModel = nil
                    defaultModel = model
                    fetchOllamaModels()
                }
            } catch {
                await MainActor.run {
                    downloadingOllamaModel = nil
                    fetchingError = error.localizedDescription
                }
            }
        }
    }

    private var currentProbeKind: ProviderProtocolKind {
        if isStandardFourTab { return protocolKind }
        if let mapped = ProviderProtocolKind(protocolType: effectiveProtocolType) {
            return mapped
        }
        return .chat
    }

    private func saveProfile() {
        let finalProtocol = effectiveProtocolType
        let finalEndpoint: String
        if !finalProtocol.endpointEditable {
            finalEndpoint = finalProtocol.defaultEndpoint ?? ""
        } else if isStandardFourTab {
            finalEndpoint = AIVendorProbe.normalizeBase(endpoint, for: protocolKind)
        } else {
            finalEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDefaultModel = defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedModels = resolvedAvailableModels(defaultModel: trimmedDefaultModel)
        let saved = AIServiceProfile(
            id: profile?.id ?? UUID(),
            name: trimmedName.isEmpty ? finalProtocol.displayName : trimmedName,
            protocolType: finalProtocol,
            endpoint: finalEndpoint,
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            defaultModel: trimmedDefaultModel,
            availableModels: savedModels,
            timeout: timeout,
            isDefault: isDefault,
            createdAt: profile?.createdAt ?? Date(),
            updatedAt: Date()
        )

        onSave(saved)
    }

    private func resolvedAvailableModels(defaultModel: String) -> [String] {
        var ordered: [String] = []
        func appendUnique(_ item: String) {
            let clean = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && !ordered.contains(clean) {
                ordered.append(clean)
            }
        }

        if isOllama {
            if !downloadedOllamaModels.isEmpty {
                for model in downloadedOllamaModels {
                    appendUnique(model.name)
                }
            } else if let existing = profile?.availableModels {
                for model in existing {
                    appendUnique(model)
                }
            }
        } else if !fetchedModels.isEmpty {
            let pickedOrdered = fetchedModels.filter { pickedModels.contains($0) }
            let source = pickedOrdered.isEmpty ? fetchedModels : pickedOrdered
            for model in source {
                appendUnique(model)
            }
        } else if !pickedModels.isEmpty {
            for model in pickedModels.sorted() {
                appendUnique(model)
            }
        } else if let existing = profile?.availableModels {
            for model in existing {
                appendUnique(model)
            }
        }

        if !ordered.isEmpty && !defaultModel.isEmpty {
            appendUnique(defaultModel)
        }
        return ordered
    }

    private func openURL(_ urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.includesUnit = true
        return formatter.string(fromByteCount: bytes)
    }

    private func verdictIcon(_ verdict: ProbeVerdict) -> String {
        switch verdict {
        case .ok: return "checkmark.circle.fill"
        case .reachable: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }

    private func verdictColor(_ verdict: ProbeVerdict) -> Color {
        switch verdict {
        case .ok: return .green
        case .reachable: return .orange
        case .failed: return .red
        }
    }
}

// MARK: - 展示格式化工具

enum AIProviderFormatting {
    static func latency(_ ms: Int) -> String {
        if ms < 1000 {
            return "\(ms) ms"
        }
        return String(format: "%.1f s", Double(ms) / 1000.0)
    }

    static func endpointSummary(for result: EndpointCheckResult) -> String {
        let took = latency(result.latencyMs)
        switch result.verdict {
        case .ok:
            return String(format: NSLocalizedString("ai.provider.check.ok", comment: ""), took)
        case .reachable:
            let code = result.statusCode ?? 0
            let detail = result.message ?? ""
            if detail.isEmpty {
                return String(format: NSLocalizedString("ai.provider.check.auth_error", comment: ""), code, took)
            }
            return String(format: NSLocalizedString("ai.provider.check.auth_error_detail", comment: ""), code, detail, took)
        case .failed:
            if let code = result.statusCode {
                let detail = result.message ?? ""
                return detail.isEmpty ? "HTTP \(code)" : "HTTP \(code) · \(detail)"
            }
            return result.message ?? NSLocalizedString("ai.service.test.error.cannot_connect", comment: "")
        }
    }
}
