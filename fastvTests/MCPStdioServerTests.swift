//
//  MCPStdioServerTests.swift
//  fastvTests
//
//  全面覆盖 stdio MCP 协议分发、存档语音查询与 WAV 获取、转写历史、AI 校正前后历史、
//  AI Provider 增删改与活跃模型切换、应用设置读写以及权限开关。
//

import Foundation
import Testing
@testable import musetype

@Suite("stdio MCP 服务与工具集")
@MainActor
struct MCPStdioServerTests {

    @MainActor
    private struct TestFixture {
        let suiteName: String
        let defaults: UserDefaults
        let tempDir: URL
        let userPreferences: UserPreferences
        let experiencePreferences: InputExperiencePreferences
        let voiceArchive: VoiceEvaluationArchive
        let voiceHistory: VoiceInputHistoryManager
        let aiHistory: AIProcessingHistoryManager
        let contextProfiles: ContextProfileManager
        let commonMistakes: CommonMistakeManager
        let aiVocabulary: AIVocabularyManager
        let imeState: IMEBox
        let service: MCPToolService
        let dispatcher: MCPMessageDispatcher

        @MainActor
        final class IMEBox {
            var settings: IMESettings = .default
            var lastLanguageApplied: String?
        }

        init() throws {
            suiteName = "com.17push.musetype.mcp.test.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suiteName)!
            defaults.removePersistentDomain(forName: suiteName)

            tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("qecho-mcp-tests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

            defaults.set(true, forKey: "enableStdioMCP")
            defaults.set(true, forKey: "mcpAllowWrite")
            userPreferences = UserPreferences(defaults: defaults)
            defaults.set(true, forKey: "developerMode")
            experiencePreferences = InputExperiencePreferences(defaults: defaults)
            voiceArchive = VoiceEvaluationArchive(directory: tempDir.appendingPathComponent("VoiceEvaluation", isDirectory: true))
            voiceHistory = VoiceInputHistoryManager(
                databaseURL: tempDir.appendingPathComponent("voice_input_history.sqlite"),
                userDefaults: defaults
            )
            aiHistory = AIProcessingHistoryManager(
                databaseURL: tempDir.appendingPathComponent("ai_processing_history.sqlite")
            )
            contextProfiles = ContextProfileManager(defaults: defaults)
            commonMistakes = CommonMistakeManager(defaults: defaults)
            aiVocabulary = AIVocabularyManager(defaults: defaults)
            imeState = IMEBox()

            let box = imeState
            let imeBridge = MCPIMESettingsBridge(
                load: { box.settings },
                setSchema: { box.settings.schemaId = $0.rawValue },
                setUserDictEnabled: { box.settings.enableUserDict = $0 },
                setPageSize: { box.settings.candidatePageSize = $0 },
                setGlobalVoiceHotkeyEnabled: { box.settings.enableGlobalVoiceHotkey = $0 },
                setCandidateUsageRecording: { box.settings.recordCandidateUsage = $0 },
                setAppearance: { box.settings.candidateAppearance = $0 }
            )

            service = MCPToolService(
                userPreferences: userPreferences,
                experiencePreferences: experiencePreferences,
                voiceArchive: voiceArchive,
                voiceHistory: voiceHistory,
                aiHistory: aiHistory,
                contextProfiles: contextProfiles,
                commonMistakes: commonMistakes,
                aiVocabulary: aiVocabulary,
                defaults: defaults,
                imeBridge: imeBridge,
                applyInterfaceLanguage: { box.lastLanguageApplied = $0 }
            )

            let svc = service
            dispatcher = MCPMessageDispatcher(
                toolHandler: { name, args in
                    await MainActor.run { svc }.callTool(name: name, arguments: args)
                },
                resourceHandler: { uri in
                    try await MainActor.run { svc }.readResource(uri: uri)
                }
            )
        }

        func cleanup() {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func decodeToolJSON(_ result: MCPToolCallResult) throws -> [String: JSONValue] {
        #expect(result.isError == false)
        let text = try #require(result.content.first?.text)
        let data = try #require(text.data(using: .utf8))
        let value = try JSONDecoder().decode(JSONValue.self, from: data)
        return try #require(value.objectValue)
    }

    // MARK: - 1. CLI & Catalog Parity

    @Test("命令行触发标记识别与枚举清单一致性")
    func commandLineAndCatalogParity() {
        #expect(MCPCommandLine.shouldRunStdioServer(arguments: ["/Applications/QEcho.app/Contents/MacOS/QEcho", "--mcp"]) == true)
        #expect(MCPCommandLine.shouldRunStdioServer(arguments: ["QEcho", "--stdio-mcp"]) == true)
        #expect(MCPCommandLine.shouldRunStdioServer(arguments: ["QEcho", "mcp"]) == true)
        #expect(MCPCommandLine.shouldRunStdioServer(arguments: ["/Applications/QEcho.app/Contents/MacOS/QEcho"]) == false)
        #expect(MCPCommandLine.shouldRunStdioServer(arguments: ["QEcho", "--background"]) == false)

        #expect(Set(MCPToolCatalog.supportedProtocolTypes) == Set(AIProtocolType.allCases.map(\.rawValue)))
        #expect(Set(MCPToolCatalog.supportedSpeechModels) == Set(SpeechModelVariant.allCases.map(\.rawValue)))
        #expect(Set(MCPToolCatalog.supportedHotkeyTriggerModes) == Set(HotkeyTriggerMode.allCases.map(\.rawValue)))
        #expect(Set(MCPToolCatalog.supportedWaveformPositions) == Set(WaveformWindowPosition.allCases.map(\.rawValue)))
        #expect(Set(MCPToolCatalog.supportedWaveformStyles) == Set(WaveformWindowStyle.allCases.map(\.rawValue)))
        #expect(Set(MCPToolCatalog.supportedWaveformColorStyles) == Set(WaveformWindowColorStyle.allCases.map(\.rawValue)))
        #expect(Set(MCPToolCatalog.supportedAITriggers) == Set(VoiceAITrigger.allCases.map(\.rawValue)))
        #expect(Set(MCPToolCatalog.supportedAudioRetentionPolicies) == Set(AudioRetentionPolicy.allCases.map(\.rawValue)))
        #expect(Set(MCPToolCatalog.supportedIMESchemas) == Set(IMESchema.allCases.map(\.rawValue)))
        #expect(Set(MCPToolCatalog.supportedCandidatePresets) == Set(CandidatePreset.allCases.map(\.rawValue)))
    }

    // MARK: - 2. JSON-RPC Protocol Lifecycle

    @Test("MCP JSON-RPC 2.0 握手、通知静默、tools/list 与错误码")
    func jsonRPCLifecycle() async throws {
        let fixture = try TestFixture()
        defer { fixture.cleanup() }

        // initialize
        let initReplyRaw = try #require(
            await fixture.dispatcher.handleLine(
                #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1.0"}}}"#
            )
        )
        let initReply = try JSONDecoder().decode(MCPJSONRPCResponse.self, from: Data(initReplyRaw.utf8))
        #expect(initReply.id == .int(1))
        #expect(initReply.error == nil)
        #expect(initReply.result?.objectValue?["protocolVersion"]?.stringValue == "2025-06-18")
        #expect(initReply.result?.objectValue?["serverInfo"]?.objectValue?["name"]?.stringValue == "qecho")

        // notification -> nil
        let notifReply = await fixture.dispatcher.handleLine(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        #expect(notifReply == nil)

        // ping with string id
        let pingRaw = try #require(await fixture.dispatcher.handleLine(#"{"jsonrpc":"2.0","id":"req-ping","method":"ping"}"#))
        let pingReply = try JSONDecoder().decode(MCPJSONRPCResponse.self, from: Data(pingRaw.utf8))
        #expect(pingReply.id == .string("req-ping"))
        #expect(pingReply.error == nil)

        // tools/list
        let listRaw = try #require(await fixture.dispatcher.handleLine(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let listReply = try JSONDecoder().decode(MCPJSONRPCResponse.self, from: Data(listRaw.utf8))
        let tools = try #require(listReply.result?.objectValue?["tools"]?.arrayValue)
        #expect(tools.count == MCPToolCatalog.allItems.count)

        // parse error
        let parseRaw = try #require(await fixture.dispatcher.handleLine("{bad json"))
        let parseReply = try JSONDecoder().decode(MCPJSONRPCResponse.self, from: Data(parseRaw.utf8))
        #expect(parseReply.error?.code == -32700)

        // unknown method
        let unknownRaw = try #require(await fixture.dispatcher.handleLine(#"{"jsonrpc":"2.0","id":3,"method":"unknown/op"}"#))
        let unknownReply = try JSONDecoder().decode(MCPJSONRPCResponse.self, from: Data(unknownRaw.utf8))
        #expect(unknownReply.error?.code == -32601)
    }

    // MARK: - 3. Voice Archive & WAV Audio Retrieval

    @Test("查询与获取存档语音文件（WAV base64、导出与参考文本 CER）")
    func voiceArchiveQueryAndAudioFetch() async throws {
        let fixture = try TestFixture()
        defer { fixture.cleanup() }

        let repo = VoiceEvaluationRepository(directory: fixture.voiceArchive.archiveDirectory)
        let recordID = UUID()
        let pcm = Data(repeating: 0x11, count: 3200)
        let wav = VoiceEvaluationSession.wav(pcm: pcm, sampleRate: 16000, channels: 1)
        let record = VoiceEvaluationRecord(
            id: recordID,
            date: Date(),
            rawText: "测试语音输入",
            correctedText: "测试语音输入。",
            finalText: "测试语音输入。",
            referenceText: "",
            status: "recognized",
            model: "int8",
            language: "zh",
            appVersion: "2.6.0",
            aiModel: "Qwen4-35B",
            duration: 1.5,
            recognitionSeconds: 0.25,
            audioBytes: Int64(wav.count)
        )
        try await repo.save(record, wav: wav, policy: .recent500)

        // list_voice_archives
        let listRes = await fixture.service.callTool(name: "list_voice_archives", arguments: ["query": .string("语音")])
        let listJSON = try decodeToolJSON(listRes)
        #expect(listJSON["total_records"]?.intValue == 1)
        #expect(listJSON["total_matching"]?.intValue == 1)
        let firstRec = try #require(listJSON["records"]?.arrayValue?.first?.objectValue)
        #expect(firstRec["id"]?.stringValue == recordID.uuidString)
        #expect(firstRec["audio_exists"]?.boolValue == true)

        // get_voice_archive with base64 + export_to_path
        let exportURL = fixture.tempDir.appendingPathComponent("exported/sample.wav")
        let getRes = await fixture.service.callTool(
            name: "get_voice_archive",
            arguments: [
                "id": .string(recordID.uuidString),
                "include_audio_base64": .bool(true),
                "export_to_path": .string(exportURL.path)
            ]
        )
        let getJSON = try decodeToolJSON(getRes)
        #expect(getJSON["audio_base64"]?.stringValue == wav.base64EncodedString())
        #expect(getJSON["exported_to_path"]?.stringValue == exportURL.path)
        #expect(try Data(contentsOf: exportURL) == wav)
        // 同步返回 MCP audio content block
        let expectedBase64 = wav.base64EncodedString()
        let hasAudioBlock = getRes.content.contains { block in
            block.type == "audio" && block.mimeType == "audio/wav" && block.data == expectedBase64
        }
        #expect(hasAudioBlock)

        // resources/read audio blob
        let resource = try await fixture.service.readResource(uri: "qecho://voice/archive/\(recordID.uuidString)/audio")
        #expect(resource.mimeType == "audio/wav")
        #expect(resource.blob == wav.base64EncodedString())

        // update_voice_archive_reference + CER
        let refRes = await fixture.service.callTool(
            name: "update_voice_archive_reference",
            arguments: [
                "id": .string(recordID.uuidString),
                "reference_text": .string("测试语音输入")
            ]
        )
        let refJSON = try decodeToolJSON(refRes)
        #expect(refJSON["character_error_rate"]?.doubleValue == 0.0)
    }

    // MARK: - 4. Voice Transcripts & AI Processing Before/After History

    @Test("查询转写文字历史与 AI 校正前后结果")
    func transcriptsAndAIHistoryQueries() async throws {
        let fixture = try TestFixture()
        defer { fixture.cleanup() }

        fixture.voiceHistory.add(text: "今天开会讨论 MCP 接入", audioDurationSeconds: 3.0, transcriptionDurationSeconds: 0.4)
        fixture.voiceHistory.add(text: "明天发布新版本", audioDurationSeconds: 2.0, transcriptionDurationSeconds: 0.3)

        let tRes = await fixture.service.callTool(name: "list_voice_transcripts", arguments: ["query": .string("MCP")])
        let tJSON = try decodeToolJSON(tRes)
        #expect(tJSON["total_matching"]?.intValue == 1)
        #expect(tJSON["records"]?.arrayValue?.first?.objectValue?["text"]?.stringValue == "今天开会讨论 MCP 接入")

        fixture.aiHistory.add(
            originalText: "嗯 测试一下麦克 OS 语音输入",
            processedText: "测试一下 macOS 语音输入。",
            status: .succeeded,
            kind: .optimization,
            serviceName: "niuwo",
            model: "Qwen4-35B-A3B-Q4",
            durationSeconds: 1.2
        )
        fixture.aiHistory.add(
            originalText: "测试失败的文本",
            processedText: "测试失败的文本",
            status: .failed,
            kind: .optimization,
            serviceName: "niuwo",
            model: "someim-flash",
            durationSeconds: 0.69,
            errorMessage: "404 model_not_configured"
        )

        let aiRes = await fixture.service.callTool(
            name: "list_ai_processing_history",
            arguments: ["status": .string("succeeded"), "only_modified": .bool(true)]
        )
        let aiJSON = try decodeToolJSON(aiRes)
        #expect(aiJSON["total_matching"]?.intValue == 1)
        let rec = try #require(aiJSON["records"]?.arrayValue?.first?.objectValue)
        #expect(rec["original_text"]?.stringValue == "嗯 测试一下麦克 OS 语音输入")
        #expect(rec["processed_text"]?.stringValue == "测试一下 macOS 语音输入。")
        #expect(rec["did_modify_text"]?.boolValue == true)

        let recID = try #require(rec["id"]?.stringValue)
        let singleRes = await fixture.service.callTool(name: "get_ai_processing_record", arguments: ["id": .string(recID)])
        let singleJSON = try decodeToolJSON(singleRes)
        #expect(singleJSON["model"]?.stringValue == "Qwen4-35B-A3B-Q4")
    }

    // MARK: - 5. Add AI Provider & Switch Active AI Model

    @Test("新增 AI Provider、修改活跃 AI 校正模型、更新与删除 Provider")
    func manageAIProvidersAndActiveModel() async throws {
        let fixture = try TestFixture()
        defer { fixture.cleanup() }

        // Add new provider & set as default
        let addRes = await fixture.service.callTool(
            name: "add_ai_provider",
            arguments: [
                "name": .string("My Custom Relay"),
                "protocol_type": .string("openai"),
                "endpoint": .string("https://api.myrelay.test/v1"),
                "api_key": .string("sk-secret-1234567890"),
                "default_model": .string("gpt-4.1-mini"),
                "available_models": .array([.string("gpt-4.1-mini"), .string("gpt-4.1")]),
                "timeout": .double(45),
                "set_as_default": .bool(true)
            ]
        )
        let addJSON = try decodeToolJSON(addRes)
        let addedProvider = try #require(addJSON["provider"]?.objectValue)
        let addedID = try #require(addedProvider["id"]?.stringValue)
        #expect(addedProvider["name"]?.stringValue == "My Custom Relay")
        #expect(addedProvider["is_default"]?.boolValue == true)
        // 默认脱敏 API Key
        #expect(addedProvider["api_key"]?.stringValue == "sk-s...7890")
        #expect(fixture.userPreferences.getActiveConfig().profile.id.uuidString == addedID)

        // get_ai_config masks by default, reveals on include_secrets: true
        let cfgMasked = try decodeToolJSON(await fixture.service.callTool(name: "get_ai_config", arguments: [:]))
        #expect(cfgMasked["active_configuration"]?.objectValue?["api_key"]?.stringValue == "sk-s...7890")
        let cfgFull = try decodeToolJSON(await fixture.service.callTool(name: "get_ai_config", arguments: ["include_secrets": .bool(true)]))
        #expect(cfgFull["active_configuration"]?.objectValue?["api_key"]?.stringValue == "sk-secret-1234567890")

        // Switch model + ai_trigger via set_active_ai_model
        let switchRes = await fixture.service.callTool(
            name: "set_active_ai_model",
            arguments: [
                "provider_name": .string("My Custom Relay"),
                "model": .string("gpt-4.1"),
                "timeout": .double(55),
                "ai_trigger": .string("always")
            ]
        )
        let switchJSON = try decodeToolJSON(switchRes)
        #expect(switchJSON["active_model"]?.stringValue == "gpt-4.1")
        #expect(switchJSON["active_timeout_seconds"]?.doubleValue == 55)
        #expect(switchJSON["ai_trigger"]?.stringValue == "always")
        #expect(fixture.userPreferences.getActiveConfig().model == "gpt-4.1")
        #expect(fixture.experiencePreferences.aiTrigger == .always)

        // Update provider
        let updateRes = await fixture.service.callTool(
            name: "update_ai_provider",
            arguments: [
                "id": .string(addedID),
                "new_name": .string("My Relay V2"),
                "default_model": .string("o4-mini")
            ]
        )
        let updateJSON = try decodeToolJSON(updateRes)
        #expect(updateJSON["provider"]?.objectValue?["name"]?.stringValue == "My Relay V2")
        #expect(updateJSON["provider"]?.objectValue?["default_model"]?.stringValue == "o4-mini")

        // Delete provider
        let delRes = await fixture.service.callTool(name: "delete_ai_provider", arguments: ["id": .string(addedID)])
        let delJSON = try decodeToolJSON(delRes)
        #expect(delJSON["deleted_provider_id"]?.stringValue == addedID)
        #expect(fixture.userPreferences.getProfile(id: UUID(uuidString: addedID)!) == nil)
    }

    // MARK: - 6. Update Settings & Access Control

    @Test("修改应用设置与读写开关访问控制")
    func updateSettingsAndPermissions() async throws {
        let fixture = try TestFixture()
        defer { fixture.cleanup() }

        let updateRes = await fixture.service.callTool(
            name: "update_settings",
            arguments: [
                "default_language": .string("en"),
                "hide_dock_icon": .bool(true),
                "voice_input_language": .string("zh"),
                "hotkey_trigger_mode": .string("hybrid"),
                "silence_detection_duration": .double(1.2),
                "voice_input_release_tail_buffer_seconds": .double(0.5),
                "ai_trigger": .string("always"),
                "ai_system_prompt": .string("Custom prompt for testing"),
                "allow_reference_context": .bool(true),
                "enable_ai_contextual_rewrite": .bool(true),
                "enable_power_mode": .bool(true),
                "retain_audio": .bool(true),
                "audio_retention_policy": .string("fiveGB"),
                "ime_schema": .string("pinyin_simp"),
                "ime_candidate_page_size": .from(7),
                "enable_global_voice_hotkey": .bool(true),
                "ime_candidate_preset": .string("night")
            ]
        )
        let updateJSON = try decodeToolJSON(updateRes)
        let updatedFields = Set(updateJSON["updated_fields"]?.stringArrayValue ?? [])
        #expect(updatedFields.contains("default_language"))
        #expect(updatedFields.contains("ime_schema"))
        #expect(updatedFields.contains("retain_audio"))

        #expect(fixture.userPreferences.defaultLanguage == "en")
        #expect(fixture.imeState.lastLanguageApplied == "en")
        #expect(fixture.userPreferences.hideDockIcon == true)
        #expect(fixture.userPreferences.hotkeyTriggerMode == .hybrid)
        #expect(fixture.userPreferences.aiSystemPrompt == "Custom prompt for testing")
        #expect(fixture.experiencePreferences.retainAudio == true)
        #expect(fixture.experiencePreferences.retention == .fiveGB)
        #expect(fixture.imeState.settings.schema == .pinyin)
        #expect(fixture.imeState.settings.pageSize == 7)
        #expect(fixture.imeState.settings.enablesGlobalVoiceHotkey == true)

        // Reset AI system prompt
        let resetRes = await fixture.service.callTool(name: "update_settings", arguments: ["reset_ai_system_prompt": .bool(true)])
        #expect(resetRes.isError == false)
        #expect(fixture.userPreferences.aiSystemPrompt == UserPreferences.defaultAISystemPrompt)

        // Read-only mode blocks writes but allows reads
        fixture.userPreferences.mcpAllowWrite = false
        let blockedWrite = await fixture.service.callTool(name: "update_settings", arguments: ["hide_dock_icon": .bool(false)])
        #expect(blockedWrite.isError == true)
        let allowedRead = await fixture.service.callTool(name: "get_settings", arguments: [:])
        #expect(allowedRead.isError == false)

        // Disable stdio MCP completely blocks both reads & writes
        fixture.userPreferences.enableStdioMCP = false
        let blockedRead = await fixture.service.callTool(name: "get_settings", arguments: [:])
        #expect(blockedRead.isError == true)
        fixture.userPreferences.enableStdioMCP = true
        fixture.experiencePreferences.developerMode = false
        let hidden = await fixture.service.callTool(name: "get_ai_config", arguments: [:])
        #expect(hidden.isError)
    }

    @Test("客户端配置片段生成包含 --mcp 参数")
    func clientConfigSnippets() {
        let path = "/Applications/QEcho.app/Contents/MacOS/QEcho"
        let json = MCPSetupHelper.configSnippet(for: .json, executablePath: path)
        #expect(json.contains(path))
        #expect(json.contains("\"--mcp\""))

        let claude = MCPSetupHelper.configSnippet(for: .claudeCode, executablePath: path)
        #expect(claude.contains("claude mcp add qecho"))
        #expect(claude.contains("--mcp"))

        let codex = MCPSetupHelper.configSnippet(for: .codex, executablePath: path)
        #expect(codex.contains("[mcp_servers.qecho]"))
        #expect(codex.contains("--mcp"))
    }

    @Test("MCP 易错词工具支持新增、查询、更新与删除")
    func mcpAIVocabularyTools() async throws {
        let fixture = try TestFixture()
        defer { fixture.cleanup() }

        let addRes = await fixture.service.callTool(
            name: "add_ai_vocabulary",
            arguments: [
                "word": .string("轻语"),
                "similar_sounds": .array([.string("清语"), .string("轻雨")]),
                "note": .string("产品名")
            ]
        )
        let addJSON = try decodeToolJSON(addRes)
        let entry = try #require(addJSON["entry"]?.objectValue)
        let entryID = try #require(entry["id"]?.stringValue)
        #expect(entry["phonetic"]?.stringValue == "qing yu")
        #expect(entry["similar_sounds"]?.stringArrayValue == ["清语", "轻雨"])

        let listRes = await fixture.service.callTool(name: "list_ai_vocabulary", arguments: ["query": .string("qing")])
        let listJSON = try decodeToolJSON(listRes)
        #expect(listJSON["matched_count"]?.intValue == 1)

        let updRes = await fixture.service.callTool(
            name: "update_ai_vocabulary",
            arguments: [
                "id": .string(entryID),
                "similar_sounds": .array([.string("清语"), .string("青语")])
            ]
        )
        let updJSON = try decodeToolJSON(updRes)
        #expect(updJSON["entry"]?.objectValue?["similar_sounds"]?.stringArrayValue == ["清语", "青语"])

        let delRes = await fixture.service.callTool(name: "delete_ai_vocabulary", arguments: ["id": .string(entryID)])
        let delJSON = try decodeToolJSON(delRes)
        #expect(delJSON["remaining_count"]?.intValue == 0)
    }
}
