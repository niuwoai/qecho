//
//  MCPSettingsView.swift
//  fastv
//
//  设置 - stdio MCP 服务：开关、读写权限控制、客户端配置片段一键复制、握手自检与可用工具清单。
//

import AppKit
import SwiftUI

struct MCPSettingsView: View {
    @ObservedObject private var preferences = UserPreferences.shared
    @ObservedObject private var experiencePreferences = InputExperiencePreferences.shared
    @ObservedObject private var bridgeServer = MCPAppBridgeServer.shared

    @State private var selectedFormat: MCPClientSnippetFormat = .json
    @State private var copiedConfig = false
    @State private var copiedCommand = false
    @State private var isTestingHandshake = false
    @State private var selfTestResult: MCPSelfTestResult?

    private var executablePath: String {
        MCPSetupHelper.executablePath
    }

    private var currentSnippet: String {
        MCPSetupHelper.configSnippet(for: selectedFormat, executablePath: executablePath)
    }

    var body: some View {
        Form {
            serviceSection
            clientSetupSection
            capabilitiesSection
        }
        .settingsFormStyle()
    }

    // MARK: - 服务开关与状态

    private var serviceSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Toggle("mcp.settings.enable", isOn: $preferences.enableStdioMCP)
                Text("mcp.settings.enable.hint")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle("mcp.settings.allowWrite", isOn: $preferences.mcpAllowWrite)
                    .disabled(!preferences.enableStdioMCP)
                Text("mcp.settings.allowWrite.hint")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            LabeledContent("mcp.settings.bridgeStatus") {
                HStack(spacing: 6) {
                    Circle()
                        .fill(bridgeStatusColor)
                        .frame(width: 8, height: 8)
                    Text(bridgeStatusText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            LabeledContent("mcp.settings.command") {
                HStack(spacing: 8) {
                    Text("\(executablePath) --mcp")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)

                    Button {
                        copyToPasteboard("\"\(executablePath)\" --mcp")
                        copiedCommand = true
                        resetFlagAfterDelay { copiedCommand = false }
                    } label: {
                        Image(systemName: copiedCommand ? "checkmark.circle.fill" : "doc.on.doc")
                            .foregroundStyle(copiedCommand ? .green : .secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(Text("mcp.settings.copyCommand"))
                }
            }

            if !experiencePreferences.retainAudio {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.blue)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("mcp.settings.audioArchiveTip")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("mcp.settings.enableAudioArchive") {
                            experiencePreferences.retainAudio = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("mcp.settings.section.service")
        }
    }

    private var bridgeStatusColor: Color {
        if !preferences.enableStdioMCP {
            return .secondary
        }
        return bridgeServer.isListening ? .green : .orange
    }

    private var bridgeStatusText: LocalizedStringKey {
        if !preferences.enableStdioMCP {
            return "mcp.settings.bridgeStatus.disabled"
        }
        return bridgeServer.isListening
            ? "mcp.settings.bridgeStatus.live"
            : "mcp.settings.bridgeStatus.standalone"
    }

    // MARK: - 客户端配置片段与自检

    private var clientSetupSection: some View {
        Section {
            Picker("mcp.settings.clientFormat", selection: $selectedFormat) {
                Text("mcp.settings.format.json").tag(MCPClientSnippetFormat.json)
                Text("mcp.settings.format.claudeCode").tag(MCPClientSnippetFormat.claudeCode)
                Text("mcp.settings.format.codex").tag(MCPClientSnippetFormat.codex)
            }
            .pickerStyle(.segmented)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(currentSnippet)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    .allowsHitTesting(false)
            }

            HStack(spacing: 10) {
                Button {
                    copyToPasteboard(currentSnippet)
                    copiedConfig = true
                    resetFlagAfterDelay { copiedConfig = false }
                } label: {
                    Label(
                        copiedConfig
                            ? NSLocalizedString("mcp.settings.copied", comment: "")
                            : NSLocalizedString("mcp.settings.copyConfig", comment: ""),
                        systemImage: copiedConfig ? "checkmark.circle.fill" : "doc.on.doc"
                    )
                }
                .buttonStyle(.borderedProminent)

                Button {
                    runSelfTest()
                } label: {
                    if isTestingHandshake {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("mcp.settings.selfTesting")
                        }
                    } else {
                        Label("mcp.settings.selfTest", systemImage: "bolt.horizontal.circle")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isTestingHandshake)

                Spacer(minLength: 0)
            }

            if let result = selfTestResult {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: result.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(result.succeeded ? .green : .red)
                        .padding(.top, 1)
                    if result.succeeded {
                        Text(
                            String(
                                format: NSLocalizedString("mcp.settings.selfTest.success", comment: ""),
                                result.protocolVersion ?? "-",
                                result.toolCount,
                                result.resourceCount,
                                result.elapsedMilliseconds
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    } else {
                        Text(result.errorMessage ?? NSLocalizedString("mcp.settings.selfTest.failed", comment: ""))
                            .font(.caption)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }
            }
        } header: {
            Text("mcp.settings.section.clientSetup")
        } footer: {
            Text("mcp.settings.clientSetup.footer")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 能力清单

    private var capabilitiesSection: some View {
        Section {
            ForEach(MCPToolCategory.allCases) { category in
                let tools = MCPToolCatalog.allItems.filter { $0.category == category }
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(tools) { item in
                            HStack(alignment: .top, spacing: 8) {
                                Text(item.name)
                                    .font(.system(.caption, design: .monospaced).weight(.medium))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)

                                Spacer(minLength: 8)

                                accessBadge(requiresWrite: item.requiresWriteAccess)
                            }
                            Text(item.definition.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if item.id != tools.last?.id {
                                Divider()
                            }
                        }
                    }
                    .padding(.vertical, 6)
                } label: {
                    HStack {
                        Text(categoryTitle(category))
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(String(format: NSLocalizedString("mcp.settings.toolCount", comment: ""), tools.count))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(MCPToolCatalog.staticResources, id: \.uri) { res in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(res.uri)
                                .font(.system(.caption, design: .monospaced).weight(.medium))
                                .textSelection(.enabled)
                            Text(res.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(MCPToolCatalog.resourceTemplates, id: \.uriTemplate) { tpl in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tpl.uriTemplate)
                                .font(.system(.caption, design: .monospaced).weight(.medium))
                                .textSelection(.enabled)
                            Text(tpl.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 6)
            } label: {
                HStack {
                    Text("mcp.settings.category.resources")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(
                        String(
                            format: NSLocalizedString("mcp.settings.resourceCount", comment: ""),
                            MCPToolCatalog.staticResources.count + MCPToolCatalog.resourceTemplates.count
                        )
                    )
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("mcp.settings.section.capabilities")
        }
    }

    private func categoryTitle(_ category: MCPToolCategory) -> LocalizedStringKey {
        switch category {
        case .voiceArchive: "mcp.settings.category.voiceArchive"
        case .aiHistory: "mcp.settings.category.aiHistory"
        case .aiProviders: "mcp.settings.category.aiProviders"
        case .settings: "mcp.settings.category.settings"
        }
    }

    private func accessBadge(requiresWrite: Bool) -> some View {
        let isBlocked = requiresWrite && (!preferences.enableStdioMCP || !preferences.mcpAllowWrite)
        let titleKey: LocalizedStringKey = requiresWrite ? "mcp.settings.badge.write" : "mcp.settings.badge.read"
        let color: Color = requiresWrite ? (isBlocked ? .secondary : .orange) : .green

        return Text(titleKey)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }

    // MARK: - Actions

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func resetFlagAfterDelay(_ action: @escaping () -> Void) {
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            action()
        }
    }

    private func runSelfTest() {
        isTestingHandshake = true
        selfTestResult = nil
        Task {
            let result = await MCPSetupHelper.runHandshakeSelfTest()
            isTestingHandshake = false
            selfTestResult = result
        }
    }
}

#Preview {
    MCPSettingsView()
}
