//
//  AIServiceProfile.swift
//  fastv
//
//  Created on 2025/01/XX.
//

import Foundation

/// AI 协议类型
enum AIProtocolType: String, Codable, CaseIterable {
    case openAI = "openai"
    case responses = "responses"        // OpenAI Responses API (/v1/responses)
    case azureOpenAI = "azure_openai"
    case dashScope = "dashscope"
    case ollama = "ollama"
    case magpie = "magpie"              // Magpie 本地 AI 网关 (getmagpie.ai)
    case claude = "claude"
    case someIM = "some_im"
    case gemini = "gemini"
    case openRouter = "openrouter"
    case zhipuAI = "zhipu_ai"           // 智谱 AI
    case miniMaxCN = "minimax_cn"        // MiniMax 国内版
    case miniMaxGlobal = "minimax_global"  // MiniMax 国际版
    case custom = "custom"
    
    var displayName: String {
        switch self {
        case .openAI:
            return "OpenAI"
        case .responses:
            return "OpenAI Responses"
        case .azureOpenAI:
            return "Azure OpenAI"
        case .dashScope:
            return "阿里云 DashScope"
        case .ollama:
            return "Ollama (本地)"
        case .magpie:
            return "Magpie (本地网关)"
        case .claude:
            return "Claude (Anthropic)"
        case .someIM:
            return "Some.IM"
        case .gemini:
            return "Google Gemini"
        case .openRouter:
            return "OpenRouter"
        case .zhipuAI:
            return "智谱 AI"
        case .miniMaxCN:
            return "MiniMax (国内)"
        case .miniMaxGlobal:
            return "MiniMax (国际)"
        case .custom:
            return "自定义（中转站）"
        }
    }
    
    /// 图标名称（SF Symbols）
    var iconName: String {
        switch self {
        case .openAI:
            return "sparkles"
        case .responses:
            return "bolt.horizontal.circle"
        case .azureOpenAI:
            return "cloud.fill"
        case .dashScope:
            return "cloud.sun.fill"
        case .ollama:
            return "server.rack"
        case .magpie:
            return "bird.fill"
        case .claude:
            return "brain.head.profile"
        case .someIM:
            return "message.fill"
        case .gemini:
            return "star.fill"
        case .openRouter:
            return "arrow.triangle.branch"
        case .zhipuAI:
            return "brain"
        case .miniMaxCN:
            return "globe.asia.australia.fill"
        case .miniMaxGlobal:
            return "globe.americas.fill"
        case .custom:
            return "gearshape.fill"
        }
    }
    
    /// 默认 API Endpoint
    var defaultEndpoint: String? {
        switch self {
        case .openAI, .responses:
            return "https://api.openai.com/v1"
        case .azureOpenAI:
            return nil // 需要用户提供
        case .dashScope:
            return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .ollama:
            return "http://127.0.0.1:11434"
        case .magpie:
            return MagpieEndpointHelper.defaultEndpoint
        case .claude:
            return "https://api.anthropic.com/v1"
        case .someIM:
            return "https://api.some.im/api/v2/text-generation"
        case .gemini:
            return "https://generativelanguage.googleapis.com/v1beta"
        case .openRouter:
            return "https://openrouter.ai/api/v1"
        case .zhipuAI:
            return "https://open.bigmodel.cn/api/paas/v4"
        case .miniMaxCN:
            return "https://api.minimaxi.com/v1"
        case .miniMaxGlobal:
            return "https://api.minimax.io/v1"
        case .custom:
            return nil
        }
    }
    
    /// 是否需要 API Key
    var requiresAPIKey: Bool {
        switch self {
        case .ollama, .magpie:
            return false
        default:
            return true
        }
    }
    
    /// Endpoint 是否可编辑
    var endpointEditable: Bool {
        switch self {
        case .someIM:
            return false // Some.IM 固定 endpoint
        default:
            return true
        }
    }
    
    /// 推荐模型列表
    var recommendedModels: [String] {
        switch self {
        case .openAI, .responses:
            return ["gpt-4o-mini", "gpt-4o", "gpt-3.5-turbo", "gpt-4-turbo"]
        case .azureOpenAI:
            return ["gpt-4o-mini", "gpt-4o", "gpt-3.5-turbo"]
        case .dashScope:
            return ["qwen-flash", "qwen3.5-flash", "qwen3.5-plus", "qwen-turbo", "qwen-plus", "qwen-max", "qwen-max-longcontext", "qwen-vl-plus", "qwen-vl-max"]
        case .ollama:
            return ["gemma4:e4b-it-qat", "gemma4:e2b-it-qat", "gemma2:2b", "qwen2.5:7b", "llama3.2:3b", "deepseek-r1:1.5b"]
        case .magpie:
            return ["gpt-4o-mini", "gpt-4o", "claude-3-5-sonnet-latest", "gemini-2.5-flash"]
        case .claude:
            return ["claude-3-5-sonnet-20241022", "claude-3-opus-20240229", "claude-3-sonnet-20240229"]
        case .someIM:
            return ["gpt-4o-mini", "gpt-4o", "gpt-3.5-turbo"]
        case .gemini:
            return ["gemini-3-pro-preview", "gemini-2.5-pro", "gemini-2.5-flash", "gemini-1.5-pro", "gemini-1.5-flash", "gemini-pro"]
        case .openRouter:
            return ["openai/gpt-4o-mini", "openai/gpt-4o", "anthropic/claude-3.5-sonnet", "google/gemini-2.0-flash", "deepseek/deepseek-chat", "meta-llama/llama-3.1-70b-instruct"]
        case .zhipuAI:
            return ["glm-4-flash", "glm-4-air", "glm-4", "glm-4-plus", "glm-4-long", "glm-4-airx", "glm-4v", "glm-4v-plus"]
        case .miniMaxCN, .miniMaxGlobal:
            return ["MiniMax-M2.5", "MiniMax-M2.5-highspeed", "MiniMax-M2.1", "MiniMax-M2.1-highspeed", "MiniMax-M2", "M2-her"]
        case .custom:
            return []
        }
    }
    
    /// 判断指定模型是否支持视觉（图片/多模态）
    func supportsVision(model: String) -> Bool {
        let m = model.lowercased()
        switch self {
        case .dashScope:
            return m.contains("qwen-vl") || m.contains("qwen2-vl")
        case .zhipuAI:
            return m.contains("glm-4v") || m.contains("glm-4-plus")
        case .miniMaxCN, .miniMaxGlobal:
            return m.contains("abab6.5s") || m.contains("vision") || m.contains("m2")
        case .openAI, .responses, .azureOpenAI:
            return m.contains("gpt-4o") || m.contains("gpt-4-vision") || m.contains("gpt-4-turbo")
        case .claude:
            return m.contains("claude-3")
        case .gemini:
            return m.contains("gemini-1.5") || m.contains("gemini-2")
        case .openRouter, .someIM, .custom, .magpie:
            return m.contains("vision") || m.contains("vl") || m.contains("4o") || m.contains("gpt-4") || m.contains("claude") || m.contains("gemini")
        case .ollama:
            return m.contains("llava") || m.contains("vision") || m.contains("qwen-vl")
        }
    }
    
    /// 历史版本给 Ollama 用的 5 秒超时。本地 4B~8B 模型冷加载就要 5~8 秒，这个值必然超时，
    /// 读取旧配置时一次性抬到新的默认值（见 `AIServiceProfile.init(from:)`）。
    static let legacyOllamaTimeout: Double = 5.0

    /// 默认超时时间（秒）
    var defaultTimeout: Double {
        switch self {
        case .ollama:
            // 本地模型不等于快：实测 gemma4:e4b-it-qat 关思考后冷启动 8 秒（含 6.5 秒加载）、
            // 热调用 1.6 秒；换更大的模型或开着思考只会更久。留 60 秒，够冷加载也不至于死等。
            return 60.0
        case .magpie:
            return 60.0      // 本地网关可能路由到本地模型或云端推理模型
        case .dashScope:
            return 60.0      // DashScope 云端 API，推理较慢
        case .claude:
            return 60.0      // Claude 云端 API
        case .gemini:
            return 60.0      // Gemini 云端 API
        case .openAI, .responses, .azureOpenAI, .openRouter, .someIM:
            return 30.0      // OpenAI 系列通常较快
        case .zhipuAI, .miniMaxCN, .miniMaxGlobal:
            return 60.0      // 国内云端 API
        case .custom:
            return 60.0      // 自定义服务，预留更多时间
        }
    }
    
    /// 认证 Header 名称
    var authHeaderName: String {
        switch self {
        case .claude:
            return "x-api-key"
        case .gemini:
            return "x-goog-api-key"
        default:
            return "Authorization"
        }
    }
    
    /// 认证 Header 值格式
    func formatAuthHeader(apiKey: String) -> String {
        switch self {
        case .claude, .gemini:
            return apiKey // 直接使用 API Key，不使用 Bearer
        default:
            return "Bearer \(apiKey)"
        }
    }
    
    /// API Key 申请页面 URL（nil 表示无专属申请页）
    var apiKeyApplicationURL: String? {
        switch self {
        case .dashScope:
            return "https://bailian.console.aliyun.com/?tab=model#/api-key"
        case .zhipuAI:
            return "https://open.bigmodel.cn/usercenter/apikeys"
        case .miniMaxCN:
            return "https://platform.minimaxi.com/user-center/basic-information/interface-key"
        case .miniMaxGlobal:
            return "https://platform.minimax.io/user-center/basic-information/interface-key"
        default:
            return nil
        }
    }
}

/// Magpie (getmagpie.ai) 本地网关端点与端口解析辅助
enum MagpieEndpointHelper {
    static let defaultHost = "127.0.0.1"
    static let defaultPort = 3425
    static let defaultEndpoint = "http://127.0.0.1:3425/v1"
    static let homepageURL = "https://getmagpie.ai"

    /// 从端点地址中提取端口号，解析失败或未指定时回落默认 3425
    static func extractPort(from endpoint: String) -> Int {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let port = components.port,
              (1...65535).contains(port) else {
            return defaultPort
        }
        return port
    }

    /// 保持 scheme / host / path（默认 `/v1`）不变，仅更新端口号
    static func replacingPort(in endpoint: String, with port: Int) -> String {
        let clampedPort = min(max(port, 1), 65535)
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, var components = URLComponents(string: trimmed), components.host != nil {
            components.port = clampedPort
            if components.path.isEmpty || components.path == "/" {
                components.path = "/v1"
            }
            if let updated = components.string {
                return updated
            }
        }
        return "http://\(defaultHost):\(clampedPort)/v1"
    }

    /// 从任意形式的 Magpie 端点构建 `/v1/models` 列表接口地址
    static func modelsURL(from endpoint: String) -> URL? {
        var clean = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { clean = defaultEndpoint }
        while clean.hasSuffix("/") {
            clean.removeLast()
        }
        let lower = clean.lowercased()
        if lower.hasSuffix("/v1/chat/completions") {
            clean = String(clean.dropLast("/chat/completions".count))
        } else if lower.hasSuffix("/chat/completions") {
            clean = String(clean.dropLast("/chat/completions".count))
        } else if lower.hasSuffix("/v1/responses") {
            clean = String(clean.dropLast("/responses".count))
        } else if lower.hasSuffix("/v1/messages") {
            clean = String(clean.dropLast("/messages".count))
        }
        if clean.lowercased().hasSuffix("/v1") {
            return URL(string: "\(clean)/models")
        }
        return URL(string: "\(clean)/v1/models")
    }
}

/// AI 服务配置 Profile
struct AIServiceProfile: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var protocolType: AIProtocolType
    var endpoint: String
    var apiKey: String
    var defaultModel: String
    var availableModels: [String]
    var timeout: Double
    var isDefault: Bool
    var createdAt: Date
    var updatedAt: Date
    
    init(
        id: UUID = UUID(),
        name: String,
        protocolType: AIProtocolType,
        endpoint: String? = nil,
        apiKey: String = "",
        defaultModel: String = "",
        availableModels: [String] = [],
        timeout: Double? = nil,
        isDefault: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.protocolType = protocolType
        self.endpoint = endpoint ?? protocolType.defaultEndpoint ?? ""
        self.apiKey = apiKey
        self.defaultModel = defaultModel.isEmpty ? (protocolType.recommendedModels.first ?? "") : defaultModel
        self.availableModels = availableModels
        self.timeout = timeout ?? protocolType.defaultTimeout
        self.isDefault = isDefault
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
    
    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case protocolType
        case endpoint
        case apiKey
        case defaultModel
        case availableModels
        case timeout
        case isDefault
        case createdAt
        case updatedAt
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "未命名服务"
        protocolType = try container.decodeIfPresent(AIProtocolType.self, forKey: .protocolType) ?? .ollama
        endpoint = try container.decodeIfPresent(String.self, forKey: .endpoint) ?? protocolType.defaultEndpoint ?? ""
        apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        defaultModel = try container.decodeIfPresent(String.self, forKey: .defaultModel) ?? (protocolType.recommendedModels.first ?? "")
        availableModels = try container.decodeIfPresent([String].self, forKey: .availableModels) ?? []
        let storedTimeout = try container.decodeIfPresent(Double.self, forKey: .timeout) ?? protocolType.defaultTimeout
        // 迁移：历史 Ollama 配置存的是 5 秒（"本地服务响应快"的旧假设），本地模型光冷加载就不止
        // 5 秒，旧值会让每次 AI 校正都超时失败。只抬升不高于旧默认值的配置，用户手调过的更大值保留。
        timeout = (protocolType == .ollama && storedTimeout <= AIProtocolType.legacyOllamaTimeout)
            ? protocolType.defaultTimeout
            : storedTimeout
        isDefault = try container.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }
    
    /// 获取有效的 endpoint（Some.IM 等固定 endpoint）
    var effectiveEndpoint: String {
        if !protocolType.endpointEditable && protocolType.defaultEndpoint != nil {
            return protocolType.defaultEndpoint!
        }
        return endpoint
    }

    /// 供界面下拉选择的候选模型列表（优先已保存的拉取/勾选模型，否则回退协议推荐模型，并确保当前 defaultModel 在列表中）
    var selectableModels: [String] {
        var result: [String] = []
        let source = availableModels.isEmpty ? protocolType.recommendedModels : availableModels
        for item in source {
            let clean = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && !result.contains(clean) {
                result.append(clean)
            }
        }
        let trimmedDefault = defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDefault.isEmpty && !result.contains(trimmedDefault) {
            result.insert(trimmedDefault, at: 0)
        }
        return result
    }
    
    /// 创建默认 Profile
    static func createDefault(for protocolType: AIProtocolType) -> AIServiceProfile {
        return AIServiceProfile(
            name: protocolType.displayName,
            protocolType: protocolType,
            defaultModel: protocolType.recommendedModels.first ?? "",
            timeout: protocolType.defaultTimeout
        )
    }
}

