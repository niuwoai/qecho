//
//  fastvApp.swift
//  fastv
//
//  Created by rocky on 2025/11/19.
//

import SwiftUI
import AVFoundation
import Combine
import AppKit

// 自定义通知名称
extension Notification.Name {
    static let shortcutConfigDidChange = Notification.Name("shortcutConfigDidChange")
    /// 「在 Dock 中隐藏图标」偏好变化，object 为新的 Bool 值
    static let hideDockIconPreferenceChanged = Notification.Name("hideDockIconPreferenceChanged")
    /// 「热键触发模式」偏好变化，object 为新的 HotkeyTriggerMode 值
    static let hotkeyTriggerModePreferenceChanged = Notification.Name("hotkeyTriggerModePreferenceChanged")
    /// 「全局监听语音快捷键」偏好变化，object 为新的 Bool 值
    static let globalVoiceHotkeyPreferenceChanged = Notification.Name("globalVoiceHotkeyPreferenceChanged")
}

// 语音输入时长阈值（秒）
private enum VoiceInputDurationThreshold {
    /// 最短推荐录音时长，低于此时长提示用户「建议说长一点」
    static let minimumRecommended: TimeInterval = 0.5
    /// 智能分段：单段最短时长，低于此时长跳过转写
    static let minimumIncrementalSegment: TimeInterval = 0.75
    /// 智能分段：剩余段落最短时长（已有缓存时更严格）
    static let minimumRemainingWhenHasCache: TimeInterval = 0.8
}

private var voiceSessions: [UUID: VoiceInputSession] = [:]
private let captureCoordinator = VoiceInputSessionCoordinator(source: VoiceInputService.shared)

private let incrementalBatchMinSegments = 3  // 至少 3 段才觸發（2 段拼接效果提升有限）
private let incrementalBatchMinDuration: TimeInterval = 3.0     // 每批至少 3 秒，避免過短
private let incrementalBatchMaxDuration: TimeInterval = 6.0     // 每批最多 6 秒，避免過度合併導致效率下降
/// v2.0.0-rc5 关掉「二次拼接转写」：用户反馈识别慢，怀疑就是这条「为提准重跑 ASR」的路径在抢
/// CPU。AI 模式下分段 ASR 已经能给出可用文本，加上 AI Polish 文本层兜底，二次拼接的边际收益
/// 远小于它对感知速度的伤害。代码保留，方便后续 A/B 或回滚。
private let enableBatchRefinementTranscription = false

/// 智能分段：靜音觸發時提取當前段落、轉寫並緩存（串行執行，不插入，鬆鍵時一次性輸出）
/// 同時啟動二次拼接轉寫：多段音頻合併後再轉寫，準確率更高；鬆鍵時若已完成則替換零碎結果
@MainActor
private func performIncrementalSegmentTranscription(session: VoiceInputSession, snapshot: VoiceCaptureSnapshot) async {
    let evaluation = session.evaluation
    let waveformManager = VoiceInputSessionPresentation(capture: session.capture, coordinator: captureCoordinator)
    let language = session.language
    guard let recording = try? await VoiceInputService.recording(from: snapshot, timing: session.capture.timing) else { return }

    // 先併入上一輪結轉的過短音頻，再判斷時長
    let merged = mergeWithIncrementalCarryOver(recording, session: session)
    guard merged.durationSeconds >= VoiceInputDurationThreshold.minimumIncrementalSegment else {
        // 不丟棄：結轉到下一段一起轉寫，避免吞字
        session.carryOver = merged
        print("⚠️ [fastvApp] 智能分段：段落過短(\(String(format: "%.1f", merged.durationSeconds))s)，結轉至下一段")
        return
    }
    session.carryOver = nil

    // 檢測到停頓、開始轉寫時，立即切換為轉文字中的轉圈樣式
    waveformManager.setTranscribing()

    let transcribeStart = CFAbsoluteTimeGetCurrent()
    do {
        var text = try await SpeechTranscriber.transcribe(recording: merged, language: language, timing: session.capture.timing)
        evaluation?.record.rawText += text
        session.transcriptionSeconds += CFAbsoluteTimeGetCurrent() - transcribeStart
        // 只有识别成功才计入评估音频，失败结转后重试不会重复写音频、重复累计时长。
        evaluation?.append(merged)
        session.audioSeconds += merged.durationSeconds
        // AI 模式稍后对合并文本统一纠错一次；实时插入需要逐段纠错后立即上屏。
        if session.usesLiveInsertion && CommonMistakeManager.shared.enableAutoCorrection {
            text = TextCorrectionService.shared.correctText(text)
        }
        guard !text.isEmpty else { return }

        let segmentInfo = IncrementalSegmentInfo(audio: merged, transcript: text)
        session.segments.append(segmentInfo)
        print("✅ [fastvApp] 智能分段轉寫緩存: \(text.count)... (共\(session.segments.count)段)")

        if session.usesLiveInsertion {
            insertVoiceText(text, preferences: UserPreferences.shared, timing: session.capture.timing)
            session.insertedText += text
            print("[VoiceDelivery] event=segment_insert session_id=\(session.capture.id) chars=\(text.count) audio_ms=\(Int(merged.durationSeconds * 1000))")
        } else if enableBatchRefinementTranscription && session.segments.count >= incrementalBatchMinSegments {
            // 二次拼接轉寫：動態規劃分批，每批至少3段、至少2秒。
            // 實時插入模式不做二次替換，避免回改已插入內容時干擾用戶輸入。
            scheduleBatchRefinementTranscription(language: language, session: session)
        }
    } catch {
        evaluation?.record.status = "recognitionFailed"
        // 已提取的音频不能在失败时直接丢弃：结转到下一段或松键末段再识别
        session.carryOver = mergeWithIncrementalCarryOver(merged, session: session)
        print("❌ [fastvApp] 智能分段轉寫失敗，音频已结转到下一段: \(error)")
    }

    // 轉寫完成，恢復錄音狀態（用戶可繼續說話）
    waveformManager.setRecording()
}

/// 將結轉緩衝中的過短音頻拼到本段前面，返回合併後的錄音。
/// 採樣率/聲道不一致時（正常不會發生，錄音會話中格式固定）放棄結轉，只返回本段，避免拼出雜音。
private func mergeWithIncrementalCarryOver(_ recording: VoiceRecording, session: VoiceInputSession) -> VoiceRecording {
    guard let carry = session.carryOver, !carry.pcmData.isEmpty else {
        return recording
    }
    guard carry.sampleRate == recording.sampleRate,
          carry.channelCount == recording.channelCount else {
        print("⚠️ [fastvApp] 結轉音頻格式不一致，放棄結轉")
        session.carryOver = nil
        return recording
    }
    print("🔗 [fastvApp] 併入結轉音頻 \(String(format: "%.2f", carry.durationSeconds))s")
    return VoiceRecording(
        pcmData: carry.pcmData + recording.pcmData,
        sampleRate: recording.sampleRate,
        channelCount: recording.channelCount
    )
}

/// 動態規劃分批：每批至少 minSegments 段、至少 minDuration 秒、最多 maxDuration 秒
/// 例如 7 段可拆成 4+3 或 7（一整批），9 段可拆成 6+3 或 9，優先讓每批盡長但不超过最大時長
/// 避免過度合併（如先合併成10秒、後續再合併成16秒）導致轉寫效率大幅下降
private func partitionSegmentsForBatchRefinement(_ segments: [IncrementalSegmentInfo]) -> [Range<Int>] {
    let n = segments.count
    guard n >= incrementalBatchMinSegments else { return [] }
    var result: [Range<Int>] = []
    var start = 0
    while start < n {
        let remaining = n - start
        if remaining < incrementalBatchMinSegments {
            if !result.isEmpty {
                let last = result.removeLast()
                result.append(last.lowerBound..<n)
            } else {
                result.append(start..<n)
            }
            break
        }
        var bestEnd = start + incrementalBatchMinSegments
        var bestDuration = segments[start..<bestEnd].reduce(0.0) { $0 + $1.audio.durationSeconds }
        // 若不足最小時長，繼續加段（但不超过最大時長）
        while bestDuration < incrementalBatchMinDuration && bestEnd < n && bestDuration < incrementalBatchMaxDuration {
            bestEnd += 1
            bestDuration += segments[bestEnd - 1].audio.durationSeconds
        }
        let tailCount = n - bestEnd
        if tailCount > 0 && tailCount < incrementalBatchMinSegments {
            bestEnd = n
        } else if bestEnd < n {
            // 嘗試擴展當前批次，但同時滿足：最小時長、剩余可成批、不超过最大時長
            for end in (bestEnd + 1)...n {
                let duration = segments[start..<end].reduce(0.0) { $0 + $1.audio.durationSeconds }
                let tail = n - end
                // 超過最大時長時停止擴展
                if duration > incrementalBatchMaxDuration {
                    break
                }
                if duration >= incrementalBatchMinDuration && (tail == 0 || tail >= incrementalBatchMinSegments) {
                    bestEnd = end
                }
            }
        }
        result.append(start..<bestEnd)
        start = bestEnd
    }
    return result
}

/// 調度二次拼接轉寫：按動態規劃分批，並行轉寫各批
@MainActor
private func scheduleBatchRefinementTranscription(language: TranscriptLanguage, session: VoiceInputSession) {
    session.batchTasks.forEach { $0.cancel() }
    session.batchTasks = []
    let segments = session.segments
    let partition = partitionSegmentsForBatchRefinement(segments)
    guard !partition.isEmpty else { return }
    session.batchPartition = partition
    session.batchTexts = [String?](repeating: nil, count: partition.count)
    let partDesc = partition.map { "\($0.count)段" }.joined(separator: "+")
    print("📐 [fastvApp] 動態規劃分批: \(partDesc)")
    for (index, range) in partition.enumerated() {
        let batchSegments = Array(segments[range])
        let task = Task { @MainActor in
            let refined = await runBatchRefinementTranscription(segments: batchSegments, language: language, session: session)
            guard !Task.isCancelled, let r = refined else { return }
            if index < session.batchTexts.count {
                session.batchTexts[index] = r
                let duration = batchSegments.reduce(0.0) { $0 + $1.audio.durationSeconds }
                print("✅ [fastvApp] 批次\(index+1)/\(partition.count) 二次轉寫完成(\(range.count)段, \(String(format: "%.1f", duration))s)")
            }
        }
        session.batchTasks.append(task)
    }
}

/// 將多段音頻拼接後進行二次轉寫，長音頻準確率通常更高
@MainActor
private func runBatchRefinementTranscription(segments: [IncrementalSegmentInfo], language: TranscriptLanguage, session: VoiceInputSession) async -> String? {
    guard segments.count >= incrementalBatchMinSegments else { return nil }
    let combinedPCM = segments.map { $0.audio.pcmData }.reduce(Data(), +)
    guard !combinedPCM.isEmpty else { return nil }
    let first = segments[0].audio
    let combined = VoiceRecording(pcmData: combinedPCM, sampleRate: first.sampleRate, channelCount: first.channelCount)
    do {
        var text = try await SpeechTranscriber.transcribe(
            recording: combined,
            language: language, timing: session.capture.timing,
            cancellationCheck: { Task.isCancelled }
        )
        if CommonMistakeManager.shared.enableAutoCorrection {
            text = TextCorrectionService.shared.correctText(text)
        }
        guard !text.isEmpty else { return nil }
        print("✅ [fastvApp] 二次拼接轉寫完成(\(segments.count)段合併，\(text.count) 字)")
        return text
    } catch {
        print("⚠️ [fastvApp] 二次拼接轉寫失敗: \(error)")
        return nil
    }
}

private struct ContextualRewriteOutcome {
    let attempted: Bool
    let rewrittenText: String?
}

private func insertVoiceText(_ text: String, preferences: UserPreferences, timing: VoiceStageTiming?) {
    let start = VoiceStageTiming.now
    defer { if !text.isEmpty { timing?.inserted(since: start) } }
    // 选中轻语输入法时优先走系统输入法通道上屏（IMKTextInput.insertText），失败回退传统插入
    if InputMethodBridgeService.shared.isQechoInputSourceSelected,
       InputMethodBridgeService.shared.commitViaInputMethod(text) {
        print("✅ [fastvApp] 文本经输入法通道上屏")
        return
    }
    // 网页与 Electron 对连续的合成键盘事件兼容性不一致；长文本改用一次粘贴提交。
    let clipboardCompatibilityThreshold = 40
    if preferences.useDirectTextInsertion && text.count < clipboardCompatibilityThreshold {
        DirectTextInsertionService.shared.insertText(text)
    } else {
        if preferences.useDirectTextInsertion {
            print("📋 [fastvApp] 长文本改用一次粘贴提交（\(text.count) 字符），避免宿主丢弃连续按键")
        }
        TextInsertionService.shared.insertText(text)
    }
}

@MainActor
private func measureVoiceAI<T>(_ timing: VoiceStageTiming?, operation: () async throws -> T) async rethrows -> T {
    let start = VoiceStageTiming.now
    defer { timing?.elapsed(.ai, since: start) }
    return try await operation()
}

@MainActor
private func hasConfiguredAIService() -> Bool {
    VoiceAIConfiguration.resolve() != nil
}

/// AI 快捷键或始终 AI 模式下，识别“修改/润色/调整/删除/翻译”等语音指令（或当前存在选区）时，
/// 读取当前输入框（含网页输入框）的整段/选区内容交由 AI 调整，并回删替换为最终内容。
@MainActor
private func performContextualRewriteIfNeeded(
        spokenText: String,
        preferences: UserPreferences,
        waveformManager: VoiceInputSessionPresentation,
        configuration: VoiceAIConfiguration?, timing: VoiceStageTiming?
    ) async -> ContextualRewriteOutcome {
        let workflow = InputExperiencePreferences.shared
        guard workflow.developerAccess, workflow.aiTrigger != .off, preferences.enableAIContextualRewrite,
              case let .custom(configuration) = configuration else {
            return ContextualRewriteOutcome(attempted: false, rewrittenText: nil)
        }

        let contextService = ActiveTextInputContextService.shared
        guard let context = contextService.captureEditableContext(forSpokenInstruction: spokenText) else {
            return ContextualRewriteOutcome(attempted: false, rewrittenText: nil)
        }

        let shouldRewrite = context.isSelectedText || contextService.looksLikeRewriteInstruction(spokenText)
        guard shouldRewrite else {
            return ContextualRewriteOutcome(attempted: false, rewrittenText: nil)
        }

        print("✍️ [fastvApp] 触发 AI 上下文回改，目标片段长度: \(context.targetText.count)，范围: \(context.targetRange.location)+\(context.targetRange.length)，scope=\(context.scope)")
        waveformManager.setAICorrecting()
        let rewriteStartTime = Date()

        do {
            let rawResult = try await measureVoiceAI(timing) {
                try await OllamaService.shared.rewriteActiveInputFragment(
                originalFragment: context.targetText,
                spokenInstruction: spokenText,
                scope: context.scope,
                configuration: configuration
                )
            }
            let normalized = ActiveTextInputTextAnalyzer.normalizeRewriteResult(rawResult)
            let rewriteDuration = Date().timeIntervalSince(rewriteStartTime)
            let insertStart = VoiceStageTiming.now
            let success = contextService.replaceTarget(
                in: context,
                with: normalized.text,
                isDelete: normalized.isDelete
            )
            if success {
                timing?.inserted(since: insertStart)
                AIProcessingHistoryManager.shared.add(
                    originalText: context.targetText,
                    processedText: normalized.isDelete ? "" : normalized.text,
                    status: .succeeded,
                    kind: .rewrite,
                    serviceName: configuration.profile.name,
                    model: configuration.model,
                    durationSeconds: rewriteDuration,
                    instruction: spokenText
                )
                waveformManager.setAICorrected()
                print("✅ [fastvApp] AI 上下文回改完成，isDelete=\(normalized.isDelete)，结果长度: \(normalized.text.count)")
                return ContextualRewriteOutcome(attempted: true, rewrittenText: normalized.text)
            } else if !normalized.isDelete && contextService.selectTarget(in: context) {
                insertVoiceText(normalized.text, preferences: preferences, timing: timing)
                AIProcessingHistoryManager.shared.add(
                    originalText: context.targetText,
                    processedText: normalized.text,
                    status: .succeeded,
                    kind: .rewrite,
                    serviceName: configuration.profile.name,
                    model: configuration.model,
                    durationSeconds: rewriteDuration,
                    instruction: spokenText
                )
                waveformManager.setAICorrected()
                print("✅ [fastvApp] AI 上下文回改通过选区替换完成，结果长度: \(normalized.text.count)")
                return ContextualRewriteOutcome(attempted: true, rewrittenText: normalized.text)
            } else {
                AIProcessingHistoryManager.shared.add(
                    originalText: context.targetText,
                    processedText: normalized.isDelete ? "" : normalized.text,
                    status: .failed,
                    kind: .rewrite,
                    serviceName: configuration.profile.name,
                    model: configuration.model,
                    durationSeconds: rewriteDuration,
                    errorMessage: NSLocalizedString("experience.ai.activity.rewriteWritebackFailed", comment: ""),
                    instruction: spokenText
                )
                waveformManager.setAICorrectionFailed()
                print("⚠️ [fastvApp] AI 上下文回改失败：当前输入框不支持直接回写")
                return ContextualRewriteOutcome(attempted: false, rewrittenText: nil)
            }
        } catch {
            AIProcessingHistoryManager.shared.add(
                originalText: context.targetText,
                processedText: context.targetText,
                status: .failed,
                kind: .rewrite,
                serviceName: configuration.profile.name,
                model: configuration.model,
                durationSeconds: Date().timeIntervalSince(rewriteStartTime),
                errorMessage: error.localizedDescription,
                instruction: spokenText
            )
            waveformManager.setAICorrectionFailed()
            print("⚠️ [fastvApp] AI 上下文回改失败: \(error.localizedDescription)")
            return ContextualRewriteOutcome(attempted: false, rewrittenText: nil)
        }
    }

private struct ShortcutConfig: Equatable {
    var isEnabled: Bool
    var keyCode: UInt16
    var modifiers: NSEvent.ModifierFlags
    var secondaryKeyCode: UInt16
    var secondaryModifiers: NSEvent.ModifierFlags
}

private var lastShortcutConfig: ShortcutConfig?

/// 快捷键配置变更订阅。热键装配已脱离窗口生命周期，订阅随进程存活，不再挂在 SwiftUI @State 上。
private var shortcutConfigCancellables = Set<AnyCancellable>()

/// 语音输入是否已装配。装配点从主窗口 onAppear 移到 AppDelegate，这里保证幂等。
private var voiceInputDidSetup = false

/// 应用代理，用于监听应用退出事件
class AppDelegate: NSObject, NSApplicationDelegate {
    // 保存观察者引用，用于清理
    private var windowObserver: NSObjectProtocol?
    private var userDefaultsObserver: NSObjectProtocol?
    private var settingsShortcutObserver: Any?
    private var appIsActiveObserver: NSObjectProtocol?


    func applicationWillFinishLaunching(_ notification: Notification) {
        // 测试 runner 共宿主 app 时跳过所有副作用，避免 SwiftUI / 状态栏 / 麦克风
        // 弹窗在 bootstrap 阶段把 runner 拖崩。
        if isRunningUnderXCTest { return }
        // 一次性清除已保存的窗口状态，解决「侧边栏被持久化为折叠」导致看不到菜单的问题
        flushSavedSidebarStateIfNeeded()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if isRunningUnderXCTest {
            print("🧪 [AppDelegate] 检测到 XCTest host，跳过启动副作用（状态栏/快捷键/权限弹窗等）")
            return
        }
        // 应用启动完成后，初始化状态栏
        print("📱 [AppDelegate] 应用启动完成，初始化状态栏")
        StatusBarManager.shared.show()

        // Sparkle 重新启动、手动替换应用和输入法静默拉起都经过这里。
        #if !DEBUG
        InputMethodInstaller.shared.updateIfInstalled()
        #endif

        // 启动本地 MCP 桥接端口：供外部 `QEcho --mcp` stdio 子进程实时同步读写主 App 状态
        let workflow = InputExperiencePreferences.shared
        developerObservation = workflow.$developerMode.combineLatest(UserPreferences.shared.$enableStdioMCP)
            .map { $0 && $1 }.removeDuplicates().sink { enabled in
                if enabled { MCPAppBridgeServer.shared.start() }
                else { MCPAppBridgeServer.shared.stop() }
            }
        PerformanceWatchdog.shared.observe(workflow)
        PerformanceWatchdog.shared.start(isActive: NSApp.isActive)

        let isBackgroundLaunch = BackgroundLaunchController.shared.isBackgroundLaunch
        if isBackgroundLaunch {
            print("🤫 [AppDelegate] 静默启动（由输入法拉起）：只起托盘与全局热键，不显示主窗口")
        } else {
            // 用户主动打开了主 App，视为撤销「不再自动拉起」的意图
            AutoLaunchSuppression.clear()
        }

        // 语音输入装配（麦克风/辅助功能权限 + FN 全局热键 + 配置监听）。
        // 必须在这里而不是主窗口 onAppear：静默启动没有窗口，挂窗口上等于热键永不注册。
        fastvApp.setupVoiceInput()


        // 设置应用不自动退出（关闭窗口时保留在后台）
        // Dock 图标显隐由用户偏好决定：隐藏时用 .accessory（仅菜单栏常驻），否则 .regular。
        AppDelegate.applyDockIconPolicy()
        // 监听偏好变化，运行时即时切换，无需重启
        NotificationCenter.default.addObserver(
            forName: .hideDockIconPreferenceChanged,
            object: nil,
            queue: .main
        ) { _ in
            AppDelegate.applyDockIconPolicy()
        }

        // 监听热键触发模式偏好变化，即时同步到 GlobalShortcutMonitor
        NotificationCenter.default.addObserver(
            forName: .hotkeyTriggerModePreferenceChanged,
            object: nil,
            queue: .main
        ) { note in
            if let newMode = note.object as? HotkeyTriggerMode {
                GlobalShortcutMonitor.shared.triggerMode = newMode
                print("🔄 [AppDelegate] 热键触发模式更新为 \(newMode.rawValue)")
            }
        }
        // 应用启动时同步一次（覆盖默认 pushToTalk → 用户上次选择）
        GlobalShortcutMonitor.shared.triggerMode = UserPreferences.shared.hotkeyTriggerMode

        // 监听「全局监听语音快捷键」偏好变化，即时刷新菜单栏就绪状态
        NotificationCenter.default.addObserver(
            forName: .globalVoiceHotkeyPreferenceChanged,
            object: nil,
            queue: .main
        ) { _ in
            StatusBarManager.shared.refreshReadiness()
        }

        // 设置 Cmd+, 快捷键打开设置窗口
        setupSettingsShortcut()
        setupInputMethodSettingsObserver()

        // 设置窗口标题为多语言的 APP 名称
        DispatchQueue.main.async {
            self.setWindowTitle()
        }

        // 延迟设置，确保 fastvApp 已初始化
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.setupNotificationObservers()
        }
    }

    /// 按用户偏好应用 Dock 图标显隐策略。
    /// - 隐藏：`.accessory`（Dock 无图标，仅菜单栏 StatusBar 常驻）。
    /// - 显示：`.regular`，并激活 App 让窗口回到前台（从 accessory 切回时需要）。
    static func applyDockIconPolicy() {
        // 静默启动（输入法拉起）期间一律 .accessory 且不抢焦点：
        // 用户只是切了输入法，没要求把轻语弹到面前。用户主动要窗口后即恢复常规策略。
        if BackgroundLaunchController.shared.shouldKeepWindowHidden {
            NSApplication.shared.setActivationPolicy(.accessory)
            return
        }
        let hide = UserPreferences.shared.hideDockIcon
        let policy: NSApplication.ActivationPolicy = hide ? .accessory : .regular
        NSApplication.shared.setActivationPolicy(policy)
        if !hide {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    /// 设置 Cmd+, 快捷键打开设置窗口
    private func setupSettingsShortcut() {
        // 监听按键事件
        settingsShortcutObserver = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            // 检查是否是 Cmd+, (Command + ,)
            if event.modifierFlags.contains(.command) && event.characters == "," {
                self.openSettingsWindow()
                return nil // 消费事件，防止继续传递
            }
            return event
        }
        print("⌨️ [AppDelegate] Cmd+, 快捷键已设置")
    }

    /// 一次性清除已保存的窗口状态（含侧边栏折叠状态），解决 macOS 恢复「折叠」导致看不到菜单
    private func flushSavedSidebarStateIfNeeded() {
        let key = "sidebarStateFlush_v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        guard let libURL = try? FileManager.default.url(for: .libraryDirectory, in: .userDomainMask, appropriateFor: nil, create: false) else { return }
        let bundleId = Bundle.main.bundleIdentifier ?? "fastv"
        let windowsPlist = libURL
            .appendingPathComponent("Saved Application State", isDirectory: true)
            .appendingPathComponent("\(bundleId).savedState", isDirectory: true)
            .appendingPathComponent("windows.plist", isDirectory: false)
        if FileManager.default.fileExists(atPath: windowsPlist.path) {
            try? FileManager.default.removeItem(at: windowsPlist)
            print("🧹 [AppDelegate] 已清除窗口保存状态，解决侧边栏折叠持久化问题")
        }
        UserDefaults.standard.set(true, forKey: key)
    }

    /// 打开设置窗口
    ///
    /// 设置窗现在就是 App 的主窗口（WindowGroup 直接渲染 SettingsView），
    /// 因此这里只需把主窗口拉到前面即可，不再单独 sheet 弹设置。
    @objc private func openSettingsWindow() {
        _ = MainWindowPresenter.bringToFront()
    }

    /// 监听输入法菜单「打开轻语设置…」与「IME 设置变更」的分布式通知（通知不携带任何用户数据）
    private func setupInputMethodSettingsObserver() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(InputMethodBridgeContract.openSettingsDistributedNotification),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            NSApplication.shared.activate(ignoringOtherApps: true)
            self?.openSettingsWindow()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(InputMethodBridgeContract.imeSettingsUpdatedDistributedNotification),
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                InputMethodSettingsStore.shared.reload()
                StatusBarManager.shared.refreshReadiness()
            }
        }
    }

    /// 设置通知观察者（由 AppDelegate 统一管理）
    private func setupNotificationObservers() {
        // 监听应用激活/失活状态变化（用于降低后台 CPU 占用）
        appIsActiveObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            let isAppActive = NSApplication.shared.isActive
            if !isAppActive {
                print("⏸️ [AppDelegate] 应用进入后台，暂停非必要活动")
                self.pauseBackgroundActivities()
            } else {
                print("▶️ [AppDelegate] 应用进入前台，恢复活动")
                self.resumeBackgroundActivities()
            }
        }

        // 监听 UserDefaults 变化
        userDefaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            // 延迟一下，确保 UserPreferences 已经更新
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                Task { @MainActor in
                    self.notifyShortcutConfigChange()
                }
            }
        }
    }

    /// 通知快捷键配置已变化（通过通知中心传递给 fastvApp）
    private func notifyShortcutConfigChange() {
        NotificationCenter.default.post(name: .shortcutConfigDidChange, object: nil)
    }

    /// 暂停后台活动以降低 CPU 占用
    private func pauseBackgroundActivities() {
        // 暂停内存监控（如果正在运行）
        #if DEBUG
        MemoryMonitor.shared.stopMonitoring()
        #endif

        // 隐藏波形窗口（如果正在显示）
        WaveformWindowManager.shared.cleanup()

        // 如果正在录音，可以考虑是否要停止
        // 这里我们保持录音状态，因为用户可能在后台使用语音输入
    }

    /// 恢复后台活动
    private func resumeBackgroundActivities() {
        // 恢复内存监控（仅在 Debug 模式）
        #if DEBUG
        MemoryMonitor.shared.startMonitoring()
        #endif
    }

    /// 设置窗口标题为多语言的 APP 名称
    private func setWindowTitle() {
        // 获取多语言的 APP 名称（使用本地化字符串）
        let appName = NSLocalizedString("app.name", comment: "应用名称")

        // 设置所有窗口的标题
        for window in NSApplication.shared.windows {
            window.title = appName
        }

        // 监听新窗口创建，自动设置标题（保存引用以便清理）
        windowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { notification in
            if let window = notification.object as? NSWindow {
                window.title = NSLocalizedString("app.name", comment: "应用名称")
            }
        }
    }

    /// 用户主动退出（托盘「退出」/ Cmd+Q / 关机注销）：写抑制标记，
    /// 输入法在同一次开机会话内不再自动把主 App 拉回来——否则用户会发现这玩意儿杀不死。
    /// 崩溃不会走到这里，因此崩溃后输入法仍会正常兜底拉起。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isRunningUnderXCTest { return .terminateNow }
        do {
            try AutoLaunchSuppression.write()
            print("🛑 [AppDelegate] 已记录用户主动退出，本次开机内输入法不再自动拉起主 App")
        } catch {
            print("⚠️ [AppDelegate] 写入自动拉起抑制标记失败：\(error.localizedDescription)")
        }
        return .terminateNow
    }

    private var developerObservation: AnyCancellable?

    func applicationDidBecomeActive(_ notification: Notification) {
        PerformanceWatchdog.shared.setActive(true)
    }

    func applicationDidResignActive(_ notification: Notification) {
        PerformanceWatchdog.shared.setActive(false)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if isRunningUnderXCTest { return }
        developerObservation = nil
        PerformanceWatchdog.shared.stop()
        print("🧹 [AppDelegate] 应用即将退出，清理资源")

        // 优先释放麦克风，避免退出后状态栏仍显示橙色录音图标
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                VoiceInputService.shared.forceReleaseMicrophone()
            }
        } else {
            DispatchQueue.main.sync {
                VoiceInputService.shared.forceReleaseMicrophone()
            }
        }

        // 移除所有通知观察者
        if let observer = windowObserver {
            NotificationCenter.default.removeObserver(observer)
            windowObserver = nil
        }
        if let observer = userDefaultsObserver {
            NotificationCenter.default.removeObserver(observer)
            userDefaultsObserver = nil
        }
        if let observer = appIsActiveObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appIsActiveObserver = nil
        }

        MCPAppBridgeServer.shared.stop()
        WaveformWindowManager.shared.cleanup()
        StatusBarManager.shared.cleanup()
    }

    deinit {
        // 确保观察者被清理
        if let observer = windowObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = userDefaultsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = appIsActiveObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 当最后一个窗口关闭时，不退出应用，而是隐藏窗口并保留在系统托盘
        print("📱 [AppDelegate] 最后一个窗口关闭，隐藏窗口并保留在系统托盘")
        // 隐藏所有窗口
        NSApplication.shared.windows.forEach { window in
            window.orderOut(nil)
        }
        // 不退出应用
        return false
    }
    
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // 主窗口关闭时是 orderOut(隐藏)而非真正 close，窗口对象仍在 NSApp.windows。
        // 对 SwiftUI 来说它"存在但不可见"，若返回 true 走默认 reopen，WindowGroup 会
        // 再建一个新场景窗口，同时我们的 helper 又调回旧窗口 → 出现两个主窗口。
        // 因此始终返回 false，由 bringToFront() 全权找回并显示已有主窗口，避免重复。
        Task { @MainActor in
            _ = MainWindowPresenter.bringToFront()
        }
        return false
    }
}

@main
enum QEchoAppEntryPoint {
    @MainActor static func main() {
        if MCPCommandLine.shouldRunStdioServer(arguments: CommandLine.arguments) {
            MCPStdioServer.runAndExit()
        }
        if isRunningUnderXCTest { fastvApp.main() }
        else { QEchoInstance.launch() }
    }
}

struct fastvApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        SomeIMUpdateController.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
            .onAppear {
                // 测试 runner 共宿主 app 时不要触发任何重量级初始化
                if isRunningUnderXCTest { return }
                // 启动内存监控（仅在 Debug 模式下）
                #if DEBUG
                MemoryMonitor.shared.startMonitoring()
                #endif

                // 应用启动时，先清理可能遗留的工具条窗口（兜底方案）
                Task { @MainActor in
                    print("🧹 [fastvApp] 应用启动，清理可能遗留的工具条窗口")
                    WaveformWindowManager.shared.cleanup()

                    // 确保状态栏已初始化
                    StatusBarManager.shared.show()

                    // 设置窗口标题为多语言的 APP 名称
                    if let window = NSApplication.shared.windows.first {
                        window.title = NSLocalizedString("app.name", comment: "应用名称")
                    }

                    // 语音输入（权限 + FN 热键）已由 AppDelegate 在启动时装配，
                    // 不再挂在窗口出现上——静默启动没有窗口，挂这里等于永远不注册。

                    // 模型和词表在进程取得单实例锁后即开始预热，不依赖窗口生命周期。
                }
            }
        }
        .windowStyle(.automatic)
        .defaultSize(width: 800, height: 600)
        .commands {
            SomeIMUpdateCommands()
        }
    }
    
    /// 清理波形窗口（兜底方案）
    private static func cleanupWaveformWindow() {
        print("🧹 [fastvApp] 清理波形窗口（兜底方案）")
        WaveformWindowManager.shared.cleanup()
    }
    
    /// 装配语音输入：权限、全局热键、配置监听。
    ///
    /// 由 `AppDelegate.applicationDidFinishLaunching` 调用，**不再挂在主窗口 onAppear 上**。
    /// 输入法把主 App 静默拉起时根本没有窗口，热键若依赖窗口出现就永远不会注册——
    /// 那正是「选了轻语输入法但按 FN 没反应，打开设置才好」的病根。
    static func setupVoiceInput() {
        // 确保在主线程执行
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                setupVoiceInput()
            }
            return
        }

        guard !voiceInputDidSetup else {
            print("ℹ️ [fastvApp] 语音输入已装配，跳过重复初始化")
            return
        }
        voiceInputDidSetup = true

        // 请求麦克风权限（异步，不阻塞）
        Task { @MainActor in
            requestMicrophonePermission()
        }

        // 请求辅助功能权限（异步，不阻塞）
        Task { @MainActor in
            let hasAccessibility = TextInsertionService.checkAccessibilityPermission()
            if hasAccessibility {
                print("✅ [fastvApp] 辅助功能权限已授权")
            } else if BackgroundLaunchController.shared.isBackgroundLaunch {
                // 静默启动是输入法拉起来的，用户没主动开 App，这时候弹系统授权框属于骚扰。
                // 改由菜单栏图标警示 + AccessibilityTrustWatcher 等待授权。
                print("⚠️ [fastvApp] 静默启动且未获辅助功能权限，改由菜单栏提示引导授权")
            } else {
                print("⚠️ [fastvApp] 辅助功能权限未授权，请求权限...")
                print("💡 [fastvApp] 提示：系统将弹出权限请求对话框，请点击'打开系统偏好设置'")
                let appName = NSLocalizedString("app.name", comment: "")
                print("💡 [fastvApp] 然后在'系统设置 > 隐私与安全性 > 辅助功能'中找到 \(appName) 并勾选")
                TextInsertionService.requestAccessibilityPermission()
            }
        }

        // 启动 IME 原生热键桥接服务端：轻语输入法内按 Fn 可直接经 IMKit 通道送达，无需辅助功能权限
        VoiceHotkeyBridgeServer.shared.onHotkeyEvent = { payload in
            GlobalShortcutMonitor.shared.handleExternalIMEEvent(
                kind: payload.kind,
                shortcutKind: payload.shortcutKind,
                hasCtrl: payload.hasCtrl,
                timestamp: payload.timestamp
            )
        }
        VoiceHotkeyBridgeServer.shared.onIMESettingsUpdated = {
            Task { @MainActor in
                InputMethodSettingsStore.shared.reload()
                StatusBarManager.shared.refreshReadiness()
            }
        }
        VoiceHotkeyBridgeServer.shared.start()

        // 立即注册全局快捷键监听：无窗口进程同样要能听 FN
        setupGlobalShortcut()

        // 权限到手后重新注册监听（未授权时注册的监听器不会自动复活）
        AccessibilityTrustWatcher.shared.onTrustGranted = {
            reapplyShortcutMonitoringAfterTrustGranted()
        }
        AccessibilityTrustWatcher.shared.startIfNeeded()

        // 监听设置变化（由 AppDelegate 转发）
        setupShortcutConfigObserver()
    }

    /// 辅助功能权限刚授权：强制重新注册全局监听，并刷新菜单栏就绪状态
    @MainActor
    private static func reapplyShortcutMonitoringAfterTrustGranted() {
        lastShortcutConfig = nil // 绕过「配置未变化」的早退，强制重新注册
        applyShortcutConfigIfNeeded(reason: "accessibility trust granted")
        StatusBarManager.shared.refreshReadiness()
    }

    /// 监听快捷键配置变化
    private static func setupShortcutConfigObserver() {
        NotificationCenter.default.publisher(for: .shortcutConfigDidChange)
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { _ in
                Task { @MainActor in
                    applyShortcutConfigIfNeeded(reason: "shortcutConfigDidChange")
                }
            }
            .store(in: &shortcutConfigCancellables)
    }

    private static func requestMicrophonePermission() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        print("🎤 [fastvApp] 当前麦克风权限状态: \(status.rawValue) - \(microphoneStatusDescription(status))")
        
        // 添加 Bundle ID 诊断信息
        if let bundleId = Bundle.main.bundleIdentifier {
            print("🔍 [fastvApp] Bundle ID: \(bundleId)")
        }
        
        switch status {
        case .notDetermined:
            print("🎤 [fastvApp] 权限未确定，请求麦克风权限...")
            print("💡 [fastvApp] 提示：系统将弹出权限请求对话框，请点击'允许'授权")
            print("⏳ [fastvApp] 等待用户响应权限请求...")
            
            // 请求权限（这是异步的，会弹出系统对话框）
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                if granted {
                        print("✅ [fastvApp] 用户已授权麦克风权限")
                        print("💡 [fastvApp] 现在可以使用语音输入功能了")
                } else {
                        print("❌ [fastvApp] 用户拒绝了麦克风权限")
                        print("💡 [fastvApp] 如需使用语音输入，请在'系统设置 > 隐私与安全性 > 麦克风'中手动授权应用")
                        if let bundleId = Bundle.main.bundleIdentifier {
                            print("💡 [fastvApp] 请确保系统设置中授权的是 Bundle ID: \(bundleId)")
                        }
                        
                        // 显示提示对话框
                        showMicrophonePermissionDeniedAlert()
                    }
                }
            }
        case .authorized:
            print("✅ [fastvApp] 麦克风权限已授权")
            // 权限已授权，不需要再次请求
        case .denied, .restricted:
            print("⚠️ [fastvApp] 麦克风权限被拒绝或受限")
            print("💡 [fastvApp] 提示：请在'系统设置 > 隐私与安全性 > 麦克风'中找到应用并勾选")
            if let bundleId = Bundle.main.bundleIdentifier {
                print("💡 [fastvApp] 请确保系统设置中授权的是 Bundle ID: \(bundleId)")
                print("💡 [fastvApp] 如果系统设置中显示的是不同的应用名称，可能是 Bundle ID 不匹配")
            }
            
            // 显示提示对话框
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                showMicrophonePermissionDeniedAlert()
            }
        @unknown default:
            print("⚠️ [fastvApp] 未知的权限状态: \(status.rawValue)")
        }
    }
    
    private static func microphoneStatusDescription(_ status: AVAuthorizationStatus) -> String {
        switch status {
        case .notDetermined:
            return "未确定（系统将请求权限）"
        case .restricted:
            return "受限制（可能被家长控制或企业策略限制）"
        case .denied:
            return "已拒绝（需要在系统设置中手动授权）"
        case .authorized:
            return "已授权"
        @unknown default:
            return "未知状态"
        }
    }
    
    @MainActor
    private static func showMicrophonePermissionDeniedAlert() {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("microphone.permission.required", comment: "")
        alert.informativeText = NSLocalizedString("microphone.permission.description", comment: "")
        alert.alertStyle = .informational
        alert.addButton(withTitle: NSLocalizedString("open.system.settings", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("later", comment: ""))
        
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            // 打开系统设置的麦克风权限页面
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        }
    }
    
    private static func setupGlobalShortcut() {
        // 确保在主线程执行
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                setupGlobalShortcut()
            }
            return
        }
        
        print("🔧 [fastvApp] 開始設置全局快捷鍵")
        
        let preferences = UserPreferences.shared
        
        print("🔧 [fastvApp] 語音輸入設置:")
        print("  - 啟用: true（主功能固定啟用）")
        print("  - 主快捷鍵: keyCode=\(preferences.voiceInputShortcutKeyCode), modifiers=\(preferences.voiceInputShortcutModifiers.rawValue)")
        print("  - AI校正快捷鍵: keyCode=\(preferences.voiceInputWithAIShortcutKeyCode), modifiers=\(preferences.voiceInputWithAIShortcutModifiers.rawValue)")
        
        // 設置快捷鍵監聽回調（使用新版帶類型的回調）
        // 注意：fastvApp 是 struct，不能使用 [weak self]，但因为是值类型，不会产生循环引用
        print("🔧 [fastvApp] 設置快捷鍵回調函數")
        GlobalShortcutMonitor.shared.onShortcutPressedWithType = { shortcutType in
            print("🎯 [fastvApp] onShortcutPressed 回調被觸發（類型: \(shortcutType)）")
            // 立即开始关键操作，不等待 Task 调度
            handleShortcutPressedImmediate(shortcutType: shortcutType)
        }

        GlobalShortcutMonitor.shared.onShortcutReleasedWithType = { shortcutType in
            print("🎯 [fastvApp] onShortcutReleased 回調被觸發（類型: \(shortcutType)）")
            handleShortcutReleased(shortcutType: shortcutType)
        }

        GlobalShortcutMonitor.shared.onShortcutCancelled = {
            print("🎯 [fastvApp] onShortcutCancelled 回調被觸發（组合键误触，取消录音）")
            handleShortcutCancelled()
        }

        GlobalShortcutMonitor.shared.shouldAcceptNewShortcutPress = {
            MainActor.assumeIsolated {
                let globalEnabled = InputMethodSettingsStore.shared.settings.enablesGlobalVoiceHotkey
                let isQechoSelected = InputMethodBridgeService.shared.isQechoInputSourceSelected
                let isIMEEnabled = InputMethodInstaller.shared.state == .enabled
                return VoiceHotkeyActivationPolicy.shouldTriggerNewPress(
                    globalHotkeyEnabled: globalEnabled,
                    isQechoInputSourceSelected: isQechoSelected,
                    isIMEInstalledAndEnabled: isIMEEnabled
                )
            }
        }

        applyShortcutConfigIfNeeded(reason: "initial setup")
    }
    
    @MainActor
    private static func applyShortcutConfigIfNeeded(reason: String) {
        let preferences = UserPreferences.shared
        let newConfig = ShortcutConfig(
            isEnabled: true,
            keyCode: preferences.voiceInputShortcutKeyCode,
            modifiers: preferences.voiceInputShortcutModifiers,
            secondaryKeyCode: preferences.voiceInputWithAIShortcutKeyCode,
            secondaryModifiers: preferences.voiceInputWithAIShortcutModifiers
        )
        
        if newConfig == lastShortcutConfig {
            print("ℹ️ [fastvApp] 快捷鍵配置未變化（原因: \(reason)），跳過重新註冊")
            return
        }

        lastShortcutConfig = newConfig

        // 同步到 IME 共享设置文件，确保 QechoIME 原生通道能识别用户自定义的语音快捷键
        InputMethodSettingsStore.shared.syncVoiceShortcuts(
            primaryKeyCode: newConfig.keyCode,
            primaryModifiersRawValue: newConfig.modifiers.rawValue,
            aiKeyCode: newConfig.secondaryKeyCode,
            aiModifiersRawValue: newConfig.secondaryModifiers.rawValue
        )

        print("🔧 [fastvApp] 快捷鍵配置已更新（原因: \(reason)），重新註冊監聽")
        // 傳遞雙快捷鍵配置
        GlobalShortcutMonitor.shared.startMonitoring(
            keyCode: newConfig.keyCode,
            modifiers: newConfig.modifiers,
            secondaryKeyCode: newConfig.secondaryKeyCode,
            secondaryModifiers: newConfig.secondaryModifiers
        )
    }

    /// AI 校正若使用本地 Ollama，则在录音开始时并行预热该模型（失败静默跳过）
    private static func warmUpLocalAIModelIfNeeded() {
        let config = UserPreferences.shared.getActiveConfig()
        guard config.profile.protocolType == .ollama else { return }
        Task { @MainActor in
            await OllamaService.shared.warmUpModel(
                endpoint: config.profile.effectiveEndpoint,
                model: config.model,
                apiToken: config.profile.apiKey.isEmpty ? nil : config.profile.apiKey
            )
        }
    }

/// 先取得采集，再做可延后的上下文工作；窗口由有效首帧回调显示。
private static func handleShortcutPressedImmediate(shortcutType: ShortcutType = .voiceInput) {
    guard Thread.isMainThread else {
        DispatchQueue.main.async { handleShortcutPressedImmediate(shortcutType: shortcutType) }
        return
    }
    let preferences = UserPreferences.shared
    let needsAI = InputExperiencePreferences.shared.aiTrigger.shouldProcess(isAIShortcut: shortcutType == .voiceInputWithAI)
    let session = VoiceInputSession(shortcutType: shortcutType, needsAI: needsAI,
        language: TranscriptLanguage(rawValue: preferences.voiceInputLanguage) ?? .zh,
        policy: VoiceTranscriptionPolicy(incrementalEnabled: preferences.enableIncrementalTranscription, needsAI: needsAI))
    voiceSessions[session.capture.id] = session
    session.silenceDetector.silenceThreshold = preferences.silenceThreshold
    session.silenceDetector.relativeThreshold = preferences.silenceRelativeThreshold
    session.silenceDetector.minimumSilenceDuration = session.usesIncremental
        ? (session.usesLiveInsertion ? min(preferences.silenceDetectionDuration, 0.5) : preferences.silenceDetectionDuration)
        : .infinity
    captureCoordinator.onReady = { capture in
        guard voiceSessions[capture.id] != nil, captureCoordinator.ownsPresentation(capture) else { return }
        WaveformWindowManager.shared.show()
        WaveformWindowManager.shared.setRecording()
        print("[VoiceCapture] event=ready session_id=\(capture.id)")
    }
    captureCoordinator.onLevel = { capture, level, blockSeconds in
        guard let owner = voiceSessions[capture.id] else { return }
        if captureCoordinator.ownsPresentation(capture) && capture.phase == .recording {
            WaveformWindowManager.shared.updateAudioLevel(level)
        }
        // 蓝牙等大缓冲设备按实际回调时长放宽断档判定，避免主线程抖动打断累计。
        if blockSeconds > 0 {
            owner.silenceDetector.maximumAudioGap = max(0.12, min(0.5, blockSeconds * 3))
        }
        owner.silenceDetector.processAudioLevel(level)
    }
    captureCoordinator.onFailure = { capture, error in
        guard let owner = voiceSessions[capture.id] else { return }
        owner.silenceDetector.onSilenceDetected = nil
        if captureCoordinator.ownsPresentation(capture) { WaveformWindowManager.shared.hide() }
        print("[VoiceCapture] event=failed session_id=\(capture.id) reason=\(error.localizedDescription)")
        voiceSessions.removeValue(forKey: capture.id)
    }
    session.silenceDetector.onSilenceDetected = { _ in
        guard session.usesIncremental, let snapshot = captureCoordinator.takeSegment(for: session.capture) else { return }
        let previous = session.incrementalTask
        session.incrementalTask = Task { @MainActor in
            await previous?.value
            await performIncrementalSegmentTranscription(session: session, snapshot: snapshot)
        }
    }
    do {
        SpeechModelPreloadManager.shared.warmUpForImmediateVoiceInput()
        try captureCoordinator.start(session.capture)
        // 到这里，麦克风已开始；这些工作再慢也不延迟首段采集。
        session.evaluation = InputExperiencePreferences.shared.retainAudio ? VoiceEvaluationSession() : nil
        session.aiConfiguration = needsAI ? VoiceAIConfiguration.resolve() : nil
        session.evaluation?.record.aiModel = session.aiConfiguration?.model
        if case .managed = session.aiConfiguration { SomeIMCorrectionClient.live.prepareConnection() }
        if case .custom = session.aiConfiguration { warmUpLocalAIModelIfNeeded() }
    } catch {
        voiceSessions.removeValue(forKey: session.capture.id)
        GlobalShortcutMonitor.shared.resetTriggerState()
        print("[VoiceCapture] event=start_failed reason=\(error.localizedDescription)")
        if let voiceError = error as? VoiceInputError {
            switch voiceError {
            case .microphoneInUse: showMicrophoneInUseAlert()
            case .microphonePermissionDenied: showMicrophonePermissionAlert()
            default: break
            }
        } else if let captureError = error as? VoiceCaptureError {
            switch captureError {
            case .permissionPending, .firstBufferTimedOut:
                showMicrophonePermissionAlert()
            default:
                break
            }
        }
    }
}

    /// 显示麦克风被占用的提示
    @MainActor
    private static func showMicrophoneInUseAlert() {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("microphone.in.use", comment: "")
        alert.informativeText = NSLocalizedString("microphone.in.use.description", comment: "")
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("got.it", comment: ""))
        alert.runModal()
    }
    
    /// 显示麦克风权限被拒绝的提示
    @MainActor
    private static func showMicrophonePermissionAlert() {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("microphone.permission.required", comment: "")
        alert.informativeText = NSLocalizedString("microphone.permission.description", comment: "")
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("open.system.settings", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("later", comment: ""))
        
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            // 打开系统设置的麦克风权限页面
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        }
    }
    
    /// 松键后的尾缓冲：继续录一小段再切段，减少末尾吞字。
    /// 刻意标 nonisolated——它要和「等待进行中的分段转写」并发跑，不该占用主线程。
    nonisolated private static func waitReleaseTailBuffer(seconds: TimeInterval) async {
        guard seconds > 0 else { return }
        print("⏳ [fastvApp] 尾缓冲 \(String(format: "%.2f", seconds)) 秒，继续录音...")
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        print("✅ [fastvApp] 尾缓冲结束")
    }

@MainActor
private static func handleShortcutReleased(shortcutType: ShortcutType = .voiceInput) {
    // 只要存在活跃录音会话就必须响应松键结束：
    // 此前按 session.shortcutType == shortcutType 强过滤，会导致按住 Fn 途中碰到 Ctrl
    // 或在 toggle/hybrid 模式下换键停录时把释放事件直接丢弃，造成松手后一直录制。
    guard let active = captureCoordinator.active, let session = voiceSessions[active.id] else { return }
    let configured = max(0, min(1, UserPreferences.shared.voiceInputReleaseTailBufferSeconds))
    let tail = session.silenceDetector.remainingReleaseBuffer(configured)
    session.silenceDetector.onSilenceDetected = nil
    guard captureCoordinator.releaseActive(tailBuffer: tail) === active else { return }
    Task { @MainActor in await finishVoiceInputSession(session) }
}

@MainActor
private static func handleShortcutCancelled() {
    guard let active = captureCoordinator.active, let session = voiceSessions[active.id] else { return }
    session.silenceDetector.onSilenceDetected = nil
    session.incrementalTask?.cancel()
    session.batchTasks.forEach { $0.cancel() }
    captureCoordinator.cancel(active)
    if captureCoordinator.ownsPresentation(active) {
        WaveformWindowManager.shared.hide()
    }
    voiceSessions.removeValue(forKey: active.id)
    print("🚫 [fastvApp] 已取消当前录音会话 session_id=\(active.id)")
}

@MainActor
private static func finishVoiceInputSession(_ session: VoiceInputSession) async {
    let needsAI = session.needsAI
    let evaluation = session.evaluation
    let aiConfiguration = session.aiConfiguration
    let waveformManager = VoiceInputSessionPresentation(capture: session.capture, coordinator: captureCoordinator)
    let preferences = UserPreferences.shared
    defer {
        PerformanceWatchdog.shared.finishVoiceTiming(session.capture.timing)
        evaluation?.finish()
        session.silenceDetector.onSilenceDetected = nil
        captureCoordinator.complete(session.capture)
        voiceSessions.removeValue(forKey: session.capture.id)
    }
    waveformManager.setTranscribing()
    // 先结束/封存采集，再等旧分段ASR；不让旧CPU任务占住下一轮麦克风。
    guard let snapshot = await session.capture.captureTask?.value else {
        waveformManager.hide()
        return
    }
    await session.incrementalTask?.value
    session.incrementalTask = nil
    var fullRecording: VoiceRecording?
    var remainingSegmentResult: VoiceRecording?
    do {
        let recording = try await VoiceInputService.recording(from: snapshot, timing: session.capture.timing)
        if session.usesIncremental { remainingSegmentResult = recording }
        else { fullRecording = recording }
    } catch {
        evaluation?.record.status = "recognitionFailed"
        print("[VoiceCapture] event=conversion_failed session_id=\(session.capture.id) reason=\(error.localizedDescription)")
        waveformManager.hide()
        return
    }

        // 智能分段模式：合併緩存分段 + 剩餘段落，一次性輸出（支持 AI 優化整段）
        if session.usesIncremental {
            // 按動態規劃分批：若某批二次轉寫已完成則替換該批零碎結果，否則用零碎結果
            var fullText = ""
            let segments = session.segments
            if session.usesLiveInsertion {
                fullText = session.insertedText
            } else if !session.batchPartition.isEmpty && session.batchPartition.count == session.batchTexts.count {
                for (i, range) in session.batchPartition.enumerated() {
                    let lo = max(0, min(range.lowerBound, segments.count))
                    let hi = max(lo, min(range.upperBound, segments.count))
                    if let batchText = session.batchTexts[i], hi > lo {
                        fullText += batchText
                    } else if hi > lo {
                        fullText += segments[lo..<hi].map { $0.transcript }.joined()
                    }
                }
                let usedBatchCount = session.batchTexts.compactMap { $0 }.count
                if usedBatchCount > 0 {
                    print("✅ [fastvApp] 使用二次拼接轉寫替換 \(usedBatchCount)/\(session.batchPartition.count) 批零碎結果")
                }
            } else {
                fullText = segments.map { $0.transcript }.joined()
            }
            session.segments = []
            session.batchTasks.forEach { $0.cancel() }
            session.batchTasks = []
            session.batchPartition = []
            session.batchTexts = []
            
            // 轉寫剩餘段落並合併
            let minRemainingDuration = fullText.isEmpty ? VoiceInputDurationThreshold.minimumIncrementalSegment : VoiceInputDurationThreshold.minimumRemainingWhenHasCache
            // 末段同樣要併入結轉緩衝，否則錄音末尾被切出的過短片段會連同結轉音頻一起丟失
            let remainingRecording = remainingSegmentResult.map { mergeWithIncrementalCarryOver($0, session: session) }
                ?? session.carryOver
            session.carryOver = nil
            if let remaining = remainingRecording, remaining.durationSeconds >= minRemainingDuration {
                evaluation?.append(remaining)
                session.audioSeconds += remaining.durationSeconds
                let transcribeStart = CFAbsoluteTimeGetCurrent()
                do {
                    var remainingText = try await SpeechTranscriber.transcribe(recording: remaining, language: session.language, timing: session.capture.timing)
                    evaluation?.record.rawText += remainingText
                    session.transcriptionSeconds += CFAbsoluteTimeGetCurrent() - transcribeStart
                    if CommonMistakeManager.shared.enableAutoCorrection {
                        remainingText = TextCorrectionService.shared.correctText(remainingText)
                    }
                    if !remainingText.isEmpty {
                        fullText += remainingText
                        if session.usesLiveInsertion {
                            insertVoiceText(remainingText, preferences: preferences, timing: session.capture.timing)
                            session.insertedText += remainingText
                            print("⚡️ [fastvApp] 松键后插入末段，末段长度: \(remainingText.count)")
                        }
                    }
                } catch {
                    evaluation?.record.status = "recognitionFailed"
                    print("❌ [fastvApp] 智能分段剩餘轉寫失敗，重试一次: \(error)")
                    // 已停止录音的末段重试一次，避免长口述的最后一段静默丢失
                    let retryStart = CFAbsoluteTimeGetCurrent()
                    if let retried = try? await SpeechTranscriber.transcribe(
                        recording: remaining,
                        language: session.language, timing: session.capture.timing
                    ), !retried.isEmpty {
                        evaluation?.record.rawText += retried
                        session.transcriptionSeconds += CFAbsoluteTimeGetCurrent() - retryStart
                        var retriedText = retried
                        if session.usesLiveInsertion && CommonMistakeManager.shared.enableAutoCorrection {
                            retriedText = TextCorrectionService.shared.correctText(retriedText)
                        }
                        fullText += retriedText
                        if session.usesLiveInsertion {
                            insertVoiceText(retriedText, preferences: preferences, timing: session.capture.timing)
                            session.insertedText += retriedText
                        }
                        evaluation?.record.status = "recognized"
                    }
                }
            }
            
            evaluation?.record.correctedText = fullText
            evaluation?.record.finalText = fullText
            evaluation?.record.recognitionSeconds = session.transcriptionSeconds
            guard !fullText.isEmpty else {
                waveformManager.finishWithoutAICorrection()
                return
            }

            if session.usesLiveInsertion {
                // 实时插入模式必然是纯语音输入（没走 AI），不该显示 AI 未启用图标
                waveformManager.finishWithoutAICorrection()
                let audioSec = session.audioSeconds > 0 ? session.audioSeconds : nil
                let transSec = session.transcriptionSeconds > 0 ? session.transcriptionSeconds : nil
                VoiceInputHistoryManager.shared.add(text: fullText, audioDurationSeconds: audioSec, transcriptionDurationSeconds: transSec)
                print("✅ [fastvApp] 实时语音输入完成，文本长度: \(fullText.count)")
                return
            }
            
            // 與非智能分段共用後續流程：糾錯、AI 優化、插入
            var text = fullText
            let mistakeManager = CommonMistakeManager.shared
            if mistakeManager.enableAutoCorrection {
                text = TextCorrectionService.shared.correctText(text)
            }
            
            let shouldDoAI = needsAI && aiConfiguration != nil
            if shouldDoAI {
                let rewriteOutcome = await performContextualRewriteIfNeeded(
                    spokenText: text,
                    preferences: preferences,
                    waveformManager: waveformManager, configuration: aiConfiguration, timing: session.capture.timing
                )
                if rewriteOutcome.attempted {
                    if let rewrittenText = rewriteOutcome.rewrittenText, !rewrittenText.isEmpty {
                        evaluation?.record.finalText = rewrittenText
                        evaluation?.record.status = "rewritten"
                        let audioSec = session.audioSeconds > 0 ? session.audioSeconds : nil
                        let transSec = session.transcriptionSeconds > 0 ? session.transcriptionSeconds : nil
                        VoiceInputHistoryManager.shared.add(text: rewrittenText, audioDurationSeconds: audioSec, transcriptionDurationSeconds: transSec)
                    }
                    return
                }
            }

            if shouldDoAI, let config = aiConfiguration {
                waveformManager.setAICorrecting()
                let inputBeforeAI = text
                let aiStartTime = Date()
                do {
                    evaluation?.record.correctedText = inputBeforeAI
                    let outcome = try await measureVoiceAI(session.capture.timing) {
                        try await config.optimizeWithOutcome(inputBeforeAI, timing: session.capture.timing)
                    }
                    let aiDuration = Date().timeIntervalSince(aiStartTime)
                    text = outcome.text
                    evaluation?.record.status = outcome.didFallback ? "aiFallback" : "ai"
                    AIProcessingHistoryManager.shared.add(
                        originalText: inputBeforeAI,
                        processedText: outcome.text,
                        status: outcome.didFallback ? .fallback : .succeeded,
                        kind: .optimization,
                        serviceName: config.serviceName,
                        model: config.model,
                        durationSeconds: aiDuration,
                        errorMessage: outcome.fallbackReason
                    )
                    waveformManager.setAICorrected()
                } catch {
                    evaluation?.record.status = "aiFailed"
                    AIProcessingHistoryManager.shared.add(
                        originalText: inputBeforeAI,
                        processedText: inputBeforeAI,
                        status: .failed,
                        kind: .optimization,
                        serviceName: config.serviceName,
                        model: config.model,
                        durationSeconds: Date().timeIntervalSince(aiStartTime),
                        errorMessage: error.localizedDescription
                    )
                    print("⚠️ [fastvApp] AI 優化失敗，使用原始文本: \(error.localizedDescription)")
                    waveformManager.setAICorrectionFailed()
                }
            } else if needsAI {
                // 用户按了 AI 校正快捷键但服务没配置，值得给个提示
                waveformManager.setAICorrectionDisabled()
            } else {
                waveformManager.finishWithoutAICorrection()
            }
            
            evaluation?.record.finalText = text
            insertVoiceText(text, preferences: preferences, timing: session.capture.timing)
            let audioSec = session.audioSeconds > 0 ? session.audioSeconds : nil
            let transSec = session.transcriptionSeconds > 0 ? session.transcriptionSeconds : nil
            VoiceInputHistoryManager.shared.add(text: text, audioDurationSeconds: audioSec, transcriptionDurationSeconds: transSec)
            print("✅ [fastvApp] 智能分段一次性插入完成，文本长度: \(text.count)")
            return
        }
        
        // 非智能分段：整段轉寫
        guard let recording = fullRecording else {
            print("❌ [fastvApp] 缺少整段录音数据")
            waveformManager.hide()
            return
        }

        // 录音过短时提示用户，避免识别不准
        evaluation?.append(recording)
        let recordingDuration = recording.durationSeconds
        if recordingDuration < VoiceInputDurationThreshold.minimumRecommended {
            // 马上要弹提示框了，悬浮条先收掉，别在弹框后面顶着一个 AI 图标空转
            waveformManager.finishWithoutAICorrection()
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("voice.recording.too.short.title", comment: "")
            alert.informativeText = NSLocalizedString("voice.recording.too.short.message", comment: "")
            alert.alertStyle = .informational
            alert.addButton(withTitle: NSLocalizedString("got.it", comment: ""))
            alert.runModal()
            waveformManager.hide()
            return
        }

        print("🔊 [fastvApp] 开始语音转文字...")
        do {
            let languageString = session.language.rawValue
            let language = session.language
            print("🌐 [fastvApp] 使用识别语言: \(languageString) (languageID: \(language.languageID))")

            let audioDuration = recording.durationSeconds
            let transcribeStart = CFAbsoluteTimeGetCurrent()
            var text = try await SpeechTranscriber.transcribe(recording: recording, language: language, timing: session.capture.timing)
            evaluation?.record.rawText = text
            let transcriptionDuration = CFAbsoluteTimeGetCurrent() - transcribeStart
            evaluation?.record.recognitionSeconds = transcriptionDuration
            print("✅ [fastvApp] 语音转文字成功，文本长度: \(text.count)")
            // 转录完成后主动回收 C/ObjC 层 autorelease 对象，便于释放大块 PCM 等内存
            autoreleasepool { }
            
            // 自动纠错（包含内置规则和用户自定义规则，毫秒级，非常快）
            let mistakeManager = CommonMistakeManager.shared
            if mistakeManager.enableAutoCorrection {
                let correctionStartTime = Date()
                let originalText = text
                text = TextCorrectionService.shared.correctText(text)
                if text != originalText {
                    let correctionDuration = Date().timeIntervalSince(correctionStartTime) * 1000
                    print("✅ [fastvApp] 自动纠错完成，耗时: \(String(format: "%.2f", correctionDuration))毫秒")
                    print("📝 [fastvApp] 自动纠错文本长度: \(originalText.count) -> \(text.count)")
                }
            }
            
            // AI 優化（根據快捷鍵類型決定）
            // - FN：純語音輸入，不進行 AI 校正
            // - FN+Control：語音輸入 + AI 校正
            // 注意：即使用戶按了 AI 校正快捷鍵，如果 AI 服務未配置也不會進行校正
            let shouldDoAI = needsAI && aiConfiguration != nil
            
            if needsAI && !shouldDoAI {
                print("⚠️ [fastvApp] 用戶按下了 AI 校正快捷鍵，但 AI 服務未配置，跳過 AI 校正")
            }

            if shouldDoAI {
                let rewriteOutcome = await performContextualRewriteIfNeeded(
                    spokenText: text,
                    preferences: preferences,
                    waveformManager: waveformManager, configuration: aiConfiguration, timing: session.capture.timing
                )
                if rewriteOutcome.attempted {
                    if let rewrittenText = rewriteOutcome.rewrittenText, !rewrittenText.isEmpty {
                        evaluation?.record.finalText = rewrittenText
                        evaluation?.record.status = "rewritten"
                        VoiceInputHistoryManager.shared.add(
                            text: rewrittenText,
                            audioDurationSeconds: audioDuration > 0 ? audioDuration : nil,
                            transcriptionDurationSeconds: transcriptionDuration > 0 ? transcriptionDuration : nil
                        )
                    }
                    return
                }
            }
            
            if shouldDoAI, let config = aiConfiguration {
                // 設置AI修正中狀態
                waveformManager.setAICorrecting()
                
                let inputBeforeAI = text
                let aiStartTime = Date()
                do {
                    evaluation?.record.correctedText = inputBeforeAI
                    let outcome = try await measureVoiceAI(session.capture.timing) {
                        try await config.optimizeWithOutcome(inputBeforeAI, timing: session.capture.timing)
                    }
                    let optimizedText = outcome.text
                    evaluation?.record.status = outcome.didFallback ? "aiFallback" : "ai"
                    let aiDuration = Date().timeIntervalSince(aiStartTime)
                    print("✅ [fastvApp] AI 優化完成，耗時: \(String(format: "%.2f", aiDuration))秒")
                    print("📝 [fastvApp] AI 优化文本长度: \(inputBeforeAI.count) -> \(optimizedText.count)")
                    AIProcessingHistoryManager.shared.add(
                        originalText: inputBeforeAI,
                        processedText: optimizedText,
                        status: outcome.didFallback ? .fallback : .succeeded,
                        kind: .optimization,
                        serviceName: config.serviceName,
                        model: config.model,
                        durationSeconds: aiDuration,
                        errorMessage: outcome.fallbackReason
                    )
                    text = optimizedText
                    
                    // AI修正成功：設置成功狀態（會自動在1秒後隱藏窗口）
                    waveformManager.setAICorrected()
                    // AI 優化完成後回收可能產生的臨時對象
                    autoreleasepool { }
                } catch {
                    evaluation?.record.status = "aiFailed"
                    AIProcessingHistoryManager.shared.add(
                        originalText: inputBeforeAI,
                        processedText: inputBeforeAI,
                        status: .failed,
                        kind: .optimization,
                        serviceName: config.serviceName,
                        model: config.model,
                        durationSeconds: Date().timeIntervalSince(aiStartTime),
                        errorMessage: error.localizedDescription
                    )
                    print("⚠️ [fastvApp] AI 優化失敗，使用原始文本: \(error.localizedDescription)")
                    // AI 優化失敗不影響主流程，繼續使用原始文本
                    // AI修正失敗：設置失敗狀態（會自動在0.8秒後隱藏窗口）
                    waveformManager.setAICorrectionFailed()
                }
            } else {
                if needsAI {
                    print("ℹ️ [fastvApp] AI 服務未配置，跳過 AI 優化")
                    // 用户按了 AI 校正快捷键但服务没配置，值得给个提示（0.8 秒后自动收起）
                    waveformManager.setAICorrectionDisabled()
                } else {
                    print("ℹ️ [fastvApp] 使用純語音輸入模式（FN鍵），不進行 AI 優化")
                    // 纯语音输入没走 AI，直接收起，不显示 AI 图标
                    waveformManager.finishWithoutAICorrection()
                }
            }
            
            evaluation?.record.finalText = text
            if evaluation?.record.correctedText.isEmpty == true { evaluation?.record.correctedText = text }
            // 先插入文本（优先保证用户体验）
            if !text.isEmpty {
                insertVoiceText(text, preferences: preferences, timing: session.capture.timing)
                VoiceInputHistoryManager.shared.add(
                    text: text,
                    audioDurationSeconds: audioDuration > 0 ? audioDuration : nil,
                    transcriptionDurationSeconds: transcriptionDuration > 0 ? transcriptionDuration : nil
                )
                print("✅ [fastvApp] 文本已插入")
            } else {
                print("ℹ️ [fastvApp] 识别结果为空，跳过文本插入")
            }
            
            // 注意：波形窗口的隐藏由AI修正状态方法自动处理
            // - AI修正成功：setAICorrected() 会在1秒后自动隐藏
            // - AI修正失败：setAICorrectionFailed() 会在0.8秒后自动隐藏
            // - AI修正未启用：setAICorrectionDisabled() 会在0.8秒后自动隐藏
            // 如果AI优化未启用，窗口会在显示未启用状态后自动隐藏
            // 如果AI优化启用但失败，窗口会在显示失败状态后自动隐藏
            // 如果AI优化成功，窗口会在显示成功状态1秒后自动隐藏
            
        } catch {
            evaluation?.record.status = "recognitionFailed"
            print("❌ [fastvApp] 语音转文字失败: \(error)")
            // 转文字失败时也要隐藏窗口
            waveformManager.hide()
        }
        
        // 重置狀態
    }
}

/// 应用状态管理器
