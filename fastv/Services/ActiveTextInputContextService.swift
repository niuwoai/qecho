//
//  ActiveTextInputContextService.swift
//  fastv
//
//  Created on 2026/05/24.
//

import Foundation
import AppKit
import ApplicationServices

struct ActiveTextInputTextAnalyzer {
    /// 上下文回改的目标范围
    enum RewriteTargetScope: Equatable {
        case recentSentence
        case currentParagraph
        case fullInput
    }

    /// AI 指示“删除全部目标内容”时返回的哨兵标记，与空错误响应区分
    static let deleteMarker = "[[DELETE]]"

    static func looksLikeRewriteInstruction(_ text: String) -> Bool {
        let normalized = normalizeInstruction(text)
        guard !normalized.isEmpty else { return false }

        let directPrefixes = [
            "修改", "改一下", "改成", "改为", "改為", "改得", "改下", "改写", "改寫",
            "调整", "調整", "重写", "重寫", "重新写", "重新寫", "重新整理", "整理",
            "润色", "潤色", "优化", "優化", "替换", "替換", "修正", "纠正", "糾正",
            "精简", "精簡", "缩写", "縮寫", "扩写", "擴寫", "翻译", "翻譯", "译成", "譯成",
            "总结", "總結", "删掉", "刪掉", "删除", "刪除", "去掉", "撤销", "撤銷", "清空",
            "换个说法", "換個說法", "语气", "語氣", "正式一点", "正式一點", "口语一点", "口語一點",
            "礼貌一点", "禮貌一點", "简洁一点", "簡潔一點", "委婉一点", "委婉一點",
            "把上一句", "把这句", "把這句", "把刚才", "把剛才", "上一句", "这句话", "這句話",
            "把这段", "把這段", "这段", "這段", "整段", "把上面", "上面", "把内容", "把文字",
            "把这些", "把這些", "把全文", "全文", "全部改", "全部删", "全部刪", "整体调整", "整體調整",
            "rewrite", "replace", "change", "polish", "revise", "correct", "adjust",
            "rephrase", "translate", "summarize", "shorten", "expand", "delete", "remove", "fix", "make it"
        ]

        if directPrefixes.contains(where: { normalized.hasPrefix($0) }) {
            return true
        }

        // 处理礼貌引导词："帮我..." / "请..." / "给我..." / "麻烦..."
        let politeLeaders = ["请帮我", "請幫我", "帮我", "幫我", "麻烦帮我", "麻煩幫我", "麻烦", "麻煩", "给我", "給我", "请把", "請把", "请", "請", "please "]
        for leader in politeLeaders where normalized.hasPrefix(leader) {
            let remainder = String(normalized.dropFirst(leader.count))
            if directPrefixes.contains(where: { remainder.hasPrefix($0) }) {
                return true
            }
        }

        return false
    }

    /// 根据口述指令判断应读取并回改的范围：单句 / 整段 / 整个输入框
    static func preferredScope(for instruction: String) -> RewriteTargetScope {
        let normalized = normalizeInstruction(instruction)
        let sentenceKeywords = [
            "上一句", "这句", "這句", "刚才那句", "剛才那句", "最后一句", "最後一句",
            "last sentence", "this sentence", "previous sentence"
        ]
        if sentenceKeywords.contains(where: { normalized.contains($0) }) {
            return .recentSentence
        }

        let fullInputKeywords = [
            "全部", "全文", "整篇", "所有内容", "所有文字", "上面所有", "整个", "整個", "清空",
            "everything", "whole text", "entire text", "all of it"
        ]
        if fullInputKeywords.contains(where: { normalized.contains($0) }) {
            return .fullInput
        }

        // 默认按「当前整段」读取：网页评论框/聊天框/提示词框通常就是一整段，
        // 既能拿到完整上下文作为 AI 参照，又不会误改多段文档里不相关的其他段落。
        return .currentParagraph
    }

    static func normalizeRewriteResult(_ raw: String) -> (isDelete: Bool, text: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == deleteMarker {
            return (true, "")
        }
        return (false, trimmed)
    }

    /// 按当前目标范围计算要读取并替换的 UTF-16 区间
    static func targetRange(
        in text: String,
        cursorLocation: Int,
        scope: RewriteTargetScope,
        maxLength: Int
    ) -> CFRange? {
        switch scope {
        case .recentSentence:
            return recentSentenceRange(in: text, cursorLocation: cursorLocation, maxLength: maxLength)
        case .currentParagraph:
            return currentParagraphRange(in: text, cursorLocation: cursorLocation, maxLength: maxLength)
        case .fullInput:
            return fullInputRange(in: text, cursorLocation: cursorLocation, maxLength: maxLength)
        }
    }

    static func fullInputRange(in text: String, cursorLocation: Int, maxLength: Int) -> CFRange? {
        let textLength = text.utf16.count
        guard textLength > 0, maxLength > 0 else { return nil }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if textLength <= maxLength {
            return CFRange(location: 0, length: textLength)
        }
        let end = max(0, min(cursorLocation > 0 ? cursorLocation : textLength, textLength))
        var start = max(0, end - maxLength)
        start = alignToScalarBoundary(in: text, utf16Offset: start, direction: .forward)
        guard end > start else { return nil }
        return CFRange(location: start, length: end - start)
    }

    /// 提取光标所在的整段（按换行符分界）；若光标紧跟在换行之后，则取上一非空段落
    static func currentParagraphRange(in text: String, cursorLocation: Int, maxLength: Int) -> CFRange? {
        let textLength = text.utf16.count
        guard textLength > 0, maxLength > 0 else { return nil }

        let clampedCursor = max(0, min(cursorLocation, textLength))
        // 若光标在段中，向后扩展到本段末尾；若光标前仅有空白/换行，向前回退到上一段末尾
        var end = clampedCursor
        var scanForward = clampedCursor
        while scanForward < textLength {
            guard let ch = characterAt(in: text, utf16Offset: scanForward) else { break }
            if ch == "\n" || ch == "\r" { break }
            scanForward += ch.utf16.count
        }
        end = scanForward

        // 如果当前行完全空白（比如用户刚按了回车），回退到上一非空段落末尾
        var start = clampedCursor
        while start > 0 {
            let prev = characterBefore(in: text, utf16Offset: start)
            guard let ch = prev.character else { break }
            if ch == "\n" || ch == "\r" { break }
            start = prev.offset
        }

        if let currentSlice = substring(text, range: CFRange(location: start, length: end - start)),
           currentSlice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // 回退跳过换行与空白，找上一非空段
            var prevEnd = start
            while prevEnd > 0 {
                let prev = characterBefore(in: text, utf16Offset: prevEnd)
                guard let ch = prev.character,
                      String(ch).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    break
                }
                prevEnd = prev.offset
            }
            guard prevEnd > 0 else { return nil }
            end = prevEnd
            start = prevEnd
            while start > 0 {
                let prev = characterBefore(in: text, utf16Offset: start)
                guard let ch = prev.character else { break }
                if ch == "\n" || ch == "\r" { break }
                start = prev.offset
            }
        }

        start = trimLeadingWhitespace(in: text, utf16Start: start, utf16End: end)
        end = trimTrailingInlineWhitespace(in: text, utf16End: end)

        if end - start > maxLength {
            start = end - maxLength
            start = alignToScalarBoundary(in: text, utf16Offset: start, direction: .forward)
        }

        guard end > start else { return nil }
        return CFRange(location: start, length: end - start)
    }

    static func recentSentenceRange(in text: String, cursorLocation: Int, maxLength: Int) -> CFRange? {
        let textLength = text.utf16.count
        guard textLength > 0 else { return nil }

        var end = max(0, min(cursorLocation, textLength))
        end = trimTrailingInlineWhitespace(in: text, utf16End: end)
        guard end > 0 else { return nil }

        var start = 0
        var offset = 0
        for character in text {
            let nextOffset = offset + character.utf16.count
            if nextOffset > end { break }
            if isSentenceBoundary(character) {
                start = nextOffset
            }
            offset = nextOffset
        }

        start = trimLeadingWhitespace(in: text, utf16Start: start, utf16End: end)

        if end - start > maxLength {
            start = end - maxLength
            start = alignToScalarBoundary(in: text, utf16Offset: start, direction: .forward)
        }

        guard end > start else { return nil }
        return CFRange(location: start, length: end - start)
    }

    static func clamp(range: CFRange, upperBound: Int) -> CFRange {
        let location = max(0, min(range.location, upperBound))
        let length = max(0, min(range.length, upperBound - location))
        return CFRange(location: location, length: length)
    }

    static func substring(_ text: String, range: CFRange) -> String? {
        guard range.location >= 0,
              range.length >= 0,
              range.location + range.length <= text.utf16.count else {
            return nil
        }
        let start = String.Index(utf16Offset: range.location, in: text)
        let end = String.Index(utf16Offset: range.location + range.length, in: text)
        return String(text[start..<end])
    }

    static func replacing(in text: String, range: CFRange, with replacement: String) -> String? {
        guard range.location >= 0,
              range.length >= 0,
              range.location + range.length <= text.utf16.count else {
            return nil
        }
        let start = String.Index(utf16Offset: range.location, in: text)
        let end = String.Index(utf16Offset: range.location + range.length, in: text)
        var newText = text
        newText.replaceSubrange(start..<end, with: replacement)
        return newText
    }

    static func referenceContextBeforeCursor(in text: String, cursorLocation: Int, maxLength: Int) -> String? {
        let textLength = text.utf16.count
        guard textLength > 0, maxLength > 0 else { return nil }

        var end = max(0, min(cursorLocation, textLength))
        end = trimTrailingInlineWhitespace(in: text, utf16End: end)
        guard end > 0 else { return nil }

        var start = max(0, end - maxLength)
        start = alignToScalarBoundary(in: text, utf16Offset: start, direction: .forward)
        start = trimLeadingWhitespace(in: text, utf16Start: start, utf16End: end)

        guard end > start,
              let context = substring(text, range: CFRange(location: start, length: end - start)) else {
            return nil
        }

        let trimmed = context.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizeInstruction(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "，", with: "")
            .replacingOccurrences(of: "。", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: ".", with: "")
    }

    private enum BoundaryDirection {
        case forward
        case backward
    }

    private static func alignToScalarBoundary(in text: String, utf16Offset: Int, direction: BoundaryDirection) -> Int {
        var offset = max(0, min(utf16Offset, text.utf16.count))
        while offset >= 0 && offset <= text.utf16.count {
            if String.Index(utf16Offset: offset, in: text).samePosition(in: text) != nil {
                return offset
            }
            offset += direction == .forward ? 1 : -1
        }
        return direction == .forward ? text.utf16.count : 0
    }

    private static func trimTrailingInlineWhitespace(in text: String, utf16End: Int) -> Int {
        var end = utf16End
        while end > 0 {
            let previous = characterBefore(in: text, utf16Offset: end)
            guard let character = previous.character,
                  character != "\n",
                  character != "\r",
                  String(character).trimmingCharacters(in: .whitespaces).isEmpty else {
                break
            }
            end = previous.offset
        }
        return end
    }

    private static func trimLeadingWhitespace(in text: String, utf16Start: Int, utf16End: Int) -> Int {
        var start = utf16Start
        while start < utf16End {
            guard let character = characterAt(in: text, utf16Offset: start),
                  String(character).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                break
            }
            start += character.utf16.count
        }
        return start
    }

    private static func characterBefore(in text: String, utf16Offset: Int) -> (character: Character?, offset: Int) {
        var offset = 0
        var previous: (Character?, Int) = (nil, 0)
        for character in text {
            let nextOffset = offset + character.utf16.count
            if nextOffset >= utf16Offset {
                return (character, offset)
            }
            previous = (character, offset)
            offset = nextOffset
        }
        return previous
    }

    private static func characterAt(in text: String, utf16Offset: Int) -> Character? {
        var offset = 0
        for character in text {
            if offset == utf16Offset {
                return character
            }
            offset += character.utf16.count
        }
        return nil
    }

    private static func isSentenceBoundary(_ character: Character) -> Bool {
        switch character {
        case "\n", "\r", "。", "！", "？", "；", ".", "!", "?", ";":
            return true
        default:
            return false
        }
    }
}

/// 读取并回写/回删当前焦点输入框的文本上下文（支持原生输入控件、IMKit 通道以及网页/Electron 富文本输入框）。
///
/// 三层读取策略：
/// 1. IMKit 原生通道（轻语输入法激活时，零闪烁、不碰剪贴板、无需辅助功能权限）
/// 2. Accessibility API（含 kAXSelectedText / kAXValue / kAXStringForRange）
/// 3. 网页/富文本兜底快照（无闪烁 Cmd+C 探测选区；明确改写指令时 Cmd+A + Cmd+C 读取整段，并完整恢复原剪贴板）
///
/// 四层回删/替换策略：
/// 1. IMKit `insertText(replacementRange:)` 原生回删替换
/// 2. Accessibility `kAXSelectedText` / `kAXValue` 直接回写
/// 3. Accessibility 选区 + 粘贴 / 退格
/// 4. 通用网页全选替换（Cmd+A + 粘贴/退格）或光标前回删（Backspace × N + 插入）
@MainActor
final class ActiveTextInputContextService {
    static let shared = ActiveTextInputContextService()

    enum SourceChannel {
        case inputMethod(windowLocation: Int)
        case accessibility(element: AXUIElement, supportsDirectRange: Bool)
        case clipboardSelection
        case clipboardFullInput
    }

    struct EditableContext {
        let channel: SourceChannel
        let fullText: String
        let targetText: String
        let targetRange: CFRange
        let selectionRange: CFRange
        let isSelectedText: Bool
        let scope: ActiveTextInputTextAnalyzer.RewriteTargetScope

        /// 目标区间是否紧贴在光标正前方（用于降级到逐字退格回删）
        var isImmediatelyBeforeCursor: Bool {
            selectionRange.length == 0 && (targetRange.location + targetRange.length == selectionRange.location)
        }

        /// 目标区间是否覆盖了已读取的整段输入框内容
        var coversFullText: Bool {
            targetRange.location == 0 && targetRange.length == fullText.utf16.count
        }
    }

    private static let maxBackDeleteCharacterCount = 120

    private init() {}

    /// 兼容旧接口：捕获当前焦点输入框最近一句或选中文本
    func captureRecentEditableContext(maxSentenceLength: Int = 800) -> EditableContext? {
        captureEditableContext(
            forSpokenInstruction: "修改上一句",
            allowClipboardFallback: false,
            maxLength: maxSentenceLength
        )
    }

    /// 捕获当前焦点输入框中可供 AI 参照与回改的上下文（支持选中文本、整段、整框与网页输入框）
    func captureEditableContext(
        forSpokenInstruction spokenText: String,
        allowClipboardFallback: Bool = true,
        maxLength: Int = 4000
    ) -> EditableContext? {
        let scope = ActiveTextInputTextAnalyzer.preferredScope(for: spokenText)
        let isRewrite = looksLikeRewriteInstruction(spokenText)

        // 1. 优先尝试 IMKit 原生通道（轻语输入法激活时）
        if let imeContext = captureFromInputMethod(scope: scope, maxLength: maxLength) {
            return imeContext
        }

        // 2. 尝试 Accessibility API（增强支持浏览器 AXSelectedText 与 AXStringForRange）
        if let axContext = captureFromAccessibility(scope: scope, maxLength: maxLength) {
            return axContext
        }

        // 3. 网页 / Electron / contenteditable 富文本兜底（需辅助功能权限发送 Cmd+C / Cmd+A）
        guard allowClipboardFallback, TextInsertionService.checkAccessibilityPermission() else {
            return nil
        }
        return captureViaClipboardSnapshot(allowSelectAll: isRewrite, maxLength: maxLength)
    }

    func captureShortReferenceContext(maxLength: Int = 400) -> String? {
        // 优先走 IMKit 原生通道（网页中同样零闪烁拿到光标前整段参照）
        if let reply = InputMethodBridgeService.shared.readInputContext(maxLength: maxLength),
           let fullText = reply.text, !fullText.isEmpty {
            let relativeCursor = max(0, min(reply.selectionLocation - reply.windowLocation, fullText.utf16.count))
            let cursor = relativeCursor > 0 ? relativeCursor : fullText.utf16.count
            if let ref = ActiveTextInputTextAnalyzer.referenceContextBeforeCursor(
                in: fullText, cursorLocation: cursor, maxLength: maxLength
            ) {
                return ref
            }
        }

        guard let focusedElement = focusedUIElement(),
              let fullText = readAXText(from: focusedElement, maxLength: maxLength) else {
            return nil
        }

        let textLength = fullText.utf16.count
        let selection = selectedTextRange(from: focusedElement) ?? CFRange(location: textLength, length: 0)
        let safeSelection = ActiveTextInputTextAnalyzer.clamp(range: selection, upperBound: textLength)
        return ActiveTextInputTextAnalyzer.referenceContextBeforeCursor(
            in: fullText,
            cursorLocation: safeSelection.location,
            maxLength: maxLength
        )
    }

    /// 回删并替换目标内容（isDelete == true 时执行纯回删）
    func replaceTarget(
        in context: EditableContext,
        with replacement: String,
        isDelete: Bool = false
    ) -> Bool {
        let cleanReplacement = isDelete ? "" : replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isDelete || !cleanReplacement.isEmpty else { return false }

        switch context.channel {
        case .inputMethod(let windowLocation):
            let docLocation = windowLocation + context.targetRange.location
            let docLength = context.targetRange.length
            if InputMethodBridgeService.shared.replaceRangeViaInputMethod(
                location: docLocation,
                length: docLength,
                replacement: cleanReplacement
            ) {
                print("✅ [ActiveTextInputContextService] 已通过 IMKit 原生通道回删并替换（len=\(docLength) → \(cleanReplacement.count)）")
                return true
            }
            // IMKit replacementRange 被部分网页编辑器忽略时，自动降级到全选粘贴 / 退格回删
            return applyWebCompatibleReplacement(in: context, with: cleanReplacement, isDelete: isDelete)

        case .accessibility(let element, let supportsDirectRange):
            // 选中文本先尝试直接写 kAXSelectedTextAttribute（对浏览器/Electron 兼容性高于重写整个 kAXValue）
            if context.isSelectedText {
                let selectedResult = AXUIElementSetAttributeValue(
                    element,
                    kAXSelectedTextAttribute as CFString,
                    cleanReplacement as CFTypeRef
                )
                if selectedResult == .success {
                    return true
                }
            }

            if supportsDirectRange,
               let newText = ActiveTextInputTextAnalyzer.replacing(
                    in: context.fullText,
                    range: context.targetRange,
                    with: cleanReplacement
               ) {
                let setValueResult = AXUIElementSetAttributeValue(
                    element,
                    kAXValueAttribute as CFString,
                    newText as CFTypeRef
                )
                if setValueResult == .success {
                    let cursorLocation = context.targetRange.location + cleanReplacement.utf16.count
                    _ = setSelectedTextRange(CFRange(location: cursorLocation, length: 0), on: element)
                    return true
                }
                print("⚠️ [ActiveTextInputContextService] 回写 AXValue 失败: \(setValueResult.rawValue)，尝试选区/退格兜底")
            }

            if supportsDirectRange && setSelectedTextRange(context.targetRange, on: element) {
                return replaceCurrentSelection(with: cleanReplacement, isDelete: isDelete)
            }

            return applyWebCompatibleReplacement(in: context, with: cleanReplacement, isDelete: isDelete)

        case .clipboardSelection:
            return replaceCurrentSelection(with: cleanReplacement, isDelete: isDelete)

        case .clipboardFullInput:
            return selectAllAndReplace(with: cleanReplacement, isDelete: isDelete)
        }
    }

    func selectTarget(in context: EditableContext) -> Bool {
        switch context.channel {
        case .accessibility(let element, let supportsDirectRange):
            guard supportsDirectRange else { return false }
            return setSelectedTextRange(context.targetRange, on: element)
        case .clipboardSelection:
            return true
        case .clipboardFullInput:
            sendKeyChord(virtualKey: 0x00, flags: .maskCommand) // Cmd+A
            usleep(35_000)
            return true
        case .inputMethod:
            return false
        }
    }

    func looksLikeRewriteInstruction(_ text: String) -> Bool {
        ActiveTextInputTextAnalyzer.looksLikeRewriteInstruction(text)
    }

    // MARK: - Tier 1: IMKit 读取

    private func captureFromInputMethod(
        scope: ActiveTextInputTextAnalyzer.RewriteTargetScope,
        maxLength: Int
    ) -> EditableContext? {
        guard let reply = InputMethodBridgeService.shared.readInputContext(maxLength: maxLength) else {
            return nil
        }

        if let selected = reply.selectedText,
           !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let full = reply.text ?? selected
            let relativeSelLoc: Int
            let relativeSelLen: Int
            if reply.text != nil {
                relativeSelLoc = max(0, min(reply.selectionLocation - reply.windowLocation, full.utf16.count))
                relativeSelLen = max(0, min(reply.selectionLength, full.utf16.count - relativeSelLoc))
            } else {
                relativeSelLoc = 0
                relativeSelLen = selected.utf16.count
            }
            let selRange = CFRange(location: relativeSelLoc, length: relativeSelLen)
            let baseLoc = reply.text != nil ? reply.windowLocation : reply.selectionLocation
            return EditableContext(
                channel: .inputMethod(windowLocation: baseLoc),
                fullText: full,
                targetText: selected,
                targetRange: selRange,
                selectionRange: selRange,
                isSelectedText: true,
                scope: scope
            )
        }

        guard let fullText = reply.text,
              !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let textLength = fullText.utf16.count
        let relativeLoc = max(0, min(reply.selectionLocation - reply.windowLocation, textLength))
        let safeSel = CFRange(
            location: relativeLoc,
            length: max(0, min(reply.selectionLength, textLength - relativeLoc))
        )

        guard let targetRange = ActiveTextInputTextAnalyzer.targetRange(
            in: fullText,
            cursorLocation: safeSel.location,
            scope: scope,
            maxLength: maxLength
        ),
              let targetText = ActiveTextInputTextAnalyzer.substring(fullText, range: targetRange),
              !targetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        return EditableContext(
            channel: .inputMethod(windowLocation: reply.windowLocation),
            fullText: fullText,
            targetText: targetText,
            targetRange: targetRange,
            selectionRange: safeSel,
            isSelectedText: false,
            scope: scope
        )
    }

    // MARK: - Tier 2: Accessibility 读取

    private func captureFromAccessibility(
        scope: ActiveTextInputTextAnalyzer.RewriteTargetScope,
        maxLength: Int
    ) -> EditableContext? {
        guard let focusedElement = focusedUIElement() else { return nil }

        // 先读整框文本（依次尝试 kAXValueAttribute 与 kAXStringForRangeParameterizedAttribute）
        if let fullText = readAXText(from: focusedElement, maxLength: maxLength),
           !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let textLength = fullText.utf16.count
            let selection = selectedTextRange(from: focusedElement) ?? CFRange(location: textLength, length: 0)
            let safeSelection = ActiveTextInputTextAnalyzer.clamp(range: selection, upperBound: textLength)

            if safeSelection.length > 0,
               let selectedText = ActiveTextInputTextAnalyzer.substring(fullText, range: safeSelection),
               !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return EditableContext(
                    channel: .accessibility(element: focusedElement, supportsDirectRange: true),
                    fullText: fullText,
                    targetText: selectedText,
                    targetRange: safeSelection,
                    selectionRange: safeSelection,
                    isSelectedText: true,
                    scope: scope
                )
            }

            if let targetRange = ActiveTextInputTextAnalyzer.targetRange(
                in: fullText,
                cursorLocation: safeSelection.location,
                scope: scope,
                maxLength: maxLength
            ),
               let targetText = ActiveTextInputTextAnalyzer.substring(fullText, range: targetRange),
               !targetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return EditableContext(
                    channel: .accessibility(element: focusedElement, supportsDirectRange: true),
                    fullText: fullText,
                    targetText: targetText,
                    targetRange: targetRange,
                    selectionRange: safeSelection,
                    isSelectedText: false,
                    scope: scope
                )
            }
        }

        // 部分网页富文本不暴露 kAXValue，但暴露 kAXSelectedTextAttribute
        if let selectedText = stringAttribute(kAXSelectedTextAttribute, from: focusedElement),
           !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let range = CFRange(location: 0, length: selectedText.utf16.count)
            return EditableContext(
                channel: .accessibility(element: focusedElement, supportsDirectRange: false),
                fullText: selectedText,
                targetText: selectedText,
                targetRange: range,
                selectionRange: range,
                isSelectedText: true,
                scope: scope
            )
        }

        return nil
    }

    private func readAXText(from element: AXUIElement, maxLength: Int) -> String? {
        if let value = stringAttribute(kAXValueAttribute, from: element), !value.isEmpty {
            return value
        }

        // Safari / Chromium 部分 AXTextArea 不返回 AXValue，但支持按范围读取 AXStringForRange
        var countObj: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &countObj) == .success,
              let countNumber = countObj as? NSNumber else {
            return nil
        }
        let total = countNumber.intValue
        guard total > 0 else { return nil }
        let readLen = min(total, maxLength)
        var cfRange = CFRange(location: total - readLen, length: readLen)
        guard let axRange = AXValueCreate(.cfRange, &cfRange) else { return nil }
        var textObj: AnyObject?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            axRange,
            &textObj
        )
        guard status == .success, let text = textObj as? String, !text.isEmpty else {
            return nil
        }
        return text
    }

    // MARK: - Tier 3: 网页 / 富文本通用剪贴板快照读取

    private func captureViaClipboardSnapshot(allowSelectAll: Bool, maxLength: Int) -> EditableContext? {
        let pasteboard = NSPasteboard.general
        let savedItems = snapshotPasteboardItems(pasteboard)
        defer { restorePasteboardItems(savedItems, to: pasteboard) }

        // 3a. 先无感探测是否已有选中文本（未选中时 Cmd+C 不会改变页面视觉与光标）
        let beforeCopy = pasteboard.changeCount
        sendKeyChord(virtualKey: 0x08, flags: .maskCommand) // Cmd+C
        usleep(75_000)

        if pasteboard.changeCount != beforeCopy,
           let copied = pasteboard.string(forType: .string),
           !copied.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = String(copied.prefix(maxLength))
            let range = CFRange(location: 0, length: trimmed.utf16.count)
            print("📋 [ActiveTextInputContextService] 网页兜底读取到选中文本（\(trimmed.count) 字）")
            return EditableContext(
                channel: .clipboardSelection,
                fullText: trimmed,
                targetText: trimmed,
                targetRange: range,
                selectionRange: range,
                isSelectedText: true,
                scope: .currentParagraph
            )
        }

        // 3b. 仅当口述内容明确为修改/润色/删除等指令时，执行 Cmd+A + Cmd+C 读取当前网页输入框整段内容
        guard allowSelectAll else { return nil }

        sendKeyChord(virtualKey: 0x00, flags: .maskCommand) // Cmd+A
        usleep(45_000)
        let beforeSelectAllCopy = pasteboard.changeCount
        sendKeyChord(virtualKey: 0x08, flags: .maskCommand) // Cmd+C
        usleep(85_000)

        let captured: String?
        if pasteboard.changeCount != beforeSelectAllCopy {
            captured = pasteboard.string(forType: .string)
        } else {
            captured = nil
        }

        // 立即用右方向键取消全选高亮，避免 AI 处理期间或失败时整框保持高亮
        sendKeyChord(virtualKey: 0x7C, flags: []) // Right Arrow
        usleep(20_000)

        guard let fullCopied = captured,
              !fullCopied.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let bounded = String(fullCopied.prefix(maxLength))
        let range = CFRange(location: 0, length: bounded.utf16.count)
        print("📋 [ActiveTextInputContextService] 网页兜底读取到整段输入框内容（\(bounded.count) 字）")
        return EditableContext(
            channel: .clipboardFullInput,
            fullText: bounded,
            targetText: bounded,
            targetRange: range,
            selectionRange: CFRange(location: bounded.utf16.count, length: 0),
            isSelectedText: false,
            scope: .fullInput
        )
    }

    // MARK: - 网页兼容回删与替换

    private func applyWebCompatibleReplacement(
        in context: EditableContext,
        with replacement: String,
        isDelete: Bool
    ) -> Bool {
        if context.isSelectedText {
            return replaceCurrentSelection(with: replacement, isDelete: isDelete)
        }
        if context.coversFullText {
            return selectAllAndReplace(with: replacement, isDelete: isDelete)
        }
        if context.isImmediatelyBeforeCursor {
            let charCount = context.targetText.count
            if charCount > 0 && charCount <= Self.maxBackDeleteCharacterCount {
                return backDeleteAndInsert(deleteCount: charCount, replacement: replacement, isDelete: isDelete)
            }
        }
        return false
    }

    private func replaceCurrentSelection(with replacement: String, isDelete: Bool) -> Bool {
        guard TextInsertionService.checkAccessibilityPermission() else { return false }
        if isDelete {
            sendKeyChord(virtualKey: 0x33, flags: []) // Backspace
            return true
        }
        TextInsertionService.shared.insertText(replacement)
        return true
    }

    private func selectAllAndReplace(with replacement: String, isDelete: Bool) -> Bool {
        guard TextInsertionService.checkAccessibilityPermission() else { return false }
        sendKeyChord(virtualKey: 0x00, flags: .maskCommand) // Cmd+A
        usleep(40_000)
        if isDelete {
            sendKeyChord(virtualKey: 0x33, flags: []) // Backspace
            return true
        }
        TextInsertionService.shared.insertText(replacement)
        return true
    }

    /// 模拟退格回删指定字符数，再写入调整后的文本
    private func backDeleteAndInsert(deleteCount: Int, replacement: String, isDelete: Bool) -> Bool {
        guard TextInsertionService.checkAccessibilityPermission() else { return false }
        guard let source = CGEventSource(stateID: .hidSystemState) else { return false }
        for _ in 0..<deleteCount {
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0x33, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: 0x33, keyDown: false) {
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
                usleep(3_000)
            }
        }
        usleep(20_000)
        if !isDelete && !replacement.isEmpty {
            if InputMethodBridgeService.shared.isQechoInputSourceSelected,
               InputMethodBridgeService.shared.commitViaInputMethod(replacement) {
                return true
            }
            TextInsertionService.shared.insertText(replacement)
        }
        return true
    }

    private func sendKeyChord(virtualKey: CGKeyCode, flags: CGEventFlags) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        usleep(8_000)
        up.post(tap: .cghidEventTap)
    }

    private func snapshotPasteboardItems(_ pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        pasteboard.pasteboardItems?.map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy
        } ?? []
    }

    private func restorePasteboardItems(_ items: [NSPasteboardItem], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        if !items.isEmpty {
            pasteboard.writeObjects(items as [NSPasteboardWriting])
        }
    }

    // MARK: - AX 底层辅助

    private func focusedUIElement() -> AXUIElement? {
        let systemElement = AXUIElementCreateSystemWide()
        var focused: AnyObject?
        let result = AXUIElementCopyAttributeValue(
            systemElement,
            kAXFocusedUIElementAttribute as CFString,
            &focused
        )
        guard result == .success else {
            print("⚠️ [ActiveTextInputContextService] 获取焦点元素失败: \(result.rawValue)")
            return nil
        }
        return focused.map { $0 as! AXUIElement }
    }

    private func stringAttribute(_ attribute: String, from element: AXUIElement) -> String? {
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success else { return nil }
        return value as? String
    }

    private func selectedTextRange(from element: AXUIElement) -> CFRange? {
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &value
        )
        guard result == .success,
              let axValue = value,
              AXValueGetType(axValue as! AXValue) == .cfRange else {
            return nil
        }

        var range = CFRange()
        let ok = AXValueGetValue(axValue as! AXValue, .cfRange, &range)
        return ok ? range : nil
    }

    private func setSelectedTextRange(_ range: CFRange, on element: AXUIElement) -> Bool {
        var mutableRange = range
        guard let axRange = AXValueCreate(.cfRange, &mutableRange) else { return false }
        let result = AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            axRange
        )
        return result == .success
    }
}
