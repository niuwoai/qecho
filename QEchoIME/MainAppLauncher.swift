//
//  MainAppLauncher.swift
//  QechoIME
//
//  输入法进程负责保证主 App（轻语）在跑，并经原生 CFMessagePort 通道向主 App 转发
//  IMKit 捕获的语音快捷键事件（如 Fn / Fn+Ctrl）。这样只要切到轻语输入法，
//  即便未打开设置窗口、甚至未授辅助功能权限，按 Fn 也能直接开启语音输入。
//
//  所有调用都在主 RunLoop（IMKit 回调线程），无需加锁。
//

import Carbon
import Cocoa

final class MainAppLauncher {
    static let shared = MainAppLauncher()

    /// 本进程上次尝试拉起主 App 的时间，用于节流（见 MainAppLaunchPolicy.launchRetryInterval）
    private var lastAttemptAt: Date?
    /// 强制拉起（用户显式按 Fn 或从其他输入法切回轻语输入法）的短节流，避免连按瞬间重复 open
    private static let forcedLaunchThrottleInterval: TimeInterval = 2.0

    private var inputSourceObserver: NSObjectProtocol?
    private var wasQechoInputSourceSelected = false

    private init() {}

    /// 主 App 进程是否已存在
    var isMainAppRunning: Bool {
        !NSRunningApplication
            .runningApplications(withBundleIdentifier: InputMethodBridgeContract.mainAppBundleID)
            .isEmpty
    }

    /// 监听系统输入源切换：用户从其他输入法显式切回「轻语输入法」时，
    /// 清除此前可能遗留的退出抑制标记并静默拉起主 App，让 Fn 立即可用。
    func startObservingInputSourceChanges() {
        guard inputSourceObserver == nil else { return }
        wasQechoInputSourceSelected = Self.isCurrentInputSourceQecho()

        inputSourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let isQechoNow = Self.isCurrentInputSourceQecho()
            let switchedIntoQecho = !self.wasQechoInputSourceSelected && isQechoNow
            self.wasQechoInputSourceSelected = isQechoNow

            if switchedIntoQecho {
                self.ensureMainAppRunning(bypassSuppression: true)
            }
        }
    }

    /// 焦点进入输入框或 IME 启动时调用：主 App 不在跑就静默拉起。
    /// - Parameter bypassSuppression:
    ///   - false（默认，`activateServer` 常规巡检）：尊重同一次开机内的用户主动退出标记，避免杀不死。
    ///   - true（用户显式按了 Fn、从其他输入法新切入轻语输入法、或开启了全局监听）：清除抑制标记并立刻静默拉起。
    func ensureMainAppRunning(bypassSuppression: Bool = false) {
        let now = Date()
        if bypassSuppression {
            AutoLaunchSuppression.clear()
            guard !isMainAppRunning else { return }
            if let lastAttemptAt, now.timeIntervalSince(lastAttemptAt) < Self.forcedLaunchThrottleInterval {
                return
            }
            lastAttemptAt = now
            launch(activating: false)
            return
        }

        let shouldLaunch = MainAppLaunchPolicy.shouldAttemptLaunch(
            isMainAppRunning: isMainAppRunning,
            lastAttemptAt: lastAttemptAt,
            suppressedAt: AutoLaunchSuppression.load()?.quitAt,
            systemBootAt: MainAppLaunchPolicy.systemBootDate(),
            now: now
        )
        guard shouldLaunch else { return }
        lastAttemptAt = now
        launch(activating: false)
    }

    /// 输入法菜单「打开轻语设置」：前台拉起主 App 并请求它打开设置窗口
    func openMainAppSettings() {
        AutoLaunchSuppression.clear()
        launch(activating: true)
        let post = {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name(InputMethodBridgeContract.openSettingsDistributedNotification),
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
        }
        post()
        // 主 App 冷启动时首个通知可能赶不上观察者注册，延迟补发一次
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: post)
    }

    // MARK: - Private

    private static func isCurrentInputSourceQecho() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let idPointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
            return false
        }
        let id = Unmanaged<CFString>.fromOpaque(idPointer).takeUnretainedValue() as String
        return InputMethodBridgeContract.isQechoInputSource(id: id)
    }

    /// - Parameter activating: true 为用户显式操作（前台拉起）；false 为静默保活启动
    private func launch(activating: Bool) {
        guard let appURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: InputMethodBridgeContract.mainAppBundleID
        ) else {
            NSLog("QechoIME: 找不到主 App（\(InputMethodBridgeContract.mainAppBundleID)），语音输入不可用")
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activating
        configuration.addsToRecentItems = false
        if !activating {
            // 静默启动：主 App 据此只起托盘与热键监听，不显示主窗口、不抢焦点
            configuration.arguments = [MainAppLaunchPolicy.backgroundLaunchArgument]
        }

        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
            if let error {
                NSLog("QechoIME: 拉起主 App 失败：\(error.localizedDescription)")
            }
        }
    }
}

/// IME 侧热键桥接客户端：把 IMKit 捕获到的语音快捷键事件经 CFMessagePort 转发给主 App。
/// 若按下时主 App 尚未启动，会静默拉起主 App，并在用户仍按住快捷键期间短暂重试送达，
/// 确保「首次按 Fn」也能尽可能连贯触发，松手后自动取消重试避免误录。
final class VoiceHotkeyBridgeClient {
    static let shared = VoiceHotkeyBridgeClient()

    private static let sendTimeout: CFTimeInterval = 0.08
    private static let coldLaunchRetryInterval: TimeInterval = 0.1
    private static let coldLaunchMaxWait: TimeInterval = 3.0

    private var pendingPressPayload: VoiceHotkeyEventPayload?
    private var pendingPressDeadline: Date?
    private var retryTimer: Timer?

    private init() {}

    /// 发送语音热键事件到主 App。
    func sendHotkeyEvent(
        kind: VoiceHotkeyEventKind,
        shortcutKind: VoiceHotkeyShortcutKind,
        hasCtrl: Bool,
        timestamp: TimeInterval
    ) {
        let payload = VoiceHotkeyEventPayload(
            kind: kind,
            shortcutKind: shortcutKind,
            hasCtrl: hasCtrl,
            timestamp: timestamp
        )

        switch kind {
        case .press:
            cancelPendingPressRetry()
            if sendPayload(payload) {
                return
            }
            // 主 App 尚未启动或刚在冷启动：立刻静默拉起（忽略历史退出抑制）并在按住期间重试送达
            MainAppLauncher.shared.ensureMainAppRunning(bypassSuppression: true)
            schedulePendingPressRetry(payload)

        case .release, .cancel:
            cancelPendingPressRetry()
            _ = sendPayload(payload)
        }
    }

    /// 通知主 App：输入法菜单修改了设置（例如切换了「全局监听语音快捷键」）
    func notifySettingsUpdated() {
        _ = sendRawMessage(
            messageID: InputMethodBridgeContract.imeSettingsUpdatedFromIMEMessageID,
            data: Data()
        )
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(InputMethodBridgeContract.imeSettingsUpdatedDistributedNotification),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    /// 焦点离开输入框时若尚有未送达的冷启动按压重试且 Fn 已松开，及时取消
    func cancelPendingPressIfKeyNotHeld(keyCode: UInt16) {
        guard pendingPressPayload != nil else { return }
        if !Self.isPhysicalKeyDown(keyCode: keyCode) {
            cancelPendingPressRetry()
        }
    }

    // MARK: - Private

    private func schedulePendingPressRetry(_ payload: VoiceHotkeyEventPayload) {
        pendingPressPayload = payload
        pendingPressDeadline = Date().addingTimeInterval(Self.coldLaunchMaxWait)
        let timer = Timer(timeInterval: Self.coldLaunchRetryInterval, repeats: true) { [weak self] _ in
            self?.retryPendingPress()
        }
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    private func retryPendingPress() {
        guard let payload = pendingPressPayload,
              let deadline = pendingPressDeadline else {
            cancelPendingPressRetry()
            return
        }
        if Date() > deadline {
            cancelPendingPressRetry()
            return
        }
        if sendPayload(payload) {
            cancelPendingPressRetry()
        }
    }

    private func cancelPendingPressRetry() {
        retryTimer?.invalidate()
        retryTimer = nil
        pendingPressPayload = nil
        pendingPressDeadline = nil
    }

    private static func isPhysicalKeyDown(keyCode: UInt16) -> Bool {
        switch keyCode {
        case 0x3F:
            let cgFlags = CGEventSource.flagsState(.combinedSessionState)
            return cgFlags.contains(.maskSecondaryFn) || NSEvent.modifierFlags.contains(.function)
        case 0xFFFF:
            let cgFlags = CGEventSource.flagsState(.combinedSessionState)
            return cgFlags.contains(.maskControl) || NSEvent.modifierFlags.contains(.control)
        default:
            return CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(keyCode))
        }
    }

    private func sendPayload(_ payload: VoiceHotkeyEventPayload) -> Bool {
        guard let data = try? payload.encoded() else { return false }
        return sendRawMessage(
            messageID: InputMethodBridgeContract.voiceHotkeyEventMessageID,
            data: data
        )
    }

    private func sendRawMessage(messageID: Int32, data: Data) -> Bool {
        guard let remotePort = CFMessagePortCreateRemote(
            kCFAllocatorDefault,
            InputMethodBridgeContract.voiceHotkeyPortName as CFString
        ) else {
            return false
        }
        defer { CFMessagePortInvalidate(remotePort) }

        var rawReply: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(
            remotePort,
            messageID,
            data as CFData,
            Self.sendTimeout,
            Self.sendTimeout,
            CFRunLoopMode.defaultMode.rawValue,
            &rawReply
        )
        guard status == kCFMessagePortSuccess,
              let replyData = rawReply?.takeRetainedValue() as Data?,
              let reply = try? VoiceCommitReply.decode(replyData) else {
            return false
        }
        return reply.ok
    }
}
