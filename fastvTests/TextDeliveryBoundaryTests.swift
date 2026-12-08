import AppKit
import Testing
@testable import musetype

@Suite("上屏边界")
struct TextDeliveryBoundaryTests {
    @Test("长文本批次不会拆开 UTF-16 代理对")
    func keepsSurrogatePairsTogether() {
        let characters = Array("十九个字符啊啊啊啊啊啊啊啊啊啊啊啊啊啊啊啊啊😀尾巴".utf16)
        var offset = 0
        var rebuilt: [UInt16] = []
        while offset < characters.count {
            let end = DirectTextInsertionService.batchEnd(characters: characters, offset: offset, limit: 20)
            #expect(end > offset)
            let batch = Array(characters[offset..<end])
            // 每个批次单独解码都不能留下孤立代理项。
            let decoded = String(decoding: batch, as: UTF16.self)
            #expect(!decoded.unicodeScalars.contains { $0.value >= 0xD800 && $0.value <= 0xDFFF })
            rebuilt.append(contentsOf: batch)
            offset = end
        }
        #expect(rebuilt == characters)
    }

    @Test("只有剪贴板仍归本次操作时才恢复")
    func restoresOnlyWhenStillOwned() {
        #expect(TextInsertionService.shouldRestore(changeCount: 7, ownedChangeCount: 7))
        #expect(!TextInsertionService.shouldRestore(changeCount: 8, ownedChangeCount: 7))
    }
}
