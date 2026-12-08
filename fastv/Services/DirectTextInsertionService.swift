//
//  DirectTextInsertionService.swift
//  fastv
//
//  Created on 2025/12/07.
//

import Foundation
import AppKit
import ApplicationServices
import os

/// 直接文本插入服务
/// 
/// 使用 CGEvent 直接模拟键盘输入，不依赖剪贴板
/// 优点：
/// 1. 不会干扰用户的剪贴板内容
/// 2. 不会出现剪贴板竞争导致的错误内容
/// 3. 更接近真实的键盘输入行为
///
/// 实现原理：
/// 使用 CGEventKeyboardSetUnicodeString 将文本作为 Unicode 字符序列发送
/// 每次最多发送 20 个字符（macOS 限制），对于长文本分批发送
class DirectTextInsertionService {
    static let shared = DirectTextInsertionService()
    
    private init() {}
    
    // 串行上屏队列：忙时排队，避免整段文字被静默丢弃
    private struct State {
        var queue = TextInsertionQueue()
        var insertionCount = 0
        var consecutiveBatchFailures = 0
    }
    private let lock = OSAllocatedUnfairLock(initialState: State())
    
    // 每批发送的最大字符数（macOS CGEvent 限制）
    private let maxCharsPerEvent = 20

    /// 批次之间让出主线程，避免网页编辑器合并或丢弃连续合成按键。
    private let interBatchDelay: TimeInterval = 0.012
    
    // 批次间微延迟（毫秒），保留给单批内按下/抬起之间
    private let charDelay: UInt32 = 1000 // 1ms

    /// 连续批次失败达到此数后停止纯键盘重试，回退到一次剪贴板粘贴，避免主线程无限空转。
    private let maximumConsecutiveBatchFailures = 2

    /// 批次边界不能把 UTF-16 代理对拆给两个键盘事件，否则 emoji 等字符会损坏。
    static func batchEnd(characters: [UInt16], offset: Int, limit: Int) -> Int {
        guard offset < characters.count else { return characters.count }
        var end = min(offset + limit, characters.count)
        if end < characters.count, end > offset {
            let previous = characters[end - 1]
            let next = characters[end]
            if (0xD800...0xDBFF).contains(previous) && (0xDC00...0xDFFF).contains(next) {
                end -= 1
            }
        }
        return max(end, offset + 1)
    }
    
    /// 将文本直接插入到当前激活的输入框
    /// - Parameter text: 要插入的文本
    func insertText(_ text: String) {
        // 确保文本不为空
        guard !text.isEmpty else {
            print("⚠️ [DirectTextInsertionService] 文本为空，跳过插入")
            return
        }
        
        // 忙时排队而不是丢弃；正在发送的文本结束后按顺序继续
        let outcome = lock.withLock { state -> (startNow: Bool, operationId: Int) in
            let startNow = state.queue.enqueue(text)
            if startNow { state.insertionCount += 1 }
            return (startNow, state.insertionCount)
        }
        guard outcome.startNow else {
            print("⏳ [DirectTextInsertionService] 上一次上屏未结束，已排队 \(text.count) 个字符")
            return
        }
        let currentCount = outcome.operationId
        
        print("═══════════════════════════════════════════════════════")
        print("📝 [DirectTextInsertionService] 开始插入操作 #\(currentCount)")
        print("📝 [DirectTextInsertionService] 文本长度: \(text.count) 字符")
        print("═══════════════════════════════════════════════════════")
        
        // 在主线程执行
        if Thread.isMainThread {
            performDirectInsertion(text, operationId: currentCount)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.performDirectInsertion(text, operationId: currentCount)
            }
        }
    }
    
    /// 执行直接文本插入
    private func performDirectInsertion(_ text: String, operationId: Int) {
        // 创建事件源
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            print("❌ [DirectTextInsertionService] 无法创建事件源，改用一次剪贴板粘贴")
            TextInsertionService.shared.insertText(text) { [weak self] in
                self?.finishInsertion(operationId: operationId)
            }
            return
        }

        let characters = Array(text.utf16)
        print("⌨️ [#\(operationId)] 开始发送 \(characters.count) 个字符...")
        sendBatch(characters: characters, offset: 0, inserted: 0,
                  source: source, operationId: operationId, startTime: Date())
    }

    /// 每批之间让出主线程，给浏览器/编辑器处理输入事件的机会。
    /// 原先在一个同步循环里 50ms 内连发多批，网页编辑器会丢掉前面大部分事件，
    /// 表现为“只收到最后一句”。
    private func sendBatch(characters: [UInt16], offset: Int, inserted: Int,
                           source: CGEventSource, operationId: Int, startTime: Date) {
        guard offset < characters.count else {
            let duration = Date().timeIntervalSince(startTime) * 1000
            print("✅ [#\(operationId)] 完成发送 \(inserted)/\(characters.count) 字符，耗时 \(String(format: "%.2f", duration))ms")
            finishInsertion(operationId: operationId)
            return
        }

        let endIndex = Self.batchEnd(characters: characters, offset: offset, limit: maxCharsPerEvent)
        let batch = Array(characters[offset..<endIndex])
        var sent = sendCharacterBatch(batch, source: source, operationId: operationId)
        if !sent {
            usleep(5_000)
            sent = sendCharacterBatch(batch, source: source, operationId: operationId)
        }
        guard sent else {
            let remaining = String(decoding: characters[offset...], as: UTF16.self)
            let retry = lock.withLock { state -> (clipboardFallback: Bool, startsNow: Bool) in
                state.consecutiveBatchFailures += 1
                if state.consecutiveBatchFailures >= maximumConsecutiveBatchFailures {
                    state.consecutiveBatchFailures = 0
                    return (true, false)
                }
                return (false, state.queue.prepend(remaining))
            }
            print("[VoiceDelivery] event=batch_failed op=\(operationId) sent=\(inserted) total=\(characters.count) remaining=\(remaining.count) fallback=\(retry.clipboardFallback)")
            if retry.clipboardFallback {
                print("📋 [#\(operationId)] 纯键盘连续失败，剩余 \(remaining.count) 字符改用一次剪贴板粘贴")
                if !remaining.isEmpty {
                    // 等粘贴与剪贴板恢复完成后才释放直接输入队列，后来文本不能越过它。
                    TextInsertionService.shared.insertText(remaining) { [weak self] in
                        self?.finishInsertion(operationId: operationId)
                    }
                    return
                }
            } else if retry.startsNow {
                performDirectInsertion(remaining, operationId: operationId)
                return
            }
            finishInsertion(operationId: operationId)
            return
        }
        lock.withLock { $0.consecutiveBatchFailures = 0 }

        DispatchQueue.main.asyncAfter(deadline: .now() + interBatchDelay) { [weak self] in
            self?.sendBatch(characters: characters, offset: endIndex, inserted: inserted + batch.count,
                            source: source, operationId: operationId, startTime: startTime)
        }
    }
    
    /// 发送一批字符
    private func sendCharacterBatch(_ chars: [UInt16], source: CGEventSource, operationId: Int) -> Bool {
        // 创建键盘事件
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
            print("❌ [#\(operationId)] 无法创建键盘事件")
            return false
        }
        
        // 键盘事件必须显式清空修饰键，否则物理修饰键状态会渗入合成按键，宿主可能丢字。
        var buffer = chars
        keyDown.keyboardSetUnicodeString(stringLength: chars.count, unicodeString: &buffer)
        keyUp.keyboardSetUnicodeString(stringLength: chars.count, unicodeString: &buffer)
        keyDown.flags = []
        keyUp.flags = []

        // 发送事件
        keyDown.post(tap: .cghidEventTap)
        usleep(charDelay)
        keyUp.post(tap: .cghidEventTap)
        usleep(charDelay)
        
        return true
    }
    
    /// 完成插入操作
    private func finishInsertion(operationId: Int) {
        // 延迟重置状态，确保键盘事件全部完成
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self = self else { return }
            let outcome = self.lock.withLock { state -> (next: String?, operationId: Int) in
                let next = state.queue.finish()
                if next != nil { state.insertionCount += 1 }
                return (next, state.insertionCount)
            }
            let next = outcome.next
            let nextCount = outcome.operationId
            print("✅ [DirectTextInsertionService] 插入操作 #\(operationId) 完成")
            print("═══════════════════════════════════════════════════════")
            if let next {
                print("▶️ [DirectTextInsertionService] 继续发送排队文本 #\(nextCount)，长度 \(next.count)")
                self.performDirectInsertion(next, operationId: nextCount)
            }
        }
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
