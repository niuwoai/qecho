//
//  MCPProtocol.swift
//  fastv
//
//  MCP (Model Context Protocol) JSON-RPC 2.0 协议模型与通用 JSON 值封装。
//  全文件标记 nonisolated + Sendable，供 stdio 后台线程、CFMessagePort 桥接与 MainActor 服务安全共享。
//

import Foundation

nonisolated enum MCPProtocolConstants {
    static let serverName = "qecho"
    static let serverTitle = "QEcho (轻语) MCP Server"
    static let supportedProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let defaultProtocolVersion = "2025-03-26"
    static let bridgePortName = "com.17push.musetype.mcp.bridge"
    static let bridgeMessageID: Int32 = 100
    static let bridgePingMessageID: Int32 = 101
    static let maxInlineAudioBytes = 15 * 1024 * 1024 // 15 MB

    static func negotiateProtocolVersion(_ requested: String?) -> String {
        if let requested, supportedProtocolVersions.contains(requested) {
            return requested
        }
        return defaultProtocolVersion
    }

    static var serverVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }
}

/// 命令行参数解析：检测是否以 stdio MCP 模式启动。
nonisolated enum MCPCommandLine {
    static let triggerFlags: Set<String> = ["--mcp", "--stdio-mcp", "mcp"]

    static func shouldRunStdioServer(arguments: [String]) -> Bool {
        arguments.dropFirst().contains { triggerFlags.contains($0) }
    }
}

/// 通用 JSON 值（严格区分 Bool / Int / Double / String / Null，避免 JSON-RPC id 或参数类型漂移）
nonisolated enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let intVal = try? container.decode(Int64.self) {
            self = .int(intVal)
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .double(doubleVal)
        } else if let stringVal = try? container.decode(String.self) {
            self = .string(stringVal)
        } else if let arrayVal = try? container.decode([JSONValue].self) {
            self = .array(arrayVal)
        } else if let objectVal = try? container.decode([String: JSONValue].self) {
            self = .object(objectVal)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let v):
            try container.encode(v)
        case .int(let v):
            try container.encode(v)
        case .double(let v):
            if v.isFinite {
                try container.encode(v)
            } else {
                try container.encodeNil()
            }
        case .string(let v):
            try container.encode(v)
        case .array(let v):
            try container.encode(v)
        case .object(let v):
            try container.encode(v)
        }
    }

    var stringValue: String? {
        if case .string(let v) = self { return v }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let v) = self { return v }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .int(let v): return Int(v)
        case .double(let v) where v.rounded() == v && v.isFinite: return Int(v)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .double(let v): return v
        case .int(let v): return Double(v)
        default: return nil
        }
    }

    var arrayValue: [JSONValue]? {
        if case .array(let v) = self { return v }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let v) = self { return v }
        return nil
    }

    var stringArrayValue: [String]? {
        guard case .array(let items) = self else { return nil }
        return items.compactMap(\.stringValue)
    }

    static func from(_ int: Int) -> JSONValue { .int(Int64(int)) }
    static func from(_ int64: Int64) -> JSONValue { .int(int64) }
    static func from(_ value: Double?) -> JSONValue { value.map { .double($0) } ?? .null }
    static func from(_ value: String?) -> JSONValue { value.map { .string($0) } ?? .null }
    static func from(_ value: Int?) -> JSONValue { value.map { .int(Int64($0)) } ?? .null }
    static func from(_ value: Bool?) -> JSONValue { value.map { .bool($0) } ?? .null }

    func toCompactJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    func toPrettyJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }
}

nonisolated struct MCPJSONRPCRequest: Codable, Sendable {
    let jsonrpc: String?
    let id: JSONValue?
    let method: String
    let params: JSONValue?
}

nonisolated struct MCPJSONRPCError: Codable, Equatable, Sendable {
    let code: Int
    let message: String
    let data: JSONValue?

    init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    static let parseError = MCPJSONRPCError(code: -32700, message: "Parse error")
    static let invalidRequest = MCPJSONRPCError(code: -32600, message: "Invalid Request")
    static func methodNotFound(_ method: String) -> MCPJSONRPCError {
        MCPJSONRPCError(code: -32601, message: "Method not found: \(method)")
    }
    static func invalidParams(_ detail: String) -> MCPJSONRPCError {
        MCPJSONRPCError(code: -32602, message: "Invalid params: \(detail)")
    }
    static func internalError(_ detail: String) -> MCPJSONRPCError {
        MCPJSONRPCError(code: -32603, message: "Internal error: \(detail)")
    }
}

nonisolated struct MCPJSONRPCResponse: Codable, Sendable {
    let jsonrpc: String
    let id: JSONValue
    let result: JSONValue?
    let error: MCPJSONRPCError?

    static func success(id: JSONValue, result: JSONValue) -> MCPJSONRPCResponse {
        MCPJSONRPCResponse(jsonrpc: "2.0", id: id, result: result, error: nil)
    }

    static func failure(id: JSONValue, error: MCPJSONRPCError) -> MCPJSONRPCResponse {
        MCPJSONRPCResponse(jsonrpc: "2.0", id: id, result: nil, error: error)
    }
}

nonisolated struct MCPToolAnnotations: Codable, Equatable, Sendable {
    let readOnlyHint: Bool
    let destructiveHint: Bool
    let idempotentHint: Bool
    let openWorldHint: Bool
}

nonisolated struct MCPToolDefinition: Codable, Equatable, Sendable {
    let name: String
    let description: String
    let inputSchema: JSONValue
    let annotations: MCPToolAnnotations
}

nonisolated struct MCPContentBlock: Codable, Equatable, Sendable {
    let type: String
    let text: String?
    let data: String?
    let mimeType: String?

    static func text(_ text: String) -> MCPContentBlock {
        MCPContentBlock(type: "text", text: text, data: nil, mimeType: nil)
    }

    static func audio(base64Data: String, mimeType: String = "audio/wav") -> MCPContentBlock {
        MCPContentBlock(type: "audio", text: nil, data: base64Data, mimeType: mimeType)
    }

    func toJSONValue() -> JSONValue {
        var obj: [String: JSONValue] = ["type": .string(type)]
        if let text { obj["text"] = .string(text) }
        if let data { obj["data"] = .string(data) }
        if let mimeType { obj["mimeType"] = .string(mimeType) }
        return .object(obj)
    }
}

nonisolated struct MCPToolCallResult: Codable, Equatable, Sendable {
    let content: [MCPContentBlock]
    let isError: Bool

    static func json(_ value: JSONValue, extraBlocks: [MCPContentBlock] = []) -> MCPToolCallResult {
        MCPToolCallResult(
            content: [.text(value.toPrettyJSONString())] + extraBlocks,
            isError: false
        )
    }

    static func error(_ message: String) -> MCPToolCallResult {
        MCPToolCallResult(
            content: [.text(message)],
            isError: true
        )
    }

    func toJSONValue() -> JSONValue {
        .object([
            "content": .array(content.map { $0.toJSONValue() }),
            "isError": .bool(isError)
        ])
    }
}

nonisolated struct MCPResourceDefinition: Codable, Equatable, Sendable {
    let uri: String
    let name: String
    let description: String
    let mimeType: String

    func toJSONValue() -> JSONValue {
        .object([
            "uri": .string(uri),
            "name": .string(name),
            "description": .string(description),
            "mimeType": .string(mimeType)
        ])
    }
}

nonisolated struct MCPResourceTemplateDefinition: Codable, Equatable, Sendable {
    let uriTemplate: String
    let name: String
    let description: String
    let mimeType: String

    func toJSONValue() -> JSONValue {
        .object([
            "uriTemplate": .string(uriTemplate),
            "name": .string(name),
            "description": .string(description),
            "mimeType": .string(mimeType)
        ])
    }
}

nonisolated struct MCPResourceReadResult: Codable, Equatable, Sendable {
    let uri: String
    let mimeType: String
    let text: String?
    let blob: String?

    func toJSONValue() -> JSONValue {
        var item: [String: JSONValue] = [
            "uri": .string(uri),
            "mimeType": .string(mimeType)
        ]
        if let text { item["text"] = .string(text) }
        if let blob { item["blob"] = .string(blob) }
        return .object(["contents": .array([.object(item)])])
    }
}

/// 跨进程桥接请求（QEcho --mcp -> 正在运行的主 App）
nonisolated struct MCPBridgeRequest: Codable, Sendable {
    enum Action: String, Codable, Sendable {
        case callTool
        case readResource
    }

    let action: Action
    let toolName: String?
    let arguments: [String: JSONValue]?
    let resourceURI: String?
}

/// 跨进程桥接响应
nonisolated struct MCPBridgeResponse: Codable, Sendable {
    let ok: Bool
    let toolResult: MCPToolCallResult?
    let resourceResult: MCPResourceReadResult?
    let errorMessage: String?
}
