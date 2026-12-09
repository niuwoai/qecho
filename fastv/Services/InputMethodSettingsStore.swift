//
//  InputMethodSettingsStore.swift
//  fastv
//
//  主 App 侧的 IME 设置管理：读写 IME 用户目录的设置文件与 Rime custom 补丁，
//  变更后经 CFMessagePort 通知输入法进程即时生效（未运行则下次拉起时生效）。
//

import Combine
import Foundation

@MainActor
final class InputMethodSettingsStore: ObservableObject {
    static let shared = InputMethodSettingsStore()

    @Published private(set) var settings: IMESettings

    private init() {
        settings = IMESettings.load()
    }

    /// 设置页出现时刷新（输入法菜单可能改过方案）
    func reload() {
        settings = IMESettings.load()
    }

    func setCandidateUsageRecording(_ enabled: Bool) {
        update { $0.recordCandidateUsage = enabled }
    }

    func setSchema(_ schema: IMESchema) {
        update { $0.schemaId = schema.rawValue }
    }

    func setUserDictEnabled(_ enabled: Bool) {
        update { $0.enableUserDict = enabled }
    }

    /// 候选窗外观整体更新（设置面板绑定用）
    func setAppearance(_ appearance: CandidateAppearance) {
        update { $0.candidateAppearance = appearance }
    }

    /// 恢复候选窗外观默认值
    func resetAppearance() {
        setAppearance(.default)
    }

    /// 每页候选个数（5~9）
    func setPageSize(_ size: Int) {
        update {
            $0.candidatePageSize = min(max(size, IMESettings.pageSizeRange.lowerBound),
                                        IMESettings.pageSizeRange.upperBound)
        }
    }

    /// 是否允许在非轻语输入法状态下全局监听语音快捷键
    func setGlobalVoiceHotkeyEnabled(_ enabled: Bool) {
        update { $0.enableGlobalVoiceHotkey = enabled }
        NotificationCenter.default.post(name: .globalVoiceHotkeyPreferenceChanged, object: enabled)
    }

    /// 把主 App 的语音快捷键配置同步到 IME 设置文件，让 QechoIME 原生通道识别自定义快捷键
    func syncVoiceShortcuts(
        primaryKeyCode: UInt16,
        primaryModifiersRawValue: UInt,
        aiKeyCode: UInt16,
        aiModifiersRawValue: UInt
    ) {
        let primary = VoiceShortcutBinding(
            keyCode: primaryKeyCode,
            modifiersRawValue: primaryModifiersRawValue & VoiceShortcutBinding.standardModifierMask
        )
        let ai = VoiceShortcutBinding(
            keyCode: aiKeyCode,
            modifiersRawValue: aiModifiersRawValue & VoiceShortcutBinding.standardModifierMask
        )
        update {
            $0.primaryVoiceShortcut = primary
            $0.aiVoiceShortcut = ai
        }
    }

    /// 以磁盘最新设置为基线，只改调用方拥有的字段，避免覆盖输入法菜单刚写入的方案等。
    private func update(_ mutate: (inout IMESettings) -> Void) {
        var baseline = IMESettings.load()
        var updated = baseline
        mutate(&updated)
        persist(updated, baseline: baseline)
    }

    private func persist(_ updated: IMESettings, baseline: IMESettings) {
        guard updated != baseline else { settings = updated; return }
        // 词频开关或候选个数变化都要重写 custom 补丁并触发 Rime 重部署（外观/方案变更不涉及）
        let patchChanged = updated.enableUserDict != baseline.enableUserDict
            || updated.pageSize != baseline.pageSize
        do {
            // 先写补丁再写设置文件：IME 收到通知重启部署时补丁必须已就位
            if patchChanged {
                try writeCustomPatches(enableUserDict: updated.enableUserDict, pageSize: updated.pageSize)
            }
            try updated.write()
        } catch {
            print("⚠️ [InputMethodSettings] 设置写入失败: \(error.localizedDescription)")
            return
        }
        settings = updated
        InputMethodBridgeService.shared.notifySettingsChanged()
    }

    private func writeCustomPatches(enableUserDict: Bool, pageSize: Int) throws {
        let directory = InputMethodBridgeContract.imeUserDataDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (fileName, content) in RimePatchGenerator.userCustomFiles(
            enableUserDict: enableUserDict, pageSize: pageSize
        ) {
            try content.write(
                to: directory.appendingPathComponent(fileName),
                atomically: true,
                encoding: .utf8
            )
        }
    }
}
