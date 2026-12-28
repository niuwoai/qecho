//
//  MCPStdioServer.swift
//  fastv
//
//  MCP JSON-RPC 2.0 stdio 消息分发器、无污染 stdout 进程运行时与设置页握手自检器。
//

import Darwin
import Foundation

/// MCP JSON-RPC 2.0 消息分发器（与传输层解耦，便于单元测试直接喂入原始 JSON 行验证协议）。
nonisolated final class MCPMessageDispatcher: @unchecked Sendable {
    typealias ToolHandler = @Sendable (String, [String: JSONValue]) async -> MCPToolCallResult
    typealias ResourceHandler = @Sendable (String) async throws -> MCPResourceReadResult

    private let toolHandler: ToolHandler
    private let resourceHandler: ResourceHandler

    init(
        toolHandler: @escaping ToolHandler,
        resourceHandler: @escaping ResourceHandler
    ) {
        self.toolHandler = toolHandler
        self.resourceHandler = resourceHandler
    }

    /// 线上默认路由：优先通过 CFMessagePort 桥接到正在运行的 GUI 主 App（保持界面与热键即时同步），
    /// 若主 App 未运行，则回退到本地进程内 `MCPToolService.live` 直接读写同源数据。
    static func makeDefault() -> MCPMessageDispatcher {
        MCPMessageDispatcher(
            toolHandler: { name, arguments in
                let bridgeRequest = MCPBridgeRequest(
                    action: .callTool,
                    toolName: name,
                    arguments: arguments,
                    resourceURI: nil
                )
                if let bridgeResponse = MCPAppBridgeClient.send(bridgeRequest) {
                    if let toolResult = bridgeResponse.toolResult {
                        return toolResult
                    }
                    return .error(bridgeResponse.errorMessage ?? "Bridge returned no result")
                }
                return await MainActor.run {
                    MCPToolService.live
                }.callTool(name: name, arguments: arguments)
            },
            resourceHandler: { uri in
                let bridgeRequest = MCPBridgeRequest(
                    action: .readResource,
                    toolName: nil,
                    arguments: nil,
                    resourceURI: uri
                )
                if let bridgeResponse = MCPAppBridgeClient.send(bridgeRequest) {
                    if let result = bridgeResponse.resourceResult {
                        return result
                    }
                    throw MCPToolError.notFound(bridgeResponse.errorMessage ?? "Bridge failed to read resource")
                }
                return try await MainActor.run {
                    MCPToolService.live
                }.readResource(uri: uri)
            }
        )
    }

    /// 处理单行 JSON-RPC 2.0 报文；通知类报文返回 nil（按规范不得回包）。
    func handleLine(_ line: String) async -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        guard let data = trimmed.data(using: .utf8),
              let request = try? JSONDecoder().decode(MCPJSONRPCRequest.self, from: data) else {
            return encodeResponse(.failure(id: .null, error: .parseError))
        }

        // JSON-RPC 2.0 通知（无 id）不返回任何响应
        guard let requestID = request.id else {
            return nil
        }

        let response = await handleRequest(request, id: requestID)
        return encodeResponse(response)
    }

    private func handleRequest(_ request: MCPJSONRPCRequest, id: JSONValue) async -> MCPJSONRPCResponse {
        switch request.method {
        case "initialize":
            let requestedVersion = request.params?.objectValue?["protocolVersion"]?.stringValue
            let negotiatedVersion = MCPProtocolConstants.negotiateProtocolVersion(requestedVersion)
            let result: JSONValue = .object([
                "protocolVersion": .string(negotiatedVersion),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(false)]),
                    "resources": .object(["subscribe": .bool(false), "listChanged": .bool(false)])
                ]),
                "serverInfo": .object([
                    "name": .string(MCPProtocolConstants.serverName),
                    "title": .string(MCPProtocolConstants.serverTitle),
                    "version": .string(MCPProtocolConstants.serverVersion)
                ]),
                "instructions": .string(
                    "QEcho (轻语) local stdio MCP server: query archived WAV voice files, transcribed text history, AI correction before/after results, AI provider configurations; add/update/delete AI providers, switch the active AI correction model, and update QEcho settings."
                )
            ])
            return .success(id: id, result: result)

        case "ping":
            return .success(id: id, result: .object([:]))

        case "tools/list":
            let toolsJSON: [JSONValue] = MCPToolCatalog.definitions.map { def in
                .object([
                    "name": .string(def.name),
                    "description": .string(def.description),
                    "inputSchema": def.inputSchema,
                    "annotations": .object([
                        "readOnlyHint": .bool(def.annotations.readOnlyHint),
                        "destructiveHint": .bool(def.annotations.destructiveHint),
                        "idempotentHint": .bool(def.annotations.idempotentHint),
                        "openWorldHint": .bool(def.annotations.openWorldHint)
                    ])
                ])
            }
            return .success(id: id, result: .object(["tools": .array(toolsJSON)]))

        case "tools/call":
            guard let params = request.params?.objectValue,
                  let name = params["name"]?.stringValue,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure(id: id, error: .invalidParams("Missing 'name' in tools/call params"))
            }
            let arguments = params["arguments"]?.objectValue ?? [:]
            let toolResult = await toolHandler(name, arguments)
            return .success(id: id, result: toolResult.toJSONValue())

        case "resources/list":
            return .success(
                id: id,
                result: .object([
                    "resources": .array(MCPToolCatalog.staticResources.map { $0.toJSONValue() })
                ])
            )

        case "resources/templates/list":
            return .success(
                id: id,
                result: .object([
                    "resourceTemplates": .array(MCPToolCatalog.resourceTemplates.map { $0.toJSONValue() })
                ])
            )

        case "resources/read":
            guard let uri = request.params?.objectValue?["uri"]?.stringValue, !uri.isEmpty else {
                return .failure(id: id, error: .invalidParams("Missing 'uri' in resources/read params"))
            }
            do {
                let contents = try await resourceHandler(uri)
                return .success(id: id, result: contents.toJSONValue())
            } catch {
                return .failure(id: id, error: MCPJSONRPCError(code: -32002, message: error.localizedDescription))
            }

        default:
            return .failure(id: id, error: .methodNotFound(request.method))
        }
    }

    private func encodeResponse(_ response: MCPJSONRPCResponse) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(response),
              let string = String(data: data, encoding: .utf8) else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Failed to encode response"}}"#
        }
        return string
    }
}

/// 保护协议专用 stdout fd 的线程安全写入器。
private nonisolated final class MCPProtocolWriter: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()

    init(fd: Int32) {
        self.fd = fd
    }

    func writeLine(_ line: String) {
        let sanitized = line
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        guard let data = (sanitized + "\n").data(using: .utf8) else { return }

        lock.lock()
        defer { lock.unlock() }

        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < data.count {
                let written = Darwin.write(fd, baseAddress.advanced(by: totalWritten), data.count - totalWritten)
                if written <= 0 {
                    if errno == EINTR { continue }
                    break
                }
                totalWritten += written
            }
        }
    }
}

/// stdio MCP 服务端主运行时（由 `QEchoMain` 在检测到 `--mcp` 时直接进入，完全不启动 AppKit / SwiftUI GUI）。
nonisolated enum MCPStdioServer {
    static func runAndExit() -> Never {
        guard UserDefaults.standard.bool(forKey: "developerMode") else { Darwin.exit(EXIT_FAILURE) }
        // 1. 保留真实 stdout fd 给 JSON-RPC 协议帧，将标准 stdout 重定向到 stderr，
        //    彻底杜绝代码库或系统框架中的 print()/printf() 污染 MCP 协议流。
        let protocolOutputFD = Darwin.dup(STDOUT_FILENO)
        if protocolOutputFD >= 0 {
            _ = Darwin.dup2(STDERR_FILENO, STDOUT_FILENO)
        }
        setvbuf(stdout, nil, _IONBF, 0)
        setvbuf(stderr, nil, _IONBF, 0)

        let writer = MCPProtocolWriter(fd: protocolOutputFD >= 0 ? protocolOutputFD : STDOUT_FILENO)
        let dispatcher = MCPMessageDispatcher.makeDefault()
        let mainLoop = CFRunLoopGetMain()

        let readerThread = Thread {
            let inFlight = DispatchGroup()
            var buffer = Data()
            var readChunk = [UInt8](repeating: 0, count: 8192)

            while true {
                let bytesRead = Darwin.read(STDIN_FILENO, &readChunk, readChunk.count)
                if bytesRead > 0 {
                    buffer.append(readChunk, count: bytesRead)
                    while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                        let lineData = buffer.subdata(in: buffer.startIndex..<newlineIndex)
                        buffer.removeSubrange(buffer.startIndex...newlineIndex)
                        if let line = String(data: lineData, encoding: .utf8) {
                            inFlight.enter()
                            Task {
                                if let reply = await dispatcher.handleLine(line) {
                                    writer.writeLine(reply)
                                }
                                inFlight.leave()
                            }
                        }
                    }
                } else if bytesRead == 0 {
                    // 处理末尾无换行的最后一行
                    if !buffer.isEmpty, let line = String(data: buffer, encoding: .utf8) {
                        inFlight.enter()
                        Task {
                            if let reply = await dispatcher.handleLine(line) {
                                writer.writeLine(reply)
                            }
                            inFlight.leave()
                        }
                    }
                    break
                } else {
                    if errno == EINTR { continue }
                    break
                }
            }

            _ = inFlight.wait(timeout: .now() + 10.0)
            if let mainLoop {
                CFRunLoopStop(mainLoop)
            }
        }
        readerThread.name = "com.17push.musetype.mcp-stdin-reader"
        readerThread.start()

        // 保持主 RunLoop 活跃，使 MainActor 任务在离线直连模式下可正常调度
        CFRunLoopRun()
        if protocolOutputFD >= 0 {
            Darwin.close(protocolOutputFD)
        }
        Darwin.exit(0)
    }
}

// MARK: - 客户端配置片段与设置页握手自检

nonisolated enum MCPClientSnippetFormat: String, CaseIterable, Identifiable, Sendable {
    case json
    case claudeCode
    case codex

    var id: String { rawValue }
}

nonisolated struct MCPSelfTestResult: Equatable, Sendable {
    let succeeded: Bool
    let protocolVersion: String?
    let toolCount: Int
    let resourceCount: Int
    let elapsedMilliseconds: Int
    let errorMessage: String?
}

nonisolated enum MCPSetupHelper {
    /// 推荐写入客户端配置的可执行文件路径（优先当前运行 App 的真实路径，避免移动位置后失效）
    static var executablePath: String {
        if let url = Bundle.main.executableURL {
            return url.path
        }
        return "/Applications/QEcho.app/Contents/MacOS/QEcho"
    }

    static func configSnippet(for format: MCPClientSnippetFormat, executablePath: String = MCPSetupHelper.executablePath) -> String {
        switch format {
        case .json:
            let escaped = escapeJSONString(executablePath)
            return """
            {
              "mcpServers": {
                "qecho": {
                  "command": "\(escaped)",
                  "args": ["--mcp"]
                }
              }
            }
            """
        case .claudeCode:
            let escaped = escapeShellDoubleQuoted(executablePath)
            return #"claude mcp add qecho -- "\#(escaped)" --mcp"#
        case .codex:
            let escaped = escapeJSONString(executablePath)
            return """
            [mcp_servers.qecho]
            command = "\(escaped)"
            args = ["--mcp"]
            """
        }
    }

    /// 实际拉起一次 `QEcho --mcp` 子进程，执行 initialize + tools/list + resources/list 端到端握手自检。
    static func runHandshakeSelfTest(executableURL: URL? = Bundle.main.executableURL) async -> MCPSelfTestResult {
        guard let executableURL else {
            return MCPSelfTestResult(
                succeeded: false,
                protocolVersion: nil,
                toolCount: 0,
                resourceCount: 0,
                elapsedMilliseconds: 0,
                errorMessage: "Executable path not found"
            )
        }

        return await Task.detached(priority: .userInitiated) {
            let start = CFAbsoluteTimeGetCurrent()
            let process = Process()
            process.executableURL = executableURL
            process.arguments = ["--mcp"]

            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardInput = stdinPipe
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            do {
                try process.run()
            } catch {
                return MCPSelfTestResult(
                    succeeded: false,
                    protocolVersion: nil,
                    toolCount: 0,
                    resourceCount: 0,
                    elapsedMilliseconds: Int((CFAbsoluteTimeGetCurrent() - start) * 1000),
                    errorMessage: error.localizedDescription
                )
            }

            let requests = [
                #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"qecho-selftest","version":"1.0"}}}"#,
                #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#,
                #"{"jsonrpc":"2.0","id":3,"method":"resources/list","params":{}}"#
            ].joined(separator: "\n") + "\n"

            if let inputData = requests.data(using: .utf8) {
                stdinPipe.fileHandleForWriting.write(inputData)
            }
            try? stdinPipe.fileHandleForWriting.close()

            let stdoutBox = MCPReadBox()
            let stderrBox = MCPReadBox()
            let readGroup = DispatchGroup()

            readGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                stdoutBox.set(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                readGroup.leave()
            }
            readGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                stderrBox.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
                readGroup.leave()
            }

            // 带超时的等待，避免子进程异常挂死
            let deadline = Date().addingTimeInterval(5.0)
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            if process.isRunning {
                process.terminate()
                return MCPSelfTestResult(
                    succeeded: false,
                    protocolVersion: nil,
                    toolCount: 0,
                    resourceCount: 0,
                    elapsedMilliseconds: Int((CFAbsoluteTimeGetCurrent() - start) * 1000),
                    errorMessage: "Handshake timed out after 5s"
                )
            }

            _ = readGroup.wait(timeout: .now() + 2.0)
            let rawOutput = stdoutBox.get()
            let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
            guard let outputText = String(data: rawOutput, encoding: .utf8) else {
                return MCPSelfTestResult(
                    succeeded: false,
                    protocolVersion: nil,
                    toolCount: 0,
                    resourceCount: 0,
                    elapsedMilliseconds: elapsedMs,
                    errorMessage: "Invalid UTF-8 stdout from stdio MCP"
                )
            }

            var protocolVersion: String?
            var toolCount = 0
            var resourceCount = 0
            var parseErrors = 0

            for line in outputText.split(whereSeparator: \.isNewline) {
                guard let data = String(line).data(using: .utf8),
                      let response = try? JSONDecoder().decode(MCPJSONRPCResponse.self, from: data) else {
                    parseErrors += 1
                    continue
                }
                if response.id == .int(1) {
                    protocolVersion = response.result?.objectValue?["protocolVersion"]?.stringValue
                } else if response.id == .int(2) {
                    toolCount = response.result?.objectValue?["tools"]?.arrayValue?.count ?? 0
                } else if response.id == .int(3) {
                    resourceCount = response.result?.objectValue?["resources"]?.arrayValue?.count ?? 0
                }
            }

            if parseErrors > 0 || protocolVersion == nil || toolCount == 0 {
                let errOutput = String(data: stderrBox.get(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return MCPSelfTestResult(
                    succeeded: false,
                    protocolVersion: protocolVersion,
                    toolCount: toolCount,
                    resourceCount: resourceCount,
                    elapsedMilliseconds: elapsedMs,
                    errorMessage: parseErrors > 0
                        ? "Detected \(parseErrors) non-JSON line(s) on stdout"
                        : (errOutput?.isEmpty == false ? errOutput : "Unexpected handshake response")
                )
            }

            return MCPSelfTestResult(
                succeeded: true,
                protocolVersion: protocolVersion,
                toolCount: toolCount,
                resourceCount: resourceCount,
                elapsedMilliseconds: elapsedMs,
                errorMessage: nil
            )
        }.value
    }

    private static func escapeJSONString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func escapeShellDoubleQuoted(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "`", with: "\\`")
    }
}

private nonisolated final class MCPReadBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ newData: Data) {
        lock.lock()
        data = newData
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
