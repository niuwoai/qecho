//
//  MCPToolCatalog.swift
//  fastv
//
//  stdio MCP 工具与资源的权威清单（供 MCP 协议 tools/list、resources/list 与设置页展示共用）。
//

import Foundation

nonisolated enum MCPToolCategory: String, CaseIterable, Identifiable, Sendable {
    case voiceArchive
    case aiHistory
    case aiProviders
    case settings

    var id: String { rawValue }
}

nonisolated struct MCPToolCatalogItem: Identifiable, Sendable {
    let definition: MCPToolDefinition
    let category: MCPToolCategory
    let requiresWriteAccess: Bool

    var id: String { definition.name }
    var name: String { definition.name }
}

nonisolated enum MCPToolCatalog {
    static let supportedProtocolTypes = [
        "openai", "responses", "azure_openai", "dashscope", "ollama", "magpie",
        "claude", "some_im", "gemini", "openrouter", "zhipu_ai",
        "minimax_cn", "minimax_global", "custom"
    ]
    static let supportedSpeechModels = ["int8", "float32"]
    static let supportedHotkeyTriggerModes = ["pushToTalk", "toggle", "hybrid"]
    static let supportedWaveformPositions = [
        "topLeft", "topRight", "bottomLeft", "bottomRight", "bottomCenter", "followCursor"
    ]
    static let supportedWaveformStyles = ["minimal", "compact", "normal", "large"]
    static let supportedWaveformColorStyles = [
        "blue", "purple", "pink", "green", "orange", "red",
        "blackWhite", "whiteBlack", "darkGrayWhite",
        "darkBlueCyan", "darkPurplePink", "darkGreenLime", "darkRedCoral",
        "darkGrayBlue", "darkGrayGreen", "darkGrayOrange", "darkGrayPink",
        "darkGrayPurple", "darkGrayRed", "darkGrayYellow", "darkGrayCyan"
    ]
    static let supportedAITriggers = ["off", "shortcut", "always"]
    static let supportedAudioRetentionPolicies = ["recent500", "fiveGB"]
    static let supportedIMESchemas = ["wubi_pinyin", "wubi86", "pinyin_simp"]
    static let supportedCandidatePresets = [
        "classicLight", "night", "wechatGreen", "minimalMono", "bigReading", "verticalInk"
    ]

    static let allItems: [MCPToolCatalogItem] = [
        // MARK: - 语音存档与转写文字
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "list_voice_archives",
                description: "Query archived voice recordings (WAV files & raw/corrected/final/reference transcripts) from QEcho's local evaluation archive.",
                inputSchema: schema(
                    properties: [
                        "limit": prop("integer", "Maximum number of records to return (1-200, default 20)."),
                        "offset": prop("integer", "Pagination offset (default 0)."),
                        "query": prop("string", "Optional keyword to filter across raw_text, corrected_text, final_text, and reference_text."),
                        "status": prop("string", "Optional status filter (e.g. captured, recognized, empty, recognitionFailed)."),
                        "language": prop("string", "Optional recognition language filter (e.g. auto, zh, en, yue, ja, ko)."),
                        "since": prop("string", "Optional ISO-8601 start timestamp (inclusive)."),
                        "until": prop("string", "Optional ISO-8601 end timestamp (inclusive).")
                    ]
                ),
                annotations: readOnlyAnnotations
            ),
            category: .voiceArchive,
            requiresWriteAccess: false
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "get_voice_archive",
                description: "Get full details and WAV audio file info for a single archived voice recording by ID. Optionally return base64 WAV audio or export the WAV file to a local path.",
                inputSchema: schema(
                    properties: [
                        "id": prop("string", "UUID of the archived voice recording."),
                        "include_audio_base64": prop("boolean", "If true, include WAV audio as base64 in JSON and as an MCP audio content block (up to 15 MB). Default false."),
                        "export_to_path": prop("string", "Optional absolute destination file path to copy the WAV file to.")
                    ],
                    required: ["id"]
                ),
                annotations: readOnlyAnnotations
            ),
            category: .voiceArchive,
            requiresWriteAccess: false
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "update_voice_archive_reference",
                description: "Set or update the ground-truth reference_text on an archived voice recording and calculate its Character Error Rate (CER).",
                inputSchema: schema(
                    properties: [
                        "id": prop("string", "UUID of the archived voice recording."),
                        "reference_text": prop("string", "Ground-truth reference transcript text.")
                    ],
                    required: ["id", "reference_text"]
                ),
                annotations: writeAnnotations(destructive: false, idempotent: true)
            ),
            category: .voiceArchive,
            requiresWriteAccess: true
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "list_voice_transcripts",
                description: "Query transcribed voice input text history (SQLite, up to 100k records) with keyword/time filtering and usage statistics.",
                inputSchema: schema(
                    properties: [
                        "limit": prop("integer", "Maximum number of records to return (1-200, default 20)."),
                        "offset": prop("integer", "Pagination offset (default 0)."),
                        "query": prop("string", "Optional keyword to search inside transcribed text."),
                        "since": prop("string", "Optional ISO-8601 start timestamp (inclusive)."),
                        "until": prop("string", "Optional ISO-8601 end timestamp (inclusive).")
                    ]
                ),
                annotations: readOnlyAnnotations
            ),
            category: .voiceArchive,
            requiresWriteAccess: false
        ),

        // MARK: - AI 校正前后结果历史
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "list_ai_processing_history",
                description: "Query AI text correction history showing original_text (before AI), processed_text (after AI), status (succeeded/fallback/failed), provider/model used, latency, and error/fallback reasons.",
                inputSchema: schema(
                    properties: [
                        "limit": prop("integer", "Maximum number of records to return (1-200, default 20)."),
                        "offset": prop("integer", "Pagination offset (default 0)."),
                        "status": enumProp(["succeeded", "fallback", "failed"], "Optional status filter."),
                        "kind": enumProp(["optimization", "rewrite", "test"], "Optional processing kind filter."),
                        "query": prop("string", "Optional keyword search across original_text, processed_text, service_name, model, and error_message."),
                        "only_modified": prop("boolean", "Optional filter: true returns only records where AI changed the text; false returns unchanged records."),
                        "since": prop("string", "Optional ISO-8601 start timestamp (inclusive)."),
                        "until": prop("string", "Optional ISO-8601 end timestamp (inclusive).")
                    ]
                ),
                annotations: readOnlyAnnotations
            ),
            category: .aiHistory,
            requiresWriteAccess: false
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "get_ai_processing_record",
                description: "Get a single AI text processing record by UUID, including full original_text and processed_text.",
                inputSchema: schema(
                    properties: [
                        "id": prop("string", "UUID of the AI processing history record.")
                    ],
                    required: ["id"]
                ),
                annotations: readOnlyAnnotations
            ),
            category: .aiHistory,
            requiresWriteAccess: false
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "test_ai_correction",
                description: "Run QEcho's AI text correction pipeline on sample input text using the active (or specified) provider/model and return before/after text, fallback status, and latency.",
                inputSchema: schema(
                    properties: [
                        "text": prop("string", "Sample transcribed text to process with AI."),
                        "provider_id": prop("string", "Optional AI provider UUID override."),
                        "provider_name": prop("string", "Optional AI provider name override."),
                        "model": prop("string", "Optional model name override."),
                        "record_history": prop("boolean", "Whether to save this test run into AI processing history (default true).")
                    ],
                    required: ["text"]
                ),
                annotations: MCPToolAnnotations(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true)
            ),
            category: .aiHistory,
            requiresWriteAccess: false
        ),

        // MARK: - AI 配置与 Provider 管理
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "get_ai_config",
                description: "Get comprehensive AI configuration: active provider & model, trigger mode, system prompt, reference context, contextual rewrite, Power Mode context profiles, all providers, local speech model info, and common mistake rules summary.",
                inputSchema: schema(
                    properties: [
                        "include_secrets": prop("boolean", "If true, return full API keys instead of masked values. Default false.")
                    ]
                ),
                annotations: readOnlyAnnotations
            ),
            category: .aiProviders,
            requiresWriteAccess: false
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "list_ai_providers",
                description: "List all configured AI providers and metadata of all supported protocol_types (default endpoints, API key requirements, recommended models).",
                inputSchema: schema(
                    properties: [
                        "include_secrets": prop("boolean", "If true, include full API keys. Default false.")
                    ]
                ),
                annotations: readOnlyAnnotations
            ),
            category: .aiProviders,
            requiresWriteAccess: false
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "add_ai_provider",
                description: "Add a new AI provider profile (AIServiceProfile). Optionally set it as the active default provider for AI text correction.",
                inputSchema: schema(
                    properties: [
                        "name": prop("string", "Display name for the AI provider (required)."),
                        "protocol_type": enumProp(
                            Self.supportedProtocolTypes,
                            "Protocol type of the provider (required)."
                        ),
                        "endpoint": prop("string", "API base endpoint URL. Optional if the protocol has a default endpoint."),
                        "api_key": prop("string", "API key / token (optional for local providers like ollama or magpie)."),
                        "default_model": prop("string", "Default model identifier for this provider."),
                        "available_models": stringArrayProp("Optional list of selectable model identifiers."),
                        "timeout": prop("number", "Request timeout in seconds (optional; defaults to protocol default)."),
                        "set_as_default": prop("boolean", "If true, immediately select this provider as the active AI correction provider (default false).")
                    ],
                    required: ["name", "protocol_type"]
                ),
                annotations: writeAnnotations(destructive: false, idempotent: false)
            ),
            category: .aiProviders,
            requiresWriteAccess: true
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "update_ai_provider",
                description: "Update an existing AI provider by id or name.",
                inputSchema: schema(
                    properties: [
                        "id": prop("string", "UUID of the provider to update."),
                        "name": prop("string", "Current name of the provider to look up (used if id is omitted)."),
                        "new_name": prop("string", "Optional new display name."),
                        "protocol_type": enumProp(Self.supportedProtocolTypes, "Optional updated protocol type."),
                        "endpoint": prop("string", "Optional updated API endpoint URL."),
                        "api_key": prop("string", "Optional updated API key."),
                        "default_model": prop("string", "Optional updated default model."),
                        "available_models": stringArrayProp("Optional updated available model list."),
                        "timeout": prop("number", "Optional updated timeout in seconds."),
                        "set_as_default": prop("boolean", "If true, set this provider as the active default provider.")
                    ]
                ),
                annotations: writeAnnotations(destructive: false, idempotent: true)
            ),
            category: .aiProviders,
            requiresWriteAccess: true
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "delete_ai_provider",
                description: "Delete an AI provider by id or name.",
                inputSchema: schema(
                    properties: [
                        "id": prop("string", "UUID of the provider to delete."),
                        "name": prop("string", "Name of the provider to delete (used if id is omitted).")
                    ]
                ),
                annotations: writeAnnotations(destructive: true, idempotent: true)
            ),
            category: .aiProviders,
            requiresWriteAccess: true
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "set_active_ai_model",
                description: "Select which AI provider and/or model is used for AI voice text correction, and optionally adjust timeout or ai_trigger mode.",
                inputSchema: schema(
                    properties: [
                        "provider_id": prop("string", "Optional UUID of the AI provider to make active. Omit to keep the current default provider."),
                        "provider_name": prop("string", "Optional name of the AI provider to make active (used if provider_id is omitted)."),
                        "model": prop("string", "Optional model identifier to select on the active provider."),
                        "timeout": prop("number", "Optional timeout in seconds for the active provider."),
                        "ai_trigger": enumProp(["off", "shortcut", "always"], "Optional AI correction trigger mode.")
                    ]
                ),
                annotations: writeAnnotations(destructive: false, idempotent: true)
            ),
            category: .aiProviders,
            requiresWriteAccess: true
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "fetch_ai_provider_models",
                description: "Fetch the live model list from an AI provider's API endpoint, optionally saving it to the provider's available_models.",
                inputSchema: schema(
                    properties: [
                        "provider_id": prop("string", "Optional provider UUID (defaults to active default provider)."),
                        "provider_name": prop("string", "Optional provider name."),
                        "save_to_provider": prop("boolean", "If true and MCP writes are enabled, persist fetched models into the provider profile (default false).")
                    ]
                ),
                annotations: MCPToolAnnotations(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: true)
            ),
            category: .aiProviders,
            requiresWriteAccess: false
        ),

        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "list_ai_vocabulary",
                description: "List custom AI error-prone vocabulary words (with auto/custom phonetic readings and near-sound aliases) used during AI voice correction.",
                inputSchema: schema(
                    properties: [
                        "query": prop("string", "Optional keyword to filter by word, phonetic reading, similar sounds, or note.")
                    ]
                ),
                annotations: readOnlyAnnotations
            ),
            category: .aiProviders,
            requiresWriteAccess: false
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "add_ai_vocabulary",
                description: "Add (or merge) a custom AI error-prone vocabulary word with optional phonetic reading (auto-generated pinyin for Chinese if omitted) and near-sound misrecognition aliases.",
                inputSchema: schema(
                    properties: [
                        "word": prop("string", "Correct target word (required)."),
                        "phonetic": prop("string", "Optional phonetic / pinyin reading (auto-generated for Chinese if omitted)."),
                        "similar_sounds": stringArrayProp("Optional list of near-sound / commonly misheard aliases."),
                        "note": prop("string", "Optional short context note."),
                        "is_enabled": prop("boolean", "Whether this entry is enabled (default true).")
                    ],
                    required: ["word"]
                ),
                annotations: writeAnnotations(destructive: false, idempotent: true)
            ),
            category: .aiProviders,
            requiresWriteAccess: true
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "update_ai_vocabulary",
                description: "Update an existing custom AI vocabulary entry by id or word.",
                inputSchema: schema(
                    properties: [
                        "id": prop("string", "UUID of the vocabulary entry."),
                        "word": prop("string", "Current word to look up (used if id is omitted)."),
                        "new_word": prop("string", "Optional updated correct word."),
                        "phonetic": prop("string", "Optional updated phonetic / pinyin reading (empty string regenerates auto-pinyin)."),
                        "similar_sounds": stringArrayProp("Optional updated list of near-sound aliases."),
                        "note": prop("string", "Optional updated note."),
                        "is_enabled": prop("boolean", "Optional enabled state.")
                    ]
                ),
                annotations: writeAnnotations(destructive: false, idempotent: true)
            ),
            category: .aiProviders,
            requiresWriteAccess: true
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "delete_ai_vocabulary",
                description: "Delete a custom AI vocabulary entry by id or word.",
                inputSchema: schema(
                    properties: [
                        "id": prop("string", "UUID of the vocabulary entry to delete."),
                        "word": prop("string", "Word to delete (used if id is omitted).")
                    ]
                ),
                annotations: writeAnnotations(destructive: true, idempotent: true)
            ),
            category: .aiProviders,
            requiresWriteAccess: true
        ),

        // MARK: - 应用设置读写
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "get_settings",
                description: "Get all QEcho application settings grouped by general, voice, ai, privacy, ime, and mcp.",
                inputSchema: schema(properties: [:]),
                annotations: readOnlyAnnotations
            ),
            category: .settings,
            requiresWriteAccess: false
        ),
        MCPToolCatalogItem(
            definition: MCPToolDefinition(
                name: "update_settings",
                description: "Update one or more QEcho application settings (general, voice, AI behavior/prompt, audio retention/privacy, and IME preferences). Changes apply immediately when QEcho is running.",
                inputSchema: schema(
                    properties: [
                        "default_language": enumProp(["zh-Hans", "en", "ja", "ko", "yue"], "UI language."),
                        "hide_dock_icon": prop("boolean", "Hide Dock icon and keep only menu bar status item."),
                        "voice_input_language": enumProp(["auto", "zh", "en", "yue", "ja", "ko"], "Speech recognition language."),
                        "preferred_speech_model": enumProp(Self.supportedSpeechModels, "Preferred local ASR model variant (int8 or float32)."),
                        "hotkey_trigger_mode": enumProp(Self.supportedHotkeyTriggerModes, "Voice hotkey trigger mode."),
                        "enable_incremental_transcription": prop("boolean", "Enable incremental silence-segmented transcription."),
                        "silence_detection_duration": prop("number", "Silence pause duration in seconds (0.5 - 2.0)."),
                        "voice_input_release_tail_buffer_seconds": prop("number", "Tail audio recording buffer after releasing hotkey in seconds (0.0 - 1.0)."),
                        "use_direct_text_insertion": prop("boolean", "Use direct keyboard insertion (true) vs clipboard paste (false)."),
                        "waveform_window_position": enumProp(Self.supportedWaveformPositions, "Floating waveform toolbar position."),
                        "waveform_window_style": enumProp(Self.supportedWaveformStyles, "Floating waveform toolbar size/style."),
                        "waveform_window_color_style": enumProp(Self.supportedWaveformColorStyles, "Floating waveform toolbar color theme."),
                        "enable_local_auto_correction": prop("boolean", "Enable local common-mistake dictionary auto-correction."),
                        "ai_trigger": enumProp(Self.supportedAITriggers, "AI text processing trigger mode (off, shortcut, always)."),
                        "ai_system_prompt": prop("string", "Custom AI text optimization system prompt."),
                        "reset_ai_system_prompt": prop("boolean", "If true, reset ai_system_prompt to QEcho's built-in default prompt."),
                        "allow_reference_context": prop("boolean", "Allow passing short cursor context from active app to AI."),
                        "enable_ai_contextual_rewrite": prop("boolean", "Allow AI hotkey to rewrite selected text or previous sentence."),
                        "enable_power_mode": prop("boolean", "Enable Power Mode app/URL context prompt rules."),
                        "enable_ai_vocabulary": prop("boolean", "Enable AI custom error-prone vocabulary with phonetic / near-sound matching."),
                        "retain_audio": prop("boolean", "Retain local WAV audio files for evaluation archive."),
                        "audio_retention_policy": enumProp(Self.supportedAudioRetentionPolicies, "Audio archive retention limit (recent500 or fiveGB)."),
                        "record_candidate_usage": prop("boolean", "Record local IME candidate adoption statistics."),
                        "ime_schema": enumProp(Self.supportedIMESchemas, "QechoIME input schema (wubi_pinyin, wubi86, pinyin_simp)."),
                        "ime_enable_user_dict": prop("boolean", "Enable dynamic frequency ranking in QechoIME."),
                        "ime_candidate_page_size": prop("integer", "Number of candidates per page in QechoIME (5 - 9)."),
                        "enable_global_voice_hotkey": prop("boolean", "Listen for voice hotkeys globally even when QechoIME is not active."),
                        "ime_candidate_preset": enumProp(Self.supportedCandidatePresets, "Apply a preset candidate window visual theme.")
                    ]
                ),
                annotations: writeAnnotations(destructive: false, idempotent: true)
            ),
            category: .settings,
            requiresWriteAccess: true
        )
    ]

    static var definitions: [MCPToolDefinition] {
        allItems.map(\.definition)
    }

    static func item(named name: String) -> MCPToolCatalogItem? {
        allItems.first { $0.name == name }
    }

    static let staticResources: [MCPResourceDefinition] = [
        MCPResourceDefinition(
            uri: "qecho://settings",
            name: "QEcho Settings",
            description: "Current QEcho application, voice, AI, privacy, and IME settings.",
            mimeType: "application/json"
        ),
        MCPResourceDefinition(
            uri: "qecho://ai/config",
            name: "QEcho AI Configuration",
            description: "Active AI provider/model, system prompt, context rules, and configured providers (API keys masked).",
            mimeType: "application/json"
        ),
        MCPResourceDefinition(
            uri: "qecho://voice/archives",
            name: "Archived Voice Recordings",
            description: "Metadata and transcript list of locally archived WAV voice recordings.",
            mimeType: "application/json"
        ),
        MCPResourceDefinition(
            uri: "qecho://voice/transcripts/recent",
            name: "Recent Voice Transcripts",
            description: "Most recent 50 transcribed voice input records and summary statistics.",
            mimeType: "application/json"
        ),
        MCPResourceDefinition(
            uri: "qecho://ai/history/recent",
            name: "Recent AI Processing History",
            description: "Most recent 50 AI text correction records (before/after texts, status, model, latency).",
            mimeType: "application/json"
        )
    ]

    static let resourceTemplates: [MCPResourceTemplateDefinition] = [
        MCPResourceTemplateDefinition(
            uriTemplate: "qecho://voice/archive/{id}/audio",
            name: "Archived Voice Audio (WAV)",
            description: "Raw WAV audio binary blob for a specific archived voice recording UUID.",
            mimeType: "audio/wav"
        )
    ]

    // MARK: - Schema Builders

    private static let readOnlyAnnotations = MCPToolAnnotations(
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false
    )

    private static func writeAnnotations(destructive: Bool, idempotent: Bool) -> MCPToolAnnotations {
        MCPToolAnnotations(
            readOnlyHint: false,
            destructiveHint: destructive,
            idempotentHint: idempotent,
            openWorldHint: false
        )
    }

    private static func schema(properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        var obj: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(properties)
        ]
        if !required.isEmpty {
            obj["required"] = .array(required.map { .string($0) })
        }
        return .object(obj)
    }

    private static func prop(_ type: String, _ description: String) -> JSONValue {
        .object([
            "type": .string(type),
            "description": .string(description)
        ])
    }

    private static func enumProp(_ values: [String], _ description: String) -> JSONValue {
        .object([
            "type": .string("string"),
            "enum": .array(values.map { .string($0) }),
            "description": .string(description)
        ])
    }

    private static func stringArrayProp(_ description: String) -> JSONValue {
        .object([
            "type": .string("array"),
            "items": .object(["type": .string("string")]),
            "description": .string(description)
        ])
    }
}
