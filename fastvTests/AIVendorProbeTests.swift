//
//  AIVendorProbeTests.swift
//  fastvTests
//
//  覆盖 AI Provider 探针纯函数（URL 规范化、切 tab 改写、最小请求体、请求头、错误提取、
//  模型解析与状态分类）以及 AIServiceAdapter 的 OpenAI Responses / Claude / Gemini 运行时分支。
//

import Testing
import Foundation
@testable import musetype

@Suite("AI Provider 探针与 Responses 协议适配")
@MainActor
struct AIVendorProbeTests {

    // MARK: - 1. URL 规范化与切 tab 改写

    @Test("stripEndpointSuffix 与 normalizeBase 正确规范化各协议端点")
    func normalizeBaseForProtocols() {
        // 裸 host 自动补齐对应版本段
        #expect(AIVendorProbe.normalizeBase("https://api.example.com", for: .chat) == "https://api.example.com/v1")
        #expect(AIVendorProbe.normalizeBase("https://api.example.com/", for: .responses) == "https://api.example.com/v1")
        #expect(AIVendorProbe.normalizeBase("https://api.example.com/v1", for: .anthropic) == "https://api.example.com")
        #expect(AIVendorProbe.normalizeBase("https://api.example.com", for: .gemini) == "https://api.example.com/v1beta")
        #expect(AIVendorProbe.normalizeBase("https://api.example.com/v1", for: .gemini) == "https://api.example.com/v1beta")

        // 粘贴完整端点路径能剥净
        #expect(
            AIVendorProbe.normalizeBase("https://api.openai.com/v1/chat/completions", for: .chat)
            == "https://api.openai.com/v1"
        )
        #expect(
            AIVendorProbe.normalizeBase("https://api.openai.com/v1/responses", for: .responses)
            == "https://api.openai.com/v1"
        )
        #expect(
            AIVendorProbe.normalizeBase("https://api.anthropic.com/v1/messages", for: .anthropic)
            == "https://api.anthropic.com"
        )
        #expect(
            AIVendorProbe.normalizeBase("https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key=abc", for: .gemini)
            == "https://generativelanguage.googleapis.com/v1beta"
        )
    }

    @Test("respellURL 在切协议 tab 时改写 URL，空串保持空串")
    func respellURLAcrossTabs() {
        #expect(AIVendorProbe.respellURL("", to: .gemini) == "")
        #expect(AIVendorProbe.respellURL("https://proxy.dev/v1", to: .anthropic) == "https://proxy.dev")
        #expect(AIVendorProbe.respellURL("https://proxy.dev", to: .gemini) == "https://proxy.dev/v1beta")
        #expect(AIVendorProbe.respellURL("https://proxy.dev/v1beta", to: .responses) == "https://proxy.dev/v1")
        #expect(AIVendorProbe.respellURL("https://proxy.dev/v1", to: .chat) == "https://proxy.dev/v1")
    }

    @Test("probeURL 与 modelsURL 为四协议拼出正确完整地址")
    func probeAndModelsURLs() {
        #expect(
            AIVendorProbe.probeURL(base: "https://x.io", kind: .chat, model: "gpt-4o-mini")?.absoluteString
            == "https://x.io/v1/chat/completions"
        )
        #expect(
            AIVendorProbe.probeURL(base: "https://x.io/v1", kind: .responses, model: "gpt-4o-mini")?.absoluteString
            == "https://x.io/v1/responses"
        )
        #expect(
            AIVendorProbe.probeURL(base: "https://x.io/v1", kind: .anthropic, model: "claude-3-5-sonnet")?.absoluteString
            == "https://x.io/v1/messages"
        )
        #expect(
            AIVendorProbe.probeURL(base: "https://x.io", kind: .gemini, model: "models/gemini-2.5-flash")?.absoluteString
            == "https://x.io/v1beta/models/gemini-2.5-flash:generateContent"
        )

        #expect(AIVendorProbe.modelsURL(base: "https://x.io", kind: .chat)?.absoluteString == "https://x.io/v1/models")
        #expect(AIVendorProbe.modelsURL(base: "https://x.io/v1", kind: .anthropic)?.absoluteString == "https://x.io/v1/models")
        #expect(AIVendorProbe.modelsURL(base: "https://x.io", kind: .gemini)?.absoluteString == "https://x.io/v1beta/models?pageSize=1000")
    }

    // MARK: - 2. 最小请求体、请求头与状态判定

    @Test("tinyBody 为四协议构造最小探测体，Gemini 不把 model 放 body")
    func tinyBodies() {
        #expect(AIVendorProbe.tinyBody(kind: .chat, model: "   ") == nil)

        let chat = AIVendorProbe.tinyBody(kind: .chat, model: "gpt-4o-mini")
        #expect(chat?["model"] as? String == "gpt-4o-mini")
        #expect(chat?["max_tokens"] as? Int == 16)

        let responses = AIVendorProbe.tinyBody(kind: .responses, model: "gpt-4.1-mini")
        #expect(responses?["model"] as? String == "gpt-4.1-mini")
        #expect(responses?["max_output_tokens"] as? Int == 16)
        #expect((responses?["input"] as? [[String: Any]])?.count == 1)

        let anthropic = AIVendorProbe.tinyBody(kind: .anthropic, model: "claude-3-5-haiku-latest")
        #expect(anthropic?["model"] as? String == "claude-3-5-haiku-latest")
        #expect(anthropic?["max_tokens"] as? Int == 16)

        let gemini = AIVendorProbe.tinyBody(kind: .gemini, model: "gemini-2.5-flash")
        #expect(gemini?["model"] == nil)
        #expect((gemini?["contents"] as? [[String: Any]])?.count == 1)
    }

    @Test("requestHeaders 按协议构造鉴权头，Anthropic 带版本头，Gemini 不用 Bearer")
    func requestHeadersPerProtocol() {
        let chatHeaders = AIVendorProbe.requestHeaders(kind: .chat, apiKey: "sk-123")
        #expect(chatHeaders["Authorization"] == "Bearer sk-123")

        let anthropicHeaders = AIVendorProbe.requestHeaders(kind: .anthropic, apiKey: "sk-ant")
        #expect(anthropicHeaders["x-api-key"] == "sk-ant")
        #expect(anthropicHeaders["anthropic-version"] == "2023-06-01")
        #expect(anthropicHeaders["Authorization"] == nil)

        let geminiHeaders = AIVendorProbe.requestHeaders(kind: .gemini, apiKey: "gm-key")
        #expect(geminiHeaders["x-goog-api-key"] == "gm-key")
        #expect(geminiHeaders["Authorization"] == nil)
    }

    @Test("状态码分类：端点检查区分可达鉴权错与失败，协议探针仅 2xx 为 ok")
    func statusClassification() {
        #expect(AIVendorProbe.classifyEndpointStatus(200) == .ok)
        #expect(AIVendorProbe.classifyEndpointStatus(401) == .reachable)
        #expect(AIVendorProbe.classifyEndpointStatus(403) == .reachable)
        #expect(AIVendorProbe.classifyEndpointStatus(400) == .reachable)
        #expect(AIVendorProbe.classifyEndpointStatus(404) == .failed)
        #expect(AIVendorProbe.classifyEndpointStatus(500) == .failed)

        #expect(AIVendorProbe.classifyProbeStatus(200) == .ok)
        #expect(AIVendorProbe.classifyProbeStatus(401) == .failed)
        #expect(AIVendorProbe.classifyProbeStatus(404) == .failed)
    }

    // MARK: - 3. 错误提取、模型解析与启发式

    @Test("extractErrorMessage 兼容多形态错误响应体")
    func errorExtraction() {
        let nested = Data(#"{"error":{"message":"invalid api key"}}"#.utf8)
        #expect(AIVendorProbe.extractErrorMessage(from: nested) == "invalid api key")

        let flat = Data(#"{"detail":"rate limited"}"#.utf8)
        #expect(AIVendorProbe.extractErrorMessage(from: flat) == "rate limited")

        let list = Data(#"{"errors":[{"message":"bad model"},{"detail":"not found"}]}"#.utf8)
        #expect(AIVendorProbe.extractErrorMessage(from: list) == "bad model; not found")

        let plain = Data("502 Bad Gateway".utf8)
        #expect(AIVendorProbe.extractErrorMessage(from: plain) == "502 Bad Gateway")
    }

    @Test("parseModelIDs 支持 OpenAI data[] 与 Gemini generateContent 过滤")
    func modelParsing() {
        let openAIJSON = Data(#"{"data":[{"id":"gpt-4o-mini"},{"id":"gpt-4o"},{"id":"gpt-4o-mini"}]}"#.utf8)
        #expect(AIVendorProbe.parseModelIDs(from: openAIJSON, for: .chat) == ["gpt-4o", "gpt-4o-mini"])

        let geminiJSON = Data(#"""
        {
          "models": [
            {"name": "models/gemini-2.5-flash", "supportedGenerationMethods": ["generateContent", "countTokens"]},
            {"name": "models/text-embedding-004", "supportedGenerationMethods": ["embedContent"]}
          ]
        }
        """#.utf8)
        #expect(AIVendorProbe.parseModelIDs(from: geminiJSON, for: .gemini) == ["gemini-2.5-flash"])
    }

    @Test("preferredModel 按协议挑选对口模型")
    func preferredModelSelection() {
        let pool = ["claude-3-7-sonnet", "gemini-2.5-flash", "gpt-4.1-mini"]
        #expect(AIVendorProbe.preferredModel(from: pool, for: .anthropic) == "claude-3-7-sonnet")
        #expect(AIVendorProbe.preferredModel(from: pool, for: .gemini) == "gemini-2.5-flash")
        #expect(AIVendorProbe.preferredModel(from: pool, for: .chat) == "gpt-4.1-mini")
        #expect(AIVendorProbe.preferredModel(from: pool, for: .responses) == "gpt-4.1-mini")
    }

    // MARK: - 4. AIServiceAdapter 运行时 Responses / Claude / Gemini 适配

    @Test("AIServiceAdapter 完整支持 OpenAI Responses URL、请求体、非流式与 SSE 流式解析")
    func adapterResponsesRuntimeSupport() throws {
        let adapter = AIServiceAdapter.shared
        let baseProfile = AIServiceProfile(
            name: "Responses",
            protocolType: .responses,
            endpoint: "https://api.openai.com/v1",
            apiKey: "sk-resp",
            defaultModel: "gpt-4.1-mini"
        )
        #expect(try adapter.buildAPIURL(for: baseProfile).absoluteString == "https://api.openai.com/v1/responses")

        // 完整 /responses 端点不再重复拼 /responses
        let fullProfile = AIServiceProfile(
            name: "Responses Full",
            protocolType: .responses,
            endpoint: "https://api.openai.com/v1/responses",
            apiKey: "sk-resp",
            defaultModel: "gpt-4.1-mini"
        )
        #expect(try adapter.buildAPIURL(for: fullProfile).absoluteString == "https://api.openai.com/v1/responses")

        let body = adapter.buildRequestBody(
            for: baseProfile,
            messages: [
                ["role": "system", "content": "你是语音润色助手"],
                ["role": "user", "content": "测试一下"]
            ],
            model: "gpt-4.1-mini",
            maxTokens: 128
        )
        #expect(body["instructions"] as? String == "你是语音润色助手")
        #expect(body["max_output_tokens"] as? Int == 128)
        #expect((body["input"] as? [[String: Any]])?.count == 1)

        let streamBody = adapter.enableStreaming(in: body, for: baseProfile)
        #expect(streamBody["stream"] as? Bool == true)

        // 非流式 Responses 响应解析
        let respJSON = #"""
        {
          "output": [
            {
              "type": "message",
              "role": "assistant",
              "content": [{"type": "output_text", "text": "测试完成。"}]
            }
          ]
        }
        """#
        let parsed = try adapter.parseResponse(data: Data(respJSON.utf8), for: baseProfile)
        #expect(parsed.content == "测试完成。")

        // SSE delta 解析，忽略 done 事件避免重复
        let deltaChunk = #"{"type":"response.output_text.delta","delta":"你好"}"#
        let doneChunk = #"{"type":"response.output_text.done","text":"你好"}"#
        #expect(adapter.parseStreamChunk(deltaChunk, for: baseProfile) == "你好")
        #expect(adapter.parseStreamChunk(doneChunk, for: baseProfile) == "")
    }

    @Test("AIServiceAdapter 对 Claude 自动带 anthropic-version 头且不重复拼 /v1，对 Gemini /v1beta 正常拼模型路径")
    func adapterClaudeAndGeminiAlignment() throws {
        let adapter = AIServiceAdapter.shared

        let claudeRoot = AIServiceProfile(
            name: "Claude Root",
            protocolType: .claude,
            endpoint: "https://api.anthropic.com",
            apiKey: "sk-ant",
            defaultModel: "claude-3-5-sonnet"
        )
        let claudeV1 = AIServiceProfile(
            name: "Claude V1",
            protocolType: .claude,
            endpoint: "https://api.anthropic.com/v1",
            apiKey: "sk-ant",
            defaultModel: "claude-3-5-sonnet"
        )
        #expect(try adapter.buildAPIURL(for: claudeRoot).absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(try adapter.buildAPIURL(for: claudeV1).absoluteString == "https://api.anthropic.com/v1/messages")

        let headers = adapter.buildRequestHeaders(for: claudeRoot)
        #expect(headers["x-api-key"] == "sk-ant")
        #expect(headers["anthropic-version"] == "2023-06-01")

        let geminiProfile = AIServiceProfile(
            name: "Gemini",
            protocolType: .gemini,
            endpoint: "https://generativelanguage.googleapis.com/v1beta",
            apiKey: "gm-123",
            defaultModel: "gemini-2.5-flash"
        )
        #expect(
            try adapter.buildAPIURL(for: geminiProfile, model: "gemini-2.5-flash").absoluteString
            == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent"
        )
    }
}
