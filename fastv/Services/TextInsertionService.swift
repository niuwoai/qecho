//
//  TextInsertionService.swift
//  fastv
//
//  Created by rocky on 2025/11/19.
//

import Foundation
import AppKit
import ApplicationServices
import os

/// 文本插入服务
/// 
/// 重要说明：
/// 此服务使用剪贴板 + Cmd+V 的方式将文本插入到当前激活的输入框。
/// 为了避免插入错误的内容，我们：
/// 1. 先清空剪贴板
/// 2. 设置新内容并验证
/// 3. 等待足够时间确保剪贴板稳定
/// 4. 发送 Cmd+V 粘贴命令
class TextInsertionService {
    static let shared = TextInsertionService()
    
    private init() {}
    
    // 串行上屏队列：忙时排队，避免整段文字被静默丢弃
    private struct State {
        var queue = TextInsertionQueue()
        var insertionCount = 0
        var lastInsertedText: String?
    }
    private let lock = OSAllocatedUnfairLock(initialState: State())
    // 以下两项只在主线程读写。
    private var originalItems: [NSPasteboardItem] = []
    private var pendingRestores: [Int: ([NSPasteboardItem], Int)] = [:]
    private var outstandingCompletions: [() -> Void] = []

    /// 粘贴前快照、内容不符则不粘贴；粘贴后仅在剪贴板仍未被他人修改时恢复。
    static let restoreDelay: TimeInterval = 0.6
    static let maximumSetAttempts = 3

    static func shouldRestore(changeCount: Int, ownedChangeCount: Int) -> Bool {
        changeCount == ownedChangeCount
    }
    
    /// 将文本插入到当前激活的输入框
    /// - Parameter text: 要插入的文本
    /// completion 在本次（及此前排队）文本完成上屏与剪贴板恢复后调用。
    func insertText(_ text: String, completion: (() -> Void)? = nil) {
        // 确保文本不为空
        guard !text.isEmpty else {
            print("⚠️ [TextInsertionService] 文本为空，跳过插入")
            return
        }
        
        if let completion { outstandingCompletions.append(completion) }
        // 忙时排队而不是丢弃
        let outcome = lock.withLock { state -> (startNow: Bool, operationId: Int) in
            let startNow = state.queue.enqueue(text)
            if startNow { state.insertionCount += 1 }
            return (startNow, state.insertionCount)
        }
        guard outcome.startNow else {
            print("⏳ [TextInsertionService] 上一次上屏未结束，已排队 \(text.count) 个字符")
            return
        }
        let currentCount = outcome.operationId
        
        print("═══════════════════════════════════════════════════════")
        print("📝 [TextInsertionService] 开始插入操作 #\(currentCount)")
        print("📝 [TextInsertionService] 文本长度: \(text.count) 字符")
        print("═══════════════════════════════════════════════════════")
        
        // 直接在当前线程执行（避免死锁）
        // 如果不在主线程，切换到主线程
        if Thread.isMainThread {
            performTextInsertionSafely(text, operationId: currentCount)
            finishInsertion(text: text, operationId: currentCount)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.performTextInsertionSafely(text, operationId: currentCount)
                self?.finishInsertion(text: text, operationId: currentCount)
            }
        }
    }
    
    private func finishInsertion(text: String, operationId: Int) {
        // 等剪贴板恢复完成后再开始下一笔，避免把上一笔的语音文本当成“原始剪贴板”。
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreDelay + 0.05) { [weak self] in
            guard let self = self else { return }
            let outcome = self.lock.withLock { state -> (next: String?, operationId: Int) in
                state.lastInsertedText = text
                let next = state.queue.finish()
                if next != nil { state.insertionCount += 1 }
                return (next, state.insertionCount)
            }
            let next = outcome.next
            let nextCount = outcome.operationId
            print("✅ [TextInsertionService] 插入操作 #\(operationId) 完成")
            print("═══════════════════════════════════════════════════════")
            if let next {
                print("▶️ [TextInsertionService] 继续发送排队文本 #\(nextCount)，长度 \(next.count)")
                self.performTextInsertionSafely(next, operationId: nextCount)
                self.finishInsertion(text: next, operationId: nextCount)
            } else {
                let completions = self.outstandingCompletions
                self.outstandingCompletions = []
                completions.forEach { $0() }
            }
        }
    }
    
    /// 安全地执行文本插入（必须在主线程调用）
    private func performTextInsertionSafely(_ text: String, operationId: Int) {
        let pasteboard = NSPasteboard.general

        // 保存完整剪贴板项，而不只是文本长度；恢复时不能破坏图片、文件等其他类型。
        let saved: [NSPasteboardItem] = pasteboard.pasteboardItems?.map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        } ?? []
        originalItems = saved

        var ownedChangeCount = pasteboard.changeCount
        var verified = false
        for attempt in 1...Self.maximumSetAttempts {
            pasteboard.clearContents()
            guard pasteboard.setString(text, forType: .string) else {
                Thread.sleep(forTimeInterval: 0.03)
                continue
            }
            Thread.sleep(forTimeInterval: 0.03)
            ownedChangeCount = pasteboard.changeCount
            if pasteboard.string(forType: .string) == text {
                verified = true
                break
            }
            print("⚠️ [#\(operationId)] 剪贴板校验失败，第 \(attempt)/\(Self.maximumSetAttempts) 次")
            Thread.sleep(forTimeInterval: 0.03)
        }
        guard verified else {
            print("❌ [#\(operationId)] 剪贴板无法稳定写入本次文本，已取消粘贴并恢复原内容")
            pasteboard.clearContents()
            if !saved.isEmpty { pasteboard.writeObjects(saved as [NSPasteboardWriting]) }
            return
        }

        print("⌨️ [#\(operationId)] 发送 Cmd+V（一次粘贴提交 \(text.count) 个字符）...")
        sendPasteCommand()
        lock.withLock { $0.lastInsertedText = text }
        // 按操作号保存恢复内容，短时间连续插入也不会互相覆盖。
        pendingRestores[operationId] = (originalItems, ownedChangeCount)
        originalItems = []
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreDelay) { [weak self] in
            self?.restoreOriginalItems(operationId: operationId)
        }
    }

    /// 只有剪贴板仍归本次操作时才恢复；用户在这期间复制了新内容就不覆盖。
    private func restoreOriginalItems(operationId: Int) {
        guard let (saved, expectedChangeCount) = pendingRestores.removeValue(forKey: operationId) else { return }
        let pasteboard = NSPasteboard.general
        guard Self.shouldRestore(changeCount: pasteboard.changeCount, ownedChangeCount: expectedChangeCount) else {
            print("ℹ️ [TextInsertionService] 剪贴板已被其他操作更新，跳过恢复")
            return
        }
        pasteboard.clearContents()
        if !saved.isEmpty {
            pasteboard.writeObjects(saved as [NSPasteboardWriting])
        }
    }
    
    /// 发送粘贴命令 (Cmd+V)
    private func sendPasteCommand() {
        // 使用 hidSystemState 而不是 combinedSessionState
        // hidSystemState 更底层，更可靠
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            print("❌ [TextInsertionService] 无法创建事件源")
            return
        }
        
        // 创建按键事件
        guard let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: true),
              let vDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true),
              let vUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false),
              let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: false) else {
            print("❌ [TextInsertionService] 无法创建按键事件")
            return
        }
        
        // 设置 Command 修饰键标志
        cmdDown.flags = .maskCommand
        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        cmdUp.flags = [] // 释放时清除所有修饰键
        
        // 使用 cghidEventTap 发送事件（最底层的方式）
        // 按顺序发送：Command按下 -> V按下 -> V释放 -> Command释放
        cmdDown.post(tap: .cghidEventTap)
        usleep(10000) // 10ms
        
        vDown.post(tap: .cghidEventTap)
        usleep(10000) // 10ms
        
        vUp.post(tap: .cghidEventTap)
        usleep(10000) // 10ms
        
        cmdUp.post(tap: .cghidEventTap)
    }
    
    /// 获取最后插入的文本（用于调试）
    func getLastInsertedText() -> String? {
        lock.withLock { $0.lastInsertedText }
    }
    
    /// 检查是否有辅助功能权限
    static func checkAccessibilityPermission() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
    
    /// 请求辅助功能权限
    static func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
}
