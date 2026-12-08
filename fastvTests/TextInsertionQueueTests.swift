import Testing
@testable import musetype

@Suite("上屏队列")
struct TextInsertionQueueTests {
    @Test("失败剩余文本插回队头而不是队尾，顺序不被打乱")
    func prependsFailedRemainder() {
        var queue = TextInsertionQueue()
        #expect(queue.enqueue("A") == true)
        #expect(queue.enqueue("B") == false)
        // A 发送失败，剩余 A2 应排在已排队的 B 前面
        #expect(queue.prepend("A2") == false)
        #expect(queue.finish() == "A2B")
        #expect(queue.finish() == nil)
    }

    @Test("空闲时 prepend 立即发送")
    func prependStartsWhenIdle() {
        var queue = TextInsertionQueue()
        #expect(queue.prepend("A") == true)
        #expect(queue.finish() == nil)
    }

    @Test("忙时排队的文本不会丢失，并按原顺序发送")
    func queuesTextWhileBusy() {
        var queue = TextInsertionQueue()
        #expect(queue.enqueue("第一段") == true)
        #expect(queue.enqueue("第二段") == false)
        #expect(queue.enqueue("第三段") == false)
        #expect(queue.finish() == "第二段第三段")
        #expect(queue.finish() == nil)
        #expect(queue.enqueue("第四段") == true)
    }

    @Test("空文本不改变队列状态")
    func ignoresEmptyText() {
        var queue = TextInsertionQueue()
        #expect(queue.enqueue("") == false)
        #expect(queue.isBusy == false)
        #expect(queue.enqueue("正文") == true)
        #expect(queue.finish() == nil)
    }
}
