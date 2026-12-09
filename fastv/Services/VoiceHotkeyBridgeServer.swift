//
//  VoiceHotkeyBridgeServer.swift
//  fastv
//
//  主 App 侧 CFMessagePort 服务端：接收 QechoIME 通过 IMKit 原生通道转发的
//  语音快捷键事件（按住 Fn / Fn+Ctrl 等，无需辅助功能权限即可在轻语输入法内响应），
//  以及输入法菜单修改设置后的即时同步通知。
//  端口回调运行在主 RunLoop（.commonModes），与 GlobalShortcutMonitor 同线程。
//

import Foundation

final class VoiceHotkeyBridgeServer {
    static let shared = VoiceHotkeyBridgeServer()

    var onHotkeyEvent: ((VoiceHotkeyEventPayload) -> Void)?
    var onIMESettingsUpdated: (() -> Void)?

    private var port: CFMessagePort?
    private var runLoopSource: CFRunLoopSource?

    private init() {}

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
            let server = Unmanaged<VoiceHotkeyBridgeServer>.fromOpaque(info).takeUnretainedValue()
            let reply = server.handleMessage(id: messageID, data: data as Data?)
            guard let replyData = try? reply.encoded() else { return nil }
            return Unmanaged.passRetained(replyData as CFData)
        }

        guard let localPort = CFMessagePortCreateLocal(
            kCFAllocatorDefault,
            InputMethodBridgeContract.voiceHotkeyPortName as CFString,
            callback,
            &context,
            nil
        ) else {
            print("⚠️ [VoiceHotkeyBridgeServer] 热键桥接端口创建失败（可能被其他实例占用）")
            return
        }

        port = localPort
        let source = CFMessagePortCreateRunLoopSource(kCFAllocatorDefault, localPort, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        print("✅ [VoiceHotkeyBridgeServer] 已启动 IME 语音热键原生通道")
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let port = port {
            CFMessagePortInvalidate(port)
            self.port = nil
        }
    }

    private func handleMessage(id messageID: Int32, data: Data?) -> VoiceCommitReply {
        switch messageID {
        case InputMethodBridgeContract.voiceHotkeyEventMessageID:
            guard let data else {
                return VoiceCommitReply(ok: false, reason: "empty-request")
            }
            do {
                let payload = try VoiceHotkeyEventPayload.decode(data)
                onHotkeyEvent?(payload)
                return VoiceCommitReply(ok: true, reason: nil)
            } catch {
                return VoiceCommitReply(ok: false, reason: "decode-failed")
            }

        case InputMethodBridgeContract.imeSettingsUpdatedFromIMEMessageID:
            onIMESettingsUpdated?()
            return VoiceCommitReply(ok: true, reason: nil)

        default:
            return VoiceCommitReply(ok: false, reason: "unknown-message-id")
        }
    }
}
