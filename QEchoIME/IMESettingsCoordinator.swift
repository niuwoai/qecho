//
//  IMESettingsCoordinator.swift
//  QechoIME
//
//  IME 侧设置协调：读取 IME 用户目录的设置文件并应用到 RimeEngine。
//  设置文件由主 App（设置页）写入并经 CFMessagePort 通知；
//  输入法菜单切方案时本进程也会回写，保持两侧一致。
//  所有调用都在主 RunLoop。
//

import Foundation

final class IMESettingsCoordinator {
    static let shared = IMESettingsCoordinator()

    /// 最近一次已应用到引擎的设置；nil 表示进程尚未应用过
    private var applied: IMESettings?

    /// 候选窗渲染用的当前外观（缺失回落默认并钳制）；随设置变更即时刷新
    private(set) var currentAppearance: CandidateAppearance = .default
    /// 仅控制 Rime 用户词典是否参与动态排序；独立采用率学习始终记录。
    private(set) var currentUserDictEnabled = IMESettings.default.enableUserDict

    private(set) var recordsCandidateUsage = true
    /// 是否全局监听语音快捷键（非轻语输入法状态下也响应）
    private(set) var currentGlobalVoiceHotkeyEnabled = IMESettings.default.enablesGlobalVoiceHotkey
    /// 主语音快捷键与 AI 语音快捷键（供 IMKit 原生通道识别并转发给主 App）
    private(set) var currentPrimaryVoiceShortcut: VoiceShortcutBinding = .defaultPrimary
    private(set) var currentAIVoiceShortcut: VoiceShortcutBinding = .defaultAI

    private init() {}

    /// 幂等应用设置：焦点激活与「设置变更」消息都会调用，无变化时零成本返回
    func applyIfNeeded() {
        let settings = IMESettings.load()
        // 外观与语音快捷键不依赖 Rime 引擎，优先刷新，确保即使 Rime 尚未就绪也能识别 Fn
        recordsCandidateUsage = settings.recordsCandidateUsage
        currentAppearance = settings.appearance
        currentUserDictEnabled = settings.enableUserDict
        currentGlobalVoiceHotkeyEnabled = settings.enablesGlobalVoiceHotkey
        currentPrimaryVoiceShortcut = settings.resolvedPrimaryVoiceShortcut
        currentAIVoiceShortcut = settings.resolvedAIVoiceShortcut

        let engine = RimeEngine.shared
        engine.startIfNeeded()
        guard engine.ready else { return }
        guard settings != applied else { return }

        // 词频开关 / 候选个数落在 *.custom.yaml（主 App 通知前已重写），需整体重启让 Rime 重部署
        if let applied, applied.enableUserDict != settings.enableUserDict
            || applied.pageSize != settings.pageSize {
            engine.restartForConfigChange()
        }
        if engine.currentSchemaId() != settings.schemaId {
            engine.selectSchema(settings.schemaId)
        }
        applied = settings
    }

    /// 输入法菜单里切了方案：应用并回写设置文件
    func schemaChangedFromMenu(_ schema: IMESchema) {
        RimeEngine.shared.selectSchema(schema.rawValue)
        var settings = IMESettings.load()
        settings.schemaId = schema.rawValue
        do {
            try settings.write()
        } catch {
            NSLog("QechoIME: 设置文件写入失败 \(error.localizedDescription)")
        }
        applied = settings
        currentUserDictEnabled = settings.enableUserDict
    }

    /// 输入法菜单里切换了「全局监听语音快捷键」：落盘并通知主 App 即时生效
    @discardableResult
    func toggleGlobalVoiceHotkeyFromMenu() -> Bool {
        var settings = IMESettings.load()
        let nextValue = !settings.enablesGlobalVoiceHotkey
        settings.enableGlobalVoiceHotkey = nextValue
        do {
            try settings.write()
        } catch {
            NSLog("QechoIME: 设置文件写入失败 \(error.localizedDescription)")
        }
        applied = settings
        currentGlobalVoiceHotkeyEnabled = nextValue
        if nextValue {
            // 开启全局监听时确保主 App 在运行，否则切到其他输入法后无人监听
            MainAppLauncher.shared.ensureMainAppRunning(bypassSuppression: true)
        }
        VoiceHotkeyBridgeClient.shared.notifySettingsUpdated()
        return nextValue
    }
}
