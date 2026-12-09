//
//  VoiceHotkeyReliabilityTests.swift
//  fastvTests
//
//  覆盖语音快捷键可靠性加固：
//  1. Fn 释放事件丢失时的物理状态看门狗兜底
//  2. 按住 Fn 途中按其他键（组合键误触）立即取消录音，不再卡在录制态
//  3. QechoIME 原生通道与全局监听的跨通道去重
//  4. 仅轻语输入法内触发 vs 全局监听的作用域策略（含已锁存录音的强制放行停录）
//  5. IMESettings / VoiceHotkeyEventPayload 编解码与向后兼容
//

import Testing
import Foundation
import AppKit
@testable import musetype

@Suite("语音快捷键可靠性与作用域策略", .serialized)
@MainActor
struct VoiceHotkeyReliabilityTests {

    private func resetMonitor() -> GlobalShortcutMonitor {
        let monitor = GlobalShortcutMonitor.shared
        monitor.stopMonitoring()
        monitor.onShortcutPressed = nil
        monitor.onShortcutReleased = nil
        monitor.onShortcutPressedWithCtrl = nil
        monitor.onShortcutReleasedWithCtrl = nil
        monitor.onShortcutPressedWithType = nil
        monitor.onShortcutReleasedWithType = nil
        monitor.onShortcutCancelled = nil
        monitor.shouldAcceptNewShortcutPress = nil
        monitor.physicalKeyPressedProbe = nil
        monitor.triggerMode = .pushToTalk
        return monitor
    }

    @Test("Fn 释放事件丢失时，物理看门狗连续两次确认松开后自动停止录制")
    func physicalWatchdogReleasesWhenFnEventDropped() {
        let monitor = resetMonitor()
        defer { _ = resetMonitor() }

        var isFnPhysicallyDown = true
        var pressedCount = 0
        var releasedCount = 0

        monitor._testConfigure(keyCode: 0x3F, modifiers: [], secondaryKeyCode: 0x3F, secondaryModifiers: .control)
        monitor.physicalKeyPressedProbe = { target in
            target == .fn ? isFnPhysicallyDown : false
        }
        monitor.onShortcutPressedWithType = { _ in pressedCount += 1 }
        monitor.onShortcutReleasedWithType = { _ in releasedCount += 1 }

        // 模拟按住 Fn（经 IME 原生通道到达）
        monitor.handleExternalIMEEvent(kind: .press, shortcutKind: .voiceInput, hasCtrl: false, timestamp: 100.0)
        #expect(pressedCount == 1)
        #expect(releasedCount == 0)
        #expect(monitor._testIsKeyPressed == true)

        // 物理键仍按住：轮询不应误放
        monitor._testPollPhysicalReleaseOnce()
        monitor._testPollPhysicalReleaseOnce()
        #expect(releasedCount == 0)
        #expect(monitor._testIsKeyPressed == true)

        // 用户已松开 Fn，但系统漏发释放事件
        isFnPhysicallyDown = false
        // 第 1 次 tick 消抖，不立刻释放
        monitor._testPollPhysicalReleaseOnce()
        #expect(releasedCount == 0)
        // 第 2 次连续 tick 确认物理键已松开 → 补发释放
        monitor._testPollPhysicalReleaseOnce()
        #expect(releasedCount == 1)
        #expect(monitor._testIsKeyPressed == false)
    }

    @Test("按住 Fn 期间按其他键变成组合键时，立刻取消已启动的录音，松开 Fn 不残留录制")
    func otherKeyDuringFnHoldCancelsRecordingImmediately() {
        let monitor = resetMonitor()
        defer { _ = resetMonitor() }

        var pressedCount = 0
        var releasedCount = 0
        var cancelledCount = 0

        monitor._testConfigure(keyCode: 0x3F, modifiers: [], secondaryKeyCode: 0x3F, secondaryModifiers: .control)
        monitor.physicalKeyPressedProbe = { _ in true }
        monitor.onShortcutPressedWithType = { _ in pressedCount += 1 }
        monitor.onShortcutReleasedWithType = { _ in releasedCount += 1 }
        monitor.onShortcutCancelled = { cancelledCount += 1 }

        monitor.handleExternalIMEEvent(kind: .press, shortcutKind: .voiceInput, hasCtrl: false, timestamp: 200.0)
        #expect(pressedCount == 1)
        #expect(cancelledCount == 0)

        // 途中按了其他键（如 Fn+Backspace）
        monitor.handleExternalIMEEvent(kind: .cancel, shortcutKind: .voiceInput, hasCtrl: false, timestamp: 200.03)
        #expect(cancelledCount == 1)

        // 随后松开 Fn：应干净复位，不再补发 release
        monitor.handleExternalIMEEvent(kind: .release, shortcutKind: .voiceInput, hasCtrl: false, timestamp: 200.12)
        #expect(releasedCount == 0)
        #expect(monitor._testIsKeyPressed == false)
    }

    @Test("QechoIME 原生通道与全局监听对同一次按键去重，只触发一次按下与释放")
    func deduplicatesSameTimestampAcrossChannels() {
        let monitor = resetMonitor()
        defer { _ = resetMonitor() }

        var pressedCount = 0
        var releasedCount = 0

        monitor._testConfigure(keyCode: 0x3F, modifiers: [], secondaryKeyCode: 0x3F, secondaryModifiers: .control)
        monitor.physicalKeyPressedProbe = { _ in true }
        monitor.onShortcutPressedWithType = { _ in pressedCount += 1 }
        monitor.onShortcutReleasedWithType = { _ in releasedCount += 1 }

        // 同一硬件按下事件先后经两路到达（时间戳相差 2ms）
        monitor.handleExternalIMEEvent(kind: .press, shortcutKind: .voiceInput, hasCtrl: false, timestamp: 300.000)
        monitor.handleExternalIMEEvent(kind: .press, shortcutKind: .voiceInput, hasCtrl: false, timestamp: 300.002)
        #expect(pressedCount == 1)

        // 同一硬件释放事件先后到达
        monitor.handleExternalIMEEvent(kind: .release, shortcutKind: .voiceInput, hasCtrl: false, timestamp: 300.500)
        monitor.handleExternalIMEEvent(kind: .release, shortcutKind: .voiceInput, hasCtrl: false, timestamp: 300.503)
        #expect(releasedCount == 1)
    }

    @Test("作用域策略：默认仅在轻语输入法下响应，开启全局监听后所有输入法均响应")
    func activationPolicyRespectsGlobalSettingAndIMEState() {
        // 轻语输入法已启用 + 未开全局监听：仅在轻语输入法选中时响应
        #expect(VoiceHotkeyActivationPolicy.shouldTriggerNewPress(
            globalHotkeyEnabled: false,
            isQechoInputSourceSelected: true,
            isIMEInstalledAndEnabled: true
        ) == true)
        #expect(VoiceHotkeyActivationPolicy.shouldTriggerNewPress(
            globalHotkeyEnabled: false,
            isQechoInputSourceSelected: false,
            isIMEInstalledAndEnabled: true
        ) == false)

        // 开启全局监听：切到其他输入法也响应
        #expect(VoiceHotkeyActivationPolicy.shouldTriggerNewPress(
            globalHotkeyEnabled: true,
            isQechoInputSourceSelected: false,
            isIMEInstalledAndEnabled: true
        ) == true)

        // 未安装/未启用轻语输入法的纯语音用户：保持可用
        #expect(VoiceHotkeyActivationPolicy.shouldTriggerNewPress(
            globalHotkeyEnabled: false,
            isQechoInputSourceSelected: false,
            isIMEInstalledAndEnabled: false
        ) == true)

        // 辅助功能权限告警策略：仅轻语输入法模式且已启用 IME 时不强制依赖辅助功能权限
        #expect(VoiceHotkeyActivationPolicy.requiresAccessibilityPermission(
            globalHotkeyEnabled: false,
            isIMEInstalledAndEnabled: true
        ) == false)
        #expect(VoiceHotkeyActivationPolicy.requiresAccessibilityPermission(
            globalHotkeyEnabled: true,
            isIMEInstalledAndEnabled: true
        ) == true)
        #expect(VoiceHotkeyActivationPolicy.requiresAccessibilityPermission(
            globalHotkeyEnabled: false,
            isIMEInstalledAndEnabled: false
        ) == true)
    }

    @Test("VoiceHotkeyEventPayload 编解码与版本校验")
    func voiceHotkeyPayloadRoundTrip() throws {
        let payload = VoiceHotkeyEventPayload(
            kind: .press,
            shortcutKind: .voiceInputWithAI,
            hasCtrl: true,
            timestamp: 12345.678
        )
        let data = try payload.encoded()
        let decoded = try VoiceHotkeyEventPayload.decode(data)
        #expect(decoded == payload)

        let futureJSON = """
        {"version":\(InputMethodBridgeContract.protocolVersion + 1),"kind":"press","shortcutKind":"voiceInput","hasCtrl":false,"timestamp":1.0}
        """
        #expect(throws: VoiceHotkeyEventPayload.PayloadError.unsupportedVersion(InputMethodBridgeContract.protocolVersion + 1)) {
            _ = try VoiceHotkeyEventPayload.decode(Data(futureJSON.utf8))
        }
    }

    @Test("IMESettings 向后兼容旧设置文件，并持久化全局监听开关与语音快捷键")
    func imeSettingsBackwardCompatibilityAndGlobalHotkeyRoundTrip() throws {
        // 旧版 JSON 缺少 enableGlobalVoiceHotkey / primaryVoiceShortcut / aiVoiceShortcut
        let legacyJSON = """
        {"version":1,"schemaId":"wubi_pinyin","enableUserDict":true}
        """
        let legacyDecoded = try JSONDecoder().decode(IMESettings.self, from: Data(legacyJSON.utf8))
        #expect(legacyDecoded.enablesGlobalVoiceHotkey == false)
        #expect(legacyDecoded.resolvedPrimaryVoiceShortcut == .defaultPrimary)
        #expect(legacyDecoded.resolvedAIVoiceShortcut == .defaultAI)

        var updated = IMESettings.default
        updated.enableGlobalVoiceHotkey = true
        updated.primaryVoiceShortcut = VoiceShortcutBinding(keyCode: 9, modifiersRawValue: 1 << 19)
        let encoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(IMESettings.self, from: encoded)
        #expect(roundTripped.enablesGlobalVoiceHotkey == true)
        #expect(roundTripped.resolvedPrimaryVoiceShortcut.keyCode == 9)
    }
}
