//
//  VoiceAIConfigResolveTests.swift
//  fastvTests
//
//  覆盖场景绑定移除后的升级迁移与生效配置解析纯函数：
//  1. 有效旧版 voice_input_optimization 绑定升级后自动晋升为默认 provider，并折入 modelOverride / timeoutOverride
//  2. 悬空绑定或空数据不会破坏现有 profiles，也不会静默禁用语音 AI
//  3. resolveActiveConfig 按 默认 provider → 首条 provider → 旧版兼容回退 顺序解析
//

import Testing
import Foundation
@testable import musetype

@Suite("语音 AI 配置升级迁移与解析")
@MainActor
struct VoiceAIConfigResolveTests {

    @Test("有效 voice_input_optimization 绑定升级后晋升为默认 Provider 并折入模型与超时覆盖")
    func migratesValidVoiceBindingIntoDefaultProfile() throws {
        let ollama = AIServiceProfile(
            id: UUID(),
            name: "Ollama (本地)",
            protocolType: .ollama,
            endpoint: "http://127.0.0.1:11434",
            defaultModel: "gemma4:e4b-it-qat",
            timeout: 60,
            isDefault: true
        )
        let relay = AIServiceProfile(
            id: UUID(),
            name: "云端中转",
            protocolType: .openAI,
            endpoint: "https://relay.example.com/v1",
            apiKey: "sk-test",
            defaultModel: "gpt-4o-mini",
            timeout: 30,
            isDefault: false
        )

        let legacyJSON: [[String: Any]] = [
            [
                "scenario": "meeting_summary",
                "profileId": ollama.id.uuidString,
            ],
            [
                "scenario": "voice_input_optimization",
                "profileId": relay.id.uuidString,
                "modelOverride": "gpt-4.1-mini",
                "timeoutOverride": 45.0,
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: legacyJSON)

        let result = UserPreferences.migrateVoiceScenarioBinding(
            fromBindingsData: data,
            into: [ollama, relay]
        )

        #expect(result.didMigrate == true)
        #expect(result.profiles.first(where: { $0.id == ollama.id })?.isDefault == false)

        let migratedRelay = result.profiles.first(where: { $0.id == relay.id })
        #expect(migratedRelay?.isDefault == true)
        #expect(migratedRelay?.defaultModel == "gpt-4.1-mini")
        #expect(migratedRelay?.timeout == 45.0)
    }

    @Test("悬空绑定（指向已删除 profile）不改变原默认 Provider")
    func ignoresDanglingVoiceBinding() throws {
        let ollama = AIServiceProfile(
            id: UUID(),
            name: "Ollama",
            protocolType: .ollama,
            endpoint: "http://127.0.0.1:11434",
            defaultModel: "gemma4:e4b-it-qat",
            timeout: 60,
            isDefault: true
        )
        let legacyJSON: [[String: Any]] = [
            [
                "scenario": "voice_input_optimization",
                "profileId": UUID().uuidString,
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: legacyJSON)

        let result = UserPreferences.migrateVoiceScenarioBinding(
            fromBindingsData: data,
            into: [ollama]
        )

        #expect(result.didMigrate == false)
        #expect(result.profiles.first?.isDefault == true)
    }

    @Test("resolveActiveConfig 按默认 Provider → 首条 → 旧版兼容回退顺序解析")
    func resolveActiveConfigFallbackChain() {
        let first = AIServiceProfile(
            name: "First",
            protocolType: .ollama,
            endpoint: "http://127.0.0.1:11434",
            defaultModel: "gemma4:e4b-it-qat",
            timeout: 60,
            isDefault: false
        )
        let preferred = AIServiceProfile(
            name: "Preferred",
            protocolType: .responses,
            endpoint: "https://api.openai.com/v1",
            apiKey: "sk-1",
            defaultModel: "gpt-4.1-mini",
            timeout: 25,
            isDefault: true
        )

        // 1. 有 isDefault 时优先取默认
        let activeDefault = UserPreferences.resolveActiveConfig(
            profiles: [first, preferred],
            legacyEndpoint: "http://127.0.0.1:11434",
            legacyToken: "",
            legacyModel: "legacy-model",
            legacyTimeout: 5.0
        )
        #expect(activeDefault.profile.id == preferred.id)
        #expect(activeDefault.model == "gpt-4.1-mini")
        #expect(activeDefault.timeout == 25)

        // 2. 无 isDefault 时取首条
        let activeFirst = UserPreferences.resolveActiveConfig(
            profiles: [first],
            legacyEndpoint: "http://127.0.0.1:11434",
            legacyToken: "",
            legacyModel: "legacy-model",
            legacyTimeout: 5.0
        )
        #expect(activeFirst.profile.id == first.id)

        // 3. profiles 为空时回退旧版配置，且抬升过低的 5s Ollama 超时
        let activeLegacy = UserPreferences.resolveActiveConfig(
            profiles: [],
            legacyEndpoint: "http://127.0.0.1:11434",
            legacyToken: "",
            legacyModel: "qwen2.5:7b",
            legacyTimeout: 5.0
        )
        #expect(activeLegacy.profile.protocolType == .ollama)
        #expect(activeLegacy.model == "qwen2.5:7b")
        #expect(activeLegacy.timeout == AIProtocolType.ollama.defaultTimeout)
    }

    @Test("AIServiceProfile.availableModels 序列化往返与旧版 JSON 兼容解码")
    func availableModelsCodableAndSelectableModels() throws {
        // 1. 保存的 availableModels 完整序列化与反序列化，selectableModels 优先展示并补全 defaultModel
        let profile = AIServiceProfile(
            name: "Relay",
            protocolType: .openAI,
            endpoint: "https://relay.example.com/v1",
            apiKey: "sk-1",
            defaultModel: "gpt-4.1-mini",
            availableModels: ["gpt-4o-mini", "gpt-4o", "gpt-4o-mini"]
        )
        let encoded = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(AIServiceProfile.self, from: encoded)
        #expect(decoded.availableModels == ["gpt-4o-mini", "gpt-4o", "gpt-4o-mini"])
        #expect(decoded.selectableModels == ["gpt-4.1-mini", "gpt-4o-mini", "gpt-4o"])

        // 2. 旧版 JSON（不含 availableModels 字段）可无痛解码，且回退到协议推荐模型
        let legacyJSON: [String: Any] = [
            "id": UUID().uuidString,
            "name": "Legacy OpenAI",
            "protocolType": "openai",
            "endpoint": "https://api.openai.com/v1",
            "apiKey": "sk-old",
            "defaultModel": "gpt-4o",
            "timeout": 30.0,
            "isDefault": true,
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON)
        let decodedLegacy = try JSONDecoder().decode(AIServiceProfile.self, from: legacyData)
        #expect(decodedLegacy.availableModels.isEmpty)
        #expect(decodedLegacy.selectableModels.contains("gpt-4o"))
        #expect(decodedLegacy.selectableModels.contains("gpt-4o-mini"))
    }
}
