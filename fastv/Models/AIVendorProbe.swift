//
//  AIVendorProbe.swift
//  fastv
//
//  AI Provider「检测协议 / 获取模型 / 测试模型」的纯函数层：
//  URL 规范化、各协议最小探测请求构建、响应解析与可用性判定。
//  全部无网络依赖，可直接单测。网络执行层见 AIVendorProbeService。
//

import Foundation

/// 供应商表单的协议 tab。与 AIProtocolType 解耦：AIProtocolType 保留 13 个历史 case + `.responses`
/// 供旧存档解码，tab 只覆盖语音输入实际会用到的四种远端协议形态。
enum ProviderProtocolKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case chat
    case responses
    case anthropic
    case gemini

    var id: String { rawValue }

    var titleKey: String { "ai.provider.protocol.\(rawValue)" }

    /// Base URL 输入框占位提示（magpie urlHint 语义：anthropic 填根地址、gemini 用 /v1beta、其余 /v1）
    var urlHintKey: String { "ai.provider.urlhint.\(rawValue)" }

    /// 对应保存到 AIServiceProfile 的协议类型
    var protocolType: AIProtocolType {
        switch self {
        case .chat: return .openAI
        case .responses: return .responses
        case .anthropic: return .claude
        case .gemini: return .gemini
        }
    }

    /// 默认端点（仅作新建或空占位参考）
    var defaultEndpoint: String {
        switch self {
        case .chat, .responses:
            return "https://api.openai.com/v1"
        case .anthropic:
            return "https://api.anthropic.com"
        case .gemini:
            return "https://generativelanguage.googleapis.com/v1beta"
        }
    }

    /// 从既有 AIProtocolType 映射到四个标准 tab；非标准历史协议（ollama/magpie/dashScope/miniMax 等）返回 nil，
    /// 以便编辑 UI 保留其原协议而不意外改写运行时路径。
    init?(protocolType: AIProtocolType) {
        switch protocolType {
        case .openAI:
            self = .chat
        case .responses:
            self = .responses
        case .claude:
            self = .anthropic
        case .gemini:
            self = .gemini
        default:
            return nil
        }
    }

    /// 从 URL 路径形态推断该 URL 属于哪个协议（粘贴整段端点时用）
    static func infer(fromEndpoint endpoint: String) -> ProviderProtocolKind? {
        let lower = endpoint.lowercased()
        if lower.contains("/chat/completions") || lower.contains("/completions") { return .chat }
        if lower.contains("/responses") { return .responses }
        if lower.contains("/messages") { return .anthropic }
        if lower.contains("/v1beta") || lower.contains("generatecontent") { return .gemini }
        return nil
    }
}

/// 探测结果的语义分类
enum ProbeVerdict: Equatable, Sendable {
    /// 2xx 成功响应
    case ok
    /// 端点可达但鉴权失败（401 / 403）或参数错误（400）
    case reachable
    /// 协议不支持或端点不可达（404 / 405 / 5xx / 网络错误）
    case failed
}

/// 端点可用性检查结果
struct EndpointCheckResult: Equatable, Sendable {
    let url: String
    let verdict: ProbeVerdict
    let statusCode: Int?
    let latencyMs: Int
    let message: String?
}

/// 单个协议探测结果
struct ProtocolProbeResult: Identifiable, Equatable, Sendable {
    let kind: ProviderProtocolKind
    let baseURL: String
    let model: String?
    let verdict: ProbeVerdict
    let statusCode: Int?
    let latencyMs: Int
    let errorMessage: String?

    var id: ProviderProtocolKind { kind }
    var isOK: Bool { verdict == .ok }
}

/// 单个模型测试结果
struct ModelProbeResult: Identifiable, Equatable, Sendable {
    let model: String
    let kind: ProviderProtocolKind
    let verdict: ProbeVerdict
    let statusCode: Int?
    let latencyMs: Int
    let errorMessage: String?

    var id: String { model }
    var isOK: Bool { verdict == .ok }
}

/// 协议探测/URL 规范化的纯函数集合。
enum AIVendorProbe {
    /// 去掉尾部斜杠与已知端点后缀，返回「base」形态（不含协议路径段）。
    /// 参照 magpie DetectBase：剥 /chat/completions、/responses、/v1/messages、/messages、/models/...
    static func stripEndpointSuffix(_ raw: String) -> String {
        var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasSuffix("/") { clean.removeLast() }
        guard !clean.isEmpty else { return clean }

        // 先去掉查询串（例如粘贴带 ?key=... 或 ?pageSize=1000 的地址）
        if let qIdx = clean.firstIndex(of: "?") {
            clean = String(clean[..<qIdx])
            while clean.hasSuffix("/") { clean.removeLast() }
        }

        let lower = clean.lowercased()

        // Gemini 原生生成路径：.../v1beta/models/<model>:generateContent 或 .../models/<model>:...
        if let range = lower.range(of: "/v1beta/models/") {
            let prefixEnd = clean.index(clean.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: range.lowerBound))
            return String(clean[..<prefixEnd]) + "/v1beta"
        }
        if let range = lower.range(of: "/models/") {
            let prefixEnd = clean.index(clean.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: range.lowerBound))
            return String(clean[..<prefixEnd])
        }

        let suffixes = [
            "/v1/chat/completions", "/chat/completions",
            "/v1/responses", "/responses",
            "/v1/messages", "/messages",
            "/v1beta/models", "/v1/models", "/models",
        ]
        for suffix in suffixes where lower.hasSuffix(suffix) {
            clean = String(clean.dropLast(suffix.count))
            // 保留 /v1 或 /v1beta 留给 normalizeBase 统一按目标协议调整
            break
        }
        while clean.hasSuffix("/") { clean.removeLast() }
        return clean
    }

    /// 按协议把用户填的 Base URL 规范化为探测可用的 base：
    /// - chat/responses：/v1beta → /v1；裸 host 或无版本段时补 /v1（magpie respellURL 语义）
    /// - anthropic：去掉尾部 /v1 或 /v1beta 取根地址（请求时自己拼 /v1/messages）
    /// - gemini：/v1 → /v1beta；无版本段补 /v1beta
    static func normalizeBase(_ raw: String, for kind: ProviderProtocolKind) -> String {
        var clean = stripEndpointSuffix(raw)
        guard !clean.isEmpty else { return clean }
        let lower = clean.lowercased()
        switch kind {
        case .chat, .responses:
            if lower.hasSuffix("/v1beta") {
                clean = String(clean.dropLast("/v1beta".count)) + "/v1"
            } else if !lower.hasSuffix("/v1") {
                clean += "/v1"
            }
        case .anthropic:
            if lower.hasSuffix("/v1beta") {
                clean = String(clean.dropLast("/v1beta".count))
                while clean.hasSuffix("/") { clean.removeLast() }
            } else if lower.hasSuffix("/v1") {
                clean = String(clean.dropLast("/v1".count))
                while clean.hasSuffix("/") { clean.removeLast() }
            }
        case .gemini:
            if lower.hasSuffix("/v1beta") {
                // 保持不动
            } else if lower.hasSuffix("/v1") {
                clean = String(clean.dropLast("/v1".count)) + "/v1beta"
            } else {
                clean += "/v1beta"
            }
        }
        return clean
    }

    /// 切换协议 tab 时改写尚未保存的 URL（magpie respellURL 语义）。
    /// 输入为空时保持空串，避免强行填默认 URL。
    static func respellURL(_ raw: String, to target: ProviderProtocolKind) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return normalizeBase(trimmed, for: target)
    }

    /// 单个协议的探测端点（含路径）。anthropic 在根地址上拼 /v1/messages；
    /// gemini 模型名在路径里；其余在 base 上拼路径。
    static func probeURL(base: String, kind: ProviderProtocolKind, model: String) -> URL? {
        let cleanBase = normalizeBase(base, for: kind)
        guard !cleanBase.isEmpty else { return nil }
        let path: String
        switch kind {
        case .chat:
            path = "/chat/completions"
        case .responses:
            path = "/responses"
        case .anthropic:
            path = "/v1/messages"
        case .gemini:
            var m = model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !m.isEmpty else { return nil }
            if m.hasPrefix("models/") {
                m = String(m.dropFirst("models/".count))
            }
            let encoded = m.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? m
            path = "/models/\(encoded):generateContent"
        }
        return URL(string: cleanBase + path)
    }

    /// 模型列表接口地址。
    /// - OpenAI 系（chat/responses）：GET {base}/models（base 已含 /v1）
    /// - Anthropic：GET {root}/v1/models
    /// - Gemini：GET {base}/models?pageSize=1000（base 已含 /v1beta）
    static func modelsURL(base: String, kind: ProviderProtocolKind) -> URL? {
        let cleanBase = normalizeBase(base, for: kind)
        guard !cleanBase.isEmpty else { return nil }
        switch kind {
        case .chat, .responses:
            return URL(string: cleanBase + "/models")
        case .anthropic:
            return URL(string: cleanBase + "/v1/models")
        case .gemini:
            return URL(string: cleanBase + "/models?pageSize=1000")
        }
    }

    /// 各协议的最小探测/测试请求体（magpie tinyBody 语义，16 token 的 "hi"）。
    /// 返回 nil 表示无法构建（如模型名为空）。
    static func tinyBody(kind: ProviderProtocolKind, model: String) -> [String: Any]? {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty else { return nil }
        switch kind {
        case .chat:
            return [
                "model": m,
                "messages": [["role": "user", "content": "hi"]],
                "max_tokens": 16,
            ]
        case .responses:
            return [
                "model": m,
                "input": [[
                    "type": "message",
                    "role": "user",
                    "content": [["type": "input_text", "text": "hi"]],
                ]],
                "max_output_tokens": 16,
            ]
        case .anthropic:
            return [
                "model": m,
                "max_tokens": 16,
                "messages": [["role": "user", "content": "hi"]],
            ]
        case .gemini:
            // 模型在 URL 路径里，body 无 model 字段
            return [
                "contents": [["role": "user", "parts": [["text": "hi"]]]],
                "generationConfig": ["maxOutputTokens": 16],
            ]
        }
    }

    /// 按协议构造请求头。与 AIServiceAdapter.buildRequestHeaders 的运行时形态对齐：
    /// claude → x-api-key（并补官方必需的 anthropic-version），gemini → x-goog-api-key，其余 Bearer。
    static func requestHeaders(kind: ProviderProtocolKind, apiKey: String) -> [String: String] {
        var headers = ["Content-Type": "application/json", "Accept": "application/json"]
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .anthropic:
            headers["anthropic-version"] = "2023-06-01"
            if !key.isEmpty {
                headers["x-api-key"] = key
            }
        case .gemini:
            if !key.isEmpty { headers["x-goog-api-key"] = key }
        case .chat, .responses:
            if !key.isEmpty { headers["Authorization"] = "Bearer \(key)" }
        }
        return headers
    }

    /// 端点可用性检查的状态码判定：2xx 成功；400/401/403 判「可达但鉴权或参数错误」；其余判失败。
    static func classifyEndpointStatus(_ statusCode: Int) -> ProbeVerdict {
        switch statusCode {
        case 200...299:
            return .ok
        case 400, 401, 403:
            return .reachable
        default:
            return .failed
        }
    }

    /// 协议/模型最小请求探测的状态码判定（magpie probe 语义）：仅 2xx 判可用。
    static func classifyProbeStatus(_ statusCode: Int) -> ProbeVerdict {
        (200...299).contains(statusCode) ? .ok : .failed
    }

    /// 从错误响应体提取人类可读消息。参照 magpie APIError：
    /// {error:{message}} / {msg} / {detail} / {errors:[...]} / 非 JSON 原样截断。
    static func extractErrorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = String(data: data.prefix(512), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (text?.isEmpty == false) ? text : nil
        }
        if let error = json["error"] as? [String: Any], let message = error["message"] as? String, !message.isEmpty {
            return message
        }
        if let error = json["error"] as? String, !error.isEmpty { return error }
        for key in ["msg", "message", "detail"] {
            if let value = json[key] as? String, !value.isEmpty { return value }
        }
        if let errors = json["errors"] as? [String], !errors.isEmpty {
            return errors.joined(separator: "; ")
        }
        if let errors = json["errors"] as? [[String: Any]] {
            let messages = errors.compactMap { $0["message"] as? String ?? $0["detail"] as? String }
            if !messages.isEmpty { return messages.joined(separator: "; ") }
        }
        return nil
    }

    /// 无手输模型时按协议挑「对口」模型的启发式（magpie detectModel 语义）。
    /// 返回 nil 表示该协议在候选里找不到对口模型。
    static func preferredModel(from candidates: [String], for kind: ProviderProtocolKind) -> String? {
        let trimmed = candidates.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        switch kind {
        case .anthropic:
            return trimmed.first { $0.lowercased().hasPrefix("claude") }
        case .gemini:
            return trimmed.first { $0.lowercased().contains("gemini") }
        case .chat:
            return trimmed.first { !$0.lowercased().hasPrefix("claude") && !$0.lowercased().contains("gemini") }
        case .responses:
            // Responses 是 OpenAI 系形态，排除明显的 claude/gemini 命名即可
            return trimmed.first { !$0.lowercased().hasPrefix("claude") && !$0.lowercased().contains("gemini") }
        }
    }

    /// 从模型列表响应解析模型 id。兼容 {data:[{id}]}（OpenAI 系）、{models:[...]}（字符串或对象）
    /// 与 Gemini {models:[{name:"models/xxx", supportedGenerationMethods:[...]}]}。
    /// 当 `kind == .gemini` 且存在 `supportedGenerationMethods` 字段时，只保留支持 `generateContent` 的模型。
    static func parseModelIDs(from data: Data, for kind: ProviderProtocolKind? = nil) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var ids: [String] = []
        if let dataArr = json["data"] as? [[String: Any]] {
            ids += dataArr.compactMap { $0["id"] as? String }
        }
        if let models = json["models"] as? [String] {
            ids += models
        }
        if let models = json["models"] as? [[String: Any]] {
            for model in models {
                if kind == .gemini,
                   let methods = model["supportedGenerationMethods"] as? [String],
                   !methods.contains("generateContent") {
                    continue
                }
                if let name = model["name"] as? String {
                    // Gemini 形如 "models/gemini-2.5-pro"，去前缀
                    ids.append(name.hasPrefix("models/") ? String(name.dropFirst(7)) : name)
                } else if let id = model["id"] as? String {
                    ids.append(id)
                }
            }
        }
        return Array(Set(ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
    }
}
