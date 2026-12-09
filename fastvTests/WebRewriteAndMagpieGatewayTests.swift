//
//  WebRewriteAndMagpieGatewayTests.swift
//  fastvTests
//
//  覆盖两项新增能力：
//  1. 网页/输入框整段读取参照、指令识别、范围切分与回删替换桥接契约
//  2. Magpie (getmagpie.ai) 本地 AI 网关协议、端口修改、URL/请求/响应/流式解析
//

import Testing
import Foundation
@testable import musetype

@Suite("网页整段回改与 Magpie 本地网关")
@MainActor
struct WebRewriteAndMagpieGatewayTests {

    // MARK: - 1. 整段参照与回改分析

    @Test("自然语言改写/润色/调整/删除/翻译指令识别，不误伤普通口述")
    func rewriteInstructionRecognition() {
        #expect(ActiveTextInputTextAnalyzer.looksLikeRewriteInstruction("帮我把这段润色一下"))
        #expect(ActiveTextInputTextAnalyzer.looksLikeRewriteInstruction("把这段改得更正式一点"))
        #expect(ActiveTextInputTextAnalyzer.looksLikeRewriteInstruction("请帮我翻译成英文"))
        #expect(ActiveTextInputTextAnalyzer.looksLikeRewriteInstruction("删掉刚才那句"))
        #expect(ActiveTextInputTextAnalyzer.looksLikeRewriteInstruction("把上面内容整理一下"))
        #expect(ActiveTextInputTextAnalyzer.looksLikeRewriteInstruction("调整一下语气，更礼貌一点"))
        #expect(ActiveTextInputTextAnalyzer.looksLikeRewriteInstruction("please rewrite this more concisely"))

        #expect(ActiveTextInputTextAnalyzer.looksLikeRewriteInstruction("今天下午三点开项目评审会") == false)
        #expect(ActiveTextInputTextAnalyzer.looksLikeRewriteInstruction("我们下周去上海出差") == false)
    }

    @Test("根据指令区分单句 / 当前整段 / 全框范围")
    func preferredScopeSelection() {
        #expect(ActiveTextInputTextAnalyzer.preferredScope(for: "把上一句改成明天见") == .recentSentence)
        #expect(ActiveTextInputTextAnalyzer.preferredScope(for: "删掉最后一句") == .recentSentence)
        #expect(ActiveTextInputTextAnalyzer.preferredScope(for: "帮我把这段润色一下") == .currentParagraph)
        #expect(ActiveTextInputTextAnalyzer.preferredScope(for: "改得正式一点") == .currentParagraph)
        #expect(ActiveTextInputTextAnalyzer.preferredScope(for: "把全部内容翻译成英文") == .fullInput)
        #expect(ActiveTextInputTextAnalyzer.preferredScope(for: "清空") == .fullInput)
    }

    @Test("currentParagraphRange 提取光标所在整段（含多句）以及回车后的上一段")
    func currentParagraphExtraction() {
        let doc = "第一段第一句。第一段第二句！\n第二段第一句。第二段第二句？第二段第三句。"
        // 光标在第二段末尾：应拿到整个第二段（三句话完整作为 AI 参照）
        let rangeAtEnd = ActiveTextInputTextAnalyzer.currentParagraphRange(
            in: doc,
            cursorLocation: doc.utf16.count,
            maxLength: 2000
        )
        #expect(rangeAtEnd != nil)
        let extracted = rangeAtEnd.flatMap { ActiveTextInputTextAnalyzer.substring(doc, range: $0) }
        #expect(extracted == "第二段第一句。第二段第二句？第二段第三句。")

        // 光标在换行后空行：应回退拿到上一非空段
        let docWithTrailingNewline = "这是一整段网页评论。还有第二句。\n"
        let rangeAfterNewline = ActiveTextInputTextAnalyzer.currentParagraphRange(
            in: docWithTrailingNewline,
            cursorLocation: docWithTrailingNewline.utf16.count,
            maxLength: 2000
        )
        let extractedPrev = rangeAfterNewline.flatMap { ActiveTextInputTextAnalyzer.substring(docWithTrailingNewline, range: $0) }
        #expect(extractedPrev == "这是一整段网页评论。还有第二句。")
    }

    @Test("纯删除哨兵 [[DELETE]] 正确识别，普通文本保留")
    func deleteMarkerNormalization() {
        let deleted = ActiveTextInputTextAnalyzer.normalizeRewriteResult("  [[DELETE]] \n")
        #expect(deleted.isDelete == true)
        #expect(deleted.text == "")

        let normal = ActiveTextInputTextAnalyzer.normalizeRewriteResult("  调整后的段落内容。 ")
        #expect(normal.isDelete == false)
        #expect(normal.text == "调整后的段落内容。")
    }

    @Test("IMKit 读上下文与区间回删替换载荷编解码")
    func imkitReadAndReplacePayloadRoundTrip() throws {
        let req = InputContextReadRequest(maxLength: 2048)
        #expect(try InputContextReadRequest.decode(req.encoded()) == req)

        let reply = InputContextReadReply(
            ok: true,
            reason: nil,
            text: "网页中的整段测试文字",
            windowLocation: 0,
            selectionLocation: 10,
            selectionLength: 0,
            selectedText: nil
        )
        #expect(try InputContextReadReply.decode(reply.encoded()) == reply)

        // 支持 replacement 为空字符串（纯回删）
        let deletePayload = VoiceReplaceRangePayload(location: 4, length: 6, replacement: "")
        let decodedDelete = try VoiceReplaceRangePayload.decode(deletePayload.encoded())
        #expect(decodedDelete == deletePayload)
        #expect(decodedDelete.replacement.isEmpty)
    }

    // MARK: - 2. Magpie (getmagpie.ai) 本地网关

    @Test("Magpie 协议默认值：3425 端口、无需必填 API Key、可自定义端点")
    func magpieProtocolDefaults() {
        let proto = AIProtocolType.magpie
        #expect(proto.defaultEndpoint == "http://127.0.0.1:3425/v1")
        #expect(proto.requiresAPIKey == false)
        #expect(proto.endpointEditable == true)
        #expect(proto.defaultTimeout == 60.0)
    }

    @Test("Magpie 端口解析与修改：支持从 3425 改为自定义端口并保留 host 与 /v1")
    func magpiePortHelpers() {
        #expect(MagpieEndpointHelper.extractPort(from: "http://127.0.0.1:3425/v1") == 3425)
        #expect(MagpieEndpointHelper.extractPort(from: "http://localhost:8787/v1") == 8787)
        #expect(MagpieEndpointHelper.extractPort(from: "") == 3425)

        #expect(MagpieEndpointHelper.replacingPort(in: "http://127.0.0.1:3425/v1", with: 4567) == "http://127.0.0.1:4567/v1")
        #expect(MagpieEndpointHelper.replacingPort(in: "http://localhost:3425", with: 9001) == "http://localhost:9001/v1")
        #expect(MagpieEndpointHelper.replacingPort(in: "", with: 3426) == "http://127.0.0.1:3426/v1")

        #expect(MagpieEndpointHelper.modelsURL(from: "http://127.0.0.1:3425/v1")?.absoluteString == "http://127.0.0.1:3425/v1/models")
        #expect(MagpieEndpointHelper.modelsURL(from: "http://127.0.0.1:4567")?.absoluteString == "http://127.0.0.1:4567/v1/models")
        #expect(MagpieEndpointHelper.modelsURL(from: "http://127.0.0.1:3425/v1/chat/completions")?.absoluteString == "http://127.0.0.1:3425/v1/models")
    }

    @Test("Magpie 适配器 URL、请求头、请求体、非流式与流式响应解析")
    func magpieAdapterIntegration() throws {
        let adapter = AIServiceAdapter.shared

        // 默认 /v1 端点
        let defaultProfile = AIServiceProfile(
            name: "Magpie",
            protocolType: .magpie,
            endpoint: "http://127.0.0.1:3425/v1",
            apiKey: "",
            defaultModel: "gpt-4o-mini"
        )
        let url1 = try adapter.buildAPIURL(for: defaultProfile)
        #expect(url1.absoluteString == "http://127.0.0.1:3425/v1/chat/completions")

        // 自定义端口且省略 /v1
        let customPortProfile = AIServiceProfile(
            name: "Magpie Custom",
            protocolType: .magpie,
            endpoint: "http://127.0.0.1:5000",
            apiKey: "magpie-local-token",
            defaultModel: "claude-3-5-sonnet-latest"
        )
        let url2 = try adapter.buildAPIURL(for: customPortProfile)
        #expect(url2.absoluteString == "http://127.0.0.1:5000/v1/chat/completions")

        // 无 API Key 时不发 Authorization；有 API Key 时发 Bearer
        let headersNoKey = adapter.buildRequestHeaders(for: defaultProfile)
        #expect(headersNoKey["Authorization"] == nil)
        let headersWithKey = adapter.buildRequestHeaders(for: customPortProfile)
        #expect(headersWithKey["Authorization"] == "Bearer magpie-local-token")

        // 请求体符合 OpenAI Chat Completions 格式
        let body = adapter.buildRequestBody(
            for: defaultProfile,
            messages: [["role": "user", "content": "hi"]],
            model: "gpt-4o-mini",
            temperature: 0.3
        )
        #expect(body["model"] as? String == "gpt-4o-mini")
        #expect((body["messages"] as? [[String: Any]])?.count == 1)

        // 流式开启与增量解析
        let streamBody = adapter.enableStreaming(in: body, for: defaultProfile)
        #expect(streamBody["stream"] as? Bool == true)
        let chunk = #"{"choices":[{"delta":{"content":"你好"}}]}"#
        #expect(adapter.parseStreamChunk(chunk, for: defaultProfile) == "你好")

        // 标准响应解析
        let respJSON = #"{"choices":[{"message":{"role":"assistant","content":"已优化文本"}}]}"#
        let parsed = try adapter.parseResponse(data: Data(respJSON.utf8), for: defaultProfile)
        #expect(parsed.content == "已优化文本")

        // detectAPIType 对 /v1 本地网关识别为 OpenAI 兼容格式，不误判为 Ollama /api/generate
        #expect(OllamaService.detectAPIType(endpoint: "http://127.0.0.1:3425/v1") == .openAI)
    }

    @Test("Magpie 作为内置服务自动预置：老用户升级自动插入在 Ollama 后，已删除过则不再重复插入")
    func builtInMagpieSeeding() {
        let existing = [
            AIServiceProfile.createDefault(for: .ollama).with(name: "Ollama (本地)", isDefault: true),
            AIServiceProfile.createDefault(for: .openAI).with(name: "OpenAI")
        ]

        // 老用户首次升级：自动插入在 Ollama 之后
        let seeded = UserPreferences.seedBuiltInMagpieIfNeeded(in: existing, alreadySeeded: false)
        #expect(seeded.didInsert == true)
        #expect(seeded.profiles.count == 3)
        #expect(seeded.profiles[1].protocolType == .magpie)
        #expect(seeded.profiles[1].endpoint == "http://127.0.0.1:3425/v1")

        // 已预置过（例如用户后来主动删掉）：不再强行插回
        let afterUserDeleted = UserPreferences.seedBuiltInMagpieIfNeeded(in: existing, alreadySeeded: true)
        #expect(afterUserDeleted.didInsert == false)
        #expect(afterUserDeleted.profiles.count == 2)
    }
}
