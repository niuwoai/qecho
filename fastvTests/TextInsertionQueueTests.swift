import Testing
@testable import musetype

@Suite("上屏队列")
struct TextInsertionQueueTests {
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
