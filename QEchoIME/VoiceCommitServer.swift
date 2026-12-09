//
//  VoiceCommitServer.swift
//  QechoIME
//
//  接收主 App（轻语）经 CFMessagePort 发来的语音转写文本，
//  通过当前活跃的 IMK client 走系统输入法通道上屏（IMKTextInput.insertText）。
//  端口回调跑在主 RunLoop，无需额外加锁。
//

import Cocoa
import InputMethodKit

final class VoiceCommitServer {
    static let shared = VoiceCommitServer()

    private var port: CFMessagePort?
    private var runLoopSource: CFRunLoopSource?
    private weak var activeController: QechoIMEController?

    private init() {}

    // MARK: - 活跃 client 注册（由 QechoIMEController 在焦点切换时调用）

    func register(activeController controller: QechoIMEController) {
        activeController = controller
    }

    func unregister(controller: QechoIMEController) {
        if activeController === controller {
            activeController = nil
        }
    }

    // MARK: - CFMessagePort 服务端

    func start() {
        guard port == nil else { return }

        var context = CFMessagePortContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: CFMessagePortCallBack = { _, messageID, data, info in
            guard let info else { return nil }
            let server = Unmanaged<VoiceCommitServer>.fromOpaque(info).takeUnretainedValue()
            guard let replyData = server.handleMessageData(id: messageID, data: data as Data?) else { return nil }
            return Unmanaged.passRetained(replyData as CFData)
        }

        guard let localPort = CFMessagePortCreateLocal(
            kCFAllocatorDefault,
            InputMethodBridgeContract.voiceCommitPortName as CFString,
            callback,
            &context,
            nil
        ) else {
            NSLog("QechoIME: 语音上屏端口创建失败（端口名可能被其他进程占用）")
            return
        }

        port = localPort
        let source = CFMessagePortCreateRunLoopSource(kCFAllocatorDefault, localPort, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func handleMessageData(id messageID: Int32, data: Data?) -> Data? {
        switch messageID {
        case InputMethodBridgeContract.readInputContextMessageID:
            return try? handleReadInputContext(data).encoded()
        case InputMethodBridgeContract.replaceInputRangeMessageID:
            return try? handleReplaceInputRange(data).encoded()
        default:
            return try? handleMessage(id: messageID, data: data).encoded()
        }
    }

    private func handleMessage(id messageID: Int32, data: Data?) -> VoiceCommitReply {
        switch messageID {
        case InputMethodBridgeContract.settingsChangedMessageID:
            IMESettingsCoordinator.shared.applyIfNeeded()
            return VoiceCommitReply(ok: true, reason: nil)
        case InputMethodBridgeContract.voiceCommitMessageID:
            return handleVoiceCommit(data)
        default:
            return VoiceCommitReply(ok: false, reason: "unknown-message-id")
        }
    }

    private func handleReadInputContext(_ data: Data?) -> InputContextReadReply {
        let maxLength: Int
        if let data, !data.isEmpty, let req = try? InputContextReadRequest.decode(data) {
            maxLength = req.maxLength
        } else {
            maxLength = 4000
        }
        guard let controller = activeController else {
            return InputContextReadReply(
                ok: false, reason: "no-active-client", text: nil,
                windowLocation: 0, selectionLocation: 0, selectionLength: 0, selectedText: nil
            )
        }
        return controller.readInputContext(maxLength: maxLength)
    }

    private func handleReplaceInputRange(_ data: Data?) -> VoiceCommitReply {
        guard let data else {
            return VoiceCommitReply(ok: false, reason: "empty-request")
        }
        let payload: VoiceReplaceRangePayload
        do {
            payload = try VoiceReplaceRangePayload.decode(data)
        } catch {
            return VoiceCommitReply(ok: false, reason: "decode-failed")
        }
        guard let controller = activeController else {
            return VoiceCommitReply(ok: false, reason: "no-active-client")
        }
        let range = NSRange(location: payload.location, length: payload.length)
        guard controller.replaceText(in: range, with: payload.replacement) else {
            return VoiceCommitReply(ok: false, reason: "replace-unsupported")
        }
        return VoiceCommitReply(ok: true, reason: nil)
    }

    private func handleVoiceCommit(_ data: Data?) -> VoiceCommitReply {
        guard let data else {
            return VoiceCommitReply(ok: false, reason: "empty-request")
        }
        let payload: VoiceCommitPayload
        do {
            payload = try VoiceCommitPayload.decode(data)
        } catch {
            // reason 只带错误类别，不回传用户文本
            return VoiceCommitReply(ok: false, reason: "decode-failed")
        }
        guard let controller = activeController else {
            return VoiceCommitReply(ok: false, reason: "no-active-client")
        }
        guard controller.commitVoiceText(payload.text) else {
            return VoiceCommitReply(ok: false, reason: "no-active-client")
        }
        return VoiceCommitReply(ok: true, reason: nil)
    }
}
