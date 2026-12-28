//
//  MCPToolService.swift
//  fastv
//
//  stdio MCP 核心业务执行器：
//  - 查询/读取/导出存档语音文件（VoiceEvaluationArchive）与转写文本历史（VoiceInputHistoryManager）
//  - 查询 AI 文本校正前后记录（AIProcessingHistoryManager）及执行效果测试
//  - 查询/新增/更新/删除 AI Provider，切换当前 AI 校正所用 Provider 与模型
//  - 查询与修改应用设置（通用、语音、AI、隐私、IME）
//
//  支持依赖注入，便于全量单元测试隔离运行；线上使用 `MCPToolService.live` 共享真实单例。
//

import Foundation

/// IME 设置读写适配，测试时可注入内存替身，避免改写宿主 ~/Library/Application Support/QechoIME/。
@MainActor
struct MCPIMESettingsBridge {
    var load: () -> IMESettings
    var setSchema: (IMESchema) -> Void
    var setUserDictEnabled: (Bool) -> Void
    var setPageSize: (Int) -> Void
    var setGlobalVoiceHotkeyEnabled: (Bool) -> Void
    var setCandidateUsageRecording: (Bool) -> Void
    var setAppearance: (CandidateAppearance) -> Void

    static var live: MCPIMESettingsBridge {
        let store = InputMethodSettingsStore.shared
        return MCPIMESettingsBridge(
            load: {
                store.reload()
                return store.settings
            },
            setSchema: { store.setSchema($0) },
            setUserDictEnabled: { store.setUserDictEnabled($0) },
            setPageSize: { store.setPageSize($0) },
            setGlobalVoiceHotkeyEnabled: { store.setGlobalVoiceHotkeyEnabled($0) },
            setCandidateUsageRecording: { store.setCandidateUsageRecording($0) },
            setAppearance: { store.setAppearance($0) }
        )
    }
}

@MainActor
final class MCPToolService {
    let userPreferences: UserPreferences
    let experiencePreferences: InputExperiencePreferences
    let voiceArchive: VoiceEvaluationArchive
    let voiceHistory: VoiceInputHistoryManager
    let aiHistory: AIProcessingHistoryManager
    let contextProfiles: ContextProfileManager
    let commonMistakes: CommonMistakeManager
    let aiVocabulary: AIVocabularyManager
    let defaults: UserDefaults
    let imeBridge: MCPIMESettingsBridge
    let applyInterfaceLanguage: (String) -> Void

    static let live = MCPToolService(
        userPreferences: .shared,
        experiencePreferences: .shared,
        voiceArchive: .shared,
        voiceHistory: .shared,
        aiHistory: .shared,
        contextProfiles: .shared,
        commonMistakes: .shared,
        aiVocabulary: .shared,
        defaults: .standard,
        imeBridge: .live,
        applyInterfaceLanguage: { lang in
            LocalizationManager.shared.currentLanguage = lang
        }
    )

    init(
        userPreferences: UserPreferences,
        experiencePreferences: InputExperiencePreferences,
        voiceArchive: VoiceEvaluationArchive,
        voiceHistory: VoiceInputHistoryManager,
        aiHistory: AIProcessingHistoryManager,
        contextProfiles: ContextProfileManager,
        commonMistakes: CommonMistakeManager,
        aiVocabulary: AIVocabularyManager = .shared,
        defaults: UserDefaults = .standard,
        imeBridge: MCPIMESettingsBridge,
        applyInterfaceLanguage: @escaping (String) -> Void = { _ in }
    ) {
        self.userPreferences = userPreferences
        self.experiencePreferences = experiencePreferences
        self.voiceArchive = voiceArchive
        self.voiceHistory = voiceHistory
        self.aiHistory = aiHistory
        self.contextProfiles = contextProfiles
        self.commonMistakes = commonMistakes
        self.aiVocabulary = aiVocabulary
        self.defaults = defaults
        self.imeBridge = imeBridge
        self.applyInterfaceLanguage = applyInterfaceLanguage
    }

    // MARK: - Tool Dispatch

    func callTool(name: String, arguments: [String: JSONValue]) async -> MCPToolCallResult {
        guard experiencePreferences.developerAccess, userPreferences.canUseMCP else {
            return .error("stdio MCP is disabled in QEcho Settings. Please enable \"stdio MCP\" in QEcho -> Settings -> MCP Server.")
        }

        guard let catalogItem = MCPToolCatalog.item(named: name) else {
            return .error("Unknown tool: \(name)")
        }

        if catalogItem.requiresWriteAccess && !userPreferences.canWriteMCP {
            return .error("MCP write access is disabled (read-only mode). Enable \"Allow MCP modifications\" in QEcho -> Settings -> MCP Server to run '\(name)'.")
        }

        switch name {
        case "list_voice_archives":
            return await handleListVoiceArchives(arguments)
        case "get_voice_archive":
            return await handleGetVoiceArchive(arguments)
        case "update_voice_archive_reference":
            return await handleUpdateVoiceArchiveReference(arguments)
        case "list_voice_transcripts":
            return handleListVoiceTranscripts(arguments)
        case "list_ai_processing_history":
            return handleListAIProcessingHistory(arguments)
        case "get_ai_processing_record":
            return handleGetAIProcessingRecord(arguments)
        case "test_ai_correction":
            return await handleTestAICorrection(arguments)
        case "get_ai_config":
            return handleGetAIConfig(arguments)
        case "list_ai_providers":
            return handleListAIProviders(arguments)
        case "add_ai_provider":
            return handleAddAIProvider(arguments)
        case "update_ai_provider":
            return handleUpdateAIProvider(arguments)
        case "delete_ai_provider":
            return handleDeleteAIProvider(arguments)
        case "set_active_ai_model":
            return handleSetActiveAIModel(arguments)
        case "fetch_ai_provider_models":
            return await handleFetchAIProviderModels(arguments)
        case "list_ai_vocabulary":
            return handleListAIVocabulary(arguments)
        case "add_ai_vocabulary":
            return handleAddAIVocabulary(arguments)
        case "update_ai_vocabulary":
            return handleUpdateAIVocabulary(arguments)
        case "delete_ai_vocabulary":
            return handleDeleteAIVocabulary(arguments)
        case "get_settings":
            return handleGetSettings()
        case "update_settings":
            return await handleUpdateSettings(arguments)
        default:
            return .error("Unhandled tool: \(name)")
        }
    }

    // MARK: - Resource Dispatch

    func readResource(uri: String) async throws -> MCPResourceReadResult {
        guard experiencePreferences.developerAccess, userPreferences.canUseMCP else {
            throw MCPToolError.disabled("stdio MCP is disabled in QEcho Settings.")
        }

        switch uri {
        case "qecho://settings":
            let json = buildSettingsJSON().toPrettyJSONString()
            return MCPResourceReadResult(uri: uri, mimeType: "application/json", text: json, blob: nil)

        case "qecho://ai/config":
            let json = buildAIConfigJSON(includeSecrets: false).toPrettyJSONString()
            return MCPResourceReadResult(uri: uri, mimeType: "application/json", text: json, blob: nil)

        case "qecho://voice/archives":
            let result = await buildVoiceArchivesJSON(
                limit: 100, offset: 0, query: nil, status: nil, language: nil, since: nil, until: nil
            )
            return MCPResourceReadResult(uri: uri, mimeType: "application/json", text: result.toPrettyJSONString(), blob: nil)

        case "qecho://voice/transcripts/recent":
            let json = buildVoiceTranscriptsJSON(limit: 50, offset: 0, query: nil, since: nil, until: nil)
            return MCPResourceReadResult(uri: uri, mimeType: "application/json", text: json.toPrettyJSONString(), blob: nil)

        case "qecho://ai/history/recent":
            let json = buildAIProcessingHistoryJSON(
                status: nil, kind: nil, query: nil, onlyModified: nil, since: nil, until: nil, limit: 50, offset: 0
            )
            return MCPResourceReadResult(uri: uri, mimeType: "application/json", text: json.toPrettyJSONString(), blob: nil)

        default:
            // Template: qecho://voice/archive/{id}/audio
            let prefix = "qecho://voice/archive/"
            let suffix = "/audio"
            if uri.hasPrefix(prefix), uri.hasSuffix(suffix) {
                let idString = String(uri.dropFirst(prefix.count).dropLast(suffix.count))
                guard let id = UUID(uuidString: idString) else {
                    throw MCPToolError.invalidArguments("Invalid voice archive UUID in URI: \(uri)")
                }
                let audioURL = voiceArchive.audioURL(for: id)
                guard FileManager.default.fileExists(atPath: audioURL.path) else {
                    throw MCPToolError.notFound("Archived audio file not found for id \(id.uuidString)")
                }
                let data = try Data(contentsOf: audioURL)
                guard data.count <= MCPProtocolConstants.maxInlineAudioBytes else {
                    throw MCPToolError.invalidArguments("Audio file exceeds maximum inline size (\(MCPProtocolConstants.maxInlineAudioBytes) bytes). Use get_voice_archive to read file_path or export_to_path.")
                }
                return MCPResourceReadResult(
                    uri: uri,
                    mimeType: "audio/wav",
                    text: nil,
                    blob: data.base64EncodedString()
                )
            }
            throw MCPToolError.notFound("Unknown resource URI: \(uri)")
        }
    }

    // MARK: - Voice Archive Tools

    private func handleListVoiceArchives(_ args: [String: JSONValue]) async -> MCPToolCallResult {
        let limit = min(max(1, args["limit"]?.intValue ?? 20), 200)
        let offset = max(0, args["offset"]?.intValue ?? 0)
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let status = args["status"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let language = args["language"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let since = parseISO8601(args["since"]?.stringValue)
        let until = parseISO8601(args["until"]?.stringValue)

        let json = await buildVoiceArchivesJSON(
            limit: limit, offset: offset, query: query, status: status, language: language, since: since, until: until
        )
        return .json(json)
    }

    private func buildVoiceArchivesJSON(
        limit: Int,
        offset: Int,
        query: String?,
        status: String?,
        language: String?,
        since: Date?,
        until: Date?
    ) async -> JSONValue {
        let allRecords = (try? await voiceArchive.fetchAllRecords()) ?? []
        let totalArchiveBytes = allRecords.reduce(Int64(0)) { $0 + $1.audioBytes }

        let filtered = allRecords.filter { record in
            if let status, !status.isEmpty, record.status.caseInsensitiveCompare(status) != .orderedSame {
                return false
            }
            if let language, !language.isEmpty, record.language.caseInsensitiveCompare(language) != .orderedSame {
                return false
            }
            if let since, record.date < since {
                return false
            }
            if let until, record.date > until {
                return false
            }
            if let query, !query.isEmpty {
                let haystacks = [record.rawText, record.correctedText, record.finalText, record.referenceText]
                let matched = haystacks.contains { $0.localizedCaseInsensitiveContains(query) }
                if !matched { return false }
            }
            return true
        }

        let start = min(offset, filtered.count)
        let end = min(start + limit, filtered.count)
        let slice = Array(filtered[start..<end])

        return .object([
            "archive_directory": .string(voiceArchive.archiveDirectory.path),
            "retain_audio_enabled": .bool(experiencePreferences.retainAudio),
            "retention_policy": .string(experiencePreferences.retention.rawValue),
            "total_records": .from(allRecords.count),
            "total_audio_bytes": .from(totalArchiveBytes),
            "total_matching": .from(filtered.count),
            "limit": .from(limit),
            "offset": .from(offset),
            "records": .array(slice.map { serializeVoiceArchive($0) })
        ])
    }

    private func handleGetVoiceArchive(_ args: [String: JSONValue]) async -> MCPToolCallResult {
        guard let idStr = args["id"]?.stringValue, let id = UUID(uuidString: idStr) else {
            return .error("Missing or invalid 'id' (expected UUID string).")
        }
        let includeBase64 = args["include_audio_base64"]?.boolValue ?? false
        let exportPath = args["export_to_path"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)

        let allRecords = (try? await voiceArchive.fetchAllRecords()) ?? []
        guard let record = allRecords.first(where: { $0.id == id }) else {
            return .error("Voice archive record not found for id: \(id.uuidString)")
        }

        let audioURL = voiceArchive.audioURL(for: record.id)
        let audioExists = FileManager.default.fileExists(atPath: audioURL.path)

        var payload = serializeVoiceArchiveDictionary(record)
        payload["audio_mime_type"] = .string("audio/wav")

        if let exportPath, !exportPath.isEmpty {
            guard audioExists else {
                return .error("Cannot export audio: WAV file does not exist at \(audioURL.path)")
            }
            let destURL = URL(fileURLWithPath: (exportPath as NSString).expandingTildeInPath)
            do {
                try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try FileManager.default.removeItem(at: destURL)
                }
                try FileManager.default.copyItem(at: audioURL, to: destURL)
                payload["exported_to_path"] = .string(destURL.path)
            } catch {
                return .error("Failed to export audio file to \(destURL.path): \(error.localizedDescription)")
            }
        }

        var extraBlocks: [MCPContentBlock] = []
        if includeBase64 {
            guard audioExists else {
                return .error("Audio WAV file does not exist on disk at \(audioURL.path)")
            }
            do {
                let data = try Data(contentsOf: audioURL)
                guard data.count <= MCPProtocolConstants.maxInlineAudioBytes else {
                    return .error("Audio file is \(data.count) bytes, exceeding the \(MCPProtocolConstants.maxInlineAudioBytes)-byte inline base64 limit. Use 'audio_file_path' or 'export_to_path' instead.")
                }
                let encoded = data.base64EncodedString()
                payload["audio_base64"] = .string(encoded)
                extraBlocks.append(.audio(base64Data: encoded, mimeType: "audio/wav"))
            } catch {
                return .error("Failed to read audio WAV file: \(error.localizedDescription)")
            }
        }

        return .json(.object(payload), extraBlocks: extraBlocks)
    }

    private func handleUpdateVoiceArchiveReference(_ args: [String: JSONValue]) async -> MCPToolCallResult {
        guard let idStr = args["id"]?.stringValue, let id = UUID(uuidString: idStr) else {
            return .error("Missing or invalid 'id' (expected UUID string).")
        }
        guard let referenceText = args["reference_text"]?.stringValue else {
            return .error("Missing required parameter 'reference_text'.")
        }

        let allRecords = (try? await voiceArchive.fetchAllRecords()) ?? []
        guard var record = allRecords.first(where: { $0.id == id }) else {
            return .error("Voice archive record not found for id: \(id.uuidString)")
        }

        record.referenceText = referenceText
        await voiceArchive.update(record)

        let cer = VoiceEvaluationMetrics.characterErrorRate(recognized: record.rawText, reference: referenceText)
        return .json(.object([
            "updated": .bool(true),
            "record": serializeVoiceArchive(record),
            "character_error_rate": .from(cer)
        ]))
    }

    private func serializeVoiceArchive(_ record: VoiceEvaluationRecord) -> JSONValue {
        .object(serializeVoiceArchiveDictionary(record))
    }

    private func serializeVoiceArchiveDictionary(_ record: VoiceEvaluationRecord) -> [String: JSONValue] {
        let audioURL = voiceArchive.audioURL(for: record.id)
        let audioExists = FileManager.default.fileExists(atPath: audioURL.path)
        let cer = record.referenceText.isEmpty
            ? nil
            : VoiceEvaluationMetrics.characterErrorRate(recognized: record.rawText, reference: record.referenceText)
        return [
            "id": .string(record.id.uuidString),
            "date": .string(formatISO8601(record.date)),
            "raw_text": .string(record.rawText),
            "corrected_text": .string(record.correctedText),
            "final_text": .string(record.finalText),
            "reference_text": .string(record.referenceText),
            "status": .string(record.status),
            "speech_model": .string(record.model),
            "language": .string(record.language),
            "app_version": .string(record.appVersion),
            "ai_model": .from(record.aiModel),
            "duration_seconds": .double(record.duration),
            "recognition_seconds": .double(record.recognitionSeconds),
            "audio_bytes": .from(record.audioBytes),
            "audio_file_path": .string(audioURL.path),
            "audio_exists": .bool(audioExists),
            "audio_resource_uri": .string("qecho://voice/archive/\(record.id.uuidString)/audio"),
            "character_error_rate": .from(cer)
        ]
    }

    // MARK: - Voice Transcripts History

    private func handleListVoiceTranscripts(_ args: [String: JSONValue]) -> MCPToolCallResult {
        let limit = min(max(1, args["limit"]?.intValue ?? 20), 200)
        let offset = max(0, args["offset"]?.intValue ?? 0)
        let query = args["query"]?.stringValue
        let since = parseISO8601(args["since"]?.stringValue)
        let until = parseISO8601(args["until"]?.stringValue)

        return .json(buildVoiceTranscriptsJSON(limit: limit, offset: offset, query: query, since: since, until: until))
    }

    private func buildVoiceTranscriptsJSON(
        limit: Int,
        offset: Int,
        query: String?,
        since: Date?,
        until: Date?
    ) -> JSONValue {
        voiceHistory.refreshStats()
        let queried = voiceHistory.queryRecords(
            query: query,
            since: since,
            until: until,
            limit: limit,
            offset: offset
        )

        let recordsJSON: [JSONValue] = queried.records.map { r in
            .object([
                "id": .string(r.id.uuidString),
                "timestamp": .string(formatISO8601(r.timestamp)),
                "text": .string(r.text),
                "char_count": .from(r.text.count),
                "audio_duration_seconds": .from(r.audioDurationSeconds),
                "transcription_duration_seconds": .from(r.transcriptionDurationSeconds)
            ])
        }

        return .object([
            "stats": .object([
                "total_count": .from(voiceHistory.totalCount),
                "total_characters": .from(voiceHistory.totalCharacterCount),
                "total_audio_seconds": .double(voiceHistory.totalAudioSeconds),
                "total_transcription_seconds": .double(voiceHistory.totalTranscriptionSeconds),
                "total_chars_per_minute": .from(voiceHistory.totalCharactersPerMinute),
                "total_realtime_factor": .from(voiceHistory.totalRealtimeFactor),
                "today_characters": .from(voiceHistory.todayCharacterCount),
                "today_audio_seconds": .double(voiceHistory.todayAudioSeconds),
                "today_chars_per_minute": .from(voiceHistory.todayCharactersPerMinute)
            ]),
            "total_matching": .from(queried.totalMatching),
            "limit": .from(limit),
            "offset": .from(offset),
            "records": .array(recordsJSON)
        ])
    }

    // MARK: - AI Processing History (Before/After Results)

    private func handleListAIProcessingHistory(_ args: [String: JSONValue]) -> MCPToolCallResult {
        let limit = min(max(1, args["limit"]?.intValue ?? 20), 200)
        let offset = max(0, args["offset"]?.intValue ?? 0)

        var statusFilter: AIProcessingStatus?
        if let rawStatus = args["status"]?.stringValue, !rawStatus.isEmpty {
            guard let parsed = AIProcessingStatus(rawValue: rawStatus) else {
                return .error("Invalid status '\(rawStatus)'. Expected one of: succeeded, fallback, failed.")
            }
            statusFilter = parsed
        }

        var kindFilter: AIProcessingKind?
        if let rawKind = args["kind"]?.stringValue, !rawKind.isEmpty {
            guard let parsed = AIProcessingKind(rawValue: rawKind) else {
                return .error("Invalid kind '\(rawKind)'. Expected one of: optimization, rewrite, test.")
            }
            kindFilter = parsed
        }

        let query = args["query"]?.stringValue
        let onlyModified = args["only_modified"]?.boolValue
        let since = parseISO8601(args["since"]?.stringValue)
        let until = parseISO8601(args["until"]?.stringValue)

        return .json(
            buildAIProcessingHistoryJSON(
                status: statusFilter,
                kind: kindFilter,
                query: query,
                onlyModified: onlyModified,
                since: since,
                until: until,
                limit: limit,
                offset: offset
            )
        )
    }

    private func buildAIProcessingHistoryJSON(
        status: AIProcessingStatus?,
        kind: AIProcessingKind?,
        query: String?,
        onlyModified: Bool?,
        since: Date?,
        until: Date?,
        limit: Int,
        offset: Int
    ) -> JSONValue {
        aiHistory.refreshStats()
        let queried = aiHistory.queryRecords(
            status: status,
            kind: kind,
            query: query,
            onlyModified: onlyModified,
            since: since,
            until: until,
            limit: limit,
            offset: offset
        )

        return .object([
            "stats": .object([
                "total": .from(aiHistory.totalCount),
                "succeeded": .from(aiHistory.succeededCount),
                "fallback": .from(aiHistory.fallbackCount),
                "failed": .from(aiHistory.failedCount),
                "average_duration_seconds": .from(aiHistory.averageDurationSeconds)
            ]),
            "total_matching": .from(queried.totalMatching),
            "limit": .from(limit),
            "offset": .from(offset),
            "records": .array(queried.records.map { serializeAIProcessingRecord($0) })
        ])
    }

    private func handleGetAIProcessingRecord(_ args: [String: JSONValue]) -> MCPToolCallResult {
        guard let idStr = args["id"]?.stringValue, let id = UUID(uuidString: idStr) else {
            return .error("Missing or invalid 'id' (expected UUID string).")
        }
        guard let record = aiHistory.record(id: id) else {
            return .error("AI processing record not found for id: \(id.uuidString)")
        }
        return .json(serializeAIProcessingRecord(record))
    }

    private func serializeAIProcessingRecord(_ record: AIProcessingHistoryRecord) -> JSONValue {
        .object([
            "id": .string(record.id.uuidString),
            "timestamp": .string(formatISO8601(record.timestamp)),
            "original_text": .string(record.originalText),
            "processed_text": .string(record.processedText),
            "did_modify_text": .bool(record.didModifyText),
            "status": .string(record.status.rawValue),
            "kind": .string(record.kind.rawValue),
            "service_name": .string(record.serviceName),
            "model": .string(record.model),
            "duration_seconds": .from(record.durationSeconds),
            "error_message": .from(record.errorMessage),
            "instruction": .from(record.instruction)
        ])
    }

    private func handleTestAICorrection(_ args: [String: JSONValue]) async -> MCPToolCallResult {
        guard let input = args["text"]?.stringValue,
              !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .error("Missing or empty required parameter 'text'.")
        }

        let recordHistory = args["record_history"]?.boolValue ?? true
        let activeConfig = userPreferences.getActiveConfig()

        let resolvedProfile: AIServiceProfile
        if args["provider_id"] != nil || args["provider_name"] != nil {
            guard let found = findProvider(idString: args["provider_id"]?.stringValue, name: args["provider_name"]?.stringValue) else {
                return .error("Specified AI provider not found.")
            }
            resolvedProfile = found
        } else {
            resolvedProfile = activeConfig.profile
        }

        let model = args["model"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmptyOrNil ?? resolvedProfile.defaultModel

        guard let url = URL(string: resolvedProfile.effectiveEndpoint),
              ["http", "https"].contains(url.scheme ?? ""), url.host != nil else {
            return .error("Provider '\(resolvedProfile.name)' has an invalid endpoint: \(resolvedProfile.effectiveEndpoint)")
        }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .error("Provider '\(resolvedProfile.name)' has no model configured.")
        }

        let config = DeveloperVoiceAIConfiguration(
            profile: resolvedProfile,
            model: model,
            timeout: resolvedProfile.timeout,
            prompt: userPreferences.aiSystemPrompt,
            referenceContext: nil
        )

        let start = Date()
        do {
            let outcome = try await config.optimizeWithOutcome(input)
            let duration = Date().timeIntervalSince(start)
            let status: AIProcessingStatus = outcome.didFallback ? .fallback : .succeeded
            if recordHistory {
                aiHistory.add(
                    originalText: input,
                    processedText: outcome.text,
                    status: status,
                    kind: .test,
                    serviceName: resolvedProfile.name,
                    model: model,
                    durationSeconds: duration,
                    errorMessage: outcome.fallbackReason
                )
            }
            return .json(.object([
                "status": .string(status.rawValue),
                "original_text": .string(input),
                "processed_text": .string(outcome.text),
                "did_modify_text": .bool(input.trimmingCharacters(in: .whitespacesAndNewlines) != outcome.text.trimmingCharacters(in: .whitespacesAndNewlines)),
                "did_fallback": .bool(outcome.didFallback),
                "fallback_reason": .from(outcome.fallbackReason),
                "provider_id": .string(resolvedProfile.id.uuidString),
                "provider_name": .string(resolvedProfile.name),
                "model": .string(model),
                "duration_seconds": .double(duration)
            ]))
        } catch {
            let duration = Date().timeIntervalSince(start)
            if recordHistory {
                aiHistory.add(
                    originalText: input,
                    processedText: input,
                    status: .failed,
                    kind: .test,
                    serviceName: resolvedProfile.name,
                    model: model,
                    durationSeconds: duration,
                    errorMessage: error.localizedDescription
                )
            }
            return .error("AI correction test failed (\(resolvedProfile.name) · \(model), \(String(format: "%.2fs", duration))): \(error.localizedDescription)")
        }
    }

    // MARK: - AI Config & Provider Management

    private func handleGetAIConfig(_ args: [String: JSONValue]) -> MCPToolCallResult {
        let includeSecrets = args["include_secrets"]?.boolValue ?? false
        return .json(buildAIConfigJSON(includeSecrets: includeSecrets))
    }

    private func buildAIConfigJSON(includeSecrets: Bool) -> JSONValue {
        let active = userPreferences.getActiveConfig()
        let preferredSpeechModel = defaults.string(forKey: "preferredSpeechModel") ?? SpeechModelVariant.preferred.rawValue

        let contextProfilesJSON: [JSONValue] = contextProfiles.profiles.map { profile in
            let rules: [JSONValue] = profile.matchRules.map { rule in
                switch rule {
                case .bundleId(let v):
                    return .object(["type": .string("bundleId"), "value": .string(v)])
                case .urlPattern(let v):
                    return .object(["type": .string("urlPattern"), "value": .string(v)])
                case .appNameContains(let v):
                    return .object(["type": .string("appNameContains"), "value": .string(v)])
                }
            }
            return .object([
                "id": .string(profile.id.uuidString),
                "name": .string(profile.name),
                "is_built_in": .bool(profile.isBuiltIn),
                "ai_profile_id": .from(profile.aiProfileId?.uuidString),
                "match_rules": .array(rules),
                "prompt_template": .string(profile.promptTemplate)
            ])
        }

        return .object([
            "ai_trigger": .string(experiencePreferences.aiTrigger.rawValue),
            "active_configuration": .object([
                "provider_id": .string(active.profile.id.uuidString),
                "provider_name": .string(active.profile.name),
                "protocol_type": .string(active.profile.protocolType.rawValue),
                "endpoint": .string(active.profile.effectiveEndpoint),
                "model": .string(active.model),
                "timeout_seconds": .double(active.timeout),
                "has_api_key": .bool(!active.profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
                "api_key": .string(includeSecrets ? active.profile.apiKey : Self.maskSecret(active.profile.apiKey))
            ]),
            "ai_system_prompt": .string(userPreferences.aiSystemPrompt),
            "is_default_system_prompt": .bool(
                userPreferences.aiSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    == UserPreferences.defaultAISystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            ),
            "allow_reference_context": .bool(experiencePreferences.allowReferenceContext),
            "enable_ai_contextual_rewrite": .bool(userPreferences.enableAIContextualRewrite),
            "enable_power_mode": .bool(contextProfiles.enablePowerMode),
            "context_profiles": .array(contextProfilesJSON),
            "providers": .array(userPreferences.aiServiceProfiles.map { serializeProvider($0, includeSecrets: includeSecrets) }),
            "common_mistakes": .object([
                "enable_auto_correction": .bool(commonMistakes.enableAutoCorrection),
                "total_rules": .from(commonMistakes.totalCount()),
                "built_in_rules": .from(commonMistakes.builtInRulesCount()),
                "custom_rules": .from(commonMistakes.customRulesCount())
            ]),
            "ai_vocabulary": .object([
                "enabled": .bool(aiVocabulary.isEnabled),
                "count": .from(aiVocabulary.words.count),
                "words": .array(aiVocabulary.words.map { serializeVocabularyWord($0) })
            ]),
            "speech_recognition": .object([
                "voice_input_language": .string(userPreferences.voiceInputLanguage),
                "preferred_speech_model": .string(preferredSpeechModel),
                "installed_speech_models": .array(SpeechModelLocator.installedVariants().map { .string($0.rawValue) })
            ])
        ])
    }

    private func handleListAIProviders(_ args: [String: JSONValue]) -> MCPToolCallResult {
        let includeSecrets = args["include_secrets"]?.boolValue ?? false
        let active = userPreferences.getActiveConfig()

        let protocolCatalog: [JSONValue] = AIProtocolType.allCases.map { proto in
            .object([
                "protocol_type": .string(proto.rawValue),
                "display_name": .string(proto.displayName),
                "default_endpoint": .from(proto.defaultEndpoint),
                "requires_api_key": .bool(proto.requiresAPIKey),
                "endpoint_editable": .bool(proto.endpointEditable),
                "default_timeout_seconds": .double(proto.defaultTimeout),
                "recommended_models": .array(proto.recommendedModels.map { .string($0) })
            ])
        }

        return .json(.object([
            "active_provider_id": .string(active.profile.id.uuidString),
            "active_model": .string(active.model),
            "providers": .array(userPreferences.aiServiceProfiles.map { serializeProvider($0, includeSecrets: includeSecrets) }),
            "supported_protocols": .array(protocolCatalog)
        ]))
    }

    private func handleAddAIProvider(_ args: [String: JSONValue]) -> MCPToolCallResult {
        guard let rawName = args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawName.isEmpty else {
            return .error("Missing or empty required parameter 'name'.")
        }
        guard let rawProto = args["protocol_type"]?.stringValue,
              let protocolType = AIProtocolType(rawValue: rawProto) else {
            return .error("Invalid or missing 'protocol_type'. Supported values: \(AIProtocolType.allCases.map(\.rawValue).joined(separator: ", ")).")
        }

        let endpoint = args["endpoint"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
            ?? protocolType.defaultEndpoint ?? ""
        if endpoint.isEmpty {
            return .error("Parameter 'endpoint' is required for protocol_type '\(protocolType.rawValue)'.")
        }

        let apiKey = args["api_key"]?.stringValue ?? ""
        let availableModels = (args["available_models"]?.stringArrayValue ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let requestedDefaultModel = args["default_model"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedDefaultModel: String
        if !requestedDefaultModel.isEmpty {
            resolvedDefaultModel = requestedDefaultModel
        } else if let firstAvailable = availableModels.first {
            resolvedDefaultModel = firstAvailable
        } else {
            resolvedDefaultModel = protocolType.recommendedModels.first ?? ""
        }

        let timeout = args["timeout"]?.doubleValue.flatMap { $0 > 0 ? $0 : nil } ?? protocolType.defaultTimeout
        let setAsDefault = args["set_as_default"]?.boolValue ?? false

        var profile = AIServiceProfile(
            name: rawName,
            protocolType: protocolType,
            endpoint: endpoint,
            apiKey: apiKey,
            defaultModel: resolvedDefaultModel,
            availableModels: availableModels,
            timeout: timeout,
            isDefault: setAsDefault
        )
        if !resolvedDefaultModel.isEmpty && !profile.availableModels.isEmpty && !profile.availableModels.contains(resolvedDefaultModel) {
            profile.availableModels.insert(resolvedDefaultModel, at: 0)
        }

        userPreferences.saveProfile(profile)
        // saveProfile 可能因 name+protocol+endpoint 重复复用既有 ID，重新查出落盘后的记录
        let saved = userPreferences.aiServiceProfiles.first(where: {
            $0.id == profile.id || ($0.name == profile.name && $0.protocolType == profile.protocolType && $0.endpoint == profile.endpoint)
        }) ?? profile

        if setAsDefault {
            userPreferences.setDefaultProfile(saved)
        }

        let finalSaved = userPreferences.getProfile(id: saved.id) ?? saved
        let active = userPreferences.getActiveConfig()
        return .json(.object([
            "provider": serializeProvider(finalSaved, includeSecrets: false),
            "active_provider_id": .string(active.profile.id.uuidString),
            "active_provider_name": .string(active.profile.name),
            "active_model": .string(active.model)
        ]))
    }

    private func handleUpdateAIProvider(_ args: [String: JSONValue]) -> MCPToolCallResult {
        guard var target = findProvider(idString: args["id"]?.stringValue, name: args["name"]?.stringValue) else {
            return .error("AI provider not found. Specify a valid 'id' or 'name'.")
        }

        if let newName = args["new_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !newName.isEmpty {
            target.name = newName
        }
        if let rawProto = args["protocol_type"]?.stringValue {
            guard let proto = AIProtocolType(rawValue: rawProto) else {
                return .error("Invalid 'protocol_type': \(rawProto)")
            }
            target.protocolType = proto
        }
        if let endpoint = args["endpoint"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) {
            target.endpoint = endpoint
        }
        if let apiKey = args["api_key"]?.stringValue {
            target.apiKey = apiKey
        }
        if let models = args["available_models"]?.stringArrayValue {
            target.availableModels = models
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        if let defaultModel = args["default_model"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !defaultModel.isEmpty {
            target.defaultModel = defaultModel
            if !target.availableModels.isEmpty && !target.availableModels.contains(defaultModel) {
                target.availableModels.insert(defaultModel, at: 0)
            }
        }
        if let timeout = args["timeout"]?.doubleValue {
            guard timeout > 0 else { return .error("Parameter 'timeout' must be > 0.") }
            target.timeout = timeout
        }

        userPreferences.saveProfile(target)
        if args["set_as_default"]?.boolValue == true {
            userPreferences.setDefaultProfile(target)
        }

        let updated = userPreferences.getProfile(id: target.id) ?? target
        let active = userPreferences.getActiveConfig()
        return .json(.object([
            "provider": serializeProvider(updated, includeSecrets: false),
            "active_provider_id": .string(active.profile.id.uuidString),
            "active_model": .string(active.model)
        ]))
    }

    private func handleDeleteAIProvider(_ args: [String: JSONValue]) -> MCPToolCallResult {
        guard let target = findProvider(idString: args["id"]?.stringValue, name: args["name"]?.stringValue) else {
            return .error("AI provider not found. Specify a valid 'id' or 'name'.")
        }
        userPreferences.deleteProfile(target)
        let active = userPreferences.getActiveConfig()
        return .json(.object([
            "deleted_provider_id": .string(target.id.uuidString),
            "deleted_provider_name": .string(target.name),
            "remaining_count": .from(userPreferences.aiServiceProfiles.count),
            "active_provider_id": .string(active.profile.id.uuidString),
            "active_provider_name": .string(active.profile.name),
            "active_model": .string(active.model)
        ]))
    }

    private func handleSetActiveAIModel(_ args: [String: JSONValue]) -> MCPToolCallResult {
        var target: AIServiceProfile?
        if args["provider_id"] != nil || args["provider_name"] != nil {
            guard let found = findProvider(idString: args["provider_id"]?.stringValue, name: args["provider_name"]?.stringValue) else {
                return .error("AI provider not found for specified 'provider_id' / 'provider_name'.")
            }
            target = found
        } else {
            target = userPreferences.getDefaultProfile()
        }

        guard var provider = target else {
            return .error("No AI providers configured. Use 'add_ai_provider' first.")
        }

        if let model = args["model"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            provider.defaultModel = model
            if !provider.availableModels.isEmpty && !provider.availableModels.contains(model) {
                provider.availableModels.insert(model, at: 0)
            }
        }
        if let timeout = args["timeout"]?.doubleValue {
            guard timeout > 0 else { return .error("Parameter 'timeout' must be > 0.") }
            provider.timeout = timeout
        }

        userPreferences.saveProfile(provider)
        userPreferences.setDefaultProfile(provider)

        if let rawTrigger = args["ai_trigger"]?.stringValue {
            guard let trigger = VoiceAITrigger(rawValue: rawTrigger) else {
                return .error("Invalid 'ai_trigger': \(rawTrigger). Expected one of: off, shortcut, always.")
            }
            experiencePreferences.aiTrigger = trigger
        }

        let active = userPreferences.getActiveConfig()
        return .json(.object([
            "ai_trigger": .string(experiencePreferences.aiTrigger.rawValue),
            "active_provider": serializeProvider(active.profile, includeSecrets: false),
            "active_model": .string(active.model),
            "active_timeout_seconds": .double(active.timeout)
        ]))
    }

    private func handleFetchAIProviderModels(_ args: [String: JSONValue]) async -> MCPToolCallResult {
        let target: AIServiceProfile?
        if args["provider_id"] != nil || args["provider_name"] != nil {
            target = findProvider(idString: args["provider_id"]?.stringValue, name: args["provider_name"]?.stringValue)
        } else {
            target = userPreferences.getDefaultProfile()
        }

        guard let profile = target else {
            return .error("AI provider not found.")
        }

        let endpoint = profile.effectiveEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !endpoint.isEmpty else {
            return .error("Provider '\(profile.name)' has an empty endpoint.")
        }

        let saveToProvider = args["save_to_provider"]?.boolValue ?? false
        if saveToProvider && !userPreferences.canWriteMCP {
            return .error("Cannot save fetched models because MCP write access is disabled.")
        }

        do {
            let fetched: [String]
            if profile.protocolType == .ollama {
                let details = try await OllamaService.shared.fetchModelsWithDetails(
                    endpoint: endpoint,
                    apiToken: profile.apiKey.isEmpty ? nil : profile.apiKey
                )
                fetched = details.map(\.name)
            } else if profile.protocolType == .magpie {
                fetched = try await OllamaService.shared.fetchOpenAICompatibleModels(
                    endpoint: endpoint,
                    apiToken: profile.apiKey.isEmpty ? nil : profile.apiKey
                )
            } else {
                let kind = ProviderProtocolKind(protocolType: profile.protocolType) ?? .chat
                fetched = try await AIVendorProbeService.shared.fetchModels(
                    baseURL: endpoint,
                    apiKey: profile.apiKey,
                    kind: kind
                )
            }

            if saveToProvider && !fetched.isEmpty, var latest = userPreferences.getProfile(id: profile.id) {
                latest.availableModels = fetched
                if latest.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    latest.defaultModel = fetched[0]
                }
                userPreferences.saveProfile(latest)
            }

            return .json(.object([
                "provider_id": .string(profile.id.uuidString),
                "provider_name": .string(profile.name),
                "endpoint": .string(endpoint),
                "saved_to_provider": .bool(saveToProvider && !fetched.isEmpty),
                "count": .from(fetched.count),
                "models": .array(fetched.map { .string($0) })
            ]))
        } catch {
            return .error("Failed to fetch models from '\(profile.name)' (\(endpoint)): \(error.localizedDescription)")
        }
    }

    private func findProvider(idString: String?, name: String?) -> AIServiceProfile? {
        if let idString, let uuid = UUID(uuidString: idString) {
            return userPreferences.getProfile(id: uuid)
        }
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            if let exact = userPreferences.aiServiceProfiles.first(where: { $0.name == name }) {
                return exact
            }
            return userPreferences.aiServiceProfiles.first(where: {
                $0.name.caseInsensitiveCompare(name) == .orderedSame
            })
        }
        return nil
    }

    private func serializeProvider(_ profile: AIServiceProfile, includeSecrets: Bool) -> JSONValue {
        .object([
            "id": .string(profile.id.uuidString),
            "name": .string(profile.name),
            "protocol_type": .string(profile.protocolType.rawValue),
            "protocol_display_name": .string(profile.protocolType.displayName),
            "endpoint": .string(profile.effectiveEndpoint),
            "has_api_key": .bool(!profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
            "api_key": .string(includeSecrets ? profile.apiKey : Self.maskSecret(profile.apiKey)),
            "default_model": .string(profile.defaultModel),
            "available_models": .array(profile.availableModels.map { .string($0) }),
            "selectable_models": .array(profile.selectableModels.map { .string($0) }),
            "timeout_seconds": .double(profile.timeout),
            "is_default": .bool(profile.isDefault),
            "created_at": .string(formatISO8601(profile.createdAt)),
            "updated_at": .string(formatISO8601(profile.updatedAt))
        ])
    }

    // MARK: - AI Vocabulary (易错词)

    private func handleListAIVocabulary(_ args: [String: JSONValue]) -> MCPToolCallResult {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let matched: [AIVocabularyWord]
        if query.isEmpty {
            matched = aiVocabulary.words
        } else {
            matched = aiVocabulary.words.filter { entry in
                entry.word.localizedCaseInsensitiveContains(query)
                    || entry.effectivePhonetic.localizedCaseInsensitiveContains(query)
                    || entry.similarSounds.contains(where: { $0.localizedCaseInsensitiveContains(query) })
                    || entry.note.localizedCaseInsensitiveContains(query)
            }
        }
        return .json(.object([
            "enabled": .bool(aiVocabulary.isEnabled),
            "total_count": .from(aiVocabulary.words.count),
            "matched_count": .from(matched.count),
            "words": .array(matched.map { serializeVocabularyWord($0) })
        ]))
    }

    private func handleAddAIVocabulary(_ args: [String: JSONValue]) -> MCPToolCallResult {
        guard let word = args["word"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !word.isEmpty else {
            return .error("Missing or empty required parameter 'word'.")
        }
        let phonetic = args["phonetic"]?.stringValue
        let similarSounds = args["similar_sounds"]?.stringArrayValue ?? []
        let note = args["note"]?.stringValue ?? ""
        let enabled = args["is_enabled"]?.boolValue ?? true

        guard let saved = aiVocabulary.add(
            word: word,
            phonetic: phonetic,
            similarSounds: similarSounds,
            note: note,
            isEnabled: enabled
        ) else {
            return .error("Failed to save vocabulary word.")
        }
        return .json(.object([
            "entry": serializeVocabularyWord(saved),
            "total_count": .from(aiVocabulary.words.count)
        ]))
    }

    private func handleUpdateAIVocabulary(_ args: [String: JSONValue]) -> MCPToolCallResult {
        guard var target = findVocabularyEntry(idString: args["id"]?.stringValue, word: args["word"]?.stringValue) else {
            return .error("AI vocabulary entry not found. Specify a valid 'id' or 'word'.")
        }
        if let newWord = args["new_word"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !newWord.isEmpty {
            target.word = newWord
        }
        if let phonetic = args["phonetic"]?.stringValue {
            target.phonetic = phonetic
        }
        if let similar = args["similar_sounds"]?.stringArrayValue {
            target.similarSounds = similar
        }
        if let note = args["note"]?.stringValue {
            target.note = note
        }
        if let enabled = args["is_enabled"]?.boolValue {
            target.isEnabled = enabled
        }
        aiVocabulary.update(target)
        let updated = aiVocabulary.words.first(where: { $0.id == target.id }) ?? target
        return .json(.object([
            "entry": serializeVocabularyWord(updated)
        ]))
    }

    private func handleDeleteAIVocabulary(_ args: [String: JSONValue]) -> MCPToolCallResult {
        guard let target = findVocabularyEntry(idString: args["id"]?.stringValue, word: args["word"]?.stringValue) else {
            return .error("AI vocabulary entry not found. Specify a valid 'id' or 'word'.")
        }
        aiVocabulary.remove(id: target.id)
        return .json(.object([
            "deleted_id": .string(target.id.uuidString),
            "deleted_word": .string(target.word),
            "remaining_count": .from(aiVocabulary.words.count)
        ]))
    }

    private func findVocabularyEntry(idString: String?, word: String?) -> AIVocabularyWord? {
        if let idString, let uuid = UUID(uuidString: idString) {
            return aiVocabulary.words.first(where: { $0.id == uuid })
        }
        if let word = word?.trimmingCharacters(in: .whitespacesAndNewlines), !word.isEmpty {
            return aiVocabulary.words.first(where: { $0.word.caseInsensitiveCompare(word) == .orderedSame })
        }
        return nil
    }

    private func serializeVocabularyWord(_ entry: AIVocabularyWord) -> JSONValue {
        .object([
            "id": .string(entry.id.uuidString),
            "word": .string(entry.word),
            "phonetic": .string(entry.effectivePhonetic),
            "similar_sounds": .array(entry.similarSounds.map { .string($0) }),
            "note": .string(entry.note),
            "is_enabled": .bool(entry.isEnabled),
            "created_at": .string(formatISO8601(entry.createdAt)),
            "updated_at": .string(formatISO8601(entry.updatedAt))
        ])
    }

    // MARK: - Settings Read & Update

    private func handleGetSettings() -> MCPToolCallResult {
        .json(buildSettingsJSON())
    }

    private func buildSettingsJSON() -> JSONValue {
        let active = userPreferences.getActiveConfig()
        let ime = imeBridge.load()
        let preferredSpeechModel = defaults.string(forKey: "preferredSpeechModel") ?? SpeechModelVariant.preferred.rawValue

        return .object([
            "general": .object([
                "app_version": .string(MCPProtocolConstants.serverVersion),
                "default_language": .string(userPreferences.defaultLanguage),
                "hide_dock_icon": .bool(userPreferences.hideDockIcon)
            ]),
            "voice": .object([
                "voice_input_language": .string(userPreferences.voiceInputLanguage),
                "preferred_speech_model": .string(preferredSpeechModel),
                "hotkey_trigger_mode": .string(userPreferences.hotkeyTriggerMode.rawValue),
                "enable_incremental_transcription": .bool(userPreferences.enableIncrementalTranscription),
                "silence_detection_duration": .double(userPreferences.silenceDetectionDuration),
                "voice_input_release_tail_buffer_seconds": .double(userPreferences.voiceInputReleaseTailBufferSeconds),
                "use_direct_text_insertion": .bool(userPreferences.useDirectTextInsertion),
                "waveform_window_position": .string(userPreferences.waveformWindowPosition.rawValue),
                "waveform_window_style": .string(userPreferences.waveformWindowStyle.rawValue),
                "waveform_window_color_style": .string(userPreferences.waveformWindowColorStyle.rawValue),
                "enable_local_auto_correction": .bool(commonMistakes.enableAutoCorrection)
            ]),
            "ai": .object([
                "ai_trigger": .string(experiencePreferences.aiTrigger.rawValue),
                "active_provider_id": .string(active.profile.id.uuidString),
                "active_provider_name": .string(active.profile.name),
                "active_model": .string(active.model),
                "active_timeout_seconds": .double(active.timeout),
                "ai_system_prompt": .string(userPreferences.aiSystemPrompt),
                "allow_reference_context": .bool(experiencePreferences.allowReferenceContext),
                "enable_ai_contextual_rewrite": .bool(userPreferences.enableAIContextualRewrite),
                "enable_power_mode": .bool(contextProfiles.enablePowerMode),
                "enable_ai_vocabulary": .bool(aiVocabulary.isEnabled)
            ]),
            "privacy": .object([
                "retain_audio": .bool(experiencePreferences.retainAudio),
                "audio_retention_policy": .string(experiencePreferences.retention.rawValue),
                "record_candidate_usage": .bool(ime.recordsCandidateUsage)
            ]),
            "ime": .object([
                "schema": .string(ime.schema.rawValue),
                "enable_user_dict": .bool(ime.enableUserDict),
                "candidate_page_size": .from(ime.pageSize),
                "enable_global_voice_hotkey": .bool(ime.enablesGlobalVoiceHotkey),
                "candidate_appearance_layout": .string(ime.appearance.layout.rawValue),
                "candidate_appearance_font_size": .double(ime.appearance.fontSize),
                "candidate_appearance_follow_system_dark_mode": .bool(ime.appearance.followSystemDarkMode)
            ]),
            "mcp": .object([
                "enabled": .bool(userPreferences.canUseMCP),
                "allow_write": .bool(userPreferences.canWriteMCP)
            ])
        ])
    }

    private func handleUpdateSettings(_ args: [String: JSONValue]) async -> MCPToolCallResult {
        var updatedFields: [String] = []

        if let val = args["default_language"]?.stringValue {
            let allowed = ["zh-Hans", "en", "ja", "ko", "yue"]
            guard allowed.contains(val) else {
                return .error("Invalid 'default_language': \(val). Allowed: \(allowed.joined(separator: ", ")).")
            }
            userPreferences.defaultLanguage = val
            applyInterfaceLanguage(val)
            updatedFields.append("default_language")
        }

        if let val = args["hide_dock_icon"]?.boolValue {
            userPreferences.hideDockIcon = val
            updatedFields.append("hide_dock_icon")
        }

        if let val = args["voice_input_language"]?.stringValue {
            let allowed = ["auto", "zh", "en", "yue", "ja", "ko"]
            guard allowed.contains(val) else {
                return .error("Invalid 'voice_input_language': \(val). Allowed: \(allowed.joined(separator: ", ")).")
            }
            userPreferences.voiceInputLanguage = val
            updatedFields.append("voice_input_language")
        }

        if let val = args["preferred_speech_model"]?.stringValue {
            guard SpeechModelVariant(rawValue: val) != nil else {
                return .error("Invalid 'preferred_speech_model': \(val). Allowed: int8, float32.")
            }
            defaults.set(val, forKey: "preferredSpeechModel")
            updatedFields.append("preferred_speech_model")
        }

        if let val = args["hotkey_trigger_mode"]?.stringValue {
            guard let mode = HotkeyTriggerMode(rawValue: val) else {
                return .error("Invalid 'hotkey_trigger_mode': \(val). Allowed: pushToTalk, toggle, hybrid.")
            }
            userPreferences.hotkeyTriggerMode = mode
            updatedFields.append("hotkey_trigger_mode")
        }

        if let val = args["enable_incremental_transcription"]?.boolValue {
            userPreferences.enableIncrementalTranscription = val
            updatedFields.append("enable_incremental_transcription")
        }

        if let val = args["silence_detection_duration"]?.doubleValue {
            guard (0.5...2.0).contains(val) else {
                return .error("'silence_detection_duration' must be between 0.5 and 2.0 seconds.")
            }
            userPreferences.silenceDetectionDuration = val
            updatedFields.append("silence_detection_duration")
        }

        if let val = args["voice_input_release_tail_buffer_seconds"]?.doubleValue {
            guard (0.0...1.0).contains(val) else {
                return .error("'voice_input_release_tail_buffer_seconds' must be between 0.0 and 1.0 seconds.")
            }
            userPreferences.voiceInputReleaseTailBufferSeconds = val
            updatedFields.append("voice_input_release_tail_buffer_seconds")
        }

        if let val = args["use_direct_text_insertion"]?.boolValue {
            userPreferences.useDirectTextInsertion = val
            updatedFields.append("use_direct_text_insertion")
        }

        if let val = args["waveform_window_position"]?.stringValue {
            guard let pos = WaveformWindowPosition(rawValue: val) else {
                return .error("Invalid 'waveform_window_position': \(val).")
            }
            userPreferences.waveformWindowPosition = pos
            updatedFields.append("waveform_window_position")
        }

        if let val = args["waveform_window_style"]?.stringValue {
            guard let style = WaveformWindowStyle(rawValue: val) else {
                return .error("Invalid 'waveform_window_style': \(val).")
            }
            userPreferences.waveformWindowStyle = style
            updatedFields.append("waveform_window_style")
        }

        if let val = args["waveform_window_color_style"]?.stringValue {
            guard let colorStyle = WaveformWindowColorStyle(rawValue: val) else {
                return .error("Invalid 'waveform_window_color_style': \(val).")
            }
            userPreferences.waveformWindowColorStyle = colorStyle
            updatedFields.append("waveform_window_color_style")
        }

        if let val = args["enable_local_auto_correction"]?.boolValue {
            commonMistakes.enableAutoCorrection = val
            updatedFields.append("enable_local_auto_correction")
        }

        if let val = args["ai_trigger"]?.stringValue {
            guard let trigger = VoiceAITrigger(rawValue: val) else {
                return .error("Invalid 'ai_trigger': \(val). Allowed: off, shortcut, always.")
            }
            experiencePreferences.aiTrigger = trigger
            updatedFields.append("ai_trigger")
        }

        if args["reset_ai_system_prompt"]?.boolValue == true {
            userPreferences.aiSystemPrompt = UserPreferences.defaultAISystemPrompt
            updatedFields.append("ai_system_prompt")
        } else if let val = args["ai_system_prompt"]?.stringValue {
            userPreferences.aiSystemPrompt = val
            updatedFields.append("ai_system_prompt")
        }

        if let val = args["allow_reference_context"]?.boolValue {
            experiencePreferences.allowReferenceContext = val
            updatedFields.append("allow_reference_context")
        }

        if let val = args["enable_ai_contextual_rewrite"]?.boolValue {
            userPreferences.enableAIContextualRewrite = val
            updatedFields.append("enable_ai_contextual_rewrite")
        }

        if let val = args["enable_power_mode"]?.boolValue {
            contextProfiles.enablePowerMode = val
            updatedFields.append("enable_power_mode")
        }

        if let val = args["enable_ai_vocabulary"]?.boolValue {
            aiVocabulary.isEnabled = val
            updatedFields.append("enable_ai_vocabulary")
        }

        if let val = args["retain_audio"]?.boolValue {
            experiencePreferences.retainAudio = val
            updatedFields.append("retain_audio")
        }

        if let val = args["audio_retention_policy"]?.stringValue {
            guard let policy = AudioRetentionPolicy(rawValue: val) else {
                return .error("Invalid 'audio_retention_policy': \(val). Allowed: recent500, fiveGB.")
            }
            experiencePreferences.retention = policy
            await voiceArchive.trim()
            updatedFields.append("audio_retention_policy")
        }

        if let val = args["record_candidate_usage"]?.boolValue {
            imeBridge.setCandidateUsageRecording(val)
            updatedFields.append("record_candidate_usage")
        }

        if let val = args["ime_schema"]?.stringValue {
            guard let schema = IMESchema(rawValue: val) else {
                return .error("Invalid 'ime_schema': \(val). Allowed: wubi_pinyin, wubi86, pinyin_simp.")
            }
            imeBridge.setSchema(schema)
            updatedFields.append("ime_schema")
        }

        if let val = args["ime_enable_user_dict"]?.boolValue {
            imeBridge.setUserDictEnabled(val)
            updatedFields.append("ime_enable_user_dict")
        }

        if let val = args["ime_candidate_page_size"]?.intValue {
            guard IMESettings.pageSizeRange.contains(val) else {
                return .error("'ime_candidate_page_size' must be between 5 and 9.")
            }
            imeBridge.setPageSize(val)
            updatedFields.append("ime_candidate_page_size")
        }

        if let val = args["enable_global_voice_hotkey"]?.boolValue {
            imeBridge.setGlobalVoiceHotkeyEnabled(val)
            updatedFields.append("enable_global_voice_hotkey")
        }

        if let val = args["ime_candidate_preset"]?.stringValue {
            guard let preset = CandidatePreset(rawValue: val) else {
                return .error("Invalid 'ime_candidate_preset': \(val).")
            }
            imeBridge.setAppearance(preset.appearance)
            updatedFields.append("ime_candidate_preset")
        }

        return .json(.object([
            "updated_fields": .array(updatedFields.map { .string($0) }),
            "settings": buildSettingsJSON()
        ]))
    }

    // MARK: - Helpers

    nonisolated static func maskSecret(_ secret: String) -> String {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.count <= 8 {
            return String(repeating: "*", count: trimmed.count)
        }
        return "\(trimmed.prefix(4))...\(trimmed.suffix(4))"
    }

    private func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private func parseISO8601(_ string: String?) -> Date? {
        guard let string = string?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else {
            return nil
        }
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFrac.date(from: string) { return date }
        let basic = ISO8601DateFormatter()
        basic.formatOptions = [.withInternetDateTime]
        return basic.date(from: string)
    }
}

nonisolated enum MCPToolError: LocalizedError, Sendable {
    case disabled(String)
    case invalidArguments(String)
    case notFound(String)

    var errorDescription: String? {
        switch self {
        case .disabled(let msg), .invalidArguments(let msg), .notFound(let msg):
            return msg
        }
    }
}

private extension String {
    var nonEmptyOrNil: String? {
        isEmpty ? nil : self
    }
}
