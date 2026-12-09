//
//  QEchoIMEController.swift
//  QechoIME
//
//  IMKit 输入控制器：把键盘事件喂给 librime（wubi_pinyin 五笔·拼音混打），
//  维护组字区 marked text 与自绘候选窗，并承接语音上屏通道。
//

import Cocoa
import InputMethodKit

/// 进程级共享面板（由 main.swift 在启动时创建）
enum QechoPanels {
    static var candidateWindow: CandidateWindow?
}

@objc(QechoIMEController)
final class QechoIMEController: IMKInputController {

    private static let notFoundRange = NSRange(location: NSNotFound, length: NSNotFound)

    private var lastModifiers: NSEvent.ModifierFlags = []
    private var shiftUsedAsModifier = false
    private var isVoiceHotkeyPressed = false
    private var activeVoiceShortcutKind: VoiceHotkeyShortcutKind = .voiceInput
    private var activeVoiceKeyCode: UInt16 = 0x3F

    // MARK: - 生命周期

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        // 语音输入（FN 热键、录音、转写）住在主 App，主 App 不在跑时按 FN 毫无反应。
        // 焦点每进一次输入框就检查一次，必要时静默拉起（内部有节流与用户退出抑制）。
        MainAppLauncher.shared.ensureMainAppRunning()
        RimeEngine.shared.startIfNeeded()
        IMESettingsCoordinator.shared.applyIfNeeded()
        lastModifiers = []
        shiftUsedAsModifier = false
        isVoiceHotkeyPressed = false
        VoiceCommitServer.shared.register(activeController: self)
        // 候选窗点击选字回调绑定到当前 controller
        QechoPanels.candidateWindow?.onSelect = { [weak self] index in
            self?.selectCandidateByClick(index)
        }
    }

    override func deactivateServer(_ sender: Any!) {
        // 焦点离开：把未完成的原始输入串上屏，避免内容凭空消失
        if let client = sender as? IMKTextInput & NSObjectProtocol {
            flushRawInput(to: client)
        }
        CandidateLearningStore.shared.flush()
        QechoPanels.candidateWindow?.hide()
        if isVoiceHotkeyPressed {
            VoiceHotkeyBridgeClient.shared.cancelPendingPressIfKeyNotHeld(keyCode: activeVoiceKeyCode)
            isVoiceHotkeyPressed = false
        }
        VoiceCommitServer.shared.unregister(controller: self)
        super.deactivateServer(sender)
    }

    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask([.keyDown, .keyUp, .flagsChanged]).rawValue)
    }

    // MARK: - 按键处理

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, let client = sender as? IMKTextInput & NSObjectProtocol else { return false }

        // 先走语音快捷键原生识别：即使 Rime 引擎尚未就绪，切到轻语输入法后按 Fn 也能立刻触发语音输入
        if handleVoiceHotkeyEvent(event) {
            return true
        }
        if event.type == .keyUp {
            return false
        }

        let engine = RimeEngine.shared
        engine.startIfNeeded()
        guard engine.ready else { return false } // 引擎不可用时英文直通

        switch event.type {
        case .flagsChanged:
            let handled = handleFlagsChanged(event, client: client)
            syncState(with: client)
            return handled
        case .keyDown:
            let flags = event.modifierFlags
            if flags.contains(.shift) {
                shiftUsedAsModifier = true
            }
            guard !flags.contains(.command) else { return false }
            let characters = flags.contains(.control)
                ? event.charactersIgnoringModifiers
                : event.characters
            guard let keysym = RimeKeyMapping.keysym(macKeyCode: event.keyCode, characters: characters) else {
                return false
            }
            let mask = RimeKeyMapping.modifierMask(
                shift: flags.contains(.shift),
                control: flags.contains(.control),
                option: flags.contains(.option),
                command: false,
                capsLock: flags.contains(.capsLock)
            )
            let candidateState = engine.snapshot()
            let rawInput = engine.rawInput()
            let handled = engine.processKey(keysym: keysym, modifiers: mask)
            if handled,
               let candidateState,
               let selectedIndex = RimeKeyMapping.selectedCandidateIndex(
                    for: keysym,
                    highlightedIndex: candidateState.highlightedIndex,
                    candidateCount: candidateState.candidates.count,
                    apostropheSelectsThird: engine.currentSchemaId() == IMESchema.wubi.rawValue
               ) {
                recordCandidateSelection(
                    state: candidateState,
                    rawInput: rawInput,
                    selectedIndex: selectedIndex,
                    source: .keyboard
                )
            }
            syncState(with: client)
            return handled
        default:
            return false
        }
    }

    // MARK: - 语音快捷键原生转发（IMKit 通道，无需辅助功能权限）

    /// 在轻语输入法激活时直接识别语音快捷键并转发给主 App。
    /// 返回 true 仅表示需要吞掉该事件（如 Option+V 的 keyDown，避免打出字符）；
    /// 修饰键 flagsChanged 一律返回 false，保证宿主与 Shift 切中英文流程不受影响。
    private func handleVoiceHotkeyEvent(_ event: NSEvent) -> Bool {
        let primary = IMESettingsCoordinator.shared.currentPrimaryVoiceShortcut
        let ai = IMESettingsCoordinator.shared.currentAIVoiceShortcut
        let monitoredMask: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let eventMods = event.modifierFlags.intersection(monitoredMask)
        let eventModsRaw = eventMods.rawValue
        let hasCtrl = eventMods.contains(.control)
        let hasFunction = event.modifierFlags.contains(.function)

        let primaryIsFN = primary.keyCode == 0x3F
        let aiIsFN = ai.keyCode == 0x3F

        // 1. FN 键分支（主快捷键或 AI 快捷键为 FN）
        if primaryIsFN || (aiIsFN && (event.keyCode == 0x3F || (isVoiceHotkeyPressed && activeVoiceKeyCode == 0x3F))) {
            let isFNKeyByCode = event.keyCode == 0x3F
            let isFNFlagsKeyCode = event.keyCode == 0x3F || event.keyCode == 0
            let isFNKey = isFNKeyByCode && hasFunction

            switch event.type {
            case .flagsChanged:
                if isVoiceHotkeyPressed && activeVoiceKeyCode == 0x3F && !hasFunction {
                    let kind = activeVoiceShortcutKind
                    isVoiceHotkeyPressed = false
                    VoiceHotkeyBridgeClient.shared.sendHotkeyEvent(
                        kind: .release,
                        shortcutKind: kind,
                        hasCtrl: kind == .voiceInputWithAI,
                        timestamp: event.timestamp
                    )
                    return false
                }

                guard hasFunction else { return false }

                let detectedKind: VoiceHotkeyShortcutKind
                if hasCtrl && eventMods == .control && aiIsFN && (ai.normalizedModifiersRawValue & VoiceShortcutBinding.controlModifierMask) != 0 {
                    detectedKind = .voiceInputWithAI
                } else if !hasCtrl && primaryIsFN && primary.normalizedModifiersRawValue == 0 && eventMods.isEmpty {
                    detectedKind = .voiceInput
                } else if primaryIsFN && eventModsRaw == primary.normalizedModifiersRawValue {
                    detectedKind = .voiceInput
                } else if hasCtrl && eventMods == .control && primaryIsFN {
                    detectedKind = .voiceInputWithAI
                } else {
                    return false
                }

                // 若上次松手事件被系统吞掉而本进程仍认为按下，再次收到 keyCode==0x3F 且带 .function 的新按下时自动自愈
                let isFreshFNPress = !isVoiceHotkeyPressed || (isFNKeyByCode && activeVoiceKeyCode == 0x3F && !hasCtrl)
                if isFreshFNPress {
                    guard isFNFlagsKeyCode else { return false }
                    isVoiceHotkeyPressed = true
                    activeVoiceShortcutKind = detectedKind
                    activeVoiceKeyCode = 0x3F
                    VoiceHotkeyBridgeClient.shared.sendHotkeyEvent(
                        kind: .press,
                        shortcutKind: detectedKind,
                        hasCtrl: hasCtrl,
                        timestamp: event.timestamp
                    )
                } else if activeVoiceKeyCode == 0x3F && hasCtrl && activeVoiceShortcutKind == .voiceInput {
                    activeVoiceShortcutKind = .voiceInputWithAI
                    VoiceHotkeyBridgeClient.shared.sendHotkeyEvent(
                        kind: .press,
                        shortcutKind: .voiceInputWithAI,
                        hasCtrl: true,
                        timestamp: event.timestamp
                    )
                }
                return false

            case .keyDown:
                if isVoiceHotkeyPressed && activeVoiceKeyCode == 0x3F && !isFNKey {
                    VoiceHotkeyBridgeClient.shared.sendHotkeyEvent(
                        kind: .cancel,
                        shortcutKind: activeVoiceShortcutKind,
                        hasCtrl: activeVoiceShortcutKind == .voiceInputWithAI,
                        timestamp: event.timestamp
                    )
                    return false
                }
                if isFNKey && primaryIsFN && eventModsRaw == primary.normalizedModifiersRawValue && !isVoiceHotkeyPressed {
                    isVoiceHotkeyPressed = true
                    activeVoiceShortcutKind = .voiceInput
                    activeVoiceKeyCode = 0x3F
                    VoiceHotkeyBridgeClient.shared.sendHotkeyEvent(
                        kind: .press,
                        shortcutKind: .voiceInput,
                        hasCtrl: false,
                        timestamp: event.timestamp
                    )
                    return true
                }
                return false

            case .keyUp:
                if isVoiceHotkeyPressed && activeVoiceKeyCode == 0x3F && isFNKeyByCode {
                    let kind = activeVoiceShortcutKind
                    isVoiceHotkeyPressed = false
                    VoiceHotkeyBridgeClient.shared.sendHotkeyEvent(
                        kind: .release,
                        shortcutKind: kind,
                        hasCtrl: kind == .voiceInputWithAI,
                        timestamp: event.timestamp
                    )
                }
                return false

            default:
                return false
            }
        }

        // 2. 单独 Control 键分支（keyCode == 0xFFFF）
        if primary.keyCode == 0xFFFF {
            switch event.type {
            case .flagsChanged:
                if hasCtrl && eventMods == .control && !isVoiceHotkeyPressed {
                    isVoiceHotkeyPressed = true
                    activeVoiceShortcutKind = .voiceInput
                    activeVoiceKeyCode = 0xFFFF
                    VoiceHotkeyBridgeClient.shared.sendHotkeyEvent(
                        kind: .press,
                        shortcutKind: .voiceInput,
                        hasCtrl: false,
                        timestamp: event.timestamp
                    )
                } else if !hasCtrl && isVoiceHotkeyPressed && activeVoiceKeyCode == 0xFFFF {
                    isVoiceHotkeyPressed = false
                    VoiceHotkeyBridgeClient.shared.sendHotkeyEvent(
                        kind: .release,
                        shortcutKind: .voiceInput,
                        hasCtrl: false,
                        timestamp: event.timestamp
                    )
                }
            case .keyDown:
                if isVoiceHotkeyPressed && activeVoiceKeyCode == 0xFFFF && event.keyCode != 0x3B && event.keyCode != 0x3E {
                    VoiceHotkeyBridgeClient.shared.sendHotkeyEvent(
                        kind: .cancel,
                        shortcutKind: .voiceInput,
                        hasCtrl: false,
                        timestamp: event.timestamp
                    )
                }
            default:
                break
            }
            return false
        }

        // 3. 普通快捷键分支（如 Option+V）
        let modsWithoutCtrl = eventMods.intersection([.command, .shift, .option]).rawValue
        let targetModsWithoutCtrl = primary.normalizedModifiersRawValue & ~VoiceShortcutBinding.controlModifierMask

        if event.type == .keyDown && event.keyCode == primary.keyCode && modsWithoutCtrl == targetModsWithoutCtrl {
            if !isVoiceHotkeyPressed {
                let kind: VoiceHotkeyShortcutKind = hasCtrl ? .voiceInputWithAI : .voiceInput
                isVoiceHotkeyPressed = true
                activeVoiceShortcutKind = kind
                activeVoiceKeyCode = primary.keyCode
                VoiceHotkeyBridgeClient.shared.sendHotkeyEvent(
                    kind: .press,
                    shortcutKind: kind,
                    hasCtrl: hasCtrl,
                    timestamp: event.timestamp
                )
            }
            return true
        }

        if event.type == .keyUp && isVoiceHotkeyPressed && event.keyCode == activeVoiceKeyCode {
            let kind = activeVoiceShortcutKind
            isVoiceHotkeyPressed = false
            VoiceHotkeyBridgeClient.shared.sendHotkeyEvent(
                kind: .release,
                shortcutKind: kind,
                hasCtrl: kind == .voiceInputWithAI,
                timestamp: event.timestamp
            )
            return false
        }

        return false
    }

    /// 独立 Shift：有汉字候选时上屏原始英文且保持中文；否则交给 Rime 切中英文。
    private func handleFlagsChanged(
        _ event: NSEvent,
        client: IMKTextInput & NSObjectProtocol
    ) -> Bool {
        let previous = lastModifiers
        let current = event.modifierFlags
        lastModifiers = current
        let shiftWas = previous.contains(.shift)
        let shiftNow = current.contains(.shift)
        guard shiftWas != shiftNow else { return false }
        if shiftNow {
            shiftUsedAsModifier = false
            return false
        }

        defer { shiftUsedAsModifier = false }
        guard !shiftUsedAsModifier else { return false }

        let engine = RimeEngine.shared
        let candidates = engine.snapshot()?.candidates.map(\.text) ?? []
        if RimeKeyMapping.shouldCommitRawInputOnStandaloneShift(
            isASCIIMode: engine.option("ascii_mode"),
            candidates: candidates
        ) {
            guard let rawInput = engine.takeRawInput(), !rawInput.isEmpty else { return false }
            client.insertText(rawInput, replacementRange: Self.notFoundRange)
            return true
        }

        _ = engine.processKey(keysym: RimeKeyMapping.XK_Shift_L, modifiers: 0)
        _ = engine.processKey(
            keysym: RimeKeyMapping.XK_Shift_L,
            modifiers: RimeKeyMapping.shiftMask | RimeKeyMapping.releaseMask
        )
        return false
    }

    // MARK: - 状态同步（上屏 + 组字区 + 候选窗）

    private func syncState(with client: IMKTextInput & NSObjectProtocol) {
        let engine = RimeEngine.shared
        if let commit = engine.consumeCommit(), !commit.isEmpty {
            client.insertText(commit, replacementRange: Self.notFoundRange)
        }

        let state = engine.snapshot()
        let preedit = state?.preedit ?? ""
        guard !preedit.isEmpty else {
            clearMarkedText(of: client)
            QechoPanels.candidateWindow?.hide()
            return
        }

        let marked = NSAttributedString(
            string: preedit,
            attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue]
        )
        let cursor = RimeKeyMapping.utf16Offset(fromUTF8Offset: state?.cursorUTF8 ?? 0, in: preedit)
        client.setMarkedText(
            marked,
            selectionRange: NSRange(location: cursor, length: 0),
            replacementRange: Self.notFoundRange
        )

        updateCandidateWindow(state: state, client: client)
    }

    /// 用自绘候选窗渲染当前候选，跟随组字光标定位
    private func updateCandidateWindow(
        state: RimeEngine.CompositionState?,
        client: IMKTextInput & NSObjectProtocol
    ) {
        guard let window = QechoPanels.candidateWindow else { return }
        guard let state, !state.candidates.isEmpty else {
            window.hide()
            return
        }
        let items = state.candidates.map { CandidateItem(text: $0.text, comment: $0.comment) }
        window.update(
            items: items,
            highlightedIndex: state.highlightedIndex,
            appearance: IMESettingsCoordinator.shared.currentAppearance,
            near: caretScreenRect(client: client)
        )
    }

    /// 取组字区首字符的屏幕矩形；宿主不支持时回退鼠标位置
    private func caretScreenRect(client: IMKTextInput & NSObjectProtocol) -> NSRect {
        var lineRect = NSRect.zero
        _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &lineRect)
        if lineRect.width > 0 || lineRect.height > 0 {
            return lineRect
        }
        let mouse = NSEvent.mouseLocation
        return NSRect(x: mouse.x, y: mouse.y, width: 1, height: 16)
    }

    /// 候选窗点击选字：当前页内序号 index
    private func selectCandidateByClick(_ index: Int) {
        let engine = RimeEngine.shared
        let candidateState = engine.snapshot()
        let rawInput = engine.rawInput()
        guard engine.selectCandidate(onCurrentPage: index) else { return }
        if let candidateState {
            recordCandidateSelection(
                state: candidateState,
                rawInput: rawInput,
                selectedIndex: index,
                source: .mouse
            )
        }
        if let client = client() {
            syncState(with: client)
        }
    }

    private func recordCandidateSelection(
        state: RimeEngine.CompositionState,
        rawInput: String,
        selectedIndex: Int,
        source: CandidateSelectionSource
    ) {
        guard IMESettingsCoordinator.shared.recordsCandidateUsage,
              state.candidates.indices.contains(selectedIndex) else { return }
        CandidateLearningStore.shared.recordSelection(
            schemaId: RimeEngine.shared.currentSchemaId() ?? IMESchema.mixed.rawValue,
            inputCode: rawInput,
            candidates: state.candidates.map(\.text),
            selectedIndex: selectedIndex,
            pageNumber: state.pageNumber,
            dynamicRankingEnabled: IMESettingsCoordinator.shared.currentUserDictEnabled,
            source: source
        )
    }

    private func clearMarkedText(of client: IMKTextInput & NSObjectProtocol) {
        client.setMarkedText(
            "",
            selectionRange: NSRange(location: 0, length: 0),
            replacementRange: Self.notFoundRange
        )
    }

    private func flushRawInput(to client: IMKTextInput & NSObjectProtocol) {
        if let raw = RimeEngine.shared.takeRawInput(), !raw.isEmpty {
            client.insertText(raw, replacementRange: Self.notFoundRange)
        }
        clearMarkedText(of: client)
    }

    // MARK: - 系统要求提交（焦点切换 / 应用主动 commit）

    override func commitComposition(_ sender: Any!) {
        guard let client = sender as? IMKTextInput & NSObjectProtocol else { return }
        flushRawInput(to: client)
        QechoPanels.candidateWindow?.hide()
    }

    // MARK: - 输入法菜单（菜单栏输入源下拉，结构参考主流中文输入法）

    override func menu() -> NSMenu! {
        let menu = NSMenu(title: "Qecho")

        let settingsItem = NSMenuItem(
            title: Self.localized("ime.menu.openSettings"),
            action: #selector(openMainAppSettings(_:)),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())

        let currentSchema = RimeEngine.shared.currentSchemaId()
        for schema in IMESchema.allCases {
            let item = NSMenuItem(
                title: Self.localized(schema.displayNameKey),
                action: #selector(selectSchemaFromMenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = schema.rawValue
            item.state = schema.rawValue == currentSchema ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())

        let asciiOn = RimeEngine.shared.option("ascii_mode")
        let asciiItem = NSMenuItem(
            title: Self.localized(asciiOn ? "ime.menu.switchToChinese" : "ime.menu.switchToEnglish"),
            action: #selector(toggleAsciiMode(_:)),
            keyEquivalent: ""
        )
        asciiItem.target = self
        menu.addItem(asciiItem)

        let fullShapeItem = NSMenuItem(
            title: Self.localized("ime.menu.fullShape"),
            action: #selector(toggleFullShape(_:)),
            keyEquivalent: ""
        )
        fullShapeItem.target = self
        fullShapeItem.state = RimeEngine.shared.option("full_shape") ? .on : .off
        menu.addItem(fullShapeItem)

        menu.addItem(.separator())

        // 允许用户在输入法菜单中直接开关「全局监听语音快捷键」
        IMESettingsCoordinator.shared.applyIfNeeded()
        let globalVoiceItem = NSMenuItem(
            title: Self.localized("ime.menu.globalVoiceHotkey"),
            action: #selector(toggleGlobalVoiceHotkey(_:)),
            keyEquivalent: ""
        )
        globalVoiceItem.target = self
        globalVoiceItem.state = IMESettingsCoordinator.shared.currentGlobalVoiceHotkeyEnabled ? .on : .off
        menu.addItem(globalVoiceItem)

        return menu
    }

    @objc private func openMainAppSettings(_ sender: Any?) {
        MainAppLauncher.shared.openMainAppSettings()
    }

    @objc private func toggleGlobalVoiceHotkey(_ sender: Any?) {
        IMESettingsCoordinator.shared.toggleGlobalVoiceHotkeyFromMenu()
    }

    @objc private func selectSchemaFromMenu(_ sender: Any?) {
        guard let rawValue = Self.menuItem(from: sender)?.representedObject as? String,
              let schema = IMESchema(rawValue: rawValue) else { return }
        IMESettingsCoordinator.shared.schemaChangedFromMenu(schema)
        if let client = client() {
            syncState(with: client)
        }
    }

    @objc private func toggleAsciiMode(_ sender: Any?) {
        let engine = RimeEngine.shared
        engine.setOption("ascii_mode", value: !engine.option("ascii_mode"))
    }

    @objc private func toggleFullShape(_ sender: Any?) {
        let engine = RimeEngine.shared
        engine.setOption("full_shape", value: !engine.option("full_shape"))
    }

    /// IMKit 菜单动作的 sender 可能是 NSMenuItem，也可能是带 IMKCommandMenuItem 的字典
    private static func menuItem(from sender: Any?) -> NSMenuItem? {
        if let item = sender as? NSMenuItem {
            return item
        }
        if let info = sender as? [String: Any] {
            return info["IMKCommandMenuItem"] as? NSMenuItem
        }
        return nil
    }

    private static func localized(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    }

    // MARK: - 语音上屏（VoiceCommitServer 调用）

    /// 语音文本上屏：先落掉进行中的组字，避免 marked text 与插入内容交错
    func commitVoiceText(_ text: String) -> Bool {
        guard let client = client() else { return false }
        if RimeEngine.shared.ready, RimeEngine.shared.isComposing {
            RimeEngine.shared.clearComposition()
            clearMarkedText(of: client)
            QechoPanels.candidateWindow?.hide()
        }
        client.insertText(text, replacementRange: Self.notFoundRange)
        return true
    }

    /// 通过 IMKit 原生通道读取当前活跃输入框的整段文本与选区（支持 Safari/Chrome/原生控件，无需辅助功能权限）
    func readInputContext(maxLength: Int) -> InputContextReadReply {
        guard let client = client() else {
            return InputContextReadReply(
                ok: false, reason: "no-active-client", text: nil,
                windowLocation: 0, selectionLocation: 0, selectionLength: 0, selectedText: nil
            )
        }

        let sel = client.selectedRange()
        let hasValidSelection = sel.location != NSNotFound && sel.location >= 0 && sel.length >= 0
        let safeSelLoc = hasValidSelection ? sel.location : 0
        let safeSelLen = hasValidSelection ? sel.length : 0

        var selectedText: String? = nil
        if safeSelLen > 0 {
            if let attr = client.attributedSubstring(from: NSRange(location: safeSelLoc, length: safeSelLen)),
               !attr.string.isEmpty {
                selectedText = attr.string
            }
        }

        let totalLen = client.length()
        let hasValidLength = totalLen != NSNotFound && totalLen > 0

        var windowLocation = 0
        var windowText: String? = nil

        if hasValidLength {
            let clampedMax = max(1, maxLength)
            if totalLen <= clampedMax {
                windowLocation = 0
                windowText = client.attributedSubstring(from: NSRange(location: 0, length: totalLen))?.string
            } else {
                let anchor = hasValidSelection ? min(safeSelLoc + safeSelLen, totalLen) : totalLen
                let start = max(0, anchor - clampedMax)
                let len = min(clampedMax, totalLen - start)
                windowLocation = start
                windowText = client.attributedSubstring(from: NSRange(location: start, length: len))?.string
            }
        } else if hasValidSelection && safeSelLoc > 0 {
            // 部分浏览器控件 length() 返回 0，但仍支持按光标前区间读取 attributedSubstring
            let start = max(0, safeSelLoc - max(1, maxLength))
            let len = safeSelLoc - start
            if len > 0 {
                windowLocation = start
                windowText = client.attributedSubstring(from: NSRange(location: start, length: len))?.string
            }
        }

        let hasContent = (windowText?.isEmpty == false) || (selectedText?.isEmpty == false)
        guard hasContent else {
            return InputContextReadReply(
                ok: false, reason: "empty-or-unsupported", text: nil,
                windowLocation: 0, selectionLocation: safeSelLoc, selectionLength: safeSelLen, selectedText: nil
            )
        }

        return InputContextReadReply(
            ok: true,
            reason: nil,
            text: windowText,
            windowLocation: windowLocation,
            selectionLocation: safeSelLoc,
            selectionLength: safeSelLen,
            selectedText: selectedText
        )
    }

    /// 通过 IMKit 原生通道回删并替换指定区间文本（replacement 可为空，表示纯回删）
    func replaceText(in range: NSRange, with replacement: String) -> Bool {
        guard let client = client() else { return false }
        if RimeEngine.shared.ready, RimeEngine.shared.isComposing {
            RimeEngine.shared.clearComposition()
            clearMarkedText(of: client)
            QechoPanels.candidateWindow?.hide()
        }

        let oldSnippet: String? = range.length > 0
            ? client.attributedSubstring(from: range)?.string
            : nil

        client.insertText(replacement, replacementRange: range)

        // 若宿主支持 attributedSubstring 且替换后原文本原封不动、光标也没有落到预期位置，
        // 说明宿主（如某些 contenteditable 网页编辑器）忽略了非 NSNotFound 的 replacementRange，
        // 返回 false 让主 App 自动走退格/全选粘贴回写路径。
        if range.length > 0, let oldSnippet, oldSnippet != replacement {
            let expectedCursor = range.location + (replacement as NSString).length
            let newSel = client.selectedRange()
            if newSel.location != NSNotFound && newSel.location != expectedCursor {
                if let afterSnippet = client.attributedSubstring(from: range)?.string,
                   afterSnippet == oldSnippet {
                    return false
                }
            }
        }
        return true
    }
}
