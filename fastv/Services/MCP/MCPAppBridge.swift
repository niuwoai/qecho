//
//  MCPAppBridge.swift
//  fastv
//
//  主 App（GUI 进程）与 `QEcho --mcp`（stdio 子进程）之间的本地 CFMessagePort 桥接。
//  - 主 App 在独立后台 CFRunLoop 线程上监听本地端口，收到请求后切到 MainActor 执行 MCPToolService.live，
//    使外部 MCP 修改的 AI Provider / 模型 / 设置即时反映到设置窗口与语音输入，不阻塞主 RunLoop 也不发生死锁。
//  - 若主 App 未运行，MCPAppBridgeClient 返回 nil，stdio 进程自动回退到同源本地存储直读写模式。
//

import Combine
import Foundation

/// 线程安全单值容器，用于后台 CFRunLoop 线程与 MainActor Task 之间传递同步结果。
private nonisolated final class MCPResultBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T?

    func set(_ value: T) {
        lock.lock()
        storage = value
        lock.unlock()
    }

    func get() -> T? {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// 主 App 侧监听 `QEcho --mcp` 桥接请求的服务端。
@MainActor
final class MCPAppBridgeServer: ObservableObject {
    static let shared = MCPAppBridgeServer()

    @Published private(set) var isListening = false

    private let worker = MCPBridgeWorker()

    private init() {}

    func start() {
        guard !isListening else { return }
        worker.start { [weak self] started in
            Task { @MainActor [weak self] in
                self?.isListening = started
            }
        }
    }

    func stop() {
        worker.stop()
        isListening = false
    }
}

private nonisolated final class MCPBridgeWorker: @unchecked Sendable {
    private let lock = NSLock()
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var port: CFMessagePort?
    private var runLoopSource: CFRunLoopSource?

    func start(onReady: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        if thread != nil {
            lock.unlock()
            onReady(true)
            return
        }

        let workerThread = Thread { [weak self] in
            guard let self else {
                onReady(false)
                return
            }
            self.runThreadMain(onReady: onReady)
        }
        workerThread.name = "com.17push.musetype.mcp-bridge"
        workerThread.qualityOfService = .userInitiated
        self.thread = workerThread
        lock.unlock()

        workerThread.start()
    }

    func stop() {
        lock.lock()
        let currentSource = runLoopSource
        let currentPort = port
        let currentLoop = runLoop
        runLoopSource = nil
        port = nil
        runLoop = nil
        thread = nil
        lock.unlock()

        if let currentLoop, let currentSource {
            CFRunLoopRemoveSource(currentLoop, currentSource, .commonModes)
        }
        if let currentPort {
            CFMessagePortInvalidate(currentPort)
        }
        if let currentLoop {
            CFRunLoopStop(currentLoop)
        }
    }

    private func runThreadMain(onReady: @escaping @Sendable (Bool) -> Void) {
        var context = CFMessagePortContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: CFMessagePortCallBack = { _, messageID, data, info in
            guard let info else { return nil }
            let worker = Unmanaged<MCPBridgeWorker>.fromOpaque(info).takeUnretainedValue()
            guard let replyData = worker.handleMessage(id: messageID, data: data as Data?) else {
                return nil
            }
            return Unmanaged.passRetained(replyData as CFData)
        }

        guard let localPort = CFMessagePortCreateLocal(
            kCFAllocatorDefault,
            MCPProtocolConstants.bridgePortName as CFString,
            callback,
            &context,
            nil
        ) else {
            lock.lock()
            thread = nil
            lock.unlock()
            onReady(false)
            return
        }

        let currentLoop = CFRunLoopGetCurrent()
        let source = CFMessagePortCreateRunLoopSource(kCFAllocatorDefault, localPort, 0)

        lock.lock()
        self.port = localPort
        self.runLoopSource = source
        self.runLoop = currentLoop
        lock.unlock()

        CFRunLoopAddSource(currentLoop, source, .commonModes)
        onReady(true)
        CFRunLoopRun()
    }

    private func handleMessage(id messageID: Int32, data: Data?) -> Data? {
        if messageID == MCPProtocolConstants.bridgePingMessageID {
            return Data("ok".utf8)
        }

        guard messageID == MCPProtocolConstants.bridgeMessageID, let data else {
            let reply = MCPBridgeResponse(ok: false, toolResult: nil, resourceResult: nil, errorMessage: "Invalid bridge message")
            return try? JSONEncoder().encode(reply)
        }

        guard let request = try? JSONDecoder().decode(MCPBridgeRequest.self, from: data) else {
            let reply = MCPBridgeResponse(ok: false, toolResult: nil, resourceResult: nil, errorMessage: "Failed to decode bridge request")
            return try? JSONEncoder().encode(reply)
        }

        let semaphore = DispatchSemaphore(value: 0)
        let box = MCPResultBox<MCPBridgeResponse>()

        Task { @MainActor in
            let response: MCPBridgeResponse
            switch request.action {
            case .callTool:
                let toolName = request.toolName ?? ""
                let args = request.arguments ?? [:]
                let toolResult = await MCPToolService.live.callTool(name: toolName, arguments: args)
                response = MCPBridgeResponse(ok: true, toolResult: toolResult, resourceResult: nil, errorMessage: nil)

            case .readResource:
                let uri = request.resourceURI ?? ""
                do {
                    let res = try await MCPToolService.live.readResource(uri: uri)
                    response = MCPBridgeResponse(ok: true, toolResult: nil, resourceResult: res, errorMessage: nil)
                } catch {
                    response = MCPBridgeResponse(ok: false, toolResult: nil, resourceResult: nil, errorMessage: error.localizedDescription)
                }
            }
            box.set(response)
            semaphore.signal()
        }

        let waitResult = semaphore.wait(timeout: .now() + 65.0)
        let response: MCPBridgeResponse
        if waitResult == .timedOut {
            response = MCPBridgeResponse(ok: false, toolResult: nil, resourceResult: nil, errorMessage: "Bridge request timed out waiting for main app")
        } else {
            response = box.get() ?? MCPBridgeResponse(ok: false, toolResult: nil, resourceResult: nil, errorMessage: "Empty bridge response")
        }

        return try? JSONEncoder().encode(response)
    }
}

/// `QEcho --mcp` 侧调用正在运行的主 App 桥接端口的客户端。
nonisolated enum MCPAppBridgeClient {
    static func isLiveAppAvailable(timeout: TimeInterval = 0.5) -> Bool {
        guard let remotePort = CFMessagePortCreateRemote(
            kCFAllocatorDefault,
            MCPProtocolConstants.bridgePortName as CFString
        ) else {
            return false
        }
        defer { CFMessagePortInvalidate(remotePort) }
        var reply: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(
            remotePort,
            MCPProtocolConstants.bridgePingMessageID,
            nil,
            timeout,
            timeout,
            CFRunLoopMode.defaultMode.rawValue,
            &reply
        )
        _ = reply?.takeRetainedValue()
        return status == kCFMessagePortSuccess
    }

    static func send(_ request: MCPBridgeRequest, timeout: TimeInterval = 65.0) -> MCPBridgeResponse? {
        guard let remotePort = CFMessagePortCreateRemote(
            kCFAllocatorDefault,
            MCPProtocolConstants.bridgePortName as CFString
        ) else {
            return nil
        }
        defer { CFMessagePortInvalidate(remotePort) }

        guard let payload = try? JSONEncoder().encode(request) else {
            return nil
        }

        var unmanagedReply: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(
            remotePort,
            MCPProtocolConstants.bridgeMessageID,
            payload as CFData,
            5.0,
            timeout,
            CFRunLoopMode.defaultMode.rawValue,
            &unmanagedReply
        )

        guard status == kCFMessagePortSuccess,
              let replyData = unmanagedReply?.takeRetainedValue() as Data?,
              let response = try? JSONDecoder().decode(MCPBridgeResponse.self, from: replyData) else {
            return nil
        }

        return response
    }
}
