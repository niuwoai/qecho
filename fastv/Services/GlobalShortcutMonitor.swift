//
//  GlobalShortcutMonitor.swift
//  fastv
//
//  Created by rocky on 2025/11/19.
//

import Foundation
import AppKit

/// 快捷鍵類型
enum ShortcutType {
    case voiceInput       // 純語音輸入
    case voiceInputWithAI // 語音輸入 + AI 校正
}

/// 全局快捷键监听器（同时承接 QechoIME 原生通道转发的事件，并内置物理按键状态兜底检测）
class GlobalShortcutMonitor {
    static let shared = GlobalShortcutMonitor()

    /// 物理按键状态轮询目标
    enum PhysicalKeyTarget: Equatable {
        case fn
        case control
        case keyCode(UInt16)
    }

    private var globalEventMonitor: Any?
    private var localEventMonitor: Any?

    var onShortcutPressed: (() -> Void)?
    var onShortcutReleased: (() -> Void)?
    /// 按住 Fn / Control 期间又按下其他键变成组合键时，立即取消已启动的录音，避免卡死在录制态
    var onShortcutCancelled: (() -> Void)?

    // 带Ctrl键状态的回调（舊版，保留兼容）
    var onShortcutPressedWithCtrl: ((Bool) -> Void)?
    var onShortcutReleasedWithCtrl: ((Bool) -> Void)?

    // 新版回調：帶快捷鍵類型
    var onShortcutPressedWithType: ((ShortcutType) -> Void)?
    var onShortcutReleasedWithType: ((ShortcutType) -> Void)?

    /// 判断是否允许主 App 监听器响应一次「新的快捷键按下」（用于实现「仅轻语输入法内响应」vs「全局监听」）。
    /// 注意：松开事件与「停止已锁存录音」不受此回调限制，避免切换输入法后卡在录音态。
    var shouldAcceptNewShortcutPress: (() -> Bool)?

    /// 物理按键当前是否仍处于按下状态的探针（默认读 CGEventSource + NSEvent.modifierFlags；单测可注入）
    var physicalKeyPressedProbe: ((PhysicalKeyTarget) -> Bool)?

    /// 触发模式（pushToTalk / toggle / hybrid）。由 fastvApp 从 UserPreferences 同步。
    /// 默认 pushToTalk 保持与历史版本一致。
    var triggerMode: HotkeyTriggerMode {
        get { triggerStateMachine.mode }
        set { triggerStateMachine.mode = newValue }
    }

    /// 物理按键 → 有效录音事件的状态机。
    private let triggerStateMachine = HotkeyTriggerStateMachine()

    private var isKeyPressed = false
    private var targetKeyCode: UInt16?
    private var targetModifiers: NSEvent.ModifierFlags?

    // 第二個快捷鍵（語音輸入+AI校正）
    private var secondaryKeyCode: UInt16?
    private var secondaryModifiers: NSEvent.ModifierFlags?

    // 記錄當前觸發的是哪種快捷鍵
    private var currentShortcutType: ShortcutType = .voiceInput
    private var didStartRecordingOnCurrentPress = false

    // 跨通道去重（QechoIME 原生通道与 NSEvent 全局监听可能对同一次物理按键各上报一次）
    private let duplicateEventWindow: TimeInterval = 0.06
    private var lastProcessedPressTimestamp: TimeInterval?
    private var lastProcessedReleaseTimestamp: TimeInterval?

    // 物理按键释放看门狗：仅在 isKeyPressed == true 时按 50ms 轮询，释放后立刻停表（闲置零 CPU）。
    // macOS 在切换焦点、安全输入、表情面板或蓝牙键盘丢事件时可能漏发 Fn/Control/keyUp 释放事件，
    // 看门狗在连续两次（~100ms）确认物理键已松开后立刻补发释放，彻底避免松手后继续录音。
    private let physicalReleasePollInterval: TimeInterval = 0.05
    private let requiredConsecutiveUpTicks = 2
    private var physicalReleaseWatchdogTimer: Timer?
    private var activePhysicalTarget: PhysicalKeyTarget?
    private var hasObservedPhysicalDown = false
    private var consecutivePhysicalUpTicks = 0

    // Control键相关状态
    private var lastControlKeyEventTime: Date?
    private var hasOtherKeyPressed = false // 标记是否按下了其他键

    // FN键相关状态
    private var fnKeySafetyTimer: Timer? // 安全定时器：防止释放检测失败导致录音无限继续
    private var lastFNKeyEventTime: Date?
    private var hasOtherKeyPressedWithFN = false // 标记FN键按下时是否按下了其他键
    private var isCtrlPressedWithFN = false // 标记FN键按下时是否同时按下了Ctrl键

    // FN键安全超时时间（秒）：兜底上限（看门狗失效时的最后防线）
    private let fnKeySafetyTimeout: TimeInterval = 300.0

    private init() {
        // 状态机回调统一走 fireXxxCallback；
        // 所有底层按键检测路径只调用 triggerStateMachine.handleRawPress/Release，
        // 由状态机决定是否触发录音 start/stop。
        triggerStateMachine.onPress = { [weak self] type, hasCtrl in
            self?.firePressCallback(type: type, hasCtrl: hasCtrl)
        }
        triggerStateMachine.onRelease = { [weak self] type, hasCtrl in
            self?.fireReleaseCallback(type: type, hasCtrl: hasCtrl)
        }
    }

    /// 触发原始 press（按 trigger 模式分流为录音 start 或 toggle 翻转）
    @discardableResult
    private func dispatchRawPress(type: ShortcutType, hasCtrl: Bool) -> HotkeyTriggerStateMachine.PressOutcome {
        triggerStateMachine.handleRawPress(type: type, hasCtrl: hasCtrl)
    }

    /// 触发原始 release（pushToTalk 直通，toggle 忽略，hybrid 看阈值）
    private func dispatchRawRelease(type: ShortcutType, hasCtrl: Bool) {
        triggerStateMachine.handleRawRelease(type: type, hasCtrl: hasCtrl)
    }

    /// 重置触发状态机（例如录音启动失败、麦克风被拒时，防止 toggle/hybrid 状态倒置）
    func resetTriggerState() {
        triggerStateMachine.reset()
        didStartRecordingOnCurrentPress = false
    }

    /// 实际 fire press 回调（按优先级选择最具体的可用 closure）
    private func firePressCallback(type: ShortcutType, hasCtrl: Bool) {
        if let callback = onShortcutPressedWithType {
            callback(type)
        } else if let callback = onShortcutPressedWithCtrl {
            callback(hasCtrl || type == .voiceInputWithAI)
        } else {
            onShortcutPressed?()
        }
    }

    /// 实际 fire release 回调
    private func fireReleaseCallback(type: ShortcutType, hasCtrl: Bool) {
        if let callback = onShortcutReleasedWithType {
            callback(type)
        } else if let callback = onShortcutReleasedWithCtrl {
            callback(hasCtrl || type == .voiceInputWithAI)
        } else {
            onShortcutReleased?()
        }
    }

    /// 判断当前是否允许响应一次新的快捷键按下
    private func canAcceptNewPress() -> Bool {
        // 已锁存的录音（toggle / hybrid 短按）永远允许再按一次结束，防止切输入法后关不掉
        if triggerStateMachine.isLatchedOrActive {
            return true
        }
        return shouldAcceptNewShortcutPress?() ?? true
    }

    private func isDuplicatePress(timestamp: TimeInterval) -> Bool {
        guard timestamp > 0, let last = lastProcessedPressTimestamp else { return false }
        return abs(timestamp - last) < duplicateEventWindow
    }

    private func isDuplicateRelease(timestamp: TimeInterval) -> Bool {
        guard timestamp > 0, let last = lastProcessedReleaseTimestamp else { return false }
        return abs(timestamp - last) < duplicateEventWindow
    }

    // MARK: - 外部 IME 原生通道入口（QechoIME 无需辅助功能权限即可转发 Fn / 快捷键）

    func handleExternalIMEEvent(
        kind: VoiceHotkeyEventKind,
        shortcutKind: VoiceHotkeyShortcutKind,
        hasCtrl: Bool,
        timestamp: TimeInterval
    ) {
        let mappedType: ShortcutType = (shortcutKind == .voiceInputWithAI) ? .voiceInputWithAI : .voiceInput

        switch kind {
        case .press:
            guard !isKeyPressed else {
                // 按住 Fn 期间按下 Ctrl：升级为 AI 校正模式
                if hasCtrl && currentShortcutType == .voiceInput {
                    currentShortcutType = .voiceInputWithAI
                    isCtrlPressedWithFN = true
                }
                return
            }
            guard !isDuplicatePress(timestamp: timestamp) else { return }

            if timestamp > 0 { lastProcessedPressTimestamp = timestamp }
            isKeyPressed = true
            hasOtherKeyPressedWithFN = false
            hasOtherKeyPressed = false
            currentShortcutType = mappedType
            isCtrlPressedWithFN = hasCtrl
            lastFNKeyEventTime = Date()

            let physicalTarget = resolvedPhysicalTargetForCurrentConfig(isAIMode: mappedType == .voiceInputWithAI)
            let assumesPhysicalDown = (physicalTarget == .fn || physicalTarget == .control)
            startPhysicalReleaseWatchdog(target: physicalTarget, initialObservedDown: assumesPhysicalDown)
            if physicalTarget == .fn {
                startFNSafetyTimer()
            }

            print("✅ [GlobalShortcutMonitor] 收到 QechoIME 原生热键按下（類型: \(mappedType)），触发录音")
            let outcome = dispatchRawPress(type: mappedType, hasCtrl: hasCtrl)
            didStartRecordingOnCurrentPress = (outcome == .started)

        case .release:
            guard isKeyPressed else { return }
            guard !isDuplicateRelease(timestamp: timestamp) else { return }
            if timestamp > 0 { lastProcessedReleaseTimestamp = timestamp }
            completeCurrentKeyRelease(reason: "QechoIME 原生通道释放")

        case .cancel:
            guard isKeyPressed else { return }
            cancelActiveShortcutPress(reason: "QechoIME 检测到组合按键")
        }
    }

    private func resolvedPhysicalTargetForCurrentConfig(isAIMode: Bool) -> PhysicalKeyTarget {
        let code: UInt16
        if isAIMode, let sec = secondaryKeyCode {
            code = sec
        } else {
            code = targetKeyCode ?? 0x3F
        }
        switch code {
        case 0x3F: return .fn
        case 0xFFFF: return .control
        default: return .keyCode(code)
        }
    }

    /// 開始監聽快捷鍵（雙快捷鍵版本）
    /// - Parameters:
    ///   - keyCode: 主快捷鍵鍵碼（純語音輸入）
    ///   - modifiers: 主快捷鍵修飾鍵
    ///   - secondaryKeyCode: 次快捷鍵鍵碼（語音輸入+AI校正），nil 表示不啟用
    ///   - secondaryModifiers: 次快捷鍵修飾鍵
    func startMonitoring(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        secondaryKeyCode: UInt16? = nil,
        secondaryModifiers: NSEvent.ModifierFlags? = nil
    ) {
        print("🔧 [GlobalShortcutMonitor] 開始監聽快捷鍵:")
        print("  - 主快捷鍵: keyCode=\(keyCode), modifiers=\(modifiers.rawValue)")
        if let secKey = secondaryKeyCode, let secMod = secondaryModifiers {
            print("  - AI校正快捷鍵: keyCode=\(secKey), modifiers=\(secMod.rawValue)")
        }

        stopMonitoring()

        targetKeyCode = keyCode
        targetModifiers = modifiers
        self.secondaryKeyCode = secondaryKeyCode
        self.secondaryModifiers = secondaryModifiers

        // 检查辅助功能权限
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false]
        let isTrusted = AXIsProcessTrustedWithOptions(options as CFDictionary)
        print("🔧 [GlobalShortcutMonitor] 辅助功能权限状态: \(isTrusted ? "已授权" : "未授权")")

        if !isTrusted {
            print("⚠️ [GlobalShortcutMonitor] 警告：未获得辅助功能权限，全局快捷键监听可能无法工作（轻语输入法内仍可通过原生通道触发）")
        }

        // 使用 NSEvent 全局监听（捕获其他应用的按键事件）
        // 注意：需要辅助功能权限才能监听全局事件
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self = self else { return }
            self.handleEvent(event)
        }

        // 同时添加本地监听器（捕获本应用窗口内的按键事件）
        // 本地监听器不需要辅助功能权限，但只能捕获窗口内的按键
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self = self else { return event }

            // 先处理事件
            self.handleEvent(event)

            // 如果匹配快捷键，消费事件（不传递给其他处理者）
            // 否则返回事件，让系统正常处理
            if self.shouldConsumeEvent(event) {
                return nil
            }

            return event
        }

        if globalEventMonitor != nil || localEventMonitor != nil {
            print("✅ [GlobalShortcutMonitor] 快捷键监听已启动（全局: \(globalEventMonitor != nil), 本地: \(localEventMonitor != nil)）")
        } else {
            print("❌ [GlobalShortcutMonitor] 快捷键监听启动失败（可能需要辅助功能权限）")
        }
    }

    /// 停止监听
    func stopMonitoring() {
        print("🔧 [GlobalShortcutMonitor] 停止监听快捷键")

        if let monitor = globalEventMonitor {
            NSEvent.removeMonitor(monitor)
            globalEventMonitor = nil
            print("✅ [GlobalShortcutMonitor] 已移除全局事件监听器")
        }

        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
            print("✅ [GlobalShortcutMonitor] 已移除本地事件监听器")
        }

        if globalEventMonitor == nil && localEventMonitor == nil {
            print("ℹ️ [GlobalShortcutMonitor] 没有活动的监听器需要停止")
        }

        targetKeyCode = nil
        targetModifiers = nil
        secondaryKeyCode = nil
        secondaryModifiers = nil
        isKeyPressed = false
        currentShortcutType = .voiceInput
        didStartRecordingOnCurrentPress = false
        lastProcessedPressTimestamp = nil
        lastProcessedReleaseTimestamp = nil
        stopPhysicalReleaseWatchdog()
        lastControlKeyEventTime = nil
        hasOtherKeyPressed = false
        fnKeySafetyTimer?.invalidate()
        fnKeySafetyTimer = nil
        lastFNKeyEventTime = nil
        hasOtherKeyPressedWithFN = false
        isCtrlPressedWithFN = false
        triggerStateMachine.reset()
    }

    // MARK: - 物理按键状态看门狗

    private static func defaultPhysicalKeyProbe(_ target: PhysicalKeyTarget) -> Bool {
        switch target {
        case .fn:
            let cgFlags = CGEventSource.flagsState(.combinedSessionState)
            return cgFlags.contains(.maskSecondaryFn) || NSEvent.modifierFlags.contains(.function)
        case .control:
            let cgFlags = CGEventSource.flagsState(.combinedSessionState)
            return cgFlags.contains(.maskControl) || NSEvent.modifierFlags.contains(.control)
        case .keyCode(let code):
            return CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(code))
        }
    }

    private func isPhysicalKeyDown(_ target: PhysicalKeyTarget) -> Bool {
        if let probe = physicalKeyPressedProbe {
            return probe(target)
        }
        return Self.defaultPhysicalKeyProbe(target)
    }

    private func startPhysicalReleaseWatchdog(target: PhysicalKeyTarget, initialObservedDown: Bool) {
        stopPhysicalReleaseWatchdog()
        activePhysicalTarget = target
        hasObservedPhysicalDown = initialObservedDown || isPhysicalKeyDown(target)
        consecutivePhysicalUpTicks = 0

        let timer = Timer(timeInterval: physicalReleasePollInterval, repeats: true) { [weak self] _ in
            self?.pollPhysicalReleaseState()
        }
        RunLoop.main.add(timer, forMode: .common)
        physicalReleaseWatchdogTimer = timer
    }

    private func stopPhysicalReleaseWatchdog() {
        physicalReleaseWatchdogTimer?.invalidate()
        physicalReleaseWatchdogTimer = nil
        activePhysicalTarget = nil
        hasObservedPhysicalDown = false
        consecutivePhysicalUpTicks = 0
    }

    private func pollPhysicalReleaseState() {
        guard isKeyPressed, let target = activePhysicalTarget else {
            stopPhysicalReleaseWatchdog()
            return
        }

        if isPhysicalKeyDown(target) {
            hasObservedPhysicalDown = true
            consecutivePhysicalUpTicks = 0
            return
        }

        guard hasObservedPhysicalDown else { return }

        consecutivePhysicalUpTicks += 1
        if consecutivePhysicalUpTicks >= requiredConsecutiveUpTicks {
            print("🛟 [GlobalShortcutMonitor] 物理按键看门狗检测到按键已松开（\(target)），补发释放")
            completeCurrentKeyRelease(reason: "物理状态看门狗兜底释放")
        }
    }

    private func startFNSafetyTimer() {
        fnKeySafetyTimer?.invalidate()
        let timer = Timer(timeInterval: fnKeySafetyTimeout, repeats: false) { [weak self] _ in
            guard let self = self, self.isKeyPressed else { return }
            print("⏰ [GlobalShortcutMonitor] FN键安全超时（\(self.fnKeySafetyTimeout)秒），自动触发释放")
            self.completeCurrentKeyRelease(reason: "安全超时自动释放")
        }
        RunLoop.main.add(timer, forMode: .common)
        fnKeySafetyTimer = timer
    }

    /// 统一完成当前按键释放（清理定时器、更新状态、未取消时分派 release）
    private func completeCurrentKeyRelease(reason: String) {
        stopPhysicalReleaseWatchdog()
        fnKeySafetyTimer?.invalidate()
        fnKeySafetyTimer = nil

        let wasCancelledByOtherKey = hasOtherKeyPressedWithFN || hasOtherKeyPressed
        let shortcutType = currentShortcutType

        isKeyPressed = false
        hasOtherKeyPressedWithFN = false
        hasOtherKeyPressed = false
        lastFNKeyEventTime = nil
        lastControlKeyEventTime = nil
        isCtrlPressedWithFN = false
        currentShortcutType = .voiceInput
        didStartRecordingOnCurrentPress = false

        if !wasCancelledByOtherKey {
            print("✅ [GlobalShortcutMonitor] 快捷键释放（\(reason)，類型: \(shortcutType)），分派至触发状态机")
            let hasCtrl = (shortcutType == .voiceInputWithAI)
            dispatchRawRelease(type: shortcutType, hasCtrl: hasCtrl)
        } else {
            print("ℹ️ [GlobalShortcutMonitor] 快捷键释放（\(reason)），此前已作为组合键取消，忽略释放")
        }
    }

    /// 按住修饰快捷键（Fn / Control）期间又按了其他键：立刻取消已启动的录音，避免漏掉松手导致持续录制
    private func cancelActiveShortcutPress(reason: String) {
        guard isKeyPressed else { return }
        if !hasOtherKeyPressedWithFN && !hasOtherKeyPressed {
            print("⚠️ [GlobalShortcutMonitor] \(reason)，取消当前语音录制")
        }
        hasOtherKeyPressedWithFN = true
        hasOtherKeyPressed = true
        fnKeySafetyTimer?.invalidate()
        fnKeySafetyTimer = nil

        if didStartRecordingOnCurrentPress {
            didStartRecordingOnCurrentPress = false
            triggerStateMachine.cancelActiveStart()
            onShortcutCancelled?()
        }
    }

    /// 判断是否应该消费事件（阻止事件传递给其他处理者）
    /// 注意：我们只在按下时消费事件，释放时不消费，这样不会影响其他功能
    private func shouldConsumeEvent(_ event: NSEvent) -> Bool {
        guard let targetKeyCode = targetKeyCode,
              let targetModifiers = targetModifiers else {
            return false
        }

        // 未启用全局监听且不在轻语输入法下时，不吞掉用户的按键事件
        guard isKeyPressed || canAcceptNewPress() else {
            return false
        }

        let eventModifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let targetModifiersFiltered = targetModifiers.intersection([.command, .shift, .option, .control])

        // 特殊处理FN键
        if targetKeyCode == 0x3F {
            let hasFunctionFlag = event.modifierFlags.contains(.function)
            let isFNKey = event.keyCode == 0x3F && hasFunctionFlag

            // 只在按下时消费，释放时不消费
            if event.type == .flagsChanged && hasFunctionFlag && !isKeyPressed && eventModifiers == targetModifiersFiltered {
                return true // 消费FN键的按下事件
            }
            if event.type == .keyDown && isFNKey && eventModifiers == targetModifiersFiltered {
                return true // 消费FN键的keyDown事件
            }
            return false
        }

        // 特殊处理Control键
        if targetKeyCode == 0xFFFF {
            // 只在按下时消费，释放时不消费
            if event.type == .flagsChanged && event.modifierFlags.contains(.control) && !isKeyPressed {
                return true // 消费Control键的按下事件
            }
            return false
        }

        // 处理普通按键
        // 只在按下时消费，释放时不消费
        if event.type == .keyDown {
            if event.keyCode == targetKeyCode && eventModifiers == targetModifiersFiltered {
                return true // 消费匹配的按键按下事件
            }
        }

        return false
    }

    private func handleEvent(_ event: NSEvent) {
        guard let targetKeyCode = targetKeyCode,
              let targetModifiers = targetModifiers else {
            return
        }

        // 检查按键是否匹配
        let eventModifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let targetModifiersFiltered = targetModifiers.intersection([.command, .shift, .option, .control])

        // 特殊处理FN键（keyCode = 0x3F）
        if targetKeyCode == 0x3F {
            handleFNKeyEvent(event, targetModifiers: targetModifiersFiltered)
            return
        }

        // 主快捷鍵不是 FN、但次快捷鍵（AI 校正）是 FN 時，FN 自身的事件同樣需要走 FN 分支，
        // 否則 FN+Control 永遠不會被識別。只認 keyCode 0x3F，避免方向鍵等自帶 .function
        // 標誌的普通按鍵被錯誤吞掉。
        if secondaryKeyCode == 0x3F && (event.keyCode == 0x3F || (isKeyPressed && activePhysicalTarget == .fn)) {
            handleFNKeyEvent(event, targetModifiers: targetModifiersFiltered)
            return
        }

        // 特殊处理单独的Control键（左Control键码：0x3B，右Control键码：0x3E）
        // 注意：这里我们使用特殊的keyCode 0xFFFF 来表示"单独的Control键"
        if targetKeyCode == 0xFFFF {
            handleControlKeyEvent(event, targetModifiers: targetModifiersFiltered)
            return
        }

        // 处理普通按键事件
        if event.type == .keyDown {
            let eventModifiersWithoutCtrl = eventModifiers.intersection([.command, .shift, .option])
            let targetModifiersWithoutCtrl = targetModifiersFiltered.intersection([.command, .shift, .option])

            if event.keyCode == targetKeyCode && eventModifiersWithoutCtrl == targetModifiersWithoutCtrl && !isKeyPressed {
                guard canAcceptNewPress() else { return }
                guard !isDuplicatePress(timestamp: event.timestamp) else { return }

                let hasCtrl = event.modifierFlags.contains(.control)
                print("✅ [GlobalShortcutMonitor] 快捷键按下匹配！分派至触发状态机（mode=\(triggerStateMachine.mode), Ctrl: \(hasCtrl)）")
                if event.timestamp > 0 { lastProcessedPressTimestamp = event.timestamp }
                isKeyPressed = true
                let detectedType: ShortcutType = hasCtrl ? .voiceInputWithAI : .voiceInput
                currentShortcutType = detectedType
                startPhysicalReleaseWatchdog(target: .keyCode(targetKeyCode), initialObservedDown: false)
                let outcome = dispatchRawPress(type: detectedType, hasCtrl: hasCtrl)
                didStartRecordingOnCurrentPress = (outcome == .started)
            }
        } else if event.type == .keyUp {
            if event.keyCode == targetKeyCode && isKeyPressed {
                guard !isDuplicateRelease(timestamp: event.timestamp) else { return }
                if event.timestamp > 0 { lastProcessedReleaseTimestamp = event.timestamp }
                completeCurrentKeyRelease(reason: "普通按键 keyUp")
            }
        }
    }

    /// 处理FN键事件（FN键通过flagsChanged事件触发）
    /// 支持區分 FN（純語音輸入）和 FN+Control（語音輸入+AI校正）
    private func handleFNKeyEvent(_ event: NSEvent, targetModifiers: NSEvent.ModifierFlags) {
        let monitoredModifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let eventModifiers = event.modifierFlags.intersection(monitoredModifiers)
        let hasFunctionFlag = event.modifierFlags.contains(.function)

        let isFNKeyByCode = event.keyCode == 0x3F
        let isFNFlagsKeyCode = event.keyCode == 0x3F || event.keyCode == 0
        let isFNKey = isFNKeyByCode && hasFunctionFlag

        // 主快捷鍵本身是否為 FN。若不是（例如主快捷鍵是 ⌥V、次快捷鍵才是 FN+Control），
        // 則單按 FN 不得觸發純語音輸入，只有 FN+Control 才算命中次快捷鍵。
        let primaryIsFN = targetKeyCode == 0x3F

        switch event.type {
        case .flagsChanged:
            // 如果之前按下FN，但现在function标志消失，立刻认为是释放（不受作用域限制）
            if isKeyPressed && !hasFunctionFlag {
                guard !isDuplicateRelease(timestamp: event.timestamp) else { return }
                if event.timestamp > 0 { lastProcessedReleaseTimestamp = event.timestamp }
                print("🔑 [GlobalShortcutMonitor] FN键function标志消失，触发释放")
                completeCurrentKeyRelease(reason: "FN flagsChanged 释放")
                return
            }

            // 只有当function标志位存在时才处理
            guard hasFunctionFlag else {
                return
            }

            let hasCtrl = eventModifiers.contains(.control)
            isCtrlPressedWithFN = hasCtrl

            // 判斷觸發的是哪種快捷鍵
            let detectedType: ShortcutType
            if hasCtrl && eventModifiers == .control && secondaryKeyCode == 0x3F && secondaryModifiers?.contains(.control) == true {
                // FN+Control → 語音輸入+AI校正
                detectedType = .voiceInputWithAI
            } else if !hasCtrl && primaryIsFN && targetModifiers.isEmpty && eventModifiers.isEmpty {
                // 純 FN → 純語音輸入（排除 Fn+Shift / Fn+Cmd / Fn+Option 误触）
                detectedType = .voiceInput
            } else if primaryIsFN && eventModifiers == targetModifiers {
                // 其他情況：檢查是否匹配主快捷鍵
                detectedType = .voiceInput
            } else if hasCtrl && eventModifiers == .control && primaryIsFN {
                // 有 Ctrl 但沒有配置次快捷鍵，仍視為語音輸入+AI（向後兼容）
                detectedType = .voiceInputWithAI
            } else {
                return
            }

            if !isKeyPressed {
                // 避免方向键/功能键自带的 .function 标志在其他修饰键变化时误触发
                guard isFNFlagsKeyCode else { return }
                guard canAcceptNewPress() else { return }
                guard !isDuplicatePress(timestamp: event.timestamp) else { return }

                print("✅ [GlobalShortcutMonitor] FN鍵按下檢測到（類型: \(detectedType)），立即觸發錄音")
                if event.timestamp > 0 { lastProcessedPressTimestamp = event.timestamp }
                isKeyPressed = true
                hasOtherKeyPressedWithFN = false
                hasOtherKeyPressed = false
                currentShortcutType = detectedType
                lastFNKeyEventTime = Date()

                startPhysicalReleaseWatchdog(target: .fn, initialObservedDown: true)
                startFNSafetyTimer()

                let outcome = dispatchRawPress(type: detectedType, hasCtrl: hasCtrl)
                didStartRecordingOnCurrentPress = (outcome == .started)
            } else {
                isCtrlPressedWithFN = hasCtrl
                if hasCtrl && currentShortcutType == .voiceInput {
                    currentShortcutType = .voiceInputWithAI
                    print("🔄 [GlobalShortcutMonitor] 檢測到 Ctrl 鍵按下，切換為語音輸入+AI校正模式")
                }
                lastFNKeyEventTime = Date()
            }

        case .keyDown:
            // 如果FN键按下后，又按了其他键，立刻取消本次录音
            if isKeyPressed && !isFNKey {
                cancelActiveShortcutPress(reason: "FN键按下时检测到其他键按下（keyCode=\(event.keyCode)）")
                return
            }

            guard isFNKey else { return }
            if primaryIsFN && eventModifiers == targetModifiers && !isKeyPressed {
                guard canAcceptNewPress() else { return }
                guard !isDuplicatePress(timestamp: event.timestamp) else { return }

                print("✅ [GlobalShortcutMonitor] FN键按下匹配（keyDown）！立即触发 onShortcutPressed")
                if event.timestamp > 0 { lastProcessedPressTimestamp = event.timestamp }
                isKeyPressed = true
                hasOtherKeyPressedWithFN = false
                hasOtherKeyPressed = false
                currentShortcutType = .voiceInput
                lastFNKeyEventTime = Date()

                startPhysicalReleaseWatchdog(target: .fn, initialObservedDown: false)
                startFNSafetyTimer()

                let outcome = dispatchRawPress(type: .voiceInput, hasCtrl: false)
                didStartRecordingOnCurrentPress = (outcome == .started)
            }

        case .keyUp:
            let isFNKeyByCodeOnly = event.keyCode == 0x3F
            let shouldTriggerRelease = (isFNKey && isKeyPressed) || (isFNKeyByCodeOnly && isKeyPressed && !hasFunctionFlag)

            if shouldTriggerRelease {
                guard !isDuplicateRelease(timestamp: event.timestamp) else { return }
                if event.timestamp > 0 { lastProcessedReleaseTimestamp = event.timestamp }
                completeCurrentKeyRelease(reason: "FN keyUp 释放")
            }

        default:
            break
        }
    }

    /// 处理单独的Control键事件
    private func handleControlKeyEvent(_ event: NSEvent, targetModifiers: NSEvent.ModifierFlags) {
        let eventModifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])

        if event.type == .flagsChanged {
            let hasControl = event.modifierFlags.contains(.control)

            if hasControl && eventModifiers == .control {
                if !isKeyPressed {
                    guard canAcceptNewPress() else { return }
                    guard !isDuplicatePress(timestamp: event.timestamp) else { return }

                    print("✅ [GlobalShortcutMonitor] Control键按下（单独），立即触发录音")
                    if event.timestamp > 0 { lastProcessedPressTimestamp = event.timestamp }
                    isKeyPressed = true
                    hasOtherKeyPressed = false
                    hasOtherKeyPressedWithFN = false
                    currentShortcutType = .voiceInput
                    lastControlKeyEventTime = Date()

                    startPhysicalReleaseWatchdog(target: .control, initialObservedDown: true)

                    let outcome = dispatchRawPress(type: .voiceInput, hasCtrl: false)
                    didStartRecordingOnCurrentPress = (outcome == .started)
                } else {
                    lastControlKeyEventTime = Date()
                }
            } else if !hasControl && isKeyPressed {
                guard !isDuplicateRelease(timestamp: event.timestamp) else { return }
                if event.timestamp > 0 { lastProcessedReleaseTimestamp = event.timestamp }
                completeCurrentKeyRelease(reason: "Control flagsChanged 释放")
            }
        } else if event.type == .keyDown {
            if isKeyPressed && event.keyCode != 0x3B && event.keyCode != 0x3E {
                cancelActiveShortcutPress(reason: "Control键按下时检测到其他键按下（keyCode=\(event.keyCode)）")
            }
        }
    }

    // MARK: - 测试钩子（仅供单测使用）

    func _testConfigure(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        secondaryKeyCode: UInt16? = 0x3F,
        secondaryModifiers: NSEvent.ModifierFlags? = .control
    ) {
        stopMonitoring()
        self.targetKeyCode = keyCode
        self.targetModifiers = modifiers
        self.secondaryKeyCode = secondaryKeyCode
        self.secondaryModifiers = secondaryModifiers
    }

    func _testPollPhysicalReleaseOnce() {
        pollPhysicalReleaseState()
    }

    func _testInjectEvent(_ event: NSEvent) {
        handleEvent(event)
    }

    var _testIsKeyPressed: Bool { isKeyPressed }
}
