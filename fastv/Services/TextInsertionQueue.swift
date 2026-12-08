import Foundation

/// 串行上屏队列：忙时排队，而不是丢弃。调用方仍可获知是否已发送。
nonisolated struct TextInsertionQueue {
    private(set) var isBusy = false
    private var pending = ""

    /// - Returns: true 表示可以立即发送；false 表示文本已排队，当前发送结束后继续。
    mutating func enqueue(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        if isBusy {
            pending += text
            return false
        }
        isBusy = true
        return true
    }

    /// 失败剩余文本插回队头，保持与已发送部分的前后顺序。
    /// - Returns: true 表示当前空闲，可立即发送；false 表示已插到队头等待。
    mutating func prepend(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        if isBusy {
            pending = text + pending
            return false
        }
        isBusy = true
        return true
    }

    /// 当前发送完成后调用；返回下一段需要发送的文本。
    mutating func finish() -> String? {
        isBusy = false
        guard !pending.isEmpty else { return nil }
        let next = pending
        pending = ""
        isBusy = true
        return next
    }
}
